"""Свои Google-таблицы в «Учёбе» (22.10.2026): ведомости, рейтинги, графики отработок.

Студент вставляет ссылку на таблицу (доступ «у кого есть ссылка» или «опубликовано в интернете») и подпись —
обычно предмет. Сервер скачивает лист как CSV прямо у Google и отдаёт всю таблицу: строку заголовков (что за
колонка), строки и номера строк, где найдено ФИО студента, — приложение и мини-апп выделяют их.

Таблицы группы (11.11.2026): староста или заместитель добавляет таблицу один раз, и она появляется в «Моих таблицах» у
всей группы с пометкой «от старосты». Пока студент не введёт своё ФИО именно для этой таблицы (`needsName`), приложение
горит жёлтым «!»: без ФИО строку не выделить. Своё ФИО, скрытие таблицы у себя — личные, у каждого студента свои.

Безопасность:
- ходим только на docs.google.com по адресу, который собираем сами из id таблицы и номера листа; редиректы —
  только на https://*.googleusercontent.com и docs.google.com (так Google отдаёт файл), без IP и других хостов;
- ответ не больше 3 МБ, таблица обрезается до 1500 строк × 60 колонок, ячейка — до 300 символов;
- ссылки хранятся зашифрованными (users.encrypt), видит их только владелец; не больше 20 таблиц на профиль.
"""
from __future__ import annotations

import asyncio
import csv
import io
import json
import logging
import re
import sqlite3
import time
import uuid
from collections import OrderedDict
from typing import Any, Optional
from urllib.parse import urlsplit

import httpx

import sqlite_db
import roles
import users

log = logging.getLogger("native-api.study-sheets")

MAX_SHEETS = 20
MAX_GROUP_SHEETS = 10
MAX_BYTES = 3 * 1024 * 1024
MAX_ROWS = 1500
MAX_COLS = 60
MAX_CELL = 300
MAX_TITLE = 80
CACHE_SECONDS = 300
_ID = re.compile(r"^[A-Za-z0-9_-]{20,120}$")
_STATE: dict[str, Any] = {"db_path": ""}
_CACHE: "OrderedDict[str, tuple[float, list[list[str]], bool]]" = OrderedDict()
_LOCKS: dict[str, asyncio.Lock] = {}


class SheetError(Exception):
    """Ошибка, которую можно показать пользователю как есть."""


class SheetUnavailable(SheetError):
    """Временный сбой выгрузки."""


# ── Хранение ────────────────────────────────────────────────────────────────

def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.executescript(
            """
            CREATE TABLE IF NOT EXISTS study_sheets(
                id TEXT PRIMARY KEY, user_id TEXT NOT NULL, title TEXT NOT NULL,
                source TEXT NOT NULL, match_name TEXT NOT NULL DEFAULT '',
                created_at REAL NOT NULL);
            CREATE INDEX IF NOT EXISTS idx_study_sheets_user ON study_sheets(user_id, created_at);
            CREATE TABLE IF NOT EXISTS group_sheets(
                id TEXT PRIMARY KEY, institution TEXT NOT NULL, study_group TEXT NOT NULL, title TEXT NOT NULL,
                source TEXT NOT NULL, added_by TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL);
            CREATE INDEX IF NOT EXISTS idx_group_sheets_group ON group_sheets(institution, study_group, created_at);
            CREATE TABLE IF NOT EXISTS group_sheet_state(
                user_id TEXT NOT NULL, sheet_id TEXT NOT NULL, match_name TEXT NOT NULL DEFAULT '',
                hidden INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(user_id, sheet_id));
            """
        )
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path")
    return sqlite_db.connect(path, timeout=10) if path else None


def _require() -> sqlite3.Connection:
    connection = _connection()
    if not connection:
        raise SheetError("Таблицы временно недоступны.")
    return connection


def _seal(text: str) -> str:
    sealed = users.encrypt(text)
    if sealed is None:
        raise SheetError("Таблицы временно недоступны.")
    return sealed


# ── Ссылка ──────────────────────────────────────────────────────────────────

