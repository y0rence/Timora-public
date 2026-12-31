"""КузГТУ: расписание группы — одна страница на девять недель с настоящими датами.

Сайт отдаёт экспорт из Word 97 в windows-1251 (заголовок ответа объявляет
кодировку, поэтому декодировать вручную не нужно). У каждой группы своя страница
`<Группа>.html`, внутри — по таблице на неделю: строка «Время» задаёт пары по
колонкам, дальше строки дней вида «Пнд,31 августа».

Ячейка одной пары:

    л.Математика <BR>Прейс Е.В. 1435 <BR>

и два вида подгрупп, у каждой своя аудитория и свой преподаватель:

    лаб.Маркшейдерия- 1 п/г <BR>Латагуз М.М. 1404 <BR>
    Математическая обработка результатов- 2 п/г <BR>Бахаева С.П. 1409 <BR>

    лаб.Иностранный язык <BR>1 п/г Седых Д.В. 0406 <BR>2 п/г Рожнева Е.М. 0314 <BR>
"""
from __future__ import annotations
import asyncio
import re
from datetime import date, datetime, timedelta, timezone
from html import unescape
from typing import Any
from urllib.parse import quote, urljoin

from provider_support import CrawlClient, Snapshot, Source, ProviderUnavailable, identified_lessons

BASE = "https://kuzstu.ru/web-content/sitecontent/studentu/raspisanie/"
INDEX = BASE + "raspisan.html"
# Прямое соединение: kuzstu.ru открыт с любого адреса, а ЧЕРЕЗ ПРОКСИ не отвечает совсем
# (проверено — таймаут 20 с против 0.7 с напрямую). В реестре у вуза needs_proxy=False.
_SOURCE = Source(direct=True)
# Обход раз в двое суток (с 06.10.2026, было раз в неделю) — снимок годен трое суток:
# период плюс запас на один неудачный обход. Когда сайт не отвечает, отдаётся и более старый.
_SNAPSHOT = Snapshot("kuzstu", max_age=3 * 86400)

_MONTHS = {"января": 1, "февраля": 2, "марта": 3, "апреля": 4, "мая": 5, "июня": 6,
           "июля": 7, "августа": 8, "сентября": 9, "октября": 10, "ноября": 11, "декабря": 12}
# Word 97 закрывает комментарии как «--!>», а внутри них лежат лишние колонки таблицы.
_COMMENT_RE = re.compile(r"<!--.*?--!?>", re.S)
_TABLE_RE = re.compile(r"<TABLE[^>]*>(.*?)</TABLE>", re.S | re.I)
_ROW_RE = re.compile(r"<TR[^>]*>(.*?)(?=<TR[^>]*>|</TABLE>|$)", re.S | re.I)
_CELL_RE = re.compile(r"<T[DH][^>]*>(.*?)(?=<T[DH][^>]*>|</TR>|$)", re.S | re.I)
_BR_RE = re.compile(r"<BR\s*/?>", re.I)
_TAG_RE = re.compile(r"<[^>]+>")
_DAY_RE = re.compile(r"^(?:Пнд|Втр|Срд|Чтв|Птн|Сбт|Вск)\s*,\s*(\d{1,2})\s+([А-Яа-яЁё]+)", re.I)
_TIME_RE = re.compile(r"(\d{1,2}:\d{2})\s*[-–]\s*(\d{1,2}:\d{2})")
# Тип пары сайт пишет вольно: «л.», «лек.», «пр.», «лаб.», «уч.пр.», а иногда без точки —
# «ЛабКомпьютерная графика», «КППрограммные средства». Формы без точки берём только перед
# заглавной буквой, иначе «л» съело бы первую букву у «Логики». re.I здесь нельзя: он
# сделал бы заглавную в проверке впереди бессмысленной.
_TYPE_RE = re.compile(r"^([Уу]ч\.\s*пр\.|[Лл]аб\.|[Лл]ек\.|[Пп]р\.|[Лл]\.|[Лл]аб(?=[А-ЯЁ])|КП(?=[А-ЯЁ]))\s*")
_TYPES = {"уч.пр.": "Учебная практика", "лаб.": "Лабораторная", "лаб": "Лабораторная",
          "лек.": "Лекция", "пр.": "Практика", "л.": "Лекция", "кп": "Курсовой проект"}
