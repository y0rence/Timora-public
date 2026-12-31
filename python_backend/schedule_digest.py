"""
Ежедневная рассылка «пары на сегодня» в чат с ботом Timora (Telegram / ВКонтакте).

Студент включает её в профиле мини-аппа. Каждое утро (по умолчанию в 7:00 по Новосибирску),
если в этот день есть пары, бот присылает текстом: какая пара, во сколько и где.
В дни без пар ничего не приходит.

Надёжность:
- день «забирается» атомарным UPDATE до отправки, поэтому даже при перезапуске сервиса
  несколько обработчиков не отправят один дайджест одновременно;
- при подтверждённом отказе снимаем отметку. При неизвестном результате сохраняем её, чтобы не задвоить сообщение;
- если источник расписания недоступен, день не забирается и попытка повторится
  через несколько минут (но только до DIGEST_UNTIL_HOUR — позже расписание уже не нужно);
- если студент заблокировал бота, подписка выключается, чтобы не долбить API.
"""

from __future__ import annotations

import asyncio
import html
import logging
import os
import sqlite3
import time
from datetime import date, datetime
from typing import Any, Awaitable, Callable, Optional
from zoneinfo import ZoneInfo
import bot_i18n
import sqlite_db

log = logging.getLogger("native-api.digest")

NSK = ZoneInfo("Asia/Novosibirsk")
SEND_HOUR = int(os.environ.get("DIGEST_HOUR", "7"))
SEND_UNTIL_HOUR = int(os.environ.get("DIGEST_UNTIL_HOUR", "11"))
CHECK_EVERY = 300  # секунд между проверками

PLATFORMS = ("telegram", "vk")


_STATE: dict[str, Any] = {"db_path": "", "task": None}

# None — исход доставки неизвестен. blocked=True — пользователь запретил боту писать.
Sender = Callable[[str, int, str], Awaitable[tuple[bool | None, bool]]]
# (group, "dd.mm.yyyy", institution) -> ответ /schedule
ScheduleFetcher = Callable[[str, str, str], Awaitable[dict[str, Any]]]


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            "CREATE TABLE IF NOT EXISTS schedule_digest("
            "platform TEXT NOT NULL, user_id INTEGER NOT NULL, institution TEXT NOT NULL DEFAULT '', "
            "study_group TEXT NOT NULL DEFAULT '', enabled INTEGER NOT NULL DEFAULT 0, "
            "last_sent TEXT NOT NULL DEFAULT '', updated_at REAL NOT NULL DEFAULT 0, "
            "PRIMARY KEY(platform, user_id))"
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
        log.warning("digest: db unavailable: %r", error)
        return None


def now_nsk() -> datetime:
    return datetime.now(NSK)


# ── Настройка из мини-аппа ──────────────────────────────────────────────────

def status(platform: str, user_id: int) -> dict[str, Any]:
    connection = _connection()
    if not connection:
        return {"enabled": False}
    try:
        row = connection.execute(
            "SELECT enabled, institution, study_group FROM schedule_digest WHERE platform=? AND user_id=?",
            (platform, int(user_id)),
        ).fetchone()
    except sqlite3.Error:
        return {"enabled": False}
    finally:
        connection.close()
    if not row:
        return {"enabled": False}
    return {"enabled": bool(row["enabled"]), "institution": row["institution"], "group": row["study_group"]}


def save(platform: str, user_id: int, enabled: bool, institution: str, group: str,
         sent_today: Optional[str] = None) -> None:
    """Включает/выключает рассылку. `sent_today` — дата, за которую сообщение уже ушло
    (например, при включении расписание на сегодня отправлено сразу)."""
    if platform not in PLATFORMS:
        raise ValueError("unknown platform")
    connection = _connection()
    if not connection:
        raise RuntimeError("database unavailable")
    try:
        connection.execute(
            "INSERT INTO schedule_digest(platform, user_id, institution, study_group, enabled, last_sent, updated_at) "
            "VALUES(?,?,?,?,?,?,?) ON CONFLICT(platform, user_id) DO UPDATE SET "
            "institution=excluded.institution, study_group=excluded.study_group, enabled=excluded.enabled, "
            "last_sent=CASE WHEN excluded.last_sent<>'' THEN excluded.last_sent "
            "WHEN excluded.institution<>schedule_digest.institution OR excluded.study_group<>schedule_digest.study_group "
            "THEN '' ELSE schedule_digest.last_sent END, "
            "updated_at=excluded.updated_at",
            (platform, int(user_id), institution or "", (group or "").strip().upper(), 1 if enabled else 0,
             sent_today or "", time.time()),
        )
        connection.commit()
    finally:
        connection.close()


