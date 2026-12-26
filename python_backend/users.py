"""
Единый профиль студента: одна запись на человека, сколько бы способов входа он ни использовал.

Зачем: вход в приложении через Telegram и вход в мини-аппе через тот же Telegram должны
попадать в один профиль — с группой, именем, фамилией и аватаром. Ключи связывания:
tg_user_id, vk_user_id, apple_user_id, google_sub, yandex_id, eios_login и device_id устройства.

О пароле ЭИОС. Он нужен, чтобы оценки и справки работали и в мини-аппе, где Keychain нет.
Пароль хранится ТОЛЬКО в зашифрованном виде (AES-GCM, ключ `USER_DATA_KEY` из окружения,
в базе ключа нет). Без ключа база бесполезна. Если ключ не задан — пароль не сохраняется
вообще, функция просто выключается: молча класть пароль открытым текстом нельзя.

ФИО, почта, логин ЭИОС и ник Telegram тоже лежат в базе зашифрованными (field_crypto, «pii1:»).
Искать по логину и нику можно только через слепой индекс: eios_login_idx, tg_username_idx.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import logging
import os
import sqlite3
import time
import uuid
from typing import Any, Optional

import field_crypto
import sqlite_db

log = logging.getLogger("native-api.users")

_STATE: dict[str, Any] = {"db_path": "", "key": None}

# Идентификаторы, по которым узнаём одного и того же человека.
IDENTITY_COLUMNS = ("tg_user_id", "vk_user_id", "apple_user_id", "google_sub", "yandex_id", "eios_login", "device_id")

FIELDS = (
    "id", "first_name", "last_name", "email", "study_group",
    "eios_login", "eios_login_idx", "eios_password_enc",
    "tg_user_id", "tg_username", "tg_username_idx", "vk_user_id", "apple_user_id",
    "device_id", "avatar_ext", "created_at", "updated_at", "google_sub", "yandex_id",
    "email_verified_at", "email_verified_idx",
)
# Персональные данные: в базу — только шифротекст.
SEALED = ("first_name", "last_name", "email", "eios_login", "tg_username")

_NGMU_LOGIN_PREFIX = "ngmu\x00"


def eios_identity(login: str, institution: str) -> str:
    return _NGMU_LOGIN_PREFIX + login if institution == "ngmu" and login else login


def eios_institution(profile: dict[str, Any]) -> str:
    return profile.get("eiosInstitution") or "sibsutis"


def grade_cache_logins(login: str) -> tuple[str, ...]:
    if login.startswith(_NGMU_LOGIN_PREFIX):
        return (f"ngmu:{login.removeprefix(_NGMU_LOGIN_PREFIX)}",)
    return (login, f"sibsutis:{login}")

def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    field_crypto.configure()
    _STATE["key"] = field_crypto.master_key()
    if not _STATE["key"]:
        log.warning("users: USER_DATA_KEY не задан — пароль ЭИОС на сервере сохраняться не будет")
    _ensure_schema()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path") or ""
    if not path:
        return None
    try:
        connection = sqlite_db.connect(path, timeout=10)
        connection.execute("PRAGMA journal_mode=WAL")
        return connection
    except Exception as error:
        log.warning("users: db unavailable: %r", error)
        return None


def _ensure_schema() -> None:
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS users(
                id                TEXT PRIMARY KEY,
                first_name        TEXT DEFAULT '',
                last_name         TEXT DEFAULT '',
                email             TEXT DEFAULT '',
                study_group       TEXT DEFAULT '',
                eios_login        TEXT,
                eios_password_enc TEXT,
                tg_user_id        INTEGER,
                tg_username       TEXT DEFAULT '',
                vk_user_id        INTEGER,
                apple_user_id     TEXT,
                device_id         TEXT,
                avatar_ext        TEXT,
                created_at        REAL,
                updated_at        REAL
            )
            """
        )
        columns = {row[1] for row in connection.execute("PRAGMA table_info(users)")}
        # Google и Яндекс ID (social_auth.py): идентификатор человека у провайдера, не секрет.
        for column in ("eios_login_idx", "tg_username_idx", "google_sub", "yandex_id"):
            if column not in columns:
                connection.execute(f"ALTER TABLE users ADD COLUMN {column} TEXT")
        # Когда почта подтверждена кодом из письма (email_bind.py). Относится к адресу: сменил его — подтверждай заново.
        if "email_verified_at" not in columns:
            connection.execute("ALTER TABLE users ADD COLUMN email_verified_at REAL")
        if "email_verified_idx" not in columns:
            connection.execute("ALTER TABLE users ADD COLUMN email_verified_idx TEXT")
        connection.execute("CREATE INDEX IF NOT EXISTS idx_users_verified_email ON users(email_verified_idx)")
        pending = connection.execute(
            "SELECT id,email FROM users WHERE email_verified_at IS NOT NULL AND email_verified_idx IS NULL"
        ).fetchall()
        connection.executemany("UPDATE users SET email_verified_idx=? WHERE id=?", [
            (field_crypto.blind(row["email"], "email_signin") or None, row["id"])
            for row in pending if row["email"]
        ])
        # Индекс по шифротексту бесполезен: ищем по слепому индексу.
        connection.execute("DROP INDEX IF EXISTS idx_users_eios_login")
        for column in ("tg_user_id", "vk_user_id", "apple_user_id", "google_sub", "yandex_id", "device_id",
                       "eios_login_idx", "tg_username_idx"):
            connection.execute(f"CREATE INDEX IF NOT EXISTS idx_users_{column} ON users({column})")
        connection.execute("CREATE TABLE IF NOT EXISTS user_devices(device_id TEXT PRIMARY KEY, user_id TEXT NOT NULL)")
        connection.execute("CREATE INDEX IF NOT EXISTS idx_user_devices_user ON user_devices(user_id)")
        connection.execute("INSERT OR IGNORE INTO user_devices(device_id, user_id) SELECT device_id, id FROM users WHERE device_id IS NOT NULL AND device_id != ''")
        connection.commit()
    finally:
        connection.close()