# «Латагуз М.М.» — фамилия и инициалы; по ней отделяем преподавателя от аудитории.
# Двойные фамилии пишут и с заглавной после дефиса («Горбачева-Стрельникова М.М.»):
# без этого преподаватель утекал в поле аудитории.
_TEACHER_RE = re.compile(r"^([А-ЯЁ][а-яё]+(?:-[А-ЯЁа-яё][а-яё]+)*(?:\s+[А-ЯЁ]\.\s*){1,2}[А-ЯЁ]?\.?)\s*")
_SUBGROUP_RE = re.compile(r"[-–]?\s*(\d)\s*п\s*/\s*г\.?\s*", re.I)
_GROUP_RE = re.compile(r"^[А-ЯЁа-яё]{2,10}-\d{3}$")
_BLOCK_STREAK = 10          # столько подряд упавших страниц — значит нас заблокировали


def _today() -> date:
    return datetime.now(timezone(timedelta(hours=7))).date()


def _clean(text: str) -> str:
    return re.sub(r"\s+", " ", unescape(_TAG_RE.sub("", text or ""))).strip()


def _cell_lines(cell: str) -> list[str]:
    return [line for line in (_clean(part) for part in _BR_RE.split(cell)) if line]


def _detail(line: str) -> tuple[str, str, str]:
    """Строка «1 п/г Седых Д.В. 0406» → (подгруппа, преподаватель, аудитория).

    Аудитория бывает и словом: «2 лекционная», «Актовый зал», «пл. Волкова».
    Если преподаватель не распознан, вся строка — место проведения.
    """
    subgroup = ""
    match = _SUBGROUP_RE.match(line)
    if match:
        subgroup, line = match.group(1), line[match.end():]
    teacher = _TEACHER_RE.match(line)
    if not teacher:
        return subgroup, "", line.strip()
    return subgroup, teacher.group(1).strip(), line[teacher.end():].strip()


def _lesson(name: str, kind: str, teacher: str, room: str, subgroup: str) -> dict[str, str]:
    return {"name": name, "teacher": teacher, "room": room,
            "type": f"{kind} · {subgroup} подгруппа".strip(" ·") if subgroup else kind}


def _parse_cell(cell: str) -> list[dict[str, str]]:
    """Пары из одной ячейки: строки идут как «дисциплина», затем «преподаватель аудитория».

    Подгруппы записаны двумя способами — отдельной дисциплиной на каждую
    («…- 2 п/г») либо двумя строками-деталями под одной дисциплиной
    («1 п/г Седых Д.В. 0406»). В обоих у каждой подгруппы СВОЯ аудитория,
    поэтому деталь всегда привязывается к своей паре, а не к первой в ячейке.
    """
    lessons: list[dict[str, str]] = []
    kind, name, name_subgroup, awaiting = "", "", "", False
    for line in _cell_lines(cell):
        prefix = _TYPE_RE.match(line)
        if prefix:
            kind = _TYPES.get(re.sub(r"\s+", "", prefix.group(1)).lower(), "")
            line = line[prefix.end():]
        subgroup, teacher, room = _detail(line)
        if not prefix and name and (awaiting or teacher or subgroup):
            lessons.append(_lesson(name, kind, teacher, room, subgroup or name_subgroup))
            awaiting = False
            continue
        marker = _SUBGROUP_RE.search(line)
        name = _SUBGROUP_RE.sub("", line).strip(" -–") or name
        name_subgroup = marker.group(1) if marker else ""
        awaiting = True
    if awaiting and name:      # дисциплина без строки преподавателя — пара всё равно есть
        lessons.append(_lesson(name, kind, "", "", name_subgroup))
    return lessons


