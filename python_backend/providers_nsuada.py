"""НГУАДИ: official student form, shared per-week cache and bounded fetches."""
from __future__ import annotations
import asyncio
import re
from datetime import date, timedelta
from typing import Any
from bs4 import BeautifulSoup
import httpx  # noqa: F401  (используется CrawlClient)
from provider_support import CrawlClient, Snapshot, Source, ProviderUnavailable, identified_lessons

URL = "https://nsuada.ru/obuchayushchemusya/raspisanie/zanyatiy/"
_SOURCE = Source()
_SNAPSHOT = Snapshot("nsuada")
_HAVE_BS4 = True
_DAY_RE = re.compile(r"([А-Яа-яЁё]+)\s+(\d{1,2})-(\d{1,2})-(\d{4})")
_TIME_RE = re.compile(r"(\d{1,2})[.:](\d{2})\s*[-–]\s*(\d{1,2})[.:](\d{2})")
_KIND = {"л": "Лекция", "пр": "Практика", "лаб": "Лабораторная", "конс": "Консультация"}

def _clean(text: str) -> str:
    return re.sub(r"\s+", " ", (text or "")).replace("\xa0", " ").strip()


_SUBGROUP_RE = re.compile(r"^\s*(\d+)\s*п/гр\.?\s*", re.I)


def _kind_of(block: Any) -> str:
    """Тип занятия — «л.» / «пр.» / «лаб.» в начале блока, до первого предмета."""
    for node in block.children:
        if isinstance(node, str):
            match = re.match(r"^\s*([А-Яа-яЁё]{1,4})\.", node)
            if match and match.group(1).lower() in _KIND:
                return _KIND[match.group(1).lower()]
            if node.strip():
                return ""
        elif getattr(node, "name", None) == "font":
            return ""
    return ""


def _parse_cell(cell: Any) -> list[dict[str, str]]:
    """Ячейка → список пар.

    В одном блоке <small> бывает несколько пар подряд — подгруппы («1 п/гр», «2 п/гр»)
    или одно занятие у разных преподавателей в разных аудиториях:
        пр. <font color="blue">1 п/гр Предмет</font><br>ауд. <b>409</b><br><font color="green">Иванов</font><br>
            <font color="blue">2 п/гр Предмет</font><br>ауд. <b>410</b><br><font color="green">Петров</font>
    Порядок и есть разметка: синий шрифт начинает пару, следующий <b> — её аудитория,
    следующий зелёный шрифт — её преподаватель. Раньше брались первая аудитория и все
    преподаватели сразу, и у второй подгруппы оказывался чужой кабинет.
    """
    out: list[dict[str, str]] = []
    for block in cell.find_all("small") or [cell]:
        kind = _kind_of(block)
        units: list[dict[str, str]] = []
        current = None
        for node in block.children:
            tag = getattr(node, "name", None)
            if tag == "font":
                value = _clean(node.get_text(" ", strip=True))
                if not value:
                    continue
                if (node.get("color") or "").lower() == "green":
                    if current is not None:
                        current["teacher"] = f"{current['teacher']}, {value}" if current["teacher"] else value
                else:
                    current = {"name": value, "type": kind, "room": "", "teacher": ""}
                    units.append(current)
            elif tag == "b" and current is not None:
                room = _clean(node.get_text(" ", strip=True))
                if room and room not in current["room"].split(", "):
                    current["room"] = f"{current['room']}, {room}" if current["room"] else room
        if not units:
            continue
        for unit in units:
            match = _SUBGROUP_RE.match(unit["name"])
            if match:
                unit["name"] = unit["name"][match.end():].strip()
                label = f"{match.group(1)} подгруппа"
                unit["type"] = f"{unit['type']} · {label}" if unit["type"] else label
            if unit["name"] and unit not in out:
                out.append(unit)
    return out


def parse(html: str) -> dict[str, list[dict[str, str]]]:
    """{'yyyy-mm-dd': [пары]} для выбранной группы и недели."""
    result: dict[str, list[dict[str, str]]] = {}
    if not _HAVE_BS4:
        return result
    soup = BeautifulSoup(html, "html.parser")

    for table in soup.find_all("table"):
        rows = table.find_all("tr")
        if len(rows) < 2:
            continue
        header = [_clean(c.get_text(" ", strip=True)) for c in rows[0].find_all(["td", "th"])]
        # Колонки-даты: ищем «Понедельник 7-09-2026» и т.п.
        columns: dict[int, str] = {}
        for index, cell in enumerate(header):
            match = _DAY_RE.search(cell)
            if match:
                day, month, year = int(match.group(2)), int(match.group(3)), int(match.group(4))
                try:
                    columns[index] = date(year, month, day).isoformat()
                except ValueError:
                    continue
        if not columns:
            continue  # не таблица расписания

        for iso in columns.values():
            result.setdefault(iso, [])

        for row in rows[1:]:
            cells = row.find_all(["td", "th"])
            if not cells:
                continue
            times = _TIME_RE.search(_clean(cells[0].get_text(" ", strip=True)))
            if not times:
                continue
            start = f"{int(times.group(1)):02d}:{times.group(2)}"
            end = f"{int(times.group(3)):02d}:{times.group(4)}"
            for index, cell in enumerate(cells):
                iso = columns.get(index)
                if not iso:
                    continue
                for lesson in _parse_cell(cell):
                    lesson["start"], lesson["end"] = start, end
                    if lesson not in result[iso]:
                        result[iso].append(lesson)
        if result:
            break
    return result



