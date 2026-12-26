"""Лимиты Timora AI и промокоды на их расширение.

Запрос к модели стоит денег, поэтому число запросов ограничено. Раньше лимит
считался по IP-адресу и нигде не показывался: студент упирался в «rate limit
exceeded» и не понимал, сколько осталось и когда обновится.

Здесь лимит:
  • считается на конкретного студента (устройство или аккаунт мессенджера),
    а не на адрес — в кампусной сети один Wi-Fi на всех;
  • виден клиенту (`/api/ai/limits`) — приложение показывает остаток;
  • расширяется промокодом (`/api/ai/promo`).

Счётчик — окно фиксированной длины: проще объяснить студенту, когда обновится.
Состояние живёт в таблице `settings` рядом с остальными настройками, поэтому
переживает перезапуск сервиса.
"""
from __future__ import annotations

import json
import asyncio
import logging
import secrets
import sqlite3
import time
from contextlib import asynccontextmanager
from dataclasses import dataclass
from typing import Any, Optional

log = logging.getLogger("native-api.ai-limits")

import runtime_config
import sqlite_db

DB_PATH = ""


def window_seconds() -> int:
    """Длина окна лимита. С 11.11.2026 — сутки: у всех пять вопросов в день, счётчик обнуляется через 24 часа
    после первого вопроса. Меняется переменной AI_WINDOW_HOURS без перезапуска."""
    try:
        return max(3600, int(float(runtime_config.get("AI_WINDOW_HOURS", "24")) * 3600))
    except (TypeError, ValueError):
        return 24 * 3600


def default_limit() -> int:
    """Базовое число запросов за окно: пять в день у всех (меняется AI_LIMIT без перезапуска)."""
    try:
        return max(1, int(runtime_config.get("AI_LIMIT", "5")))
    except (TypeError, ValueError):
        return 5


def cost_of(model: str) -> int:
    """Сколько «запросов» стоит обращение к модели.

    Часть моделей у провайдера расходуется по два запроса за обращение, поэтому
    считать их наравне с обычными нечестно: студент упирался бы в лимит вдвое
    быстрее и не понимал почему. Таблица задаётся строкой вида
    «china-fable-5:2,china-sonnet-4-6:2» и меняется без перезапуска.
    """
    name = (model or "").strip().lower()
    if not name:
        return 1
    for pair in runtime_config.get("AI_MODEL_COSTS", "").split(","):
        key, _, value = pair.partition(":")
        if key.strip().lower() == name:
            try:
                return max(1, int(value))
            except ValueError:
                return 1
    return 1


# Совместимость: часть кода читает WINDOW как константу.
WINDOW = window_seconds()
DEFAULT_LIMIT = default_limit()
_USAGE_PREFIX = "ai_usage:"
_BONUS_PREFIX = "ai_bonus:"
_CODES_KEY = "ai_promo_codes"


def configure(path: str) -> None:
    global DB_PATH
    DB_PATH = path or ""


def _connect() -> Optional[sqlite3.Connection]:
    if not DB_PATH:
        return None
    try:
        connection = sqlite_db.connect(DB_PATH, timeout=10, row=False)
        connection.execute("PRAGMA journal_mode=WAL")
        connection.execute("CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT)")
        return connection
    except Exception as error:
        log.warning("ai-limits: база недоступна (%s)", type(error).__name__)
        return None


def _read(key: str, connection=None) -> Any:
    owned = connection is None
    connection = _connect() if owned else connection
    if connection is None:
        return None
    try:
        row = connection.execute("SELECT value FROM settings WHERE key=?", (key,)).fetchone()
        return json.loads(row[0]) if row and row[0] else None
    except Exception:
        if not owned:
            raise
        return None
    finally:
        if owned:
            connection.close()


def _write(key: str, value: Any, connection=None) -> None:
    owned = connection is None
    connection = _connect() if owned else connection
    if connection is None:
        return
    try:
        connection.execute(
            "INSERT INTO settings(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            (key, json.dumps(value, ensure_ascii=False)),
        )
        if owned:
            connection.commit()
    except Exception as error:
        if not owned:
            raise
        log.warning("ai-limits: не удалось записать %s (%s)", key, type(error).__name__)
    finally:
        if owned:
            connection.close()


