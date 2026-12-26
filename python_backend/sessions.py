"""
Сессионные токены устройств.

Зачем: общий API-ключ вшит в мобильный клиент и достаётся из бинарника, а сменить его
нельзя без обновления всех сборок. Сессионный токен выдаётся конкретному устройству,
живёт ограниченное время, отзывается по одному и не ломает остальных.

Токен хранится только в виде SHA-256 — как пароль: утечка базы не даёт доступа.
"""

from __future__ import annotations

import hashlib
import hmac
import logging
import os
import secrets
import sqlite3
import time
from typing import Any, Optional
import sqlite_db

log = logging.getLogger("native-api.sessions")

_STATE: dict[str, Any] = {"db_path": ""}
_EIOS_VERIFICATIONS: dict[tuple[str, str], tuple[float, str]] = {}


def record_eios_verification(device_id: str, login: str, institution: str = "sibsutis") -> None:
    """Краткое доказательство входа, полученное только после проверки пароля вузом."""
    now = time.monotonic()
    for key, (expires, _) in list(_EIOS_VERIFICATIONS.items()):
        if expires <= now or key[0] == device_id:
            _EIOS_VERIFICATIONS.pop(key, None)
    if device_id and login.strip():
        _EIOS_VERIFICATIONS[(device_id, login.strip())] = (now + 15 * 60, institution)


def eios_is_verified(device_id: str, login: str) -> bool:
    return bool(eios_verified_institution(device_id, login))


def eios_verified_institution(device_id: str, login: str) -> str:
    expires, institution = _EIOS_VERIFICATIONS.get((device_id, login.strip()), (0, ""))
    return institution if expires > time.monotonic() else ""

