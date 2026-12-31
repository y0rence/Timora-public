"""НГУЭУ: расписание с https://rasps.nsuem.ru — шаблон на две недели, развёрнутый в даты.

Главная страница перечисляет факультеты и все группы ссылками `/group/<имя>`.
Страница группы — таблица «День · Время · Первая неделя · Вторая неделя» без дат.
Какая неделя идёт сейчас, сайт показывает сам: у её заголовка `class="danger" id='blink'`.
По этой метке ставим точку отсчёта и разворачиваем шаблон на весь семестр.

У многих групп несколько расписаний — вкладки `/group/<имя>/1`, `/2`, `/3`, подписанные
самим сайтом как «9-ИС304.1», «9-ИС304.2»: это подгруппы. Такие группы отдаём
по отдельности под именами сайта, одиночные — под своим именем.

Ячейка пары:
    <div class="mainScheduleInfo">Дисциплина, <a href=".../room/2-111">2-111</a>
        <div class='small text-muted'>Семинар</div></div>
    <div class="ShortScheduleInfo">…</div>
    <div class="Teacher"><a href=".../teacher/Сысенко А.Е.">Сысенко А.Е.</a></div>
"""
from __future__ import annotations
import asyncio
import re
from datetime import date, datetime, timedelta, timezone
from html import unescape
from typing import Any
from urllib.parse import quote, unquote

from provider_support import CrawlClient, Snapshot, Source, ProviderUnavailable, identified_lessons

BASE = "https://rasps.nsuem.ru"
# rasps.nsuem.ru открыт с любого адреса; прямое соединение быстрее и не зависит от прокси.
_SOURCE = Source(direct=True)
_SNAPSHOT = Snapshot("nsuem", max_age=4 * 86400)

_TAG_RE = re.compile(r"<[^>]+>")
_ROW_RE = re.compile(r"<tr[^>]*>(.*?)</tr>", re.S | re.I)
_TIME_CELL_RE = re.compile(r'<td[^>]*id="time_(\d+)_(\d+)_day_(\d)"[^>]*>(.*?)</td>', re.S | re.I)
_EXTEND_RE = re.compile(r"(\d{1,2}:\d{2})\s*-+\s*(\d{1,2}:\d{2})")
_WEEK_HEADER_RE = re.compile(r"<td([^>]*)>\s*<strong>\s*(Первая|Вторая)\s+неделя", re.I)
# Сайт генерирует пары двумя разными путями: часть блоков с class="…", часть с class='…'.
# Ловя только один вид кавычек, парсер терял треть пар (25 из 36 у 9-ИС304).
_LESSON_SPLIT_RE = re.compile(r"<div class=[\"']mainScheduleInfo[\"']>", re.I)
_SHORT_SPLIT_RE = re.compile(r"<div class=[\"']ShortScheduleInfo[\"']", re.I)
_TEACHER_BLOCK_RE = re.compile(r"<div class=[\"']Teacher[\"'][^>]*>(.*?)</div>", re.S | re.I)
_KIND_RE = re.compile(r"<div class=[\"']small text-muted[\"']>(.*?)</div>", re.S | re.I)
_ROOM_LINK_RE = re.compile(r"<a[^>]*href=\"[^\"]*/room/", re.I)
_GROUP_LINK_RE = re.compile(r'<a[^>]*href="/group/([^"/]+)"[^>]*>', re.I)
_SEMESTER_RE = re.compile(r"\(([12])\s*Семестр\)", re.I)
# Сайт дописывает к аудитории недели, в которые идёт пара: «2-106 с 8 по 14 нед.», «2-108 7 нед.».
# Без этого пара разворачивалась на все недели семестра — а идёт она в нескольких.
_WEEK_SPAN_RE = re.compile(r"(?<![\w-])(?:с\s*)?(\d{1,2})\s*(?:по|[-–—])\s*(\d{1,2})\s*нед\.?", re.I)
_WEEK_LIST_RE = re.compile(r"(\d{1,2}(?:\s*,\s*\d{1,2})*)\s*нед\.?", re.I)


