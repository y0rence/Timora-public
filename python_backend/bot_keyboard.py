"""Меню расписания для чатов Telegram и ВК."""

from __future__ import annotations

import asyncio
import contextvars
import html
import json
import logging
import re
import sqlite3
import time
from datetime import date, timedelta
from typing import Any, Awaitable, Callable, Optional

import bot_i18n
import sqlite_db

log = logging.getLogger("native-api.keyboard")

# Подписи кнопок — это и тексты, которые Telegram присылает боту при нажатии.
MENU = "в меню"
SCHEDULE_OPEN = "📅 Расписание"      # прежняя кнопка ВКонтакте, доступна в старых сообщениях
CHAT_OPEN = "Timora в чате"
PROFILE = "👤 Профиль"
CHANGE_INSTITUTION = "Изменить вуз"
CHANGE_GROUP = "Изменить группу"
DOWNLOAD = "Скачать приложение Timora"
PREV_DAY = "‹ Предыдущий день"
NEXT_DAY = "Следующий день ›"
VK_MENU = "⬅ Меню"                  # ВКонтакте: назад в меню бота
TODAY = "на сегодня"
TOMORROW = "на завтра"
WEEK = "текущая неделя"
NEXT_WEEK = "следующая неделя"
OTHER = "расписание других групп"
TEACHER = "расписание преподавателя"
EIOS = "перейти в эиос"
CERTS = "заказать справку"
DIGEST = "оповещение с расписанием"
OPEN = "открыть Timora"
HOME = "в расписание"
BACK = "обратно"
OTHER_UNI = "🏫 другой вуз"      # выбор любого подключённого вуза: его группы и расписание
BUTTONS = frozenset({MENU, TODAY, TOMORROW, WEEK, NEXT_WEEK, OTHER, TEACHER, EIOS, CERTS, DIGEST, OPEN, HOME, BACK,
                     SCHEDULE_OPEN, CHAT_OPEN, PROFILE, CHANGE_INSTITUTION, CHANGE_GROUP, DOWNLOAD,
                     PREV_DAY, NEXT_DAY, VK_MENU, OTHER_UNI})

# Сколько групп показываем кнопками за раз. Больше — сначала выбор буквы.
MAX_GROUP_BUTTONS = 90
# ВКонтакте показывает не больше 9 строк клавиатуры (_vk_keyboard): строка навигации + 8 строк по 4 кнопки.
# Раньше список из 90 групп обрезался на 24-й — остальные группы в ВК было не выбрать.
VK_MAX_GROUP_BUTTONS = 32
VK_PER_ROW = 4
MAX_INSTITUTION_BUTTONS = 32       # больше — сначала выбор города
MAX_TEACHER_BUTTONS = 24
# Telegram режет сообщение на 4096 символах — неделю отправляем частями.
MESSAGE_LIMIT = 3800
GROUPS_TTL = 600

_WEEKDAYS = ("понедельник", "вторник", "среда", "четверг", "пятница", "суббота", "воскресенье")

_STATE: dict[str, Any] = {"db_path": ""}
# Заполняет native_api при старте:
#   range(institution, group, "dd.mm.yyyy", "dd.mm.yyyy") -> {"days": {"dd.mm.yyyy": [lessons]}}
#   groups(institution) -> {"groups": [...]}, teachers(institution) -> {"teachers": [...]}
#   teacher_schedule(name, "dd.mm.yyyy") -> {"days": [ScheduleDay]}
HOOKS: dict[str, Callable[..., Awaitable[dict[str, Any]]]] = {}
_GROUPS: dict[str, tuple[float, list[str]]] = {}


# Платформа текущего разговора: «telegram» или «vk». Кнопки одинаковые, отличаются отправка и ссылки.
_PLATFORM: contextvars.ContextVar[str] = contextvars.ContextVar("keyboard_platform", default="telegram")
# Пользователи ВКонтакте хранятся в той же таблице со сдвигом ключа: id VK и Telegram не пересекаются.
VK_KEY_OFFSET = 10 ** 12


def _is_vk() -> bool:
    return _PLATFORM.get() == "vk"


def _default_enabled() -> bool:
    """По умолчанию: Telegram — выключены (включаются в мини-аппе), ВКонтакте — включены."""
    return _is_vk()


def _key(user_id: int) -> int:
    return int(user_id) + (VK_KEY_OFFSET if _is_vk() else 0)


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("BEGIN IMMEDIATE")
        connection.execute(
            "CREATE TABLE IF NOT EXISTS tg_keyboard("
            "tg_user_id INTEGER PRIMARY KEY, enabled INTEGER NOT NULL DEFAULT 0, "
            "institution TEXT NOT NULL DEFAULT '', mode TEXT NOT NULL DEFAULT 'main', "
            "target TEXT NOT NULL DEFAULT '', back TEXT NOT NULL DEFAULT '', updated_at REAL NOT NULL DEFAULT 0)"
        )
        columns = {row[1] for row in connection.execute("PRAGMA table_info(tg_keyboard)")}
        for column, definition in (("view_institution", "TEXT NOT NULL DEFAULT ''"),
                                   ("chat_open", "INTEGER NOT NULL DEFAULT 0"),
                                   ("day", "TEXT NOT NULL DEFAULT ''")):
            if column not in columns:
                connection.execute(f"ALTER TABLE tg_keyboard ADD COLUMN {column} {definition}")
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path") or ""
    if not path:
        return None
    try:
        return sqlite_db.connect(path, timeout=10)
    except Exception as error:  # pragma: no cover - защита от битой БД
        log.warning("keyboard: db unavailable: %r", error)
        return None


def _row(user_id: int) -> dict[str, Any]:
    connection = _connection()
    if not connection:
        return {}
    try:
        row = connection.execute("SELECT * FROM tg_keyboard WHERE tg_user_id=?", (_key(user_id),)).fetchone()
        return dict(row) if row else {}
    except sqlite3.Error:
        return {}
    finally:
        connection.close()


def _store(user_id: int, **fields: Any) -> None:
    allowed = {"enabled", "institution", "mode", "target", "back", "view_institution", "chat_open", "day"}
    fields = {key: value for key, value in fields.items() if key in allowed}
    connection = _connection()
    if not connection:
        raise RuntimeError("database unavailable")
    try:
        connection.execute("INSERT OR IGNORE INTO tg_keyboard(tg_user_id, enabled, updated_at) VALUES(?,?,?)",
                           (_key(user_id), 1 if _default_enabled() else 0, time.time()))
        if fields:
            columns = ", ".join(f"{key}=?" for key in fields)
            connection.execute(f"UPDATE tg_keyboard SET {columns}, updated_at=? WHERE tg_user_id=?",
                               (*fields.values(), time.time(), _key(user_id)))
        connection.commit()
    finally:
        connection.close()


