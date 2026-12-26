"""ТУСУР (Томск): расписание с https://timetable.tusur.ru — экспорт iCalendar каждой группы.

У группы своя страница `/faculties/<факультет>/groups/<группа>` с неделями и легендой цветов,
а рядом — `/faculties/<факультет>/groups/<группа>.ics` со ВСЕМИ опубликованными парами
семестра (вуз публикует расписание на несколько недель вперёд). Один файл на группу вместо
двадцати страниц-недель — так обход в двадцать раз легче для сайта вуза.

Событие календаря:

    SUMMARY:Правовые основы профессиональной деятельности
    DESCRIPTION:Лекция\\,  с 12.45\\, Романов Е.Б.      ← вид занятия, пояснение вуза, преподаватели
    LOCATION:гк 411

Цвет пары на сайте — это вид занятия по легенде вуза (классы `training_type_*`):
лекция, практическое занятие, лабораторная, курсовая работа, курсовое проектирование,
зачёт, зачёт с оценкой, экзамен, самостоятельная работа, учебная/производственная практика.
В календаре тот же вид написан словами — по нему и ставим смысл (kind), см. LEGEND.
"""
from __future__ import annotations

import asyncio
import re
from typing import Any
from urllib.parse import urljoin

from provider_support import CrawlClient, ProviderUnavailable, SnapshotProvider, tolerant
import source_formats

BASE = "https://timetable.tusur.ru"
FACULTIES = BASE + "/faculties"
TITLE = "ТУСУР"
# Легенда сайта: класс ячейки → смысл. Подписи в календаре совпадают с подписями легенды.
LEGEND = {
    "training_type_lecture": ("lecture", "Лекция"),
    "training_type_practice": ("practice", "Практическое занятие"),
    "training_type_practice dispersive": ("internship", "Учебн./Произв. практика"),
    "training_type_laboratory": ("lab", "Лабораторная работа"),
    "training_type_research": ("coursework", "Курсовая работа"),
    "training_type_design": ("coursework", "Курсовое проектирование"),
    "training_type_test": ("credit", "Зачет"),
    "training_type_end_of_term_with_grade": ("credit", "Зачет с оценкой"),
    "training_type_exam": ("exam", "Экзамен"),
    "training_type_srs": ("selfstudy", "Самостоятельная работа"),
}
_KIND_BY_LABEL = {
    "лекция": "lecture", "практика": "practice", "практическое занятие": "practice",
    "лабораторная работа": "lab", "курсовая работа": "coursework", "курсовое проектирование": "coursework",
    "зачет": "credit", "зачёт": "credit", "зачет с оценкой": "credit", "зачёт с оценкой": "credit",
    "экзамен": "exam", "самостоятельная работа": "selfstudy",
    "консультация": "consultation", "учебн./произв. практика": "internship",
}
_FACULTY_RE = re.compile(r'href="(/faculties/[a-z0-9_-]+)"')
_GROUP_RE = re.compile(r'href="(/faculties/([a-z0-9_-]+)/groups/([^"?#/]+))"[^>]*>([^<]+)</a>')
_COURSE_RE = re.compile(r"<h2>\s*(\d+)\s*курс\s*</h2>", re.I)
_TEACHER_RE = re.compile(rf"^{source_formats.TEACHER_NAME}$")
_GROUP_NAME_RE = re.compile(r"^[0-9А-ЯЁа-яёA-Za-z][0-9А-ЯЁа-яёA-Za-z_./-]{0,24}$")


def _title(html: str) -> str:
    match = re.search(r"<h1[^>]*>(.*?)</h1>", html, re.S)
    return source_formats.one_line(re.sub(r"<[^>]+>", "", match.group(1))) if match else ""


def parse_faculty(html: str, slug: str) -> list[dict[str, Any]]:
    """Группы страницы факультета: [{name, path, faculty, course}]."""
    faculty = _title(html)
    marks = [(m.start(), int(m.group(1))) for m in _COURSE_RE.finditer(html)]
    found = []
    for match in _GROUP_RE.finditer(html):
        path, fac, _, label = match.group(1), match.group(2), match.group(3), source_formats.one_line(match.group(4))
        if fac != slug or not _GROUP_NAME_RE.match(label):
            continue
        course = None
        for position, number in marks:
            if position < match.start():
                course = number
        found.append({"name": label, "path": path, "faculty": faculty, "course": course})
    return found


_SUBGROUP_RE = re.compile(r"подгруппа\s+([а-яёa-z0-9]{1,3})", re.I)


