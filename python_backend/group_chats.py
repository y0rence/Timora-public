"""
Бот Timora в групповых чатах Telegram.

Студент настраивает бота в мини-аппе (вуз, группа, ежедневное расписание и время,
уведомления об изменениях, реклама) и нажимает «Добавить в чат». Мини-апп открывает
стандартный выбор чата Telegram (ссылка t.me/<бот>?startgroup=<код>): бот не может сам
вступить в чат по ссылке-приглашению — добавить его может только участник чата.
После добавления Telegram присылает в чат «/start <код>», и бот применяет настройки.

Что бот делает в чате:
- каждый день в выбранное время присылает пары (после 16:00 — на завтра);
- раз в полчаса сверяет расписание группы на неделю вперёд и сообщает об изменениях;
- раз в день присылает рекламу, если она включена и есть активный баннер.

Убрать бота можно из мини-аппа (бот сам выходит из чата) или просто удалить его из
чата — настройки чата тогда отключаются.
"""

from __future__ import annotations

import asyncio
import hashlib
import html
import json
import logging
import re
import secrets
import sqlite3
import time
from datetime import date, datetime, timedelta
from typing import Any, Awaitable, Callable, Optional
from zoneinfo import ZoneInfo
import sqlite_db

log = logging.getLogger("native-api.groups")

NSK = ZoneInfo("Asia/Novosibirsk")
INVITE_TTL = 30 * 60
DAILY_WINDOW = 3 * 3600          # опоздали больше чем на 3 часа (сервис лежал) — день пропускаем
TOMORROW_FROM_HOUR = 16          # вечернее время — присылаем пары на завтра
CHANGES_EVERY = 30 * 60
CHANGES_DAYS = 7
CHANGES_HOURS = (6, 23)
ADS_DEFAULT_TIME = "12:00"
MAX_CHATS_PER_OWNER = 10

_WEEKDAYS = ("понедельник", "вторник", "среда", "четверг", "пятница", "суббота", "воскресенье")
_MONTHS = ("января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа",
           "сентября", "октября", "ноября", "декабря")

_STATE: dict[str, Any] = {"db_path": "", "task": None, "changes_at": 0.0}

# (institution, group, "dd.mm.yyyy", "dd.mm.yyyy") -> {"days": {"dd.mm.yyyy": [lessons]}}
RangeFetcher = Callable[[str, str, str, str], Awaitable[dict[str, Any]]]


class ChatSettingsError(ValueError):
    """Понятная студенту причина, по которой настройки не приняты."""


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.executescript(
            """
            CREATE TABLE IF NOT EXISTS tg_group_chats(
                chat_id INTEGER PRIMARY KEY, title TEXT NOT NULL DEFAULT '', owner_tg_id INTEGER NOT NULL,
                institution TEXT NOT NULL, study_group TEXT NOT NULL,
                daily INTEGER NOT NULL DEFAULT 1, daily_time TEXT NOT NULL DEFAULT '07:00',
                changes INTEGER NOT NULL DEFAULT 1, ads INTEGER NOT NULL DEFAULT 1,
                active INTEGER NOT NULL DEFAULT 1, last_daily TEXT NOT NULL DEFAULT '',
                last_ad TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL, updated_at REAL NOT NULL);
            CREATE TABLE IF NOT EXISTS tg_group_invites(
                code TEXT PRIMARY KEY, owner_tg_id INTEGER NOT NULL, settings TEXT NOT NULL, expires_at REAL NOT NULL);
            CREATE TABLE IF NOT EXISTS schedule_watch(
                institution TEXT NOT NULL, study_group TEXT NOT NULL, day TEXT NOT NULL,
                hash TEXT NOT NULL, lessons TEXT NOT NULL, updated_at REAL NOT NULL,
                PRIMARY KEY(institution, study_group, day));
            """
        )
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path") or ""
    if not path:
        return None
    try:
        connection = sqlite_db.connect(path, timeout=10)
        return connection
    except Exception as error:  # pragma: no cover - защита от битой БД
        log.warning("groups: db unavailable: %r", error)
        return None


def now_nsk() -> datetime:
    return datetime.now(NSK)


