"""
Открытое API Timora для сторонних приложений (просьба владельца 01.10.2026).

Токены разработчиков выдаёт только владелец — командой /newtoken в боте администратора, лично тому, кому
нужен доступ. Отзыв — /stoptoken: действует мгновенно, потому что токен сверяется с базой на каждый запрос.

Безопасность:
- токен разработчика tmr_… и токен студента tmu_… — 256 случайных бит; в базе лежит только HMAC-SHA256 от
  них (ключ выведен из USER_DATA_KEY), поэтому даже копия базы не даёт рабочих токенов. Сам токен
  показывается один раз — при выдаче;
- у каждого токена подпись: название проекта (его видят студенты на экране согласия) и кто его получил
  (имя и контакт — зашифрованы, видит только администратор), кем и когда выдан, сколько раз использован;
- личные данные студента приложение получает только с его согласия — «Войти через Timora». Приложение
  получает код вида ABCD-EFGH, студент подтверждает его там, где уже вошёл в Timora любым способом:
  приложение iOS или Android (ЭИОС, Apple, Google, Яндекс ID, Telegram, ВКонтакте), бот Telegram или
  мини-апп Telegram и ВКонтакте. Пароли стороннее приложение не видит никогда;
- согласие даёт доступ только на чтение и только к выбранным разделам (scopes). Студент отзывает его в
  профиле Timora («Подключённые приложения»), командой /apps в боте, или приложение — само (disconnect).
  Отзыв токена разработчика гасит и все согласия, выданные его приложению.
"""

from __future__ import annotations

import hashlib
import hmac
import logging
import re
import secrets
import sqlite3
import time
from contextlib import contextmanager
from typing import Any, Iterator, Optional

import field_crypto
import sqlite_db
import users

log = logging.getLogger("native-api.developer")

DEV_PREFIX = "tmr_"
USER_PREFIX = "tmu_"
DEVICE_PREFIX = "tmc_"
CONNECT_TTL = 10 * 60                  # код подтверждения живёт 10 минут
POLL_INTERVAL = 3                      # как часто приложению спрашивать, подтвердил ли студент
USER_CODE_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"   # без 0/O и 1/I — их путают
NAME_MAX = 60
OWNER_MAX = 200

# Разделы личных данных. Без согласия студента доступны только общедоступные данные (вузы, группы,
# расписание групп, экзамены) — их видят и без входа на сайте и в мини-аппе.
SCOPES = {
    "profile": "имя, группа и вуз",
    "schedule": "расписание вашей группы",
    "grades": "оценки из ЭИОС",
    "deadlines": "несданные задания и тесты из ЭИОС",
    "certificates": "заявки на справки и их статусы",
}
DEFAULT_SCOPES = ["profile", "schedule"]

_STATE: dict[str, Any] = {"db": ""}


class DeveloperError(Exception):
    """Понятная ошибка: текст можно показать разработчику или администратору."""


def configure(db_path: str) -> None:
    _STATE["db"] = db_path or ""
    if not _STATE["db"]:
        return
    with _db() as db:
        db.execute(
            "CREATE TABLE IF NOT EXISTS dev_tokens(id TEXT PRIMARY KEY, token_hash TEXT UNIQUE NOT NULL, "
            "prefix TEXT NOT NULL, name TEXT NOT NULL, owner TEXT NOT NULL DEFAULT '', issued_by INTEGER, "
            "issued_at REAL NOT NULL, revoked_at REAL, revoked_by INTEGER, last_used_at REAL, "
            "uses INTEGER NOT NULL DEFAULT 0)")
        db.execute(
            "CREATE TABLE IF NOT EXISTS dev_connect(device_hash TEXT PRIMARY KEY, user_code TEXT UNIQUE NOT NULL, "
            "token_id TEXT NOT NULL, scopes TEXT NOT NULL, created_at REAL NOT NULL, expires_at REAL NOT NULL, "
            "status TEXT NOT NULL DEFAULT 'pending', user_id TEXT, decided_at REAL, polled_at REAL)")
        db.execute(
            "CREATE TABLE IF NOT EXISTS dev_grants(id TEXT PRIMARY KEY, token_hash TEXT UNIQUE NOT NULL, "
            "token_id TEXT NOT NULL, user_id TEXT NOT NULL, scopes TEXT NOT NULL, created_at REAL NOT NULL, "
            "last_used_at REAL, revoked_at REAL)")
        db.execute("CREATE INDEX IF NOT EXISTS dev_grants_user ON dev_grants(user_id)")
        db.execute("CREATE INDEX IF NOT EXISTS dev_grants_token ON dev_grants(token_id)")


