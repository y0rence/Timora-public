"""НГАУ (ныне «Университет биотехнологий»): расписание из Excel-файлов edubiotech.ru.

На https://edubiotech.ru/student/timetable/ лежат ссылки `https://edubiotech.ru/file/<id>` —
старый .xls, по файлу на институт/курс, по листу на группу или пару групп («1101,1102»).
Обновляется раз в неделю целиком (html_sync.py): живого пути нет — файлы по 5–7 МБ.

Лист — сводная таблица, а не список пар:

    строка 0   «Расписание учебных занятий с 01.09.26 по 19.12.26»   ← границы семестра
    шапка      Прим | Дисциплины | часы | н/ч | Понедельник (пары 1–6) | … | Суббота | Преподаватель
    на предмет четыре строки:
      «н»  аудитории нечётной недели в клетках день×пара, имя дисциплины, преподаватели
           коды под аудиториями: чья это пара
      «ч»  аудитории чётной недели; в колонке дисциплины — сроки «л.с 01.09 по 28.11. пр.с 07.09 по 19.12.»
           коды под аудиториями

Коды: «Л» — лекция всему потоку; «5» — практика группы, номер которой кончается на 5
(1105); «5А»/«5Б» — её подгруппы; «А|Б» — обе подгруппы (физкультура). Через «|» в одной
клетке стоят параллельные пары, и аудитории, и коды — по порядку. «03.09 Н-130» — разовая
пара только в этот день. У физкультуры на части листов аудитория («СПЗ») и код («А|Б»)
стоят в строках наоборот — узнаём по виду значения.

Чётность: неделя, в которую попадает начало семестра, — нечётная. Проверено на самих
данных: разовые «03.09» и «04.09» стоят в строках «н» ровно в четверг и пятницу.
Листы, чей период уже закончился (в файлах попадаются листы 2024 года), пропускаются.
"""
from __future__ import annotations
import asyncio
import re
from datetime import date, datetime, timedelta, timezone
from itertools import zip_longest
from typing import Any

from provider_support import CrawlClient, Snapshot, ProviderUnavailable, identified_lessons

BASE = "https://edubiotech.ru"
INDEX = BASE + "/student/timetable/"
# «Новое время» из графика звонков: https://edubiotech.ru/sveden/common/
BELLS = {1: ("09:00", "10:30"), 2: ("10:40", "12:10"), 3: ("12:50", "14:20"), 4: ("14:30", "16:00"),
         5: ("16:10", "17:40"), 6: ("17:45", "19:15"), 7: ("19:20", "20:50")}
_SNAPSHOT = Snapshot("ngau", max_age=8 * 86400)      # обход раз в неделю — снимок годен восемь дней
_WEEKDAYS = ["понедельник", "вторник", "среда", "четверг", "пятница", "суббота"]
_PERIOD_RE = re.compile(r"с\s*(\d{1,2})\.(\d{1,2})\.(\d{2,4})\s*по\s*(\d{1,2})\.(\d{1,2})\.(\d{2,4})", re.I)
_RANGE_RE = {kind: re.compile(prefix + r"\.?\s*с\s*(\d{1,2})\.(\d{1,2})\.?\s*по\s*(\d{1,2})\.(\d{1,2})", re.I)
             for kind, prefix in (("lecture", r"(?<![а-яё])л"), ("practice", r"(?<![а-яё])пр"))}
_ONE_OFF_RE = re.compile(r"^(\d{1,2})\.(\d{1,2})\.?\s+(.+)$")
_GROUP_CODE_RE = re.compile(r"^(\d{1,2})([АБAB]{0,2})$")
_SUBGROUPS_RE = re.compile(r"^[АБAB](\|[АБAB])*$")
_MULTI_CODE_RE = re.compile(r"^\d{1,2}([,.]\d{1,2})+$")      # «1,2,3» — практика у нескольких групп сразу
_ROOM_LIKE_RE = re.compile(r"^([А-ЯЁA-Z]{1,3}-?\d{1,4}[А-ЯЁа-яё]?|СПЗ|[А-ЯЁ]{2,4}\d{0,3})$")
_NAME_RE = re.compile(r"([А-ЯЁ][А-ЯЁа-яё-]{2,})\s*([А-ЯЁ])\.\s*([А-ЯЁ])\.?")
_FILE_RE = re.compile(r"file/(\d+)")


def _today() -> date:
    return datetime.now(timezone(timedelta(hours=7))).date()


def _year(raw: str) -> int:
    value = int(raw)
    return value + 2000 if value < 100 else value