# ── Настройки ───────────────────────────────────────────────────────────────

def normalize_settings(raw: dict[str, Any], is_supported: Callable[[str], bool]) -> dict[str, Any]:
    institution = str(raw.get("institution") or "").strip().lower()
    group = str(raw.get("group") or "").strip().upper()
    if not institution or not is_supported(institution):
        raise ChatSettingsError("Выберите вуз")
    if not group or len(group) > 40:
        raise ChatSettingsError("Выберите группу")
    time_text = str(raw.get("time") or "07:00").strip()
    match = re.fullmatch(r"([01]?\d|2[0-3]):([0-5]\d)", time_text)
    if not match:
        raise ChatSettingsError("Время — в формате ЧЧ:ММ, например 07:30")
    return {
        "institution": institution, "group": group,
        "daily": bool(raw.get("daily", True)), "time": f"{int(match[1]):02d}:{match[2]}",
        "changes": bool(raw.get("changes", True)), "ads": bool(raw.get("ads", True)),
    }


def _public(row: sqlite3.Row) -> dict[str, Any]:
    return {"chatId": row["chat_id"], "title": row["title"], "institution": row["institution"],
            "group": row["study_group"], "daily": bool(row["daily"]), "time": row["daily_time"],
            "changes": bool(row["changes"]), "ads": bool(row["ads"])}


def create_invite(owner_tg_id: int, settings: dict[str, Any]) -> str:
    connection = _connection()
    if not connection:
        raise RuntimeError("database unavailable")
    try:
        count = connection.execute("SELECT COUNT(*) FROM tg_group_chats WHERE owner_tg_id=? AND active=1",
                                   (int(owner_tg_id),)).fetchone()[0]
        if count >= MAX_CHATS_PER_OWNER:
            raise ChatSettingsError(f"Бот уже подключён к {MAX_CHATS_PER_OWNER} чатам — уберите лишний.")
        connection.execute("DELETE FROM tg_group_invites WHERE expires_at < ?", (time.time(),))
        code = "g" + secrets.token_urlsafe(12).replace("-", "a").replace("_", "b")
        connection.execute("INSERT INTO tg_group_invites(code, owner_tg_id, settings, expires_at) VALUES(?,?,?,?)",
                           (code, int(owner_tg_id), json.dumps(settings), time.time() + INVITE_TTL))
        connection.commit()
        return code
    finally:
        connection.close()


def pending_invite_for(owner_tg_id: int) -> bool:
    connection = _connection()
    if not connection:
        return False
    try:
        return connection.execute("SELECT 1 FROM tg_group_invites WHERE owner_tg_id=? AND expires_at>?",
                                  (int(owner_tg_id), time.time())).fetchone() is not None
    finally:
        connection.close()


def consume_invite(code: str, chat_id: int, title: str, from_tg_id: int) -> tuple[Optional[dict[str, Any]], str]:
    """(настройки чата, причина отказа)."""
    connection = _connection()
    if not connection:
        return None, "База недоступна, попробуйте позже."
    try:
        connection.execute("BEGIN IMMEDIATE")
        row = connection.execute("SELECT * FROM tg_group_invites WHERE code=?", (code,)).fetchone()
        if not row or row["expires_at"] < time.time():
            connection.rollback()
            return None, "Ссылка для подключения устарела. Создайте новую в мини-аппе Timora."
        if int(row["owner_tg_id"]) != int(from_tg_id):
            connection.rollback()
            return None, "Подключить бота по этой ссылке может только тот, кто её создал в мини-аппе."
        settings = json.loads(row["settings"])
        now = time.time()
        connection.execute("DELETE FROM tg_group_invites WHERE code=?", (code,))
        connection.execute(
            "INSERT INTO tg_group_chats(chat_id, title, owner_tg_id, institution, study_group, daily, daily_time, "
            "changes, ads, active, last_daily, last_ad, created_at, updated_at) VALUES(?,?,?,?,?,?,?,?,?,1,'','',?,?) "
            "ON CONFLICT(chat_id) DO UPDATE SET title=excluded.title, owner_tg_id=excluded.owner_tg_id, "
            "institution=excluded.institution, study_group=excluded.study_group, daily=excluded.daily, "
            "daily_time=excluded.daily_time, changes=excluded.changes, ads=excluded.ads, active=1, "
            "updated_at=excluded.updated_at",
            (int(chat_id), title or "", int(from_tg_id), settings["institution"], settings["group"],
             int(settings["daily"]), settings["time"], int(settings["changes"]), int(settings["ads"]), now, now))
        connection.commit()
        return settings, ""
    finally:
        connection.close()


