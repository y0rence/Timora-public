"""
Бот Timora в беседах ВКонтакте (20.10.2026).

Как это работает. Беседа привязывается к одной группе одного вуза — это делает администратор беседы командой
«/настроить ИП-514» (можно с вузом и временем: «/настроить сибгути ИП-514 07:30»). Дальше любой участник
нажимает кнопки «Сегодня / Завтра / Неделя» или пишет «/сегодня»; каждый день в выбранное время бот присылает
пары сам. Другая группа разово: «/расписание ИП-514».

Что бот НЕ делает:
- не отвечает на обычные сообщения беседы — только на команды с «/», упоминание сообщества и нажатия кнопок;
- не принимает коды привязки аккаунта и не показывает ничего личного (оценки, справки, посещаемость): в беседе
  только расписание группы, выбранной для беседы;
- не пингует участников (disable_mentions) и не отвечает ботам и другим сообществам;
- не даёт настраивать беседу не администратору: права берутся из ВКонтакте (владелец и админы беседы), а не из
  текста сообщения; если проверить права не вышло — отказ.

Защита от перегрузки: на беседу не больше 20 ответов в минуту и 300 в час, на человека — 8 команд в минуту;
у одного человека не больше 10 привязанных бесед. Данные беседы: номер, вуз, группа, время, кто привязал.
Бота убрали из беседы — привязка отключается.
"""
from __future__ import annotations

import asyncio
import logging
import re
import sqlite3
import time
from collections import deque
from datetime import date, datetime, timedelta
from typing import Any, Awaitable, Callable, Optional
from zoneinfo import ZoneInfo

import sqlite_db

log = logging.getLogger("native-api.vk-chats")

CHAT_PEER_MIN = 2_000_000_000
NSK = ZoneInfo("Asia/Novosibirsk")
MAX_CHATS_PER_USER = 10
MAX_TEXT = 300                      # длиннее — не команда
ADMIN_TTL = 60                      # сколько помним список админов беседы
CHAT_PER_MINUTE, CHAT_PER_HOUR, USER_PER_MINUTE = 20, 300, 8
DAILY_WINDOW = 3 * 3600             # опоздали больше чем на 3 часа — день пропускаем
TOMORROW_FROM_HOUR = 16
DEFAULT_TIME = "07:00"

_STATE: dict[str, Any] = {"db_path": "", "task": None}
_ADMINS: dict[int, tuple[float, set[int]]] = {}
_CHAT_HITS: dict[int, deque] = {}
_HOUR_HITS: dict[int, deque] = {}
_USER_HITS: dict[int, deque] = {}

RangeFetcher = Callable[[str, str, str, str], Awaitable[dict[str, Any]]]

HELP = (
    "👋 Я бот Timora — присылаю расписание.\n\n"
    "Участники: кнопки ниже или команды /сегодня, /завтра, /неделя, /следующая.\n"
    "Другая группа: /расписание ИП-514 (или /расписание сибгути ИП-514).\n"
    "Список вузов: /вузы.\n\n"
    "Администратор беседы:\n"
    "/настроить ИП-514 — привязать беседу к группе (можно с вузом и временем: /настроить сибгути ИП-514 07:30)\n"
    "/рассылка выкл — не присылать пары каждый день, /рассылка вкл 07:30 — присылать в 07:30\n"
    "/отключить — убрать привязку."
)


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            "CREATE TABLE IF NOT EXISTS vk_group_chats("
            "peer_id INTEGER PRIMARY KEY, institution TEXT NOT NULL DEFAULT '', study_group TEXT NOT NULL DEFAULT '', "
            "daily INTEGER NOT NULL DEFAULT 1, daily_time TEXT NOT NULL DEFAULT '07:00', "
            "configured_by INTEGER NOT NULL DEFAULT 0, active INTEGER NOT NULL DEFAULT 1, "
            "last_daily TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL, updated_at REAL NOT NULL)")
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path") or ""
    if not path:
        return None
    try:
        return sqlite_db.connect(path, timeout=10)
    except Exception as error:  # pragma: no cover
        log.warning("vk chats: db unavailable: %r", error)
        return None


# ── Хранилище ───────────────────────────────────────────────────────────────

def get_chat(peer_id: int) -> Optional[dict[str, Any]]:
    connection = _connection()
    if not connection:
        return None
    try:
        row = connection.execute("SELECT * FROM vk_group_chats WHERE peer_id=? AND active=1", (int(peer_id),)).fetchone()
        return dict(row) if row else None
    finally:
        connection.close()