def status(user_id: int) -> dict[str, Any]:
    if _is_vk():
        return {"enabled": True}          # в ВКонтакте кнопка расписания обязательна
    row = _row(user_id)
    return {"enabled": bool(row.get("enabled")) if row else _default_enabled()}


def forget(user_id: int) -> None:
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("DELETE FROM tg_keyboard WHERE tg_user_id=?", (_key(user_id),))
        connection.commit()
    finally:
        connection.close()


# ── Кнопки ──────────────────────────────────────────────────────────────────

def _button(text: str, url: str = "", *, external: bool = False) -> dict[str, Any]:
    """Без поля style: Telegram рисует такие кнопки в цветах своей темы — светлые в светлой,
    тёмные в тёмной, как монохромные карточки Timora. Своих цветов Bot API не даёт:
    style умеет только синий, зелёный и красный, и от темы они не зависят."""
    button: dict[str, Any] = {"text": text}
    if url:
        button["url" if external else "web_app"] = url if external else {"url": url}
    return button


def _rows(buttons: list[dict[str, Any]], per_row: int) -> list[list[dict[str, Any]]]:
    return [buttons[index:index + per_row] for index in range(0, len(buttons), per_row)]


def _markup(rows: list[list[dict[str, Any]]], placeholder: str = "Номер группы или кнопка ниже") -> dict[str, Any]:
    return {"keyboard": rows, "resize_keyboard": True, "is_persistent": True, "input_field_placeholder": placeholder}


def _plain(text: str) -> str:
    """HTML-разметка Telegram → обычный текст (ВКонтакте её не понимает)."""
    return html.unescape(re.sub(r"<[^>]+>", "", text or ""))


def _vk_keyboard(markup: Optional[dict[str, Any]]) -> Optional[str]:
    """Клавиатура Telegram (rows с text/web_app) → клавиатура ВКонтакте. Кнопки текста — как ответ;
    кнопки-ссылки открывают страницу. Пустая клавиатура убирает прежнюю."""
    if not markup:
        return None
    if markup.get("remove_keyboard"):
        return json.dumps({"buttons": [], "one_time": False})
    rows = []
    for row in markup.get("keyboard") or []:
        buttons = []
        for button in row:
            label = button.get("text", "")[:40]
            url = button.get("url") or (button.get("web_app") or {}).get("url")
            if url:
                buttons.append({"action": {"type": "open_link", "link": url, "label": label}})
            else:
                buttons.append({"action": {"type": "text", "label": label}, "color": "secondary"})
        if buttons:
            rows.append(buttons)
    return json.dumps({"one_time": False, "inline": False, "buttons": rows[:9]}, ensure_ascii=False)


def _institution(institution: str) -> dict[str, Any]:
    import institutions

    return institutions.get(institution) or {}


def _miniapp_url(screen: str = "") -> str:
    if _is_vk():
        import vk_link

        return vk_link.mini_app_url()
    import telegram_link

    url = telegram_link.MINIAPP_URL
    return url + ("&" if "?" in url else "?") + f"screen={screen}" if screen else url


def _day_rows() -> list[list[dict[str, Any]]]:
    return [[_button(TODAY), _button(TOMORROW)],
            [_button(WEEK), _button(NEXT_WEEK)]]


def _day_navigation() -> list[dict[str, Any]]:
    return [_button(PREV_DAY), _button(NEXT_DAY)]


def chat_keyboard(institution: str) -> dict[str, Any]:
    extra = [row for row in main_keyboard(institution)["keyboard"]
             if row[0]["text"] not in {MENU, VK_MENU, TODAY, WEEK, TEACHER}]
    return _markup([[_button(VK_MENU if _is_vk() else MENU)], *_day_rows(), _day_navigation(),
                    [_button(TEACHER)], [_button(PROFILE)], *extra], "Выберите день или откройте профиль")


def profile_keyboard() -> dict[str, Any]:
    return _markup([[_button(CHANGE_INSTITUTION), _button(CHANGE_GROUP)], [_button(DOWNLOAD)], [_button(HOME)]])


def main_keyboard(institution: str) -> dict[str, Any]:
    info = _institution(institution)
    features = info.get("features") or []
    vk = _is_vk()
    rows = [*([] if vk else [[_button(MENU)]]), *_day_rows(), [_button(OTHER)]]
    if vk:
        rows.append([_button(VK_MENU)])
    if "teachers" in features:
        rows.append([_button(TEACHER)])
    links = []
    if info.get("eios_url"):
        links.append(_button(EIOS, url=info["eios_url"]))
    if "certificates" in features:
        links.append(_button(CERTS))          # заказ — прямо в чате (cert_bot); без ЭИОС бот объяснит, что подключить
    if links:
        rows.append(links)
    if not vk:
        rows.append([_button(DIGEST)])
        rows.append([_button(OPEN, url=_miniapp_url())])
    return _markup(rows)


def _nav_row(back: bool = True) -> list[dict[str, Any]]:
    return [_button(HOME)] + ([_button(BACK)] if back else [])


def target_keyboard() -> dict[str, Any]:
    """Открыта чужая группа или преподаватель: дни и недели относятся к ним."""
    return _markup([_nav_row(), *_day_rows(), _day_navigation()])


def _choice_keyboard(names: list[str], per_row: int, back: bool = True, extra: Optional[list[str]] = None) -> dict[str, Any]:
    if _is_vk():
        per_row = VK_PER_ROW          # 8 строк по 4 — столько ВКонтакте показывает под строкой навигации
    nav = _nav_row(back) + [_button(label) for label in extra or []]
    return _markup([nav, *_rows([_button(name) for name in names], per_row)])


def _max_groups() -> int:
    return VK_MAX_GROUP_BUTTONS if _is_vk() else MAX_GROUP_BUTTONS


# ── Другой вуз: выбор любого подключённого вуза ─────────────────────────────

def institution_choices() -> list[dict[str, str]]:
    """Подключённые вузы для кнопок: короткое имя (подпись), id, город. По городу, затем по имени."""
    import institutions

    items = [{"id": v["id"], "label": v.get("short") or v["id"], "city": v.get("city") or ""}
             for v in institutions.connected()]
    items.sort(key=lambda v: (v["city"], v["label"].casefold()))
    seen: dict[str, int] = {}
    for item in items:                      # одинаковые короткие имена в разных городах различаем городом
        seen[item["label"]] = seen.get(item["label"], 0) + 1
    for item in items:
        if seen[item["label"]] > 1:
            item["label"] = f"{item['label']} ({item['city']})"
    return items


