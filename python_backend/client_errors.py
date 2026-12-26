"""Отчёты о падениях и ошибках клиентов: iOS (MetricKit), Android (необработанные исключения), мини-апп (onerror).

До 14.11.2026 о падениях приложений было известно только из отзывов. Теперь клиенты присылают короткий
отчёт, сервер хранит последние MAX_ROWS штук, а утренний отчёт показывает сводку за сутки.

Что храним: платформа, версия, вид (crash / hang / error), «подпись» (первая строка ошибки — по ней
группируем), обрезанный стек, время. Чего НЕ храним: идентификатор человека или устройства, IP, содержимое
экранов. Из текста вычищаются e-mail, телефоны, длинные числа и токены — стектрейс не должен нести ПДн.
"""
from __future__ import annotations

import hashlib
import re
import sqlite3
import time
from typing import Any, Optional

import sqlite_db

PLATFORMS = ("ios", "android", "mini")
KINDS = ("crash", "hang", "error")
MAX_ROWS = 5000
MAX_MESSAGE = 500
MAX_STACK = 6000
# Один клиент в цикле падений не должен забить таблицу: не больше стольких одинаковых отчётов в час.
SAME_PER_HOUR = 20
_STATE: dict[str, Any] = {"db_path": ""}
_RECENT: dict[str, list[float]] = {}

_EMAIL = re.compile(r"[\w.+-]+@[\w-]+(\.[\w-]+)+")
_PHONE = re.compile(r"\+?\d[\d\s()-]{9,}\d")
_TOKEN = re.compile(r"\b[A-Za-z0-9_-]{32,}\b")
_LONG_NUMBER = re.compile(r"\b\d{7,}\b")


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            "CREATE TABLE IF NOT EXISTS client_errors(id INTEGER PRIMARY KEY AUTOINCREMENT, at REAL NOT NULL, "
            "platform TEXT NOT NULL, version TEXT NOT NULL DEFAULT '', kind TEXT NOT NULL, "
            "signature TEXT NOT NULL, message TEXT NOT NULL DEFAULT '', stack TEXT NOT NULL DEFAULT '')")
        connection.execute("CREATE INDEX IF NOT EXISTS idx_client_errors_at ON client_errors(at)")
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path")
    return sqlite_db.connect(path, timeout=5) if path else None


def scrub(text: Any, limit: int) -> str:
    """Убирает из текста то, что может быть персональными данными, и обрезает."""
    value = str(text or "")[: limit * 2]
    value = _EMAIL.sub("<email>", value)
    value = _TOKEN.sub("<token>", value)
    value = _PHONE.sub("<phone>", value)
    value = _LONG_NUMBER.sub("<n>", value)
    return value[:limit].strip()


def signature_of(message: str, stack: str) -> str:
    """Подпись для группировки: первая значимая строка ошибки, без чисел и адресов памяти."""
    first = next((line.strip() for line in (message or stack or "").splitlines() if line.strip()), "unknown")
    first = re.sub(r"0x[0-9a-fA-F]+", "0x…", first)
    first = re.sub(r"\d+", "N", first)
    return first[:160]


def record(platform: str, version: str, kind: str, message: str, stack: str,
           now: Optional[float] = None) -> bool:
    platform = (platform or "").lower()
    kind = (kind or "").lower()
    if platform not in PLATFORMS or kind not in KINDS:
        return False
    now = now or time.time()
    message = scrub(message, MAX_MESSAGE)
    stack = scrub(stack, MAX_STACK)
    version = re.sub(r"[^\w.()+ -]", "", str(version or ""))[:40]
    signature = signature_of(message, stack)
    key = hashlib.sha1(f"{platform}|{version}|{kind}|{signature}".encode()).hexdigest()
    recent = [at for at in _RECENT.get(key, []) if now - at < 3600]
    if len(recent) >= SAME_PER_HOUR:
        _RECENT[key] = recent
        return False
    _RECENT[key] = recent + [now]
    if len(_RECENT) > 5000:
        _RECENT.clear()
    connection = _connection()
    if not connection:
        return False
    try:
        connection.execute("INSERT INTO client_errors(at, platform, version, kind, signature, message, stack) "
                           "VALUES(?,?,?,?,?,?,?)", (now, platform, version, kind, signature, message, stack))
        connection.execute("DELETE FROM client_errors WHERE id <= (SELECT max(id) FROM client_errors) - ?", (MAX_ROWS,))
        connection.commit()
        return True
    except sqlite3.Error:
        return False
    finally:
        connection.close()


def summary(since: float, limit: int = 5, *, until: Optional[float] = None) -> list[tuple[str, str, str, str, int]]:
    """[(платформа, версия, вид, подпись, сколько)] за период — самые частые сверху."""
    connection = _connection()
    if not connection:
        return []
    try:
        rows = connection.execute(
            "SELECT platform, version, kind, signature, count(*) AS n FROM client_errors WHERE at >= ? AND at < ? "
            "GROUP BY platform, version, kind, signature ORDER BY n DESC LIMIT ?",
            (since, float("inf") if until is None else until, limit)).fetchall()
        return [(r["platform"], r["version"], r["kind"], r["signature"], int(r["n"])) for r in rows]
    except sqlite3.Error:
        return []
    finally:
        connection.close()


def report_lines(now: Optional[float] = None, *, since: Optional[float] = None) -> list[str]:
    """Строки для утреннего отчёта: падения и ошибки клиентов за сутки (пусто — ничего не пишем)."""
    end = time.time() if now is None else now
    items = summary(end - 86400 if since is None else since, until=end)
    if not items:
        return []
    names = {"ios": "iOS", "android": "Android", "mini": "мини-апп"}
    kinds = {"crash": "падение", "hang": "зависание", "error": "ошибка"}
    lines = ["Сбои приложений за сутки:"]
    for platform, version, kind, signature, count in items:
        lines.append(f"• {names.get(platform, platform)} {version} — {kinds.get(kind, kind)} ×{count}: {signature[:90]}")
    return lines
