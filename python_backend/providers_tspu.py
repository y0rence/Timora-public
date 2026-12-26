"""ТГПУ (Томск): расписание с https://timetable.tspu.ru — экспорт iCalendar каждой группы.

Главная страница — список групп по факультетам и курсам (`/groups/<группа>`), а у группы
есть `/groups/<группа>/calendar` — календарь со всеми опубликованными парами (прошлый
семестр и несколько недель вперёд). Одна загрузка на группу вместо страницы на каждую неделю.

Событие календаря (TZID Asia/Tomsk):

    DESCRIPTION:Анатомия и морфология человека      ← дисциплина
                лекция, Кохонов Е.В.                ← вид занятия, преподаватель
                Корп. 1 ауд. 260                    ← корпус и аудитория (или «ВКС» — онлайн)
    LOCATION:пр. Комсомольский, д. 75               ← адрес корпуса

Цветовой легенды у ТГПУ нет: вид занятия написан словами, смысл (kind) берётся из него.
"""
from __future__ import annotations

import asyncio
import re
from typing import Any
from urllib.parse import quote

from provider_support import CrawlClient, ProviderUnavailable, SnapshotProvider
import source_formats

BASE = "https://timetable.tspu.ru"
TITLE = "ТГПУ"
_FACULTY_RE = re.compile(r'<details[^>]*name="faculties"[^>]*>(.*?)</details>', re.S)
_SPAN_RE = re.compile(r"<summary[^>]*>.*?<span[^>]*>(.*?)</span>", re.S)
_COURSE_RE = re.compile(r"<div[^>]*>\s*(\d+)\s*курс\s*</div>")
_LINK_RE = re.compile(r'<a href="https://timetable\.tspu\.ru/groups/([^"?#]+)">\s*<div[^>]*>\s*([^<]+?)\s*</div>')
_ROOM_RE = re.compile(r"^Корп\.\s*(\S+)\s+ауд\.\s*(.+)$", re.I)
_TEACHER_RE = re.compile(rf"^{source_formats.TEACHER_NAME}$")
_GROUP_NAME_RE = re.compile(r"^[0-9А-ЯЁа-яёA-Za-z][0-9А-ЯЁа-яёA-Za-z_/.-]{0,24}$")


def parse_index(html: str) -> dict[str, dict[str, Any]]:
    """{группа: {path, faculty, course}} с главной страницы."""
    groups: dict[str, dict[str, Any]] = {}
    for block in _FACULTY_RE.findall(html):
        title = _SPAN_RE.search(block)
        faculty = source_formats.one_line(re.sub(r"<[^>]+>", "", title.group(1))).lstrip(".") if title else ""
        marks = [(m.start(), int(m.group(1))) for m in _COURSE_RE.finditer(block)]
        for match in _LINK_RE.finditer(block):
            name = source_formats.one_line(match.group(2))
            if not _GROUP_NAME_RE.match(name):
                continue
            course = None
            for position, number in marks:
                if position < match.start():
                    course = number
            # Адрес строим сами из имени группы, а не берём со страницы: в URL уходит
            # только имя из официального списка, закодированное целиком.
            groups.setdefault(name, {"path": "/groups/" + quote(name, safe="/"), "faculty": faculty,
                                     "course": course})
    return groups


