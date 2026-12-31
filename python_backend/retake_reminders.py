"""Напоминания о пересдачах (27.10.2026).

В списке пересдач у каждой есть колокольчик: подписался — бот (Telegram и/или ВКонтакте, где подключён) пишет
накануне вечером («Завтра пересдача…») и за два часа до начала. Подписка — на конкретную пересдачу группы по ключу
(retakes.retake_key): если кафедра перенесёт дату, напоминание придёт к новой дате. Пересдача прошла — подписка
удаляется. Всей группе ничего не рассылается: пересдачи касаются только тех, у кого долг.

Таблица retake_subs(user_id, key, grp, eve_day, soon_day, created_at). Удаляется вместе с аккаунтом (users.forget).
"""
from __future__ import annotations

import asyncio
import logging
import sqlite3
import time
from datetime import datetime, timedelta
from typing import Any, Awaitable, Callable, Optional

import retakes

log = logging.getLogger("timora.retake_reminders")

DB_PATH = ""
CHECK_EVERY = 600
EVENING_HOUR = 18
SOON = timedelta(hours=2)
MAX_SUBS = 30
_STATE: dict[str, Any] = {"task": None}

Sender = Callable[[str, str], Awaitable[bool]]


class ReminderError(Exception):
    pass


def configure(db_path: str) -> None:
    global DB_PATH
    DB_PATH = db_path
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("""
            CREATE TABLE IF NOT EXISTS retake_subs (
                user_id    TEXT NOT NULL,
                key        TEXT NOT NULL,
                grp        TEXT NOT NULL,
                eve_day    TEXT NOT NULL DEFAULT '',
                soon_day   TEXT NOT NULL DEFAULT '',
                created_at REAL NOT NULL,
                PRIMARY KEY (user_id, key)
            )""")
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    if not DB_PATH:
        return None
    connection = sqlite3.connect(DB_PATH, timeout=10)
    connection.row_factory = sqlite3.Row
    return connection


def keys_for(user_id: str, group: str) -> list[str]:
    connection = _connection()
    if not connection:
        return []
    try:
        rows = connection.execute("SELECT key FROM retake_subs WHERE user_id=? AND grp=?",
                                  (user_id, retakes.canon(group))).fetchall()
        return [row["key"] for row in rows]
    finally:
        connection.close()


async def subscribe(user_id: str, group: str, key: str, on: bool) -> dict[str, Any]:
    """Подписка на пересдачу группы. Ключ проверяется по текущей таблице — чужой мусор не сохраняем."""
    connection = _connection()
    if not connection:
        raise ReminderError("База недоступна, попробуйте позже.")
    try:
        if not on:
            connection.execute("DELETE FROM retake_subs WHERE user_id=? AND key=? AND grp=?",
                               (user_id, key, retakes.canon(group)))
            connection.commit()
            return {"ok": True, "on": False}
    finally:
        connection.close()
    try:
        items = await retakes.for_group(group)
    except retakes.RetakesUnavailable as error:
        raise ReminderError(str(error)) from error
    if not any(item["key"] == key for item in items):
        raise ReminderError("Эту пересдачу не нашли в таблице — обновите список.")
    connection = _connection()
    if not connection:
        raise ReminderError("База недоступна, попробуйте позже.")
    try:
        connection.execute("BEGIN IMMEDIATE")
        if connection.execute("SELECT 1 FROM retake_subs WHERE user_id=? AND key=?", (user_id, key)).fetchone():
            return {"ok": True, "on": True}
        count = connection.execute("SELECT COUNT(*) FROM retake_subs WHERE user_id=?", (user_id,)).fetchone()[0]
        if count >= MAX_SUBS:
            raise ReminderError(f"Можно следить не больше чем за {MAX_SUBS} пересдачами.")
        connection.execute("INSERT OR IGNORE INTO retake_subs(user_id, key, grp, created_at) VALUES(?, ?, ?, ?)",
                           (user_id, key, retakes.canon(group), time.time()))
        connection.commit()
        return {"ok": True, "on": True}
    finally:
        connection.close()


def _starts(item: dict[str, Any]) -> Optional[datetime]:
    """Начало пересдачи по Новосибирску, если вуз указал читаемое время."""
    if not item.get("day"):
        return None
    match = retakes._TIME_RE.search(item.get("time") or "")
    if not match:
        return None
    hours, minutes = map(int, match.groups())
    try:
        return datetime.fromisoformat(item["day"]).replace(hour=hours, minute=minutes, tzinfo=retakes._NSK)
    except ValueError:
        return None


