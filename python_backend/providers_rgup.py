"""ЗСФ РГУП им. В.М. Лебедева (Новосибирск): расписание — файлы в публичной папке Облака Mail.ru.

Папка https://cloud.mail.ru/public/QikY/MNEL7hD2y («Расписание занятий 2026-2027 уч. год»):
  * «Юр.фак.» — PDF на семестр по группе: «251д 1 семестр 01.09-26.12.2026.pdf»;
  * «ФНО» (колледж) — Excel на несколько групп («Расписание групп 255К1-5.xlsx») и PDF.
Список файлов и ссылки на скачивание даёт публичное API облака (то же, что у страницы папки).

Таблица: день · время пары · «чет.»/«нечет.» · столбцы групп («группа 251д»). У каждой пары две
строки — чётная и нечётная неделя (подписаны в таблице); ячейка на обе строки — каждую неделю.
Какие недели чётные, вуз пишет в шапке: «четная с 31.08, 14.09, …», «нечетная с 07.09, 21.09, …».
В ячейке — оговорки о датах («с 14.09», «по 07.12», «29.09, 13.10»), вид занятия («лекции», «сем.»),
преподаватель с учёной степенью и аудитория («ауд. 205/2»). Онлайн-пары — со ссылкой на ktalk
или Телемост: место «онлайн», ссылка — в пояснении к паре.
Цветовых обозначений у вуза нет.
"""
from __future__ import annotations

import io
import json
import re
import zipfile
from datetime import date, datetime, timedelta, timezone
from typing import Any, Optional
from urllib.parse import quote, urlsplit

from provider_support import CrawlClient, ProviderUnavailable, SnapshotProvider, ru_holidays_between
import source_formats as sf

TITLE = "ЗСФ РГУП"
ROOT = "QikY/MNEL7hD2y"
API = "https://cloud.mail.ru/api/v2"
MAX_FILES = 200
MAX_FOLDERS = 60          # папок в облаке сейчас 3 (корень, ФНО, Юр.фак.); предел — от зацикливания
# Нерабочие праздничные дни берём из provider_support (фиксированные по ТК РФ — на любой год,
# переносы — по постановлениям): своя копия списка протухала после 12.06.2027.

_GROUP_RE = re.compile(r"группа\s+([0-9][0-9А-ЯЁа-яё\-, ]{1,20}[А-ЯЁа-яё0-9])", re.I)
_PARITY_RE = re.compile(r"^(не)?ч[её]т(?:н|\.|ная)?", re.I)
_TIME_RE = re.compile(r"^\s*(\d{1,2})[.:](\d{2})\s*[-–—]\s*(\d{1,2})[.:](\d{2})\s*$")
_WEEKS_RE = re.compile(r"(не)?ч[её]тная\s+с\s+((?:\d{1,2}\.\d{2}[,\s]*)+)", re.I)
_SEMESTER_RE = re.compile(r"с\s+(\d{1,2})\s+([а-яё]+)\s+(\d{4})\s*г?\.?\s+по\s+(\d{1,2})\s+([а-яё]+)\s+(\d{4})", re.I)
_FILE_SPAN_RE = re.compile(r"(\d{1,2})\.(\d{2})\s*[-–]\s*(\d{1,2})\.(\d{2})\.(\d{4})")
_MONTHS = {"января": 1, "февраля": 2, "марта": 3, "апреля": 4, "мая": 5, "июня": 6, "июля": 7, "августа": 8,
           "сентября": 9, "октября": 10, "ноября": 11, "декабря": 12}
_URL_RE = re.compile(r"https?://[^\s,;]+")
_ROOM_RE = re.compile(r"ауд\.?\s*([0-9]{1,4}[а-яa-z]?(?:/\d)?|[А-ЯЁа-яё][А-ЯЁа-яё. -]{1,30}?зал\w*)", re.I)
_DEGREE = r"(?:[кд]\.\s*[а-яё]{1,3}\.\s*н\.\s*)"
_TITLE = rf"(?:{_DEGREE}?(?:доцент|профессор|ст\.\s*преп\.?|преп\.?|ассистент|доц\.|проф\.)|{_DEGREE})"
_TEACHER_RE = re.compile(rf"(?:{_TITLE}\s*)+({sf.TEACHER_NAME})")
_KINDS = [(re.compile(r"(?<![А-ЯЁа-яё])(лекци[яи]|лекциии|лекц\.)(?![А-ЯЁа-яё])", re.I), "Лекция"),
          (re.compile(r"(?<![А-ЯЁа-яё])(сем\.|семинар\w*)(?![А-ЯЁа-яё])", re.I), "Семинар"),
          (re.compile(r"(?<![А-ЯЁа-яё])(практ\.|практическ\w*\s+заняти\w*)(?![А-ЯЁа-яё])", re.I), "Практическое занятие"),
          (re.compile(r"(?<![А-ЯЁа-яё])(экзамен|экз\.)(?![А-ЯЁа-яё])", re.I), "Экзамен"),
          (re.compile(r"(?<![А-ЯЁа-яё])(зач[её]т\s+с\s+оценкой|дифф?\.?\s*зач[её]т|зач[её]т)(?![А-ЯЁа-яё])", re.I), "Зачёт"),
          (re.compile(r"(?<![А-ЯЁа-яё])(консультаци[яи])(?![А-ЯЁа-яё])", re.I), "Консультация")]


