"""
Статистика Timora: кто заходит и сколько раз запускают, плюс утренний отчёт в Telegram.

Учёт:
- «запуск» мини-аппа — первичное открытие /api/mini/session;
- «запуск» приложения — первый запрос устройства после 30 минут тишины: сворачивание
  на минуту новым запуском не считается, а утреннее и вечернее открытие — считаются;
- «заходил за день» — был хотя бы один запрос за сутки (по Новосибирску).

Люди считаются один раз: устройство, привязанное к аккаунту, и тот же человек в
мини-аппе Telegram/ВК сводятся к одному пользователю. Гостевые устройства без
аккаунта — отдельные пользователи.

Отчёт за прошедшие сутки уходит в 7:00 по Новосибирску в чаты из
STATS_TELEGRAM_CHAT_IDS (через запятую). Никаких персональных данных в нём нет.
"""

from __future__ import annotations

import asyncio
import bisect
import html
import json
import logging
import os
import re
import sqlite3
import time
from datetime import date, datetime, timedelta
from pathlib import Path
from statistics import median
from typing import Any, Callable, Optional
from zoneinfo import ZoneInfo

import institutions
import sqlite_db

log = logging.getLogger("native-api.stats")

NSK = ZoneInfo("Asia/Novosibirsk")
LAUNCH_GAP = 30 * 60        # тишина, после которой запрос приложения — новый запуск
# Мини-апп при открытии может дёрнуть /session дважды (повторная проверка подписки через
# пару секунд) — такие вызовы подряд считаются одним запуском.
MINI_RELAUNCH = 120
REPORT_HOUR = int(os.environ.get("STATS_REPORT_HOUR", "7"))
# Расписание СибГУТИ собирается с сайта раз в два дня; третий день без сбора — уже сбой.
SYNC_STALE_AFTER = 3 * 24 * 3600
# Вузы, чей снимок делается вручную с Mac (tools/sync_from_mac.sh): {id: сколько дней можно без выгрузки}.
MANUAL_SYNC_DAYS: dict[str, int] = {}     # СибГИУ с 20.10.2026 обходится с сервера через прокси (timora-html-sync-sibsiu.timer)
# Обход прошёл, но прокси часто подводили или сайт ограничивал запросы: пора добавить прокси или запасной путь.
NETWORK_PROXY_WARN = 20
# Сбои прокси считаем долей от всех запросов обхода: 20 сбоев из 5 тысяч (КГПУ, все 259 групп скачаны) — шум, а не причина
# писать владельцу. Вес имеет сочетание «много сбоев и заметная доля».
NETWORK_PROXY_SHARE = 0.02
NETWORK_RATE_WARN = 5

# Настоящие id устройств: UUID (iOS) или 22 символа base64url (Android). Всё остальное —
# ручные проверки и тестовые сессии, в статистику они не попадают.
_DEVICE_ID = re.compile(r"^([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}|[A-Za-z0-9_-]{22})$")

_WEEKDAYS = ("понедельник", "вторник", "среда", "четверг", "пятница", "суббота", "воскресенье")
_MONTHS = ("января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа",
           "сентября", "октября", "ноября", "декабря")

# Подозрительные аккаунты (21.10.2026): пустой профиль (ни мессенджера, ни входа через Apple/Google/Яндекс, ни ЭИОС),
# созданный «пачкой» — не меньше SUSPICIOUS_BURST таких за SUSPICIOUS_WINDOW секунд, — или с демо-вузом съёмочной
# сборки. Так выглядят тестовые запуски и накрутка. Их не удаляем, только показываем отдельно в /static и отчёте.
SUSPICIOUS_BURST = 5
SUSPICIOUS_WINDOW = 10 * 60
TEST_INSTITUTIONS = {"demo"}

SCREEN_KEEP_DAYS = 120
SCREEN_PLATFORMS = {"android": "Android", "ios": "iOS", "mini": "Мини-апп"}
SCREEN_CODE = re.compile(r"^[a-z][a-z0-9_.\-]{0,39}$")
MAX_SCREENS_PER_ACTOR_DAY = 80      # защита от мусора: у человека не бывает больше экранов, чем есть в приложении
SCREEN_REPEAT = 1.5                 # тот же экран подряд за столько секунд — один просмотр (повторная перерисовка)

_STATE: dict[str, Any] = {"db_path": "", "task": None}
_SCREEN_LAST: dict[tuple[str, str], tuple[str, float]] = {}


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    _SCREEN_LAST.clear()
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("BEGIN IMMEDIATE")
        connection.execute(
            "CREATE TABLE IF NOT EXISTS usage_daily(day TEXT NOT NULL, actor TEXT NOT NULL, "
            "launches INTEGER NOT NULL DEFAULT 0, last_at REAL NOT NULL DEFAULT 0, PRIMARY KEY(day, actor))"
        )
        if "last_mini_open" not in _columns(connection, "usage_daily"):
            connection.execute("ALTER TABLE usage_daily ADD COLUMN last_mini_open REAL NOT NULL DEFAULT 0")
        connection.execute("CREATE INDEX IF NOT EXISTS idx_usage_actor_day ON usage_daily(actor, day)")
        # Запуски до появления учёта, восстановленные из журнала сервера.
        connection.execute("CREATE TABLE IF NOT EXISTS usage_legacy(day TEXT PRIMARY KEY, launches INTEGER NOT NULL)")
        connection.execute("CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT)")
        connection.execute(
            "CREATE TABLE IF NOT EXISTS stats_delivery(day TEXT NOT NULL, chat_id INTEGER NOT NULL, "
            "claimed_at REAL NOT NULL, delivered INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(day, chat_id))"
        )
        # Просмотры экранов (13.10.2026): день · платформа · экран · кто · сколько раз. Только коды экранов, без содержимого.
        connection.execute(
            "CREATE TABLE IF NOT EXISTS screen_daily(day TEXT NOT NULL, platform TEXT NOT NULL, screen TEXT NOT NULL, "
            "actor TEXT NOT NULL, views INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(day, platform, screen, actor))")
        connection.execute("DELETE FROM screen_daily WHERE day < ?",
                           ((datetime.now(NSK).date() - timedelta(days=SCREEN_KEEP_DAYS)).isoformat(),))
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
        log.warning("stats: db unavailable: %r", error)
        return None


def nsk_day(moment: float) -> str:
    return datetime.fromtimestamp(moment, NSK).date().isoformat()


# ── Учёт ────────────────────────────────────────────────────────────────────

def trackable(actor: str) -> bool:
    if actor.startswith(("mini:telegram:", "mini:vk:")):
        return bool(re.fullmatch(r"[1-9][0-9]*", actor.rsplit(":", 1)[1]))
    return actor.startswith("device:") and bool(_DEVICE_ID.fullmatch(actor[len("device:"):]))


