"""Импорт плана, переносов и экзаменов СибГУТИ через ЭИОС."""
from __future__ import annotations

import asyncio
import gzip
import json
import os
import sqlite3
import sys
import time
from collections import defaultdict
from contextlib import closing
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from typing import Optional

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import eios_client  # noqa: E402
import institutions  # noqa: E402
import runtime_config  # noqa: E402
import users  # noqa: E402
import field_crypto  # noqa: E402
import sqlite_db  # noqa: E402

DB = os.environ.get("DB_PATH", "/opt/timora/data/native.sqlite3")
DATA_DIR = Path(DB).parent
BACKUP_DIR = DATA_DIR / "plan-backups"
REPORT_PATH = DATA_DIR / "sibsutis_sync_last.json"
KEEP_BACKUPS = 12
FACT_KEEP_DAYS = 30
EXAM_KEEP_DAYS = 400            # сервер отдаёт экзамены за последний год — старше не храним
SESSION_DAYS = 31               # сессия — месяц после конца теоретического обучения
CREDENTIALS_KEY = "sibsutis_sync_credentials"
REQUEST_PAUSE = float(os.environ.get("EIOS_SYNC_PAUSE", "0.15"))
RETRIES = 3
# Сайт вуза не отвечает (бывает по ночам и в выходные) — ждём и пробуем снова, в пределах TimeoutStartSec службы
# (6000 с): 3 попытки за 30 минут + полный сбор ~20 минут. Дальше — запасные запуски таймера днём.
RETRY_MINUTES = tuple(int(m) for m in os.environ.get("SYNC_RETRY_MINUTES", "10,20").split(",") if m.strip())
NSK = timezone(timedelta(hours=7))
WEEKDAYS = ("Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота", "Воскресенье")


def log(message: str) -> None:
    print(f"[{datetime.now(NSK):%H:%M:%S}] {message}", flush=True)


def month_span(first: date, last: date) -> list[tuple[int, int]]:
    months, y, m = [], first.year, first.month
    while (y, m) <= (last.year, last.month):
        months.append((y, m))
        y, m = (y + 1, 1) if m == 12 else (y, m + 1)
    return months


def teaching_end(base: date) -> date:
    sib = institutions.get()
    return date.fromisoformat(runtime_config.get("SCHEDULE_TEACHING_END", sib.get("teaching_end") or "") or
                              (base + timedelta(days=120)).isoformat())


def semester_months() -> tuple[list[tuple[int, int]], date]:
    """Месяцы от начала семестра до конца теоретического обучения включительно."""
    sib = institutions.get()
    base = date.fromisoformat(runtime_config.get("SCHEDULE_PARITY_BASE", sib["parity_base"]))
    first = base + timedelta(days=6)        # база — понедельник недели 1 сентября, может быть в августе
    return month_span(first, teaching_end(base)), base


def session_months(months: list[tuple[int, int]], base: date) -> list[tuple[int, int]]:
    """Месяцы сессии, не попавшие в семестр: с них берём только экзамены и факт по датам."""
    end = teaching_end(base)
    return [ym for ym in month_span(end, end + timedelta(days=SESSION_DAYS)) if ym not in months]


def is_exam_row(row: dict) -> bool:
    """Экзамены, предэкзаменационные консультации и зачёты с оценкой — как в прежнем API сессии."""
    kind = str(row.get("TYPE_LESSON") or "").lower().replace("ё", "е")
    return "экзамен" in kind or kind.startswith("зачет с оценкой")


def exam_key(row: dict) -> tuple:
    """Одинаковые строки схлопываем; экзамен комиссии (разные преподаватели) остаётся целиком."""
    return (str(row.get("GROUP") or "").strip(), str(row.get("DATE_BEGIN") or "")[:16],
            str(row.get("DISCIPLINE") or "").strip().lower(), str(row.get("TYPE_LESSON") or "").strip().lower(),
            str(row.get("SUBGROUP") or ""), str(row.get("CLASSROOM") or "").strip().lower(),
            str(row.get("TEACHER") or "").strip().lower())


