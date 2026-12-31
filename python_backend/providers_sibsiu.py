"""СибГИУ (Новокузнецк): расписание — PDF на семестр, по файлу на курс каждого института.

Страница https://www.sibsiu.ru/for-student/class-schedule/ — вкладки институтов, в каждой
раздел «Расписание занятий» со ссылками /files/raspisanie/<институт>/Расписание занятий/<курс>.pdf.
Файл — таблица Word: строки — дни и пары, столбцы — группы («ИПЭ-25 / 01.09-22.12»).

Условные обозначения — на той же странице (официальная легенда вуза):
  * пара на две строки: верхняя строка — занятие на НЕЧЁТНОЙ неделе, нижняя — на ЧЁТНОЙ;
  * ячейка на обе строки — занятие на обеих неделях;
  * ячейка на несколько столбцов — общая пара этих групп (лекция потока);
  * корпуса: Г — главный, М — металлургический, ГТ — горно-технологический,
    П — блок поточных аудиторий, БТЛ — блок тяжёлых лабораторий.
Какая неделя сейчас, сайт пишет сам («ТЕКУЩАЯ НЕДЕЛЯ - ЧЕТНАЯ») — по этому и считаем чётность.

Время пар (там же): 1 8:30–9:50, 2 10:00–11:30, 3 12:00–13:30, 4 13:50–15:20, 5 15:30–17:00,
6 17:10–18:40, 7 18:00–19:30, 8 19:35–21:05. Если время написано в самой таблице — берём его.

Внутри ячейки бывают оговорки о датах: «до 16.11», «с 05.10», «14.09-25.10», «30.11, 14.12».
Тип занятия вуз почти никогда не пишет — пустой тип не выдумываем.

ВАЖНО: сайт sibsiu.ru не отвечает адресам дата-центров (наши серверы и общий прокси получают
таймаут/502), открывается с обычных российских адресов. Для обхода с сервера нужен прокси,
который до него достаёт: TIMORA_PROXIES_SIBSIU=http://логин:пароль@хост:порт.
"""
from __future__ import annotations

import asyncio
import re
from datetime import date, datetime, timedelta, timezone
from typing import Any, Optional
from urllib.parse import quote

from provider_support import CrawlClient, ProviderUnavailable, SnapshotProvider, ru_holidays_between
import source_formats as sf

BASE = "https://www.sibsiu.ru"
PAGE = BASE + "/for-student/class-schedule/"
TITLE = "СибГИУ"
BELLS = {1: ("08:30", "09:50"), 2: ("10:00", "11:30"), 3: ("12:00", "13:30"), 4: ("13:50", "15:20"),
         5: ("15:30", "17:00"), 6: ("17:10", "18:40"), 7: ("18:00", "19:30"), 8: ("19:35", "21:05")}
BUILDINGS = {"Г": "Главный корпус", "М": "Металлургический корпус", "ГТ": "Горно-технологический корпус",
             "П": "Блок поточных аудиторий", "БТЛ": "Блок тяжёлых лабораторий"}
# Нерабочие праздничные дни берём из provider_support (фиксированные по ТК РФ — на любой год,
# переносы — по постановлениям): своя копия списка протухала после 12.06.2027.
SECTIONS = ("Расписание занятий",)

_LINK_RE = re.compile(r'href="(/files/raspisanie/([a-z0-9_-]+)/([^"/]+)/([^"/]+\.pdf))"', re.I)
_SESSION_DOC_RE = re.compile(r"\b(?:осенн|зимн|весенн|летн)\w*\s+сесси\w*\b", re.I)
_TAB_RE = re.compile(r'data-bs-target="#([a-z0-9_-]+)"[^>]*>\s*([^<]+?)\s*</button>', re.I)
_GROUP_RE = re.compile(r"^([А-ЯЁA-Z][А-ЯЁA-Zа-яё]{0,6}(?:[-*][А-ЯЁA-Zа-яё*]{1,8})*\*{0,2}-\*?\d{2,3}[А-ЯЁа-яё*]{0,3})$")
_SPAN_RE = re.compile(r"(\d{1,2})\.(\d{2})(?:\.(\d{2,4}))?\s*[-–—]\s*(\d{1,2})\.(\d{2})(?:\.(\d{2,4}))?")
_ROOM_RE = re.compile(r"(?<![\w*/])(\d{1,4}[а-яa-z]?\*?\s?(?:ГТ|Гт|БТЛ|Г|М|П)|дист\.?|ДОТ)(?![А-ЯЁа-яё\w])")
_TITLE = r"(?i:проф\.?|доц\.?|ст\.\s*п(?:р(?:еп)?)?\.?|с\.\s*п\.?|преп\.?|асс\.?|зав\.\s*каф\.?)"
_TEACHER_RE = re.compile(
    rf"(?:{_TITLE}\s*)?([А-ЯЁ][а-яё]+(?:-[А-ЯЁ][а-яё]+)?\s+[А-ЯЁ]\.\s*(?:[А-ЯЁ]\.?)?)"
    rf"|(?:{_TITLE}\s*)?([А-ЯЁ][а-яё]+(?:-[А-ЯЁ][а-яё]+)?\s+[А-ЯЁ][а-яё]+"
    rf"\s+[А-ЯЁ][а-яё]+(?:вич|вна)\b)"
    rf"|{_TITLE}\s*([А-ЯЁ][а-яё]{{2,}}(?:-[А-ЯЁ][а-яё]+)?)")