def list_chats(owner_tg_id: int) -> list[dict[str, Any]]:
    connection = _connection()
    if not connection:
        return []
    try:
        rows = connection.execute("SELECT * FROM tg_group_chats WHERE owner_tg_id=? AND active=1 ORDER BY created_at",
                                  (int(owner_tg_id),)).fetchall()
        return [_public(row) for row in rows]
    finally:
        connection.close()


def update_chat(owner_tg_id: int, chat_id: int, settings: dict[str, Any]) -> Optional[dict[str, Any]]:
    connection = _connection()
    if not connection:
        return None
    try:
        cursor = connection.execute(
            "UPDATE tg_group_chats SET institution=?, study_group=?, daily=?, daily_time=?, changes=?, ads=?, "
            "updated_at=? WHERE chat_id=? AND owner_tg_id=? AND active=1",
            (settings["institution"], settings["group"], int(settings["daily"]), settings["time"],
             int(settings["changes"]), int(settings["ads"]), time.time(), int(chat_id), int(owner_tg_id)))
        connection.commit()
        if cursor.rowcount != 1:
            return None
        row = connection.execute("SELECT * FROM tg_group_chats WHERE chat_id=?", (int(chat_id),)).fetchone()
        return _public(row)
    finally:
        connection.close()


def owns_chat(owner_tg_id: int, chat_id: int) -> bool:
    connection = _connection()
    if not connection:
        return False
    try:
        return connection.execute("SELECT 1 FROM tg_group_chats WHERE chat_id=? AND owner_tg_id=? AND active=1",
                                  (int(chat_id), int(owner_tg_id))).fetchone() is not None
    finally:
        connection.close()


def deactivate(chat_id: int) -> None:
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("UPDATE tg_group_chats SET active=0, updated_at=? WHERE chat_id=?", (time.time(), int(chat_id)))
        connection.commit()
    finally:
        connection.close()


def _migrate(old_id: int, new_id: int) -> None:
    """Группа стала супергруппой — у чата новый id, настройки переезжают вместе с ним."""
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("DELETE FROM tg_group_chats WHERE chat_id=? AND ? != ?", (int(new_id), int(old_id), int(new_id)))
        connection.execute("UPDATE tg_group_chats SET chat_id=? WHERE chat_id=?", (int(new_id), int(old_id)))
        connection.commit()
    finally:
        connection.close()


# ── Отправка в чат ──────────────────────────────────────────────────────────

_GONE = ("bot was kicked", "bot is not a member", "chat not found", "have no rights to send",
         "not enough rights", "group chat was deactivated", "chat was deleted", "forbidden")


async def _telegram(method: str, params: dict[str, Any]) -> tuple[Optional[Any], str, dict[str, Any]]:
    """Как telegram_link._call_raw, но отдаёт и `parameters`: в них Telegram сообщает
    новый id чата, если группа стала супергруппой."""
    import telegram_link

    if not telegram_link.enabled():
        return None, "bot token is not configured", {}
    try:
        # Общее с ботом соединение: без нового TLS-рукопожатия на каждое сообщение в группу.
        response = await telegram_link.http_client().post(
            f"{telegram_link.TELEGRAM_API}/bot{telegram_link.token()}/{method}", json=params, timeout=20)
        payload = response.json()
    except Exception as error:
        log.warning("groups: %s failed (%s)", method, type(error).__name__)
        return None, "Telegram temporarily unavailable", {}
    if payload.get("ok"):
        return payload.get("result"), "", {}
    return None, payload.get("description") or "unknown error", payload.get("parameters") or {}


