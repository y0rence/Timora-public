"""
Команды администратора в Telegram-боте Timora.

/static    — статистика прямо сейчас (сегодня к текущему часу, кнопка «За вчера»);
/high      — верхний баннер (тонкая полоска вверху главной, 1200×200, статичный);
/newslot   — новый слот центрального баннера (карточка посреди главной, 1200×600).
             Шаги любого баннера: картинка для светлой темы, для тёмной темы (телефон), те же две под iPad
             (центральный 2400×800, верхний 2400×240), ссылка, вузы и площадки показа. Приложение и мини-аппы показывают картинку
             под тему, iPad — свою версию. Слоты сменяют друг друга по кругу;
/allslot   — все слоты центрального баннера с номерами, показами и переходами;
/deleteslot N — удалить слот №N;
/time N (/timerslot N) — менять слоты каждые N секунд (по умолчанию 10);
/reklama   — что показывается сейчас, с кнопками «Убрать».
/uved ТЕКСТ — push-уведомление во все iOS-приложения (сначала предпросмотр и кнопка
             «Отправить»). Если строк несколько, первая — заголовок.
./rasilka ID|all — рассылка сообщения (broadcast.py): кому (номер из профиля, @username, id; через пробел —
             несколько; all — всем), потом текст и, если нужна, картинка (фото с подписью), предпросмотр и «Отправить».
./allstatick [дней] — какие экраны открывают чаще и реже: мини-апп, Android, iOS (usage_stats.screens), по умолчанию 7 дней.
./minversion [ios|android N] — минимальные сборки приложений (client_versions.py): старше — «Обновите Timora»; 0 — снять.
./audit [N] — журнал аудита (audit_chain.py): проверка цепочки отпечатков и последние N действий (по умолчанию 15).
Баннеры независимы: может быть только верхний, только центральный или оба.
/cancel    — прервать добавление баннера. /down — прежнее имя /newslot.

Посещаемость (roles.py). ID — номер из профиля (1042), @username, id в Telegram или «vk…»:
/starosta ID [заменить] — назначить старостой (жёлтая галочка);  /nestarosta ID — снять;
/verify ID — подтвердить студента;  /unverify ID причина — отозвать подтверждение;
/user ID — карточка;  /users [группа|старосты|заявки|ФИО] — списки;  /requests — заявки;
/block ID, /unblock ID — запретить или вернуть отметки.

Команды работают только для id из ADMIN_TELEGRAM_IDS (по умолчанию — те же, кому
приходит утренний отчёт, STATS_TELEGRAM_CHAT_IDS). Для остальных бот ведёт себя как раньше.
"""

from __future__ import annotations

import asyncio
import html
import json
import logging
import os
import secrets
import time
from datetime import datetime, timedelta
from typing import Any, Optional

import developer_api
import institutions
import promo_banners
import push
import telegram_link
import usage_stats

log = logging.getLogger("native-api.admin")

FLOW_TTL = 15 * 60

# user_id -> {"place": "top"|"main", "step": "photo"|"dark"|"ipad"|"ipad_dark"|"link"|"institutions",
#             "photo"/"dark": (bytes, file_id) светлая и тёмная для телефона, "ipad"/"ipad_dark": то же для iPad,
#             "link": ссылка (можно подписью к картинке), "expires": float}
_FLOWS: dict[int, dict[str, Any]] = {}

STATS_COMMANDS = {"static", "stat", "stats", "статистика"}
SCREEN_STATS_COMMANDS = {"allstatick", "allstatic", "allstats", "screens", "экраны"}
PROMO_COMMANDS = {"reklama", "реклама", "ads", "banner"}
CANCEL_COMMANDS = {"cancel", "отмена"}
# Отдельная команда на каждое место баннера: верх и центр живут независимо.
PLACE_COMMANDS = {"high": "top", "верх": "top", "top": "top",
                  "newslot": "main", "down": "main", "низ": "main", "main": "main"}
ALL_SLOTS_COMMANDS = {"allslot", "allslots", "slots"}
DELETE_SLOT_COMMANDS = {"deleteslot", "delslot"}
TIMER_COMMANDS = {"time", "timerslot", "timer", "время"}
PUSH_COMMANDS = {"uved", "увед", "push"}
MAIL_COMMANDS = {"rasilka", "rassylka", "рассылка", "расылка", "mail", "broadcast"}
MAIL_TTL = 15 * 60
# user_id -> {"step": "target"|"content"|"confirm", "target": str, "recipients": broadcast.Recipients,
#             "text": str, "photo": file_id, "expires": float}
_MAIL: dict[int, dict[str, Any]] = {}
PUSH_TTL = 15 * 60
# user_id -> {"title", "body", "expires"}: уведомление ждёт кнопки «Отправить».
_PUSH_DRAFTS: dict[int, dict[str, Any]] = {}
NEWTOKEN_COMMANDS = {"newtoken", "token", "новыйтокен"}
STOPTOKEN_COMMANDS = {"stoptoken", "revoketoken", "stop", "отозватьтокен"}
TOKENS_COMMANDS = {"tokens", "токены"}
AUDIT_COMMANDS = {"audit", "аудит", "journal"}
MINVERSION_COMMANDS = {"minversion", "minver", "версия"}
TIMORA_AI_COMMANDS = {"timoraai"}
DEVELOPER_DOCS_URL = os.environ.get("DEVELOPER_DOCS_URL", "https://mytimora.ru/developers")
ROLE_COMMANDS = {"starosta", "nestarosta", "verify", "unverify", "user", "users", "requests", "block", "unblock"}


def admin_ids() -> set[int]:
    raw = os.environ.get("ADMIN_TELEGRAM_IDS") or os.environ.get("STATS_TELEGRAM_CHAT_IDS", "")
    return {int(part) for part in raw.replace(";", ",").split(",") if part.strip().lstrip("-").isdigit()}


def is_admin(user_id: Any) -> bool:
    try:
        return int(user_id) in admin_ids()
    except (TypeError, ValueError):
        return False


def command_args(text: str) -> str:
    """Всё после команды: «/deleteslot 3» → «3»."""
    parts = (text or "").strip().split(maxsplit=1)
    return parts[1].strip() if len(parts) > 1 else ""


def command_of(text: str) -> str:
    """«/static», «./static», «/static@TimoraTable_bot» → «static»."""
    first = (text or "").strip().split(maxsplit=1)[0] if (text or "").strip() else ""
    if first.startswith("./"):
        first = first[1:]
    if not first.startswith("/"):
        return ""
    return first[1:].split("@", 1)[0].lower()


async def _send(chat_id: int, text: str, keyboard: Optional[list] = None) -> None:
    await telegram_link.send_message(chat_id, text, keyboard=keyboard)


# ── Статистика ──────────────────────────────────────────────────────────────

async def send_stats(chat_id: int, yesterday: bool = False) -> None:
    now = datetime.now(usage_stats.NSK)
    day = now.date() - timedelta(days=1) if yesterday else now.date()
    stats = await asyncio.to_thread(usage_stats.collect, day)
    heading = "" if yesterday else f"Timora сегодня, на {now:%H:%M}"
    text = usage_stats.format_report(stats, heading=heading)
    keyboard = None if yesterday else [[{"text": "📅 За вчера", "callback_data": "admin_stats_yesterday"}]]
    await _send(chat_id, text, keyboard)


async def send_screen_stats(chat_id: int, args: str = "") -> None:
    """./allstatick [дней] — какие экраны открывают чаще всего и реже всего: мини-апп, Android, iOS."""
    digits = "".join(ch for ch in (args or "") if ch.isdigit())
    days = max(1, min(int(digits), 90)) if digits else 7
    data = await asyncio.to_thread(usage_stats.collect_screens, days)
    await _send(chat_id, usage_stats.format_screens(data))


# ── Баннеры ─────────────────────────────────────────────────────────────────

def _flow(user_id: int) -> Optional[dict[str, Any]]:
    flow = _FLOWS.get(user_id)
    if flow and flow["expires"] < time.time():
        _FLOWS.pop(user_id, None)
        return None
    return flow


async def _download_photo(file_id: str) -> bytes:
    info, error = await telegram_link._call_raw("getFile", {"file_id": file_id})
    path = (info or {}).get("file_path")
    if not path:
        raise promo_banners.BannerError(f"Telegram не отдал файл: {error or 'нет пути'}")
    if (info or {}).get("file_size", 0) > promo_banners.MAX_SOURCE_BYTES:
        raise promo_banners.BannerError("Картинка слишком большая — до 12 МБ.")
    url = f"{telegram_link.TELEGRAM_API}/file/bot{telegram_link.token()}/{path}"
    response = await telegram_link.http_client().get(url, timeout=30)
    if response.status_code != 200:
        raise promo_banners.BannerError("Не удалось скачать картинку из Telegram, пришлите ещё раз.")
    return response.content


