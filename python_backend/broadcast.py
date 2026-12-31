"""
Рассылка сообщений от администратора (13.10.2026): команда ./rasilka в Telegram-боте.

  ./rasilka 1032          — одному человеку (номер из профиля, @username, id в Telegram или «vk123»);
  ./rasilka 1032 1040     — нескольким (до 50);
  ./rasilka all           — всем, кто привязал Telegram или ВКонтакте.
  ./rasilka вузы СибГУТИ, НГТУ [tg|vk|both] — по вузам из профиля.

Дальше бот просит прислать сообщение: текст, а если нужна картинка — фото с подписью (подпись станет текстом).
Перед отправкой — предпросмотр и счётчик получателей, отправка только по кнопке «Отправить».

Куда уходит: адресату по номеру — во все его мессенджеры; «всем» — в Telegram, а тем, у кого его нет, — во
ВКонтакте (чтобы человек с обоими не получил одно и то же дважды). Заблокировавшие бота пропускаются, в отчёте они
отдельной строкой. Текст отправляется как есть, без разметки (символы < и > безопасны). Каждая рассылка пишется в
журнал аудита: кто, скольким, длина текста — сам текст не сохраняется.
"""

from __future__ import annotations

import asyncio
import html
import json
import logging
import re
from dataclasses import dataclass, field
from typing import Any, Optional

import httpx

import audit
import institutions
import roles
import telegram_link
import users
import vk_link

log = logging.getLogger("native-api.broadcast")

MAX_TEXT = 3900                # лимит Telegram — 4096 знаков на сообщение
MAX_CAPTION = 1024             # подпись под фото; длиннее — текст уходит вторым сообщением
MAX_TARGETS = 50
PAUSE_TG = 0.05                # ≈20 сообщений в секунду: ниже лимита Telegram (30/с)
PAUSE_VK = 0.06
ALL_WORDS = {"all", "все", "всем", "everyone"}
PLATFORM_WORDS = {"tg": "telegram", "telegram": "telegram", "vk": "vk", "both": "both", "оба": "both"}
UNIVERSITY_PREFIX = re.compile(r"^(?:вуз(?:ы)?|uni)(?:\s*:\s*|\s+|$)", re.IGNORECASE)
BOLD_SPAN = re.compile(r"\*\*([^*\n]+)\*\*")

_TG_BLOCKED = ("blocked by the user", "user is deactivated", "chat not found", "bot can't initiate",
               "bot was kicked")
_VK_BLOCKED = ("without permission", "privacy", "can't send messages", "user is blocked", "deactivated")


@dataclass
class Recipients:
    telegram: list[int] = field(default_factory=list)
    vk: list[int] = field(default_factory=list)
    unknown: list[str] = field(default_factory=list)
    everyone: bool = False
    platform: str = ""
    institutions: tuple[str, ...] = ()
    vk_fallback: dict[int, int] = field(default_factory=dict)

    @property
    def total(self) -> int:
        return len(self.telegram) + len(self.vk)


def is_all(text: str) -> bool:
    return split_platform(text)[0].lower() in ALL_WORDS


def is_university_target(text: str) -> bool:
    return bool(UNIVERSITY_PREFIX.match(text.strip()))


def university_targets(text: str) -> tuple[tuple[str, ...], list[str]]:
    names = {label.casefold().replace("ё", "е"): item["id"]
             for item in institutions.public_list() for label in (item["id"], item["short"], item["name"])}
    selected, unknown = [], []
    for name in re.split(r"[,;]", text):
        label = " ".join(name.split())
        if not label:
            continue
        ident = names.get(label.casefold().replace("ё", "е"))
        if ident is None:
            unknown.append(label)
        elif ident not in selected:
            selected.append(ident)
    return tuple(selected), unknown


def split_platform(text: str) -> tuple[str, str]:
    target = (text or "").strip()
    parts = target.rsplit(maxsplit=1)
    if len(parts) == 2 and parts[1].casefold() in PLATFORM_WORDS:
        return parts[0], PLATFORM_WORDS[parts[1].casefold()]
    return target, ""


def parse_targets(text: str) -> list[str]:
    """«1032, @ivan vk55» → ['1032', '@ivan', 'vk55']."""
    target, _ = split_platform(text)
    parts = target.replace(",", " ").replace(";", " ").split()
    return list(dict.fromkeys(parts))[:MAX_TARGETS + 1]


