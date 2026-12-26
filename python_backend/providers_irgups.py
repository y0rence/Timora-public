"""КрИжТ ИрГУПС (Красноярск): расписание с https://table.krsk.irgups.ru/ — открыто без входа.

Главная страница — форма с двумя списками групп: очное обучение (SelectedGroup) и заочное (SelectedZOGroup).
Расписание группы — POST /Home/GetScheduleForGroup с полем группы и viewType=day. Ответ — HTML всей учебной
недели: по каждому дню таблица «время | Нечётная неделя | Чётная неделя». Текущая чётность отмечена
в заголовке: <span class="CurrentWeek">текущая</span>. Пара в ячейке:

    <div class="lesson-item"><div>Проектирование земляного полотна (л.)</div><div>Науменко Д.А.</div>
    <div>Ауд. Т36</div></div>

Тип пары — суффикс в названии: «(л.)», «(пр.)», «(лаб.)». Форма ASP.NET: POST без токена
__RequestVerificationToken и cookie с главной страницы не проходит, поэтому GET и POST идут одним клиентом.
Сайт не отдаёт даты — ответ недельный шаблон, даты строит source_formats.dated_from_week_template.

Заочная группа идёт через POST /Home/GetCorrespondenceSchedule (поле SelectedZOGroup): это не шаблон, а блоки
«<h3>5 октября 2026</h3>» с таблицей пар на каждый день, где вуз публикует занятия. GetScheduleForGroup для
заочной группы отвечает «Расписание не найдено». viewType там игнорируется.
"""
from __future__ import annotations

import asyncio
import html
import re
from datetime import date, datetime
from typing import Any
from zoneinfo import ZoneInfo

from provider_support import CrawlClient, ProviderUnavailable, SnapshotProvider
import source_formats

BASE = "https://table.krsk.irgups.ru"
PAGE = BASE + "/"
SCHEDULE = BASE + "/Home/GetScheduleForGroup"
TITLE = "КрИжТ"
NSK = ZoneInfo("Asia/Krasnoyarsk")
CORRESPONDENCE = BASE + "/Home/GetCorrespondenceSchedule"
FORMS = (("SelectedGroup", "очное", SCHEDULE), ("SelectedZOGroup", "заочное", CORRESPONDENCE))
MONTHS = {"января": 1, "февраля": 2, "марта": 3, "апреля": 4, "мая": 5, "июня": 6,
          "июля": 7, "августа": 8, "сентября": 9, "октября": 10, "ноября": 11, "декабря": 12}
DAYS = {"Понедельник": 0, "Вторник": 1, "Среда": 2, "Четверг": 3, "Пятница": 4, "Суббота": 5, "Воскресенье": 6}
PARITY = {"Нечётная": 1, "Чётная": 2}
TYPES = {"л": "Лекционные занятия", "пр": "Практические занятия", "лаб": "Лабораторные работы",
         "лр": "Лабораторные работы", "сем": "Семинар", "к": "Консультация"}
_TAG = re.compile(r"<[^>]+>")
_OPTION = re.compile(r'<option[^>]*value="([^"]*)"[^>]*>(.*?)</option>', re.S)
_BLOCK = re.compile(r"<h3[^>]*>(.*?)</h3>(.*?)(?=<h3|\Z)", re.S)
_ROW = re.compile(r"<tr[^>]*>(.*?)</tr>", re.S)
_CELL = re.compile(r"<td[^>]*>(.*?)</td>", re.S)
_TIME = re.compile(r"(\d{1,2}:\d{2})\s*[–-]\s*(\d{1,2}:\d{2})")
_DIV = re.compile(r"<div>(.*?)</div>", re.S)
_CURRENT = re.compile(r'(Нечётная|Чётная) неделя\s*<span class="CurrentWeek">', re.S)
_KIND = re.compile(r"^(.*?)\s*\((л|пр|лаб|лр|сем|к)\.?\)\s*$", re.S)
_TOKEN = re.compile(r'<input[^>]*name="__RequestVerificationToken"[^>]*>')
_VALUE = re.compile(r'value="([^"]*)"')
_DATED_BLOCK = re.compile(r"<h3[^>]*>(.*?)</h3>\s*<table[^>]*>(.*?)</table>", re.S)
_RU_DATE = re.compile(r"^(\d{1,2}) ([а-яё]+) (\d{4})$")


