"""Проверка и сохранение снимков расписания вузов."""
from __future__ import annotations

import asyncio
import fcntl
import importlib
import json
import os
import re
import sys
import time
from collections import Counter
from datetime import datetime, timedelta, timezone
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import provider_support  # noqa: E402
import schedule_normalize  # noqa: E402

NSK = timezone(timedelta(hours=7))
# Узнаваемые форматы аудиторий. Всё, что не подошло, попадает в отчёт на ручную проверку.
_NSTU_ROOM = (
    r"\d{1,2}[а-я]?-\d{1,4}[а-я]?(-\d)?"          # 1-235, 4-3, 3б-125, 3б-241а
    r"|\d{1,2}[а-я]?-\"[^\"]+\""                  # 2-"Богатырь"
    r"|[а-яё]{2,14}-\d{1,3}[а-я]?"                # библиотека-406, НАЗ-204
    r"|спорткомплекс|лыжная база|бассейн|дот|тир|манеж|кл\d"
    r"|академгородок|ияф|илф|ифп|сибнии"          # выездные площадки институтов СО РАН
    r"|вебинар|моок|онлайн-курс|лаб\.[а-яё. ]+"
)
# Онлайн-аудитории НГУАДИ сайт пишет по-разному: «WEB 216», «WEB 218(3)», «WEB 411(+)», «WEB(+)(+)».
_NSUADA_ROOM = r"\d{1,4}[а-яa-z]?|WEB\s*\d{0,4}(\s*\((\d+|\+)\))*|с/з"
_KUZSTU_ROOM = (
    r"\d{3,4}[а-яё]?"                              # 1302, 1318а, 7301г, 0309
    r"|\d\s*лекционная|лекционная"                 # «2 лекционная»
    r"|актовый зал|дис[а-яё.]*|онлайн"             # «Дист», «дист», «дис» — дистанционно
    r"|лыж/б|с/зал[^,]*|спорт[а-яё]*|бассейн|манеж|тир"   # «с/зал 2кор (ауд.2223)»
    r"|пл\.\s*[А-ЯЁа-яё-]+"
)
_SGUPS_ROOM = (
    r"\d{1,2}/(Л-)?\d{2,4}[а-яё]?"                 # 1/164, 2/Л-319, 1/999а
    r"|ДС/Дом спорта|в\.з\./д\.а\."
)
_NSUEM_ROOM = (
    r"\d-\d{2,4}(/\d)?[а-яё]?"                     # 2-111, 2-206а, 3-300/1
    r"|(неизв\.\s*)?\d-Сп\.зал|\d-Акт\.з\.|неизв\."  # «неизв. 3-Сп.зал», «2-Акт.з.»
    r"|(ВКС|Ид\.?:|СДО).*"                          # онлайн: «ВКС в СДО МУДЛ», «Ид.: … код …»
)
_NGAU_ROOM = r"[А-ЯЁ]{1,3}-?\d{1,4}[А-ЯЁа-яё]?|СПЗ"   # Д-232, Д-231А, А-2, А2, НК-423, СПЗ (спортзал)
ROOM_PATTERNS = {
    "sgups": re.compile(rf"^({_SGUPS_ROOM})(,\s*({_SGUPS_ROOM}))*$", re.I),
    "nsuem": re.compile(rf"^({_NSUEM_ROOM})(,\s*({_NSUEM_ROOM}))*$", re.I),
    "ngau": re.compile(rf"^({_NGAU_ROOM})$"),
    "nstu": re.compile(rf"^({_NSTU_ROOM})(,\s*({_NSTU_ROOM}))*$", re.I),
    "nsuada": re.compile(rf"^({_NSUADA_ROOM})(,\s*({_NSUADA_ROOM}))*$", re.I),
    "kuzstu": re.compile(rf"^({_KUZSTU_ROOM})(,\s*({_KUZSTU_ROOM}))*$", re.I),
}


def log(message: str) -> None:
    print(f"[{datetime.now(NSK):%H:%M:%S}] {message}", flush=True)


# Поля пары, которые снимок хранит (пустые не пишем): старые парсеры отдают teacher строкой,
# новые — teachers списком плюс подгруппа, смысл типа, статус, пояснение и корпус.
SNAPSHOT_FIELDS = ("start", "end", "name", "type", "teacher", "teachers", "room", "building", "groups",
                   "subgroup", "kind", "status", "note")
