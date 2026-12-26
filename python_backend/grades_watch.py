"""
Фоновое обновление оценок СибГУТИ и сообщение «новая оценка» (20.10.2026).

Кого проверяем: людей, у которых к аккаунту подключён ЭИОС и пароль сохранён на сервере (зашифрованным, см.
users.py) — это тот же круг, что у уведомлений о справках (cert_bot.py). Пароль из базы не выходит: он
расшифровывается только на время запроса к ЭИОС и в базе наблюдателя не хранится — там лишь снимок оценок.

Как часто: раз в 2 часа на человека, только днём (07:00–23:00 по Новосибирску) — оценки ставят в рабочее время,
а ночные запросы только нагружают ЭИОС. За круг (5 минут) — не больше MAX_PER_CYCLE человек, чтобы ЭИОС не
получал пачку входов разом.

Сбои: ЭИОС отвечает «неверный логин или пароль» (студент сменил пароль) — пауза сутки, а не повтор каждые
5 минут; прочие сбои (ЭИОС лежит, таймаут) — пауза растёт 15 мин → 30 → 60 … до 6 часов. Успешная проверка
сбрасывает паузу.

Что шлём: оценки, которых не было в прошлом снимке, и изменившиеся оценки. Первый снимок молчит — старые
оценки не должны прийти пачкой. Канала два, с независимыми выключателями (общие настройки аккаунта):
  — сообщение бота в Telegram/VK — gradeNotify (мини-апп: Профиль → Настройки → «Уведомлять о новых оценках»);
  — пуш в приложение (iOS, push.py) — gradePush, идёт на все устройства аккаунта независимо от мессенджеров.
Сбой одного канала не мешает другому и не ломает круг.
"""
from __future__ import annotations

import asyncio
import html
import json
import logging
import sqlite3
import time
from datetime import datetime
from typing import Any, Awaitable, Callable, Optional
from zoneinfo import ZoneInfo

import bot_i18n
import profile_sync
import push
import sqlite_db
import users

log = logging.getLogger("native-api.grades-watch")

# Заполняет native_api: grades(login, password) -> {"grades": [Grade]} (как /api/grades).
HOOKS: dict[str, Callable[..., Any]] = {}
_STATE: dict[str, Any] = {"db_path": "", "task": None}

CHECK_EVERY = 2 * 3600            # раз в два часа на человека
LOOP_EVERY = 300                  # круг — 5 минут
MAX_PER_CYCLE = 6                 # не больше стольких входов в ЭИОС за круг
DAY_HOURS = (7, 23)               # проверяем с 07:00 до 23:00 по Новосибирску
AUTH_PAUSE = 24 * 3600            # неверный пароль — сутки тишины
FAIL_PAUSE_FIRST = 15 * 60        # прочие сбои: 15 мин, дальше вдвое…
FAIL_PAUSE_MAX = 6 * 3600         # …но не больше 6 часов
SHOWN = 8                         # строк в одном сообщении
NSK = ZoneInfo("Asia/Novosibirsk")
SETTING = "gradeNotify"           # сообщение бота в Telegram/VK
PUSH_SETTING = "gradePush"        # пуш в приложение — отдельный выключатель


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            "CREATE TABLE IF NOT EXISTS grades_watch(user_id TEXT PRIMARY KEY, snapshot TEXT, "
            "checked_at REAL NOT NULL DEFAULT 0, next_at REAL NOT NULL DEFAULT 0, "
            "failures INTEGER NOT NULL DEFAULT 0, last_error TEXT NOT NULL DEFAULT '')")
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path")
    return sqlite_db.connect(path, timeout=10) if path else None


# ── Снимок и сравнение ──────────────────────────────────────────────────────

def _field(item: Any, name: str) -> str:
    value = item.get(name) if isinstance(item, dict) else getattr(item, name, "")
    return str(value or "").strip()


def snapshot_of(grades: list[Any]) -> dict[str, str]:
    """{«семестр|дисциплина|вид контроля»: оценка}. id у Grade случайный, поэтому ключ — по содержимому."""
    snap: dict[str, str] = {}
    for item in grades:
        key = "|".join((_field(item, "sourceTitle"), _field(item, "discipline"), _field(item, "controlType")))
        if key.strip("|"):
            snap[key] = _field(item, "value")
    return snap