def count_by(user_id: int) -> int:
    connection = _connection()
    if not connection:
        return 0
    try:
        return connection.execute("SELECT COUNT(*) FROM vk_group_chats WHERE configured_by=? AND active=1",
                                  (int(user_id),)).fetchone()[0]
    finally:
        connection.close()


def save_chat(peer_id: int, institution: str, group: str, user_id: int, daily: bool = True, time_text: str = DEFAULT_TIME) -> None:
    connection = _connection()
    if not connection:
        raise RuntimeError("database unavailable")
    now = time.time()
    try:
        connection.execute(
            "INSERT INTO vk_group_chats(peer_id, institution, study_group, daily, daily_time, configured_by, active, "
            "created_at, updated_at) VALUES(?,?,?,?,?,?,1,?,?) ON CONFLICT(peer_id) DO UPDATE SET "
            "institution=excluded.institution, study_group=excluded.study_group, daily=excluded.daily, "
            "daily_time=excluded.daily_time, configured_by=excluded.configured_by, active=1, "
            "updated_at=excluded.updated_at",
            (int(peer_id), institution, group, int(daily), time_text, int(user_id), now, now))
        connection.commit()
    finally:
        connection.close()


def update_daily(peer_id: int, daily: bool, time_text: str) -> None:
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("UPDATE vk_group_chats SET daily=?, daily_time=?, updated_at=? WHERE peer_id=? AND active=1",
                           (int(daily), time_text, time.time(), int(peer_id)))
        connection.commit()
    finally:
        connection.close()


def deactivate(peer_id: int) -> None:
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("UPDATE vk_group_chats SET active=0, updated_at=? WHERE peer_id=?", (time.time(), int(peer_id)))
        connection.commit()
    finally:
        connection.close()
    _ADMINS.pop(int(peer_id), None)


# ── Лимиты ──────────────────────────────────────────────────────────────────

def _hit(store: dict[int, deque], key: int, limit: int, window: float, now: float) -> bool:
    """True — можно, запись о попытке добавлена."""
    hits = store.setdefault(key, deque())
    while hits and hits[0] <= now - window:
        hits.popleft()
    if len(hits) >= limit:
        return False
    hits.append(now)
    return True


def allowed(peer_id: int, user_id: int, now: Optional[float] = None) -> bool:
    now = now or time.time()
    if len(_CHAT_HITS) > 5000:           # не копим память на брошенных беседах
        for store in (_CHAT_HITS, _HOUR_HITS, _USER_HITS):
            store.clear()
    return (_hit(_USER_HITS, user_id, USER_PER_MINUTE, 60, now)
            and _hit(_CHAT_HITS, peer_id, CHAT_PER_MINUTE, 60, now)
            and _hit(_HOUR_HITS, peer_id, CHAT_PER_HOUR, 3600, now))


# ── Права ───────────────────────────────────────────────────────────────────

async def _admin_ids(peer_id: int) -> Optional[set[int]]:
    import vk_link

    cached = _ADMINS.get(peer_id)
    if cached and cached[0] > time.time():
        return cached[1]
    result, error = await vk_link.call("messages.getConversationsById", {"peer_ids": peer_id}, token=vk_link.group_token())
    items = (result or {}).get("items") if isinstance(result, dict) else None
    if not items:
        log.info("vk chats: cannot read admins of %s (%s)", peer_id, error)
        return None
    settings = items[0].get("chat_settings") or {}
    ids = {int(x) for x in settings.get("admin_ids") or [] if isinstance(x, int)}
    if isinstance(settings.get("owner_id"), int):
        ids.add(int(settings["owner_id"]))
    _ADMINS[peer_id] = (time.time() + ADMIN_TTL, ids)
    return ids


async def is_admin(peer_id: int, user_id: int) -> bool:
    """Администратор или владелец беседы по данным ВКонтакте. Не удалось проверить — нет."""
    ids = await _admin_ids(peer_id)
    return bool(ids) and int(user_id) in ids


# ── Разбор команд ───────────────────────────────────────────────────────────

def clean_text(text: str, group: str) -> tuple[str, bool]:
    """(текст без упоминания сообщества, было ли упоминание). Упоминание: [club123|@timora] или [public123|…]."""
    mention = re.compile(r"\[(?:club|public)" + re.escape(str(group)) + r"\|[^\]]*\]", re.IGNORECASE) if group else None
    found = False
    if mention and mention.search(text):
        found = True
        text = mention.sub(" ", text)
    return " ".join(text.split()).lstrip(",:; "), found


