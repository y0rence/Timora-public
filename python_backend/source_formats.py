"""Разбор файловых форматов расписаний: iCalendar (ТУСУР, ТГПУ) и сетка таблиц в PDF (СибГИУ, ЗСФ РГУП).

Входные файлы приходят с чужих сайтов, поэтому всё ограничено: размер, число событий,
число страниц и ячеек. Битая запись пропускается, а не роняет разбор целиком.
"""
from __future__ import annotations

import io
import re
from datetime import date, datetime, timedelta
from typing import Any, Iterable, Optional

MAX_ICS_BYTES = 8 * 1024 * 1024
MAX_ICS_EVENTS = 20000
MAX_PDF_BYTES = 15 * 1024 * 1024
MAX_PDF_PAGES = 40

_ICS_DT = re.compile(r"^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})?)?(Z)?$")


def _ics_unescape(value: str) -> str:
    out, i = [], 0
    while i < len(value):
        ch = value[i]
        if ch == "\\" and i + 1 < len(value):
            nxt = value[i + 1]
            out.append("\n" if nxt in "nN" else nxt)
            i += 2
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def parse_ics(text: str) -> list[dict[str, Any]]:
    """События календаря: [{date, start, end, summary, description, location, status, uid}].

    Время берётся как записано (местное время вуза, TZID вуза). Событие без даты и времени
    начала пропускается: целодневные «события» в расписании — это не пары.
    """
    if len(text) > MAX_ICS_BYTES:
        raise ValueError("календарь слишком большой")
    unfolded = re.sub(r"\r?\n[ \t]", "", text.replace("\r\n", "\n"))
    events: list[dict[str, Any]] = []
    current: Optional[dict[str, str]] = None
    for line in unfolded.split("\n"):
        if line == "BEGIN:VEVENT":
            current = {}
            continue
        if line == "END:VEVENT":
            if current is not None:
                event = _ics_event(current)
                if event:
                    events.append(event)
                    if len(events) > MAX_ICS_EVENTS:
                        raise ValueError("в календаре слишком много событий")
            current = None
            continue
        if current is None or ":" not in line:
            continue
        head, value = line.split(":", 1)
        name = head.split(";", 1)[0].upper()
        if name in ("DTSTART", "DTEND", "SUMMARY", "DESCRIPTION", "LOCATION", "STATUS", "UID", "CATEGORIES"):
            current[name] = value
    return events


def _ics_time(value: str) -> Optional[datetime]:
    match = _ICS_DT.match((value or "").strip())
    if not match or match.group(4) is None:
        return None
    try:
        return datetime(int(match.group(1)), int(match.group(2)), int(match.group(3)),
                        int(match.group(4)), int(match.group(5)))
    except ValueError:
        return None


def _ics_event(raw: dict[str, str]) -> Optional[dict[str, Any]]:
    start = _ics_time(raw.get("DTSTART", ""))
    if start is None:
        return None
    end = _ics_time(raw.get("DTEND", ""))
    if end is not None and (end <= start or end - start > timedelta(hours=12)):
        end = None
    return {
        "date": start.date().isoformat(), "start": start.strftime("%H:%M"),
        "end": end.strftime("%H:%M") if end else "",
        "summary": _ics_unescape(raw.get("SUMMARY", "")).strip(),
        "description": _ics_unescape(raw.get("DESCRIPTION", "")).strip(),
        "location": _ics_unescape(raw.get("LOCATION", "")).strip(),
        "status": raw.get("STATUS", "").strip().upper(),
        "categories": _ics_unescape(raw.get("CATEGORIES", "")).strip(),
        "uid": raw.get("UID", "").strip(),
    }


def week_monday(day: date) -> date:
    return day - timedelta(days=day.weekday())