PLACE_TITLE = {"top": "верхний баннер", "main": "слот центрального баннера"}
PLACE_WHERE = {"top": "тонкая полоска в самом верху главной", "main": "большая карточка посреди главной"}


def _banner_keyboard(banner_id: str) -> list:
    return [[{"text": "Площадки показа", "callback_data": f"admin_promo_platforms:{banner_id}"}],
            [{"text": "🗑 Убрать этот баннер", "callback_data": f"admin_promo_del:{banner_id}"}]]


def _platforms_caption(chosen: list[str]) -> str:
    return ", ".join(promo_banners.PLATFORM_LABELS[item] for item in chosen) if chosen else "Все платформы"


def _banner_title(banner: dict[str, Any]) -> str:
    if banner["place"] == "main":
        return f"Слот #{banner['slot']} · центральный баннер"
    return "Верхний баннер"


def _institution_names() -> dict[str, str]:
    """id → короткое название вузов, которые есть в приложениях (как в списке выбора вуза)."""
    return {item["id"]: item["short"] for item in institutions.public_list()}


def _audience(chosen: list[str]) -> str:
    """«для всех вузов» или «для СибГУТИ, НГТУ»."""
    if not chosen:
        return "для всех вузов"
    names = _institution_names()
    return "для " + ", ".join(names.get(item, item) for item in chosen)


async def _list_banners(chat_id: int, place: str = "") -> None:
    for banner in await asyncio.to_thread(promo_banners.active, place):
        themes = ("🌗 Есть светлая и тёмная версии" if banner.get("dark_file")
                  else "☀️ Только светлая версия — в тёмной теме покажется она же")
        themes += ("\n📱 Есть версия для iPad" if banner.get("ipad_file")
                   else "\n📱 Версии для iPad нет — на iPad покажется телефонная")
        caption = (f"<b>{_banner_title(banner)}</b> · показывается {_audience(promo_banners.targets(banner))}\n"
                   f"Площадки: {_platforms_caption(promo_banners.platform_targets(banner))}\n"
                   f"🔗 {html.escape(banner['link'])}\n{themes}\n"
                   f"👁 Показов: {banner['views']} · 👆 Переходов: {banner['clicks']}")
        keyboard = json.dumps({"inline_keyboard": _banner_keyboard(banner["id"])})
        result = None
        if banner["tg_file_id"]:
            result, _ = await telegram_link._call_raw("sendPhoto", {
                "chat_id": chat_id, "photo": banner["tg_file_id"], "caption": caption,
                "parse_mode": "HTML", "reply_markup": keyboard})
        if result is None:
            await _send(chat_id, caption, _banner_keyboard(banner["id"]))


STEPS = 7
# Порядок картинок: телефон (светлая, тёмная), потом iPad (светлая, тёмная). После них — ссылка и вузы.
IMAGE_STEPS = ("photo", "dark", "ipad", "ipad_dark")


def _photo_step_text(place: str) -> str:
    return (f"<b>Шаг 1 из {STEPS}.</b> Пришлите картинку для <b>светлой темы</b> — место «{PLACE_TITLE[place]}», "
            f"{promo_banners.size_hint(place)}. Это {PLACE_WHERE[place]} на телефоне и в мини-аппах.")


def _dark_step_text(place: str) -> str:
    return (f"<b>Шаг 2 из {STEPS}.</b> Теперь та же реклама для <b>тёмной темы</b> — того же размера "
            f"({promo_banners.size_hint(place)}). Её увидят те, у кого в Telegram, ВКонтакте или телефоне "
            "включена тёмная тема: обычно это тёмный фон и светлый текст.")


def _ipad_step_text(place: str) -> str:
    kind = promo_banners.ipad_kind(place)
    return (f"<b>Шаг 3 из {STEPS}.</b> Версия для <b>iPad</b>, светлая тема — {promo_banners.size_hint(kind)}. "
            "Экран iPad шире, поэтому баннер ниже и длиннее: разместите текст и кнопку по центру или слева, "
            "чтобы они не обрезались.")


def _ipad_dark_step_text(place: str) -> str:
    kind = promo_banners.ipad_kind(place)
    return (f"<b>Шаг 4 из {STEPS}.</b> Версия для <b>iPad</b>, тёмная тема — того же размера "
            f"({promo_banners.size_hint(kind)}).")


def _image_step_text(step: str, place: str) -> str:
    return {"photo": _photo_step_text, "dark": _dark_step_text, "ipad": _ipad_step_text,
            "ipad_dark": _ipad_dark_step_text}[step](place)


LINK_STEP_TEXT = (f"<b>Шаг 5 из {STEPS}.</b> Пришлите ссылку на источник — куда вести по нажатию на этот баннер "
                  "(https://…, t.me/канал или www.сайт.ru).")


SLOT_HELP = ("• /newslot — новый слот центрального баннера\n"
             "• /allslot — все слоты с номерами\n"
             "• /deleteslot N — удалить слот №N\n"
             "• /time N — менять слоты каждые N секунд")


async def start_promo(chat_id: int, user_id: int) -> None:
    """/reklama — что показывается сейчас и чем добавлять."""
    _FLOWS.pop(user_id, None)
    banners = await asyncio.to_thread(promo_banners.active)
    if banners:
        await _send(chat_id, f"Сейчас показывается баннеров: <b>{len(banners)}</b>. Любой можно убрать кнопкой под ним.")
        await _list_banners(chat_id)
    else:
        await _send(chat_id, "Сейчас баннеров нет.")
    await _send(chat_id,
        "Баннеры независимы — может быть только верхний, только центральный или оба.\n"
        "У каждого баннера четыре картинки — светлая и тёмная для телефона и такие же для iPad: бот попросит все.\n"
        "В конце бот спросит, для каких вузов показывать рекламу — можно выбрать несколько или всех.\n"
        f"• /high — верхний баннер ({promo_banners.size_hint('top')}), статичный\n"
        f"Центральный баннер ({promo_banners.size_hint('main')}) состоит из слотов, они сменяются "
        f"каждые {promo_banners.rotate_seconds()} с:\n" + SLOT_HELP)


# ── Слоты центрального баннера ──────────────────────────────────────────────

async def list_slots(chat_id: int, user_id: int) -> None:
    """/allslot — все слоты по номерам, с картинкой, ссылкой и счётчиками."""
    _FLOWS.pop(user_id, None)
    slots = await asyncio.to_thread(promo_banners.slots)
    seconds = await asyncio.to_thread(promo_banners.rotate_seconds)
    if not slots:
        await _send(chat_id, "Слотов центрального баннера нет.\nДобавить — /newslot")
        return
    numbers = ", ".join(f"#{slot['slot']}" for slot in slots)
    await _send(chat_id,
        f"Слотов центрального баннера: <b>{len(slots)}</b> ({numbers}).\n"
        f"Меняются каждые <b>{seconds} с</b> по кругу, в порядке номеров.\n\n" + SLOT_HELP)
    await _list_banners(chat_id, "main")


async def delete_slot(chat_id: int, user_id: int, args: str) -> None:
    """/deleteslot N — удаляет слот по номеру (можно несколько: /deleteslot 2 5)."""
    _FLOWS.pop(user_id, None)
    refs = [ref for ref in args.replace(",", " ").split() if ref.strip("#№")]
    if not refs:
        slots = await asyncio.to_thread(promo_banners.slots)
        listing = "\n".join(f"#{slot['slot']} — {html.escape(slot['link'])}" for slot in slots) or "Слотов нет."
        await _send(chat_id, f"Какой слот удалить? Напишите номер, например <code>/deleteslot 3</code>.\n\n{listing}")
        return
    lines = []
    for ref in refs:
        slot = await asyncio.to_thread(promo_banners.find_slot, ref)
        if not slot:
            lines.append(f"⚠️ Слота {html.escape(ref)} нет — номера есть в /allslot")
            continue
        removed = await asyncio.to_thread(promo_banners.remove, slot["id"])
        lines.append(f"🗑 Слот #{slot['slot']} удалён" if removed else f"Слот #{slot['slot']} уже удалён")
    left = len(await asyncio.to_thread(promo_banners.slots))
    await _send(chat_id, "\n".join(lines) + f"\n\nОсталось слотов: {left}.")


