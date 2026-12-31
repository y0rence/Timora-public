"""
Сообщения о ролях посещаемости: студенту, старосте его группы и администратору.

Заявка студента уходит старосте и заместителям группы с кнопками «Подтвердить /
Отклонить» (в Telegram; во ВКонтакте — ссылкой на кабинет старосты). Заявка старосты —
администратору с кнопками «Назначить / Отклонить». После решения человеку приходит
ответ, а после подтверждения — заново меню бота: у старосты в нём кнопка кабинета.

Рассылка никогда не ломает действие: не дошло сообщение (бот заблокирован, человек не
писал сообществу) — статус всё равно виден в мини-аппе.
"""

from __future__ import annotations

import asyncio
import html
import logging
import os
from typing import Any, Optional

import roles
import telegram_link
import users
import vk_link

log = logging.getLogger("native-api.roles-bot")

ROLE_TITLE = {"student": "студент", "starosta": "староста", "deputy": "заместитель старосты"}


def support_url() -> str:
    """Куда писать будущему старосте: владелец проверяет, что человек и правда староста."""
    return os.environ.get("SUPPORT_URL", "https://t.me/timora_support")


def cabinet_url_telegram() -> str:
    base = telegram_link.MINIAPP_URL
    return base + ("&" if "?" in base else "?") + "screen=starosta"


def cabinet_url_vk() -> str:
    base = vk_link.mini_app_url()
    return f"{base}#starosta" if base else ""


def badge_text(card: dict[str, Any]) -> str:
    if card["badge"] == "gold":
        return "🟡 " + ROLE_TITLE.get(card["role"], "староста")
    if card["badge"] == "blue":
        return "🔵 студент, подтверждён"
    return "не подтверждён"


def _institution_short(card: dict[str, Any]) -> str:
    import institutions

    info = institutions.get(card.get("institution") or "") or {}
    return info.get("short") or info.get("name") or "СибГУТИ"


def describe(card: dict[str, Any]) -> str:
    """Карточка пользователя для администратора (/user)."""
    lines = [f"👤 <b>{html.escape(card['fullName'] or 'ФИО не указано')}</b>",
             f"ID {card['number']} · {html.escape(card['group'] or 'группа не указана')} · {html.escape(_institution_short(card))}",
             f"Статус: {badge_text(card)}"]
    if card["verified"] and card["method"]:
        how = {"starosta": "старостой", "admin": "администратором", "eios": "через ЭИОС"}.get(card["method"], card["method"])
        lines.append(f"Подтвердил: {how}")
    if card["request"]:
        lines.append(f"⏳ Заявка: {ROLE_TITLE.get(card['request'], card['request'])}")
    if card["note"]:
        lines.append(f"Последнее решение: {html.escape(card['note'])}")
    contacts = []
    if card["telegramId"]:
        contacts.append("Telegram " + (f"@{card['telegramUsername']}" if card["telegramUsername"] else str(card["telegramId"])))
    if card["vkId"]:
        contacts.append(f"ВК id{card['vkId']}")
    if card["hasApp"]:
        contacts.append("приложение")
    if contacts:
        lines.append("Где заходит: " + ", ".join(html.escape(c) for c in contacts))
    lines.append("Посещаемость: " + ("включена" if card["enabled"] else "выключена")
                 + (" · ⛔️ отметки запрещены" if card["blocked"] else ""))
    return "\n".join(lines)


# ── Доставка ────────────────────────────────────────────────────────────────

def vk_keyboard(vk_user_id: int) -> str:
    """Меню бота ВКонтакте; у старосты — ещё ссылка на кабинет."""
    return vk_link._keyboard(cabinet=roles.is_leader_vk(vk_user_id), editor=roles.is_editor_vk(vk_user_id))


async def notify(user_id: str, text: str, menu: bool = False) -> bool:
    """Сообщение человеку туда, где он есть: Telegram и/или ВКонтакте."""
    try:
        card = await asyncio.to_thread(roles.card, user_id)
    except roles.RoleError:
        return False
    if not card:
        return False
    delivered = False
    if card["telegramId"]:
        try:
            delivered = await telegram_link.send_message(int(card["telegramId"]), text)
            if menu and delivered:
                await telegram_link.send_welcome(int(card["telegramId"]))
        except Exception as error:
            log.warning("roles: telegram notice failed: %r", error)
    if card["vkId"]:
        try:
            plain = text.replace("<b>", "").replace("</b>", "")
            delivered_vk = await vk_link.send(int(card["vkId"]), html.unescape(plain),
                                              await asyncio.to_thread(vk_keyboard, int(card["vkId"])))
            delivered = delivered or delivered_vk
        except Exception as error:
            log.warning("roles: vk notice failed: %r", error)
    return delivered