def _today() -> date:
    return datetime.now(timezone(timedelta(hours=7))).date()


# ── Облако ───────────────────────────────────────────────────────────────────────

def _safe_download_base(url: str) -> str:
    """Адрес из ответа облака проверяем, прежде чем ходить по нему: только https и *.mail.ru.
    Иначе подменённый ответ API увёл бы обход на произвольный адрес (SSRF)."""
    parts = urlsplit(url or "")
    host = (parts.hostname or "").lower()
    if parts.scheme != "https" or not (host == "cloud.mail.ru" or host.endswith(".cloud.mail.ru")
                                       or host.endswith(".mail.ru")):
        raise ProviderUnavailable("облако вернуло неожиданный адрес скачивания")
    return url.rstrip("/")


async def list_files(fetch_json) -> list[dict[str, Any]]:
    """Все файлы папки рекурсивно: [{weblink, name, folder, mtime, size}]."""
    found, queue, visited = [], [(ROOT, "")], 0
    while queue and len(found) < MAX_FILES and visited < MAX_FOLDERS:
        weblink, folder = queue.pop(0)
        visited += 1
        body = (await fetch_json(f"{API}/folder?limit=500&weblink={quote(weblink)}")).get("body") or {}
        for item in body.get("list") or []:
            link = str(item.get("weblink") or "")
            if not link.startswith(ROOT + "/"):
                continue              # только внутри нашей папки
            name = str(item.get("name") or "")
            if item.get("type") == "folder":
                if folder.count("/") < 3 and len(queue) + visited < MAX_FOLDERS:
                    queue.append((link, f"{folder}/{name}".strip("/")))
            elif name.lower().endswith((".pdf", ".xlsx")) and len(found) < MAX_FILES:
                found.append({"weblink": link, "name": name, "folder": folder,
                              "mtime": item.get("mtime"), "size": item.get("size")})
    return found


# ── Шапка ────────────────────────────────────────────────────────────────────────

def parse_weeks(text: str) -> tuple[set[date], set[date]]:
    """«четная с 31.08, 14.09, …» / «нечетная с 07.09, …» → (понедельники чётных, нечётных)."""
    even, odd = set(), set()
    year = _today().year if _today().month >= 8 else _today().year - 1
    for match in _WEEKS_RE.finditer(text.replace("\n", " ")):
        target = odd if match.group(1) else even
        for day, month in re.findall(r"(\d{1,2})\.(\d{2})", match.group(2)):
            try:
                target.add(date(year if int(month) >= 8 else year + 1, int(month), int(day)))
            except ValueError:
                continue
    return even, odd


def parse_semester(text: str, filename: str) -> Optional[tuple[date, date]]:
    match = _SEMESTER_RE.search(text.replace("\n", " "))
    if match and match.group(2).lower() in _MONTHS and match.group(5).lower() in _MONTHS:
        try:
            return (date(int(match.group(3)), _MONTHS[match.group(2).lower()], int(match.group(1))),
                    date(int(match.group(6)), _MONTHS[match.group(5).lower()], int(match.group(4))))
        except ValueError:
            pass
    match = _FILE_SPAN_RE.search(filename)
    if match:
        end_year = int(match.group(5))
        try:
            last = date(end_year, int(match.group(4)), int(match.group(3)))
            first = date(end_year if int(match.group(2)) <= last.month else end_year - 1,
                         int(match.group(2)), int(match.group(1)))
            if first <= last:
                return first, last
        except ValueError:
            pass
    return None


# ── Текст ячейки ─────────────────────────────────────────────────────────────────

def _starts_lesson(line: str) -> bool:
    body = re.sub(rf"^(?:(?:с|по)\s+)?(?:{sf._DM}[\s,;]*)+(?:(?:с|по)\s+{sf._DM}\s*)*", "", line, flags=re.I).strip()
    return bool(re.match(r"(лекци|лекц\.|сем\.|семинар|практ|экзам|зач[её]т|консульт)", body, re.I)) or body != line.strip()