# AUTH2-04 (ASVS 3.3.2): у сессии два предела вместо «90 дней со скольжением». Неактивность
# дольше IDLE_TTL гасит токен, а ABSOLUTE_TTL ограничивает срок жизни сессии вообще — продлением
# активности её уже не бессмертить. Истёкший по времени (не отозванный человеком) токен клиент
# продолжает использовать незаметно: он служит proof для /api/session/start (см. issue).
IDLE_TTL = int(os.environ.get("SESSION_IDLE_DAYS", "30")) * 86400
ABSOLUTE_TTL = int(os.environ.get("SESSION_ABSOLUTE_DAYS", "180")) * 86400
# Пока выключено — старые сборки ходят с общим ключом. Включить, когда все обновятся.
REQUIRE_TOKEN = os.environ.get("REQUIRE_SESSION_TOKEN", "").strip().lower() in ("1", "true", "yes")


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS device_sessions(
                token_hash TEXT PRIMARY KEY,
                device_id  TEXT NOT NULL,
                platform   TEXT DEFAULT '',
                created_at REAL,
                last_seen  REAL,
                expires_at REAL,
                revoked    INTEGER DEFAULT 0
            )
            """
        )
        connection.execute("CREATE INDEX IF NOT EXISTS idx_sessions_device ON device_sessions(device_id)")
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path") or ""
    if not path:
        return None
    try:
        connection = sqlite_db.connect(path, timeout=10)
        connection.execute("PRAGMA journal_mode=WAL")
        return connection
    except Exception as error:
        log.warning("sessions: db unavailable: %r", error)
        return None


def _hash(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


class SessionProofRequired(Exception):
    pass


def issue(device_id: str, platform: str = "", previous_token: str = "", known_device: bool = False) -> dict[str, Any]:
    """Выдаёт новый токен устройству. Старые сессии этого устройства закрываются."""
    connection = _connection()
    if not connection:
        return {}
    token = secrets.token_urlsafe(32)
    now = time.time()
    try:
        connection.execute("BEGIN IMMEDIATE")
        existing = connection.execute("SELECT 1 FROM device_sessions WHERE device_id=? LIMIT 1", (device_id,)).fetchone()
        if existing or known_device:
            # IDs are public identifiers, not credentials. An expired but unrevoked
            # token may renew its own device; a guessed ID can never replace it.
            # AUTH2-02: proof-ом служит и токен сессии, завершённой выходом САМОГО владельца
            # (revoked=2): токен и после выхода остаётся секретом устройства и доказывает
            # то же, что и живая сессия. Дистанционный отзыв (revoked=1) — конец токену:
            # «выйти на всех» обязано побеждать украденный токен.
            proof = connection.execute(
                "SELECT 1 FROM device_sessions WHERE device_id=? AND token_hash=? AND revoked IN (0,2)",
                (device_id, _hash(previous_token)),
            ).fetchone() if previous_token else None
            if not proof:
                raise SessionProofRequired()
        # Надгробия «вышел сам» (revoked=2) сохраняем: иначе потерянный ответ о выдаче нового
        # токена оставил бы устройство без proof — повтор с прежним токеном давал бы 403.
        connection.execute("UPDATE device_sessions SET revoked=1 WHERE device_id=? AND revoked=0", (device_id,))
        connection.execute(
            "INSERT INTO device_sessions(token_hash, device_id, platform, created_at, last_seen, expires_at, revoked) "
            "VALUES(?,?,?,?,?,?,0)",
            (_hash(token), device_id, platform, now, now, now + IDLE_TTL),
        )
        connection.commit()
    finally:
        connection.close()
    return {"token": token, "expiresIn": IDLE_TTL, "deviceId": device_id}


def verify(token: str) -> Optional[str]:
    """Проверяет токен и возвращает device_id. Продлевает срок при активности, но не бессмертит
    сессию: неактивность дольше IDLE_TTL и абсолютный срок ABSOLUTE_TTL гасят токен (AUTH2-04)."""
    if not token:
        return None
    connection = _connection()
    if not connection:
        return None
    try:
        row = connection.execute(
            "SELECT device_id, expires_at, revoked, last_seen, created_at FROM device_sessions WHERE token_hash=?",
            (_hash(token),),
        ).fetchone()
        if not row or row["revoked"] or (row["expires_at"] or 0) < time.time():
            return None
        now = time.time()
        created = row["created_at"] or 0
        if not created:
            # Сессии, выпущенные до ввода сроков: абсолютный срок считаем с первого показа
            # после обновления — в день развёртывания никого не выкидывает.
            created = now
            connection.execute(
                "UPDATE device_sessions SET created_at=? WHERE token_hash=?", (now, _hash(token))
            )
        if now - created >= ABSOLUTE_TTL:
            return None        # истекла по абсолютному сроку — клиент продолжит через previous
        if now - (row["last_seen"] or 0) >= IDLE_TTL:
            return None        # истекла по неактивности — так же прозрачна для клиента
        if now - (row["last_seen"] or 0) >= 60:
            connection.execute(
                "UPDATE device_sessions SET last_seen=?, expires_at=? WHERE token_hash=?",
                (now, min(now + IDLE_TTL, created + ABSOLUTE_TTL), _hash(token)),
            )
        connection.commit()
        _retire_sign_out_proofs(connection, row["device_id"])
        return row["device_id"]
    except Exception:
        return None
    finally:
        connection.close()


def _retire_sign_out_proofs(connection: sqlite3.Connection, device_id: str) -> None:
    """Новой сессией уже пользуются — надгробия «вышел сам» (revoked=2) устройства больше не proof.

    Пока новый токен ни разу не предъявлен, надгробие работает (потерянный ответ о выдаче не запирает
    устройство). После первого же запроса гасим его: украденный «вышедший» токен не должен служить
    ключом к устройству вечно — иначе он пережил бы и все позднейшие ротации сессии.
    """
    if connection.execute("SELECT 1 FROM device_sessions WHERE device_id=? AND revoked=2 LIMIT 1",
                          (device_id,)).fetchone():
        connection.execute("UPDATE device_sessions SET revoked=1 WHERE device_id=? AND revoked=2", (device_id,))
        connection.commit()


def revoke_device(device_id: str, by_owner: bool = False) -> int:
    """Отзывает все сессии устройства — при выходе из аккаунта.

    by_owner: человек вышел сам, на самом устройстве (/api/session/revoke по своему токену).
    Такой выход ставит «надгробие» revoked=2: токен для запросов больше не работает, но ещё
    доказывает владение устройством и позволяет ему начать новую сессию (до первого запроса
    новой сессией — _retire_sign_out_proofs). Дистанционный отзыв (по умолчанию revoked=1)
    заканчивает токен навсегда, включая такие надгробия: «выйти на всех» должно побеждать
    украденный токен.
    """
    for key in list(_EIOS_VERIFICATIONS):
        if key[0] == device_id:
            _EIOS_VERIFICATIONS.pop(key, None)
    connection = _connection()
    if not connection:
        return 0
    try:
        if by_owner:
            statement = "UPDATE device_sessions SET revoked=2 WHERE device_id=? AND revoked=0"
        else:
            statement = "UPDATE device_sessions SET revoked=1 WHERE device_id=? AND revoked<>1"
        cursor = connection.execute(statement, (device_id,))
        connection.commit()
        return cursor.rowcount
    finally:
        connection.close()


def cleanup(max_age_days: int = 180) -> None:
    """Убирает отработанные сессии, чтобы таблица не росла бесконечно.

    Протухшая, но не отозванная сессия ещё нужна как надгробие: её токен устройство предъявляет
    как proof при ротации (AUTH2-04), поэтому она живёт тот же граничный срок, что и отозванные
    (и «вышел сам» revoked=2, и дистанционный revoked=1).
    """
    connection = _connection()
    if not connection:
        return
    try:
        border = time.time() - max_age_days * 86400
        connection.execute(
            "DELETE FROM device_sessions WHERE (revoked<>0 AND last_seen < ?) "
            "OR (revoked=0 AND expires_at < ?)",
            (border, border),
        )
        connection.commit()
    finally:
        connection.close()


def api_key_matches(provided: str) -> bool:
    """Сравнение за постоянное время.

    Сравниваем байты, а не строки: `hmac.compare_digest` на str бросает TypeError,
    если во входных данных есть не-ASCII символы, и запрос превращается в 500
    вместо честного 401 — это и отказ в обслуживании, и лишняя информация атакующему.
    """
    key = os.environ.get("IOS_BACKEND_API_KEY", "")
    if not key:
        return False
    return hmac.compare_digest((provided or "").encode("utf-8", "ignore"), key.encode("utf-8"))