async def _form():
    async def load():
        html = await _SOURCE.fetch("GET", URL)
        soup = BeautifulSoup(html, "html.parser")
        def options(name):
            select = soup.find("select", attrs={"name": name})
            if not select:
                return []
            return [_clean(o.get("value", "")) for o in select.find_all("option")
                    if _clean(o.get("value", "")) and not _clean(o.get_text()).lower().startswith("выбер")]
        groups, weeks = options("GROUP"), options("PARA_WEEK")
        if not groups or not weeks:
            raise ProviderUnavailable("НГУАДИ не вернул форму расписания. Попробуйте обновить позже.")
        return {"groups": groups, "weeks": weeks}
    return await _SOURCE.cached("form", load, ttl=1800)


async def _post(data):
    return await _SOURCE.fetch("POST", URL, data=data)


async def _load(group, week):
    async def load():
        html = await _post({"TYP_RASP": "stud", "GROUP": group, "PARA_WEEK": week})
        data = parse(html)
        if not data:
            raise ProviderUnavailable("НГУАДИ не вернул таблицу расписания. Попробуйте обновить позже.")
        return data
    return await _SOURCE.cached(("schedule", group, week), load)


def _from_snapshot(dates: dict[str, list[dict[str, str]]], date_iso: str):
    """Пары дня из снимка; None — дня нет среди опубликованных недель."""
    if date_iso in dates:
        return dates[date_iso]
    wanted = date.fromisoformat(date_iso)
    monday = wanted - timedelta(days=wanted.weekday())
    if wanted.weekday() == 6 and any(date.fromisoformat(d) - timedelta(days=date.fromisoformat(d).weekday()) == monday for d in dates):
        return []
    return None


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
            raise ProviderUnavailable("На сайте НГУАДИ пока нет расписания на выбранную неделю.")
        return _schema_lessons(group, date_iso, items)
    try:
        async with asyncio.timeout(_SOURCE.deadline):
            form = await _form()
            if group not in form["groups"]:
                raise ProviderUnavailable("Группа отсутствует в расписании НГУАДИ. Обновите список групп.")
            # The form offers current/next week numbers, without dates. Fetch
            # the first dated table once and derive the requested week from its
            # actual Monday; never assume another university's parity base.
            first = form["weeks"][0]
            data = await _load(group, first)
            known = date.fromisoformat(min(data))
            known_monday = known - timedelta(days=known.weekday())
            wanted_monday = wanted - timedelta(days=wanted.weekday())
            shift = (wanted_monday - known_monday).days // 7
            if shift:
                target = str(int(first) + shift) if first.isdecimal() else ""
                if target not in form["weeks"]:
                    raise ProviderUnavailable("На сайте НГУАДИ пока нет расписания на выбранную неделю.")
                data = await _load(group, target)
            if date_iso not in data:
                if wanted.weekday() == 6 and any(date.fromisoformat(d) - timedelta(days=date.fromisoformat(d).weekday()) == wanted_monday for d in data):
                    return []
                raise ProviderUnavailable("НГУАДИ не вернул расписание на выбранный день.")
    except (TimeoutError, ProviderUnavailable) as error:
        # Сайт лёг — вчерашний снимок лучше ошибки: расписание уже лежит на диске.
        items = await _stale_day(group, date_iso) if _is_outage(error) else None
        if items is not None:
            return _schema_lessons(group, date_iso, items)
        if isinstance(error, TimeoutError):
            raise ProviderUnavailable("НГУАДИ не ответил вовремя. Попробуйте ещё раз.") from None
        raise
    return _schema_lessons(group, date_iso, data[date_iso])


def _schema_lessons(group: str, date_iso: str, items: list[dict[str, str]]) -> list[dict[str, Any]]:
    return identified_lessons("nsuada", group, date_iso, [{"start": item.get("start", ""), "end": item.get("end", ""),
             "name": item.get("name", ""), "type": item.get("type", ""),
             "teachers": [t.strip() for t in item.get("teacher", "").split(",") if t.strip()],
             "room": item.get("room", "")}
            for item in items])


