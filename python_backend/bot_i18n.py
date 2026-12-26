"""
Язык сообщений ботов Timora (07.10.2026): английский, казахский, белорусский, хинди, китайский.

Язык человека:
  1. выбран вручную в мини-аппе (Профиль → Язык; /api/mini/lang) — главнее всего;
  2. language_code из каждого сообщения Telegram;
  3. язык мини-аппа ВКонтакте (vk_language), который мини-апп присылает сам.
Неизвестный язык — русский. Хранится в таблице user_langs.

Перевод — в момент отправки (telegram_link._call_raw, vk_link.call): текст по строкам сверяется со словарём
i18n/bot/<язык>.tsv (ключ — русская строка, «{}» — вставка, «{1|p}» — ФИО буквами языка), подписи кнопок —
так же. Чего нет в словаре бота, ищется среди строк мини-аппа (i18n/mini). Расписание переводится, когда
собирается (bot_keyboard, schedule_digest): предметы — готовым переводом сервера (translate.py), ФИО — буквами
языка (translit.py), дни и месяцы — здесь. Групповые чаты остаются на русском: там люди с разными языками.
"""

from __future__ import annotations

import asyncio
import copy
import json
import logging
import re
import sqlite3
import time
from contextlib import contextmanager
from contextvars import ContextVar, Token
from datetime import date
from functools import lru_cache
from pathlib import Path
from typing import Any, Iterable, Optional

import sqlite_db
import translate
import translit

log = logging.getLogger("native-api.bot-i18n")

LANGS = ("ru", "en", "kk", "be", "hi", "zh")
CYR = re.compile(r"[А-Яа-яЁё]")
BASE = Path(__file__).resolve().parent / "i18n"

_STATE: dict[str, Any] = {"db_path": ""}
_CACHE: dict[tuple[str, int], tuple[str, bool]] = {}
# (платформа, id собеседника, язык) — тот, чьё сообщение сейчас обрабатывается или кому идёт рассылка.
_CTX: ContextVar[tuple[str, int, str]] = ContextVar("timora_bot_lang", default=("", 0, ""))


# ── Где хранится язык ───────────────────────────────────────────────────────

def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    _CACHE.clear()
    if not db_path:
        return
    connection = sqlite_db.connect(db_path, timeout=10)
    try:
        connection.execute(
            "CREATE TABLE IF NOT EXISTS user_langs(platform TEXT NOT NULL, user_id INTEGER NOT NULL, "
            "lang TEXT NOT NULL, manual INTEGER NOT NULL DEFAULT 0, updated_at REAL NOT NULL, "
            "PRIMARY KEY(platform, user_id))")
        connection.commit()
    finally:
        connection.close()


def normalize(code: Any) -> str:
    """«en-GB» → «en», «kz» → «kk»; неизвестный язык — русский."""
    value = re.split(r"[-_]", str(code or "").strip().lower())[0]
    value = "kk" if value == "kz" else value
    return value if value in LANGS else "ru"


def _row(platform: str, user_id: int) -> Optional[tuple[str, bool]]:
    key = (platform, int(user_id))
    if key in _CACHE:
        return _CACHE[key]
    path = _STATE.get("db_path")
    if not path:
        return None
    try:
        connection = sqlite_db.connect(path, timeout=10)
        try:
            row = connection.execute("SELECT lang, manual FROM user_langs WHERE platform = ? AND user_id = ?",
                                     key).fetchone()
        finally:
            connection.close()
    except sqlite3.Error:
        return None
    value = (row[0], bool(row[1])) if row else None
    if value:
        _CACHE[key] = value
    return value


def lang_of(platform: str, user_id: Any) -> str:
    try:
        row = _row(platform, int(user_id))
    except (TypeError, ValueError):
        return "ru"
    return row[0] if row else "ru"


def remember(platform: str, user_id: Any, code: Any, manual: Optional[bool] = None) -> str:
    """Запомнить язык. manual: True — выбран в мини-аппе, False — «как в аккаунте» (снимает ручной выбор),
    None — язык аккаунта из сообщения (ручной выбор не трогает)."""
    try:
        user_id = int(user_id)
    except (TypeError, ValueError):
        return "ru"
    if not code or user_id <= 0:
        return lang_of(platform, user_id)
    lang = normalize(code)
    current = _row(platform, user_id)
    if current and current[1] and manual is None:
        return current[0]
    flag = bool(manual)
    if current == (lang, flag):
        return lang
    _CACHE[(platform, user_id)] = (lang, flag)
    path = _STATE.get("db_path")
    if path:
        try:
            connection = sqlite_db.connect(path, timeout=10)
            try:
                connection.execute(
                    "INSERT INTO user_langs(platform, user_id, lang, manual, updated_at) VALUES (?, ?, ?, ?, ?) "
                    "ON CONFLICT(platform, user_id) DO UPDATE SET lang = excluded.lang, manual = excluded.manual, "
                    "updated_at = excluded.updated_at", (platform, user_id, lang, int(flag), time.time()))
                connection.commit()
            finally:
                connection.close()
        except sqlite3.Error as error:
            log.warning("user_langs: не сохранить (%s)", type(error).__name__)
    return lang