_NEXT_LESSON_RE = re.compile(
    r"\s*(?=(?:(?:с|по)\s+)?(?:\d{1,2}\.\d{2}[\s,;]*)*(?:(?:с|по)\s+\d{1,2}\.\d{2}\s*)*"
    r"(?:лекци|лекц\.|сем\.|семинар|практ|экзам|зач[её]т|консульт))", re.I)


def _split_inline(text: str) -> list[str]:
    """Две пары в одной строке: «… доцент Косых О.Е.   12.10, 26.10 лекции История России …» —
    новая пара начинается после преподавателя (и его аудитории/ссылки) с дат или вида занятия."""
    pieces, start = [], 0
    for match in _TEACHER_RE.finditer(text):
        tail = match.end()
        follow = re.match(r"(?:\s*ауд\.?\s*\S+|\s*https?://\S+)*", text[tail:])
        tail += follow.end() if follow else 0
        rest = text[tail:]
        if rest.strip() and _NEXT_LESSON_RE.match(rest):
            pieces.append(text[start:tail])
            start = tail
    pieces.append(text[start:])
    return [sf.one_line(p) for p in pieces if sf.one_line(p)]


def split_entries(text: str) -> list[str]:
    """Ячейка → пары: новая пара — строка с датами или видом занятия после строки с преподавателем/ссылкой."""
    entries, current, complete = [], [], False
    for line in [sf.one_line(part) for part in (text or "").split("\n")]:
        if not line:
            continue
        if current and complete and _starts_lesson(line):
            entries.append(" ".join(current))
            current, complete = [], False
        current.append(line)
        complete = complete or bool(_TEACHER_RE.search(line) or _ROOM_RE.search(line) or _URL_RE.search(line))
    if current:
        entries.append(" ".join(current))
    return [piece for entry in entries for piece in _split_inline(entry)]


def parse_entry(text: str, first: date, last: date) -> Optional[dict[str, Any]]:
    """«с 14.09 сем. Уголовное право. Общая часть. преп. Пясецкая И.С. ауд. 205/2» → пара."""
    urls = _URL_RE.findall(text)
    text = _URL_RE.sub(" ", text)
    text, canceled, cancel_note = sf.cancellations(text, first, last)
    since, until, only, rest = sf.date_rules(text, first, last)
    type_text = ""
    for pattern, label in _KINDS:
        match = pattern.search(rest)
        if match:
            type_text = label
            rest = rest[:match.start()] + " " + rest[match.end():]
            break
    teachers = list(dict.fromkeys(sf.one_line(m.group(1)) for m in _TEACHER_RE.finditer(rest)))
    rest = _TEACHER_RE.sub(" ", rest)
    rooms = [sf.one_line(m.group(1)) for m in _ROOM_RE.finditer(rest)]
    rest = _ROOM_RE.sub(" ", rest)
    rest = re.sub(rf"(?<![А-ЯЁа-яё]){_TITLE}", " ", rest)         # титулы без фамилии («преп.»)
    name = sf.one_line(rest).strip(" ,.;-–—/")
    if not name or len(name) < 3:
        return None
    note = ""
    if urls:
        note = "онлайн: " + " ".join(dict.fromkeys(urls))
        if not rooms:
            rooms = ["онлайн"]
    return {"name": name, "type": type_text, "teachers": teachers, "room": ", ".join(dict.fromkeys(rooms)),
            "note": note, "since": since, "until": until, "only": only,
            "canceled": canceled, "cancel_note": cancel_note}


# ── Таблица ──────────────────────────────────────────────────────────────────────

_GROUP_NAME_RE = re.compile(r"^(?:группа\s+)?([0-9]{2,4}[А-ЯЁа-яё0-9]{0,4}(?:[-–][0-9А-ЯЁа-яё]{1,4})?(?:,\s*\d[А-ЯЁа-яё]?)*)$", re.I)


def _header_groups(cells: list[sf.GridCell]) -> tuple[dict[int, str], int]:
    """Столбцы групп из шапки: строка со словом «время», правее — «группа 251д» или просто «348К1»."""
    marker = next((c for c in sorted(cells, key=lambda c: (c.r0, c.c0)) if c.text.lower().strip() == "время"), None)
    groups: dict[int, str] = {}
    bottom = -1
    for cell in cells:
        if marker is not None and not (cell.r0 <= marker.r1 and cell.r1 >= marker.r0 and cell.c0 > marker.c1):
            continue
        text = sf.one_line(cell.text)
        match = _GROUP_RE.search(text) or (_GROUP_NAME_RE.match(text) if marker is not None else None)
        if not match:
            continue
        name = match.group(1).replace(" ", "")
        for column in range(cell.c0, cell.c1 + 1):
            groups[column] = name
        bottom = max(bottom, cell.r1)
    return groups, bottom