def parse_calendar(text: str) -> dict[str, list[dict[str, Any]]]:
    """Календарь группы → {yyyy-mm-dd: [пары во внутреннем виде schedule_normalize]}."""
    days: dict[str, list[dict[str, Any]]] = {}
    for event in source_formats.parse_ics(text):
        name = source_formats.one_line(event["summary"])
        if not name:
            continue
        parts = [source_formats.one_line(p) for p in event["description"].split(",")]
        parts = [p for p in parts if p]
        label = parts.pop(0) if parts else ""
        teachers, notes = [], []
        for part in parts:
            (teachers if _TEACHER_RE.match(part) else notes).append(part)
        # «подгруппа а» — подгруппа, а не примечание (две подгруппы в одной записи — общая пара).
        labels = [m.group(1) for m in map(_SUBGROUP_RE.fullmatch, notes) if m]
        subgroup = f"Подгруппа {labels[0]}" if len(labels) == 1 else ""
        if subgroup:
            notes = [n for n in notes if not _SUBGROUP_RE.fullmatch(n)]
        kind = _KIND_BY_LABEL.get(label.lower().replace("ё", "е")) or _KIND_BY_LABEL.get(label.lower())
        days.setdefault(event["date"], []).append({
            "start": event["start"], "end": event["end"], "name": name,
            "type": label, "kind": kind or "", "teachers": teachers,
            "room": source_formats.one_line(event["location"]),
            "note": "; ".join(notes),
            "status": "canceled" if event["status"] == "CANCELLED" else "", "subgroup": subgroup,
        })
    for items in days.values():
        items.sort(key=lambda item: (item["start"], item["name"]))
    return days


async def _index(fetch) -> dict[str, dict[str, Any]]:
    """{группа: {path, faculty, course}} со всех факультетов (без аспирантуры: там пусто)."""
    root = await fetch(FACULTIES)
    slugs = sorted({m.group(1).rsplit("/", 1)[1] for m in _FACULTY_RE.finditer(root)})
    groups: dict[str, dict[str, Any]] = {}
    for slug, page in await tolerant(slugs, lambda slug: fetch(f"{FACULTIES}/{slug}"), what="факультет"):
        for item in parse_faculty(page, slug):
            name = item["name"]
            if name in groups and groups[name]["path"] != item["path"]:
                name = f"{name} ({slug})"      # одинаковые номера на разных факультетах
            groups.setdefault(name, item)
    return groups


async def _live_index():
    found = await _index(lambda url: _PROVIDER.source.fetch("GET", url))
    if not found:
        raise ProviderUnavailable("ТУСУР не вернул список групп. Попробуйте обновить позже.")
    return found


async def _live_groups():
    return sorted(await _PROVIDER.source.cached("index", _live_index, ttl=86400))


async def _live(group: str):
    index = await _PROVIDER.source.cached("index", _live_index, ttl=86400)
    record = index.get(group)
    if record is None:
        raise ProviderUnavailable("Группа отсутствует в расписании ТУСУР. Обновите список групп.")
    days = parse_calendar(await _PROVIDER.source.fetch("GET", urljoin(BASE, record["path"] + ".ics")))
    if not days:
        raise ProviderUnavailable("На сайте ТУСУР пока нет расписания этой группы.")
    return days


# Обход раз в двое суток → снимок годен трое суток (запас на один неудачный обход).
_PROVIDER = SnapshotProvider("tusur", TITLE, max_age=3 * 86400, live=_live, live_groups=_live_groups)
SNAPSHOT = True
groups = _PROVIDER.groups
group_details = _PROVIDER.group_details
lessons = _PROVIDER.lessons
range_lessons = _PROVIDER.range_lessons


async def crawl(log=print, only: list[str] | None = None) -> dict[str, Any]:
    """Полный обход для html_sync.py: календарь каждой группы (≈400 файлов по 50 КБ)."""
    async with CrawlClient(concurrency=2, pause=0.4, proxy_key="tusur", timeout=40) as client:
        index = await _index(lambda url: client.request("GET", url))
        if not index:
            raise ProviderUnavailable("ТУСУР не вернул список групп")
        names = sorted(index) if not only else [n for n in sorted(index) if n in set(only)]
        log(f"ТУСУР: групп на сайте {len(index)}, к обходу {len(names)}")
        result, ranges, failed, done = {}, {}, {}, 0

        async def one(name: str):
            nonlocal done
            try:
                days = parse_calendar(await client.request("GET", urljoin(BASE, index[name]["path"] + ".ics")))
                result[name] = days
                span = source_formats.published_span(days)
                if span:
                    ranges[name] = span
            except Exception as error:  # noqa: BLE001 — сбой одной группы не роняет обход
                failed[name] = str(getattr(error, "detail", error))[:120]
            done += 1
            if done % 50 == 0 or done == len(names):
                log(f"  {done}/{len(names)} групп, файлов {client.pages}, сбоев {len(failed)}")

        await asyncio.gather(*(one(name) for name in names))
        details = [{"id": name, "name": name, "institute": index[name]["faculty"], "course": index[name]["course"]}
                   for name in sorted(index)]
        # Группа без единой пары в календаре — это не сбой (магистратура на практике, заочники).
        empty = [name for name, days in result.items() if not days]
        return {"groups": {n: d for n, d in result.items() if d}, "failed": failed, "pages": client.pages,
                "expected": len(names) - len(empty), "ranges": ranges, "details": details,
                "network": client.stats, "notes": {"groups_without_lessons": len(empty)}}