def split_weeks(room: str) -> tuple[str, list[int] | None]:
    """«2-106 с 8 по 14 нед.» → («2-106», [8…14]); без пометки недели не ограничены (None)."""
    span = _WEEK_SPAN_RE.search(room)
    if span:
        first, last = int(span.group(1)), int(span.group(2))
        weeks = list(range(min(first, last), max(first, last) + 1))
        room = room[:span.start()] + room[span.end():]
    else:
        listed = _WEEK_LIST_RE.search(room)
        if not listed:
            return re.sub(r"^неизв\.\s+(?=\S)", "", room.strip()), None
        weeks = [int(n) for n in re.findall(r"\d{1,2}", listed.group(1))]
        room = room[:listed.start()] + room[listed.end():]
    room = re.sub(r"\s{2,}", " ", room).strip(" ;,")
    # «неизв. Ид.: 859 1104 7789; код 12345» — онлайн-пара: «неизв.» перед данными подключения лишнее.
    room = re.sub(r"^неизв\.\s+(?=\S)", "", room)
    return room, weeks


def _today() -> date:
    return datetime.now(timezone(timedelta(hours=7))).date()


def _clean(text: str) -> str:
    return re.sub(r"\s+", " ", unescape(_TAG_RE.sub(" ", text or "").replace("&nbsp", " "))).strip()


def _semester_bounds(number: int, today: date) -> tuple[date, date]:
    """Осенний семестр — сентябрь–декабрь, весенний — февраль–июнь текущего учебного года."""
    start_year = today.year if today.month >= 8 else today.year - 1
    if number == 2:
        return date(start_year + 1, 2, 1), date(start_year + 1, 6, 30)
    return date(start_year, 9, 1), date(start_year, 12, 31)


def _lessons_in_cell(cell: str) -> list[dict[str, str]]:
    """Все пары ячейки: у каждой свои дисциплина, аудитория, тип и преподаватель."""
    lessons = []
    for chunk in _LESSON_SPLIT_RE.split(cell)[1:]:
        main = _SHORT_SPLIT_RE.split(chunk, 1)[0]
        kind_match = _KIND_RE.search(main)
        kind = _clean(kind_match.group(1)) if kind_match else ""
        head = main[:kind_match.start()] if kind_match else main
        link = _ROOM_LINK_RE.search(head)
        if link:
            # Аудитория — всё от ссылки до типа занятия: у «неизв.» продолжение «3-Сп.зал»
            # стоит уже после ссылки, и одна ссылка дала бы обрезок.
            name, room = _clean(head[:link.start()]).rstrip(",").strip(), _clean(head[link.start():])
            room, weeks = split_weeks(room)
        else:
            title, *details = re.split(r"<br\s*/?>", head, maxsplit=1, flags=re.I)
            name, title_weeks = split_weeks(_clean(title))
            room, room_weeks = split_weeks(_clean(details[0]) if details else "")
            weeks = room_weeks if room_weeks is not None else title_weeks
            name = name.rstrip(",")
        teacher_block = _TEACHER_BLOCK_RE.search(chunk)
        teachers = []
        if teacher_block:
            content = teacher_block.group(1)
            teachers = [_clean(t) for t in re.findall(r"<a[^>]*>(.*?)</a>", content, re.S | re.I)]
            if not any(teachers):
                teachers = [_clean(content)]
        if name:
            lessons.append({"name": name, "type": kind, "room": room, "weeks": weeks,
                            "teacher": ", ".join(t for t in teachers if t)})
    return lessons


def parse(html: str) -> dict[str, Any]:
    """Шаблон страницы: {'template': {(неделя, день): [пары]}, 'current_week', 'semester'}."""
    current_week = 0
    for attrs, label in _WEEK_HEADER_RE.findall(html):
        if "danger" in attrs or "blink" in attrs:
            current_week = 1 if label.lower().startswith("перв") else 2
    semester = _SEMESTER_RE.search(_clean(html))
    template: dict[tuple[int, int], list[dict[str, str]]] = {}
    for row in _ROW_RE.findall(html):
        time_cell = _TIME_CELL_RE.search(row)
        if not time_cell:
            continue
        weekday = int(time_cell.group(3))
        slot = _EXTEND_RE.search(_clean(time_cell.group(4)))
        if not slot:
            slot_start = f"{int(time_cell.group(1)):02d}:{time_cell.group(2)}"
            slot_end = ""
        else:
            slot_start, slot_end = slot.group(1).zfill(5), slot.group(2).zfill(5)
        # После ячейки времени идут две ячейки недель; в вёрстке бывает лишний </td>,
        # поэтому режем по открывающим тегам, а не по закрывающим.
        weeks = re.split(r"<td\b[^>]*>", row[time_cell.end():])[1:3]
        for week_no, cell in enumerate(weeks, start=1):
            for lesson in _lessons_in_cell(cell):
                lesson["start"], lesson["end"] = slot_start, slot_end
                template.setdefault((week_no, weekday), []).append(lesson)
    return {"template": template, "current_week": current_week,
            "semester": int(semester.group(1)) if semester else None}