def _usage(actor, connection, now, window):
    record = _read(_USAGE_PREFIX + actor, connection) or {}
    if now - float(record.get("start") or 0) >= window:
        record = {"start": now, "used": 0}
    record["pending"] = {key: value for key, value in record.get("pending", {}).items()
                         if value["until"] > now}
    return record


def _pending(record):
    return sum(value["cost"] for value in record.get("pending", {}).values())


def _current_bonus(actor, connection, now):
    bonus = _read(_BONUS_PREFIX + actor, connection) or {}
    return max(0, int(bonus.get("extra") or 0)) if float(bonus.get("until") or 0) > now else 0


class LimitUnavailable(RuntimeError):
    pass


def _reserve(actor, cost):
    if not actor:
        raise LimitUnavailable("AI identity is required")
    window, base_limit, now = window_seconds(), default_limit(), time.time()
    connection = _connect()
    if connection is None:
        raise LimitUnavailable("AI limits database unavailable")
    try:
        connection.execute("BEGIN IMMEDIATE")
        record = _usage(actor, connection, now, window)
        cost = max(1, int(cost))
        if int(record.get("used") or 0) + _pending(record) + cost > base_limit + _current_bonus(actor, connection, now):
            return None
        ticket = secrets.token_urlsafe(18)
        record["pending"][ticket] = {"cost": cost, "until": now + 300}
        _write(_USAGE_PREFIX + actor, record, connection)
        connection.commit()
        return ticket
    except sqlite3.Error:
        raise LimitUnavailable("AI limits database unavailable") from None
    finally:
        connection.close()


def _finish(actor, ticket, cost=0):
    connection = _connect()
    if connection is None:
        raise LimitUnavailable("AI limits database unavailable")
    try:
        connection.execute("BEGIN IMMEDIATE")
        record = _read(_USAGE_PREFIX + actor, connection) or {}
        reservation = record.get("pending", {}).pop(ticket, None)
        if reservation:
            record["used"] = int(record.get("used") or 0) + min(max(0, int(cost)), reservation["cost"])
            _write(_USAGE_PREFIX + actor, record, connection)
        connection.commit()
    finally:
        connection.close()


@dataclass
class Budget:
    charged: int = 0

    def commit(self, cost=1):
        self.charged = max(1, int(cost))


@asynccontextmanager
async def budget(actor, cost=1):
    """Reserve before upstream, commit only delivered output; errors refund safely."""
    from fastapi import HTTPException

    task = asyncio.create_task(asyncio.to_thread(_reserve, actor, cost))
    try:
        ticket = await asyncio.shield(task)
    except asyncio.CancelledError:
        ticket = await task
        if ticket:
            await asyncio.to_thread(_finish, actor, ticket)
        raise
    except LimitUnavailable:
        raise HTTPException(503, "AI limits temporarily unavailable") from None
    if ticket is None:
        raise HTTPException(429, "Лимит запросов к ИИ исчерпан", headers={"Retry-After": "60"})
    usage = Budget()
    try:
        # Also bounds an upstream SSE peer that continuously trickles data.
        async with asyncio.timeout(180):
            yield usage
    finally:
        await asyncio.shield(asyncio.to_thread(_finish, actor, ticket, usage.charged))


def _bonus(actor: str) -> int:
    """Действующая надбавка к лимиту. Просроченные промокоды не учитываем."""
    record = _read(_BONUS_PREFIX + actor) or {}
    if not isinstance(record, dict):
        return 0
    if float(record.get("until") or 0) <= time.time():
        return 0
    return max(0, int(record.get("extra") or 0))


def limit_for(actor: str) -> int:
    return default_limit() + _bonus(actor)


