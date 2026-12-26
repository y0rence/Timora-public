"""УГГУ (Екатеринбург): расписание с https://www.ursmu.ru/raspisanie-zanyatii — JSON страницы вуза.

Страница отдаёт список всех групп (`<li name="groupOption">`) и токен формы (`#csrfToken`, живёт в
сессии посетителя). Пары группы за период страница берёт так же, как берём мы:

    GET /api/getRaspInPeriod?name=<группа>&begin=2026-10-05&end=2026-10-11&type=stud
                            &typeWeek=select&csrf_token=<токен>
    → {"2026-10-05": [{"lesNum": "3", "subject": "История России", "type": "лекция",
                       "teacher": "преп.Кривонос И.И.", "cab": "2242", "subGroup": "", …}], …}

Время пары — по номеру, как в скрипте страницы (select.js, `times`). Ответ {"reload": true} —
токен устарел: берём страницу заново. Название предмета вуз обрезает до 100 знаков — так и отдаём.
Должность перед фамилией («ст.преп.», «доц.») убираем; «Кафедра Фк 2» — не человек, идёт в пояснение.
"""
from __future__ import annotations

import asyncio
import html
import json
import re
from datetime import date, timedelta
from typing import Any
from urllib.parse import urlencode

from provider_support import CrawlClient, ProviderUnavailable, SnapshotProvider
import source_formats

SITE = "https://www.ursmu.ru"
PAGE = SITE + "/raspisanie-zanyatii"
API = SITE + "/api/getRaspInPeriod"
TITLE = "УГГУ"
BELLS = {1: ("08:30", "10:00"), 2: ("10:15", "11:45"), 3: ("12:15", "13:45"), 4: ("14:00", "15:30"),
         5: ("15:40", "17:10"), 6: ("17:20", "18:50"), 7: ("18:55", "20:25"), 8: ("20:30", "22:00")}
DAYS_BACK = 14
DAYS_AHEAD = 150
_GROUP_RE = re.compile(r'<li[^>]*name="groupOption"[^>]*>([^<]{1,40})</li>')
_TOKEN_RE = re.compile(r'<input[^>]*id="csrfToken"[^>]*>')
_VALUE_RE = re.compile(r'value="([^"]*)"')
_POSITION = re.compile(r"^(?:[а-яё]{1,6}\.\s*)+")          # «ст.преп.», «доц.», «зав.каф.»
_PERSON = re.compile(r"^[А-ЯЁ][а-яё]+(?:-[А-ЯЁ][а-яё]+)?\s+[А-ЯЁ]\.\s*(?:[А-ЯЁ]\.?)?$")
_HEADERS = {"X-Requested-With": "XMLHttpRequest", "Referer": PAGE, "Accept": "application/json, text/javascript, */*"}


def parse_page(text: str) -> tuple[list[str], str]:
    """Страница расписания → (группы, токен формы)."""
    names = list(dict.fromkeys(source_formats.one_line(html.unescape(m)) for m in _GROUP_RE.findall(text or "")))
    tag = _TOKEN_RE.search(text or "")
    value = _VALUE_RE.search(tag.group(0)) if tag else None
    return [n for n in names if n], (html.unescape(value.group(1)) if value else "")


def teacher_of(raw: Any) -> tuple[str, str]:
    """«ст.преп.Германович Ю.Г.» → («Германович Ю.Г.», ""); не человек → ("", текст для пояснения)."""
    text = source_formats.one_line(str(raw or ""))
    name = _POSITION.sub("", text).strip()
    if _PERSON.match(name):
        return name, ""
    return "", text


def parse_period(data: Any) -> dict[str, list[dict[str, Any]]]:
    """Ответ /api/getRaspInPeriod → {yyyy-mm-dd: [пары во внутреннем виде schedule_normalize]}."""
    days: dict[str, list[dict[str, Any]]] = {}
    if not isinstance(data, dict):
        return days
    for day, items in data.items():
        if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", str(day)) or not isinstance(items, list):
            continue
        for item in items:
            if not isinstance(item, dict):
                continue
            try:
                number = int(str(item.get("lesNum") or "").strip())
            except ValueError:
                continue
            name = source_formats.one_line(item.get("subject"))
            if number not in BELLS or not name:
                continue
            teacher, other = teacher_of(item.get("teacher"))
            start, end = BELLS[number]
            days.setdefault(day, []).append({
                "start": start, "end": end, "name": name, "type": source_formats.one_line(item.get("type")),
                "teachers": [teacher] if teacher else [], "room": source_formats.one_line(item.get("cab")),
                "subgroup": source_formats.one_line(str(item.get("subGroup") or "")), "note": other,
            })
        if day in days:
            days[day].sort(key=lambda lesson: (lesson["start"], lesson["name"]))
    return days