_TIME = re.compile(r"^\d{2}:\d{2}$")
# НГТУ пишет время и без ведущего нуля («9:00-10:30»). Живой путь (schedule_normalize.prepare)
# такие пары принимает и сам дополняет ноль, а снимок раньше молча выбрасывал их как «битые».
_TIME_LOOSE = re.compile(r"^(\d{1,2}):(\d{2})$")
# Сколько пар может «пропасть» по сравнению с прошлым снимком, прежде чем обход сочтём
# подозрительным: сайт отдал пустые страницы, поменялась вёрстка. Конец семестра
# так не выглядит — пары там исчезают постепенно, а не за двое суток.
MAX_LESSON_DROP = 0.5
# Сколько суток группа, которую вуз сам больше не показывает (исчезла из каталога или
# отдаёт страницу без пар), остаётся в снимке со старым расписанием. Срок считается от
# первого обхода, где группы не оказалось: метка missing_since в её записи в снимке.
GROUP_GRACE_DAYS = 14


def lesson_key(item: dict) -> tuple:
    teachers = item.get("teacher") or ", ".join(item.get("teachers") or [])
    return (item.get("start", ""), item.get("name", "").lower(), item.get("type", ""), teachers,
            item.get("subgroup", ""))


def clean_lesson(item: dict) -> dict | None:
    """Пара для снимка; None — запись битая (нет времени или названия) и в снимок не идёт."""
    clean = {}
    for field in SNAPSHOT_FIELDS:
        value = item.get(field)
        if isinstance(value, (list, tuple)):
            value = [str(v).strip() for v in value if str(v).strip()]
        elif value is not None:
            value = str(value).strip()
        if value:
            clean[field] = value
    for field in ("start", "end", "name", "type", "room"):
        clean.setdefault(field, "")      # прежние провайдеры читают эти поля напрямую
    for field in ("start", "end"):
        loose = _TIME_LOOSE.match(clean[field])
        if loose:
            clean[field] = f"{int(loose.group(1)):02d}:{loose.group(2)}"    # «9:00» → «09:00»
    if clean.get("teacher") is None and "teachers" not in clean:
        clean["teacher"] = ""
    if not clean["name"] or not _TIME.match(clean["start"]) or (clean["end"] and not _TIME.match(clean["end"])):
        return None
    return clean