def parse(html: str) -> dict[str, list[dict[str, str]]]:
    """{'--mm-dd': [пары]} одной группы: год на странице не указан, его ставит _dated."""
    result: dict[str, list[dict[str, str]]] = {}
    for table in _TABLE_RE.findall(_COMMENT_RE.sub("", html)):
        rows = [_CELL_RE.findall(row) for row in _ROW_RE.findall(table)]
        times: dict[int, tuple[str, str]] = {}
        for cells in rows:
            if cells and _clean(cells[0]).lower().startswith("время"):
                for index, cell in enumerate(cells[1:], start=1):
                    slot = _TIME_RE.search(_clean(cell))
                    if slot:
                        times[index] = (slot.group(1), slot.group(2))
                break
        if not times:
            continue
        for cells in rows:
            if not cells:
                continue
            day = _DAY_RE.match(_clean(cells[0]))
            if not day:
                continue
            month = _MONTHS.get(day.group(2).lower())
            if not month:
                continue
            key = f"--{month:02d}-{int(day.group(1)):02d}"
            items = result.setdefault(key, [])
            for index, cell in enumerate(cells[1:], start=1):
                if index not in times:
                    continue
                for lesson in _parse_cell(cell):
                    lesson["start"], lesson["end"] = times[index]
                    items.append(lesson)
            items.sort(key=lambda x: (x.get("start", ""), x.get("name", "")))
    return result


def _dated(data: dict[str, list[dict[str, str]]], reference: date) -> dict[str, list[dict[str, str]]]:
    """На странице только день и месяц: берём год, ближайший к сегодняшнему дню."""
    dated = {}
    for key, items in data.items():
        month, day = int(key[2:4]), int(key[5:7])
        candidates = []
        for year in (reference.year - 1, reference.year, reference.year + 1):
            try:
                candidates.append(date(year, month, day))
            except ValueError:
                pass
        if candidates:
            dated[min(candidates, key=lambda d: abs((d - reference).days)).isoformat()] = items
    return dated


def _from_snapshot(dates, date_iso):
    """Пары дня из снимка; None — дня нет среди опубликованных недель."""
    if date_iso in dates:
        return dates[date_iso]
    return None


def _is_outage(error) -> bool:
    """Сайт не ответил (таймаут, сеть, прокси) — в отличие от «такой недели нет»."""
    return isinstance(error, TimeoutError) or getattr(error, "source_down", False)


def _page_url(href: str) -> str:
    # Сохраняем уже закодированные байты имени файла.
    path = re.sub(r"%(?![0-9a-fA-F]{2})", "%25", href)
    return urljoin(BASE, quote(path, safe="/%"))


def _index_names(html: str) -> dict[str, str]:
    """{группа: файл} с оглавления. Подпись ссылки бывает точнее имени файла."""
    found: dict[str, str] = {}
    for href, text in re.findall(r'<A[^>]*HREF="([^"]+\.html?)"[^>]*>(.*?)</A>', html, re.S | re.I):
        name = _clean(text) or href.rsplit(".", 1)[0]
        if _GROUP_RE.match(name):
            found.setdefault(name, href)
    return found


async def _index() -> dict[str, str]:
    async def load():
        found = _index_names(await _SOURCE.fetch("GET", INDEX))
        if not found:
            raise ProviderUnavailable("КузГТУ не вернул список групп. Попробуйте обновить позже.")
        return found
    return await _SOURCE.cached("index", load, ttl=86400)


async def _load(group: str) -> dict[str, list[dict[str, str]]]:
    async def load():
        index = await _index()
        href = index.get(group)
        if href is None:
            raise ProviderUnavailable("Группа отсутствует в расписании КузГТУ. Обновите список групп.")
        dated = _dated(parse(await _SOURCE.fetch("GET", _page_url(href))), _today())
        if not dated:
            raise ProviderUnavailable("КузГТУ не вернул таблицу расписания. Попробуйте обновить позже.")
        return dated
    return await _SOURCE.cached(("schedule", group), load)


def _schema_lessons(group: str, date_iso: str, items: list[dict[str, str]]) -> list[dict[str, Any]]:
    return identified_lessons("kuzstu", group, date_iso, [
        {"start": item.get("start", ""), "end": item.get("end", ""),
         "name": item.get("name", ""), "type": item.get("type", ""),
         "teachers": [item["teacher"]] if item.get("teacher") else [], "room": item.get("room", "")}
        for item in items])


