"""Бот ВК, данные запуска мини-приложения и VK ID."""

from __future__ import annotations

import asyncio
import base64
import hashlib
import hmac
import json
import logging
import os
import sqlite3
import time
from typing import Any, Optional
from urllib.parse import parse_qsl, urlencode

import httpx
import bot_i18n
import field_crypto
import sqlite_db

log = logging.getLogger("native-api.vk")

VK_API = "https://api.vk.com/method"
VK_API_VERSION = "5.199"

_STATE: dict[str, Any] = {"db_path": "", "poll_task": None, "group_name": ""}


def app_id() -> str:
    return os.environ.get("VK_APP_ID", "").strip()


def app_secret() -> str:
    return os.environ.get("VK_APP_SECRET", "").strip()


def service_key() -> str:
    return os.environ.get("VK_SERVICE_KEY", "").strip()


def client_secret() -> str:
    return os.environ.get("VK_CLIENT_SECRET", "").strip()


def group_token() -> str:
    return os.environ.get("VK_GROUP_TOKEN", "").strip()


def group_id() -> str:
    return os.environ.get("VK_GROUP_ID", "").strip()


def redirect_uri() -> str:
    """Адрес возврата VK ID. Задаётся сервером, а не клиентом."""
    configured = os.environ.get("VK_REDIRECT_URI", "").strip()
    return configured or (f"vk{app_id()}://vk.com/blank.html" if app_id() else "")


def mini_app_url() -> str:
    return os.environ.get("VK_MINIAPP_URL", f"https://vk.com/app{app_id()}" if app_id() else "")


def group_url() -> str:
    return os.environ.get("VK_GROUP_URL", f"https://vk.com/club{group_id()}" if group_id() else "")


def mini_app_enabled() -> bool:
    return bool(app_secret())


def bot_enabled() -> bool:
    return bool(group_token() and group_id())


# ── Хранилище (та же БД, отдельная таблица) ─────────────────────────────────

