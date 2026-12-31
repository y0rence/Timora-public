"""Маршруты мини-приложения Telegram и ВК."""

from __future__ import annotations

from collections import OrderedDict
import logging
from contextvars import ContextVar
from typing import Any, Callable, Literal, Optional
from urllib.parse import parse_qsl

from fastapi import APIRouter, Depends, Header, HTTPException, Request
from fastapi.responses import FileResponse, JSONResponse, StreamingResponse
from starlette.concurrency import run_in_threadpool
from pydantic import BaseModel, Field
from input_rules import Email, InitData, Login, Password, PersonName

import telegram_link
import users
import vk_link
import eios_moodle
import group_chats
import institutions
import attendance
import notes
import study_sheets
import friends
import retake_reminders
import group_lessons
import profile_sync
import promo_banners
import roles
import schedule_digest
import bot_keyboard
import schedule_changes
import teachers as teacher_checks
import teacher_bot
import developer_api
import translate
import bot_i18n
import usage_stats

log = logging.getLogger("native-api.mini")

# ATH-5-01. Подписанные параметры запуска живут ограниченное время (telegram_link.INIT_DATA_MAX_AGE,
# vk_link.LAUNCH_MAX_AGE — час). Действия над данными других людей требуют более свежей подписи
# (INIT_DATA_STRICT_MAX_AGE — 10 минут): пути перечислены здесь, зависимость launch_freshness запоминает
# это для запроса, а проверяет единственный вход _user — мимо него ни один личный маршрут не проходит.
STRICT_LAUNCH_PATHS = frozenset({
    "/api/mini/roles/apply", "/api/mini/roles/decide", "/api/mini/roles/invite", "/api/mini/roles/settings",
    "/api/mini/roles/revoke", "/api/mini/roles/approve_roster",
    "/api/mini/teacher/verify", "/api/mini/teacher/invite", "/api/mini/teacher/answer", "/api/mini/teacher/revoke",
    "/api/mini/connect/decide", "/api/mini/certificates/order", "/api/mini/ads", "/api/mini/chats/invite",
    "/api/mini/sheets/group/add", "/api/mini/sheets/group/remove",
    "/api/mini/textbooks/upload", "/api/mini/textbooks/remove",
    # Запись журнала посещаемости (чтение журнала — обычное окно).
    "/api/mini/att/mark", "/api/mini/att/column", "/api/mini/att/points", "/api/mini/att/deputy",
    "/api/mini/att/settings", "/api/mini/att/roster/preview", "/api/mini/att/roster/save",
    "/api/mini/att/roster/student", "/api/mini/att/checkin", "/api/mini/att/code",
})
LAUNCH_EXPIRED_CODE = "init_data_expired"
STRICT_LAUNCH: ContextVar[bool] = ContextVar("timora_mini_strict_launch", default=False)


def strict_launch(path: str) -> bool:
    """Нужна ли этому пути особенно свежая подпись запуска."""
    return path.rstrip("/") in STRICT_LAUNCH_PATHS


class LaunchExpired(HTTPException):
    """Подпись запуска верна, но устарела: 401 с устойчивым кодом, по которому клиент перезагружает страницу."""

    def __init__(self) -> None:
        super().__init__(status_code=401, detail="init data expired")


async def launch_expired_answer(_request: Request, error: LaunchExpired) -> JSONResponse:
    return JSONResponse({"detail": error.detail, "code": LAUNCH_EXPIRED_CODE}, status_code=401)


def remember_launch_window(path: str) -> None:
    """Строгое окно подписи — только для путей из STRICT_LAUNCH_PATHS, для остальных — обычное."""
    STRICT_LAUNCH.set(strict_launch(path))


async def launch_freshness(request: Request) -> None:
    """Зависимость маршрутов мини-аппа: запоминает окно подписи до вызова обработчика.

    Именно async: синхронная зависимость исполняется в потоке со своей копией контекста,
    и STRICT_LAUNCH не дошла бы до обработчика.
    """
    remember_launch_window(request.url.path)


router = APIRouter(prefix="/api/mini", tags=["mini-app"], dependencies=[Depends(launch_freshness)])

# Заполняется из native_api при старте: переиспользуем уже готовую логику расписания.
HOOKS: dict[str, Callable] = {}

# Общедоступные данные вуза (списки, расписание, экзамены) не зависят от того, кто спрашивает.
# Они отвечают и без подписи мессенджера: если проверка подписи сломается (как было с ключом
# ВКонтакте), студент всё равно увидит группы и расписание. Лимиты по IP остаются.
PUBLIC_PATHS = frozenset({
    "/api/mini/institutions", "/api/mini/groups", "/api/mini/retakes",
    "/api/mini/schedule", "/api/mini/schedule/range", "/api/mini/exams",
    "/api/mini/teachers", "/api/mini/teacher-schedule",
    # Перевод названий предметов на язык интерфейса (translate.py): открытые данные, лимиты по адресу.
    "/api/mini/translate",
    # Отчёт об ошибке мини-аппа (client_errors.py): должен доходить и тогда, когда сломалась сама подпись.
    "/api/mini/diag",
})


# Приложение iOS вызывает те же обработчики посещаемости и заметок через мост app_bridge.py:
# вместо подписи мессенджера там уже проверен токен устройства и известен профиль владельца.
APP_PROFILE: ContextVar[str] = ContextVar("timora_app_profile", default="")


def _launch_window(strict_max_age: int) -> Optional[int]:
    """Окно подписи для текущего запроса: None — обычное, короче — для чувствительного пути."""
    return strict_max_age if STRICT_LAUNCH.get() else None


def _launch_refusal(status: str, invalid_detail: str) -> HTTPException:
    if status == "expired":
        return LaunchExpired()
    return HTTPException(status_code=401, detail=invalid_detail)


def _user(init_data: str) -> dict[str, Any]:
    """Пускает и Telegram, и ВКонтакте: подпись проверяется у обоих.

    Telegram присылает `initData`, VK — строку launch-параметров с `sign`.
    Формат определяется по наличию `vk_user_id`. Вызов из приложения (мост) — платформа «app».
    Подпись верна, но устарела — LaunchExpired (401 «init data expired»): клиент перезагружает страницу.
    """
    profile_id = APP_PROFILE.get()
    if profile_id:
        return {"platform": "app", "id": 0, "profileId": profile_id}
    if not init_data:
        raise HTTPException(status_code=401, detail="missing init data")

    if "vk_user_id" in dict(parse_qsl(init_data)):
        vk_user, status = vk_link.check_launch_params(init_data, _launch_window(vk_link.LAUNCH_STRICT_MAX_AGE))
        if not vk_user:
            raise _launch_refusal(status, "invalid vk launch params")
        return {"platform": "vk", "id": vk_user["id"]}

    user, status = telegram_link.check_init_data(init_data, _launch_window(telegram_link.INIT_DATA_STRICT_MAX_AGE))
    if not user:
        raise _launch_refusal(status, "invalid init data")
    return {"platform": "telegram", **user}


def _public_profile(shared: dict[str, Any]) -> dict[str, Any]:
    """Профиль без секретов — то, что можно отдать в браузер."""
    return {
        "firstName": shared.get("firstName", ""),
        "lastName": shared.get("lastName", ""),
        "email": shared.get("email", ""),
        "group": shared.get("group", ""),
        "hasAvatar": shared.get("hasAvatar", False),
    }


def _roles_info(user_id: str) -> dict[str, Any]:
    """Посещаемость: номер в профиле, галочка и заявка. Сбой базы не ломает открытие мини-аппа."""
    if not user_id:
        return {}
    try:
        return {**roles.state(user_id), "supportUrl": _support_url()}
    except roles.RoleError:
        return {}


# ── Личные заметки к парам ──────────────────────────────────────────────────

class NotesPayload(BaseModel):
    initData: InitData
    institution: str = Field("", max_length=40)
    group: str = Field("", max_length=60)
    withGroup: bool = False              # «Заметки старосты» включены — отдать и их


class NoteSavePayload(NotesPayload):
    id: int = 0                          # 0 — новая заметка
    date: str = Field(max_length=10)
    start: str = Field(max_length=5)
    name: str = Field(max_length=200)
    type: str = Field("", max_length=100)
    text: str = Field(max_length=2000)   # точный предел (500 знаков) — в notes.clean_text
    shared: bool = False                 # заметка старосты для всей группы


class NoteDeletePayload(BaseModel):
    initData: InitData
    id: int
    shared: bool = False
    institution: str = Field("", max_length=40)
    group: str = Field("", max_length=60)


def _group_access(user_id: str, institution: str, group: str) -> tuple[str, bool]:
    """Группа для заметок старосты и может ли человек в неё писать.

    Читать — подтверждённым студентам этой группы, писать — старосте и заместителям.
    Возвращает («», False), если человек в этой группе не подтверждён.
    """
    if institution.strip() != roles.INSTITUTION or not group.strip():
        return "", False
    try:
        card = roles.card(user_id)
    except roles.RoleError:
        return "", False
    wanted = roles.norm_group(group)
    if not card or not card["verified"] or card["blocked"] or card["group"] != wanted:
        return "", False
    return wanted, card["role"] in roles.LEADERS


def _author_name(user_id: str) -> str:
    card = roles.card(user_id) or {}
    title = "Староста" if card.get("role") == "starosta" else "Зам. старосты"
    short = " ".join(part for part in (card.get("lastName", ""), (card.get("firstName") or "")[:1] + ".") if part.strip("."))
    return f"{title} · {short}" if short else title


def _note_error(error: Exception) -> HTTPException:
    return HTTPException(status_code=400, detail=str(error))


# ── Свои Google-таблицы в «Учёбе» (study_sheets.py) ─────────────────────────

class SheetsPayload(BaseModel):
    initData: InitData
    institution: str = Field("", max_length=40)   # вуз и группа нужны, чтобы показать таблицы группы от старосты
    group: str = Field("", max_length=60)


class SheetAddPayload(SheetsPayload):
    url: str = Field(max_length=500)
    title: str = Field("", max_length=120)
    match: str = Field("", max_length=120)       # своё ФИО для поиска строки, если в таблице оно записано иначе


class SheetIdPayload(SheetsPayload):
    id: str = Field(max_length=32)
    force: bool = False                           # «Обновить» — мимо пятиминутного кэша
    gid: str = Field("", max_length=12)           # лист таблицы; пусто — лист из ссылки


class SheetUpdatePayload(SheetIdPayload):
    title: str = Field("", max_length=120)
    match: str = Field("", max_length=120)


@router.post("/sheets/list")
async def sheets_list(payload: SheetsPayload) -> dict[str, Any]:
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    try:
        return {"sheets": await run_in_threadpool(study_sheets.list_sheets, user_id, payload.institution, payload.group)}
    except study_sheets.SheetError as error:
        raise HTTPException(status_code=400, detail=str(error))


@router.post("/sheets/add")
async def sheets_add(payload: SheetAddPayload) -> dict[str, Any]:
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    try:
        return {"sheet": await run_in_threadpool(study_sheets.add_sheet, user_id, payload.url, payload.title, payload.match)}
    except study_sheets.SheetError as error:
        raise HTTPException(status_code=400, detail=str(error))


@router.post("/sheets/update")
async def sheets_update(payload: SheetUpdatePayload) -> dict[str, Any]:
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    try:
        await run_in_threadpool(study_sheets.update_sheet, user_id, payload.id, payload.title, payload.match,
                                  payload.institution, payload.group)
    except study_sheets.SheetError as error:
        raise HTTPException(status_code=400, detail=str(error))
    return {"ok": True}


@router.post("/sheets/remove")
async def sheets_remove(payload: SheetIdPayload) -> dict[str, Any]:
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    try:
        await run_in_threadpool(study_sheets.remove_sheet, user_id, payload.id, payload.institution, payload.group)
    except study_sheets.SheetError as error:
        raise HTTPException(status_code=404, detail=str(error)) from None
    return {"ok": True}


@router.post("/sheets/view")
async def sheets_view(payload: SheetIdPayload) -> dict[str, Any]:
    """Вся таблица: заголовки, строки и номера строк с ФИО владельца (по профилю или своему ФИО)."""
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    profile = await run_in_threadpool(users.profile_by_id, user_id, False) or {}
    try:
        return await study_sheets.view(user_id, payload.id, profile, payload.force, payload.gid,
                                       payload.institution, payload.group)
    except study_sheets.SheetError as error:
        raise HTTPException(status_code=400, detail=str(error))


class GroupSheetAddPayload(SheetsPayload):
    url: str = Field(max_length=500)
    title: str = Field("", max_length=120)


@router.post("/sheets/group/list")
async def group_sheets_list(payload: SheetsPayload) -> dict[str, Any]:
    """Таблицы, которые староста добавил группе. Видно только старосте и заместителю."""
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    institution, group, _ = await run_in_threadpool(_lessons_access, user_id, payload.institution, payload.group)
    if not group:
        return {"items": [], "canEdit": False}
    return {"items": await run_in_threadpool(study_sheets.list_group_sheets, institution, group), "canEdit": True}


@router.post("/sheets/group/add")
async def group_sheets_add(payload: GroupSheetAddPayload) -> dict[str, Any]:
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    institution, group, _ = await run_in_threadpool(_leader_group, user_id, payload.institution, payload.group)
    try:
        return {"sheet": await run_in_threadpool(study_sheets.add_group_sheet, user_id, institution, group,
                                                 payload.url, payload.title)}
    except study_sheets.SheetError as error:
        raise HTTPException(status_code=400, detail=str(error))


@router.post("/sheets/group/remove")
async def group_sheets_remove(payload: SheetIdPayload) -> dict[str, Any]:
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    institution, group, _ = await run_in_threadpool(_leader_group, user_id, payload.institution, payload.group)
    if not await run_in_threadpool(study_sheets.remove_group_sheet, institution, group, payload.id):
        raise HTTPException(status_code=404, detail="Таблица не найдена — возможно, её уже убрали.")
    return {"ok": True}


# ── Друзья (friends.py): по ID — с подтверждением друга, вручную — только в приложении ──

class FriendsPayload(BaseModel):
    initData: InitData


class FriendNumberPayload(FriendsPayload):
    number: int = Field(ge=1, le=99_999_999)


class FriendAnswerPayload(FriendNumberPayload):
    accept: bool


def _friend_error(error: friends.FriendError) -> HTTPException:
    return HTTPException(status_code=400, detail=str(error))


@router.post("/friends/list")
async def friends_list(payload: FriendsPayload) -> dict[str, Any]:
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    try:
        return await run_in_threadpool(friends.list_for, user_id)
    except friends.FriendError as error:
        raise _friend_error(error)