def dated_from_week_template(template: dict[int, dict[int, list[dict[str, Any]]]], current_parity: int,
                             today: date, back_weeks: int = 1, ahead_weeks: int = 3) -> dict[str, list[dict[str, Any]]]:
    """Недельный шаблон → даты. template: {день недели 0..6: {чётность 1 (нечётная) или 2 (чётная): [пары]}}.

    current_parity — чётность текущей недели, как её показывает сайт вуза. Соседние недели чередуются:
    неделя через одну — та же чётность. Дни без пар в шаблоне не попадают в результат.
    """
    result: dict[str, list[dict[str, Any]]] = {}
    monday = week_monday(today)
    for offset in range(-back_weeks, ahead_weeks + 1):
        week_start = monday + timedelta(weeks=offset)
        parity = current_parity if offset % 2 == 0 else (3 - current_parity)
        for weekday, by_parity in template.items():
            items = by_parity.get(parity) or []
            if not items:
                continue
            day = (week_start + timedelta(days=weekday)).isoformat()
            result[day] = [dict(item) for item in items]
    return dict(sorted(result.items()))


def published_span(dates: Iterable[str]) -> Optional[list[str]]:
    """[понедельник первой недели, воскресенье последней] — внутри дни без пар настоящие."""
    days = sorted(date.fromisoformat(d) for d in dates)
    if not days:
        return None
    return [week_monday(days[0]).isoformat(), (week_monday(days[-1]) + timedelta(days=6)).isoformat()]


# ── PDF: сетка таблицы ──────────────────────────────────────────────────────────

def pdf_tables(data: bytes) -> list[list[dict[str, Any]]]:
    """Таблицы PDF по страницам: [страница → [{rows: [[cell|None]], bboxes: [[bbox|None]]}]].

    None в ячейке — продолжение объединённой ячейки сверху или слева (так pdfplumber
    отдаёт сетку Word): по этому видно, растянута ли пара на обе недели или на две группы.
    """
    import pdfplumber   # тяжёлый импорт — только в обходе, не в каждом процессе API

    if len(data) > MAX_PDF_BYTES:
        raise ValueError("PDF слишком большой")
    pages = []
    with pdfplumber.open(io.BytesIO(data)) as pdf:
        if len(pdf.pages) > MAX_PDF_PAGES:
            raise ValueError("в PDF слишком много страниц")
        for page in pdf.pages:
            found = []
            for table in page.find_tables():
                rows = table.extract()
                if len(rows) > 400 or any(len(r) > 60 for r in rows):
                    continue          # не сетка расписания
                found.append({"rows": rows, "bboxes": [list(r.cells) for r in table.rows]})
            pages.append(found)
    return pages


def cell_text(value: Optional[str]) -> str:
    return re.sub(r"[ \t\xa0]+", " ", (value or "").replace("\r", "")).strip()


def one_line(value: Optional[str]) -> str:
    return re.sub(r"\s+", " ", (value or "").replace("\xa0", " ")).strip()


# Оговорки о датах внутри ячейки: «с 14.09», «по 07.12», «до 16.11», «14.09-25.10»,
# «29.09, 13.10», «с 18.09 по 27.11». Год берётся из семестра.
_DM = r"(\d{1,2})\.(\d{2})(?:\.(\d{4}|\d{2}(?!\d)))?"
_RANGE = re.compile(rf"(?<![\d.]){_DM}\s*[-–—]\s*{_DM}(?![\d.])")
_FROM = re.compile(rf"(?<![\w.])с\s+{_DM}(?![\d.])", re.I)
_UNTIL = re.compile(rf"(?<![\w.])(?:по|до)\s+{_DM}(?![\d.])", re.I)
_DATE = re.compile(rf"(?<![\d.]){_DM}\.?(?!\d)")


def _dm(day: str, month: str, year: Optional[str], first: date, last: date) -> Optional[date]:
    """Дата «дд.мм» внутри семестра [first, last]: год берём тот, при котором она в семестре."""
    try:
        if year:
            y = int(year) + (2000 if len(year) == 2 else 0)
            return date(y, int(month), int(day))
        for y in (first.year, last.year):
            candidate = date(y, int(month), int(day))
            if first - timedelta(days=7) <= candidate <= last + timedelta(days=7):
                return candidate
        return date(first.year, int(month), int(day))
    except ValueError:
        return None