async def timora_ai_command(chat_id: int, args: str) -> None:
    """/timoraai off — убрать у всех кнопку «Открыть Timora AI» под /start; /timoraai on — вернуть; без аргумента — статус."""
    import runtime_config
    import telegram_link

    value = (args or "").strip().lower()
    if value in ("off", "выкл", "0"):
        ok = await asyncio.to_thread(runtime_config.set, "TIMORA_AI_BUTTON", "off")
        await _send(chat_id, "✅ Кнопка «Открыть Timora AI» убрана у всех из /start. Вернуть: <code>/timoraai on</code>"
                    if ok else "⚠️ Не удалось сохранить настройку — попробуйте ещё раз.")
    elif value in ("on", "вкл", "1"):
        ok = await asyncio.to_thread(runtime_config.set, "TIMORA_AI_BUTTON", "on")
        await _send(chat_id, "✅ Кнопка «Открыть Timora AI» снова показывается в /start."
                    if ok else "⚠️ Не удалось сохранить настройку — попробуйте ещё раз.")
    else:
        state = "показывается" if await asyncio.to_thread(telegram_link.ai_button_enabled) else "скрыта"
        await _send(chat_id, f"Кнопка «Открыть Timora AI» в /start сейчас <b>{state}</b>.\n"
                             "Убрать у всех: <code>/timoraai off</code>, вернуть: <code>/timoraai on</code>.")


async def set_timer(chat_id: int, user_id: int, args: str) -> None:
    """/time N (или /timerslot N) — как часто центральный баннер переключается на следующий слот."""
    _FLOWS.pop(user_id, None)
    if not args:
        seconds = await asyncio.to_thread(promo_banners.rotate_seconds)
        await _send(chat_id, f"Сейчас слоты меняются каждые <b>{seconds} с</b>.\n"
                             f"Изменить: <code>/time 7</code> — от {promo_banners.ROTATE_MIN} "
                             f"до {promo_banners.ROTATE_MAX} секунд.")
        return
    try:
        seconds = await asyncio.to_thread(promo_banners.set_rotate_seconds, args)
    except promo_banners.BannerError as error:
        await _send(chat_id, f"⚠️ {html.escape(str(error))}")
        return
    await _send(chat_id, f"✅ Теперь слоты меняются каждые <b>{seconds} с</b>. "
                         "Мини-аппы и приложение подхватят это при следующем открытии.")


async def begin_place(chat_id: int, user_id: int, place: str) -> None:
    """/high и /newslot: просим картинку для нового баннера (верхнего или слота)."""
    if place not in promo_banners.PLACES:
        return
    _FLOWS.pop(user_id, None)
    existing = await asyncio.to_thread(promo_banners.active, place)
    if place == "top" and existing:
        await _send(chat_id, f"Сейчас верхний баннер показывается ({len(existing)} шт.). Убрать — кнопкой под ним.")
        await _list_banners(chat_id, place)
    elif existing:
        # Слотов может быть много — список отдельной командой, здесь только номера.
        numbers = ", ".join(f"#{banner['slot']}" for banner in existing)
        await _send(chat_id, f"Сейчас слотов: {len(existing)} ({numbers}). Посмотреть — /allslot.")
    limit = promo_banners.MAX_SLOTS if place == "main" else promo_banners.MAX_BANNERS
    if len(existing) >= limit:
        await _send(chat_id, f"Уже есть {limit} слотов — удалите один (/deleteslot N), чтобы добавить новый."
                    if place == "main" else
                    f"На это место уже добавлено {limit} баннеров — уберите один, чтобы добавить новый.")
        return
    _FLOWS[user_id] = {"place": place, "step": "photo", "photo": None, "dark": None, "ipad": None,
                       "ipad_dark": None, "link": "", "expires": time.time() + FLOW_TTL}
    lead = "Создаём новый слот. " if place == "main" else ("Добавляем новый. " if existing else "")
    await _send(chat_id, lead + _photo_step_text(place) + "\n\nОтменить — /cancel")


async def _accept_photo(chat_id: int, message: dict[str, Any], flow: dict[str, Any]) -> None:
    if flow["step"] in ("platforms", "saving_platforms"):
        await _send(chat_id, "Картинки уже готовы. Выберите площадки кнопками выше.")
        return
    place = flow["place"]
    photos = message.get("photo") or []
    document = message.get("document") or {}
    if photos:
        file_id = max(photos, key=lambda p: p.get("width", 0) * p.get("height", 0)).get("file_id", "")
    elif str(document.get("mime_type", "")).startswith("image/"):
        file_id = document.get("file_id", "")
    else:
        await _send(chat_id, "Это не картинка. Пришлите JPG или PNG.")
        return
    if flow["step"] == "link":
        await _send(chat_id, "Все четыре картинки уже есть — теперь пришлите ссылку. Начать заново: /cancel.")
        return
    if flow["step"] == "institutions":
        await _send(chat_id, "Картинки и ссылка уже есть — осталось выбрать вузы кнопками выше. Начать заново: /cancel.")
        return
    step = flow["step"]
    kind = place if step in ("photo", "dark") else promo_banners.ipad_kind(place)
    try:
        data = await _download_photo(file_id)
        await asyncio.to_thread(promo_banners.process_image, data, kind)   # размер проверяем сразу
    except promo_banners.BannerError as error:
        await _send(chat_id, f"⚠️ {html.escape(str(error))}")
        return
    flow["expires"] = time.time() + FLOW_TTL
    flow[step] = (data, file_id)
    received = {"photo": "Светлая версия для телефона", "dark": "Тёмная версия для телефона",
                "ipad": "Светлая версия для iPad", "ipad_dark": "Тёмная версия для iPad"}[step]
    following = IMAGE_STEPS[IMAGE_STEPS.index(step) + 1] if step != IMAGE_STEPS[-1] else "link"
    flow["step"] = following
    if following != "link":
        await _send(chat_id, f"✅ {received} получена.\n\n" + _image_step_text(following, place))
    elif not flow.get("link"):
        await _send(chat_id, f"✅ {received} получена.\n\n" + LINK_STEP_TEXT)


async def _accept_link(chat_id: int, user_id: int, text: str, flow: dict[str, Any]) -> None:
    if flow["step"] == "photo":
        await _send(chat_id, "Сначала картинка.\n\n" + _photo_step_text(flow["place"]))
        return
    try:
        link = promo_banners.normalize_link(text)
    except promo_banners.BannerError as error:
        await _send(chat_id, f"⚠️ {html.escape(str(error))}")
        return
    if flow["step"] in IMAGE_STEPS:
        # Ссылка раньше картинок: запомним и спросим вузы, как только придут все картинки.
        flow["link"] = link
        await _send(chat_id, "Ссылку запомнил. Сначала картинки.\n\n" + _image_step_text(flow["step"], flow["place"]))
        return
    flow["link"] = link
    flow["step"] = "institutions"
    flow["targets"] = []
    flow["expires"] = time.time() + FLOW_TTL
    await _send(chat_id, "✅ Ссылка получена.\n\n" + INSTITUTION_STEP_TEXT, _institution_keyboard([]))


# ── Шаг 6: для каких вузов реклама ──────────────────────────────────────────

INSTITUTION_STEP_TEXT = (f"<b>Шаг 6 из {STEPS}.</b> Для какого вуза показывать эту рекламу? Отметьте один или "
                         "несколько вузов и нажмите «Готово» — или сразу «Для всех вузов».\n"
                         "Можно и написать: <code>СибГУТИ, НГТУ</code> или <code>все</code>.")
ALL_WORDS = {"все", "всем", "всех", "для всех", "для всех вузов", "все вузы", "all", "*"}


def _institution_keyboard(chosen: list[str]) -> list:
    buttons = [{"text": ("✓ " if item in chosen else "") + short, "callback_data": f"admin_promo_inst:{item}"}
               for item, short in _institution_names().items()]
    rows = [[{"text": "Для всех вузов", "callback_data": "admin_promo_inst:*"}]]
    rows += [buttons[i:i + 2] for i in range(0, len(buttons), 2)]
    done = f"Готово — выбрано: {len(chosen)}" if chosen else "Готово"
    rows.append([{"text": done, "callback_data": "admin_promo_inst:done"}])
    return rows


def parse_institutions(text: str) -> Optional[list[str]]:
    """Вузы из текста администратора: [] — для всех, список id — выбранные, None — ничего не узнали."""
    cleaned = " ".join((text or "").lower().replace("ё", "е").split())
    if cleaned in ALL_WORDS:
        return []
    names = {short.lower().replace("ё", "е"): item for item, short in _institution_names().items()}
    names.update({item: item for item in _institution_names()})
    chosen = []
    for part in cleaned.replace(";", ",").replace("/", ",").split(","):
        item = names.get(part.strip())
        if part.strip() and not item:
            return None
        if item and item not in chosen:
            chosen.append(item)
    return chosen or None


