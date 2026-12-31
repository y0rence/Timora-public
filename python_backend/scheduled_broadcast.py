"""Отправка запланированного объявления по одному или нескольким вузам."""

from __future__ import annotations

import argparse
import asyncio
import fcntl
import json
import os
import secrets
import sqlite3
from contextlib import closing
from datetime import datetime
from pathlib import Path

import audit
import broadcast
import telegram_link
import users
import vk_link


async def send(state_path: Path, recipients: broadcast.Recipients, text: str, *,
               deadline: datetime | None = None, unavailable: frozenset[str] = frozenset()) -> dict[str, int]:
    """После сбоя продолжаем с оставшихся адресатов, сохраняя результат каждой попытки."""
    with state_path.with_suffix(".lock").open("a") as lock, closing(sqlite3.connect(state_path)) as state:
        fcntl.flock(lock, fcntl.LOCK_EX)
        state.executescript("""
            CREATE TABLE IF NOT EXISTS attempts(
                channel TEXT, recipient INTEGER, status TEXT, PRIMARY KEY(channel, recipient)
            );
            CREATE TABLE IF NOT EXISTS result(status TEXT, count INTEGER);
        """)
        previous = dict(state.execute("SELECT status, count FROM result"))
        if previous:
            return previous

        def save(channel: str, recipient: int, status: str) -> str:
            with state:
                state.execute("INSERT INTO attempts VALUES (?, ?, ?) ON CONFLICT(channel, recipient) "
                              "DO UPDATE SET status=excluded.status", (channel, recipient, status))
            return status

        deferred = set(unavailable)
        retry_pending = False

        async def attempt(channel: str, recipient: int) -> str:
            nonlocal retry_pending
            row = state.execute("SELECT status FROM attempts WHERE channel=? AND recipient=?",
                                (channel, recipient)).fetchone()
            if row and row[0] != "retry":
                return row[0]
            remaining = (deadline - datetime.now(deadline.tzinfo)).total_seconds() if deadline is not None else None
            if remaining is not None and remaining <= 0:
                return save(channel, recipient, "expired")
            if channel in deferred:
                retry_pending = True
                return save(channel, recipient, "retry")
            # При потере ответа сервера нельзя повторять отправку вслепую.
            save(channel, recipient, "uncertain")
            try:
                async with asyncio.timeout(remaining):
                    status = await broadcast.scheduled_status(channel, recipient, text,
                                                              random_id=secrets.randbelow(2**31 - 1) + 1)
            except TimeoutError:
                status = "uncertain"
            save(channel, recipient, status)
            if status == "retry":
                retry_pending = True
                deferred.add(channel)
            await asyncio.sleep(0.12 if channel == "telegram" else 0.35)
            return status

        fallback = set()
        for recipient in recipients.telegram:
            result = await attempt("telegram", recipient)
            if result == "blocked" and recipient in recipients.vk_fallback:
                fallback.add(recipients.vk_fallback[recipient])
        for recipient in sorted(set(recipients.vk) | fallback):
            await attempt("vk", recipient)
        report = dict(state.execute("""
            SELECT channel || '_' || status, COUNT(*) FROM attempts GROUP BY channel, status
        """))
        report["initial_recipients"] = recipients.total
        report["pending_retry"] = int(retry_pending)
        if not retry_pending:
            with state:
                state.executemany("INSERT INTO result VALUES (?, ?)", report.items())
        audit.record("scheduled_broadcast", details={"job": state_path.stem,
                     "institutions": list(recipients.institutions), "report": report})
        return report


def finalize_expired(state_path: Path) -> dict[str, int]:
    """Завершаем ранее начатый запуск без чтения новых получателей или отправки."""
    if not state_path.is_file():
        return {"pending_retry": 0, "not_started": 1}
    with state_path.with_suffix(".lock").open("a") as lock, closing(sqlite3.connect(state_path)) as state:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not state.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='attempts'").fetchone():
            return {"pending_retry": 0, "not_started": 1}
        with state:
            state.execute("CREATE TABLE IF NOT EXISTS result(status TEXT, count INTEGER)")
            previous = dict(state.execute("SELECT status, count FROM result"))
            if previous:
                return previous
            state.execute("UPDATE attempts SET status='expired' WHERE status='retry'")
            report = dict(state.execute("SELECT channel || '_' || status, COUNT(*) FROM attempts GROUP BY channel, status"))
            report["pending_retry"] = 0
            state.executemany("INSERT INTO result VALUES (?, ?)", report.items())
            return report


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("config", type=Path)
    parser.add_argument("--state-dir", type=Path, default=Path("/var/lib/timora-broadcasts"))
    parser.add_argument("--preview", action="store_true")
    options = parser.parse_args()
    config = json.loads(options.config.read_text(encoding="utf-8"))
    start = datetime.fromisoformat(config["send_at"])
    deadline = datetime.fromisoformat(config["expires_at"])
    if start.utcoffset() is None or deadline.utcoffset() is None or deadline <= start:
        parser.error("Укажите время отправки и окончания с часовым поясом.")
    now = datetime.now(start.tzinfo)
    state_path = options.state_dir / f"{options.config.stem}.sqlite3"
    if not options.preview and now >= deadline:
        print(json.dumps(finalize_expired(state_path), ensure_ascii=False))
        return
    if not options.preview and now < start:
        print("Время рассылки ещё не наступило.")
        return
    text = broadcast.clean_text(config["text"])
    if not text or not broadcast.is_university_target(config["target"]):
        parser.error("Нужны текст и аудитория по вузам.")
    db_path = os.environ.get("DB_PATH") or "/opt/timora/data/native.sqlite3"
    if not Path(db_path).is_file():
        parser.error("База Timora недоступна.")
    users._STATE["db_path"] = db_path
    recipients = broadcast.resolve(config["target"], strict=True)
    if not recipients.institutions or recipients.unknown:
        parser.error("Проверьте названия вузов.")
    tg_ready = not recipients.telegram or bool(telegram_link.token())
    vk_ready = not (recipients.vk or recipients.vk_fallback) or bool(vk_link.group_token())
    if options.preview:
        print(json.dumps({"universities": recipients.institutions, "send_at": start.isoformat(),
                          "telegram": len(recipients.telegram), "vk": len(recipients.vk),
                          "vk_reserve": len(recipients.vk_fallback),
                          "telegram_ready": tg_ready, "vk_ready": vk_ready}, ensure_ascii=False))
        return
    audit.configure(db_path)
    unavailable = frozenset(channel for channel, ready in (("telegram", tg_ready), ("vk", vk_ready)) if not ready)
    report = asyncio.run(send(options.state_dir / f"{options.config.stem}.sqlite3",
                              recipients, text, deadline=deadline, unavailable=unavailable))
    print(json.dumps(report, ensure_ascii=False))
    if report.get("pending_retry"):
        raise SystemExit(75)


if __name__ == "__main__":
    main()