def date_rules(text: str, first: date, last: date) -> tuple[Optional[date], Optional[date], Optional[set[date]], str]:
    """Оговорки о датах в тексте ячейки → (с, по, только эти даты, текст без оговорок).

    «только эти даты» — когда в ячейке перечислены отдельные дни («29.09, 13.10 лекции …»).
    """
    rest = text
    since = until = None
    only: Optional[set[date]] = None
    match = _RANGE.search(rest)
    if match:
        since = _dm(match.group(1), match.group(2), match.group(3), first, last)
        until = _dm(match.group(4), match.group(5), match.group(6), first, last)
        rest = rest[:match.start()] + " " + rest[match.end():]
    match = _FROM.search(rest)
    if match:
        since = _dm(match.group(1), match.group(2), match.group(3), first, last)
        rest = rest[:match.start()] + " " + rest[match.end():]
    match = _UNTIL.search(rest)
    if match:
        until = _dm(match.group(1), match.group(2), match.group(3), first, last)
        rest = rest[:match.start()] + " " + rest[match.end():]
    # Оставшиеся отдельные даты («29.09, 13.10 лекции …», «… 30.11, 14.12 343Г») — пара только в эти дни.
    found = set()
    for match in list(_DATE.finditer(rest)):
        value = _dm(match.group(1), match.group(2), match.group(3), first, last)
        # Только даты внутри семестра: «1.1» в «Математика 1.1» — не дата.
        if value is not None and first - timedelta(days=7) <= value <= last + timedelta(days=7):
            found.add(value)
            rest = rest.replace(match.group(0), " ", 1)
    if found:
        only = found
        rest = re.sub(r"\s*[,;]\s*(?=[,;]|\s|$)", " ", rest)
    rest = re.sub(r"\(\s*[-–,;]?\s*\)", " ", rest)          # «( )» после вырезанных дат
    return since, until, only, one_line(rest).strip(" ,;")


def semester_days(first: date, last: date, weekday: int, parity: Optional[int], odd_monday: date,
                  since: Optional[date] = None, until: Optional[date] = None,
                  only: Optional[set[date]] = None, skip: Iterable[date] = ()) -> list[date]:
    """Даты пары в семестре: день недели, чётность (1 — нечётная, 0 — чётная, None — каждую),
    рамки «с/по» и перечень дат. Нечётная — неделя, в которую входит odd_monday."""
    skipped = set(skip)
    if only:
        return sorted(d for d in only if first <= d <= last and d.weekday() == weekday and d not in skipped)
    start = max(first, since or first)
    stop = min(last, until or last)
    day = start + timedelta(days=(weekday - start.weekday()) % 7)
    out = []
    while day <= stop:
        week = (week_monday(day) - week_monday(odd_monday)).days // 7
        if day not in skipped and (parity is None or (week % 2 == 0) == (parity == 1)):
            out.append(day)
        day += timedelta(days=7)
    return out


TEACHER_TITLES = r"(?:проф\.|профессор|доц\.|доцент|ст\.\s*преп\.|с\.п\.|преп\.|асс\.|ассистент|зав\.\s*каф\.|к\.[а-яё]{1,3}\.н\.|д\.[а-яё]{1,3}\.н\.)"
# «Иванов И.И.», «Горбачева-Стрельникова М.М.», «Игнатенко О. А.»
TEACHER_NAME = r"[А-ЯЁ][а-яё]+(?:-[А-ЯЁ][а-яё]+)?\s+[А-ЯЁ]\.\s*(?:[А-ЯЁ]\.)?"


class GridCell:
    """Ячейка таблицы PDF с её охватом по строкам и столбцам сетки."""
    __slots__ = ("text", "r0", "r1", "c0", "c1", "bbox")

    def __init__(self, text, r0, r1, c0, c1, bbox):
        self.text, self.r0, self.r1, self.c0, self.c1, self.bbox = text, r0, r1, c0, c1, bbox

    def __repr__(self):
        return f"GridCell({self.text[:20]!r}, r{self.r0}-{self.r1}, c{self.c0}-{self.c1})"