def changes(previous: Optional[dict[str, str]], current: dict[str, str]) -> list[tuple[str, str, str]]:
    """Новые и изменившиеся оценки: [(дисциплина, вид контроля, оценка)]. Первый снимок (None) — ничего.

    Пустая оценка новостью не считается (строка в ЭИОС есть, оценки ещё нет); исчезнувшая — тоже.
    """
    if previous is None:
        return []
    news = []
    for key, value in current.items():
        if value and previous.get(key) != value:
            _, discipline, control = (key.split("|") + ["", "", ""])[:3]
            news.append((discipline, control, value))
    return news


def message(news: list[tuple[str, str, str]]) -> str:
    lines = [f"• {html.escape(d)} — {html.escape(c)}: <b>{html.escape(v)}</b>" for d, c, v in news[:SHOWN]]
    more = len(news) - SHOWN
    if more > 0:
        lines.append(f"…и ещё {more}")
    title = "📘 Новая оценка в ЭИОС" if len(news) == 1 else "📘 Новые оценки в ЭИОС"
    return (f"{title}\n\n" + "\n".join(lines) +
            "\n\nВыключить: мини-апп → Профиль → Настройки → «Уведомлять о новых оценках».")


def push_text(news: list[tuple[str, str, str]]) -> tuple[str, str]:
    """Заголовок и текст пуша: «📘 Новая оценка» / «📘 Новые оценки», «<дисциплина> — <оценка>»,
    у нескольких — первая и «и ещё N». Без html: APNs рисует обычный текст."""
    discipline, _, value = news[0]
    body = f"{discipline} — {value}"
    more = len(news) - 1
    if more > 0:
        body += f"\n…и ещё {more}"
    return ("📘 Новая оценка" if len(news) == 1 else "📘 Новые оценки"), body


# ── Очередь и паузы ─────────────────────────────────────────────────────────

def daytime(now: float) -> bool:
    hour = datetime.fromtimestamp(now, NSK).hour
    return DAY_HOURS[0] <= hour < DAY_HOURS[1]


def pause_after_failure(failures: int, auth: bool) -> float:
    """Сколько ждать после failures-го сбоя подряд (failures ≥ 1)."""
    if auth:
        return AUTH_PAUSE
    return min(FAIL_PAUSE_MAX, FAIL_PAUSE_FIRST * (2 ** max(0, failures - 1)))


def _due(now: float) -> list[tuple[str, Optional[sqlite3.Row]]]:
    """Люди с ЭИОС и паролем на сервере, которых пора проверить: давно не проверялись первыми."""
    connection = users._connection()
    if not connection:
        return []
    try:
        ids = [row["id"] for row in connection.execute(
            "SELECT id FROM users WHERE eios_password_enc IS NOT NULL AND eios_password_enc<>'' "
            "AND (tg_user_id IS NOT NULL OR vk_user_id IS NOT NULL)").fetchall()]
    finally:
        connection.close()
    watch = _connection()
    if not watch:
        return []
    try:
        seen = {row["user_id"]: row for row in watch.execute("SELECT * FROM grades_watch").fetchall()}
    finally:
        watch.close()
    due = []
    for user_id in ids:
        row = seen.get(user_id)
        if row is None:
            due.append((0.0, user_id, None))
        elif now >= row["next_at"] and now - row["checked_at"] >= CHECK_EVERY:
            due.append((row["checked_at"], user_id, row))
    due.sort(key=lambda item: item[0])
    return [(user_id, row) for _, user_id, row in due[:MAX_PER_CYCLE]]


def _save(user_id: str, snapshot: Optional[dict[str, str]], now: float, failures: int, next_at: float,
          error: str) -> None:
    connection = _connection()
    if not connection:
        return
    try:
        if snapshot is None:      # сбой: снимок не трогаем, только паузу и причину
            connection.execute(
                "INSERT INTO grades_watch(user_id, snapshot, checked_at, next_at, failures, last_error) "
                "VALUES(?,NULL,?,?,?,?) ON CONFLICT(user_id) DO UPDATE SET checked_at=excluded.checked_at, "
                "next_at=excluded.next_at, failures=excluded.failures, last_error=excluded.last_error",
                (user_id, now, next_at, failures, error))
        else:
            connection.execute(
                "INSERT INTO grades_watch(user_id, snapshot, checked_at, next_at, failures, last_error) "
                "VALUES(?,?,?,?,0,'') ON CONFLICT(user_id) DO UPDATE SET snapshot=excluded.snapshot, "
                "checked_at=excluded.checked_at, next_at=excluded.next_at, failures=0, last_error=''",
                (user_id, json.dumps(snapshot, ensure_ascii=False), now, next_at))
        connection.commit()
    finally:
        connection.close()


