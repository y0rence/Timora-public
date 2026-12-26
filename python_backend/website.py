"""
Сайт Timora (mytimora.ru, файлы — python_backend/site): опрос, анонимная статистика просмотров и ссылки.

Опрос (просьба владельца 06.10.2026). Каждый ответ сразу уходит в Telegram владельцу — в чат с ботом Timora,
получатели — SURVEY_TELEGRAM_CHAT_IDS (по умолчанию 834642181, @timora_support). Другим администраторам бота ответы
не приходят. В базе остаётся только обезличенный итог — оценка, площадки, «как работает» и выбор логотипа,
чтобы в каждом сообщении был счёт голосов за логотип. Тексты пожеланий и ник Telegram в базу не пишутся.

Статистика — только с согласия посетителя на «Статистику» в настройках cookie. Сайт присылает название
страницы, сервер прибавляет единицу к счётчику дня. Ни IP-адреса, ни идентификаторов, ни cookie.
"""

from __future__ import annotations

import asyncio
import html
import logging
import os
import re
import sqlite3
import time
from contextlib import contextmanager
from datetime import date, datetime
from typing import Any, Iterator, Optional
from zoneinfo import ZoneInfo

log = logging.getLogger("native-api.website")

NSK = ZoneInfo("Asia/Novosibirsk")
OWNER_CHAT_ID = "834642181"
TEXT_MAX = 1500
DELIVERY_PAUSES = (0, 3, 15, 60)       # повторы, если Telegram не ответил: сразу, через 3 с, 15 с и минуту

RATINGS = range(1, 6)
WORKS = {
    "great": "Всё работает отлично",
    "minor": "Бывают мелкие сбои",
    "bad": "Часто что-то не работает",
}
LOGOS = {
    "calendar": "Вариант 1 — «Т» с кольцами календаря",
    "clock": "Вариант 2 — «Т» со стрелкой часов",
    "current": "Оставить текущий логотип",
}
LOGO_SHORT = {"calendar": "вариант 1", "clock": "вариант 2", "current": "оставить текущий"}
PLATFORMS = {
    "ios": "iPhone",
    "android": "Android",
    "telegram": "Telegram",
    "vk": "ВКонтакте",
    "web": "Сайт",
}
PAGES = {"home", "ios", "android", "schedule", "developers", "survey", "privacy", "terms", "cookies"}
SITE_ORIGINS = frozenset(f"https://{host}" for host in (
    "mytimora.ru", "timoraspace.dev", "ru.mytimora.ru", "ru.timoraspace.dev",
    "miniapp.timoraspace.dev", "app.timoraspace.dev", "ios.timoraspace.dev",
    "timora.pryvexacloud.online", "timoratable.duckdns.org",
))
MAX_JSON_BYTES = 16 * 1024

_CONTROL = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")
_TG_NICK = re.compile(r"^[A-Za-z][A-Za-z0-9_]{3,31}$")
_STATE: dict[str, Any] = {"db": ""}
_TASKS: set[asyncio.Task] = set()


class SurveyError(ValueError):
    """Ответ опроса не прошёл проверку: текст можно показать посетителю."""


def configure(db_path: str) -> None:
    _STATE["db"] = db_path or ""
    if not _STATE["db"]:
        return
    with _db() as db:
        db.execute(
            "CREATE TABLE IF NOT EXISTS site_survey(id INTEGER PRIMARY KEY AUTOINCREMENT, created_at REAL NOT NULL, "
            "rating INTEGER NOT NULL, works TEXT NOT NULL DEFAULT '', logo TEXT NOT NULL, "
            "platforms TEXT NOT NULL DEFAULT '')")
        db.execute(
            "CREATE TABLE IF NOT EXISTS site_views(day TEXT NOT NULL, page TEXT NOT NULL, "
            "views INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(day, page))")


@contextmanager
def _db() -> Iterator[sqlite3.Connection]:
    import sqlite_db

    connection = sqlite_db.connect(_STATE["db"], timeout=30, row=False)
    try:
        with connection:
            yield connection
    finally:
        connection.close()


# ── Опрос ───────────────────────────────────────────────────────────────────

def _text(value: Any, field: str) -> str:
    if value is None:
        return ""
    if not isinstance(value, str):
        raise SurveyError(f"Поле «{field}» должно быть текстом.")
    value = _CONTROL.sub("", value).replace("\r\n", "\n").strip()
    value = re.sub(r"\n{3,}", "\n\n", value)
    if len(value) > TEXT_MAX:
        raise SurveyError(f"Поле «{field}» длиннее {TEXT_MAX} символов — сократите, пожалуйста.")
    return value