_TYPE_RE = re.compile(r"(?<![А-ЯЁа-яё])(лек\.|лекция|лекции|лаб\.|лабораторн\w*|практ\.\s*зан\w*|семинар\w*|экз\.?|экзамен|зач[её]т|"
                      r"кур\.\s*проект|курсов\w*\s+(?:проект|работ)\w*)(?![А-ЯЁа-яё])", re.I)
# «проф.М урко В.И» — PDF разорвал фамилию после первой буквы; склеиваем, только если дальше инициалы.
_TORN_NAME_RE = re.compile(r"(?<![А-ЯЁа-яё])([А-ЯЁ]) ([а-яё]{2,}\s+[А-ЯЁ]\.)")
_ONLINE_RE = re.compile(r"\(?\s*(курс\s+(?:лекций\s+)?в\s+записи[^)]*|размещенн\w*\s+в\s*СУО[^)]*)\)?", re.I)
# «День самостоятельной работы», «День курсового проектирования» — не пары; в PDF они бывают разбиты
# по строкам («День» / «Курсового» / «Проектирования»), поэтому пропускаем и обрывки.
_SKIP_RE = re.compile(r"^(день(?:\s+самостоятельной\s+работы|\s+курсового\s+проектирования)?|самостоятельной(?:\s+работы)?|"
                      r"работы|курсового(?:\s+проектирования)?|проектирования)$", re.I)
_DAY_DATE_RE = re.compile(r"(\d{1,2})(?:\s*[./]\s*(\d{1,2}))?")
# «С 16.30 Элективные курсы…» — начало не по звонку (месяца 30 не бывает, значит это время).
_TIME_FROM_RE = re.compile(r"(?<![\w.])[сСcC]\s*(\d{1,2})([.:])([0-5]\d)(?![\d.])")
# «История России 26 час. пр», «24 час.лек Обработка…», «Общая геология 24ч» — объём и вид занятий.
_HOURS_RE = re.compile(r"(?<![\w.])(\d{1,3})\s*ч(?:ас)?\.?\s*(лек|пр|лаб)?\.?(?![А-ЯЁа-яё])", re.I)
# «Проек деятельность 2 с 11.11», «… 1 до 14.10» — цифра перед сроком — номер подгруппы.
_SUBGROUP_BEFORE_DATE_RE = re.compile(r"(?<=\s)([1-4])\s*(?=(?:с|до|по)\s*\d{1,2}\.\d{2})")
# «07.09 221аГТ; 21.09 445ГТ; 05.10 221аГТ» — своя аудитория в каждую дату.
_DATED_ROOM_RE = re.compile(r"(\d{1,2}\.\d{2})\.?\s+(\d{1,4}[а-яa-z]?\*?\s?(?:ГТ|Гт|БТЛ|Г|М|П))")
_KNOWN_PHRASES = {"ЭЛЕКТИВНЫЕКУРСЫПОФИЗИЧЕСКОЙКУЛЬТУРЕИСПОРТУ": "Элективные курсы по физической культуре и спорту",
                  "БЕЗОПАСНОСТЬЖИЗНЕДЕЯТЕЛЬНОСТИ": "Безопасность жизнедеятельности",
                  "ПРОЕКТНАЯДЕЯТЕЛЬНОСТЬ": "Проектная деятельность"}
_SPACED_RE = re.compile(r"^(?:[А-ЯЁ] ){4,}")    # «Б Е З О П А С Н О С Т Ь» — название вразрядку
_HOURS_KIND = {"лек": "Лекция", "пр": "Практика", "лаб": "Лабораторная работа"}


def _today() -> date:
    return datetime.now(timezone(timedelta(hours=7))).date()


# ── Страница со ссылками ────────────────────────────────────────────────────────

def parse_index(html: str) -> list[dict[str, str]]:
    """PDF занятий: [{url, institute, file}] (сессии, консультации и распоряжения — не пары)."""
    tabs = {tab: sf.one_line(name) for tab, name in _TAB_RE.findall(html)}
    found, seen = [], set()
    for path, institute, section, filename in _LINK_RE.findall(html):
        if section not in SECTIONS or path in seen or "спортивн" in filename.lower() or _SESSION_DOC_RE.search(filename):
            continue          # В раздел занятий иногда попадают файлы сессии и занятость спортзалов.
        seen.add(path)
        found.append({"url": BASE + quote(path), "institute": tabs.get(institute, institute),
                      "file": filename.rsplit(".", 1)[0]})
    return found


def current_week_is_even(html: str) -> Optional[bool]:
    match = re.search(r"ТЕКУЩАЯ\s+НЕДЕЛЯ\s*[-–—]\s*(НЕ)?Ч[ЕЁ]ТНАЯ", html, re.I)
    if not match:
        return None
    return match.group(1) is None