def status(actor: str) -> dict[str, Any]:
    """Сколько запросов израсходовано и когда счётчик обнулится."""
    now = time.time()
    window = window_seconds()
    record = _usage(actor, None, now, window)
    start = float(record.get("start") or 0)
    used = int(record.get("used") or 0)
    if now - start >= window:
        start, used = now, 0
    limit = limit_for(actor)
    bonus_record = _read(_BONUS_PREFIX + actor) or {}
    bonus_until = float(bonus_record.get("until") or 0)
    return {
        "used": min(used, limit),
        "limit": limit,
        "remaining": max(0, limit - used - _pending(record)),
        "windowSeconds": window,
        "resetInSeconds": max(0, int(window - (now - start))) if used else window,
        "bonus": _bonus(actor),
        "bonusUntilSeconds": max(0, int(bonus_until - now)) if bonus_until > now else 0,
    }


def allow(actor: str, cost: int = 1, charge: bool = True) -> bool:
    """Разрешает запрос стоимостью `cost` и списывает его.

    `charge=False` — только проверка остатка: так middleware отсекает исчерпанный
    лимит до разбора тела запроса, а списывает уже обработчик, когда знает модель.
    """
    if not charge:
        return status(actor)["remaining"] >= max(1, cost)
    try:
        ticket = _reserve(actor, cost)
        if ticket is None:
            return False
        _finish(actor, ticket, cost)
        return True
    except (LimitUnavailable, sqlite3.Error):
        return False


def spend(actor: str, model: str = "") -> bool:
    """Списывает стоимость обращения к конкретной модели."""
    return allow(actor, cost=cost_of(model), charge=True)


# ── Промокоды ───────────────────────────────────────────────────────────────
# Хранятся в базе: {"КОД": {"extra": 30, "hours": 24, "usesLeft": 100}}.
# usesLeft = -1 означает «без ограничения по числу активаций».

def codes() -> dict[str, Any]:
    data = _read(_CODES_KEY)
    return data if isinstance(data, dict) else {}


def set_code(code: str, extra: int, hours: int = 24, uses: int = -1) -> None:
    all_codes = codes()
    all_codes[code.strip().upper()] = {"extra": int(extra), "hours": int(hours), "usesLeft": int(uses)}
    _write(_CODES_KEY, all_codes)


def redeem(actor: str, code: str) -> dict[str, Any]:
    """Активирует промокод. Возвращает результат и актуальные лимиты."""
    key = (code or "").strip().upper()
    if not key:
        return {"ok": False, "detail": "Введите промокод", **status(actor)}
    connection = _connect()
    if connection is None:
        return {"ok": False, "detail": "Промокоды временно недоступны", **status(actor)}
    ok, detail = False, "Промокод не найден"
    try:
        connection.execute("BEGIN IMMEDIATE")
        all_codes = _read(_CODES_KEY, connection) or {}
        rule = all_codes.get(key)
        used_key = f"{_BONUS_PREFIX}{actor}:codes"
        used = _read(used_key, connection) or []
        if key in used:
            detail = "Этот промокод у вас уже активирован"
        elif isinstance(rule, dict):
            uses_left = int(rule.get("usesLeft", -1))
            if uses_left == 0:
                detail = "Промокод уже использован"
            else:
                extra = max(0, int(rule.get("extra") or 0))
                hours = max(1, int(rule.get("hours") or 24))
                current = _read(_BONUS_PREFIX + actor, connection) or {}
                now = time.time()
                _write(_BONUS_PREFIX + actor, {
                    "extra": _current_bonus(actor, connection, now) + extra,
                    "until": max(float(current.get("until") or 0), now) + hours * 3600,
                }, connection)
                # Keep all redeemed codes: truncation let an old code be reused.
                _write(used_key, used + [key], connection)
                if uses_left > 0:
                    rule["usesLeft"] = uses_left - 1
                    _write(_CODES_KEY, all_codes, connection)
                ok, detail = True, f"Готово: +{extra} запросов на {hours} ч"
        connection.commit()
    except (sqlite3.Error, ValueError, TypeError):
        detail = "Промокоды временно недоступны"
    finally:
        connection.close()
    return {"ok": ok, "detail": detail, **status(actor)}
