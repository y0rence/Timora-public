"""НГТУ: shared bounded requests for the official weekly schedule."""
from __future__ import annotations
import asyncio
import re
from datetime import date, datetime, timedelta, timezone
from typing import Any
from urllib.parse import parse_qs, unquote, urlsplit
from bs4 import BeautifulSoup
from provider_support import CrawlClient, Snapshot, Source, ProviderUnavailable, identified_lessons

BASE = "https://www.nstu.ru/studies/schedule/schedule_classes/schedule"
INDEX = "https://www.nstu.ru/studies/schedule/schedule_classes"
_HEADERS = {"Link": '<https://mytimora.ru>; rel="about"'}
_SOURCE = Source(direct=True, headers=_HEADERS, network_limit=1)
_SNAPSHOT = Snapshot("nstu")
_HAVE_BS4 = True
_TIME_RE = re.compile(r"^(\d{1,2}:\d{2})\s*[-–]\s*(\d{1,2}:\d{2})$")


def _today():
    return datetime.now(timezone(timedelta(hours=7))).date()

def _clean(text: str) -> str:
    return re.sub(r"\s+", " ", (text or "")).strip()


def _pad_time(raw: str) -> str:
    """НГТУ пишет время и без ведущего нуля («9:00-10:30»), снимок ждёт «09:00»."""
    hours, minutes = raw.split(":")
    return f"{int(hours):02d}:{minutes}"


def _clean_name(text: str) -> str:
    """Название без хвоста из разделителей. У пары с двумя преподавателями сайт пишет
    «Физика · <a>…</a>, <a>…</a>»: запятая между ссылками тоже голый текст и попадала в название —
    «Физика · ,» (9433 занятия в снимке 29.09)."""
    return re.sub(r"^[\s·,;]+|[\s·,;]+$", "", _clean(text))


def _lesson_from_item(item: Any) -> dict[str, str]:
    """Разбирает `.schedule__table-item`.

    Вёрстка внутри блока плоская:
        «Информатика  ·» <a>Ядрышников О. Д.</a>
        <span class="schedule__table-typework">Практика</span>
        <span class="schedule__table-class">7-101</span>
    Название лежит голым текстовым узлом (до ссылки на преподавателя), поэтому
    берём только прямых текстовых детей: get_text() склеил бы всё вместе.
    """
    name = _clean_name("".join(item.find_all(string=True, recursive=False)))
    teachers = [
        _clean(link.get_text(" ", strip=True))
        for link in item.find_all("a")
        if _clean(link.get_text(" ", strip=True))
    ]
    type_el = item.find(class_="schedule__table-typework")
    room_el = item.find(class_="schedule__table-class")
    return {
        "name": name,
        "teacher": ", ".join(teachers),
        "type": _clean(type_el.get_text(" ", strip=True)) if type_el else "",
        "room": _clean(room_el.get_text(" ", strip=True)) if room_el else "",
    }


def parse(html: str, year: int) -> dict[str, list[dict[str, str]]]:
    """{'yyyy-mm-dd': [пары]} для одной группы.

    Вёрстка вложенная: внешняя строка = день (в ней ячейка [data-type="day"] с датой),
    внутри — строки пар с ячейками [data-type="time"] и [data-type="item"].
    Ищем строго по data-type: класс `schedule__table-class` встречается дважды
    (внутри item и в соседней ячейке аудитории), поэтому поиск по классу промахивается.
    """
    result: dict[str, list[dict[str, str]]] = {}
    if not _HAVE_BS4:
        return result
    soup = BeautifulSoup(html, "html.parser")

    for day_cell in soup.select('[data-type="day"]'):
        day_el = day_cell.find(class_="schedule__table-day")
        if not day_el:
            continue
        date_el = day_el.find(class_="schedule__table-date")
        parts = _clean(date_el.get_text(" ", strip=True)).split(".") if date_el else []
        if len(parts) != 2:
            continue
        try:
            iso = date(year, int(parts[1]), int(parts[0])).isoformat()
        except ValueError:
            continue
        result.setdefault(iso, [])

        day_row = day_cell.parent            # внешняя строка дня
        if day_row is None:
            continue
        for time_cell in day_row.select('[data-type="time"]'):
            time_el = time_cell.find(class_="schedule__table-time")
            if not time_el:
                continue
            times = _TIME_RE.match(_clean(time_el.get_text(" ", strip=True)))
            if not times:
                continue
            lesson_row = time_cell.parent    # строка одной пары
            if lesson_row is None:
                continue
            # В одном слоте может стоять несколько пар (подгруппы) — берём все.
            items = lesson_row.select('[data-type="item"] .schedule__table-item')
            row_room = lesson_row.select_one('[data-type="class"] .schedule__table-class')
            for item in items:
                lesson = _lesson_from_item(item)
                if not lesson["name"]:
                    continue                 # пустой слот — пары нет
                if not lesson["room"] and row_room is not None and len(items) == 1:
                    # Аудитория бывает только в соседней колонке строки, а не внутри самой пары.
                    lesson["room"] = _clean(row_room.get_text(" ", strip=True))
                lesson["start"], lesson["end"] = _pad_time(times.group(1)), _pad_time(times.group(2))
                if lesson not in result[iso]:
                    result[iso].append(lesson)
        result[iso].sort(key=lambda x: x.get("start", ""))
    return result