def _matches(label: str, text: str) -> bool:
    wanted = (text or "").strip().casefold()
    return bool(wanted) and wanted in (label.casefold(), bot_i18n.t(label).casefold())


def find_institution(text: str, city: str = "") -> str:
    for item in institution_choices():
        if (not city or item["city"] == city) and _matches(item["label"], text):
            return item["id"]
    return ""


# ── Группы: поиск и выбор по букве ─────────────────────────────────────────

def canon(value: str) -> str:
    """«ИП-514», «ип 514», «ИП_514» → «ИП514»."""
    return re.sub(r"[\s\-‐-―_.]+", "", str(value or "")).upper()


def _prefix(name: str) -> str:
    """Буквенная часть номера: «ИП-514» → «ИП»."""
    match = re.match(r"[^\d]+", canon(name))
    return match.group(0) if match else canon(name)[:1]


def _name(item: Any) -> str:
    value = item.get("name") if isinstance(item, dict) else getattr(item, "name", "")
    return " ".join(str(value or "").split())


async def group_names(institution: str) -> list[str]:
    cached = _GROUPS.get(institution)
    if cached and cached[0] > time.time():
        return cached[1]
    payload = await HOOKS["groups"](institution)
    names = sorted({_name(item) for item in (payload or {}).get("groups") or [] if _name(item)}, key=canon)
    if names:
        _GROUPS[institution] = (time.time() + GROUPS_TTL, names)
    return names


def find_group(names: list[str], text: str) -> str:
    wanted = canon(text)
    if not wanted:
        return ""
    return next((name for name in names if canon(name) == wanted), "")


def _narrow(inside: list[str], base: str) -> list[str]:
    """Следующий символ номера, пока не появится выбор: «ПМ» → «ПМ0», «ПМ1»… (одна буквенная часть у всех)."""
    length = len(base)
    while True:
        length += 1
        parts = sorted({canon(name)[:length] for name in inside})
        if len(parts) > 1 or all(len(canon(name)) <= length for name in inside):
            return parts


def buckets(names: list[str], prefix: str) -> tuple[list[str], list[str]]:
    """(кнопки-разделы, группы) для текущего шага выбора.

    prefix "" — весь вуз: если групп немного, показываем их сразу, иначе первые буквы.
    "И" — группы на букву; если их слишком много, сначала буквенные части номера (ИП, ИВ…).
    "=ИП" — группы с буквенной частью ровно «ИП».
    "^ИП5" — группы, номер которых начинается с «ИП5»: следующий шаг, когда буквенная часть одна,
    а групп больше, чем помещается кнопками (в ВКонтакте — 32). Раньше лишние группы просто обрезались."""
    if prefix.startswith("="):
        base = prefix[1:]
        inside = [name for name in names if _prefix(name) == base]
    elif prefix.startswith("^"):
        base = prefix[1:]
        inside = [name for name in names if canon(name).startswith(base)]
    else:
        base = prefix
        inside = [name for name in names if canon(name).startswith(prefix)]
    if len(inside) <= _max_groups():
        return [], inside
    if not prefix:
        return sorted({canon(name)[:1] for name in inside}), []
    if not prefix.startswith(("=", "^")):
        parts = sorted({_prefix(name) for name in inside})
        if len(parts) > 1:
            return parts, []
    parts = _narrow(inside, base)
    if len(parts) > 1:
        return parts, []
    return [], inside[:_max_groups()]


def section_target(prefix: str, section: str) -> str:
    """Куда ведёт кнопка-раздел: с верхнего уровня — на букву, с буквы — на буквенную часть,
    дальше — на начало номера."""
    if not prefix:
        return section
    if not prefix.startswith(("=", "^")) and section.isalpha():
        return "=" + section
    return "^" + section


def parent_section(prefix: str) -> str:
    return prefix[1:2] if prefix.startswith(("=", "^")) else ""


# ── Текст расписания ────────────────────────────────────────────────────────

def _day_title(day: date) -> str:
    """«Понедельник, 5 октября» — на языке собеседника (bot_i18n)."""
    return bot_i18n.day_title(day)


def _field(item: Any, name: str) -> Any:
    return item.get(name) if isinstance(item, dict) else getattr(item, name, None)


def _lessons(raw: list[Any]) -> list[dict[str, Any]]:
    """Как у утренней рассылки, плюс группы на паре (для расписания преподавателя)."""
    import schedule_digest

    items = schedule_digest.normalize_lessons(raw)
    groups: dict[tuple[str, str], list[str]] = {}
    for lesson in raw or []:
        names = _field(lesson, "groups") or []
        if names:
            key = (" ".join(str(_field(lesson, "start") or "").split()), " ".join(str(_field(lesson, "name") or "").split()))
            groups[key] = [str(name) for name in names if name]
    for item in items:
        item["groups"] = groups.get((item["start"], item["name"]), [])
    return items


def _lesson_lines(lesson: dict[str, Any], teacher_view: bool) -> list[str]:
    import schedule_digest

    # Предмет, тип занятия, аудитория и ФИО — на языке собеседника (bot_i18n); номера групп — как есть.
    time_range = lesson["start"] + (f"–{lesson['end']}" if lesson["end"] else "")
    title = bot_i18n.lesson_title(lesson["name"], lesson["type"])
    title = " · ".join(filter(None, (title[:450], schedule_digest.status_label(lesson))))
    lines = [f"<b>{html.escape(time_range[:32])}</b> {html.escape(title[:500])}"]
    if teacher_view:
        details = [f"👥 {', '.join(lesson['groups'])}"] if lesson.get("groups") else []
        if lesson["room"]:
            details.append(f"📍 {bot_i18n.room(lesson['room'])}")
        if details:
            lines.append(html.escape(" · ".join(details)[:500]))
        return lines
    for part in lesson.get("subgroups") or [{"subgroup": "", **lesson}]:
        details = [bot_i18n.t(part["subgroup"])] if part["subgroup"] else []
        if part["room"]:
            details.append(f"📍 {bot_i18n.room(part['room'])}")
        if part["teachers"]:
            details.append(bot_i18n.person(", ".join(part["teachers"])))
        if details:
            lines.append(html.escape(" · ".join(details)[:500]))
    if lesson.get("by"):
        lines.append(html.escape(schedule_digest.added_by(lesson["by"])))
    return lines


def format_day(lessons: list[dict[str, Any]], day: date, who: str, title: str, teacher_view: bool = False) -> str:
    import schedule_digest

    lines = [f"📅 <b>{html.escape(bot_i18n.t(title))} · {html.escape(who)}</b>", html.escape(_day_title(day))]
    if not lessons:
        lines += ["", bot_i18n.t("Пар нет 🎉")]
        return "\n".join(lines)
    lines.append(html.escape(schedule_digest.pairs_summary(lessons)))
    for index, lesson in enumerate(lessons, start=1):
        first, *rest = _lesson_lines(lesson, teacher_view)
        lines += ["", f"{index}. {first}", *rest]
    return "\n".join(lines)