@router.post("/friends/request")
async def friends_request(payload: FriendNumberPayload) -> dict[str, Any]:
    """Запрос в друзья по ID. Получателю — сообщение в бот (если он подключён), ответ — в «Друзьях»."""
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    try:
        result = await run_in_threadpool(friends.request, user_id, payload.number)
    except friends.FriendError as error:
        raise _friend_error(error)
    target = result.pop("target", "")
    if target:
        me = await run_in_threadpool(users.profile_by_id, user_id, False) or {}
        name = " ".join(x for x in (me.get("firstName"), me.get("lastName")) if x) or "Студент"
        number = await run_in_threadpool(roles.number_for, user_id)
        _spawn(teacher_bot.notify(target, f"👋 {name} (ID {number}) хочет добавить вас в друзья в Timora — "
                                          "тогда вы будете видеть пары друг друга. Ответить можно в приложении: «Друзья»."))
    return result


@router.post("/friends/answer")
async def friends_answer(payload: FriendAnswerPayload) -> dict[str, Any]:
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    try:
        return await run_in_threadpool(friends.answer, user_id, payload.number, payload.accept)
    except friends.FriendError as error:
        raise _friend_error(error)


@router.post("/friends/remove")
async def friends_remove(payload: FriendNumberPayload) -> dict[str, Any]:
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    try:
        return await run_in_threadpool(friends.remove, user_id, payload.number)
    except friends.FriendError as error:
        raise _friend_error(error)


@router.post("/friends/avatar")
async def friends_avatar(payload: FriendNumberPayload) -> dict[str, Any]:
    """Фото друга (base64) — только при принятой дружбе."""
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    try:
        return {"avatar": await run_in_threadpool(friends.avatar, user_id, payload.number)}
    except friends.FriendError as error:
        raise _friend_error(error)


@router.post("/notes/list")
async def notes_list(payload: NotesPayload) -> dict[str, Any]:
    """Заметки владельца к парам его группы. Чужие заметки получить нельзя: id берётся из подписи."""
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    try:
        items = await run_in_threadpool(notes.list_notes, user_id, payload.institution.strip(), payload.group.strip())
    except notes.NoteError as error:
        raise _note_error(error)
    if not payload.withGroup:
        return {"notes": items}
    group, can_share = await run_in_threadpool(_group_access, user_id, payload.institution, payload.group)
    shared: list[dict[str, Any]] = []
    if group:
        try:
            shared = await run_in_threadpool(notes.list_group_notes, roles.INSTITUTION, group)
        except notes.NoteError:
            shared = []                  # личные заметки важнее — не роняем весь ответ
    return {"notes": items, "groupNotes": shared, "canShare": can_share, "groupMember": bool(group)}


@router.post("/notes/save")
async def notes_save(payload: NoteSavePayload) -> dict[str, Any]:
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    try:
        if payload.shared:
            group, can_share = await run_in_threadpool(_group_access, user_id, payload.institution, payload.group)
            if not can_share:
                raise HTTPException(status_code=403, detail="Заметки для группы пишут староста и заместители.")
            author = await run_in_threadpool(_author_name, user_id)
            note = await run_in_threadpool(notes.save_group_note, user_id, author, roles.INSTITUTION, group,
                                           payload.date, payload.start, payload.name, payload.type, payload.text,
                                           payload.id)
        else:
            note = await run_in_threadpool(notes.save, user_id, payload.institution, payload.group, payload.date,
                                           payload.start, payload.name, payload.type, payload.text, payload.id)
    except notes.NoteError as error:
        raise _note_error(error)
    return {"note": note}


@router.post("/notes/delete")
async def notes_delete(payload: NoteDeletePayload) -> dict[str, Any]:
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    try:
        if payload.shared:
            group, can_share = await run_in_threadpool(_group_access, user_id, payload.institution, payload.group)
            if not can_share:
                raise HTTPException(status_code=403, detail="Заметки группы удаляют староста и заместители.")
            deleted = await run_in_threadpool(notes.delete_group_note, roles.INSTITUTION, group, payload.id)
        else:
            deleted = await run_in_threadpool(notes.delete, user_id, payload.id)
    except notes.NoteError as error:
        raise _note_error(error)
    if not deleted:
        raise HTTPException(status_code=404, detail="Заметка не найдена — возможно, её уже удалили.")
    return {"ok": True}


# ── Пары, добавленные старостой ─────────────────────────────────────────────

class LessonsPayload(BaseModel):
    initData: InitData
    institution: str = Field("", max_length=40)
    group: str = Field("", max_length=60)


class LessonSavePayload(LessonsPayload):
    id: int = 0                                  # 0 — новая пара
    name: str = Field(max_length=300)            # точные пределы — в group_lessons.clean_entry (понятные ошибки)
    type: str = Field("", max_length=300)
    teacher: str = Field("", max_length=300)
    room: str = Field("", max_length=300)
    start: str = Field(max_length=5)
    end: str = Field(max_length=5)
    repeat: str = Field("once", max_length=12)
    date: str = Field(max_length=10)             # дата первой пары, ГГГГ-ММ-ДД
    until: str = Field("", max_length=10)        # повторять до (включительно)


class LessonDeletePayload(LessonsPayload):
    id: int
    day: str = Field("", max_length=10)          # только этот день (у повторяющейся); пусто — пару целиком


def _lesson_error(error: Exception) -> HTTPException:
    return HTTPException(status_code=400, detail=str(error))


def _lessons_access(user_id: str, institution: str, group: str) -> tuple[str, str, str]:
    """(вуз, группа, роль), если человек — подтверждённый староста или заместитель этой группы этого вуза.
    Пары можно добавлять в любом вузе; староста вне СибГУТИ подтверждается администратором (roles.apply)."""
    try:
        card = roles.card(user_id)
    except roles.RoleError:
        return "", "", ""
    institution = (institution or "").strip().lower()
    wanted = roles.norm_group(group)
    if (not card or not card["verified"] or card["blocked"] or card["role"] not in roles.LEADERS or not wanted
            or card["institution"] != institution or card["group"] != wanted):
        return "", "", ""
    return institution, wanted, card["role"]


def _leader_group(user_id: str, institution: str, group: str) -> tuple[str, str, str]:
    found = _lessons_access(user_id, institution, group)
    if not found[0]:
        raise HTTPException(status_code=403, detail="Пары в расписание группы добавляют староста и заместитель.")
    return found


@router.post("/lessons/list")
async def lessons_list(payload: LessonsPayload) -> dict[str, Any]:
    """Пары, добавленные в расписание группы. Список — старосте и заместителям; остальным он ни к чему: пары видны в расписании."""
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    institution, group, _ = await run_in_threadpool(_lessons_access, user_id, payload.institution, payload.group)
    if not group:
        return {"items": [], "canEdit": False}
    try:
        items = await run_in_threadpool(group_lessons.list_entries, institution, group)
    except group_lessons.LessonError as error:
        raise _lesson_error(error)
    return {"items": items, "canEdit": True}


@router.post("/lessons/save")
async def lessons_save(payload: LessonSavePayload) -> dict[str, Any]:
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    institution, group, role = await run_in_threadpool(_leader_group, user_id, payload.institution, payload.group)
    try:
        item = await run_in_threadpool(group_lessons.save, user_id, role, institution, group,
                                       payload.model_dump(include={"name", "type", "teacher", "room", "start", "end",
                                                                    "repeat", "date", "until"}), payload.id)
    except group_lessons.LessonError as error:
        raise _lesson_error(error)
    return {"item": item}


@router.post("/lessons/delete")
async def lessons_delete(payload: LessonDeletePayload) -> dict[str, Any]:
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    institution, group, _ = await run_in_threadpool(_leader_group, user_id, payload.institution, payload.group)
    try:
        deleted = await run_in_threadpool(group_lessons.delete, institution, group, payload.id, payload.day)
    except group_lessons.LessonError as error:
        raise _lesson_error(error)
    if not deleted:
        raise HTTPException(status_code=404, detail="Пара не найдена — возможно, её уже убрали.")
    return {"ok": True}


def _sync_info(profile_id: str, telegram_photo: str = "") -> dict[str, Any]:
    """Синхронизируемое между приложением и мини-аппами. Фото из Telegram подтягивается фоном."""
    if telegram_photo and profile_id:
        _background(profile_sync.fetch_messenger_avatar(profile_id, "telegram", telegram_photo))
    return {"sync": profile_sync.public(profile_id), "connected": {"app": users.has_app(profile_id)}}


# ── Синхронизация: настройки и фото профиля ─────────────────────────────────

class SyncSettingsPayload(BaseModel):
    initData: InitData
    changes: dict[str, bool] = Field(default_factory=dict, max_length=10)
    at: float = 0


@router.post("/sync/settings")
async def sync_settings(payload: SyncSettingsPayload) -> dict[str, Any]:
    """Общие настройки: время изменения — с устройства, чтобы старое значение не затёрло новое."""
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    try:
        settings = await run_in_threadpool(profile_sync.set_settings, user_id, payload.changes, payload.at or None)
    except profile_sync.SyncError as error:
        raise HTTPException(status_code=400, detail=str(error))
    return {"settings": settings}


class SyncLanguagePayload(BaseModel):
    initData: InitData
    lang: Literal["", "ru", "en", "kk", "be", "hi", "zh"] = ""       # «» — как на телефоне
    system: Literal["", "ru", "en", "kk", "be", "hi", "zh"] = ""     # язык телефона: на нём говорит бот при пустом выборе
    at: float = 0


def apply_language_to_bots(profile_id: str, choice: str, system: str = "") -> None:
    """Язык аккаунта → язык сообщений ботов во всех привязанных мессенджерах. Выбор — «вручную», пустой — «как в
    аккаунте» (снимает ручной выбор, бот снова смотрит на язык телефона)."""
    found = users.profile_by_id(profile_id, False) or {}
    for platform, messenger_id in (("telegram", found.get("telegramId")), ("vk", found.get("vkId"))):
        if messenger_id:
            bot_i18n.remember(platform, messenger_id, choice or system or "ru", manual=bool(choice))


@router.post("/sync/language")
async def sync_language(payload: SyncLanguagePayload) -> dict[str, Any]:
    """Язык интерфейса — один на приложение, мини-аппы и ботов: последний выбор главнее."""
    profile_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    try:
        changed, result = await run_in_threadpool(profile_sync.set_language, profile_id, payload.lang, payload.at or None)
    except profile_sync.SyncError as error:
        raise HTTPException(status_code=400, detail=str(error))
    if changed:
        await run_in_threadpool(apply_language_to_bots, profile_id, payload.lang, payload.system)
    return {"language": result}


@router.post("/sync/avatar")
async def sync_avatar(payload: RolesPayload) -> dict[str, Any]:
    """Фото профиля (base64). Клиент хранит его по версии и спрашивает снова, только когда версия сменилась."""
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    return {"avatar": await run_in_threadpool(profile_sync.avatar_payload, user_id)}


class AvatarSourcePayload(BaseModel):
    initData: InitData
    url: str = Field(max_length=500)


@router.post("/sync/avatar/source")
async def sync_avatar_source(payload: AvatarSourcePayload) -> dict[str, Any]:
    """Фото из ВКонтакте: адрес даёт VK Bridge, сервер скачивает его сам — только с серверов ВК."""
    user = _user(payload.initData)
    if user["platform"] != "vk":
        raise HTTPException(status_code=400, detail="Только для ВКонтакте.")
    user_id = await run_in_threadpool(_profile_id, user)
    fetched = await profile_sync.fetch_messenger_avatar(user_id, "vk", payload.url)
    return {"ok": True, "updated": fetched, "version": profile_sync.public(user_id)["avatar"]["version"]}


def _support_url() -> str:
    import roles_bot

    return roles_bot.support_url()


def _eios_credentials(shared: dict[str, Any]) -> dict[str, Any]:
    """В сессии отдаём только логин и признак сохранённого пароля.

    Сам пароль остаётся на сервере: запрос оценок использует его из профиля.
    """
    return {
        "login": shared.get("eiosLogin", ""),
        "saved": bool(shared.get("hasEiosPassword")),
        **({"institution": shared["eiosInstitution"]} if shared.get("eiosInstitution") else {}),
    }


class SessionPayload(BaseModel):
    initData: InitData
    # Код привязки из iOS-приложения: если открыть мини-апп с ним, привязка завершится сразу.
    code: str = ""


@router.post("/session")
async def session(payload: SessionPayload) -> dict[str, Any]:
    """Открытие мини-аппа = подтверждение личности, поэтому привязку делаем сразу."""
    remember_loop()                 # тело ответа собирается в потоке, фоновые задачи уйдут в этот цикл
    user = _user(payload.initData)
    code = payload.code.strip()

    if user["platform"] == "vk":
        user_id = int(user["id"])
        device_id = None
        if code:
            if not vk_link._code_attempt_ok(user_id):
                raise HTTPException(status_code=429, detail="Слишком много попыток привязки. Попробуйте через час.")
            pending = await run_in_threadpool(vk_link.consume_code, code, user_id, allow_replay=True)
            if not pending:
                raise HTTPException(status_code=400, detail="Код привязки истёк или не найден. Запросите новый в приложении.")
            device_id = pending.get("device_id")
            link = vk_link._state_payload(pending, None)
        else:
            link = await vk_link.link_from_mini_app(user_id, check_subscription=False)
        maintenance = ((await run_in_threadpool(HOOKS["status"])) or {}).get("maintenance")
        # Остальное — десяток запросов к базе подряд. В async-обработчике они держали бы весь цикл событий,
        # и расписание, которое мини-апп просит в тот же момент, ждало бы очереди.
        return await run_in_threadpool(_vk_session_payload, user_id, link, device_id, maintenance)

    device_id = None
    if code:
        if not telegram_link._code_attempt_ok(int(user["id"])):
            raise HTTPException(status_code=429, detail="Слишком много попыток привязки. Попробуйте через час.")
        pending = await run_in_threadpool(telegram_link.consume_code, code, mini_user_id=int(user["id"]),
                                          mini_username=user.get("username") or "")
        if not pending:
            raise HTTPException(status_code=400, detail="Код привязки истёк или не найден. Запросите новый в приложении.")
        device_id = pending.get("device_id")
        link = telegram_link._mini_link_payload(pending, None, checking=True)
    else:
        link = await telegram_link.link_from_mini_app(user, check_subscription=False)
    # Состояние сервиса едет вместе с сессией — отдельный запрос на старте мини-аппа
    # стоил бы лишнего round-trip на медленной сети мессенджера.
    maintenance = ((await run_in_threadpool(HOOKS["status"])) or {}).get("maintenance")
    return await run_in_threadpool(_telegram_session_payload, user, link, device_id, maintenance)


