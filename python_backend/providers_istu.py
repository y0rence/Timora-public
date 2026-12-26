"""ИРНИТУ: HTML-каталог групп и расписание на текущую неделю."""
from __future__ import annotations

import asyncio
import html as H
import re
from datetime import date, datetime, timedelta
from typing import Any
from zoneinfo import ZoneInfo

from provider_support import CrawlClient, ProviderUnavailable, SnapshotProvider, tolerant
import source_formats

BASE = "https://www.istu.edu"
TITLE = "ИРНИТУ"
_DIVISION = re.compile(r'href=["\'](/raspisanie/podrazdelenie/\d+)["\']')
_GROUP = re.compile(r'href=["\']/raspisanie/grup/(\d+)/?["\'][^>]*>(.*?)</a>', re.S)
_DAY_SPLIT = re.compile(r'<div class="sch-list-day"')
_DATE = re.compile(r"data-params=\"\{'date':'(\d{2})\.(\d{2})\.(\d{4})'\}\"")
_ITEM_SPLIT = re.compile(r'<div class="sch-list-item"')
_TIME = re.compile(r'sch-list-item-time-inner">\s*(\d{1,2}):(\d{2})')
_CARD_SPLIT = re.compile(r'schcls-card')
_NAME = re.compile(r'schcls-item-name">(.*?)</div>', re.S)
_KIND = re.compile(r'schcls-item-distype[^"]*">(.*?)</div>', re.S)
_TEACHER = re.compile(r'schcls-item-prepod">(.*?)</div>', re.S)
_ROOM = re.compile(r'schcls-item-aud[^"]*">(.*?)</div>', re.S)


_GROUP_HEADER = re.compile(r'<div class="info-block-header">\s*Группа\s+(.*?)</div>', re.S)
_EMPTY_SCHEDULE = re.compile(r'<p>\s*Не обнаружено занятий с заданными характеристиками\s*</p>', re.I)


def _clean(fragment: str) -> str:
    return re.sub(r"\s+", " ", H.unescape(re.sub(r"<[^>]+>", " ", fragment))).replace("\xa0", " ").strip()


def _capital(text: str) -> str:
    return text[:1].upper() + text[1:] if text else ""


def divisions(html: str) -> list[str]:
    return list(dict.fromkeys(_DIVISION.findall(html)))


def groups_of_division(html: str) -> dict[str, str]:
    """Страница подразделения → {название группы: id}."""
    result: dict[str, str] = {}
    for gid, text in _GROUP.findall(html):
        name = _clean(text)
        if name:
            result.setdefault(name, gid)
    return result


def parse_group_page(html: str) -> dict[str, list[dict[str, Any]]]:
    """Страница группы → {yyyy-mm-dd: [пары]} за неделю, которую показывает сайт."""
    days: dict[str, list[dict[str, Any]]] = {}
    for block in _DAY_SPLIT.split(html)[1:]:
        date_match = _DATE.search(block)
        if not date_match:
            continue
        iso = f"{date_match.group(3)}-{date_match.group(2)}-{date_match.group(1)}"
        for item in _ITEM_SPLIT.split(block)[1:]:
            time = _TIME.search(item)
            if not time:
                continue
            start = f"{int(time.group(1)):02d}:{time.group(2)}"
            for card in _CARD_SPLIT.split(item)[1:]:
                name = _NAME.search(card)
                if not name or not _clean(name.group(1)):
                    continue
                kind = _KIND.search(card)
                teacher = _TEACHER.search(card)
                room = _ROOM.search(card)
                entry: dict[str, Any] = {
                    "start": start, "end": "", "name": _clean(name.group(1)),
                    "type": _capital(_clean(kind.group(1))) if kind else "",
                    "teachers": [_clean(teacher.group(1))] if teacher and _clean(teacher.group(1)) else [],
                    "room": _clean(room.group(1)) if room else "",
                }
                days.setdefault(iso, []).append(entry)
    for items in days.values():
        items.sort(key=lambda item: (item["start"], item["name"]))
    return days


def confirmed_group_days(html: str, group: str, today: date) -> dict[str, list[dict[str, Any]]]:
    days = parse_group_page(html)
    if days:
        return days
    header = _GROUP_HEADER.search(html)
    if not header or _clean(header.group(1)).casefold() != group.casefold() or not _EMPTY_SCHEDULE.search(html):
        raise ProviderUnavailable("ИРНИТУ не вернул расписание группы в ожидаемом формате.")
    monday = source_formats.week_monday(today)
    return {(monday + timedelta(days=offset)).isoformat(): [] for offset in range(7)}


async def _index(client: CrawlClient) -> dict[str, dict[str, Any]]:
    """{название группы: {id, institute}} по всем подразделениям."""
    root = await client.request("GET", f"{BASE}/raspisanie/", binary=False)
    found: dict[str, dict[str, Any]] = {}
    for path, page in await tolerant(divisions(root), lambda p: client.request("GET", BASE + p), what="подразделение"):
        for name, gid in groups_of_division(page).items():
            found.setdefault(name, {"id": gid, "institute": path.rsplit("/", 1)[-1]})
    if not found:
        raise ProviderUnavailable("ИРНИТУ не вернул список групп (сайт поменял вёрстку?)")
    return found


# Обход раз в сутки → снимок годен двое суток. Живого запроса нет: группы без снимка не показываются.
_PROVIDER = SnapshotProvider("istu", TITLE, max_age=2 * 86400, live=None)
SNAPSHOT = True
groups = _PROVIDER.groups
group_details = _PROVIDER.group_details
lessons = _PROVIDER.lessons
range_lessons = _PROVIDER.range_lessons


async def crawl(log=print, only: list[str] | None = None) -> dict[str, Any]:
    """Полный обход для html_sync.py: подразделения → группы → страница каждой группы (неделя сайта)."""
    async with CrawlClient(concurrency=2, pause=0.3, proxy_key="istu", timeout=40) as client:
        index = await _index(client)
        names = sorted(index) if not only else [n for n in sorted(index) if n in set(only)]
        log(f"ИРНИТУ: групп на сайте {len(index)}, к обходу {len(names)}")
        result: dict[str, dict[str, list[dict[str, Any]]]] = {}
        ranges: dict[str, list[str]] = {}
        failed: dict[str, str] = {}
        today = datetime.now(ZoneInfo("Asia/Irkutsk")).date()
        for start in range(0, len(names), 40):
            batch = names[start:start + 40]

            async def one(name: str):
                try:
                    page = await client.request("GET", f"{BASE}/raspisanie/grup/{index[name]['id']}")
                    days = confirmed_group_days(page, name, today)
                    result[name] = days
                    span = source_formats.published_span(days) if days else None
                    if span:
                        ranges[name] = span
                except Exception as error:  # noqa: BLE001 — сбой одной группы не роняет обход
                    failed[name] = str(getattr(error, "detail", error))[:120]

            await asyncio.gather(*(one(name) for name in batch))
            log(f"  {min(start + 40, len(names))}/{len(names)} групп, запросов {client.pages}, сбоев {len(failed)}")
        details = [{"id": name, "name": name, "institute": index[name]["institute"], "course": None}
                   for name in sorted(index) if result.get(name)]
        empty_count = sum(not any(days.values()) for days in result.values())
        return {"groups": result, "failed": failed, "pages": client.pages,
                "expected": len(names), "ranges": ranges, "details": details,
                "network": client.stats, "notes": {"groups_without_lessons": empty_count}}
