"""УГЛТУ (Екатеринбург): расписание очной формы с https://usfeu.ru/sveden/schedule/ — PDF на группу или поток.

Страница расписания (Default.aspx/ajaxGetLstSpr, tip 1 — институты, tip 2 — группы с файлом) отдаёт
список файлов. Файл — сетка Excel: один лист на период, в шапке одна или несколько групп, по строкам
дни и пары, в ячейке «с 07.09 7 нед. Физика (лек)» и строка с преподавателем.

    «с DD.MM» — пара идёт с этой даты; «N нед.» — номер недели курса (справочно);
    строка без «с» — пара на весь период листа; тип — последние скобки («лек», «пр», «лаб»).

Разбираем только очную форму (в шапке страницы «очной формы обучения»). Заочную, очно-заочную и
колледж пока не берём: у них другая сетка (даты в ячейках, недели по строкам), см. memory.
"""
from __future__ import annotations

import asyncio
import json
import re
from datetime import date, timedelta
from typing import Any
from urllib.parse import quote

from provider_support import CrawlClient, ProviderUnavailable, SnapshotProvider, tolerant
import schedule_normalize
import source_formats

BASE = "https://usfeu.ru"
PAGE = BASE + "/sveden/schedule/"
AJAX = PAGE + "Default.aspx/ajaxGetLstSpr"
TITLE = "УГЛТУ"
YEAR = 2026
WEEKDAYS = ["Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота"]
MONTHS = {"января": 1, "февраля": 2, "марта": 3, "апреля": 4, "мая": 5, "июня": 6, "июля": 7,
          "августа": 8, "сентября": 9, "октября": 10, "ноября": 11, "декабря": 12}
FORMAT = "очной формы обучения"
PAGE_START = re.compile(r"с\s+(\d{1,2})(?:\s+по\s+\d{1,2})?\s+([а-яё]+)\s+(\d{4})")
LESSON_START = re.compile(r"^[сc]\s*(\d{1,2})\.(\d{2})\s+(\d{1,2})\s*нед\.?\s*(.*)$")
TYPE_AT_END = re.compile(r"^(.*?)\s*\(([^()]{1,30})\)\s*$")
PAIR_LABEL = re.compile(r"^(\d)\s*пара$")
TIME = re.compile(r"(\d{1,2})[.:](\d{2})")
TEACHER = re.compile(r"^[А-ЯЁ][а-яё]+(?:-[А-ЯЁ][а-яё]+)?\s+[А-ЯЁ]\.\s*[А-ЯЁ]?\.?"
                     r"(?:\s*,\s*[А-ЯЁ][а-яё]+(?:-[А-ЯЁ][а-яё]+)?\s+[А-ЯЁ]\.\s*[А-ЯЁ]?\.?)*$")
GROUP_CODE = re.compile(r"^([^\s(]+)")
TYPES = {"лек": "Лекция", "пр": "Практика", "пз": "Практика", "лаб": "Лабораторная работа"}
HORIZON_DAYS = 150

_PROVIDER = SnapshotProvider("usfeu", TITLE, max_age=3 * 86400, live=None)
SNAPSHOT = True
groups = _PROVIDER.groups
group_details = _PROVIDER.group_details
lessons = _PROVIDER.lessons
range_lessons = _PROVIDER.range_lessons


def _clean(value: Any) -> str:
    return source_formats.one_line(str(value or "")).replace("\n", " ")


def _lines(chars: list[dict]) -> list[str]:
    """Символы одной ячейки → строки текста (слова склеиваются по зазорам)."""
    rows: list[dict] = []
    for ch in sorted(chars, key=lambda c: (c["top"], c["x0"])):
        for row in rows:
            if abs(row["top"] - ch["top"]) < 2.5:
                row["chars"].append(ch)
                break
        else:
            rows.append({"top": ch["top"], "chars": [ch]})
    out = []
    for row in sorted(rows, key=lambda r: r["top"]):
        text, prev = "", None
        for ch in sorted(row["chars"], key=lambda c: c["x0"]):
            if prev is not None and ch["x0"] - prev["x1"] > 1.8 and not text.endswith(" ") and ch["text"] != " ":
                text += " "
            text += ch["text"]
            prev = ch
        text = re.sub(r"\s+", " ", text).strip()
        if text:
            out.append(text)
    return out


def _page_start(text: str) -> date | None:
    match = PAGE_START.search(text or "")
    if not match or match.group(2) not in MONTHS:
        return None
    try:
        return date(int(match.group(3)), MONTHS[match.group(2)], int(match.group(1)))
    except ValueError:
        return None


def _split_name(text: str) -> tuple[str, str]:
    match = TYPE_AT_END.match(text)
    if match:
        return match.group(1).strip(), match.group(2).strip()
    return text.strip(), ""