def _record(actor: str, launch: Optional[bool], now: float, *, mini_open: bool = False) -> None:
    """launch=None — решить по паузе (приложения), True/False — явно (мини-апп)."""
    connection = _connection()
    if not connection:
        return
    try:
        day = nsk_day(now)
        with connection:
            connection.execute("BEGIN IMMEDIATE")
            if launch is None or mini_open:
                if mini_open:
                    latest = connection.execute(
                        "SELECT last_mini_open FROM usage_daily WHERE actor=? AND last_mini_open>0 "
                        "ORDER BY day DESC LIMIT 1", (actor,)).fetchone()
                    gap = MINI_RELAUNCH
                else:
                    latest = connection.execute(
                        "SELECT last_at FROM usage_daily WHERE actor=? ORDER BY day DESC LIMIT 1", (actor,)).fetchone()
                    gap = LAUNCH_GAP
                launch = latest is None or now - float(latest[0]) >= gap
            connection.execute(
                "INSERT INTO usage_daily(day, actor, launches, last_at, last_mini_open) VALUES(?,?,?,?,?) "
                "ON CONFLICT(day, actor) DO UPDATE SET launches=launches+excluded.launches, "
                "last_at=MAX(last_at, excluded.last_at), last_mini_open=MAX(last_mini_open, excluded.last_mini_open)",
                (day, actor, int(bool(launch)), now, now if mini_open else 0),
            )
    except sqlite3.Error as error:
        log.warning("stats: record failed: %r", error)
    finally:
        connection.close()


async def observe(actor: str, path: str, now: Optional[float] = None, *, refresh: bool = False) -> None:
    """Регистрирует успешный запрос. Время и счётчики сохраняются вместе, включая границу суток."""
    if not actor or not trackable(actor):
        return
    is_mini = actor.startswith("mini:")
    await asyncio.to_thread(_record, actor, False if is_mini else None,
                            time.time() if now is None else now,
                            mini_open=is_mini and path == "/api/mini/session" and not refresh)


# ── Экраны ──────────────────────────────────────────────────────────────────

# Человеческие названия экранов; чего тут нет, показывается кодом как есть.
SCREEN_LABELS = {
    "home": "Главная", "schedule": "Расписание", "study": "Учёба", "profile": "Профиль",
    "institution": "Выбор вуза", "group": "Выбор группы", "editprofile": "Редактирование профиля",
    "settings": "Настройки", "deleteaccount": "Удаление аккаунта", "attendance": "Посещаемость",
    "apply": "Заявка в группу", "myattendance": "Моя посещаемость", "myatt": "Моя посещаемость",
    "cabinet": "Кабинет старосты", "starosta": "Кабинет старосты", "journal": "Журнал посещаемости",
    "eios": "ЭИОС", "telegram": "Привязка Telegram", "vk": "Привязка ВКонтакте", "map": "Карта",
    "certificates": "Справки", "certs": "Справки", "certificate": "Статус справки", "report": "Сообщить о проблеме",
    "faq": "Вопросы и ответы", "privategrades": "Частные таблицы оценок", "grades": "Оценки", "exams": "Пересдачи и экзамены",
    "connect": "Вход через Timora", "connectedapps": "Подключённые приложения", "coursetasks": "Задания ЭИОС",
    "teachers": "Преподаватели", "teacher": "Расписание преподавателя", "subject": "Предмет", "chats": "Чаты групп",
    "lessons": "Редактор пар старосты", "notes": "Заметки",
}


DOWNLOAD_OFFER_EVENTS = frozenset({"download_offer", "download_ios", "download_android", "download_dismiss"})

def screen_label(code: str) -> str:
    return SCREEN_LABELS.get(code, code)


def clean_screen(value: Any) -> str:
    """Код экрана из запроса: «teacher:Иванов» → «teacher» (аргументы маршрута не нужны и могут содержать имена)."""
    code = str(value or "").strip().split(":", 1)[0].strip().lower()
    return code if SCREEN_CODE.match(code) else ""


def record_screen(actor: str, platform: str, screen: Any, now: Optional[float] = None) -> bool:
    """Один просмотр экрана. False — отброшено (чужой актор, неизвестная платформа, мусор, повтор за 1,5 с)."""
    code = clean_screen(screen)
    platform = (platform or "").lower()
    if not code or platform not in SCREEN_PLATFORMS or not trackable(actor):
        return False
    if (platform == "mini") != actor.startswith("mini:"):
        return False                              # приложение не может писать за мини-апп и наоборот
    if code in DOWNLOAD_OFFER_EVENTS and platform != "mini":
        return False
    now = now or time.time()
    last = _SCREEN_LAST.get((actor, platform))
    if last and last[0] == code and now - last[1] < SCREEN_REPEAT:
        return False
    _SCREEN_LAST[(actor, platform)] = (code, now)
    if len(_SCREEN_LAST) > 20000:
        _SCREEN_LAST.clear()
    connection = _connection()
    if not connection:
        return False
    try:
        day = nsk_day(now)
        known = connection.execute("SELECT COUNT(*) FROM screen_daily WHERE day=? AND platform=? AND actor=?",
                                   (day, platform, actor)).fetchone()[0]
        exists = connection.execute("SELECT 1 FROM screen_daily WHERE day=? AND platform=? AND screen=? AND actor=?",
                                    (day, platform, code, actor)).fetchone()
        if not exists and known >= MAX_SCREENS_PER_ACTOR_DAY:
            return False
        connection.execute(
            "INSERT INTO screen_daily(day, platform, screen, actor, views) VALUES(?,?,?,?,1) "
            "ON CONFLICT(day, platform, screen, actor) DO UPDATE SET views=views+1", (day, platform, code, actor))
        connection.commit()
        return True
    except sqlite3.Error as error:
        log.warning("stats: screen failed: %r", error)
        return False
    finally:
        connection.close()


def collect_screens(days: int, today: Optional[date] = None) -> dict[str, Any]:
    """Просмотры экранов за последние `days` суток (включая сегодня), по платформам: экран → просмотры и люди."""
    days = max(1, min(int(days or 7), 90))
    today = today or datetime.now(NSK).date()
    first = (today - timedelta(days=days - 1)).isoformat()
    connection = _connection()
    if not connection:
        raise RuntimeError("database unavailable")
    try:
        tables = _tables(connection)
        devices, social = _person_maps(connection, tables)
        rows = connection.execute(
            "SELECT platform, screen, actor, SUM(views) AS views FROM screen_daily WHERE day >= ? AND day <= ? "
            "GROUP BY platform, screen, actor", (first, today.isoformat())).fetchall()
        since = connection.execute("SELECT MIN(day) FROM screen_daily").fetchone()[0]
    finally:
        connection.close()
    result: dict[str, Any] = {"days": days, "since": since or "", "platforms": {}}
    offer_events: dict[str, set[str]] = {}
    for platform in SCREEN_PLATFORMS:
        screens: dict[str, dict[str, Any]] = {}
        people: set[str] = set()
        for row in rows:
            if row["platform"] != platform:
                continue
            person = _person(row["actor"], devices, social)
            code = row["screen"]
            if code in DOWNLOAD_OFFER_EVENTS:
                if platform == "mini":
                    offer_events.setdefault(code, set()).add(person)
                continue
            people.add(person)
            item = screens.setdefault(code, {"views": 0, "people": set()})
            item["views"] += int(row["views"])
            item["people"].add(person)
        ranked = sorted(({"screen": code, "views": data["views"], "people": len(data["people"])} for code, data in screens.items()),
                        key=lambda item: (-item["views"], -item["people"], item["screen"]))
        result["platforms"][platform] = {"screens": ranked, "views": sum(item["views"] for item in ranked), "people": len(people)}
        if shown := offer_events.get("download_offer"):
            ios = offer_events.get("download_ios", set()) & shown
            android = offer_events.get("download_android", set()) & shown
            dismissed = offer_events.get("download_dismiss", set()) & shown
            result["download_offer"] = {"shown": len(shown), "ios": len(ios), "android": len(android),
                                        "clicked": len(ios | android), "dismissed": len(dismissed)}
    return result