def _pad(clock: str) -> str:
    """«9:00» → «09:00»: сайт пишет часы без нуля, снимок ждёт с нулём."""
    hours, _, minutes = clock.partition(":")
    return f"{int(hours):02d}:{minutes}" if hours.isdigit() and minutes.isdigit() else clock


def _clean(fragment: str) -> str:
    return re.sub(r"\s+", " ", html.unescape(_TAG.sub(" ", fragment))).replace("\xa0", " ").strip()


def parse_groups(page: str) -> dict[str, dict[str, str]]:
    """Главная → {название группы: {field, value, form, url}}. Значение берём как в форме сайта, с пробелом впереди."""
    result: dict[str, dict[str, str]] = {}
    for field, form, url in FORMS:
        block = re.search(r'<select name="%s"[^>]*>(.*?)</select>' % field, page, re.S)
        for value, label in _OPTION.findall(block.group(1)) if block else []:
            value, name = html.unescape(value), _clean(label)
            if value.strip() and name:
                result.setdefault(name, {"field": field, "value": value, "form": form, "url": url})
    return result


def page_token(page: str) -> str:
    tag = _TOKEN.search(page)
    value = _VALUE.search(tag.group(0)) if tag else None
    return html.unescape(value.group(1)) if value else ""


def _split_kind(text: str) -> tuple[str, str]:
    """«Физика (пр.)» → («Физика», «Практические занятия»)."""
    match = _KIND.match(text)
    if match:
        return match.group(1).strip(), TYPES.get(match.group(2).lower(), "")
    return text, ""


def _items(cell: str, start: str, end: str) -> list[dict[str, Any]]:
    result = []
    for chunk in cell.split('class="lesson-item"')[1:]:
        parts = [_clean(part) for part in _DIV.findall(chunk)]
        if not parts or not parts[0]:
            continue
        name, kind = _split_kind(parts[0])
        teacher = parts[1] if len(parts) > 1 else ""
        room = re.sub(r"^Ауд\.\s*", "", parts[2]) if len(parts) > 2 else ""
        result.append({"start": start, "end": end, "name": name, "type": kind,
                       "teachers": [teacher] if teacher else [], "room": room})
    return result


def parse_week(page: str) -> tuple[int, dict[int, dict[int, list[dict[str, Any]]]]]:
    """Ответ расписания → (чётность текущей недели, шаблон {день 0..6: {1|2: [пары]}})."""
    marker = _CURRENT.search(page)
    if not marker:
        raise ProviderUnavailable("КрИжТ не отметил текущую неделю. Сайт поменял вёрстку?")
    template: dict[int, dict[int, list[dict[str, Any]]]] = {}
    for head, body in _BLOCK.findall(page):
        weekday = DAYS.get(_clean(head))
        if weekday is None:
            continue
        by_parity: dict[int, list[dict[str, Any]]] = {1: [], 2: []}
        for row in _ROW.findall(body):
            cells = _CELL.findall(row)
            times = _TIME.search(_clean(cells[0])) if len(cells) >= 3 else None
            if not times:
                continue
            for column, cell in ((1, cells[1]), (2, cells[2])):
                by_parity[column].extend(_items(cell, _pad(times.group(1)), _pad(times.group(2))))
        for items in by_parity.values():
            items.sort(key=lambda item: (item["start"], item["name"]))
        template[weekday] = by_parity
    return PARITY[marker.group(1)], template


def dated(page: str, today: date) -> dict[str, list[dict[str, Any]]]:
    parity, template = parse_week(page)
    return source_formats.dated_from_week_template(template, parity, today)