# ── Шифрование пароля ЭИОС ──────────────────────────────────────────────────

def _encrypt(value: str) -> Optional[str]:
    try:
        return field_crypto.seal_secret(value)
    except Exception as error:
        log.warning("users: шифрование недоступно (%r) — пароль не сохранён", error)
        return None


def decrypt(value: Optional[str]) -> str:
    """Пароль или токен: новый формат «sec1:» и старый (base64 без префикса) — оба читаются."""
    return field_crypto.open_secret(value)


def encrypt(value: str) -> Optional[str]:
    """То же шифрование для других секретов сервиса — например, ключа доступа к курсам ЭИОС."""
    return _encrypt(value)


def derived_key(label: bytes) -> Optional[bytes]:
    """Отдельный ключ под свою задачу, выведенный из USER_DATA_KEY: сам ключ из модуля не уходит."""
    key = _STATE.get("key")
    return hmac.new(key, label, hashlib.sha256).digest() if key else None


# ── Поиск, слияние, сохранение ──────────────────────────────────────────────

def _row_to_profile(row: sqlite3.Row, include_secrets: bool = False) -> dict[str, Any]:
    login = row["eios_login"] or ""
    ngmu = login.startswith(_NGMU_LOGIN_PREFIX)
    profile = {
        "id": row["id"],
        "firstName": row["first_name"] or "",
        "lastName": row["last_name"] or "",
        "email": row["email"] or "",
        "emailVerified": bool(row["email_verified_at"]),
        "group": row["study_group"] or "",
        "eiosLogin": login.removeprefix(_NGMU_LOGIN_PREFIX),
        **({"eiosInstitution": "ngmu"} if ngmu else {}),
        "hasEiosPassword": bool(row["eios_password_enc"]),
        "telegramId": row["tg_user_id"],
        "telegramUsername": row["tg_username"] or "",
        "vkId": row["vk_user_id"],
        "appleId": row["apple_user_id"] or "",
        # Сами идентификаторы Google и Яндекса клиенту не нужны — только «подключено ли».
        "googleConnected": bool(row["google_sub"]),
        "yandexConnected": bool(row["yandex_id"]),
        "hasAvatar": bool(row["avatar_ext"]),
        "updatedAt": row["updated_at"],
    }
    if include_secrets:
        profile["eiosPassword"] = decrypt(row["eios_password_enc"])
    return profile