def odd_monday_for(today: date, even_now: Optional[bool]) -> date:
    """Понедельник любой нечётной недели. Сайт сказал, какая неделя сейчас, — от неё и считаем;
    не сказал — нечётной считается неделя с 1 сентября (так совпадают даты в ячейках 2026/27)."""
    monday = sf.week_monday(today)
    if even_now is None:
        september = date(today.year if today.month >= 8 else today.year - 1, 9, 1)
        return sf.week_monday(september)
    return monday - timedelta(days=7) if even_now else monday


# ── Текст ячейки ─────────────────────────────────────────────────────────────────

def _starts_subject(line: str) -> bool:
    body = re.sub(rf"^(?:\(?{sf._DM}[^А-ЯЁа-яё]*)+", "", line).strip()
    if not body or not re.match(r"[А-ЯЁA-Z]", body) or re.match(r"[А-ЯЁ]\.\s?[А-ЯЁ](?:\.|\s|\d|$)", body):
        return False          # «О.В 567ГТ» — инициалы преподавателя, перенесённые на новую строку
    return not _TEACHER_RE.match(body) and not re.match(rf"^{_TITLE}", body, re.I) and not _ROOM_RE.match(body)


def _is_heading(line: str) -> bool:
    """«Экзамен – 403Г», «Кур.проект – 301*Г»: вид занятия и аудитория над названием предмета."""
    match = _TYPE_RE.match(line)
    if not match:
        return False
    tail = re.sub(r"^[\s:–—-]+", "", line[match.end():])
    return not tail or bool(_ROOM_RE.fullmatch(tail))


def split_entries(text: str) -> list[str]:
    """Ячейка → отдельные пары. Новая пара начинается строкой с названия предмета, если у
    текущей уже есть преподаватель или аудитория («ОП доц. Котова 343Г / ТКвП доц. Котова 343Г»)."""
    entries, current, complete = [], [], False
    for line in [sf.one_line(part) for part in (text or "").split("\n")]:
        if not line:
            continue
        # Название вразрядку, перенесённое на вторую строку («Б Е З О П А С Н О С Т Ь доц…» /
        # «Ж И З Н Е Д Е Я Т Е Л Ь Н О С Т И 8П»), — продолжение той же пары.
        wrapped = bool(current and _SPACED_RE.match(current[0]) and _SPACED_RE.match(line))
        if current and complete and _starts_subject(line) and not wrapped:
            entries.append(" ".join(current))
            current, complete = [], False
        current.append(line)
        if not _is_heading(line):
            complete = complete or bool(_TEACHER_RE.search(line) or _ROOM_RE.search(line))
    if current:
        entries.append(" ".join(current))
    return entries


_SUBGROUP_RE = re.compile(r"(\d)\s*п\s*/\s*гр?\.?", re.I)


def _teachers_in(text: str) -> list[str]:
    found = []
    for match in _TEACHER_RE.finditer(text):
        name = sf.one_line(next(part for part in match.groups() if part))
        if name and name not in found:
            found.append(name)
    return found


def _norm_room(room: str) -> str:
    room = room.replace(" ", "")
    return re.sub(r"Гт$", "ГТ", room)


def _rooms_in(text: str) -> list[str]:
    found = [_norm_room(m.group(1)) for m in _ROOM_RE.finditer(text)]
    # Аудитория без буквы корпуса сразу после преподавателя: «проф. Попова М.В. 250».
    for match in _TEACHER_RE.finditer(text):
        tail = re.match(r"\s*(\d{2,4}[а-я]?)(?![\d.\w])", text[match.end():])
        if tail and not _ROOM_RE.match(text[match.end():].lstrip()):
            found.append(tail.group(1))
    return list(dict.fromkeys(found))


