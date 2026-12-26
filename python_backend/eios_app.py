"""Курсы ЭИОС СибГУТИ (eios.sibsutis.ru) — маршруты для приложения iPhone/iPad.

Тот же доступ, что у мини-аппов (/api/mini/eios/*), но по токену устройства: приложение
приходит с данными ЭИОС, которые уже использует для оценок (пароль — из Keychain или
сохранённый на сервере). В ЭИОС заходит сам сервер через свои прокси и отдаёт готовые
данные — студенту не нужно открывать сайт вуза, который доступен не из всех сетей.

Ничего не обходим: вход — официальный API мобильного приложения Moodle (eios_moodle.py),
данные — учётной записи самого студента. Всё содержимое идёт через наш прокси: файлы —
по подписанным ссылкам /api/mini/eios/file/…, HTML очищен (eios_moodle.clean_html).

Проверку данных ЭИОС устройства делает native_api (_certificate_credentials): чужой
логин не получит сохранённый пароль другого аккаунта. Хук подключается в HOOKS.
"""
from __future__ import annotations

import logging
from typing import Any, Awaitable, Callable

from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field

import eios_moodle

log = logging.getLogger("native-api.eios-app")

router = APIRouter(prefix="/api/eios")

EIOS_INSTITUTION = "sibsutis"

# Заполняет native_api: credentials(request, payload) -> (login, password, institution).
HOOKS: dict[str, Callable[..., Any]] = {}


def _fail(error: Exception) -> JSONResponse:
    """Ошибка ЭИОС → понятный ответ с кодом (код нужен экрану теста: «нужен пароль»)."""
    if isinstance(error, eios_moodle.MoodleTokenExpired):
        return JSONResponse({"detail": str(error), "code": "login"}, status_code=409)
    if isinstance(error, eios_moodle.MoodleThrottled):
        # Слишком много неверных входов — это не «сессия отозвана», повторный вход не поможет.
        return JSONResponse({"detail": str(error), "code": "throttled"}, status_code=429,
                            headers={"Retry-After": "60"})
    if isinstance(error, eios_moodle.MoodleAuthError):
        return JSONResponse({"detail": str(error), "code": "auth"}, status_code=401)
    if isinstance(error, eios_moodle.MoodleNoAccess):
        return JSONResponse({"detail": str(error) or eios_moodle.NO_MOBILE_ACCESS,
                             "code": error.code or "noaccess"}, status_code=403)
    if isinstance(error, eios_moodle.MoodleError):
        status = 409 if error.code == "needpassword" else 502
        return JSONResponse({"detail": str(error) or "ЭИОС не ответил", "code": error.code}, status_code=status)
    log.exception("ЭИОС: непредвиденная ошибка")
    return JSONResponse({"detail": "Не удалось получить данные ЭИОС. Попробуйте ещё раз."}, status_code=502)


async def _credentials(request: Request, payload) -> tuple[str, str]:
    """Данные ЭИОС этого устройства; вуз — только СибГУТИ (у него Moodle)."""
    resolver = HOOKS.get("credentials")
    if resolver is None:
        raise HTTPException(status_code=503, detail="Курсы ЭИОС временно недоступны")
    login, password, institution = await resolver(request, payload)
    if (institution or "").strip().lower() != EIOS_INSTITUTION:
        raise HTTPException(status_code=404, detail="Для этого вуза курсы ЭИОС пока не подключены")
    return login, password


async def _run(request: Request, payload, work: Callable[[str], Awaitable[Any]], *, force: bool = False) -> Any:
    """work(owner) с ключом студента; ошибки ЭИОС переводим в ответы с кодом."""
    login, password = await _credentials(request, payload)
    try:
        result = await eios_moodle.run_with_account(login, password, work, force=force)
    except eios_moodle.MoodleError as error:
        return _fail(error)
    _trust(request, payload, login)
    return result


def _trust(request: Request, payload, login: str) -> None:
    """Вуз принял данные ЭИОС устройства — native_api запоминает устройство (как после /api/auth/check)."""
    trusted = HOOKS.get("trusted")
    if trusted is not None:
        trusted(request, payload, login, EIOS_INSTITUTION)


class EiosCredentials(BaseModel):
    login: str = Field(max_length=200)
    password: str = Field(max_length=500)
    institution: str = ""


class WorkPayload(EiosCredentials):
    force: bool = False


class CoursePayload(EiosCredentials):
    course: int


class ModulePayload(EiosCredentials):
    course: int
    cmid: int