class Grid(list):
    """Ячейки таблицы (list[GridCell]) плюс горизонтальные линии таблицы (y, x0, x1) — по ним
    видно, какие границы проходят через все столбцы (граница пары), а какие нет (неделя)."""
    hlines: list[tuple[float, float, float]] = []


def pdf_grids(data: bytes) -> list[Grid]:
    """Таблицы PDF как списки ячеек с охватом: объединённая ячейка Word — одна запись,
    растянутая на несколько строк (обе недели) или столбцов (несколько групп)."""
    import pdfplumber

    if len(data) > MAX_PDF_BYTES:
        raise ValueError("PDF слишком большой")
    grids = []
    with pdfplumber.open(io.BytesIO(data)) as pdf:
        if len(pdf.pages) > MAX_PDF_PAGES:
            raise ValueError("в PDF слишком много страниц")
        for page in pdf.pages:
            for table in page.find_tables():
                texts = table.extract()
                if len(texts) > 400 or not texts or len(texts[0]) > 60:
                    continue
                row_y = [(row.bbox[1], row.bbox[3]) for row in table.rows]
                col_x = [(col.bbox[0], col.bbox[2]) for col in table.columns]
                cells = Grid()
                x0, top, x1, bottom = table.bbox
                cells.hlines = [(round(edge["top"], 1), edge["x0"], edge["x1"]) for edge in page.edges
                                if edge.get("orientation") == "h" and top - 2 <= edge["top"] <= bottom + 2
                                and edge["x1"] >= x0 - 2 and edge["x0"] <= x1 + 2]
                for i, row in enumerate(table.rows):
                    for j, bbox in enumerate(row.cells):
                        if bbox is None or j >= len(texts[i]):
                            continue
                        r1 = max([k for k in range(i, len(row_y)) if row_y[k][1] <= bbox[3] + 1.5] or [i])
                        c1 = max([k for k in range(j, len(col_x)) if col_x[k][1] <= bbox[2] + 1.5] or [j])
                        cells.append(GridCell(cell_text(texts[i][j]), i, r1, j, c1, bbox))
                grids.append(cells)
    return grids


DAY_NAMES = ["ПОНЕДЕЛЬНИК", "ВТОРНИК", "СРЕДА", "ЧЕТВЕРГ", "ПЯТНИЦА", "СУББОТА", "ВОСКРЕСЕНЬЕ"]
DAY_SHORT = {"ПН": 0, "ВТ": 1, "СР": 2, "ЧТ": 3, "ПТ": 4, "СБ": 5, "ВС": 6}


def weekday_of(text: str) -> Optional[int]:
    """«ПОНЕДЕЛЬНИК», повёрнутая вертикальная подпись («КИНЬЛЕДЕНОП», «к/и/н…»), «Пн» → 0…6."""
    # «Чѐт.» у СибГИУ пишут через «ѐ» (U+0450) — без замены буква выпадала и выходило «ЧТ» (четверг).
    letters = re.sub(r"[^А-ЯЁа-яё]", "", (text or "").replace("ѐ", "е").replace("Ѐ", "Е")).upper().replace("Ё", "Е")
    if len(letters) < 2:
        return None
    if re.match(r"^(НЕ)?ЧЕТ(Н\w*)?$", letters):
        return None                  # «чёт.» / «нечёт.» — пометка недели, а не четверг
    for candidate in (letters, letters[::-1]):
        for index, name in enumerate(DAY_NAMES):
            if len(candidate) >= 4 and (name.startswith(candidate) or candidate.startswith(name)):
                return index
            # Обрезанная подпись на стыке страниц: «пят», «пон» (но не «чет» — это неделя).
            if len(candidate) == 3 and candidate != "ЧЕТ" and name.startswith(candidate):
                return index
        if candidate[:2] in DAY_SHORT and len(candidate) <= 3:
            return DAY_SHORT[candidate[:2]]
    return None