def parse_entry(text: str, first: date, last: date) -> list[dict[str, Any]]:
    """«ОП доц. Котова Е.В. до 16.11 343Г» → пара с рамками дат; ячейка с «1 п/г … 2 п/г …» —
    по паре на подгруппу, у каждой свой преподаватель и кабинет. [] — не пара."""
    text = _TORN_NAME_RE.sub(r"\1\2", sf.despace(text))
    text = re.sub(r"(?<=[А-ЯЁ]\.[А-ЯЁ])\.?(?=\d{2,4}[а-я]?\*?\s?(?:ГТ|Гт|Г|М|П)\b)", ". ", text)   # «О.В569ГТ»
    for squeezed, phrase in _KNOWN_PHRASES.items():
        text = text.replace(squeezed, phrase)
    notes, hinted_type, hinted_subgroup = [], "", ""
    clock = _TIME_FROM_RE.search(text)
    time_override = ""
    if clock and int(clock.group(1)) < 24 and (clock.group(2) == ":" or not 1 <= int(clock.group(3)) <= 12):
        time_override = f"{int(clock.group(1)):02d}:{clock.group(3)}"
        text = text[:clock.start()] + " " + text[clock.end():]
    hours = _HOURS_RE.search(text)
    if hours:
        notes.append(f"{hours.group(1)} ч.")
        hinted_type = _HOURS_KIND.get((hours.group(2) or "").lower(), "")
        text = text[:hours.start()] + " " + text[hours.end():]
    marker = _SUBGROUP_BEFORE_DATE_RE.search(text)
    if marker:
        hinted_subgroup = f"Подгруппа {marker.group(1)}"
        text = text[:marker.start()] + " " + text[marker.end():]
    dated_rooms = _DATED_ROOM_RE.findall(text)
    if len(dated_rooms) >= 2:
        # Своя аудитория в каждую дату: по паре на дату.
        stripped = _DATED_ROOM_RE.sub(" ", text)
        out = []
        for day_text, room in dated_rooms:
            for entry in parse_entry(f"{stripped} {day_text} {room}", first, last):
                if time_override:
                    entry["time_override"] = time_override
                out.append(entry)
        return out
    text, canceled, cancel_note = sf.cancellations(text, first, last)
    since, until, only, rest = sf.date_rules(text, first, last)
    if _SKIP_RE.match(rest) or not rest:
        return []
    note = "; ".join(notes)
    online = _ONLINE_RE.search(rest)
    is_online = bool(online)
    if online:
        note = "; ".join(filter(None, (note, sf.one_line(online.group(1)).rstrip(")"))))
        rest = rest[:online.start()] + " " + rest[online.end():]
    kind_match = _TYPE_RE.search(rest)
    type_text = hinted_type
    if kind_match:
        word = sf.one_line(kind_match.group(1)).lower()
        type_text = "Курсовой проект" if word.startswith("кур.") else {
            "лек.": "Лекция", "лекция": "Лекция", "лекции": "Лекция", "лаб.": "Лабораторная работа",
            "экз": "Экзамен", "экз.": "Экзамен", "экзамен": "Экзамен"}.get(word, sf.one_line(kind_match.group(1)).capitalize())
        rest = rest[:kind_match.start()] + " " + rest[kind_match.end():]
    # Подгруппы: «Преп. Ильяшенко Н.А. 1 п/г 513 Г Преп. Попугаев М.Г. 2 п/г 212 М» — режем по
    # преподавателям, у каждого куска своя метка подгруппы и своя аудитория.
    parts: list[tuple[str, str]] = []
    if len(_SUBGROUP_RE.findall(rest)) >= 1:
        starts = [m.start() for m in _TEACHER_RE.finditer(rest)]
        if starts:
            head = rest[:starts[0]]
            for index, position in enumerate(starts):
                chunk = rest[position:starts[index + 1] if index + 1 < len(starts) else len(rest)]
                label = _SUBGROUP_RE.search(chunk)
                parts.append((f"Подгруппа {label.group(1)}" if label else "", chunk))
            if any(label for label, _ in parts):
                # Название и общая аудитория — в начале ячейки; куски без метки остаются общими.
                rest = head + " " + " ".join(chunk for label, chunk in parts if not label)
            else:
                parts = []
    rooms = _rooms_in(rest)
    teachers = _teachers_in(rest)
    cleaned = _SUBGROUP_RE.sub(" ", rest)
    for room in rooms:          # голые номера после преподавателя тоже убираем из названия
        if room.isdigit() or re.fullmatch(r"\d{2,4}[а-я]", room):
            cleaned = re.sub(rf"(?<![\d.]){re.escape(room)}(?![\d.\w])", " ", cleaned)
    name = sf.one_line(_TEACHER_RE.sub(" ", _ROOM_RE.sub(" ", cleaned))).strip(" ,.;-–—/")
    if not name or len(name) < 2:
        return []
    if is_online and not rooms:
        rooms = ["СУО (онлайн)"]
    rooms = ["дистанционно" if r.lower().startswith("дист") else r for r in rooms]

    def building_of(places):
        for room in places:
            letters = re.sub(r"[^А-ЯЁ]", "", room)
            if letters in BUILDINGS:
                return BUILDINGS[letters]
        return ""

    base = {"name": name, "type": type_text, "note": note, "since": since, "until": until, "only": only,
            "canceled": canceled, "cancel_note": cancel_note, "time_override": time_override}
    if not parts and len(teachers) >= 2 and len(rooms) >= 2:
        # «доц Никитина А.М 451ГТ / доц Тимофеев А.С 653ГТ»: у каждого преподавателя свой кабинет —
        # отдаём парами «кабинет — преподаватель», общий слой покажет их строками внутри пары.
        paired = []
        matches = list(_TEACHER_RE.finditer(rest))
        for index, match in enumerate(matches):
            chunk = rest[match.start():matches[index + 1].start() if index + 1 < len(matches) else len(rest)]
            places = _rooms_in(chunk)
            if len(places) != 1:
                paired = []
                break
            paired.append(({**base, "teachers": _teachers_in(chunk), "room": places[0],
                            "building": building_of(places), "subgroup": hinted_subgroup}))
        if len(paired) >= 2:
            return paired
    if not parts:
        return [{**base, "teachers": teachers, "room": ", ".join(rooms), "building": building_of(rooms),
                 "subgroup": hinted_subgroup}]
    out = []
    for label, chunk in parts:
        if not label:
            continue
        places = _rooms_in(chunk) or rooms
        out.append({**base, "teachers": _teachers_in(chunk), "room": ", ".join(places),
                    "building": building_of(places), "subgroup": label})
    return out


# ── Таблица ──────────────────────────────────────────────────────────────────────

