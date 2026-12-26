"""НКТТ — Новосибирский колледж транспортных технологий им. Н.А. Лунина.
Расписание: https://nktt.ru/page/raspisanie-zanyatiy — статичный HTML (Google Sheets export,
table.waffle): недельная сетка по группам (строки = № пары, колонки = дни недели с датами,
ячейка = «Предмет каб.NNN»). Без API/ключа/прокси (сервер в РФ достучится напрямую).
Публикуется ТЕКУЩАЯ неделя; преподаватель в источнике не указан. Кэш на TTL.
"""
import logging
import re
import time
from datetime import datetime

import httpx

from provider_support import ProviderUnavailable

try:
    from bs4 import BeautifulSoup
    _HAVE_BS4 = True
except Exception:
    _HAVE_BS4 = False

log = logging.getLogger("native-api.nktt")

URL = "https://nktt.ru/page/raspisanie-zanyatiy"
GROUP_RE = re.compile(r"^[А-ЯЁ]{1,4}-\d{1,3}[А-Яа-я]?$")
DAY_RE = re.compile(r"(Понедельник|Вторник|Среда|Четверг|Пятница|Суббота)\s+(\d{2}\.\d{2}\.\d{4})")
DAY_START_RE = re.compile(r"^Вр\s*:\s*([01]?\d|2[0-3])[.:]([0-5]\d)$", re.I)
PAIR_START = {1: "09:00", 2: "10:40", 3: "12:40", 4: "14:20", 5: "16:00", 6: "17:40", 7: "19:10"}
PAIR_END = {1: "10:30", 2: "12:10", 3: "14:10", 4: "15:50", 5: "17:30", 6: "19:10", 7: "20:40"}

_CACHE = {"data": None, "expires": 0.0}
_TTL = 1800.0


def _room_and_name(cell: str):
    m = re.search(r"(каб\.?|ауд\.?)\s*([0-9A-Za-zА-Яа-я/.\-]+)", cell, re.I)
    if m:
        return cell[: m.start()].strip(" ,.-"), m.group(2).strip()
    return cell.strip(), ""


def parse(html: str) -> dict:
    """{group -> {date_iso -> [ {pair, name, room} ]}}"""
    if not _HAVE_BS4:
        return {}
    soup = BeautifulSoup(html, "html.parser")
    table = soup.find("table", class_="waffle") or soup.find("table")
    if not table:
        return {}
    result: dict = {}
    group = None
    day_dates: list[str] = []
    day_starts: list[str] = []
    for tr in table.find_all("tr"):
        texts = [c.get_text(" ", strip=True) for c in tr.find_all(["td", "th"])]
        if not texts:
            continue
        first = texts[0].strip()
        if GROUP_RE.match(first.replace(" ", "")):
            group = first
            day_dates = []
            day_starts = []
            for t in texts:
                m = DAY_RE.search(t)
                if m:
                    try:
                        day_dates.append(datetime.strptime(m.group(2), "%d.%m.%Y").date().isoformat())
                    except ValueError:
                        pass
            dates = result.setdefault(group, {})
            for day in day_dates:
                dates.setdefault(day, [])
            continue
        if group and any(DAY_START_RE.fullmatch(cell) for cell in texts):
            day_starts = [
                f"{int(time.group(1)):02d}:{time.group(2)}" if (time := DAY_START_RE.fullmatch(cell)) else ""
                for cell in texts[-len(day_dates):] if day_dates
            ]
            continue
        if group and re.match(r"^\d{1,2}$", first) and len(texts) >= 2:
            pair = int(first)
            for idx, cell in enumerate(texts[1:]):
                if idx >= len(day_dates):
                    break
                cell = (cell or "").strip()
                if not cell:
                    continue
                name, room = _room_and_name(cell)
                if not name:
                    continue
                result[group].setdefault(day_dates[idx], []).append(
                    {"pair": pair, "name": name, "room": room,
                     "day_start": day_starts[idx] if idx < len(day_starts) else ""}
                )
    return result


async def _load() -> dict:
    now = time.time()
    if _CACHE["data"] is not None and _CACHE["expires"] > now:
        return _CACHE["data"]
    try:
        async with httpx.AsyncClient(timeout=20, follow_redirects=True,
                                     headers={"User-Agent": "Mozilla/5.0"}) as client:
            resp = await client.get(URL)
            resp.raise_for_status()
            data = parse(resp.text)
    except Exception as error:
        log.warning("НКТТ: не удалось загрузить расписание: %s", error)
        return _CACHE["data"] or {}
    if data:
        _CACHE["data"] = data
        _CACHE["expires"] = now + _TTL
    return data


async def groups() -> list:
    data = await _load()
    return sorted(data.keys())


def _lessons(items: list[dict]) -> list[dict]:
    day_start = items[0].get("day_start") if items else ""
    if day_start and day_start != PAIR_START[1]:
        # При особом начале источник даёт одно время на весь день, без времени отдельных пар.
        return [{
            "start": day_start,
            "end": "",
            "name": " · ".join(dict.fromkeys(item["name"] for item in items)),
            "type": "Блок занятий",
            "teachers": [],
            "room": " / ".join(dict.fromkeys(item["room"] for item in items if item["room"])),
            "note": "Колледж указал время начала блока занятий.",
        }]
    out = []
    for item in items:
        pair = item["pair"]
        out.append({
            "start": PAIR_START.get(pair, "09:00"),
            "end": PAIR_END.get(pair, ""),
            "name": item["name"],
            "type": "Занятие",
            "teachers": [],
            "room": item["room"],
        })
    return out


async def lessons(group: str, date_iso: str) -> list[dict]:
    dates = (await _load()).get(group.strip(), {})
    if date_iso not in dates:
        raise ProviderUnavailable("На сайте НКТТ нет расписания на выбранный день.")
    return _lessons(dates[date_iso])


async def range_lessons(group: str, start_iso: str, end_iso: str) -> dict[str, list[dict]]:
    dates = (await _load()).get(group.strip(), {})
    start, end = sorted((start_iso, end_iso))
    return {day: _lessons(items) for day, items in sorted(dates.items()) if start <= day <= end}