def update_target(platform: str, user_id: int, institution: str, group: str) -> None:
    """Студент сменил группу или вуз — рассылка идёт уже по новой, если она включена."""
    connection = _connection()
    if not connection:
        return
    try:
        normalized = (group or "").strip().upper()
        connection.execute(
            "UPDATE schedule_digest SET last_sent=CASE WHEN study_group<>? "
            "OR (?<>'' AND institution<>?) THEN '' ELSE last_sent END, "
            "study_group=?, institution=COALESCE(NULLIF(?, ''), institution), updated_at=? "
            "WHERE platform=? AND user_id=?",
            (normalized, institution or "", institution or "", normalized, institution or "",
             time.time(), platform, int(user_id)),
        )
        connection.commit()
    except sqlite3.Error as error:
        log.warning("digest: update_target failed: %r", error)
    finally:
        connection.close()


def forget(platform: str, user_id: int) -> None:
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("DELETE FROM schedule_digest WHERE platform=? AND user_id=?", (platform, int(user_id)))
        connection.commit()
    finally:
        connection.close()


# ── Текст сообщения ─────────────────────────────────────────────────────────

def _field(lesson: Any, name: str) -> Any:
    if isinstance(lesson, dict):
        return lesson.get(name)
    return getattr(lesson, name, None)


def _clean(value: Any) -> str:
    return " ".join(str(value or "").split())


def _parts(raw: Any) -> list[dict[str, Any]]:
    """Подгруппы пары: у каждой свой преподаватель и кабинет."""
    parts = []
    for part in raw or []:
        teachers = _field(part, "teachers") or []
        if isinstance(teachers, str):
            teachers = [teachers]
        parts.append({
            "subgroup": _clean(_field(part, "subgroup")),
            "room": _clean(_field(part, "room")),
            "teachers": [_clean(t) for t in teachers if _clean(t)],
        })
    return parts


def normalize_lessons(lessons: list[Any]) -> list[dict[str, Any]]:
    items = []
    for lesson in lessons or []:
        name = _clean(_field(lesson, "name"))
        start = _clean(_field(lesson, "start"))
        if not name or not start:
            continue
        teachers = _field(lesson, "teachers") or []
        if isinstance(teachers, str):
            teachers = [teachers]
        custom = _field(lesson, "custom")
        items.append({
            "start": start,
            "end": _clean(_field(lesson, "end")),
            "name": name,
            "type": _clean(_field(lesson, "type")),
            "room": _clean(_field(lesson, "room")),
            "teachers": [_clean(t) for t in teachers if _clean(t)],
            "subgroups": _parts(_field(lesson, "subgroups")),
            "status": _clean(_field(lesson, "status")),
            # Пара, добавленная старостой (group_lessons.py): в сообщении она подписана.
            "by": _clean(custom.get("by")) if isinstance(custom, dict) else "",
        })

    def minutes(value: str) -> int:
        try:
            hours, mins = value.split(":")[:2]
            return int(hours) * 60 + int(mins)
        except (ValueError, IndexError):
            return 24 * 60

    items.sort(key=lambda item: minutes(item["start"]))
    return items


def added_by(role: str) -> str:
    """Подпись пары, которую внёс староста («✏️ Добавил староста») — на языке получателя."""
    return bot_i18n.t("✏️ Добавил староста")          # заместитель подписывается так же — просто «староста»


def status_label(lesson: dict[str, Any]) -> str:
    label = {"canceled": "Отменена", "replaced": "Замена", "moved": "Перенесена"}.get(lesson.get("status"))
    return bot_i18n.t(label) if label else ""


def pairs_summary(lessons: list[dict[str, Any]]) -> str:
    active = [lesson for lesson in lessons if lesson.get("status") != "canceled"]
    if active:
        return bot_i18n.pairs_line(len(active), active[0]["start"])
    return bot_i18n.t("Все пары отменены") if lessons else ""