async def send_to_chat(chat_id: int, method: str, params: dict[str, Any]) -> bool:
    """Отправка с учётом того, что чат мог стать супергруппой или бота из него убрали."""
    result, error, extra = await _telegram(method, {"chat_id": int(chat_id), **params})
    if result is not None:
        return True
    if extra.get("migrate_to_chat_id"):
        new_id = int(extra["migrate_to_chat_id"])
        await asyncio.to_thread(_migrate, chat_id, new_id)
        result, error, _ = await _telegram(method, {"chat_id": new_id, **params})
        return result is not None
    text = error.lower()
    if any(marker in text for marker in _GONE):
        log.info("groups: chat %s unavailable (%s) — отключаем", chat_id, error)
        await asyncio.to_thread(deactivate, chat_id)
    return False


def settings_summary(settings: dict[str, Any], short_name: str = "") -> str:
    where = " · ".join(x for x in (settings["group"], short_name) if x)
    lines = [f"Группа: <b>{html.escape(where)}</b>"]
    lines.append(f"📅 Расписание: {'каждый день в ' + settings['time'] if settings['daily'] else 'не присылать'}")
    lines.append(f"🔔 Изменения в расписании: {'сообщать' if settings['changes'] else 'не сообщать'}")
    lines.append(f"📣 Реклама: {'включена' if settings['ads'] else 'выключена'}")
    return "\n".join(lines)


# ── Обработка событий бота (вызывается из telegram_link) ────────────────────

def _command(text: str, bot_username: str) -> tuple[str, str]:
    parts = (text or "").strip().split(maxsplit=1)
    if not parts or not parts[0].startswith("/"):
        return "", ""
    name, _, mention = parts[0][1:].partition("@")
    if mention and bot_username and mention.lower() != bot_username.lower():
        return "", ""        # команда другому боту
    return name.lower(), (parts[1].strip() if len(parts) > 1 else "")


def _short_name(institution: str) -> str:
    return (_STATE.get("short_name") or (lambda _: ""))(institution)


async def handle_group_message(message: dict[str, Any]) -> None:
    import telegram_link

    chat = message.get("chat") or {}
    chat_id = chat.get("id")
    if not chat_id:
        return
    if message.get("migrate_to_chat_id"):
        await asyncio.to_thread(_migrate, int(chat_id), int(message["migrate_to_chat_id"]))
        return
    command, argument = _command(message.get("text") or "", await telegram_link.bot_username())
    if command != "start":
        return
    user = message.get("from") or {}
    if not argument:
        await send_to_chat(chat_id, "sendMessage", {
            "text": "👋 Чтобы бот присылал расписание в этот чат, настройте его в мини-аппе Timora: "
                    "«Профиль → Бот в групповом чате».", "parse_mode": "HTML"})
        return
    settings, reason = await asyncio.to_thread(consume_invite, argument, int(chat_id), chat.get("title") or "",
                                               int(user.get("id") or 0))
    if not settings:
        await send_to_chat(chat_id, "sendMessage", {"text": reason})
        return
    log.info("groups: bot connected to chat %s", chat_id)
    await send_to_chat(chat_id, "sendMessage", {
        "parse_mode": "HTML", "disable_web_page_preview": True,
        "text": "✅ <b>Timora подключена к чату</b>\n" + settings_summary(settings, _short_name(settings["institution"]))
                + "\n\nИзменить настройки или убрать бота можно в мини-аппе Timora → Профиль."})


async def handle_my_chat_member(update: dict[str, Any]) -> None:
    chat = update.get("chat") or {}
    status = (update.get("new_chat_member") or {}).get("status")
    old_status = (update.get("old_chat_member") or {}).get("status")
    if chat.get("type") not in ("group", "supergroup") or not chat.get("id"):
        return
    if status in ("left", "kicked"):
        await asyncio.to_thread(deactivate, int(chat["id"]))
        log.info("groups: bot removed from chat %s", chat["id"])
        return
    added_by = int((update.get("from") or {}).get("id") or 0)
    if status in ("member", "administrator") and old_status in ("left", "kicked", None):
        # Добавили вручную, а не кнопкой из мини-аппа — подскажем, где настроить.
        if not await asyncio.to_thread(pending_invite_for, added_by):
            await send_to_chat(int(chat["id"]), "sendMessage", {
                "text": "👋 Я бот Timora. Чтобы я присылал сюда расписание, настройте меня в мини-аппе Timora: "
                        "«Профиль → Бот в групповом чате» — и добавьте в чат кнопкой оттуда."})


