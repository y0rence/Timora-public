"""
Журнал значимых действий: входы, привязки, изменения и удаление профиля.

Нужен, чтобы после инцидента можно было ответить на вопрос «что произошло».
Персональных данных в журнале нет: только идентификатор устройства, тип события
и короткие технические детали.
"""

from __future__ import annotations

import json
import logging
import sqlite3
import time
from typing import Any, Optional
import audit_chain
import sqlite_db

log = logging.getLogger("native-api.audit")

_STATE: dict[str, Any] = {"db_path": ""}
MAX_ROWS = 50_000


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS audit_log(
                id        INTEGER PRIMARY KEY AUTOINCREMENT,
                at        REAL,
                event     TEXT,
                device_id TEXT,
                details   TEXT
            )
            """
        )
        connection.execute("CREATE INDEX IF NOT EXISTS idx_audit_at ON audit_log(at)")
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path") or ""
    if not path:
        return None
    try:
        connection = sqlite_db.connect(path, timeout=10)
        connection.execute("PRAGMA journal_mode=WAL")
        return connection
    except Exception:
        return None


def record(event: str, device_id: Optional[str] = None, details: Optional[dict[str, Any]] = None) -> None:
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            "INSERT INTO audit_log(at, event, device_id, details) VALUES(?,?,?,?)",
            (time.time(), event, device_id or "", json.dumps(details or {}, ensure_ascii=False)[:500]),
        )
        # Держим журнал в разумных пределах — это не архив, а следы последних событий.
        connection.execute(
            "DELETE FROM audit_log WHERE id < (SELECT MAX(id) - ? FROM audit_log)", (MAX_ROWS,)
        )
        connection.commit()
    except Exception as error:
        log.warning("audit: запись не сохранена: %r", error)
    finally:
        connection.close()
    # Этот журнал держит последние 50 000 событий и чистится; неизменяемая копия — в цепочке audit_chain.
    if audit_chain.enabled():
        audit_chain.record(f"device:{device_id}" if device_id else "", event, audit_chain.safe_detail(details or {}))


def recent(limit: int = 100) -> list[dict[str, Any]]:
    connection = _connection()
    if not connection:
        return []
    try:
        rows = connection.execute(
            "SELECT at, event, device_id, details FROM audit_log ORDER BY id DESC LIMIT ?", (min(limit, 500),)
        ).fetchall()
        return [
            {"at": row["at"], "event": row["event"], "deviceId": row["device_id"], "details": row["details"]}
            for row in rows
        ]
    finally:
        connection.close()
