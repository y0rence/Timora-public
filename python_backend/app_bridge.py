"""
Посещаемость, кабинет старосты и заметки к парам для приложения iOS.

Мини-апп ходит в /api/mini/* с подписью Telegram или ВКонтакте. Приложению нужны те же
возможности, но оно подтверждает себя токеном устройства. Мост /api/app/<путь> вызывает
тот же обработчик мини-аппа, подставив профиль владельца устройства вместо подписи: логика,
проверки прав и тексты ошибок одни на все платформы. Чужие данные так не получить — профиль
берётся только из проверенного токена, а не из тела запроса.
"""

from __future__ import annotations

import logging
import typing
from typing import Any

from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel, Field, ValidationError
from starlette.concurrency import run_in_threadpool

import mini_app
import users

log = logging.getLogger("native-api.app-bridge")

BRIDGED = (
    "/roles", "/roles/settings", "/roles/apply", "/roles/group", "/roles/decide",
    "/roles/invite", "/roles/approve_roster", "/roles/revoke",
    "/att/overview", "/att/roster/preview", "/att/roster/save", "/att/roster/student", "/att/journal",
    "/att/mark", "/att/column", "/att/settings", "/att/points", "/att/deputy", "/att/export",
    "/att/me", "/att/checkin", "/att/my", "/att/code",
    "/notes/list", "/notes/save", "/notes/delete",
    "/sheets/list", "/sheets/add", "/sheets/update", "/sheets/remove", "/sheets/view",
    "/sheets/group/list", "/sheets/group/add", "/sheets/group/remove",
    "/friends/list", "/friends/request", "/friends/answer", "/friends/remove", "/friends/avatar",
    "/retakes/subscriptions", "/retakes/subscribe",
    "/lessons/list", "/lessons/save", "/lessons/delete",
    # Преподаватель (teachers.py): проверка через ЭИОС, приглашения, журналы; у старосты — приглашения и доступы.
    "/teacher", "/teacher/verify", "/teacher/answer", "/teacher/invite", "/teacher/group", "/teacher/revoke",
    "/att/teacher",
    "/sync/settings", "/sync/avatar", "/sync/language",
)

router = APIRouter(prefix="/api/app", tags=["app"])


def device_profile(device: str) -> str:
    """Профиль владельца устройства; у нового устройства — создаём пустой."""
    found = users.profile({"device_id": device})
    if found and found.get("id"):
        return found["id"]
    created = users.sync({"device_id": device}, {})
    if not created.get("id"):
        raise HTTPException(status_code=503, detail="Профиль временно недоступен, попробуйте позже.")
    return created["id"]


def _payload_model(endpoint: Any) -> type[BaseModel]:
    hints = typing.get_type_hints(endpoint)
    return next(value for name, value in hints.items() if name != "return")


def _bridge(endpoint: Any, model: type[BaseModel]):
    async def handler(request: Request) -> Any:
        device = request.scope.get("timora_device")
        if not device:
            raise HTTPException(status_code=401, detail="session token required")
        try:
            body = await request.json()
        except ValueError:
            raise HTTPException(status_code=400, detail="invalid JSON") from None
        if not isinstance(body, dict):
            raise HTTPException(status_code=400, detail="invalid JSON")
        try:
            payload = model.model_validate({**body, "initData": ""})
        except ValidationError as error:
            raise HTTPException(status_code=422, detail=error.errors(include_url=False, include_context=False,
                                                                     include_input=False)) from None
        profile_id = await run_in_threadpool(device_profile, device)
        token = mini_app.APP_PROFILE.set(profile_id)
        try:
            return await endpoint(payload)
        finally:
            mini_app.APP_PROFILE.reset(token)

    handler.__name__ = f"app_{endpoint.__name__}"
    return handler


# ── Фото профиля из приложения: выбрано в галерее — главнее фото из мессенджеров ──

class AvatarUploadPayload(BaseModel):
    image: str = Field(max_length=3 * 1024 * 1024)   # JPEG или PNG в base64, не больше 2 МБ


def _device_or_401(request: Request) -> str:
    device = request.scope.get("timora_device")
    if not device:
        raise HTTPException(status_code=401, detail="session token required")
    return device


@router.post("/sync/avatar/upload")
async def avatar_upload(payload: AvatarUploadPayload, request: Request) -> dict[str, Any]:
    import base64
    import binascii

    import profile_sync

    profile_id = await run_in_threadpool(device_profile, _device_or_401(request))
    if len(payload.image) > profile_sync.MAX_AVATAR_BYTES * 4 // 3 + 16:
        raise HTTPException(status_code=400, detail="Фото больше 2 МБ.")
    try:
        data = base64.b64decode(payload.image, validate=True)
        version = await run_in_threadpool(profile_sync.upload_avatar, profile_id, data)
    except (binascii.Error, ValueError):
        raise HTTPException(status_code=400, detail="Фото повреждено при передаче.") from None
    except profile_sync.SyncError as error:
        raise HTTPException(status_code=400, detail=str(error)) from None
    return {"version": version}


@router.post("/sync/avatar/delete")
async def avatar_delete(request: Request) -> dict[str, Any]:
    import profile_sync

    profile_id = await run_in_threadpool(device_profile, _device_or_401(request))
    await run_in_threadpool(profile_sync.delete_avatar, profile_id)
    return {"ok": True}


for _route in list(mini_app.router.routes):
    _path = getattr(_route, "path", "")[len("/api/mini"):]
    if _path in BRIDGED and "POST" in getattr(_route, "methods", ()):
        router.add_api_route(_path, _bridge(_route.endpoint, _payload_model(_route.endpoint)), methods=["POST"])

MISSING = sorted(set(BRIDGED) - {getattr(route, "path", "")[len("/api/app"):] for route in router.routes})
if MISSING:                                     # переименовали обработчик мини-аппа — узнаем при запуске
    raise RuntimeError(f"app_bridge: нет обработчиков для {MISSING}")