def _status(error: BaseException) -> tuple[str, bool]:
    """Короткая причина сбоя для журнала (без логина и пароля) и признак «неверный пароль»."""
    code = getattr(error, "status_code", None)
    auth = code in (401, 403) or type(error).__name__ == "EiosAuthError"
    return (f"HTTP {code}" if code else type(error).__name__), auth


async def check_user(user_id: str, row: Optional[sqlite3.Row], send: Callable[[str, int, str], Awaitable[Any]],
                     now: Optional[float] = None) -> int:
    """Проверить оценки человека; написать, если появились новые. Возвращает число отправленных сообщений."""
    now = now or time.time()
    found = await asyncio.to_thread(users.profile_by_id, user_id, True)
    if not found or not found.get("eiosLogin") or not found.get("eiosPassword"):
        return 0
    try:
        institution = users.eios_institution(found)
        kwargs = {"institution": institution} if institution == "ngmu" else {}
        result = await HOOKS["grades"](found["eiosLogin"], found["eiosPassword"], **kwargs)
    except Exception as error:   # noqa: BLE001 — сбой одного человека не роняет круг
        reason, auth = _status(error)
        failures = (row["failures"] if row else 0) + 1
        wait = pause_after_failure(failures, auth)
        await asyncio.to_thread(_save, user_id, None, now, failures, now + wait, reason)
        log.info("grades watch: eios failed (%s), pause %d min", reason, wait // 60)
        return 0
    grades = result.get("grades", []) if isinstance(result, dict) else list(result or [])
    current = snapshot_of(grades)
    previous = None
    if row is not None and row["snapshot"]:
        try:
            previous = json.loads(row["snapshot"])
        except (TypeError, ValueError):
            previous = None
    news = changes(previous, current)
    await asyncio.to_thread(_save, user_id, current, now, 0, now + CHECK_EVERY, "")
    if not news:
        return 0
    # Сообщение бота в Telegram/VK: только при включённом gradeNotify.
    sent = 0
    if await asyncio.to_thread(profile_sync.setting, user_id, SETTING, True):
        text = message(news)
        for platform, messenger in (("telegram", found.get("telegramId")), ("vk", found.get("vkId"))):
            if not messenger:
                continue
            try:
                with bot_i18n.speaking(platform, int(messenger)):
                    await send(platform, int(messenger), text)
                sent += 1
            except Exception as error:   # noqa: BLE001
                log.info("grades watch: send failed (%s)", type(error).__name__)
    # Пуш в приложение: на все устройства аккаунта, независимо от сообщения в мессенджеры.
    # Свой выключатель (gradePush); сбой пуша не мешает сообщению и следующему кругу.
    if await asyncio.to_thread(profile_sync.setting, user_id, PUSH_SETTING, True):
        try:
            await notify_app(user_id, news)
        except Exception as error:   # noqa: BLE001
            log.info("grades watch: push failed (%s)", type(error).__name__)
    return sent


async def notify_app(user_id: str, news: list[tuple[str, str, str]]) -> Optional[dict[str, Any]]:
    """Пуш о новых оценках на устройства аккаунта (push.py); нет зарегистрированных устройств — тихо."""
    targets = await asyncio.to_thread(push.user_devices, user_id)
    if not targets:
        return None
    title, body = push_text(news)
    return await push.send(targets, title, body, category=push.GRADE_CATEGORY)


async def run_once(send: Callable[[str, int, str], Awaitable[Any]], now: Optional[float] = None) -> int:
    now = now or time.time()
    if not daytime(now):
        return 0
    total = 0
    for user_id, row in await asyncio.to_thread(_due, now):
        total += await check_user(user_id, row, send, now)
    return total


async def _loop(send: Callable[[str, int, str], Awaitable[Any]]) -> None:
    await asyncio.sleep(90)
    while True:
        try:
            await run_once(send)
        except asyncio.CancelledError:
            raise
        except Exception as error:   # noqa: BLE001
            log.warning("grades watch: run failed: %r", error)
        await asyncio.sleep(LOOP_EVERY)


def start_watch(send: Callable[[str, int, str], Awaitable[Any]]) -> None:
    if _STATE.get("task") is None:
        _STATE["task"] = asyncio.create_task(_loop(send))


async def stop() -> None:
    task = _STATE.get("task")
    _STATE["task"] = None
    if task and not task.done():
        task.cancel()
        try:
            await task
        except BaseException:
            pass