def parse_command(text: str, payload: dict[str, Any], mentioned: bool) -> tuple[str, str]:
    """(команда, остаток). Пусто — не наше сообщение. Команда — «/…», кнопка или текст при упоминании."""
    if payload.get("cmd") == "vkchat" and isinstance(payload.get("a"), str):
        return payload["a"][:20], ""
    text = text.strip()
    if text.startswith("/"):
        text = text[1:]
    elif not mentioned:
        return "", ""
    head, _, rest = text.partition(" ")
    head = head.split("@", 1)[0].lower()
    return head, rest.strip()


ALIASES = {
    "start": "help", "help": "help", "помощь": "help", "старт": "help", "меню": "help",
    "сегодня": "today", "today": "today", "завтра": "tomorrow", "tomorrow": "tomorrow",
    "неделя": "week", "week": "week", "следующая": "next", "next": "next",
    "расписание": "other", "вузы": "unis", "вуз": "unis",
    "настроить": "setup", "настройка": "setup", "setup": "setup",
    "рассылка": "digest", "отключить": "off", "стоп": "off", "stop": "off",
}


_BUTTON = {"today": "на сегодня", "tomorrow": "на завтра", "week": "текущая неделя", "next": "следующая неделя"}


def split_time(text: str) -> tuple[str, str]:
    """Вынимает время ЧЧ:ММ: («ип-514», «07:30»); времени нет — пустая строка."""
    match = re.search(r"(?<!\d)([01]?\d|2[0-3]):([0-5]\d)(?!\d)", text)
    if not match:
        return text.strip(), ""
    rest = (text[:match.start()] + " " + text[match.end():]).strip()
    return " ".join(rest.split()), f"{int(match[1]):02d}:{match[2]}"


def _institution_by_text(text: str) -> str:
    import bot_keyboard
    import institutions

    wanted = (text or "").strip().casefold()
    if not wanted:
        return ""
    found = bot_keyboard.find_institution(text)
    if found:
        return found
    for item in institutions.connected():
        if wanted in (item["id"].casefold(), str(item.get("short") or "").casefold()):
            return item["id"]
    return ""


async def resolve_group(text: str) -> tuple[str, str, str]:
    """(вуз, группа, объяснение отказа). «сибгути ип-514» или просто «ип-514» (тогда ищем по всем вузам)."""
    import bot_keyboard
    import institutions

    tokens = text.split()
    for size in range(min(4, len(tokens) - 1), 0, -1):
        institution = _institution_by_text(" ".join(tokens[:size]))
        if institution:
            rest = " ".join(tokens[size:])
            group = bot_keyboard.find_group(await bot_keyboard.group_names(institution), rest)
            if group:
                return institution, group, ""
            return "", "", "В этом вузе нет такой группы. Проверьте номер."
    if not text.strip() or len(text) > 40:
        return "", "", "Напишите номер группы, например /настроить ИП-514."
    matches = []
    for item in institutions.connected():
        try:
            group = bot_keyboard.find_group(await bot_keyboard.group_names(item["id"]), text)
        except Exception:  # noqa: BLE001 — один вуз не должен ломать поиск
            continue
        if group:
            matches.append((item["id"], group))
    if len(matches) == 1:
        return matches[0][0], matches[0][1], ""
    if not matches:
        return "", "", "Такой группы не нашёл. Проверьте номер или добавьте вуз: /вузы."
    names = ", ".join(sorted({(institutions.get(i).get("short") or i) for i, _ in matches})[:8])
    return "", "", f"Такая группа есть в нескольких вузах ({names}). Напишите вуз: /настроить сибгути ИП-514."


def chat_keyboard() -> str:
    import json

    def button(label: str, action: str, color: str = "secondary") -> dict[str, Any]:
        return {"action": {"type": "text", "label": label, "payload": json.dumps({"cmd": "vkchat", "a": action})},
                "color": color}

    rows = [[button("Сегодня", "today", "primary"), button("Завтра", "tomorrow", "primary")],
            [button("Неделя", "week"), button("След. неделя", "next")]]
    return json.dumps({"one_time": False, "inline": False, "buttons": rows}, ensure_ascii=False)


async def _say(peer_id: int, text: str, keyboard: Optional[str] = None) -> None:
    import vk_link

    await vk_link.send(peer_id, text[:3900], keyboard)


# ── Обработка событий ───────────────────────────────────────────────────────