@contextmanager
def _db() -> Iterator[sqlite3.Connection]:
    """Соединение на одну операцию: изменения фиксируются, соединение закрывается."""
    if not _STATE["db"]:
        raise DeveloperError("Открытое API выключено: сервер не настроен.")
    connection = sqlite_db.connect(_STATE["db"], timeout=30)
    try:
        with connection:
            yield connection
    finally:
        connection.close()


def _hash(raw: str) -> str:
    """HMAC токена. Без USER_DATA_KEY открытое API не работает: хранить токены без ключа нельзя."""
    key = users.derived_key(b"timora-developer-tokens")
    if not key:
        raise DeveloperError("Открытое API выключено: на сервере нет ключа шифрования.")
    return hmac.new(key, raw.encode("utf-8"), hashlib.sha256).hexdigest()


def _token(prefix: str) -> str:
    return prefix + secrets.token_urlsafe(32)


def normalize_scopes(values: Any) -> list[str]:
    if isinstance(values, str):
        values = re.split(r"[\s,]+", values)
    chosen = [str(v).strip().lower() for v in values or [] if str(v).strip()]
    unknown = [v for v in chosen if v not in SCOPES]
    if unknown:
        raise DeveloperError(f"Неизвестные разделы: {', '.join(unknown)}. Доступны: {', '.join(SCOPES)}.")
    return [scope for scope in SCOPES if scope in chosen] or list(DEFAULT_SCOPES)


# ── Токены разработчиков ────────────────────────────────────────────────────

def issue(name: str, owner: str = "", issued_by: int = 0) -> dict[str, Any]:
    """Новый токен. Возвращает и сам токен — он больше нигде не хранится и показывается один раз."""
    name = " ".join((name or "").split())[:NAME_MAX]
    owner = " ".join((owner or "").split())[:OWNER_MAX]
    if len(name) < 2:
        raise DeveloperError("Укажите название проекта — его увидят студенты, когда будут давать доступ.")
    raw = _token(DEV_PREFIX)
    with _db() as db:
        for _ in range(5):
            token_id = secrets.token_hex(3)
            if not db.execute("SELECT 1 FROM dev_tokens WHERE id=?", (token_id,)).fetchone():
                break
        db.execute(
            "INSERT INTO dev_tokens(id, token_hash, prefix, name, owner, issued_by, issued_at) VALUES(?,?,?,?,?,?,?)",
            (token_id, _hash(raw), raw[:10], name, field_crypto.seal(owner) or "", int(issued_by or 0), time.time()))
    log.info("developer: выдан токен %s (%s)", token_id, name)
    return {"id": token_id, "token": raw, "name": name, "owner": owner, "prefix": raw[:10]}


def _public_token(row: sqlite3.Row) -> dict[str, Any]:
    owner = field_crypto.open_(row["owner"]) if row["owner"] else ""
    return {"id": row["id"], "prefix": row["prefix"], "name": row["name"], "owner": owner or "",
            "issuedAt": row["issued_at"], "issuedBy": row["issued_by"], "revokedAt": row["revoked_at"],
            "lastUsedAt": row["last_used_at"], "uses": row["uses"]}


def tokens(include_revoked: bool = False) -> list[dict[str, Any]]:
    with _db() as db:
        rows = db.execute("SELECT * FROM dev_tokens" + ("" if include_revoked else " WHERE revoked_at IS NULL")
                          + " ORDER BY issued_at DESC").fetchall()
        grants = dict(db.execute("SELECT token_id, COUNT(*) FROM dev_grants WHERE revoked_at IS NULL "
                                 "GROUP BY token_id").fetchall())
    return [{**_public_token(row), "users": int(grants.get(row["id"], 0))} for row in rows]


def find(ref: str) -> Optional[dict[str, Any]]:
    """Токен по номеру (k7f3a9) или по началу самого токена (tmr_AbCd…), как его показывает /tokens."""
    ref = (ref or "").strip().lstrip("#№")
    if not ref:
        return None
    with _db() as db:
        row = db.execute("SELECT * FROM dev_tokens WHERE id=? OR prefix=?", (ref.lower(), ref[:10])).fetchone()
        if not row and ref.startswith(DEV_PREFIX):
            row = db.execute("SELECT * FROM dev_tokens WHERE token_hash=?", (_hash(ref),)).fetchone()
    return _public_token(row) if row else None