def _band_lessons(lines_: list[str], page_date: date) -> list[dict[str, Any]]:
    """Строки одной ячейки пары → список занятий (у каждого свой «с DD.MM», название, преподаватель)."""
    out: list[dict[str, Any]] = []
    current: dict[str, Any] | None = None
    for line in lines_:
        start = LESSON_START.match(line)
        if start:
            valid = date(page_date.year, int(start.group(2)), int(start.group(1)))
            current = {"valid": valid, "name": start.group(4), "teacher": ""}
            out.append(current)
        elif TEACHER.match(line) and current is not None:
            current["teacher"] = line
        elif current is None or current["teacher"]:
            current = {"valid": page_date, "name": line, "teacher": ""}
            out.append(current)
        else:
            current["name"] = f"{current['name']} {line}".strip()
    return out


def parse_pdf(data: bytes, wanted: set[str]) -> dict[str, list[dict[str, Any]]]:
    """Один PDF → {код группы: [занятия с днём недели, парой, датой начала и страницей]}."""
    import pdfplumber   # тяжёлый импорт только в обходе

    found: dict[str, list[dict[str, Any]]] = {}
    with pdfplumber.open(__import__("io").BytesIO(data)) as pdf:
        if len(pdf.pages) > source_formats.MAX_PDF_PAGES:
            raise ValueError("в PDF слишком много страниц")
        for page in pdf.pages:
            text = page.extract_text() or ""
            if FORMAT not in text:
                continue
            page_date = _page_start(text)
            tables = page.find_tables()
            if page_date is None or not tables:
                continue
            table = max(tables, key=lambda t: len(t.rows))
            rows = table.rows
            ext = table.extract()
            header = next((i for i, r in enumerate(ext) if any(c and "Аудитория" in c for c in r)), None)
            if header is None:
                continue
            columns = []
            for ci, cell in enumerate(ext[header]):
                code = _clean(cell).split(" ")[0] if cell else ""
                if code in wanted and ci + 1 < len(ext[header]) and "Аудитория" in _clean(ext[header][ci + 1]):
                    columns.append((code, rows[header].cells[ci], rows[header].cells[ci + 1]))
            if not columns:
                continue
            pairs = [(i, rows[i].bbox[1]) for i, r in enumerate(ext) if r[1] and PAIR_LABEL.match(_clean(r[1]))]
            day_bounds = [top for i, top in pairs if PAIR_LABEL.match(_clean(ext[i][1])).group(1) == "1"]
            chars = page.chars
            day_index = 0   # первая пара первой колонки — понедельник
            last_pair = 0
            for k, (i, top) in enumerate(pairs):
                number = int(PAIR_LABEL.match(_clean(ext[i][1])).group(1))
                if number <= last_pair:
                    day_index += 1
                last_pair = number
                bottom = pairs[k + 1][1] if k + 1 < len(pairs) else table.bbox[3]
                times = TIME.findall(_clean(ext[i][2]))
                if len(times) < 2:
                    continue
                start = f"{int(times[0][0]):02d}:{times[0][1]}"
                end = f"{int(times[-1][0]):02d}:{times[-1][1]}"
                weekday = day_index % len(WEEKDAYS)
                band = [c for c in chars if top <= (c["top"] + c["bottom"]) / 2 < bottom]
                for code, gcell, rcell in columns:
                    gx0, gx1 = gcell[0], rcell[0] - 0.5
                    rx0, rx1 = rcell[0] - 0.5, rcell[2]
                    subj = [c for c in band if gx0 <= c["x0"] < gx1]
                    room = _clean(" ".join(l for l in _lines([c for c in band if rx0 <= c["x0"] < rx1])))
                    for item in _band_lessons(_lines(subj), page_date):
                        name, kind = _split_name(_clean(item["name"]))
                        if not name:
                            continue
                        found.setdefault(code, []).append({
                            "weekday": weekday, "start": start, "end": end, "name": name,
                            "type": TYPES.get(kind.lower(), _clean(kind)) if kind else "", "teacher": _clean(item["teacher"]),
                            "room": room, "valid": item["valid"], "page": page_date,
                        })
    return found


def semester_end(day: date) -> date:
    """Последний день семестра страницы: осенний — 31 декабря, весенний — 30 июня."""
    return date(day.year, 12, 31) if day.month >= 8 else date(day.year, 6, 30)


def expand(lessons_by_page: list[tuple[date, list[dict[str, Any]]]]) -> dict[str, dict[str, list[dict[str, Any]]]]:
    """Страницы → {группа: {дата: [пары]}}. Страница действует от своей даты до следующей страницы."""
    days: dict[str, dict[str, list[dict[str, Any]]]] = {}
    ordered = sorted(lessons_by_page, key=lambda x: x[0])
    for index, (start, items) in enumerate(ordered):
        end = ordered[index + 1][0] if index + 1 < len(ordered) else start + timedelta(days=HORIZON_DAYS)
        end = min(end, semester_end(start) + timedelta(days=1))   # «на 1 семестр» не тянется на весну
        if end <= start:
            continue
        for day_offset in range((end - start).days):
            day = start + timedelta(days=day_offset)
            for item in items:
                if item["weekday"] != day.weekday() or day < item["valid"]:
                    continue
                pair = {"start": item["start"], "end": item["end"], "name": item["name"],
                        "type": item["type"], "teachers": [item["teacher"]] if item["teacher"] else [],
                        "room": item["room"]}
                group = item["group"]
                bucket = days.setdefault(group, {}).setdefault(day.isoformat(), [])
                bucket.append(pair)
    return days