def _is_code(token: str) -> bool:
    token = token.strip().upper()
    return (token == "Л" or bool(_GROUP_CODE_RE.match(token)) or bool(_SUBGROUPS_RE.match(token))
            or bool(_MULTI_CODE_RE.match(token)))


def _is_room(token: str) -> bool:
    token = token.strip()
    return bool(_ONE_OFF_RE.match(token)) or (bool(_ROOM_LIKE_RE.match(token.upper())) and not _is_code(token))


def _parts(value: str) -> list[str]:
    """Параллельные пары клетки через «|». «А|Б» — один код (обе подгруппы), его не режем."""
    return [value] if _SUBGROUPS_RE.match(value.strip().upper()) else value.split("|")


def _is_ranges(text: str) -> bool:
    return any(pattern.search(text) for pattern in _RANGE_RE.values())


def _titled(surname: str) -> str:
    return "-".join(part[:1].upper() + part[1:].lower() for part in surname.split("-"))


def teachers_by_code(text: str) -> dict[str, list[str]]:
    """Свободный текст преподавателей → {'lecture': [...], 'practice': [...], '5А': [...]}.

    «л.КОНОВАЛОВ А.В. ПР ПАСТУХОВА А.В.» — лекции и практики по отдельности;
    «Л ПО.МИТИНА Л.А. 1АБ ,2А ПР. АЛЕШКЕВИЧ М.Г.2Б» — после фамилии стоят подгруппы.
    Без пометок все названные ведут всё.
    """
    result: dict[str, list[str]] = {"lecture": [], "practice": []}
    if not text:
        return result
    marker = re.search(r"(?<![А-ЯЁа-яё])ПР\.?(?![А-ЯЁа-яё])", text, re.I)
    names = list(_NAME_RE.finditer(text))
    for index, match in enumerate(names):
        name = f"{_titled(match.group(1))} {match.group(2)}.{match.group(3)}."
        tail_end = names[index + 1].start() if index + 1 < len(names) else len(text)
        tail = text[match.end():tail_end]
        if marker and marker.start() < tail_end and marker.start() >= match.end():
            tail = text[match.end():marker.start()]
        codes = []
        for number, letters in re.findall(r"(\d{1,2})\s*([АБ]{1,2})", tail):
            codes += [f"{number}{letter}" for letter in letters]
        for code in codes:
            result.setdefault(code, []).append(name)
        side = "practice" if marker and match.start() > marker.start() else ("lecture" if marker else None)
        for key in ([side] if side else ["lecture", "practice"]):
            if name not in result[key]:
                result[key].append(name)
    return result


_RANGE_NAME_RE = re.compile(r"(?<!\d)(\d{4})\s*[-–—]\s*(\d{4})(?!\d)")


def _expand_range(match: re.Match) -> str:
    """«6101-6106» → «6101,6102,…,6106». «6401-6105» (опечатка вуза: второй номер с чужим началом) — это 6401–6405."""
    first, last = match.group(1), match.group(2)
    low, high = int(first[2:]), int(last[2:])
    if first[:2] != last[:2] and not (0 < low <= high <= 30):
        return match.group(0)
    if not 0 < low <= high or high - low > 30:
        return match.group(0)
    return ",".join(first[:2] + f"{n:02d}" for n in range(low, high + 1))


def sheet_groups(sheet_name: str) -> tuple[list[str], bool]:
    """Группы из названия листа: «1101,1102» → 1101, 1102; «8101,02,03» → 8101, 8102, 8103 (хвосты без
    первых двух цифр); «1122л» → 1122. Второе значение — в названии повтор («1201,1201»: опечатка вуза)."""
    sheet_name = _RANGE_NAME_RE.sub(_expand_range, sheet_name)
    groups: list[str] = []
    repeated = False
    previous_end = 0
    for match in re.finditer(r"(?<!\d)(\d{4}|\d{2})(?!\d)", sheet_name):
        token = match.group(1)
        if len(token) == 4:
            group = token
        elif groups and re.fullmatch(r"\s*[,и&/]\s*", sheet_name[previous_end:match.start()]):
            group = groups[-1][:2] + token
        else:
            continue
        previous_end = match.end()
        if group in groups:
            repeated = True
        else:
            groups.append(group)
    return groups, repeated


def _grid_lookup(rows: list[list[str]], r: int, c: int) -> str:
    return rows[r][c].strip() if 0 <= r < len(rows) and 0 <= c < len(rows[r]) else ""