# ── Периодическая работа ────────────────────────────────────────────────────

def _normalize(lessons: list[Any]) -> list[dict[str, Any]]:
    import schedule_digest

    return schedule_digest.normalize_lessons(lessons)


def _hash(lessons: list[dict[str, Any]]) -> str:
    return hashlib.sha256(json.dumps(lessons, ensure_ascii=False, sort_keys=True).encode()).hexdigest()


def _minutes(value: str) -> int:
    hours, mins = value.split(":")
    return int(hours) * 60 + int(mins)


def _active_chats() -> list[sqlite3.Row]:
    connection = _connection()
    if not connection:
        return []
    try:
        return connection.execute("SELECT * FROM tg_group_chats WHERE active=1").fetchall()
    finally:
        connection.close()


def _claim(chat_id: int, column: str, key: str) -> bool:
    connection = _connection()
    if not connection:
        return False
    try:
        cursor = connection.execute(f"UPDATE tg_group_chats SET {column}=? WHERE chat_id=? AND active=1 AND {column}<>?",
                                    (key, int(chat_id), key))
        connection.commit()
        return cursor.rowcount == 1
    finally:
        connection.close()


async def _range(fetch: RangeFetcher, institution: str, group: str, start: date, end: date) -> dict[str, list]:
    payload = await fetch(institution, group, start.strftime("%d.%m.%Y"), end.strftime("%d.%m.%Y"))
    days = payload.get("days") if isinstance(payload, dict) else None
    if not isinstance(days, dict):
        raise RuntimeError("range without days")
    return {key: _normalize(value) for key, value in days.items() if isinstance(value, list)}


def _due(row: sqlite3.Row, time_text: str, moment: datetime) -> bool:
    minutes = moment.hour * 60 + moment.minute
    return 0 <= minutes - _minutes(time_text) <= DAILY_WINDOW // 60


async def run_daily(fetch: RangeFetcher, short_name: Callable[[str], str], banners: Callable[[], list[dict[str, Any]]],
                    moment: Optional[datetime] = None) -> dict[str, int]:
    import promo_banners
    import schedule_digest

    moment = moment or now_nsk()
    stats = {"daily": 0, "ads": 0}
    today = moment.date()
    for row in _active_chats():
        today_key = today.isoformat()
        if row["daily"] and _due(row, row["daily_time"], moment) and row["last_daily"] != today_key:
            evening = _minutes(row["daily_time"]) >= TOMORROW_FROM_HOUR * 60
            day = today + timedelta(days=1) if evening else today
            try:
                lessons = (await _range(fetch, row["institution"], row["study_group"], day, day)).get(day.strftime("%d.%m.%Y"))
            except Exception as error:
                log.warning("groups: schedule for chat %s unavailable (%s)", row["chat_id"], type(error).__name__)
            else:
                if lessons:
                    text = schedule_digest.format_digest(
                        lessons, day, row["study_group"], short_name(row["institution"]),
                        title="Пары на завтра" if evening else "Пары на сегодня",
                        footer="Настройки бота — в мини-аппе Timora → Профиль.")
                    if await send_to_chat(row["chat_id"], "sendMessage", {"text": text, "parse_mode": "HTML",
                                                                          "disable_web_page_preview": True}):
                        # Клейм после отправки: сорвавшийся фетч или Telegram не должен съедать день
                        # (цикл повторяет попытку каждую минуту, пока открыто трёхчасовое окно).
                        _claim(row["chat_id"], "last_daily", today_key)
                        stats["daily"] += 1
                else:
                    _claim(row["chat_id"], "last_daily", today_key)   # пустой день — сделанное дело
        ad_time = row["daily_time"] if row["daily"] else ADS_DEFAULT_TIME
        # В чат идёт центральный баннер: верхняя полоска рассчитана на экран мини-аппа.
        active_banners = [
            b for b in banners() if b.get("place", "main") == "main" and b.get("tg_file_id")
            and promo_banners.shown_for(b, row["institution"])
        ] if row["ads"] else []
        if active_banners and _due(row, ad_time, moment) and row["last_ad"] != today_key:
            banner = active_banners[today.toordinal() % len(active_banners)]
            if banner.get("tg_file_id") and await send_to_chat(row["chat_id"], "sendPhoto", {
                    "photo": banner["tg_file_id"], "caption": "Реклама",
                    "reply_markup": json.dumps({"inline_keyboard": [[{"text": "Подробнее", "url": banner["link"]}]]})}):
                _claim(row["chat_id"], "last_ad", today_key)          # и реклама — только после фактической отправки
                stats["ads"] += 1
    return stats