def exams_from_facts(facts: dict[str, dict[str, list[dict]]], *, exam_section: bool = False) -> list[dict]:
    rows = []
    for iso, groups in facts.items():
        for group, lessons in groups.items():
            for row in lessons:
                if is_exam_row(row) or (exam_section and str(row.get("TYPE_LESSON") or "").casefold().startswith("консул")):
                    begin = str(row.get("DATE_BEGIN") or "").replace("T", " ")[:19]
                    rows.append(dict(row, GROUP=row.get("GROUP") or group, DATE_BEGIN=begin, ID="",
                                     WEEK_DAY=row.get("WEEK_DAY") or WEEKDAYS[date.fromisoformat(iso).weekday()]))
    return rows


def exam_scope(group: str, month: str) -> tuple[str, str]:
    return "".join(char for char in str(group or "").casefold() if char.isalnum()), month


def merge_exams(old_rows: list[dict], fresh: list[dict], today: date,
                covered: set[tuple[str, str]] | None = None) -> list[dict]:
    """Прошлые экзамены храним (вуз убирает прошедшие дни с сайта), будущие — только свежие.

    Экзамен, которого больше нет в свежем сборе, с будущей даты пропадает: его перенесли
    или отменили.
    """
    today_iso, oldest = today.isoformat(), (today - timedelta(days=EXAM_KEEP_DAYS)).isoformat()
    merged: dict[tuple, dict] = {}
    for row in old_rows:
        day = str(row.get("DATE_BEGIN") or "")[:10]
        if day >= oldest and (day < today_iso or (
                covered is not None and exam_scope(row.get("GROUP"), day[:7]) not in covered)):
            merged[exam_key(row)] = row
    for row in fresh:
        if str(row.get("DATE_BEGIN") or "")[:10] >= oldest:
            merged[exam_key(row)] = row
    return sorted(merged.values(), key=lambda row: tuple(str(row.get(f) or "") for f in
                                                          ("DATE_BEGIN", "GROUP", "DISCIPLINE", "TEACHER")))