async def _index(client: CrawlClient) -> tuple[dict[str, str], dict[str, str]]:
    """{группа: файл}, {группа: институт} — из списка на странице (tip 2 по институтам и курсам)."""
    async def call(qr: dict) -> dict:
        text = await client.request("POST", AJAX, json={"qr": qr}, headers={"Content-Type": "application/json; charset=utf-8"})
        return json.loads(json.loads(text)["d"])

    institutes = (await call({"tip": 1, "dlt": 0}))["el"]
    files: dict[str, str] = {}
    institute_of: dict[str, str] = {}
    pairs = [(index_, course) for index_ in range(len(institutes)) for course in range(1, 7)]
    fetched = await tolerant(pairs, lambda pair: call({"tip": 2, "dlt": 0, "inst": institutes[pair[0]]["id"],
                                                       "kurs": pair[1]}), what="институт и курс")
    for (index_, _course), data in fetched:
        inst = institutes[index_]
        for el in (data or {}).get("el") or []:
            name = _clean(el.get("name"))
            file = _clean(el.get("files"))
            code = GROUP_CODE.match(name)
            if not code or not file.lower().endswith(".pdf") or "," in file:
                continue
            key = code.group(1)
            files.setdefault(key, file)
            institute_of.setdefault(key, _clean(inst.get("name")))
    return files, institute_of


async def crawl(log=print, only: list[str] | None = None) -> dict[str, Any]:
    """Полный обход для html_sync.py: все PDF очной формы, по одному разу; группы — по названию листа."""
    async with CrawlClient(concurrency=2, pause=0.5, timeout=35, retries=2, proxy_key="usfeu",
                           direct_fallback=True) as client:
        files, institute_of = await _index(client)
        if not files:
            raise ProviderUnavailable("УГЛТУ не вернул список групп")
        wanted = set(files) if not only else {g.strip() for g in only}
        by_file: dict[str, set[str]] = {}
        for code, file in files.items():
            if code in wanted:
                by_file.setdefault(file, set()).add(code)
        log(f"УГЛТУ: групп {len(files)}, файлов к обходу {len(by_file)}")
        collected: dict[str, list[tuple[date, list[dict[str, Any]]]]] = {}
        failed: dict[str, str] = {}
        for number, (file, codes) in enumerate(sorted(by_file.items()), 1):
            try:
                raw = await client.request("GET", PAGE + "Documents/" + quote(file), binary=True)
                parsed = await asyncio.to_thread(parse_pdf, raw, codes)
            except Exception as error:  # noqa: BLE001 — сбой одного файла не роняет обход
                for code in codes:
                    failed[code] = str(getattr(error, "detail", error))[:120]
                continue
            for code, items in parsed.items():
                for item in items:
                    item["group"] = code
                    collected.setdefault(code, []).append((item["page"], [item]))
            if number % 50 == 0 or number == len(by_file):
                log(f"  {number}/{len(by_file)} файлов, запросов {client.pages}, сбоев {len(failed)}")
        result: dict[str, dict] = {}
        for code, pages in collected.items():
            merged: dict[date, list] = {}
            for page_date, items in pages:
                merged.setdefault(page_date, []).extend(items)
            result.update(expand_one(code, merged))
        details = [{"id": c, "name": c, "institute": institute_of.get(c, ""), "course": None} for c in sorted(files)]
        ranges = {c: span for c, d in result.items() if (span := source_formats.published_span(d))}
        return {"groups": {c: d for c, d in result.items() if d}, "failed": failed, "pages": client.pages,
                "expected": len(result), "ranges": ranges, "details": details,
                "network": client.stats, "notes": {"files": len(by_file)}}


def academic_year_start(today: date) -> date:
    """1 августа текущего учебного года: страницы старше — прошлогодние остатки в файле группы."""
    return date(today.year if today.month >= 8 else today.year - 1, 8, 1)


def expand_one(code: str, merged: dict[date, list[dict[str, Any]]], today: date | None = None) -> dict[str, dict[str, list]]:
    """Одна группа: страницы по датам → {группа: {дата: пары}}. Страницы прошлого учебного года пропускаются."""
    cutoff = academic_year_start(today or date.today())
    pages = [(d, items) for d, items in sorted(merged.items()) if d >= cutoff]
    return {code: expand(pages).get(code, {})}