def format_screens(data: dict[str, Any], top: int = 12, bottom: int = 5) -> str:
    """Отчёт для ./allstatick: по каждой платформе — самые частые экраны и самые редкие."""
    days = data["days"]
    period = "сегодня" if days == 1 else f"последние {days} {_plural(days, 'день', 'дня', 'дней')}"
    lines = [f"📊 <b>Экраны Timora</b> — {period}"]
    empty = True
    for platform, title in SCREEN_PLATFORMS.items():
        block = data["platforms"].get(platform) or {"screens": [], "views": 0, "people": 0}
        screens = block["screens"]
        icon = {"android": "🤖", "ios": "🍎", "mini": "💬"}[platform]
        if not screens:
            lines += ["", f"{icon} <b>{title}</b> — данных пока нет"]
            continue
        empty = False
        lines += ["", f"{icon} <b>{title}</b> — {_fmt(block['views'])} {_plural(block['views'], 'просмотр', 'просмотра', 'просмотров')}, "
                      f"{_fmt(block['people'])} {_plural(block['people'], 'человек', 'человека', 'человек')}"]
        shown = screens[:top]
        for index, item in enumerate(shown, 1):
            lines.append(f"{index}. {html.escape(screen_label(item['screen']))} — {_fmt(item['views'])} · "
                         f"{_fmt(item['people'])} чел.")
        rest = [item for item in screens[top:]]
        if rest:
            tail = rest[-bottom:]
            lines.append("<i>Реже всего:</i>")
            for item in reversed(tail):
                lines.append(f"• {html.escape(screen_label(item['screen']))} — {_fmt(item['views'])} · {_fmt(item['people'])} чел.")
        elif len(screens) > 1:
            lines.append(f"<i>Реже всего:</i> {html.escape(screen_label(screens[-1]['screen']))} — {_fmt(screens[-1]['views'])}")
    if empty:
        lines += ["", "Учёт экранов включён недавно — данные появятся, когда люди откроют приложения с обновлением "
                      "(мини-апп — сразу)."]
    elif data.get("since") and data["since"] > (datetime.now(NSK).date() - timedelta(days=days - 1)).isoformat():
        lines += ["", f"<i>Учёт идёт с {data['since']}: раньше экраны не записывались.</i>"]
    if offer := data.get("download_offer"):
        rate = f"{100 * offer['clicked'] / offer['shown']:.1f}".replace(".", ",")
        lines += ["", "<b>Скачать Timora из мини-аппа</b>",
                  f"Увидели: {_fmt(offer['shown'])} · перешли: {_fmt(offer['clicked'])} ({rate}%) "
                  f"· закрыли: {_fmt(offer['dismissed'])}",
                  f"App Store: {_fmt(offer['ios'])} · Android: {_fmt(offer['android'])}"]
    lines += ["", "Другой срок: <code>./allstatick 30</code> (дней, до 90)."]
    return "\n".join(lines)


# ── Отчёт ───────────────────────────────────────────────────────────────────

def _day_bounds(day: date) -> tuple[float, float]:
    start = datetime(day.year, day.month, day.day, tzinfo=NSK)
    return start.timestamp(), (start + timedelta(days=1)).timestamp()


def _tables(connection: sqlite3.Connection) -> set[str]:
    return {row[0] for row in connection.execute("SELECT name FROM sqlite_master WHERE type='table'")}


def _person_maps(connection: sqlite3.Connection, tables: set[str]) -> tuple[dict[str, str], dict[str, str]]:
    """device_id -> user_id и 'telegram:ID'/'vk:ID' -> user_id."""
    devices: dict[str, str] = {}
    social: dict[str, str] = {}
    if "users" in tables:
        for row in connection.execute("SELECT id, device_id, tg_user_id, vk_user_id FROM users"):
            if row["device_id"]:
                devices[row["device_id"]] = row["id"]
            if row["tg_user_id"]:
                social[f"telegram:{row['tg_user_id']}"] = row["id"]
            if row["vk_user_id"]:
                social[f"vk:{row['vk_user_id']}"] = row["id"]
    if "user_devices" in tables:
        for row in connection.execute("SELECT device_id, user_id FROM user_devices"):
            devices[row["device_id"]] = row["user_id"]
    return devices, social


def _person(actor: str, devices: dict[str, str], social: dict[str, str]) -> str:
    if actor.startswith("device:"):
        device = actor[len("device:"):]
        return f"user:{devices[device]}" if device in devices else actor
    key = actor[len("mini:"):]
    return f"user:{social[key]}" if key in social else actor


def growth_projection(weeks: list[int]) -> dict[int, tuple[int, int, int]]:
    if len(weeks) != 4 or min(weeks) < 20:
        return {}
    increments = [after - before for before, after in zip(weeks, weeks[1:])]
    rates = (min(increments), median(increments), max(increments))
    return {days: tuple(max(0, round(weeks[-1] + rate * days / 7)) for rate in rates) for days in (7, 30)}


def _weekend_activity(weeks, totals, coverage, daily, weekly_prediction):
    complete = [(span, total) for span, total, observed in zip(weeks, totals, coverage, strict=True)
                if observed == 7 and total > 0]
    if len(complete) < 2:
        return {}, []
    counts = [[] for _ in range(7)]
    shares = [[] for _ in range(7)]
    for span, total in complete:
        for day in span:
            amount = len(daily[day.isoformat()])
            counts[day.weekday()].append(amount)
            shares[day.weekday()].append(amount / total)
    averages = {
        "workday": sum(sum(values) for values in counts[:5]) / (5 * len(complete)),
        "saturday": sum(counts[5]) / len(complete),
        "sunday": sum(counts[6]) / len(complete),
    }
    forecast = []
    if weekly_prediction is not None:
        last_day = weeks[-1][-1]
        for offset in range(1, 8):
            day = last_day + timedelta(days=offset)
            if day.weekday() >= 5:
                forecast.append((day, round(weekly_prediction * median(shares[day.weekday()]))))
    return averages, forecast


def completed_audience(connection, last_day: date, identity, flagged: set[str]) -> dict[str, Any]:
    """Сводка по одной и той же истории для утреннего отчёта, рекламодателей и тарифов."""
    days = [last_day - timedelta(days=offset) for offset in range(29, -1, -1)]
    daily: dict[str, set[str]] = {}
    if "usage_daily" in _tables(connection):
        rows = connection.execute("SELECT actor,day FROM usage_daily WHERE day BETWEEN ? AND ?",
                                  (days[0].isoformat(), last_day.isoformat()))
        for row in rows:
            if not trackable(row["actor"]):
                continue
            people = daily.setdefault(row["day"], set())
            person = _person(row["actor"], *identity)
            if person not in flagged:
                people.add(person)

    weeks = [days[offset:offset + 7] for offset in range(2, 30, 7)]
    audiences, coverage = [], []
    for span in weeks:
        recorded = [daily[day.isoformat()] for day in span if day.isoformat() in daily]
        audiences.append(set().union(*recorded))
        coverage.append(len(recorded))
    latest, previous = audiences[-1], audiences[-2]
    totals = [len(people) for people in audiences]
    projection = growth_projection(totals) if all(days_recorded == 7 for days_recorded in coverage) else {}
    prediction = projection[7][1] if projection else None
    weekend_averages, weekend_forecast = _weekend_activity(weeks, totals, coverage, daily, prediction)
    same_weekday = daily.get((last_day - timedelta(days=7)).isoformat())
    return {
        "audience_7": len(latest), "audience_30": len(set().union(*daily.values())), "previous_7": len(previous),
        "average_dau": sum(len(daily[day.isoformat()]) for day in weeks[-1] if day.isoformat() in daily) / 7
        if coverage[-1] == 7 else None,
        "returning": len(latest & previous), "entered": len(latest - previous), "left": len(previous - latest),
        "comparable": coverage[-2:] == [7, 7],
        "weekly_audience": [{"start": span[0], "end": span[-1], "people": people, "days_recorded": observed}
                            for span, people, observed in zip(weeks, totals, coverage, strict=True)],
        "growth_projection": projection,
        "same_weekday_visitors": len(same_weekday) if same_weekday is not None else None,
        "weekend_averages": weekend_averages, "weekend_forecast": weekend_forecast,
        "usage_available": bool(daily), "days_recorded_30": len(daily),
    }