def parity_word(day: date, base: date) -> str:
    base_monday = base - timedelta(days=base.weekday())
    return "Нечетная" if ((day - base_monday).days // 7) % 2 == 0 else "Четная"


def lesson_key(row: dict) -> tuple:
    return (str(row.get("WEEK_DAY")), str(row.get("WEEK")), str(row.get("DATE_BEGIN") or "")[11:16],
            str(row.get("DISCIPLINE") or "").strip().lower(), str(row.get("TYPE_LESSON") or "").strip().lower(),
            str(row.get("CLASSROOM") or "").strip().lower())


def credentials() -> tuple[str, str]:
    """Логин и пароль аккаунта синхронизации.

    Сначала — отдельная запись синхронизации: её не стирает кнопка «Забыть» в
    мини-аппе (из-за этого 23.09.2026 обновление расписания чуть не остановилось).
    Если её нет — пароль из профиля владельца, как раньше.
    """
    login = os.environ.get("EIOS_SYNC_LOGIN", "").strip()
    if not login:
        raise SystemExit("EIOS_SYNC_LOGIN не задан: синхронизация не выбирает аккаунт сама")
    users.configure(DB)
    db = sqlite_db.connect(DB, timeout=30, row=False)
    own = db.execute("SELECT value FROM settings WHERE key=?", (CREDENTIALS_KEY,)).fetchone()
    if own:
        stored = json.loads(own[0])
        password = users.decrypt(stored.get("password_enc"))
        if str(stored.get("login") or "").lower() == login.lower() and password:
            return login, password
        log("отдельный пароль синхронизации не подошёл к EIOS_SYNC_LOGIN — беру пароль из профиля")
    # Логин в базе зашифрован: ищем по слепому индексу (регистр не важен).
    row = db.execute(
        "SELECT eios_login, eios_password_enc FROM users WHERE eios_login_idx=? "
        "AND eios_password_enc IS NOT NULL LIMIT 1", (field_crypto.blind(login, "eios_login"),)).fetchone()
    if not row:
        raise SystemExit("пароль ЭИОС для EIOS_SYNC_LOGIN не сохранён на сервере — "
                         "запустите tools/set_eios_sync_password.sh")
    password = users.decrypt(row[1])
    if not password:
        raise SystemExit("пароль ЭИОС не расшифровался (USER_DATA_KEY?)")
    return row[0], password


async def collect(login: str, password: str, months: list[tuple[int, int]],
                  extra_months: list[tuple[int, int]] = ()) -> dict:
    """months — шаблон и факт; extra_months (сессия) — только факт: шаблона там нет."""
    current = datetime.now(NSK).date()
    current_month = (current.year, current.month)

    async def worker(session):
        groups = await eios_client._search_groups(session)
        only = {g.strip() for g in os.environ.get("EIOS_SYNC_ONLY", "").split(",") if g.strip()}
        if only:    # проверочный прогон по нескольким группам — ничего не записывает
            groups = {name: ident for name, ident in groups.items() if name in only}
        all_months = list(months) + [ym for ym in extra_months if ym not in months]
        log(f"групп на сайте: {len(groups)}, месяцев: {len(all_months)} → страниц: {len(groups) * len(all_months)}")
        templates: dict[str, dict[tuple[int, int], list[dict]]] = {}
        facts: dict[str, dict[str, list[dict]]] = defaultdict(dict)
        exam_rows = []
        exam_coverage: set[tuple[str, str]] = set()
        failed: dict[str, str] = {}
        session_missing: set[str] = set()
        pages = 0
        started = time.time()
        for number, (name, ident) in enumerate(sorted(groups.items()), 1):
            per_month: dict[tuple[int, int], list[dict]] = {}
            for year, month in all_months:
                # Месяц экзаменационной сессии (не «session» — так зовут соединение с ЭИОС:
                # флаг затирал его, и со второго месяца сбор падал на bool.request).
                exam_month = (year, month) not in months
                html_text = None
                for attempt in range(1, RETRIES + 1):
                    try:
                        html_text = await eios_client.fetch_schedule_page(session, ident, month)
                        break
                    except eios_client.EiosAuthError:
                        log("сессия ЭИОС истекла — вхожу заново")
                        await eios_client._login(session, login, password)
                    except eios_client.EiosError as error:
                        if attempt == RETRIES and not exam_month:
                            failed[name] = f"{year}-{month:02d}: {error}"
                        await asyncio.sleep(2 * attempt)
                if html_text is None:
                    if exam_month:
                        session_missing.add(f"{year}-{month:02d}")
                    continue
                pages += 1
                shown = eios_client.page_month(html_text)
                if shown and shown != (year, month):
                    # Месяц сессии сайт может ещё не показывать (другой год) — это не сбой сбора.
                    if exam_month:
                        session_missing.add(f"{year}-{month:02d}")
                    else:
                        failed[name] = f"вместо {year}-{month:02d} пришла страница {shown[0]}-{shown[1]:02d}"
                    continue
                if not exam_month:
                    per_month[(year, month)] = eios_client._parse_schedule_page(html_text, name)
                for iso, rows in eios_client.parse_fact_days(html_text, name).items():
                    facts[iso][name] = rows
                exam_days = eios_client.parse_exam_days(html_text, name)
                if exam_days is not None:
                    exam_coverage.add(exam_scope(name, f"{year}-{month:02d}"))
                    exam_rows.extend(exams_from_facts({iso: {name: rows} for iso, rows in exam_days.items()}, exam_section=True))
                await asyncio.sleep(REQUEST_PAUSE)
            templates[name] = per_month
            if number % 40 == 0 or number == len(groups):
                rate = number / max(1.0, time.time() - started)
                log(f"{number}/{len(groups)} групп, страниц {pages}, сбоев {len(failed)}, "
                    f"осталось ~{(len(groups) - number) / max(rate, 0.01) / 60:.1f} мин")
        return {"groups": groups, "templates": templates, "facts": dict(facts), "failed": failed,
                "pages": pages, "current_month": current_month, "session_missing": sorted(session_missing),
                "exam_rows": exam_rows, "exam_coverage": exam_coverage}

    return await eios_client._bulk_session(login, password, worker)


def build_plan(result: dict, months: list[tuple[int, int]], base: date):
    """Шаблон семестра + даты, где шаблон месяца отличается от основного."""
    plan_rows: list[dict] = []
    month_overrides: dict[str, dict[str, list[dict]]] = defaultdict(dict)
    differing = 0
    main_month = result["current_month"] if result["current_month"] in months else months[0]
    for name, per_month in result["templates"].items():
        if not per_month:
            continue
        reference = per_month.get(main_month) or next(iter(per_month.values()))
        plan_rows.extend(reference)
        signature = sorted(map(lesson_key, reference))
        for (year, month), rows in per_month.items():
            if sorted(map(lesson_key, rows)) == signature:
                continue
            differing += 1
            # Шаблон этого месяца другой — фиксируем его как расписание на каждую дату месяца.
            day = date(year, month, 1)
            while day.month == month:
                if day.weekday() < 6:
                    wanted_day, wanted_week = WEEKDAYS[day.weekday()], parity_word(day, base)
                    dated = [dict(row, DATE_BEGIN=f"{day.isoformat()} {str(row.get('DATE_BEGIN'))[11:19]}", WEEK="")
                             for row in rows if row.get("WEEK_DAY") == wanted_day and row.get("WEEK") == wanted_week]
                    month_overrides[day.isoformat()][name] = dated
                day += timedelta(days=1)
    return plan_rows, month_overrides, differing


def upsert(db: sqlite3.Connection, key: str, value) -> None:
    db.execute("INSERT INTO settings(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                (key, json.dumps(value, ensure_ascii=False, separators=(",", ":"))))


def store_dated(db: sqlite3.Connection, prefix: str, fresh: dict[str, dict[str, list[dict]]],
                today: str, fetched: set[str], replace_months: set[str]) -> None:
    """Записи ЭИОС на даты: `<prefix>:<yyyy-mm-dd>` = {"groups": {группа: строки}}.

    Прошлые даты дополняем (история переносов не теряется, даже если сайт её уберёт). С сегодняшнего
    дня в скачанных месяцах источник правды — сайт: у группы, которая скачалась без сбоев, пропавшая
    запись значит отменённый перенос, и он не должен висеть в расписании. Группы со сбоем не трогаем.
    """
    keys = set(fresh)
    keys.update(row[0].split(":", 1)[1] for row in db.execute(
        "SELECT key FROM settings WHERE key >= ? AND key < ?", (f"{prefix}:{today}", f"{prefix};")))
    for iso in sorted(keys):
        stored = db.execute("SELECT value FROM settings WHERE key=?", (f"{prefix}:{iso}",)).fetchone()
        merged = (json.loads(stored[0]).get("groups") or {}) if stored else {}
        if iso >= today and iso[:7] in replace_months:
            merged = {name: rows for name, rows in merged.items() if name not in fetched}
        merged.update(fresh.get(iso, {}))
        if merged:
            upsert(db, f"{prefix}:{iso}", {"saved_at": time.time(), "groups": merged})
        elif stored:
            db.execute("DELETE FROM settings WHERE key=?", (f"{prefix}:{iso}",))


def apply(plan_rows: list[dict], facts: dict[str, dict[str, list[dict]]], report: dict,
          exam_rows: list[dict] = (), month_overrides: dict[str, dict[str, list[dict]]] | None = None,
          fetched: set[str] = frozenset(), replace_months: set[str] = frozenset(),
          exam_coverage: set[tuple[str, str]] | None = None) -> None:
    db = sqlite_db.connect(DB, timeout=60, row=False)
    db.execute("PRAGMA journal_mode=WAL")
    old_raw = db.execute("SELECT value FROM settings WHERE key='sibsutis_plan_schedule'").fetchone()
    old = json.loads(old_raw[0]) if old_raw else {"schedule": []}

    BACKUP_DIR.mkdir(parents=True, exist_ok=True)
    if old_raw:
        with gzip.open(BACKUP_DIR / f"plan-{datetime.now(NSK):%Y%m%d-%H%M%S}.json.gz", "wt", encoding="utf-8") as fh:
            fh.write(old_raw[0])
        for stale in sorted(BACKUP_DIR.glob("plan-*.json.gz"))[:-KEEP_BACKUPS]:
            stale.unlink(missing_ok=True)

    courses = {}
    for row in old.get("schedule", []):
        if row.get("COURSE"):
            courses.setdefault(str(row.get("GROUP")).strip(), row["COURSE"])
    for row in plan_rows:
        if not row.get("COURSE"):
            row["COURSE"] = courses.get(str(row.get("GROUP")).strip(), "")

    before, after = defaultdict(set), defaultdict(set)
    for row in old.get("schedule", []):
        before[str(row.get("GROUP")).strip()].add(lesson_key(row))
    for row in plan_rows:
        after[str(row.get("GROUP")).strip()].add(lesson_key(row))
    common = set(before) & set(after)
    report["changes"] = {
        "groups_changed": sum(1 for g in common if before[g] != after[g]),
        "lessons_added": sum(len(after[g] - before[g]) for g in common),
        "lessons_removed": sum(len(before[g] - after[g]) for g in common),
        "groups_new": sorted(set(after) - set(before))[:20],
        "groups_gone": sorted(set(before) - set(after))[:20],
    }

    today = datetime.now(NSK).date().isoformat()
    # Факт — только пары с записью на дату (сервер кладёт его поверх шаблона), шаблон месяца — весь день.
    store_dated(db, "sibsutis_fact", facts, today, set(fetched), set(replace_months))
    store_dated(db, "sibsutis_month", month_overrides or {}, today, set(fetched), set(replace_months))
    cutoff = (datetime.now(NSK).date() - timedelta(days=FACT_KEEP_DAYS)).isoformat()
    report["facts_pruned"] = sum(db.execute(
        "DELETE FROM settings WHERE key >= ? AND key < ?", (f"{prefix}:", f"{prefix}:{cutoff}")).rowcount
        for prefix in ("sibsutis_fact", "sibsutis_month"))

    saved_at = time.time()
    upsert(db, "sibsutis_plan_schedule", {"saved_at": saved_at, "schedule": plan_rows, "source": "eios"})
    upsert(db, "sibsutis_plan_status", {"saved_at": saved_at, "available": True})

    store_exam_snapshot(db, list(exam_rows), exam_coverage, report)
    report["day_cache_removed"] = db.execute(
        "DELETE FROM settings WHERE key LIKE 'day:%' AND substr(key, -10) >= ?", (today,)).rowcount
    db.execute("DELETE FROM settings WHERE key LIKE 'teacher_pattern:%'")
    db.commit()
    db.close()


def store_exam_snapshot(db, fresh: list[dict], covered: set[tuple[str, str]] | None, report: dict) -> None:
    old = db.execute("SELECT value FROM settings WHERE key='sibsutis_exam_schedule'").fetchone()
    old_rows = (json.loads(old[0]).get("schedule") or []) if old else []
    today = datetime.now(NSK).date()
    exams = merge_exams(old_rows, fresh, today, covered)
    saved_at = time.time()
    upsert(db, "sibsutis_exam_schedule", {"saved_at": saved_at, "schedule": exams, "source": "eios"})
    upsert(db, "sibsutis_exam_status", {"saved_at": saved_at})
    report["exams"] = {"collected": len(fresh), "stored": len(exams),
                       "upcoming": sum(1 for row in exams if str(row.get("DATE_BEGIN"))[:10] >= today.isoformat())}


def is_unreachable(error: Optional[BaseException]) -> bool:
    """Сайт вуза не ответил (сеть, прокси, таймаут) — в отличие от неверного пароля или ошибки в коде."""
    return isinstance(error, eios_client.EiosError) and not isinstance(error, eios_client.EiosAuthError)


def unreachable_text(error: Optional[BaseException], attempts: int) -> str:
    """Для утренней сводки: что случилось и что видят студенты."""
    saved = ""
    try:
        with closing(sqlite_db.connect(DB, timeout=30, row=False)) as db:
            row = db.execute("SELECT value FROM settings WHERE key='sibsutis_plan_status'").fetchone()
        stamp = float(json.loads(row[0]).get("saved_at") or 0) if row else 0.0
        if stamp:
            saved = datetime.fromtimestamp(stamp, NSK).strftime(" от %d.%m %H:%M")
    except (sqlite3.Error, ValueError, TypeError, AttributeError):
        pass
    return (f"сайт СибГУТИ не отвечает (попыток: {attempts}, последняя в {datetime.now(NSK):%H:%M}). "
            f"У студентов расписание прошлого сбора{saved}; запасной запуск днём повторит сбор сам.")


def already_done_today() -> bool:
    """Сегодня (по НСК) уже был удачный сбор — запасному запуску таймера делать нечего."""
    if os.environ.get("EIOS_SYNC_FORCE") == "1":
        return False
    try:
        last = json.loads(REPORT_PATH.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return False
    return bool(last.get("applied")) and str(last.get("started", ""))[:10] == datetime.now(NSK).date().isoformat()


def main() -> int:
    exam_only = os.environ.get("EIOS_SYNC_EXAMS_ONLY") == "1"
    if not exam_only and already_done_today() and not os.environ.get("EIOS_SYNC_ONLY"):
        log("сегодня расписание уже собрано — запасной запуск не нужен (принудительно: EIOS_SYNC_FORCE=1)")
        return 0
    started = time.time()
    months, base = semester_months()
    extra = session_months(months, base)
    if exam_only:
        today = datetime.now(NSK).date()
        months, extra = [], month_span(today, today + timedelta(days=31))
    report: dict = {"started": datetime.now(NSK).isoformat(timespec="seconds"),
                    "months": [f"{y}-{m:02d}" for y, m in months],
                    "session_months": [f"{y}-{m:02d}" for y, m in extra], "applied": False}
    try:
        login, password = credentials()
    except SystemExit as error:
        # Отчёт пишем и здесь: по нему утренняя сводка владельцу видит, что сбор стоит.
        report["error"] = str(error)
        if not exam_only:
            REPORT_PATH.write_text(json.dumps(report, ensure_ascii=False, indent=1))
        raise
    result, error = None, None
    for attempt, wait in enumerate((0,) + RETRY_MINUTES, 1):
        if wait:
            log(f"сайт СибГУТИ не ответил ({error}) — новая попытка через {wait} мин")
            time.sleep(wait * 60)
        try:
            result = asyncio.run(collect(login, password, months, extra))
            break
        except eios_client.EiosAuthError as failure:     # пароль не подошёл — ждать бесполезно
            error = failure
            break
        except eios_client.EiosError as failure:         # нет связи с сайтом вуза — подождём
            error = failure
        except Exception as failure:
            error = failure
            break
    report["attempts"] = attempt
    if result is None:
        report["error"] = unreachable_text(error, attempt) if is_unreachable(error) else \
            f"сбор прерван: {type(error).__name__}: {error}"
        report["unreachable"] = is_unreachable(error)
        log(report["error"])
        if not exam_only:
            REPORT_PATH.write_text(json.dumps(report, ensure_ascii=False, indent=1))
        return 1

    coverage = result.get("exam_coverage", set())
    if exam_only:
        if not coverage:
            log("Вуз не подтвердил ни одного месяца экзаменов, прежнее расписание сохранено.")
            return 1
        if os.environ.get("EIOS_SYNC_ONLY"):
            log(f"Проверка без записи: месяцев по группам {len(coverage)}, событий {len(result['exam_rows'])}")
            return 0
        with closing(sqlite_db.connect(DB, timeout=60, row=False)) as db, db:
            db.execute("BEGIN IMMEDIATE")
            store_exam_snapshot(db, result["exam_rows"], coverage, report)
        log(f"Экзамены обновлены: групп {len(result['groups'])}, месяцев по группам {len(coverage)}, "
            f"предстоящих событий {report['exams']['upcoming']}")
        return 0

    plan_rows, month_overrides, differing = build_plan(result, months, base)
    if os.environ.get("EIOS_SYNC_ONLY"):
        sample = {}
        for name in result["templates"]:
            rows = [r for r in plan_rows if r.get("GROUP") == name]
            sample[name] = {
                "template_rows": len(rows),
                "thursday": sorted({(r["WEEK"], r["DATE_BEGIN"][11:16], r["DISCIPLINE"][:30], r["CLASSROOM"])
                                    for r in rows if r.get("WEEK_DAY") == "Четверг"}),
                "facts": {iso: [(r["DATE_BEGIN"][11:16], r["DISCIPLINE"][:30], r["CLASSROOM"]) for r in g.get(name, [])]
                          for iso, g in result["facts"].items() if name in g},
            }
        print(json.dumps({"pages": result["pages"], "failed": result["failed"], "months_differing": differing,
                          "groups": sample}, ensure_ascii=False, indent=1))
        return 0

    groups_total = len(result["groups"])
    groups_with_lessons = len({str(r.get("GROUP")).strip() for r in plan_rows})
    report.update(
        groups_total=groups_total, groups_with_lessons=groups_with_lessons, pages=result["pages"],
        rows=len(plan_rows), failed=result["failed"], month_templates_differing=differing,
        fact_dates={iso: len(groups) for iso, groups in sorted(result["facts"].items())},
        session_missing=result.get("session_missing", []),
    )

    with closing(sqlite_db.connect(DB, timeout=30, row=False)) as db:
        previous = db.execute("SELECT value FROM settings WHERE key='sibsutis_plan_schedule'").fetchone()
    previous_groups = len({str(r.get("GROUP")).strip() for r in json.loads(previous[0]).get("schedule", [])}) if previous else 0
    problems = []
    if not plan_rows:
        problems.append("план пустой")
    if previous_groups and groups_with_lessons < 0.9 * previous_groups:
        problems.append(f"групп с парами {groups_with_lessons}, было {previous_groups}")
    if len(result["failed"]) > max(5, groups_total * 0.02):
        problems.append(f"не скачано групп: {len(result['failed'])}")
    if problems:
        report["error"] = "сбор неполный, прежний план оставлен: " + "; ".join(problems)
        log(report["error"])
    else:
        from_facts = [row for row in exams_from_facts(result["facts"])
                      if exam_scope(row["GROUP"], row["DATE_BEGIN"][:7]) not in coverage]
        apply(plan_rows, result["facts"], report, [*result.get("exam_rows", []), *from_facts],
              month_overrides=dict(month_overrides),
              fetched=set(result["templates"]) - set(result["failed"]),
              exam_coverage=coverage,
              replace_months={f"{year}-{month:02d}" for year, month in months})
        report["applied"] = True
        log(f"план обновлён: {len(plan_rows)} строк, {groups_with_lessons} групп, изменения {report['changes']}")

    report["seconds"] = round(time.time() - started)
    report["finished"] = datetime.now(NSK).isoformat(timespec="seconds")
    REPORT_PATH.write_text(json.dumps(report, ensure_ascii=False, indent=1))
    log(f"готово за {report['seconds']} с, фактов на даты: {report['fact_dates']}")
    return 0 if report["applied"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
