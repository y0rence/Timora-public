"""Preferred origin plus a local read-only timetable during an origin outage."""
from collections import OrderedDict
from contextlib import asynccontextmanager
from datetime import timedelta, datetime
import json
import os
from pathlib import Path
import time
from zipfile import BadZipFile

from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import JSONResponse, Response
import httpx
from starlette.concurrency import run_in_threadpool

import institutions
import mini_cors
import native_api as schedule
import schedule_normalize
from security import RequestSizeLimitMiddleware, rate_allowed
from standby_schedule import read

ORIGIN = os.getenv("TIMORA_STANDBY_ORIGIN", "https://timoratable.duckdns.org").rstrip("/")
BUNDLE = Path(os.getenv("TIMORA_STANDBY_BUNDLE", "/var/lib/timora-schedule/public-schedule.zip"))
REQUEST_LIMITS = OrderedDict()
OUTAGE_STATUSES = {502, 503, 504}
READ_PATHS = {"institutions", "groups", "schedule", "schedule/range", "exams", "status"}
ROOT_PATHS = {"health", "health/ready"}


@asynccontextmanager
async def lifespan(app):
    async with httpx.AsyncClient(timeout=httpx.Timeout(8, connect=3), trust_env=False,
                                 limits=httpx.Limits(max_connections=64, max_keepalive_connections=24)) as client:
        app.state.origin = client
        app.state.retry_at = 0.0
        yield


app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)
app.add_middleware(RequestSizeLimitMiddleware)


def _operation(path: str) -> str:
    if path in ROOT_PATHS:
        return path
    for prefix in ("api/mini/", "api/site/", "api/"):
        if path.startswith(prefix) and path[len(prefix):] in READ_PATHS:
            return path[len(prefix):]
    raise HTTPException(404)


def _snapshot_rows(data, institution, group, first, last):
    versions = data.get("groups", {})
    requested = schedule.canon_group(group)
    name = next((name for name in versions if schedule.canon_group(name) == requested), None)
    if name is None:
        raise HTTPException(503, "В резервной копии нет расписания этой группы.")
    details = versions[name]
    table = data.get("lessons", [])
    rows = {iso: schedule_normalize.api_lessons(institution, group, iso, [table[index] for index in indexes])
            for iso, indexes in details["dates"].items() if first.isoformat() <= iso <= last.isoformat()}
    if span := details.get("range"):
        for offset in range((last - first).days + 1):
            iso = (first + timedelta(days=offset)).isoformat()
            if span[0] <= iso <= span[1]:
                rows.setdefault(iso, [])
    return rows, details.get("verified_at") or data.get("generated_at")


def _official_rows(plan, exams, group, first, last):
    wanted = schedule.canon_group(group)
    if not wanted:
        raise HTTPException(400, "Группа не указана.")
    items = [row for row in plan if wanted in {schedule.canon_group(name) for name in schedule.item_groups(row)}]
    exam_days = schedule._winter_exam_rows(exams, wanted, first, last) if exams is not None else {}
    if not items and not any(exam_days.values()):
        raise HTTPException(503, "В резервной копии нет расписания этой группы.")
    rows = {}
    for offset in range((last - first).days + 1):
        day = first + timedelta(days=offset)
        official = exam_days.get(day.strftime("%d.%m.%Y"), [])
        if schedule._mini_winter_session(day):
            if exams is not None:
                rows[day.isoformat()] = [row.model_dump() for row in official]
        elif official or schedule.within_teaching_period(day):
            lessons = [schedule.lesson_from_item(row) for row in items if schedule.item_matches_day(row, day)]
            rows[day.isoformat()] = [row.model_dump() for row in schedule.dedupe_lessons(lessons + official)]
    return rows