def format_digest(lessons: list[dict[str, Any]], day: date, group: str, institution_short: str = "",
                  rich: bool = True, title: str = "Пары на сегодня",
                  footer: str = "Отключить рассылку можно в профиле Timora.") -> str:
    """rich=True — HTML для Telegram, False — простой текст для ВКонтакте."""
    def bold(text: str) -> str:
        return f"<b>{html.escape(text)}</b>" if rich else text

    def plain(text: str) -> str:
        # Делим до экранирования, чтобы HTML-сущность не пересекла границу сообщения.
        chunks = [text[index:index + 550] for index in range(0, len(text), 550)]
        return "\n".join(html.escape(chunk) if rich else chunk for chunk in chunks)

    # Язык — получателя (bot_i18n.speaking в run_once): дни, предметы, ФИО и подписи переводятся здесь.
    heading = bot_i18n.day_title(day)
    where = " · ".join(part for part in (group, bot_i18n.t(institution_short)) if part)
    lines = [f"📅 {bold(bot_i18n.t(title))}", plain(f"{heading} · {where}" if where else heading),
             plain(pairs_summary(lessons)), ""]
    for index, lesson in enumerate(lessons, start=1):
        time_range = lesson["start"] + (f"–{lesson['end']}" if lesson["end"] else "")
        title = bot_i18n.lesson_title(lesson["name"], lesson["type"])
        lines.append(f"{bold(f'{index}. {time_range}')}")
        lines.append(plain(" · ".join(filter(None, (title, status_label(lesson))))))
        # Пара по подгруппам — кабинет и преподаватель у каждой свои, пишем построчно.
        for part in lesson.get("subgroups") or [{"subgroup": "", **lesson}]:
            details = []
            if part["room"]:
                details.append(f"📍 {bot_i18n.room(part['room'])}")
            if part["teachers"]:
                details.append(bot_i18n.person(", ".join(part["teachers"])))
            if part["subgroup"]:
                details.insert(0, bot_i18n.t(part["subgroup"]))
            if details:
                lines.append(plain(" · ".join(details)))
        if lesson.get("by"):
            lines.append(plain(added_by(lesson["by"])))
        lines.append("")
    if footer:
        lines.append(plain(bot_i18n.t(footer)))
    return "\n".join(line for i, line in enumerate(lines) if line or (i > 0 and lines[i - 1])).strip()


# ── Отправка ────────────────────────────────────────────────────────────────

# Ошибки, после которых писать человеку бессмысленно: бот заблокирован, чат удалён,
# сообщения от сообщества запрещены. Остальные (сеть, лимиты) — временные.
_TG_BLOCKED = ("blocked by the user", "user is deactivated", "chat not found", "bot can't initiate",
               "forbidden")
_VK_BLOCKED = ("without permission", "privacy", "can't send messages", "user is blocked", "deactivated")


def _blocked(error: Optional[str], markers: tuple[str, ...]) -> bool:
    text = (error or "").lower()
    return any(marker in text for marker in markers)


async def send_digest(platform: str, user_id: int, text: str, send: Sender) -> tuple[bool | None, bool]:
    from bot_keyboard import _line_pages

    sent_any = False
    for page in _line_pages(text.splitlines()):
        delivered, blocked = await send(platform, user_id, page)
        if not delivered:
            # Уже показанную часть повторно не отправляем.
            return (None if sent_any else delivered), blocked
        sent_any = True
    return sent_any, False


async def send_message(platform: str, user_id: int, text: str, with_off_button: bool = True) -> tuple[bool | None, bool]:
    """(доставлено, писать запрещено). Модули ботов импортируем здесь, чтобы не было
    циклического импорта: telegram_link сам обращается к рассылке из кнопки «Не присылать»."""
    import json
    import secrets

    if platform == "telegram":
        import telegram_link

        keyboard = [[{"text": "🚀 Открыть Timora", "web_app": {"url": telegram_link.MINIAPP_URL}}]]
        if with_off_button:
            keyboard.append([{"text": "🔕 Не присылать расписание", "callback_data": "digest_off"}])
        result, error = await telegram_link._call_raw("sendMessage", {
            "chat_id": int(user_id), "text": text, "parse_mode": "HTML", "disable_web_page_preview": True,
            "reply_markup": json.dumps({"inline_keyboard": keyboard}),
        })
        if result is None and error in (None, "Telegram temporarily unavailable"):
            return None, False
        return result is not None, result is None and _blocked(error, _TG_BLOCKED)
    if platform == "vk":
        import vk_link

        result, error = await vk_link.call("messages.send", {
            "peer_id": int(user_id), "message": text, "dont_parse_links": 1, "disable_mentions": 1,
            "random_id": 1 + secrets.randbelow(1_999_999_999),
        }, token=vk_link.group_token())
        if result is None and error in (None, "VK временно недоступен"):
            return None, False
        return result is not None, result is None and _blocked(error, _VK_BLOCKED)
    return False, False

async def lessons_for(fetch: ScheduleFetcher, institution: str, group: str, day: date) -> list[dict[str, Any]]:
    """Бросает исключение, если расписание получить не удалось: пустой ответ от
    упавшего источника нельзя выдавать за «сегодня пар нет»."""
    payload = await fetch(group, day.strftime("%d.%m.%Y"), institution)
    if not isinstance(payload, dict) or not isinstance(payload.get("lessons"), list):
        raise RuntimeError("schedule payload without lessons")
    if payload.get("source") == "soon":
        raise RuntimeError("schedule source unavailable")
    return normalize_lessons(payload["lessons"])