async def handle_action(message: dict[str, Any]) -> bool:
    """Бота добавили в беседу или убрали. True — событие наше."""
    import vk_link

    action = message.get("action") or {}
    kind = action.get("type")
    if kind not in ("chat_invite_user", "chat_invite_user_by_link", "chat_kick_user"):
        return False
    me = -int(vk_link.group_id() or 0)
    member = action.get("member_id")
    peer_id = int(message.get("peer_id") or 0)
    if kind == "chat_kick_user" and member == me and me:
        await asyncio.to_thread(deactivate, peer_id)
        log.info("vk chats: bot removed from %s", peer_id)
        return True
    if kind == "chat_invite_user" and member == me and me and peer_id >= CHAT_PEER_MIN:
        if _hit(_CHAT_HITS, peer_id, CHAT_PER_MINUTE, 60, time.time()):
            await _say(peer_id, HELP + "\n\nЧтобы я мог проверять, кто администратор беседы, "
                                      "дайте мне право читать сообщения (или сделайте меня администратором).",
                       chat_keyboard())
        return True
    return True


async def handle_message(message: dict[str, Any]) -> None:
    """Сообщение из беседы (peer_id ≥ 2 000 000 000)."""
    import json

    import bot_keyboard
    import vk_link

    peer_id = int(message.get("peer_id") or 0)
    user_id = int(message.get("from_id") or 0)
    if peer_id < CHAT_PEER_MIN or user_id <= 0:
        return                                    # другое сообщество, служебное — молчим
    if message.get("action"):
        await handle_action(message)
        return
    raw = str(message.get("text") or "")
    if len(raw) > MAX_TEXT:
        return
    try:
        payload = json.loads(message.get("payload") or "{}")
        if not isinstance(payload, dict):
            payload = {}
    except Exception:  # noqa: BLE001
        payload = {}
    text, mentioned = clean_text(raw, vk_link.group_id())
    head, rest = parse_command(text, payload, mentioned)
    command = ALIASES.get(head, "")
    if not command:
        if mentioned or text.startswith("/"):
            command = "help"
        else:
            return
    if not allowed(peer_id, user_id):
        return
    token = bot_keyboard._PLATFORM.set("vk")
    try:
        await _dispatch(peer_id, user_id, command, rest)
    finally:
        bot_keyboard._PLATFORM.reset(token)


async def _dispatch(peer_id: int, user_id: int, command: str, rest: str) -> None:
    import bot_keyboard
    import institutions

    chat = await asyncio.to_thread(get_chat, peer_id)
    if command == "help":
        await _say(peer_id, HELP, chat_keyboard())
        return
    if command == "unis":
        names = ", ".join(sorted({item["label"] for item in bot_keyboard.institution_choices()}))
        await _say(peer_id, f"Доступные вузы: {names}.\nПример: /настроить сибгути ИП-514")
        return
    if command in ("today", "tomorrow", "week", "next"):
        if not chat:
            await _say(peer_id, "Беседа ещё не привязана к группе. Администратор: /настроить ИП-514")
            return
        await bot_keyboard._show(peer_id, "group", chat["study_group"], chat["institution"],
                                 _BUTTON[command], None)
        return
    if command == "other":
        text, _ = split_time(rest)
        institution, group, why = await resolve_group(text)
        if not group:
            await _say(peer_id, why)
            return
        await bot_keyboard._show(peer_id, "group", group, institution, bot_keyboard.WEEK, None)
        return
    # Дальше — только администратор беседы.
    if not await is_admin(peer_id, user_id):
        await _say(peer_id, "Это может сделать только администратор беседы. "
                            "Если вы администратор, а бот отвечает так — дайте боту право читать сообщения беседы.")
        return
    if command == "setup":
        text, time_text = split_time(rest)
        institution, group, why = await resolve_group(text)
        if not group:
            await _say(peer_id, why)
            return
        if not chat and await asyncio.to_thread(count_by, user_id) >= MAX_CHATS_PER_USER:
            await _say(peer_id, f"Вы уже привязали {MAX_CHATS_PER_USER} бесед — отключите лишнюю командой /отключить в ней.")
            return
        await asyncio.to_thread(save_chat, peer_id, institution, group, user_id, True, time_text or DEFAULT_TIME)
        short = institutions.get(institution).get("short") or institution
        await _say(peer_id, f"✅ Беседа привязана: {group} · {short}.\n"
                            f"Расписание на день придёт в {time_text or DEFAULT_TIME} (по Новосибирску). "
                            "Выключить: /рассылка выкл. Сменить группу: /настроить …", chat_keyboard())
        return
    if command == "digest":
        if not chat:
            await _say(peer_id, "Сначала привяжите беседу: /настроить ИП-514")
            return
        text, time_text = split_time(rest)
        word = text.strip().lower()
        if word in ("выкл", "выключить", "off"):
            await asyncio.to_thread(update_daily, peer_id, False, chat["daily_time"])
            await _say(peer_id, "Ежедневная рассылка выключена. Кнопки остались.")
        elif word in ("вкл", "включить", "on", ""):
            await asyncio.to_thread(update_daily, peer_id, True, time_text or chat["daily_time"])
            await _say(peer_id, f"Ежедневная рассылка включена: {time_text or chat['daily_time']} (по Новосибирску).")
        else:
            await _say(peer_id, "Напишите: /рассылка выкл или /рассылка вкл 07:30")
        return
    if command == "off":
        await asyncio.to_thread(deactivate, peer_id)
        await _say(peer_id, "Привязка снята. Данные беседы удалены из рассылки. Привязать снова: /настроить ИП-514")