def telegram_nick(value: Any) -> str:
    """«@nick», «nick», «t.me/nick», «https://t.me/nick» → «@nick». Пусто — ник не оставили."""
    raw = _text(value, "Ник в Telegram")
    if not raw:
        return ""
    raw = re.sub(r"^(https?://)?(www\.)?(t|telegram)\.me/", "", raw, flags=re.I).lstrip("@").strip("/ ")
    if not _TG_NICK.match(raw):
        raise SurveyError("Ник в Telegram — латинские буквы, цифры и «_», от 5 до 32 символов. Например, @timora_support.")
    return "@" + raw


def clean_survey(payload: Any) -> dict[str, Any]:
    """Проверяет ответ и приводит к виду для сообщения и базы. Неизвестные поля отбрасываются."""
    if not isinstance(payload, dict):
        raise SurveyError("Пустой ответ.")
    value = payload.get("rating")
    rating = (int(value) if type(value) is int or
              (isinstance(value, str) and value in ("1", "2", "3", "4", "5")) else 0)
    if rating not in RATINGS:
        raise SurveyError("Поставьте оценку от 1 до 5.")
    logo = payload.get("logo")
    if not isinstance(logo, str) or logo not in LOGOS:
        raise SurveyError("Выберите вариант логотипа — это главный вопрос опроса.")
    works = payload.get("works")
    if works is None:
        works = ""
    if not isinstance(works, str) or (works and works not in WORKS):
        raise SurveyError("Неизвестный вариант ответа «Как работает Timora».")
    platforms = payload.get("platforms")
    if platforms is None:
        platforms = []
    if not isinstance(platforms, list) or any(not isinstance(item, str) or item not in PLATFORMS for item in platforms):
        raise SurveyError("Неизвестная площадка.")
    return {
        "rating": rating,
        "works": works,
        "platforms": [key for key in PLATFORMS if key in platforms],
        "problems": _text(payload.get("problems"), "Пожелания"),
        "logo": logo,
        "features": _text(payload.get("features"), "Что добавить"),
        "telegram": telegram_nick(payload.get("telegram")),
    }


def is_spam(payload: Any) -> bool:
    """Скрытое поле «website» человек не видит и не заполняет; боты заполняют всё подряд."""
    return isinstance(payload, dict) and bool(str(payload.get("website") or "").strip())


def save(answer: dict[str, Any], now: Optional[float] = None) -> int:
    """Пишет обезличенный итог ответа (без текстов и ника) и возвращает его номер. 0 — база не настроена."""
    if not _STATE["db"]:
        return 0
    with _db() as db:
        cursor = db.execute(
            "INSERT INTO site_survey(created_at, rating, works, logo, platforms) VALUES(?, ?, ?, ?, ?)",
            (now or time.time(), answer["rating"], answer["works"], answer["logo"], ",".join(answer["platforms"])))
        return int(cursor.lastrowid or 0)


def tally() -> dict[str, Any]:
    """Итоги опроса: голоса за логотип и средняя оценка."""
    result: dict[str, Any] = {key: 0 for key in LOGOS}
    result.update(total=0, rating=0.0)
    if not _STATE["db"]:
        return result
    with _db() as db:
        for logo, count in db.execute("SELECT logo, COUNT(*) FROM site_survey GROUP BY logo"):
            if logo in LOGOS:
                result[logo] = int(count)
        total, average = db.execute("SELECT COUNT(*), AVG(rating) FROM site_survey").fetchone()
    result["total"] = int(total or 0)
    result["rating"] = round(float(average or 0), 1)
    return result


def _quote(text: str) -> str:
    return f"<blockquote>{html.escape(text)}</blockquote>"


def format_message(answer: dict[str, Any], number: int, totals: dict[str, Any]) -> str:
    stars = "★" * answer["rating"] + "☆" * (5 - answer["rating"])
    title = f"Опрос на сайте · ответ №{number}" if number else "Опрос на сайте · новый ответ"
    lines = [f"<b>{title}</b>", "", f"<b>Оценка:</b> {stars} {answer['rating']} из 5"]
    if answer["platforms"]:
        lines.append(f"<b>Пользуется:</b> {', '.join(PLATFORMS[key] for key in answer['platforms'])}")
    if answer["works"]:
        lines.append(f"<b>Как работает:</b> {WORKS[answer['works']]}")
    if answer["problems"]:
        lines += ["<b>Пожелания по работе:</b>", _quote(answer["problems"])]
    lines.append(f"<b>Логотип:</b> {LOGOS[answer['logo']]}")
    if answer["features"]:
        lines += ["<b>Что добавить в Timora:</b>", _quote(answer["features"])]
    lines.append(f"<b>Связь:</b> {html.escape(answer['telegram']) if answer['telegram'] else 'ник не оставили'}")
    if totals.get("total"):
        votes = " · ".join(f"{LOGO_SHORT[key]} — {totals[key]}" for key in LOGOS)
        lines += ["", f"<i>Логотип, все ответы ({totals['total']}): {votes}. "
                      f"Средняя оценка — {str(totals['rating']).replace('.', ',')}.</i>"]
    return "\n".join(lines)