def _group_header(text: str) -> Optional[tuple[str, Optional[tuple[str, str]]]]:
    lines = [sf.one_line(line) for line in text.split("\n") if sf.one_line(line)]
    if not lines:
        return None
    name = lines[0].replace(" ", "")
    if not _GROUP_RE.match(name):
        return None
    span = _SPAN_RE.search(" ".join(lines[1:]))
    rng = None
    if span:
        rng = (f"{span.group(1)}.{span.group(2)}", f"{span.group(4)}.{span.group(5)}")
    return name, rng


def _semester(rng: Optional[tuple[str, str]], today: date) -> tuple[date, date]:
    """«01.09-22.12» → даты учебного года сегодняшнего дня. Нет подписи — осенний семестр."""
    year = today.year if today.month >= 8 else today.year - 1
    if not rng:
        return date(year, 9, 1), date(year, 12, 28)
    (d1, m1), (d2, m2) = (map(int, part.split(".")) for part in rng)
    try:
        first = date(year if m1 >= 8 else year + 1, m1, d1)
        last = date(year if m2 >= 8 else year + 1, m2, d2)
    except ValueError:
        return date(year, 9, 1), date(year, 12, 28)
    return (first, last) if first <= last else (date(year, 9, 1), date(year, 12, 28))


def parse_grid(cells: list[sf.GridCell], today: date, carry: Optional[dict[str, Any]] = None) -> list[dict[str, Any]]:
    """Ячейки одной таблицы → записи шаблона: {group, weekday|date, start, end, parity, entry…}.

    carry — состояние с прошлой страницы: таблица без шапки берёт столбцы групп оттуда, а день,
    начатый на прошлой странице, продолжается. Дни определяются по подписям и по тому, что номер
    пары начался заново (V → I): подпись, которую PDF потерял, восстанавливается по порядку дней.
    """
    carry = carry if carry is not None else {}
    groups: dict[int, tuple[str, tuple[date, date]]] = {}
    header_bottom = -1
    for cell in cells:
        if cell.r0 > 4:
            continue
        found = _group_header(cell.text)
        if found:
            name, rng = found
            for column in range(cell.c0, cell.c1 + 1):
                groups[column] = (name, _semester(rng, today))
            header_bottom = max(header_bottom, cell.r1)
    if groups:
        carry["groups"] = groups
    else:
        groups = carry.get("groups") or {}
    if not groups:
        return []
    first_group_col = min(groups)
    day_cells: list[tuple[int, int, int, Optional[int]]] = []   # r0, r1, weekday, день месяца (формат с датами)
    pairs: list[tuple[int, int, int, str, str]] = []            # r0, r1, номер, начало, конец
    for cell in cells:
        if cell.r0 <= header_bottom or not cell.text:
            continue
        if cell.c0 < first_group_col <= cell.c1:
            found = sf.day_tokens(cell.text)              # склеенная рамка дня: подпись внутри текста
            if found is not None:
                day_cells.append((cell.r0, cell.r1, found, None))
            continue
        if cell.c1 >= first_group_col:
            continue
        label = sf.pair_label(cell.text)
        if label:
            pairs.append((cell.r0, cell.r1, *label))
            continue
        weekday = sf.weekday_of(cell.text)
        if weekday is not None:
            letters = re.sub(r"[^А-ЯЁа-яё]", "", cell.text)
            day_number = None
            if len(letters) <= 3:        # «ВТ.01», «ЧТ. / 08.10» — строка конкретной даты
                numbers = _DAY_DATE_RE.search(cell.text)
                if numbers:
                    day_number = int(numbers.group(1)) * 100 + int(numbers.group(2) or 0)
            day_cells.append((cell.r0, cell.r1, weekday, day_number))
    # Номер пары и её время иногда в разных столбцах («1» и «8.30-9.50» у АСИ) — это одна пара.
    merged_pairs: list[list] = []
    for p0, p1, number, start, end in sorted(pairs):
        same = next((m for m in merged_pairs if p0 <= m[1] and p1 >= m[0]), None)
        if same is None:
            merged_pairs.append([p0, p1, number, start, end])
            continue
        same[0], same[1] = min(same[0], p0), max(same[1], p1)
        same[2] = same[2] or number
        if start and not same[3]:
            same[3], same[4] = start, end
    pairs = [tuple(m) for m in merged_pairs]
    records = []
    month_state = carry.setdefault("month_state", {"month": None, "last_day": 0})
    explicit_dates: dict[tuple[int, int], date] = {}
    for r0, r1, weekday, day_number in sorted(day_cells):
        if day_number is None:
            continue
        day, month = divmod(day_number, 100)
        first = min(rng[0] for _, rng in groups.values())
        if month:
            month_state["month"] = month
        else:
            if month_state["month"] is None:
                month_state["month"] = first.month
            elif day < month_state["last_day"]:
                month_state["month"] = month_state["month"] % 12 + 1
            month = month_state["month"]
        month_state["last_day"] = day
        year = first.year if month >= first.month else first.year + 1
        try:
            explicit_dates[(r0, r1)] = date(year, month, day)
        except ValueError:
            continue
    blocks = sf.assign_day_blocks([(p0, p1, f"{number:02d}" if number else start) for p0, p1, number, start, _ in pairs],
                                  [(r0, r1, wd) for r0, r1, wd, _ in day_cells], carry)
    # (первая строка, последняя, день недели, конкретная дата строки — у магистратуры с датами)
    days = []
    for b0, b1, weekday in blocks:
        fixed = next((value for (r0, r1), value in explicit_dates.items() if r0 <= b1 and r1 >= b0 and r0 >= b0), None)
        days.append((b0, b1, weekday, fixed))
    for cell in cells:
        if cell.c0 < first_group_col or cell.r0 <= header_bottom or not cell.text:
            continue
        columns = [groups[c] for c in range(cell.c0, cell.c1 + 1) if c in groups]
        if not columns:
            continue
        day = next((d for d in days if d[0] <= cell.r0 <= d[1]), None)
        if day is None or day[2] is None:
            continue
        for p0, p1, number, start, end in pairs:
            overlap = min(p1, cell.r1) - max(p0, cell.r0) + 1
            if overlap <= 0 or not (day[0] <= p0 <= day[1]):
                continue
            start, end = (start, end) if start else BELLS.get(number, ("", ""))
            if not start:
                continue
            rows = p1 - p0 + 1
            parity = None
            if rows >= 2:
                upper_end = p0 + rows // 2 - 1
                covers_upper, covers_lower = cell.r0 <= upper_end, cell.r1 > upper_end
                if covers_upper and not covers_lower:
                    parity = 1            # верхняя строка — нечётная неделя (легенда вуза)
                elif covers_lower and not covers_upper:
                    parity = 0
            fixed = day[3]
            for name, (first, last) in dict.fromkeys(columns):
                for text in split_entries(cell.text):
                    for entry in parse_entry(text, first, last):
                        records.append({"group": name, "first": first, "last": last, "weekday": day[2],
                                        "date": fixed, "start": start, "end": end, "parity": parity, **entry})
    return records


