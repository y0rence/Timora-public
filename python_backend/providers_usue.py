"""УрГЭУ: каталог групп и расписание в JSON."""
from __future__ import annotations

import asyncio
import json
import os
import re
from datetime import date, datetime, timedelta
from typing import Any
from urllib.parse import urlencode

import provider_support
from provider_support import CrawlClient, ProviderUnavailable, SnapshotProvider, tolerant
import source_formats

SITE = "https://www.usue.ru"
API = SITE + "/schedule/"
TITLE = "УрГЭУ"
ROOM_TYPES = ("1", "2", "3", "4", "7", "8")   # типы аудиторий на странице: римские, обычные, лаборатории…
ONLINE_TEACHER = "Преподаватель ЭОК"           # так сайт пишет электронные курсы
DAYS_BACK = 7
WEEKS_AHEAD = 7
_HEADERS = {"X-Requested-With": "XMLHttpRequest", "Referer": SITE + "/raspisanie/",
            "Accept": "application/json, text/javascript, */*"}
_TIME_RANGE = re.compile(r"(\d{1,2})[.:](\d{2})\s*[-–]\s*(\d{1,2})[.:](\d{2})")
_MARKERS = re.compile(r"\b(?:INDO|CDE|ИНО|ИДО|УМУ)\b")
_TYPE_AT_END = re.compile(r"^(.*\S)\s*\(([^()]{1,40})\)\s*$")
_SUBGROUP = re.compile(r"^(.*\S)\s*\((\d{1,2})\s*п/гр\.?\)\s*$")
_PERSON = re.compile(r"^[А-ЯЁ][а-яё]+(?:-[А-ЯЁ][а-яё]+)?\s+[А-ЯЁ]\.\s*(?:[А-ЯЁ]\.?)?$")
_PLACEHOLDER = re.compile(r"\s*\(\.{2,}\)")            # «Элективные курсы … (....)» — заглушка вуза


def _hm(hours: str, minutes: str) -> str:
    return f"{int(hours):02d}:{minutes}"


def split_group(label: Any) -> tuple[str, str]:
    """«ЭБ-25-1 (2 п/гр.)» → («ЭБ-25-1», «Подгруппа 2»)."""
    text = source_formats.one_line(str(label or ""))
    match = _SUBGROUP.match(text)
    return (match.group(1), f"Подгруппа {int(match.group(2))}") if match else (text, "")


def split_subject(subject: Any) -> tuple[str, str]:
    """«Финансы (Практика)» → («Финансы», «Практика»); «Курс (....) (Практика)» → («Курс», «Практика»)."""
    text = source_formats.one_line(str(subject or ""))
    match = _TYPE_AT_END.match(text)
    name, kind = (match.group(1), match.group(2)) if match else (text, "")
    return _PLACEHOLDER.sub("", name).strip(), kind


def teacher_of(raw: Any) -> tuple[str, str]:
    """«Соболев  А.Г.» → («Соболев А.Г.», ""); «Преподаватель ЭОК» → ("", «Электронный курс (ЭОК)»)."""
    text = source_formats.one_line(str(raw or ""))
    if "ЭОК" in text:
        return "", "Электронный курс (ЭОК)"
    if _PERSON.match(text):
        return re.sub(r"\.\s+(?=[А-ЯЁ])", ".", text), ""
    return "", text


def parse_show(data: Any, group: str | None = None) -> dict[str, list[dict[str, Any]]]:
    """Ответ action=show → {yyyy-mm-dd: [пары во внутреннем виде]}; group — оставить только эту группу."""
    days: dict[str, list[dict[str, Any]]] = {}
    for day in data if isinstance(data, list) else []:
        if not isinstance(day, dict):
            continue
        try:
            iso = datetime.strptime(str(day.get("date") or ""), "%d.%m.%Y").date().isoformat()
        except ValueError:
            continue
        for slot in day.get("pairs") or []:
            if not isinstance(slot, dict):
                continue
            for item in slot.get("schedulePairs") or []:
                if not isinstance(item, dict):
                    continue
                owner, subgroup = split_group(item.get("group"))
                if group is not None and owner.upper() != group.upper():
                    continue
                comm = source_formats.one_line(str(item.get("comm") or ""))
                timing = _TIME_RANGE.search(comm) or _TIME_RANGE.search(str(slot.get("time") or ""))
                name, kind = split_subject(item.get("subject"))
                if not timing or not name:
                    continue                 # «-» вместо времени: на странице такой строки нет
                note = source_formats.one_line(_MARKERS.sub("", _TIME_RANGE.sub("", comm)))
                teacher, other = teacher_of(item.get("teacher"))
                days.setdefault(iso, []).append({
                    "start": _hm(timing.group(1), timing.group(2)), "end": _hm(timing.group(3), timing.group(4)),
                    "name": name, "type": kind, "teachers": [teacher] if teacher else [],
                    "room": source_formats.one_line(str(item.get("aud") or "")), "subgroup": subgroup,
                    "note": "; ".join(part for part in (other, note) if part), "_group": owner,
                })
    for items in days.values():
        items.sort(key=lambda lesson: (lesson["start"], lesson["name"]))
    return days


def _strip(days: dict[str, list[dict[str, Any]]]) -> dict[str, list[dict[str, Any]]]:
    return {iso: [{k: v for k, v in item.items() if k != "_group"} for item in items] for iso, items in days.items()}