def _due(today: str) -> list[sqlite3.Row]:
    connection = _connection()
    if not connection:
        return []
    try:
        return connection.execute(
            "SELECT platform, user_id, institution, study_group, last_sent, updated_at FROM schedule_digest "
            "WHERE enabled=1 AND study_group<>'' AND last_sent<>? ORDER BY institution, study_group",
            (today,),
        ).fetchall()
    except sqlite3.Error:
        return []
    finally:
        connection.close()


def _claim(row: sqlite3.Row, today: str) -> bool:
    connection = _connection()
    if not connection:
        return False
    try:
        cursor = connection.execute(
            "UPDATE schedule_digest SET last_sent=? WHERE platform=? AND user_id=? AND enabled=1 AND last_sent<>? "
            "AND institution=? AND study_group=? AND updated_at=?",
            (today, row["platform"], row["user_id"], today, row["institution"], row["study_group"], row["updated_at"]),
        )
        connection.commit()
        return cursor.rowcount == 1
    finally:
        connection.close()


def _reject(row: sqlite3.Row, today: str, blocked: bool) -> None:
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            "UPDATE schedule_digest SET enabled=?, last_sent=?, updated_at=? "
            "WHERE platform=? AND user_id=? AND last_sent=? AND updated_at=?",
            (int(not blocked), row["last_sent"], time.time(), row["platform"],
             row["user_id"], today, row["updated_at"]),
        )
        connection.commit()
    finally:
        connection.close()


async def run_once(fetch: ScheduleFetcher, send: Sender, short_name: Callable[[str], str],
                   moment: Optional[datetime] = None, pause: float = 0.05) -> dict[str, int]:
    moment = moment or now_nsk()
    stats = {"sent": 0, "empty": 0, "failed": 0, "blocked": 0}
    if not (SEND_HOUR <= moment.hour < SEND_UNTIL_HOUR):
        return stats
    day = moment.date()
    today = day.isoformat()
    # Одна группа — один запрос расписания на всех её подписчиков.
    cache: dict[tuple[str, str], Optional[list[dict[str, Any]]]] = {}
    for row in _due(today):
        key = (row["institution"], row["study_group"])
        if key not in cache:
            try:
                cache[key] = await lessons_for(fetch, key[0], key[1], day)
            except Exception as error:
                log.warning("digest: schedule %s/%s unavailable (%s)", key[0], key[1], type(error).__name__)
                cache[key] = None
        lessons = cache[key]
        if lessons is None:
            stats["failed"] += 1        # повторим на следующей проверке
            continue
        if not lessons:
            if _claim(row, today):
                stats["empty"] += 1     # пар нет — ничего не шлём
            continue
        with bot_i18n.speaking(row["platform"], row["user_id"]):
            await bot_i18n.prepare([value for lesson in lessons for value in (lesson["name"], lesson["type"])],
                                   actor="digest")
            text = format_digest(lessons, day, row["study_group"], short_name(row["institution"]),
                                 rich=row["platform"] == "telegram")
            if not _claim(row, today):
                continue
            try:
                ok, blocked = await send_digest(row["platform"], int(row["user_id"]), text, send)
            except Exception as error:
                log.warning("digest: исход доставки неизвестен (%s)", type(error).__name__)
                ok, blocked = None, False
        if ok:
            stats["sent"] += 1
        elif blocked:
            stats["blocked"] += 1
            _reject(row, today, blocked=True)
        else:
            stats["failed"] += 1
            if ok is False:
                _reject(row, today, blocked=False)
        await asyncio.sleep(pause)      # лимиты API ботов: не больше ~20 сообщений в секунду
    if any(stats.values()):
        log.info("digest %s: %s", today, stats)
    return stats


async def _loop(fetch: ScheduleFetcher, send: Sender, short_name: Callable[[str], str]) -> None:
    await asyncio.sleep(30)             # даём сервису прогреть кэш расписания после старта
    while True:
        try:
            await run_once(fetch, send, short_name)
        except asyncio.CancelledError:
            raise
        except Exception as error:
            log.warning("digest: run failed: %r", error)
        await asyncio.sleep(CHECK_EVERY)


def start(fetch: ScheduleFetcher, send: Sender, short_name: Callable[[str], str]) -> None:
    if _STATE.get("task") is None:
        _STATE["task"] = asyncio.create_task(_loop(fetch, send, short_name))


async def stop() -> None:
    task = _STATE.get("task")
    _STATE["task"] = None
    if task and not task.done():
        task.cancel()
        try:
            await task
        except BaseException:
            pass