def parse_dates(page: str) -> dict[str, list[dict[str, Any]]]:
    """Заочное расписание: блоки «5 октября 2026» с таблицей пар на этот день → {yyyy-mm-dd: [пары]}."""
    days: dict[str, list[dict[str, Any]]] = {}
    for head, body in _DATED_BLOCK.findall(page):
        match = _RU_DATE.match(_clean(head).lower())
        month = MONTHS.get(match.group(2)) if match else None
        if not match or not month:
            continue
        iso = date(int(match.group(3)), month, int(match.group(1))).isoformat()
        items = []
        for row in _ROW.findall(body):
            cells = _CELL.findall(row)
            times = _TIME.search(_clean(cells[0])) if len(cells) >= 4 else None
            name, kind = _split_kind(_clean(cells[1])) if times else ("", "")
            if not times or not name:
                continue
            teacher = _clean(cells[2])
            items.append({"start": _pad(times.group(1)), "end": _pad(times.group(2)), "name": name, "type": kind,
                          "teachers": [teacher] if teacher else [], "room": _clean(cells[3])})
        if items:
            days[iso] = sorted(items, key=lambda item: (item["start"], item["name"]))
    return days


def schedule(page: str, info: dict[str, str], today: date) -> dict[str, list[dict[str, Any]]]:
    """Ответ сайта по группе → {дата: пары}. Очное — недельный шаблон, заочное — даты как их отдаёт сайт."""
    return parse_dates(page) if info["form"] == "заочное" else dated(page, today)


def _form(info: dict[str, str], token: str) -> dict[str, str]:
    return {"__RequestVerificationToken": token, info["field"]: info["value"], "viewType": "day"}


def _today() -> date:
    return datetime.now(NSK).date()


async def _live(group: str):
    """Одна группа без снимка: главная (токен, список групп), затем расписание — одним клиентом."""
    async with CrawlClient(concurrency=1, pause=0, proxy_key="irgups", timeout=30, retries=2) as client:
        page = await client.request("GET", PAGE)
        info = parse_groups(page).get(group)
        if info is None:
            raise ProviderUnavailable("Группы нет в расписании КрИжТ. Выберите группу из списка.")
        days = schedule(await client.request("POST", info["url"], data=_form(info, page_token(page))), info, _today())
    if not days:
        raise ProviderUnavailable("На сайте КрИжТ пока нет расписания этой группы.")
    return days


# Обход раз в сутки → снимок годен двое суток (запас на один неудачный обход).
_PROVIDER = SnapshotProvider("irgups", TITLE, max_age=2 * 86400, live=_live)
SNAPSHOT = True
groups = _PROVIDER.groups
group_details = _PROVIDER.group_details
lessons = _PROVIDER.lessons
range_lessons = _PROVIDER.range_lessons


async def crawl(log=print, only: list[str] | None = None) -> dict[str, Any]:
    """Полный обход для html_sync.py: одна страница и один POST на группу (очное и заочное)."""
    async with CrawlClient(concurrency=2, pause=0.5, proxy_key="irgups", timeout=60) as client:
        page = await client.request("GET", PAGE)
        index = parse_groups(page)
        if not index:
            raise ProviderUnavailable("КрИжТ не вернул список групп")
        token = page_token(page)
        names = sorted(index) if not only else [n for n in sorted(index) if n in set(only)]
        log(f"КрИжТ: групп на сайте {len(index)}, к обходу {len(names)}")
        result, ranges, failed, done = {}, {}, {}, 0
        today = _today()

        async def one(name: str):
            nonlocal done
            try:
                days = schedule(await client.request("POST", index[name]["url"], data=_form(index[name], token)),
                                index[name], today)
                result[name] = days
                span = source_formats.published_span(days) if days else None
                if span:
                    ranges[name] = span
            except Exception as error:  # noqa: BLE001 — сбой одной группы не роняет обход
                failed[name] = str(getattr(error, "detail", error))[:120]
            done += 1
            if done % 20 == 0 or done == len(names):
                log(f"  {done}/{len(names)} групп, запросов {client.pages}, сбоев {len(failed)}")

        await asyncio.gather(*(one(name) for name in names))
        details = [{"id": name, "name": name, "institute": index[name]["form"], "course": None} for name in sorted(index)]
        empty = [name for name, days in result.items() if not days]
        return {"groups": {n: d for n, d in result.items() if d}, "failed": failed, "pages": client.pages,
                "expected": len(names) - len(empty), "ranges": ranges, "details": details,
                "network": client.stats, "notes": {"groups_without_lessons": len(empty)}}
