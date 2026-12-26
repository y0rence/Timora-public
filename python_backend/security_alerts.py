"""
Тревоги администратору о всплесках: ошибки сервера, отказы авторизации, упоры в лимиты.

Middleware отмечает статус каждого ответа API (`note`), раз в минуту `check` смотрит последние 10 минут и, если
порог превышен, шлёт сообщение в чат статистики (STATS_TELEGRAM_CHAT_IDS). Одна и та же тревога — не чаще раза в
час, чтобы ночью не будить десятком одинаковых сообщений.

Пороги:
  • 500 и выше (5xx) — от 5 за 10 минут, в разбивке путь и код. 13.10 мини-апп Telegram три часа отвечал 500
    на открытии, а узнали об этом только из журнала: такая тревога пришла бы через минуту после первых сбоев;
  • 401 и 403 — от 300 за 10 минут: подбор токенов или поддельные подписи мессенджеров;
  • 429 — от 500 за 10 минут: кто-то упирается в лимиты (выкачивание расписаний, перебор).
В сообщении — только числа и пути, без адресов и пользователей.
"""

from __future__ import annotations

import asyncio
import logging
import os
import time
from collections import Counter, deque
from typing import Any, Awaitable, Callable, Optional

log = logging.getLogger("native-api.alerts")

WINDOW = 600
COOLDOWN = 3600
RULES = (
    # (вид, проверка статуса, порог, текст)
    ("server", lambda status: status >= 500, 5, "⚠️ Ошибки сервера (5xx): {count} за 10 минут"),
    ("auth", lambda status: status in (401, 403), 300, "🔐 Всплеск отказов авторизации (401/403): {count} за 10 минут"),
    ("limits", lambda status: status == 429, 500, "🚧 Много запросов упирается в лимиты (429): {count} за 10 минут"),
)
MAX_EVENTS = 50_000

_EVENTS: deque = deque(maxlen=MAX_EVENTS)          # (время, статус, путь)
_SENT: dict[str, float] = {}
_STATE: dict[str, Any] = {"task": None}


def note(status: int, path: str, now: Optional[float] = None) -> None:
    """Вызывается middleware на каждый ответ API. Запоминаются только интересные статусы."""
    if status >= 500 or status in (401, 403, 429):
        _EVENTS.append((now if now is not None else time.time(), status, path))


def pending(now: Optional[float] = None) -> list[str]:
    """Тексты тревог, которые пора отправить (и отметка, что они отправлены)."""
    now = now if now is not None else time.time()
    while _EVENTS and _EVENTS[0][0] < now - WINDOW:
        _EVENTS.popleft()
    messages = []
    for kind, matches, threshold, template in RULES:
        # У ошибок сервера в разбивке и код: 500 — сбой в коде, 502/503 — не ответил ЭИОС или сайт вуза.
        paths = Counter(f"{path} ({status})" if kind == "server" else path
                        for _, status, path in _EVENTS if matches(status))
        count = sum(paths.values())
        if count < threshold or (kind in _SENT and now - _SENT[kind] < COOLDOWN):
            continue
        _SENT[kind] = now
        top = ", ".join(f"{path} — {number}" for path, number in paths.most_common(3))
        messages.append(template.format(count=count) + (f"\nЧаще всего: {top}" if top else ""))
    return messages


async def check(send: Callable[[str], Awaitable[Any]], now: Optional[float] = None) -> int:
    sent = 0
    for text in pending(now):
        try:
            await send(text)
            sent += 1
        except Exception as error:
            log.warning("alerts: не отправлено: %r", error)
    return sent


async def _send_to_admins(text: str) -> None:
    import telegram_link
    import usage_stats

    for chat_id in usage_stats.chat_ids():
        await telegram_link._call_raw("sendMessage", {"chat_id": chat_id, "text": text,
                                                      "disable_web_page_preview": True})


async def _loop() -> None:
    while True:
        await asyncio.sleep(60)
        try:
            await check(_send_to_admins)
        except asyncio.CancelledError:
            raise
        except Exception as error:
            log.warning("alerts: loop error: %r", error)


def start() -> None:
    if os.environ.get("SECURITY_ALERTS", "1") == "0":
        return
    if _STATE.get("task") is None:
        _STATE["task"] = asyncio.create_task(_loop())


def reset() -> None:
    _EVENTS.clear()
    _SENT.clear()
