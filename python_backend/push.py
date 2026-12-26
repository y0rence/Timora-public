"""Push-уведомления в iOS-приложение Timora (APNs).

Приложение при каждом запуске отдаёт серверу свой APNs-токен (`/api/push/register`),
даже если студент не включал уведомления: без явного разрешения iOS доставляет их
«тихо» — в Центр уведомлений, без баннера и звука (provisional authorization).

Рассылка на все устройства — команда /uved в боте (admin_bot.py), только для админов.

Ключ APNs (.p8, тип «Apple Push Notifications service») создаётся в developer.apple.com →
Keys. Настройки — в /etc/timora/timora.env:
  APNS_KEY_PATH  путь к .p8 (читаемый пользователем timora, chmod 600)
  APNS_KEY_ID    Key ID ключа
  APNS_TEAM_ID   команда (A395QHYXB3)
  APNS_TOPIC     bundle id приложения (ru.timora.ios)
Ключ App Store Connect (XMP5TQ9NRK) для APNs не подходит — Apple отвечает InvalidProviderToken.
"""

from __future__ import annotations

import asyncio
import base64
import json
import logging
import os
import re
import sqlite3
import time
from typing import Any, Optional
import sqlite_db

log = logging.getLogger("native-api.push")

HOSTS = {"production": "https://api.push.apple.com", "development": "https://api.sandbox.push.apple.com"}
TOKEN = re.compile(r"^[0-9a-f]{64,200}$")
MAX_TITLE, MAX_BODY = 100, 1000
CONCURRENCY = 20
JWT_TTL = 50 * 60                    # Apple принимает токен провайдера до часа; обновляем раньше
GRADE_CATEGORY = "grades"            # категория пуша об оценках: приложение открывает «Учёба»

_STATE: dict[str, Any] = {"db_path": "", "jwt": "", "jwt_at": 0.0, "key": None, "key_source": ""}


class PushError(Exception):
    """Ошибка, которую можно показать администратору как есть."""


class PushOwned(PushError):
    """Токен уже привязан к устройству с живой сессией: чужая привязка/удаление отклонены (AUTH2-03)."""


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.executescript(
            """
            CREATE TABLE IF NOT EXISTS push_devices(
                token TEXT PRIMARY KEY, platform TEXT NOT NULL DEFAULT 'ios',
                env TEXT NOT NULL DEFAULT 'production', institution TEXT NOT NULL DEFAULT '',
                study_group TEXT NOT NULL DEFAULT '', device_id TEXT NOT NULL DEFAULT '',
                schedule_changes INTEGER NOT NULL DEFAULT 0,
                created_at REAL NOT NULL, updated_at REAL NOT NULL);
            CREATE INDEX IF NOT EXISTS idx_push_devices_group ON push_devices(institution, study_group);
            """
        )
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path")
    if not path:
        return None
    connection = sqlite_db.connect(path, timeout=10)
    return connection


# ── Устройства ──────────────────────────────────────────────────────────────

def _owner_session_live(device_id: str) -> bool:
    """Жива ли сессия устройства-владельца токена (AUTH2-03).

    APNs-токен принадлежит устройству: перепривязать или удалить чужой живой токен нельзя,
    иначе любое вошедшее устройство молча отключало бы пуши другому студенту. После выхода
    (сессия отозвана, срок истёк или строк нет) токен свободно переезжает на новый номер
    устройства — тот же физический телефон при смене аккаунта. Таблица device_sessions
    лежит в той же базе; если её нет (пустое окружение теста) — владельца считаем живым
    нельзя, проверка просто не мешает регистрации.
    """
    if not device_id:
        return False
    connection = _connection()
    if not connection:
        return False
    try:
        row = connection.execute(
            "SELECT 1 FROM device_sessions WHERE device_id=? AND revoked=0 AND expires_at>? LIMIT 1",
            (device_id, time.time()),
        ).fetchone()
        return bool(row)
    except sqlite3.Error:
        return False
    finally:
        connection.close()


def register(token: str, *, env: str = "production", institution: str = "", group: str = "",
             device_id: str = "", schedule_changes: bool = False) -> None:
    token = (token or "").strip().lower()
    if not TOKEN.match(token):
        raise PushError("Неверный токен устройства")
    env = env if env in HOSTS else "production"
    now = time.time()
    connection = _connection()
    if not connection:
        raise PushError("Уведомления временно недоступны")
    try:
        existing = connection.execute("SELECT device_id FROM push_devices WHERE token=?", (token,)).fetchone()
        owner = (existing["device_id"] if existing else "") or ""
        if owner[:80] != (device_id or "")[:80] and _owner_session_live(owner):
            raise PushOwned("Токен уведомлений уже привязан к другому устройству")
        connection.execute(
            """INSERT INTO push_devices(token, platform, env, institution, study_group, device_id,
                                        schedule_changes, created_at, updated_at)
               VALUES(?, 'ios', ?, ?, ?, ?, ?, ?, ?)
               ON CONFLICT(token) DO UPDATE SET env=excluded.env, institution=excluded.institution,
                   study_group=excluded.study_group, device_id=excluded.device_id,
                   schedule_changes=excluded.schedule_changes, updated_at=excluded.updated_at""",
            (token, env, (institution or "")[:40], (group or "")[:60], (device_id or "")[:80],
             1 if schedule_changes else 0, now, now))
        # Одно устройство — один токен: после переустановки старый токен больше не живёт.
        if device_id:
            connection.execute("DELETE FROM push_devices WHERE device_id=? AND token<>?", (device_id[:80], token))
        connection.commit()
    finally:
        connection.close()


