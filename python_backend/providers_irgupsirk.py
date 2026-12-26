"""ИрГУПС (Иркутск, основной): расписание с https://rasp.irgups.ru/ — открыто без входа.

Порядок запросов (форма с токеном _csrf и cookie; новый сервер отдаёт UTF-8):
    GET  /eis/rasp/                              токен _csrf и список факультетов (select name="fid")
    POST /eis/rasp/index.php?t=…  action=student, type=fac, fid=N, ajax=1
                                                 фрагмент со списком групп; у каждой группы pid в onclick
    GET  /eis/rasp/index.php?action=student&pid=N&t=…
                                                 расписание группы на 14 дней (две недели), по секциям дат:
                                                 название, аудитория, время, «(вид занятия)», группа с подгруппой
                                                 («…-1», «…-2»), преподаватель.
Сайт отдаёт только две недели, поэтому снимок — это окно сайта, а не весь семестр.
"""
from __future__ import annotations

import asyncio
import html as H
import re
from typing import Any
from urllib.parse import urlencode

from provider_support import CrawlClient, ProviderUnavailable, SnapshotProvider, tolerant

ROOT = "https://rasp.irgups.ru/index.php"
PAGE = "https://rasp.irgups.ru/"
TITLE = "ИрГУПС"
_SECTION = re.compile(r'<section id="scrollspy\d+">(.*?)</section>', re.S)
_DATE = re.compile(r'fs-6">(\d{2})\.(\d{2})\.(\d{4})<')
_CARD_SPLIT = re.compile(r'<div class="form-control shadow my-1')
_NAME = re.compile(r'<div class="text-wrap"[^>]*>(.*?)</div>', re.S)
_ROOM = re.compile(r'<div class="text-dark py-1"[^>]*>(.*?)</div>', re.S)
_TIME = re.compile(r'<div class="fs-6 fw-bolder">\s*(\d{1,2}):(\d{2})\s*-\s*(\d{1,2}):(\d{2})\s*</div>')
_KIND = re.compile(r"<i>\((.*?)\)</i>", re.S)
_GROUP_LINK = re.compile(r'class="r_grp"[^>]*>(.*?)</a>', re.S)
_TEACHER = re.compile(r'class="r_prep"[^>]*>(.*?)</a>', re.S)
_TOKEN = re.compile(r'name="_csrf"[^>]*value="([^"]+)"|value="([^"]+)"[^>]*name="_csrf"')
_FACULTY = re.compile(r'<option[^>]*value="(\d+)"[^>]*>(.*?)</option>', re.S)
_GROUP_ITEM = re.compile(r"action=student&pid=(\d+)&t=\d+['\"][^>]*>(.*?)</button>", re.S)
_GROUP_NAME = re.compile(r'fs-5 fw-bolder[^"]*">(.*?)</div>', re.S)


def _clean(fragment: str) -> str:
    return re.sub(r"\s+", " ", H.unescape(re.sub(r"<[^>]+>", " ", fragment))).replace("\xa0", " ").strip()


def _text(data: bytes) -> str:
    try:
        return data.decode("utf-8-sig")
    except UnicodeDecodeError:
        return data.decode("cp1251", errors="replace")


def parse_faculties(page: str) -> dict[str, str]:
    """Главная страница → {fid: название факультета} из выпадающего списка fid."""
    block = re.search(r'<select[^>]*name="fid"[^>]*>(.*?)</select>', page, re.S)
    result: dict[str, str] = {}
    for value, label in _FACULTY.findall(block.group(1) if block else ""):
        name = _clean(label)
        if value and name:
            result[value] = name
    return result


def parse_token(page: str) -> str:
    match = _TOKEN.search(page)
    if not match:
        raise ProviderUnavailable("ИрГУПС не отдал токен формы (сайт поменял вёрстку?)")
    return H.unescape(match.group(1) or match.group(2))


def parse_groups_fragment(fragment: str) -> dict[str, str]:
    """Фрагмент списка групп факультета → {название группы: pid}."""
    groups: dict[str, str] = {}
    for pid, body in _GROUP_ITEM.findall(fragment):
        match = _GROUP_NAME.search(body)
        name = _clean(match.group(1)) if match else ""
        if name:
            groups.setdefault(name, pid)
    return groups


def _subgroup(base: str, label: str) -> str:
    """«СОД.1-22-1(И,О)-2» при базе «СОД.1-22-1(И,О)» → «Подгруппа 2»; иначе пусто."""
    if label.startswith(base):
        tail = re.fullmatch(r"-(\d+)", label[len(base):])
        if tail:
            return f"Подгруппа {tail.group(1)}"
    return ""