def _columns(connection: sqlite3.Connection, table: str) -> set[str]:
    return {row[1] for row in connection.execute(f"PRAGMA table_info({table})")}


def _profile_institutions(connection: sqlite3.Connection, tables: set[str]) -> dict[str, str]:
    """user_id -> вуз из общего профиля (profile_sync)."""
    if "profile_extras" not in tables:
        return {}
    return {row["user_id"]: row["institution"] for row in
            connection.execute("SELECT user_id, institution FROM profile_extras WHERE institution<>''")}


def suspicious_accounts(connection: sqlite3.Connection, tables: set[str],
                        profile: Optional[dict[str, str]] = None) -> dict[str, float]:
    """Подозрительные аккаунты: {user_id: created_at}. Правила — у SUSPICIOUS_BURST."""
    if "users" not in tables:
        return {}
    have = _columns(connection, "users")
    identity = [column for column in ("tg_user_id", "vk_user_id", "apple_user_id", "google_sub", "yandex_id",
                                      "eios_login_idx") if column in have]
    missing = [f"COALESCE({column}, '')=''" for column in identity]
    if "email_verified_at" in have:
        missing.append("COALESCE(email_verified_at, 0)<=0")
    empty = " AND ".join(missing) or "1"
    rows = connection.execute(f"SELECT id, created_at FROM users WHERE {empty}").fetchall()
    profile = _profile_institutions(connection, tables) if profile is None else profile
    found = {row["id"]: float(row["created_at"] or 0) for row in rows
             if profile.get(row["id"]) in TEST_INSTITUTIONS}
    timed = sorted((float(row["created_at"]), row["id"]) for row in rows if row["created_at"])
    times = [at for at, _ in timed]
    stop = 0
    for index, (at, user_id) in enumerate(timed):
        end = bisect.bisect_right(times, at + SUSPICIOUS_WINDOW, lo=index)
        if end - index >= SUSPICIOUS_BURST:
            stop = max(stop, end)
        if index < stop:
            found[user_id] = at
    return found


def _burst_ranges(moments: list[float], day: date) -> str:
    """«21:28–21:36» — когда шли подозрительные регистрации за день (по Новосибирску)."""
    if not moments:
        return ""
    moments = sorted(moments)
    ranges, first, last = [], moments[0], moments[0]
    for moment in moments[1:]:
        if moment - last > SUSPICIOUS_WINDOW:
            ranges.append((first, last))
            first = moment
        last = moment
    ranges.append((first, last))
    clock = lambda value: datetime.fromtimestamp(value, NSK).strftime("%H:%M")
    return ", ".join(clock(a) if clock(a) == clock(b) else f"{clock(a)}–{clock(b)}" for a, b in ranges[:4])


def _user_institutions(connection: sqlite3.Connection, tables: set[str], profile: dict[str, str]) -> dict[str, str]:
    """user_id -> вуз. Порядок: общий профиль → кнопки бота → рассылка → уведомления устройства → СибГУТИ для
    тех, у кого есть группа (до 07.10.2026 других вузов не было) → «» (вуз не выбран)."""
    keyboard: dict[int, str] = {}
    if "tg_keyboard" in tables:
        keyboard = {int(row[0]): row[1] for row in
                    connection.execute("SELECT tg_user_id, institution FROM tg_keyboard WHERE institution<>''")
                    if str(row[0]).lstrip("-").isdigit()}
    digest: dict[tuple[str, int], str] = {}
    if "schedule_digest" in tables:
        digest = {(row[0], int(row[1])): row[2] for row in
                  connection.execute("SELECT platform, user_id, institution FROM schedule_digest WHERE institution<>''")}
    push_by_device: dict[str, str] = {}
    if "push_devices" in tables:
        push_by_device = {row[0]: row[1] for row in
                          connection.execute("SELECT device_id, institution FROM push_devices "
                                             "WHERE institution<>'' AND device_id<>''")}
    have = _columns(connection, "users")
    picked = ", ".join(column if column in have else f"NULL AS {column}"
                       for column in ("id", "study_group", "tg_user_id", "vk_user_id", "device_id"))
    result: dict[str, str] = {}
    for row in connection.execute(f"SELECT {picked} FROM users"):
        found = profile.get(row["id"], "")
        if not found and row["tg_user_id"]:
            found = keyboard.get(int(row["tg_user_id"]), "") or digest.get(("telegram", int(row["tg_user_id"])), "")
        if not found and row["vk_user_id"]:
            found = digest.get(("vk", int(row["vk_user_id"])), "")
        if not found and row["device_id"]:
            found = push_by_device.get(row["device_id"], "")
        if not found and row["study_group"]:
            found = institutions.DEFAULT_INSTITUTION
        result[row["id"]] = found
    return result


def _institution_table(connection: sqlite3.Connection, tables: set[str], day: date, start: float, end: float,
                       devices: dict[str, str], social: dict[str, str], skip: set[str]) -> list[dict[str, Any]]:
    """По вузам: всего с профилем, новых за день, заходили за день и за 7 дней. Подозрительные не входят."""
    profile = _profile_institutions(connection, tables)
    owner = _user_institutions(connection, tables, profile)
    created = {row["id"]: float(row["created_at"] or 0) for row in connection.execute("SELECT id, created_at FROM users")}
    iso, week_start = day.isoformat(), (day - timedelta(days=6)).isoformat()
    active_day: dict[str, set[str]] = {}
    active_week: dict[str, set[str]] = {}
    for row in connection.execute("SELECT day, actor FROM usage_daily WHERE day>=? AND day<=?", (week_start, iso)):
        person = _person(row["actor"], devices, social)
        if not person.startswith("user:"):
            continue
        user_id = person[len("user:"):]
        if user_id in skip or user_id not in owner:
            continue
        key = owner[user_id]
        active_week.setdefault(key, set()).add(user_id)
        if row["day"] == iso:
            active_day.setdefault(key, set()).add(user_id)
    table: dict[str, dict[str, Any]] = {}
    for user_id, key in owner.items():
        if user_id in skip or created.get(user_id, 0) >= end:
            continue
        item = table.setdefault(key, {"id": key, "people": 0, "new": 0})
        item["people"] += 1
        if start <= created.get(user_id, 0) < end:
            item["new"] += 1
    for key, item in table.items():
        item["day"] = len(active_day.get(key, ()))
        item["week"] = len(active_week.get(key, ()))
        entry = institutions.INSTITUTIONS.get(key) if key else None
        item["short"] = (entry or {}).get("short") or (key if key else "вуз не выбран")
    return sorted(table.values(), key=lambda item: (item["id"] == "", -item["people"], item["short"]))