def unregister(token: str, device_id: str = "") -> None:
    """Снимает регистрацию токена — только своего (AUTH2-03).

    Пуш-токен — секрет устройства: чужой живой токен удалять нельзя (студент перестал бы
    получать пуши). Пустой device_id (старые сборки без сессионного токена и строки без
    владельца) не проверяется: владельца у записи нет. Порядок клиента при выходе — отписка
    уходит одновременно со сменой номера устройства, поэтому проверяем владельца записи,
    а не совпадение с вызвавшим: своя сессия живёт, чужая живая — отказ.
    """
    connection = _connection()
    if not connection:
        return
    try:
        row = connection.execute("SELECT device_id FROM push_devices WHERE token=?",
                                 ((token or "").strip().lower(),)).fetchone()
        owner = (row["device_id"] if row else "") or ""
        if owner[:80] != (device_id or "")[:80] and _owner_session_live(owner):
            raise PushOwned("Токен уведомлений принадлежит другому устройству")
        connection.execute("DELETE FROM push_devices WHERE token=?", ((token or "").strip().lower(),))
        connection.commit()
    finally:
        connection.close()


def devices(*, institution: str = "", group: str = "", schedule_changes: bool = False) -> list[dict[str, str]]:
    connection = _connection()
    if not connection:
        return []
    try:
        sql, args = "SELECT token, env FROM push_devices WHERE platform='ios'", []
        if institution:
            sql, args = sql + " AND institution=?", args + [institution]
        if group:
            sql, args = sql + " AND lower(study_group)=lower(?)", args + [group]
        if schedule_changes:
            sql += " AND schedule_changes=1"
        return [dict(row) for row in connection.execute(sql, args)]
    finally:
        connection.close()


def user_devices(user_id: str) -> list[dict[str, str]]:
    """Устройства владельца аккаунта: push_devices.device_id привязан к человеку через user_devices
    (та же связь, по которой мини-апп узнаёт профиль устройства). Пуш об оценках идёт только
    своему человеку, как и сообщение бота."""
    connection = _connection()
    if not connection:
        return []
    try:
        return [dict(row) for row in connection.execute(
            "SELECT push_devices.token, push_devices.env FROM push_devices "
            "JOIN user_devices ON push_devices.device_id=user_devices.device_id "
            "WHERE user_devices.user_id=? AND push_devices.platform='ios' "
            "ORDER BY push_devices.token", (user_id,))]
    finally:
        connection.close()


def count() -> int:
    return len(devices())


def _forget(tokens: list[str]) -> None:
    if not tokens:
        return
    connection = _connection()
    if not connection:
        return
    try:
        connection.executemany("DELETE FROM push_devices WHERE token=?", [(t,) for t in tokens])
        connection.commit()
    finally:
        connection.close()


def _move(token: str, env: str) -> None:
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("UPDATE push_devices SET env=? WHERE token=?", (env, token))
        connection.commit()
    finally:
        connection.close()


# ── Ключ и токен провайдера ─────────────────────────────────────────────────

def configured() -> bool:
    return bool(os.environ.get("APNS_KEY_ID") and os.environ.get("APNS_TEAM_ID")
                and os.path.isfile(os.environ.get("APNS_KEY_PATH", "")))


def topic() -> str:
    return os.environ.get("APNS_TOPIC", "ru.timora.ios")


def _b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def _provider_token(force: bool = False) -> str:
    """JWT (ES256) для APNs. Apple не любит, когда его выпускают чаще раза в 20 минут."""
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature

    now = time.time()
    if not force and _STATE["jwt"] and now - _STATE["jwt_at"] < JWT_TTL:
        return _STATE["jwt"]
    path = os.environ.get("APNS_KEY_PATH", "")
    if _STATE["key"] is None or _STATE["key_source"] != path:
        with open(path, "rb") as file:
            _STATE["key"] = serialization.load_pem_private_key(file.read(), password=None)
        _STATE["key_source"] = path
    header = _b64(json.dumps({"alg": "ES256", "kid": os.environ["APNS_KEY_ID"]}).encode())
    claims = _b64(json.dumps({"iss": os.environ["APNS_TEAM_ID"], "iat": int(now)}).encode())
    signing = f"{header}.{claims}".encode()
    r, s = decode_dss_signature(_STATE["key"].sign(signing, ec.ECDSA(hashes.SHA256())))
    _STATE["jwt"] = f"{header}.{claims}.{_b64(r.to_bytes(32, 'big') + s.to_bytes(32, 'big'))}"
    _STATE["jwt_at"] = now
    return _STATE["jwt"]


# ── Отправка ────────────────────────────────────────────────────────────────