def _vk_session_payload(user_id: int, link: dict[str, Any], device_id: Any, maintenance: Any) -> dict[str, Any]:
    name = link.get("name") or ""
    parts = name.split(" ", 1)
    # Общий профиль: имя, фамилия и группа те же, что в приложении.
    identity = {"vk_user_id": user_id, "device_id": link.get("deviceId")}
    existing = users.profile(identity) or {}
    group = existing.get("group") or vk_link.saved_group(user_id)
    shared = users.sync(
        identity,
        {"firstName": existing.get("firstName") or (parts[0] if parts else ""),
         "lastName": existing.get("lastName") or (parts[1] if len(parts) > 1 else ""),
         "group": group},
        include_secrets=False,
    )
    return {
        "maintenance": maintenance,
        "platform": "vk",
        "profile": _public_profile(shared),
        "eios": _eios_credentials(shared),
        "user": {
            "id": user_id,
            "firstName": parts[0] if parts else "",
            "lastName": parts[1] if len(parts) > 1 else "",
            "username": "",
            "photoUrl": "",
        },
        "link": link,
        "group": group,
        "linkedDevice": bool(device_id),
        "digest": _digest_info("vk", user_id),
        "changeAlerts": schedule_changes.status("vk", user_id),
        "teacherVerified": teacher_checks.is_verified(str(shared.get("id", ""))),
        "roles": _roles_info(shared.get("id", "")),
        "notesCount": notes.count(shared.get("id", "")),
        **_sync_info(shared.get("id", "")),
        **_ads_info("vk", user_id),
    }


def _telegram_session_payload(user: dict[str, Any], link: dict[str, Any], device_id: Any,
                              maintenance: Any) -> dict[str, Any]:
    identity = {
        "tg_user_id": int(user["id"]),
        "tg_username": user.get("username", ""),
        "device_id": link.get("deviceId"),
    }
    existing = users.profile(identity) or {}
    group = existing.get("group") or telegram_link.saved_group(int(user["id"]))
    shared = users.sync(
        identity,
        {
            "firstName": existing.get("firstName") or user.get("first_name", ""),
            "lastName": existing.get("lastName") or user.get("last_name", ""),
            "group": group,
        },
        include_secrets=False,
    )
    return {
        "maintenance": maintenance,
        "platform": "telegram",
        "profile": _public_profile(shared),
        "eios": _eios_credentials(shared),
        "user": {
            "id": user.get("id"),
            "firstName": user.get("first_name", ""),
            "lastName": user.get("last_name", ""),
            "username": user.get("username", ""),
            "photoUrl": user.get("photo_url", ""),
        },
        "link": link,
        "group": group,
        # Привязка кодом из приложения удалась — покажем это в интерфейсе.
        "linkedDevice": bool(device_id),
        "digest": _digest_info("telegram", int(user["id"])),
        # Кнопки расписания под строкой сообщения в чате с ботом.
        "botKeyboard": bot_keyboard.status(int(user["id"])),
        # Уведомления об изменениях расписания (schedule_changes.py): Telegram — выкл., ВКонтакте — вкл.
        "changeAlerts": schedule_changes.status("telegram", int(user["id"])),
        "teacherVerified": teacher_checks.is_verified(str(_profile_id(user))),
        "roles": _roles_info(shared.get("id", "")),
        # Есть ли у человека заметки к парам: на новом устройстве они включатся сами.
        "notesCount": notes.count(shared.get("id", "")),
        # Вуз, общие настройки, версия фото и вход в приложение — общие с приложением Timora.
        **_sync_info(shared.get("id", ""), telegram_photo=user.get("photo_url", "")),
        # Реклама едет вместе с сессией — отдельный запрос замедлил бы открытие.
        **_ads_info("telegram", int(user["id"])),
    }


@router.post("/subscription")
async def subscription(payload: SessionPayload) -> dict[str, Any]:
    user = _user(payload.initData)
    if user["platform"] == "vk":
        record = vk_link._fetch("vk_user_id", int(user["id"]))
        if not record:
            return {"state": "notLinked", "linked": False}
        return await vk_link.status(record["device_id"])
    return await telegram_link.refresh_mini_subscription(int(user["id"]))


class GroupPayload(BaseModel):
    initData: InitData
    group: str = Field(min_length=1, max_length=200)
    institution: str = Field("", max_length=80)


@router.post("/group")
async def set_group(payload: GroupPayload) -> dict[str, Any]:
    user = _user(payload.initData)
    institution = payload.institution.strip().lower()
    if institution and not institutions.is_supported(institution):
        raise HTTPException(status_code=422, detail="Этот вуз пока недоступен.")
    if not payload.group.strip():
        raise HTTPException(status_code=422, detail="Укажите учебную группу.")
    owner = await run_in_threadpool(_profile_id, user)
    if not institution:
        profile = await run_in_threadpool(profile_sync.public, owner)
        institution = profile["institution"] or institutions.DEFAULT_INSTITUTION
        if not institutions.is_supported(institution):
            institution = institutions.DEFAULT_INSTITUTION
    group = await _official_group(payload.group, institution)
    if not await run_in_threadpool(profile_sync.set_study_selection, owner, institution, group):
        raise HTTPException(status_code=503, detail="Не удалось сохранить группу. Попробуйте ещё раз.")
    await run_in_threadpool(schedule_digest.update_target, user["platform"], int(user["id"]), institution, group)
    return {"ok": True, "group": group}


# ── Рассылка «пары на сегодня» в чат с ботом ────────────────────────────────

def _digest_info(platform: str, user_id: int) -> dict[str, Any]:
    info = {**schedule_digest.status(platform, user_id), "hour": schedule_digest.SEND_HOUR}
    if platform == "vk":
        # Писать от имени сообщества можно только после VKWebAppAllowMessagesFromGroup.
        info["vkGroupId"] = int(vk_link.group_id() or 0)
    return info


class DigestPayload(BaseModel):
    initData: InitData
    enabled: bool
    institution: str = ""
    group: str = ""


_DIGEST_TOGGLES = OrderedDict()


def _digest_toggle_ok(key: str) -> bool:
    """Каждое включение шлёт сообщение в чат — не даём превратить переключатель в спам."""
    from security import rate_allowed

    return rate_allowed(_DIGEST_TOGGLES, key, limit=10, window=3600)



def _lesson_minutes(value: str) -> int:
    try:
        hours, minutes = value.split(":")[:2]
        return int(hours) * 60 + int(minutes)
    except (ValueError, IndexError):
        return -1


@router.post("/digest")
async def digest(payload: DigestPayload) -> dict[str, Any]:
    user = _user(payload.initData)
    platform, user_id = user["platform"], int(user["id"])
    group = payload.group.strip().upper()
    institution = payload.institution.strip().lower()
    if not payload.enabled:
        current = schedule_digest.status(platform, user_id)
        await run_in_threadpool(schedule_digest.save, platform, user_id, False,
                                current.get("institution") or institution, current.get("group") or group)
        return _digest_info(platform, user_id)

    if not group or len(group) > 40:
        raise HTTPException(status_code=400, detail="Сначала выберите группу")
    if not institution or not institutions.is_supported(institution):
        raise HTTPException(status_code=400, detail="Сначала выберите вуз")
    if not _digest_toggle_ok(f"{platform}:{user_id}"):
        raise HTTPException(status_code=429, detail="Слишком часто. Попробуйте через час.")

    moment = schedule_digest.now_nsk()
    day = moment.date()
    try:
        lessons = await schedule_digest.lessons_for(HOOKS["schedule"], institution, group, day)
    except Exception:
        lessons = []            # расписание пришлёт утренняя рассылка
    now_minutes = moment.hour * 60 + moment.minute
    upcoming = [item for item in lessons if _lesson_minutes(item["end"] or item["start"]) > now_minutes]
    hour = schedule_digest.SEND_HOUR
    confirmation = (
        "✅ <b>Рассылка расписания включена</b>\n"
        f"Каждое утро в {hour}:00 по Новосибирску, когда есть пары, пришлю расписание группы {group}: "
        "время, предмет и аудиторию. В дни без пар сообщений не будет."
    )
    ok, blocked = await schedule_digest.send_message(platform, user_id,
        confirmation if platform == "telegram" else confirmation.replace("<b>", "").replace("</b>", ""),
        with_off_button=False)
    if not ok:
        if blocked:
            where = "в чате с ботом @TimoraTable_bot нажмите «Запустить»" if platform == "telegram" \
                else "разрешите сообщения от сообщества Timora"
            raise HTTPException(status_code=409, detail=f"Бот не может вам написать: {where} и включите снова.")
        raise HTTPException(status_code=502, detail="Не удалось отправить сообщение. Попробуйте позже.")

    sent_today = None
    if upcoming:
        # Сразу показываем, как это выглядит, — сегодняшние пары, которые ещё впереди.
        short = (institutions.get(institution) or {}).get("short", "")
        text = schedule_digest.format_digest(lessons, day, group, short, rich=platform == "telegram")
        delivered, _ = await schedule_digest.send_digest(platform, user_id, text, schedule_digest.send_message)
        if delivered is not False:
            sent_today = day.isoformat()
    elif moment.hour >= hour:
        sent_today = day.isoformat()    # сегодняшнее окно уже прошло — первая рассылка завтра
    await run_in_threadpool(schedule_digest.save, platform, user_id, True, institution, group, sent_today)
    return _digest_info(platform, user_id)


# ── Кнопки расписания в чате с ботом (bot_keyboard.py) ──────────────────────

class BotKeyboardPayload(BaseModel):
    initData: InitData
    enabled: bool
    institution: str = Field("", max_length=40)


@router.post("/botkeys")
async def bot_keys(payload: BotKeyboardPayload) -> dict[str, Any]:
    user = _user(payload.initData)
    if user["platform"] != "telegram":
        raise HTTPException(status_code=400, detail="Кнопки расписания есть только в Telegram")
    user_id = int(user["id"])
    # Каждое переключение шлёт сообщение в чат — не даём превратить переключатель в спам.
    if not _digest_toggle_ok(f"keys:{user_id}"):
        raise HTTPException(status_code=429, detail="Слишком часто. Попробуйте через час.")
    institution = payload.institution.strip().lower()
    ok, blocked = await bot_keyboard.set_enabled(
        user_id, payload.enabled, institution if institutions.is_supported(institution) else "")
    if not ok:
        if blocked:
            raise HTTPException(status_code=409, detail="Бот не может вам написать: в чате с ботом "
                                                        "@TimoraTable_bot нажмите «Запустить» и включите снова.")
        raise HTTPException(status_code=502, detail="Не удалось отправить кнопки. Попробуйте позже.")
    return await run_in_threadpool(bot_keyboard.status, user_id)


class ChangeAlertsPayload(BaseModel):
    initData: InitData
    enabled: bool


@router.post("/changes")
async def change_alerts(payload: ChangeAlertsPayload) -> dict[str, Any]:
    """Переключатель «Уведомления об изменениях расписания» в настройках мини-аппа (Telegram и ВКонтакте)."""
    user = _user(payload.initData)
    if user["platform"] not in ("telegram", "vk"):
        raise HTTPException(status_code=400, detail="Недоступно в этом приложении")
    return await run_in_threadpool(schedule_changes.set_enabled, user["platform"], int(user["id"]), payload.enabled)


# ── Преподаватели: проверка через ЭИОС и приглашение старостой (teachers.py) ──

async def _teacher_fetch(url: str) -> str:
    """Список сотрудников СибГУТИ — через прокси вуза, как остальные обходы сайта."""
    from provider_support import Source

    return await Source(proxy_key="sibsutis").fetch("GET", url)


class TeacherVerifyPayload(BaseModel):
    initData: InitData
    login: Email = ""
    password: Password = ""
    fio: PersonName = ""


class InitOnlyPayload(BaseModel):
    initData: InitData


class TeacherInvitePayload(BaseModel):
    initData: InitData
    group: str = Field("", max_length=40)
    discipline: str = Field("", max_length=200)
    fio: PersonName = ""
    email: Email = ""


class TeacherAnswerPayload(BaseModel):
    initData: InitData
    id: int
    accept: bool


@router.post("/teacher/verify")
async def teacher_verify(payload: TeacherVerifyPayload) -> dict[str, Any]:
    """Вход в ЭИОС почтой @sibsutis.ru: если пустило и ФИО есть в списке сотрудников — красная галочка."""
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    login = payload.login.strip().lower()
    if not login.endswith("@sibsutis.ru") or not payload.password or not payload.fio.strip():
        raise HTTPException(status_code=400, detail="Нужны почта @sibsutis.ru, пароль ЭИОС и ФИО.")
    await HOOKS["auth_check"](login, payload.password)        # ЭИОС пустил — аккаунт этой почты наш
    # ФИО должно быть именем именно этого аккаунта: иначе любой сотрудник подтвердил бы чужое имя из списка.
    # None — сверить не удалось (ЭИОС не пускает аккаунт в API приложений), тогда решает открытый список.
    check_name = HOOKS.get("teacher_name")
    if check_name is not None and await check_name(login, payload.password, payload.fio) is False:
        raise HTTPException(status_code=403,
                            detail="Это ФИО не совпадает с именем аккаунта ЭИОС. Укажите ФИО так, как оно записано в ЭИОС.")
    was_verified = await run_in_threadpool(teacher_checks.is_verified, user_id)
    if not await teacher_checks.verify_by_eios(user_id, login, payload.fio, _teacher_fetch):
        raise HTTPException(status_code=403, detail="ФИО нет в открытом списке сотрудников СибГУТИ.")
    if not was_verified:
        # Приглашения, присланные до входа в ЭИОС, ждали проверки — сообщаем о них при первой отметке.
        pending = await run_in_threadpool(teacher_checks.pending_for, user_id)
        if pending:
            _background(teacher_bot.notify(user_id, teacher_bot.pending_text(len(pending))))
    return await teacher_state(user_id)


async def teacher_state(user_id: str) -> dict[str, Any]:
    return {
        "verified": await run_in_threadpool(teacher_checks.is_verified, user_id),
        "invites": await run_in_threadpool(teacher_checks.pending_for, user_id),
        "scopes": await run_in_threadpool(teacher_checks.all_scopes, user_id),
    }


@router.post("/teacher")
async def teacher_status(payload: InitOnlyPayload) -> dict[str, Any]:
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    return await teacher_state(user_id)


@router.post("/teacher/invite")
async def teacher_invite(payload: TeacherInvitePayload) -> dict[str, Any]:
    """Староста добавляет преподавателя в свой предмет: ФИО из списка сотрудников и почта @sibsutis.ru."""
    user_id, card = await _cabinet(payload.initData)
    if payload.group.strip() != card["group"]:
        raise HTTPException(status_code=403, detail="Приглашать можно только в своей группе.")
    if card["role"] != "starosta":
        raise HTTPException(status_code=403, detail="Приглашать преподавателей может только староста группы.")
    discipline = payload.discipline.strip()
    # Предмет — только из расписания группы: иначе преподаватель получил бы доступ к несуществующему предмету.
    if discipline not in {s["discipline"] for s in await _subjects(card["group"])}:
        raise HTTPException(status_code=400, detail="Такого предмета в расписании группы нет. Выберите предмет из списка.")
    try:
        result = await teacher_checks.invite(user_id, teacher_checks.INSTITUTION, card["group"], discipline, payload.fio,
                                             payload.email, _teacher_fetch, is_starosta=True)
    except teacher_checks.TeacherError as error:
        raise HTTPException(status_code=400, detail=str(error))
    teacher_id = result.pop("teacherUserId", "")
    if teacher_id:       # уже проверенный преподаватель узнаёт о приглашении сразу; иначе — при входе в ЭИОС
        _background(teacher_bot.notify(teacher_id, teacher_bot.invite_text(card["group"], discipline)))
    return result