def parse_calendar(text: str) -> dict[str, list[dict[str, Any]]]:
    """Календарь группы → {yyyy-mm-dd: [пары во внутреннем виде schedule_normalize]}."""
    days: dict[str, list[dict[str, Any]]] = {}
    for event in source_formats.parse_ics(text):
        lines = [source_formats.one_line(line) for line in event["description"].split("\n")]
        lines = [line for line in lines if line]
        name = lines[0] if lines else ""
        if not name:
            # Без описания: «лекция, Анатомия…» в заголовке.
            kind_part, _, name = event["summary"].partition(",")
            lines = [name.strip(), kind_part.strip()]
            name = name.strip()
        if not name:
            continue
        label, teachers = "", []
        if len(lines) > 1:
            parts = [p.strip() for p in lines[1].split(",") if p.strip()]
            label = parts.pop(0) if parts else ""
            teachers = [p for p in parts if _TEACHER_RE.match(p)]
        room, building, note = "", source_formats.one_line(event["location"]), ""
        if len(lines) > 2:
            place = _ROOM_RE.match(lines[2])
            if place:
                room = f"{place.group(2)} (корп. {place.group(1)})"
            elif lines[2].upper() == "ВКС":
                room = "ВКС (онлайн)"
            else:
                room = lines[2]
        if len(lines) > 3:
            note = "; ".join(lines[3:])
        days.setdefault(event["date"], []).append({
            "start": event["start"], "end": event["end"], "name": name, "type": label,
            "teachers": teachers, "room": room, "building": building, "note": note,
            "status": "canceled" if event["status"] == "CANCELLED" else "",
        })
    for items in days.values():
        items.sort(key=lambda item: (item["start"], item["name"]))
    return days


async def _live_index():
    found = parse_index(await _PROVIDER.source.fetch("GET", BASE + "/"))
    if not found:
        raise ProviderUnavailable("ТГПУ не вернул список групп. Попробуйте обновить позже.")
    return found


async def _live_groups():
    return sorted(await _PROVIDER.source.cached("index", _live_index, ttl=86400))


async def _live(group: str):
    index = await _PROVIDER.source.cached("index", _live_index, ttl=86400)
    record = index.get(group)
    if record is None:
        raise ProviderUnavailable("Группа отсутствует в расписании ТГПУ. Обновите список групп.")
    days = parse_calendar(await _PROVIDER.source.fetch("GET", BASE + record["path"] + "/calendar"))
    if not days:
        raise ProviderUnavailable("На сайте ТГПУ пока нет расписания этой группы.")
    return days


_PROVIDER = SnapshotProvider("tspu", TITLE, max_age=3 * 86400, live=_live, live_groups=_live_groups)
SNAPSHOT = True
groups = _PROVIDER.groups
group_details = _PROVIDER.group_details
lessons = _PROVIDER.lessons
range_lessons = _PROVIDER.range_lessons


async def crawl(log=print, only: list[str] | None = None) -> dict[str, Any]:
    """Полный обход для html_sync.py: календарь каждой группы (≈400 файлов)."""
    async with CrawlClient(concurrency=2, pause=0.5, proxy_key="tspu", timeout=40) as client:
        index = parse_index(await client.request("GET", BASE + "/"))
        if not index:
            raise ProviderUnavailable("ТГПУ не вернул список групп")
        names = sorted(index) if not only else [n for n in sorted(index) if n in set(only)]
        log(f"ТГПУ: групп на сайте {len(index)}, к обходу {len(names)}")
        result, ranges, failed, done = {}, {}, {}, 0

        async def one(name: str):
            nonlocal done
            try:
                days = parse_calendar(await client.request("GET", BASE + index[name]["path"] + "/calendar"))
                result[name] = days
                span = source_formats.published_span(days)
                if span:
                    ranges[name] = span
            except Exception as error:  # noqa: BLE001
                failed[name] = str(getattr(error, "detail", error))[:120]
            done += 1
            if done % 50 == 0 or done == len(names):
                log(f"  {done}/{len(names)} групп, файлов {client.pages}, сбоев {len(failed)}")

        await asyncio.gather(*(one(name) for name in names))
        details = [{"id": name, "name": name, "institute": index[name]["faculty"], "course": index[name]["course"]}
                   for name in sorted(index)]
        empty = [name for name, days in result.items() if not days]
        return {"groups": {n: d for n, d in result.items() if d}, "failed": failed, "pages": client.pages,
                "expected": len(names) - len(empty), "ranges": ranges, "details": details,
                "network": client.stats, "notes": {"groups_without_lessons": len(empty)}}