def _week_links(html):
    soup = BeautifulSoup(html, "html.parser")
    weeks, current = set(), None
    for link in soup.select('a[href]'):
        raw = parse_qs(urlsplit(link["href"]).query).get("week", [""])[0]
        if not raw.isdecimal():
            continue
        week = int(raw)
        weeks.add(week)
        if any("active" in c or "current" in c for c in link.get("class", [])):
            current = week
    return sorted(weeks), current


def _dated(data, reference):
    """Даты на странице НГТУ без года: берём ближайший к нужной неделе (стык декабря и января)."""
    dated = {}
    for raw, items in data.items():
        parsed = date.fromisoformat(raw)
        candidates = []
        for year in (reference.year - 1, reference.year, reference.year + 1):
            try:
                candidates.append(parsed.replace(year=year))
            except ValueError:
                pass
        dated[min(candidates, key=lambda d: abs((d - reference).days)).isoformat()] = items
    return dated


def _from_snapshot(dates, date_iso):
    """Пары дня из снимка; None — дня нет среди опубликованных недель."""
    if date_iso in dates:
        return dates[date_iso]
    wanted = date.fromisoformat(date_iso)
    monday = wanted - timedelta(days=wanted.weekday())
    if wanted.weekday() == 6 and any(date.fromisoformat(d) - timedelta(days=date.fromisoformat(d).weekday()) == monday for d in dates):
        return []
    return None


async def _fetch(group, week=0):
    params = {"group": group}
    if week:
        params["week"] = week
    return await _SOURCE.fetch("GET", BASE, params=params)


async def _load(group, week=0, reference=None):
    reference = reference or _today()
    # week=0 changes at Monday; do not retain an earlier week's default page.
    monday = _today() - timedelta(days=_today().weekday())
    key = ("schedule", group, week, monday.isoformat())
    async def load():
        html = await _fetch(group, week)
        data = parse(html, reference.year)
        # Dates have no year in NSTU HTML. Choose the nearest year around the
        # requested/current week instead of moving January into last year's past.
        dated = {}
        for raw, items in data.items():
            parsed = date.fromisoformat(raw)
            candidates = []
            for year in (reference.year - 1, reference.year, reference.year + 1):
                try:
                    candidates.append(parsed.replace(year=year))
                except ValueError:
                    pass
            dated[min(candidates, key=lambda d: abs((d - reference).days)).isoformat()] = items
        if not dated:
            raise ProviderUnavailable("НГТУ не вернул таблицу расписания. Попробуйте обновить позже.")
        weeks, current = _week_links(html)
        return {"data": dated, "weeks": weeks, "current": current or week}
    return await _SOURCE.cached(key, load)


def _is_outage(error) -> bool:
    """Сайт не ответил (таймаут, сеть, прокси) — в отличие от «такой недели нет»."""
    return isinstance(error, TimeoutError) or getattr(error, "source_down", False)


async def _stale_day(group: str, date_iso: str):
    dates = await _SNAPSHOT.dates(group, allow_stale=True)
    return None if dates is None else _from_snapshot(dates, date_iso)