@router.post("/teacher/answer")
async def teacher_answer(payload: TeacherAnswerPayload) -> dict[str, Any]:
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    try:
        if payload.accept:
            await run_in_threadpool(teacher_checks.accept, payload.id, user_id)
        else:
            await run_in_threadpool(teacher_checks.decline, payload.id, user_id)
    except teacher_checks.TeacherError as error:
        raise HTTPException(status_code=400, detail=str(error))
    return await teacher_state(user_id)


async def _teacher_group(init_data: str) -> dict[str, Any]:
    _, card = await _cabinet(init_data)
    return await run_in_threadpool(teacher_checks.group_overview, teacher_checks.INSTITUTION, card["group"])


@router.post("/teacher/group")
async def teacher_group(payload: InitOnlyPayload) -> dict[str, Any]:
    """Кабинет старосты, раздел «Преподаватели»: приглашения группы и у кого открыт журнал."""
    return await _teacher_group(payload.initData)


class TeacherRevokePayload(BaseModel):
    initData: InitData
    userId: str = Field(max_length=64)
    discipline: str = Field("", max_length=200)


@router.post("/teacher/revoke")
async def teacher_revoke(payload: TeacherRevokePayload) -> dict[str, Any]:
    """Староста снимает доступ преподавателя к журналу одного предмета своей группы."""
    _, card = await _cabinet(payload.initData)
    discipline = payload.discipline.strip()
    try:
        removed = await run_in_threadpool(teacher_checks.revoke, card["role"] == "starosta", payload.userId,
                                          teacher_checks.INSTITUTION, card["group"], discipline)
    except teacher_checks.TeacherError as error:
        raise HTTPException(status_code=403, detail=str(error))
    if not removed:
        raise HTTPException(status_code=404, detail="Доступ уже снят.")
    _background(teacher_bot.notify(payload.userId, teacher_bot.revoked_text(card["group"], discipline)))
    return await _teacher_group(payload.initData)


class ProfilePayload(BaseModel):
    initData: InitData
    firstName: PersonName = ""
    lastName: PersonName = ""
    email: Email = ""
    eiosLogin: Login = ""
    eiosPassword: Password = ""
    forgetEiosPassword: bool = False


@router.post("/profile")
async def update_profile(payload: ProfilePayload) -> dict[str, Any]:
    """Правка профиля из мини-аппа: изменения видны и в приложении."""
    user = _user(payload.initData)
    identity = (
        {"vk_user_id": int(user["id"])} if user["platform"] == "vk" else {"tg_user_id": int(user["id"])}
    )
    stored = users.profile(identity) or {}
    institution = profile_sync.public(stored.get("id", "")).get("institution") or users.eios_institution(stored)
    login = payload.eiosLogin.strip() or stored.get("eiosLogin", "")
    if payload.eiosPassword or (login and login != stored.get("eiosLogin", "")):
        if not login or not payload.eiosPassword:
            raise HTTPException(status_code=400, detail="Для подключения ЭИОС введите логин и пароль.")
        # Логин не доказывает владение аккаунтом: sync объединяет профили по нему.
        kwargs = {} if institution == institutions.DEFAULT_INSTITUTION else {"institution": institution}
        await HOOKS["auth_check"](login, payload.eiosPassword, **kwargs)
        identity["eios_login"] = users.eios_identity(login, institution)
    shared = users.sync(
        identity,
        {
            "firstName": payload.firstName,
            "lastName": payload.lastName,
            "email": payload.email,
            "eiosPassword": payload.eiosPassword,
            "forgetEiosPassword": payload.forgetEiosPassword,
        },
    )
    return {"ok": True, "profile": _public_profile(shared)}


def _device_key(user: dict[str, Any]) -> str:
    """Ключ устройства для мини-аппа.

    Берём тот же device_id, что использует привязка соцсети, чтобы Telegram и
    ВКонтакте цеплялись к ОДНОМУ аккаунту, а не заводили два разных устройства.
    """
    user_id = int(user["id"])
    if user["platform"] == "vk":
        record = vk_link._fetch("vk_user_id", user_id) or {}
        return record.get("device_id") or f"vk:{user_id}"
    record = telegram_link._fetch("tg_user_id", user_id) or {}
    return record.get("device_id") or f"tg:{user_id}"


@router.post("/vk/link")
async def vk_link_start(payload: SessionPayload) -> dict[str, Any]:
    """Код привязки ВКонтакте: позволяет подключить ВК, открыв мини-апп в Telegram."""
    user = _user(payload.initData)
    if not vk_link.bot_enabled():
        raise HTTPException(status_code=503, detail="vk bot is not configured")
    return await vk_link.start_link(_device_key(user))


@router.post("/vk/status")
async def vk_link_state(payload: SessionPayload) -> dict[str, Any]:
    user = _user(payload.initData)
    return await vk_link.status(_device_key(user))


@router.post("/tg/link")
async def tg_link_start(payload: SessionPayload) -> dict[str, Any]:
    """Вход через Telegram из мини-аппа ВКонтакте: код для бота Timora.

    После подтверждения в боте Telegram и ВКонтакте указывают на одно устройство,
    и общий профиль (группа, ЭИОС, настройки) объединяется."""
    user = _user(payload.initData)
    if user["platform"] != "vk":
        raise HTTPException(status_code=400, detail="Telegram уже подключён")
    if not telegram_link.enabled():
        raise HTTPException(status_code=503, detail="telegram bot is not configured")
    return await telegram_link.start_link(_device_key(user))


@router.post("/tg/status")
async def tg_link_state(payload: SessionPayload) -> dict[str, Any]:
    user = _user(payload.initData)
    if user["platform"] != "vk":
        raise HTTPException(status_code=400, detail="only for vk")
    return await telegram_link.status(_device_key(user))


@router.post("/unlink")
def unlink(payload: SessionPayload) -> dict[str, Any]:
    user = _user(payload.initData)
    if user["platform"] == "vk":
        record = vk_link._fetch("vk_user_id", int(user["id"]))
        if record:
            vk_link.unlink(record["device_id"])
        return {"ok": True}
    record = telegram_link._fetch("tg_user_id", int(user["id"]))
    if record:
        telegram_link.unlink(record["device_id"])
    return {"ok": True}


class GroupsPayload(BaseModel):
    initData: str = ""
    institution: str = ""


@router.post("/groups")
async def groups(payload: GroupsPayload) -> dict[str, Any]:
    return await HOOKS["groups"](payload.institution)


class RetakesPayload(BaseModel):
    initData: str = ""
    group: str = ""
    institution: str = ""
    history: bool = False


@router.post("/retakes")
async def retakes(payload: RetakesPayload) -> dict[str, Any]:
    return await HOOKS["retakes"](payload.group, payload.institution, payload.history)


class RetakeSubscribePayload(BaseModel):
    initData: InitData
    group: str = Field(max_length=40)
    key: str = Field(default="", max_length=32)
    on: bool = True


@router.post("/retakes/subscriptions")
async def retake_subscriptions(payload: RetakeSubscribePayload) -> dict[str, Any]:
    """На какие пересдачи группы человек подписан (колокольчики в списке)."""
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    return {"keys": await run_in_threadpool(retake_reminders.keys_for, user_id, payload.group)}


@router.post("/retakes/subscribe")
async def retake_subscribe(payload: RetakeSubscribePayload) -> dict[str, Any]:
    """Колокольчик у пересдачи: бот напомнит накануне вечером и за пару часов (retake_reminders.py)."""
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    try:
        return await retake_reminders.subscribe(user_id, payload.group, payload.key, payload.on)
    except retake_reminders.ReminderError as error:
        raise HTTPException(status_code=400, detail=str(error))


class PublicPayload(BaseModel):
    initData: str = ""


@router.post("/institutions")
async def institution_list(payload: PublicPayload) -> dict[str, Any]:
    """Список вузов для экрана выбора: тот же, что отдаётся приложению."""
    return await HOOKS["institutions"]()


class ScreenPayload(BaseModel):
    initData: str = ""
    screen: str = Field(default="", max_length=60)


@router.post("/screen")
async def screen_view(payload: ScreenPayload, request: Request) -> dict[str, Any]:
    """Какой экран открыл человек (код вкладки, без содержимого): статистика ./allstatick в админ-боте."""
    actor = str(request.scope.get("timora_actor") or "")
    await run_in_threadpool(usage_stats.record_screen, actor, "mini", payload.screen)
    return {"ok": True}


class LangPayload(BaseModel):
    initData: InitData
    lang: Literal["auto", "ru", "en", "kk", "be", "hi", "zh"]
    auto: Literal["", "ru", "en", "kk", "be", "hi", "zh"] = ""


@router.post("/lang")
async def set_lang(payload: LangPayload) -> dict[str, Any]:
    """Язык мини-аппа → язык сообщений бота (bot_i18n). Выбранный вручную главнее языка аккаунта Telegram;
    «Как в аккаунте» снимает ручной выбор. ВКонтакте язык сообщений больше узнать неоткуда."""
    user = _user(payload.initData)
    if user["platform"] not in ("telegram", "vk"):
        return {"ok": True}
    manual = payload.lang != "auto"
    before = bot_i18n.lang_of(user["platform"], user["id"])
    lang = bot_i18n.remember(user["platform"], user["id"], payload.lang if manual else (payload.auto or "ru"),
                             manual=manual)
    try:       # тот же выбор — в аккаунт: приложение и второй мессенджер подхватят его при следующей синхронизации
        profile_id = await run_in_threadpool(_profile_id, user)
        await run_in_threadpool(profile_sync.set_language, profile_id, payload.lang if manual else "")
    except (HTTPException, profile_sync.SyncError):
        pass
    if lang != before and user["platform"] == "telegram":
        _background(_refresh_keyboard(int(user["id"])))
    return {"ok": True, "lang": lang}


async def _refresh_keyboard(user_id: int) -> None:
    """Смена языка: клавиатура расписания под полем ввода остаётся со старыми подписями, пока бот не пришлёт новую."""
    try:
        with bot_i18n.speaking("telegram", user_id):
            await bot_keyboard.refresh_open_menu(user_id, user_id)
    except Exception as error:
        log.info("lang: клавиатура не обновилась (%s)", type(error).__name__)


class TranslatePayload(BaseModel):
    initData: str = ""
    lang: Literal["en", "kk", "be", "hi", "zh"]
    texts: list[str] = Field(default_factory=list, max_length=translate.MAX_BATCH)


@router.post("/translate")
async def translate_texts(payload: TranslatePayload, request: Request) -> dict[str, Any]:
    """Названия предметов, корпусов и типов занятий на языке интерфейса: из базы или через модель (translate.py)."""
    actor = str(request.scope.get("timora_actor") or "")
    return {"items": await translate.translate(payload.lang, payload.texts, actor)}


class MiniErrorPayload(BaseModel):
    initData: str = ""
    version: str = Field(default="", max_length=40)
    message: str = Field(default="", max_length=2000)
    stack: str = Field(default="", max_length=20000)


@router.post("/diag")
async def client_error(payload: MiniErrorPayload) -> dict[str, Any]:
    """Необработанная ошибка JavaScript в мини-аппе (window.onerror / unhandledrejection)."""
    import client_errors
    stored = await run_in_threadpool(client_errors.record, "mini", payload.version, "error",
                                     payload.message, payload.stack)
    return {"ok": stored}


class SchedulePayload(BaseModel):
    initData: str = ""
    group: str
    date: str = ""
    institution: str = ""


@router.post("/schedule")
async def schedule(payload: SchedulePayload) -> dict[str, Any]:
    return await HOOKS["schedule"](payload.group, payload.date, payload.institution)


class ScheduleRangePayload(BaseModel):
    initData: str = ""
    group: str
    start: str
    end: str
    institution: str = ""


@router.post("/schedule/range")
async def schedule_range(payload: ScheduleRangePayload) -> dict[str, Any]:
    return await HOOKS["schedule_range"](payload.group, payload.start, payload.end, payload.institution)


class TeachersPayload(BaseModel):
    initData: str = ""
    institution: str = ""


@router.post("/teachers")
async def teachers_list(payload: TeachersPayload) -> dict[str, Any]:
    """Преподаватели вуза (пока есть только у СибГУТИ)."""
    return await HOOKS["teachers"](payload.institution)


class TeacherSchedulePayload(BaseModel):
    initData: str = ""
    teacher: str
    date: str = ""


@router.post("/teacher-schedule")
async def teacher_schedule(payload: TeacherSchedulePayload) -> dict[str, Any]:
    """Неделя преподавателя (с какой даты — та неделя и вернётся)."""
    if not payload.teacher.strip() or len(payload.teacher) > 120:
        raise HTTPException(status_code=400, detail="Преподаватель не указан")
    return await HOOKS["teacher_schedule"](payload.teacher.strip(), payload.date)


class ExamsPayload(BaseModel):
    initData: str = ""
    group: str
    institution: str = ""
    history: bool = False


@router.post("/exams")
async def exams(payload: ExamsPayload) -> dict[str, Any]:
    if payload.history:
        return await HOOKS["exams"](payload.group, payload.institution, history=True)
    return await HOOKS["exams"](payload.group, payload.institution)


class GradesPayload(BaseModel):
    initData: InitData
    login: Login
    password: Password
    institution: str = Field("", max_length=40)
    # Кнопка «Обновить оценки» просит свежие данные; автозагрузка при открытии
    # довольствуется ответом последних минут.
    force: bool = False
    # «Запомнить пароль»: после удачного входа пароль сохраняется в профиле
    # (зашифрованным), и дальше оценки обновляются без ввода.
    remember: bool = False


GRADES_TTL = 10 * 60
# ключ (платформа, пользователь, хэш логина и пароля) -> (время, ответ). Только в памяти.
_GRADES_CACHE: dict[tuple[str, int, str], tuple[float, Any]] = {}
# Потолок кэша оценок: волна запросов с множества аккаунтов не должна раздувать память одиночного
# процесса — истёкшие записи и записи того же пользователя вычищаются при вставке,
# лишние самые старые — вытесняются (как у _SEMESTER).
_GRADES_LIMIT = 2000