def parse_grid(cells: list[sf.GridCell], first: date, last: date,
               carry: Optional[dict[str, Any]] = None) -> list[dict[str, Any]]:
    """Ячейки таблицы → записи шаблона {group, weekday, start, end, parity, …}.

    carry — состояние с прошлой страницы: таблица, перенесённая на следующую страницу, идёт
    без шапки, а день, начатый на прошлой странице, продолжается без подписи.
    """
    carry = carry if carry is not None else {}
    groups, header_bottom = _header_groups(cells)
    if groups:
        carry["groups"] = groups
    else:
        groups, header_bottom = carry.get("groups") or {}, -1
    if not groups:
        return []
    first_col = min(groups)
    times, labels, day_labels, megas, mega_slots = [], {}, [], [], []
    for cell in cells:
        if cell.r0 <= header_bottom or not cell.text:
            continue
        if cell.c0 < first_col <= cell.c1:
            # Склеенная pdfplumber ячейка поверх дня (рамка блока): подпись дня и время — внутри текста.
            found = sf.day_tokens(cell.text)
            if found is not None:
                day_labels.append((cell.r0, cell.r1, found))
            megas.append(cell)
            continue
        if cell.c1 >= first_col:
            continue
        span = _TIME_RE.match(cell.text.replace("\n", " "))
        if span:
            times.append((cell.r0, cell.r1, f"{int(span.group(1)):02d}:{span.group(2)}",
                          f"{int(span.group(3)):02d}:{span.group(4)}"))
            continue
        parity = _PARITY_RE.match(cell.text.strip())
        if parity:
            for row in range(cell.r0, cell.r1 + 1):
                labels[row] = 1 if parity.group(1) else 0
            continue
        weekday = sf.weekday_of(cell.text)
        if weekday is not None:
            day_labels.append((cell.r0, cell.r1, weekday))
    # Время пары, которое осталось только в тексте склеенной ячейки, занимает её строки без своей
    # ячейки времени: строки идут парами «чет./нечет.», времена — по порядку.
    for mega in megas:
        spans = [(f"{int(a):02d}:{b}", f"{int(c):02d}:{d}")
                 for a, b, c, d in re.findall(r"(\d{1,2})[.:](\d{2})\s*[-–—]\s*(\d{1,2})[.:](\d{2})", mega.text)]
        known = {start for t0, t1, start, _ in times if t0 <= mega.r1 and t1 >= mega.r0}
        missing = [span for span in spans if span[0] not in known]
        free = [row for row in range(mega.r0, mega.r1 + 1)
                if row > header_bottom and not any(t0 <= row <= t1 for t0, t1, _, _ in times)]
        runs: list[list[int]] = []
        for row in free:                         # подряд идущие строки без времени — по две на пару
            if runs and row == runs[-1][-1] + 1 and len(runs[-1]) < 2:
                runs[-1].append(row)
            else:
                runs.append([row])
        for (start, end), rows in zip(missing, runs):
            times.append((rows[0], rows[-1], start, end))
            mega_slots.append((mega, rows[0], rows[-1]))
    # У пары две строки «чет./нечет.»; если подпись одной утонула в склеенной ячейке — она обратная.
    for t0, t1, _, _ in times:
        if t1 == t0 + 1:
            if t0 in labels and t1 not in labels:
                labels[t1] = 1 - labels[t0]
            elif t1 in labels and t0 not in labels:
                labels[t0] = 1 - labels[t1]
    # Дни — по сбросу времени пар и подписям; подпись, которую PDF потерял, восстанавливается
    # по порядку дней (у 347д pdfplumber склеивал понедельник, вторник и четверг в одну ячейку).
    days = sf.assign_day_blocks([(t0, t1, start) for t0, t1, start, _ in times], day_labels, carry)
    # Ячейка, где только ссылка на онлайн-встречу, справа от лекции потока: это место той же
    # лекции, а группа этого столбца тоже на ней (колледж: лекции 255К1–4 + ссылка у 255К5).
    links = {(c.r0, c.r1, c.c0): c for c in cells
             if c.c0 >= first_col and c.r0 > header_bottom and c.text and not _URL_RE.sub("", c.text).strip()}
    records = []
    # Пара, текст которой остался только внутри склеенной ячейки (у 347д понедельник 17:10,
    # пятница 13:40). Текст режем по меткам времени: кусок после времени — пара этого времени.
    # На одной строке со временем — каждую неделю (в PDF он стоит посередине между «чет.» и
    # «нечет.»), после «нечет.» — нечётная, после «чет.» — чётная. Если та же пара есть отдельной
    # ячейкой, склеенную не берём — иначе вышел бы дубль.
    own_texts = [sf.one_line(c.text)[:40] for c in cells if c.c0 >= first_col and c.text]
    for mega, s0, s1 in mega_slots:
        slot = next(((start, end) for t0, t1, start, end in times if t0 == s0), None)
        day = next((d for d in days if d[0] <= s0 <= d[1]), None)
        if slot is None or day is None or day[2] is None:
            continue
        names = list(dict.fromkeys(groups[c] for c in range(first_col, mega.c1 + 1) if c in groups))
        segments = re.split(r"(\d{1,2}[.:]\d{2}\s*[-–—]\s*\d{1,2}[.:]\d{2})", mega.text)
        for index in range(1, len(segments), 2):
            span = re.match(r"(\d{1,2})[.:](\d{2})", segments[index])
            if f"{int(span.group(1)):02d}:{span.group(2)}" != slot[0]:
                continue
            pieces: list[list] = []
            for number, line in enumerate(segments[index + 1].split("\n")):
                words = [w for w in line.split(" ") if not (len(w) >= 4 and sf.weekday_of(w) is not None)]
                line = " ".join(words).strip()
                label = re.match(r"^(не)?ч[её]т\.?\s*(.*)$", line)
                if number == 0 and line and not label:
                    pieces.append([line, None])
                elif label and label.group(2):
                    pieces.append([label.group(2), 1 if label.group(1) else 0])
                elif line and not label and pieces:
                    pieces[-1][0] += " " + line
            for text, parity in pieces:
                for piece in split_entries(text):
                    flat = sf.one_line(piece)
                    if any(flat[:40] in own or own in flat for own in own_texts):
                        continue
                    entry = parse_entry(piece, first, last)
                    if entry is None:
                        continue
                    for name in names:
                        records.append({"group": name, "weekday": day[2], "start": slot[0], "end": slot[1],
                                        "parity": parity, **entry})
    for cell in cells:
        if cell.c0 < first_col or cell.r0 <= header_bottom or not cell.text or (cell.r0, cell.r1, cell.c0) in links:
            continue
        names = list(dict.fromkeys(groups[c] for c in range(cell.c0, cell.c1 + 1) if c in groups))
        link = links.get((cell.r0, cell.r1, cell.c1 + 1))
        text = cell.text
        online = ""
        if link is not None:
            names = list(dict.fromkeys(names + [groups[c] for c in range(link.c0, link.c1 + 1) if c in groups]))
            online = " ".join(dict.fromkeys(_URL_RE.findall(link.text)))
        day = next((d for d in days if d[0] <= cell.r0 <= d[1]), None)
        if not names or day is None or day[2] is None:
            continue
        for t0, t1, start, end in times:
            covered = [row for row in range(max(t0, cell.r0), min(t1, cell.r1) + 1)]
            if not covered:
                continue
            pair_rows = [row for row in range(t0, t1 + 1) if row in labels]
            seen = {labels[row] for row in covered if row in labels}
            parity = None if len(seen) != 1 or set(pair_rows) <= set(covered) else seen.pop()
            for piece in split_entries(text):
                entry = parse_entry(piece, first, last)
                if entry is None:
                    continue
                if online:           # ссылка из соседнего столбца — место всех пар этой ячейки
                    entry["note"] = "; ".join(filter(None, (entry["note"], "онлайн: " + online)))
                    entry["room"] = entry["room"] or "онлайн"
                for name in names:
                    records.append({"group": name, "weekday": day[2], "start": start, "end": end,
                                    "parity": parity, **entry})
    return records


