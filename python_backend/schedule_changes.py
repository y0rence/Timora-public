"""Уведомления об изменениях расписания — каждому человеку отдельно.

    Telegram — выключено по умолчанию, включается в настройках мини-аппа.
    ВКонтакте — включено по умолчанию; выключить можно в мини-аппе или сообщением боту «уведомления выключить».

Сравнение дней и текст — те же, что у групповых чатов (group_chats.describe_changes). Снимки расписания
хранятся отдельно, с префиксом «notify:», — чтобы групповой чат и человек не забирали изменения друг у друга.
Работают только люди с привязанной группой; у кого группы нет, ничего не получит.
"""
from __future__ import annotations

import asyncio
import html
import logging
import re
import sqlite3
import time
from datetime import timedelta
from typing import Any, Callable, Optional

import group_chats
import sqlite_db

log = logging.getLogger("native-api.schedule_changes")
DEFAULTS = {"telegram": False, "vk": True}
_STATE: dict[str, Any] = {"db_path": "", "task": None}


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            "CREATE TABLE IF NOT EXISTS change_alerts("
            "platform TEXT NOT NULL, user_id INTEGER NOT NULL, enabled INTEGER NOT NULL, "
            "updated_at REAL NOT NULL DEFAULT 0, PRIMARY KEY(platform, user_id))")
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path") or ""
    return sqlite_db.connect(path, timeout=10) if path else None


def status(platform: str, user_id: int) -> dict[str, Any]:
    try:
        connection = _connection()
        if not connection:
            return {"enabled": DEFAULTS.get(platform, False)}
        try:
            row = connection.execute("SELECT enabled FROM change_alerts WHERE platform=? AND user_id=?",
                                     (platform, int(user_id))).fetchone()
        finally:
            connection.close()
    except sqlite3.Error:
        return {"enabled": DEFAULTS.get(platform, False)}     # база недоступна — показываем умолчание
    return {"enabled": bool(row["enabled"]) if row else DEFAULTS.get(platform, False)}


def set_enabled(platform: str, user_id: int, enabled: bool) -> dict[str, Any]:
    connection = _connection()
    if not connection:
        raise RuntimeError("database unavailable")
    try:
        connection.execute(
            "INSERT INTO change_alerts(platform, user_id, enabled, updated_at) VALUES(?,?,?,?) "
            "ON CONFLICT(platform, user_id) DO UPDATE SET enabled=excluded.enabled, updated_at=excluded.updated_at",
            (platform, int(user_id), 1 if enabled else 0, time.time()))
        connection.commit()
    finally:
        connection.close()
    return {"enabled": bool(enabled)}


def _recipients() -> list[dict[str, Any]]:
    """Люди с группой, которым нужны уведомления: {platform, user_id, institution, group}."""
    import profile_sync

    connection = _connection()
    if not connection:
        return []
    try:
        people: list[tuple[str, int, str, str]] = []   # (платформа, id, профиль, группа)
        for row in connection.execute(
                "SELECT id, vk_user_id, tg_user_id, study_group FROM users WHERE study_group<>''"):
            if row["vk_user_id"]:
                people.append(("vk", int(row["vk_user_id"]), row["id"], row["study_group"]))
            if row["tg_user_id"]:
                people.append(("telegram", int(row["tg_user_id"]), row["id"], row["study_group"]))
        overrides = {(r["platform"], int(r["user_id"])): bool(r["enabled"])
                     for r in connection.execute("SELECT platform, user_id, enabled FROM change_alerts")}
    finally:
        connection.close()
    out = []
    for platform, user_id, profile_id, group in people:
        if not overrides.get((platform, user_id), DEFAULTS[platform]):
            continue
        institution = profile_sync.public(profile_id).get("institution", "") or "sibsutis"
        out.append({"platform": platform, "user_id": user_id, "institution": institution, "group": group})
    return out


def _plain(text: str) -> str:
    return html.unescape(re.sub(r"<[^>]+>", "", text))


async def run(fetch: Callable[..., Any], short_name: Callable[[str], str], moment: Optional[Any] = None) -> int:
    """Один проход: сравниваем дни каждой группы с прошлым снимком и пишем тем, у кого группа."""
    import telegram_link
    import vk_link

    moment = moment or group_chats.now_nsk()
    today = moment.date()
    recipients = await asyncio.to_thread(_recipients)
    by_group: dict[tuple[str, str], list[dict[str, Any]]] = {}
    for person in recipients:
        by_group.setdefault((person["institution"], person["group"]), []).append(person)
    sent = 0
    for (institution, group), people in by_group.items():
        try:
            days = await group_chats._range(fetch, institution, group, today, today + timedelta(days=group_chats.CHANGES_DAYS - 1))
        except Exception as error:  # noqa: BLE001 — одна группа не должна останавливать остальные
            log.warning("changes: %s/%s skipped (%s: %s)", institution, group, type(error).__name__, error)
            continue
        blocks = []
        for offset in range(group_chats.CHANGES_DAYS):
            day = today + timedelta(days=offset)
            key = day.strftime("%d.%m.%Y")
            if key not in days:
                continue
            previous = await asyncio.to_thread(group_chats._watch_store, "notify:" + institution, group, key, days[key])
            if previous is None:
                continue
            lines = group_chats.describe_changes(previous, days[key])
            if lines:
                blocks.append(f"<b>{group_chats._day_title(day)}</b>\n" + "\n".join(lines))
        if not blocks:
            continue
        where = " · ".join(x for x in (group, short_name(institution)) if x)
        text = f"🔔 <b>Изменения в расписании</b> · {html.escape(where)}\n\n" + "\n\n".join(blocks)
        for person in people:
            try:
                if person["platform"] == "vk":
                    await vk_link.send(person["user_id"], _plain(text[:4000]))
                else:
                    await telegram_link.send_message(person["user_id"], text[:4000])
                sent += 1
            except Exception as error:  # noqa: BLE001
                log.warning("changes: не отправлено %s %s (%s)", person["platform"], person["user_id"], type(error).__name__)
    return sent


async def _loop(fetch: Callable[..., Any], short_name: Callable[[str], str]) -> None:
    await asyncio.sleep(120)
    while True:
        try:
            moment = group_chats.now_nsk()
            if group_chats.CHANGES_HOURS[0] <= moment.hour < group_chats.CHANGES_HOURS[1]:
                await run(fetch, short_name, moment)
        except asyncio.CancelledError:
            raise
        except Exception as error:  # noqa: BLE001
            log.warning("changes: loop error: %r", error)
        await asyncio.sleep(group_chats.CHANGES_EVERY)


def start(fetch: Callable[..., Any], short_name: Callable[[str], str]) -> None:
    if _STATE.get("task") is None:
        _STATE["task"] = asyncio.create_task(_loop(fetch, short_name))