def schedule_sync_problem(connection: sqlite3.Connection) -> str:
    """Что мешает обновлению расписания СибГУТИ; пустая строка — всё в порядке.

    Сбор идёт фоном, и его поломку раньше никто не видел: 23.09.2026 пароль аккаунта
    синхронизации удалили кнопкой «Забыть», и расписание перестало бы обновляться молча.
    """
    try:
        report = json.loads((Path(_STATE["db_path"]).parent / "sibsutis_sync_last.json").read_text(encoding="utf-8"))
    except (OSError, ValueError, TypeError):
        report = {}
    if report.get("error"):
        return str(report["error"])
    row = connection.execute("SELECT value FROM settings WHERE key='sibsutis_plan_status'").fetchone()
    try:
        saved_at = float(json.loads(row[0]).get("saved_at") or 0) if row else 0.0
    except (ValueError, TypeError, AttributeError):
        saved_at = 0.0
    if saved_at and time.time() - saved_at > SYNC_STALE_AFTER:
        days = int((time.time() - saved_at) // 86400)
        return f"не обновлялось {days} {_plural(days, 'день', 'дня', 'дней')}"
    return ""


def _client_error_lines(start: float, end: float) -> list[str]:
    """Сводка падений приложений за сутки (client_errors.py); модуль не настроен — пусто."""
    try:
        import client_errors
        return client_errors.report_lines(end, since=start)
    except Exception:
        return []


def university_sync_notices() -> list[tuple[str, str]]:
    """[(вуз, уведомление)] по вузам с полным обходом: снимок при этом обновлён и студенты
    не потеряли расписание — это пояснения к отчёту, а не сбои. Сейчас два вида: вуз показал
    меньше групп/пар, чем в прошлом снимке (сессия, конец семестра), и группы, которые сайт
    не отдал, — по ним оставлено прошлое расписание из снимка."""
    import institutions

    data_dir = Path(_STATE["db_path"]).parent if _STATE.get("db_path") else None
    if data_dir is None:
        return []
    notices = []
    for item in institutions.INSTITUTIONS.values():
        if not item.get("sync") or not item.get("features") or item["id"] in MANUAL_SYNC_DAYS:
            continue
        try:
            report = json.loads((data_dir / f"{item['id']}_sync_last.json").read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if not isinstance(report, dict) or report.get("error"):
            continue
        for notice in report.get("notices") or []:
            notices.append((item["short"], str(notice)))
        carried = report.get("carried_over") or {}
        if carried.get("groups"):
            notices.append((item["short"], f"{carried['groups']} групп сайт не отдал — оставлено прошлое расписание "
                                           f"(например {', '.join(str(x) for x in carried.get('examples', [])[:3])})"))
    return notices


def university_sync_problems() -> list[tuple[str, str]]:
    """[(вуз, что не так)] по вузам с полным обходом (поле sync в реестре): обход упал или
    снимок старше двух периодов обхода. Неудачный обход прежние данные не трогает — студенты
    видят прошлое расписание, — поэтому без отчёта сбой можно не заметить неделями."""
    import institutions

    data_dir = Path(_STATE["db_path"]).parent if _STATE.get("db_path") else None
    if data_dir is None:
        return []
    problems = []
    for item in institutions.INSTITUTIONS.values():
        period = item.get("sync")
        if not period or not item.get("features") or item["id"] in MANUAL_SYNC_DAYS:
            continue
        try:
            report = json.loads((data_dir / f"{item['id']}_sync_last.json").read_text(encoding="utf-8"))
        except (OSError, ValueError):
            report = None
        try:
            age = time.time() - (data_dir / f"{item['id']}_snapshot.json").stat().st_mtime
        except OSError:
            age = None
        if item["id"] == "sibsiu" and age is not None and report:
            # Студентам доступен сохранённый PDF. Ошибки сети остаются в журнале обхода.
            legacy_failure = str(report.get("error", "")).startswith("обход прерван: ProviderUnavailable: страница не загрузилась:")
            if report.get("source_down", legacy_failure):
                continue
        if age is None:
            problems.append((item["short"], "расписание ещё ни разу не собрано"))
        elif report and report.get("error"):
            # Возраст снимка — главное для владельца: по одной ошибке («404») не видно, что студенты уже
            # три недели смотрят старое расписание (ИрГУПС, 20.10–14.11.2026).
            days = int(age // 86400)
            stale = f"; студенты видят расписание {days} {_plural(days, 'дня', 'дней', 'дней')} давности" \
                if age > period * 86400 + 6 * 3600 else ""
            problems.append((item["short"], str(report["error"])[:180] + stale))
        elif age > 2 * period * 86400 + 6 * 3600:
            days = int(age // 86400)
            problems.append((item["short"], f"не обновлялось {days} {_plural(days, 'день', 'дня', 'дней')}"))
        network = (report or {}).get("network") or {}
        pages = max(1, int((report or {}).get("pages") or 0))
        proxy_errors = network.get("proxy_errors", 0)
        proxy_noisy = proxy_errors >= NETWORK_PROXY_WARN and (
            not (report or {}).get("pages") or proxy_errors / pages >= NETWORK_PROXY_SHARE)
        if item["id"] != "sibsiu" and report and not report.get("error"):
            if proxy_noisy:
                prefix = "снимок обновлён, " if report.get("applied") else ""
                volume = f" на {pages} успешных запросов" if report.get("pages") else ""
                problems.append((item["short"], f"{prefix}прокси дали {proxy_errors} сбоев{volume}. "
                                                f"Проверьте или добавьте прокси в TIMORA_PROXIES_{item['id'].upper()}"))
            rate_limits = network.get("rate_limited", 0)
            if rate_limits >= NETWORK_RATE_WARN:
                problems.append((item["short"], f"сайт попросил отложить {rate_limits} запросов. Обход снизил частоту запросов"))
    # Вуз, чей снимок выгружает владелец с Mac (сайт не пускает серверы): напоминаем, если старше двух дней.
    for item_id, days_limit in MANUAL_SYNC_DAYS.items():
        try:
            age = time.time() - (data_dir / f"{item_id}_snapshot.json").stat().st_mtime
        except OSError:
            age = None
        if age is None or age > days_limit * 86400:
            name = institutions.INSTITUTIONS.get(item_id, {}).get("short", item_id)
            if age is None:
                problems.append((name, f"снимок не загружен — выполните на Mac: bash python_backend/tools/sync_from_mac.sh {item_id}"))
            else:
                days = int(age // 86400)
                problems.append((name, f"не обновлялось {days} {_plural(days, 'день', 'дня', 'дней')} — "
                                       f"выполните на Mac: bash python_backend/tools/sync_from_mac.sh {item_id}"))
    return problems


def collect(day: date) -> dict[str, Any]:
    import promo_banners

    connection = _connection()
    if not connection:
        raise RuntimeError("database unavailable")
    try:
        connection.execute("BEGIN")
        tables = _tables(connection)
        devices, social = _person_maps(connection, tables)
        start, end = _day_bounds(day)
        iso = day.isoformat()

        platforms: dict[str, str] = {}
        guest_devices: dict[str, float] = {}
        if "device_sessions" in tables:
            for row in connection.execute(
                    "SELECT device_id, MIN(platform) AS platform, MIN(created_at) AS first, MAX(revoked=0) AS alive "
                    "FROM device_sessions GROUP BY device_id"):
                if not _DEVICE_ID.match(row["device_id"] or ""):
                    continue
                platforms[row["device_id"]] = row["platform"] or ""
                if row["alive"] and row["device_id"] not in devices:
                    guest_devices[row["device_id"]] = float(row["first"] or 0)

        accounts = connection.execute("SELECT COUNT(*) FROM users WHERE created_at < ?", (end,)).fetchone()[0] \
            if "users" in tables else 0
        new_accounts = connection.execute("SELECT COUNT(*) FROM users WHERE created_at >= ? AND created_at < ?",
                                          (start, end)).fetchone()[0] if "users" in tables else 0
        suspicious = suspicious_accounts(connection, tables)
        suspicious_new = [at for at in suspicious.values() if start <= at < end]
        institution_rows = _institution_table(connection, tables, day, start, end, devices, social, set(suspicious)) \
            if "users" in tables else []

        flagged = {f"user:{user_id}" for user_id in suspicious}
        today = datetime.now(NSK).date()
        weekly = completed_audience(connection, min(day, today - timedelta(days=1)), (devices, social), flagged)
        launch_totals = connection.execute(
            "SELECT actor, SUM(launches) AS launches, MIN(day) AS first FROM usage_daily WHERE day<=? GROUP BY actor",
            (iso,)).fetchall()
        tracked_launches = 0
        social_guests: dict[str, str] = {}
        for row in launch_totals:
            actor = row["actor"]
            if not trackable(actor):
                continue
            person = _person(actor, devices, social)
            if person in flagged:
                continue
            tracked_launches += int(row["launches"])
            if person.startswith("device:"):
                device = person[len("device:"):]
                first = _day_bounds(date.fromisoformat(row["first"]))[0]
                guest_devices[device] = min(guest_devices.get(device, first), first)
            elif person.startswith("mini:"):
                social_guests[person] = row["first"]
        guests = sum(1 for first in guest_devices.values() if first < end)
        new_guests = sum(1 for first in guest_devices.values() if start <= first < end)
        rows = connection.execute("SELECT actor, launches FROM usage_daily WHERE day=?", (iso,)).fetchall()
        people: set[str] = set()
        flagged_today: set[str] = set()
        launches = 0
        by_platform: dict[str, dict[str, Any]] = {}
        for row in rows:
            actor = row["actor"]
            if not trackable(actor):
                continue
            if _person(actor, devices, social) in flagged:      # тесты и накрутка — отдельной строкой
                flagged_today.add(_person(actor, devices, social))
                continue
            people.add(_person(actor, devices, social))
            launches += int(row["launches"])
            if actor.startswith("mini:telegram:"):
                label = "Мини-апп Telegram"
            elif actor.startswith("mini:vk:"):
                label = "Мини-апп ВКонтакте"
            else:
                label = {"ios": "Приложение iOS", "android": "Приложение Android"}.get(
                    platforms.get(actor[len("device:"):], ""), "Приложение")
            bucket = by_platform.setdefault(label, {"people": set(), "launches": 0})
            bucket["people"].add(_person(actor, devices, social))
            bucket["launches"] += int(row["launches"])

        # Вчера — для сравнения «▲ +12 ко вчера» (те же правила: без подозрительных).
        yesterday = (day - timedelta(days=1)).isoformat()
        prev_rows = connection.execute("SELECT actor FROM usage_daily WHERE day=?", (yesterday,)).fetchall()
        prev_people = {
            _person(row["actor"], devices, social)
            for row in prev_rows
            if trackable(row["actor"])
        } - flagged

        legacy_day = connection.execute("SELECT launches FROM usage_legacy WHERE day=?", (iso,)).fetchone()
        launches += int(legacy_day[0]) if legacy_day else 0
        # Запуски из журнала нельзя разложить по платформам — в такой день по платформам
        # показываем только людей, чтобы не было «17 человек, 0 запусков».
        split_launches = not legacy_day
        legacy_launches = connection.execute(
            "SELECT COALESCE(SUM(launches), 0) FROM usage_legacy WHERE day<=?", (iso,)).fetchone()[0]
        since = connection.execute(
            "SELECT MIN(day) FROM (SELECT day FROM usage_daily UNION SELECT day FROM usage_legacy)").fetchone()[0]
        ads_since = connection.execute("SELECT value FROM settings WHERE key='promo_daily_since'").fetchone() \
            if "promo_daily" in tables and "settings" in tables else None
        return {
            "day": day,
            "users": int(accounts) + guests + len(social_guests),
            "accounts": int(accounts),
            "guests": guests,
            "social_guests": len(social_guests),
            "new_users": int(new_accounts) + new_guests + sum(first == iso for first in social_guests.values()),
            "new_accounts": int(new_accounts),
            "new_guests": new_guests + sum(first == iso for first in social_guests.values()),
            "suspicious": sum(1 for at in suspicious.values() if at < end),
            "suspicious_new": len(suspicious_new),
            "suspicious_when": _burst_ranges(suspicious_new, day),
            "institutions": institution_rows,
            "visitors": len(people),
            "suspicious_visitors": len(flagged_today),
            "prev_visitors": len(prev_people) if day < today and any(trackable(row["actor"]) for row in prev_rows) else None,
            "week_visitors": weekly["audience_7"],
            "same_weekday_visitors": weekly["same_weekday_visitors"] if day < today else None,
            "audience_growth": weekly,
            "partial_day": day >= today,
            "legacy_day": bool(legacy_day),
            "launches": int(launches),
            "total_launches": tracked_launches + int(legacy_launches),
            "legacy_launches": int(legacy_launches),
            "since": since,
            "ads_off": int(connection.execute("SELECT COUNT(*) FROM promo_optout").fetchone()[0])
            if "promo_optout" in tables else 0,
            "platforms": {label: {"people": len(v["people"]), "launches": v["launches"] if split_launches else None}
                          for label, v in sorted(by_platform.items(), key=lambda item: -len(item[1]["people"]))},
            "ad_delivery": promo_banners.delivery_report(connection, iso, lambda actor: _person(actor, devices, social), flagged)
            if ads_since and iso >= ads_since[0] else None,
            "schedule_sync": schedule_sync_problem(connection) if "settings" in tables else "",
            "university_sync": university_sync_problems(),
            "university_sync_notices": university_sync_notices(),
            "client_errors": _client_error_lines(start, end),
            # Просмотры страниц сайта — только от тех, кто разрешил статистику в настройках cookie (website.py).
            "site_views": int(connection.execute("SELECT COALESCE(SUM(views), 0) FROM site_views WHERE day=?",
                                                 (iso,)).fetchone()[0]) if "site_views" in tables else 0,
        }
    finally:
        connection.close()


def _fmt(number: int) -> str:
    return f"{number:,}".replace(",", " ")


def _plural(n: int, one: str, few: str, many: str) -> str:
    if n % 100 in range(11, 15):
        return many
    return one if n % 10 == 1 else few if n % 10 in (2, 3, 4) else many


# Короткие подписи площадок для таблицы: длинное «Мини-апп Telegram» ломало бы выравнивание колонок.
_PLATFORM_SHORT = {"Приложение iOS": "iOS", "Приложение Android": "Android", "Мини-апп Telegram": "Telegram",
                   "Мини-апп ВКонтакте": "ВКонтакте", "Приложение": "Приложение"}


def _table(rows: list[list[str]], right: set[int]) -> str:
    """Моноширинная таблица для <pre>: колонки выровнены, числа — по правому краю."""
    widths = [max(len(row[col]) for row in rows) for col in range(len(rows[0]))]
    lines = []
    for row in rows:
        cells = [cell.rjust(widths[col]) if col in right else cell.ljust(widths[col]) for col, cell in enumerate(row)]
        lines.append("  ".join(cells).rstrip())
    return "<pre>" + html.escape("\n".join(lines)) + "</pre>"


def _trend(now: int, before: Optional[int], comparison: str) -> str:
    if before is None:
        return ""
    if now == before:
        return f" · без изменений {comparison}"
    arrow = "▲" if now > before else "▼"
    return f" · {arrow} {format_change(now, before)} {comparison}"


def format_change(current: int, previous: int, unit: str = "") -> str:
    difference = current - previous
    sign = "+" if difference > 0 else "−" if difference < 0 else ""
    rate = f" ({sign}{100 * abs(difference) / previous:.1f} %)".replace(".", ",") if previous else ""
    return f"{sign}{_fmt(abs(difference))}{unit}{rate}"


def weekend_forecast_text(growth: dict[str, Any]) -> str:
    weekend = growth.get("weekend_forecast", [])
    if not weekend:
        return ""
    dates = " · ".join(f"{'сб' if day.weekday() == 5 else 'вс'} {day:%d.%m} ≈ {_fmt(count)}"
                       for day, count in weekend)
    return f"Дневной прогноз на выходные: {dates}"


def _audience_report(growth: dict[str, Any]) -> list[str]:
    if not growth["usage_available"]:
        return []
    last = growth["weekly_audience"][-1]
    if not growth["comparable"]:
        return ["Сравнение недель появится, когда будут данные за все 14 завершённых дней."]
    current, previous = growth["audience_7"], growth["previous_7"]
    lines = [
        f"Фактическое изменение за неделю ({last['start']:%d.%m}–{last['end']:%d.%m}): "
        f"<b>{format_change(current, previous, ' чел.')}</b> · было {_fmt(previous)}",
        f"Активны в обе недели: {_fmt(growth['returning'])} · только в последнюю: {_fmt(growth['entered'])} "
        f"· только в предыдущую: {_fmt(growth['left'])}",
    ]
    baseline = growth["growth_projection"].get(7)
    if baseline:
        low, center, high = baseline
        lines.append(f"Прогноз недельной аудитории через 7 дней: <b>≈ {_fmt(center)}</b> "
                     f"· {format_change(center, current, ' чел.')} · диапазон {_fmt(low)}–{_fmt(high)}")
    if weekend := weekend_forecast_text(growth):
        lines.append(weekend)
    return lines


_AD_CHANNELS = {"ios": "iOS", "android": "Android", "telegram": "Telegram", "vk": "ВКонтакте", "app": "Приложение"}


def _format_ad_delivery(info: dict[str, Any]) -> list[str]:
    views, clicks, visible, reach = (info[key] for key in ("views", "clicks", "visible", "reach"))
    ctr = f"{100 * clicks / views:.1f}".replace(".", ",") + "%" if views else "—"
    lines = ["", "<b>📣 Реклама за день</b>",
             f"Показы: <b>{_fmt(views)}</b> · охват: <b>{_fmt(reach)}</b> · "
             f"нажатия: <b>{_fmt(clicks)}</b> · CTR: <b>{ctr}</b>"]
    if views:
        lines.append("<i>С проверкой видимости: " + _fmt(visible) + " · оценочных: " + _fmt(views - visible) + ".</i>")
    platforms = info["platforms"]
    banners = info["banners"]
    breakdown = []
    for key, row in sorted(platforms.items(), key=lambda item: (-item[1]["views"], item[0])):
        breakdown.append(f"{_AD_CHANNELS.get(key, key)}: {row['views']} показов · {row['clicks']} нажатий")
    for row in banners[:5]:
        breakdown.append(f"{html.escape(row['label'][:64])}: {row['views']} показов · {row['reach']} охват · {row['clicks']} нажатий")
    if len(banners) > 5:
        breakdown.append(f"Других баннеров: {len(banners) - 5}")
    if breakdown:
        lines.append("<blockquote expandable>" + "\n".join(breakdown) + "</blockquote>")
    return lines


def format_report(stats: dict[str, Any], note: str = "", heading: str = "") -> str:
    """Отчёт для Telegram (HTML). 21.10.2026 — разделы, таблицы <pre>, сравнение со вчера, подозрительные — свёрнуто."""
    day: date = stats["day"]
    users, visitors = stats["users"], stats["visitors"]
    real = users - int(stats.get("suspicious") or 0)
    share = f" · {round(visitors * 100 / real)}%" if real > 0 else ""
    title = html.escape(heading) if heading else f"Timora · {day.day} {_MONTHS[day.month - 1]}"
    lines = [f"📊 <b>{title}</b> · {_WEEKDAYS[day.weekday()]}", "", "<b>👥 Люди</b>"]

    audience = [f"Всего: <b>{_fmt(real)}</b>"]
    if stats.get("guests") or stats.get("social_guests"):
        breakdown = [f"{_fmt(stats['accounts'] - int(stats.get('suspicious') or 0))} с профилем"]
        if stats.get("guests"):
            breakdown.append(f"{_fmt(stats['guests'])} в приложении без аккаунта")
        if stats.get("social_guests"):
            breakdown.append(f"{_fmt(stats['social_guests'])} в мини-аппе без профиля")
        audience.append(" · ".join(breakdown))
    flagged_new = int(stats.get("suspicious_new") or 0)
    added = f"Новых за день: <b>+{_fmt(max(0, stats['new_users'] - flagged_new))}</b>"
    if flagged_new:
        added += f" · и {_fmt(flagged_new)} подозрительных"
    audience.append(added)
    if "new_accounts" in stats and stats.get("new_guests"):
        audience.append(f"{_fmt(stats['new_accounts'] - flagged_new)} с профилем · {_fmt(stats['new_guests'])} без профиля")
    daily_label = "Заходили сегодня к моменту отчёта" if stats.get("partial_day") else "Заходили за день"
    if "same_weekday_visitors" in stats:
        comparison = _trend(visitors, stats["same_weekday_visitors"], "к тому же дню прошлой недели")
    else:
        comparison = _trend(visitors, stats.get("prev_visitors"), "ко вчера")
    audience.append(f"{daily_label}: <b>{_fmt(visitors)}</b>{share}{comparison}")
    if stats.get("week_visitors"):
        audience.append(f"За 7 дней: <b>{_fmt(stats['week_visitors'])}</b>")
    if growth := stats.get("audience_growth"):
        audience.extend(_audience_report(growth))
    lines.append("<blockquote>" + "\n".join(audience) + "</blockquote>")

    if stats["platforms"]:
        rows = []
        for label, value in stats["platforms"].items():
            people, launches = value["people"], value["launches"]
            row = [_PLATFORM_SHORT.get(label, label), f"{people} чел."]
            row.append(f"{launches} {_plural(launches, 'запуск', 'запуска', 'запусков')}" if launches is not None else "")
            rows.append(row)
        lines += ["", "<b>📱 Где заходили</b>", _table(rows, {1, 2})]
        if sum(value["people"] for value in stats["platforms"].values()) > visitors:
            lines.append("<i>Кто заходил с нескольких площадок, учтён в каждой.</i>")
        if stats.get("legacy_day"):
            lines.append("<i>Часть запусков за этот день восстановлена из журнала сервера — по площадкам они не делятся.</i>")

    institutions_rows = stats.get("institutions") or []
    if institutions_rows:
        # Все вузы по названию — без строки «ещё N» (просьба владельца 27.10): вузов пока два-три десятка.
        rows = [["Вуз", "всего", "новых", "за день/7д"]]
        for item in institutions_rows:
            rows.append([item["short"][:16], _fmt(item["people"]), f"+{item['new']}" if item["new"] else "",
                         f"{item['day']}/{item['week']}"])
        lines += ["", "<b>🎓 По вузам · профили</b>", _table(rows, {1, 2, 3})]

    lines += ["", "<b>🚀 Запуски</b>",
              f"За день: <b>{_fmt(stats['launches'])}</b> · за всё время: <b>{_fmt(stats['total_launches'])}</b>"]
    lines.append("<i>Запуски iOS и Android оцениваются по запросам после 30 минут тишины. Включают фоновые обновления старых сборок.</i>")
    if stats.get("legacy_launches"):
        lines.append(f"<i>Из них {_fmt(stats['legacy_launches'])} восстановлено по журналу сервера.</i>")
    if stats.get("since"):
        first = date.fromisoformat(stats["since"])
        lines.append(f"<i>Запуски считаются с {first.day} {_MONTHS[first.month - 1]}.</i>")
    ad_delivery = stats.get("ad_delivery")
    if ad_delivery is not None:
        lines += _format_ad_delivery(ad_delivery)
    extra = []
    if stats.get("site_views"):
        views = stats["site_views"]
        extra.append(f"🌐 Сайт: <b>{_fmt(views)}</b> {_plural(views, 'просмотр', 'просмотра', 'просмотров')} "
                     "страниц (с согласия на статистику)")
    if stats.get("ads_off"):
        extra.append(f"🔕 Отключили рекламу (всего): <b>{_fmt(stats['ads_off'])}</b>")
    if extra:
        lines += [""] + extra

    if stats.get("suspicious"):
        head = f"⚠️ <b>Подозрительные аккаунты: {_fmt(stats['suspicious'])}</b>"
        if stats.get("suspicious_new"):
            when = f", {html.escape(stats['suspicious_when'])}" if stats.get("suspicious_when") else ""
            head += f" · за день <b>+{_fmt(stats['suspicious_new'])}</b>{when}"
        details = [f"Признаки: пустые аккаунты (без подтверждённого способа входа и ЭИОС), созданные пачкой от {SUSPICIOUS_BURST} "
                   f"за {SUSPICIOUS_WINDOW // 60} минут, или пустые аккаунты с демо-вузом."]
        if stats.get("suspicious_visitors"):
            details.append(f"Заходили за день: {_fmt(stats['suspicious_visitors'])}.")
        details.append("В числа выше («Заходили», «Где заходили», «По вузам») не входят.")
        lines += ["", head, "<blockquote expandable>" + " ".join(details) + "</blockquote>"]

    if stats.get("schedule_sync"):
        lines += ["", f"⚠️ <b>Расписание СибГУТИ:</b> {html.escape(stats['schedule_sync'])}"]
    for short, problem in stats.get("university_sync") or []:
        lines += ["", f"⚠️ <b>Расписание {html.escape(short)}:</b> {html.escape(problem)}"]
    for short, notice in stats.get("university_sync_notices") or []:
        lines += ["", f"ℹ️ <b>Расписание {html.escape(short)}:</b> {html.escape(notice)}"]
    errors = stats.get("client_errors") or []
    if errors:
        lines += ["", f"🧯 <b>{html.escape(errors[0])}</b>",
                  "<blockquote expandable>" + "\n".join(html.escape(line) for line in errors[1:]) + "</blockquote>"]
    if note:
        lines += ["", f"<i>{html.escape(note)}</i>"]
    return "\n".join(lines)


def chat_ids() -> list[int]:
    ids = []
    for part in os.environ.get("STATS_TELEGRAM_CHAT_IDS", "").replace(";", ",").split(","):
        part = part.strip()
        if part.lstrip("-").isdigit():
            ids.append(int(part))
    return ids


def _claim(day: str, chat_id: int, at: float) -> bool:
    connection = _connection()
    if not connection:
        return False
    try:
        with connection:
            cursor = connection.execute(
                "INSERT INTO stats_delivery(day, chat_id, claimed_at) "
                "SELECT ?, ?, ? WHERE NOT EXISTS "
                "(SELECT 1 FROM settings WHERE key='stats_report_day' AND value=?) "
                "ON CONFLICT(day, chat_id) DO UPDATE SET claimed_at=excluded.claimed_at "
                "WHERE delivered=0 AND claimed_at<?",
                (day, chat_id, at, day, at - 15 * 60))
            return cursor.rowcount == 1
    finally:
        connection.close()


def _finish_delivery(day: str, chat_id: int, at: float, sent: bool) -> None:
    connection = _connection()
    if not connection:
        return
    try:
        with connection:
            where = " WHERE day=? AND chat_id=? AND claimed_at=? AND delivered=0"
            command = "UPDATE stats_delivery SET delivered=1" if sent else "DELETE FROM stats_delivery"
            connection.execute(command + where, (day, chat_id, at))
    finally:
        connection.close()


# Дополнительные строки утреннего отчёта от других модулей (например, отпечаток журнала аудита — audit_chain).
# Каждая функция синхронная, вызывается в потоке и возвращает строку HTML или пустую строку.
EXTRA_LINES: list[Callable[[], str]] = []


def _extra_lines() -> str:
    lines = []
    for build in EXTRA_LINES:
        try:
            line = build()
        except Exception as error:
            log.warning("stats: extra report line failed: %r", error)
            continue
        if line:
            lines.append(line)
    return "\n".join(lines)


async def _report_text(day: date, note: str = "") -> str:
    text = format_report(await asyncio.to_thread(collect, day), note)
    extra = await asyncio.to_thread(_extra_lines)
    return f"{text}\n\n{extra}" if extra else text


async def _send_to(chat_id: int, text: str) -> bool:
    import telegram_link

    result, error = await telegram_link._call_raw("sendMessage", {
        "chat_id": chat_id, "text": text, "parse_mode": "HTML", "disable_web_page_preview": True})
    if result is None:
        log.warning("stats: report to %s failed: %s", chat_id, error)
    return result is not None


async def send_report(day: date, recipients: Optional[list[int]] = None, note: str = "") -> int:
    text = await _report_text(day, note)
    delivered = 0
    for chat_id in recipients if recipients is not None else chat_ids():
        delivered += int(await _send_to(chat_id, text))
    return delivered


async def run_once(moment: Optional[datetime] = None) -> bool:
    moment = moment.astimezone(NSK) if moment else datetime.now(NSK)
    if moment.hour < REPORT_HOUR:
        return False
    report_day = moment.date() - timedelta(days=1)
    key = report_day.isoformat()
    text = ""
    delivered = 0
    for chat_id in dict.fromkeys(chat_ids()):
        claimed_at = time.time()
        if not await asyncio.to_thread(_claim, key, chat_id, claimed_at):
            continue
        sent = False
        try:
            text = text or await _report_text(report_day)
            sent = await _send_to(chat_id, text)
            delivered += int(sent)
        except Exception as error:
            log.warning("stats: report failed: %r", error)
        finally:
            await asyncio.to_thread(_finish_delivery, key, chat_id, claimed_at, sent)
    if delivered:
        log.info("stats: report for %s delivered to %s chat(s)", key, delivered)
    return bool(delivered)


async def _loop() -> None:
    await asyncio.sleep(45)
    while True:
        try:
            await run_once()
        except asyncio.CancelledError:
            raise
        except Exception as error:
            log.warning("stats: loop error: %r", error)
        await asyncio.sleep(300)


def start() -> None:
    if _STATE.get("task") is None:
        _STATE["task"] = asyncio.create_task(_loop())


async def stop() -> None:
    task = _STATE.get("task")
    _STATE["task"] = None
    if task and not task.done():
        task.cancel()
        try:
            await task
        except BaseException:
            pass