@router.post("/grades")
async def grades(payload: GradesPayload) -> dict[str, Any]:
    """Оценки ЭИОС. Пароль либо приходит от студента, либо берётся из его профиля,
    если он сам разрешил хранить его на сервере (зашифрованным)."""
    user = _user(payload.initData)
    login, password = payload.login.strip(), payload.password
    identity = (
        {"vk_user_id": int(user["id"])} if user["platform"] == "vk" else {"tg_user_id": int(user["id"])}
    )
    typed = bool(password)
    stored = await run_in_threadpool(users.profile, identity, include_secrets=not typed) or {}
    selection = await run_in_threadpool(profile_sync.public, stored.get("id", ""))
    institution = (payload.institution or selection.get("institution") or users.eios_institution(stored)).strip().lower()

    if not password:
        if users.eios_institution(stored) != institution:
            raise HTTPException(status_code=400, detail="Подключите ЭИОС выбранного вуза заново.")
        stored_login = stored.get("eiosLogin", "")
        if login and login != stored_login:
            raise HTTPException(status_code=400, detail="Для другого логина ЭИОС необходимо ввести пароль.")
        login = stored_login
        password = stored.get("eiosPassword", "")

    if not login or not password:
        raise HTTPException(status_code=400, detail="eios credentials are required")
    # ЭИОС отвечает несколько секунд, а мини-апп открывают по многу раз в день:
    # без кэша каждое открытие заново входило в ЭИОС и заставляло студента ждать.
    import hashlib
    import time as _time

    secret = hashlib.sha256(f"{institution}\0{login}\0{password}".encode()).hexdigest()
    cache_key = (user["platform"], int(user["id"]), secret)
    now = _time.time()
    cached = _GRADES_CACHE.get(cache_key)
    verify_ngmu = institution == "ngmu" and typed and payload.remember
    if cached and not payload.force and not verify_ngmu and now - cached[0] < GRADES_TTL:
        result = cached[1]
    else:
        kwargs = {} if institution == institutions.DEFAULT_INSTITUTION else {"institution": institution}
        if verify_ngmu:
            kwargs["allow_saved"] = False
        result = await HOOKS["grades"](login, password, **kwargs)
        for key in [k for k, (at, _) in _GRADES_CACHE.items() if now - at >= GRADES_TTL or k[:2] == cache_key[:2]]:
            _GRADES_CACHE.pop(key, None)
        _GRADES_CACHE[cache_key] = (now, result)
        while len(_GRADES_CACHE) > _GRADES_LIMIT:
            _GRADES_CACHE.pop(next(iter(_GRADES_CACHE)))
    if typed and payload.remember:
        # Оценки пришли — значит, логин и пароль верные: отдельная проверка входа не нужна.
        await run_in_threadpool(users.sync, {**identity, "eios_login": users.eios_identity(login, institution)},
                                {"eiosPassword": password})
        return {**result, "saved": True}
    return result


# ── Справки из ЭИОС ─────────────────────────────────────────────────────────

class CertificatesPayload(BaseModel):
    initData: InitData
    force: bool = False


class CertificateOrderPayload(BaseModel):
    initData: InitData
    type: str = Field(max_length=100)
    amount: int = Field(1, ge=1, le=4)


def _stored_eios(user: dict[str, Any]) -> tuple[str, str, str]:
    """Справки заказываются от имени студента — только с его сохранённым паролем ЭИОС.
    Третье значение — вуз справок: у СибГУТИ это ЭИОС, у НГМУ — личный кабинет ngmu.ru."""
    identity = {"vk_user_id": int(user["id"])} if user["platform"] == "vk" else {"tg_user_id": int(user["id"])}
    stored = users.profile(identity, include_secrets=True) or {}
    login, password = stored.get("eiosLogin", ""), stored.get("eiosPassword", "")
    if not login or not password:
        raise HTTPException(status_code=400, detail="Сначала подключите ЭИОС с галочкой «Запомнить пароль» — "
                                                    "справки заказываются от вашего имени.")
    institution = profile_sync.public(stored.get("id", "")).get("institution") or users.eios_institution(stored)
    if users.eios_institution(stored) != institution:
        raise HTTPException(status_code=400, detail="Подключите ЭИОС выбранного вуза заново.")
    return login, password, institution


def _certificate_dicts(items: list[Any]) -> list[dict[str, Any]]:
    return [item.model_dump() if hasattr(item, "model_dump") else dict(item) for item in items]


@router.post("/certificates")
async def certificates(payload: CertificatesPayload) -> dict[str, Any]:
    """Ранее заказанные справки вуза студента (ЭИОС СибГУТИ или кабинет НГМУ) и виды справок."""
    login, password, institution = await run_in_threadpool(_stored_eios, _user(payload.initData))
    items = await HOOKS["certificates"](login, password, payload.force, institution=institution)
    return {"items": _certificate_dicts(items), "types": HOOKS["certificate_types"](institution), "maxAmount": 4}


@router.post("/certificates/order")
async def certificate_order(payload: CertificateOrderPayload) -> dict[str, Any]:
    login, password, institution = await run_in_threadpool(_stored_eios, _user(payload.initData))
    items = await HOOKS["certificate_order"](login, password, payload.type, payload.amount, institution=institution)
    return {"ok": True, "items": _certificate_dicts(items)}


@router.get("/places")
def places(x_telegram_init_data: str = Header(default="")) -> dict[str, Any]:
    _user(x_telegram_init_data)
    return {"items": HOOKS["places"](), "demo": True}


@router.post("/places")
def signed_places(payload: SessionPayload) -> dict[str, Any]:
    _user(payload.initData)
    return {"items": HOOKS["places"]()}


class RoutePayload(BaseModel):
    initData: InitData
    from_lat: float = Field(ge=-90, le=90)
    from_lon: float = Field(ge=-180, le=180)
    to_lat: float = Field(ge=-90, le=90)
    to_lon: float = Field(ge=-180, le=180)
    mode: Literal["foot", "car", "transit"] = "foot"


@router.post("/route")
async def route(payload: RoutePayload) -> dict[str, Any]:
    _user(payload.initData)
    return await HOOKS["route"](payload.model_dump(exclude={"initData"}))


# ── Посещаемость: роли и подтверждение (roles.py) ───────────────────────────

def _profile_id(user: dict[str, Any]) -> str:
    if user.get("profileId"):
        return user["profileId"]
    identity = {"vk_user_id": int(user["id"])} if user["platform"] == "vk" else {"tg_user_id": int(user["id"])}
    found = users.profile(identity)
    if found and found.get("id"):
        return found["id"]
    created = users.sync(identity, {})
    if not created.get("id"):
        raise HTTPException(status_code=503, detail="Профиль временно недоступен, попробуйте позже.")
    return created["id"]


def _role_error(error: roles.RoleError) -> HTTPException:
    return HTTPException(status_code=400, detail=str(error))


class RolesPayload(BaseModel):
    initData: InitData


@router.post("/roles")
async def roles_state(payload: RolesPayload) -> dict[str, Any]:
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    return await run_in_threadpool(_roles_info, user_id)


class RolesSettingsPayload(BaseModel):
    initData: InitData
    enabled: bool
    consent: bool = False


@router.post("/roles/settings")
async def roles_settings(payload: RolesSettingsPayload) -> dict[str, Any]:
    """Переключатель «Посещаемость»: первое включение — только с согласием."""
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    try:
        await run_in_threadpool(roles.set_enabled, user_id, payload.enabled, payload.consent)
    except roles.RoleError as error:
        raise _role_error(error)
    return await run_in_threadpool(_roles_info, user_id)


class RolesApplyPayload(BaseModel):
    initData: InitData
    role: Literal["student", "starosta"]
    lastName: str = Field("", max_length=60)
    firstName: str = Field("", max_length=60)
    middleName: str = Field("", max_length=60)
    group: str = Field("", max_length=30)
    code: str = Field("", max_length=12)  # код группы от старосты — подтверждение сразу
    institution: str = Field("sibsutis", max_length=40)


async def _official_group(name: str, institution: str = "sibsutis") -> str:
    """Группа из списка вуза (как в расписании): «ип514» → «ИП-514». Нет в списке — ошибка."""
    wanted = roles.norm_group(name).replace("-", "")
    try:
        listing = await HOOKS["groups"](institution)
    except Exception:
        return roles.norm_group(name)      # список недоступен — не мешаем заявке
    names = [getattr(g, "name", None) or (g.get("name") if isinstance(g, dict) else "")
             for g in (listing or {}).get("groups", [])]
    for official in names:
        if roles.norm_group(official).replace("-", "") == wanted:
            return official
    if not names:
        return roles.norm_group(name)
    raise HTTPException(status_code=400, detail="Такой группы нет в расписании СибГУТИ." if institution == "sibsutis"
                        else "Такой группы нет в расписании вашего вуза.")


@router.post("/roles/apply")
async def roles_apply(payload: RolesApplyPayload) -> dict[str, Any]:
    """Заявка «я студент» уходит старосте группы, «я староста» — администратору."""
    import roles_bot

    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    code = "".join(ch for ch in payload.code if ch.isdigit()) if payload.role == "student" else ""
    institution = payload.institution.strip().lower()
    raw_group = payload.group or (await run_in_threadpool(roles.invite_group, code, institution) if code else "")
    wrong_code = "Код группы не подошёл. Проверьте его у старосты или отправьте заявку без кода."
    try:
        if code and not raw_group:
            # Ни группы, ни такого кода: считаем неверной попыткой, а не «нет такой группы».
            await run_in_threadpool(roles.check_invite, user_id, "", code, institution)
            raise roles.RoleError(wrong_code)
    except roles.RoleError as error:
        raise _role_error(error)
    group = await _official_group(raw_group, payload.institution)
    try:
        if code and not await run_in_threadpool(roles.check_invite, user_id, group, code, institution):
            raise roles.RoleError(wrong_code)
        await run_in_threadpool(roles.apply, user_id, payload.role, payload.lastName, payload.firstName,
                                payload.middleName, group, payload.institution)
    except roles.RoleError as error:
        raise _role_error(error)
    info = await run_in_threadpool(_roles_info, user_id)
    if code and info.get("request") == "student":
        joined, why = await run_in_threadpool(_join_by_code, user_id, info)
        if joined:
            return {**(await run_in_threadpool(_roles_info, user_id)), "joined": True}
        info = {**info, "codeNote": why}
    # Уведомления — фоном: мини-апп не ждёт Telegram и ВКонтакте.
    if info.get("request") == "student":
        _background(roles_bot.student_requested(user_id))
    elif info.get("request") == "starosta":
        _background(roles_bot.starosta_requested(user_id))
    return info


def _join_by_code(user_id: str, info: dict[str, Any]) -> tuple[bool, str]:
    """Код подошёл: подтверждаем сразу, если ФИО не вызывает сомнений. Иначе — к старосте."""
    full = " ".join(part for part in (info.get("lastName"), info.get("firstName"), info.get("middleName")) if part)
    group = info.get("group", "")
    try:
        people = attendance.roster(group) if info.get("institution") == roles.INSTITUTION else []
        listed = attendance.in_roster(group, full, people=people) if people else True
    except attendance.AttendanceError:
        listed = True                    # журнал недоступен — код всё равно доказывает группу
    if not listed:
        return False, "Вашего ФИО нет в списке группы у старосты — заявка ушла ему на подтверждение."
    try:
        roles.verify_by_code(user_id)
    except roles.NameTaken as error:
        return False, str(error)
    return True, ""


_TASKS: set = set()
# Главный цикл событий сервера: фоновые задачи из потоков (run_in_threadpool, синхронные обработчики) ставим в него.
_LOOP: dict[str, Any] = {}


def remember_loop() -> None:
    """Запоминает главный цикл событий. Вызывать из async-кода: при старте сервера и в обработчиках."""
    import asyncio

    try:
        _LOOP["main"] = asyncio.get_running_loop()
    except RuntimeError:
        pass


def _spawn(coroutine) -> None:
    import asyncio

    task = asyncio.create_task(coroutine)
    _TASKS.add(task)
    task.add_done_callback(_TASKS.discard)


def _background(coroutine) -> None:
    """Запускает корутину фоном — и из цикла событий, и из рабочего потока.

    13.10 тело /session ушло в поток, а create_task там падает «no running event loop»: мини-апп в Telegram
    получал 500 на открытии, пока у человека было фото профиля. Теперь из потока задача передаётся в главный цикл.
    """
    import asyncio

    try:
        loop = asyncio.get_running_loop()
    except RuntimeError:
        loop = None
    if loop is not None:
        _LOOP["main"] = loop
        _spawn(coroutine)
        return
    main = _LOOP.get("main")
    if main is not None and not main.is_closed():
        main.call_soon_threadsafe(_spawn, coroutine)
        return
    coroutine.close()               # без цикла задачу некуда поставить — не роняем запрос
    log.warning("mini: фоновая задача пропущена — нет цикла событий")


def _leader(user_id: str, *, attendance_only: bool = True) -> dict[str, Any]:
    card = roles.card(user_id)
    # Кабинет посещаемости — только СибГУТИ: у старост других вузов (пары в расписании) в нём нечего вести.
    if (not card or not card["verified"] or card["role"] not in roles.LEADERS or card["blocked"]
            or (attendance_only and card["institution"] != roles.INSTITUTION)):
        raise HTTPException(status_code=403, detail="Кабинет доступен старосте и заместителям.")
    return card


@router.post("/roles/group")
async def roles_group(payload: RolesPayload) -> dict[str, Any]:
    """Кабинет старосты: заявки одногруппников и уже подтверждённые."""
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    card = await run_in_threadpool(_leader, user_id, attendance_only=False)
    members = await run_in_threadpool(roles.group_members, card["group"], card["institution"])
    public = lambda c: {key: c[key] for key in ("userId", "number", "fullName", "role", "badge", "request")} \
        | {"duplicate": bool(c.get("duplicate")), "self": c["userId"] == user_id}   # noqa: E731
    requests = [public(c) for c in members["requests"]]
    # Есть ли человек в загруженном списке группы — старосте проще решить. Журнал недоступен —
    # подсказки просто нет, заявки всё равно видны. Список читаем один раз на все заявки.
    try:
        people = (await run_in_threadpool(attendance.roster, card["group"])
                  if requests and card["institution"] == roles.INSTITUTION else None)
    except attendance.AttendanceError:
        people = None
    for request in requests:
        request["inRoster"] = (attendance.in_roster(card["group"], request["fullName"], people=people)
                               if people is not None else None)
    invite = await run_in_threadpool(roles.invite, card["group"], user_id, card["institution"])
    return {"group": card["group"], "role": card["role"], "requests": requests,
            "members": [public(c) | {"method": c.get("method", "")} for c in members["members"]],
            "invite": {**invite, **(_invite_links(invite["code"]) if card["institution"] == roles.INSTITUTION else {})}}


def _invite_links(code: str) -> dict[str, str]:
    """Ссылки-приглашения: открывают Timora с уже вписанным кодом группы."""
    telegram = telegram_link.cached_bot_username()
    vk = vk_link.mini_app_url()
    return {"telegramLink": f"https://t.me/{telegram}?start=join-{code}" if telegram else "",
            "vkLink": f"{vk}#join={code}" if vk else ""}


class InvitePayload(BaseModel):
    initData: InitData
    reset: bool = False


@router.post("/roles/invite")
async def roles_invite(payload: InvitePayload) -> dict[str, Any]:
    """Код группы для старосты; reset — новый код (старый перестаёт работать)."""
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    card = await run_in_threadpool(_leader, user_id, attendance_only=False)
    if payload.reset:
        await run_in_threadpool(roles.invite, card["group"], user_id, card["institution"], reset=True)
    return await roles_group(RolesPayload(initData=payload.initData))