def sheet_lessons(rows: list[list[str]], sheet_name: str, today: date) -> tuple[dict, dict]:
    """Один лист → ({группа: {дата: [пары]}}, статистика). rows — клетки листа строками."""
    stats: dict[str, Any] = {"skipped": "", "unknown_codes": {}, "lessons": 0}
    title = " ".join(_grid_lookup(rows, r, 0) for r in range(3))
    period = _PERIOD_RE.search(title)
    if not period:
        stats["skipped"] = "нет периода в заголовке"
        return {}, stats
    try:
        start = date(_year(period.group(3)), int(period.group(2)), int(period.group(1)))
        end = date(_year(period.group(6)), int(period.group(5)), int(period.group(4)))
    except ValueError:
        stats["skipped"] = "битый период в заголовке"
        return {}, stats
    if end < today - timedelta(days=7):
        stats["skipped"] = f"лист устарел: {start:%d.%m.%Y}–{end:%d.%m.%Y}"
        return {}, stats
    # Группы — ТОЛЬКО из названия листа. В файлах есть листы «выписки» с другой версией
    # расписания той же группы (у 1110 период до 26.12 и 28 расходящихся пар): взяв номер
    # из их заголовка, подмешали бы группе чужие пары. Лист группы — единственный источник.
    groups, repeated = sheet_groups(sheet_name)
    if not groups:
        stats["skipped"] = "в названии листа нет номера группы (выписки, черновик)"
        return {}, stats

    header = next((r for r, row in enumerate(rows[:12])
                   if any(cell.strip().lower() == "понедельник" for cell in row)), None)
    if header is None:
        stats["skipped"] = "нет шапки с днями"
        return {}, stats
    starts = {c: _WEEKDAYS.index(cell.strip().lower()) for c, cell in enumerate(rows[header])
              if cell.strip().lower() in _WEEKDAYS}
    teacher_col = next((c for c, cell in enumerate(rows[header]) if cell.strip().lower().startswith("преподават")), None)
    slots: dict[int, tuple[int, int]] = {}
    weekday = None
    for c in range(len(rows[header + 1]) if header + 1 < len(rows) else 0):
        if c in starts:
            weekday = starts[c]
        number = _grid_lookup(rows, header + 1, c)
        if weekday is not None and re.fullmatch(r"\d", number) and int(number) in BELLS:
            slots[c] = (weekday, int(number))

    anchor = start - timedelta(days=start.weekday())     # неделя начала семестра — нечётная
    entries = []
    block: dict[str, Any] = {}
    r = header + 2
    while r < len(rows):
        parity = _grid_lookup(rows, r, 3).lower()
        if parity not in ("н", "ч"):
            r += 1
            continue
        own_name = _grid_lookup(rows, r, 1)
        # Новый предмет начинается строкой «н» — или строкой «ч» со своим названием
        # (а не со сроками «л.с … по …»): иначе предмет получил бы имя предыдущего.
        if parity == "н" or not block or (own_name and not _is_ranges(own_name)):
            name = own_name if parity == "н" or not _is_ranges(own_name) else ""
            ranges_text = _grid_lookup(rows, r + 2, 1) if parity == "н" and _grid_lookup(rows, r + 2, 3).lower() == "ч" \
                else (own_name if _is_ranges(own_name) else "")
            block = {"name": re.sub(r"\s+", " ", name).strip(),
                     "teachers": teachers_by_code(_grid_lookup(rows, r, teacher_col) if teacher_col is not None else ""),
                     "ranges": {}}
            for kind, pattern in _RANGE_RE.items():
                found = pattern.search(ranges_text)
                if found:
                    first = _clamp(start, int(found.group(2)), int(found.group(1)))
                    last = _clamp(start, int(found.group(4)), int(found.group(3)))
                    block["ranges"][kind] = (first, last)
        for c, (day_index, pair) in slots.items():
            upper, lower = _grid_lookup(rows, r, c), _grid_lookup(rows, r + 1, c)
            if not upper and not lower:
                continue
            for room, code in zip_longest(_parts(upper), _parts(lower), fillvalue=""):
                room, code = room.strip(), code.strip()
                if _is_code(room) and (_is_room(code) or not code):
                    room, code = code, room      # физкультура на части листов: строки наоборот
                if not room and not code:
                    continue
                entries.append((parity, day_index, pair, room, code.upper(), block))
        r += 2

    if repeated:
        # «1201,1201»: вторая группа названа опечаткой. Её выдают коды в клетках («2», «2А»): берём
        # недостающие номера с теми же первыми двумя цифрами, что у группы листа.
        for entry in entries:
            match = _GROUP_CODE_RE.match(entry[4])
            if match and len(groups) < 4 and not any(int(g) % 100 == int(match.group(1)) for g in groups):
                groups.append(groups[0][:2] + f"{int(match.group(1)):02d}")
    result: dict[str, dict[str, list[dict[str, str]]]] = {group: {} for group in groups}
    day = start
    while day <= end:
        for group in groups:
            result[group].setdefault(day.isoformat(), [])
        day += timedelta(days=1)

    for parity, day_index, pair, room, code, block in entries:
        one_off = _ONE_OFF_RE.match(room)
        dates: list[date]
        if one_off:
            try:
                dates = [_clamp(start, int(one_off.group(2)), int(one_off.group(1)))]
            except ValueError:
                continue
            room = one_off.group(3).strip()
        else:
            dates = []
        if code == "Л":
            kind, targets, subgroup = "lecture", list(groups), ""
        elif _SUBGROUPS_RE.match(code):
            kind, targets, subgroup = "practice", list(groups), ""
        elif _MULTI_CODE_RE.match(code):
            numbers = {int(n) for n in re.split(r"[,.]", code)}
            kind, subgroup = "practice", ""
            targets = [g for g in groups if int(g) % 100 in numbers]
            if not targets:
                stats["unknown_codes"][code] = stats["unknown_codes"].get(code, 0) + 1
                continue
        else:
            match = _GROUP_CODE_RE.match(code)
            if not match:
                stats["unknown_codes"][code] = stats["unknown_codes"].get(code, 0) + 1
                continue
            targets = [g for g in groups if int(g) % 100 == int(match.group(1))]
            if not targets:
                stats["unknown_codes"][code] = stats["unknown_codes"].get(code, 0) + 1
                continue
            kind, subgroup = "practice", match.group(2).replace("A", "А").replace("B", "Б")
        first, last = block["ranges"].get(kind, (start, end))
        if not dates:
            week = anchor
            while week <= end:
                current = week + timedelta(days=day_index)
                week_parity = "н" if ((week - anchor).days // 7) % 2 == 0 else "ч"
                if week_parity == parity and max(start, first) <= current <= min(end, last):
                    dates.append(current)
                week += timedelta(days=7)
        teachers = block["teachers"].get(code) or block["teachers"][kind]
        lesson = {"start": BELLS[pair][0], "end": BELLS[pair][1], "name": block["name"],
                  "type": ("Лекция" if kind == "lecture" else "Практика")
                          + (f" · подгруппа {subgroup}" if subgroup else ""),
                  "teacher": ", ".join(teachers), "room": room}
        for current in dates:
            if not start <= current <= end:
                continue
            for group in targets:
                items = result[group].setdefault(current.isoformat(), [])
                if lesson not in items:
                    items.append(dict(lesson))
                    stats["lessons"] += 1
    for dates in result.values():
        for items in dates.values():
            items.sort(key=lambda x: (x["start"], x["type"], x["room"]))
    return result, stats


def _clamp(start: date, month: int, day: int) -> date:
    """«28.11» без года: год семестра, а для январских дат осеннего семестра — следующий."""
    year = start.year + 1 if month < start.month - 6 else start.year
    return date(year, month, day)


def workbook_lessons(content: bytes, today: date) -> tuple[dict, list]:
    import xlrd    # только для обхода: живого пути у НГАУ нет
    book = xlrd.open_workbook(file_contents=content)
    merged: dict[str, dict[str, list[dict[str, str]]]] = {}
    reports = []
    for sheet in book.sheets():
        rows = []
        for r in range(sheet.nrows):
            row = []
            for c in range(sheet.ncols):
                value = sheet.cell_value(r, c)
                row.append(("%g" % value) if isinstance(value, float) else str(value))
            rows.append(row)
        data, stats = sheet_lessons(rows, sheet.name, today)
        reports.append((sheet.name, stats))
        for group, dates in data.items():
            target = merged.setdefault(group, {})
            for iso, items in dates.items():
                bucket = target.setdefault(iso, [])
                for item in items:
                    if item not in bucket:
                        bucket.append(item)
    return merged, reports


def file_ids(html: str) -> list[str]:
    ids = []
    for match in _FILE_RE.finditer(html):
        if match.group(1) not in ids:
            ids.append(match.group(1))
    return ids


def _schema_lessons(group: str, date_iso: str, items: list[dict[str, str]]) -> list[dict[str, Any]]:
    return identified_lessons("ngau", group, date_iso, [
        {"start": item.get("start", ""), "end": item.get("end", ""),
         "name": item.get("name", ""), "type": item.get("type", ""),
         "teachers": [t.strip() for t in item.get("teacher", "").split(",") if t.strip()],
         "room": item.get("room", "")}
        for item in items])


async def _dates(group: str) -> dict[str, list[dict[str, str]]]:
    # Снимок — единственный источник: если он старше недели (обход сорвался), всё равно
    # лучше отдать его, чем ничего — Excel вуза живьём на каждый запрос не качаем.
    data = await _SNAPSHOT.dates(group) or await _SNAPSHOT.dates(group, allow_stale=True)
    if data is None:
        raise ProviderUnavailable("Расписание НГАУ ещё не загружено или группы нет в файлах вуза.")
    return data


async def lessons(group: str, date_iso: str) -> list[dict[str, Any]]:
    group = group.strip()
    items = (await _dates(group)).get(date_iso)
    if items is None:
        raise ProviderUnavailable("На сайте НГАУ пока нет расписания на выбранный день.")
    return _schema_lessons(group, date_iso, items)


async def range_lessons(group: str, start_iso: str, end_iso: str) -> dict[str, list[dict[str, Any]]]:
    group = group.strip()
    start, end = sorted((date.fromisoformat(start_iso), date.fromisoformat(end_iso)))
    result = {iso: _schema_lessons(group, iso, items) for iso, items in (await _dates(group)).items()
              if start <= date.fromisoformat(iso) <= end}
    if not result:
        raise ProviderUnavailable("На сайте НГАУ пока нет расписания на выбранный период.")
    return dict(sorted(result.items()))


async def groups() -> list[str]:
    names = await _SNAPSHOT.group_names() or await _SNAPSHOT.group_names(allow_stale=True)
    if not names:
        raise ProviderUnavailable("Расписание НГАУ ещё не загружено.")
    return names


async def crawl(log=print) -> dict[str, Any]:
    """Все файлы расписаний раз в неделю (для html_sync.py). Один поток, пауза между файлами."""
    async with CrawlClient(concurrency=1, direct=True, pause=2.0, timeout=120) as client:
        ids = file_ids(await client.request("GET", INDEX))
        if not ids:
            raise ProviderUnavailable("НГАУ не вернул ссылки на файлы расписания")
        today = _today()
        log(f"НГАУ: файлов {len(ids)}")
        result: dict[str, dict[str, list[dict[str, str]]]] = {}
        failed: dict[str, str] = {}
        skipped, unknown = [], {}
        for number, file_id in enumerate(ids, start=1):
            try:
                content = await client.request("GET", f"{BASE}/file/{file_id}", binary=True)
                data, reports = await asyncio.to_thread(workbook_lessons, content, today)
            except Exception as error:      # noqa: BLE001 — один битый файл не должен ронять обход
                detail = f"{type(error).__name__}: {getattr(error, 'detail', error)}"[:120]
                if "404" in detail:   # общий клиент пишет «страницы нет на сайте (404)»
                    # Мёртвая ссылка на странице вуза (16.09.2026 таких было 7) — это не сбой обхода.
                    skipped.append(f"{file_id}: ссылка на сайте ведёт на 404")
                else:
                    failed[file_id] = detail
                continue
            for sheet, stats in reports:
                if stats["skipped"]:
                    skipped.append(f"{file_id}/{sheet}: {stats['skipped']}")
                for code, count in stats["unknown_codes"].items():
                    unknown[code] = unknown.get(code, 0) + count
            for group, dates in data.items():
                target = result.setdefault(group, {})
                for iso, items in dates.items():
                    bucket = target.setdefault(iso, [])
                    for item in items:
                        if item not in bucket:
                            bucket.append(item)
            if number % 10 == 0 or number == len(ids):
                log(f"  {number}/{len(ids)} файлов, групп {len(result)}, сбоев {len(failed)}")
        log(f"НГАУ: пропущено листов {len(skipped)} {skipped[:6]}; неизвестные коды {sorted(unknown.items(), key=lambda x: -x[1])[:10]}")
        return {"groups": result, "failed": failed, "pages": client.pages, "weeks": [1],
                "expected": len(ids), "unit": "файлов",
                # Один Excel-файл — институт или курс: имя файла не называет его группы.
                "allow_missing_groups_on_file_error": bool(failed)}