class SyncLock:
    """Один обход вуза за раз: таймер и ручной запуск не должны писать снимок одновременно."""
    def __init__(self, path: Path):
        self.path, self.handle = path, None

    def __enter__(self):
        self.handle = open(self.path, "w")
        try:
            fcntl.flock(self.handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            self.handle.close()
            raise SystemExit(f"обход {self.path.stem} уже идёт — этот запуск пропущен")
        return self

    def __exit__(self, *exc):
        fcntl.flock(self.handle, fcntl.LOCK_UN)
        self.handle.close()


def _crawl(provider, only: list[str] | None):
    """provider.crawl(log[, only]) — новые парсеры умеют обходить только выбранные группы."""
    import inspect
    if only and "only" in inspect.signature(provider.crawl).parameters:
        return provider.crawl(log, only=only)
    return provider.crawl(log)


def main(institution: str, dry_run: bool = False, only: list[str] | None = None) -> int:
    if not re.fullmatch(r"[a-z][a-z0-9_]{1,30}", institution):
        raise SystemExit("неизвестный вуз")
    started = time.time()
    provider = importlib.import_module(f"providers_{institution}")
    data_dir = Path(provider_support.SNAPSHOT_DIR)
    snapshot_path = data_dir / f"{institution}_snapshot.json"
    report_path = data_dir / (f"{institution}_sync_dry.json" if dry_run or only else f"{institution}_sync_last.json")
    report: dict = {"institution": institution, "started": datetime.now(NSK).isoformat(timespec="seconds"),
                    "applied": False, "dry_run": bool(dry_run or only)}

    def write_report():
        tmp = report_path.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(report, ensure_ascii=False, indent=1))
        os.replace(tmp, report_path)

    provider_support.CATALOG_SKIPPED.clear()
    try:
        result = asyncio.run(_crawl(provider, only))
    except Exception as error:     # noqa: BLE001
        report["error"] = f"обход прерван: {type(error).__name__}: {getattr(error, 'detail', error)}"
        report["source_down"] = bool(getattr(error, "source_down", False))
        log(report["error"])
        write_report()
        return 1

    groups = result["groups"]
    if only:
        wanted = {name.strip() for name in only}
        groups = {name: dates for name, dates in groups.items() if name in wanted}
    table: list[dict] = []
    index: dict[str, int] = {}
    compact: dict[str, dict] = {}
    rooms, odd_rooms, empty_rooms, lessons_total, broken = Counter(), Counter(), 0, 0, 0
    kinds = Counter()
    pattern = ROOM_PATTERNS.get(institution)
    for name, dates in sorted(groups.items()):
        refs_by_date = {}
        for iso, items in sorted(dates.items()):
            if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", iso):
                broken += len(items)
                continue
            refs = []
            for item in sorted(items, key=lambda x: (x.get("start", ""), x.get("name", ""))):
                clean = clean_lesson(item)
                if clean is None:
                    broken += 1
                    continue
                lessons_total += 1
                kinds[clean.get("kind") or schedule_normalize.kind_of(clean.get("type", ""), clean["name"])] += 1
                room = clean["room"]
                rooms[room] += 1
                if not room:
                    empty_rooms += 1
                elif pattern and not pattern.match(room):
                    odd_rooms[room] += 1
                key = json.dumps(clean, ensure_ascii=False, sort_keys=True)
                if key not in index:
                    index[key] = len(table)
                    table.append(clean)
                refs.append(index[key])
            refs_by_date[iso] = refs
        compact[name] = {"dates": refs_by_date}
        if not refs_by_date:
            # Группа из каталога вуза без пар (сессия): явная запись «известна, пар нет» —
            # провайдер ответит студенту «пар нет», а не «расписание обновляется».
            compact[name]["no_pairs"] = True
        span = (result.get("ranges") or {}).get(name)
        if isinstance(span, (list, tuple)) and len(span) == 2:
            compact[name]["range"] = [str(span[0]), str(span[1])]

    # Сравнение с прошлым снимком: какие пары и аудитории поменялись у вуза.
    changes = {"groups_changed": 0, "lessons_added": 0, "lessons_removed": 0, "rooms_changed": 0, "room_examples": []}
    previous = None
    if snapshot_path.exists():
        try:
            previous = json.loads(snapshot_path.read_text(encoding="utf-8"))
        except ValueError:
            previous = None
    previous_total = 0
    if previous:
        old_table = previous.get("lessons") or []
        for name, record in (previous.get("groups") or {}).items():
            previous_total += sum(len(refs) for refs in (record.get("dates") or {}).values())
            if name not in compact:
                continue
            changed = False
            for iso, refs in (record.get("dates") or {}).items():
                if iso not in compact[name]["dates"]:
                    continue
                old = {lesson_key(old_table[i]): old_table[i] for i in refs if 0 <= i < len(old_table)}
                new = {lesson_key(table[i]): table[i] for i in compact[name]["dates"][iso]}
                added, removed = set(new) - set(old), set(old) - set(new)
                changes["lessons_added"] += len(added)
                changes["lessons_removed"] += len(removed)
                for key in set(new) & set(old):
                    if new[key].get("room") != old[key].get("room"):
                        changes["rooms_changed"] += 1
                        changed = True
                        if len(changes["room_examples"]) < 15:
                            changes["room_examples"].append(f"{name} {iso} {key[0]} {key[1][:30]}: {old[key].get('room')} → {new[key].get('room')}")
                changed = changed or bool(added or removed)
            changes["groups_changed"] += changed

    # Перенос из прошлого снимка: группа, которая не скачалась (сбой страницы) или выпала из-за пропуска
    # части каталога (сбой факультета), остаётся со вчерашним расписанием, а не исчезает у студентов.
    carried: list[str] = []
    notices: list[str] = []
    # Чистый обход: сайт отвечал, ни одной неудачной загрузки и битой записи, каталог собран целиком.
    # Только на таком обходе просадка групп/пар считается сессией (уведомлением), а не поломкой.
    clean_crawl = not result["failed"] and not broken and not provider_support.CATALOG_SKIPPED
    # Свежие пары этого обхода (перенос из прошлого снимка ниже их не добавляет): по ним
    # сессийные уведомления считают то, что реально показал вуз.
    fresh_lessons = lessons_total
    if previous and not only:
        old_table = previous.get("lessons") or []
        old_groups = previous.get("groups") or {}
        missing = set(result.get("failed") or {})
        if provider_support.CATALOG_SKIPPED:
            missing |= set(old_groups)
        # У файловых источников (СибГИУ, НГАУ) ключи failed — имена файлов, а не групп: такие
        # сбои не совпадали ни с одной группой, перенос не срабатывал и неполный обход ЗАМЕНЯЛ
        # полный снимок — группы упавшего файла исчезали у студентов до следующего успеха.
        # Сбой, в ключах которого нет ни одной старой или новой группы, — это сбой файла.
        file_error = bool(missing) and not missing & old_groups.keys() and not missing & compact.keys()
        if ((file_error or result.get("allow_missing_groups_on_file_error")) and missing and old_groups
                and len(old_groups.keys() & compact.keys()) >= 0.75 * len(old_groups)):
            # Только для источников, в которых один файл покрывает несколько групп.
            # При сильной просадке обычная защита отклонит весь снимок.
            missing |= set(old_groups)
        if clean_crawl:
            # Чистый обход без сбоев: группы, которых вуз сам больше не показывает — исчезли из
            # каталога (конец семестра) или отдал страницу без пар (сессия; ИРНИТУ/УрГЭУ молча
            # выбрасывают такие группы), — остаются студентам ещё GROUP_GRACE_DAYS суток с первого
            # обхода, где их не было (метка missing_since в записи группы), потом уходят из снимка.
            missing |= set(old_groups)
        now_stamp = time.time()
        for name in sorted(missing - set(compact)):
            record = old_groups.get(name)
            if not record:
                continue
            stamp = record.get("missing_since")
            if not isinstance(stamp, (int, float)) or stamp <= 0:
                stamp = now_stamp if clean_crawl else None   # первый обход, где вуз не показал группу
            elif clean_crawl and now_stamp - stamp >= GROUP_GRACE_DAYS * 86400:
                continue                                     # срок вышел — группа действительно ушла
            refs_by_date = {}
            for iso, refs in (record.get("dates") or {}).items():
                new_refs = []
                for i in refs:
                    if not 0 <= i < len(old_table):
                        continue
                    key = json.dumps(old_table[i], ensure_ascii=False, sort_keys=True)
                    if key not in index:
                        index[key] = len(table)
                        table.append(old_table[i])
                    new_refs.append(index[key])
                    lessons_total += 1
                refs_by_date[iso] = new_refs
            compact[name] = {"dates": refs_by_date,
                             "verified_at": record.get("verified_at") or previous.get("generated_at")}
            if record.get("range"):
                compact[name]["range"] = record["range"]
            if record.get("no_pairs"):
                compact[name]["no_pairs"] = True
            if stamp is not None:
                compact[name]["missing_since"] = stamp
            carried.append(name)
        if carried and result.get("details") is not None:
            known = {d.get("id") for d in result["details"]}
            result["details"] = list(result["details"]) + [
                d for d in (previous.get("details") or []) if d.get("id") in carried and d.get("id") not in known]
    if carried or provider_support.CATALOG_SKIPPED:
        report["carried_over"] = {"groups": len(carried), "examples": carried[:10],
                                  "catalog_skipped": provider_support.CATALOG_SKIPPED[:20]}
        log(f"{institution}: из прошлого снимка перенесено групп {len(carried)}; "
            f"пропущено в каталоге {len(provider_support.CATALOG_SKIPPED)}")
    if clean_crawl and previous:
        gone = [name for name in carried if name not in set(result["failed"])]
        if gone:
            notices.append(f"{len(gone)} групп нет в выдаче вуза — оставлено прошлое расписание "
                           f"на {GROUP_GRACE_DAYS} дней (например {', '.join(gone[:5])})")

    # «Ожидалось» не меньше, чем скачано и не скачано вместе: иначе при упавшем сайте выходило «246 из 2».
    if result.get("unit"):
        # Количество файлов и количество групп измеряют разные вещи.
        expected = max(result.get("expected") or 0, len(result["failed"]))
    else:
        expected = max(result.get("expected") or 0, len(groups) + len(result["failed"]))
    previous_groups = len((previous or {}).get("groups") or {})
    all_dates = sorted({iso for record in compact.values() for iso in record["dates"]})
    report.update(
        groups_expected=expected, groups_loaded=len(groups), failed=result["failed"], pages=result["pages"],
        weeks=result.get("weeks"), lessons=lessons_total, unique_lessons=len(table), broken_lessons=broken,
        dates=len(all_dates), first_date=all_dates[0] if all_dates else None,
        last_date=all_dates[-1] if all_dates else None, kinds=dict(kinds.most_common()),
        network=result.get("network"), expected_unit=result.get("unit") or "групп",
        rooms={"distinct": len(rooms), "empty": empty_rooms,
               "empty_share": round(empty_rooms / max(1, lessons_total), 4),
               "unrecognized": odd_rooms.most_common(40)},
        changes=changes,
    )
    if result.get("notes"):
        report["notes"] = result["notes"]

    problems = []
    site_errors = int((result.get("network") or {}).get("site_errors") or 0)
    if not groups and result["failed"] and site_errors >= max(3, int(result.get("pages") or 0) // 2):
        problems.append("сайт вуза не отвечает (ошибки на каждый запрос) — прежний снимок остаётся, обход повторится сам")
    if not groups or not lessons_total:
        problems.append("ни одной группы с парами")
    if len(result["failed"]) > max(3, expected * 0.02):
        problems.append(f"не скачано {result.get('unit') or 'групп'}: {len(result['failed'])} из {expected}")
    if broken > max(20, lessons_total * 0.05):
        problems.append(f"битых записей {broken} — похоже, сайт поменял вёрстку")
    if not only:
        if clean_crawl:
            # Просадка на чистом обходе — не поломка: сессия и конец семестра именно так и
            # выглядят. Снимок заменяется, разница уходит в уведомления отчёта и журнала.
            if previous_groups and len(groups) < 0.9 * previous_groups:
                notices.append(f"вуз показал меньше групп ({len(groups)} вместо {previous_groups}) — "
                               "похоже на сессию или конец семестра; снимок заменён")
            if previous_total and fresh_lessons < (1 - MAX_LESSON_DROP) * previous_total \
                    and os.getenv("TIMORA_SYNC_FORCE") != "1":
                notices.append(f"вуз показал меньше пар ({fresh_lessons} вместо {previous_total}) — "
                               "похоже на сессию или конец семестра; снимок заменён")
        else:
            # Просадка вместе со сбоями или битыми записями остаётся ошибкой, как и раньше:
            # считать её сессией опасно — так выглядят и пустые страницы, и смена вёрстки.
            if previous_groups and len(compact) < 0.9 * previous_groups:
                problems.append(f"групп {len(groups)}, в прошлом снимке {previous_groups}")
            if previous_total and lessons_total < (1 - MAX_LESSON_DROP) * previous_total \
                    and os.getenv("TIMORA_SYNC_FORCE") != "1":
                problems.append(f"пар {lessons_total}, в прошлом снимке {previous_total} — подозрительно мало "
                                "(если вуз и правда убрал расписание, запустите с TIMORA_SYNC_FORCE=1)")
    if dry_run or only:
        report["error"] = ("проверка без записи; замечания: " + "; ".join(problems)) if problems else None
        log(f"{institution}: проверка без записи — групп {len(groups)}, пар {lessons_total}, "
            f"даты {report['first_date']}…{report['last_date']}"
            + (f"; {'; '.join(problems)}" if problems else "")
            + ("".join(f"; {notice}" for notice in notices)))
    elif problems:
        report["error"] = "обход неполный, снимок не заменён: " + "; ".join(problems)
        log(report["error"])
    else:
        snapshot = {"institution": institution, "generated_at": time.time(),
                    "generated": datetime.now(NSK).isoformat(timespec="seconds"),
                    "weeks": result.get("weeks"), "lessons": table, "groups": compact}
        if result.get("details"):
            snapshot["details"] = result["details"]
        tmp = snapshot_path.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(snapshot, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
        os.replace(tmp, snapshot_path)
        report["applied"] = True
        report["size_mb"] = round(snapshot_path.stat().st_size / 1e6, 2)

    report["seconds"] = round(time.time() - started)
    report["finished"] = datetime.now(NSK).isoformat(timespec="seconds")
    if notices and not (dry_run or only):
        report["notices"] = notices
    write_report()
    unit_note = f" (ожидалось {expected} {result['unit']})" if result.get("unit") else f"/{expected}"
    log(f"{institution}: групп {len(groups)}{unit_note}, пар {lessons_total}, пустых аудиторий {empty_rooms}, "
        f"нераспознанных {sum(odd_rooms.values())}, изменения {changes['lessons_added']}+/{changes['lessons_removed']}−, "
        f"аудиторий сменилось {changes['rooms_changed']}, за {report['seconds']} с, записан={report['applied']}")
    for notice in notices:
        log(f"{institution}: {notice}")
    return 0 if report["applied"] or ((dry_run or only) and not problems) else 1


if __name__ == "__main__":
    args = [a for a in sys.argv[1:]]
    if not args or args[0].startswith("-"):
        raise SystemExit("использование: html_sync.py <вуз> [--dry-run] [--only группа1,группа2]")
    name = args.pop(0)
    dry = "--dry-run" in args
    selected = None
    if "--only" in args:
        position = args.index("--only")
        selected = [g for g in (args[position + 1] if position + 1 < len(args) else "").split(",") if g.strip()]
        if not selected:
            raise SystemExit("--only: перечислите группы через запятую")
    lock_dir = Path(provider_support.SNAPSHOT_DIR)
    with SyncLock(lock_dir / f".{name}.sync.lock"):
        raise SystemExit(main(name, dry_run=dry, only=selected))