def _day_title(day: date) -> str:
    return f"{_WEEKDAYS[day.weekday()].capitalize()}, {day.day} {_MONTHS[day.month - 1]}"


def _fit(text: str, limit: int = 4000) -> str:
    """Сообщение Telegram — до 4096 символов. Режем по границе строки: обрезка посреди <b>…</b> или &amp;
    делает HTML неразборчивым, и Telegram отклоняет сообщение целиком."""
    if len(text) <= limit:
        return text
    cut = text.rfind("\n", 0, limit - 2)
    return text[:cut if cut > 0 else limit - 2].rstrip() + "\n…"


def _lesson_line(lesson: dict[str, Any]) -> str:
    time_range = lesson["start"] + (f"–{lesson['end']}" if lesson["end"] else "")
    parts = [f"{time_range} {lesson['name']}"]
    if lesson["room"]:
        parts.append(f"📍 {lesson['room']}")
    return html.escape(" · ".join(parts))


def describe_changes(old: list[dict[str, Any]], new: list[dict[str, Any]]) -> list[str]:
    """Строки «добавлена / отменена / изменилась» для одного дня."""
    def key(lesson):
        return (lesson["start"], lesson["name"].lower())
    before = {key(l): l for l in old}
    after = {key(l): l for l in new}
    lines = []
    for k, lesson in after.items():
        if k not in before:
            lines.append("➕ " + _lesson_line(lesson))
            continue
        was = before[k]
        diffs = []
        if was["room"] != lesson["room"]:
            diffs.append(f"ауд. {was['room'] or '—'} → {lesson['room'] or '—'}")
        if was["end"] != lesson["end"]:
            diffs.append(f"до {was['end'] or '—'} → {lesson['end'] or '—'}")
        if was["teachers"] != lesson["teachers"]:
            diffs.append(f"преподаватель: {', '.join(lesson['teachers']) or '—'}")
        if was["type"] != lesson["type"]:
            diffs.append(f"{was['type'] or '—'} → {lesson['type'] or '—'}")
        if diffs:
            lines.append("✏️ " + html.escape(f"{lesson['start']} {lesson['name']}: " + "; ".join(diffs)))
    for k, lesson in before.items():
        if k not in after:
            lines.append("➖ " + _lesson_line(lesson) + " — отменена")
    return lines


def _watch_store(institution: str, group: str, day_key: str, lessons: list[dict[str, Any]]) -> Optional[list[dict[str, Any]]]:
    """Сохраняет расписание дня и возвращает прежнее, если оно было и отличалось."""
    connection = _connection()
    if not connection:
        return None
    try:
        digest = _hash(lessons)
        row = connection.execute("SELECT hash, lessons FROM schedule_watch WHERE institution=? AND study_group=? AND day=?",
                                 (institution, group, day_key)).fetchone()
        if row and row["hash"] == digest:
            return None
        connection.execute(
            "INSERT INTO schedule_watch(institution, study_group, day, hash, lessons, updated_at) VALUES(?,?,?,?,?,?) "
            "ON CONFLICT(institution, study_group, day) DO UPDATE SET hash=excluded.hash, lessons=excluded.lessons, "
            "updated_at=excluded.updated_at",
            (institution, group, day_key, digest, json.dumps(lessons, ensure_ascii=False), time.time()))
        connection.execute("DELETE FROM schedule_watch WHERE updated_at < ?", (time.time() - 30 * 86400,))
        connection.commit()
        return json.loads(row["lessons"]) if row else None
    finally:
        connection.close()


