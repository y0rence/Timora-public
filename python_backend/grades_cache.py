"""Запасная копия последних оценок ЭИОС — на случай, когда сайт ЭИОС не отвечает.

ЭИОС СибГУТИ регулярно лежит («Нет связи с сайтом СибГУТИ» — 87 раз за неделю ноября 2026), и тогда
студент видел ошибку вместо оценок, хотя час назад они у нас были. Теперь последний удачный ответ
хранится здесь и отдаётся, ТОЛЬКО если ЭИОС не ответил (сеть, таймаут, 5xx) — не при неверном пароле.

Безопасность:
- ключ записи — HMAC (field_crypto.blind) от пары «логин + пароль». Пока ЭИОС лежит, пароль проверить
  нельзя, поэтому копию откроет только тот, кто знает верный пароль; по одному логину чужие оценки не достать;
- сами оценки зашифрованы (field_crypto.seal, ключ ПДн) — как остальные персональные данные в базе;
- срок хранения MAX_AGE (14 дней): копия — на время сбоя, а не архив оценок.
"""
from __future__ import annotations

import json
import logging
import sqlite3
import time
from typing import Any, Optional

import field_crypto
import sqlite_db

log = logging.getLogger("native-api.grades-cache")

MAX_AGE = 14 * 86400
_STATE: dict[str, Any] = {"db_path": ""}


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("CREATE TABLE IF NOT EXISTS grades_cache(key TEXT PRIMARY KEY, rows TEXT NOT NULL, "
                           "saved_at REAL NOT NULL, login_idx TEXT NOT NULL DEFAULT '')")
        connection.execute("CREATE INDEX IF NOT EXISTS idx_grades_cache_login ON grades_cache(login_idx)")
        connection.execute("DELETE FROM grades_cache WHERE saved_at < ?", (time.time() - MAX_AGE,))
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path")
    return sqlite_db.connect(path, timeout=5) if path else None


def _key(login: str, password: str) -> str:
    # normalize() в blind() схлопывает регистр и пробелы — для пароля это недопустимо, поэтому пароль
    # входит в строку как hex: регистр букв пароля сохраняется в ключе.
    return field_crypto.blind(f"{login.strip().lower()}\x00{password.encode('utf-8').hex()}", "grades_cache")


def _login_idx(login: str) -> str:
    return field_crypto.blind(login.strip().lower(), "grades_cache_login")


def save(login: str, password: str, rows: list[dict[str, Any]]) -> None:
    """Запомнить удачный ответ ЭИОС. Пустой список не сохраняем: он не поможет при сбое."""
    if not rows or not login or not password:
        return
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("INSERT OR REPLACE INTO grades_cache(key, rows, saved_at, login_idx) VALUES(?,?,?,?)",
                           (_key(login, password), field_crypto.seal(json.dumps(rows, ensure_ascii=False)),
                            time.time(), _login_idx(login)))
        connection.commit()
    except sqlite3.Error as error:
        log.warning("grades cache: не сохранилось: %r", error)
    finally:
        connection.close()


def load(login: str, password: str, now: Optional[float] = None) -> Optional[tuple[list[dict[str, Any]], float]]:
    """(оценки, когда сохранены) или None."""
    if not login or not password:
        return None
    connection = _connection()
    if not connection:
        return None
    try:
        row = connection.execute("SELECT rows, saved_at FROM grades_cache WHERE key=?",
                                 (_key(login, password),)).fetchone()
    except sqlite3.Error:
        return None
    finally:
        connection.close()
    if not row or (now or time.time()) - float(row["saved_at"]) > MAX_AGE:
        return None
    try:
        rows = json.loads(field_crypto.open_(row["rows"]) or "[]")
    except ValueError:
        return None
    return (rows, float(row["saved_at"])) if isinstance(rows, list) and rows else None


def forget_login(login: str) -> int:
    """Стереть все копии по логину ЭИОС (удаление аккаунта, «Забыть ЭИОС»). Пароль для этого не нужен."""
    if not (login or "").strip():
        return 0
    connection = _connection()
    if not connection:
        return 0
    try:
        removed = connection.execute("DELETE FROM grades_cache WHERE login_idx=?", (_login_idx(login),)).rowcount
        connection.commit()
        return removed
    except sqlite3.Error:
        return 0
    finally:
        connection.close()
