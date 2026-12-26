"""Выбор адреса мини-аппа по стране посетителя (03.11.2026).

Мини-апп открывается на двух доменах одного сервера: российском (`mytimora.ru`) и зарубежном
(`timora.pryvexacloud.online`). При открытии точки входа `/app/` сервер смотрит на IP-адрес:
российский адрес остаётся на российском домене, зарубежный переходит на зарубежный, и наоборот.
Данные от Telegram (initData) лежат в части адреса после «#», а браузер при переходе её сохраняет,
поэтому вход не теряется.

Откуда знаем, что адрес российский: открытые данные RIPE NCC о выданных адресах (страна RU) — файл
`data/ru_ranges.txt`, его обновляет `tools/update_ru_ranges.py`. Нет файла или адрес служебный —
ответа нет (None) и переходов нет: лучше оставить человека там, куда он пришёл.

Включается переменной GEO_REDIRECT=1. Адреса доменов: MINIAPP_HOST_RU, MINIAPP_HOST_WORLD.
"""

from __future__ import annotations

import bisect
import ipaddress
import os
import time
from pathlib import Path
from urllib.parse import parse_qs

RANGES_FILE = Path(os.environ.get("GEO_RU_FILE") or Path(__file__).resolve().parent / "data" / "ru_ranges.txt")
RELOAD_SECONDS = 300                  # файл перечитывается не чаще, но подхватывается без перезапуска
ENTRY_PATHS = ("/app", "/app/", "/app/index.html")
MARK = "geo"                          # параметр «уже переходили»: второй переход невозможен, цикла не будет

_state: dict = {"mtime": None, "checked": 0.0, "v4": ([], []), "v6": ([], [])}


def enabled() -> bool:
    return os.environ.get("GEO_REDIRECT", "0").strip().lower() in ("1", "true", "yes", "on")


def host_ru() -> str:
    return os.environ.get("MINIAPP_HOST_RU", "mytimora.ru").strip().lower()


def host_world() -> str:
    return os.environ.get("MINIAPP_HOST_WORLD", "timora.pryvexacloud.online").strip().lower()


def _parse(text: str) -> tuple[tuple[list[int], list[int]], tuple[list[int], list[int]]]:
    """Строки «начало-конец» (IPv4) и «сеть/длина» (IPv6) → отсортированные списки начал и концов."""
    v4: list[tuple[int, int]] = []
    v6: list[tuple[int, int]] = []
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        try:
            if "-" in line:
                first, last = line.split("-", 1)
                v4.append((int(ipaddress.IPv4Address(first)), int(ipaddress.IPv4Address(last))))
            elif ":" in line:
                net = ipaddress.IPv6Network(line, strict=False)
                v6.append((int(net.network_address), int(net.broadcast_address)))
            else:
                net = ipaddress.IPv4Network(line, strict=False)
                v4.append((int(net.network_address), int(net.broadcast_address)))
        except ValueError:
            continue                  # битая строка не должна ломать остальные

    def pack(items: list[tuple[int, int]]) -> tuple[list[int], list[int]]:
        items.sort()
        merged: list[list[int]] = []
        for start, end in items:
            if merged and start <= merged[-1][1] + 1:
                merged[-1][1] = max(merged[-1][1], end)
            else:
                merged.append([start, end])
        return [m[0] for m in merged], [m[1] for m in merged]

    return pack(v4), pack(v6)


def _ranges():
    now = time.monotonic()
    if now - _state["checked"] < RELOAD_SECONDS and _state["mtime"] is not None:
        return _state["v4"], _state["v6"]
    _state["checked"] = now
    try:
        mtime = RANGES_FILE.stat().st_mtime
    except OSError:
        _state.update(mtime=None, v4=([], []), v6=([], []))
        return _state["v4"], _state["v6"]
    if mtime != _state["mtime"]:
        try:
            v4, v6 = _parse(RANGES_FILE.read_text(encoding="utf-8"))
        except OSError:
            return _state["v4"], _state["v6"]
        _state.update(mtime=mtime, v4=v4, v6=v6)
    return _state["v4"], _state["v6"]


def reset() -> None:
    """Для тестов: забыть загруженные диапазоны."""
    _state.update(mtime=None, checked=0.0, v4=([], []), v6=([], []))


def is_russian(ip: str) -> bool | None:
    """True — адрес из российских диапазонов, False — из остальных, None — определить нельзя."""
    try:
        addr = ipaddress.ip_address((ip or "").strip())
    except ValueError:
        return None
    if isinstance(addr, ipaddress.IPv6Address) and addr.ipv4_mapped:
        addr = addr.ipv4_mapped
    if not addr.is_global:
        return None                   # локальные, служебные и «серые» адреса страны не имеют
    v4, v6 = _ranges()
    starts, ends = v4 if addr.version == 4 else v6
    if not starts:
        return None                   # данных нет — не гадаем
    value = int(addr)
    index = bisect.bisect_right(starts, value) - 1
    return index >= 0 and value <= ends[index]


def redirect_url(host: str, path: str, query: str, ip: str) -> str | None:
    """Куда перенаправить вход в мини-апп, или None — оставить как есть."""
    if not enabled() or path not in ENTRY_PATHS:
        return None
    name = (host or "").split(":", 1)[0].strip().lower()
    ru, world = host_ru(), host_world()
    if name not in (ru, world) or ru == world:
        return None
    if MARK in parse_qs(query or ""):
        return None                   # уже переходили — не гоняем туда-сюда
    russian = is_russian(ip)
    if russian is None:
        return None
    if name == ru and not russian:
        target = world
    elif name == world and russian:
        target = ru
    else:
        return None
    return f"https://{target}{path}?{(query + '&') if query else ''}{MARK}=1"