async def student_requested(user_id: str) -> None:
    """Заявка студента → староста и заместители группы."""
    card = await asyncio.to_thread(roles.card, user_id)
    if not card:
        return
    leaders = await asyncio.to_thread(roles.leaders_of, card["group"], card["institution"])
    members = await asyncio.to_thread(roles.group_members, card["group"], card["institution"])
    duplicate = any(item["userId"] == user_id and item.get("duplicate") for item in members["requests"])
    text = (f"🧑‍🎓 <b>Заявка в группу {html.escape(card['group'])}</b>\n"
            f"{html.escape(card['fullName'])} (ID {card['number']}) просит подтвердить, что учится в вашей группе.")
    if duplicate:
        text += "\n⚠️ Такое ФИО уже подтверждено у другого аккаунта — проверьте, не чужой ли это профиль."
    buttons = [[{"text": "✅ Подтвердить", "callback_data": f"role_ok:{user_id}"},
                {"text": "❌ Отклонить", "callback_data": f"role_no:{user_id}"}]]
    for leader in leaders:
        try:
            if leader["telegramId"]:
                if await telegram_link.send_message(int(leader["telegramId"]), text, keyboard=buttons):
                    continue
            if leader["vkId"] and cabinet_url_vk():
                await vk_link.send(int(leader["vkId"]),
                                   html.unescape(text.replace("<b>", "").replace("</b>", ""))
                                   + f"\n\nПодтвердить можно в кабинете старосты: {cabinet_url_vk()}")
        except Exception as error:
            log.warning("roles: leader notice failed: %r", error)


async def starosta_requested(user_id: str) -> None:
    """Заявка на роль старосты → администраторам, с кнопками решения."""
    import admin_bot

    card = await asyncio.to_thread(roles.card, user_id)
    if not card:
        return
    text = ("🟡 <b>Заявка на роль старосты</b>\n" + describe(card)
            + f"\n\nНазначить: /starosta {card['number']} · отклонить — кнопкой ниже.")
    buttons = [[{"text": "🟡 Назначить старостой", "callback_data": f"admin_star_ok:{user_id}"},
                {"text": "❌ Отклонить", "callback_data": f"admin_star_no:{user_id}"}]]
    for admin in admin_bot.admin_ids():
        try:
            await telegram_link.send_message(admin, text, keyboard=buttons)
        except Exception as error:
            log.warning("roles: admin notice failed: %r", error)


# ── Тексты решений ──────────────────────────────────────────────────────────

def approved_text(card: dict[str, Any]) -> str:
    if card["badge"] == "gold" and card.get("institution", "sibsutis") != "sibsutis":
        # Староста вне СибГУТИ: посещаемости нет, зато есть пары в расписании группы (group_lessons.py).
        return (f"🟡 <b>Вы — староста группы {html.escape(card['group'])}</b>\n"
                "В «Расписании» Timora появилась кнопка ✏️ (и «✏️ Изменить расписание» в меню бота): добавляйте пары, "
                "которых ещё нет на сайте вуза, — их увидит вся группа, с подписью «добавил староста».")
    if card["badge"] == "gold":
        return (f"🟡 <b>Вы — {ROLE_TITLE.get(card['role'], 'староста')} группы {html.escape(card['group'])}</b>\n"
                "В меню бота откройте «📋 Кабинет старосты», чтобы разобрать заявки одногруппников. "
                "Список группы и журнал посещаемости доступны в Timora.")
    return (f"🔵 <b>Вы подтверждены как студент группы {html.escape(card['group'])}</b>\n"
            "В профиле Timora появилась синяя галочка. Когда староста включит журнал, "
            "на главной появится кнопка «Отметиться».")


def rejected_text(card: dict[str, Any], starosta: bool = False) -> str:
    what = "на роль старосты" if starosta else f"в группу {html.escape(card['group'])}"
    reason = f"\nПричина: {html.escape(card['note'])}" if card.get("note") else ""
    return f"❌ Заявка {what} не подтверждена.{reason}\nИсправить данные и отправить снова можно в профиле Timora."


# ── Кнопки старосты в Telegram ──────────────────────────────────────────────

def _actor_id_by_telegram(tg_user_id: int) -> Optional[str]:
    profile = users.profile({"tg_user_id": int(tg_user_id)})
    return profile["id"] if profile and profile.get("id") else None


async def handle_callback(callback: dict[str, Any]) -> bool:
    """role_ok:<id> / role_no:<id> — решение старосты по заявке одногруппника."""
    data = callback.get("data") or ""
    if not data.startswith(("role_ok:", "role_no:")):
        return False
    approve = data.startswith("role_ok:")
    target_id = data.split(":", 1)[1]
    user = callback.get("from") or {}
    chat_id = ((callback.get("message") or {}).get("chat") or {}).get("id")
    callback_id = callback.get("id", "")
    actor_id = await asyncio.to_thread(_actor_id_by_telegram, int(user.get("id") or 0))
    if not actor_id:
        await telegram_link.answer_callback(callback_id, "Откройте Timora, чтобы подтверждать заявки")
        return True
    try:
        card = await asyncio.to_thread(roles.decide_student, target_id, approve, f"user:{actor_id}", actor_id)
    except roles.RoleError as error:
        await telegram_link.answer_callback(callback_id, str(error)[:190])
        return True
    await telegram_link.answer_callback(callback_id, "Подтверждено" if approve else "Отклонено")
    if chat_id:
        await telegram_link.send_message(
            chat_id, f"{'✅' if approve else '❌'} {html.escape(card['fullName'])} — "
                     f"{'подтверждён в группе ' + html.escape(card['group']) if approve else 'заявка отклонена'}.")
    await notify(target_id, approved_text(card) if approve else rejected_text(card), menu=approve)
    return True