async def lessons(group: str, date_iso: str) -> list[dict[str, Any]]:
    group, wanted = group.strip(), date.fromisoformat(date_iso)
    snapshot = await _SNAPSHOT.dates(group)
    if snapshot is not None:
        items = _from_snapshot(snapshot, date_iso)
        if items is None:
            raise ProviderUnavailable("На сайте НГТУ пока нет расписания на выбранную неделю.")
        return _schema_lessons(group, date_iso, items)
    try:
        async with asyncio.timeout(_SOURCE.deadline):
            record = await _load(group)
            data = record["data"]
            known = date.fromisoformat(min(data))
            known_monday = known - timedelta(days=known.weekday())
            wanted_monday = wanted - timedelta(days=wanted.weekday())
            if wanted_monday != known_monday:
                current = record["current"]
                target = current + (wanted_monday - known_monday).days // 7 if current else None
                if target not in record["weeks"]:
                    raise ProviderUnavailable("На сайте НГТУ пока нет расписания на выбранную неделю.")
                record = await _load(group, target, wanted)
                data = record["data"]
            if date_iso not in data:
                # Sunday is an explicit calendar exclusion only for a week
                # whose actual dated table has been fetched successfully.
                if wanted.weekday() == 6 and any(date.fromisoformat(d) - timedelta(days=date.fromisoformat(d).weekday()) == wanted_monday for d in data):
                    return []
                raise ProviderUnavailable("НГТУ не вернул расписание на выбранный день.")
    except (TimeoutError, ProviderUnavailable) as error:
        # Сайт лёг — вчерашний снимок лучше ошибки: расписание уже лежит на диске.
        items = await _stale_day(group, date_iso) if _is_outage(error) else None
        if items is not None:
            return _schema_lessons(group, date_iso, items)
        if isinstance(error, TimeoutError):
            raise ProviderUnavailable("НГТУ не ответил вовремя. Попробуйте ещё раз.") from None
        raise
    return _schema_lessons(group, date_iso, data[date_iso])


def _schema_lessons(group: str, date_iso: str, items: list[dict[str, str]]) -> list[dict[str, Any]]:
    # Снимки, записанные до исправления разбора, чистим при выдаче; двое преподавателей — двумя строками списка.
    return identified_lessons("nstu", group, date_iso, [{"start": item.get("start", ""), "end": item.get("end", ""),
             "name": _clean_name(item.get("name", "")), "type": item.get("type", ""),
             "teachers": [t.strip() for t in str(item.get("teacher") or "").split(",") if t.strip()],
             "room": item.get("room", "")}
            for item in items])


async def range_lessons(group: str, start_iso: str, end_iso: str) -> dict[str, list[dict[str, Any]]]:
    """Load published weeks with bounded fan-out; omitted dates remain unknown.

    A source can publish fewer weeks than the requested semester. Its missing
    days, ignored week parameters and transient failures must never become
    cached "no classes" days in the clients.
    """
    group = group.strip()
    start, end = date.fromisoformat(start_iso), date.fromisoformat(end_iso)
    if end < start:
        start, end = end, start
    result: dict[str, list[dict[str, Any]]] = {}
    snapshot = await _SNAPSHOT.dates(group)
    if snapshot is not None:
        day = start
        while day <= end:
            items = _from_snapshot(snapshot, day.isoformat())
            if items is not None:
                result[day.isoformat()] = _schema_lessons(group, day.isoformat(), items)
            day += timedelta(days=1)
        if not result:
            raise ProviderUnavailable("На сайте НГТУ пока нет расписания на выбранный период.")
        return result

    def collect(data, monday):
        for iso, items in data.items():
            day = date.fromisoformat(iso)
            if start <= day <= end and day - timedelta(days=day.weekday()) == monday:
                result[iso] = _schema_lessons(group, iso, items)

    try:
        async with asyncio.timeout(_SOURCE.deadline):
            # Bootstrap dates belong to the current academic calendar. Using
            # a distant requested year here could contaminate the shared cache.
            first_record = await _load(group)
            first_data = first_record["data"]
            known = date.fromisoformat(min(first_data))
            known_monday = known - timedelta(days=known.weekday())
            weeks = set(first_record["weeks"])
            current = first_record["current"]
            collect(first_data, known_monday)
            pending = []
            monday = start - timedelta(days=start.weekday())
            final_monday = end - timedelta(days=end.weekday())
            while monday <= final_monday:
                if monday != known_monday:
                    target = current + (monday - known_monday).days // 7 if current else None
                    if target in weeks:
                        pending.append((monday, target))
                monday += timedelta(days=7)

            async def worker():
                while pending:
                    monday, target = pending.pop(0)
                    try:
                        data = (await _load(group, target, monday))["data"]
                    except ProviderUnavailable:
                        continue  # Retain other successfully fetched weeks.
                    collect(data, monday)

            # Source also coalesces concurrent users and limits all network
            # connections. Do not enqueue a task for every semester week.
            await asyncio.gather(*(worker() for _ in range(min(3, len(pending)))))
    except (TimeoutError, ProviderUnavailable) as error:
        if not result and not _is_outage(error):
            raise
    if not result:
        # Сайт недоступен: отдаём период из протухшего снимка, а не пустую ошибку.
        stale = await _SNAPSHOT.dates(group, allow_stale=True)
        day = start
        while stale is not None and day <= end:
            items = _from_snapshot(stale, day.isoformat())
            if items is not None:
                result[day.isoformat()] = _schema_lessons(group, day.isoformat(), items)
            day += timedelta(days=1)
    if not result:
        raise ProviderUnavailable("На сайте НГТУ пока нет расписания на выбранный период.")
    return dict(sorted(result.items()))