# ── Ежедневная рассылка ─────────────────────────────────────────────────────

def _minutes(value: str) -> int:
    hours, mins = value.split(":")
    return int(hours) * 60 + int(mins)


def _claim(peer_id: int, key: str) -> bool:
    connection = _connection()
    if not connection:
        return False
    try:
        cursor = connection.execute("UPDATE vk_group_chats SET last_daily=? WHERE peer_id=? AND active=1 AND last_daily<>?",
                                    (key, int(peer_id), key))
        connection.commit()
        return cursor.rowcount == 1
    finally:
        connection.close()


def _active() -> list[sqlite3.Row]:
    connection = _connection()
    if not connection:
        return []
    try:
        return connection.execute("SELECT * FROM vk_group_chats WHERE active=1 AND daily=1").fetchall()
    finally:
        connection.close()


async def run_daily(fetch: RangeFetcher, short_name: Callable[[str], str], moment: Optional[datetime] = None) -> int:
    import group_chats
    import schedule_digest

    moment = moment or datetime.now(NSK)
    today = moment.date()
    today_key = today.isoformat()
    minutes = moment.hour * 60 + moment.minute
    sent = 0
    for row in _active():
        late = minutes - _minutes(row["daily_time"])
        if not 0 <= late <= DAILY_WINDOW // 60 or row["last_daily"] == today_key:
            continue
        evening = _minutes(row["daily_time"]) >= TOMORROW_FROM_HOUR * 60
        day = today + timedelta(days=1) if evening else today
        try:
            lessons = (await group_chats._range(fetch, row["institution"], row["study_group"], day, day)).get(
                day.strftime("%d.%m.%Y"))
        except Exception as error:  # noqa: BLE001
            # Без клейма: цикл повторит попытку через минуту, пока открыто трёхчасовое окно.
            log.warning("vk chats: schedule for %s unavailable (%s)", row["peer_id"], type(error).__name__)
            continue
        if not lessons:
            _claim(row["peer_id"], today_key)        # пустой день — сделанное дело
            continue
        text = schedule_digest.format_digest(
            lessons, day, row["study_group"], short_name(row["institution"]), rich=False,
            title="Пары на завтра" if evening else "Пары на сегодня",
            footer="Настройки — команды /рассылка и /настроить (для администратора беседы).")
        try:
            await _say(int(row["peer_id"]), text)
            # Клейм после отправки: сорвавшийся фетч или ВКонтакте не должен съедать день
            # (та же схема, что в group_chats для Telegram-чатов).
            _claim(row["peer_id"], today_key)
            sent += 1
        except Exception as error:  # noqa: BLE001
            log.info("vk chats: send failed (%s)", type(error).__name__)
    return sent


async def _loop(fetch: RangeFetcher, short_name: Callable[[str], str]) -> None:
    await asyncio.sleep(50)
    while True:
        try:
            await run_daily(fetch, short_name)
        except asyncio.CancelledError:
            raise
        except Exception as error:  # noqa: BLE001
            log.warning("vk chats: loop error: %r", error)
        await asyncio.sleep(60)


def start(fetch: RangeFetcher, short_name: Callable[[str], str]) -> None:
    if _STATE.get("task") is None:
        _STATE["task"] = asyncio.create_task(_loop(fetch, short_name))


async def stop() -> None:
    task = _STATE.get("task")
    _STATE["task"] = None
    if task and not task.done():
        task.cancel()
        try:
            await task
        except BaseException:
            pass