def format_week(days: dict[date, list[dict[str, Any]]], monday: date, who: str, title: str,
                teacher_view: bool = False, *, report_missing: bool = False) -> list[str]:
    """Неделя одним или несколькими сообщениями (режем по границе дня)."""
    sunday = monday + timedelta(days=6)
    header = (f"🗓 <b>{html.escape(bot_i18n.t(title))} · {html.escape(who)}</b>\n"
              f"{bot_i18n.day_month(monday)} – {bot_i18n.day_month(sunday)}")
    week = [monday + timedelta(days=offset) for offset in range(7)]
    if not any(days.get(day) for day in week) and (not report_missing or all(day in days for day in week)):
        return [header + "\n\n" + bot_i18n.t("На этой неделе пар нет 🎉")]
    blocks = []
    for day in week:
        lessons = days.get(day) or []
        heading = f"<b>{html.escape(bot_i18n.day_title(day, short=True))}</b>"
        if report_missing and day not in days:
            blocks.append(f"{heading} — {bot_i18n.t('данные не загрузились')}")
            continue
        if day == sunday and not lessons:
            continue                  # пустое воскресенье не показываем
        if not lessons:
            blocks.append(f"{heading} — {bot_i18n.t('пар нет')}")
            continue
        lines = [heading]
        for lesson in lessons:
            lines += _lesson_lines(lesson, teacher_view)
        blocks.extend(_line_pages(lines))
    messages, current = [], header
    for block in blocks:
        if len(current) + len(block) + 2 > MESSAGE_LIMIT:
            messages.append(current)
            current = block
        else:
            current += "\n\n" + block
    messages.append(current)
    return messages


def _line_pages(lines: list[str]) -> list[str]:
    """Разрезает ответ по целым строкам. HTML каждой строки остаётся закрытым."""
    pages, current = [], ""
    for line in lines:
        if len(current) + len(line) + 1 > MESSAGE_LIMIT:
            pages.append(current)
            current = line
        else:
            current = f"{current}\n{line}" if current else line
    if current:
        pages.append(current)
    return pages


# ── Загрузка расписания ─────────────────────────────────────────────────────

class ScheduleUnavailable(RuntimeError):
    pass


def _parse(key: str) -> Optional[date]:
    try:
        day, month, year = (int(part) for part in key.split("."))
        return date(year, month, day)
    except (ValueError, AttributeError):
        return None


def _step_chat_day(user_id: int, today: date, step: int) -> date:
    connection = _connection()
    if not connection:
        return today + timedelta(days=step)
    try:
        with connection:
            connection.execute("BEGIN IMMEDIATE")
            key = _key(user_id)
            row = connection.execute("SELECT day FROM tg_keyboard WHERE tg_user_id=?", (key,)).fetchone()
            current = (_parse(row["day"]) if row else None) or today
            selected = current + timedelta(days=step)
            connection.execute("UPDATE tg_keyboard SET day=?, updated_at=? WHERE tg_user_id=?",
                               (selected.strftime("%d.%m.%Y"), time.time(), key))
        return selected
    finally:
        connection.close()


async def group_days(institution: str, group: str, start: date, end: date) -> dict[date, list[dict[str, Any]]]:
    try:
        payload = await HOOKS["range"](institution, group, start.strftime("%d.%m.%Y"), end.strftime("%d.%m.%Y"))
    except Exception as error:
        if start == end and "schedule" in HOOKS:
            return await _group_day(institution, group, start)
        log.info("keyboard: schedule %s/%s unavailable (%s)", institution, group, type(error).__name__)
        raise ScheduleUnavailable() from error
    days = (payload or {}).get("days")
    if not isinstance(days, dict):
        raise ScheduleUnavailable()
    result = {}
    for key, lessons in days.items():
        parsed = _parse(key)
        if parsed and isinstance(lessons, list):
            result[parsed] = _lessons(lessons)
    if start == end and start not in result:
        return await _group_day(institution, group, start)
    return result


async def _group_day(institution: str, group: str, day: date) -> dict[date, list[dict[str, Any]]]:
    try:
        payload = await HOOKS["schedule"](group, day.strftime("%d.%m.%Y"), institution)
        if not isinstance(payload.get("lessons"), list) or payload.get("source") == "soon":
            raise ScheduleUnavailable()
        return {day: _lessons(payload["lessons"])}
    except Exception as error:
        raise ScheduleUnavailable() from error


async def teacher_days(name: str, start: date, end: date) -> dict[date, list[dict[str, Any]]]:
    """Расписание преподавателя приходит неделями: берём все недели, которых касается отрезок."""
    result: dict[date, list[dict[str, Any]]] = {}
    monday = start - timedelta(days=start.weekday())
    titles = [day.capitalize() for day in _WEEKDAYS]
    while monday <= end:
        try:
            payload = await HOOKS["teacher_schedule"](name, monday.strftime("%d.%m.%Y"))
        except Exception as error:
            log.info("keyboard: teacher schedule unavailable (%s)", type(error).__name__)
            raise ScheduleUnavailable() from error
        for item in (payload or {}).get("days") or []:
            title = str(_field(item, "title") or "")
            if title in titles:
                result[monday + timedelta(days=titles.index(title))] = _lessons(_field(item, "lessons") or [])
        monday += timedelta(days=7)
    return result


async def teacher_names(institution: str) -> list[str]:
    payload = await HOOKS["teachers"](institution)
    return sorted({_name(item) for item in (payload or {}).get("teachers") or [] if _name(item)})


def find_teachers(names: list[str], text: str) -> list[str]:
    words = [word for word in re.split(r"[\s.,]+", text.lower().replace("ё", "е")) if word]
    if not words:
        return []
    exact = [name for name in names if name.lower() == text.strip().lower()]
    if exact:
        return exact

    def matches(name: str) -> bool:
        # Каждое слово — начало своей части ФИО: «петров петр» не находит «Петрову Анну».
        parts = [part for part in re.split(r"[\s.]+", name.lower().replace("ё", "е")) if part]
        for word in words:
            index = next((i for i, part in enumerate(parts)
                          if part.startswith(word) or (len(part) == 1 and word.startswith(part))), -1)
            if index < 0:
                return False
            parts.pop(index)
        return True

    return [name for name in names if matches(name)]


# ── Отправка ────────────────────────────────────────────────────────────────