def confirmed_group_days(data: Any, group: str) -> dict[str, list[dict[str, Any]]]:
    days = _strip(parse_show(data, group))
    for day in data if isinstance(data, list) else []:
        if not isinstance(day, dict):
            continue
        slots = day.get("pairs")
        if not isinstance(slots, list) or not all(isinstance(slot, dict) and slot.get("schedulePairs") == []
                                                    for slot in slots):
            continue
        try:
            iso = datetime.strptime(str(day.get("date") or ""), "%d.%m.%Y").date().isoformat()
        except ValueError:
            continue
        days.setdefault(iso, [])
    if not days:
        raise ProviderUnavailable("УрГЭУ не подтвердил расписание этой группы на выбранный период.")
    return days


def _ru(day: date) -> str:
    return day.strftime("%d.%m.%Y")


def _window(today: date | None = None) -> tuple[date, date]:
    monday = source_formats.week_monday(today or date.today())
    return monday - timedelta(days=DAYS_BACK), monday + timedelta(days=7 * WEEKS_AHEAD - 1)


def _url(first: date, last: date, **params) -> str:
    query = [("action", "show"), ("startDate", _ru(first)), ("endDate", _ru(last))]
    for key, value in params.items():
        query.append(("audType[]" if key == "audtype" else key, value))
    return f"{API}?{urlencode(query)}"


def _json(text: str) -> Any:
    try:
        return json.loads(text)
    except ValueError:
        raise ProviderUnavailable("УрГЭУ вернул не расписание (сайт поменял формат?)")


async def _live(group: str):
    first, last = _window()
    data = _json(await _PROVIDER.source.fetch("GET", _url(first, last, group=group.strip()), headers=_HEADERS))
    return confirmed_group_days(data, group.strip())


# Обход раз в двое суток → снимок годен трое суток. Сайт отвечает медленно — запас по времени больше.
async def _live_groups() -> list[str]:
    """Пока снимка нет: список групп всего вуза (один запрос) — поиск работает сразу."""
    async with CrawlClient(concurrency=1, pause=0.3, proxy_key="usue", timeout=90) as client:
        listed = _json(await client.request("GET", f"{API}?action=group-list", headers=_HEADERS))
    names = sorted({source_formats.one_line(str(n)) for n in listed if isinstance(n, str) and n.strip()}) \
        if isinstance(listed, list) else []
    if not names:
        raise ProviderUnavailable("УрГЭУ не вернул список групп. Попробуйте позже.")
    return names


_PROVIDER = SnapshotProvider("usue", TITLE, max_age=3 * 86400, live=_live, live_groups=_live_groups, deadline=45)
SNAPSHOT = True
groups = _PROVIDER.groups
group_details = _PROVIDER.group_details
lessons = _PROVIDER.lessons
range_lessons = _PROVIDER.range_lessons


def _previous_groups() -> set[str]:
    path = os.path.join(provider_support.SNAPSHOT_DIR, "usue_snapshot.json")
    try:
        with open(path, encoding="utf-8") as handle:
            return set((json.load(handle).get("groups") or {}).keys())
    except (OSError, ValueError, AttributeError):
        return set()


async def crawl(log=print, only: list[str] | None = None) -> dict[str, Any]:
    """Полный обход для html_sync.py: кто сейчас учится (по аудиториям) и пары каждой такой группы."""
    async with CrawlClient(concurrency=3, pause=0.3, proxy_key="usue", timeout=90) as client:
        fetch = lambda url: client.request("GET", url, headers=_HEADERS)   # noqa: E731
        listed = _json(await fetch(f"{API}?action=group-list"))
        known = {source_formats.one_line(str(n)): None for n in listed if isinstance(n, str) and n.strip()} \
            if isinstance(listed, list) else {}
        if not known:
            raise ProviderUnavailable("УрГЭУ не вернул список групп")
        by_upper = {name.upper(): name for name in known}
        first, last = _window()
        if only:
            active = {by_upper[n.strip().upper()] for n in only if n.strip().upper() in by_upper}
        else:
            # 1. Кто учится: все пары в аудиториях и электронные курсы за эту и следующую неделю,
            #    плюс группы прошлого снимка.
            monday = source_formats.week_monday(date.today())
            span = (monday, monday + timedelta(days=13))
            active = {name for name in _previous_groups() if name in known}
            scans = [_url(*span, audtype=kind) for kind in ROOM_TYPES] + [_url(*span, teacher=ONLINE_TEACHER)]
            async def scan(url):
                return _json(await fetch(url))

            for _url_, found in await tolerant(scans, scan, what="просмотр аудиторий"):
                for items in parse_show(found).values():
                    active.update(by_upper[i["_group"].upper()] for i in items if i["_group"].upper() in by_upper)
        names = sorted(active)
        log(f"УрГЭУ: групп в списке {len(known)}, с парами сейчас {len(names)}")
        result, failed, done = {}, {}, 0

        async def one(name: str):
            nonlocal done
            try:
                result[name] = confirmed_group_days(_json(await fetch(_url(first, last, group=name))), name)
            except Exception as error:  # noqa: BLE001 — сбой одной группы не роняет обход
                failed[name] = str(getattr(error, "detail", error))[:120]
            done += 1
            if done % 100 == 0 or done == len(names):
                log(f"  {done}/{len(names)} групп, запросов {client.pages}, сбоев {len(failed)}")

        await asyncio.gather(*(one(name) for name in names))
        empty_count = sum(not any(days.values()) for days in result.values())
        return {"groups": result, "failed": failed, "pages": client.pages, "expected": len(names),
                "network": client.stats, "notes": {"groups_without_lessons": empty_count, "groups_listed": len(known)}}