def revoke(ref: str, revoked_by: int = 0) -> Optional[dict[str, Any]]:
    """Отзыв токена: он и все согласия студентов, выданные его приложению, перестают работать сразу."""
    found = find(ref)
    if not found:
        return None
    now = time.time()
    with _db() as db:
        db.execute("UPDATE dev_tokens SET revoked_at=COALESCE(revoked_at, ?), revoked_by=COALESCE(revoked_by, ?) "
                   "WHERE id=?", (now, int(revoked_by or 0), found["id"]))
        ended = db.execute("UPDATE dev_grants SET revoked_at=? WHERE token_id=? AND revoked_at IS NULL",
                           (now, found["id"])).rowcount
        db.execute("UPDATE dev_connect SET status='denied' WHERE token_id=? AND status='pending'", (found["id"],))
    log.info("developer: токен %s отозван, согласий погашено: %d", found["id"], ended)
    return {**found, "revokedAt": found["revokedAt"] or now, "grantsRevoked": ended}


def authenticate(raw: str) -> Optional[dict[str, Any]]:
    """Действующий токен разработчика или None. Сверка — по HMAC; отозванные не проходят."""
    raw = (raw or "").strip()
    if not raw.startswith(DEV_PREFIX) or len(raw) > 100:
        return None
    try:
        digest = _hash(raw)
        with _db() as db:
            row = db.execute("SELECT id, name, revoked_at FROM dev_tokens WHERE token_hash=?", (digest,)).fetchone()
            if not row or row["revoked_at"]:
                return None
            db.execute("UPDATE dev_tokens SET uses=uses+1, last_used_at=? WHERE id=?", (time.time(), row["id"]))
    except (DeveloperError, sqlite3.Error):
        return None
    return {"id": row["id"], "name": row["name"]}


# ── «Войти через Timora»: согласие студента ─────────────────────────────────

def _user_code() -> str:
    letters = "".join(secrets.choice(USER_CODE_ALPHABET) for _ in range(8))
    return f"{letters[:4]}-{letters[4:]}"


def clean_user_code(code: str) -> str:
    letters = re.sub(r"[^A-Z0-9]", "", (code or "").upper())
    return f"{letters[:4]}-{letters[4:8]}" if len(letters) == 8 else ""


def connect_start(token: dict[str, Any], scopes: Any = None) -> dict[str, Any]:
    chosen = normalize_scopes(scopes)
    device = _token(DEVICE_PREFIX)
    now = time.time()
    with _db() as db:
        db.execute("DELETE FROM dev_connect WHERE expires_at < ?", (now - 3600,))
        for _ in range(5):
            code = _user_code()
            try:
                db.execute("INSERT INTO dev_connect(device_hash, user_code, token_id, scopes, created_at, expires_at) "
                           "VALUES(?,?,?,?,?,?)", (_hash(device), code, token["id"], ",".join(chosen), now,
                                                   now + CONNECT_TTL))
                break
            except sqlite3.IntegrityError:
                continue
        else:
            raise DeveloperError("Не удалось выдать код, попробуйте ещё раз.")
    return {"deviceCode": device, "userCode": code, "scopes": chosen, "expiresIn": CONNECT_TTL,
            "interval": POLL_INTERVAL}


def connect_info(code: str) -> Optional[dict[str, Any]]:
    """Что увидит студент на экране согласия: название приложения и запрошенные разделы."""
    code = clean_user_code(code)
    if not code:
        return None
    with _db() as db:
        row = db.execute("SELECT c.*, t.name, t.revoked_at AS token_revoked FROM dev_connect c "
                         "JOIN dev_tokens t ON t.id=c.token_id WHERE c.user_code=?", (code,)).fetchone()
    if not row or row["status"] != "pending" or row["expires_at"] < time.time() or row["token_revoked"]:
        return None
    scopes = [s for s in row["scopes"].split(",") if s]
    return {"code": code, "app": row["name"], "scopes": scopes,
            "scopeTitles": [SCOPES[s] for s in scopes if s in SCOPES],
            "expiresIn": max(0, int(row["expires_at"] - time.time()))}


def connect_decide(code: str, user_id: str, allow: bool) -> dict[str, Any]:
    """Студент подтвердил или отклонил код. user_id — его аккаунт Timora (любой способ входа)."""
    info = connect_info(code)
    if not info:
        raise DeveloperError("Код не найден или уже истёк — попросите приложение показать новый.")
    if not user_id:
        raise DeveloperError("Сначала войдите в Timora.")
    with _db() as db:
        changed = db.execute("UPDATE dev_connect SET status=?, user_id=?, decided_at=? WHERE user_code=? AND "
                             "status='pending'", ("approved" if allow else "denied", user_id if allow else None,
                                                  time.time(), info["code"])).rowcount
    if not changed:
        raise DeveloperError("Этот код уже использован.")
    log.info("developer: код %s %s", info["code"][:4] + "-****", "подтверждён" if allow else "отклонён")
    return {**info, "allowed": bool(allow)}