def expand(parsed: dict[str, Any], today: date) -> dict[str, list[dict[str, str]]]:
    """Шаблон → даты семестра. Без метки текущей недели даты не выдумываем."""
    if not parsed["current_week"] or not parsed["template"] or parsed["semester"] not in (1, 2):
        return {}
    anchor = today - timedelta(days=today.weekday())
    first, last = _semester_bounds(parsed["semester"], today)
    # Номер учебной недели для пометок «с 8 по 14 нед.»: первая — неделя начала семестра.
    # Сверено с меткой сайта: 14.09.2026 у НГУЭУ «первая» неделя, а от 31.08 это третья, нечётная.
    semester_monday = first - timedelta(days=first.weekday())
    result: dict[str, list[dict[str, str]]] = {}
    day = first
    while day <= last:
        monday = day - timedelta(days=day.weekday())
        same_parity = ((monday - anchor).days // 7) % 2 == 0
        cycle = parsed["current_week"] if same_parity else 3 - parsed["current_week"]
        study_week = (monday - semester_monday).days // 7 + 1
        items = []
        for lesson in parsed["template"].get((cycle, day.weekday()), []):
            if lesson.get("weeks") is not None and study_week not in lesson["weeks"]:
                continue
            items.append({k: v for k, v in lesson.items() if k != "weeks"})
        items.sort(key=lambda x: (x["start"], x["name"]))
        result[day.isoformat()] = items
        day += timedelta(days=1)
    return result


def _variants(html: str, name: str) -> list[int]:
    """Номера вкладок-подгрупп «/group/<имя>/N» на странице группы."""
    found = {int(n) for n in re.findall(r'href="/group/' + re.escape(quote(name)) + r'/(\d+)"', html)}
    found |= {int(n) for n in re.findall(r'href="/group/' + re.escape(name) + r'/(\d+)"', html)}
    return sorted(found)


def _index_names(html: str) -> list[str]:
    names = []
    for raw in _GROUP_LINK_RE.findall(html):
        name = unquote(unescape(raw)).strip()
        if name and name not in names:
            names.append(name)
    return names


def _split_name(group: str) -> tuple[str, int]:
    """«9-ИС304.2» → («9-ИС304», 2); «ПИ51» → («ПИ51», 0)."""
    match = re.fullmatch(r"(.+)\.(\d+)", group)
    return (match.group(1), int(match.group(2))) if match else (group, 0)


def _page_url(base_name: str, variant: int) -> str:
    return f"{BASE}/group/{quote(base_name)}" + (f"/{variant}" if variant else "")


def _is_outage(error) -> bool:
    """Сайт не ответил (таймаут, сеть, прокси) — в отличие от «такой недели нет»."""
    return isinstance(error, TimeoutError) or getattr(error, "source_down", False)


async def _load(group: str) -> dict[str, list[dict[str, str]]]:
    base_name, variant = _split_name(group)

    async def load():
        dates = expand(parse(await _SOURCE.fetch("GET", _page_url(base_name, variant))), _today())
        if not dates:
            raise ProviderUnavailable("На сайте НГУЭУ нет расписания этой группы.")
        return dates
    return await _SOURCE.cached(("schedule", group), load)


def _schema_lessons(group: str, date_iso: str, items: list[dict[str, str]]) -> list[dict[str, Any]]:
    return identified_lessons("nsuem", group, date_iso, [
        {"start": item.get("start", ""), "end": item.get("end", ""),
         "name": item.get("name", ""), "type": item.get("type", ""),
         "teachers": [t.strip() for t in item.get("teacher", "").split(",") if t.strip()],
         "room": item.get("room", "")}
        for item in items])


async def lessons(group: str, date_iso: str) -> list[dict[str, Any]]:
    group = group.strip()
    snapshot = await _SNAPSHOT.dates(group)
    if snapshot is not None:
        items = snapshot.get(date_iso)
        if items is None:
            raise ProviderUnavailable("На сайте НГУЭУ пока нет расписания на выбранный день.")
        return _schema_lessons(group, date_iso, items)
    try:
        async with asyncio.timeout(_SOURCE.deadline):
            data = await _load(group)
            if date_iso not in data:
                raise ProviderUnavailable("На сайте НГУЭУ пока нет расписания на выбранный день.")
    except (TimeoutError, ProviderUnavailable) as error:
        stale = await _SNAPSHOT.dates(group, allow_stale=True) if _is_outage(error) else None
        if stale is not None and date_iso in stale:
            return _schema_lessons(group, date_iso, stale[date_iso])
        if isinstance(error, TimeoutError):
            raise ProviderUnavailable("НГУЭУ не ответил вовремя. Попробуйте ещё раз.") from None
        raise
    return _schema_lessons(group, date_iso, data[date_iso])


async def range_lessons(group: str, start_iso: str, end_iso: str) -> dict[str, list[dict[str, Any]]]:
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
            raise ProviderUnavailable("На сайте НГУЭУ пока нет расписания на выбранный период.")
        return dict(sorted(result.items()))
    try:
        async with asyncio.timeout(_SOURCE.deadline):
            collect(await _load(group))
    except (TimeoutError, ProviderUnavailable) as error:
        if not result and not _is_outage(error):
            raise
    if not result:
        stale = await _SNAPSHOT.dates(group, allow_stale=True)
        if stale is not None:
            collect(stale)
    if not result:
        raise ProviderUnavailable("На сайте НГУЭУ пока нет расписания на выбранный период.")
    return dict(sorted(result.items()))


async def groups() -> list[str]:
    snapshot = await _SNAPSHOT.load(allow_stale=True)
    records = (snapshot or {}).get("groups") or {}
    names = sorted(records)
    today = _today().isoformat()
    if names and (any(today in (record.get("dates") or {}) for record in records.values())
                  or await _SNAPSHOT.load() is snapshot):
        return names
    try:
        async def load():
            found = _index_names(await _SOURCE.fetch("GET", BASE + "/"))
            if not found:
                raise ProviderUnavailable("НГУЭУ не вернул список групп. Попробуйте обновить позже.")
            return sorted(found)
        # Без снимка подгруппы неизвестны: отдаём группы с главной страницы как есть.
        return await _SOURCE.cached("index", load, ttl=86400)
    except (TimeoutError, ProviderUnavailable) as error:
        if names and _is_outage(error):
            return names
        raise


async def crawl(log=print) -> dict[str, Any]:
    """Полный обход: каждая группа и каждая её подгруппа (для html_sync.py).

    Группы без расписания на сайте в снимок не попадают — в списке выбора им не место.
    """
    async with CrawlClient(concurrency=2, direct=True, pause=0.4) as client:
        names = _index_names(await client.request("GET", BASE + "/"))
        if not names:
            raise ProviderUnavailable("НГУЭУ не вернул список групп")
        today = _today()
        log(f"НГУЭУ: групп на главной {len(names)}")
        result, failed, done, empty = {}, {}, 0, 0

        async def one(name: str):
            nonlocal done, empty
            try:
                first_page = await client.request("GET", _page_url(name, 0))
                variants = _variants(first_page, name)
                if len(variants) <= 1:
                    pages = {0: first_page}
                else:
                    pages = {}
                    for number in variants:
                        try:
                            pages[number] = await client.request("GET", _page_url(name, number))
                        except ProviderUnavailable as error:
                            failed[f"{name}.{number}"] = str(getattr(error, "detail", error))[:120]
                for number, html in pages.items():
                    dates = expand(parse(html), today)
                    if not dates or not any(dates.values()):
                        empty += 1
                        continue
                    result[f"{name}.{number}" if number else name] = dates
            except Exception as error:      # noqa: BLE001 — сбой одной группы не должен ронять обход
                failed[name] = str(getattr(error, "detail", error))[:120]
            done += 1
            if done % 50 == 0 or done == len(names):
                log(f"  {done}/{len(names)} групп, страниц {client.pages}, сбоев {len(failed)}, пустых {empty}")

        await asyncio.gather(*(one(name) for name in names))
        log(f"НГУЭУ: расписаний с парами {len(result)}, пустых страниц {empty}")
        # expected — группы главной страницы (одна даёт несколько расписаний по номерам): доля сбоев считается от них.
        return {"groups": result, "failed": failed, "pages": client.pages, "weeks": [2],
                "expected": len(names), "unit": "групп главной страницы"}