@router.post("/roles/approve_roster")
async def roles_approve_roster(payload: RolesPayload) -> dict[str, Any]:
    """«Подтвердить всех из списка»: заявки, чьё ФИО есть в списке группы и не занято другим."""
    import roles_bot

    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    card = await run_in_threadpool(_leader, user_id)
    members = await run_in_threadpool(roles.group_members, card["group"])
    try:
        people = await run_in_threadpool(attendance.roster, card["group"])
    except attendance.AttendanceError:
        people = []
    approved = 0
    for request in members["requests"]:
        if request.get("duplicate") or request["userId"] == user_id:
            continue
        if not people or not attendance.in_roster(card["group"], request["fullName"], people=people):
            continue
        try:
            result = await run_in_threadpool(roles.decide_student, request["userId"], True, f"user:{user_id}", user_id)
        except roles.RoleError:
            continue
        approved += 1
        _background(roles_bot.notify(request["userId"], roles_bot.approved_text(result), menu=True))
    return {**(await roles_group(RolesPayload(initData=payload.initData))), "approved": approved}


class RevokePayload(BaseModel):
    initData: InitData
    userId: str = Field(max_length=64)


@router.post("/roles/revoke")
async def roles_revoke(payload: RevokePayload) -> dict[str, Any]:
    """Староста убирает из группы того, кто в ней не учится (например, вошёл по чужому коду)."""
    import roles_bot

    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    try:
        card = await run_in_threadpool(roles.revoke_by_leader, payload.userId, user_id)
    except roles.RoleError as error:
        raise _role_error(error)
    _background(roles_bot.notify(payload.userId, f"Подтверждение в группе {card['group']} снято старостой. "
                                 "Если это ошибка — напишите старосте.", menu=True))
    return await roles_group(RolesPayload(initData=payload.initData))


class RolesDecidePayload(BaseModel):
    initData: InitData
    userId: str = Field(max_length=64)
    approve: bool
    note: str = Field("", max_length=200)


@router.post("/roles/decide")
async def roles_decide(payload: RolesDecidePayload) -> dict[str, Any]:
    """Староста подтверждает или отклоняет заявку одногруппника."""
    import roles_bot

    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    try:
        card = await run_in_threadpool(roles.decide_student, payload.userId, payload.approve,
                                       f"user:{user_id}", user_id, payload.note.strip())
    except roles.RoleError as error:
        raise _role_error(error)
    _background(roles_bot.notify(payload.userId, roles_bot.approved_text(card) if payload.approve
                                 else roles_bot.rejected_text(card), menu=payload.approve))
    return await roles_group(RolesPayload(initData=payload.initData))


# ── Журнал посещаемости: кабинет старосты (attendance.py) ────────────────────

_SEMESTER: dict[str, tuple[float, dict]] = {}
_SEMESTER_TTL = 600
# Потолок кэша семестров (Kimi TQA-006): истёкшие группы вычищаются, лишние самые старые — вытесняются.
_SEMESTER_LIMIT = 1000
_EXPORTS: dict[str, tuple[float, str, bytes]] = {}
EXPORT_TTL = 15 * 60
# Ссылка одноразовая (Kimi 27.10: файл раньше жил все 15 минут). После первого скачивания даём минуту на повтор —
# загрузчик Android и окно ВКонтакте запрашивают файл второй раз, — потом файл удаляется из памяти.
_EXPORT_FIRST_GET: dict[str, float] = {}
EXPORT_REPEAT = 60
EXPORT_LIMIT = 64


def _nsk_now():
    """Сейчас по Новосибирску, без часового пояса — так же хранится время пар."""
    from datetime import datetime
    from zoneinfo import ZoneInfo

    return datetime.now(ZoneInfo("Asia/Novosibirsk")).replace(tzinfo=None)


def _nsk_today():
    return _nsk_now().date()


async def _subjects(group: str, fresh: bool = False) -> list[dict[str, Any]]:
    """Предметы группы из расписания семестра. Семестр грузится одним запросом и живёт 10 минут."""
    import time as _time

    hit = _SEMESTER.get(group)
    if hit and hit[0] > _time.time() and not fresh:
        found = hit[1]
    else:
        days = await HOOKS["semester_days"](group)
        found = attendance.occurrences(days)
        now = _time.time()
        _SEMESTER.pop(group, None)
        _SEMESTER[group] = (now + _SEMESTER_TTL, found)
        if len(_SEMESTER) > _SEMESTER_LIMIT:
            for stale in [key for key, (expires, _) in _SEMESTER.items() if expires <= now]:
                _SEMESTER.pop(stale, None)
            while len(_SEMESTER) > _SEMESTER_LIMIT:
                _SEMESTER.pop(next(iter(_SEMESTER)))
    return await run_in_threadpool(attendance.sync_subjects, group, found)


async def _cabinet(init_data: str) -> tuple[str, dict[str, Any]]:
    """Кто открыл кабинет: только староста или заместитель своей группы."""
    user_id = await run_in_threadpool(_profile_id, _user(init_data))
    card = await run_in_threadpool(_leader, user_id)
    return user_id, card


def _att_error(error: Exception) -> HTTPException:
    return HTTPException(status_code=400, detail=str(error))


async def _overview(user_id: str, card: dict[str, Any]) -> dict[str, Any]:
    group = card["group"]
    subjects = await _subjects(group)
    members = (await run_in_threadpool(roles.group_members, group))["members"]
    links = await run_in_threadpool(attendance.link_users, group, members)
    by_student = {student_id: user for user, student_id in links.items()}
    badges = {m["userId"]: m["badge"] for m in members}
    people = await run_in_threadpool(attendance.roster, group)
    today = _nsk_today()
    mode = await run_in_threadpool(attendance.group_mode, group)
    return {
        "group": group,
        "role": card["role"],
        "isStarosta": card["role"] == "starosta",
        "scheme": await run_in_threadpool(attendance.scheme, group),
        "schemes": {key: value["title"] for key, value in attendance.SCHEMES.items()},
        "mode": mode,
        "modes": attendance.MODES,
        "radius": await run_in_threadpool(attendance.group_radius, group),
        "radii": list(attendance.RADII),
        "points": await run_in_threadpool(attendance.group_points, group),
        "maxPoints": attendance.MAX_POINTS,
        "today": await run_in_threadpool(attendance.today_summary, subjects, people, _nsk_now(), mode),
        "subjects": [{"id": s["id"], "discipline": s["discipline"], "type": s["type"], "subgroup": s["subgroup"],
                      "tracked": s["tracked"], "mode": s["mode"], "held": len(attendance.held(s, today)),
                      "total": len(s["occurrences"])}
                     for s in subjects],
        "roster": [{**p, "badge": badges.get(by_student.get(p["id"], ""), "none"),
                    "linked": p["id"] in by_student} for p in people],
        "members": [{"userId": m["userId"], "number": m["number"], "fullName": m["fullName"], "role": m["role"],
                     "badge": m["badge"], "self": m["userId"] == user_id} for m in members],
        "subgroups": sorted({s["subgroup"] for s in subjects if s["subgroup"]}),
    }


@router.post("/att/overview")
async def att_overview(payload: RolesPayload) -> dict[str, Any]:
    user_id, card = await _cabinet(payload.initData)
    return await _overview(user_id, card)


class RosterPreviewPayload(BaseModel):
    initData: InitData
    source: Literal["text", "google", "file"]
    text: str = Field("", max_length=20000)
    url: str = Field("", max_length=500)
    fileName: str = Field("", max_length=200)
    fileBase64: str = Field("", max_length=3_000_000)


async def _google_rows(link: str) -> dict[str, Any]:
    import httpx

    from provider_support import ProviderUnavailable, read_checked

    url = attendance.google_csv_url(link)
    # Читаем потоком и не больше MAX_FILE_BYTES (раньше файл скачивался целиком и только потом
    # проверялся размер). Редиректы — только внутри Google: выгрузка отдаётся с googleusercontent.com.
    too_big = attendance.AttendanceError("Таблица слишком большая для списка группы.")
    try:
        async with httpx.AsyncClient(timeout=15, follow_redirects=False) as client:
            response, data = await read_checked(client, "GET", url, attendance.MAX_FILE_BYTES, too_big,
                                                ("googleusercontent.com",))
    except (httpx.HTTPError, ProviderUnavailable):
        raise attendance.AttendanceError("Google Таблица не ответила. Попробуйте ещё раз.")
    if response.status_code in (401, 403, 404) or "text/html" in response.headers.get("content-type", ""):
        raise attendance.AttendanceError("Таблица закрыта. Откройте доступ «Все, у кого есть ссылка» (просмотр) "
                                         "и пришлите ссылку снова.")
    if response.status_code != 200:
        raise attendance.AttendanceError("Не получилось скачать таблицу.")
    return attendance.parse_csv(data)


@router.post("/att/roster/preview")
async def att_roster_preview(payload: RosterPreviewPayload) -> dict[str, Any]:
    """Разбор списка без сохранения: староста видит, что получилось, и только потом сохраняет."""
    import base64
    import binascii

    await _cabinet(payload.initData)
    try:
        if payload.source == "text":
            return await run_in_threadpool(attendance.parse_text, payload.text)
        if payload.source == "google":
            return await _google_rows(payload.url)
        try:
            data = base64.b64decode(payload.fileBase64, validate=True)
        except (binascii.Error, ValueError):
            raise attendance.AttendanceError("Файл повреждён при передаче, выберите его ещё раз.")
        return await run_in_threadpool(attendance.parse_file, payload.fileName, data)
    except attendance.AttendanceError as error:
        raise _att_error(error)


class RosterSavePayload(BaseModel):
    initData: InitData
    rows: list[dict[str, str]] = Field(default_factory=list, max_length=attendance.MAX_STUDENTS + 20)


@router.post("/att/roster/save")
async def att_roster_save(payload: RosterSavePayload) -> dict[str, Any]:
    user_id, card = await _cabinet(payload.initData)
    try:
        counts = await run_in_threadpool(attendance.save_roster, card["group"], payload.rows)
    except attendance.AttendanceError as error:
        raise _att_error(error)
    return {"counts": counts, **(await _overview(user_id, card))}


class RosterStudentPayload(BaseModel):
    initData: InitData
    studentId: int
    subgroup: str | None = Field(None, max_length=30)
    remove: bool = False


@router.post("/att/roster/student")
async def att_roster_student(payload: RosterStudentPayload) -> dict[str, Any]:
    user_id, card = await _cabinet(payload.initData)
    try:
        await run_in_threadpool(attendance.update_student, card["group"], payload.studentId,
                                payload.subgroup, payload.remove)
    except attendance.AttendanceError as error:
        raise _att_error(error)
    return await _overview(user_id, card)


async def _access(init_data: str, group: str = "") -> tuple[str, dict[str, Any]]:
    """Журнал: староста и заместитель — своей группы; проверенный преподаватель — только открытые ему предметы.

    У преподавателя группа передаётся в запросе, а предметы — из его области доступа (teachers.scope).
    """
    user_id = await run_in_threadpool(_profile_id, _user(init_data))
    try:
        card = await run_in_threadpool(_leader, user_id)
    except HTTPException as error:
        if error.status_code != 403:
            raise
        card = None
    if card and group in ("", card["group"]):
        return user_id, card
    scope = await run_in_threadpool(teacher_checks.scope, user_id, teacher_checks.INSTITUTION, group) if group else []
    if not scope:
        raise HTTPException(status_code=403, detail="Журнал доступен старосте этой группы или преподавателю, "
                                                    "которому открыт предмет.")
    return user_id, {"group": group, "role": "teacher", "scope": scope}


class JournalPayload(BaseModel):
    initData: InitData
    subjectId: int
    group: str = Field("", max_length=40)      # для преподавателя — группа, где открыт предмет


async def _subject(card: dict[str, Any], subject_id: int) -> dict[str, Any]:
    for subject in await _subjects(card["group"]):
        if subject["id"] == subject_id:
            if card.get("role") == "teacher" and subject["discipline"] not in card["scope"]:
                raise HTTPException(status_code=403, detail="Этот предмет вам не открыт старостой.")
            return subject
    raise HTTPException(status_code=404, detail="Такого предмета в расписании группы нет.")


@router.post("/att/teacher")
async def att_teacher(payload: RolesPayload) -> dict[str, Any]:
    """Журнал преподавателя: его предметы по группам — только те, что открыл староста."""
    user_id = await run_in_threadpool(_profile_id, _user(payload.initData))
    by_group: dict[str, set[str]] = {}
    for grant in await run_in_threadpool(teacher_checks.all_scopes, user_id):
        by_group.setdefault(grant["group"], set()).add(grant["discipline"])
    today = _nsk_today()
    groups = []
    for group, disciplines in sorted(by_group.items()):
        try:
            subjects = await _subjects(group)
        except Exception as error:  # noqa: BLE001 — расписание одной группы не должно прятать остальные
            logging.getLogger(__name__).warning("teacher journal: %s schedule failed: %r", group, error)
            groups.append({"group": group, "unavailable": True, "subjects": []})
            continue
        groups.append({"group": group, "unavailable": False, "subjects": [
            {"id": s["id"], "discipline": s["discipline"], "type": s["type"], "subgroup": s["subgroup"],
             "held": len(attendance.held(s, today)), "total": len(s["occurrences"])}
            for s in subjects if s["discipline"] in disciplines]})
    return {"groups": groups}


@router.post("/att/journal")
async def att_journal(payload: JournalPayload) -> dict[str, Any]:
    _, card = await _access(payload.initData, payload.group)
    subject = await _subject(card, payload.subjectId)
    people = await run_in_threadpool(attendance.roster, card["group"])
    return await run_in_threadpool(attendance.journal, card["group"], subject, people, _nsk_today())


class MarkPayload(BaseModel):
    initData: InitData
    subjectId: int
    date: str = Field(max_length=10)
    start: str = Field(max_length=5)
    studentId: int = 0
    status: Literal["present", "absent", "excused", ""] = ""
    group: str = Field("", max_length=40)


@router.post("/att/mark")
async def att_mark(payload: MarkPayload) -> dict[str, Any]:
    """Одна клетка журнала; ответ — обновлённая строка студента (процент пересчитан)."""
    user_id, card = await _access(payload.initData, payload.group)
    subject = await _subject(card, payload.subjectId)
    people = await run_in_threadpool(attendance.roster, card["group"])
    today = _nsk_today()
    try:
        await run_in_threadpool(attendance.set_mark, card["group"], subject, payload.date, payload.start,
                                payload.studentId, payload.status, f"user:{user_id}", people, today)
    except attendance.AttendanceError as error:
        raise _att_error(error)
    data = await run_in_threadpool(attendance.journal, card["group"], subject, people, today)
    row = next((s for s in data["students"] if s["id"] == payload.studentId), None)
    return {"status": payload.status, "percent": row["percent"] if row else None}