def parse_group_page(page: str, base: str) -> dict[str, list[dict[str, Any]]]:
    """Страница группы → {yyyy-mm-dd: [пары]}."""
    days: dict[str, list[dict[str, Any]]] = {}
    for section in _SECTION.findall(page):
        date_match = _DATE.search(section)
        if not date_match:
            continue
        iso = f"{date_match.group(3)}-{date_match.group(2)}-{date_match.group(1)}"
        for card in _CARD_SPLIT.split(section)[1:]:
            name = _NAME.search(card)
            time = _TIME.search(card)
            if not name or not time:
                continue
            kind = _KIND.search(card)
            room = _ROOM.search(card)
            teacher = _TEACHER.search(card)
            group = _GROUP_LINK.search(card)
            label = _clean(group.group(1)) if group else ""
            item: dict[str, Any] = {
                "start": f"{int(time.group(1)):02d}:{time.group(2)}",
                "end": f"{int(time.group(3)):02d}:{time.group(4)}",
                "name": _clean(name.group(1)),
                "type": _clean(kind.group(1)) if kind else "",
                "teachers": [_clean(teacher.group(1))] if teacher else [],
                "room": _clean(room.group(1)) if room else "",
            }
            subgroup = _subgroup(base, label)
            if subgroup:
                item["subgroup"] = subgroup
            days.setdefault(iso, []).append(item)
    for items in days.values():
        items.sort(key=lambda item: (item["start"], item["name"]))
    return days


async def _index(client: CrawlClient) -> tuple[dict[str, dict[str, Any]], dict[str, str]]:
    """{название группы: {pid, institute}} по всем факультетам."""
    page = _text(await client.request("GET", PAGE, binary=True))
    faculties = parse_faculties(page)
    token = parse_token(page)
    found: dict[str, dict[str, Any]] = {}
    async def faculty_page(fid):
        data = {"_csrf": token, "action": "student", "type": "fac", "fid": fid, "ajax": "1"}
        return _text(await client.request("POST", f"{ROOT}?t=1792246913", binary=True,
                                          data=data, headers={"X-Requested-With": "XMLHttpRequest"}))

    for fid, fragment in await tolerant(faculties, faculty_page, what="факультет"):
        for name, pid in parse_groups_fragment(fragment).items():
            found.setdefault(name, {"pid": pid, "institute": faculties[fid]})
    if not found:
        raise ProviderUnavailable("ИрГУПС не вернул список групп")
    return found, faculties


# Обход раз в сутки → снимок годен двое суток. Живого запроса нет: группы без снимка не показываются.
# Сайт отдаёт окно ровно в две недели (чётная и нечётная): пока он лежит, после конца снимка повторяем этот цикл.
_PROVIDER = SnapshotProvider("irgupsirk", TITLE, max_age=2 * 86400, live=None, repeat_days=14)
SNAPSHOT = True
groups = _PROVIDER.groups
group_details = _PROVIDER.group_details

async def _published_group(name: str) -> str:
    requested = name.strip()
    names = await _PROVIDER.snapshot.group_names(allow_stale=True)
    if not names or requested in names:
        return requested
    for canonical in names:
        if canonical.encode("utf-8").decode("cp1251", errors="replace") == requested:
            return canonical
    return requested


async def lessons(group: str, date_iso: str) -> list[dict[str, Any]]:
    return await _PROVIDER.lessons(await _published_group(group), date_iso)


async def range_lessons(group: str, start_iso: str, end_iso: str) -> dict[str, list[dict[str, Any]]]:
    return await _PROVIDER.range_lessons(await _published_group(group), start_iso, end_iso)


async def crawl(log=print, only: list[str] | None = None) -> dict[str, Any]:
    """Полный обход для html_sync.py: факультеты → группы → страница каждой группы."""
    async with CrawlClient(concurrency=2, pause=0.3, proxy_key="irgupsirk", timeout=40) as client:
        index, _faculties = await _index(client)
        names = sorted(index) if not only else [n for n in sorted(index) if n in set(only)]
        log(f"ИрГУПС: групп на сайте {len(index)}, к обходу {len(names)}")
        result: dict[str, dict[str, list[dict[str, Any]]]] = {}
        ranges: dict[str, list[str]] = {}
        failed: dict[str, str] = {}
        for start in range(0, len(names), 40):
            batch = names[start:start + 40]

            async def one(name: str):
                try:
                    page = _text(await client.request(
                        "GET", f"{ROOT}?action=student&pid={index[name]['pid']}&t=1792246913", binary=True))
                    days = parse_group_page(page, name)
                    result[name] = days
                    if days:
                        dates = sorted(days)
                        ranges[name] = [dates[0], dates[-1]]
                except Exception as error:  # noqa: BLE001 — сбой одной группы не роняет обход
                    failed[name] = str(getattr(error, "detail", error))[:120]

            await asyncio.gather(*(one(name) for name in batch))
            log(f"  {min(start + 40, len(names))}/{len(names)} групп, запросов {client.pages}, сбоев {len(failed)}")
        details = [{"id": name, "name": name, "institute": index[name]["institute"], "course": None}
                   for name in sorted(index) if result.get(name)]
        empty = [name for name, days in result.items() if not days]
        return {"groups": {n: d for n, d in result.items() if d}, "failed": failed, "pages": client.pages,
                "expected": len(names) - len(empty), "ranges": ranges, "details": details,
                "network": client.stats, "notes": {"groups_without_lessons": len(empty)}}