def expand(records: list[dict[str, Any]], odd_monday: date) -> tuple[dict[str, dict[str, list]], dict[str, list]]:
    """Записи шаблона → {группа: {yyyy-mm-dd: [пары]}} и диапазон семестра каждой группы."""
    result: dict[str, dict[str, list]] = {}
    ranges: dict[str, list[str]] = {}
    for record in records:
        group = record["group"]
        span = ranges.setdefault(group, [record["first"].isoformat(), record["last"].isoformat()])
        # Группа бывает в нескольких файлах (курс и магистратура) с разными сроками — берём общий.
        span[0], span[1] = min(span[0], record["first"].isoformat()), max(span[1], record["last"].isoformat())
        canceled = record.get("canceled") or set()
        if record["date"] is not None:
            dates = [record["date"]] if record["first"] - timedelta(days=7) <= record["date"] <= record["last"] + timedelta(days=7) else []
        else:
            # Отменённые вузом дни («(25.09 не будет)») остаются в расписании со статусом «отменена».
            dates = sf.semester_days(record["first"], record["last"], record["weekday"], record["parity"], odd_monday,
                                     record["since"], record["until"], record["only"],
                                     ru_holidays_between(record["first"], record["last"]) - canceled)
        lesson = {key: record[key] for key in ("start", "end", "name", "type", "teachers", "room", "building", "note",
                                               "subgroup")}
        if record.get("time_override") and record["time_override"] != lesson["start"]:
            lesson.update(start=record["time_override"], end="")
        for day in dates:
            item = dict(lesson)
            if day in canceled:
                item.update(status="canceled", note="; ".join(filter(None, (lesson["note"], record.get("cancel_note")))))
            items = result.setdefault(group, {}).setdefault(day.isoformat(), [])
            if item not in items:
                items.append(item)
    for days in result.values():
        for items in days.values():
            items.sort(key=lambda item: (item["start"], item["name"]))
    return result, ranges


def _center(cell: sf.GridCell) -> float:
    return (cell.bbox[1] + cell.bbox[3]) / 2