@router.post("/att/column")
async def att_column(payload: MarkPayload) -> dict[str, Any]:
    """«Все были» на одну пару — заполняет пустые клетки столбца."""
    user_id, card = await _access(payload.initData, payload.group)
    subject = await _subject(card, payload.subjectId)
    people = await run_in_threadpool(attendance.roster, card["group"])
    today = _nsk_today()
    try:
        await run_in_threadpool(attendance.set_column, card["group"], subject, payload.date, payload.start,
                                payload.status or "present", f"user:{user_id}", people, today)
    except attendance.AttendanceError as error:
        raise _att_error(error)
    return await run_in_threadpool(attendance.journal, card["group"], subject, people, today)


class AttSettingsPayload(BaseModel):
    initData: InitData
    scheme: str = ""
    mode: str = ""                       # способ отметки для всей группы
    subjectId: int = 0
    tracked: bool | None = None
    subjectMode: str | None = None       # способ у предмета; «» — как у группы
    radius: int = 0                      # радиус отметки по геолокации, метров


@router.post("/att/settings")
async def att_settings(payload: AttSettingsPayload) -> dict[str, Any]:
    user_id, card = await _cabinet(payload.initData)
    try:
        if payload.scheme:
            await run_in_threadpool(attendance.set_scheme, card["group"], payload.scheme)
        if payload.mode:
            await run_in_threadpool(attendance.set_group_mode, card["group"], payload.mode)
        if payload.radius:
            await run_in_threadpool(attendance.set_group_radius, card["group"], payload.radius)
        if payload.subjectId and payload.tracked is not None:
            await run_in_threadpool(attendance.set_tracked, card["group"], payload.subjectId, payload.tracked)
        if payload.subjectId and payload.subjectMode is not None:
            await run_in_threadpool(attendance.set_subject_mode, card["group"], payload.subjectId, payload.subjectMode)
    except attendance.AttendanceError as error:
        raise _att_error(error)
    return await _overview(user_id, card)


class DeputyPayload(BaseModel):
    initData: InitData
    userId: str = Field(max_length=64)
    on: bool


class PointsPayload(BaseModel):
    initData: InitData
    points: list[dict[str, Any]] = Field(default_factory=list, max_length=5)


@router.post("/att/points")
async def att_points(payload: PointsPayload) -> dict[str, Any]:
    """Места отметки по геолокации, выбранные старостой на карте (до трёх). Пусто — корпуса вуза."""
    user_id, card = await _cabinet(payload.initData)
    try:
        await run_in_threadpool(attendance.set_group_points, card["group"], payload.points)
    except attendance.AttendanceError as error:
        raise _att_error(error)
    return await _overview(user_id, card)


@router.post("/att/deputy")
async def att_deputy(payload: DeputyPayload) -> dict[str, Any]:
    """Староста назначает или снимает заместителя (до двух)."""
    import roles_bot

    user_id, card = await _cabinet(payload.initData)
    try:
        target = await run_in_threadpool(roles.set_deputy, payload.userId, user_id, payload.on)
    except roles.RoleError as error:
        raise _role_error(error)
    text = (roles_bot.approved_text(target) if payload.on
            else f"Роль заместителя старосты группы {target['group']} снята. Вы остаётесь подтверждённым студентом.")
    _background(roles_bot.notify(payload.userId, text, menu=True))
    return await _overview(user_id, await run_in_threadpool(_leader, user_id))


# ── Отметка студентом и «Моя посещаемость» ──────────────────────────────────

async def _me(init_data: str) -> tuple[str, dict[str, Any], Optional[dict[str, Any]], str]:
    """Кто отмечается: подтверждённый студент и его строка в списке группы.

    Возвращает (userId, карточка, строка списка или None, причина «нельзя»).
    """
    user_id = await run_in_threadpool(_profile_id, _user(init_data))
    card = await run_in_threadpool(roles.card, user_id)
    if not card or not card["verified"] or card["institution"] != roles.INSTITUTION:
        return user_id, card or {}, None, "not_verified"
    if card["blocked"]:
        return user_id, card, None, "blocked"
    group = card["group"]
    people = await run_in_threadpool(attendance.roster, group)
    if not people:
        return user_id, card, None, "no_roster"
    # Одногруппника могли подтвердить после того, как староста открывал кабинет, — привязываем сейчас.
    members = (await run_in_threadpool(roles.group_members, group))["members"]
    await run_in_threadpool(attendance.link_users, group, members)
    student = await run_in_threadpool(attendance.student_of, group, user_id)
    return user_id, card, student, "" if student else "not_in_roster"


@router.post("/att/me")
async def att_me(payload: RolesPayload) -> dict[str, Any]:
    """Сегодняшние пары студента для кнопки «Отметиться» на главной."""
    _, card, student, reason = await _me(payload.initData)
    if reason:
        return {"state": reason, "group": card.get("group", ""), "classes": []}
    group = card["group"]
    subjects = await _subjects(group)
    mode = await run_in_threadpool(attendance.group_mode, group)
    radius = await run_in_threadpool(attendance.group_radius, group)
    points = await run_in_threadpool(attendance.group_points, group)
    classes = await run_in_threadpool(attendance.my_classes, subjects, student, _nsk_now(), mode, radius, points)
    return {"state": "ok", "group": group, "classes": classes}


class CheckinPayload(BaseModel):
    initData: InitData
    subjectId: int
    date: str = Field(max_length=10)
    start: str = Field(max_length=5)
    code: str = Field("", max_length=8)
    # Геолокация — только для проверки расстояния до корпуса, координаты не сохраняются.
    lat: float | None = None
    lon: float | None = None
    accuracy: float | None = None


@router.post("/att/checkin")
async def att_checkin(payload: CheckinPayload) -> dict[str, Any]:
    user_id, card, student, reason = await _me(payload.initData)
    if reason:
        messages = {"not_verified": "Отмечаться могут подтверждённые студенты.",
                    "blocked": "Отметки для вас отключены администратором.",
                    "no_roster": "Староста ещё не загрузил список группы.",
                    "not_in_roster": "Вас нет в списке группы у старосты — проверьте ФИО или скажите старосте."}
        raise HTTPException(status_code=403, detail=messages[reason])
    group = card["group"]
    subject = await _subject(card, payload.subjectId)
    mode = await run_in_threadpool(attendance.group_mode, group)
    radius = await run_in_threadpool(attendance.group_radius, group)
    points = await run_in_threadpool(attendance.group_points, group)
    location = ({"lat": payload.lat, "lon": payload.lon, "accuracy": payload.accuracy}
                if payload.lat is not None and payload.lon is not None else None)
    try:
        status = await run_in_threadpool(attendance.checkin, group, subject, payload.date, payload.start, student,
                                         payload.code, _nsk_now(), mode, f"user:{user_id}", "sibsutis",
                                         location, radius, points)
    except attendance.AttendanceError as error:
        raise _att_error(error)
    return {"status": status}


@router.post("/att/my")
async def att_my(payload: RolesPayload) -> dict[str, Any]:
    """«Моя посещаемость»: проценты и отметки по каждому предмету."""
    _, card, student, reason = await _me(payload.initData)
    if reason:
        return {"state": reason, "group": card.get("group", ""), "subjects": []}
    group = card["group"]
    subjects = await _subjects(group)
    scheme_name = await run_in_threadpool(attendance.scheme, group)
    stats = await run_in_threadpool(attendance.my_stats, subjects, student, _nsk_today(), scheme_name)
    return {"state": "ok", "group": group, "scheme": scheme_name, "subjects": stats}


class CodePayload(BaseModel):
    initData: InitData
    subjectId: int
    date: str = Field(max_length=10)
    start: str = Field(max_length=5)


@router.post("/att/code")
async def att_code(payload: CodePayload) -> dict[str, Any]:
    """Экран старосты «Код для пары»: текущий код, сколько он ещё действует и сколько уже отметилось."""
    import time as _time

    _, card = await _cabinet(payload.initData)
    group = card["group"]
    subject = await _subject(card, payload.subjectId)
    if not any(e["date"] == payload.date and e["start"] == payload.start for e in subject["occurrences"]):
        raise HTTPException(status_code=404, detail="Такой пары в расписании нет.")
    code, left = await run_in_threadpool(attendance.code_at, group, subject["id"], payload.date, payload.start,
                                         _time.time())
    people = await run_in_threadpool(attendance.roster, group)
    summary = await run_in_threadpool(attendance.today_summary, [subject], people, _nsk_now(),
                                      await run_in_threadpool(attendance.group_mode, group))
    row = next((r for r in summary if r["date"] == payload.date and r["start"] == payload.start), None)
    return {"code": code, "secondsLeft": left, "period": attendance.CODE_PERIOD,
            "present": row["present"] if row else 0, "total": row["total"] if row else 0,
            "open": bool(row and row["open"]), "closes": row["closes"] if row else ""}


class ExportPayload(BaseModel):
    initData: InitData
    subjectId: int = 0          # 0 — все отслеживаемые предметы одним файлом (только у старосты)
    group: str = Field("", max_length=40)


@router.post("/att/export")
async def att_export(payload: ExportPayload) -> dict[str, Any]:
    """Файл Excel: в Telegram бот присылает его в чат, во ВКонтакте — ссылка на скачивание."""
    import secrets
    import time as _time

    user = _user(payload.initData)
    user_id, card = await _access(payload.initData, payload.group)
    group = card["group"]
    if card.get("role") == "teacher":
        if not payload.subjectId:
            raise HTTPException(status_code=403, detail="Преподаватель выгружает журнал по одному предмету.")
        subjects = [await _subject(card, payload.subjectId)]
    else:
        subjects = [s for s in await _subjects(group) if (s["id"] == payload.subjectId if payload.subjectId else s["tracked"])]
        if payload.subjectId and not subjects:
            raise HTTPException(status_code=404, detail="Такого предмета в расписании группы нет.")
    people = await run_in_threadpool(attendance.roster, group)
    today = _nsk_today()
    journals = [await run_in_threadpool(attendance.journal, group, s, people, today) for s in subjects]
    data = await run_in_threadpool(attendance.export_xlsx, group, journals)
    title = subjects[0]["discipline"][:40] if payload.subjectId else "все предметы"
    file_name = f"Посещаемость {group} — {title} {today:%d.%m.%Y}.xlsx".replace("/", " ")
    now = _time.time()
    _drop_old_exports(now)
    while len(_EXPORTS) >= EXPORT_LIMIT:
        _drop_export(next(iter(_EXPORTS)))
    token = secrets.token_urlsafe(24)
    _EXPORTS[token] = (now, file_name, data)
    sent = False
    if user["platform"] == "telegram":
        sent = await telegram_link.send_document(int(user["id"]), file_name, data,
                                                 caption=f"📋 Посещаемость · {group} · {title}")
    return {"url": f"{attendance.FILE_PREFIX}{token}", "fileName": file_name, "sent": sent}


def _drop_export(token: str) -> None:
    _EXPORTS.pop(token, None)
    _EXPORT_FIRST_GET.pop(token, None)


def _drop_old_exports(now: float) -> None:
    for token in [t for t, (at, _, _) in _EXPORTS.items()
                  if now - at > EXPORT_TTL or now - _EXPORT_FIRST_GET.get(t, now) > EXPORT_REPEAT]:
        _drop_export(token)


@router.get("/att/file/{token}")
def att_file(token: str):
    """Скачивание выгрузки по одноразовой ссылке (15 минут, после первого скачивания — ещё минута на повтор).
    Токен — секрет, подпись не нужна."""
    import time as _time
    from urllib.parse import quote

    from fastapi.responses import Response

    now = _time.time()
    _drop_old_exports(now)
    item = _EXPORTS.get(token)
    if not item:
        raise HTTPException(status_code=404, detail="Ссылка устарела — выгрузите файл заново.")
    _EXPORT_FIRST_GET.setdefault(token, now)
    _, file_name, data = item
    return Response(data, media_type="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                    headers={"Content-Disposition": f"attachment; filename*=UTF-8''{quote(file_name)}",
                             "Cache-Control": "no-store"})


# ── Реклама ─────────────────────────────────────────────────────────────────

def _ads_info(platform: str, user_id: int) -> dict[str, Any]:
    # Мини-апп всегда свежий (его отдаёт этот же сервер), поэтому получает все баннеры с полем institutions
    # и сам показывает те, что подходят выбранному вузу: смена вуза не требует нового запроса.
    return promo_banners.public_payload(promo_banners.ads_off(platform, user_id), promo_banners.ALL, platform)


class AdsPayload(BaseModel):
    initData: InitData
    off: bool


@router.post("/ads")
def ads(payload: AdsPayload) -> dict[str, Any]:
    """Студент включает или отключает рекламу в настройках профиля."""
    user = _user(payload.initData)
    promo_banners.set_ads_off(user["platform"], int(user["id"]), payload.off)
    return _ads_info(user["platform"], int(user["id"]))


@router.get("/media/banners/{name}")
def banner_image(name: str) -> FileResponse:
    path = promo_banners.media_path(name)
    if not path:
        raise HTTPException(status_code=404, detail="not found")
    # Имя файла уникально для каждой картинки, поэтому содержимое по адресу не меняется.
    return FileResponse(path, media_type="image/jpeg",
                        headers={"Cache-Control": "public, max-age=2592000, immutable"})


class BannerEventPayload(BaseModel):
    initData: InitData
    id: str = Field(max_length=32)
    kind: Literal["view", "click"]
    visible: bool = False


@router.post("/banner/event")
def banner_event(payload: BannerEventPayload) -> dict[str, Any]:
    user = _user(payload.initData)
    platform, user_id = user["platform"], int(user["id"])
    if not promo_banners.ads_off(platform, user_id):
        promo_banners.record_delivery(payload.id, payload.kind, f"mini:{platform}:{user_id}", platform,
                                      visible=payload.visible)
    return {"ok": True}


# ── Бот Timora в групповых чатах Telegram ───────────────────────────────────

def _telegram_owner(init_data: str) -> int:
    user = _user(init_data)
    if user["platform"] != "telegram":
        raise HTTPException(status_code=400, detail="Добавить бота в чат можно из мини-аппа в Telegram")
    return int(user["id"])


class ChatSettingsPayload(BaseModel):
    initData: InitData
    chatId: int = 0
    institution: str = ""
    group: str = ""
    daily: bool = True
    time: str = "07:00"
    changes: bool = True
    ads: bool = True


def _chat_settings(payload: ChatSettingsPayload) -> dict[str, Any]:
    try:
        return group_chats.normalize_settings(payload.model_dump(), institutions.is_supported)
    except group_chats.ChatSettingsError as error:
        raise HTTPException(status_code=400, detail=str(error))


@router.post("/chats")
async def chats_list(payload: SessionPayload) -> dict[str, Any]:
    owner = _telegram_owner(payload.initData)
    return {"chats": await run_in_threadpool(group_chats.list_chats, owner)}