async def _send(chat_id: int, text: str, markup: Optional[dict[str, Any]] = None) -> tuple[bool, str]:
    if _is_vk():
        import vk_link

        try:
            await vk_link.send(chat_id, _plain(text), _vk_keyboard(markup))
            return True, ""
        except Exception as error:  # noqa: BLE001 — сбой ВК не должен валить обработку
            log.info("keyboard: vk send failed (%s)", type(error).__name__)
            return False, str(error)
    import telegram_link

    params: dict[str, Any] = {"chat_id": chat_id, "text": text, "parse_mode": "HTML", "disable_web_page_preview": True}
    if markup:
        params["reply_markup"] = markup
    result, error = await telegram_link._call_raw("sendMessage", params)
    return result is not None, error or ""


async def _send_all(chat_id: int, texts: list[str], markup: dict[str, Any]) -> None:
    """Клавиатуру прикладываем к последнему сообщению — она заменит предыдущую."""
    for index, text in enumerate(texts):
        await _send(chat_id, text, markup if index == len(texts) - 1 else None)


def _blocked(error: str) -> bool:
    import schedule_digest

    return schedule_digest._blocked(error, schedule_digest._TG_BLOCKED)


async def set_enabled(user_id: int, enabled: bool, institution: str = "") -> tuple[bool, bool]:
    """(получилось, бот заблокирован). Включение отправляет приглашение открыть меню."""
    current = await asyncio.to_thread(_row, user_id)
    institution = institution or current.get("institution") or ""
    if enabled:
        ok, error = await _send(user_id, "Нажмите «Timora в чате», чтобы открыть расписание.",
                                {"inline_keyboard": [[{"text": CHAT_OPEN, "callback_data": "kb_chat_open"}]]})
        if not ok:
            return False, _blocked(error)
        await asyncio.to_thread(_store, user_id, enabled=1, institution=institution)
        return True, False
    await close_chat(user_id)
    await asyncio.to_thread(_store, user_id, enabled=0)
    await _send(user_id, "Кнопки расписания убраны.", {"remove_keyboard": True})
    return True, False


def _default_institution() -> str:
    import institutions

    return institutions.DEFAULT_INSTITUTION


def _profile(user_id: int) -> dict[str, Any]:
    import users

    return users.profile({"vk_user_id" if _is_vk() else "tg_user_id": int(user_id)}) or {}


def _mine(user_id: int, stored_institution: str) -> tuple[str, str]:
    """Свой вуз и группа — из общего профиля (те же, что в приложении и мини-аппе)."""
    import institutions
    import profile_sync
    profile = _profile(user_id)
    if _is_vk():
        group = (profile.get("group") or "").strip()
    else:
        import telegram_link

        group = (profile.get("group") or telegram_link.saved_group(int(user_id)) or "").strip()
    institution = profile_sync.public(profile["id"]).get("institution", "") if profile.get("id") else ""
    for candidate in (institution, stored_institution):
        if candidate and institutions.is_supported(candidate):
            return candidate, group
    return _default_institution(), group


def _nsk_today(institution: str = "") -> date:
    """Сегодня по поясу вуза (Екатеринбург и Новосибирск различаются на два часа)."""
    import institutions
    import schedule_digest
    from zoneinfo import ZoneInfo

    tz = institutions.get(institution).get("tz") or "Asia/Novosibirsk"
    return schedule_digest.now_nsk().astimezone(ZoneInfo(tz)).date()


def _short(institution: str) -> str:
    return _institution(institution).get("short", "")


async def _show(chat_id: int, kind: str, target: str, institution: str, button: str, markup: dict[str, Any],
                selected: Optional[date] = None) -> None:
    """kind: group — группа target, teacher — преподаватель target."""
    today = _nsk_today(institution)
    teacher_view = kind == "teacher"
    who = (bot_i18n.person(target) if teacher_view
           else " · ".join(part for part in (target, bot_i18n.t(_short(institution))) if part))
    if selected is not None:
        start = end = selected
        title = "Расписание на день"
    elif button in (TODAY, TOMORROW):
        day = today + timedelta(days=1 if button == TOMORROW else 0)
        title = "Пары на завтра" if button == TOMORROW else "Пары на сегодня"
        start = end = day
    else:
        start = today - timedelta(days=today.weekday()) + timedelta(days=7 if button == NEXT_WEEK else 0)
        end = start + timedelta(days=6)
        title = "Следующая неделя" if button == NEXT_WEEK else "Текущая неделя"
    try:
        days = await (teacher_days(target, start, end) if teacher_view else group_days(institution, target, start, end))
    except ScheduleUnavailable:
        await _send(chat_id, "Расписание сейчас не загружается. Попробуйте через пару минут.", markup)
        return
    # Названия предметов и типов занятий — перевести до отправки (готовые берутся из базы мгновенно).
    await bot_i18n.prepare([value for lessons in days.values() for lesson in lessons
                            for value in (lesson["name"], lesson["type"])], actor=f"bot:{chat_id}")
    if start == end:
        await _send_all(chat_id, _line_pages(format_day(days.get(start) or [], start, who, title, teacher_view).splitlines()), markup)
    else:
        await _send_all(chat_id, format_week(days, start, who, title, teacher_view, report_missing=not teacher_view), markup)


async def _open_chat(chat_id: int, user_id: int) -> None:
    if not (await asyncio.to_thread(_profile, user_id)).get("id"):
        await _send(chat_id, "Откройте Timora и войдите в аккаунт, затем вернитесь в чат.",
                    _markup([[_button("Открыть Timora", _miniapp_url())]]))
        return
    institution, _ = await asyncio.to_thread(_mine, user_id, "")
    if (await _send(chat_id, "<b>Timora в чате</b>\nВыберите день, неделю или откройте профиль.",
                   chat_keyboard(institution)))[0]:
        await asyncio.to_thread(_store, user_id, chat_open=1, mode="main", target="", back="", day="", view_institution="")


async def close_chat(user_id: int, platform: str = "telegram") -> bool:
    """Сбрасывает режим чата и сообщает, могла ли остаться клавиатура Telegram."""
    token = _PLATFORM.set(platform)
    try:
        row = await asyncio.to_thread(_row, user_id)
        if row.get("chat_open"):
            await asyncio.to_thread(_store, user_id, chat_open=0, mode="main", target="", back="", day="", view_institution="")
        return bool(row.get("chat_open") or row.get("enabled"))
    finally:
        _PLATFORM.reset(token)


async def _show_profile(chat_id: int, user_id: int, institution: str, group: str) -> None:
    await asyncio.to_thread(_store, user_id, mode="profile", target="", back="", day="", view_institution="")
    await _send(chat_id, f"<b>Профиль</b>\nВуз: {html.escape(_short(institution) if group else 'выберите вуз')}\n"
                         f"Группа: {html.escape(group or 'выберите группу')}", profile_keyboard())