async def _publish(chat_id: int, user_id: int, flow: dict[str, Any]) -> None:
    data, file_id = flow["photo"]
    dark, dark_file_id = flow["dark"]
    ipad = (flow.get("ipad") or (None, ""))[0]
    ipad_dark = (flow.get("ipad_dark") or (None, ""))[0]
    link, chosen = flow["link"], list(flow.get("targets") or [])
    try:
        banner = await asyncio.to_thread(promo_banners.create, data, link, flow["place"], file_id, dark,
                                         dark_file_id, chosen, ipad, ipad_dark, flow.get("platforms"))
    except promo_banners.BannerError as error:
        await _send(chat_id, f"⚠️ {html.escape(str(error))}")
        return
    if _FLOWS.get(user_id) is flow:
        _FLOWS.pop(user_id)
    audience = (f"🎯 Показывается {_audience(banner['institutions'])}.\n"
                f"Площадки: {_platforms_caption(banner['platforms'])}")
    if banner["place"] == "main":
        total = len(await asyncio.to_thread(promo_banners.slots))
        seconds = await asyncio.to_thread(promo_banners.rotate_seconds)
        await _send(chat_id, f"✅ <b>Слот #{banner['slot']} создан</b> и уже крутится на главной.\n"
                             f"🔗 {html.escape(link)}\n🌗 Светлая и тёмная версии — по теме у человека, 📱 на iPad — своя.\n"
                             f"{audience}\n"
                             f"Всего слотов: {total}, смена каждые {seconds} с. Все слоты — /allslot",
                    _banner_keyboard(banner["id"]))
        return
    await _send(chat_id, f"✅ <b>Баннер опубликован</b> — {PLACE_TITLE[banner['place']]} уже на главной.\n"
                         f"🔗 {html.escape(link)}\n🌗 Светлая и тёмная версии — по теме у человека, 📱 на iPad — своя.\n{audience}",
                _banner_keyboard(banner["id"]))


async def _accept_institutions_text(chat_id: int, user_id: int, text: str, flow: dict[str, Any]) -> None:
    chosen = parse_institutions(text)
    if chosen is None:
        names = ", ".join(_institution_names().values())
        await _send(chat_id, f"Не узнал вуз. Напишите через запятую: {html.escape(names)} — или «все».",
                    _institution_keyboard(flow.get("targets") or []))
        return
    flow["targets"] = chosen
    await _begin_platforms(chat_id, flow)


async def institution_callback(chat_id: int, user_id: int, callback: dict[str, Any], value: str) -> None:
    callback_id = callback.get("id", "")
    flow = _FLOWS.get(user_id)
    if not flow or flow.get("step") != "institutions" or flow.get("expires", 0) < time.time():
        await telegram_link.answer_callback(callback_id, "Добавление рекламы уже закончилось — начните заново")
        return
    flow["expires"] = time.time() + FLOW_TTL
    if value == "*":
        flow["targets"] = []
        await telegram_link.answer_callback(callback_id, "Для всех вузов")
        await _begin_platforms(chat_id, flow)
        return
    if value == "done":
        if not flow.get("targets"):
            await telegram_link.answer_callback(callback_id, "Отметьте вуз или нажмите «Для всех вузов»")
            return
        await telegram_link.answer_callback(callback_id, "Вузы выбраны")
        await _begin_platforms(chat_id, flow)
        return
    if value not in _institution_names():
        await telegram_link.answer_callback(callback_id, "")
        return
    chosen = [item for item in flow.get("targets") or [] if item != value]
    if len(chosen) == len(flow.get("targets") or []):
        chosen.append(value)                 # не был отмечен — отмечаем; был — снимаем отметку
    flow["targets"] = chosen
    await telegram_link.answer_callback(callback_id, _audience(chosen).capitalize())
    message = callback.get("message") or {}
    if message.get("message_id"):
        await telegram_link._call("editMessageReplyMarkup", {
            "chat_id": chat_id, "message_id": message["message_id"],
            "reply_markup": json.dumps({"inline_keyboard": _institution_keyboard(chosen)})})


def _platform_keyboard(chosen: list[str], nonce: str) -> list:
    def button(title, value):
        return {"text": title, "callback_data": f"admin_promo_pl:{nonce}:{value}"}

    choices = [button(("✓ " if item in chosen else "") + label, item)
               for item, label in promo_banners.PLATFORM_LABELS.items()]
    return [choices[:2], choices[2:], [button("Все платформы", "all"), button("Снять выбор", "clear")],
            [button("Сохранить выбор", "save")]]


async def _begin_platforms(chat_id: int, flow: dict[str, Any], chosen: Optional[list[str]] = None) -> None:
    flow.update(step="platforms", platforms=list(chosen or []), nonce=secrets.token_hex(4),
                expires=time.time() + FLOW_TTL)
    title = "<b>Площадки показа</b>" if flow.get("banner_id") else f"<b>Шаг {STEPS} из {STEPS}.</b> Площадки показа"
    await _send(chat_id, title + "\nВыберите одну или несколько площадок и сохраните выбор. "
                "Кнопка «Все платформы» применяет показ везде.",
                _platform_keyboard(flow["platforms"], flow["nonce"]))


async def platform_callback(chat_id: int, user_id: int, callback: dict[str, Any], nonce: str, value: str) -> None:
    flow = _flow(user_id)
    callback_id = callback.get("id", "")
    if not flow or flow["step"] != "platforms" or flow["nonce"] != nonce:
        await telegram_link.answer_callback(callback_id, "Этот выбор площадок уже закрыт")
        return
    if value == "save" and not flow["platforms"]:
        await telegram_link.answer_callback(callback_id, "Отметьте хотя бы одну площадку")
        return
    flow["expires"] = time.time() + FLOW_TTL
    if value in ("all", "save"):
        flow["step"] = "saving_platforms"
        if value == "all":
            flow["platforms"] = []
        await telegram_link.answer_callback(callback_id, "Сохраняю…")
        try:
            if banner_id := flow.get("banner_id"):
                saved = await asyncio.to_thread(promo_banners.update_platforms, banner_id, flow["platforms"])
                if _FLOWS.get(user_id) is flow:
                    _FLOWS.pop(user_id)
                if saved:
                    await _send(chat_id, "✅ Площадки показа обновлены. " + _platforms_caption(flow["platforms"]),
                                _banner_keyboard(banner_id))
                else:
                    await _send(chat_id, "Баннер уже завершён или снят с показа.")
            else:
                await _publish(chat_id, user_id, flow)
        except promo_banners.BannerError as error:
            await _send(chat_id, f"⚠️ {html.escape(str(error))}")
        finally:
            if _FLOWS.get(user_id) is flow:
                flow["step"] = "platforms"
        return
    if value == "clear":
        flow["platforms"].clear()
    elif value in promo_banners.PLATFORM_LABELS:
        if value in flow["platforms"]:
            flow["platforms"].remove(value)
        else:
            flow["platforms"].append(value)
    await telegram_link.answer_callback(callback_id, "")
    if message_id := (callback.get("message") or {}).get("message_id"):
        await telegram_link._call("editMessageReplyMarkup", {
            "chat_id": chat_id, "message_id": message_id,
            "reply_markup": json.dumps({"inline_keyboard": _platform_keyboard(flow["platforms"], nonce)}),
        })


# ── Токены открытого API (developer_api.py) ─────────────────────────────────

TOKEN_RULES = ("<b>Условия использования</b> (полностью — {docs}):\n"
               "• в описании и интерфейсе проекта — «Работает на Timora» со ссылкой на Timora;\n"
               "• если код на GitHub — добавить владельца Timora в соавторы (contributors);\n"
               "• токен хранить только на своём сервере: не в коде, не в репозитории, не в приложении на телефоне;\n"
               "• личные данные студентов — только через «Войти через Timora» и только для работы проекта: "
               "не передавать, не продавать, не хранить дольше нужного; пароли у студентов не спрашивать;\n"
               "• нарушение условий — токен отзывается без предупреждения.")


def _token_line(item: dict[str, Any]) -> str:
    issued = datetime.fromtimestamp(item["issuedAt"]).strftime("%d.%m.%Y")
    used = (datetime.fromtimestamp(item["lastUsedAt"]).strftime("%d.%m %H:%M") if item.get("lastUsedAt") else "ещё нет")
    owner = f" · {html.escape(item['owner'])}" if item.get("owner") else ""
    state = " · <b>отозван</b>" if item.get("revokedAt") else ""
    return (f"<code>{item['id']}</code> — <b>{html.escape(item['name'])}</b>{owner}{state}\n"
            f"   выдан {issued} · запросов {item['uses']} · студентов {item.get('users', 0)} · последний {used}")


