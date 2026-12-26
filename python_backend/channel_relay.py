"""Каналы под управлением администратора и пересылка постов из источников (Telegram).

Команды (только администраторы, ADMIN_TELEGRAM_IDS):
    /newchannel           — подключить канал: перешлите сюда любой его пост или пришлите @username
    /allchannel           — все подключённые каналы и их источники, с номерами
    /source N             — добавить источник в канал N: перешлите пост из источника или пришлите @username
    /delsource M          — убрать источник M (номер из /allchannel)
    /delchannel N         — убрать канал N из управления (сам канал и бот в нём не меняются)

Бот должен быть администратором с правом публиковать и в подключаемом канале, и в каждом источнике:
Bot API получает новые посты только из тех каналов, где бот состоит с правами. Посты из чужих каналов,
куда бот не добавлен, он не видит — это ограничение Telegram, обходить его здесь не нужно.

Пересылка — forwardMessage: в канале-получателе пост остаётся с пометкой «переслано из …», то есть с
указанием источника. Посты, которые сами являются пересылками (из других каналов), не пересылаем —
иначе возможны цепочки и петли между каналами.
"""
from __future__ import annotations

import asyncio
import logging
import sqlite3
import time
from typing import Any, Optional

import sqlite_db

log = logging.getLogger("native-api.channel_relay")

_STATE: dict[str, Any] = {"db_path": "", "bot_id": None}
# admin_id -> {"action": "newchannel" | "source", "target": id, "expires": ts}
_PENDING: dict[int, dict[str, Any]] = {}
PENDING_TTL = 10 * 60
COMMANDS = {"newchannel", "allchannel", "source", "usource", "delsource", "delchannel"}


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            "CREATE TABLE IF NOT EXISTS relay_channels("
            "id INTEGER PRIMARY KEY AUTOINCREMENT, chat_id INTEGER UNIQUE NOT NULL, title TEXT NOT NULL DEFAULT '', "
            "username TEXT NOT NULL DEFAULT '', added_by INTEGER NOT NULL DEFAULT 0, added_at REAL NOT NULL DEFAULT 0)")
        connection.execute(
            "CREATE TABLE IF NOT EXISTS relay_sources("
            "id INTEGER PRIMARY KEY AUTOINCREMENT, target_id INTEGER NOT NULL, source_chat_id INTEGER NOT NULL, "
            "title TEXT NOT NULL DEFAULT '', username TEXT NOT NULL DEFAULT '', added_at REAL NOT NULL DEFAULT 0, "
            "UNIQUE(target_id, source_chat_id))")
        # Режим источника: «bot» — бот админ в источнике и видит посты сам; «user» — посты пересылает
        # личный аккаунт (channel_userbot.py), он подписан на источник и админкой не нужен.
        columns = [row[1] for row in connection.execute("PRAGMA table_info(relay_sources)")]
        if "mode" not in columns:
            connection.execute("ALTER TABLE relay_sources ADD COLUMN mode TEXT NOT NULL DEFAULT 'bot'")
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path") or ""
    if not path:
        return None
    return sqlite_db.connect(path, timeout=10)


def _query(sql: str, params: tuple = ()) -> list[dict[str, Any]]:
    connection = _connection()
    if not connection:
        return []
    try:
        connection.row_factory = sqlite3.Row
        return [dict(row) for row in connection.execute(sql, params).fetchall()]
    finally:
        connection.close()


def _execute(sql: str, params: tuple = ()) -> int:
    connection = _connection()
    if not connection:
        raise RuntimeError("database unavailable")
    try:
        cursor = connection.execute(sql, params)
        connection.commit()
        return cursor.rowcount
    finally:
        connection.close()


# ── Telegram API ─────────────────────────────────────────────────────────────

async def _api(method: str, params: Optional[dict[str, Any]] = None) -> tuple[Any, str]:
    import telegram_link

    result, error = await telegram_link._call_raw(method, params or {})
    return result, error or ""


async def _bot_id() -> int:
    if _STATE["bot_id"] is None:
        result, _ = await _api("getMe")
        _STATE["bot_id"] = int((result or {}).get("id") or 0)
    return _STATE["bot_id"]


async def _chat(ref: Any) -> Optional[dict[str, Any]]:
    result, _ = await _api("getChat", {"chat_id": ref})
    return result if result and result.get("type") == "channel" else None


async def _bot_rights(chat_id: int) -> dict[str, Any]:
    """Права бота в канале: {"ok": статус администратора, "post": может ли публиковать}."""
    result, _ = await _api("getChatMember", {"chat_id": chat_id, "user_id": await _bot_id()})
    if not result:
        return {"ok": False, "post": False}
    admin = result.get("status") == "administrator"
    return {"ok": admin, "post": bool(result.get("can_post_messages")) or result.get("status") == "creator"}


# ── Разбор ссылки или пересланного поста ─────────────────────────────────────