def message(item: dict[str, Any], soon: bool) -> str:
    when = item.get("time") or "время уточняйте на кафедре"
    head = "⏰ Скоро пересдача" if soon else "📌 Завтра пересдача"
    lines = [f"{head}: {item['discipline']}" + (f" ({item['control'].lower()})" if item.get("control") else ""),
             item["date"] or f"{item['day']} · {when}"]
    if item.get("room"):
        lines.append(f"Где: {item['room']}")
    if item.get("teacher"):
        lines.append(f"Преподаватель: {item['teacher']}")
    if item.get("note"):
        lines.append(item["note"])
    lines.append("Удачи! Напоминание выключается в Timora: «Пересдачи» → колокольчик.")
    return "\n".join(lines)


async def run_once(send: Sender, now: Optional[datetime] = None) -> int:
    """Отправить, что пора. Возвращает число отправленных напоминаний."""
    connection = _connection()
    if not connection:
        return 0
    try:
        subs = connection.execute("SELECT * FROM retake_subs").fetchall()
    finally:
        connection.close()
    if not subs:
        return 0
    now = now or datetime.now(retakes._NSK)
    by_group: dict[str, dict[str, dict[str, Any]]] = {}
    sent = 0
    for sub in subs:
        try:
            if sub["grp"] not in by_group:
                items = {}
                for item in await retakes.for_group(sub["grp"], history=True):
                    # Будущая попытка идёт перед историей по тому же предмету.
                    items.setdefault(item["key"], item)
                by_group[sub["grp"]] = items
            item = by_group[sub["grp"]].get(sub["key"])
            starts = _starts(item) if item else None
            if item is None or not item.get("day"):
                # Отсутствие строки не подтверждает отмену. Дата может появиться в следующем снимке.
                continue
            midnight = datetime.fromisoformat(item["day"]).replace(tzinfo=retakes._NSK)
            if midnight.date() < now.date():
                _delete(sub["user_id"], sub["key"])
                continue
            evening = (midnight - timedelta(days=1)).replace(hour=EVENING_HOUR)
            if evening <= now < midnight:
                sent += await _deliver_once(send, sub, item, "eve_day")
            elif starts is not None and timedelta(0) < starts - now <= SOON:
                sent += await _deliver_once(send, sub, item, "soon_day")
        except retakes.RetakesUnavailable:
            break
        except Exception as error:
            # Одна битая запись таблицы вуза (дата, время) не должна останавливать напоминания всем группам.
            log.warning("retake reminders: подписка %s/%s пропущена (%r)", sub["user_id"], sub["key"], error)
    return sent


def _delete(user_id: str, key: str) -> None:
    connection = _connection()
    if connection:
        try:
            connection.execute("DELETE FROM retake_subs WHERE user_id=? AND key=?", (user_id, key))
            connection.commit()
        finally:
            connection.close()


def _replace_marker(sub, column, old, new):
    if column not in ("eve_day", "soon_day"):
        raise ValueError("Неизвестное напоминание")
    connection = _connection()
    if not connection:
        return False
    try:
        with connection:
            return connection.execute(
                f"UPDATE retake_subs SET {column}=? WHERE user_id=? AND key=? AND grp=? AND created_at=? AND {column}=?",
                (new, sub["user_id"], sub["key"], sub["grp"], sub["created_at"], old),
            ).rowcount == 1
    finally:
        connection.close()


async def _deliver_once(send, sub, item, column):
    # Резерв только для этой подписки и этапа. После сбоя процесса он истечёт.
    stamp = item["day"] + "T" + (item.get("time") or "")
    old = previous = sub[column]
    if old.startswith("@"):
        until, _, previous = old[1:].partition("|")
        if float(until) > time.time():
            return 0
    if previous in (item["day"], stamp):
        return 0
    reservation = f"@{time.time() + 180}|{previous}"
    if not await asyncio.to_thread(_replace_marker, sub, column, old, reservation):
        return 0
    try:
        async with asyncio.timeout(120):
            delivered = await send(sub["user_id"], message(item, soon=column == "soon_day"))
    except Exception:
        await asyncio.to_thread(_replace_marker, sub, column, reservation, previous)
        raise
    await asyncio.to_thread(_replace_marker, sub, column, reservation, stamp if delivered else previous)
    return int(bool(delivered))


async def _loop(send: Sender) -> None:
    await asyncio.sleep(60)
    while True:
        try:
            sent = await run_once(send)
            if sent:
                log.info("retake reminders: sent %d", sent)
        except asyncio.CancelledError:
            raise
        except Exception as error:
            log.warning("retake reminders: run failed: %r", error)
        await asyncio.sleep(CHECK_EVERY)


def start(send: Sender) -> None:
    if _STATE.get("task") is None:
        _STATE["task"] = asyncio.create_task(_loop(send))