async def new_token(chat_id: int, user_id: int, args: str) -> None:
    """/newtoken Название проекта | кто получил — токен показывается один раз."""
    if not args:
        await _send(chat_id, "Кому и для чего токен? Например:\n"
                             "<code>/newtoken Бот расписания НГТУ | Иван Петров, @ivan, github.com/ivan</code>\n\n"
                             "До черты — название проекта: его увидят студенты, когда будут давать доступ. "
                             "После — кто получил токен (видите только вы).")
        return
    name, _, owner = args.partition("|")
    try:
        issued = await asyncio.to_thread(developer_api.issue, name, owner, user_id)
    except developer_api.DeveloperError as error:
        await _send(chat_id, f"⚠️ {html.escape(str(error))}")
        return
    owner_line = f"Кому: {html.escape(issued['owner'])}\n" if issued["owner"] else ""
    await _send(chat_id,
        f"🔑 <b>Токен для «{html.escape(issued['name'])}»</b> · № <code>{issued['id']}</code>\n{owner_line}\n"
        f"<code>{issued['token']}</code>\n\n"
        "Перешлите его лично этому человеку. Токен показывается один раз — в базе хранится только отпечаток, "
        "восстановить его нельзя. После пересылки нажмите «Скрыть токен», чтобы он не остался в переписке.\n\n"
        + TOKEN_RULES.format(docs=html.escape(DEVELOPER_DOCS_URL))
        + f"\n\nОтозвать: <code>/stoptoken {issued['id']}</code> · все токены — /tokens",
        [[{"text": "Скрыть токен", "callback_data": f"admin_token_hide:{issued['id']}"}]])


async def stop_token(chat_id: int, user_id: int, args: str) -> None:
    """/stoptoken № — токен и все согласия студентов для его приложения перестают работать сразу."""
    refs = [ref for ref in args.replace(",", " ").split() if ref.strip("#№")]
    if not refs:
        active = await asyncio.to_thread(developer_api.tokens)
        listing = "\n".join(_token_line(item) for item in active) or "Действующих токенов нет."
        await _send(chat_id, f"Какой токен отозвать? Например: <code>/stoptoken k7f3a9</code>\n\n{listing}")
        return
    lines = []
    for ref in refs:
        revoked = await asyncio.to_thread(developer_api.revoke, ref, user_id)
        if not revoked:
            lines.append(f"⚠️ Токена {html.escape(ref)} нет — номера в /tokens")
        else:
            lines.append(f"⛔️ Токен <b>«{html.escape(revoked['name'])}»</b> отозван. "
                         f"Отключено студентов: {revoked['grantsRevoked']}.")
    await _send(chat_id, "\n".join(lines))


async def list_tokens(chat_id: int) -> None:
    items = await asyncio.to_thread(developer_api.tokens, True)
    if not items:
        await _send(chat_id, "Токенов ещё нет. Выдать — <code>/newtoken Название | кому</code>")
        return
    active = [item for item in items if not item.get("revokedAt")]
    await _send(chat_id, f"Токенов открытого API: действующих <b>{len(active)}</b>, всего {len(items)}.\n\n"
                         + "\n".join(_token_line(item) for item in items[:30])
                         + "\n\nВыдать — /newtoken · отозвать — /stoptoken №")


# ── Посещаемость: роли и подтверждение ──────────────────────────────────────

ROLE_USAGE = {
    "starosta": "/starosta ID — назначить старостой. ID — номер из профиля, @username или id в Telegram.",
    "nestarosta": "/nestarosta ID — снять роль старосты (синяя галочка останется).",
    "verify": "/verify ID — подтвердить студента.",
    "unverify": "/unverify ID причина — отозвать подтверждение.",
    "user": "/user ID — карточка пользователя.",
    "block": "/block ID — запретить отмечаться.",
    "unblock": "/unblock ID — снова разрешить отмечаться.",
}


def _card_keyboard(card: dict[str, Any]) -> list:
    uid = card["userId"]
    if card["request"] == "starosta":
        return [[{"text": "🟡 Назначить старостой", "callback_data": f"admin_star_ok:{uid}"},
                 {"text": "❌ Отклонить", "callback_data": f"admin_star_no:{uid}"}]]
    if card["request"] == "student":
        return [[{"text": "✅ Подтвердить", "callback_data": f"admin_verify:{uid}"},
                 {"text": "❌ Отклонить", "callback_data": f"admin_student_no:{uid}"}]]
    return []


def _line(card: dict[str, Any]) -> str:
    mark = {"gold": "🟡", "blue": "🔵"}.get(card["badge"], "⚪️")
    extra = " ⏳" + ("староста" if card["request"] == "starosta" else "заявка") if card["request"] else ""
    return f"{mark} {card['number']} · {html.escape(card['fullName'] or '—')} · {html.escape(card['group'])}{extra}"


async def _assign(chat_id: int, admin_id: int, user_id: str, replace: bool = False) -> None:
    import roles
    import roles_bot

    try:
        card = await asyncio.to_thread(roles.assign_starosta, user_id, f"admin:{admin_id}", replace)
    except roles.StarostaConflict as conflict:
        await _send(chat_id, f"⚠️ {html.escape(str(conflict))}\nЗаменить его на нового старосту?",
                    [[{"text": "🔁 Заменить", "callback_data": f"admin_star_replace:{user_id}"}]])
        return
    except roles.RoleError as error:
        await _send(chat_id, f"⚠️ {html.escape(str(error))}")
        return
    await _send(chat_id, f"🟡 {html.escape(card['fullName'])} — староста группы {html.escape(card['group'])}.")
    await roles_bot.notify(user_id, roles_bot.approved_text(card), menu=True)


async def role_command(chat_id: int, admin_id: int, command: str, args: str) -> None:
    import roles
    import roles_bot

    actor = f"admin:{admin_id}"
    if command == "users":
        if not args:
            total = await asyncio.to_thread(roles.summary)
            await _send(chat_id,
                        "<b>Посещаемость</b>\n"
                        f"Включили: {total['enabled']}\n"
                        f"🔵 Подтверждённых студентов: {total['students']}\n"
                        f"🟡 Старост и заместителей: {total['leaders']}\n"
                        f"⏳ Заявок: студентов {total['studentRequests']}, старост {total['starostaRequests']}\n"
                        f"⛔️ Без права отмечаться: {total['blocked']}\n\n"
                        "Списки: <code>/users ИП-514</code>, <code>/users старосты</code>, "
                        "<code>/users заявки</code> или часть ФИО.")
            return
        found = await asyncio.to_thread(roles.search, args)
        if not found:
            await _send(chat_id, "Никого не нашёл.")
            return
        lines = [_line(card) for card in found[:60]]
        more = f"\n… и ещё {len(found) - 60}" if len(found) > 60 else ""
        await _send(chat_id, f"Найдено: {len(found)}\n" + "\n".join(lines) + more + "\n\nКарточка — /user ID")
        return
    if command == "requests":
        waiting = await asyncio.to_thread(roles.pending)
        if not waiting:
            await _send(chat_id, "Заявок нет.")
            return
        await _send(chat_id, f"Заявок: {len(waiting)}. Заявки студентов обычно подтверждает староста группы.")
        for card in waiting[:20]:
            await _send(chat_id, roles_bot.describe(card), _card_keyboard(card) or None)
        return

    ref, _, rest = args.partition(" ")
    if not ref:
        await _send(chat_id, ROLE_USAGE.get(command, "Укажите ID."))
        return
    user_id = await asyncio.to_thread(roles.resolve, ref)
    if not user_id:
        await _send(chat_id, f"Пользователь {html.escape(ref)} не найден. ID есть в профиле Timora "
                             "(«ID 1042») или в /users.")
        return
    try:
        if command == "user":
            card = await asyncio.to_thread(roles.card, user_id)
            if not card:
                number = await asyncio.to_thread(roles.number_for, user_id)
                await _send(chat_id, f"ID {number}: посещаемость не включал, ФИО не заполнено.")
                return
            events = await asyncio.to_thread(roles.history, user_id, 5)
            story = "\n".join(
                f"• {datetime.fromtimestamp(e['at'], usage_stats.NSK):%d.%m %H:%M} {html.escape(e['action'])}"
                + (f" — {html.escape(e['note'])}" if e["note"] else "") for e in events)
            await _send(chat_id, roles_bot.describe(card) + (f"\n\n<b>История</b>\n{story}" if story else ""),
                        _card_keyboard(card) or None)
        elif command == "starosta":
            await _assign(chat_id, admin_id, user_id, replace=rest.strip().lower() in ("заменить", "replace", "да"))
        elif command == "nestarosta":
            card = await asyncio.to_thread(roles.remove_starosta, user_id, actor)
            await _send(chat_id, f"Роль старосты снята: {html.escape(card['fullName'])}. Синяя галочка осталась.")
            await roles_bot.notify(user_id, f"Роль старосты группы {html.escape(card['group'])} снята. "
                                            "Вы остаётесь подтверждённым студентом.", menu=True)
        elif command == "verify":
            card = await asyncio.to_thread(roles.verify, user_id, actor)
            await _send(chat_id, f"🔵 {html.escape(card['fullName'])} подтверждён в группе {html.escape(card['group'])}.")
            await roles_bot.notify(user_id, roles_bot.approved_text(card), menu=True)
        elif command == "unverify":
            reason = rest.strip()
            card = await asyncio.to_thread(roles.unverify, user_id, actor, reason)
            await _send(chat_id, f"Подтверждение отозвано: {html.escape(card['fullName'])}.")
            await roles_bot.notify(user_id, "⚪️ Подтверждение в Timora отозвано администратором."
                                   + (f"\nПричина: {html.escape(reason)}" if reason else "")
                                   + "\nВопросы — в поддержку.", menu=True)
        elif command in ("block", "unblock"):
            card = await asyncio.to_thread(roles.set_blocked, user_id, command == "block", actor)
            await _send(chat_id, ("⛔️ Отмечаться запрещено: " if command == "block" else "✅ Отмечаться снова можно: ")
                        + html.escape(card["fullName"] or f"ID {card['number']}"))
    except roles.RoleError as error:
        await _send(chat_id, f"⚠️ {html.escape(str(error))}")