async def _download_links(chat_id: int) -> None:
    from client_versions import STORE_URLS

    buttons = [_button("iOS · App Store", STORE_URLS["ios"], external=True),
               _button("Android", STORE_URLS["android"], external=True)]
    if _is_vk():
        await _send(chat_id, "Выберите систему телефона.", _markup([buttons, [_button(PROFILE)]]))
    else:
        import telegram_link

        await telegram_link.send_message(chat_id, "Выберите систему телефона.", keyboard=[buttons])


# ── Обработка сообщений (вызывается из telegram_link) ───────────────────────

async def handle_message(chat_id: int, user_id: int, text: str) -> bool:
    """True — сообщение обработано здесь. Выключенные кнопки не перехватывают ничего,
    кроме нажатий на старую клавиатуру: её бот убирает."""
    text = " ".join((text or "").split())
    if not text or text.startswith("/"):
        return False
    import cert_bot

    text = bot_i18n.incoming(text, BUTTONS | frozenset(cert_bot.known_labels()))   # подпись кнопки на языке человека → русская
    if text == CHAT_OPEN:
        await _open_chat(chat_id, user_id)
        return True
    row = await asyncio.to_thread(_row, user_id)
    chat_open = bool(row.get("chat_open"))
    if chat_open and not (await asyncio.to_thread(_profile, user_id)).get("id"):
        await asyncio.to_thread(_store, user_id, chat_open=0, mode="main", day="")
        await _open_chat(chat_id, user_id)
        return True
    if not chat_open:
        if text in BUTTONS and not _is_vk():
            await _send(chat_id, "Нажмите «Timora в чате», чтобы открыть расписание.", {"remove_keyboard": True})
            return True
        return False
    institution, group = await asyncio.to_thread(_mine, user_id, row.get("institution") or "")
    mode, target, back = row.get("mode") or "main", row.get("target") or "", row.get("back") or ""
    import institutions as _registry

    # Какой вуз сейчас открыт: выбранный через «🏫 другой вуз» или свой (из профиля).
    viewed = row.get("view_institution") or ""
    view = viewed if viewed and _registry.is_supported(viewed) else institution

    async def go(new_mode: str, new_target: str = "", new_back: str = "") -> None:
        fields = {"mode": new_mode, "target": new_target, "back": new_back, "day": ""}
        if new_mode == "main":
            fields["view_institution"] = ""        # в своё расписание — снова свой вуз
        await asyncio.to_thread(_store, user_id, **fields)

    main = chat_keyboard(institution)
    if text == SCHEDULE_OPEN:
        await go("main")
        await _send(chat_id, f"📅 Ваше расписание{' · ' + html.escape(group) if group else ''}: выберите день или неделю.", main)
        return True
    if text == HOME:
        await go("main")
        await _send(chat_id, f"📅 Ваше расписание{' · ' + html.escape(group) if group else ''}: выберите день или неделю.", main)
        return True
    if text in (MENU, VK_MENU):
        if _is_vk():
            import vk_link

            await close_chat(user_id, "vk")
            await vk_link.send(chat_id, "Главное меню Timora.", vk_link._keyboard(cabinet=False))
            return True
        import telegram_link

        await telegram_link.send_welcome(chat_id)
        return True
    if text == PROFILE or (text == BACK and mode.startswith("profile")):
        await _show_profile(chat_id, user_id, institution, group)
        return True
    if text == DOWNLOAD:
        await _download_links(chat_id)
        return True
    if text == CHANGE_INSTITUTION or (text == CHANGE_GROUP and not group):
        await _open_institutions(chat_id, user_id, "", profile=True)
        return True
    if text == CHANGE_GROUP:
        await asyncio.to_thread(_store, user_id, view_institution=institution)
        await _open_groups(chat_id, user_id, institution, "", profile=True)
        return True
    if mode == "profile_inst" and text not in BUTTONS:
        return await _pick_institution(chat_id, user_id, target, text, profile=True)
    if mode == "profile_groups" and text not in BUTTONS:
        return await _pick_profile_group(chat_id, user_id, view, target, text)
    platform = "vk" if _is_vk() else "telegram"
    if text == CERTS:
        await cert_bot.start(platform, chat_id, user_id, _send, go, main)
        return True
    if mode in cert_bot.MODES or text == cert_bot.LABEL_MINE:
        if await cert_bot.handle(platform, chat_id, user_id, text, mode, target, _send, go, main):
            return True
    if text == DIGEST:
        await _digest_card(chat_id, user_id, institution, group)
        return True
    if text in (EIOS, OPEN):
        # Старые клиенты Telegram присылают подпись кнопки текстом, если не умеют открывать веб-приложения.
        await _send(chat_id, "Обновите Telegram — эта кнопка открывает страницу внутри мессенджера.", main)
        return True
    if text == OTHER:
        await _open_groups(chat_id, user_id, view, "")
        return True
    if text == OTHER_UNI:
        await _open_institutions(chat_id, user_id, "")
        return True
    if mode == "inst" and text not in BUTTONS:
        return await _pick_institution(chat_id, user_id, target, text)
    if text == TEACHER:
        await go("teacher_query")
        await _ask_teacher(chat_id)
        return True
    if text == BACK:
        if mode == "group":
            await _open_groups(chat_id, user_id, view, back)
        elif mode == "groups" and target:
            await _open_groups(chat_id, user_id, view, parent_section(target))
        elif mode == "groups":
            await _open_institutions(chat_id, user_id, "")
        elif mode == "inst" and target:
            await _open_institutions(chat_id, user_id, "")
        elif mode == "teacher":
            await go("teacher_query")
            await _ask_teacher(chat_id)
        else:
            await go("main")
            await _send(chat_id, "📅 Ваше расписание", main)
        return True
    if text in (TODAY, TOMORROW, WEEK, NEXT_WEEK, PREV_DAY, NEXT_DAY):
        if mode not in ("group", "teacher", "main"):
            await go("main")
        selected = None
        if text in (TODAY, TOMORROW, PREV_DAY, NEXT_DAY):
            today = _nsk_today(view if mode == "group" else institution)
            if text in (PREV_DAY, NEXT_DAY):
                selected = await asyncio.to_thread(_step_chat_day, user_id, today, 1 if text == NEXT_DAY else -1)
            else:
                selected = today + timedelta(days=int(text == TOMORROW))
                await asyncio.to_thread(_store, user_id, day=selected.strftime("%d.%m.%Y"))
        if mode == "group" and target:
            await _show(chat_id, "group", target, view, text, target_keyboard(), selected)
        elif mode == "teacher" and target:
            await _show(chat_id, "teacher", target, institution, text, target_keyboard(), selected)
        elif not group:
            await go("main")
            await _send(chat_id, "Сначала выберите вуз и группу в профиле.", main)
        else:
            await _show(chat_id, "group", group, institution, text, main, selected)
        return True

    # Не кнопка: выбор из списка, фамилия преподавателя или номер группы.
    if mode == "teacher_query":
        return await _pick_teacher(chat_id, user_id, institution, text)
    # Номер группы ищем в открытом вузе: в списке групп «другого вуза» — там, иначе — в своём.
    where = view if mode in ("groups", "group") else institution
    try:
        names = await group_names(where)
    except Exception as error:
        log.info("keyboard: groups unavailable (%s)", type(error).__name__)
        names = []
    if mode == "groups":
        sections, _ = buckets(names, target)
        if text.upper() in sections:
            await _open_groups(chat_id, user_id, where, section_target(target, text.upper()))
            return True
    found = find_group(names, text)
    if found:
        section = target if mode == "groups" else (back if mode == "group" else "")
        await go("group", found, section)
        await _show(chat_id, "group", found, where, TODAY, target_keyboard())
        return True
    if any(char.isdigit() for char in text):
        await _send(chat_id, f"Не нашёл группу «{html.escape(text[:40])}». Проверьте номер или выберите "
                             "в «расписании других групп».", None)
    else:
        await _send(chat_id, "Нажмите кнопку ниже или напишите номер группы, например <code>ИП-514</code>.", None)
    return True