def parse_link(url: str) -> dict[str, str]:
    """Ссылка из браузера или из «Опубликовать в интернете» → {kind, id, gid}.

    kind "d" — обычная таблица (docs.google.com/spreadsheets/d/<id>/edit#gid=<gid>),
    kind "e" — опубликованная (docs.google.com/spreadsheets/d/e/<id>/pubhtml?gid=<gid>).
    """
    text = (url or "").strip()
    if len(text) > 500:
        raise SheetError("Слишком длинная ссылка.")
    parts = urlsplit(text if "://" in text else "https://" + text)
    if parts.scheme not in ("https", "http") or (parts.hostname or "").lower() != "docs.google.com":
        raise SheetError("Нужна ссылка на Google Таблицу (docs.google.com/spreadsheets/…).")
    match = re.match(r"^/spreadsheets/d/(e/)?([^/]+)", parts.path)
    if not match or not _ID.match(match.group(2)):
        raise SheetError("Не получилось распознать ссылку на таблицу. Скопируйте её из адресной строки.")
    gid = ""
    for chunk in (parts.fragment, parts.query):
        found = re.search(r"(?:^|[&#?])gid=(\d{1,12})", "&" + chunk)
        if found:
            gid = found.group(1)
            break
    return {"kind": "e" if match.group(1) else "d", "id": match.group(2), "gid": gid}


def export_url(source: dict[str, str]) -> str:
    gid = f"&gid={source['gid']}" if source.get("gid") else ""
    if source["kind"] == "e":
        return f"https://docs.google.com/spreadsheets/d/e/{source['id']}/pub?output=csv{gid}"
    return f"https://docs.google.com/spreadsheets/d/{source['id']}/export?format=csv{gid}"


def _redirect_ok(target: str) -> bool:
    parts = urlsplit(target)
    host = (parts.hostname or "").lower()
    return parts.scheme == "https" and (host == "docs.google.com" or host.endswith(".googleusercontent.com"))


# ── Скачивание ──────────────────────────────────────────────────────────────

async def _download(url: str, *, html: bool = False) -> bytes:
    async with httpx.AsyncClient(timeout=httpx.Timeout(15.0, connect=6.0), follow_redirects=False,
                                 headers={"User-Agent": "Timora/1.0 (+https://mytimora.ru)"}) as client:
        for _ in range(5):
            async with client.stream("GET", url) as response:
                if response.status_code in (301, 302, 303, 307, 308):
                    target = str(response.url.join(response.headers.get("location", "")))
                    if not _redirect_ok(target):
                        raise SheetError("Google отправил на незнакомый адрес — таблицу не открыть.")
                    url = target
                    continue
                if response.status_code in (401, 403) or "accounts.google.com" in str(response.url):
                    raise SheetError("Нет доступа: откройте таблицу «Всем, у кого есть ссылка» (просмотр) или опубликуйте её.")
                if response.status_code == 404:
                    raise SheetError("Таблица не найдена — проверьте ссылку.")
                if response.status_code != 200:
                    error = SheetUnavailable if response.status_code >= 500 or response.status_code == 429 else SheetError
                    raise error("Google не отдал таблицу. Попробуйте позже.")
                kind = response.headers.get("content-type", "")
                if not html and "text/html" in kind:
                    raise SheetError("Нет доступа: откройте таблицу «Всем, у кого есть ссылка» (просмотр) или опубликуйте её.")
                chunks: list[bytes] = []
                size = 0
                async for chunk in response.aiter_bytes():
                    size += len(chunk)
                    if size > MAX_BYTES:
                        raise SheetError("Таблица слишком большая (больше 3 МБ). Добавьте ссылку на отдельный лист.")
                    chunks.append(chunk)
                return b"".join(chunks)
        raise SheetError("Google не отдал таблицу. Попробуйте позже.")


def parse_csv(raw: bytes) -> list[list[str]]:
    return _parse_csv(raw)[0]