def forget(platform: str, user_id: Any) -> None:
    """Удаление аккаунта: язык тоже."""
    try:
        key = (platform, int(user_id))
    except (TypeError, ValueError):
        return
    _CACHE.pop(key, None)
    path = _STATE.get("db_path")
    if not path:
        return
    connection = sqlite_db.connect(path, timeout=10)
    try:
        connection.execute("DELETE FROM user_langs WHERE platform = ? AND user_id = ?", key)
        connection.commit()
    finally:
        connection.close()


# ── С кем сейчас говорим ────────────────────────────────────────────────────

def enter(platform: str, user_id: Any, code: Any = None) -> Token:
    try:
        uid = int(user_id)
    except (TypeError, ValueError):
        uid = 0
    lang = remember(platform, uid, code) if code else lang_of(platform, uid)
    return _CTX.set((platform, uid, lang))


def leave(token: Token) -> None:
    _CTX.reset(token)


@contextmanager
def speaking(platform: str, user_id: Any):
    """Рассылка: тексты для этого человека — на его языке."""
    token = enter(platform, user_id)
    try:
        yield current()
    finally:
        leave(token)


def current() -> str:
    return _CTX.get()[2] or "ru"


def for_chat(platform: str, chat_id: Any) -> str:
    try:
        chat = int(chat_id)
    except (TypeError, ValueError):
        return "ru"
    ctx = _CTX.get()
    if ctx[0] == platform and ctx[1] == chat and ctx[2]:
        return ctx[2]
    return lang_of(platform, chat) if chat > 0 else "ru"     # групповые чаты (id < 0) — по-русски


# ── Словари ─────────────────────────────────────────────────────────────────

def _compile(key: str) -> re.Pattern:
    return re.compile("^" + "(.+?)".join(re.escape(part) for part in key.split("{}")) + "$")


@lru_cache(maxsize=16)
def _dictionary(kind: str, lang: str) -> tuple[dict[str, str], tuple[tuple[re.Pattern, str], ...]]:
    exact: dict[str, str] = {}
    patterns: list[tuple[int, re.Pattern, str]] = []
    try:
        keys = json.loads((BASE / kind / "keys.json").read_text(encoding="utf-8"))
        lines = (BASE / kind / f"{lang}.tsv").read_text(encoding="utf-8").splitlines()
    except (OSError, ValueError):
        return exact, ()
    for line in lines:
        if not line.strip() or line.startswith("#") or "\t" not in line:
            continue
        head, text = line.split("\t", 1)
        text = text.replace("\\n", "\n").strip()
        if head.startswith("re:"):
            patterns.append((10 ** 6, re.compile(head[3:]), text))
            continue
        if head.startswith("+"):
            key = head[1:]
        else:
            try:
                key = keys[int(head)]
            except (ValueError, IndexError):
                continue
        # ВКонтакте получает те же тексты без <b> — подходит и строка без тегов.
        variants = [(key, text)]
        if "<b>" in key:
            variants.append((key.replace("<b>", "").replace("</b>", ""), text.replace("<b>", "").replace("</b>", "")))
        for source, target in variants:
            if "{}" in source:
                if kind == "bot":                 # общие шаблоны мини-аппа («{} · {}») здесь слишком широкие
                    patterns.append((len(source.replace("{}", "")), _compile(source), target))
            else:
                exact.setdefault(source, target)
    # Самый конкретный шаблон первым: общий «{} — {}» не должен перехватывать «Заказать «{}» — {} шт.?».
    patterns.sort(key=lambda item: -item[0])
    return exact, tuple((regex, target) for _, regex, target in patterns)


def _exact(lang: str, text: str) -> Optional[str]:
    hit = _dictionary("bot", lang)[0].get(text)
    return hit if hit is not None else _dictionary("mini", lang)[0].get(text)


def _fill(lang: str, target: str, match: re.Match) -> str:
    def value(found: re.Match) -> str:
        raw = match.group(int(found.group(1))) if int(found.group(1)) <= (match.re.groups or 0) else ""
        inner = _exact(lang, raw.strip())
        if inner is None and raw.strip() and raw.strip() != match.group(0):      # вставка — тоже шаблон («2 ч 20 мин»)
            inner = _line(lang, raw.strip())
        if found.group(2) == "p" and inner is None:
            return translit.person(raw, lang)
        if found.group(2) == "r" and inner is None:
            return translit.code(raw, lang)
        return raw.replace(raw.strip(), inner) if inner is not None else raw
    return re.sub(r"\{(\d)(?:\|([pr]))?\}", value, target)