def parse_grid_geometry(cells: sf.Grid, today: date, carry: dict[str, Any]) -> Optional[list[dict[str, Any]]]:
    """Разбор по линиям таблицы — точнее, чем по строкам сетки pdfplumber.

    Граница пары — линия через ВСЕ столбцы групп; линия только в части столбцов делит пару на
    нечётную (верх) и чётную (низ) недели. Подпись пары («2 / 10.00-11.30») стоит посередине блока,
    часто в своих рамочках, поэтому строки сетки ей не соответствуют (у АСИ так терялась половина пар).
    None — линий нет или пары не нашлись: тогда разбор по строкам (parse_grid).
    """
    hlines = getattr(cells, "hlines", None)
    if not hlines:
        return None
    groups: dict[int, tuple[str, tuple[date, date]]] = {}
    spans: dict[str, tuple[float, float]] = {}
    header_bottom_y = None
    for cell in cells:
        if cell.r0 > 4 or cell.bbox is None:
            continue
        found = _group_header(cell.text)
        if found:
            name, rng = found
            for column in range(cell.c0, cell.c1 + 1):
                groups[column] = (name, _semester(rng, today))
            spans[name] = (cell.bbox[0], cell.bbox[2])
            header_bottom_y = max(header_bottom_y or 0, cell.bbox[3])
    if groups:
        carry["groups"], carry["spans"] = groups, spans
    else:
        groups, spans, header_bottom_y = carry.get("groups") or {}, carry.get("spans") or {}, 0
    if not groups or not spans:
        return None
    first_col = min(groups)
    raw_labels: list[tuple[float, int, str, str]] = []      # центр, номер, начало, конец
    days_y: list[tuple[float, float, int, Optional[int]]] = []
    online_y: list[float] = []
    for cell in cells:
        if cell.bbox is None or not cell.text or cell.c1 >= first_col or (header_bottom_y and cell.bbox[3] <= header_bottom_y + 1):
            continue
        label = sf.pair_label(cell.text)
        if label:
            raw_labels.append((_center(cell), *label))
            continue
        if re.match(r"^\s*(не)?ч[еёѐ]т\.?\s*$", cell.text, re.I):
            online_y.append(_center(cell))   # «Неч.»/«Чёт.» вместо номера пары — курсы в записи без времени
            continue
        weekday = sf.weekday_of(cell.text)
        if weekday is not None:
            letters = re.sub(r"[^А-ЯЁа-яё]", "", cell.text)
            day_number = None
            if len(letters) <= 3:
                numbers = _DAY_DATE_RE.search(cell.text)
                if numbers:
                    day_number = int(numbers.group(1)) * 100 + int(numbers.group(2) or 0)
            days_y.append((cell.bbox[1], cell.bbox[3], weekday, day_number))
    # Магистратура по датам («ПН 07.09», в дне пары I и II): там строки сетки и есть пары, а сквозных
    # линий между днями нет — разбор по строкам точнее.
    if sum(1 for *_, day_number in days_y if day_number and day_number % 100) >= 3:
        return None
    # Номер пары и время бывают в разных рамочках («2» и «10.00-11.30» у АСИ) — это одна подпись.
    merged: list[list] = []
    for center, number, start, end in sorted(raw_labels):
        last = merged[-1] if merged else None
        # Рядом (до 25 pt) — одна подпись; дальше (у ИФКЗиО номер вверху блока, время внизу) — только если
        # время совпадает со звонком этого номера.
        pairable = last and ((last[1] and not number and not last[2]) or (not last[1] and number and last[2]))
        bell = BELLS.get(last[1] or number, ("", ""))[0] if pairable else ""
        if pairable and (center - last[0] < 25 or (center - last[0] < 60 and bell == (start or last[2]))):
            last[0] = (last[0] + center) / 2
            last[1] = last[1] or number
            if start and not last[2]:
                last[2], last[3] = start, end
            continue
        merged.append([center, number, start, end])
    if not merged:
        return None
    # Ячейка на несколько пар («День самостоятельной работы» на весь вторник) линий внутри не имеет —
    # её столбец границам пар не мешает.
    centers = [center for center, *_ in merged]
    tall = [(cell.bbox[0], cell.bbox[1], cell.bbox[2], cell.bbox[3]) for cell in cells
            if cell.bbox is not None and cell.c0 >= first_col and cell.bbox[1] >= (header_bottom_y or 0) - 1
            and sum(1 for c in centers if cell.bbox[1] + 2 < c < cell.bbox[3] - 2) >= 2]
    lines = sorted(y for y in sf.full_width_lines(hlines, list(spans.values()), tall=tall)
                   if y >= (header_bottom_y or 0) - 1)
    if len(lines) < 2:
        return None
    # Блок пары — пара сквозных линий, центрированная на подписи (подпись стоит посередине блока).
    # Линия ровно у центра подписи — это деление на недели, а не граница пары.
    pairs = []
    previous_bottom = lines[0]
    for index, (center, number, start, end) in enumerate(merged):
        next_center = merged[index + 1][0] if index + 1 < len(merged) else float("inf")
        tops = [y for y in lines if previous_bottom - 1 <= y < center - 2]
        bottoms = [y for y in lines if center + 2 < y <= next_center + 1]
        best = None
        for top in tops:
            for bottom in bottoms:
                offset = abs((top + bottom) / 2 - center)
                score = (round(offset / 3), -(bottom - top))      # сперва центровка, потом размер
                # Подпись не всегда точно посередине (у ИПО — ближе к низу, ~16% высоты). Блок на две пары
                # с подписью у первой смещён на 25% — его не берём.
                if offset <= max(4.0, 0.2 * (bottom - top)) and (best is None or score < best[0]):
                    best = (score, top, bottom)
        if best is None:
            continue
        _, top, bottom = best
        pairs.append((top, bottom, index, number, start, end))
        previous_bottom = bottom
    if not pairs:
        return None
    # Дни: подписи (в том числе с датой у магистратуры) + сброс номера пары; без подписи — по порядку.
    slot_rows = [(i, i, f"{number:02d}" if number else start) for _, _, i, number, start, _ in pairs]
    # Курсы в записи («Неч.»/«Чёт.» вместо номера пары) — без времени, в расписание дня не попадают.
    label_rows = []
    for top, bottom, weekday, _ in days_y:
        inside = [i for a, b, i, *_ in pairs if top - 1 <= (a + b) / 2 <= bottom + 1]
        if inside:
            label_rows.append((min(inside), max(inside), weekday))
    blocks = sf.assign_day_blocks(slot_rows, label_rows, carry)
    month_state = carry.setdefault("month_state", {"month": None, "last_day": 0})
    first_date = min(rng[0] for _, rng in groups.values())
    fixed_by_band: dict[int, date] = {}
    for top, bottom, weekday, day_number in sorted(days_y):
        if day_number is None:
            continue
        day, month = divmod(day_number, 100)
        if month:
            month_state["month"] = month
        else:
            if month_state["month"] is None:
                month_state["month"] = first_date.month
            elif day < month_state["last_day"]:
                month_state["month"] = month_state["month"] % 12 + 1
            month = month_state["month"]
        month_state["last_day"] = day
        year = first_date.year if month >= first_date.month else first_date.year + 1
        try:
            value = date(year, month, day)
        except ValueError:
            continue
        for a, b, i, *_ in pairs:
            if top - 1 <= (a + b) / 2 <= bottom + 1:
                fixed_by_band[i] = value
    records = []
    for cell in cells:
        if cell.bbox is None or not cell.text or cell.c0 < first_col or (header_bottom_y and cell.bbox[3] <= header_bottom_y + 1):
            continue
        columns = [groups[c] for c in range(cell.c0, cell.c1 + 1) if c in groups]
        if not columns:
            continue
        top, bottom = cell.bbox[1], cell.bbox[3]
        for a, b, index, number, start, end in pairs:
            overlap = min(b, bottom) - max(a, top)
            if overlap <= 0.5 * min(b - a, bottom - top):
                continue
            day = next((wd for i0, i1, wd in blocks if i0 <= index <= i1), None)
            if day is None:
                continue
            start, end = (start, end) if start else BELLS.get(number, ("", ""))
            if not start:
                continue
            # Двойные линии рамки сдвигают края блока на 3–5 pt — сравниваем долю высоты, а не края.
            if overlap >= 0.75 * (b - a):
                parity = None
            else:
                parity = 1 if (top + bottom) / 2 < (a + b) / 2 else 0     # верх — нечётная (легенда вуза)
            for name, (first, last) in dict.fromkeys(columns):
                for text in split_entries(cell.text):
                    for entry in parse_entry(text, first, last):
                        records.append({"group": name, "first": first, "last": last, "weekday": day,
                                        "date": fixed_by_band.get(index), "start": start, "end": end,
                                        "parity": parity, **entry})
    return records