def _parse_csv(raw: bytes) -> tuple[list[list[str]], bool]:
    text = raw.decode("utf-8-sig", errors="replace")
    rows = []
    truncated = False
    for row in csv.reader(io.StringIO(text)):
        if len(rows) >= MAX_ROWS:
            truncated |= any(cell.strip() for cell in row)
            continue
        cells = [cell.strip() for cell in row[:MAX_COLS]]
        truncated |= any(cell.strip() for cell in row[MAX_COLS:]) or any(len(cell) > MAX_CELL for cell in cells)
        rows.append([cell[:MAX_CELL] for cell in cells])
    # Пустые строки и колонки по краям — шум выгрузки.
    while rows and not any(rows[-1]):
        rows.pop()
    width = max((max((i + 1 for i, cell in enumerate(row) if cell), default=0) for row in rows), default=0)
    return [row[:width] + [""] * max(0, width - len(row)) for row in rows], truncated


async def fetch(source: dict[str, str], force: bool = False) -> tuple[list[list[str]], float, bool]:
    key = f"{source['kind']}:{source['id']}:{source.get('gid', '')}"
    if len(_LOCKS) > 400:                            # замки неудачных загрузок, у которых нет записи в кэше
        for stale in [k for k in _LOCKS if k not in _CACHE]:
            _drop_lock(stale)
    lock = _LOCKS.setdefault(key, asyncio.Lock())
    async with lock:
        cached = _CACHE.get(key)
        if cached and not force and time.time() - cached[0] < CACHE_SECONDS:
            return cached[1], cached[0], cached[2]
        try:
            raw = await _download(export_url(source))
            rows, truncated = await asyncio.to_thread(_parse_csv, raw)
        except (httpx.HTTPError, SheetUnavailable):
            if cached:
                return cached[1], cached[0], cached[2]          # Google моргнул — показываем недавнюю копию
            raise SheetError("Google не ответил. Попробуйте позже.") from None
        except SheetError:
            _CACHE.pop(key, None)
            raise
        _CACHE[key] = (time.time(), rows, truncated)
        _CACHE.move_to_end(key)
        while len(_CACHE) > 200:
            old, _ = _CACHE.popitem(last=False)
            _drop_lock(old)
        return rows, _CACHE[key][0], truncated


def _drop_lock(key: str) -> None:
    """Замок уходит вместе с записью кэша (Kimi TQA-008). Занятый замок не трогаем: его ждут."""
    held = _LOCKS.get(key)
    if held is not None and not held.locked():
        _LOCKS.pop(key, None)


# ── Разбор таблицы ──────────────────────────────────────────────────────────

def _norm(text: str) -> str:
    text = (text or "").lower().replace("ё", "е")
    return re.sub(r"\s+", " ", re.sub(r"[^\w\s]", " ", text)).strip()


_FULL_NAME_HEADERS = {"фио", "ф и о", "фамилия и инициалы", "фамилия имя отчество",
                      "фамилия имя", "студент", "обучающийся"}


def header_row(rows: list[list[str]]) -> int:
    """Сохраняет первую запись, если в таблице нет узнаваемой шапки."""
    for index, row in enumerate(rows[:12]):
        labels = {_norm(cell) for cell in row}
        if labels & _FULL_NAME_HEADERS or "фамилия" in labels:
            return index
    return -1


def _person_words(row: list[str], header: list[str]) -> list[str]:
    if header:
        fields_by_label = {_norm(label): cell for label, cell in zip(header, row) if cell}
        full = next((cell for label, cell in fields_by_label.items() if label in _FULL_NAME_HEADERS), "")
        fields = [full] if full else [fields_by_label.get(label, "") for label in
                                      ("фамилия", "имя", "отчество", "инициалы")]
    else:
        # В таблице без шапки ФИО обычно идёт первым или сразу за номером строки.
        cells = [cell for cell in row if cell]
        if cells and re.fullmatch(r"\d+\.?", cells[0].strip()):
            cells = cells[1:]
        fields = cells[:1]
    return _norm(" ".join(fields)).split()