def _find_rows(identity: dict[str, Any], connection=None) -> list[sqlite3.Row]:
    owned = connection is None
    connection = _connection() if owned else connection
    if not connection:
        return []
    try:
        found: dict[str, sqlite3.Row] = {}
        for column in IDENTITY_COLUMNS:
            value = identity.get(column)
            if value in (None, "", 0):
                continue
            if column == "device_id":
                for row in connection.execute(
                    "SELECT users.* FROM users JOIN user_devices ON users.id=user_devices.user_id WHERE user_devices.device_id=?",
                    (value,),
                ).fetchall():
                    found[row["id"]] = row
            if column == "eios_login":      # логин в базе зашифрован — ищем по слепому индексу
                column, value = "eios_login_idx", field_crypto.blind(value, "eios_login")
            for row in connection.execute(f"SELECT * FROM users WHERE {column}=?", (value,)).fetchall():
                found[row["id"]] = row
        return list(found.values())
    finally:
        if owned:
            connection.close()


def _merge(primary: sqlite3.Row, others: list[sqlite3.Row]) -> dict[str, Any]:
    """Сливает дубликаты в одну запись: пустые поля добираем из остальных."""
    merged = {field: primary[field] for field in FIELDS}
    for row in others:
        if not merged.get("eios_login") and row["eios_login"]:
            for field in ("eios_login", "eios_login_idx", "eios_password_enc"):
                merged[field] = row[field]
        elif (not merged.get("eios_password_enc") and merged.get("eios_login")
              and field_crypto.normalize(merged["eios_login"]) == field_crypto.normalize(row["eios_login"])):
            merged["eios_password_enc"] = row["eios_password_enc"]
        for field in FIELDS:
            if field in ("id", "created_at", "updated_at", "eios_login", "eios_login_idx", "eios_password_enc",
                         "email_verified_at"):
                continue
            if not merged.get(field) and row[field]:
                merged[field] = row[field]
        # Подтверждение почты относится к адресу: переезжает только вместе с ним и только
        # если своя почта главной записи ещё не подтверждена.
        if (row["email_verified_at"] and not merged.get("email_verified_at")
                and field_crypto.normalize(merged.get("email")) == field_crypto.normalize(row["email"])):
            merged["email_verified_at"] = row["email_verified_at"]
    return merged