def payload(title: str, body: str, category: str = "") -> dict[str, Any]:
    alert: dict[str, str] = {"body": body}
    if title:
        alert["title"] = title
    aps: dict[str, Any] = {"alert": alert, "sound": "default"}
    if category:
        # Категория ведёт тап по пушу в нужный экран приложения (у оценок — «Учёба»).
        aps["category"] = category
    return {"aps": aps}


def split_message(text: str) -> tuple[str, str]:
    """«/uved» с несколькими строками: первая — заголовок, остальное — текст."""
    lines = [line.strip() for line in (text or "").strip().splitlines()]
    lines = [line for line in lines if line]
    if not lines:
        return "", ""
    if len(lines) == 1:
        return "Timora", lines[0][:MAX_BODY]
    return lines[0][:MAX_TITLE], "\n".join(lines[1:])[:MAX_BODY]


async def _send_one(client, token: str, env: str, body: bytes, result: dict[str, Any]) -> Optional[str]:
    """Возвращает среду APNs, в которую уведомление доставлено, или None."""
    refreshed = switched = False
    while True:
        headers = {"authorization": f"bearer {_provider_token()}", "apns-topic": topic(),
                   "apns-push-type": "alert", "apns-priority": "10",
                   "apns-expiration": str(int(time.time()) + 24 * 3600)}
        try:
            response = await client.post(f"{HOSTS[env]}/3/device/{token}", content=body, headers=headers)
        except Exception as error:      # noqa: BLE001 — один сбой сети не должен ронять рассылку
            _failed(result, type(error).__name__)
            return None
        if response.status_code == 200:
            result["sent"] += 1
            return env
        try:
            reason = str((response.json() or {}).get("reason", ""))
        except ValueError:
            reason = ""
        if reason == "ExpiredProviderToken" and not refreshed:
            _provider_token(force=True)
            refreshed = True
            continue
        if reason == "BadDeviceToken" and not switched:
            # Токен из другой среды: сборка из Xcode живёт в песочнице, TestFlight — в боевой.
            env, switched = ("development" if env == "production" else "production"), True
            continue
        if reason == "InvalidProviderToken":
            result["auth_error"] = True
        if response.status_code == 410 or reason in ("BadDeviceToken", "Unregistered", "DeviceTokenNotForTopic"):
            result["forget"].append(token)
        _failed(result, reason or f"HTTP {response.status_code}")
        return None


def _failed(result: dict[str, Any], reason: str) -> None:
    result["failed"] += 1
    result["errors"][reason] = result["errors"].get(reason, 0) + 1


async def send(targets: list[dict[str, str]], title: str, body: str, category: str = "") -> dict[str, Any]:
    """Одно уведомление на список устройств. Возвращает счётчики для отчёта."""
    if not configured():
        raise PushError("Ключ APNs не настроен на сервере (APNS_KEY_PATH, APNS_KEY_ID, APNS_TEAM_ID).")
    if not body:
        raise PushError("Пустой текст уведомления")
    import httpx

    data = json.dumps(payload(title, body, category), ensure_ascii=False).encode()
    if len(data) > 4096:
        raise PushError("Слишком длинное уведомление: APNs принимает до 4 КБ.")
    _provider_token()                  # битый ключ — ошибка сразу, а не на каждом устройстве
    result: dict[str, Any] = {"total": len(targets), "sent": 0, "failed": 0, "forget": [], "errors": {},
                              "auth_error": False}
    semaphore = asyncio.Semaphore(CONCURRENCY)
    moved: dict[str, str] = {}
    async with httpx.AsyncClient(http2=True, timeout=15) as client:
        async def one(target: dict[str, str]) -> None:
            async with semaphore:
                delivered = await _send_one(client, target["token"], target["env"], data, result)
                if delivered and delivered != target["env"]:
                    moved[target["token"]] = delivered
        await asyncio.gather(*(one(target) for target in targets))
    for token, env in moved.items():
        await asyncio.to_thread(_move, token, env)
    await asyncio.to_thread(_forget, result["forget"])
    result["removed"] = len(result.pop("forget"))
    log.info("push: отправлено %s из %s, ошибки %s", result["sent"], result["total"], result["errors"])
    return result


def watched_groups() -> set[tuple[str, str]]:
    """(вуз, группа), на изменения которых подписано хоть одно устройство."""
    connection = _connection()
    if not connection:
        return set()
    try:
        return {(row[0], row[1]) for row in connection.execute(
            "SELECT DISTINCT institution, study_group FROM push_devices "
            "WHERE schedule_changes=1 AND study_group<>'' AND institution<>''")}
    finally:
        connection.close()


async def notify_group(institution: str, group: str, title: str, body: str) -> Optional[dict[str, Any]]:
    """Пуш об изменениях расписания подписанным устройствам группы (из group_chats.run_changes)."""
    if not configured():
        return None
    targets = await asyncio.to_thread(devices, institution=institution, group=group, schedule_changes=True)
    return await send(targets, title, body) if targets else None


async def broadcast(title: str, body: str) -> dict[str, Any]:
    targets = await asyncio.to_thread(devices)
    return await send(targets, title, body)