def find_person(rows: list[list[str]], last: str, first: str, middle: str = "", custom: str = "",
                *, header: list[str] | None = None) -> list[int]:
    wanted = _norm(custom).split()
    last_n, first_n, middle_n = _norm(last), _norm(first), _norm(middle)
    if not wanted and not last_n:
        return []

    def matches(value: str, word: str) -> bool:
        return value == word or word == value[:1]

    best: list[tuple[int, int]] = []
    for index, row in enumerate(rows):
        words = _person_words(row, header or [])
        if wanted:
            if len(words) >= len(wanted) and words[0] == wanted[0] and all(
                word.startswith(part) for word, part in zip(words[1:], wanted[1:])
            ):
                best.append((index, 3))
            continue
        if not words or last_n not in words:
            continue
        given = words.copy()
        given.remove(last_n)
        if first_n and (not given or not matches(first_n, given[0])):
            continue
        if middle_n and len(given) > 1 and not matches(middle_n, given[1]):
            continue
        score = 1 + int(bool(first_n and given and given[0] == first_n))
        score += int(bool(middle_n and len(given) > 1 and given[1] == middle_n))
        best.append((index, score))
    if not best:
        return []
    top = max(score for _, score in best)
    return [index for index, score in best if score == top]


# ── Операции ────────────────────────────────────────────────────────────────

def _shared_id(sheet_id: str) -> bool:
    """Таблицы группы — «g» и 16 шестнадцатеричных знаков (у личных таблиц «g» в начале быть не может)."""
    return sheet_id.startswith("g")


# Группа хранится в нижнем регистре: lower() в SQLite кириллицу не понижает.
def _group_key(institution: str, group: str) -> tuple[str, str]:
    return (institution or "").strip().lower()[:40], re.sub(r"\s+", " ", (group or "").strip())[:60].lower()


def list_sheets(user_id: str, institution: str = "", group: str = "") -> list[dict[str, Any]]:
    connection = _require()
    try:
        rows = connection.execute(
            "SELECT id, title, match_name, created_at FROM study_sheets WHERE user_id=? ORDER BY created_at",
            (user_id,),
        ).fetchall()
        shared: list[Any] = []
        inst, grp = _group_key(institution, group)
        if inst and grp and _may_see_group_sheets(user_id, institution, group):
            shared = connection.execute(
                "SELECT g.id, g.title, g.created_at, COALESCE(s.match_name, ''), COALESCE(s.hidden, 0) "
                "FROM group_sheets g LEFT JOIN group_sheet_state s ON s.sheet_id=g.id AND s.user_id=? "
                "WHERE g.institution=? AND g.study_group=? ORDER BY g.created_at",
                (user_id, inst, grp)).fetchall()
    finally:
        connection.close()
    items = [{"id": row[0], "title": row[1], "match": users.decrypt(row[2]) if row[2] else "", "createdAt": row[3]}
             for row in rows]
    for row in shared:
        if row[4]:
            continue
        match = users.decrypt(row[3]) if row[3] else ""
        items.append({"id": row[0], "title": row[1], "match": match, "createdAt": row[2],
                      "shared": True, "needsName": not match})
    return items


def add_sheet(user_id: str, url: str, title: str, match: str = "") -> dict[str, Any]:
    source = parse_link(url)
    title = re.sub(r"\s+", " ", (title or "").strip())[:MAX_TITLE] or "Таблица"
    match = re.sub(r"\s+", " ", (match or "").strip())[:MAX_TITLE]
    connection = _require()
    try:
        connection.execute("BEGIN IMMEDIATE")
        count = connection.execute("SELECT COUNT(*) FROM study_sheets WHERE user_id=?", (user_id,)).fetchone()[0]
        if count >= MAX_SHEETS:
            raise SheetError(f"Можно добавить не больше {MAX_SHEETS} таблиц.")
        sheet_id = uuid.uuid4().hex[:16]
        connection.execute(
            "INSERT INTO study_sheets(id, user_id, title, source, match_name, created_at) VALUES(?,?,?,?,?,?)",
            (sheet_id, user_id, title, _seal(f"{source['kind']}|{source['id']}|{source['gid']}"),
             _seal(match) if match else "", time.time()),
        )
        connection.commit()
    finally:
        connection.close()
    return {"id": sheet_id, "title": title, "match": match}