ROMAN = {"I": 1, "II": 2, "III": 3, "IV": 4, "V": 5, "VI": 6, "VII": 7, "VIII": 8, "IX": 9}
# Конец пары бывает с опечаткой через дефис: «18.00-19-30».
_TIME_SPAN = re.compile(r"(\d{1,2})[.:](\d{2})\s*[-–—]\s*(\d{1,2})[.:-](\d{2})")


def pair_label(text: str) -> Optional[tuple[int, str, str]]:
    """«II», «VII 18.00-19.30», «1 8.30-9.50», «13.40-15.10» → (номер пары, начало, конец)."""
    flat = one_line(text).replace("/", " ")
    if not flat:
        return None
    times = _TIME_SPAN.search(flat)
    start = end = ""
    if times:
        start = f"{int(times.group(1)):02d}:{times.group(2)}"
        end = f"{int(times.group(3)):02d}:{times.group(4)}"
        flat = (flat[:times.start()] + " " + flat[times.end():]).strip()
    head = flat.split(" ")[0].strip(".") if flat else ""
    number = ROMAN.get(head.upper()) or (int(head) if head.isdigit() and 0 < int(head) < 10 else 0)
    if not number and not start:
        return None
    if flat and not number and flat.split(" ")[0] not in ("", "пара"):
        return None
    return number, start, end


def despace(text: str) -> str:
    """Текст вразрядку из PDF («п р о ф . П о п о ва») — склеиваем серии одиночных букв."""
    def join(match):
        return match.group(0).replace(" ", "")
    # Кусок с цифры («8П») — аудитория после разрядки, его не приклеиваем.
    return re.sub(r"(?<!\S)(?:[^\s\d]\S? ){3,}[^\s\d]\S?(?!\S)", join, text)


_CANCEL_RE = re.compile(r"\(([^()]*?(?:не\s+будет|отмен\w*|не\s+проводится|переносится)[^()]*)\)", re.I)


def cancellations(text: str, first: date, last: date) -> tuple[str, set[date], str]:
    """«с 18.09 (25.09 семинара не будет) сем. …» → (текст без скобок, {25.09}, «25.09 семинара не будет»).

    Даты внутри такой оговорки — не «только в эти дни», а дни, когда пары НЕ будет."""
    skipped: set[date] = set()
    notes = []
    for match in _CANCEL_RE.finditer(text):
        notes.append(one_line(match.group(1)))
        for found in _DATE.finditer(match.group(1)):
            value = _dm(found.group(1), found.group(2), found.group(3), first, last)
            if value is not None:
                skipped.add(value)
    return _CANCEL_RE.sub(" ", text), skipped, "; ".join(notes)


def day_tokens(text: str) -> Optional[int]:
    """День недели по отдельному слову внутри склеенной ячейки («… ацинтяп 13.40-15.10 …»)."""
    for word in re.findall(r"[А-ЯЁа-яёѐ]{4,}", (text or "").replace("ѐ", "е")):
        found = weekday_of(word)
        if found is not None:
            return found
    return None