class QuizPayload(EiosCredentials):
    quiz: int
    password: str = Field("", max_length=500)
    # Старые клиенты использовали «password» для пароля теста. Новый клиент всегда
    # присылает «quiz_password» (даже пустой), оставляя «password» для входа в ЭИОС.
    quiz_password: str | None = Field(None, max_length=200)

    def eios_credentials(self) -> EiosCredentials:
        return EiosCredentials(login=self.login, password=self.password if self.quiz_password is not None else "",
                               institution=self.institution)

    def access_password(self) -> str:
        return self.password if self.quiz_password is None else self.quiz_password


class AttemptPayload(QuizPayload):
    attempt: int
    page: int = 0


class SavePayload(AttemptPayload):
    data: list[dict[str, Any]] = []
    finish: bool = False
    timeup: bool = False
    # Страница, которую показать после сохранения: один запрос вместо двух.
    goto: int = -1


@router.post("/work")
async def eios_work(payload: WorkPayload, request: Request) -> Any:
    """Все задания и тесты из всех курсов с состоянием + список курсов («Мои курсы»)."""
    login, password = await _credentials(request, payload)
    try:
        found = await eios_moodle.work_list(login, password, force=payload.force)
    except eios_moodle.MoodleError as error:
        return _fail(error)
    _trust(request, payload, login)
    return found


@router.post("/course")
async def eios_course(payload: CoursePayload, request: Request) -> Any:
    """Разделы курса с материалами: файлы, папки, страницы, ссылки, задания и тесты."""
    return await _run(request, payload, lambda owner: eios_moodle.course(owner, payload.course))


@router.post("/page")
async def eios_page(payload: ModulePayload, request: Request) -> Any:
    """Страница или книга курса — готовый очищенный HTML."""
    return await _run(request, payload, lambda owner: eios_moodle.page(owner, payload.course, payload.cmid))


@router.post("/assign")
async def eios_assign(payload: ModulePayload, request: Request) -> Any:
    """Задание: условие, файлы, срок, состояние сдачи, оценка и комментарий преподавателя."""
    return await _run(request, payload, lambda owner: eios_moodle.assignment(owner, payload.course, payload.cmid))


@router.post("/module")
async def eios_module(payload: ModulePayload, request: Request) -> Any:
    return await _run(request, payload, lambda owner: eios_moodle.module_info(owner, payload.course, payload.cmid))


@router.post("/quiz")
async def eios_quiz(payload: ModulePayload, request: Request) -> Any:
    """Тест: условия, попытки и оценки, можно ли начать или продолжить."""
    result = await _run(request, payload, lambda owner: eios_moodle.quiz(owner, payload.course, payload.cmid))
    return {**result, "separateQuizPassword": True} if isinstance(result, dict) else result


@router.post("/quiz/start")
async def eios_quiz_start(payload: QuizPayload, request: Request) -> Any:
    return await _run(request, payload.eios_credentials(),
                      lambda owner: eios_moodle.start_attempt(owner, payload.quiz, payload.access_password()))


@router.post("/quiz/page")
async def eios_quiz_page(payload: AttemptPayload, request: Request) -> Any:
    return await _run(request, payload.eios_credentials(), lambda owner: eios_moodle.attempt_page(
        owner, payload.quiz, payload.attempt, payload.page, payload.access_password()))


@router.post("/quiz/save")
async def eios_quiz_save(payload: SavePayload, request: Request) -> Any:
    """Сохраняет ответы страницы. После завершения сразу отдаёт разбор попытки,
    иначе — страницу goto (если попросили)."""

    async def work(owner: str) -> Any:
        saved = await eios_moodle.save_attempt(owner, payload.attempt, payload.data, finish=payload.finish,
                                               timeup=payload.timeup, password=payload.access_password())
        if payload.finish or saved["state"] in ("finished", "abandoned"):
            return {"state": saved["state"],
                    "review": await eios_moodle.review(owner, payload.quiz, payload.attempt)}
        if payload.goto >= 0:
            return {"state": saved["state"], "page": await eios_moodle.attempt_page(
                owner, payload.quiz, payload.attempt, payload.goto, payload.access_password())}
        return saved

    return await _run(request, payload.eios_credentials(), work)


@router.post("/quiz/review")
async def eios_quiz_review(payload: AttemptPayload, request: Request) -> Any:
    return await _run(request, payload, lambda owner: eios_moodle.review(owner, payload.quiz, payload.attempt))
