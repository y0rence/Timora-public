"""СГУПС: расписание с настоящими датами из публичного расписания stu.ru.

Страница https://www.stu.ru/education/raspisanie сама ходит в два запроса:

    raspisanie_groups.php?faculty=<id>&cur_year=<год>  → <select id="group"> с id групп
    raspisanie_table.php?group=<id>&date_from=<дата>&cur_year=<год>&lecturer_oid=&auditorium_oid=

Второй отдаёт три недели начиная с date_from. Дата стоит одной ячейкой на весь день
(rowspan), дальше строки «время · дисциплина · тип · аудитория · преподаватель · группа».
Подгруппа видна в последней колонке: «БИСТ-111_2». Дни без пар в ответе не перечислены,
поэтому внутри успешно загруженного окна отсутствующий день — это день без занятий.
Ответы в windows-1251, кодировка объявлена в заголовке.

ПОЛНЫЙ ОБХОД НЕ ЗАПУСКАТЬ ПО ТАЙМЕРУ. У stu.ru антибот-защита: 16.09.2026 обход
(305 групп × 6 окон, два потока) за две минуты получил на все страницы, даже на главную,
503 со страницей капчи (`antibot_captcha_page`), тогда как с другого адреса сайт работал.
Капчу не решаем и на другой адрес не уходим. Поэтому расписание берётся ПО ЗАПРОСУ —
когда студент открывает группу — и хранится двое суток (владелец просил обновление раз
в два дня): запросов в десятки раз меньше, чем у ночного обхода.
"""
from __future__ import annotations
import asyncio
import re
from datetime import date, datetime, timedelta, timezone
from html import unescape
from typing import Any
from urllib.parse import urlencode

from provider_support import CrawlClient, Snapshot, Source, ProviderUnavailable, identified_lessons, tolerant

BASE = "https://www.stu.ru/education/"
PAGE = BASE + "raspisanie"
WINDOW_DAYS = 21                     # столько дней отдаёт один запрос таблицы
WINDOW_TTL = 2 * 86400               # окно группы живёт двое суток: обновление раз в два дня
# stu.ru открыт с любого адреса; прямое соединение быстрее и не зависит от прокси.
_SOURCE = Source(direct=True)
_SNAPSHOT = Snapshot("sgups")

_TYPES = {"л": "Лекция", "лр": "Лабораторная", "пз": "Практика", "сз": "Семинар"}
_TAG_RE = re.compile(r"<[^>]+>")
_ROW_RE = re.compile(r"<tr[^>]*>(.*?)</tr>", re.S | re.I)
_CELL_RE = re.compile(r"<td[^>]*>(.*?)</td>", re.S | re.I)
_DATE_RE = re.compile(r"(\d{2})\.(\d{2})\.(\d{4})")
_TIME_RE = re.compile(r"(\d{1,2}:\d{2})\s*[-–]\s*(\d{1,2}:\d{2})")
_OPTION_RE = re.compile(r'<option value="(\d+)"[^>]*>([^<]+)', re.I)


def _today() -> date:
    return datetime.now(timezone(timedelta(hours=7))).date()


def _clean(text: str) -> str:
    return re.sub(r"\s+", " ", unescape(_TAG_RE.sub(" ", text or ""))).strip()


def _academic_year(day: date) -> int:
    """cur_year сайта — год начала учебного года: осень 2026 и весна 2027 — это 2026."""
    return day.year if day.month >= 8 else day.year - 1


def _semester(day: date) -> tuple[date, date]:
    """Границы семестра, в который попадает день (с запасом на сессию)."""
    if day.month >= 8:
        return date(day.year, 9, 1), date(day.year, 12, 31)
    return date(day.year, 2, 1), date(day.year, 7, 15)


def _table_url(group_id: str, start: date) -> str:
    return BASE + "raspisanie_table.php?" + urlencode({
        "group": group_id, "lecturer_oid": "", "auditorium_oid": "",
        "date_from": start.isoformat(), "cur_year": _academic_year(start)})


