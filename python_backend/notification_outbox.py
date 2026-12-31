"""Очередь учебных уведомлений в той же базе, что и снимки."""
from __future__ import annotations

import asyncio
import json
import logging
import time
from contextlib import closing
from sqlite3 import Connection
from typing import Awaitable, Callable

log = logging.getLogger("native-api.notification-outbox")
RETRY_SECONDS = 300
CLAIM_SECONDS = 180
MAX_ATTEMPTS = 5


def configure(db: Connection) -> None:
    db.execute("""CREATE TABLE IF NOT EXISTS notification_outbox(
        id INTEGER PRIMARY KEY AUTOINCREMENT, stream TEXT NOT NULL, payload TEXT NOT NULL,
        due REAL NOT NULL, expires REAL NOT NULL, attempts INTEGER NOT NULL DEFAULT 0
    )""")
    db.execute("CREATE INDEX IF NOT EXISTS notification_outbox_due ON notification_outbox(stream,due,id)")


def enqueue(db: Connection, stream: str, payload: dict, now: float, lifetime: float) -> None:
    db.execute("INSERT INTO notification_outbox(stream,payload,due,expires) VALUES(?,?,?,?)",
               (stream, json.dumps(payload, ensure_ascii=False), now, now + lifetime))


def _claim(connect, stream, now, limit):
    db = connect()
    if db is None:
        return []
    with closing(db), db:
        db.execute("DELETE FROM notification_outbox WHERE stream=? AND (expires<=? OR (due<=? AND attempts>=?))",
                   (stream, now, now, MAX_ATTEMPTS))
        return db.execute("""UPDATE notification_outbox SET due=?, attempts=attempts+1
            WHERE id IN (SELECT id FROM notification_outbox WHERE stream=? AND due<=?
                         ORDER BY due,id LIMIT ?)
            RETURNING id,payload,attempts,expires""", (now + CLAIM_SECONDS, stream, now, limit)).fetchall()


def _finish(connect, job, now, outcome):
    db = connect()
    if db is None:
        return
    with closing(db), db:
        if outcome != "retry" or job["attempts"] >= MAX_ATTEMPTS:
            db.execute("DELETE FROM notification_outbox WHERE id=? AND attempts=?", (job["id"], job["attempts"]))
        else:
            delay = RETRY_SECONDS * (2 ** (job["attempts"] - 1))
            db.execute("UPDATE notification_outbox SET due=? WHERE id=? AND attempts=?",
                       (now + delay, job["id"], job["attempts"]))


async def deliver(connect, stream: str, now: float, sender: Callable[[dict], Awaitable[str]], *, limit=100) -> int:
    sent = 0
    started = time.monotonic()
    for _ in range(limit):
        at = now + time.monotonic() - started
        jobs = await asyncio.to_thread(_claim, connect, stream, at, 1)
        if not jobs:
            break
        job = jobs[0]
        try:
            async with asyncio.timeout(min(120, max(0, job["expires"] - at))):
                outcome = await sender(json.loads(job["payload"]))
        except Exception as error:
            log.warning("%s: ошибка уведомления (%s)", stream, type(error).__name__)
            outcome = "retry"
        await asyncio.to_thread(_finish, connect, job, now + time.monotonic() - started, outcome)
        sent += int(outcome == "sent")
    return sent