def _fallback(operation, body):
    if operation in ROOT_PATHS:
        if not read(BUNDLE, "sibsutis.json"):
            raise HTTPException(503, "Резервное расписание ещё недоступно.")
        return {"ok": True, "service": "native-api", "standby": True, "preferredRegion": "nsk"}
    if operation == "status":
        read(BUNDLE, "sibsutis.json")
        return {"standby": True}
    if operation == "institutions":
        return {"items": institutions.public_list()}
    institution = str(body.get("institution") or institutions.DEFAULT_INSTITUTION)
    if not institutions.is_supported(institution):
        raise HTTPException(404, "Неизвестный вуз.")
    group = str(body.get("group") or "").strip()[:200]
    today = schedule.nsk_today()
    first = schedule.parse_payload_date(str(body.get("from") or body.get("date") or ""), today)
    last = schedule.parse_payload_date(str(body.get("to") or ""), first)
    first, last = sorted((first, last))
    last = min(last, first + timedelta(days=schedule.RANGE_MAX_DAYS))
    if operation == "exams":
        first, last = today - timedelta(days=31), today + timedelta(days=schedule.RANGE_MAX_DAYS)
    if institution == institutions.DEFAULT_INSTITUTION:
        stored = read(BUNDLE, "sibsutis.json")
        official = json.loads(stored.get("sibsutis_plan_schedule", "{}"))
        session = json.loads(stored.get("sibsutis_exam_schedule", "{}"))
        plan = official.get("schedule") or []
        if operation == "groups":
            return {"groups": [row.model_dump() for row in schedule.merge_groups(schedule.groups_from_plan(plan))]}
        if operation == "exams":
            if "schedule" not in session:
                raise HTTPException(503, "В резервной копии пока нет данных сессии.")
            exams = schedule.normalize_exam_items(session["schedule"], group)
            return {"exams": [row.model_dump() for row in exams if body.get("history") or row.status != "past"]}
        rows = _official_rows(plan, session.get("schedule"), group, first, last)
        published = official.get("saved_at")
    else:
        data = read(BUNDLE, institution + "_snapshot.json")
        if operation == "groups":
            details = {entry["id"]: entry for entry in data.get("details", [])}
            names = sorted(data.get("groups", {}))
            if not names:
                raise HTTPException(503, "В резервной копии нет групп этого вуза.")
            return {"groups": [details.get(name, {"id": name, "name": name}) for name in names]}
        rows, published = _snapshot_rows(data, institution, group, first, last)
    if operation == "exams":
        exams = schedule_normalize.assessments(institution, group, rows, today)
        return {"exams": [row for row in exams if body.get("history") or row["status"] != "past"]}
    if published:
        date_label = datetime.fromtimestamp(published, schedule.NSK).strftime("%d.%m.%Y")
        for lessons in rows.values():
            for lesson in lessons:
                lesson["note"] = " · ".join(filter(None, (lesson.get("note"), f"Резервное расписание от {date_label}")))
    if operation == "schedule":
        if first.isoformat() not in rows:
            raise HTTPException(503, "В резервной копии нет данных на эту дату.")
        return {"lessons": rows[first.isoformat()], "source": "standby", "snapshotAt": published}
    return {"days": {schedule.parse_payload_date(iso, today).strftime("%d.%m.%Y"): items
                     for iso, items in sorted(rows.items())}, "source": "standby", "snapshotAt": published}


@app.api_route("/{path:path}", methods=["GET", "POST", "HEAD", "OPTIONS"])
async def gateway(path: str, request: Request):
    operation = _operation(path)
    ip = request.headers.get("x-timora-edge-ip", "local")
    if not rate_allowed(REQUEST_LIMITS, ip, 300, 60):
        return JSONResponse({"detail": "Слишком много запросов"}, 429)
    raw = await request.body()
    cors = mini_cors.headers("/" + path, request.headers.get("origin", ""), preflight=request.method == "OPTIONS") or {}
    if request.method == "OPTIONS":
        return Response(status_code=204, headers=cors)
    if time.monotonic() >= request.app.state.retry_at:
        fields = {key: request.headers[key] for key in ("authorization", "content-type", "origin", "user-agent",
                                                        "x-api-key", "x-timora-client", "x-telegram-init-data")
                  if key in request.headers}
        fields["x-forwarded-for"] = ip
        try:
            response = await request.app.state.origin.request(request.method, f"{ORIGIN}/{path}",
                                                              params=request.query_params, content=raw, headers=fields)
            if response.status_code not in OUTAGE_STATUSES:
                headers = {key: response.headers[key] for key in ("content-type", "cache-control", "retry-after", "location")
                           if key in response.headers}
                return Response(response.content, status_code=response.status_code, headers={**headers, **cors})
        except httpx.RequestError:
            request.app.state.retry_at = time.monotonic() + 5
    try:
        body = json.loads(raw) if raw else dict(request.query_params)
        if not isinstance(body, dict):
            raise ValueError
    except (ValueError, RecursionError):
        return JSONResponse({"detail": "Некорректный запрос"}, 400, headers=cors)
    headers = {**cors, "Cache-Control": "no-store", "X-Timora-Standby": "1"}
    try:
        result = await run_in_threadpool(_fallback, operation, body)
    except HTTPException as error:
        return JSONResponse({"detail": error.detail}, error.status_code, headers=headers)
    except (OSError, BadZipFile):
        return JSONResponse({"detail": "Резервное расписание ещё недоступно."}, 503, headers=headers)
    return JSONResponse(result, headers=headers)