def parse(html: str, group: str) -> dict[str, list[dict[str, str]]]:
    """{'yyyy-mm-dd': [пары]} из одного окна таблицы."""
    result: dict[str, list[dict[str, str]]] = {}
    current: date | None = None
    for row in _ROW_RE.findall(html):
        cells = _CELL_RE.findall(row)
        if not cells:
            continue
        found = _DATE_RE.search(cells[0])
        if found:
            try:
                current = date(int(found.group(3)), int(found.group(2)), int(found.group(1)))
            except ValueError:
                current = None
            cells = cells[1:]
        if current is None or len(cells) < 6:
            continue
        when, name, kind, room, teacher, target = (_clean(cell) for cell in cells[-6:])
        slot = _TIME_RE.search(when)
        if not slot or not name:
            continue
        kind = _TYPES.get(kind.lower(), kind)
        # «БИСТ-111_2» — вторая подгруппа этой группы; поток («… БИСТ сем - 1») подгруппы не имеет.
        subgroup = re.fullmatch(re.escape(group) + r"_(\d+)", target, re.I)
        if subgroup:
            kind = f"{kind} · {subgroup.group(1)} подгруппа".strip(" ·")
        if teacher.startswith("!"):          # «!Вакансия» — преподаватель не назначен
            teacher = ""
        lesson = {"start": slot.group(1).zfill(5), "end": slot.group(2).zfill(5), "name": name,
                  "type": kind, "teacher": teacher, "room": room}
        items = result.setdefault(current.isoformat(), [])
        if lesson not in items:
            items.append(lesson)
    for items in result.values():
        items.sort(key=lambda x: (x["start"], x["type"], x["room"]))
    return result


def _window(html: str, group: str, start: date) -> dict[str, list[dict[str, str]]]:
    """Окно с заполненными днями без пар. Пустое окно — неизвестность, а не каникулы."""
    data = parse(html, group)
    if not data:
        return {}
    last = max(date.fromisoformat(iso) for iso in data)
    day, end = start, max(last, start + timedelta(days=WINDOW_DAYS - 1))
    while day <= end:
        data.setdefault(day.isoformat(), [])
        day += timedelta(days=1)
    return data


def _groups_from(html: str) -> dict[str, str]:
    return {_clean(name): value for value, name in _OPTION_RE.findall(html) if _clean(name)}


def _faculties_from(html: str) -> list[str]:
    select = re.search(r'<select id="faculty".*?</select>', html, re.S | re.I)
    return [value for value, _ in _OPTION_RE.findall(select.group(0))] if select else []


def _is_outage(error) -> bool:
    """Сайт не ответил (таймаут, сеть, прокси) — в отличие от «такой недели нет»."""
    return isinstance(error, TimeoutError) or getattr(error, "source_down", False)


async def _index() -> dict[str, str]:
    """{группа: id} по всем факультетам."""
    async def load():
        page = await _SOURCE.fetch("GET", PAGE)
        year = _academic_year(_today())
        found: dict[str, str] = {}
        pages = await tolerant(_faculties_from(page), lambda faculty: _SOURCE.fetch(
            "GET", f"{BASE}raspisanie_groups.php?faculty={faculty}&cur_year={year}"), what="факультет")
        for _faculty, html in pages:
            for name, value in _groups_from(html).items():
                found.setdefault(name, value)
        if not found:
            raise ProviderUnavailable("СГУПС не вернул список групп. Попробуйте обновить позже.")
        return found
    return await _SOURCE.cached("index", load, ttl=86400)


async def _load_week(group: str, monday: date) -> dict[str, list[dict[str, str]]]:
    async def load():
        index = await _index()
        if group not in index:
            raise ProviderUnavailable("Группа отсутствует в расписании СГУПС. Обновите список групп.")
        return _window(await _SOURCE.fetch("GET", _table_url(index[group], monday)), group, monday)
    return await _SOURCE.cached(("window", group, monday.isoformat()), load, ttl=WINDOW_TTL)


def _schema_lessons(group: str, date_iso: str, items: list[dict[str, str]]) -> list[dict[str, Any]]:
    return identified_lessons("sgups", group, date_iso, [
        {"start": item.get("start", ""), "end": item.get("end", ""),
         "name": item.get("name", ""), "type": item.get("type", ""),
         "teachers": [item["teacher"]] if item.get("teacher") else [], "room": item.get("room", "")}
        for item in items])


async def lessons(group: str, date_iso: str) -> list[dict[str, Any]]:
    group, wanted = group.strip(), date.fromisoformat(date_iso)
    snapshot = await _SNAPSHOT.dates(group)
    if snapshot is not None:
        items = snapshot.get(date_iso)
        if items is None:
            raise ProviderUnavailable("На сайте СГУПС пока нет расписания на выбранный день.")
        return _schema_lessons(group, date_iso, items)
    try:
        async with asyncio.timeout(_SOURCE.deadline):
            data = await _load_week(group, wanted - timedelta(days=wanted.weekday()))
            if date_iso not in data:
                raise ProviderUnavailable("На сайте СГУПС пока нет расписания на выбранный день.")
    except (TimeoutError, ProviderUnavailable) as error:
        # Сайт лёг — вчерашний снимок лучше ошибки: расписание уже лежит на диске.
        stale = await _SNAPSHOT.dates(group, allow_stale=True) if _is_outage(error) else None
        if stale is not None and date_iso in stale:
            return _schema_lessons(group, date_iso, stale[date_iso])
        if isinstance(error, TimeoutError):
            raise ProviderUnavailable("СГУПС не ответил вовремя. Попробуйте ещё раз.") from None
        raise
    return _schema_lessons(group, date_iso, data[date_iso])