def xlsx_grid(data: bytes) -> tuple[list[sf.GridCell], str]:
    """Excel → ячейки с охватом. Объединения — из файла; пара на обе недели, у которой
    текст разбит на две строки без границы между ними («сем. Физическая культура» /
    «ст. преп. Парафиенко…»), склеивается в одну ячейку на обе строки."""
    import openpyxl

    if len(data) > 5 * 1024 * 1024:
        raise ValueError("Excel слишком большой")
    # xlsx — это zip: маленький файл может распаковаться в гигабайты (zip-бомба). Считаем до загрузки.
    try:
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            unpacked = sum(info.file_size for info in archive.infolist())
    except zipfile.BadZipFile:
        raise ValueError("Excel повреждён") from None
    if unpacked > 60 * 1024 * 1024:
        raise ValueError("Excel слишком большой в распакованном виде")
    book = openpyxl.load_workbook(io.BytesIO(data), data_only=True)
    sheet = book.worksheets[0]
    if sheet.max_row > 400 or sheet.max_column > 80:
        raise ValueError("лист слишком большой")
    merged = {}
    for rng in sheet.merged_cells.ranges:
        if rng.max_row > 400 or rng.max_col > 80:
            raise ValueError("объединённая ячейка за пределами листа")   # иначе — миллиарды клеток в цикле
        merged[(rng.min_row, rng.min_col)] = (rng.max_row, rng.max_col)
        for row in range(rng.min_row, rng.max_row + 1):
            for col in range(rng.min_col, rng.max_col + 1):
                if (row, col) != (rng.min_row, rng.min_col):
                    merged[(row, col)] = None
    header_text = []
    cells: dict[tuple[int, int], sf.GridCell] = {}
    for row in sheet.iter_rows():
        for cell in row:
            key = (cell.row, cell.column)
            if merged.get(key, ()) is None:
                continue
            value = cell.value
            text = sf.cell_text(str(value)) if value is not None else ""
            if cell.row <= 12 and text:
                header_text.append(text)
            r1, c1 = merged.get(key) or (cell.row, cell.column)
            cells[key] = sf.GridCell(text, cell.row, r1, cell.column, c1, None)

    def boundary(row, col) -> bool:
        """Есть ли граница под строкой row в столбце col."""
        def side(cell, name):
            border = getattr(cell, "border", None)
            return getattr(getattr(border, name, None), "style", None)
        here = side(sheet.cell(row=row, column=col), "bottom")
        below = side(sheet.cell(row=row + 1, column=col), "top")
        return bool(here or below)

    def structural(text: str) -> bool:
        """Подписи таблицы (время, чётность, день, группа, «время») не склеиваются никогда."""
        flat = text.replace("\n", " ").strip()
        return bool(_TIME_RE.match(flat) or _PARITY_RE.match(flat) or _GROUP_RE.search(flat)
                    or sf.weekday_of(flat) is not None or flat.lower() == "время")

    for (row, col), cell in sorted(cells.items()):
        if not cell.text or cell.r1 != row or structural(cell.text):
            continue
        below = cells.get((row + 1, col))
        if below is None or below.c1 != cell.c1 or boundary(row, col) or structural(below.text):
            continue
        # Нет границы — это одна ячейка на две строки: текст продолжается ниже.
        cell.text = (cell.text + "\n" + below.text).strip()
        cell.r1 = below.r1
        below.text = ""
    return [c for c in cells.values() if c.text or True], "\n".join(header_text)


