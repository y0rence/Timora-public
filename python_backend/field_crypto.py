"""
Шифрование персональных данных на уровне приложения — до того, как они попадут в базу.

Зачем: копия файла базы (бэкап, диск, ошибка прав) не должна раскрывать, кто пользуется
сервисом. В базе лежит шифротекст; открытый текст есть только в памяти процесса.

Два класса данных:
  • ПДн (ФИО, почта, логин ЭИОС, ники) — префикс «pii1:». Расшифровываются прозрачно при
    чтении строки: sqlite_db.connect() ставит row_factory, который узнаёт префикс.
  • Секреты (пароль ЭИОС, токены) — префикс «sec1:». Прозрачно НЕ расшифровываются: только
    явным open_secret() там, где пароль действительно нужен.

Алгоритм: AES-256-GCM, случайный 96-битный nonce на каждое значение. Ключи выводятся HKDF-SHA256
из USER_DATA_KEY (окружение, не база): отдельные ключи для ПДн, секретов и слепого индекса.
Мастер-ключ из модуля не выходит.

Привязка шифротекста к месту (BE-STORE-04): если вызывающий код знает, куда попадает значение, он передаёт
context «таблица/столбец/идентификатор строки» — место входит в AAD, и open_strict(value, context) отвергает
значение, перенесённое в чужую строку или столбец. Строки старого формата (без привязки) читаются как раньше.

Поиск по зашифрованному полю — слепой индекс: HMAC-SHA256(ключ индекса, нормализованное значение).
Он находит точное совпадение, но значение по нему не восстановить.

Без USER_DATA_KEY (локальная разработка) ПДн пишутся как есть, а секреты не сохраняются вовсе.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import json
import logging
import os
import re
import sqlite3
from typing import Any, Iterable, Optional

log = logging.getLogger("native-api.crypto")

PII_PREFIX = "pii1:"
SECRET_PREFIX = "sec1:"
_PII_AAD = b"timora/pii/v1"
_SECRET_AAD = b"timora/secret/v1"

_STATE: dict[str, Any] = {"raw": None, "loaded": False, "master": None, "pii": None, "secret": None, "index": None,
                          "warned": False}


# ── Ключи ───────────────────────────────────────────────────────────────────

def _decode_key(raw: str) -> Optional[bytes]:
    try:
        key = base64.urlsafe_b64decode(raw + "=" * (-len(raw) % 4))
    except Exception:
        log.warning("crypto: USER_DATA_KEY не разобран как base64")
        return None
    if len(key) not in (16, 24, 32):
        log.warning("crypto: USER_DATA_KEY должен быть 16/24/32 байта в base64")
        return None
    return key


def _hkdf(master: bytes, info: bytes) -> bytes:
    """HKDF-SHA256 (RFC 5869) с пустой солью: extract + один блок expand — нужно 32 байта."""
    prk = hmac.new(b"\x00" * 32, master, hashlib.sha256).digest()
    return hmac.new(prk, info + b"\x01", hashlib.sha256).digest()


def configure(raw: Optional[str] = None) -> bool:
    """Загружает ключи. raw=None — из окружения. Возвращает, есть ли ключ."""
    raw = (os.environ.get("USER_DATA_KEY", "") if raw is None else raw).strip()
    master = _decode_key(raw) if raw else None
    _STATE.update(raw=raw, loaded=True, master=master, warned=False,
                  pii=_hkdf(master, b"timora pii aes-256-gcm v1") if master else None,
                  secret=_hkdf(master, b"timora secret aes-256-gcm v1") if master else None,
                  index=_hkdf(master, b"timora blind index hmac-sha256 v1") if master else None)
    return master is not None


def _keys() -> dict[str, Any]:
    if not _STATE["loaded"] or (_STATE["raw"] or "") != os.environ.get("USER_DATA_KEY", "").strip():
        configure()
    return _STATE


def enabled() -> bool:
    return _keys()["master"] is not None


def master_key() -> Optional[bytes]:
    """Для старого формата паролей и производных ключей других модулей (users.derived_key)."""
    return _keys()["master"]


def _warn_plain() -> None:
    if not _STATE["warned"]:
        _STATE["warned"] = True
        log.error("crypto: USER_DATA_KEY не задан — персональные данные пишутся в базу без шифрования")


def _aes(key: bytes):
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM

    return AESGCM(key)


# ── ПДн ─────────────────────────────────────────────────────────────────────

class DecryptError(RuntimeError):
    """Зашифрованное поле не открылось: USER_DATA_KEY не совпадает с ключом, которым закрыта база (или значение
    повреждено/подменено). В тексте — только причина, без самого значения."""


# Формат шифротекста: «pii1:» + base64url (nonce 12 байт + тег 16 байт = минимум 38 знаков); в привязанном формате
# перед полезной нагрузкой через «.» идёт base64url места привязки. Точки в base64url нет, форматы не путаются.
_SEALED_RE = re.compile(r"^pii1:[A-Za-z0-9_-]{38,}$|^pii1:[A-Za-z0-9_-]+\.[A-Za-z0-9_-]{38,}$")


def _parse(value: Any) -> Optional[tuple[Optional[str], str]]:
    """«pii1:…» → (место привязки или None для старого формата, base64url полезной нагрузки).

    None — строка начинается как шифротекст, но формату не соответствует."""
    if not isinstance(value, str) or not _SEALED_RE.match(value):
        return None
    context, _, body = value[len(PII_PREFIX):].partition(".")
    if not body:
        return None, context
    try:
        return base64.urlsafe_b64decode(context + "=" * (-len(context) % 4)).decode("utf-8"), body
    except Exception:
        return None


def is_sealed(value: Any) -> bool:
    return isinstance(value, str) and value.startswith(PII_PREFIX)


def seal(value: Any, context: Optional[str] = None) -> Any:
    """Шифрует строку ПДн. Пустое значение и None остаются как есть: по ним фильтрует SQL (<>'').

    context — место значения «таблица/столбец» или «таблица/столбец/идентификатор строки». Шифротекст привязывается
    к нему (AAD), и open_strict(value, context) не откроет значение, перенесённое в другую строку или столбец
    (BE-STORE-04). Уже зашифрованное значение с другим context перепечатывается заново — так значение переезжает
    при слиянии записей. Строки старого формата (без привязки) открываются с любым context."""
    if not isinstance(value, str) or not value:
        return value
    key = _keys()["pii"]
    if value.startswith(PII_PREFIX):
        parsed = _parse(value)
        if parsed is None or not key:
            return value
        try:
            plain = _decrypt(value)
        except DecryptError:
            if context:
                raise               # перепривязать можно только то, что открывается этим же ключом
            return value
        if context is None or parsed[0] == context:
            return value            # уже наш шифротекст — не шифруем дважды
        value = plain               # перепривязываем к другому месту
    if not key:
        _warn_plain()
        return value
    nonce = os.urandom(12)
    aad = _PII_AAD if not context else _PII_AAD + b"\x00" + context.encode("utf-8")
    blob = _aes(key).encrypt(nonce, value.encode("utf-8"), aad)
    body = base64.urlsafe_b64encode(nonce + blob).decode().rstrip("=")
    if not context:
        return PII_PREFIX + body
    place = base64.urlsafe_b64encode(context.encode("utf-8")).decode().rstrip("=")
    return PII_PREFIX + place + "." + body


def _decrypt(value: str, context: Optional[str] = None) -> str:
    key = _keys()["pii"]
    if not key:
        raise DecryptError("crypto: в базе зашифрованное поле, но USER_DATA_KEY не задан — прочитать его нельзя")
    parsed = _parse(value)
    if parsed is None:
        raise DecryptError("crypto: зашифрованное поле повреждено — не соответствует формату шифротекста")
    carried, text = parsed
    if context and carried is not None and carried != context and not context.startswith(carried + "/"):
        raise DecryptError("crypto: шифротекст привязан к другому месту — значение перенесено или подменлено")
    try:
        raw = base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))
        aad = _PII_AAD if carried is None else _PII_AAD + b"\x00" + carried.encode("utf-8")
        return _aes(key).decrypt(raw[:12], raw[12:], aad).decode("utf-8")
    except Exception:
        raise DecryptError("crypto: зашифрованное поле не расшифровывается — USER_DATA_KEY не совпадает "
                           "с ключом, которым закрыта база (или значение повреждено)") from None


def open_strict(value: Any, context: Optional[str] = None) -> Any:
    """Расшифровывает «pii1:…», всё остальное возвращает без изменений.

    Не расшифровалось — бросает DecryptError, а не возвращает пустую строку: пустая строка неотличима от
    настоящей пустой, и запись «прочитал пусто → сохранил пусто» молча стирает данные (BE-STORE-01).
    С context — проверяет привязку значения к месту (BE-STORE-04); значение старого формата пропускает."""
    if not is_sealed(value):
        return value
    return _decrypt(value, context)


def open_(value: Any, context: Optional[str] = None) -> Any:
    """Расшифровывает «pii1:…»; всё остальное возвращает без изменений. Не расшифровалось — «».

    Только там, где значение не пишется обратно в базу; иначе open_strict()."""
    if not is_sealed(value):
        return value
    try:
        return _decrypt(value, context)
    except DecryptError as error:
        log.warning("%s", error)
        return ""


_IDENT_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]{0,63}$")


def verify_place(connection: sqlite3.Connection, table: str, row_id: Any, columns: Iterable[str],
                 key_column: str = "id") -> None:
    """Проверяет по сырым значениям базы, что зашифрованные поля строки привязаны к своему месту.

    Фабрика строк читает любое значение без проверки привязки — она не знает, из какого столбца и строки оно пришло.
    Поэтому читатель, которому важно «кто есть кто» (профиль, вход), зовёт это после чтения строки. Значение,
    перенесённое из другой строки или столбца, бросает DecryptError; строки старого формата проходят.
    Имена таблицы и столбцов — только константы кода."""
    if not _IDENT_RE.match(table) or not _IDENT_RE.match(key_column) or not all(_IDENT_RE.match(c) for c in columns):
        raise ValueError("недопустимое имя таблицы или столбца")
    columns = tuple(columns)
    if not columns:
        return
    factory, connection.row_factory = connection.row_factory, None      # сырые значения, без расшифровки
    try:
        row = connection.execute(f"SELECT {', '.join(columns)} FROM {table} WHERE {key_column}=?", (row_id,)).fetchone()
    finally:
        connection.row_factory = factory
    if not row:
        return
    for column, value in zip(columns, row):
        if isinstance(value, str) and value.startswith(PII_PREFIX):
            open_strict(value, f"{table}/{column}/{row_id}")


# ── Секреты ─────────────────────────────────────────────────────────────────

def seal_secret(value: str) -> Optional[str]:
    """Пароль или токен. Без ключа — None: секрет открытым текстом не сохраняем никогда."""
    key = _keys()["secret"]
    if not key or not value:
        return None
    nonce = os.urandom(12)
    blob = _aes(key).encrypt(nonce, value.encode("utf-8"), _SECRET_AAD)
    return SECRET_PREFIX + base64.urlsafe_b64encode(nonce + blob).decode().rstrip("=")


def open_secret(value: Optional[str]) -> str:
    """«sec1:…» или старый формат (base64 без префикса, AES-GCM прямо мастер-ключом)."""
    state = _keys()
    if not value or not state["master"]:
        return ""
    try:
        if value.startswith(SECRET_PREFIX):
            text = value[len(SECRET_PREFIX):]
            raw = base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))
            return _aes(state["secret"]).decrypt(raw[:12], raw[12:], _SECRET_AAD).decode("utf-8")
        raw = base64.b64decode(value)
        return _aes(state["master"]).decrypt(raw[:12], raw[12:], None).decode("utf-8")
    except Exception:
        return ""


# ── Слепой индекс ───────────────────────────────────────────────────────────

def normalize(value: Any) -> str:
    return " ".join(str(value or "").strip().lstrip("@").lower().replace("ё", "е").split())


def blind(value: Any, purpose: str) -> str:
    """Индекс для точного поиска. purpose разводит поля: одинаковый логин и ник дают разные индексы."""
    text = normalize(value)
    if not text:
        return ""
    key = _keys()["index"]
    if not key:
        _warn_plain()
        return "plain:" + hashlib.sha256(f"{purpose}\x00{text}".encode()).hexdigest()
    return hmac.new(key, f"{purpose}\x00{text}".encode("utf-8"), hashlib.sha256).hexdigest()


# ── Чтение строк ────────────────────────────────────────────────────────────

def _decrypted(raw: tuple) -> tuple:
    # Строгая расшифровка: нерасшифрованное поле роняет запрос с понятной ошибкой (DecryptError), а не читается
    # пустой строкой — иначе «прочитал пусто → сохранил пусто» затирает данные при чужом USER_DATA_KEY (BE-STORE-01).
    for value in raw:
        if isinstance(value, str) and value.startswith(PII_PREFIX):
            return tuple(open_strict(item) for item in raw)
    return raw


def row_factory(cursor: sqlite3.Cursor, raw: tuple) -> sqlite3.Row:
    """Как sqlite3.Row, но зашифрованные ПДн уже расшифрованы."""
    return sqlite3.Row(cursor, _decrypted(raw))


def tuple_factory(cursor: sqlite3.Cursor, raw: tuple) -> tuple:
    return _decrypted(raw)


# ── Миграция открытых данных ────────────────────────────────────────────────

# Что шифруем: таблица → столбцы ПДн. Индексы: (таблица, столбец значения, столбец индекса, назначение).
PII_COLUMNS: dict[str, tuple[str, ...]] = {
    "users": ("first_name", "last_name", "email", "eios_login", "tg_username"),
    "student_roles": ("last_name", "first_name", "middle_name"),
    "role_events": ("note",),
    "att_students": ("full_name", "norm_name"),
    "group_notes": ("author_name",),
    "telegram_links": ("tg_username",),
    "vk_links": ("vk_name",),
    "eios_moodle": ("username", "fullname"),
}
BLIND_INDEXES: tuple[tuple[str, str, str, str], ...] = (
    ("users", "eios_login", "eios_login_idx", "eios_login"),
    ("users", "tg_username", "tg_username_idx", "tg_username"),
)
SECRET_COLUMNS: dict[str, tuple[str, ...]] = {
    "users": ("eios_password_enc",),
}


def _columns(connection: sqlite3.Connection, table: str) -> set[str]:
    return {row[1] for row in connection.execute(f"PRAGMA table_info({table})")}


def migrate(connection: sqlite3.Connection) -> dict[str, int]:
    """Шифрует всё, что ещё лежит открытым текстом, и достраивает слепые индексы. Идемпотентно.

    Вызывать внутри BEGIN IMMEDIATE — одна транзакция на всю миграцию.
    """
    counts: dict[str, int] = {}
    if not enabled():
        return counts
    # Читаем сырые значения: фабрика строк соединения расшифровывает «pii1:…» сама и роняет запрос на первом же
    # нерасшифрованном поле, а здесь решение принимается по каждому значению (открылось / нет).
    factory, connection.row_factory = connection.row_factory, None
    try:
        return _migrate(connection, counts)
    finally:
        connection.row_factory = factory


def _migrate(connection: sqlite3.Connection, counts: dict[str, int]) -> dict[str, int]:
    tables = {row[0] for row in connection.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    # Слепые индексы — первыми: заодно выясняем, открываются ли данные этим ключом.
    unreadable = opened = 0
    for table, column, index, purpose in BLIND_INDEXES:
        if table not in tables or index not in _columns(connection, table):
            continue
        rows = connection.execute(
            f"SELECT rowid, {column}, {index} FROM {table} WHERE {column} IS NOT NULL AND {column}<>''").fetchall()
        changed = 0
        for rowid, value, current in rows:
            try:
                plain = open_strict(value)
            except DecryptError:
                # BE-STORE-01: индекс из «» затирает настоящий — вход по логину ЭИОС и нику перестаёт находить аккаунт.
                unreadable += 1
                continue
            opened += int(is_sealed(value))
            expected = blind(plain, purpose)
            if current != expected:
                connection.execute(f"UPDATE {table} SET {index}=? WHERE rowid=?", (expected, rowid))
                changed += 1
        if changed:
            counts[f"{table}.{index}"] = changed
    if unreadable and not opened:
        # Ни одно зашифрованное значение не открылось — ключ не от этой базы. Ничего не шифруем и не переписываем:
        # значения, закрытые вторым ключом, после исправления USER_DATA_KEY уже не прочитать.
        log.error("crypto: %d значений не расшифровываются — USER_DATA_KEY не совпадает с ключом, которым закрыта "
                  "база; миграция при старте ничего не меняет", unreadable)
        return counts
    if unreadable:
        log.error("crypto: %d значений не расшифровываются (закрыты другим ключом или повреждены) — оставлены как есть",
                  unreadable)
    for table, columns in PII_COLUMNS.items():
        if table not in tables:
            continue
        present = [column for column in columns if column in _columns(connection, table)]
        for column in present:
            rows = connection.execute(
                f"SELECT rowid, {column} FROM {table} WHERE {column} IS NOT NULL AND {column}<>'' "
                f"AND substr({column}, 1, {len(PII_PREFIX)})<>?", (PII_PREFIX,)).fetchall()
            for rowid, value in rows:
                connection.execute(f"UPDATE {table} SET {column}=? WHERE rowid=?", (seal(str(value)), rowid))
            if rows:
                counts[f"{table}.{column}"] = len(rows)
    if "settings" in tables:             # обращения пользователей: JSON-список в settings
        row = connection.execute("SELECT value FROM settings WHERE key='user_reports'").fetchone()
        try:
            reports = json.loads(row[0]) if row and row[0] else []
        except ValueError:
            reports = []
        sealed = 0
        for report in reports if isinstance(reports, list) else []:
            if isinstance(report, dict) and report.get("text") and not is_sealed(report["text"]):
                report["text"] = seal(str(report["text"]))
                sealed += 1
        if sealed:
            connection.execute("UPDATE settings SET value=? WHERE key='user_reports'",
                               (json.dumps(reports, ensure_ascii=False),))
            counts["settings.user_reports"] = sealed
    for table, columns in SECRET_COLUMNS.items():
        if table not in tables:
            continue
        for column in columns:
            rows = connection.execute(
                f"SELECT rowid, {column} FROM {table} WHERE {column} IS NOT NULL AND {column}<>'' "
                f"AND substr({column}, 1, {len(SECRET_PREFIX)})<>?", (SECRET_PREFIX,)).fetchall()
            moved = 0
            for rowid, value in rows:
                plain = open_secret(value)
                if plain:        # не расшифровался — оставляем как есть, чтобы не потерять
                    connection.execute(f"UPDATE {table} SET {column}=? WHERE rowid=?", (seal_secret(plain), rowid))
                    moved += 1
            if moved:
                counts[f"{table}.{column}"] = moved
    return counts


def plaintext_left(connection: sqlite3.Connection) -> dict[str, int]:
    """Сколько значений ПДн ещё не зашифровано — для проверки после миграции (без самих значений)."""
    left: dict[str, int] = {}
    tables = {row[0] for row in connection.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    for table, columns in PII_COLUMNS.items():
        if table not in tables:
            continue
        for column in columns:
            if column not in _columns(connection, table):
                continue
            count = connection.execute(
                f"SELECT COUNT(*) FROM {table} WHERE {column} IS NOT NULL AND {column}<>'' "
                f"AND substr({column}, 1, {len(PII_PREFIX)})<>?", (PII_PREFIX,)).fetchone()[0]
            if count:
                left[f"{table}.{column}"] = int(count)
    return left


def sorted_by(rows: Iterable[Any], *columns: str) -> list[Any]:
    """ORDER BY по зашифрованным столбцам делаем в Python: SQL видит только шифротекст."""
    return sorted(rows, key=lambda row: tuple(normalize(row[column]) for column in columns))