def chat_ids() -> list[int]:
    raw = os.environ.get("SURVEY_TELEGRAM_CHAT_IDS", OWNER_CHAT_ID)
    return [int(part) for part in raw.replace(";", ",").split(",") if part.strip().lstrip("-").isdigit()]


async def deliver(text: str, pauses: tuple[float, ...] = DELIVERY_PAUSES) -> int:
    """Отправляет ответ получателям, при сбое Telegram повторяет. Возвращает, скольким дошло."""
    import telegram_link

    delivered = 0
    for chat_id in chat_ids():
        for pause in pauses:
            if pause:
                await asyncio.sleep(pause)
            result, error = await telegram_link._call_raw("sendMessage", {
                "chat_id": chat_id, "text": text, "parse_mode": "HTML", "disable_web_page_preview": True})
            if result is not None:
                delivered += 1
                break
            # Ошибку запроса (бот заблокирован, чат не найден) повтор не исправит.
            if error and "temporarily" not in error.lower() and "too many" not in error.lower():
                log.warning("website: survey to %s rejected: %s", chat_id, error)
                break
        else:
            log.warning("website: survey to %s not delivered after retries", chat_id)
    return delivered


async def submit(payload: Any) -> dict[str, Any]:
    """Принимает ответ: проверка, итог в базу, сообщение владельцу фоном (посетитель не ждёт Telegram)."""
    if is_spam(payload):
        return {"ok": True}
    answer = clean_survey(payload)
    number = await asyncio.to_thread(save, answer)
    totals = await asyncio.to_thread(tally)
    task = asyncio.create_task(deliver(format_message(answer, number, totals)))
    _TASKS.add(task)
    task.add_done_callback(_TASKS.discard)
    return {"ok": True}


# ── Статистика просмотров ───────────────────────────────────────────────────

def nsk_day(moment: Optional[float] = None) -> str:
    return datetime.fromtimestamp(moment or time.time(), NSK).date().isoformat()


def record_view(page: Any, now: Optional[float] = None) -> bool:
    if not isinstance(page, str) or page not in PAGES or not _STATE["db"]:
        return False
    with _db() as db:
        db.execute("INSERT INTO site_views(day, page, views) VALUES(?, ?, 1) "
                   "ON CONFLICT(day, page) DO UPDATE SET views = views + 1", (nsk_day(now), page))
    return True


def views(day: date) -> dict[str, int]:
    if not _STATE["db"]:
        return {}
    with _db() as db:
        return {page: int(count) for page, count in
                db.execute("SELECT page, views FROM site_views WHERE day=? ORDER BY views DESC", (day.isoformat(),))}


# ── Ссылки на продукты ──────────────────────────────────────────────────────

SUPPORT = "timora_support"
# Публичная ссылка бета-теста iOS в TestFlight (дал владелец 06.10.2026). SITE_IOS_BETA_URL её заменяет.
IOS_BETA_URL = "https://testflight.apple.com/join/j4GaksSz"


def _support_text(text: str) -> str:
    from urllib.parse import quote

    return f"https://t.me/{SUPPORT}?text={quote(text)}"


def links() -> dict[str, str]:
    """Ссылки для кнопок сайта. Бета-тест iOS — публичная ссылка TestFlight (SITE_IOS_BETA_URL заменяет
    встроенную), Android — SITE_ANDROID_BETA_URL, а пока её нет — заявка в поддержку."""
    import telegram_link
    import vk_link

    bot = telegram_link.cached_bot_username() or os.environ.get("TELEGRAM_BOT_USERNAME", "") or "TimoraTable_bot"
    return {
        "telegramBot": f"https://t.me/{bot}",
        "telegramChannel": telegram_link.CHANNEL_URL,
        "vkApp": vk_link.mini_app_url() or "https://vk.com/app54758038",
        "vkGroup": vk_link.group_url(),
        "iosBeta": os.environ.get("SITE_IOS_BETA_URL", "") or IOS_BETA_URL,
        "androidBeta": os.environ.get("SITE_ANDROID_BETA_URL", "")
        or _support_text("Здравствуйте! Хочу участвовать в бета-тесте Timora для Android."),
        "support": f"https://t.me/{SUPPORT}",
    }