@router.post("/chats/invite")
async def chats_invite(payload: ChatSettingsPayload) -> dict[str, Any]:
    """Ссылка на стандартный выбор чата Telegram: бот добавляется туда с этими настройками."""
    owner = _telegram_owner(payload.initData)
    settings = _chat_settings(payload)
    username = await telegram_link.bot_username()
    if not username:
        raise HTTPException(status_code=503, detail="Бот сейчас недоступен, попробуйте позже")
    try:
        code = await run_in_threadpool(group_chats.create_invite, owner, settings)
    except group_chats.ChatSettingsError as error:
        raise HTTPException(status_code=400, detail=str(error))
    return {"link": f"https://t.me/{username}?startgroup={code}", "expiresIn": group_chats.INVITE_TTL}


@router.post("/chats/update")
async def chats_update(payload: ChatSettingsPayload) -> dict[str, Any]:
    owner = _telegram_owner(payload.initData)
    settings = _chat_settings(payload)
    chat = await run_in_threadpool(group_chats.update_chat, owner, payload.chatId, settings)
    if not chat:
        raise HTTPException(status_code=404, detail="Чат не найден — возможно, бота уже убрали")
    return {"chat": chat}


class ChatRemovePayload(BaseModel):
    initData: InitData
    chatId: int


@router.post("/chats/remove")
async def chats_remove(payload: ChatRemovePayload) -> dict[str, Any]:
    """Бот выходит из чата и перестаёт в него писать."""
    owner = _telegram_owner(payload.initData)
    if not await run_in_threadpool(group_chats.owns_chat, owner, payload.chatId):
        raise HTTPException(status_code=404, detail="Чат не найден — возможно, бота уже убрали")
    await group_chats.send_to_chat(payload.chatId, "sendMessage", {
        "text": "👋 Бота Timora убрали из этого чата. Вернуть его можно в мини-аппе Timora → Профиль."})
    await group_chats._telegram("leaveChat", {"chat_id": payload.chatId})
    await run_in_threadpool(group_chats.deactivate, payload.chatId)
    return {"ok": True}


# ── Курсы ЭИОС (eios.sibsutis.ru) ───────────────────────────────────────────
# Материалы, файлы и тесты Moodle. Логика — в eios_moodle; здесь только проверка
# подписи мессенджера и перевод ошибок ЭИОС в понятные ответы.

EIOS_INSTITUTION = "sibsutis"


def _eios_fail(error: Exception) -> JSONResponse:
    """Ошибка ЭИОС → понятный ответ. Коды согласованы с остальным бэкендом (оценки, задания):
    429 eios_throttled — слишком много неверных входов; 403 eios_mobile_api_closed / eios_no_access —
    ЭИОС не пускает эту учётную запись в API приложений; 502 eios_unavailable — ЭИОС не отвечает
    (те же строки, что native_api.EIOS_*; константы оттуда не импортировать — круговой импорт).
    «Неверный пароль» (400 auth) и «ключ устарел» (409 login) оставлены прежними: на них завязаны
    существующие клиенты и тесты (tests/test_eios_moodle.py, MiniAppEiosTests)."""
    if isinstance(error, eios_moodle.MoodleTokenExpired):
        return JSONResponse({"detail": str(error), "code": "login"}, status_code=409)
    if isinstance(error, eios_moodle.MoodleAuthError):
        return JSONResponse({"detail": str(error), "code": "auth"}, status_code=400)
    if isinstance(error, eios_moodle.MoodleThrottled):
        # Слишком много неверных входов — не «неверный пароль» и не сбой: ждём, не просим войти заново.
        return JSONResponse({"detail": str(error), "code": "eios_throttled"}, status_code=429,
                            headers={"Retry-After": "60"})
    if isinstance(error, eios_moodle.MoodleNoAccess):
        # Не сбой сервера, а отказ именно этой учётной записи: закрытый вузом мобильный API отличаем
        # от того, что студент исправляет сам на сайте (подтвердить почту, принять соглашение).
        return JSONResponse({"detail": str(error) or eios_moodle.NO_MOBILE_ACCESS,
                             "code": eios_moodle.refusal_code(error)}, status_code=403)
    if isinstance(error, eios_moodle.MoodleError):
        if error.code == "needpassword":
            # Пароль конкретного теста — доменный код, его ждёт экран теста (как в eios_app._fail).
            return JSONResponse({"detail": str(error), "code": error.code}, status_code=409)
        return JSONResponse({"detail": str(error) or "ЭИОС не ответил", "code": "eios_unavailable"},
                            status_code=502)
    log.exception("ЭИОС: непредвиденная ошибка")
    return JSONResponse({"detail": "Не удалось получить данные ЭИОС. Попробуйте ещё раз."}, status_code=502)


async def _eios(init_data: str, work: Callable) -> Any:
    owner = eios_moodle.owner_key(_user(init_data))
    try:
        return await work(owner)
    except eios_moodle.MoodleError as error:
        return _eios_fail(error)


def _eios_status(owner: str) -> dict[str, Any]:
    saved = eios_moodle.session(owner)
    return {
        "connected": bool(saved),
        "fullname": saved["fullname"] if saved else "",
        "username": saved["username"] if saved else "",
        "institution": EIOS_INSTITUTION,
        "forgotUrl": eios_moodle.FORGOT_URL,
        "site": eios_moodle.BASE,
    }


class EiosLoginPayload(BaseModel):
    initData: InitData
    institution: str = EIOS_INSTITUTION
    username: str = Field("", max_length=200)
    password: str = Field("", max_length=500)


class EiosCoursePayload(BaseModel):
    initData: InitData
    course: int


class EiosModulePayload(BaseModel):
    initData: InitData
    course: int
    cmid: int


class EiosQuizPayload(BaseModel):
    initData: InitData
    quiz: int
    password: str = Field("", max_length=200)


class EiosAttemptPayload(BaseModel):
    initData: InitData
    quiz: int
    attempt: int
    page: int = 0
    password: str = Field("", max_length=200)


class EiosSavePayload(EiosAttemptPayload):
    data: list[dict[str, Any]] = []
    finish: bool = False
    timeup: bool = False
    # Страница, которую показать после сохранения: один запрос вместо двух.
    goto: int = -1


@router.post("/eios/status")
async def eios_status(payload: SessionPayload) -> dict[str, Any]:
    owner = eios_moodle.owner_key(_user(payload.initData))
    return await run_in_threadpool(_eios_status, owner)


def _eios_account_session(account: str) -> dict[str, Any]:
    """Сеанс аккаунта ЭИОС (логин, ключ, ФИО) по ключу из run_with_account. Без USER_DATA_KEY
    ключ одноразовый и живёт только в памяти (та же пара «сеанс/память», что у _owner_call)."""
    found = eios_moodle.session(account)
    if not found:
        found = eios_moodle._MEM_SESSIONS.get(account)
    if not found:
        raise eios_moodle.MoodleError("Не удалось войти в ЭИОС. Попробуйте ещё раз.")
    return found


@router.post("/eios/login")
async def eios_login(payload: EiosLoginPayload) -> Any:
    if payload.institution != EIOS_INSTITUTION:
        raise HTTPException(status_code=400, detail="Для этого вуза вход в ЭИОС пока не подключён")
    owner = eios_moodle.owner_key(_user(payload.initData))
    # Свежий вход login() сам проверяет ключ запросом site_info. Если же ключ аккаунта уже был в
    # памяти (run_with_account переиспользует его) — проверяем его сами: иначе мёртвый ключ копируется
    # снова при каждом «войти заново», и студент ходит по кругу «войдите заново».
    had_session = bool(await run_in_threadpool(
        eios_moodle.session, eios_moodle.account_owner(payload.username, payload.password)))

    async def work(account: str):
        # Ключ аккаунта создан/найден run_with_account; копируем сеанс студенту —
        # материалы курсов открываются без повторного входа.
        found = await run_in_threadpool(_eios_account_session, account)
        fullname = found["fullname"] or ""
        if had_session:
            info = await eios_moodle.call(found["token"], "core_webservice_get_site_info")
            fullname = str(info.get("fullname") or fullname)
        await run_in_threadpool(eios_moodle.save_session, owner, found["username"], found["token"],
                                found["userid"], fullname)
        return await run_in_threadpool(_eios_status, owner)

    # Та же память отказов, что у оценок и заданий (run_with_account): после отказа «этой учётной
    # записи нельзя» повторные входы не ходят в вуз с паролем студента — студенту сразу спокойный ответ.
    try:
        return await eios_moodle.run_with_account(payload.username, payload.password, work)
    except eios_moodle.MoodleError as error:
        return _eios_fail(error)


@router.post("/eios/logout")
async def eios_logout(payload: SessionPayload) -> dict[str, Any]:
    owner = eios_moodle.owner_key(_user(payload.initData))
    await run_in_threadpool(eios_moodle.drop_session, owner)
    return await run_in_threadpool(_eios_status, owner)


@router.post("/eios/courses")
async def eios_courses(payload: SessionPayload) -> Any:
    async def work(owner: str):
        return {"courses": await eios_moodle.courses(owner)}
    return await _eios(payload.initData, work)


@router.post("/eios/course")
async def eios_course(payload: EiosCoursePayload) -> Any:
    return await _eios(payload.initData, lambda owner: eios_moodle.course(owner, payload.course))


@router.post("/eios/page")
async def eios_page(payload: EiosModulePayload) -> Any:
    return await _eios(payload.initData, lambda owner: eios_moodle.page(owner, payload.course, payload.cmid))


@router.post("/eios/assign")
async def eios_assign(payload: EiosModulePayload) -> Any:
    return await _eios(payload.initData, lambda owner: eios_moodle.assignment(owner, payload.course, payload.cmid))


@router.post("/eios/module")
async def eios_module(payload: EiosModulePayload) -> Any:
    return await _eios(payload.initData, lambda owner: eios_moodle.module_info(owner, payload.course, payload.cmid))


@router.post("/eios/quiz")
async def eios_quiz(payload: EiosModulePayload) -> Any:
    return await _eios(payload.initData, lambda owner: eios_moodle.quiz(owner, payload.course, payload.cmid))


@router.post("/eios/quiz/start")
async def eios_quiz_start(payload: EiosQuizPayload) -> Any:
    return await _eios(payload.initData, lambda owner: eios_moodle.start_attempt(owner, payload.quiz, payload.password))


@router.post("/eios/quiz/page")
async def eios_quiz_page(payload: EiosAttemptPayload) -> Any:
    return await _eios(payload.initData, lambda owner: eios_moodle.attempt_page(
        owner, payload.quiz, payload.attempt, payload.page, payload.password))


@router.post("/eios/quiz/save")
async def eios_quiz_save(payload: EiosSavePayload) -> Any:
    """Сохраняет ответы страницы. После завершения сразу отдаёт разбор попытки,
    иначе — страницу goto (если попросили)."""
    async def work(owner: str):
        saved = await eios_moodle.save_attempt(owner, payload.attempt, payload.data, finish=payload.finish,
                                               timeup=payload.timeup, password=payload.password)
        if payload.finish or saved["state"] in ("finished", "abandoned"):
            return {"state": saved["state"], "review": await eios_moodle.review(owner, payload.quiz, payload.attempt)}
        if payload.goto >= 0:
            return {"state": saved["state"], "page": await eios_moodle.attempt_page(
                owner, payload.quiz, payload.attempt, payload.goto, payload.password)}
        return saved
    return await _eios(payload.initData, work)


@router.post("/eios/quiz/review")
async def eios_quiz_review(payload: EiosAttemptPayload) -> Any:
    return await _eios(payload.initData, lambda owner: eios_moodle.review(owner, payload.quiz, payload.attempt))


@router.get("/eios/file/{ref}/{name}")
async def eios_file(ref: str, name: str, request: Request, dl: int = 0) -> Any:
    """Файл или картинка курса. Открывается тегом <img> и внешним браузером, поэтому
    подписи мессенджера здесь нет — доступ даёт сама зашифрованная ссылка."""
    opened = eios_moodle.open_link(ref)
    if not opened:
        raise HTTPException(status_code=404, detail="Ссылка устарела — откройте материал заново")
    owner, url = opened
    try:
        status, upstream, body = await eios_moodle.open_file(owner, url, request.headers.get("range", ""))
    except eios_moodle.MoodleTokenExpired:
        raise HTTPException(status_code=410, detail="Войдите в ЭИОС заново")
    except eios_moodle.MoodleError as error:
        raise HTTPException(status_code=502, detail=str(error))
    if status == 404:
        raise HTTPException(status_code=404, detail="Файл недоступен")
    from urllib.parse import unquote as _unquote

    headers = eios_moodle.response_headers(upstream.get("Content-Type", ""), _unquote(name)[:160], bool(dl), upstream)
    return StreamingResponse(body, status_code=status, headers=headers, media_type=headers["Content-Type"])


# ── Сторонние приложения: «Войти через Timora» (developer_api.py) ─────────────

class ConnectPayload(BaseModel):
    initData: InitData
    code: str = Field(max_length=20)
    allow: bool = False


class ConnectionRevokePayload(BaseModel):
    initData: InitData
    id: str = Field(max_length=20)


class ConnectionsPayload(BaseModel):
    initData: InitData


def _account_id(user: dict[str, Any]) -> str:
    """Аккаунт Timora того, кто открыл мини-апп (Telegram или ВКонтакте); нет — создаём, как при первом входе."""
    if user["platform"] == "app":
        return str(user.get("profileId") or "")
    identity = {"vk_user_id": int(user["id"])} if user["platform"] == "vk" else {"tg_user_id": int(user["id"])}
    found = users.profile(identity) or users.sync(identity, {})
    return str(found.get("id") or "")


@router.post("/connect/info")
def connect_info(payload: ConnectPayload) -> dict[str, Any]:
    _user(payload.initData)
    info = developer_api.connect_info(payload.code)
    if not info:
        raise HTTPException(status_code=404, detail="Код не найден или уже истёк — попросите приложение показать новый")
    return info


@router.post("/connect/decide")
def connect_decide(payload: ConnectPayload) -> dict[str, Any]:
    account = _account_id(_user(payload.initData))
    try:
        return developer_api.connect_decide(payload.code, account, payload.allow)
    except developer_api.DeveloperError as error:
        raise HTTPException(status_code=400, detail=str(error))


@router.post("/connections")
def connections(payload: ConnectionsPayload) -> dict[str, Any]:
    return {"items": developer_api.connections(_account_id(_user(payload.initData)))}


@router.post("/connections/revoke")
def connections_revoke(payload: ConnectionRevokePayload) -> dict[str, Any]:
    account = _account_id(_user(payload.initData))
    ok = developer_api.disconnect(payload.id, account)
    return {"ok": ok, "items": developer_api.connections(account)}


# Timora ID uses the shared account database and signed Telegram identity.
import timora_id_profile

PUBLIC_PATHS |= {"/api/mini/id-profile/apple/callback"}
timora_id_profile.register(router)
