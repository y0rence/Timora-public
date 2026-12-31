"""Бот Telegram, запуск мини-приложения и привязка аккаунта."""

from __future__ import annotations

import asyncio
import base64
import hashlib
import hmac
import json
import logging
import os
import secrets
import sqlite3
import time
from typing import Any, Optional
from urllib.parse import parse_qsl

import httpx
from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
import bot_i18n
import runtime_config
import field_crypto
import sqlite_db

log = logging.getLogger("native-api.telegram")

TELEGRAM_API = "https://api.telegram.org"

# Канал, подписка на который обязательна для привязки.
CHANNEL = os.environ.get("TELEGRAM_CHANNEL", "@TimoraTable")
CHANNEL_URL = os.environ.get("TELEGRAM_CHANNEL_URL", "https://t.me/TimoraTable")
# Адрес мини-аппа (HTTPS обязателен для кнопок web_app).
MINIAPP_URL = os.environ.get("TELEGRAM_MINIAPP_URL", "https://timoratable.duckdns.org/app/")
# Timora AI — отдельный бот и мини-апп (сервер в Нидерландах). Из Timora ведём в бота: мини-апп Timora AI проверяет
# подпись Telegram токеном своего бота, поэтому открывать его надо из @Timora_ai; управление остаётся там.
TIMORA_AI_URL = os.environ.get("TIMORA_AI_URL", "https://t.me/Timora_ai?start=from_timora")
# Если задан, кнопка открывает мини-апп Timora AI прямо из бота Timora (Timora AI при этом должен принимать токен этого бота:
# tools/ai_accept_timora_token.sh). Не задан — ведём в чат с ботом Timora AI.
TIMORA_AI_WEBAPP_URL = os.environ.get("TIMORA_AI_WEBAPP_URL", "").strip()
# Баннер для приветствия. Если файла нет — бот отправит только текст.
BANNER_PATH = os.environ.get("TELEGRAM_BANNER", "/opt/timora/assets/banner.png")
# Время жизни одноразового кода, секунды.
CODE_TTL = int(os.environ.get("TELEGRAM_LINK_TTL", "900"))
# Как часто перепроверять подписку у Telegram при опросе статуса, секунды.
# 60 секунд заставляли перепроверять подписку почти на каждом открытии, и
# состояние на секунду становилось «проверяем». Подписка меняется редко.
SUBSCRIPTION_RECHECK = int(os.environ.get("TELEGRAM_SUBSCRIPTION_RECHECK", "600"))
# ATH-5-01. Подписанные initData — удостоверение на ограниченный срок: утёкший блок (логи, история браузера,
# чужое устройство) принимается как вход студента, пока подпись считают свежей. Раньше окно было 24 часа —
# утечка давала сутки доступа от имени человека. Теперь два окна, секунды (окружение может их изменить):
# - INIT_DATA_MAX_AGE — любой запрос мини-аппа, по умолчанию час;
# - INIT_DATA_STRICT_MAX_AGE — действия, меняющие данные других людей (mini_app.strict_launch), по умолчанию
#   10 минут: для чтения расписания час — нормально, а отметку в журнале делает тот, кто только что открыл мини-апп.
# Мини-апп открыт часами, и это не должно ломаться: на ответ «init data expired» клиент один раз перезагружает
# страницу и получает от мессенджера свежие параметры запуска.
INIT_DATA_MAX_AGE = int(os.environ.get("TELEGRAM_INIT_DATA_MAX_AGE", "3600"))
INIT_DATA_STRICT_MAX_AGE = int(os.environ.get("TELEGRAM_INIT_DATA_STRICT_MAX_AGE", "600"))

_STATE: dict[str, Any] = {"db_path": "", "bot_username": "", "poll_task": None, "offset": 0}


def token() -> str:
    return os.environ.get("TELEGRAM_BOT_TOKEN", "").strip()


def enabled() -> bool:
    return bool(token())


# ── Хранилище ────────────────────────────────────────────────────────────────

def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    _ensure_schema()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path") or ""
    if not path:
        return None
    connection = None
    try:
        connection = sqlite_db.connect(path, timeout=10, row=False)
        connection.execute("PRAGMA journal_mode=WAL")
        return connection
    except Exception as error:  # pragma: no cover - защита от битой БД
        if connection is not None:
            connection.close()
        log.warning("telegram: db unavailable: %r", error)
        return None