async def range_lessons(group: str, start_iso: str, end_iso: str) -> dict[str, list[dict[str, Any]]]:
    """Load only offered, actually dated weeks; unreported days stay unknown."""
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
            raise ProviderUnavailable("На сайте НГУАДИ пока нет расписания на выбранный период.")
        return result

    def collect(data, monday):
        for iso, items in data.items():
            day = date.fromisoformat(iso)
            if start <= day <= end and day - timedelta(days=day.weekday()) == monday:
                result[iso] = _schema_lessons(group, iso, items)

    try:
        async with asyncio.timeout(_SOURCE.deadline):
            form = await _form()
            if group not in form["groups"]:
                raise ProviderUnavailable("Группа отсутствует в расписании НГУАДИ. Обновите список групп.")
            first = form["weeks"][0]
            first_data = await _load(group, first)
            known = date.fromisoformat(min(first_data))
            known_monday = known - timedelta(days=known.weekday())
            collect(first_data, known_monday)
            pending = []
            monday = start - timedelta(days=start.weekday())
            final_monday = end - timedelta(days=end.weekday())
            while monday <= final_monday:
                if monday != known_monday:
                    shift = (monday - known_monday).days // 7
                    target = str(int(first) + shift) if first.isdecimal() else ""
                    if target in form["weeks"]:
                        pending.append((monday, target))
                monday += timedelta(days=7)

            async def worker():
                while pending:
                    monday, target = pending.pop(0)
                    try:
                        data = await _load(group, target)
                    except ProviderUnavailable:
                        continue
                    collect(data, monday)

            # Each worker uses Source's shared cache and global network limit.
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
        raise ProviderUnavailable("На сайте НГУАДИ пока нет расписания на выбранный период.")
    return dict(sorted(result.items()))


async def groups() -> list[str]:
    names = await _SNAPSHOT.group_names()
    if names:
        return names
    try:
        return sorted(set((await _form())["groups"]))
    except (TimeoutError, ProviderUnavailable) as error:
        stale = await _SNAPSHOT.group_names(allow_stale=True) if _is_outage(error) else None
        if stale:
            return stale
        raise


_GROUP_RE = re.compile(r"^\s*\d{2}\s*-\s*(\d)\d{2}")


def course_of(name: str) -> int | None:
    """«25-201-1»: 25 — год набора, 201 — группа, первая цифра которой и есть курс (2). Иначе — None."""
    match = _GROUP_RE.match(name or "")
    if not match:
        return None
    course = int(match.group(1))
    return course if 1 <= course <= 6 else None


async def group_details() -> list[dict[str, Any]]:
    """Группы с курсом: сайт НГУАДИ курс отдельно не публикует, он записан в номере группы."""
    return [{"id": name, "name": name, "course": course_of(name)} for name in await groups()]


async def crawl(log=print) -> dict[str, Any]:
    """Полный обход: каждая группа × каждая опубликованная неделя (для html_sync.py)."""
    async with CrawlClient(concurrency=3) as client:
        soup = BeautifulSoup(await client.request("GET", URL), "html.parser")
        def options(name):
            select = soup.find("select", attrs={"name": name})
            return [_clean(o.get("value", "")) for o in select.find_all("option")
                    if _clean(o.get("value", "")) and not _clean(o.get_text()).lower().startswith("выбер")] if select else []
        group_names, weeks = sorted(set(options("GROUP"))), options("PARA_WEEK")
        if not group_names or not weeks:
            raise ProviderUnavailable("НГУАДИ не вернул форму расписания")
        log(f"НГУАДИ: групп {len(group_names)}, недель {weeks}")
        result, failed, done = {}, {}, 0

        async def one(name):
            nonlocal done
            dates: dict[str, list[dict[str, str]]] = {}
            try:
                for week in weeks:
                    data = parse(await client.request("POST", URL, data={"TYP_RASP": "stud", "GROUP": name, "PARA_WEEK": week}))
                    if not data:
                        raise ProviderUnavailable(f"неделя {week}: нет таблицы")
                    dates.update(data)
                result[name] = dates
            except Exception as error:      # noqa: BLE001 — сбой одной группы не должен ронять обход
                failed[name] = str(getattr(error, "detail", error))[:120]
            done += 1
            if done % 20 == 0 or done == len(group_names):
                log(f"  {done}/{len(group_names)} групп, страниц {client.pages}, сбоев {len(failed)}")

        await asyncio.gather(*(one(name) for name in group_names))
        return {"groups": result, "failed": failed, "pages": client.pages, "weeks": weeks, "expected": len(group_names)}
