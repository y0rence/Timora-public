"""ШАБЛОН провайдера расписания. Скопируйте в providers_<id>.py и заполните parse().

Провайдер обязан отдавать ровно две функции — их вызывает native_api:
    async def groups() -> list[str]
    async def lessons(group: str, date_iso: str) -> list[dict]

Формат одной пары (все поля строковые, кроме teachers):
    {"start": "08:30", "end": "10:00", "name": "Математика",
     "type": "Лекция", "teachers": ["Иванов И. И."], "room": "301"}

Заполнять нужно ТОЛЬКО _fetch() и parse(). Кэш, прокси и формат ответа уже готовы.
"""
from __future__ import annotations

import logging
import os
import re
import time
from typing import Any
from urllib.parse import quote

import httpx

try:
    from bs4 import BeautifulSoup
    _HAVE_BS4 = True
except Exception:  # pragma: no cover
    _HAVE_BS4 = False

log = logging.getLogger("native-api.template")

URL = "https://example.ru/schedule"      # ← адрес страницы расписания
_TTL = 1800.0                            # как долго держим расписание в кэше, секунд
_GROUPS_TTL = 86400.0                    # список групп меняется раз в семестр
_CACHE: dict[str, dict[str, Any]] = {}
_GROUPS_CACHE: dict[str, Any] = {"data": [], "expires": 0.0}


def _proxies() -> list:
    """Российские прокси из окружения. Сайты вузов часто закрыты для зарубежных IP,
    поэтому ходим так же, как остальные провайдеры Timora."""
    out = []
    for sfx in ("", "_2", "_3"):
        host = os.environ.get(f"PROXY_HOST{sfx}", "").strip()
        port = os.environ.get(f"PROXY_PORT{sfx}", "").strip()
        if not host or not port:
            continue
        user = os.environ.get(f"PROXY_USER{sfx}", "").strip()
        pwd = os.environ.get(f"PROXY_PASS{sfx}", "").strip()
        auth = f"{quote(user, safe='')}:{quote(pwd, safe='')}@" if user and pwd else ""
        out.append(f"http://{auth}{host}:{port}")
    return out or [None]


def _clean(text: str) -> str:
    return re.sub(r"\s+", " ", (text or "")).replace("\xa0", " ").strip()


async def _fetch(url: str, data: dict[str, str] | None = None) -> str:
    """GET или POST через прокси; первый успешный ответ и возвращаем."""
    for proxy in _proxies():
        try:
            async with httpx.AsyncClient(timeout=30, proxy=proxy, follow_redirects=True) as client:
                response = await client.post(url, data=data) if data else await client.get(url)
            if response.status_code == 200 and response.text:
                return response.text
        except Exception as error:
            log.warning("провайдер: запрос через прокси не удался: %r", error)
    return ""


# ─────────────────────────────────────────────────────────────────────────────
# ЕДИНСТВЕННОЕ, ЧТО НУЖНО НАПИСАТЬ САМОМУ
# ─────────────────────────────────────────────────────────────────────────────

def parse(html: str) -> dict[str, list[dict[str, str]]]:
    """HTML страницы → {"2026-09-09": [пара, пара], ...}.

    Совет: сначала посмотрите реальную разметку (сохраните страницу и распечатайте
    нужный узел через .prettify()) — почти всегда даты, время и предмет лежат в
    отдельных ячейках, и разбирать склеенный текст не нужно.
    """
    result: dict[str, list[dict[str, str]]] = {}
    if not _HAVE_BS4:
        return result
    soup = BeautifulSoup(html, "html.parser")   # noqa: F841 — использовать в разборе
    return result


# ─────────────────────────────────────────────────────────────────────────────
# Дальше менять обычно не нужно
# ─────────────────────────────────────────────────────────────────────────────

async def _load(group: str) -> dict[str, list[dict[str, str]]]:
    now = time.time()
    cached = _CACHE.get(group)
    if cached and cached["expires"] > now:
        return cached["data"]
    html = await _fetch(f"{URL}?group={quote(group)}")
    if not html:
        return cached["data"] if cached else {}
    data = parse(html)
    _CACHE[group] = {"data": data, "expires": now + _TTL}
    return data


async def lessons(group: str, date_iso: str) -> list[dict[str, Any]]:
    data = await _load(group)
    return [
        {
            "start": item.get("start", ""),
            "end": item.get("end", ""),
            "name": item.get("name", ""),
            "type": item.get("type", ""),
            "teachers": [t.strip() for t in item.get("teacher", "").split(",") if t.strip()],
            "room": item.get("room", ""),
        }
        for item in data.get(date_iso, [])
    ]


async def groups() -> list[str]:
    now = time.time()
    if _GROUPS_CACHE["data"] and _GROUPS_CACHE["expires"] > now:
        return _GROUPS_CACHE["data"]
    html = await _fetch(URL)
    if not html or not _HAVE_BS4:
        return _GROUPS_CACHE["data"]
    soup = BeautifulSoup(html, "html.parser")
    names = sorted({
        _clean(option.get("value") or option.get_text())
        for option in soup.find_all("option")
        if _clean(option.get("value") or "")
    })
    if names:
        _GROUPS_CACHE.update({"data": names, "expires": now + _GROUPS_TTL})
    return _GROUPS_CACHE["data"]