def _require_member(user_id: str, institution: str, group: str) -> None:
    """Таблицу группы открывает только подтверждённый студент этой группы этого вуза.

    Вуз и группу сверяем с профилем ролей, а не с телом запроса: id таблицы знают все, кто когда-либо был в группе
    (бывший одногруппник, заблокированный), и по нему одному ведомость группы читать нельзя.
    """
    if not roles.configured():
        return                              # база ролей не настроена — проверить некому (native_api настраивает её всегда)
    try:
        card = roles.card(user_id)
    except roles.RoleError:
        raise SheetError("Таблицы временно недоступны.") from None   # база ролей настроена, но не отвечает — не пропускаем
    wanted = roles.norm_group(group)
    if (not card or not card["verified"] or card["blocked"]
            or card["institution"] != (institution or "").strip().lower() or card["group"].lower() != wanted.lower()):
        raise SheetError("Таблица группы доступна только подтверждённым студентам этой группы.")


def _may_see_group_sheets(user_id: str, institution: str, group: str) -> bool:
    """Видит ли человек общие таблицы этой группы: та же проверка, что _require_member, но без отказа —
    для списка (CAT-22-1): чужим таблицы группы не показываем вовсе, а не открываем с ошибкой."""
    if not roles.configured():
        return True
    try:
        _require_member(user_id, institution, group)
    except (roles.RoleError, SheetError):
        return False
    return True


def _shared_row(connection: sqlite3.Connection, user_id: str, sheet_id: str, institution: str, group: str) -> Any:
    _require_member(user_id, institution, group)
    inst, grp = _group_key(institution, group)
    row = connection.execute(
        "SELECT title, source FROM group_sheets WHERE id=? AND institution=? AND study_group=?",
        (sheet_id, inst, grp)).fetchone() if inst and grp else None
    if not row:
        raise SheetError("Таблица не найдена.")
    return row


def update_sheet(user_id: str, sheet_id: str, title: str, match: str, institution: str = "", group: str = "") -> None:
    if _shared_id(sheet_id):
        # У таблицы группы название задаёт староста; студент меняет только своё ФИО для поиска строки.
        match = re.sub(r"\s+", " ", (match or "").strip())[:MAX_TITLE]
        connection = _require()
        try:
            _shared_row(connection, user_id, sheet_id, institution, group)
            connection.execute(
                "INSERT INTO group_sheet_state(user_id, sheet_id, match_name, hidden) VALUES(?,?,?,0) "
                "ON CONFLICT(user_id, sheet_id) DO UPDATE SET match_name=excluded.match_name, hidden=0",
                (user_id, sheet_id, _seal(match) if match else ""))
            connection.commit()
        finally:
            connection.close()
        return
    title = re.sub(r"\s+", " ", (title or "").strip())[:MAX_TITLE] or "Таблица"
    match = re.sub(r"\s+", " ", (match or "").strip())[:MAX_TITLE]
    connection = _require()
    try:
        changed = connection.execute(
            "UPDATE study_sheets SET title=?, match_name=? WHERE id=? AND user_id=?",
            (title, _seal(match) if match else "", sheet_id, user_id),
        ).rowcount
        connection.commit()
    finally:
        connection.close()
    if not changed:
        raise SheetError("Таблица не найдена.")


def remove_sheet(user_id: str, sheet_id: str, institution: str = "", group: str = "") -> None:
    connection = _require()
    try:
        if _shared_id(sheet_id):
            # Таблицу группы студент скрывает только у себя; у остальных она остаётся.
            connection.execute(
                "INSERT INTO group_sheet_state(user_id, sheet_id, match_name, hidden) VALUES(?,?,'',1) "
                "ON CONFLICT(user_id, sheet_id) DO UPDATE SET hidden=1", (user_id, sheet_id))
            connection.commit()
            return
        cursor = connection.execute("DELETE FROM study_sheets WHERE id=? AND user_id=?", (sheet_id, user_id))
        connection.commit()
        if not cursor.rowcount:
            # Чужая или несуществующая таблица не должна выглядеть удалённой (пентест ATH2-01).
            raise SheetError("Таблица не найдена.")
    finally:
        connection.close()