async def role_callback(chat_id: int, admin_id: int, callback_id: str, data: str) -> None:
    import roles
    import roles_bot

    action, _, user_id = data.partition(":")
    actor = f"admin:{admin_id}"
    try:
        if action == "admin_star_ok":
            await telegram_link.answer_callback(callback_id, "")
            await _assign(chat_id, admin_id, user_id)
        elif action == "admin_star_replace":
            await telegram_link.answer_callback(callback_id, "")
            await _assign(chat_id, admin_id, user_id, replace=True)
        elif action == "admin_star_no":
            card = await asyncio.to_thread(roles.reject_starosta, user_id, actor)
            await telegram_link.answer_callback(callback_id, "Отклонено")
            await _send(chat_id, f"Заявка на старосту отклонена: {html.escape(card['fullName'])}.")
            await roles_bot.notify(user_id, roles_bot.rejected_text(card, starosta=True))
        elif action == "admin_verify":
            card = await asyncio.to_thread(roles.decide_student, user_id, True, actor)
            await telegram_link.answer_callback(callback_id, "Подтверждено")
            await _send(chat_id, f"🔵 {html.escape(card['fullName'])} подтверждён.")
            await roles_bot.notify(user_id, roles_bot.approved_text(card), menu=True)
        elif action == "admin_student_no":
            card = await asyncio.to_thread(roles.decide_student, user_id, False, actor, "",
                                           "Администратор не подтвердил заявку.")
            await telegram_link.answer_callback(callback_id, "Отклонено")
            await _send(chat_id, f"Заявка отклонена: {html.escape(card['fullName'])}.")
            await roles_bot.notify(user_id, roles_bot.rejected_text(card))
    except roles.RoleError as error:
        await telegram_link.answer_callback(callback_id, str(error)[:190])


# ── Push-уведомления в iOS-приложение ───────────────────────────────────────

PUSH_HELP = ("<b>/uved ТЕКСТ</b> — уведомление во все iOS-приложения Timora.\n"
             "Одна строка — это текст (заголовок «Timora»). Если строк несколько, первая — заголовок.\n"
             "Пример:\n<code>/uved Обновление Timora\nДобавили заказ справок и заметки старосты</code>")


async def start_push(chat_id: int, user_id: int, text: str) -> None:
    """/uved — сначала предпросмотр: рассылку на всех не отправить случайно."""
    title, body = push.split_message(text)
    if not body:
        await _send(chat_id, PUSH_HELP)
        return
    total = await asyncio.to_thread(push.count)
    _PUSH_DRAFTS[user_id] = {"title": title, "body": body, "expires": time.time() + PUSH_TTL}
    lines = ["📣 <b>Уведомление в iOS-приложение</b>", "", f"<b>{html.escape(title)}</b>" if title else "",
             html.escape(body), "", f"Получат устройств: <b>{total}</b>."]
    if not push.configured():
        lines.append("⚠️ Ключ APNs на сервере ещё не настроен — отправка не пройдёт.")
    keyboard = [[{"text": "✅ Отправить", "callback_data": "admin_uved_send"},
                 {"text": "✖️ Отмена", "callback_data": "admin_uved_cancel"}]]
    await _send(chat_id, "\n".join(line for line in lines if line is not None), keyboard)


async def send_push(chat_id: int, user_id: int, callback_id: str) -> None:
    draft = _PUSH_DRAFTS.pop(user_id, None)          # pop — повторное нажатие не отправит дважды
    if not draft or draft["expires"] < time.time():
        await telegram_link.answer_callback(callback_id, "Уведомление устарело — наберите /uved заново")
        return
    await telegram_link.answer_callback(callback_id, "Отправляю…")
    try:
        result = await push.broadcast(draft["title"], draft["body"])
    except push.PushError as error:
        await _send(chat_id, f"❌ Не отправлено: {html.escape(str(error))}")
        return
    report = [f"✅ Отправлено: <b>{result['sent']}</b> из {result['total']}."]
    if result["failed"]:
        reasons = ", ".join(f"{html.escape(k)} — {v}" for k, v in sorted(result["errors"].items(), key=lambda x: -x[1]))
        report.append(f"Не доставлено: {result['failed']} ({reasons}).")
    if result["removed"]:
        report.append(f"Удалено устаревших устройств: {result['removed']}.")
    if result["auth_error"]:
        report.append("⚠️ Apple не принял ключ APNs (InvalidProviderToken) — проверьте APNS_KEY_ID и APNS_TEAM_ID.")
    await _send(chat_id, "\n".join(report))


# ── Рассылка сообщений (./rasilka) ──────────────────────────────────────────

MAIL_HELP = ("📨 <b>Рассылка</b>\n"
             "Кому отправить? Пришлите номер из профиля (например <code>1032</code>), @username или id; "
             "несколько — через пробел. <code>all</code> — всем, у кого привязан Telegram или ВКонтакте.\n"
             "Отмена — /cancel.")


def _mail_flow(user_id: int) -> Optional[dict[str, Any]]:
    flow = _MAIL.get(user_id)
    if flow and flow["expires"] < time.time():
        _MAIL.pop(user_id, None)
        return None
    return flow


def _recipient_line(recipients: Any) -> str:
    if recipients.everyone:
        return (f"Всем: <b>{recipients.total}</b> человек (Telegram {len(recipients.telegram)}, "
                f"ВКонтакте — те, у кого нет Telegram, {len(recipients.vk)}).")
    return f"Получат: <b>{recipients.total}</b> (Telegram {len(recipients.telegram)}, ВКонтакте {len(recipients.vk)})."


async def start_mail(chat_id: int, user_id: int, args: str) -> None:
    """./rasilka [кому] — с адресатом сразу просит текст, без — сначала спрашивает адресата."""
    _MAIL[user_id] = {"step": "target", "expires": time.time() + MAIL_TTL}
    if args:
        await _mail_target(chat_id, user_id, args)
    else:
        await _send(chat_id, MAIL_HELP)


async def _mail_target(chat_id: int, user_id: int, text: str) -> None:
    import broadcast

    flow = _MAIL[user_id]
    if len(broadcast.parse_targets(text)) > broadcast.MAX_TARGETS and not broadcast.is_all(text):
        await _send(chat_id, f"Адресатов слишком много — до {broadcast.MAX_TARGETS}. Для всех напишите <code>all</code>.")
        return
    recipients = await asyncio.to_thread(broadcast.resolve, text)
    if not recipients.total:
        missing = f" Не нашёл: {html.escape(', '.join(recipients.unknown))}." if recipients.unknown else ""
        await _send(chat_id, f"Получателей нет.{missing} Пришлите другой номер или /cancel.")
        return
    flow.update(step="content", target=text.strip(), recipients=recipients, expires=time.time() + MAIL_TTL)
    note = f"\nНе нашёл или нет Telegram/ВК: {html.escape(', '.join(recipients.unknown))}." if recipients.unknown else ""
    await _send(chat_id, f"{_recipient_line(recipients)}{note}\n\n"
                         "Теперь пришлите сообщение — текст. Нужна картинка — пришлите фото, а текст напишите в подписи к нему.")