def _line(lang: str, core: str) -> Optional[str]:
    hit = _exact(lang, core)
    if hit is not None:
        return hit
    for regex, target in _dictionary("bot", lang)[1]:
        match = regex.match(core)
        if match:
            return _fill(lang, target, match)
    return None


def t(text: Any, lang: Optional[str] = None) -> Any:
    """Строка или многострочное сообщение на языке lang (по умолчанию — собеседника)."""
    lang = lang or current()
    if lang == "ru" or not isinstance(text, str) or not CYR.search(text):
        return text
    core = text.strip()
    whole = _line(lang, core)
    if whole is not None:
        return text.replace(core, whole)
    out = []
    for line in text.split("\n"):
        part = line.strip()
        hit = _line(lang, part) if part and CYR.search(part) else None
        out.append(line.replace(part, hit) if hit is not None else line)
    return "\n".join(out)


def incoming(text: str, candidates: Iterable[str]) -> str:
    """Подпись кнопки на языке собеседника → русская (обработчики сравнивают русские подписи).
    Сначала язык человека, потом остальные: после смены языка в Telegram остаётся клавиатура на прежнем языке."""
    if not text:
        return text
    wanted = text.strip().casefold()
    current_lang = current()
    for lang in (current_lang, *[code for code in LANGS if code not in ("ru", current_lang)]):
        if lang == "ru":
            continue
        exact = _dictionary("bot", lang)[0]
        for key in candidates:
            if exact.get(key, "").casefold() == wanted:
                return key
    return text


def _buttons(markup: dict[str, Any], lang: str) -> dict[str, Any]:
    result = copy.deepcopy(markup)
    for name in ("inline_keyboard", "keyboard", "buttons"):
        for row in result.get(name) or []:
            for button in row if isinstance(row, list) else []:
                if not isinstance(button, dict):
                    continue
                if isinstance(button.get("text"), str):
                    button["text"] = t(button["text"], lang)
                action = button.get("action")
                if isinstance(action, dict) and isinstance(action.get("label"), str):
                    action["label"] = t(action["label"], lang)[:40]          # ВКонтакте: подпись до 40 символов
    if isinstance(result.get("input_field_placeholder"), str):
        result["input_field_placeholder"] = t(result["input_field_placeholder"], lang)[:64]
    return result


def markup(value: Any, lang: Optional[str] = None) -> Any:
    lang = lang or current()
    if lang == "ru" or not value:
        return value
    if isinstance(value, str):
        try:
            data = json.loads(value)
        except ValueError:
            return value
        return json.dumps(_buttons(data, lang), ensure_ascii=False) if isinstance(data, dict) else value
    return _buttons(value, lang) if isinstance(value, dict) else value


_TG_TEXT = {"sendMessage": "text", "editMessageText": "text", "answerCallbackQuery": "text",
            "sendPhoto": "caption", "sendDocument": "caption", "editMessageCaption": "caption"}


def telegram_params(method: str, params: Optional[dict[str, Any]]) -> Optional[dict[str, Any]]:
    """Параметры запроса к Telegram с текстом и кнопками на языке получателя."""
    field = _TG_TEXT.get(method)
    if not field or not params:
        return params
    chat = params.get("chat_id")
    lang = current() if chat is None else for_chat("telegram", chat)
    if lang == "ru":
        return params
    result = dict(params)
    if isinstance(result.get(field), str):
        result[field] = t(result[field], lang)
    if result.get("reply_markup"):
        result["reply_markup"] = markup(result["reply_markup"], lang)
    return result


def vk_params(method: str, params: dict[str, Any]) -> dict[str, Any]:
    if method != "messages.send" or not params.get("peer_id"):
        return params
    lang = for_chat("vk", params.get("peer_id"))
    if lang == "ru":
        return params
    result = dict(params)
    if isinstance(result.get("message"), str):
        result["message"] = t(result["message"], lang)
    if result.get("keyboard"):
        result["keyboard"] = markup(result["keyboard"], lang)
    return result


# ── Данные расписания ───────────────────────────────────────────────────────

def subject(name: str, lang: Optional[str] = None) -> str:
    """Название предмета, типа занятия или корпуса: словарь → готовый перевод сервера → как есть."""
    lang = lang or current()
    if lang == "ru" or not name or not CYR.search(name):
        return name
    hit = _exact(lang, name.strip())
    if hit is not None:
        return hit
    return translate.cached(lang, name) or name