def forget_user(user_id: str) -> None:
    """Удаление аккаунта: таблицы студента уходят вместе с ним."""
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("DELETE FROM study_sheets WHERE user_id=?", (user_id,))
        connection.execute("DELETE FROM group_sheet_state WHERE user_id=?", (user_id,))
        connection.execute("UPDATE group_sheets SET added_by='' WHERE added_by=?", (user_id,))
        connection.commit()
    finally:
        connection.close()


def _record(user_id: str, sheet_id: str, institution: str = "", group: str = "") -> tuple[str, dict[str, str], str]:
    connection = _require()
    try:
        if _shared_id(sheet_id):
            found = _shared_row(connection, user_id, sheet_id, institution, group)
            state = connection.execute("SELECT match_name FROM group_sheet_state WHERE user_id=? AND sheet_id=?",
                                       (user_id, sheet_id)).fetchone()
            row = (found[0], found[1], state[0] if state else "")
        else:
            row = connection.execute(
                "SELECT title, source, match_name FROM study_sheets WHERE id=? AND user_id=?", (sheet_id, user_id)
            ).fetchone()
    finally:
        connection.close()
    if not row:
        raise SheetError("Таблица не найдена.")
    parts = (users.decrypt(row[1]) or "").split("|")
    if len(parts) != 3:
        raise SheetError("Ссылка на таблицу повреждена — добавьте её заново.")
    kind, ident, gid = parts
    if kind not in ("d", "e") or not _ID.fullmatch(ident) or (gid and not _GID.fullmatch(gid)):
        raise SheetError("Ссылка на таблицу повреждена — добавьте её заново.")
    return row[0], {"kind": kind, "id": ident, "gid": gid}, users.decrypt(row[2]) if row[2] else ""


# Листы (вкладки) таблицы: один htmlview на таблицу, на 10 минут. Список нужен, чтобы переключаться между
# листами без новой ссылки; у опубликованных таблиц (kind «e») htmlview нет — листы не показываем.
TABS_SECONDS = 600
_TABS: "OrderedDict[str, tuple[float, list[dict[str, str]]]]" = OrderedDict()
_TAB_ITEM = re.compile(r'items\.push\(\{name:\s*"([^"]*)",[^}]*?gid:\s*"(\d{1,12})"')
_GID = re.compile(r"^\d{1,12}$")


def _tabs_from(html: str) -> list[dict[str, str]]:
    seen: dict[str, str] = {}
    for name, gid in _TAB_ITEM.findall(html or ""):
        try:
            title = json.loads(f'"{name}"')          # строка из скрипта: «\/», «\u0442»
        except ValueError:
            title = name.replace("\\/", "/")
        seen.setdefault(gid, re.sub(r"\s+", " ", title).strip()[:MAX_TITLE] or f"Лист {gid}")
    return [{"gid": gid, "name": name} for gid, name in seen.items()]


async def tabs_of(source: dict[str, str]) -> list[dict[str, str]]:
    if source["kind"] != "d":
        return []
    key = source["id"]
    cached = _TABS.get(key)
    if cached and time.time() - cached[0] < TABS_SECONDS:
        return cached[1]
    try:
        raw = await _download(f"https://docs.google.com/spreadsheets/d/{key}/htmlview", html=True)
        tabs = await asyncio.to_thread(_tabs_from, raw.decode("utf-8", errors="replace"))
    except (httpx.HTTPError, SheetError):
        log.info("sheet tabs: Google не ответил для %s", key)
        return cached[1] if cached else []
    _TABS[key] = (time.time(), tabs)
    _TABS.move_to_end(key)
    while len(_TABS) > 200:
        _TABS.popitem(last=False)
    return tabs