def parse_pdf(data: bytes, today: date) -> list[dict[str, Any]]:
    records, carry, rows_carry = [], {}, {}
    for cells in sf.pdf_grids(data):
        found = parse_grid_geometry(cells, today, carry)
        records.extend(found if found is not None else parse_grid(cells, today, rows_carry))
    return records


# ── Провайдер ────────────────────────────────────────────────────────────────────

# Без живой загрузки: группа — это PDF целого курса, который надо разобрать вместе с соседями.
_PROVIDER = SnapshotProvider("sibsiu", TITLE, max_age=3 * 86400)
SNAPSHOT = True
groups = _PROVIDER.groups
group_details = _PROVIDER.group_details
lessons = _PROVIDER.lessons
range_lessons = _PROVIDER.range_lessons


async def crawl(log=print, only: list[str] | None = None) -> dict[str, Any]:
    """Полный обход для html_sync.py: все PDF «Расписание занятий» (~65 файлов)."""
    today = _today()
    async with CrawlClient(concurrency=1, pause=1.0, proxy_key="sibsiu", direct_fallback=True, timeout=20) as client:
        page = await client.request("GET", PAGE)
        files = parse_index(page)
        if not files:
            raise ProviderUnavailable("СибГИУ не вернул список файлов расписания")
        odd_monday = odd_monday_for(today, current_week_is_even(page))
        log(f"СибГИУ: файлов расписания {len(files)}, нечётная неделя от {odd_monday}")
        records, failed, institutes, sources = [], {}, {}, {}
        for number, item in enumerate(files, 1):
            try:
                data = await client.request("GET", item["url"], binary=True)
                found = await asyncio.to_thread(parse_pdf, data, today)
                if not found:
                    failed[item["file"]] = "в файле не нашлось ни одной пары"
                for record in found:
                    institutes.setdefault(record["group"], item["institute"])
                    sources.setdefault(record["group"], item["file"])
                records.extend(found)
            except Exception as error:  # noqa: BLE001 — сбой одного файла не роняет обход
                failed[item["file"]] = str(getattr(error, "detail", error))[:120]
            if number % 10 == 0 or number == len(files):
                log(f"  {number}/{len(files)} файлов, записей {len(records)}, сбоев {len(failed)}")
        result, ranges = expand(records, odd_monday)
        if only:
            result = {name: days for name, days in result.items() if name in set(only)}
        details = [{"id": name, "name": name, "institute": institutes.get(name, "")} for name in sorted(result)]
        return {"groups": result, "failed": failed, "pages": client.pages, "expected": len(result),
                "ranges": ranges, "details": details, "network": client.stats,
                # Один PDF — целый курс: по имени упавшего файла не понять, какие группы в нём были.
                "allow_missing_groups_on_file_error": bool(failed),
                "notes": {"files": len(files), "odd_monday": odd_monday.isoformat()}}
