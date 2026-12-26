"""НГПУ (Новосибирск): расписание с https://schedule.nspu.ru/ — старый сайт без JSON, данные в HTML.

    dep_index.php                       кафедры (институты): ссылки group_index.php?dep=N
    group_index.php?dep=N               группы кафедры: ссылки group_shedule.php?id=ID (название — текст ссылки)
    group_shedule.php?id=ID             расписание группы:
        таблица 2 — неделя по дням: «День | время | занятие», у колонки «Числитель»/«Знаменатель»
                    (или на обе колонки — colspan=2). В ячейке занятия через «;»:
                    «Название, преподаватель, (л.: 3-4 нед. п.з.: 10-11,16-17 нед. * ), а. 212»
        таблица 3 — отдельные даты (экзамены, пересдачи): «08 сентября 2026 Вторник | 13.40 | …»
    Номера недель — сквозные по семестру: 1-я неделя — понедельник 31.08.2026. Нечётные номера — числитель.
    Текущая неделя сайта («текущая неделя номер 7») сверяется с расчётом; несовпадение — сбой, не снимок.
"""
from __future__ import annotations

import asyncio
import html as H
import re
from datetime import date, datetime, timedelta
from typing import Any
from zoneinfo import ZoneInfo

from provider_support import CrawlClient, ProviderUnavailable, SnapshotProvider, tolerant

BASE = "https://schedule.nspu.ru/"
TITLE = "НГПУ"
NSK = ZoneInfo("Asia/Novosibirsk")
WEEK1_MONDAY = date(2026, 8, 31)        # 1-я неделя осеннего семестра (на 12.10.2026 — 7-я, см. сайт)
BACK_WEEKS, AHEAD_WEEKS = 1, 5          # окно вокруг текущей недели
DAYS = {"Понедельник": 0, "Вторник": 1, "Среда": 2, "Четверг": 3, "Пятница": 4, "Суббота": 5, "Воскресенье": 6}
MONTHS = {"января": 1, "февраля": 2, "марта": 3, "апреля": 4, "мая": 5, "июня": 6,
          "июля": 7, "августа": 8, "сентября": 9, "октября": 10, "ноября": 11, "декабря": 12}
KIND_TYPES = {"л.": "Лекционные занятия", "п.з.": "Практические занятия", "л.з.": "Лабораторные работы",
              "с.з.": "Семинар"}
_DEP = re.compile(r"group_index\.php\?dep=(\d+)[\"'][^>]*>(.*?)</a>", re.S)
_GROUP = re.compile(r"<a[^>]+href=['\"]group_shedule\.php\?id=(\d+)['\"][^>]*>(.*?)</a>", re.S)
_ROW = re.compile(r"<tr[^>]*>(.*?)</tr>", re.S)
_CELL = re.compile(r"<td([^>]*)>(.*?)</td>", re.S)
_TIME = re.compile(r"(\d{1,2})[:.](\d{2})\s*[-–]\s*(\d{1,2})[:.](\d{2})")
_CURRENT = re.compile(r"текущая неделя номер\s*(\d+)")
_PAREN = re.compile(r"\(([^()]*\d[^()]*)\)")
_DATED_PAREN = re.compile(r"\(([^()]*)\)")
_KIND = re.compile(r"(л\.з\.|п\.з\.|с\.з\.|л\.)\s*:\s*([\d,\s\-]+?)\s*нед", re.I)
_DATE = re.compile(r"^(\d{1,2})\s+([а-яё]+)\s+(\d{4})")


def _clean(fragment: str) -> str:
    return re.sub(r"\s+", " ", H.unescape(re.sub(r"<[^>]+>", " ", fragment))).replace("\xa0", " ").strip()


def semester_week(day: date) -> int:
    """Сквозной номер недели семестра для даты (понедельник недели — основа)."""
    return (day - WEEK1_MONDAY).days // 7 + 1


def _weeks(text: str) -> set[int]:
    """«3-4,9» → {3, 4, 9}."""
    result: set[int] = set()
    for part in text.split(","):
        part = part.strip()
        if "-" in part:
            first, last = part.split("-", 1)
            if first.strip().isdigit() and last.strip().isdigit():
                result.update(range(int(first), int(last) + 1))
        elif part.isdigit():
            result.add(int(part))
    return result