def odd_monday_from(even: set[date], odd: set[date], first: date) -> date:
    if odd:
        return min(odd)
    if even:
        return min(even) + timedelta(days=7)
    return sf.week_monday(first)


_ASSESSMENT_TITLE = re.compile(r"расписание\s+промежуточной\s+аттестации", re.I)
_ASSESSMENT_GROUP = re.compile(r"(?im)^\s*гр\.\s*([0-9][0-9а-яё-]{1,14})\b")
_ASSESSMENT_DATE = re.compile(r"(\d{1,2})\.(\d{2})\.(\d{4}|\d{2})")
_ASSESSMENT_TIME = re.compile(r"(\d{1,2})[.:](\d{2})")
_ASSESSMENT_SPAN = re.compile(
    r"(\d{1,2})\s+([а-яё]+)\s+(\d{4})\s*г\.?\s*[–—-]\s*"
    r"(\d{1,2})\s+([а-яё]+)\s+(\d{4})", re.I)
_ASSESSMENT_WEEKDAYS = ("пон", "втор", "сред", "четв", "пят", "суб", "воск")


def _assessment_period(text: str) -> Optional[tuple[date, date]]:
    span = parse_semester(text, "")
    match = _ASSESSMENT_SPAN.search(sf.one_line(text))
    if not span and match:
        a, am, ay, b, bm, by = match.groups()
        try:
            span = date(int(ay), _MONTHS[am.casefold()], int(a)), date(int(by), _MONTHS[bm.casefold()], int(b))
        except (KeyError, ValueError):
            return None
    return span if span and 0 <= (span[1] - span[0]).days <= 90 else None


def _assessment_day(text: str, weekday: str, period):
    match = _ASSESSMENT_DATE.fullmatch(text)
    if not match:
        return None, ""
    number, month, year = map(int, match.groups())
    try:
        printed = date(year if year >= 100 else 2000 + year, month, number)
    except ValueError:
        return None, ""
    if not period or period[0] <= printed <= period[1]:
        return printed, ""
    # В январских строках PDF встречается старый год. Используем дату только при
    # совпадении дня недели и однозначного места внутри напечатанного периода.
    for expected_year in range(period[0].year, period[1].year + 1):
        try:
            corrected = date(expected_year, month, number)
        except ValueError:
            continue
        if period[0] <= corrected <= period[1] and weekday.casefold().startswith(_ASSESSMENT_WEEKDAYS[corrected.weekday()]):
            return corrected, "Год уточнён по периоду и дню недели в расписании вуза."
    return None, ""