async def _mail_content(chat_id: int, user_id: int, message: dict[str, Any]) -> None:
    import broadcast

    flow = _MAIL[user_id]
    photos = message.get("photo") or []
    if message.get("document") and not photos:
        await _send(chat_id, "Картинку пришлите как фото (не файлом): через скрепку — «Фото», со сжатием.")
        return
    text = broadcast.clean_text(message.get("text") or message.get("caption") or "")
    photo = photos[-1]["file_id"] if photos else ""
    if not text and not photo:
        await _send(chat_id, "Пустое сообщение. Пришлите текст или фото с подписью.")
        return
    flow.update(step="confirm", text=text, photo=photo, expires=time.time() + MAIL_TTL)
    # Предпросмотр — ровно то, что получит человек (кроме кнопок).
    await broadcast._tg_send(user_id, text, photo)
    recipients = flow["recipients"]
    keyboard = [[{"text": f"✅ Отправить ({recipients.total})", "callback_data": "admin_mail_send"},
                 {"text": "✖️ Отмена", "callback_data": "admin_mail_cancel"}]]
    await _send(chat_id, f"👆 Так увидят сообщение. {_recipient_line(recipients)}\nОтправить?", keyboard)


async def _mail_send(chat_id: int, user_id: int, callback_id: str) -> None:
    import broadcast

    flow = _mail_flow(user_id)
    if not flow or flow.get("step") != "confirm":
        await telegram_link.answer_callback(callback_id, "Рассылка устарела — наберите ./rasilka заново")
        return
    _MAIL.pop(user_id, None)                       # повторное нажатие не отправит дважды
    await telegram_link.answer_callback(callback_id, "Отправляю…")
    recipients, text, photo = flow["recipients"], flow["text"], flow["photo"]
    await asyncio.to_thread(broadcast.audit_entry, user_id, recipients, text, photo)
    await _send(chat_id, f"📤 Отправляю {recipients.total}… Это займёт около {max(1, recipients.total // 15)} с, пришлю отчёт.")

    async def run() -> None:
        try:
            report = await broadcast.deliver(recipients, text, photo)
            await _send(chat_id, broadcast.report_text(report, recipients))
        except Exception as error:
            log.warning("admin: broadcast failed: %r", error)
            await _send(chat_id, "❌ Рассылка прервалась из-за ошибки — часть сообщений могла уйти.")

    task = asyncio.create_task(run())
    _MAIL_TASKS.add(task)
    task.add_done_callback(_MAIL_TASKS.discard)


_MAIL_TASKS: set = set()


# ── Журнал аудита ───────────────────────────────────────────────────────────

def _audited_commands() -> set[str]:
    """Команды, которые что-то меняют: реклама, роли, рассылки, токены, каналы. Просмотр статистики — нет."""
    import channel_relay

    return (PROMO_COMMANDS | set(PLACE_COMMANDS) | DELETE_SLOT_COMMANDS | TIMER_COMMANDS | ROLE_COMMANDS
            | PUSH_COMMANDS | MAIL_COMMANDS | NEWTOKEN_COMMANDS | STOPTOKEN_COMMANDS | set(channel_relay.COMMANDS)
            | MINVERSION_COMMANDS | TIMORA_AI_COMMANDS)


# Аргументы, которые безопасно сохранить: id людей и слотов, имя токена. У рассылок и рекламы — только команда.
_ARGS_KEPT = (ROLE_COMMANDS | NEWTOKEN_COMMANDS | STOPTOKEN_COMMANDS | DELETE_SLOT_COMMANDS | TIMER_COMMANDS
              | MINVERSION_COMMANDS | TIMORA_AI_COMMANDS)


def _audit_admin(user_id: int, command: str, text: str) -> None:
    if not command or command not in _audited_commands():
        return
    import audit_chain

    detail = {"args": command_args(text)[:64]} if command in _ARGS_KEPT and command_args(text) else {}
    try:
        audit_chain.record(f"admin:{user_id}", f"admin/{command}", detail)
    except Exception as error:          # журнал не должен мешать команде
        log.warning("admin: audit failed: %r", error)


async def send_audit(chat_id: int, args: str = "") -> None:
    import audit_chain

    limit = int(args) if args.strip().isdigit() else 15
    await _send(chat_id, await asyncio.to_thread(audit_chain.format_status, limit))


# ── Минимальные версии приложений ───────────────────────────────────────────

async def min_version(chat_id: int, args: str) -> None:
    """./minversion — показать пороги; ./minversion ios 202610140000 — отключить сборки iOS старше; 0 — снять."""
    import client_versions

    parts = args.split()
    if not parts:
        await _send(chat_id, client_versions.describe())
        return
    platform = parts[0].lower()
    if platform not in client_versions.KEYS or len(parts) != 2 or not parts[1].isdigit():
        await _send(chat_id, "Формат: <code>./minversion ios 202610140000</code>, <code>./minversion android 15</code> "
                             "или <code>./minversion ios 0</code> — снять порог.")
        return
    build = int(parts[1])
    if not await asyncio.to_thread(client_versions.set_minimum, platform, build):
        await _send(chat_id, "❌ Не удалось сохранить порог — база недоступна.")
        return
    title = "iOS" if platform == "ios" else "Android"
    if build:
        await _send(chat_id, f"✅ {title}: сборки ниже {build} теперь видят «Обновите Timora» и не получают данные. "
                             f"Отменить: <code>./minversion {platform} 0</code>")
    else:
        await _send(chat_id, f"✅ {title}: ограничение снято, работают все сборки.")


# ── Точки входа из telegram_link ────────────────────────────────────────────

async def handle_message(message: dict[str, Any]) -> bool:
    """True — сообщение обработано как команда администратора."""
    user = message.get("from") or {}
    chat_id = (message.get("chat") or {}).get("id")
    if not chat_id or not is_admin(user.get("id")):
        return False
    user_id = int(user["id"])
    text = (message.get("text") or message.get("caption") or "").strip()
    command = command_of(text)
    # Каналы и источники пересылки (channel_relay.py): ответ на /newchannel и /source, затем команды.
    import channel_relay

    if not command and await channel_relay.handle_pending(chat_id, user_id, message):
        return True
    if command in channel_relay.COMMANDS:
        await channel_relay.handle_command(chat_id, user_id, command, command_args(text))
        return True
    _audit_admin(user_id, command, text)
    if command in AUDIT_COMMANDS:
        await send_audit(chat_id, command_args(text))
        return True
    if command in MINVERSION_COMMANDS:
        await min_version(chat_id, command_args(text))
        return True
    if command in TIMORA_AI_COMMANDS:
        await timora_ai_command(chat_id, command_args(text))
        return True
    if command in STATS_COMMANDS:
        await send_stats(chat_id)
        return True
    if command in SCREEN_STATS_COMMANDS:
        await send_screen_stats(chat_id, command_args(text))
        return True
    if command in PROMO_COMMANDS:
        await start_promo(chat_id, user_id)
        return True
    if command in PLACE_COMMANDS:
        await begin_place(chat_id, user_id, PLACE_COMMANDS[command])
        return True
    if command in ALL_SLOTS_COMMANDS:
        await list_slots(chat_id, user_id)
        return True
    if command in DELETE_SLOT_COMMANDS:
        await delete_slot(chat_id, user_id, command_args(text))
        return True
    if command in TIMER_COMMANDS:
        await set_timer(chat_id, user_id, command_args(text))
        return True
    if command in ROLE_COMMANDS:
        await role_command(chat_id, user_id, command, command_args(text))
        return True
    if command in PUSH_COMMANDS:
        await start_push(chat_id, user_id, command_args(text))
        return True
    if command in MAIL_COMMANDS:
        await start_mail(chat_id, user_id, command_args(text))
        return True
    if not command and _mail_flow(user_id):
        # Ответ на вопрос рассылки: адресат или само сообщение (текст либо фото с подписью).
        step = _MAIL[user_id]["step"]
        if step == "target":
            await _mail_target(chat_id, user_id, text)
        elif step == "content":
            await _mail_content(chat_id, user_id, message)
        else:
            await _send(chat_id, "Нажмите «Отправить» или «Отмена» под предпросмотром. Изменить — /cancel и ./rasilka заново.")
        return True
    if command in NEWTOKEN_COMMANDS:
        await new_token(chat_id, user_id, command_args(text))
        return True
    if command in STOPTOKEN_COMMANDS:
        await stop_token(chat_id, user_id, command_args(text))
        return True
    if command in TOKENS_COMMANDS:
        await list_tokens(chat_id)
        return True
    flow = _flow(user_id)
    if command in CANCEL_COMMANDS:
        if _MAIL.pop(user_id, None):
            await _send(chat_id, "Рассылка отменена.")
            return True
        if _FLOWS.pop(user_id, None):
            await _send(chat_id, "Добавление рекламы отменено.")
            return True
        return False
    if not flow:
        if message.get("photo") or message.get("document"):
            await _send(chat_id, "Сначала выберите, что добавить: /newslot — слот центрального баннера, "
                                 "/high — верхний баннер.")
            return True
        return False
    if message.get("photo") or message.get("document"):
        step_before = flow["step"]
        await _accept_photo(chat_id, message, flow)
        # Ссылку можно прислать подписью к любой из картинок: запомним до последней, после неё — сразу к вузам.
        caption = (message.get("caption") or "").strip()
        if caption and step_before in IMAGE_STEPS:
            try:
                flow["link"] = promo_banners.normalize_link(caption)
            except promo_banners.BannerError:
                pass
        if flow["step"] == "link" and flow.get("link") and step_before == IMAGE_STEPS[-1]:
            await _accept_link(chat_id, user_id, flow["link"], flow)
        return True
    if text and not command:
        if flow["step"] == "institutions":
            await _accept_institutions_text(chat_id, user_id, text, flow)
        elif flow["step"] == "platforms":
            await _send(chat_id, "Выберите площадки кнопками или нажмите «Все платформы».",
                        _platform_keyboard(flow["platforms"], flow["nonce"]))
        elif flow["step"] != "saving_platforms":
            await _accept_link(chat_id, user_id, text, flow)
        return True
    return False