async def run_changes(fetch: RangeFetcher, short_name: Callable[[str], str],
                      moment: Optional[datetime] = None, force: bool = False) -> int:
    moment = moment or now_nsk()
    if not force:
        if not CHANGES_HOURS[0] <= moment.hour < CHANGES_HOURS[1]:
            return 0
        if time.time() - _STATE["changes_at"] < CHANGES_EVERY:
            return 0
    _STATE["changes_at"] = time.time()
    watchers: dict[tuple[str, str], list[int]] = {}
    for row in _active_chats():
        if row["changes"]:
            watchers.setdefault((row["institution"], row["study_group"]), []).append(int(row["chat_id"]))
    # Группы, на изменения которых подписаны iPhone («Изменения в расписании» в настройках).
    push_groups: set[tuple[str, str]] = set()
    if _STATE.get("push_groups"):
        try:
            push_groups = set(await asyncio.to_thread(_STATE["push_groups"]))
        except Exception as error:
            log.warning("groups: push subscribers unavailable (%s)", type(error).__name__)
    for key in push_groups:
        watchers.setdefault(key, [])
    sent = 0
    today = moment.date()
    for (institution, group), chats in watchers.items():
        try:
            days = await _range(fetch, institution, group, today, today + timedelta(days=CHANGES_DAYS - 1))
        except Exception as error:
            log.warning("groups: changes check %s/%s skipped (%s)", institution, group, type(error).__name__)
            continue
        blocks = []
        for offset in range(CHANGES_DAYS):
            day = today + timedelta(days=offset)
            key = day.strftime("%d.%m.%Y")
            if key not in days:
                continue          # день не пришёл — это не повод считать пары отменёнными
            previous = await asyncio.to_thread(_watch_store, institution, group, key, days[key])
            if previous is None:
                continue
            lines = describe_changes(previous, days[key])
            if lines:
                blocks.append(f"<b>{_day_title(day)}</b>\n" + "\n".join(lines))
        if not blocks:
            continue
        where = " · ".join(x for x in (group, short_name(institution)) if x)
        text = f"🔔 <b>Изменения в расписании</b> · {html.escape(where)}\n\n" + "\n\n".join(blocks)
        for chat_id in chats:
            if await send_to_chat(chat_id, "sendMessage", {"text": _fit(text), "parse_mode": "HTML",
                                                           "disable_web_page_preview": True}):
                sent += 1
        if (institution, group) in push_groups and _STATE.get("push_notify"):
            body = html.unescape(re.sub(r"<[^>]+>", "", "\n".join(blocks)))
            try:
                await _STATE["push_notify"](institution, group, f"Изменения в расписании · {group}", body[:600])
            except Exception as error:
                log.warning("groups: push for %s/%s failed (%s)", institution, group, type(error).__name__)
    return sent


async def _loop(fetch: RangeFetcher, short_name: Callable[[str], str], banners: Callable[[], list[dict[str, Any]]]) -> None:
    await asyncio.sleep(40)
    while True:
        try:
            await run_daily(fetch, short_name, banners)
            await run_changes(fetch, short_name)
        except asyncio.CancelledError:
            raise
        except Exception as error:
            log.warning("groups: loop error: %r", error)
        await asyncio.sleep(60)


def start(fetch: RangeFetcher, short_name: Callable[[str], str], banners: Callable[[], list[dict[str, Any]]],
          push_groups: Optional[Callable[[], Any]] = None, push_notify: Optional[Callable[..., Any]] = None) -> None:
    _STATE["short_name"] = short_name
    _STATE["push_groups"], _STATE["push_notify"] = push_groups, push_notify
    if _STATE.get("task") is None:
        _STATE["task"] = asyncio.create_task(_loop(fetch, short_name, banners))


async def stop() -> None:
    task = _STATE.get("task")
    _STATE["task"] = None
    if task and not task.done():
        task.cancel()
        try:
            await task
        except BaseException:
            pass