def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS vk_links(
                device_id    TEXT PRIMARY KEY,
                code         TEXT,
                code_expires REAL,
                vk_user_id   INTEGER,
                vk_name      TEXT,
                subscribed   INTEGER DEFAULT 0,
                checked_at   REAL DEFAULT 0,
                linked_at    REAL
            )
            """
        )
        connection.execute("CREATE INDEX IF NOT EXISTS idx_vk_code ON vk_links(code)")
        connection.execute("CREATE INDEX IF NOT EXISTS idx_vk_user ON vk_links(vk_user_id)")
        # A colliding pending code cannot prove which device the user intended.
        connection.execute("UPDATE vk_links SET code=NULL, code_expires=0 WHERE code IN "
                           "(SELECT code FROM vk_links WHERE code IS NOT NULL GROUP BY code HAVING COUNT(*)>1)")
        connection.execute("CREATE UNIQUE INDEX IF NOT EXISTS idx_vk_unique_code ON vk_links(code) WHERE code IS NOT NULL")
        connection.execute("CREATE TABLE IF NOT EXISTS vk_prefs(vk_user_id INTEGER PRIMARY KEY, study_group TEXT)")
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path") or ""
    if not path:
        return None
    try:
        connection = sqlite_db.connect(path, timeout=10, row=False)
        connection.execute("PRAGMA journal_mode=WAL")
        return connection
    except Exception as error:
        log.warning("vk: db unavailable: %r", error)
        return None


_FIELDS = ("device_id", "code", "code_expires", "vk_user_id", "vk_name", "subscribed", "checked_at", "linked_at")


def _fetch(column: str, value: Any) -> Optional[dict[str, Any]]:
    connection = _connection()
    if not connection:
        return None
    try:
        row = connection.execute(
            f"SELECT {', '.join(_FIELDS)} FROM vk_links WHERE {column}=?", (value,)
        ).fetchone()
        return dict(zip(_FIELDS, row)) if row else None
    except Exception:
        return None
    finally:
        connection.close()


def _save(record: dict[str, Any]) -> None:
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            """
            INSERT INTO vk_links(device_id, code, code_expires, vk_user_id, vk_name, subscribed, checked_at, linked_at)
            VALUES(:device_id, :code, :code_expires, :vk_user_id, :vk_name, :subscribed, :checked_at, :linked_at)
            ON CONFLICT(device_id) DO UPDATE SET
                code=excluded.code, code_expires=excluded.code_expires,
                vk_user_id=excluded.vk_user_id, vk_name=excluded.vk_name,
                subscribed=excluded.subscribed, checked_at=excluded.checked_at, linked_at=excluded.linked_at
            """,
            {
                "device_id": record["device_id"],
                "code": record.get("code"),
                "code_expires": record.get("code_expires") or 0,
                "vk_user_id": record.get("vk_user_id"),
                "vk_name": field_crypto.seal(record.get("vk_name") or ""),
                "subscribed": 1 if record.get("subscribed") else 0,
                "checked_at": record.get("checked_at") or 0,
                "linked_at": record.get("linked_at"),
            },
        )
        connection.commit()
    except Exception as error:
        log.warning("vk: save failed: %r", error)
    finally:
        connection.close()


def _delete(device_id: str) -> None:
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("DELETE FROM vk_links WHERE device_id=?", (device_id,))
        connection.commit()
    finally:
        connection.close()


def saved_group(vk_user_id: int) -> str:
    connection = _connection()
    if not connection:
        return ""
    try:
        row = connection.execute("SELECT study_group FROM vk_prefs WHERE vk_user_id=?", (vk_user_id,)).fetchone()
        return (row[0] if row else "") or ""
    except Exception:
        return ""
    finally:
        connection.close()


def save_group(vk_user_id: int, group: str) -> None:
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            "INSERT INTO vk_prefs(vk_user_id, study_group) VALUES(?,?) "
            "ON CONFLICT(vk_user_id) DO UPDATE SET study_group=excluded.study_group",
            (vk_user_id, (group or "").strip().upper()),
        )
        connection.commit()
    finally:
        connection.close()


# ── VK API ──────────────────────────────────────────────────────────────────

async def call(method: str, params: dict[str, Any], token: str = "") -> tuple[Optional[Any], Optional[str]]:
    access_token = token or service_key() or group_token()
    if not access_token:
        return None, "vk token is not configured"
    params = bot_i18n.vk_params(method, params)      # сообщение и кнопки — на языке получателя
    payload = {**params, "access_token": access_token, "v": VK_API_VERSION}
    try:
        async with httpx.AsyncClient(timeout=httpx.Timeout(8, connect=3)) as client:
            response = await client.post(f"{VK_API}/{method}", data=payload)
        response.raise_for_status()
        data = response.json()
    except Exception as error:
        log.warning("vk: %s failed (%s)", method, type(error).__name__)
        return None, "VK временно недоступен"
    if "error" in data:
        message = data["error"].get("error_msg", "unknown error")
        log.warning("vk: %s rejected: %s", method, message)
        return None, message
    return data.get("response"), None


async def is_member(user_id: int) -> Optional[bool]:
    """True — подписан на сообщество, False — нет, None — проверить не удалось."""
    if not user_id or not group_id():
        return None
    # Список участников закрытого сообщества виден ТОЛЬКО его собственному токену:
    # сервисный ключ получает «Access to group denied» (error_code 203). Поэтому
    # проверяем подписку токеном сообщества, а сервисный оставляем запасным.
    result, error = await call(
        "groups.isMember",
        {"group_id": group_id(), "user_id": user_id},
        token=group_token(),
    )
    if result is None and group_token():
        result, error = await call("groups.isMember", {"group_id": group_id(), "user_id": user_id})
    if result is None:
        log.warning("vk: подписку проверить не удалось (%s)", error)
        return None
    if isinstance(result, dict):
        return bool(result.get("member"))
    return bool(result)


async def user_name(user_id: int) -> str:
    result, _ = await call("users.get", {"user_ids": user_id})
    if isinstance(result, list) and result:
        person = result[0]
        return " ".join(filter(None, [person.get("first_name"), person.get("last_name")]))
    return ""


# ── Mini App: проверка подписи launch-параметров ────────────────────────────

# ATH-5-01. Подписанные параметры запуска — то же удостоверение, что initData Telegram, и те же два окна
# (секунды; окружение может их изменить): LAUNCH_MAX_AGE — любой запрос, LAUNCH_STRICT_MAX_AGE — действия
# над данными других людей (mini_app.strict_launch). Подробнее — в telegram_link рядом с INIT_DATA_MAX_AGE.
LAUNCH_MAX_AGE = int(os.environ.get("VK_LAUNCH_MAX_AGE", "3600"))
LAUNCH_STRICT_MAX_AGE = int(os.environ.get("VK_LAUNCH_STRICT_MAX_AGE", "600"))


def verify_launch_params(query: str, max_age: Optional[int] = None) -> Optional[dict[str, Any]]:
    """Как check_launch_params, но без причины отказа: данные или None.

    Данные старше `max_age` секунд (по умолчанию LAUNCH_MAX_AGE) не принимаются.
    """
    return check_launch_params(query, max_age)[0]


def check_launch_params(query: str, max_age: Optional[int] = None) -> tuple[Optional[dict[str, Any]], str]:
    """Проверяет подпись VK Mini Apps (HMAC-SHA256 на защищённом ключе приложения).

    В подпись входят только параметры с префиксом `vk_`, отсортированные по имени.
    Без валидной подписи данным доверять нельзя — их легко подделать в браузере.
    Возвращает (данные, причина): «ok», «invalid» или «expired» (подпись верна, но устарела).
    """
    if not mini_app_enabled() or not query:
        return None, "invalid"
    try:
        pairs = parse_qsl(query.lstrip("?"), keep_blank_values=True, strict_parsing=True)
        params = dict(pairs)
        if len(params) != len(pairs):
            return None, "invalid"
    except Exception:
        return None, "invalid"

    sign = params.get("sign", "")
    vk_params = {key: value for key, value in params.items() if key.startswith("vk_")}
    if not sign or not sign.isascii() or not vk_params.get("vk_user_id"):
        return None, "invalid"

    check_string = urlencode(sorted(vk_params.items()))
    digest = hmac.new(app_secret().encode(), check_string.encode(), hashlib.sha256).digest()
    expected = base64.urlsafe_b64encode(digest).decode().rstrip("=")
    if not hmac.compare_digest(expected, sign):
        log.warning("vk: launch params с неверной подписью отклонены")
        return None, "invalid"

    try:
        timestamp = int(vk_params.get("vk_ts", "0"))
        age = time.time() - timestamp
        user_id = int(vk_params["vk_user_id"])
        if timestamp <= 0 or age > (LAUNCH_MAX_AGE if max_age is None else max_age) or age < -60 or user_id <= 0:
            log.warning("vk: launch params просрочены")
            return None, "expired"
    except ValueError:
        return None, "invalid"

    if vk_params.get("vk_app_id") != app_id():
        return None, "invalid"

    return {"id": user_id, "params": vk_params}, "ok"


async def link_from_mini_app(user_id: int, device_id: Optional[str] = None, *,
                             check_subscription: bool = True) -> dict[str, Any]:
    """Запуск мини-аппа = подтверждение личности, поэтому привязку делаем сразу."""
    existing = _fetch("vk_user_id", user_id) or {}
    key = device_id or existing.get("device_id") or f"vk:{user_id}"
    record = _fetch("device_id", key) or {"device_id": key}
    subscribed = (bool(existing.get("subscribed")) if existing.get("checked_at") else None)
    if check_subscription:
        subscribed = await is_member(user_id)
    name = existing.get("vk_name") or ""
    if not name:
        # A first launch may enrich the name, but VK failure must not delay login
        # for 30–60 seconds. Subsequent launches use the confirmed local record.
        try:
            name = await asyncio.wait_for(user_name(user_id), timeout=1.5)
        except (TimeoutError, httpx.HTTPError):
            name = ""
    record.update(
        {
            "device_id": key,
            "code": None,
            "code_expires": 0,
            "vk_user_id": user_id,
            "vk_name": name or existing.get("vk_name") or "",
            "subscribed": bool(subscribed),
            "checked_at": (time.time() if subscribed is not None else 0) if check_subscription
                          else existing.get("checked_at", 0),
            "linked_at": time.time(),
        }
    )
    _save(record)
    _link_profile(key, user_id, record.get("vk_name") or "")
    return _state_payload(record, subscribed)


def _state_payload(record: dict[str, Any], subscribed: Optional[bool]) -> dict[str, Any]:
    """Состояние привязки.

    Личность студента подтверждается кодом в боте или подписанным запуском мини-аппа —
    это и есть авторизация. Подписка на сообщество — дополнительное условие, и если ВК
    отказывается её проверять (у сообщества закрыт список участников — `groups.isMember`
    отвечает «Access to group denied»), блокировать вход нельзя: студент не может на это
    повлиять, а для него это выглядит как «ВКонтакте недоступен».
    """
    identity_confirmed = bool(record.get("vk_user_id"))
    # Подписка на сообщество необязательна (решение владельца 27.10.2026): хватает подтверждённой личности.
    state = "linked" if identity_confirmed else "unverifiable"
    return {
        "state": state,
        "linked": identity_confirmed,
        "subscribed": bool(subscribed),
        "name": record.get("vk_name") or "",
        "deviceId": record.get("device_id"),
        "group": group_url(),
        "groupUrl": group_url(),
        "detail": "Подписку проверить не удалось (сообщество скрывает список участников) — "
        "вход при этом работает"
        if subscribed is None else None,
    }


# ── Привязка из iOS-приложения ──────────────────────────────────────────────

CODE_TTL = int(os.environ.get("VK_LINK_TTL", "900"))
SUBSCRIPTION_RECHECK = int(os.environ.get("VK_SUBSCRIPTION_RECHECK", "60"))


async def start_link(device_id: str) -> dict[str, Any]:
    import secrets

    connection = _connection()
    if not connection:
        raise RuntimeError("VK link storage unavailable")
    try:
        for _ in range(10):
            code = secrets.token_hex(3).upper()
            try:
                connection.execute(
                    "INSERT INTO vk_links(device_id,code,code_expires) VALUES(?,?,?) "
                    "ON CONFLICT(device_id) DO UPDATE SET code=excluded.code, "
                    "code_expires=excluded.code_expires, checked_at=0",
                    (device_id, code, time.time() + CODE_TTL),
                )
                connection.commit()
                break
            except sqlite3.IntegrityError:
                connection.rollback()
        else:
            raise RuntimeError("VK link code unavailable")
    finally:
        connection.close()
    return {
        "code": code,
        "deepLink": f"https://vk.me/club{group_id()}" if group_id() else "",
        "miniAppUrl": mini_app_url(),
        "group": group_url(),
        "groupUrl": group_url(),
        "expiresIn": CODE_TTL,
    }


async def status(device_id: str) -> dict[str, Any]:
    record = _fetch("device_id", device_id)
    if not record or not record.get("vk_user_id"):
        pending = bool(record and record.get("code") and (record.get("code_expires") or 0) > time.time())
        return {
            "state": "pending" if pending else "notLinked",
            "linked": False,
            "subscribed": False,
            "name": "",
            "group": group_url(),
            "groupUrl": group_url(),
        }

    # Подписка необязательна (27.10.2026) — ВК здесь не спрашиваем, статус отвечает сразу.
    return _state_payload(record, bool(record.get("subscribed")))


def unlink(device_id: str) -> dict[str, Any]:
    _delete(device_id)
    return {"ok": True}


def _link_profile(device_id: str, user_id, name: str = "") -> None:
    """Записывает идентификатор соцсети в ОБЩИЙ профиль этого устройства.

    Без этого привязка живёт только в таблице ссылок, а профиль остаётся
    привязан лишь к device_id. Тогда приложение на телефоне и мини-апп видят
    РАЗНЫЕ профили (у них нет общего идентификатора) и данные не
    синхронизируются. Общий id позволяет `users.sync` слить записи в одну.
    """
    # Timora ID consumes this temporary proof against its signed Telegram profile.
    if (device_id or "").startswith("timora-id-vk-"):
        return
    if not device_id or not user_id:
        return
    try:
        import users  # локальный импорт: модуль ссылок не зависит от users при загрузке
        parts = (name or "").split(" ", 1)
        identity = {"device_id": device_id, "vk_user_id": int(user_id)}
        existing = users.profile(identity) or {}
        users.sync(
            identity,
            {
                "firstName": existing.get("firstName") or (parts[0] if parts and parts[0] else ""),
                "lastName": existing.get("lastName") or (parts[1] if len(parts) > 1 else ""),
            },
            include_secrets=False,
        )
    except Exception as error:
        log.warning("vk: профиль не синхронизирован: %r", error)


def find_by_code(code: str) -> Optional[dict[str, Any]]:
    record = _fetch("code", (code or "").strip().upper())
    if not record or (record.get("code_expires") or 0) < time.time():
        return None
    return record


def consume_code(code: str, user_id: int, *, allow_replay: bool = False) -> Optional[dict[str, Any]]:
    """Bind a confirmed VK identity and consume its code in one transaction.

    No external await is allowed between checking and consuming a code: two
    different VK users could otherwise link the same device concurrently.
    """
    import mini_link_receipts

    connection = _connection()
    if not connection or user_id <= 0:
        if connection:
            connection.close()
        return None
    try:
        connection.execute("BEGIN IMMEDIATE")
        row = connection.execute(
            f"SELECT {', '.join(_FIELDS)} FROM vk_links WHERE code=? AND code_expires>?",
            ((code or "").strip().upper(), time.time()),
        ).fetchone()
        if allow_replay:
            mini_link_receipts.prepare(connection)
        if not row:
            if not allow_replay:
                return None
            device = mini_link_receipts.find(connection, "vk", code, user_id)
            linked = connection.execute(
                f"SELECT {', '.join(_FIELDS)} FROM vk_links WHERE device_id=? AND vk_user_id=?", (device, user_id)
            ).fetchone() if device else None
            return dict(zip(_FIELDS, linked)) if linked else None
        record = dict(zip(_FIELDS, row))
        record.update(code=None, code_expires=0, vk_user_id=user_id, vk_name="",
                      subscribed=False, checked_at=0, linked_at=time.time())
        connection.execute(
            "UPDATE vk_links SET code=NULL,code_expires=0,vk_user_id=?,vk_name='',"
            "subscribed=0,checked_at=0,linked_at=? WHERE device_id=?",
            (user_id, record["linked_at"], record["device_id"]),
        )
        if allow_replay:
            mini_link_receipts.save(connection, "vk", code, user_id, record["device_id"])
        connection.commit()
        return record
    except Exception:
        connection.rollback()
        raise
    finally:
        connection.close()


# ── VK ID: обмен OAuth-кода на токен (client_secret только здесь) ───────────

async def exchange_code(code: str, code_verifier: str, redirect_uri: str, device_id: str = "",
                        state: str = "") -> dict[str, Any]:
    """Меняет код авторизации VK ID на access_token и возвращает профиль.

    PKCE: клиент присылает `code_verifier`, секрет приложения остаётся на сервере.
    """
    if not app_id() or not client_secret():
        raise RuntimeError("vk id is not configured")
    payload = {
        "grant_type": "authorization_code",
        "code": code,
        "code_verifier": code_verifier,
        "client_id": app_id(),
        "client_secret": client_secret(),
        "redirect_uri": redirect_uri,
        "device_id": device_id,
    }
    if state:
        payload["state"] = state
    try:
        async with httpx.AsyncClient(timeout=20) as client:
            response = await client.post("https://id.vk.com/oauth2/auth", data=payload)
            response.raise_for_status()
        data = response.json()
    except (httpx.HTTPError, ValueError) as error:
        raise RuntimeError("vk id request failed") from error

    if not isinstance(data, dict) or not data.get("access_token"):
        raise RuntimeError("vk id rejected the code")
    if state and not hmac.compare_digest(str(data.get("state") or "").encode(), state.encode()):
        raise RuntimeError("vk id returned a mismatched state")

    token = data["access_token"]
    try:
        user_id = int(data.get("user_id") or 0)
    except (TypeError, ValueError):
        raise RuntimeError("vk id returned an invalid user id") from None
    try:
        profile, _ = await asyncio.wait_for(call("users.get", {"user_ids": user_id or ""}, token=token), timeout=3)
    except (TimeoutError, RuntimeError, httpx.HTTPError):
        profile = None
    first = last = ""
    if isinstance(profile, list) and profile and isinstance(profile[0], dict):
        try:
            resolved_id = int(profile[0].get("id") or 0)
        except (TypeError, ValueError):
            resolved_id = 0
        if resolved_id > 0 and (not user_id or resolved_id == user_id):
            user_id = resolved_id
            first = profile[0].get("first_name") or ""
            last = profile[0].get("last_name") or ""
    if user_id <= 0:
        raise RuntimeError("vk id did not confirm the user")

    # Подписка на сообщество необязательна (27.10.2026): не проверяем её — вход быстрее, а сборки iOS из
    # App Store по subscriptionVerifiable=false не показывают «подпишитесь, чтобы привязка активировалась».
    return {
        "userId": user_id,
        "firstName": first,
        "lastName": last,
        "subscribed": False,
        "subscriptionVerifiable": False,
    }


# ── Бот сообщества (Bots Long Poll) ────────────────────────────────────────

WELCOME_TEXT = (
    "Timora — твой умный помощник в учёбе\n\n"
    "Расписание, оценки, посещаемость и дедлайны — всё, что нужно студенту, в одном приложении.\n\n"
    "📅 Расписание — занятия, замены и напоминания\n"
    "⭐ Оценки и учёба — средний балл, предметы, дедлайны\n"
    "✅ Посещаемость и заметки — отметка на паре, кабинет старосты, личные заметки\n"
    "📍 Карта студента — корпуса, общежития, военкомат\n"
    "📄 Справки и сервисы — заказ документов онлайн\n\n"
    "Нажмите «Открыть Timora» — привязка произойдёт автоматически."
)


def _keyboard(extra_link: bool = True, cabinet: bool = False, editor: Optional[bool] = None) -> str:
    """cabinet — кабинет посещаемости (СибГУТИ); editor — «✏️ Изменить расписание» (староста любого вуза)."""
    editor = cabinet if editor is None else editor
    buttons: list[list[dict[str, Any]]] = []
    if mini_app_url():
        buttons.append([{"action": {"type": "open_link", "link": mini_app_url(), "label": "🚀 Открыть Timora"}}])
    from bot_keyboard import CHAT_OPEN

    buttons.append([{"action": {"type": "text", "label": CHAT_OPEN}, "color": "primary"}])
    if mini_app_url():
        if cabinet:
            # Старосте — сразу в его кабинет (мини-апп читает #starosta).
            buttons.append([{"action": {"type": "open_link", "link": f"{mini_app_url()}#starosta",
                                        "label": "📋 Кабинет старосты"}}])
        if editor:
            # И прямо к добавлению пары: расписание меняется, а сайт вуза обновляется позже.
            buttons.append([{"action": {"type": "open_link", "link": f"{mini_app_url()}#lessons",
                                        "label": "✏️ Изменить расписание"}}])
    if extra_link and group_url():
        buttons.append([{"action": {"type": "open_link", "link": group_url(), "label": "📣 Сообщество"}}])
    buttons.append(
        [
            {"action": {"type": "text", "label": "🔗 Привязка", "payload": json.dumps({"cmd": "link"})}, "color": "secondary"},
            {"action": {"type": "text", "label": "🗑 Отвязать", "payload": json.dumps({"cmd": "unlink"})}, "color": "negative"},
        ]
    )
    return json.dumps({"one_time": False, "inline": False, "buttons": buttons}, ensure_ascii=False)


async def send(peer_id: int, text: str, keyboard: Optional[str] = None) -> bool:
    params: dict[str, Any] = {
        "peer_id": peer_id,
        "message": text,
        "random_id": int(time.time() * 1000) % 2_000_000_000,
        "dont_parse_links": 0,
        "disable_mentions": 1,       # @all и @id из чужих названий никого не пингуют
    }
    if keyboard:
        params["keyboard"] = keyboard
    result, _ = await call("messages.send", params, token=group_token())
    return result is not None


_CODE_ATTEMPTS: dict[int, list] = {}


def _code_attempt_ok(user_id: int) -> bool:
    """Ограничивает перебор кодов привязки: 10 попыток в час на пользователя."""
    now = time.time()
    attempts = _CODE_ATTEMPTS.setdefault(user_id, [])
    while attempts and attempts[0] < now - 3600:
        attempts.pop(0)
    if len(attempts) >= 10:
        return False
    attempts.append(now)
    return True


async def _handle_message(message: dict[str, Any]) -> None:
    peer_id = message.get("peer_id") or message.get("from_id")
    user_id = int(message.get("from_id") or 0)
    text = (message.get("text") or "").strip()
    if not peer_id:
        return
    import spam_guard          # флуд: лишние сообщения пропускаем, в личке один раз предупреждаем

    in_chat = int(peer_id) >= 2_000_000_000
    allowed, warn = spam_guard.check("vk", int(peer_id) if in_chat else user_id, chat=in_chat)
    if not allowed:
        if warn and not in_chat and user_id > 0:
            await send(peer_id, spam_guard.WARNING)
        return
    if int(peer_id) >= 2_000_000_000:
        # Беседа: отдельный модуль, личные команды (коды привязки, отвязка) здесь не работают.
        import vk_group_chats

        await vk_group_chats.handle_message(message)
        return
    if user_id <= 0:
        return

    payload = {}
    try:
        payload = json.loads(message.get("payload") or "{}")
    except Exception:
        payload = {}
    command = (payload.get("cmd") or payload.get("command")) if isinstance(payload, dict) else ""
    import bot_keyboard

    if command == "start" or text.casefold() in ("/start", "начать", "старт"):
        await bot_keyboard.close_chat(user_id, "vk")
        await send(peer_id, WELCOME_TEXT, _keyboard(cabinet=_is_leader(peer_id), editor=_is_editor(peer_id)))
        return

    if command == "unlink" or text.lower() in ("отвязать", "🗑 отвязать", "/unlink"):
        await bot_keyboard.close_chat(user_id, "vk")
        record = _fetch("vk_user_id", user_id)
        if record:
            _delete(record["device_id"])
            await send(peer_id, "🗑 Привязка удалена. Чтобы подключить снова — откройте мини-апп.", _keyboard())
        else:
            await send(peer_id, "Привязки нет.", _keyboard())
        return

    if command == "link" or text.lower() in ("привязка", "🔗 привязка", "/link"):
        await bot_keyboard.close_chat(user_id, "vk")
        record = _fetch("vk_user_id", user_id)
        if record and record.get("subscribed"):
            await send(peer_id, "✅ ВКонтакте уже привязан к Timora.", _keyboard())
        else:
            await send(
                peer_id,
                "Как привязать аккаунт:\n"
                "• Проще всего — «Открыть Timora»: привязка пройдёт сама.\n"
                "• Из приложения: Профиль → ВКонтакте → скопируйте код и пришлите его сюда сообщением.\n\n"
                "Подписка на сообщество необязательна.",
                _keyboard(),
            )
        return

    # Код привязки из приложения (6 символов).
    candidate = text.upper()
    if len(candidate) == 6 and candidate.isascii() and candidate.isalnum() and not await bot_keyboard.expects_vk_chat_input(user_id):
        if not _code_attempt_ok(user_id):
            await send(peer_id, "Слишком много попыток. Запросите новый код в приложении через час.", _keyboard())
            return
        record = consume_code(candidate, user_id)
        if record:
            await asyncio.to_thread(_link_profile, record["device_id"], user_id, "")
            _CODE_ATTEMPTS.pop(user_id, None)
            # Подписка на сообщество необязательна: привязка готова сразу.
            await send(peer_id, "✅ ВКонтакте подключён к Timora. Возвращайтесь в приложение.", _keyboard(False))
            return
        await send(peer_id, "Код не найден или истёк. Запросите новый в приложении.", _keyboard())
        return

    if await bot_keyboard.handle_vk_message(peer_id, user_id, text):
        return
    await bot_keyboard.close_chat(user_id, "vk")
    await send(peer_id, WELCOME_TEXT, _keyboard(cabinet=_is_leader(peer_id), editor=_is_editor(peer_id)))


def _is_editor(peer_id: int) -> bool:
    try:
        import roles

        return roles.is_editor_vk(peer_id)
    except Exception:
        return False


def _is_leader(peer_id: int) -> bool:
    try:
        import roles

        return roles.is_leader_vk(peer_id)
    except Exception:
        return False


async def _poll_loop() -> None:
    log.info("vk: bot polling started (group %s)", group_id())
    server = key = None
    ts = None
    while True:
        try:
            if not server:
                result, error = await call("groups.getLongPollServer", {"group_id": group_id()}, token=group_token())
                if not result:
                    log.warning("vk: long poll недоступен (%s). Включён ли Long Poll API у сообщества?", error)
                    await asyncio.sleep(15)
                    continue
                server, key, ts = result["server"], result["key"], result["ts"]

            async with httpx.AsyncClient(timeout=40) as client:
                response = await client.get(server, params={"act": "a_check", "key": key, "ts": ts, "wait": 25})
            data = response.json()

            if "failed" in data:
                # 1 — устарел ts, 2/3 — нужен новый ключ/сервер.
                if data["failed"] == 1:
                    ts = data.get("ts", ts)
                else:
                    server = key = ts = None
                continue

            ts = data.get("ts", ts)
            for update in data.get("updates", []):
                if update.get("type") != "message_new":
                    continue
                message = (update.get("object") or {}).get("message") or {}
                try:
                    await _handle_message(message)
                except Exception as error:
                    log.warning("vk: update failed: %r", error)
        except asyncio.CancelledError:
            raise
        except Exception as error:
            log.warning("vk: poll failed: %r", error)
            server = key = ts = None
            await asyncio.sleep(5)


async def _supervisor() -> None:
    """Страховка от «падения» бота внутри живого процесса (как в Telegram).

    systemd поднимает процесс целиком, но polling — asyncio-задача: если она умрёт,
    процесс останется жив, а бот молча замолчит. Раз в 15с проверяем и поднимаем.
    """
    log.info("vk: polling supervisor armed")
    while True:
        try:
            await asyncio.sleep(15)
            task = _STATE.get("poll_task")
            if task is not None and task.done():
                if task.cancelled():
                    return
                log.warning("vk: polling task died (%r) — restarting", task.exception())
                _STATE["poll_task"] = asyncio.create_task(_poll_loop())
        except asyncio.CancelledError:
            raise
        except Exception as error:
            log.warning("vk: supervisor error: %r", error)


def start_polling() -> None:
    if not bot_enabled():
        log.info("vk: VK_GROUP_TOKEN/VK_GROUP_ID не заданы — бот выключен")
        return
    if _STATE.get("supervisor_task"):
        return
    _STATE["poll_task"] = asyncio.create_task(_poll_loop())
    _STATE["supervisor_task"] = asyncio.create_task(_supervisor())


async def stop_polling() -> None:
    """Чистая остановка при рестарте: гасим long-poll до выхода процесса."""
    for key in ("supervisor_task", "poll_task"):
        task = _STATE.get(key)
        _STATE[key] = None
        if task and not task.done():
            task.cancel()
            try:
                await task
            except BaseException:
                pass

def device_matches(device_id: str, user_id: int) -> bool:
    """Подтверждена ли привязка этого устройства к этому аккаунту.

    Нужна, чтобы по чужому id нельзя было прочитать или перезаписать профиль:
    сам по себе id не секрет, секретна именно связка «устройство ↔ аккаунт»,
    которая появляется только после подтверждения в боте или мини-аппе.
    """
    if not device_id or not user_id:
        return False
    record = _fetch("device_id", device_id)
    return bool(record and record.get("vk_user_id") == int(user_id))


def export_for(device_id, user_id) -> dict:
    """Данные привязки для выгрузки по запросу студента."""
    record = None
    if device_id:
        record = _fetch("device_id", device_id)
    if not record and user_id:
        record = _fetch("vk_user_id", user_id)
    if not record:
        return {}
    return {
        "linkedAt": record.get("linked_at"),
        "subscribed": bool(record.get("subscribed")),
        "userId": record.get("vk_user_id"),
    }