def _window(today: date | None = None) -> tuple[str, str]:
    today = today or date.today()
    first = source_formats.week_monday(today) - timedelta(days=DAYS_BACK)
    return first.isoformat(), (today + timedelta(days=DAYS_AHEAD)).isoformat()


class _Session:
    """Токен формы страницы; один на обход, обновляется, если сайт ответил «перезагрузите страницу»."""
    def __init__(self, client: CrawlClient):
        self.client, self.token, self.lock = client, "", asyncio.Lock()

    async def groups(self) -> list[str]:
        names, self.token = parse_page(await self.client.request("GET", PAGE))
        return names

    async def refresh(self, stale: str) -> None:
        async with self.lock:
            if self.token == stale:
                _, self.token = parse_page(await self.client.request("GET", PAGE))

    async def period(self, group: str) -> dict[str, list[dict[str, Any]]]:
        first, last = _window()
        for _ in range(2):
            token = self.token
            query = urlencode({"name": group, "begin": first, "end": last, "type": "stud",
                               "typeWeek": "select", "csrf_token": token})
            text = await self.client.request("GET", f"{API}?{query}", headers=_HEADERS)
            try:
                data = json.loads(text)
            except ValueError:
                data = None
            if isinstance(data, dict) and data.get("reload"):
                await self.refresh(token)
                continue
            if not isinstance(data, dict):
                raise ProviderUnavailable("УГГУ вернул не расписание (сайт поменял формат?)")
            return parse_period(data)       # {"message": …} — у группы нет пар в периоде
        raise ProviderUnavailable("УГГУ не принял токен страницы")


# Обход раз в двое суток → снимок годен трое суток. Живого запроса нет: сайт выдаёт пары только
# в сессии с токеном страницы, а запросы студентов идут через общий кэш без сессии.
async def _live_groups() -> list[str]:
    """Пока снимка нет: список групп — со страницы расписания (один запрос), чтобы поиск работал сразу."""
    async with CrawlClient(concurrency=1, pause=0.4, proxy_key="ursmu", timeout=60) as client:
        names, _ = parse_page(await client.request("GET", PAGE))
    if not names:
        raise ProviderUnavailable("УГГУ не вернул список групп. Попробуйте позже.")
    return sorted(names)


async def _live(group: str) -> dict[str, list[dict[str, Any]]]:
    """Пока снимка нет: пары одной группы — со страницы сайта, как при обходе."""
    async with CrawlClient(concurrency=1, pause=0.4, proxy_key="ursmu", timeout=60) as client:
        session = _Session(client)
        if group not in await session.groups():
            raise ProviderUnavailable("Группа отсутствует в расписании УГГУ. Обновите список групп.")
        days = await session.period(group)
    if not days:
        raise ProviderUnavailable("На сайте УГГУ пока нет расписания этой группы.")
    return days


_PROVIDER = SnapshotProvider("ursmu", TITLE, max_age=3 * 86400, live=_live, live_groups=_live_groups)
SNAPSHOT = True
groups = _PROVIDER.groups
group_details = _PROVIDER.group_details
lessons = _PROVIDER.lessons
range_lessons = _PROVIDER.range_lessons


async def crawl(log=print, only: list[str] | None = None) -> dict[str, Any]:
    """Полный обход для html_sync.py: страница (список групп и токен) и по запросу на группу."""
    async with CrawlClient(concurrency=2, pause=0.4, proxy_key="ursmu", timeout=60) as client:
        session = _Session(client)
        names_all = await session.groups()
        if not names_all or not session.token:
            raise ProviderUnavailable("УГГУ не вернул список групп")
        names = names_all if not only else [n for n in names_all if n in set(only)]
        log(f"УГГУ: групп на сайте {len(names_all)}, к обходу {len(names)}")
        result, ranges, failed, done = {}, {}, {}, 0

        async def one(name: str):
            nonlocal done
            try:
                days = await session.period(name)
                result[name] = days
                span = source_formats.published_span(days)
                if span:
                    ranges[name] = span
            except Exception as error:  # noqa: BLE001 — сбой одной группы не роняет обход
                failed[name] = str(getattr(error, "detail", error))[:120]
            done += 1
            if done % 100 == 0 or done == len(names):
                log(f"  {done}/{len(names)} групп, запросов {client.pages}, сбоев {len(failed)}")

        await asyncio.gather(*(one(name) for name in names))
        empty = [name for name, days in result.items() if not days]
        return {"groups": {n: d for n, d in result.items() if d}, "failed": failed, "pages": client.pages,
                "expected": len(names) - len(empty), "ranges": ranges,
                "network": client.stats, "notes": {"groups_without_lessons": len(empty)}}