def _ensure_schema() -> None:
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS telegram_links(
                device_id     TEXT PRIMARY KEY,
                code          TEXT,
                code_expires  REAL,
                tg_user_id    INTEGER,
                tg_username   TEXT,
                subscribed    INTEGER DEFAULT 0,
                checked_at    REAL DEFAULT 0,
                linked_at     REAL
            )
            """
        )
        connection.execute("CREATE INDEX IF NOT EXISTS idx_telegram_code ON telegram_links(code)")
        connection.execute("UPDATE telegram_links SET code=NULL, code_expires=0 WHERE code IN "
                           "(SELECT code FROM telegram_links WHERE code IS NOT NULL GROUP BY code HAVING COUNT(*)>1)")
        connection.execute("CREATE UNIQUE INDEX IF NOT EXISTS idx_telegram_pending_code "
                           "ON telegram_links(code) WHERE code IS NOT NULL")
        # Идентификаторы уже загруженных в Telegram файлов (баннер приветствия).
        connection.execute("CREATE TABLE IF NOT EXISTS telegram_cache(key TEXT PRIMARY KEY, value TEXT)")
        connection.commit()
    finally:
        connection.close()


def _row_to_dict(row: sqlite3.Row | tuple) -> dict[str, Any]:
    keys = ("device_id", "code", "code_expires", "tg_user_id", "tg_username", "subscribed", "checked_at", "linked_at")
    return dict(zip(keys, row))


def _fetch(where: str, value: Any) -> Optional[dict[str, Any]]:
    if where not in ("device_id", "code", "tg_user_id"):
        return None
    connection = _connection()
    if not connection:
        return None
    try:
        row = connection.execute(
            f"SELECT device_id, code, code_expires, tg_user_id, tg_username, subscribed, checked_at, linked_at "
            f"FROM telegram_links WHERE {where}=?",
            (value,),
        ).fetchone()
        return _row_to_dict(row) if row else None
    except Exception:
        return None
    finally:
        connection.close()


def _save(record: dict[str, Any], *, strict: bool = False) -> None:
    connection = _connection()
    if not connection:
        if strict:
            raise RuntimeError("telegram links database unavailable")
        return
    try:
        connection.execute(
            """
            INSERT INTO telegram_links(device_id, code, code_expires, tg_user_id, tg_username,
                                       subscribed, checked_at, linked_at)
            VALUES(:device_id, :code, :code_expires, :tg_user_id, :tg_username,
                   :subscribed, :checked_at, :linked_at)
            ON CONFLICT(device_id) DO UPDATE SET
                code=excluded.code,
                code_expires=excluded.code_expires,
                tg_user_id=excluded.tg_user_id,
                tg_username=excluded.tg_username,
                subscribed=excluded.subscribed,
                checked_at=excluded.checked_at,
                linked_at=excluded.linked_at
            """,
            {
                "device_id": record["device_id"],
                "code": record.get("code"),
                "code_expires": record.get("code_expires") or 0,
                "tg_user_id": record.get("tg_user_id"),
                "tg_username": field_crypto.seal(record.get("tg_username") or ""),
                "subscribed": 1 if record.get("subscribed") else 0,
                "checked_at": record.get("checked_at") or 0,
                "linked_at": record.get("linked_at"),
            },
        )
        connection.commit()
    except Exception as error:
        if strict:
            raise
        log.warning("telegram: save failed: %r", error)
    finally:
        connection.close()


def _delete(device_id: str) -> None:
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("DELETE FROM telegram_links WHERE device_id=?", (device_id,))
        connection.commit()
    finally:
        connection.close()


# ── Telegram Bot API ─────────────────────────────────────────────────────────

_HTTP: dict[str, Any] = {"client": None, "loop": None}


def http_client() -> httpx.AsyncClient:
    """Одно соединение с api.telegram.org на весь процесс.

    Раньше каждый вызов открывал новое соединение: TCP + TLS-рукопожатие стоили
    ~45 мс против ~14 мс по уже открытому (замер на сервере). Через этот клиент
    ходят ответы бота, рассылка расписания, отчёты статистики и админ-бот.
    Повтор (retries=1) — только если соединение не установилось: запрос тогда
    точно не дошёл, и сообщение не задвоится."""
    loop = asyncio.get_running_loop()
    client = _HTTP.get("client")
    if client is None or client.is_closed or _HTTP.get("loop") is not loop:
        client = httpx.AsyncClient(
            timeout=20,
            limits=httpx.Limits(max_connections=32, max_keepalive_connections=16, keepalive_expiry=30),
            transport=httpx.AsyncHTTPTransport(retries=1),
        )
        _HTTP.update(client=client, loop=loop)
    return client


async def close_http() -> None:
    client = _HTTP.get("client")
    _HTTP.update(client=None, loop=None)
    if client is not None and not client.is_closed:
        await client.aclose()


MAX_RETRY_AFTER = 30


async def _call_raw(
    method: str,
    params: Optional[dict[str, Any]] = None,
    timeout: float | httpx.Timeout = 20,
) -> tuple[Optional[dict[str, Any]], Optional[str]]:
    """Возвращает (result, описание ошибки). Ошибка нужна, чтобы отличить
    «пользователь не подписан» от «бот не может проверить подписку»."""
    if not enabled():
        return None, "bot token is not configured"
    # Текст и кнопки — на языке получателя (bot_i18n): в личке — как у человека, в группах — по-русски.
    params = bot_i18n.telegram_params(method, params)
    url = f"{TELEGRAM_API}/bot{token()}/{method}"
    for attempt in range(2):
        try:
            response = await http_client().post(url, json=params or {}, timeout=timeout)
            payload = response.json()
        except Exception as error:
            log.warning("telegram: %s failed (%s)", method, type(error).__name__)
            return None, "Telegram temporarily unavailable"
        if payload.get("ok"):
            return payload.get("result"), None
        # 429: Telegram сам говорит, сколько подождать (рассылки, всплеск уведомлений). Короткую паузу
        # выдерживаем и повторяем один раз; длинную — нет, чтобы не держать очередь бота.
        retry_after = (payload.get("parameters") or {}).get("retry_after")
        if (payload.get("error_code") == 429 and attempt == 0 and isinstance(retry_after, int)
                and 0 < retry_after <= MAX_RETRY_AFTER):
            log.warning("telegram: %s — лимит Telegram, повтор через %s с", method, retry_after)
            await asyncio.sleep(retry_after)
            continue
        # Не логируем токен: httpx его в текст ошибки не кладёт, а url не печатаем.
        description = payload.get("description") or "unknown error"
        log.warning("telegram: %s rejected: %s", method, description)
        return None, description
    return None, "Telegram rate limit"


async def send_document(chat_id: int, file_name: str, data: bytes, caption: str = "") -> bool:
    """Файл в чат (выгрузка журнала посещаемости). True — Telegram принял файл."""
    if not enabled():
        return False
    try:
        response = await http_client().post(
            f"{TELEGRAM_API}/bot{token()}/sendDocument",
            data={"chat_id": str(chat_id), "caption": bot_i18n.t(caption, bot_i18n.for_chat("telegram", chat_id))[:1000]},
            files={"document": (file_name, data, "application/octet-stream")},
            timeout=60,
        )
        payload = response.json()
    except Exception as error:
        log.warning("telegram: sendDocument failed (%s)", type(error).__name__)
        return False
    if not payload.get("ok"):
        log.warning("telegram: sendDocument rejected: %s", payload.get("description") or "unknown error")
        return False
    return True


async def _call(method: str, params: Optional[dict[str, Any]] = None,
                timeout: float | httpx.Timeout = 20) -> Optional[dict[str, Any]]:
    result, _ = await _call_raw(method, params, timeout)
    return result


def cached_bot_username() -> str:
    """Имя бота без сетевого запроса: его запоминает запуск опроса Telegram."""
    return _STATE.get("bot_username") or ""


async def bot_username() -> str:
    if _STATE.get("bot_username"):
        return _STATE["bot_username"]
    result = await _call("getMe")
    username = (result or {}).get("username", "")
    if username:
        _STATE["bot_username"] = username
    return username


async def is_subscribed(user_id: int) -> Optional[bool]:
    """True — подписан, False — нет, None — проверить не удалось.

    None означает, что бот не может читать участников канала: чаще всего он не добавлен
    администратором в @TimoraTable. Тогда честнее показать «не смогли проверить»,
    чем обвинять студента в отсутствии подписки.
    """
    if not user_id:
        return None
    result, error = await _call_raw("getChatMember", {"chat_id": CHANNEL, "user_id": user_id})
    if result:
        if result.get("status") == "restricted":
            return result.get("is_member") is True
        return result.get("status") in ("creator", "administrator", "member")
    text = (error or "").lower()
    if "user not found" in text or "participant" in text:
        return False       # Telegram прямо говорит, что такого участника нет
    log.warning("telegram: подписку проверить не удалось (%s). Бот добавлен админом в %s?", error, CHANNEL)
    return None


async def send_message(chat_id: int, text: str, keyboard: Optional[list] = None) -> bool:
    params: dict[str, Any] = {
        "chat_id": chat_id,
        "text": text,
        "parse_mode": "HTML",
        "disable_web_page_preview": True,
    }
    if keyboard:
        params["reply_markup"] = json.dumps({"inline_keyboard": keyboard})
    return await _call("sendMessage", params) is not None


async def answer_callback(callback_id: str, text: str) -> None:
    await _call("answerCallbackQuery", {"callback_query_id": callback_id, "text": text, "show_alert": False})


# ── Публичный API для роутов ─────────────────────────────────────────────────

async def start_link(device_id: str) -> dict[str, Any]:
    """Выдаёт одноразовый код и deep link на бота."""
    code = await asyncio.to_thread(_issue_code, device_id)
    username = await bot_username()
    return {
        "code": code,
        "deepLink": f"https://t.me/{username}?start={code}" if username else "",
        "botUsername": username,
        "channel": CHANNEL,
        "channelUrl": CHANNEL_URL,
        "expiresIn": CODE_TTL,
    }


def _issue_code(device_id: str) -> str:
    connection = _connection()
    if connection is None:
        raise RuntimeError("telegram links database unavailable")
    try:
        for _ in range(8):
            code = secrets.token_hex(3).upper()
            try:
                with connection:
                    connection.execute(
                        "INSERT INTO telegram_links(device_id,code,code_expires) VALUES(?,?,?) "
                        "ON CONFLICT(device_id) DO UPDATE SET code=excluded.code,code_expires=excluded.code_expires",
                        (device_id, code, time.time() + CODE_TTL),
                    )
                return code
            except sqlite3.IntegrityError:
                continue
        raise RuntimeError("telegram link code temporarily unavailable")
    finally:
        connection.close()


async def status(device_id: str) -> dict[str, Any]:
    """Текущее состояние привязки.

    Подписка на канал необязательна (решение владельца 27.10.2026): привязка — это подтверждённая кодом личность.
    Поле subscribed остаётся для подсказки «новости в канале», вход оно не блокирует, и Telegram здесь не
    спрашиваем — раньше каждая проверка статуса могла ждать ответа getChatMember."""
    record = _fetch("device_id", device_id)
    if not record or not record.get("tg_user_id"):
        pending = bool(record and record.get("code") and (record.get("code_expires") or 0) > time.time())
        return {
            "state": "pending" if pending else "notLinked",
            "linked": False,
            "subscribed": False,
            "username": "",
            "channel": CHANNEL,
            "channelUrl": CHANNEL_URL,
        }

    return {
        "state": "linked",
        "linked": True,
        "subscribed": bool(record.get("subscribed")),
        "username": record.get("tg_username") or "",
        "channel": CHANNEL,
        "channelUrl": CHANNEL_URL,
    }


def unlink(device_id: str) -> dict[str, Any]:
    _delete(device_id)
    return {"ok": True}


# ── Обработка апдейтов бота (long polling, без вебхука и TLS) ────────────────

# Сколько неверных кодов подряд принимаем от одного пользователя.
_CODE_ATTEMPTS: dict[int, list] = {}
_MAX_CODE_ATTEMPTS = 10


def _code_attempt_ok(user_id: int) -> bool:
    """Ограничивает перебор кодов привязки: 10 неверных попыток в час."""
    now = time.time()
    attempts = _CODE_ATTEMPTS.setdefault(user_id, [])
    while attempts and attempts[0] < now - 3600:
        attempts.pop(0)
    if len(attempts) >= _MAX_CODE_ATTEMPTS:
        return False
    attempts.append(now)
    return True


async def _send_join(chat_id: int, code: str) -> None:
    """Ссылка-приглашение старосты: кнопка открывает мини-апп с уже вписанным кодом группы."""
    code = "".join(ch for ch in code if ch.isdigit())[:6]
    if len(code) != 6:
        await send_welcome(chat_id)
        return
    url = MINIAPP_URL + ("&" if "?" in MINIAPP_URL else "?") + f"join={code}"
    await send_message(chat_id, "👥 Староста приглашает вас в группу в Timora.\n\nНажмите кнопку, впишите ФИО — "
                       "и вы сразу подтверждённый студент группы: сможете отмечаться на парах и видеть "
                       "заметки старосты.", keyboard=[[{"text": "✅ Вступить в группу", "web_app": {"url": url}}]])


async def _handle_start(chat_id: int, user: dict[str, Any], code: str) -> None:
    if not _code_attempt_ok(int(user["id"])):
        await send_message(chat_id, "Слишком много попыток. Запросите новый код в приложении через час.")
        return
    user_id = int(user["id"])
    record = await asyncio.to_thread(consume_code, code, mini_user_id=user_id, mini_username=user.get("username") or "")
    if not record:
        await send_message(
            chat_id,
            "Код не найден или уже истёк.\nОткройте в Timora «Профиль → Telegram» и запросите новый код.",
        )
        return

    # Код подошёл — счётчик неудачных попыток обнуляем.
    _CODE_ATTEMPTS.pop(user_id, None)
    name = " ".join(x for x in [user.get("first_name"), user.get("last_name")] if x)
    await asyncio.to_thread(_link_profile, record["device_id"], user_id, name)
    _subscription_task(user_id)
    await send_message(chat_id, _linked_text(record.get("subscribed")), keyboard=_channel_offer(record.get("subscribed")))


def _linked_text(subscribed: Optional[bool]) -> str:
    """Привязка готова сразу — подписка на канал только предложение (необязательна с 27.10.2026)."""
    text = "✅ Telegram подключён к Timora. Возвращайтесь в приложение."
    if subscribed is not True:
        text += f"\n\nНовости и обновления Timora — в канале <b>{CHANNEL}</b>. Подписка по желанию."
    return text


def _channel_offer(subscribed: Optional[bool]) -> Optional[list]:
    return [[{"text": "Открыть канал", "url": CHANNEL_URL}]] if subscribed is not True and CHANNEL_URL else None


async def _handle_check(chat_id: int, user_id: int, callback_id: str) -> None:
    record = _fetch("tg_user_id", user_id)
    if not record:
        await answer_callback(callback_id, "Сначала откройте привязку в приложении Timora")
        return
    # Кнопка из старых сообщений: подписка больше не нужна, привязка уже работает.
    await answer_callback(callback_id, "Готово")
    subscribed = await is_subscribed(user_id)
    if subscribed is not None:
        _update_subscription(record["device_id"], user_id, subscribed)
    await send_message(chat_id, _linked_text(subscribed), keyboard=_channel_offer(subscribed))


async def _spam_ok(sender: dict[str, Any], chat: dict[str, Any]) -> bool:
    """Флуд (spam_guard.py): лишние сообщения бот пропускает молча, в личке один раз предупреждает."""
    import admin_bot
    import spam_guard

    if admin_bot.is_admin(sender["id"]):
        return True
    group = chat.get("type") in ("group", "supergroup")
    allowed, warn = spam_guard.check("telegram", chat.get("id") if group else sender["id"], chat=group)
    if not allowed and warn and not group and chat.get("id"):
        await send_message(chat["id"], spam_guard.WARNING)
    return allowed


async def _handle_update(update: dict[str, Any]) -> None:
    """Ответы в личке — на языке человека: language_code приходит в каждом сообщении (bot_i18n)."""
    message = update.get("message") or {}
    callback = update.get("callback_query") or {}
    sender = message.get("from") or callback.get("from") or {}
    chat = message.get("chat") or (callback.get("message") or {}).get("chat") or {}
    if sender.get("id") and not await _spam_ok(sender, chat):
        return
    if not sender.get("id") or chat.get("type") not in (None, "private"):
        await _handle_update_in(update)
        return
    token = bot_i18n.enter("telegram", sender["id"], sender.get("language_code"))
    try:
        await _handle_update_in(update)
    finally:
        bot_i18n.leave(token)


async def _handle_update_in(update: dict[str, Any]) -> None:
    message = update.get("message") or {}
    callback = update.get("callback_query") or {}

    # Посты из каналов-источников пересылаются в подключённые каналы (channel_relay.py).
    if update.get("channel_post"):
        import channel_relay

        await channel_relay.handle_channel_post(update["channel_post"])
        return

    # Групповые чаты обслуживает отдельный модуль: там нет привязки аккаунта,
    # приветствия и команд администратора — только подключение бота к чату.
    if update.get("my_chat_member"):
        import group_chats

        await group_chats.handle_my_chat_member(update["my_chat_member"])
        return
    if message and (message.get("chat") or {}).get("type") in ("group", "supergroup"):
        import group_chats

        await group_chats.handle_group_message(message)
        return
    if message and (message.get("chat") or {}).get("type") not in (None, "private"):
        return

    if message:
        text = (message.get("text") or "").strip()
        user = message.get("from") or {}
        chat_id = (message.get("chat") or {}).get("id")
        if not chat_id or not user.get("id"):
            return
        # Команды администратора (/static, /reklama) и шаги добавления баннера.
        import admin_bot

        if await admin_bot.handle_message(message):
            return
        if not text:
            return
        parts = text.split(maxsplit=1)
        command = parts[0].split("@", 1)[0].casefold()
        if command == "/start":
            argument = parts[1].strip() if len(parts) == 2 else ""
            if argument.startswith(("join-", "join_")):
                await _send_join(chat_id, argument[5:])
            elif argument.startswith("connect_"):
                import developer_bot    # «Войти через Timora» из стороннего приложения

                await developer_bot.handle_start(chat_id, user, argument[8:])
            elif argument:
                await _handle_start(chat_id, user, parts[1])
            else:
                await send_welcome(chat_id)
        elif command in ("/apps", "/приложения"):
            import developer_bot

            await developer_bot.handle_apps(chat_id, user)
        elif command == "/unlink":
            record = _fetch("tg_user_id", int(user["id"]))
            if record:
                _delete(record["device_id"])
                await send_message(chat_id, "🗑 Привязка удалена.", keyboard=[[{"text": "🚀 Открыть Timora", "web_app": {"url": MINIAPP_URL}}]])
            else:
                await send_message(chat_id, "Привязки нет.")
        elif command == "/status":
            record = _fetch("tg_user_id", int(user["id"]))
            if record:
                subscribed = await is_subscribed(int(user["id"]))
                await send_message(chat_id, "✅ Timora подключена.", keyboard=_channel_offer(subscribed))
            else:
                await send_message(chat_id, "Привязка не найдена. Откройте мини-апп — привязка пройдёт автоматически.",
                                   keyboard=[[{"text": "🚀 Открыть Timora", "web_app": {"url": MINIAPP_URL}}]])
        else:
            import bot_keyboard

            user_id = int(user["id"])
            if (len(text) == 6 and all(c in "0123456789abcdefABCDEF" for c in text)
                    and not await bot_keyboard.expects_chat_input(user_id)):
                await _handle_start(chat_id, user, text)
            elif not await bot_keyboard.handle_message(chat_id, user_id, text):
                await send_welcome(chat_id)
        return

    if callback:
        import admin_bot
        import roles_bot

        if await admin_bot.handle_callback(callback):
            return
        if await roles_bot.handle_callback(callback):     # старосты подтверждают одногруппников
            return
        import developer_bot

        if await developer_bot.handle_callback(callback):  # «Войти через Timora» и /apps
            return
        import bot_keyboard

        if await bot_keyboard.handle_callback(callback):  # «Включить» утреннюю рассылку из кнопок расписания
            return
        data = callback.get("data") or ""
        user = callback.get("from") or {}
        chat_id = ((callback.get("message") or {}).get("chat") or {}).get("id")
        if not chat_id or not user.get("id"):
            return
        if data == "check_subscription":
            await _handle_check(chat_id, int(user["id"]), callback.get("id", ""))
        elif data == "unlink":
            await _handle_unlink(chat_id, int(user["id"]), callback.get("id", ""))
        elif data == "link_help":
            await _handle_link_help(chat_id, int(user["id"]), callback.get("id", ""))
        elif data == "digest_off":
            # Кнопка под утренним расписанием. Импорт здесь: рассылка сама импортирует этот модуль.
            import schedule_digest

            current = schedule_digest.status("telegram", int(user["id"]))
            schedule_digest.save("telegram", int(user["id"]), False,
                                 current.get("institution", ""), current.get("group", ""))
            await answer_callback(callback.get("id", ""), "Рассылка выключена")
            await send_message(chat_id, "🔕 Больше не буду присылать расписание. Включить снова можно в профиле Timora.")


# Long polling: Telegram держит запрос открытым до POLL_SECONDS и отвечает сразу, как
# только придёт сообщение. Если за POLL_SECONDS + 10 ответа нет, соединение зависло —
# рвём его и тут же переспрашиваем. Раньше ждали 50 с и ещё 3–5 с стояли на паузе:
# за 3 дня 38 таких сбоев, и каждый раз бот почти минуту не видел сообщений.
POLL_SECONDS = 20
POLL_TIMEOUT = httpx.Timeout(POLL_SECONDS + 10, connect=5)
# Сколько апдейтов обрабатываем одновременно. Внутри одного чата — строго по очереди.
UPDATE_WORKERS = 32

_UPDATES: dict[str, Any] = {"tails": {}, "tasks": set(), "slots": None, "loop": None}


def _update_chat(update: dict[str, Any]) -> Any:
    """Чат, к которому относится апдейт: его сообщения обрабатываем по порядку."""
    for key in ("message", "my_chat_member"):
        chat = (update.get(key) or {}).get("chat") or {}
        if chat.get("id") is not None:
            return chat["id"]
    callback = update.get("callback_query") or {}
    chat = (callback.get("message") or {}).get("chat") or {}
    return chat.get("id") if chat.get("id") is not None else (callback.get("from") or {}).get("id")


def _update_slots() -> asyncio.Semaphore:
    loop = asyncio.get_running_loop()
    if _UPDATES["slots"] is None or _UPDATES["loop"] is not loop:
        _UPDATES.update(slots=asyncio.Semaphore(UPDATE_WORKERS), loop=loop, tails={})
    return _UPDATES["slots"]


async def _run_update(update: dict[str, Any], previous: Optional[asyncio.Task]) -> None:
    if previous is not None and not previous.done():
        await asyncio.wait([previous])       # тот же чат: ждём предыдущее сообщение, его ошибки не наши
    async with _update_slots():
        try:
            await _handle_update(update)
        except asyncio.CancelledError:
            raise
        except Exception as error:
            log.warning("telegram: update failed: %r", error)


def _dispatch(update: dict[str, Any]) -> asyncio.Task:
    """Апдейт — в отдельную задачу: медленный ответ одному человеку (проверка подписки,
    отчёт статистики) больше не задерживает остальных."""
    _update_slots()
    tails: dict[Any, asyncio.Task] = _UPDATES["tails"]
    chat = _update_chat(update)
    task = asyncio.create_task(_run_update(update, tails.get(chat)))
    tails[chat] = task
    _UPDATES["tasks"].add(task)

    def finished(done: asyncio.Task) -> None:
        _UPDATES["tasks"].discard(done)
        if tails.get(chat) is done:
            tails.pop(chat, None)

    task.add_done_callback(finished)
    return task


async def _finish_updates(timeout: float = 5) -> None:
    """При остановке даём начатым ответам дойти, остальное отменяем."""
    tasks = [t for t in _UPDATES["tasks"] if not t.done()]
    if tasks:
        _, pending = await asyncio.wait(tasks, timeout=timeout)
        for task in pending:
            task.cancel()
        if pending:
            await asyncio.gather(*pending, return_exceptions=True)
    _UPDATES["tasks"].clear()
    _UPDATES["tails"].clear()


async def _poll_loop() -> None:
    """Long polling: не требует публичного HTTPS и вебхука.

    Цикл устойчив: любые ошибки getUpdates ловятся и не роняют задачу, а стартовые
    вызовы обёрнуты, чтобы разовый сбой сети при запуске не убил polling. Если задача
    всё-таки умрёт по неожиданной причине — её поднимет `_supervisor`.
    """
    log.info("telegram: polling started (channel %s)", CHANNEL)
    try:
        # Снимаем возможный вебхук, иначе getUpdates возвращает 409.
        await _call("deleteWebhook", {"drop_pending_updates": False})
        await bot_username()
        await configure_bot_ui()
    except asyncio.CancelledError:
        raise
    except Exception as error:
        log.warning("telegram: init before polling failed: %r", error)
    failures = 0
    while True:
        try:
            result = await _call(
                "getUpdates",
                {"offset": _STATE["offset"], "timeout": POLL_SECONDS,
                 "allowed_updates": ["message", "callback_query", "my_chat_member", "channel_post"]},
                timeout=POLL_TIMEOUT,
            )
            if result is None:
                # Первый сбой — переспрашиваем сразу, дальше паузы 1, 2, 4, 5 с.
                failures += 1
                if failures > 1:
                    await asyncio.sleep(min(5, 2 ** (failures - 2)))
                continue
            failures = 0
            for update in result:
                _STATE["offset"] = int(update.get("update_id", 0)) + 1
                _dispatch(update)
        except asyncio.CancelledError:
            raise
        except Exception as error:
            log.warning("telegram: poll failed: %r", error)
            await asyncio.sleep(1)


async def _supervisor() -> None:
    """Страховка от «падения» бота внутри живого процесса.

    systemd поднимает процесс, если он падает целиком (Restart=always). Но polling —
    это asyncio-задача внутри процесса: если она умрёт, процесс останется жив, и бот
    молча перестанет отвечать. Супервайзер каждые 15с проверяет задачу и, если она
    завершилась не по отмене, поднимает её заново.
    """
    log.info("telegram: polling supervisor armed")
    while True:
        try:
            await asyncio.sleep(15)
            task = _STATE.get("poll_task")
            if task is not None and task.done():
                if task.cancelled():
                    return  # штатная остановка — выходим и мы
                exc = task.exception()
                log.warning("telegram: polling task died (%r) — restarting", exc)
                _STATE["poll_task"] = asyncio.create_task(_poll_loop())
        except asyncio.CancelledError:
            raise
        except Exception as error:
            log.warning("telegram: supervisor error: %r", error)


def start_polling() -> None:
    if not enabled():
        log.info("telegram: TELEGRAM_BOT_TOKEN не задан — привязка выключена")
        return
    if _STATE.get("supervisor_task"):
        return
    _STATE["poll_task"] = asyncio.create_task(_poll_loop())
    _STATE["supervisor_task"] = asyncio.create_task(_supervisor())


async def stop_polling() -> None:
    """Чистая остановка при рестарте: гасим polling до выхода процесса, чтобы новый
    процесс не поймал 409 Conflict на первом getUpdates."""
    for key in ("supervisor_task", "poll_task"):
        task = _STATE.get(key)
        _STATE[key] = None
        if task and not task.done():
            task.cancel()
            try:
                await task
            except BaseException:
                pass
    await _finish_updates()
    tasks = list(_SUBSCRIPTION_TASKS.values())
    for task in tasks:
        task.cancel()
    if tasks:
        await asyncio.gather(*tasks, return_exceptions=True)
    _SUBSCRIPTION_TASKS.clear()
    await close_http()

# ── Mini App: проверка initData и автопривязка ──────────────────────────────

# Telegram production key for third-party Mini App verification.
_WEBAPP_PUBLIC_KEY = Ed25519PublicKey.from_public_bytes(bytes.fromhex(
    "e7bf03a2fa4602af4580703d88dda5bb59f32ed8b02a56c187fe7d34caed242d"
))


def _verify_timora_id(data: dict[str, str]) -> bool:
    bot_id = os.environ.get("TIMORA_ID_TELEGRAM_BOT_ID", "")
    signature = data.get("signature", "")
    if not bot_id.isascii() or not bot_id.isdigit() or not signature:
        return False
    lines = "\n".join(f"{key}={value}" for key, value in sorted(data.items()) if key != "signature")
    message = f"{bot_id}:WebAppData\n{lines}".encode()
    try:
        decoded = base64.b64decode(signature + "=" * (-len(signature) % 4), altchars=b"-_", validate=True)
        _WEBAPP_PUBLIC_KEY.verify(decoded, message)
    except (InvalidSignature, ValueError):
        return False
    return True


def verify_init_data(init_data: str, max_age: Optional[int] = None) -> Optional[dict[str, Any]]:
    """Проверяет подпись Telegram WebApp initData и возвращает данные пользователя.

    Подпись считается по алгоритму Telegram: secret = HMAC_SHA256("WebAppData", bot_token),
    затем HMAC_SHA256(secret, data_check_string) сравнивается с полем hash.
    Без валидной подписи доверять данным нельзя — их легко подделать в браузере.
    Данные старше `max_age` секунд (по умолчанию INIT_DATA_MAX_AGE) не принимаются.
    """
    return check_init_data(init_data, max_age)[0]


def check_init_data(init_data: str, max_age: Optional[int] = None) -> tuple[Optional[dict[str, Any]], str]:
    """Как verify_init_data, но с причиной отказа: «ok», «invalid» или «expired».

    «expired» — подпись верна, но устарела: клиенту нужно обновить параметры запуска, а не «войти заново».
    """
    if not enabled() or not init_data:
        return None, "invalid"
    try:
        pairs = parse_qsl(init_data, keep_blank_values=True, strict_parsing=True)
        data = dict(pairs)
        if len(data) != len(pairs):
            return None, "invalid"
    except Exception:
        return None, "invalid"

    received_hash = data.pop("hash", "")
    if len(received_hash) != 64 or any(c not in "0123456789abcdef" for c in received_hash):
        return None, "invalid"

    check_string = "\n".join(f"{key}={data[key]}" for key in sorted(data))
    secret = hmac.new(b"WebAppData", token().encode(), hashlib.sha256).digest()
    expected = hmac.new(secret, check_string.encode(), hashlib.sha256).hexdigest()
    from_table = hmac.compare_digest(expected, received_hash)
    if not from_table and not _verify_timora_id(data):
        log.warning("telegram: initData с неверной подписью отклонена")
        return None, "invalid"

    # Мини-апп не должен принимать протухшие initData (защита от повторного использования).
    try:
        auth_date = int(data.get("auth_date", "0"))
        age = time.time() - auth_date
        window = INIT_DATA_MAX_AGE if max_age is None else max_age
        max_age = window if from_table else min(window, 15 * 60)
        max_future = 60 if from_table else 30
        if auth_date <= 0 or age > max_age or age < -max_future:
            log.warning("telegram: initData просрочена")
            return None, "expired"
    except ValueError:
        return None, "invalid"

    try:
        user = json.loads(data.get("user", "{}"))
    except Exception:
        return None, "invalid"
    if not isinstance(user, dict) or type(user.get("id")) is not int or user["id"] <= 0 or user.get("is_bot"):
        return None, "invalid"
    return user, "ok"


_SUBSCRIPTION_TASKS: dict[int, asyncio.Task] = {}


async def _refresh_subscription(user_id: int) -> Optional[bool]:
    """Обновляет только существующие привязки: удалённую запись не воскрешает."""
    try:
        subscribed = await is_subscribed(user_id)
        if subscribed is not None:
            connection = _connection()
            if connection:
                try:
                    connection.execute(
                        "UPDATE telegram_links SET subscribed=?, checked_at=? WHERE tg_user_id=?",
                        (int(subscribed), time.time(), user_id),
                    )
                    connection.commit()
                finally:
                    connection.close()
        return subscribed
    except Exception as error:
        log.warning("telegram: subscription refresh failed: %s", type(error).__name__)
        return None


def _subscription_task(user_id: int) -> asyncio.Task:
    task = _SUBSCRIPTION_TASKS.get(user_id)
    if task is None or task.done():
        task = asyncio.create_task(_refresh_subscription(user_id))
        _SUBSCRIPTION_TASKS[user_id] = task

        def finished(done: asyncio.Task) -> None:
            if _SUBSCRIPTION_TASKS.get(user_id) is done:
                _SUBSCRIPTION_TASKS.pop(user_id, None)

        task.add_done_callback(finished)
    return task


def _mini_link_payload(record: dict[str, Any], subscribed: Optional[bool], checking: bool = False) -> dict[str, Any]:
    """Состояние привязки для мини-аппа.

    Личность подтверждена подписью initData самим фактом открытия мини-аппа —
    это и есть привязка. Подписка на канал проверяется отдельно и может быть
    ещё не проверена (checking) или непроверяема (Telegram не ответил). Ни то,
    ни другое не должно выглядеть как «привязки нет»: раньше при каждой
    перезагрузке страницы состояние возвращалось «checkingSubscription»,
    и профиль показывал «Привязка недоступна», хотя запись на сервере была.
    Блокирует только явный отказ: подписки нет (subscribed is False).
    """
    identity_confirmed = bool(record.get("tg_user_id"))
    # Подписка на канал необязательна (27.10.2026): привязка — это подтверждённая личность.
    state = "linked" if identity_confirmed else "checkingSubscription" if checking else "unverifiable"
    return {
        "state": state,
        "linked": identity_confirmed,
        "subscribed": bool(subscribed),
        "username": record.get("tg_username") or "",
        "deviceId": record["device_id"],
        "channel": CHANNEL,
        "channelUrl": CHANNEL_URL,
        "detail": "Не удалось проверить подписку. Попробуйте ещё раз позже."
        if subscribed is None and not checking else None,
    }


async def refresh_mini_subscription(user_id: int) -> dict[str, Any]:
    record = _fetch("tg_user_id", user_id)
    if not record:
        return {"state": "notLinked", "linked": False}
    subscribed = await asyncio.shield(_subscription_task(user_id))
    # Пока шёл запрос, пользователь мог удалить привязку.
    record = _fetch("device_id", record["device_id"])
    if not record or record.get("tg_user_id") != user_id:
        return {"state": "notLinked", "linked": False}
    return _mini_link_payload(record, subscribed)


async def link_from_mini_app(
    user: dict[str, Any], device_id: Optional[str] = None, *, check_subscription: bool = True,
) -> dict[str, Any]:
    """Привязка прямо из мини-аппа: личность уже подтверждена подписью Telegram.

    Если передан device_id (код из iOS-приложения), привязка достаётся тому устройству —
    так открытие мини-аппа завершает привязку без ручного ввода кода.
    """
    user_id = int(user["id"])
    username = user.get("username") or ""
    target = device_id or _fetch("tg_user_id", user_id) or {}
    key = device_id or (target.get("device_id") if isinstance(target, dict) else None) or f"tg:{user_id}"

    record = _fetch("device_id", key) or {"device_id": key}
    if record.get("tg_user_id") != user_id:
        record["subscribed"] = False
        record["checked_at"] = 0
    record.update(
        {
            "device_id": key,
            "code": None,
            "code_expires": 0,
            "tg_user_id": user_id,
            "tg_username": username,
            "linked_at": record.get("linked_at") or time.time(),
        }
    )
    _save(record)

    if check_subscription:
        subscribed = await asyncio.shield(_subscription_task(user_id))
        return _mini_link_payload(record, subscribed)
    if time.time() - (record.get("checked_at") or 0) <= SUBSCRIPTION_RECHECK:
        return _mini_link_payload(record, bool(record.get("subscribed")))
    # Данные профиля и расписание доступны по initData: сеть Telegram не задерживает старт.
    _subscription_task(user_id)
    return _mini_link_payload(record, None, checking=True)


def _link_profile(device_id: str, user_id, name: str = "") -> None:
    """Записывает идентификатор соцсети в ОБЩИЙ профиль этого устройства.

    Без этого привязка живёт только в таблице ссылок, а профиль остаётся
    привязан лишь к device_id. Тогда приложение на телефоне и мини-апп видят
    РАЗНЫЕ профили (у них нет общего идентификатора) и данные не
    синхронизируются. Общий id позволяет `users.sync` слить записи в одну.
    """
    if not device_id or not user_id:
        return
    try:
        import users  # локальный импорт: модуль ссылок не зависит от users при загрузке
        parts = (name or "").split(" ", 1)
        users.sync(
            {"device_id": device_id, "tg_user_id": int(user_id)},
            {
                "firstName": parts[0] if parts and parts[0] else "",
                "lastName": parts[1] if len(parts) > 1 else "",
            },
        )
    except Exception as error:
        log.warning("telegram: профиль не синхронизирован: %r", error)


def find_by_code(code: str) -> Optional[dict[str, Any]]:
    """Ищет ожидающее устройство по одноразовому коду (для привязки из мини-аппа)."""
    record = _fetch("code", (code or "").strip().upper())
    if not record or (record.get("code_expires") or 0) < time.time():
        return None
    return record


def consume_code(code: str, *, mini_user_id: int | None = None, mini_username: str = "") -> Optional[dict[str, Any]]:
    """Claim a code, binding the authenticated mini-app identity in the same transaction."""
    import mini_link_receipts

    connection = _connection()
    if connection is None:
        return None
    columns = "device_id,code,code_expires,tg_user_id,tg_username,subscribed,checked_at,linked_at"
    try:
        connection.execute("BEGIN IMMEDIATE")
        row = connection.execute(
            f"SELECT {columns} FROM telegram_links WHERE code=? AND code_expires>?",
            ((code or "").strip().upper(), time.time()),
        ).fetchone()
        if mini_user_id is not None:
            mini_link_receipts.prepare(connection)
        if row is None:
            if mini_user_id is None:
                return None
            device = mini_link_receipts.find(connection, "telegram", code, mini_user_id)
            linked = connection.execute(
                f"SELECT {columns} FROM telegram_links WHERE device_id=? AND tg_user_id=?", (device, mini_user_id)
            ).fetchone() if device else None
            return _row_to_dict(linked) if linked else None
        record = _row_to_dict(row)
        if mini_user_id is None:
            connection.execute("UPDATE telegram_links SET code=NULL,code_expires=0 WHERE device_id=?", (row[0],))
        else:
            linked_at = time.time()
            connection.execute(
                "UPDATE telegram_links SET code=NULL,code_expires=0,tg_user_id=?,tg_username=?,"
                "subscribed=0,checked_at=0,linked_at=? WHERE device_id=?",
                (mini_user_id, field_crypto.seal(mini_username), linked_at, row[0]),
            )
            mini_link_receipts.save(connection, "telegram", code, mini_user_id, row[0])
            record.update(tg_user_id=mini_user_id, tg_username=mini_username,
                          subscribed=False, checked_at=0, linked_at=linked_at)
        connection.commit()
        record.update(code=None, code_expires=0)
        return record
    finally:
        connection.close()


def _update_subscription(device_id, user_id, subscribed):
    connection = _connection()
    if connection is None:
        return
    try:
        # A delayed network response cannot resurrect an unlinked/deleted account.
        connection.execute("UPDATE telegram_links SET subscribed=?,checked_at=? "
                           "WHERE device_id=? AND tg_user_id=?",
                           (bool(subscribed), time.time() if subscribed is not None else 0, device_id, user_id))
        connection.commit()
    finally:
        connection.close()


# ── Настройки группы для пользователя мини-аппа ─────────────────────────────

def saved_group(user_id: int) -> str:
    connection = _connection()
    if not connection:
        return ""
    try:
        connection.execute("CREATE TABLE IF NOT EXISTS telegram_prefs(tg_user_id INTEGER PRIMARY KEY, study_group TEXT)")
        row = connection.execute("SELECT study_group FROM telegram_prefs WHERE tg_user_id=?", (user_id,)).fetchone()
        return (row[0] if row else "") or ""
    except Exception:
        return ""
    finally:
        connection.close()


def save_group(user_id: int, group: str) -> None:
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("CREATE TABLE IF NOT EXISTS telegram_prefs(tg_user_id INTEGER PRIMARY KEY, study_group TEXT)")
        connection.execute(
            "INSERT INTO telegram_prefs(tg_user_id, study_group) VALUES(?,?) "
            "ON CONFLICT(tg_user_id) DO UPDATE SET study_group=excluded.study_group",
            (user_id, (group or "").strip().upper()),
        )
        connection.commit()
    finally:
        connection.close()

# ── Приветствие бота и мини-апп ─────────────────────────────────────────────

WELCOME_TEXT = (
    "<b>Timora — твой умный помощник в учёбе</b>\n\n"
    "Расписание, оценки, посещаемость и дедлайны — всё, что нужно студенту, в одном приложении.\n\n"
    "📅 <b>Расписание</b> — занятия, замены и напоминания\n"
    "⭐ <b>Оценки и учёба</b> — средний балл, предметы, дедлайны\n"
    "✅ <b>Посещаемость и заметки</b> — отметка на паре, кабинет старосты, личные заметки\n"
    "📍 <b>Карта студента</b> — корпуса, общежития, военкомат\n"
    "📄 <b>Справки и сервисы</b> — заказ документов онлайн\n\n"
    "Нажмите «Открыть Timora» — привязка Telegram произойдёт автоматически."
)


def ai_button_enabled() -> bool:
    """Кнопка «Открыть Timora AI» в /start. Администратор выключает её для всех командой /timoraai off."""
    return (runtime_config.get("TIMORA_AI_BUTTON", "on") or "on").strip().lower() not in ("off", "0", "false", "no")


def welcome_keyboard(cabinet: bool = False, editor: Optional[bool] = None) -> list:
    """Кнопки под приветствием /start. С 11.11.2026 «Кабинет старосты» и «Изменить расписание» здесь не показываем
    (староста открывает их из мини-аппа); параметры оставлены для совместимости вызовов."""
    from bot_keyboard import CHAT_OPEN

    rows = [[{"text": "🚀 Открыть Timora", "web_app": {"url": MINIAPP_URL}}],
            [{"text": CHAT_OPEN, "callback_data": "kb_chat_open"}]]
    if ai_button_enabled():
        rows.append([{"text": "✨ Открыть Timora AI",
                      **({"web_app": {"url": TIMORA_AI_WEBAPP_URL}} if TIMORA_AI_WEBAPP_URL else {"url": TIMORA_AI_URL})}])
    return rows + [
        [{"text": "📣 Канал Timora", "url": CHANNEL_URL}],
        [
            {"text": "🔗 Привязка", "callback_data": "link_help"},
            {"text": "🗑 Удалить привязку", "callback_data": "unlink"},
        ],
    ]


_BANNER: dict[str, Any] = {"signature": "", "file_id": "", "missing_logged": False}


def _banner_signature() -> str:
    """Размер и время изменения файла: заменили картинку — загрузим её заново."""
    try:
        stat = os.stat(BANNER_PATH)
    except OSError:
        return ""
    return f"{BANNER_PATH}:{stat.st_size}:{int(stat.st_mtime)}"


def _cache_get(key: str) -> str:
    connection = _connection()
    if not connection:
        return ""
    try:
        row = connection.execute("SELECT value FROM telegram_cache WHERE key=?", (key,)).fetchone()
        return (row[0] if row else "") or ""
    except sqlite3.Error:
        return ""
    finally:
        connection.close()


def _cache_set(key: str, value: str) -> None:
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("INSERT INTO telegram_cache(key, value) VALUES(?,?) "
                           "ON CONFLICT(key) DO UPDATE SET value=excluded.value", (key, value))
        connection.commit()
    except sqlite3.Error as error:
        log.warning("telegram: cache save failed: %r", error)
    finally:
        connection.close()


def _banner_file_id(signature: str) -> str:
    if _BANNER["signature"] != signature:
        stored = _cache_get("banner")
        saved_signature, _, file_id = stored.partition("|")
        _BANNER.update(signature=signature, file_id=file_id if saved_signature == signature else "")
    return _BANNER["file_id"]


def _remember_banner(signature: str, file_id: str) -> None:
    _BANNER.update(signature=signature, file_id=file_id)
    _cache_set("banner", f"{signature}|{file_id}" if file_id else "")


async def _upload_banner(chat_id: int, keyboard: list) -> Optional[str]:
    """Первая отправка баннера — загрузкой файла. Возвращает file_id из ответа Telegram."""
    def read() -> bytes:
        with open(BANNER_PATH, "rb") as banner:
            return banner.read()

    files = {"photo": ("banner.png", await asyncio.to_thread(read), "image/png")}
    data = bot_i18n.telegram_params("sendPhoto", {
        "chat_id": str(chat_id),
        "caption": WELCOME_TEXT,
        "parse_mode": "HTML",
        "reply_markup": json.dumps({"inline_keyboard": keyboard}),
    })
    response = await http_client().post(f"{TELEGRAM_API}/bot{token()}/sendPhoto", data=data, files=files, timeout=40)
    payload = response.json()
    if not payload.get("ok"):
        log.warning("telegram: баннер не отправился: %s", payload.get("description"))
        return None
    sizes = (payload.get("result") or {}).get("photo") or []
    return str(sizes[-1].get("file_id") or "") if sizes else ""


def _is_leader(chat_id: int) -> bool:
    """Староста или заместитель (в личном чате chat_id = id пользователя в Telegram)."""
    try:
        import roles

        return roles.is_leader_tg(chat_id)
    except Exception:
        return False


def _is_editor(chat_id: int) -> bool:
    """Староста любого вуза: кнопка «✏️ Изменить расписание»."""
    try:
        import roles

        return roles.is_editor_tg(chat_id)
    except Exception:
        return False


async def _send_welcome_card(chat_id: int) -> None:
    """Приветствие с баннером; если картинки нет — только текст с теми же кнопками.

    Картинку загружаем в Telegram один раз, дальше отправляем по file_id: без
    повторной загрузки файла приветствие приходит заметно быстрее."""
    keyboard = welcome_keyboard(cabinet=await asyncio.to_thread(_is_leader, chat_id),
                                editor=await asyncio.to_thread(_is_editor, chat_id))
    signature = _banner_signature()
    if not signature and not _BANNER["missing_logged"]:
        _BANNER["missing_logged"] = True
        log.info("telegram: баннера %s нет — приветствие уходит текстом", BANNER_PATH)
    if signature:
        try:
            file_id = await asyncio.to_thread(_banner_file_id, signature)
            if file_id:
                result, _ = await _call_raw("sendPhoto", {
                    "chat_id": chat_id, "photo": file_id, "caption": WELCOME_TEXT, "parse_mode": "HTML",
                    "reply_markup": {"inline_keyboard": keyboard}})
                if result:
                    return
                await asyncio.to_thread(_remember_banner, signature, "")   # file_id устарел — загрузим заново
            uploaded = await _upload_banner(chat_id, keyboard)
            if uploaded is not None:
                if uploaded:
                    await asyncio.to_thread(_remember_banner, signature, uploaded)
                return
        except Exception as error:
            log.warning("telegram: баннер не отправлен: %r", error)
    await send_message(chat_id, WELCOME_TEXT, keyboard=keyboard)



async def send_welcome(chat_id: int) -> None:
    """Возвращает в приветствие и убирает прежнюю клавиатуру под полем ввода."""
    import bot_keyboard

    if await bot_keyboard.close_chat(chat_id):
        await _call_raw("sendMessage", {"chat_id": chat_id, "text": "Главное меню Timora.",
                                       "reply_markup": {"remove_keyboard": True}})
    await _send_welcome_card(chat_id)


async def _handle_unlink(chat_id: int, user_id: int, callback_id: str) -> None:
    record = _fetch("tg_user_id", user_id)
    if not record:
        await answer_callback(callback_id, "Привязки нет")
        return
    _delete(record["device_id"])
    await answer_callback(callback_id, "Привязка удалена")
    await send_message(
        chat_id,
        "🗑 Привязка удалена. Чтобы подключить снова — откройте мини-апп или введите код из приложения.",
        keyboard=[[{"text": "🚀 Открыть Timora", "web_app": {"url": MINIAPP_URL}}]],
    )


async def _handle_link_help(chat_id: int, user_id: int, callback_id: str) -> None:
    record = _fetch("tg_user_id", user_id)
    await answer_callback(callback_id, "")
    if record and record.get("subscribed"):
        await send_message(
            chat_id,
            f"✅ Telegram уже привязан{' (@' + record['tg_username'] + ')' if record.get('tg_username') else ''}.",
            keyboard=[[{"text": "🚀 Открыть Timora", "web_app": {"url": MINIAPP_URL}}]],
        )
        return
    await send_message(
        chat_id,
        "<b>Как привязать аккаунт</b>\n\n"
        "• Проще всего — нажать «Открыть Timora»: привязка произойдёт сама.\n"
        f"• Из приложения на iPhone: Профиль → Telegram → скопируйте код и пришлите его сюда командой <code>/start КОД</code>.\n\n"
        f"Для активации нужна подписка на {CHANNEL}.",
        keyboard=[
            [{"text": "🚀 Открыть Timora", "web_app": {"url": MINIAPP_URL}}],
            [{"text": "📣 Подписаться на канал", "url": CHANNEL_URL}],
        ],
    )


async def configure_bot_ui() -> None:
    """Кнопка меню открывает мини-апп, плюс список команд."""
    await _call("setChatMenuButton", {"menu_button": {"type": "web_app", "text": "Timora", "web_app": {"url": MINIAPP_URL}}})
    commands = [
        {"command": "start", "description": "Открыть Timora"},
        {"command": "status", "description": "Статус привязки"},
        {"command": "unlink", "description": "Удалить привязку"},
    ]
    await _call("setMyCommands", {"commands": commands})
    # Telegram показывает описания команд на языке приложения человека.
    for lang in bot_i18n.LANGS[1:]:
        await _call("setMyCommands", {"language_code": lang, "commands": [
            {**item, "description": bot_i18n.t(item["description"], lang)} for item in commands]})
    import admin_bot

    await admin_bot.configure_commands()

def device_matches(device_id: str, user_id: int) -> bool:
    """Подтверждена ли привязка этого устройства к этому аккаунту.

    Нужна, чтобы по чужому id нельзя было прочитать или перезаписать профиль:
    сам по себе id не секрет, секретна именно связка «устройство ↔ аккаунт»,
    которая появляется только после подтверждения в боте или мини-аппе.
    """
    if not device_id or not user_id:
        return False
    record = _fetch("device_id", device_id)
    return bool(record and record.get("tg_user_id") == int(user_id))


def export_for(device_id, user_id) -> dict:
    """Данные привязки для выгрузки по запросу студента."""
    record = None
    if device_id:
        record = _fetch("device_id", device_id)
    if not record and user_id:
        record = _fetch("tg_user_id", user_id)
    if not record:
        return {}
    return {
        "linkedAt": record.get("linked_at"),
        "subscribed": bool(record.get("subscribed")),
        "userId": record.get("tg_user_id"),
    }