async def expects_chat_input(user_id: int) -> bool:
    row = await asyncio.to_thread(_row, user_id)
    return bool(row.get("chat_open")) and row["mode"] in ("teacher_query", "profile_inst", "profile_groups")


async def _open_groups(chat_id: int, user_id: int, institution: str, prefix: str, *, profile: bool = False) -> None:
    try:
        names = await group_names(institution)
    except Exception as error:
        log.info("keyboard: groups unavailable (%s)", type(error).__name__)
        names = []
    if profile:
        await asyncio.to_thread(_store, user_id, mode="profile_groups", target=prefix, back="",
                                view_institution=institution)
    if not names:
        await _send(chat_id, "Список групп сейчас не загружается. Попробуйте через пару минут "
                             "или напишите номер группы сообщением.",
                    _choice_keyboard([], 3) if profile else chat_keyboard(institution))
        return
    sections, groups = buckets(names, prefix)
    if prefix and not sections and not groups:
        sections, groups = buckets(names, "")
        prefix = ""
    await asyncio.to_thread(_store, user_id, mode="profile_groups" if profile else "groups", target=prefix, back="")
    short = _short(institution)
    extra = [] if profile else [OTHER_UNI]
    if sections:
        shown = prefix.lstrip("=")
        where = f" на «{html.escape(shown)}»" if shown else (f" · {html.escape(short)}" if short else "")
        await _send(chat_id, f"👥 Группы{where}: выберите, с чего начинается номер, или напишите его целиком.",
                    _choice_keyboard(sections, 5 if not prefix else 4, extra=extra))
        return
    await _send(chat_id, "👥 Выберите группу" + (f" · {html.escape(short)}" if short else "") + " или напишите номер.",
                _choice_keyboard(groups, 3, extra=extra))


async def _open_institutions(chat_id: int, user_id: int, city: str, *, profile: bool = False) -> None:
    """Выбор вуза: все подключённые. Если их больше, чем помещается кнопками, — сначала город."""
    choices = institution_choices()
    mode = "profile_inst" if profile else "inst"
    if not city and len(choices) > MAX_INSTITUTION_BUTTONS:
        cities = sorted({item["city"] for item in choices if item["city"]})
        await asyncio.to_thread(_store, user_id, mode=mode, target="", back="")
        await _send(chat_id, "🏫 Выберите город — покажу его вузы.", _choice_keyboard(cities, 3, back=profile))
        return
    shown = [item["label"] for item in choices if not city or item["city"] == city]
    await asyncio.to_thread(_store, user_id, mode=mode, target=city, back="")
    await _send(chat_id, "🏫 Выберите новый вуз, затем группу." if profile else
                "🏫 Выберите вуз — покажу его группы и расписание любой из них.",
                _choice_keyboard(shown, 3, back=bool(city) or profile))


async def _pick_institution(chat_id: int, user_id: int, city: str, text: str, *, profile: bool = False) -> bool:
    choices = institution_choices()
    if not city and len(choices) > MAX_INSTITUTION_BUTTONS:
        for item in choices:
            if item["city"] and _matches(item["city"], text):
                await _open_institutions(chat_id, user_id, item["city"], profile=profile)
                return True
    found = find_institution(text, city)
    if not found:
        await _send(chat_id, "Выберите вуз кнопкой ниже.", None)
        return True
    await asyncio.to_thread(_store, user_id, view_institution=found)
    await _open_groups(chat_id, user_id, found, "", profile=profile)
    return True


async def _pick_profile_group(chat_id: int, user_id: int, institution: str, prefix: str, text: str) -> bool:
    import profile_sync
    import schedule_digest

    try:
        names = await group_names(institution)
    except Exception as error:
        log.info("keyboard: profile groups unavailable (%s)", type(error).__name__)
        names = []
    if not names:
        await _send(chat_id, "Список групп пока недоступен. Попробуйте ещё раз через пару минут.")
        return True
    sections, _ = buckets(names, prefix)
    if text.upper() in sections:
        await _open_groups(chat_id, user_id, institution, section_target(prefix, text.upper()), profile=True)
        return True
    group = find_group(names, text)
    if not group:
        await _send(chat_id, "Группа не найдена. Выберите её кнопкой или проверьте номер.")
        return True
    platform = "vk" if _is_vk() else "telegram"
    profile = await asyncio.to_thread(_profile, user_id)
    if not await asyncio.to_thread(profile_sync.set_study_selection, profile.get("id", ""), institution, group):
        await _send(chat_id, "Не удалось изменить профиль. Попробуйте снова.", profile_keyboard())
        return True
    await asyncio.to_thread(schedule_digest.update_target, platform, user_id, institution, group)
    await _show_profile(chat_id, user_id, institution, group)
    return True


def _teacher_prompt() -> dict[str, Any]:
    return _markup([_nav_row(back=False)], "ФИО преподавателя")


async def _ask_teacher(chat_id: int) -> None:
    await _send(chat_id, "👤 Введите ФИО преподавателя, например <code>Иванов Иван Иванович</code>.",
                _teacher_prompt())