async def lessons(group: str, date_iso: str) -> list[dict[str, Any]]:
    group = group.strip()
    snapshot = await _SNAPSHOT.dates(group)
    if snapshot is not None:
        items = _from_snapshot(snapshot, date_iso)
        if items is None:
            raise ProviderUnavailable("На сайте КузГТУ пока нет расписания на выбранный день.")
        return _schema_lessons(group, date_iso, items)
    try:
        async with asyncio.timeout(_SOURCE.deadline):
            data = await _load(group)
            if date_iso not in data:
                raise ProviderUnavailable("На сайте КузГТУ пока нет расписания на выбранный день.")
    except (TimeoutError, ProviderUnavailable) as error:
        # Сайт лёг — вчерашний снимок лучше ошибки: расписание уже лежит на диске.
        stale = await _SNAPSHOT.dates(group, allow_stale=True) if _is_outage(error) else None
        items = None if stale is None else _from_snapshot(stale, date_iso)
        if items is not None:
            return _schema_lessons(group, date_iso, items)
        if isinstance(error, TimeoutError):
            raise ProviderUnavailable("КузГТУ не ответил вовремя. Попробуйте ещё раз.") from None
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
            raise ProviderUnavailable("На сайте КузГТУ пока нет расписания на выбранный период.")
        return dict(sorted(result.items()))
    try:
        async with asyncio.timeout(_SOURCE.deadline):
            collect(await _load(group))
    except (TimeoutError, ProviderUnavailable) as error:
        if not result and not _is_outage(error):
            raise
    if not result:
        # Сайт недоступен: отдаём период из протухшего снимка, а не пустую ошибку.
        stale = await _SNAPSHOT.dates(group, allow_stale=True)
        if stale is not None:
            collect(stale)
    if not result:
        raise ProviderUnavailable("На сайте КузГТУ пока нет расписания на выбранный период.")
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
    """Полный обход: страница каждой группы (для html_sync.py). Одна страница — девять недель."""
    # Вежливо и медленно: сайт блокирует адрес примерно после 150 быстрых запросов подряд
    # (проверено дважды — обход вставал ровно на 150/363, и с прокси, и напрямую; после
    # блокировки с того же адреса не отвечал и обычный curl, а с другого сайт работал).
    # Один поток с паузой ≈ 50 запросов в минуту: все группы за ~8 минут, ночью не жалко.
    async with CrawlClient(concurrency=1, direct=True, pause=1.2) as client:
        index = _index_names(await client.request("GET", INDEX))
        if not index:
            raise ProviderUnavailable("КузГТУ не вернул список групп")
        today = _today()
        log(f"КузГТУ: групп {len(index)}")
        result, failed, done, streak = {}, {}, 0, 0

        async def one(name: str, href: str):
            nonlocal done, streak
            if streak >= _BLOCK_STREAK:
                # Подряд отвалилось слишком много страниц — это блокировка, а не сбой одной
                # группы. Дальше стучаться бессмысленно и невежливо: снимок всё равно не
                # заменится (html_sync требует почти полный обход), пробуем следующей ночью.
                failed[name] = "пропущено: сайт перестал отвечать"
            else:
                try:
                    dates = _dated(parse(await client.request("GET", _page_url(href))), today)
                    if not dates:
                        raise ProviderUnavailable("нет таблицы расписания")
                    result[name] = dates
                    streak = 0
                except Exception as error:  # noqa: BLE001 — сбой одной группы не должен ронять обход
                    failed[name] = str(getattr(error, "detail", error))[:120]
                    streak += 1
            done += 1
            if done % 50 == 0 or done == len(index):
                log(f"  {done}/{len(index)} групп, страниц {client.pages}, сбоев {len(failed)}")

        await asyncio.gather(*(one(name, href) for name, href in sorted(index.items())))
        weeks = sorted({len(dates) // 7 for dates in result.values()}) if result else []
        return {"groups": result, "failed": failed, "pages": client.pages,
                "weeks": weeks, "expected": len(index)}