async def handle_callback(callback: dict[str, Any]) -> bool:
    data = callback.get("data") or ""
    if not data.startswith("admin_"):
        return False
    user = callback.get("from") or {}
    chat_id = ((callback.get("message") or {}).get("chat") or {}).get("id")
    callback_id = callback.get("id", "")
    if not chat_id or not is_admin(user.get("id")):
        await telegram_link.answer_callback(callback_id, "Недоступно")
        return True
    if data == "admin_stats_yesterday":
        await telegram_link.answer_callback(callback_id, "Считаю…")
        await send_stats(chat_id, yesterday=True)
    elif data.startswith(("admin_star_", "admin_verify:", "admin_student_no:")):
        await role_callback(chat_id, int(user["id"]), callback_id, data)
    elif data == "admin_uved_send":
        await send_push(chat_id, int(user["id"]), callback_id)
    elif data == "admin_mail_send":
        await _mail_send(chat_id, int(user["id"]), callback_id)
    elif data == "admin_mail_cancel":
        _MAIL.pop(int(user["id"]), None)
        await telegram_link.answer_callback(callback_id, "Отменено")
        await _send(chat_id, "Рассылка отменена, ничего не отправлено.")
    elif data == "admin_uved_cancel":
        _PUSH_DRAFTS.pop(int(user["id"]), None)
        await telegram_link.answer_callback(callback_id, "Отменено")
        await _send(chat_id, "Уведомление не отправлено.")
    elif data.startswith("admin_token_hide:"):
        # Токен в переписке не оставляем: сообщение заменяется на короткую запись без него.
        await telegram_link.answer_callback(callback_id, "Токен скрыт")
        message = callback.get("message") or {}
        if message.get("message_id"):
            token_id = data.split(":", 1)[1]
            await telegram_link._call("editMessageText", {
                "chat_id": chat_id, "message_id": message["message_id"], "parse_mode": "HTML",
                "text": f"🔑 Токен № <code>{html.escape(token_id)}</code> выдан, сам токен скрыт.\n"
                        f"Отозвать: <code>/stoptoken {html.escape(token_id)}</code> · все токены — /tokens"})
    elif data.startswith("admin_promo_inst:"):
        await institution_callback(chat_id, int(user["id"]), callback, data.split(":", 1)[1])
    elif data.startswith("admin_promo_platforms:"):
        banner_id = data.split(":", 1)[1]
        banners = await asyncio.to_thread(promo_banners.active)
        banner = next((item for item in banners if item["id"] == banner_id), None)
        await telegram_link.answer_callback(callback_id, "" if banner else "Баннер уже завершён")
        if banner:
            chosen = promo_banners.platform_targets(banner) or list(promo_banners.PLATFORM_LABELS)
            flow = {"banner_id": banner_id}
            _FLOWS[int(user["id"])] = flow
            await _begin_platforms(chat_id, flow, chosen)
    elif data.startswith("admin_promo_pl:"):
        parts = data.split(":", 2)
        if len(parts) == 3:
            await platform_callback(chat_id, int(user["id"]), callback, parts[1], parts[2])
    elif data.startswith("admin_promo_new:"):
        await telegram_link.answer_callback(callback_id, "")
        await begin_place(chat_id, int(user["id"]), data.split(":", 1)[1])
    elif data.startswith("admin_promo_del:"):
        removed = await asyncio.to_thread(promo_banners.remove, data.split(":", 1)[1])
        await telegram_link.answer_callback(callback_id, "Реклама убрана" if removed else "Уже убрана")
        if removed:
            await _send(chat_id, "🗑 Реклама убрана из мини-аппов и приложения.")
    else:
        await telegram_link.answer_callback(callback_id, "")
    return True


async def configure_commands() -> None:
    """Администраторам в меню бота видны и их команды; остальные видят обычный список."""
    base = [
        {"command": "start", "description": "Открыть Timora"},
        {"command": "status", "description": "Статус привязки"},
        {"command": "unlink", "description": "Удалить привязку"},
        {"command": "apps", "description": "Приложения с доступом к Timora"},
    ]
    admin = base + [
        {"command": "static", "description": "Статистика Timora сейчас"},
        {"command": "newchannel", "description": "Подключить канал (бот — админ)"},
        {"command": "allchannel", "description": "Каналы и источники пересылки"},
        {"command": "source", "description": "Источник для канала: /source N"},
        {"command": "usource", "description": "Источник без админки (личный аккаунт): /usource N"},
        {"command": "delsource", "description": "Убрать источник: /delsource M"},
        {"command": "delchannel", "description": "Убрать канал: /delchannel N"},
        {"command": "timoraai", "description": "Кнопка Timora AI в /start: on или off"},
        {"command": "newslot", "description": "Новый слот центрального баннера"},
        {"command": "allslot", "description": "Все слоты центрального баннера"},
        {"command": "deleteslot", "description": "Удалить слот: /deleteslot N"},
        {"command": "time", "description": "Смена слотов рекламы каждые N секунд"},
        {"command": "high", "description": "Верхний баннер: картинка и ссылка"},
        {"command": "reklama", "description": "Что показывается сейчас"},
        {"command": "uved", "description": "Уведомление во все iOS-приложения"},
        {"command": "rasilka", "description": "Рассылка сообщения: /rasilka ID или all"},
        {"command": "allstatick", "description": "Какие экраны открывают чаще и реже: /allstatick 30"},
        {"command": "audit", "description": "Журнал аудита: цепочка цела? последние действия"},
        {"command": "minversion", "description": "Отключить старые версии приложений: /minversion ios N"},
        {"command": "requests", "description": "Заявки: старосты и студенты"},
        {"command": "users", "description": "Пользователи: /users ИП-514, старосты, заявки"},
        {"command": "user", "description": "Карточка: /user ID"},
        {"command": "starosta", "description": "Назначить старостой: /starosta ID"},
        {"command": "nestarosta", "description": "Снять старосту: /nestarosta ID"},
        {"command": "verify", "description": "Подтвердить студента: /verify ID"},
        {"command": "unverify", "description": "Отозвать подтверждение: /unverify ID причина"},
        {"command": "block", "description": "Запретить отметки: /block ID"},
        {"command": "newtoken", "description": "Токен открытого API: /newtoken Проект | кому"},
        {"command": "stoptoken", "description": "Отозвать токен: /stoptoken №"},
        {"command": "tokens", "description": "Все токены открытого API"},
        {"command": "cancel", "description": "Отменить добавление баннера"},
    ]
    for chat_id in admin_ids():
        await telegram_link._call("setMyCommands", {"commands": admin, "scope": {"type": "chat", "chat_id": chat_id}})