def _all_users(platform: str = "", universities: tuple[str, ...] = (), *, strict: bool = False) -> Recipients:
    found = Recipients(everyone=not universities, platform=platform, institutions=universities)
    connection = users._connection()
    if not connection:
        if strict:
            raise RuntimeError("База получателей недоступна.")
        return found
    try:
        if universities:
            if not connection.execute("SELECT 1 FROM sqlite_master WHERE name='profile_extras'").fetchone():
                if strict:
                    raise RuntimeError("Таблица профилей недоступна.")
                return found
            placeholders = ",".join("?" for _ in universities)
            rows = connection.execute(
                "SELECT u.tg_user_id, u.vk_user_id FROM users u JOIN profile_extras p ON p.user_id=u.id "
                f"WHERE p.institution IN ({placeholders}) AND (u.tg_user_id IS NOT NULL OR u.vk_user_id IS NOT NULL)",
                universities).fetchall()
        else:
            rows = connection.execute(
                "SELECT tg_user_id, vk_user_id FROM users WHERE tg_user_id IS NOT NULL OR vk_user_id IS NOT NULL").fetchall()
    finally:
        connection.close()
    seen_tg, seen_vk = set(), set()
    for row in rows:
        tg, vk = row["tg_user_id"], row["vk_user_id"]
        if platform != "vk" and tg and int(tg) not in seen_tg:
            seen_tg.add(int(tg)); found.telegram.append(int(tg))
        if platform != "telegram" and (platform or not tg) and vk and int(vk) not in seen_vk:
            seen_vk.add(int(vk)); found.vk.append(int(vk))
        if universities and not platform and tg and vk:
            found.vk_fallback[int(tg)] = int(vk)
    found.vk_fallback = {tg: vk for tg, vk in found.vk_fallback.items() if vk not in seen_vk}
    return found


def _by_refs(refs: list[str]) -> Recipients:
    found = Recipients()
    seen_tg, seen_vk = set(), set()
    for ref in refs:
        user_id = roles.resolve(ref)
        profile = users.profile_by_id(user_id) if user_id else None
        if not profile or not (profile.get("telegramId") or profile.get("vkId")):
            found.unknown.append(ref)
            continue
        if profile.get("telegramId") and int(profile["telegramId"]) not in seen_tg:
            seen_tg.add(int(profile["telegramId"])); found.telegram.append(int(profile["telegramId"]))
        if profile.get("vkId") and int(profile["vkId"]) not in seen_vk:
            seen_vk.add(int(profile["vkId"])); found.vk.append(int(profile["vkId"]))
    return found


def resolve(target: str, *, strict: bool = False) -> Recipients:
    """Кому писать. «all» — всем; иначе список номеров и имён (профиль без Telegram и ВК — «не найден»)."""
    scope, platform = split_platform(target)
    if is_university_target(scope):
        selected, unknown = university_targets(UNIVERSITY_PREFIX.sub("", scope, count=1))
        if unknown or not selected:
            return Recipients(unknown=unknown or ["Укажите хотя бы один вуз"], platform=platform)
        return _all_users(platform, selected, strict=strict)
    if is_all(target):
        return _all_users(platform, strict=strict)
    result = _by_refs(parse_targets(target)[:MAX_TARGETS])
    result.platform = platform
    if platform == "telegram":
        result.vk.clear()
    if platform == "vk":
        result.telegram.clear()
    return result


def clean_text(text: str) -> str:
    return "\n".join(line.rstrip() for line in (text or "").replace("\r\n", "\n").strip().split("\n"))[:MAX_TEXT].strip()


def _blocked(error: Optional[str], markers: tuple[str, ...]) -> bool:
    return any(marker in (error or "").lower() for marker in markers)


async def _tg_send(chat_id: int, text: str, photo: str, *, bold: bool = False) -> tuple[bool, bool]:
    """(доставлено, писать запрещено)."""
    body = html.escape(text)
    if bold:
        body = BOLD_SPAN.sub(r"<b>\1</b>", body)
    if photo:
        caption = body if text and len(text) <= MAX_CAPTION else ""
        result, error = await telegram_link._call_raw("sendPhoto", {"chat_id": chat_id, "photo": photo, "caption": caption,
                                                                    "parse_mode": "HTML"})
        if result is None:
            return False, _blocked(error, _TG_BLOCKED)
        if not text or caption:
            return True, False
    result, error = await _tg_text_result(chat_id, body)
    return result is not None, result is None and _blocked(error, _TG_BLOCKED)


async def _tg_text_result(chat_id: int, body: str):
    return await telegram_link._call_raw("sendMessage", {
        "chat_id": chat_id, "text": body, "parse_mode": "HTML", "disable_web_page_preview": True,
    })


def _send_status(result: Any, error: Optional[str], channel: str) -> str:
    if result is not None:
        return "sent"
    if _blocked(error, _TG_BLOCKED if channel == "telegram" else _VK_BLOCKED):
        return "blocked"
    message = (error or "").casefold()
    if message.startswith(("too many requests", "flood control", "telegram rate limit")):
        return "retry"
    if not message or "temporarily unavailable" in message or "временно недоступен" in message:
        return "uncertain"
    return "failed"


async def scheduled_status(channel: str, recipient: int, text: str, *, random_id: int = 0) -> str:
    if channel == "telegram":
        body = BOLD_SPAN.sub(r"<b>\1</b>", html.escape(text))
        result, error = await _tg_text_result(recipient, body)
    else:
        result, error = await _vk_send_result(recipient, BOLD_SPAN.sub(r"\1", text), "", random_id)
    return _send_status(result, error, channel)


async def _vk_send_result(peer_id: int, text: str, attachment: str, random_id: int):
    params: dict[str, Any] = {"peer_id": peer_id, "message": text, "random_id": random_id, "dont_parse_links": 1,
                              "disable_mentions": 1}
    if attachment:
        params["attachment"] = attachment
    return await vk_link.call("messages.send", params, token=vk_link.group_token())