async def _pick_teacher(chat_id: int, user_id: int, institution: str, text: str) -> bool:
    ask = _teacher_prompt()
    try:
        names = await teacher_names(institution)
    except Exception as error:
        log.info("keyboard: teachers unavailable (%s)", type(error).__name__)
        await _send(chat_id, "Список преподавателей сейчас не загружается. Попробуйте через пару минут.", ask)
        return True
    if not names and "teachers" not in _institution(institution).get("features", []):
        await asyncio.to_thread(_store, user_id, mode="main", target="", back="", day="")
        await _send(chat_id, "Для этого вуза расписание преподавателей пока не подключено.",
                    chat_keyboard(institution))
        return True
    # Кнопки с ФИО — буквами языка собеседника: нажатие присылает их же, сверяем с исходными.
    shown = {bot_i18n.person(name): name for name in names}
    found = [shown[text]] if text in shown else find_teachers(names, text)
    if not found and not re.search(r"[А-Яа-яЁё]", text):
        found = [shown[name] for name in find_teachers(list(shown), text)]      # «Ivanov» латиницей
    if not found:
        await _send(chat_id, "Не нашёл преподавателя. Проверьте ФИО и вуз в профиле.", ask)
    elif len(found) == 1:
        await asyncio.to_thread(_store, user_id, mode="teacher", target=found[0], back="", day="")
        await _show(chat_id, "teacher", found[0], institution, TODAY, target_keyboard())
    elif len(found) > MAX_TEACHER_BUTTONS:
        await _send(chat_id, f"Нашлось {len(found)} преподавателей — добавьте имя или инициалы.", ask)
    else:
        await _send(chat_id, "Выберите преподавателя:",
                    _markup([_nav_row(back=False), *_rows([_button(bot_i18n.person(name)) for name in found], 1)],
                            "ФИО преподавателя"))
    return True


async def _digest_card(chat_id: int, user_id: int, institution: str, group: str) -> None:
    import schedule_digest
    import telegram_link

    current = await asyncio.to_thread(schedule_digest.status, "telegram", user_id)
    hour = schedule_digest.SEND_HOUR
    if current.get("enabled"):
        where = current.get("group") or group
        text = (f"🔔 <b>Утренняя рассылка включена</b>\nКаждое утро в {hour}:00 по Новосибирску, когда есть пары, "
                f"пришлю расписание группы {html.escape(where)}.")
        button = {"text": "🔕 Выключить", "callback_data": "digest_off"}
    else:
        text = (f"🔕 <b>Утренняя рассылка выключена</b>\nВключите — и каждое утро в {hour}:00 по Новосибирску, когда есть пары, "
                "я пришлю время, предмет и аудиторию. В дни без пар сообщений не будет.")
        button = {"text": "🔔 Включить", "callback_data": "kb_digest_on"}
    await telegram_link.send_message(chat_id, text, keyboard=[[button]])


async def handle_callback(callback: dict[str, Any]) -> bool:
    data = callback.get("data") or ""
    if data not in ("kb_digest_on", "kb_chat_open"):
        return False
    import schedule_digest
    import telegram_link

    user_id = int((callback.get("from") or {}).get("id") or 0)
    chat = (callback.get("message") or {}).get("chat") or {}
    chat_id = chat.get("id")
    if not user_id or chat_id != user_id or chat.get("type") not in (None, "private"):
        return True
    if data == "kb_chat_open":
        await telegram_link.answer_callback(callback.get("id", ""), "")
        await _open_chat(chat_id, user_id)
        return True
    row = await asyncio.to_thread(_row, user_id)
    institution, group = await asyncio.to_thread(_mine, user_id, row.get("institution") or "")
    if not group:
        await telegram_link.answer_callback(callback.get("id", ""), "Сначала выберите группу в мини-аппе")
        return True
    await asyncio.to_thread(schedule_digest.save, "telegram", user_id, True, institution, group)
    await telegram_link.answer_callback(callback.get("id", ""), "Рассылка включена")
    await telegram_link.send_message(chat_id, f"✅ Готово: каждое утро в {schedule_digest.SEND_HOUR}:00 по Новосибирску, когда есть пары, "
                                              f"пришлю расписание группы {html.escape(group)}.")
    return True


# ── ВКонтакте и вход из обработчика сообщений ───────────────────────────────

# Подсказка «Включить снова: …» приходит на языке человека, поэтому команды понимаем на всех языках.
_NOTIFY_WORDS = {
    "уведомления включить": ("notifications on", "хабарландыру қосу", "апавяшчэнні ўключыць", "सूचनाएँ चालू", "通知 开"),
    "уведомления выключить": ("notifications off", "хабарландыру өшіру", "апавяшчэнні выключыць", "सूचनाएँ बंद", "通知 关"),
}


def _notify_command(lowered: str) -> str:
    for command, words in _NOTIFY_WORDS.items():
        if lowered in words:
            return command
    return lowered


async def expects_vk_chat_input(user_id: int) -> bool:
    token = _PLATFORM.set("vk")
    try:
        return await expects_chat_input(user_id)
    finally:
        _PLATFORM.reset(token)


async def handle_vk_message(peer_id: int, user_id: int, text: str) -> bool:
    """Личная переписка с ботом ВКонтакте: True — ответили кнопками расписания."""
    if peer_id >= 2_000_000_000:          # беседы: бот там не отвечает кнопками
        return False
    token = _PLATFORM.set("vk")
    try:
        text = " ".join((text or "").split())
        lowered = text.lower()
        lowered = _notify_command(lowered)
        if lowered in ("уведомления выключить", "уведомления выкл"):
            import schedule_changes

            await asyncio.to_thread(schedule_changes.set_enabled, "vk", user_id, False)
            await _send(peer_id, "Уведомления об изменениях расписания выключены. Включить снова: «уведомления включить».")
            return True
        if lowered in ("уведомления включить", "уведомления вкл"):
            import schedule_changes

            await asyncio.to_thread(schedule_changes.set_enabled, "vk", user_id, True)
            await _send(peer_id, "Уведомления об изменениях расписания включены.")
            return True
        if lowered in ("выключить кнопки", "кнопки выкл"):
            import vk_link

            await close_chat(user_id, "vk")
            await vk_link.send(peer_id, "Главное меню Timora.", vk_link._keyboard(cabinet=False))
            return True
        return await handle_message(peer_id, user_id, text)
    finally:
        _PLATFORM.reset(token)


async def refresh_open_menu(chat_id: int, user_id: int) -> None:
    """Обновляет язык уже открытой клавиатуры."""
    row = await asyncio.to_thread(_row, user_id)
    if not row.get("chat_open") or row.get("mode") != "main":
        return
    institution, _group = await asyncio.to_thread(_mine, user_id, "")
    await _send(chat_id, "<b>Timora в чате</b>\nВыберите день, неделю или откройте профиль.", chat_keyboard(institution))