def _forwarded_channel(message: dict[str, Any]) -> Optional[dict[str, Any]]:
    origin = message.get("forward_origin") or {}
    if origin.get("type") == "channel" and origin.get("chat"):
        return origin["chat"]
    chat = message.get("forward_from_chat")
    return chat if chat and chat.get("type") == "channel" else None


async def _resolve(message: dict[str, Any]) -> tuple[Optional[dict[str, Any]], str]:
    """Канал из пересланного поста или из текста (@username, -100… id). (канал, причина отказа)."""
    forwarded = _forwarded_channel(message)
    if forwarded:
        chat = await _chat(forwarded["id"]) or forwarded
        return {"id": int(chat["id"]), "title": chat.get("title", ""), "username": chat.get("username", "")}, ""
    text = (message.get("text") or "").strip().split()[0:1]
    ref = text[0] if text else ""
    if ref.startswith("https://t.me/"):
        ref = "@" + ref.rsplit("/", 1)[-1]
    if not ref or not (ref.startswith("@") or ref.lstrip("-").isdigit()):
        return None, "Пришлите пост из канала (перешлите его сюда) или @username канала."
    chat = await _chat(ref if ref.startswith("@") else int(ref))
    if not chat:
        return None, "Канал не найден или это не канал. Проверьте имя и попробуйте снова."
    return {"id": int(chat["id"]), "title": chat.get("title", ""), "username": chat.get("username", "")}, ""


# ── Команды ──────────────────────────────────────────────────────────────────

async def _reply(chat_id: int, text: str) -> None:
    import telegram_link

    await telegram_link.send_message(chat_id, text)


def _pending(admin_id: int) -> Optional[dict[str, Any]]:
    state = _PENDING.get(admin_id)
    if state and state["expires"] > time.time():
        return state
    _PENDING.pop(admin_id, None)
    return None


async def handle_command(chat_id: int, admin_id: int, command: str, args: str) -> None:
    if command == "newchannel":
        _PENDING[admin_id] = {"action": "newchannel", "target": 0, "expires": time.time() + PENDING_TTL}
        await _reply(chat_id, "📣 Перешлите сюда любой пост из канала, который нужно подключить, или пришлите "
                              "его @username. Бот должен быть в канале администратором с правом публиковать.")
    elif command == "source":
        target = _channel_by_number(args)
        if not target:
            await _reply(chat_id, "Укажите номер канала из /allchannel: /source N")
            return
        _PENDING[admin_id] = {"action": "source", "target": target["id"], "expires": time.time() + PENDING_TTL}
        await _reply(chat_id, f"📥 Перешлите пост из источника для канала «{target['title']}» или пришлите @username. "
                              "Бот должен быть администратором и в источнике.")
    elif command == "usource":
        target = _channel_by_number(args)
        if not target:
            await _reply(chat_id, "Укажите номер канала из /allchannel: /usource N")
            return
        _PENDING[admin_id] = {"action": "source_user", "target": target["id"], "expires": time.time() + PENDING_TTL}
        await _reply(chat_id, f"📥 Источник без админки для «{target['title']}»: перешлите пост из канала-источника "
                              "или пришлите @username. Посты будет пересылать личный аккаунт, он должен быть подписан "
                              "на источник (если канал публичный — подпишется сам).")
    elif command == "allchannel":
        await _reply(chat_id, _listing())
    elif command == "delsource":
        number = args.strip()
        if not number.isdigit():
            await _reply(chat_id, "Укажите номер источника из /allchannel: /delsource M")
            return
        removed = _execute("DELETE FROM relay_sources WHERE id=?", (int(number),))
        await _reply(chat_id, "🗑 Источник убран." if removed else "Источника с таким номером нет — см. /allchannel.")
    elif command == "delchannel":
        target = _channel_by_number(args)
        if not target:
            await _reply(chat_id, "Укажите номер канала из /allchannel: /delchannel N")
            return
        _execute("DELETE FROM relay_sources WHERE target_id=?", (target["id"],))
        _execute("DELETE FROM relay_channels WHERE id=?", (target["id"],))
        await _reply(chat_id, f"🗑 Канал «{target['title']}» убран из управления. Бот в канале остаётся: "
                              "удалить его из администраторов можно в настройках канала.")


def _channel_by_number(args: str) -> Optional[dict[str, Any]]:
    number = args.strip()
    if not number.isdigit():
        return None
    rows = _query("SELECT * FROM relay_channels WHERE id=?", (int(number),))
    return rows[0] if rows else None


def _listing() -> str:
    channels = _query("SELECT * FROM relay_channels ORDER BY id")
    if not channels:
        return "Подключённых каналов нет. Добавить — /newchannel."
    lines = []
    for channel in channels:
        name = f"@{channel['username']}" if channel["username"] else channel["title"]
        lines.append(f"<b>{channel['id']}. {_esc(channel['title'] or name)}</b> {_esc(name)}")
        sources = _query("SELECT * FROM relay_sources WHERE target_id=? ORDER BY id", (channel["id"],))
        if not sources:
            lines.append("   источников нет — /source " + str(channel["id"]))
        for source in sources:
            label = f"@{source['username']}" if source["username"] else source["title"]
            tag = " (без админки)" if source.get("mode") == "user" else ""
            lines.append(f"   ↳ {source['id']}. {_esc(label)}{tag}")
    lines.append("\nДобавить источник: /source N (бот — админ) или /usource N (без админки) · "
                 "убрать: /delsource M · отключить канал: /delchannel N")
    return "\n".join(lines)