def assign_day_blocks(slots: list[tuple[int, int, str]], labels: list[tuple[int, int, int]],
                      carry: dict) -> list[tuple[int, int, Optional[int]]]:
    """Строки таблицы → дни недели, даже если подпись дня не распозналась.

    slots — пары по порядку строк: (первая строка, последняя, ключ порядка — «13:40» или «02»);
    labels — найденные подписи дней: (первая строка, последняя, день 0–6).
    Новый день начинается, когда ключ пары не больше предыдущего (время или номер пары начались
    заново) или когда с этой строки начинается подпись другого дня. День без подписи — следующий
    за предыдущим (или предыдущий от следующего); первая часть таблицы на новой странице без
    сброса времени — продолжение дня с прошлой страницы (carry: weekday, last_key).
    """
    blocks: list[list] = []          # [r0, r1, last_key, weekday|None]
    for r0, r1, key in sorted(slots):
        starts_label = next((wd for l0, l1, wd in labels if r0 <= l0 <= r1), None)
        new_day = not blocks or key <= blocks[-1][2] or (
            starts_label is not None and blocks[-1][3] is not None and starts_label != blocks[-1][3])
        if new_day:
            blocks.append([r0, r1, key, None])
        else:
            blocks[-1][1], blocks[-1][2] = max(blocks[-1][1], r1), key
        block = blocks[-1]
        for l0, l1, wd in labels:
            if l0 <= r1 and l1 >= r0 and block[3] is None:
                block[3] = wd
    if not blocks:
        return []
    # Продолжение дня с прошлой страницы: первый блок без подписи и без сброса времени.
    if blocks[0][3] is None and carry.get("weekday") is not None and carry.get("last_key") is not None \
            and sorted(slots)[0][2] > carry["last_key"]:
        blocks[0][3] = carry["weekday"]
    labelled = {id(block) for block in blocks if block[3] is not None}
    for index, block in enumerate(blocks):                 # вперёд: следующий за известным
        if block[3] is None and index and blocks[index - 1][3] is not None:
            block[3] = blocks[index - 1][3] + 1
    for index in range(len(blocks) - 2, -1, -1):           # назад: предыдущий перед известным
        if blocks[index][3] is None and blocks[index + 1][3] is not None:
            blocks[index][3] = blocks[index + 1][3] - 1
    if blocks[0][3] is None and carry.get("weekday") is not None:
        start = carry["weekday"] + 1
        for offset, block in enumerate(blocks):
            if block[3] is None:
                block[3] = start + offset
    for block in blocks:
        # Вычисленный день вне понедельника–субботы — не выдумываем: такой блок пропускаем.
        if id(block) not in labelled and block[3] is not None and not 0 <= block[3] <= 5:
            block[3] = None
    if blocks[-1][3] is not None:
        carry["weekday"], carry["last_key"] = blocks[-1][3], blocks[-1][2]
    # Блок тянется до начала следующего — ячейки между парами (пустые строки) тоже его.
    out = []
    for index, (r0, r1, _, wd) in enumerate(blocks):
        end = blocks[index + 1][0] - 1 if index + 1 < len(blocks) else 10 ** 6
        out.append((r0, max(r1, end), wd))
    return out


def full_width_lines(hlines: list[tuple[float, float, float]], spans: list[tuple[float, float]],
                     tolerance: float = 2.0,
                     tall: Optional[list[tuple[float, float, float, float]]] = None) -> list[float]:
    """y линий, которые проходят через все столбцы spans (x0, x1) — границы пар, а не недель.

    Линия может быть нарисована кусками (по ячейке) — столбец считается перечёркнутым, если
    куски на этой высоте закрывают не меньше 80% его ширины. tall — ячейки (x0, top, x1, bottom)
    на несколько пар («День самостоятельной работы» на весь вторник): там, где такая ячейка
    пересекает линию, её столбец линии не нужен — но хотя бы один столбец линию нести должен."""
    ys = sorted({y for y, _, _ in hlines})
    clusters: list[list[float]] = []
    for y in ys:
        if clusters and y - clusters[-1][-1] <= tolerance:
            clusters[-1].append(y)
        else:
            clusters.append([y])
    full = []
    for cluster in clusters:
        lo, hi = cluster[0] - tolerance / 2, cluster[-1] + tolerance / 2
        segments = [(a, b) for y, a, b in hlines if lo <= y <= hi]
        y_mid = sum(cluster) / len(cluster)
        ok, carried = True, 0
        for x0, x1 in spans:
            covered = sum(max(0.0, min(b, x1) - max(a, x0)) for a, b in segments)
            if covered >= 0.8 * (x1 - x0):
                carried += 1
                continue
            if not any(top + tolerance < y_mid < bottom - tolerance and min(cx1, x1) - max(cx0, x0) >= 0.8 * (x1 - x0)
                       for cx0, top, cx1, bottom in tall or ()):
                ok = False
                break
        if ok and carried:
            full.append(y_mid)
    return full