def _assessment_records(tables, default_period=None):
    result = []
    group, day = "", None
    period, date_note = default_period, ""
    for heading, rows in tables:
        names = _ASSESSMENT_GROUP.findall(heading)
        if names:
            group, day = names[-1], None
            period = _assessment_period(heading) or default_period
        for row in rows:
            if not group or len(row) != 7:
                continue
            date_text, weekday, time_text, kind, subject, teacher, room = map(sf.one_line, row)
            if date_text:
                day, date_note = _assessment_day(date_text, weekday, period)
            clock = _ASSESSMENT_TIME.fullmatch(time_text)
            if not day or not clock or not kind or not subject:
                continue
            hour, minute = map(int, clock.groups())
            if hour >= 24 or minute >= 60:
                continue
            if kind.casefold() == "консультация":
                kind = "Предэкзаменационная консультация"
            teachers = [match.group(1) for match in _TEACHER_RE.finditer(teacher)] or ([teacher] if teacher else [])
            online = _URL_RE.fullmatch(room)
            note = " · ".join(filter(None, (f"онлайн: {room}" if online else "", date_note)))
            result.append({"group": group, "date": day, "period": period, "start": f"{hour:02d}:{minute:02d}", "end": "",
                           "type": kind[0].upper() + kind[1:], "name": subject, "teachers": teachers,
                           "room": "онлайн" if online else room, "note": note})
    return result


def parse_assessment_pdf(data: bytes, period=None) -> list[dict[str, Any]]:
    """Связывает таблицу с ближайшей шапкой группы и читает опубликованные даты и время."""
    import pdfplumber

    with pdfplumber.open(io.BytesIO(data)) as pdf:
        def tables():
            for page in pdf.pages:
                top = 0
                for table in sorted(page.find_tables(), key=lambda item: item.bbox[1]):
                    y0, y1 = table.bbox[1], table.bbox[3]
                    heading = page.crop((0, top, page.width, y0)).extract_text() if y0 > top else ""
                    top = max(top, y1)
                    yield heading or "", table.extract()
        return _assessment_records(tables(), period)


def parse_file(name: str, data: bytes) -> tuple[list[dict[str, Any]], tuple[date, date], date]:
    """Файл → записи шаблона, семестр и понедельник нечётной недели."""
    if name.lower().endswith(".xlsx"):
        cells, header = xlsx_grid(data)
        grids = [cells]
    else:
        header = _pdf_text(data)
        if _ASSESSMENT_TITLE.search(header):
            records = parse_assessment_pdf(data, _assessment_period(header))
            if records:
                days = [record["date"] for record in records]
                semester = min(days), max(days)
                return records, semester, sf.week_monday(semester[0])
            # Часть файлов аттестации использует обычную недельную таблицу.
        grids = [cells for cells in sf.pdf_grids(data)]
        header = "\n".join(cell.text for cells in grids for cell in cells if cell.r0 <= 3) + "\n" + header
    semester = parse_semester(header, name)
    if semester is None:
        year = _today().year if _today().month >= 8 else _today().year - 1
        semester = (date(year, 9, 1), date(year, 12, 28))
    even, odd = parse_weeks(header)
    odd_monday = odd_monday_from(even, odd, semester[0])
    records, carry = [], {}
    for cells in grids:
        if len(cells) <= 3 and all(_WEEKS_RE.search(c.text) or not c.text for c in cells):
            continue                  # табличка «четная с … / нечетная с …» — это шапка, не расписание
        records.extend(parse_grid(cells, *semester, carry=carry))
    return records, semester, odd_monday


def _pdf_text(data: bytes) -> str:
    import pdfplumber

    if len(data) > sf.MAX_PDF_BYTES:
        raise ValueError("PDF слишком большой")
    with pdfplumber.open(io.BytesIO(data)) as pdf:
        if len(pdf.pages) > sf.MAX_PDF_PAGES:
            raise ValueError("в PDF слишком много страниц")
        return "\n".join((page.extract_text() or "") for page in pdf.pages[:2])