async def view(user_id: str, sheet_id: str, profile: dict[str, Any], force: bool = False,
               gid: str = "", institution: str = "", group: str = "") -> dict[str, Any]:
    title, source, match = await asyncio.to_thread(_record, user_id, sheet_id, institution, group)
    tabs = await tabs_of(source)
    if gid:
        if not _GID.match(gid):
            raise SheetError("Такого листа нет в таблице.")
        if tabs and gid not in {tab["gid"] for tab in tabs}:
            raise SheetError("Такого листа нет в таблице.")
        source = {**source, "gid": gid}
    current = source.get("gid") or (tabs[0]["gid"] if tabs else "")
    rows, fetched_at, truncated = await fetch(source, force)
    return await asyncio.to_thread(_sheet_payload, sheet_id, title, match, profile,
                                   rows, fetched_at, tabs, current, truncated)


def _sheet_payload(sheet_id: str, title: str, match: str, profile: dict[str, Any],
                   rows: list[list[str]], fetched_at: float, tabs: list[dict[str, str]], current: str,
                   truncated: bool) -> dict[str, Any]:
    head = header_row(rows)
    body = rows[head + 1:] if head >= 0 else rows
    header = rows[head] if head >= 0 else []
    mine = find_person(body, profile.get("lastName", ""), profile.get("firstName", ""),
                       profile.get("middleName", ""), match, header=header)
    return {
        "id": sheet_id, "title": title,
        "preamble": [" · ".join(cell for cell in row if cell) for row in rows[:max(head, 0)] if any(row)],
        "header": header,
        "rows": body, "mine": mine,
        "matchedBy": match or " ".join(part for part in (profile.get("lastName", ""), profile.get("firstName", "")) if part),
        "truncated": truncated, "fetchedAt": fetched_at,
        "tabs": [{**tab, "current": tab["gid"] == current} for tab in tabs],
        "gid": current,
    }


# ── Таблицы группы: добавляет староста или заместитель ───────────────────────

def add_group_sheet(user_id: str, institution: str, group: str, url: str, title: str) -> dict[str, Any]:
    inst, grp = _group_key(institution, group)
    if not inst or not grp:
        raise SheetError("Не указана группа.")
    source = parse_link(url)
    title = re.sub(r"\s+", " ", (title or "").strip())[:MAX_TITLE] or "Таблица группы"
    connection = _require()
    try:
        connection.execute("BEGIN IMMEDIATE")
        count = connection.execute("SELECT COUNT(*) FROM group_sheets WHERE institution=? AND study_group=?",
                                   (inst, grp)).fetchone()[0]
        if count >= MAX_GROUP_SHEETS:
            raise SheetError(f"Можно добавить не больше {MAX_GROUP_SHEETS} таблиц группы.")
        sheet_id = "g" + uuid.uuid4().hex[:15]
        connection.execute(
            "INSERT INTO group_sheets(id, institution, study_group, title, source, added_by, created_at) VALUES(?,?,?,?,?,?,?)",
            (sheet_id, inst, grp, title, _seal(f"{source['kind']}|{source['id']}|{source['gid']}"),
             user_id, time.time()))
        connection.commit()
    finally:
        connection.close()
    return {"id": sheet_id, "title": title, "shared": True}


def list_group_sheets(institution: str, group: str) -> list[dict[str, Any]]:
    """Что староста добавил группе (без ссылок): для списка в кабинете."""
    inst, grp = _group_key(institution, group)
    connection = _require()
    try:
        rows = connection.execute(
            "SELECT id, title, created_at FROM group_sheets WHERE institution=? AND study_group=? ORDER BY created_at",
            (inst, grp)).fetchall()
    finally:
        connection.close()
    return [{"id": row[0], "title": row[1], "createdAt": row[2], "shared": True} for row in rows]


def remove_group_sheet(institution: str, group: str, sheet_id: str) -> bool:
    inst, grp = _group_key(institution, group)
    connection = _require()
    try:
        changed = connection.execute(
            "DELETE FROM group_sheets WHERE id=? AND institution=? AND study_group=?",
            (sheet_id, inst, grp)).rowcount
        if changed:
            connection.execute("DELETE FROM group_sheet_state WHERE sheet_id=?", (sheet_id,))
        connection.commit()
    finally:
        connection.close()
    return bool(changed)