def _lessons(cell_html: str) -> list[dict[str, Any]]:
    """Ячейка занятий → список записей (название, преподаватель, аудитория, вид, недели)."""
    out = []
    for chunk in _clean(cell_html).split(";"):      # занятия разделяются «;», внутри записи бывает <br>
        text = chunk.strip()
        paren = _PAREN.search(text)
        if not paren:
            continue
        kinds = [(KIND_TYPES.get(kind.lower(), ""), _weeks(weeks)) for kind, weeks in _KIND.findall(paren.group(1))]
        kinds = [(kind, weeks) for kind, weeks in kinds if weeks]
        if not kinds:
            continue                      # «(А2)», «(классное руководство)» — не занятие с неделями
        head = text[:paren.start()].rstrip(" ,")
        name, _, teacher = head.rpartition(",")
        if not name:
            name, teacher = head, ""
        room = re.search(r"(?:а|каб)\.\s*([^\s,;]+)", text[paren.end():])
        for kind, weeks in kinds:
            out.append({"name": name.strip(), "teacher": teacher.strip(), "room": room.group(1) if room else "",
                        "type": kind, "weeks": weeks})
    return out


def parse_grid(table_html: str) -> tuple[list[dict[str, Any]], int | None]:
    """Недельная таблица → (записи по дням с колонкой чётности, номер текущей недели на сайте)."""
    current = _CURRENT.search(table_html)
    entries: list[dict[str, Any]] = []
    day = None
    for row in _ROW.findall(table_html):
        cells = _CELL.findall(row)
        index = 0
        if cells and _clean(cells[0][1]) in DAYS:
            day = DAYS[_clean(cells[0][1])]
            index = 1
        if index >= len(cells) or day is None:
            continue
        times = _TIME.search(_clean(cells[index][1]))
        if not times:
            continue
        start = f"{times.group(1).zfill(2)}:{times.group(2)}"
        end = f"{times.group(3).zfill(2)}:{times.group(4)}"
        lesson_cells = cells[index + 1:]
        for position, (attrs, inner) in enumerate(lesson_cells):
            if re.search(r"colspan=['\"]?2", attrs):
                column = None                     # занятие на обе недели; недели — в самой записи
            elif len(lesson_cells) == 2:
                column = position + 1             # левая колонка — числитель (нечётные), правая — знаменатель
            else:
                column = None
            for lesson in _lessons(inner):
                entries.append({"weekday": day, "start": start, "end": end, "column": column, **lesson})
    return entries, int(current.group(1)) if current else None


def parse_dated(table_html: str) -> list[dict[str, Any]]:
    """Таблица отдельных дат (экзамены, пересдачи) → записи с датой."""
    out = []
    for row in _ROW.findall(table_html):
        cells = _CELL.findall(row)
        if len(cells) < 3:
            continue
        head = _clean(cells[0][1])
        match = _DATE.match(head)
        times = _TIME.search(_clean(cells[1][1])) or re.search(r"(\d{1,2})[.:](\d{2})", _clean(cells[1][1]))
        month = MONTHS.get(match.group(2).lower()) if match else None
        if not match or not month or not times:
            continue
        iso = date(int(match.group(3)), month, int(match.group(1))).isoformat()
        start = f"{times.group(1).zfill(2)}:{times.group(2)}"
        text = _clean(cells[2][1])
        paren = _DATED_PAREN.search(text)                  # «(экз.)» — без номеров недель
        head_text = text[:paren.start()] if paren else text
        name, _, teacher = head_text.rstrip(" ,").rpartition(",")
        if not name:
            name, teacher = head_text, ""
        room = re.search(r"каб\.\s*([^\s,;]+)", text)
        kind_text = paren.group(1).lower() if paren else ""
        kind = "Экзамен" if "экз" in kind_text else ("Зачёт" if "зач" in kind_text else "")
        note = "пересдача" if "пересдач" in text.lower() else ""
        item = {"iso": iso, "start": start, "name": name.strip(), "teacher": teacher.strip(),
                "room": room.group(1) if room else "", "type": kind}
        if note:
            item["note"] = note
        out.append(item)
    return out


def expand(entries: list[dict[str, Any]], dated: list[dict[str, Any]], days: list[date]) -> dict[str, list[dict[str, Any]]]:
    """Записи недели и отдельные даты → {yyyy-mm-dd: [пары]} на заданные дни."""
    result: dict[str, list[dict[str, Any]]] = {}
    for day in days:
        week = semester_week(day)
        odd = week % 2 == 1
        found = []
        for entry in entries:
            if entry["weekday"] != day.weekday() or week not in entry["weeks"]:
                continue
            if entry["column"] is not None and (entry["column"] == 1) != odd:
                continue
            found.append(entry)
        for dated_item in dated:
            if dated_item["iso"] == day.isoformat():
                found.append({"start": dated_item["start"], "end": "", "name": dated_item["name"],
                              "type": dated_item["type"], "teacher": dated_item["teacher"],
                              "room": dated_item["room"], **({"note": dated_item["note"]} if "note" in dated_item else {})})
        if found:
            items = []
            for entry in sorted(found, key=lambda e: (e["start"], e["name"])):
                item = {"start": entry["start"], "end": entry.get("end", ""), "name": entry["name"],
                        "type": entry["type"], "teachers": [entry["teacher"]] if entry.get("teacher") else [],
                        "room": entry["room"]}
                if entry.get("note"):
                    item["note"] = entry["note"]
                items.append(item)
            result[day.isoformat()] = items
    return result