async def _vk_send(peer_id: int, text: str, attachment: str, *, random_id: int | None = None) -> tuple[bool, bool]:
    if random_id is None:
        random_id = int(asyncio.get_running_loop().time() * 1000) % 2_000_000_000 + peer_id % 1000
    result, error = await _vk_send_result(peer_id, text, attachment, random_id)
    return result is not None, result is None and _blocked(error, _VK_BLOCKED)


async def download_telegram_photo(file_id: str) -> bytes:
    info, error = await telegram_link._call_raw("getFile", {"file_id": file_id})
    path = (info or {}).get("file_path")
    if not path:
        raise RuntimeError(error or "Telegram не отдал файл")
    response = await telegram_link.http_client().get(f"{telegram_link.TELEGRAM_API}/file/bot{telegram_link.token()}/{path}", timeout=30)
    if response.status_code != 200:
        raise RuntimeError("не удалось скачать картинку из Telegram")
    return response.content


async def vk_attachment(data: bytes, peer_id: int) -> str:
    """Картинка для сообщений сообщества ВК: загрузка на их сервер, один раз на всю рассылку. Пусто — не вышло."""
    token = vk_link.group_token()
    server, error = await vk_link.call("photos.getMessagesUploadServer", {"peer_id": peer_id}, token=token)
    if not server or not server.get("upload_url"):
        log.info("broadcast: vk upload server unavailable (%s)", error)
        return ""
    try:
        async with httpx.AsyncClient(timeout=30) as client:
            uploaded = (await client.post(server["upload_url"], files={"photo": ("image.jpg", data, "image/jpeg")})).json()
    except Exception as failure:
        log.info("broadcast: vk upload failed (%s)", type(failure).__name__)
        return ""
    saved, error = await vk_link.call("photos.saveMessagesPhoto", {"server": uploaded.get("server"), "photo": uploaded.get("photo"),
                                                                    "hash": uploaded.get("hash")}, token=token)
    if not saved:
        log.info("broadcast: vk save photo failed (%s)", error)
        return ""
    item = saved[0]
    return f"photo{item['owner_id']}_{item['id']}"


async def deliver(recipients: Recipients, text: str, photo: str = "") -> dict[str, int]:
    """Отправка с паузами. photo — file_id фото в Telegram. Возвращает счётчики по каждому мессенджеру."""
    report = {"tg_sent": 0, "tg_failed": 0, "tg_blocked": 0, "vk_sent": 0, "vk_failed": 0, "vk_blocked": 0, "vk_photo_missing": 0}
    vk_recipients = dict.fromkeys(recipients.vk)
    fallback = set()
    for chat_id in recipients.telegram:
        ok, blocked = await _tg_send(chat_id, text, photo)
        report["tg_sent" if ok else "tg_blocked" if blocked else "tg_failed"] += 1
        if blocked and chat_id in recipients.vk_fallback:
            peer_id = recipients.vk_fallback[chat_id]
            vk_recipients[peer_id] = None
            fallback.add(peer_id)
        await asyncio.sleep(PAUSE_TG)
    if vk_recipients:
        attachment = ""
        if photo:
            try:
                attachment = await vk_attachment(await download_telegram_photo(photo), next(iter(vk_recipients)))
            except Exception as failure:
                log.info("broadcast: photo for vk failed (%s)", type(failure).__name__)
            if not attachment:
                report["vk_photo_missing"] = 1            # текст дойдёт, картинки у ВК не будет — скажем в отчёте
        for peer_id in vk_recipients:
            ok, blocked = await _vk_send(peer_id, text, attachment)
            report["vk_sent" if ok else "vk_blocked" if blocked else "vk_failed"] += 1
            await asyncio.sleep(PAUSE_VK)
    if fallback:
        report["vk_fallback"] = len(fallback)
    return report


def audit_entry(admin_id: int, recipients: Recipients, text: str, photo: str) -> None:
    audit.record("admin_broadcast", None, {"admin": admin_id, "everyone": recipients.everyone, "telegram": len(recipients.telegram),
                                           "vk": len(recipients.vk), "institutions": list(recipients.institutions),
                                           "text_length": len(text), "photo": bool(photo)})


def report_text(report: dict[str, int], recipients: Recipients) -> str:
    sent = report["tg_sent"] + report["vk_sent"]
    lines = [f"✅ Доставлено: <b>{sent}</b> из {recipients.total} (Telegram {report['tg_sent']}, ВКонтакте {report['vk_sent']})."]
    blocked = report["tg_blocked"] + report["vk_blocked"] - report.get("vk_fallback", 0)
    failed = report["tg_failed"] + report["vk_failed"]
    if blocked:
        lines.append(f"Не доставлено — запретили сообщения от бота: {blocked}.")
    if failed:
        lines.append(f"Не доставлено из-за ошибки: {failed}.")
    if report["vk_photo_missing"]:
        lines.append("⚠️ Картинку во ВКонтакте загрузить не вышло — туда ушёл только текст.")
    return "\n".join(lines)