async def groups() -> list[str]:
    names = await _SNAPSHOT.group_names()
    if names:
        return names
    async def load():
        html = await _SOURCE.fetch("GET", INDEX)
        soup = BeautifulSoup(html, "html.parser")
        names = set()
        for link in soup.select('a[href]'):
            parts = urlsplit(link["href"])
            if parts.path.rstrip("/").endswith("/schedule"):
                name = parse_qs(parts.query).get("group", [""])[0].strip()
                if name:
                    names.add(name)
        if not names:
            raise ProviderUnavailable("НГТУ не вернул список групп. Попробуйте обновить позже.")
        return sorted(names)
    try:
        return await _SOURCE.cached("groups", load, ttl=86400)
    except (TimeoutError, ProviderUnavailable) as error:
        stale = await _SNAPSHOT.group_names(allow_stale=True) if _is_outage(error) else None
        if stale:
            return stale
        raise


async def crawl(log=print) -> dict[str, Any]:
    """Полный обход: каждая группа × каждая опубликованная неделя (для html_sync.py)."""
    async with CrawlClient(direct=True, headers=_HEADERS, concurrency=1, pause=4) as client:
        soup = BeautifulSoup(await client.request("GET", INDEX), "html.parser")
        names = set()
        for link in soup.select("a[href]"):
            parts = urlsplit(link["href"])
            if parts.path.rstrip("/").endswith("/schedule"):
                name = parse_qs(parts.query).get("group", [""])[0].strip()
                if name:
                    names.add(name)
        group_names = sorted(names)
        if not group_names:
            raise ProviderUnavailable("НГТУ не вернул список групп")
        today = _today()
        log(f"НГТУ: групп {len(group_names)}")
        result, failed, week_counts, done = {}, {}, set(), 0

        async def one(name):
            nonlocal done
            try:
                html = await client.request("GET", BASE, params={"group": name})
                weeks, current = _week_links(html)
                dates = _dated(parse(html, today.year), today)
                if not dates:
                    raise ProviderUnavailable("нет таблицы расписания")
                known = date.fromisoformat(min(dates))
                known_monday = known - timedelta(days=known.weekday())
                for week in weeks:
                    if current and week == current:
                        continue
                    expected = known_monday + timedelta(days=7 * (week - current)) if current else None
                    reference = expected or today
                    page = await client.request("GET", BASE, params={"group": name, "week": week})
                    data = _dated(parse(page, reference.year), reference)
                    if expected is not None:
                        # Сайт может проигнорировать номер недели — такие даты не подписываем чужой неделей.
                        data = {iso: items for iso, items in data.items()
                                if date.fromisoformat(iso) - timedelta(days=date.fromisoformat(iso).weekday()) == expected}
                    dates.update(data)
                week_counts.add(len(weeks))
                result[name] = dates
            except Exception as error:      # noqa: BLE001 — сбой одной группы не должен ронять обход
                failed[name] = str(getattr(error, "detail", error))[:120]
            done += 1
            if done % 50 == 0 or done == len(group_names):
                log(f"  {done}/{len(group_names)} групп, страниц {client.pages}, сбоев {len(failed)}")

        await asyncio.gather(*(one(name) for name in group_names))
        return {"groups": result, "failed": failed, "pages": client.pages,
                "weeks": sorted(week_counts), "expected": len(group_names)}