def expand(records, semester, odd_monday, out, ranges):
    first, last = semester
    assessment_windows = set()
    for record in records:
        group = record["group"]
        actual = record.get("date")
        if actual:
            key = actual.isoformat()
            assessment_windows.add((group, record.get("period") or (actual, actual)))
            lesson = {field: record[field] for field in ("start", "end", "name", "type", "teachers", "room", "note")}
            items = out.setdefault(group, {}).setdefault(key, [])
            if lesson not in items:
                items.append(lesson)
            continue
        span = ranges.setdefault(group, [first.isoformat(), last.isoformat()])
        span[0], span[1] = min(span[0], first.isoformat()), max(span[1], last.isoformat())
        canceled = record.get("canceled") or set()
        holidays = ru_holidays_between(first, last)
        dates = sf.semester_days(first, last, record["weekday"], record["parity"], odd_monday,
                                 record["since"], record["until"], record["only"], holidays)
        # Дни, когда вуз написал «пары не будет», тоже попадают в расписание — со статусом
        # «отменена», чтобы студент видел, что пару сняли, а не что её забыли.
        planned = sf.semester_days(first, last, record["weekday"], record["parity"], odd_monday,
                                   record["since"], record["until"], record["only"], holidays - canceled)
        lesson = {key: record[key] for key in ("start", "end", "name", "type", "teachers", "room", "note")}
        for day in planned:
            item = dict(lesson)
            if day in canceled:
                item.update(status="canceled", note="; ".join(filter(None, (lesson["note"], record.get("cancel_note")))))
            if day not in dates and day not in canceled:
                continue
            items = out.setdefault(group, {}).setdefault(day.isoformat(), [])
            if item not in items:
                items.append(item)
    # Между последним учебным окном и началом сессии могут быть неизвестные даты.
    # Записываем пустые дни только внутри отдельного опубликованного периода.
    for group, (start, stop) in assessment_windows:
        while start <= stop:
            out[group].setdefault(start.isoformat(), [])
            start += timedelta(days=1)


# ── Провайдер ────────────────────────────────────────────────────────────────────

_PROVIDER = SnapshotProvider("rgup", TITLE, max_age=3 * 86400)
SNAPSHOT = True
groups = _PROVIDER.groups
group_details = _PROVIDER.group_details
lessons = _PROVIDER.lessons
range_lessons = _PROVIDER.range_lessons


async def crawl(log=print, only: list[str] | None = None) -> dict[str, Any]:
    """Полный обход для html_sync.py: все файлы папки (~25 штук)."""
    # Файлы облако отдаёт со своего CDN: cloclo*.cloud.mail.ru → 301 → cloclo*.datacloudmail.ru.
    async with CrawlClient(concurrency=1, pause=0.5, proxy_key="rgup", timeout=60,
                           redirect_sites=("datacloudmail.ru",)) as client:
        async def fetch_json(url):
            try:
                return json.loads(await client.request("GET", url))
            except ValueError:
                raise ProviderUnavailable("облако вернуло не JSON") from None

        files = await list_files(fetch_json)
        if not files:
            raise ProviderUnavailable("в папке ЗСФ РГУП нет файлов расписания")
        dispatcher = await fetch_json(f"{API}/dispatcher")
        try:
            base = _safe_download_base(dispatcher["body"]["weblink_get"][0]["url"])
        except (KeyError, IndexError, TypeError):
            raise ProviderUnavailable("облако не дало адрес скачивания") from None
        log(f"ЗСФ РГУП: файлов {len(files)}")
        result, ranges, failed, faculties = {}, {}, {}, {}
        for item in files:
            try:
                data = await client.request("GET", f"{base}/{quote(item['weblink'])}", binary=True)
                records, semester, odd_monday = parse_file(item["name"], data)
                if not records:
                    failed[item["name"]] = "в файле не нашлось ни одной пары"
                    continue
                for record in records:
                    faculties.setdefault(record["group"], item["folder"])
                expand(records, semester, odd_monday, result, ranges)
            except Exception as error:  # noqa: BLE001
                failed[item["name"]] = str(getattr(error, "detail", error))[:120]
        for days in result.values():
            for items in days.values():
                items.sort(key=lambda lesson: (lesson["start"], lesson["name"]))
        if only:
            result = {name: days for name, days in result.items() if name in set(only)}
        labels = {"Юр.фак.": "Юридический факультет", "ФНО": "Факультет непрерывного образования (колледж)"}
        details = [{"id": name, "name": name, "institute": labels.get(faculties.get(name, ""), faculties.get(name, ""))}
                   for name in sorted(result)]
        return {"groups": result, "failed": failed, "pages": client.pages, "expected": len(files), "unit": "файлов",
                "ranges": ranges, "details": details, "network": client.stats, "notes": {"files": len(files)},
                # Один файл содержит несколько групп. По имени упавшего файла нельзя
                # сразу определить, какие группы в нём были.
                "allow_missing_groups_on_file_error": bool(failed)}