async def prepare(names: Iterable[str], lang: Optional[str] = None, actor: str = "bot") -> None:
    """Перевести названия заранее (до 12 с), чтобы сообщение ушло уже с ними. Не успели — уйдёт по-русски,
    а перевод достанется следующему сообщению."""
    lang = lang or current()
    if lang == "ru":
        return
    wanted = []
    for name in dict.fromkeys(names):
        if name and CYR.search(name) and _exact(lang, name.strip()) is None and not translate.cached(lang, name):
            wanted.append(name)
    for start in range(0, len(wanted), translate.MAX_BATCH):
        try:
            await asyncio.wait_for(translate.translate(lang, wanted[start:start + translate.MAX_BATCH], actor), 12)
        except (asyncio.TimeoutError, Exception) as error:     # перевод — не повод не прислать расписание
            log.info("bot-i18n: перевод не успел (%s)", type(error).__name__)
            return


def person(name: str, lang: Optional[str] = None) -> str:
    return translit.person(name, lang or current()) if name else name


def room(value: str, lang: Optional[str] = None) -> str:
    return translit.code(value, lang or current()) if value else value


_WEEKDAYS = {
    "ru": "понедельник вторник среда четверг пятница суббота воскресенье",
    "en": "Monday Tuesday Wednesday Thursday Friday Saturday Sunday",
    "kk": "дүйсенбі сейсенбі сәрсенбі бейсенбі жұма сенбі жексенбі",
    "be": "панядзелак аўторак серада чацвер пятніца субота нядзеля",
    "hi": "सोमवार मंगलवार बुधवार गुरुवार शुक्रवार शनिवार रविवार",
    "zh": "星期一 星期二 星期三 星期四 星期五 星期六 星期日",
}
_SHORT = {
    "ru": "Пн Вт Ср Чт Пт Сб Вс", "en": "Mon Tue Wed Thu Fri Sat Sun", "kk": "Дс Сс Ср Бс Жм Сб Жс",
    "be": "Пн Аў Ср Чц Пт Сб Нд", "hi": "सोम मंगल बुध गुरु शुक्र शनि रवि", "zh": "周一 周二 周三 周四 周五 周六 周日",
}
_MONTHS = {
    "ru": "января февраля марта апреля мая июня июля августа сентября октября ноября декабря",
    "en": "January February March April May June July August September October November December",
    "kk": "қаңтар ақпан наурыз сәуір мамыр маусым шілде тамыз қыркүйек қазан қараша желтоқсан",
    "be": "студзеня лютага сакавіка красавіка мая чэрвеня ліпеня жніўня верасня кастрычніка лістапада снежня",
    "hi": "जनवरी फ़रवरी मार्च अप्रैल मई जून जुलाई अगस्त सितंबर अक्टूबर नवंबर दिसंबर",
}


def day_month(day: date, lang: Optional[str] = None) -> str:
    lang = lang or current()
    if lang == "zh":
        return f"{day.month}月{day.day}日"
    return f"{day.day} {_MONTHS.get(lang, _MONTHS['ru']).split()[day.month - 1]}"


def day_title(day: date, lang: Optional[str] = None, short: bool = False) -> str:
    """«Понедельник, 5 октября» / «Monday, 5 October» / «10月5日 星期一»; short — «Пн, 5 октября»."""
    lang = lang or current()
    names = (_SHORT if short else _WEEKDAYS).get(lang, _WEEKDAYS["ru"]).split()
    weekday = names[day.weekday()]
    weekday = weekday[:1].upper() + weekday[1:]
    if lang == "zh":
        return f"{day_month(day, lang)} {weekday}"
    return f"{weekday}, {day_month(day, lang)}"


def pairs_line(count: int, first: str, lang: Optional[str] = None) -> str:
    """«3 пары, первая в 08:30» на языке собеседника."""
    lang = lang or current()
    if lang == "en":
        return f"{count} {'class' if count == 1 else 'classes'}, the first at {first}"
    if lang == "kk":
        return f"{count} сабақ, біріншісі сағат {first}"
    if lang == "be":
        form = "пар" if count % 100 in range(11, 15) else {1: "пара", 2: "пары", 3: "пары", 4: "пары"}.get(count % 10, "пар")
        return f"{count} {form}, першая ў {first}"
    if lang == "hi":
        return f"{count} {'कक्षा' if count == 1 else 'कक्षाएँ'}, पहली {first} बजे"
    if lang == "zh":
        return f"{count} 节课，第一节 {first}"
    form = "пар" if count % 100 in range(11, 15) else {1: "пара", 2: "пары", 3: "пары", 4: "пары"}.get(count % 10, "пар")
    return f"{count} {form}, первая в {first}"


def lesson_title(name: str, kind: str, lang: Optional[str] = None) -> str:
    """«Математика (лекция)»: предмет и тип занятия на языке собеседника."""
    lang = lang or current()
    title = subject(name, lang)
    if kind:
        title += f" ({subject(kind, lang).lower()})"
    return title

