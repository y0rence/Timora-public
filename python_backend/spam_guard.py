"""
Защита ботов Telegram и ВКонтакте от флуда и спама (21.10.2026).

Каждое сообщение или нажатие кнопки — это запросы к расписанию, базе и API мессенджера. У Telegram общий
предел на бота (около 30 сообщений в секунду): один человек, засыпающий бота сообщениями, замедлил бы ответы
всем. Поэтому считаем сообщения каждого человека и каждого группового чата:

* человек — не больше USER_MINUTE за минуту и USER_HOUR за час;
* групповой чат (беседа) — не больше CHAT_MINUTE за минуту: в общем чате пишут многие, но бот отвечает
  только на команды;
* превысил — бот молчит MUTE секунд и один раз предупреждает (не чаще WARN_EVERY), чтобы не тратить
  сообщения на самого флудера.

Администраторы (ADMIN_TELEGRAM_IDS) не ограничиваются. Состояние — в памяти процесса: после рестарта
счётчики обнуляются, это нормально. Память ограничена MAX_KEYS (старые ключи вытесняются).
"""

from __future__ import annotations

import os
import threading
import time
from collections import OrderedDict, deque
from typing import Optional


def _limit(name: str, default: int) -> int:
    try:
        return max(1, int(os.environ.get(name, default)))
    except ValueError:
        return default


USER_MINUTE = _limit("SPAM_USER_MINUTE", 20)
USER_HOUR = _limit("SPAM_USER_HOUR", 200)
CHAT_MINUTE = _limit("SPAM_CHAT_MINUTE", 30)
MUTE = 10 * 60
WARN_EVERY = 10 * 60
MAX_KEYS = 20_000
WARNING = "Слишком много сообщений подряд. Я сделаю паузу на несколько минут — потом всё снова заработает."

_LOCK = threading.Lock()
_HITS: "OrderedDict[str, deque[float]]" = OrderedDict()
_MUTED: dict[str, float] = {}
_WARNED: dict[str, float] = {}


def _key(platform: str, kind: str, ident: int | str) -> str:
    return f"{platform}:{kind}:{ident}"


def check(platform: str, ident: int | str, *, chat: bool = False, now: Optional[float] = None) -> tuple[bool, bool]:
    """(можно обработать, нужно предупредить). Учитывает сообщение, если его можно обработать."""
    now = time.time() if now is None else now
    key = _key(platform, "chat" if chat else "user", ident)
    rules = ((60, CHAT_MINUTE),) if chat else ((60, USER_MINUTE), (3600, USER_HOUR))
    with _LOCK:
        until = _MUTED.get(key, 0)
        if until > now:
            return False, False
        hits = _HITS.pop(key, None) or deque()
        longest = max(window for window, _ in rules)
        while hits and hits[0] <= now - longest:
            hits.popleft()
        over = any(sum(1 for moment in hits if moment > now - window) >= limit for window, limit in rules)
        if over:
            _HITS[key] = hits
            _MUTED[key] = now + MUTE
            warn = now - _WARNED.get(key, 0) >= WARN_EVERY
            if warn:
                _WARNED[key] = now
            return False, warn
        hits.append(now)
        _HITS[key] = hits
        while len(_HITS) > MAX_KEYS:
            _HITS.popitem(last=False)
        if len(_MUTED) > MAX_KEYS:
            for stale in [k for k, t in _MUTED.items() if t <= now]:
                _MUTED.pop(stale, None)
        if len(_WARNED) > MAX_KEYS:
            _WARNED.clear()
        return True, False


def reset() -> None:
    """Для тестов."""
    with _LOCK:
        _HITS.clear()
        _MUTED.clear()
        _WARNED.clear()