def window(today: date) -> list[date]:
    monday = today - timedelta(days=today.weekday())
    first = monday - timedelta(weeks=BACK_WEEKS)
    last = monday + timedelta(weeks=AHEAD_WEEKS, days=6)
    return [first + timedelta(days=offset) for offset in range((last - first).days + 1)]


def check_week(current: int | None, today: date) -> None:
    """Номер текущей недели на сайте должен совпасть с расчётом; иначе все пары съедут на другие дни."""
    if current is None:
        raise ProviderUnavailable("НГПУ не показал номер текущей недели. Сайт поменял вёрстку?")
    expected = semester_week(today - timedelta(days=today.weekday()))
    if current != expected:
        raise ProviderUnavailable(f"НГПУ: текущая неделя на сайте {current}, по расчёту {expected} — проверьте начало семестра")


def groups_of_department(html: str) -> list[tuple[str, str]]:
    return [(gid, _clean(text)) for gid, text in _GROUP.findall(html) if _clean(text)]


def departments(html: str) -> dict[int, str]:
    return {int(number): _clean(text) for number, text in _DEP.findall(html)}


def _today() -> date:
    return datetime.now(NSK).date()


async def group_days(client: CrawlClient, gid: str, today: date) -> dict[str, list[dict[str, Any]]]:
    page = await client.request("GET", f"{BASE}group_shedule.php?id={gid}")
    tables = re.findall(r"<table[^>]*>(.*?)</table>", page, re.S)
    if len(tables) < 3:
        raise ProviderUnavailable("НГПУ: на странице группы нет расписания (сайт поменял вёрстку?)")
    entries, current = parse_grid(tables[2])
    check_week(current, today)
    dated = parse_dated(tables[3]) if len(tables) > 3 else []
    return expand(entries, dated, window(today))


# Обход раз в сутки → снимок годен двое суток. Живого запроса нет: группы без снимка не показываются.
_PROVIDER = SnapshotProvider("nspu", TITLE, max_age=2 * 86400, live=None)
SNAPSHOT = True
groups = _PROVIDER.groups
group_details = _PROVIDER.group_details
lessons = _PROVIDER.lessons
range_lessons = _PROVIDER.range_lessons


async def crawl(log=print, only: list[str] | None = None) -> dict[str, Any]:
    """Полный обход для html_sync.py: кафедры → группы → страница каждой группы."""
    today = _today()
    async with CrawlClient(concurrency=2, pause=0.3, proxy_key="nspu", timeout=40) as client:
        dep_html = await client.request("GET", f"{BASE}dep_index.php")
        names_by_dep = departments(dep_html)
        index: dict[str, dict[str, Any]] = {}
        pages = await tolerant(names_by_dep, lambda number: client.request("GET", f"{BASE}group_index.php?dep={number}"),
                               what="кафедра")
        for number, html in pages:
            short = names_by_dep[number]
            for gid, name in groups_of_department(html):
                index.setdefault(name, {"id": gid, "institute": short})
        if not index:
            raise ProviderUnavailable("НГПУ не вернул список групп")
        names = sorted(index) if not only else [n for n in sorted(index) if n in set(only)]
        log(f"НГПУ: групп на сайте {len(index)}, к обходу {len(names)}, кафедр {len(names_by_dep)}")
        result: dict[str, dict[str, list[dict[str, Any]]]] = {}
        ranges: dict[str, list[str]] = {}
        failed: dict[str, str] = {}
        days = window(today)
        for start in range(0, len(names), 40):
            batch = names[start:start + 40]

            async def one(name: str):
                try:
                    found = await group_days(client, index[name]["id"], today)
                    result[name] = found
                    if found:
                        ranges[name] = [days[0].isoformat(), days[-1].isoformat()]
                except Exception as error:  # noqa: BLE001 — сбой одной группы не роняет обход
                    failed[name] = str(getattr(error, "detail", error))[:120]

            await asyncio.gather(*(one(name) for name in batch))
            log(f"  {min(start + 40, len(names))}/{len(names)} групп, запросов {client.pages}, сбоев {len(failed)}")
        details = [{"id": name, "name": name, "institute": index[name]["institute"], "course": None}
                   for name in sorted(index) if result.get(name)]
        empty = [name for name, found in result.items() if not found]
        return {"groups": {n: d for n, d in result.items() if d}, "failed": failed, "pages": client.pages,
                "expected": len(names) - len(empty), "ranges": ranges, "details": details,
                "network": client.stats, "notes": {"groups_without_lessons": len(empty)}}