async def range_lessons(group: str, start_iso: str, end_iso: str) -> dict[str, list[dict[str, Any]]]:
    """Опубликованные дни периода; неизвестные даты не выдаём как дни без занятий."""
    group = group.strip()
    start, end = date.fromisoformat(start_iso), date.fromisoformat(end_iso)
    if end < start:
        start, end = end, start
    result: dict[str, list[dict[str, Any]]] = {}

    def collect(data):
        for iso, items in data.items():
            if start <= date.fromisoformat(iso) <= end:
                result[iso] = _schema_lessons(group, iso, items)

    snapshot = await _SNAPSHOT.dates(group)
    if snapshot is not None:
        collect(snapshot)
        if not result:
            raise ProviderUnavailable("На сайте СГУПС пока нет расписания на выбранный период.")
        return dict(sorted(result.items()))
    try:
        async with asyncio.timeout(_SOURCE.deadline):
            monday = start - timedelta(days=start.weekday())
            while monday <= end:
                try:
                    collect(await _load_week(group, monday))
                except ProviderUnavailable as error:
                    if _is_outage(error):
                        raise
                monday += timedelta(days=WINDOW_DAYS)
    except (TimeoutError, ProviderUnavailable) as error:
        if not result and not _is_outage(error):
            raise
    if not result:
        stale = await _SNAPSHOT.dates(group, allow_stale=True)
        if stale is not None:
            collect(stale)
    if not result:
        raise ProviderUnavailable("На сайте СГУПС пока нет расписания на выбранный период.")
    return dict(sorted(result.items()))


async def groups() -> list[str]:
    names = await _SNAPSHOT.group_names()
    if names:
        return names
    try:
        return sorted(await _index())
    except (TimeoutError, ProviderUnavailable) as error:
        stale = await _SNAPSHOT.group_names(allow_stale=True) if _is_outage(error) else None
        if stale:
            return stale
        raise


async def crawl(log=print) -> dict[str, Any]:
    """Полный обход: каждая группа × окна по три недели на весь семестр (для html_sync.py).

    Только для ручного запуска и только медленно: см. предупреждение про антибот в начале модуля.
    """
    async with CrawlClient(concurrency=2, direct=True, pause=0.4) as client:
        today = _today()
        year = _academic_year(today)
        page = await client.request("GET", PAGE)
        index: dict[str, str] = {}
        pages = await tolerant(_faculties_from(page), lambda faculty: client.request(
            "GET", f"{BASE}raspisanie_groups.php?faculty={faculty}&cur_year={year}"), what="факультет")
        for _faculty, html in pages:
            for name, value in _groups_from(html).items():
                index.setdefault(name, value)
        if not index:
            raise ProviderUnavailable("СГУПС не вернул список групп")
        first, last = _semester(today)
        windows = []
        day = first - timedelta(days=first.weekday())
        while day <= last:
            windows.append(day)
            day += timedelta(days=WINDOW_DAYS)
        log(f"СГУПС: групп {len(index)}, окон на группу {len(windows)}")
        result, failed, done = {}, {}, 0

        async def one(name: str, group_id: str):
            nonlocal done
            try:
                dates: dict[str, list[dict[str, str]]] = {}
                for start in windows:
                    dates.update(_window(await client.request("GET", _table_url(group_id, start)), name, start))
                result[name] = dates        # группа без единой пары — тоже честный ответ
            except Exception as error:      # noqa: BLE001 — сбой одной группы не должен ронять обход
                failed[name] = str(getattr(error, "detail", error))[:120]
            done += 1
            if done % 50 == 0 or done == len(index):
                log(f"  {done}/{len(index)} групп, страниц {client.pages}, сбоев {len(failed)}")

        await asyncio.gather(*(one(name, value) for name, value in sorted(index.items())))
        return {"groups": result, "failed": failed, "pages": client.pages,
                "weeks": [len(windows) * WINDOW_DAYS // 7], "expected": len(index)}