def _esc(text: str) -> str:
    return (text or "").replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


async def handle_pending(chat_id: int, admin_id: int, message: dict[str, Any]) -> bool:
    """Ответ администратора на запрос канала или источника. False — ожидания нет."""
    state = _pending(admin_id)
    if not state:
        return False
    _PENDING.pop(admin_id, None)
    channel, reason = await _resolve(message)
    if not channel:
        await _reply(chat_id, reason)
        return True
    if state["action"] == "newchannel":
        rights = await _bot_rights(channel["id"])
        if not rights["ok"] or not rights["post"]:
            await _reply(chat_id, "Бот не администратор в этом канале или не может публиковать. "
                                  "Сделайте бота администратором с правом публикации и повторите /newchannel.")
            return True
        await asyncio.to_thread(_store_channel, channel, admin_id)
        await _reply(chat_id, f"✅ Канал «{channel['title']}» подключён. Источники — /source N (номер в /allchannel).")
        return True
    target = next((c for c in _query("SELECT * FROM relay_channels WHERE id=?", (state["target"],))), None)
    if not target:
        await _reply(chat_id, "Канал больше не подключён — см. /allchannel.")
        return True
    if channel["id"] == target["chat_id"]:
        await _reply(chat_id, "Канал не может быть источником самому себе.")
        return True
    if state["action"] == "source_user":
        await asyncio.to_thread(_store_source, state["target"], channel, "user")
        await _reply(chat_id, f"✅ Источник «{channel['title']}» (без админки) добавлен в «{target['title']}». "
                              "Пересылку делает личный аккаунт — проверьте, что он запущен.")
        return True
    rights = await _bot_rights(channel["id"])
    if not rights["ok"]:
        await _reply(chat_id, "Бот не администратор в источнике. Добавьте его администратором и повторите /source "
                              "или подключите без админки через /usource.")
        return True
    await asyncio.to_thread(_store_source, state["target"], channel, "bot")
    await _reply(chat_id, f"✅ Источник «{channel['title']}» добавлен в «{target['title']}». Новые посты будут "
                          "пересылаться в реальном времени.")
    return True


def _store_channel(channel: dict[str, Any], admin_id: int) -> None:
    _execute("INSERT OR REPLACE INTO relay_channels(chat_id, title, username, added_by, added_at) "
             "VALUES(?,?,?,?,?)",
             (channel["id"], channel.get("title", ""), channel.get("username", ""), admin_id, time.time()))


def _store_source(target_id: int, channel: dict[str, Any], mode: str = "bot") -> None:
    _execute("INSERT OR REPLACE INTO relay_sources(target_id, source_chat_id, title, username, added_at, mode) "
             "VALUES(?,?,?,?,?,?)",
             (target_id, channel["id"], channel.get("title", ""), channel.get("username", ""), time.time(), mode))


# ── Пересылка постов из источников ───────────────────────────────────────────

def targets_of(source_chat_id: int) -> list[dict[str, Any]]:
    return _query(
        "SELECT c.chat_id, c.title FROM relay_sources s JOIN relay_channels c ON c.id = s.target_id "
        "WHERE s.source_chat_id=? AND s.mode='bot'", (int(source_chat_id),))


def user_routes() -> dict[int, list[int]]:
    """Источники без админки: {chat_id источника: [chat_id каналов-получателей]} — для личного аккаунта."""
    routes: dict[int, list[int]] = {}
    for row in _query("SELECT s.source_chat_id, c.chat_id FROM relay_sources s "
                      "JOIN relay_channels c ON c.id = s.target_id WHERE s.mode='user'"):
        routes.setdefault(int(row["source_chat_id"]), []).append(int(row["chat_id"]))
    return routes


def user_sources() -> list[dict[str, Any]]:
    """Источники без админки с именем пользователя — аккаунт подпишется на публичные."""
    return _query("SELECT DISTINCT source_chat_id, username, title FROM relay_sources WHERE mode='user'")


async def handle_channel_post(post: dict[str, Any]) -> None:
    """Новый пост в источнике → forwardMessage во все подключённые каналы."""
    if post.get("forward_origin") or post.get("forward_from_chat"):
        return                                   # пересылки не копируем: цепочки и петли между каналами
    source = (post.get("chat") or {}).get("id")
    message_id = post.get("message_id")
    if not source or not message_id:
        return
    for target in targets_of(source):
        result, error = await _api("forwardMessage", {"chat_id": target["chat_id"], "from_chat_id": source,
                                                      "message_id": message_id})
        if result is None:
            log.warning("relay: пост %s из %s не переслан в %s (%s)", message_id, source, target["chat_id"],
                        error[:120])