def _move_role_data(connection: sqlite3.Connection, primary_id: str, other_ids: list[str]) -> None:
    """Роль посещаемости и короткий номер переезжают на оставшуюся запись.

    Если подтверждение есть у дубликата, а у основной записи нет — берём подтверждённое:
    иначе после входа с другого устройства студент потерял бы галочку.
    """
    tables = {row[0] for row in connection.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    for other_id in other_ids:
        if "student_roles" in tables:
            mine = connection.execute("SELECT verified FROM student_roles WHERE user_id=?", (primary_id,)).fetchone()
            theirs = connection.execute("SELECT verified FROM student_roles WHERE user_id=?", (other_id,)).fetchone()
            if theirs and (not mine or (theirs["verified"] and not mine["verified"])):
                connection.execute("DELETE FROM student_roles WHERE user_id=?", (primary_id,))
                connection.execute("UPDATE student_roles SET user_id=? WHERE user_id=?", (primary_id, other_id))
            else:
                connection.execute("DELETE FROM student_roles WHERE user_id=?", (other_id,))
        if "user_numbers" in tables:
            connection.execute("UPDATE OR IGNORE user_numbers SET user_id=? WHERE user_id=?", (primary_id, other_id))
            connection.execute("DELETE FROM user_numbers WHERE user_id=?", (other_id,))
        if "role_events" in tables:
            connection.execute("UPDATE role_events SET user_id=? WHERE user_id=?", (primary_id, other_id))
        if "lesson_notes" in tables:        # личные заметки к парам
            connection.execute("UPDATE lesson_notes SET user_id=? WHERE user_id=?", (primary_id, other_id))
        if "study_decks" in tables:
            connection.execute("UPDATE study_decks SET owner=? WHERE owner=?", (primary_id, other_id))
        if "group_notes" in tables:         # заметки старосты для группы
            connection.execute("UPDATE group_notes SET author_id=? WHERE author_id=?", (primary_id, other_id))
        if "group_lessons" in tables:       # пары, добавленные старостой
            connection.execute("UPDATE group_lessons SET author_id=? WHERE author_id=?", (primary_id, other_id))
        if "dev_grants" in tables:          # доступ, выданный сторонним приложениям (developer_api)
            connection.execute("UPDATE dev_grants SET user_id=? WHERE user_id=?", (primary_id, other_id))
        if "retake_subs" in tables:         # напоминания о пересдачах
            connection.execute("UPDATE OR IGNORE retake_subs SET user_id=? WHERE user_id=?", (primary_id, other_id))
            connection.execute("DELETE FROM retake_subs WHERE user_id=?", (other_id,))
        if "friend_links" in tables:        # друзья (friends.py): связь с самим собой после слияния не нужна
            connection.execute("UPDATE OR IGNORE friend_links SET requester=? WHERE requester=?", (primary_id, other_id))
            connection.execute("UPDATE OR IGNORE friend_links SET target=? WHERE target=?", (primary_id, other_id))
            connection.execute("DELETE FROM friend_links WHERE requester=? OR target=? OR requester=target",
                               (other_id, other_id))
        # Неподтверждённый код почты дубликата больше не нужен: после слияния его запросят заново.
        if "email_codes" in tables:
            connection.execute("DELETE FROM email_codes WHERE user_id=?", (other_id,))
            connection.execute("DELETE FROM email_sends WHERE user_id=?", (other_id,))
        # Фото: остаётся более свежее (или единственное) — файлы названы по id записи.
        import profile_sync
        if load_avatar(other_id):
            if not load_avatar(primary_id) or profile_sync.avatar_newer(connection, other_id, primary_id):
                move_avatar_files(other_id, primary_id)
            else:
                _delete_avatar(other_id)
        # Вуз, общие настройки и сведения об аватаре.
        profile_sync.merge_rows(connection, primary_id, other_id)


def sync(identity: dict[str, Any], profile: dict[str, Any], include_secrets: bool = False,
         primary_id: Optional[str] = None, *, protect_identities: bool = False) -> dict[str, Any]:
    """Находит или создаёт профиль и объединяет его с переданными данными.

    При слиянии нескольких записей главной (её имя, вуз и группа побеждают) становится самая старая —
    или `primary_id`, если он среди найденных: так вход через Google/Яндекс/Apple на телефоне с гостевым
    профилем открывает существующий аккаунт, а не перетирает его гостевыми данными.
    """
    connection = _connection()
    if not connection:
        return {"id": "", "error": "database is unavailable"}

    try:
        # Lookup and merge share the write transaction. Concurrent first logins
        # cannot create duplicate accounts or overwrite each other's device map.
        connection.execute("BEGIN IMMEDIATE")
        rows = _find_rows(identity, connection)
        if protect_identities:
            for column in ("tg_user_id", "vk_user_id", "apple_user_id", "google_sub", "yandex_id"):
                values = {row[column] for row in rows if row[column]}
                if identity.get(column):
                    values.add(identity[column])
                if len(values) > 1:
                    return {"id": "", "error": "identity conflict"}
        now = time.time()

        if rows:
            rows.sort(key=lambda r: (r["id"] != primary_id, r["created_at"] or 0))
            primary, others = rows[0], rows[1:]
            record = _merge(primary, others)
            if others:
                connection.executemany(
                    "UPDATE user_devices SET user_id=? WHERE user_id=?",
                    [(primary["id"], row["id"]) for row in others],
                )
                # Один человек, несколько записей (входил разными способами) — оставляем одну.
                connection.executemany(
                    "DELETE FROM users WHERE id=?", [(row["id"],) for row in others]
                )
                _move_role_data(connection, primary["id"], [row["id"] for row in others])
                log.info("users: объединено записей: %d", len(others) + 1)
        else:
            record = {field: None for field in FIELDS}
            record["id"] = str(uuid.uuid4())
            record["created_at"] = now

        # При смене логина старый пароль больше не относится к выбранному ЭИОС.
        new_login = identity.get("eios_login")
        if new_login and field_crypto.normalize(new_login) != field_crypto.normalize(record.get("eios_login")):
            record["eios_password_enc"] = None

        # Идентификаторы дописываем, но не затираем существующие чужими пустыми.
        for column in IDENTITY_COLUMNS:
            value = identity.get(column)
            if value not in (None, "", 0):
                record[column] = value
        if identity.get("tg_username"):
            record["tg_username"] = identity["tg_username"]

        # Профиль: обновляем только явно переданные непустые поля.
        previous_email = field_crypto.normalize(record.get("email"))
        mapping = {
            "firstName": "first_name", "lastName": "last_name",
            "email": "email", "group": "study_group",
        }
        for source, column in mapping.items():
            value = (profile.get(source) or "").strip() if isinstance(profile.get(source), str) else profile.get(source)
            if value:
                record[column] = value
        # Подтверждение почты относится к адресу: прислали другой — подтверждай заново.
        if record.get("email_verified_at") and field_crypto.normalize(record.get("email")) != previous_email:
            record["email_verified_at"] = None

        password = profile.get("eiosPassword") or ""
        if password:
            encrypted = _encrypt(password)
            if encrypted:
                record["eios_password_enc"] = encrypted
        if profile.get("forgetEiosPassword"):
            record["eios_password_enc"] = None

        record["updated_at"] = now
        record["created_at"] = record.get("created_at") or now
        record["email_verified_idx"] = (
            field_crypto.blind(record.get("email"), "email_signin") if record.get("email_verified_at") else None
        )
        record["eios_login_idx"] = field_crypto.blind(record.get("eios_login"), "eios_login") or None
        record["tg_username_idx"] = field_crypto.blind(record.get("tg_username"), "tg_username") or None
        for column in SEALED:
            record[column] = field_crypto.seal(record.get(column))

        connection.execute(
            f"""
            INSERT INTO users({", ".join(FIELDS)})
            VALUES({", ".join(":" + f for f in FIELDS)})
            ON CONFLICT(id) DO UPDATE SET
                {", ".join(f"{f}=excluded.{f}" for f in FIELDS if f != "id")}
            """,
            {field: record.get(field) for field in FIELDS},
        )
        if identity.get("device_id"):
            connection.execute(
                "INSERT INTO user_devices(device_id,user_id) VALUES(?,?) ON CONFLICT(device_id) DO UPDATE SET user_id=excluded.user_id",
                (identity["device_id"], record["id"]),
            )
        connection.commit()

        row = connection.execute("SELECT * FROM users WHERE id=?", (record["id"],)).fetchone()
        return _row_to_profile(row, include_secrets=include_secrets)
    except Exception as error:
        log.warning("users: sync failed: %r", error)
        return {"id": "", "error": "sync failed"}
    finally:
        connection.close()


def clear_identity(user_id: str, column: str) -> bool:
    """Отключает способ входа (Google, Яндекс, Apple) от профиля; остальные данные не трогает."""
    if column not in ("google_sub", "yandex_id", "apple_user_id") or not user_id:
        return False
    connection = _connection()
    if not connection:
        return False
    try:
        changed = connection.execute(f"UPDATE users SET {column}=NULL, updated_at=? WHERE id=?",
                                     (time.time(), user_id)).rowcount
        connection.commit()
        return bool(changed)
    finally:
        connection.close()


def confirm_email(user_id: str, email: str, at: Optional[float] = None) -> bool:
    """Почта подтверждена кодом из письма (email_bind.py): адрес сохраняется в профиле с отметкой о подтверждении."""
    connection = _connection()
    if not connection or not user_id or not email:
        return False
    try:
        connection.execute("BEGIN IMMEDIATE")
        now = time.time() if at is None else at
        changed = connection.execute(
            "UPDATE users SET email=?, email_verified_at=?, email_verified_idx=?, updated_at=? WHERE id=?",
            (field_crypto.seal(email), now, field_crypto.blind(email, "email_signin"), now, user_id),
        ).rowcount
        connection.commit()
        return bool(changed)
    except sqlite3.Error as error:
        connection.rollback()
        log.warning("users: confirm_email failed: %r", error)
        return False
    finally:
        connection.close()


class EmailAccountConflict(Exception):
    """Почта неоднозначна или устройство уже связано с другим подтверждённым входом."""


def sign_in_verified_email(connection: sqlite3.Connection, device: str, email: str, now: float) -> str:
    """Вызывается после проверки кода в той же транзакции. Незаверенный email не является идентификатором."""
    index = field_crypto.blind(email, "email_signin")
    current = connection.execute(
        "SELECT users.* FROM users JOIN user_devices ON users.id=user_devices.user_id WHERE user_devices.device_id=?",
        (device,),
    ).fetchone()
    matches = connection.execute(
        "SELECT * FROM users WHERE email_verified_at IS NOT NULL AND email_verified_idx=? AND email_verified_idx!=''",
        (index,),
    ).fetchall()
    same = current and any(row["id"] == current["id"] for row in matches)
    if same:
        return current["id"]
    claimed = current and (current["email_verified_at"] or any(
        current[key] for key in IDENTITY_COLUMNS if key != "device_id"
    ))
    if len(matches) > 1 or claimed:
        raise EmailAccountConflict()
    if matches:
        account = matches[0]["id"]
        if current:
            # Привязка устройства меняется без слияния данных двух аккаунтов.
            connection.execute("UPDATE users SET device_id=NULL WHERE id=? AND device_id=?", (current["id"], device))
    elif current:
        account = current["id"]
        connection.execute(
            "UPDATE users SET email=?,email_verified_at=?,email_verified_idx=?,updated_at=? WHERE id=?",
            (field_crypto.seal(email), now, index, now, account),
        )
    else:
        account = str(uuid.uuid4())
        connection.execute(
            "INSERT INTO users(id,email,email_verified_at,email_verified_idx,created_at,updated_at) VALUES(?,?,?,?,?,?)",
            (account, field_crypto.seal(email), now, index, now, now),
        )
    connection.execute(
        "INSERT INTO user_devices(device_id,user_id) VALUES(?,?) ON CONFLICT(device_id) DO UPDATE SET user_id=excluded.user_id",
        (device, account),
    )
    return account


def profile(identity: dict[str, Any], include_secrets: bool = False) -> Optional[dict[str, Any]]:
    rows = _find_rows(identity)
    if not rows:
        return None
    rows.sort(key=lambda r: r["created_at"] or 0)
    return _row_to_profile(rows[0], include_secrets=include_secrets)


def profile_by_id(user_id: str, include_secrets: bool = False) -> Optional[dict[str, Any]]:
    """Профиль по номеру записи — для открытого API, где студент известен по согласию, а не по устройству."""
    connection = _connection()
    if not connection or not user_id:
        return None
    try:
        row = connection.execute("SELECT * FROM users WHERE id=?", (user_id,)).fetchone()
    finally:
        connection.close()
    return _row_to_profile(row, include_secrets=include_secrets) if row else None


def forget(identity: dict[str, Any]) -> dict[str, Any]:
    """Удаляет профиль целиком — по требованию пользователя («выйти и удалить данные»)."""
    connection = _connection()
    if not connection:
        return {"ok": False}
    try:
        connection.execute("BEGIN IMMEDIATE")
        rows = _find_rows(identity, connection)
        tables = {row[0] for row in connection.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        devices = set()
        actors = set()
        for row in rows:
            devices.update(item[0] for item in connection.execute(
                "SELECT device_id FROM user_devices WHERE user_id=?", (row["id"],)))
            if row["device_id"]:
                devices.add(row["device_id"])
            for table, prefs, column, platform in (
                    ("telegram_links", "telegram_prefs", "tg_user_id", "telegram"),
                    ("vk_links", "vk_prefs", "vk_user_id", "vk")):
                social_id = row[column]
                if not social_id:
                    continue
                actors.add(f"mini:{platform}:{social_id}")
                if table in tables:
                    devices.update(item[0] for item in connection.execute(
                        f"SELECT device_id FROM {table} WHERE {column}=?", (social_id,)))
                    connection.execute(f"DELETE FROM {table} WHERE {column}=?", (social_id,))
                if prefs in tables:
                    connection.execute(f"DELETE FROM {prefs} WHERE {column}=?", (social_id,))
                if "schedule_digest" in tables:
                    connection.execute("DELETE FROM schedule_digest WHERE platform=? AND user_id=?", (platform, social_id))
                if "change_alerts" in tables:   # переключатель «уведомлять об изменениях расписания» (schedule_changes.py)
                    connection.execute("DELETE FROM change_alerts WHERE platform=? AND user_id=?", (platform, social_id))
                if platform == "telegram" and "tg_keyboard" in tables:   # кнопки расписания в чате с ботом
                    connection.execute("DELETE FROM tg_keyboard WHERE tg_user_id=?", (social_id,))
                if "user_langs" in tables:                               # язык сообщений бота (bot_i18n)
                    connection.execute("DELETE FROM user_langs WHERE platform=? AND user_id=?", (platform, social_id))
                    import bot_i18n

                    bot_i18n._CACHE.pop((platform, int(social_id)), None)
        for device in devices:
            actors.add(f"device:{device}")
            if "mini_link_receipts" in tables:
                connection.execute("DELETE FROM mini_link_receipts WHERE device_id=?", (device,))
            if "device_sessions" in tables:
                # Keep revoked hashes as proof tombstones: a known public device
                # identifier must not become eligible for anonymous bootstrap.
                connection.execute("UPDATE device_sessions SET revoked=1 WHERE device_id=?", (device,))
            # push_devices: токен уведомлений с вузом и группой — тоже данные устройства.
            for table in ("telegram_links", "vk_links", "audit_log", "push_devices"):
                if table in tables:
                    connection.execute(f"DELETE FROM {table} WHERE device_id=?", (device,))
        if "settings" in tables:
            for actor in actors:
                connection.executemany("DELETE FROM settings WHERE key=?", [
                    (f"ai_usage:{actor}",), (f"ai_bonus:{actor}",), (f"ai_bonus:{actor}:codes",)])
        for row in rows:
            _delete_avatar(row["id"])
        # ФИО, роль и история решений по посещаемости, личные заметки к парам уходят вместе с аккаунтом.
        for table in ("student_roles", "user_numbers", "role_events", "lesson_notes", "profile_extras",
                      "dev_grants",      # dev_grants — доступ сторонних приложений гаснет вместе с аккаунтом
                      "study_sheets",    # свои Google-таблицы в «Учёбе»
                      "group_sheet_state",   # его ФИО для поиска себя в таблице группы и скрытия (study_sheets.py)
                      "retake_subs",     # подписки на напоминания о пересдачах
                      "email_codes", "email_sends",   # неподтверждённые коды и журнал отправки писем (email_bind.py)
                      "grades_watch", "cert_watch",   # снимки оценок и справок для напоминаний в боте
                      "teacher_verified", "teacher_access"):  # подтверждение преподавателя и доступ к журналам
            if table in tables:
                connection.executemany(f"DELETE FROM {table} WHERE user_id=?", [(row["id"],) for row in rows])
        if "teacher_invites" in tables:   # его приглашения преподавателю остаются группе — без связи с аккаунтом
            for column in ("invited_by", "teacher_user_id"):
                connection.executemany(f"UPDATE teacher_invites SET {column}='' WHERE {column}=?",
                                       [(row["id"],) for row in rows])
        if "dev_connect" in tables:       # подтверждённый им код «Войти через Timora», который приложение ещё не забрало
            connection.executemany("UPDATE dev_connect SET status='denied' WHERE user_id=? AND status='approved'",
                                   [(row["id"],) for row in rows])
        if "att_marks" in tables:         # кто ставил отметки — как автор пар группы: журнал остаётся группе
            for table in ("att_marks", "att_mark_log"):
                if table in tables:
                    connection.executemany(f"UPDATE {table} SET by_user='' WHERE by_user=?", [(row["id"],) for row in rows])
        if "att_students" in tables:        # строка в списке группы остаётся у старосты, но без связи с аккаунтом
            connection.executemany("UPDATE att_students SET user_id=NULL WHERE user_id=?", [(row["id"],) for row in rows])
        if "study_decks" in tables:
            # Личные наборы карточек видны только владельцу: после забвения их некому открыть — удаляем.
            # Наборы пар остаются группе, но без связи с аккаунтом.
            connection.executemany("DELETE FROM study_decks WHERE owner=? AND cohort=''", [(row["id"],) for row in rows])
            connection.executemany("UPDATE study_decks SET owner='' WHERE owner=?", [(row["id"],) for row in rows])
        if "group_notes" in tables:         # заметки, которые он писал группе как староста
            connection.executemany("DELETE FROM group_notes WHERE author_id=?", [(row["id"],) for row in rows])
        if "friend_links" in tables:        # друзья и запросы — исчезают у обеих сторон
            connection.executemany("DELETE FROM friend_links WHERE requester=? OR target=?",
                                   [(row["id"], row["id"]) for row in rows])
        if "grades_cache" in tables:        # запасная копия оценок ЭИОС (grades_cache.py) — по логину ЭИОС
            import grades_cache
            connection.executemany("DELETE FROM grades_cache WHERE login_idx=?",
                                   [(grades_cache._login_idx(login),)
                                    for row in rows if row["eios_login"] for login in grade_cache_logins(row["eios_login"])])
        if "eios_moodle" in tables:         # сохранённый вход в ЭИОС (логин, ФИО, ключ Moodle) не переживает аккаунт
            import eios_moodle
            social_owners = {f"telegram:{row['tg_user_id']}" for row in rows if row["tg_user_id"]}
            social_owners |= {f"vk:{row['vk_user_id']}" for row in rows if row["vk_user_id"]}
            logins = {row["eios_login"].strip().lower() for row in rows if row["eios_login"]}
            saved = [(stored[0],) for stored in connection.execute("SELECT owner, username FROM eios_moodle").fetchall()
                     if stored[0] in social_owners or (stored[1] or "").strip().lower() in logins]
            if saved:
                connection.executemany("DELETE FROM eios_moodle WHERE owner=?", saved)
                for (owner,) in saved:
                    eios_moodle._drop_cache(owner)
        if "group_lessons" in tables:       # пары, что он добавил группе, остаются у группы — без связи с аккаунтом
            connection.executemany("UPDATE group_lessons SET author_id='' WHERE author_id=?", [(row["id"],) for row in rows])
        if "group_sheets" in tables:        # таблица, что он добавил группе, — тоже: остаётся группе без его id
            connection.executemany("UPDATE group_sheets SET added_by='' WHERE added_by=?", [(row["id"],) for row in rows])
        connection.executemany("DELETE FROM users WHERE id=?", [(row["id"],) for row in rows])
        connection.executemany("DELETE FROM user_devices WHERE user_id=?", [(row["id"],) for row in rows])
        connection.commit()
        import sessions
        for key in list(sessions._EIOS_VERIFICATIONS):
            if key[0] in devices:
                sessions._EIOS_VERIFICATIONS.pop(key, None)
        return {"ok": True, "deleted": len(rows)}
    finally:
        connection.close()


# ── Аватар ──────────────────────────────────────────────────────────────────

def avatars_dir() -> str:
    base = os.path.dirname(_STATE.get("db_path") or "") or "."
    path = os.path.join(base, "avatars")
    os.makedirs(path, mode=0o750, exist_ok=True)
    try:
        os.chmod(path, 0o750)
    except OSError:
        pass
    return path


def avatar_path(user_id: str, extension: str = "jpg") -> str:
    safe = "".join(ch for ch in user_id if ch.isalnum() or ch in "-_")
    return os.path.join(avatars_dir(), f"{safe}.{extension}")


def save_avatar(user_id: str, data: bytes, extension: str = "jpg") -> bool:
    if not user_id or not data or len(data) > 3 * 1024 * 1024:
        return False
    try:
        target = avatar_path(user_id, extension)
        with open(target, "wb") as file:
            file.write(data)
        # Фото профиля — персональные данные: читать может только служба.
        os.chmod(target, 0o640)
    except Exception as error:
        log.warning("users: аватар не сохранён: %r", error)
        return False
    connection = _connection()
    if connection:
        try:
            connection.execute("UPDATE users SET avatar_ext=?, updated_at=? WHERE id=?", (extension, time.time(), user_id))
            connection.commit()
        finally:
            connection.close()
    return True


AVATAR_EXTENSIONS = ("jpg", "png", "webp")


def load_avatar(user_id: str) -> Optional[tuple[bytes, str]]:
    for extension in AVATAR_EXTENSIONS:
        path = avatar_path(user_id, extension)
        if os.path.isfile(path):
            try:
                with open(path, "rb") as file:
                    return file.read(), extension
            except Exception:
                return None
    return None


def _delete_avatar(user_id: str) -> None:
    for extension in AVATAR_EXTENSIONS:
        try:
            os.remove(avatar_path(user_id, extension))
        except FileNotFoundError:
            continue
        except Exception:
            continue


def remove_avatar_files(user_id: str) -> None:
    """Удаляет файлы фото (перед заменой): у старого и нового фото может быть разное расширение."""
    _delete_avatar(user_id)


def clear_avatar(user_id: str) -> None:
    """Фото удалено совсем: файлы и отметка в профиле."""
    _delete_avatar(user_id)
    connection = _connection()
    if connection:
        try:
            connection.execute("UPDATE users SET avatar_ext=NULL, updated_at=? WHERE id=?", (time.time(), user_id))
            connection.commit()
        finally:
            connection.close()


def has_app(user_id: str) -> bool:
    """Входил ли человек в приложение Timora (iOS или Android) — у профиля есть устройство."""
    connection = _connection()
    if not connection or not user_id:
        return False
    try:
        row = connection.execute(
            "SELECT 1 FROM user_devices WHERE user_id=? UNION SELECT 1 FROM users WHERE id=? AND device_id IS NOT NULL "
            "AND device_id != '' LIMIT 1", (user_id, user_id)).fetchone()
        return bool(row)
    except sqlite3.Error:
        return False
    finally:
        connection.close()


def move_avatar_files(source_id: str, target_id: str) -> None:
    """Фото дубликата переезжает на оставшуюся запись профиля."""
    found = [ext for ext in AVATAR_EXTENSIONS if os.path.isfile(avatar_path(source_id, ext))]
    if not found:
        return
    _delete_avatar(target_id)
    for extension in found:
        try:
            os.replace(avatar_path(source_id, extension), avatar_path(target_id, extension))
        except OSError as error:
            log.warning("users: фото не перенесено: %r", error)