def connect_poll(token: dict[str, Any], device_code: str) -> dict[str, Any]:
    """Ответ приложению: pending | denied | expired | approved (+ токен студента — один раз)."""
    device_code = (device_code or "").strip()
    if not device_code.startswith(DEVICE_PREFIX):
        raise DeveloperError("Нужен deviceCode из /api/v1/connect/start.")
    now = time.time()
    with _db() as db:
        # BEGIN IMMEDIATE: согласие расходуется атомарно. Без него параллельные poll'ы одного
        # deviceCode успевают каждому увидеть status='approved' и выдать свой токен — у студента
        # оказывалось несколько живых грантов, и отзыв одного не гасил остальные.
        db.execute("BEGIN IMMEDIATE")
        row = db.execute("SELECT * FROM dev_connect WHERE device_hash=?", (_hash(device_code),)).fetchone()
        if not row or row["token_id"] != token["id"]:
            raise DeveloperError("Код не найден.")
        if row["status"] == "pending" and row["polled_at"] and now - row["polled_at"] < POLL_INTERVAL - 0.5:
            return {"status": "slow_down", "interval": POLL_INTERVAL}
        db.execute("UPDATE dev_connect SET polled_at=? WHERE device_hash=?", (now, row["device_hash"]))
        if row["status"] == "pending":
            return {"status": "expired"} if row["expires_at"] < now else {"status": "pending",
                                                                          "interval": POLL_INTERVAL}
        if row["status"] != "approved":
            return {"status": "denied" if row["status"] == "denied" else "used"}
        raw = _token(USER_PREFIX)
        grant_id = secrets.token_hex(4)
        db.execute("INSERT INTO dev_grants(id, token_hash, token_id, user_id, scopes, created_at) VALUES(?,?,?,?,?,?)",
                   (grant_id, _hash(raw), token["id"], row["user_id"], row["scopes"], now))
        db.execute("UPDATE dev_connect SET status='used' WHERE device_hash=?", (row["device_hash"],))
    return {"status": "approved", "userToken": raw, "scopes": [s for s in row["scopes"].split(",") if s]}


def grant(token: dict[str, Any], raw: str) -> Optional[dict[str, Any]]:
    """Согласие студента для этого приложения: {'id', 'userId', 'scopes'} или None."""
    raw = (raw or "").strip()
    if not raw.startswith(USER_PREFIX) or len(raw) > 100:
        return None
    try:
        with _db() as db:
            row = db.execute("SELECT g.*, t.revoked_at AS token_revoked FROM dev_grants g JOIN dev_tokens t "
                             "ON t.id=g.token_id WHERE g.token_hash=?", (_hash(raw),)).fetchone()
            if not row or row["revoked_at"] or row["token_revoked"] or row["token_id"] != token["id"]:
                return None
            db.execute("UPDATE dev_grants SET last_used_at=? WHERE id=?", (time.time(), row["id"]))
    except (DeveloperError, sqlite3.Error):
        return None
    return {"id": row["id"], "userId": row["user_id"], "scopes": [s for s in row["scopes"].split(",") if s]}


def disconnect(grant_id: str, user_id: str = "") -> bool:
    """Отзыв согласия: приложением (по своему токену студента) или самим студентом (по номеру из списка)."""
    with _db() as db:
        query = "UPDATE dev_grants SET revoked_at=? WHERE id=? AND revoked_at IS NULL"
        params: tuple = (time.time(), grant_id)
        if user_id:
            query += " AND user_id=?"
            params += (user_id,)
        return db.execute(query, params).rowcount > 0


def connections(user_id: str) -> list[dict[str, Any]]:
    """Приложения, которым студент дал доступ: для «Подключённых приложений» и /apps в боте."""
    if not user_id:
        return []
    with _db() as db:
        rows = db.execute("SELECT g.id, g.scopes, g.created_at, g.last_used_at, t.name FROM dev_grants g "
                          "JOIN dev_tokens t ON t.id=g.token_id WHERE g.user_id=? AND g.revoked_at IS NULL "
                          "AND t.revoked_at IS NULL ORDER BY g.created_at DESC", (user_id,)).fetchall()
    return [{"id": row["id"], "app": row["name"], "scopes": [s for s in row["scopes"].split(",") if s],
             "scopeTitles": [SCOPES[s] for s in row["scopes"].split(",") if s in SCOPES],
             "connectedAt": row["created_at"], "lastUsedAt": row["last_used_at"]} for row in rows]


def app_user_id(token_id: str, user_id: str) -> str:
    """Постоянный номер студента для одного приложения. У разных приложений он разный — сопоставить
    студентов между приложениями по нему нельзя."""
    key = users.derived_key(b"timora-developer-users") or b""
    return "u_" + hmac.new(key, f"{token_id}:{user_id}".encode(), hashlib.sha256).hexdigest()[:24]
