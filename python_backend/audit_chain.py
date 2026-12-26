"""
Журнал аудита «как блокчейн»: важные действия складываются в цепочку, которую нельзя незаметно переписать.

Каждая запись хранит отпечаток предыдущей: hash_n = HMAC-SHA256(ключ, hash_{n-1} ‖ запись_n). Изменить или
удалить старую запись — значит сломать все следующие отпечатки. Защита в несколько слоёв:

  • таблица только на добавление: триггеры SQLite запрещают UPDATE и DELETE;
  • ключ HMAC выводится из USER_DATA_KEY (HKDF), а не лежит в базе: украденная база или копия не позволяет
    подделать цепочку, даже если вычистить триггеры;
  • якоря: раз в сутки отпечаток конца цепочки уходит администратору в Telegram вместе с утренней статистикой
    (usage_stats.EXTRA_LINES) и сохраняется в audit_anchors. Сообщение в чужом мессенджере сервер переписать
    не может — даже root на сервере не сделает подмену незаметной;
  • проверка всей цепочки — при каждом якоре и по команде ./audit в боте администратора.

Что пишется: кто (вид участника и его псевдоним — HMAC от id, сам id не хранится), что (действие), когда и
короткие служебные поля запроса (id записей, группа, дата). Имён, текстов, паролей и кодов здесь нет: журнал
переживает удаление аккаунта и не должен хранить персональные данные.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import logging
import os
import sqlite3
import threading
import time
from datetime import datetime, timedelta, timezone
from typing import Any, Iterable, Optional

import field_crypto
import sqlite_db

log = logging.getLogger("native-api.audit-chain")

NSK = timezone(timedelta(hours=7))
GENESIS = "0" * 64
MAX_VALUE = 64
MAX_FIELDS = 12

_STATE: dict[str, Any] = {"db_path": ""}
_LOCK = threading.Lock()

# Служебные поля запроса, которые можно сохранить: идентификаторы, даты, переключатели.
# Чего здесь нет (имена, тексты, пароли, коды, координаты), в журнал не попадает.
SAFE_FIELDS = frozenset({
    "id", "day", "date", "subjectId", "studentId", "column", "status", "approve", "on", "enabled", "role",
    "group", "institution", "repeat", "start", "end", "mode", "scheme", "radius", "personId", "requestId",
    "target", "kind", "type", "platform", "provider", "lessonId", "slot", "place", "count",
    "revoked", "removed", "version", "decision", "scope",
})

# Действия, которые пишутся в журнал. Пути мини-аппа (/api/mini/…) и приложения (/api/app/…) — общие.
SHARED_PATHS = frozenset({
    "/roles/apply", "/roles/settings", "/roles/decide", "/roles/revoke", "/roles/invite", "/roles/approve_roster",
    "/att/roster/save", "/att/roster/student", "/att/mark", "/att/column", "/att/settings", "/att/points",
    "/att/deputy", "/att/checkin", "/att/export",
    "/lessons/save", "/lessons/delete",
    "/teacher/verify", "/teacher/invite", "/teacher/answer", "/teacher/group", "/teacher/revoke",
    "/eios/login", "/eios/logout", "/certificates/order",
})
# Вход, согласие, удаление и выгрузка аккаунта, OAuth, сессии приложения уже пишет audit.py (audit.record) —
# он же дублирует каждую запись сюда. Здесь — только то, чего audit.py не видит.
NATIVE_PATHS = frozenset({
    "/api/telegram/link", "/api/telegram/unlink", "/api/vk/link", "/api/vk/unlink",
    "/api/account/connections/revoke",
})


def action_for(path: str) -> str:
    """Имя действия для пути запроса или пустая строка — такой запрос в журнал не пишется."""
    path = path.rstrip("/")
    if path in NATIVE_PATHS:
        return path[len("/api/"):]
    for prefix in ("/api/mini", "/api/app"):
        if path.startswith(prefix + "/"):
            tail = path[len(prefix):]
            if tail in SHARED_PATHS:
                return tail.lstrip("/")
    return ""


def safe_detail(body: Any) -> dict[str, Any]:
    """Только разрешённые служебные поля, значения — короткие строки и числа."""
    if not isinstance(body, dict):
        return {}
    detail: dict[str, Any] = {}
    for key in sorted(body):
        if key not in SAFE_FIELDS or len(detail) >= MAX_FIELDS:
            continue
        value = body[key]
        if isinstance(value, bool) or isinstance(value, int):
            detail[key] = value
        elif isinstance(value, float):
            detail[key] = round(value, 3)
        elif isinstance(value, str):
            detail[key] = value[:MAX_VALUE]
    return detail


def actor_parts(actor: str) -> tuple[str, str]:
    """(вид участника, псевдоним). «mini:telegram:123» → («mini:telegram», HMAC от полного значения)."""
    actor = (actor or "").strip()
    if not actor:
        return "system", ""
    kind = actor.rsplit(":", 1)[0] if actor.count(":") >= 1 else actor
    if kind.startswith("dev:"):
        kind = "dev"
    return kind[:32], field_crypto.blind(actor, "audit-actor")[:24]


def pseudonym(actor: str) -> str:
    """Псевдоним участника — чтобы найти его записи, зная id (например, «mini:telegram:834642181»)."""
    return actor_parts(actor)[1]


# ── База ────────────────────────────────────────────────────────────────────

def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    if not db_path:
        return
    connection = sqlite_db.connect(db_path, row=False)
    try:
        connection.executescript("""
            CREATE TABLE IF NOT EXISTS audit_chain (
                seq INTEGER PRIMARY KEY,
                at REAL NOT NULL,
                kind TEXT NOT NULL,
                actor TEXT NOT NULL,
                action TEXT NOT NULL,
                detail TEXT NOT NULL,
                prev TEXT NOT NULL,
                hash TEXT NOT NULL
            );
            CREATE TRIGGER IF NOT EXISTS audit_chain_no_update BEFORE UPDATE ON audit_chain
                BEGIN SELECT RAISE(ABORT, 'audit_chain: только добавление'); END;
            CREATE TRIGGER IF NOT EXISTS audit_chain_no_delete BEFORE DELETE ON audit_chain
                BEGIN SELECT RAISE(ABORT, 'audit_chain: только добавление'); END;
            CREATE TABLE IF NOT EXISTS audit_anchors (
                id INTEGER PRIMARY KEY,
                at REAL NOT NULL,
                seq INTEGER NOT NULL,
                hash TEXT NOT NULL,
                ok INTEGER NOT NULL
            );
            CREATE TRIGGER IF NOT EXISTS audit_anchors_no_update BEFORE UPDATE ON audit_anchors
                BEGIN SELECT RAISE(ABORT, 'audit_anchors: только добавление'); END;
            CREATE TRIGGER IF NOT EXISTS audit_anchors_no_delete BEFORE DELETE ON audit_anchors
                BEGIN SELECT RAISE(ABORT, 'audit_anchors: только добавление'); END;
        """)
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path")
    return sqlite_db.connect(path, row=False) if path else None


def _key() -> bytes:
    """Ключ цепочки: HKDF от USER_DATA_KEY. Без ключа (тесты, локальный запуск) — пустой, цепочка остаётся SHA-256."""
    master = field_crypto.master_key()
    return field_crypto._hkdf(master, b"timora-audit-chain-v1") if master else b""


def canonical(seq: int, at: float, kind: str, actor: str, action: str, detail: str) -> bytes:
    return json.dumps([seq, round(at, 3), kind, actor, action, detail],
                      ensure_ascii=False, separators=(",", ":")).encode()


def link_hash(key: bytes, prev: str, payload: bytes) -> str:
    data = prev.encode() + b"\n" + payload
    if key:
        return hmac.new(key, data, hashlib.sha256).hexdigest()
    return hashlib.sha256(data).hexdigest()


def record(actor: str, action: str, detail: Optional[dict[str, Any]] = None, at: Optional[float] = None) -> int:
    """Добавляет запись и возвращает её номер (0 — журнал не настроен или не удалось записать)."""
    if not action:
        return 0
    connection = _connection()
    if connection is None:
        return 0
    kind, alias = actor_parts(actor)
    text = json.dumps(detail or {}, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    moment = round(at if at is not None else time.time(), 3)
    key = _key()
    try:
        with _LOCK:
            connection.execute("BEGIN IMMEDIATE")
            last = connection.execute("SELECT seq, hash FROM audit_chain ORDER BY seq DESC LIMIT 1").fetchone()
            seq, prev = (last[0] + 1, last[1]) if last else (1, GENESIS)
            digest = link_hash(key, prev, canonical(seq, moment, kind, alias, action[:64], text))
            connection.execute(
                "INSERT INTO audit_chain (seq, at, kind, actor, action, detail, prev, hash) VALUES (?,?,?,?,?,?,?,?)",
                (seq, moment, kind, alias, action[:64], text, prev, digest))
            connection.commit()
            return seq
    except sqlite3.Error as error:
        connection.rollback()
        log.warning("audit: запись не добавлена: %r", error)
        return 0
    finally:
        connection.close()


# ── Проверка и якоря ────────────────────────────────────────────────────────

def verify(rows: Optional[Iterable[tuple]] = None, key: Optional[bytes] = None) -> dict[str, Any]:
    """Пересчитывает всю цепочку. {"ok", "count", "head", "broken": номер первой испорченной записи или 0}."""
    key = _key() if key is None else key
    connection = None
    if rows is None:
        connection = _connection()
        if connection is None:
            return {"ok": True, "count": 0, "head": GENESIS, "seq": 0, "broken": 0}
        rows = connection.execute(
            "SELECT seq, at, kind, actor, action, detail, prev, hash FROM audit_chain ORDER BY seq")
    prev, expected_seq, count = GENESIS, 1, 0
    try:
        for seq, at, kind, actor, action, detail, stored_prev, stored_hash in rows:
            count += 1
            if seq != expected_seq or stored_prev != prev:
                return {"ok": False, "count": count, "head": prev, "seq": expected_seq - 1, "broken": seq}
            digest = link_hash(key, prev, canonical(seq, at, kind, actor, action, detail))
            if not hmac.compare_digest(digest, stored_hash):
                return {"ok": False, "count": count, "head": prev, "seq": expected_seq - 1, "broken": seq}
            prev, expected_seq = stored_hash, seq + 1
    finally:
        if connection is not None:
            connection.close()
    return {"ok": True, "count": count, "head": prev, "seq": expected_seq - 1, "broken": 0}


def anchors_ok() -> bool:
    """Каждый прошлый якорь совпадает с записью цепочки под тем же номером (никто не переписал всю цепочку)."""
    connection = _connection()
    if connection is None:
        return True
    try:
        for seq, digest in connection.execute("SELECT seq, hash FROM audit_anchors WHERE ok=1 AND seq>0"):
            row = connection.execute("SELECT hash FROM audit_chain WHERE seq=?", (seq,)).fetchone()
            if not row or not hmac.compare_digest(row[0], digest):
                return False
        return True
    finally:
        connection.close()


def anchor() -> dict[str, Any]:
    """Проверяет цепочку и сохраняет якорь — номер и отпечаток конца на этот момент."""
    state = verify()
    state["anchors"] = anchors_ok()
    connection = _connection()
    if connection is None:
        return state
    try:
        previous = connection.execute("SELECT seq FROM audit_anchors ORDER BY id DESC LIMIT 1").fetchone()
        state["added"] = state["seq"] - (previous[0] if previous else 0)
        connection.execute("INSERT INTO audit_anchors (at, seq, hash, ok) VALUES (?,?,?,?)",
                           (time.time(), state["seq"], state["head"], 1 if state["ok"] and state["anchors"] else 0))
        connection.commit()
    except sqlite3.Error as error:
        log.warning("audit: якорь не сохранён: %r", error)
    finally:
        connection.close()
    return state


def report_line() -> str:
    """Строка для утреннего отчёта администратору: отпечаток конца цепочки и итог проверки."""
    if not _STATE.get("db_path"):
        return ""
    state = anchor()
    if not state["ok"]:
        log.error("audit: цепочка нарушена с записи %s", state["broken"])
        return f"⚠️ Журнал аудита нарушен с записи №{state['broken']} — проверьте ./audit"
    if not state["anchors"]:
        log.error("audit: прошлые якоря не совпадают с цепочкой")
        return "⚠️ Журнал аудита переписан: прошлые отпечатки не совпадают — проверьте ./audit"
    return (f"🔗 Журнал аудита: №{state['seq']} (+{state.get('added', 0)} за сутки), "
            f"отпечаток <code>{state['head'][:16]}</code> — цепочка цела")


def recent(limit: int = 15) -> list[dict[str, Any]]:
    connection = _connection()
    if connection is None:
        return []
    try:
        rows = connection.execute(
            "SELECT seq, at, kind, actor, action, detail FROM audit_chain ORDER BY seq DESC LIMIT ?",
            (max(1, min(limit, 50)),)).fetchall()
    finally:
        connection.close()
    return [{"seq": seq, "at": at, "kind": kind, "actor": actor, "action": action, "detail": detail}
            for seq, at, kind, actor, action, detail in rows]


def format_status(limit: int = 15) -> str:
    """Ответ на ./audit: итог проверки, последние якоря и последние записи (без персональных данных)."""
    state = verify()
    lines = ["<b>Журнал аудита</b>"]
    if state["ok"] and anchors_ok():
        lines.append(f"✅ Цепочка цела: {state['count']} записей, отпечаток <code>{state['head'][:16]}</code>")
    elif not state["ok"]:
        lines.append(f"⚠️ Цепочка нарушена с записи №{state['broken']}")
    else:
        lines.append("⚠️ Прошлые отпечатки не совпадают с цепочкой — её переписали целиком")
    items = recent(limit)
    if items:
        lines.append("")
        for item in items:
            moment = datetime.fromtimestamp(item["at"], NSK).strftime("%d.%m %H:%M")
            detail = item["detail"] if item["detail"] not in ("{}", "") else ""
            lines.append(f"№{item['seq']} {moment} · {item['action']} · {item['kind']} {item['actor'][:8]}"
                         + (f" · <code>{_escape(detail[:120])}</code>" if detail else ""))
    return "\n".join(lines)


def _escape(text: str) -> str:
    return text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def enabled() -> bool:
    return bool(_STATE.get("db_path")) and os.environ.get("AUDIT_CHAIN", "1") != "0"
