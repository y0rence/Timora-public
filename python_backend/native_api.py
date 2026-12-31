from __future__ import annotations

import hashlib
import hmac
import asyncio
import csv
import importlib
import json
import logging
import os
import re
import sqlite3
import shutil
import time
from collections import OrderedDict
from datetime import date, datetime, timedelta, timezone
from typing import Any, Literal, NoReturn, Optional
from urllib.parse import urlencode
from uuid import uuid4

import httpx
import eios_client
import institutions
import ai_limits
import runtime_config
import retakes as retakes_service
import telegram_link as telegram_link_service
import ai_chat as ai_chat_service
import developer_api
import developer_docs
import website
import eios_moodle
import eios_app
import ngmu_eios
import ngmu_certificates
import certificate_flow
import geo_ru
import mini_cors
import mini_app
import mini_study
import app_bridge
import textbooks
import study_practice
import mind_tutor
import schedule_digest
import schedule_normalize
import scrape_guard
import translate
import bot_i18n
import channel_relay
import schedule_changes
import teachers as teacher_checks
import bot_keyboard
import usage_stats
import attendance
import notes
import study_sheets
import friends as friends_service
import retake_reminders
import group_lessons
import audit_chain
import client_versions
import security_alerts
import cert_bot
import client_errors
import grades_cache
import grades_watch
import profile_sync
import email_bind
import push
import promo_banners
import roles
import group_chats
import vk_group_chats
import vk_link as vk_link_service
import places as places_service
import users as users_service
import sessions as sessions_service
import social_auth
from security import RequestSizeLimitMiddleware, rate_allowed
import audit as audit_service
from bs4 import BeautifulSoup
from fastapi import Depends, FastAPI, HTTPException, Query, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse, RedirectResponse, Response, StreamingResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field
import field_crypto
import log_privacy
import sqlite_db
from input_rules import Email, Login, Password, PersonName, Short, TelegramUsername, Text

app = FastAPI(title="Sibutki Native API")


@app.exception_handler(RequestValidationError)
async def invalid_request(_request: Request, error: RequestValidationError) -> JSONResponse:
    # Pydantic errors carry the submitted values, including passwords, tokens and files.
    return JSONResponse(status_code=422, content={"detail": [
        {"loc": item["loc"], "type": item["type"],
         "msg": "Некорректное значение" if item["type"] == "value_error" else item["msg"]}
        for item in error.errors()
    ]})


# ATH-5-01: подпись запуска мини-аппа верна, но устарела — 401 с кодом init_data_expired (мини-апп перезагружает
# страницу). Держим рядом с проверкой (mini_app.LaunchExpired), чтобы клиент всегда получал код, а не только detail.
app.add_exception_handler(mini_app.LaunchExpired, mini_app.launch_expired_answer)

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log_privacy.install()   # почта, токены, пароли в логах маскируются
logging.getLogger("httpx").setLevel(logging.WARNING)
log = logging.getLogger("native-api")

# --- API-key protection (enforced only when IOS_BACKEND_API_KEY is set) ---
_OPEN_PATHS = ("/health", "/health/ready", "/api/session/start")
_RL = OrderedDict()


def _rate_ok(ip: str, limit: int = 300, window: int = 60) -> bool:
    return rate_allowed(_RL, ip, limit, window)


# Дорогие эндпоинты со своими лимитами: запрос к модели стоит денег, а ЭИОС — медленный
# и его легко перегрузить. Ключ API вшит в мобильный клиент, то есть публичен по природе,
# поэтому защита от злоупотреблений держится на лимитах, а не только на ключе.
_COSTLY_LIMITS: dict[str, tuple[int, int]] = {
    "/api/ai/chat": (20, 3600),        # 20 запросов в час с одного адреса
    # Отчёты о падениях (client_errors.py): клиент в цикле падений не должен заваливать сервер.
    "/api/diag/error": (30, 3600),
    "/api/mini/diag": (30, 3600),
    "/api/ai/stream": (40, 3600),      # стрим — тот же лимит по смыслу
    # Проверка своего ключа AI: каждый вызов — исходящий запрос на адрес из тела, не даём делать из сервера прокси.
    "/api/ai/models": (30, 3600),
    "/api/grades": (30, 3600),
    "/api/mini/grades": (30, 3600),
    "/api/mini/profile": (30, 3600),
    # Вход в курсы ЭИОС: пароль уходит на сайт вуза — перебор не пропускаем.
    "/api/mini/eios/login": (10, 3600),
    "/api/certificates": (20, 3600),
    "/api/certificates/list": (20, 3600),
    # Несданные задания и тесты: вход в курсы ЭИОС и обход всех курсов — дорого для сайта вуза.
    "/api/eios/deadlines": (40, 3600),
    # Курсы ЭИОС в приложении (eios_app.py): обход всех курсов — дорого, остальное — чтение через прокси.
    # Сохранение страницы теста — при каждом переходе между страницами, поэтому лимит щедрее.
    "/api/eios/work": (40, 3600),
    "/api/eios/course": (240, 3600),
    "/api/eios/page": (240, 3600),
    "/api/eios/assign": (120, 3600),
    "/api/eios/module": (240, 3600),
    "/api/eios/quiz": (240, 3600),
    "/api/eios/quiz/start": (40, 3600),
    "/api/eios/quiz/page": (600, 3600),
    "/api/eios/quiz/save": (600, 3600),
    "/api/eios/quiz/review": (240, 3600),
    "/api/mini/certificates": (30, 3600),
    # Заявка с кодом группы: вместе с общим лимитом неверных кодов не даёт перебирать коды.
    "/api/mini/roles/apply": (30, 3600),
    "/api/app/roles/apply": (30, 3600),
    "/api/mini/certificates/order": (10, 3600),
    "/api/auth/check": (20, 3600),
    "/api/telegram/link": (30, 3600),
    "/api/vk/link": (30, 3600),
    "/api/vk/exchange": (30, 3600),
    "/api/route": (120, 3600),
    "/api/mini/route": (120, 3600),
    "/api/account/sync": (60, 3600),
    "/api/account/me": (120, 3600),
    "/api/account/forget": (10, 3600),
    "/api/account/consent": (30, 3600),
    # Промокод расширяет лимит ИИ: пять попыток в час на аккаунт хватает человеку (с опечатками),
    # но не перебору кодов. Новое устройство заводится бесплатно, поэтому перебор шёл бы десятками
    # устройств — отсюда и лимит на подсеть.
    "/api/ai/promo": (5, 3600),
    # Вход через Google, Яндекс и Apple: каждая попытка — запросы к провайдеру.
    "/api/oauth/start": (40, 3600),
    "/api/oauth/finish": (60, 3600),
    "/api/oauth/google/callback": (40, 3600),
    "/api/oauth/yandex/callback": (40, 3600),
    "/api/auth/apple": (40, 3600),
    "/api/auth/email/start": (15, 3600),
    "/api/auth/email/confirm": (35, 3600),
    # Новый токен устройства — одна установка приложения. Больше 60 в час с адреса — это не студенты,
    # а сбор токенов в обход личных лимитов (в том числе лимита разных расписаний, scrape_guard.py).
    "/api/session/start": (60, 3600),
    # Открытое API: личные данные из ЭИОС — на каждого студента отдельно, «Войти через Timora» — на приложение.
    "/api/v1/me/grades": (30, 3600),
    "/api/v1/me/deadlines": (40, 3600),
    "/api/v1/me/certificates": (20, 3600),
    "/api/v1/connect/start": (600, 3600),
    "/api/account/connect/info": (60, 3600),
    "/api/account/connect/decide": (30, 3600),
    "/api/mini/connect/info": (60, 3600),
    "/api/mini/connect/decide": (30, 3600),
    # Сайт: ответ на опрос уходит владельцу в Telegram — с одного адреса не чаще 6 раз в час.
    "/api/site/survey": (6, 3600),
    # Записи, которые видят другие или которые копятся в базе (21.10.2026, защита от спама): обращения,
    # заметки (в том числе заметки старосты группе), пары старосты, приглашения, список группы, фото профиля.
    "/api/report": (10, 3600),
    "/api/mini/notes/save": (120, 3600), "/api/app/notes/save": (120, 3600),
    # Google-таблицы: каждый просмотр — запрос к Google (кэш 5 минут), добавление — запись в базу.
    "/api/mini/sheets/view": (240, 3600), "/api/app/sheets/view": (240, 3600),
    # Запросы в друзья: перебирать ID подряд не выйдет (и ответ без согласия всё равно без имени).
    "/api/mini/friends/request": (30, 3600), "/api/app/friends/request": (30, 3600),
    "/api/mini/friends/avatar": (300, 3600), "/api/app/friends/avatar": (300, 3600),
    "/api/mini/sheets/add": (30, 3600), "/api/app/sheets/add": (30, 3600),
    "/api/mini/sheets/group/add": (30, 3600), "/api/app/sheets/group/add": (30, 3600),
    "/api/mini/lessons/save": (60, 3600), "/api/app/lessons/save": (60, 3600),
    "/api/mini/chats/invite": (20, 3600),
    "/api/mini/roles/invite": (30, 3600), "/api/app/roles/invite": (30, 3600),
    "/api/mini/teacher/invite": (30, 3600), "/api/app/teacher/invite": (30, 3600),
    "/api/mini/att/roster/save": (30, 3600), "/api/app/att/roster/save": (30, 3600),
    "/api/app/study-practice/quiz": (12, 3600), "/api/mini/study-practice/quiz": (12, 3600),
    # Карточки от ИИ — тот же платный запрос, что и тест.
    "/api/app/study-practice/cards": (12, 3600),
    "/api/app/textbooks/upload": (20, 3600), "/api/mini/textbooks/upload": (20, 3600),
    "/api/app/sync/avatar/upload": (20, 3600), "/api/mini/sync/avatar/source": (20, 3600),
    "/api/site/view": (120, 3600),
    # Перевод названий предметов: готовые переводы — из базы, новые — через модель (translate.py, свои лимиты).
    "/api/mini/translate": (300, 3600),
    # Смена языка пишет в аккаунт и в язык ботов: больше раза в минуту не нужно.
    "/api/mini/sync/language": (60, 3600),
    "/api/app/sync/language": (60, 3600),
}
_RL_COSTLY = OrderedDict()
# Новые устройства, аккаунты и заявки — ещё и на подсеть (/24, /48): пул прокси не обходит лимит сменой адреса.
_SUBNET_LIMITS: dict[str, tuple[int, int]] = {
    "/api/session/start": (240, 3600),
    "/api/account/sync": (300, 3600),
    "/api/ai/promo": (300, 3600),
    "/api/mini/roles/apply": (120, 3600), "/api/app/roles/apply": (120, 3600),
}


# Пути, где лимит персональный и виден студенту (см. ai_limits.py).
_AI_PATHS = ("/api/ai/chat", "/api/ai/stream", "/api/mind/tutor")


# Вопросы к ИИ с одного адреса и подсети — для устройств. Новый токен устройства выдаётся открыто
# (session/start — до 60 в час с адреса), а личный лимит считается на устройство: без этой планки
# лимит «5 вопросов в день» обходится заводом новых устройств. Мини-аппы подписаны мессенджером,
# там аккаунт настоящий — их общий Wi-Fi не ограничиваем. Учебный Wi-Fi: 90 вопросов в час с адреса —
# это 18 студентов, каждый израсходовал дневной лимит за час.
_AI_NET_LIMITS: dict[str, tuple[int, int]] = {"address": (90, 3600), "subnet": (300, 3600)}


async def _costly_ok(ip: str, path: str, actor: str = "") -> bool:
    if path in _AI_PATHS and actor:
        # Общий счётчик на все способы спросить: чат, стрим (приложение Android) и подсказка Mind в тесте.
        # Здесь только проверяем остаток: стоимость зависит от модели, а её видно
        # лишь в теле запроса — списывает обработчик (ai_limits.spend).
        if not await asyncio.to_thread(ai_limits.allow, actor, charge=False):
            return False
        if not actor.startswith("device:"):
            return True
        subnet = scrape_guard.subnet(ip)
        # Обе планки проверяем до счётчика: отказ по одной не расходует другую.
        if (_rate_reached(f"ai-ip:{ip}", *_AI_NET_LIMITS["address"])
                or _rate_reached(f"ai-net:{subnet}", *_AI_NET_LIMITS["subnet"])):
            return False
        rate_allowed(_RL_COSTLY, f"ai-ip:{ip}", *_AI_NET_LIMITS["address"])
        rate_allowed(_RL_COSTLY, f"ai-net:{subnet}", *_AI_NET_LIMITS["subnet"])
        return True
    rule = _COSTLY_LIMITS.get(path)
    if not rule:
        return True
    limit, window = rule
    # Authentication above binds actor to a verified device or mini-app user.
    # Shared campus NAT must not combine unrelated students' expensive budgets.
    net_rule = _SUBNET_LIMITS.get(path)
    subnet = scrape_guard.subnet(ip)
    # Обе планки проверяем до списания: отказ по общей подсети (общежитие, кампус)
    # не должен жечь личный бюджет студента — как и на ИИ-путях выше.
    if net_rule and _rate_reached(f"net:{subnet}|{path}", *net_rule):
        return False
    if not rate_allowed(_RL_COSTLY, f"{actor or ('ip:' + ip)}|{path}", limit, window):
        return False
    return not net_rule or rate_allowed(_RL_COSTLY, f"net:{subnet}|{path}", *net_rule)


def _rate_reached(key: str, limit: int, window: float) -> bool:
    """Достигнут ли лимит корзины. Заодно выбрасываем устаревшие отметки: «полная» корзина, до которой
    rate_allowed больше не добирается (мы отказываем до вызова), иначе не очистилась бы никогда."""
    queue = _RL_COSTLY.get(key)
    if queue is None:
        return False
    cutoff = time.monotonic() - window
    while queue and queue[0] <= cutoff:
        queue.popleft()
    if not queue:
        _RL_COSTLY.pop(key, None)
    return len(queue) >= limit


MINI_APP_CSP = ("default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self' data:; "
                "img-src 'self' data: blob: https:; media-src 'self' blob:; "
                "connect-src 'self' " + mini_cors.csp_connect_sources() + "; worker-src 'self'; "
                "object-src 'none'; base-uri 'self'; form-action 'none'; "
                "frame-ancestors https://web.telegram.org https://*.telegram.org https://vk.com https://*.vk.com "
                "https://vk.ru https://*.vk.ru https://*.vk-apps.com")

_USAGE_TASKS: set[asyncio.Task] = set()
_LOOP_WATCH: list[asyncio.Task] = []

SLOW_REQUEST_SECONDS = 0.5
LOOP_LAG_SECONDS = 0.25


async def _watch_event_loop() -> None:
    """Пишет в журнал, когда цикл событий «замирает»: синхронная работа в async-обработчике держит все запросы,
    и мини-апп, который при открытии шлёт несколько запросов сразу, ждёт их по очереди."""
    interval = 0.1
    while True:
        started = time.perf_counter()
        await asyncio.sleep(interval)
        lag = time.perf_counter() - started - interval
        if lag > LOOP_LAG_SECONDS:
            log.warning("цикл событий завис на %.0f мс", lag * 1000)


@app.middleware("http")
async def _api_key_guard(request, call_next):
    # Всплески 500, 401/403 и 429 — тревога администратору (security_alerts.py). Путь — до трёх частей:
    # в адресах файлов ЭИОС и журнала дальше идут одноразовые токены, им в сообщениях не место.
    short = "/".join(request.url.path.split("/")[:4])
    # Мини-апп с одного домена Timora вправе обращаться к API на другом (смена сети, VPN): mini_cors.py.
    origin = request.headers.get("origin", "")
    if request.method == "OPTIONS":
        allowed = mini_cors.headers(request.url.path, origin, preflight=True)
        if allowed is not None:
            return Response(status_code=204, headers=allowed)
    try:
        response = await _guard(request, call_next)
    except Exception:
        security_alerts.note(500, short)
        raise
    if short.startswith("/api/"):
        security_alerts.note(response.status_code, short)
    cors = mini_cors.headers(request.url.path, origin)
    if cors:
        for name, value in cors.items():
            response.headers[name] = value
    return response


async def _guard(request, call_next):
    path = request.url.path.rstrip("/") or "/"
    ip = request.client.host if request.client else "?"
    actor = f"ip:{ip}"
    if path in ("/api/ai/chat", "/api/ai/stream") and request.method == "POST":
        length = request.headers.get("content-length")
        if length is not None and (not length.isdecimal() or len(length) > 9 or int(length) > 14 * 1024 * 1024):
            return JSONResponse({"detail": "request too large"}, status_code=413)
    # Подсеть клиента — для счётчиков, которые обязаны выдерживать смену аккаунтов (перебор кодов групп).
    roles.CLIENT_SUBNET.set(scrape_guard.subnet(ip))
    # Вход в мини-апп: российский адрес остаётся на российском домене, зарубежный переходит на зарубежный
    # (geo_ru.py, GEO_REDIRECT=1). Часть адреса после «#» с данными Telegram браузер при переходе сохраняет.
    if request.method in ("GET", "HEAD"):
        target = geo_ru.redirect_url(request.headers.get("host", ""), request.url.path, request.url.query, ip)
        if target:
            return RedirectResponse(target, status_code=302, headers={"Cache-Control": "no-store", "Vary": "Host"})
    # Картинки баннеров открываются тегом <img>, который не умеет слать подпись мессенджера.
    # Это публичные файлы с неугадываемыми именами — пускаем их без авторизации.
    # Файлы курсов ЭИОС — так же: доступ к ним даёт сама зашифрованная ссылка.
    # Выгрузка журнала посещаемости — тоже по одноразовой ссылке (браузер ВКонтакте скачивает без подписи).
    # Возврат со страницы Google/Яндекса — это браузер, ключа у него нет. Он несёт только одноразовый
    # state; привязка к аккаунту происходит позже, в /api/oauth/finish с токеном устройства.
    is_media = (path.startswith(promo_banners.MEDIA_PREFIX) or path.startswith(eios_moodle.FILE_PREFIX)
                or path.startswith(attendance.FILE_PREFIX)
                or (path.startswith("/api/oauth/") and path.endswith("/callback") and request.method == "GET"))
    is_mini = (path == "/api/mini" or path.startswith("/api/mini/")) and not is_media
    # Сайт mytimora.ru: опрос, статистика с согласия и ссылки — без входа, с лимитами по IP (website.py).
    is_site = path.startswith("/api/site/")
    mini_refresh = False
    # /developers — публичная страница условий открытого API: открывается без ключа, как мини-апп.
    is_static = path == "/app" or path.startswith("/app/") or path in ("/developers", "/developers.html")

    # A campus Wi-Fi address is shared by many students. Verified identities get
    # separate limits; untrusted traffic still has an IP-wide entry limit.
    if not is_static and path != "/health" and not _rate_ok(f"ingress:{ip}", 1800):
        return JSONResponse({"detail": "rate limit exceeded"}, status_code=429, headers={"Retry-After": "60"})
    if is_mini:
        try:
            if request.method == "GET":
                init_data = request.headers.get("x-telegram-init-data", "")
            else:
                body = await request.json()
                init_data = body.get("initData", "") if isinstance(body, dict) else ""
                mini_refresh = (path == "/api/mini/session" and isinstance(body, dict) and body.get("refresh") is True)
            if not isinstance(init_data, str):
                raise HTTPException(status_code=401, detail="invalid init data")
            # ATH-5-01: подпись проверяется уже здесь, поэтому и окно подписи (строгое — для чувствительных
            # путей) выбираем здесь же; код init_data_expired клиенту нужен, чтобы перезагрузить страницу.
            mini_app.remember_launch_window(path)
            user = mini_app._user(init_data)
            actor = f"mini:{user['platform']}:{user['id']}"
        except HTTPException as error:
            # Общедоступные данные (вузы, группы, расписание) отдаём и без подписи — с лимитом по IP.
            if path not in mini_app.PUBLIC_PATHS:
                if isinstance(error, mini_app.LaunchExpired):
                    return await mini_app.launch_expired_answer(request, error)
                return JSONResponse({"detail": error.detail}, status_code=error.status_code)
        except (ValueError, UnicodeDecodeError):
            return JSONResponse({"detail": "invalid JSON"}, status_code=400)

    # Для интеграций применяются отдельные токены и разрешения.
    is_open_api = path == "/api/v1" or path.startswith("/api/v1/")
    if is_open_api:
        auth = request.headers.get("authorization", "")
        raw = auth[7:].strip() if auth[:7].lower() == "bearer " else request.headers.get("x-timora-token", "").strip()
        token = await asyncio.to_thread(developer_api.authenticate, raw) if raw else None
        if not token:
            return JSONResponse({"detail": "Нужен действующий токен разработчика: Authorization: Bearer tmr_…"},
                                status_code=401, headers={"WWW-Authenticate": "Bearer"})
        request.scope["timora_dev"] = token
        actor = f"dev:{token['id']}"
        user_raw = request.headers.get("x-timora-user", "").strip()
        if user_raw:
            grant = await asyncio.to_thread(developer_api.grant, token, user_raw)
            if not grant:
                return JSONResponse({"detail": "Токен студента неверен или доступ отозван — попросите войти через "
                                               "Timora заново"}, status_code=401)
            request.scope["timora_grant"] = grant
            actor = f"dev:{token['id']}:user:{grant['userId']}"     # лимиты — на каждого студента отдельно

    if path not in _OPEN_PATHS and not is_static and not is_mini and not is_media and not is_open_api \
            and not is_site:
        provided = request.headers.get("x-api-key", "")
        auth = request.headers.get("authorization", "")
        bearer = auth[7:].strip() if auth[:7].lower() == "bearer " else ""

        # Приоритет — сессионный токен устройства: он отзывается по одному и живёт
        # ограниченное время. Общий ключ остаётся для сборок, которые ещё не обновились,
        # и отключается флагом REQUIRE_SESSION_TOKEN, когда все перейдут на токены.
        device = await asyncio.to_thread(sessions_service.verify, bearer) if bearer else None
        if device:
            request.scope["timora_device"] = device
            actor = f"device:{device}"
        elif sessions_service.REQUIRE_TOKEN:
            return JSONResponse({"detail": "session token required"}, status_code=401)
        elif os.environ.get("IOS_BACKEND_API_KEY", ""):
            if not sessions_service.api_key_matches(provided) and not sessions_service.api_key_matches(bearer):
                return JSONResponse({"detail": "unauthorized"}, status_code=401)

    # Устаревшая сборка приложения (порог задаёт владелец: ./minversion, по умолчанию выключен): API отвечает
    # «обновите приложение». /api/status остаётся открытым — через него старая версия покажет баннер.
    if (path.startswith("/api/") and not is_mini and not is_site and not is_media and not is_open_api
            and path != "/api/status"):
        refused = client_versions.outdated(request.headers)
        if refused:
            return JSONResponse(refused, status_code=426)

    if path != "/health" and not is_static and not _rate_ok(actor):
        return JSONResponse({"detail": "rate limit exceeded"}, status_code=429, headers={"Retry-After": "60"})

    # Лимит дорогих эндпоинтов действует и для мини-аппа, который ходит без ключа.
    # Экранам нужен тот же actor, чтобы показать студенту его личный остаток.
    request.scope["timora_actor"] = actor
    if not await _costly_ok(ip, path, actor):
        return JSONResponse({"detail": "too many requests, try later"}, status_code=429, headers={"Retry-After": "60"})
    # Без входа общедоступные данные (вузы, группы, расписания) не отдаются программам-скачивалкам
    # (scrape_guard.automated): для проектов есть открытое API. Браузеры, приложения Timora с токеном
    # и запросы с ключом приложения проходят как раньше.
    if (actor.startswith("ip:") and (path in scrape_guard.PATHS or path in mini_app.PUBLIC_PATHS)
            and ip not in ("127.0.0.1", "::1")
            and not sessions_service.api_key_matches(request.headers.get("x-api-key", ""))
            and scrape_guard.automated(request.headers.get("user-agent", ""))):
        return JSONResponse({"detail": scrape_guard.AUTOMATED_MESSAGE}, status_code=403)
    # Массовое выкачивание расписаний: считаем РАЗНЫЕ группы и преподавателей на пользователя и на IP
    # (scrape_guard.py). Своя группа обновляется без ограничений.
    if path in scrape_guard.PATHS:
        try:
            body = await request.json() if request.method == "POST" else None
        except (ValueError, UnicodeDecodeError):
            return JSONResponse({"detail": "invalid JSON"}, status_code=400)
        target = scrape_guard.target_of(path, body, dict(request.query_params))
        if not scrape_guard.allow(actor, ip, target):
            log.warning("scrape guard: %s упёрся в лимит разных расписаний (%s)", actor[:40], path)
            return JSONResponse({"detail": scrape_guard.MESSAGE}, status_code=429, headers={"Retry-After": "900"})
    # Журнал аудита (audit_chain.py): важные действия — роли, журнал посещаемости, пары старосты, вход и удаление
    # аккаунта. Служебные поля тела читаем заранее; запись — после ответа, только если действие удалось.
    audit_action = audit_chain.action_for(path) if request.method == "POST" and audit_chain.enabled() else ""
    audit_detail: dict[str, Any] = {}
    if audit_action:
        try:
            audit_detail = audit_chain.safe_detail(await request.json())
        except (ValueError, UnicodeDecodeError):
            audit_detail = {}
    observed_at = time.time()
    started = time.perf_counter()
    response = await call_next(request)
    elapsed = time.perf_counter() - started
    if (200 <= response.status_code < 300 and usage_stats.trackable(actor)
            and path not in {"/api/ads/event", "/api/mini/banner/event"}
            and request.headers.get("x-timora-activity") != "background"):
        task = asyncio.create_task(usage_stats.observe(actor, path, now=observed_at, refresh=mini_refresh))
        _USAGE_TASKS.add(task)
        task.add_done_callback(_USAGE_TASKS.discard)
    if audit_action and response.status_code < 400:
        task = asyncio.create_task(asyncio.to_thread(audit_chain.record, actor, audit_action, audit_detail))
        _USAGE_TASKS.add(task)
        task.add_done_callback(_USAGE_TASKS.discard)
    if elapsed >= SLOW_REQUEST_SECONDS and path.startswith("/api/"):
        # Без пользователя и тела: только что и сколько. Так видно, какой запрос тормозит открытие мини-аппа.
        log.warning("медленный запрос %s %s: %.0f мс", request.method, path, elapsed * 1000)
    # Базовые заголовки безопасности для всех ответов, включая статику мини-аппа.
    response.headers.setdefault("X-Content-Type-Options", "nosniff")
    response.headers.setdefault("Referrer-Policy", "no-referrer")
    response.headers.setdefault("Permissions-Policy", "geolocation=(self), camera=(), microphone=()")
    if path.startswith("/api/"):
        response.headers.setdefault("Cache-Control", "no-store")
    if is_static:
        # SDK Telegram и ВКонтакте лежат на нашем хосте — внешние CDN скриптам не нужны (07.10).
        response.headers.setdefault("Content-Security-Policy", MINI_APP_CSP)
        # Скрипты и стили запрашиваются с номером версии (app.js?v=12), поэтому
        # содержимое по адресу уже не меняется — держим месяц. index.html не
        # кэшируем: в нём и живут номера версий. Тот же набор дублирует Caddy.
        versioned = b"v=" in (request.scope.get("query_string") or b"") and path.endswith((".js", ".css"))
        response.headers.setdefault(
            "Cache-Control",
            "public, max-age=2592000, immutable" if versioned
            else "no-cache" if path == "/app" or path.endswith(".html")
            else "public, max-age=3600",
        )
    return response


def load_env_file(path: str) -> None:
    try:
        with open(path, encoding="utf-8") as file:
            for line in file:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                key, value = line.split("=", 1)
                os.environ.setdefault(key.strip(), value.strip().strip('"').strip("'"))
    except FileNotFoundError:
        return


load_env_file(os.path.join(os.path.dirname(__file__), ".env"))
# доп. env-файл задаётся переменной окружения EXTRA_ENV_FILE (без хардкода локальных путей)
_extra_env = os.environ.get("EXTRA_ENV_FILE")
if _extra_env:
    load_env_file(_extra_env)

MINIAPP_BASE = os.environ.get("MINIAPP_BASE", "https://sibutki.duckdns.org:8443").rstrip("/")
EIOS_BASE = os.environ.get("EIOS_BASE", "https://eios.sibsutis.ru").rstrip("/")
INTERNAL_SECRET = os.environ.get("INTERNAL_SECRET", "")
TG_API_KEY = os.environ.get("TG_API_KEY", "")
SIBSUTIS_BASE = institutions.get()["schedule_api"]  # из реестра вузов (institutions.py)
CACHE_TTL = int(os.environ.get("SIBSUTIS_CACHE_TTL", "10800"))
DB_PATH = os.environ.get("DB_PATH", "")
if DB_PATH and not os.path.isabs(DB_PATH):
    DB_PATH = os.path.join(os.path.dirname(__file__), DB_PATH)
NSK = timezone(timedelta(hours=7))
def parity_base() -> str:
    """Понедельник первой (нечётной) недели семестра. Меняется удалённо через /admin —
    это самая частая причина «расписание вдруг пустое» в новом семестре."""
    return runtime_config.get("SCHEDULE_PARITY_BASE", institutions.get()["parity_base"])


def teaching_end() -> str:
    """Последний день занятий. После него идёт сессия — пары уже не показываем."""
    return runtime_config.get("SCHEDULE_TEACHING_END", institutions.get().get("teaching_end", ""))
# Последний день теоретического обучения семестра. Позже идёт сессия — регулярных пар нет
# (экзамены отдаются отдельно). План СибГУТИ — недельный шаблон без дат окончания, поэтому
# без этой границы пары «протекают» в сессию/каникулы. Пусто → отсечка выключена.
REFRESH_TOKEN_STATE = {"token": os.environ.get("SIBSUTIS_REFRESH_TOKEN", "")}
# expires=0 намеренно: значение из окружения могло протухнуть месяцы назад, а
# раньше оно помечалось живым на 50 минут при каждом старте. Из-за этого после
# перезапуска сервер не пытался обновить токен, молча ходил с просроченным и
# не замечал, что цепочка refresh-токенов оборвалась.
ACCESS_TOKEN_STATE: dict[str, Any] = {"token": os.environ.get("SIBSUTIS_ACCESS_TOKEN", ""), "expires": 0.0}
ACCESS_TOKEN_LOCK = asyncio.Lock()
SCHEDULE_LOCKS = {name: asyncio.Lock() for name in ("get_plan_schedule", "get_exam_schedule")}
SCHEDULE_REFRESH_TASKS: dict[str, asyncio.Task] = {}
# Обновление плана = обмен токена + загрузка ~8 МБ. Раньше общий лимит (25 с) был
# меньше таймаута обмена, и запрос отменялся до того, как источник успевал ответить:
# в логе оставался TimeoutError, а настоящая причина (мёртвый токен) не всплывала.
SCHEDULE_FETCH_TIMEOUT = 75
SCHEDULE_INITIAL_WAIT = 4
MINIAPP_STRUCT_CACHE: dict[tuple, tuple[float, Optional[dict]]] = {}
MINIAPP_STRUCT_TASKS: dict[tuple, asyncio.Task] = {}
MINIAPP_FETCH_TIMEOUT = 12
MINIAPP_UPSTREAM_LIMIT = asyncio.Semaphore(4)
MINIAPP_TASK_LIMIT = 16
MINIAPP_CACHE_LIMIT = 256
PLAN_CACHE: dict[str, Any] = {"data": None, "expires": 0.0, "stale": False, "failed_until": 0.0}
EXAM_CACHE: dict[str, Any] = {"data": None, "expires": 0.0, "stale": False, "failed_until": 0.0}
STUDENT_DAY_CACHE: dict[str, tuple[float, list[Lesson]]] = {}
TEACHER_WEEK_CACHE: dict[str, tuple[float, list[ScheduleDay]]] = {}
# Потолки кэшей в памяти (Kimi 27.10): ключ преподавателя — произвольный текст из запроса, и без предела
# перебор имён раздувал бы память процесса. При переполнении уходят самые старые записи.
STUDENT_DAY_CACHE_LIMIT = 4096
TEACHER_WEEK_CACHE_LIMIT = 1024
STUDENT_PATTERN_CACHE: dict[str, dict[str, Any]] = {}
# Потолок шаблонов группы в памяти и settings: ключей 12 на группу, но код группы —
# из запроса, и без предела их тоже можно перебирать (BE-API-1-02).
STUDENT_PATTERN_CACHE_LIMIT = 1024
# Фактическое расписание на конкретные даты (переносы, замены аудиторий) из ЭИОС.
# Пишет синхронизация sibsutis_sync.py: settings `sibsutis_fact:<yyyy-mm-dd>` = {"groups": {группа: строки плана}}.
FACT_CACHE: dict[str, tuple[float, dict[str, list[dict[str, Any]]]]] = {}
FACT_CACHE_SECONDS = 30
PLAN_RELOAD_CHECK: dict[str, float] = {}
# Ключ с данными → ключ, где синхронизация отмечает время записи (sibsutis_sync.py).
SYNC_STATUS_KEYS = {"sibsutis_plan_schedule": "sibsutis_plan_status",
                    "sibsutis_exam_schedule": "sibsutis_exam_status"}
TEACHER_PATTERN_CACHE: dict[str, dict[str, Any]] = {}
# Ключ преподавательского шаблона — произвольный текст запроса: без потолка перебор
# подстрок имени раздувал бы и память, и settings (BE-API-1-02).
TEACHER_PATTERN_CACHE_LIMIT = 512
TEACHERS_CACHE: dict[str, Any] = {"data": None, "expires": 0.0}
FAST_CACHE_TTL = int(os.environ.get("NATIVE_FAST_CACHE_TTL", "900"))
UPSTREAM_FAILURE_TTL = int(os.environ.get("SIBSUTIS_FAILURE_TTL", "60"))
DEFAULT_GROUP_PREFIXES = (
    "ИП", "ИВ", "БИ", "ПИ", "ПМ", "ИК", "КС", "ИБ", "АБ",
    "РТ", "ТД", "МП", "ММ", "МК", "МО", "АП", "АВ", "ЗИ", "ЗБ", "МГ",
)
DEFAULT_GROUP_SUFFIXES = tuple(f"{course}{number:02d}" for course in range(1, 6) for number in range(1, 18))


class LessonPart(BaseModel):
    """Подгруппа на паре: свой преподаватель и своя аудитория."""
    subgroup: str
    teachers: list[str]
    room: str


class Lesson(BaseModel):
    id: str
    start: str
    end: str
    name: str
    type: str
    teachers: list[str]
    room: str
    # Только в расписании преподавателя: какие группы на этой паре.
    groups: Optional[list[str]] = None
    # Пара по подгруппам: один предмет в одно время, но у каждой подгруппы свой
    # преподаватель и кабинет. None — пара общая для всей группы.
    subgroups: Optional[list[LessonPart]] = None
    # Смысл типа пары (schedule_normalize.KINDS): lecture, practice, lab, exam… — по нему
    # клиенты красят пару одинаково для всех вузов. Не передан — выводится из type.
    kind: Optional[str] = None
    # canceled / replaced / moved — только если вуз сам это пишет; пояснение вуза и корпус.
    status: Optional[str] = None
    note: Optional[str] = None
    building: Optional[str] = None

    def model_post_init(self, __context: Any) -> None:
        if not self.kind or self.kind not in schedule_normalize.KINDS:
            self.kind = schedule_normalize.kind_of(self.type, self.name)


class Teacher(BaseModel):
    id: str
    name: str
    subjects: list[str]
    email: str


class StudyGroup(BaseModel):
    id: str
    name: str
    institute: str = ""
    course: Optional[int] = None
    speciality: str = ""


class Exam(BaseModel):
    id: str
    discipline: str
    date: str
    time: str
    teacher: str
    room: str
    status: str = "upcoming"
    kind: str = "exam"
    type: str = ""
    end: str = ""
    changeStatus: str = ""


class Grade(BaseModel):
    id: str
    discipline: str
    controlType: str
    value: str
    points: str
    date: str
    teacher: str
    status: str = "posted"
    sourceTitle: str = ""
    isPrivate: bool = False


class CertificateRequest(BaseModel):
    id: str
    text: str
    status: str
    created: str
    amount: str = ""
    updated: str = ""
    # Этап по тексту статуса ЭИОС: submitted → processing → ready → issued, либо rejected.
    stage: str = "submitted"


class ScheduleDay(BaseModel):
    id: str
    title: str
    date: str
    lessons: list[Lesson]


class TextPayload(BaseModel):
    text: Text


class GroupPayload(BaseModel):
    group: Optional[str] = None
    date: Optional[str] = None
    institution: Optional[str] = "sibsutis"


class TeacherPayload(BaseModel):
    teacher: str
    date: Optional[str] = None


class CertificatePayload(BaseModel):
    text: Short
    login: Login
    password: Password
    amount: int = 1
    institution: str = ""


class CredentialsPayload(BaseModel):
    login: Login
    password: Password
    institution: str = ""


CERTIFICATE_TYPES = [
    {"id": "study", "title": "Справка об обучении"},
    {"id": "session", "title": "Справка-вызов (сессия)"},
    {"id": "military", "title": "Справка для военкомата"},
    {"id": "social", "title": "Справка в соцзащиту"},
    {"id": "scholarship", "title": "Справка о стипендии"},
    {"id": "bank", "title": "Справка для банка / кредита"},
    {"id": "period", "title": "Справка о периоде обучения"},
]


class PrivateGradeSource(BaseModel):
    fullName: str = Field(max_length=128)
    url: str = Field(max_length=500)


class PrivateGradesPayload(BaseModel):
    # Каждый источник — несколько запросов к Google Таблицам: без предела один запрос с тысячами ссылок
    # превращал сервер в усилитель нагрузки (аудит 21.10.2026).
    sources: list[PrivateGradeSource] = Field(max_length=10)


def now_text() -> str:
    return datetime.now().strftime("%d.%m.%Y %H:%M")


def credentials_are_valid(payload: CredentialsPayload | CertificatePayload) -> bool:
    login = payload.login.strip()
    password = payload.password.strip()
    return len(login) >= 3 and len(password) >= 4 and not any(char.isspace() for char in login)


def clean_html_text(value: str) -> str:
    return re.sub(r"\s+", " ", value.replace("\xa0", " ")).strip()


def eios_headers() -> dict[str, str]:
    return {
        "User-Agent": "SibutkiNative/1.0",
        "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
        "Accept-Language": "ru,en;q=0.8",
    }


def eios_login_token(html: str) -> str:
    match = re.search(r'name=["\']logintoken["\']\s+value=["\']([^"\']+)["\']', html)
    return match.group(1) if match else ""


def eios_is_logged_in(html: str, url: str = "") -> bool:
    lowered = html.lower()
    if "page-login-index" in lowered or "notloggedin" in lowered:
        return False
    if "name=\"username\"" in lowered and "name=\"password\"" in lowered:
        return False
    if "вы не вошли в систему" in lowered:
        return False
    return "/login/index.php" not in url


async def eios_login(payload: CredentialsPayload | CertificatePayload) -> tuple[httpx.AsyncClient, str]:
    if not credentials_are_valid(payload):
        raise HTTPException(status_code=401, detail="invalid credentials")

    client = async_client(timeout=40)
    try:
        login_url = f"{EIOS_BASE}/login/index.php"
        login_page = await client.get(login_url, headers=eios_headers(), follow_redirects=True)
        token = eios_login_token(login_page.text)
        response = await client.post(
            login_url,
            data={
                "anchor": "",
                "logintoken": token,
                "username": payload.login.strip(),
                "password": payload.password.strip(),
            },
            headers={**eios_headers(), "Referer": login_url},
            follow_redirects=True,
        )
        if not eios_is_logged_in(response.text, str(response.url)):
            await client.aclose()
            raise HTTPException(status_code=401, detail="eios auth failed")
        return client, response.text
    except HTTPException:
        raise
    except Exception as error:
        await client.aclose()
        raise HTTPException(status_code=502, detail=f"eios unavailable: {type(error).__name__}") from error


def absolute_eios_url(href: str) -> str:
    if href.startswith("http://") or href.startswith("https://"):
        return href
    if href.startswith("/"):
        return f"{EIOS_BASE}{href}"
    return f"{EIOS_BASE}/{href}"


def eios_links(html: str, keywords: tuple[str, ...]) -> list[str]:
    soup = BeautifulSoup(html, "html.parser")
    result: list[str] = []
    for anchor in soup.find_all("a", href=True):
        text = clean_html_text(anchor.get_text(" "))
        href = str(anchor.get("href") or "")
        haystack = f"{text} {href}".lower()
        if any(keyword in haystack for keyword in keywords):
            url = absolute_eios_url(href)
            if url not in result and url.startswith(EIOS_BASE):
                result.append(url)
    return result


def parse_eios_grades_from_html(html: str) -> list[Grade]:
    soup = BeautifulSoup(html, "html.parser")
    grades: list[Grade] = []
    seen: set[tuple[str, str, str]] = set()

    for table in soup.find_all("table"):
        rows = table.find_all("tr")
        if len(rows) < 2:
            continue

        headers = [clean_html_text(cell.get_text(" ")).lower() for cell in rows[0].find_all(["th", "td"])]
        if not headers:
            continue
        header_text = " ".join(headers)
        if not any(word in header_text for word in ("оцен", "grade", "балл", "курс", "дисцип", "предмет", "элемент")):
            continue

        for row in rows[1:]:
            cells = [clean_html_text(cell.get_text(" ")) for cell in row.find_all(["td", "th"])]
            if len(cells) < 2 or len(set(cells)) <= 1:
                continue
            normalized = [cell.lower() for cell in cells]
            if any(cell in ("итого", "средняя оценка", "overall average") for cell in normalized):
                continue

            def cell_by(*needles: str) -> str:
                for index, header in enumerate(headers):
                    if index < len(cells) and any(needle in header for needle in needles):
                        return cells[index]
                return ""

            discipline = (
                cell_by("дисцип", "предмет", "курс", "элемент", "название")
                or cells[0]
            )
            value = cell_by("оцен", "grade", "балл", "итог", "знач")
            if not value:
                candidates = [cell for cell in cells[1:] if re.search(r"\d|зач|отл|хор|удов|неуд", cell.lower())]
                value = candidates[-1] if candidates else cells[-1]
            control = cell_by("тип", "контроль", "категор") or "ЭИОС"
            date_text = cell_by("дата", "date")
            teacher = cell_by("преподав", "teacher")
            points = ""
            if re.fullmatch(r"\d+([,.]\d+)?", value):
                points = value

            if not discipline or not value or "оценка" == discipline.lower():
                continue
            key = (discipline, control, value)
            if key in seen:
                continue
            seen.add(key)
            grades.append(
                Grade(
                    id=str(uuid4()),
                    discipline=discipline,
                    controlType=control,
                    value=value,
                    points=points,
                    date=date_text,
                    teacher=teacher,
                    sourceTitle="ЭИОС",
                    isPrivate=False,
                )
            )
    return grades


async def eios_grades(payload: CredentialsPayload) -> list[Grade]:
    client, home = await eios_login(payload)
    try:
        urls = [
            f"{EIOS_BASE}/grade/report/overview/index.php",
            f"{EIOS_BASE}/grade/report/user/index.php",
            f"{EIOS_BASE}/my/",
        ]
        urls.extend(await asyncio.to_thread(eios_links, home, ("grade", "оцен", "успеваем")))
        for url in dict.fromkeys(urls):
            try:
                response = await client.get(url, headers=eios_headers(), follow_redirects=True)
            except Exception:
                continue
            if not eios_is_logged_in(response.text, str(response.url)):
                continue
            grades = await asyncio.to_thread(parse_eios_grades_from_html, response.text)
            if grades:
                return grades
        return []
    finally:
        await client.aclose()


def build_certificate_text(text: str) -> str:
    return f"Заявка на справку из мобильного приложения СибУтки: {text.strip()}"


async def eios_submit_certificate(payload: CertificatePayload) -> bool:
    client, home = await eios_login(payload)
    try:
        request_text = build_certificate_text(payload.text)
        urls = [
            f"{EIOS_BASE}/my/",
            f"{EIOS_BASE}/",
        ]
        urls.extend(await asyncio.to_thread(eios_links, home, ("справ", "заяв", "request", "certificate")))

        for url in dict.fromkeys(urls):
            try:
                response = await client.get(url, headers=eios_headers(), follow_redirects=True)
            except Exception:
                continue
            if not eios_is_logged_in(response.text, str(response.url)):
                continue
            soup = await asyncio.to_thread(BeautifulSoup, response.text, "html.parser")
            forms = soup.find_all("form")
            for form in forms:
                form_text = clean_html_text(form.get_text(" ")).lower()
                action = str(form.get("action") or str(response.url))
                if "справ" not in form_text and "заяв" not in form_text and "certificate" not in action.lower():
                    continue
                method = str(form.get("method") or "post").lower()
                data: dict[str, str] = {}
                for field in form.find_all(["input", "textarea", "select"]):
                    name = str(field.get("name") or "")
                    if not name:
                        continue
                    value = str(field.get("value") or "")
                    if field.name == "textarea" or name.lower() in ("text", "message", "comment", "description", "content"):
                        value = request_text
                    elif field.name == "select":
                        option = field.find("option", selected=True) or field.find("option")
                        value = str(option.get("value") if option else value)
                    data[name] = value
                if not any(request_text == value for value in data.values()):
                    data["text"] = request_text
                submit_url = absolute_eios_url(action)
                try:
                    if method == "get":
                        submit = await client.get(submit_url, params=data, headers=eios_headers(), follow_redirects=True)
                    else:
                        submit = await client.post(submit_url, data=data, headers=eios_headers(), follow_redirects=True)
                except Exception:
                    continue
                lowered = submit.text.lower()
                if submit.status_code < 400 and not any(word in lowered for word in ("ошибка авторизации", "invalid login", "неверный пароль")):
                    return True
        return False
    finally:
        await client.aclose()


def parse_sibsutis_datetime(value: str) -> Optional[datetime]:
    cleaned = norm_text(value).replace("Z", "").replace("T", " ")
    cleaned = re.sub(r"([+-]\d{2}:?\d{2})$", "", cleaned).strip()
    for fmt in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M", "%Y-%m-%d", "%d.%m.%Y %H:%M", "%d.%m.%Y"):
        try:
            return datetime.strptime(cleaned[:19], fmt)
        except ValueError:
            continue
    return None


def parse_payload_date(value: Optional[str], fallback: date) -> date:
    raw = norm_text(value)
    if not raw:
        return fallback
    for fmt in ("%d.%m.%Y", "%Y-%m-%d"):
        try:
            return datetime.strptime(raw[:10], fmt).date()
        except ValueError:
            continue
    parsed = parse_sibsutis_datetime(raw)
    return parsed.date() if parsed else fallback


def nsk_today() -> date:
    return datetime.now(NSK).date()


def proxy_list() -> list:
    """Все настроенные прокси (PROXY_* , PROXY_*_2, PROXY_*_3) для failover."""
    out: list = []
    for sfx in ("", "_2", "_3"):
        host = os.environ.get(f"PROXY_HOST{sfx}", "").strip()
        port = os.environ.get(f"PROXY_PORT{sfx}", "").strip()
        if not host or not port:
            continue
        user = os.environ.get(f"PROXY_USER{sfx}", "").strip()
        password = os.environ.get(f"PROXY_PASS{sfx}", "").strip()
        auth = f"{user}:{password}@" if user and password else ""
        out.append(f"http://{auth}{host}:{port}")
    return out or [None]


def proxy_url() -> Optional[str]:
    return proxy_list()[0]


def async_client(timeout: int = 60, proxy: Any = "default") -> httpx.AsyncClient:
    if proxy == "default":
        proxy = proxy_url()
    kwargs: dict[str, Any] = {"timeout": timeout, "verify": False}
    if proxy:
        kwargs["proxy"] = proxy
    return httpx.AsyncClient(**kwargs)


def db_refresh_token() -> str:
    if not DB_PATH:
        return ""
    try:
        connection = sqlite_db.connect(DB_PATH, timeout=10, row=False)
        row = connection.execute("SELECT value FROM settings WHERE key='refresh_token'").fetchone()
        connection.close()
        if row and norm_text(row[0]):
            return norm_text(row[0])
    except Exception:
        return ""
    return ""


def save_refresh_token(token: str) -> None:
    """Сохраняет новый refresh-токен. Молчаливая неудача здесь означала бы потерю
    цепочки: вуз уже погасил старый токен, а новый никуда не записался."""
    if not DB_PATH or not token:
        log.warning("refresh-токен не сохранён: %s", "нет DB_PATH" if not DB_PATH else "пустое значение")
        return
    try:
        connection = sqlite_db.connect(DB_PATH, timeout=10, row=False)
        connection.execute("PRAGMA journal_mode=WAL")
        connection.execute("CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT)")
        connection.execute(
            "INSERT INTO settings(key,value) VALUES('refresh_token',?) "
            "ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            (token.strip(),),
        )
        connection.commit()
        connection.close()
    except Exception as error:
        # Раньше ошибка глушилась: вуз погасил старый токен, новый не записался —
        # и расписание переставало обновляться без единой строки в логе.
        log.error("НЕ УДАЛОСЬ сохранить refresh-токен (%s) — цепочка токенов оборвётся",
                  type(error).__name__)
        return


def db_get_json(key: str) -> Optional[Any]:
    if not DB_PATH:
        return None
    try:
        connection = sqlite_db.connect(DB_PATH, timeout=10, row=False)
        connection.execute("PRAGMA journal_mode=WAL")
        connection.execute("CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT)")
        row = connection.execute("SELECT value FROM settings WHERE key=?", (key,)).fetchone()
        connection.close()
        if not row or not norm_text(row[0]):
            return None
        return json.loads(row[0])
    except Exception:
        return None


def db_set_json(key: str, value: Any) -> None:
    if not DB_PATH:
        return
    try:
        connection = sqlite_db.connect(DB_PATH, timeout=10, row=False)
        connection.execute("PRAGMA journal_mode=WAL")
        connection.execute("CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT)")
        connection.execute(
            "INSERT INTO settings(key,value) VALUES(?,?) "
            "ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            (key, json.dumps(value, ensure_ascii=False, separators=(",", ":"))),
        )
        if key == "sibsutis_plan_schedule" and isinstance(value, dict):
            # Commit compact status metadata with the same snapshot. Opening a
            # mini-app must not decode the entire multi-megabyte plan.
            metadata = {"saved_at": value.get("saved_at", 0),
                        "available": bool(value.get("schedule"))}
            connection.execute(
                "INSERT INTO settings(key,value) VALUES(?,?) "
                "ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                ("sibsutis_plan_status", json.dumps(metadata)),
            )
        connection.commit()
        connection.close()
    except Exception:
        return


def db_delete_json(key: str) -> None:
    if not DB_PATH:
        return
    try:
        connection = sqlite_db.connect(DB_PATH, timeout=10, row=False)
        connection.execute("PRAGMA journal_mode=WAL")
        connection.execute("DELETE FROM settings WHERE key=?", (key,))
        if key == "sibsutis_plan_schedule":
            connection.execute("DELETE FROM settings WHERE key='sibsutis_plan_status'")
        connection.commit()
        connection.close()
    except Exception:
        return


def prune_old_day_cache(max_age_days: int = 130) -> None:
    # Чистим устаревшие записи day:* (история старше ~4 месяцев) и шаблоны чётности
    # прошлых семестров, чтобы БД не росла бесконечно.
    if not DB_PATH:
        return
    cutoff = (nsk_today() - timedelta(days=max_age_days)).isoformat()
    try:
        connection = sqlite_db.connect(DB_PATH, timeout=10, row=False)
        connection.execute("PRAGMA journal_mode=WAL")
        cur = connection.execute(
            "DELETE FROM settings WHERE key LIKE 'day:%' AND substr(key, -10) < ?", (cutoff,)
        )
        deleted = cur.rowcount
        # Шаблон переживает свою неделю ненадолго: записи без недели записи (старый
        # формат) и с неделей прошлого семестра читатель уже не показывает — убираем.
        stale = [
            key for key, value in connection.execute(
                "SELECT key, value FROM settings WHERE key LIKE 'teacher_pattern:%' OR key LIKE 'student_pattern:%'"
            ).fetchall()
            if _pattern_stamp(value)[1] < cutoff
        ]
        for key in stale:
            connection.execute("DELETE FROM settings WHERE key=?", (key,))
        deleted += len(stale)
        connection.commit()
        connection.close()
        if deleted:
            log.info("pruned %d stale day-cache rows (older than %s)", deleted, cutoff)
    except Exception as e:
        log.warning("day cache prune failed: %r", e)


def seed_teachers() -> list[Teacher]:
    raw = db_get_json("seed_teachers")
    if not isinstance(raw, list):
        return []
    return [
        Teacher(
            id=norm_text(item.get("id")) or str(uuid4()),
            name=norm_text(item.get("name")),
            subjects=[norm_text(subject) for subject in item.get("subjects", []) if norm_text(subject)],
            email=norm_text(item.get("email")),
        )
        for item in raw
        if isinstance(item, dict) and norm_text(item.get("name"))
    ]


def seed_lessons(group: str, day: date) -> Optional[list[Lesson]]:
    raw = db_get_json(f"seed_lessons:{norm_group(group)}:{day.isoformat()}")
    if not isinstance(raw, list):
        return None
    return lessons_from_raw_items([item for item in raw if isinstance(item, dict)])


def seed_week_teacher_days(teacher_query: str, week_start: date) -> Optional[list[ScheduleDay]]:
    query = norm_text(teacher_query).lower()
    if len(query) < 2 or not DB_PATH:
        return None
    connection = sqlite_db.connect(DB_PATH, timeout=10, row=False)
    try:
        rows = connection.execute(
            "SELECT key,value FROM settings WHERE key LIKE 'seed_lessons:%'"
        ).fetchall()
    except Exception:
        rows = []
    finally:
        connection.close()
    if not rows:
        return None

    by_date: dict[date, list[Lesson]] = {week_start + timedelta(days=offset): [] for offset in range(6)}
    for key, raw_value in rows:
        try:
            day = date.fromisoformat(key.rsplit(":", 1)[-1])
        except ValueError:
            continue
        if day not in by_date:
            continue
        try:
            raw_items = json.loads(raw_value)
        except Exception:
            continue
        for lesson in lessons_from_raw_items([item for item in raw_items if isinstance(item, dict)]):
            if any(query in teacher.lower() for teacher in lesson.teachers):
                by_date[day].append(lesson)

    if not any(by_date.values()):
        return None
    return [
        ScheduleDay(
            id=str(uuid4()),
            title=weekday_title(day),
            date=day.strftime("%d.%m"),
            lessons=sorted(by_date[day], key=lambda lesson: lesson.start or "99:99"),
        )
        for day in sorted(by_date)
    ]


def seed_exams(group: str) -> list[Exam]:
    raw = db_get_json(f"seed_exams:{norm_group(group)}")
    if not isinstance(raw, list):
        return []
    return [
        Exam(
            id=norm_text(item.get("id")) or str(uuid4()),
            discipline=norm_text(item.get("discipline")),
            date=norm_text(item.get("date")),
            time=norm_text(item.get("time")),
            teacher=norm_text(item.get("teacher")),
            room=norm_text(item.get("room")),
            status=norm_text(item.get("status")) or "upcoming",
            kind=norm_text(item.get("kind")) or "exam",
        )
        for item in raw
        if isinstance(item, dict) and norm_text(item.get("discipline"))
    ]


def sqlite_connection() -> Optional[sqlite3.Connection]:
    if not DB_PATH:
        return None
    try:
        connection = sqlite_db.connect(DB_PATH, timeout=10, row=False)
        connection.execute("PRAGMA journal_mode=WAL")
        return connection
    except Exception:
        return None


def norm_text(value: Any) -> str:
    return re.sub(r"\s+", " ", str(value or "").strip())


def norm_group(value: Any) -> str:
    return norm_text(value).replace(" ", "").upper()


# В плане СибГУТИ одна и та же группа встречается в двух видах: «ИП-514» и «ИП313»
# (13 групп из 195 — без дефиса). Студент тоже вводит по-разному. Поэтому для
# СОПОСТАВЛЕНИЯ используем канонический ключ без разделителей, а для ПОКАЗА —
# единый вид «ИП-313», чтобы список выглядел одинаково и искался с дефисом.
_GROUP_SHAPE = re.compile(r"^([^\W\d_]+)[\s\-_]*(\d.*)$", re.UNICODE)


def canon_group(value: Any) -> str:
    """Ключ сравнения: «ИП-313», «ип 313», «ИП313» → «ИП313»."""
    return re.sub(r"[\s\-\u2010-\u2015_]+", "", norm_text(value)).upper()


def pretty_group(value: Any) -> str:
    """Единый вид для показа: буквы, дефис, цифры («ИП313» → «ИП-313»)."""
    clean = re.sub(r"[\s_]+", "", norm_text(value)).upper()
    match = _GROUP_SHAPE.match(clean)
    if not match:
        return clean
    return f"{match.group(1)}-{match.group(2).lstrip('-')}"


# Курс словами, как его пишет вуз в поле COURSE плана.
_COURSE_WORDS = {
    "первый": 1, "второй": 2, "третий": 3, "четвертый": 4, "четвёртый": 4,
    "пятый": 5, "шестой": 6,
}


def course_from_word(value: Any) -> Optional[int]:
    """«Первый» → 1. Единственный достоверный источник курса — данные вуза."""
    text = norm_text(value).strip().lower()
    if not text:
        return None
    if text.isdigit():
        number = int(text)
        return number if 1 <= number <= 6 else None
    return _COURSE_WORDS.get(text)


def group_course(name: str) -> int:
    """Запасная догадка по названию, когда вуз курс не прислал.

    Формула «6 − цифра» неверна: у СибГУТИ первая цифра — это набор, и он
    убывает (набор 6 — первый курс, 5 — второй и так далее). Из-за старой
    формулы ИС-641 показывалась шестым курсом, хотя она первый.
    Достоверные данные всё равно берём из поля COURSE (см. groups_from_plan).
    """
    digits = "".join(char for char in name if char.isdigit())
    if not digits:
        return 1
    marker = int(digits[0])
    if 1 <= marker <= 6:
        return 7 - marker
    return 1


def group_institute(name: str) -> str:
    normalized = norm_group(name)
    if normalized.startswith(("И", "ГР")):
        return "ИВТ"
    if normalized.startswith(("Т", "Р", "МО", "ММ", "МК", "МП", "МИ", "АП", "АВ")):
        return "ИТ"
    if normalized.startswith(("АБ", "Б")):
        return "ИБ"
    if normalized.startswith("МГ"):
        return "Магистратура"
    if normalized.startswith("З"):
        return "Заочное"
    return "Прочее"


def study_group(name: str, institute: str = "", course: Optional[int] = None, speciality: str = "") -> StudyGroup:
    clean = pretty_group(name)
    return StudyGroup(
        id=canon_group(name),
        name=clean,
        institute=institute or group_institute(clean),
        course=group_course(clean),
        speciality=speciality,
    )


def default_group_registry() -> list[StudyGroup]:
    names = {"ИП-514", "БИ-101"}
    for prefix in DEFAULT_GROUP_PREFIXES:
        for suffix in DEFAULT_GROUP_SUFFIXES:
            names.add(f"{prefix}-{suffix}")
    return [study_group(name) for name in sorted(names)]


def seen_groups_from_db() -> list[StudyGroup]:
    connection = sqlite_connection()
    if not connection:
        return []
    try:
        connection.execute(
            "CREATE TABLE IF NOT EXISTS seen_groups("
            "name TEXT PRIMARY KEY, institute TEXT, course INTEGER, speciality TEXT, updated_at TEXT)"
        )
        rows = connection.execute(
            "SELECT name, institute, course, speciality FROM seen_groups ORDER BY name"
        ).fetchall()
        return [
            study_group(
                name=row[0],
                institute=norm_text(row[1]),
                course=group_course(row[0]),
                speciality=norm_text(row[3]),
            )
            for row in rows
            if norm_group(row[0])
        ]
    except Exception:
        return []
    finally:
        connection.close()


def remember_seen_group(name: str) -> None:
    clean = norm_group(name)
    if not clean:
        return
    connection = sqlite_connection()
    if not connection:
        return
    try:
        connection.execute(
            "CREATE TABLE IF NOT EXISTS seen_groups("
            "name TEXT PRIMARY KEY, institute TEXT, course INTEGER, speciality TEXT, updated_at TEXT)"
        )
        connection.execute(
            "INSERT INTO seen_groups(name, institute, course, speciality, updated_at) VALUES(?,?,?,?,?) "
            "ON CONFLICT(name) DO UPDATE SET "
            "institute=excluded.institute, course=excluded.course, updated_at=excluded.updated_at",
            (clean, group_institute(clean), group_course(clean), "", datetime.now(NSK).isoformat()),
        )
        connection.commit()
    except Exception:
        return
    finally:
        connection.close()


def merge_groups(*sources: list[StudyGroup]) -> list[StudyGroup]:
    merged: dict[str, StudyGroup] = {}
    for source in sources:
        for group in source:
            key = canon_group(group.name)
            if key and key not in merged:
                merged[key] = study_group(
                    group.name,
                    institute=group.institute,
                    course=group.course,
                    speciality=group.speciality,
                )
    return sorted(merged.values(), key=lambda group: group.name)


def as_int(value: Any, default: int = 0) -> int:
    try:
        return int(value)
    except (TypeError, ValueError):
        return default


def object_text(value: Any, keys: tuple[str, ...] = ()) -> str:
    if isinstance(value, dict):
        lookup_keys = keys + (
            "name", "title", "value", "text", "fio", "FIO", "NAME", "TITLE",
            "GROUP", "group", "TEACHER", "teacher", "DISCIPLINE", "discipline",
        )
        for key in lookup_keys:
            if key in value:
                text = object_text(value.get(key), keys)
                if text:
                    return text
        return ""
    if isinstance(value, list):
        return "; ".join(filter(None, (object_text(item, keys) for item in value)))
    return norm_text(value)


def item_value(item: dict[str, Any], keys: tuple[str, ...]) -> Any:
    for key in keys:
        if key in item and item.get(key) not in (None, ""):
            return item.get(key)
    return None


def split_people(value: str) -> list[str]:
    parts = re.split(r"\s*(?:;|\n|\r|,)\s*", value)
    return [part for part in (norm_text(part) for part in parts) if len(part) >= 3]


def schedule_time(value: Any) -> str:
    raw = norm_text(value)
    if not raw:
        return ""
    parsed = parse_sibsutis_datetime(raw)
    if parsed:
        return parsed.strftime("%H:%M")
    match = re.search(r"\d{1,2}:\d{2}", raw)
    return match.group(0).zfill(5) if match else ""


def item_start_time(item: dict[str, Any]) -> str:
    for key in (
        "TIME_BEGIN",
        "time_begin",
        "TIME_START",
        "time_start",
        "START_TIME",
        "start_time",
        "START",
        "startTime",
        "timeStart",
        "PAIR_BEGIN",
        "pair_begin",
        "DATE_BEGIN",
        "date_begin",
        "start",
        "time",
    ):
        value = norm_text(item.get(key))
        if not value:
            continue
        parsed = schedule_time(value)
        if parsed and parsed != "00:00":
            return parsed
    pair_number = as_int(item.get("PAIR") or item.get("pair") or item.get("LESSON_NUMBER") or item.get("lesson_number"))
    return {
        1: "08:00",
        2: "09:50",
        3: "11:40",
        4: "13:45",
        5: "15:35",
        6: "17:25",
        7: "19:15",
    }.get(pair_number, "")


def lesson_end_time(start: str) -> str:
    return {
        "08:00": "09:35",
        "09:50": "11:25",
        "11:40": "13:15",
        "13:45": "15:20",
        "15:35": "17:10",
        "17:25": "19:00",
        "19:15": "20:50",
    }.get(start, "")


def parity_for_day(day: date) -> int:
    # Чётность недели считается от начала семестра (SCHEDULE_PARITY_BASE).
    # 1 = нечётная (неделя базы), 2 = чётная. База приводится к понедельнику своей недели,
    # поэтому корректно работает и на прошлые, и на будущие даты (любой семестр).
    try:
        base = datetime.strptime(parity_base(), "%Y-%m-%d").date()
    except (ValueError, TypeError):
        start_year = day.year if day.month >= 9 else day.year - 1
        base = date(start_year, 9, 1)
    base_monday = base - timedelta(days=base.weekday())
    week_index = (day - base_monday).days // 7
    return 1 if week_index % 2 == 0 else 2


def within_teaching_period(day: date) -> bool:
    # Идёт ли в этот день теоретическое обучение. После TEACHING_END — сессия/каникулы,
    # регулярные пары шаблона на такие даты не проецируем (экзамены отдаются отдельно).
    # Пусто/невалидно → считаем, что период активен (отсечка выключена).
    if not teaching_end():
        return True
    try:
        end = datetime.strptime(teaching_end(), "%Y-%m-%d").date()
    except (ValueError, TypeError):
        return True
    return day <= end


def weekday_title(day: date) -> str:
    return ["Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота", "Воскресенье"][day.weekday()]


def day_code(day: date) -> str:
    return ["mon", "tue", "wed", "thu", "fri", "sat", "sun"][day.weekday()]


def current_monday() -> date:
    today = nsk_today()
    return today - timedelta(days=today.weekday())


def day_cache_key(group: str, day: date) -> str:
    return f"{norm_group(group)}:{day.isoformat()}"


def teacher_cache_key(query: str) -> str:
    return norm_text(query).lower()


def teacher_week_cache_key(query: str, week_start: date) -> str:
    return f"{teacher_cache_key(query)}:{week_start.isoformat()}"


def student_pattern_key(group: str, parity: int, weekday: int) -> str:
    return f"{parity_base()}:{norm_group(group)}:{parity}:{weekday}"


def teacher_pattern_key(query: str, parity: int) -> str:
    return f"{parity_base()}:{teacher_cache_key(query)}:{parity}"


def lesson_to_json(lesson: Lesson) -> dict[str, Any]:
    if hasattr(lesson, "model_dump"):
        return lesson.model_dump()
    return lesson.dict()


def sibsutis_dated_groups(day: date, prefix: str = "sibsutis_fact") -> dict[str, list[dict[str, Any]]]:
    """Строки ЭИОС на дату: {группа: строки плана}. Пусто — записей на дату нет.

    `sibsutis_fact` — факт вуза (только пары с записью на эту дату), `sibsutis_month` — весь день
    по шаблону месяца, если он отличается от основного (оба пишет sibsutis_sync.py).
    """
    key = f"{prefix}:{day.isoformat()}"
    now = time.time()
    hit = FACT_CACHE.get(key)
    if hit and hit[0] > now:
        return hit[1]
    stored = db_get_json(key)
    groups: dict[str, list[dict[str, Any]]] = {}
    if isinstance(stored, dict) and isinstance(stored.get("groups"), dict):
        for name, rows in stored["groups"].items():
            if isinstance(rows, list):
                groups[canon_group(name)] = [row for row in rows if isinstance(row, dict)]
    FACT_CACHE[key] = (now + FACT_CACHE_SECONDS, groups)
    return groups


def sibsutis_fact_groups(day: date) -> dict[str, list[dict[str, Any]]]:
    """Факт дня из ЭИОС: {группа: строки плана}."""
    return sibsutis_dated_groups(day, "sibsutis_fact")


def fact_lessons_for_group(group: str, day: date) -> Optional[list[Lesson]]:
    """Пары группы с записью на дату (переносы, другие аудитории). None — записей нет.

    Это НЕ весь день: остальные пары берутся из шаблона, см. overlay_fact.
    """
    rows = sibsutis_fact_groups(day).get(canon_group(group))
    if rows is None:
        return None
    return dedupe_lessons([lesson_from_item(row) for row in rows])


def month_lessons_for_group(group: str, day: date) -> Optional[list[Lesson]]:
    """Весь день по шаблону месяца, если он отличается от основного. None — действует основной шаблон."""
    rows = sibsutis_dated_groups(day, "sibsutis_month").get(canon_group(group))
    if rows is None:
        return None
    return dedupe_lessons([lesson_from_item(row) for row in rows])


def overlay_fact(template: list[Lesson], fact: Optional[list[Lesson]]) -> list[Lesson]:
    """Факт вуза поверх шаблона дня: в слоте, где есть факт, — пары факта, в остальных — шаблон.

    На дату сайт СибГУТИ публикует не весь день, а только пары, у которых есть запись на эту
    дату. 14.10.2026 у 35 из 48 групп в факте была одна пара, а сервер заменял им весь день —
    у ИП-415 осталась одна пара из четырёх. Пустой факт ничего не отменяет.
    """
    if not fact:
        return list(template)
    covered = {lesson.start for lesson in fact}
    merged = [lesson for lesson in template if lesson.start not in covered] + list(fact)
    return sorted(merged, key=lambda lesson: (lesson.start or "99:99", lesson.end or "99:99"))


def put_bounded(cache: dict, key: Any, value: Any, limit: int) -> None:
    """Записать в кэш с потолком: свежая запись встаёт в конец, лишние самые старые удаляются."""
    cache.pop(key, None)
    cache[key] = value
    while len(cache) > limit:
        cache.pop(next(iter(cache)))


def cached_student_lessons(group: str, day: date) -> Optional[list[Lesson]]:
    item = STUDENT_DAY_CACHE.get(day_cache_key(group, day))
    if item:
        expires, lessons = item
        if expires > time.time():
            return lessons
        STUDENT_DAY_CACHE.pop(day_cache_key(group, day), None)
    # durable SQLite archive for PAST dates (history is immutable, survives restart)
    if day < nsk_today():
        persisted = db_get_json("day:" + day_cache_key(group, day))
        if isinstance(persisted, list):
            lessons = lessons_from_raw_items([entry for entry in persisted if isinstance(entry, dict)])
            if lessons:
                return lessons
            db_delete_json("day:" + day_cache_key(group, day))
    return None


def set_cached_student_lessons(group: str, day: date, lessons: list[Lesson]) -> None:
    # Пустой ответ из успешно загруженного плана тоже достоверен. Храним его в
    # памяти; сетевые ошибки сюда не передаются и не превращаются в «пар нет».
    put_bounded(STUDENT_DAY_CACHE, day_cache_key(group, day), (time.time() + FAST_CACHE_TTL, lessons),
                STUDENT_DAY_CACHE_LIMIT)
    if not lessons:
        return
    try:
        db_set_json("day:" + day_cache_key(group, day), [lesson_to_json(lesson) for lesson in lessons])
    except Exception:
        pass


def _cached_pattern_payload(cache: dict, cache_key: str, db_key: str, content: str) -> Optional[dict[str, Any]]:
    """Шаблон в актуальном формате — словарь с неделей записи. Записи старого формата
    (просто список) не годятся: неизвестно, с какой недели они сняты, — удаляем при встрече."""
    payload = cache.get(cache_key)
    if payload is None:
        payload = db_get_json(db_key)
        if isinstance(payload, dict) and isinstance(payload.get(content), list):
            cache[cache_key] = payload
    if payload is not None and not (isinstance(payload, dict) and isinstance(payload.get(content), list)):
        cache.pop(cache_key, None)
        db_delete_json(db_key)
        return None
    return payload


def _pattern_stamp(payload: Any) -> tuple[float, str]:
    """Момент записи шаблона — для вытеснения и чистки: актуальные записи несут saved_at
    и неделю, записи старого формата считаются самыми старыми. Значение из settings
    приходит строкой JSON — разбираем."""
    if isinstance(payload, str):
        try:
            payload = json.loads(payload)
        except ValueError:
            return (0.0, "")
    if isinstance(payload, dict):
        saved_at = payload.get("saved_at")
        if isinstance(saved_at, (int, float)):
            return (float(saved_at), norm_text(payload.get("week")))
    return (0.0, "")


def cached_student_pattern_lessons(group: str, day: date) -> Optional[list[Lesson]]:
    if not within_teaching_period(day):
        return None
    key = student_pattern_key(group, parity_for_day(day), day.isoweekday())
    payload = _cached_pattern_payload(STUDENT_PATTERN_CACHE, key, f"student_pattern:{key}", "lessons")
    # Шаблон отвечает только за свою неделю: переносы и замены одной недели, показанные
    # на каждой второй неделе той же чётности, выдавали бы чужие даты за настоящее
    # расписание (BE-API-1-01).
    if payload is None or payload.get("week") != (day - timedelta(days=day.weekday())).isoformat():
        return None
    lessons = lessons_from_raw_items([item for item in payload["lessons"] if isinstance(item, dict)])
    if lessons:
        return lessons
    STUDENT_PATTERN_CACHE.pop(key, None)
    db_delete_json(f"student_pattern:{key}")
    return None


def set_student_pattern_lessons(group: str, day: date, lessons: list[Lesson]) -> None:
    key = student_pattern_key(group, parity_for_day(day), day.isoweekday())
    if not lessons:
        STUDENT_PATTERN_CACHE.pop(key, None)
        db_delete_json(f"student_pattern:{key}")
        return
    # Записываем шаблон вместе с его неделей: воспроизвести его можно только на ней
    # (BE-API-1-01); потолок ограничивает перебор кодов групп (BE-API-1-02).
    payload = {"week": (day - timedelta(days=day.weekday())).isoformat(), "saved_at": time.time(),
               "lessons": [lesson_to_json(lesson) for lesson in lessons]}
    put_bounded(STUDENT_PATTERN_CACHE, key, payload, STUDENT_PATTERN_CACHE_LIMIT)
    db_set_json(f"student_pattern:{key}", payload)
    _bound_pattern_rows("student_pattern", STUDENT_PATTERN_CACHE_LIMIT)


def parts_from_raw(raw: Any) -> Optional[list[LessonPart]]:
    if not isinstance(raw, list):
        return None
    parts = [
        LessonPart(
            subgroup=norm_text(part.get("subgroup")),
            teachers=[norm_text(t) for t in part.get("teachers") or [] if norm_text(t)],
            room=norm_text(part.get("room")),
        )
        for part in raw if isinstance(part, dict)
    ]
    return parts or None


def lessons_from_raw_items(raw_items: list[dict[str, Any]]) -> list[Lesson]:
    return [
        Lesson(
            id=str(uuid4()),
            start=item.get("start", ""),
            end=item.get("end", ""),
            name=item.get("name", ""),
            type=item.get("type", "Занятие"),
            teachers=item.get("teachers", []),
            room=item.get("room", ""),
            subgroups=parts_from_raw(item.get("subgroups")),
        )
        for item in raw_items
    ]


def week_day_by_title(title: str) -> Optional[date]:
    order = {
        "понедельник": 0,
        "вторник": 1,
        "среда": 2,
        "четверг": 3,
        "пятница": 4,
        "суббота": 5,
    }
    offset = order.get(norm_text(title).lower())
    if offset is None:
        return None
    return current_monday() + timedelta(days=offset)


def item_email(item: dict[str, Any]) -> str:
    for key in ("EMAIL", "EMAIL_TEACHER", "TEACHER_EMAIL", "MAIL", "E_MAIL", "email", "mail"):
        value = norm_text(item.get(key))
        if "@" in value:
            return value
    return ""


def item_teachers(item: dict[str, Any]) -> list[str]:
    raw = item_value(
        item,
        (
            "TEACHERS",
            "teachers",
            "TEACHER",
            "teacher",
            "teacher_name",
            "TEACHER_NAME",
            "TEACHER_FIO",
            "teacher_fio",
            "LECTURER",
            "lecturer",
            "EMPLOYEE",
            "employee",
            "PREPOD",
            "prepod",
        ),
    )
    if isinstance(raw, list):
        people = [object_text(value, ("fio", "FIO", "full_name", "name", "title")) for value in raw]
        return [person for person in (norm_text(value) for value in people) if person]
    text = object_text(raw, ("fio", "FIO", "full_name", "name", "title"))
    return split_people(text) or ([text] if text else [])


def item_teacher(item: dict[str, Any]) -> str:
    return "; ".join(item_teachers(item))


def item_discipline(item: dict[str, Any]) -> str:
    return object_text(
        item_value(
            item,
            (
                "DISCIPLINE",
                "discipline",
                "DISCIPLINE_NAME",
                "discipline_name",
                "SUBJECT",
                "subject",
                "SUBJECT_NAME",
                "subject_name",
                "LESSON",
                "lesson",
                "name",
                "title",
            ),
        )
    )


def item_groups(item: dict[str, Any]) -> list[str]:
    raw = item_value(
        item,
        (
            "GROUPS",
            "groups",
            "STUDY_GROUPS",
            "study_groups",
            "GROUP",
            "group",
            "GROUP_NAME",
            "group_name",
            "STUDY_GROUP",
            "study_group",
            "groupTitle",
        ),
    )
    if isinstance(raw, list):
        values = [object_text(value, ("GROUP", "group", "name", "title")) for value in raw]
    else:
        text = object_text(raw, ("GROUP", "group", "name", "title"))
        values = re.split(r"\s*(?:;|,|\n|\r)\s*", text) if text else []
    return [value for value in (norm_group(item) for item in values) if value]


def item_group(item: dict[str, Any]) -> str:
    groups = item_groups(item)
    return groups[0] if groups else ""


def item_week_day(item: dict[str, Any]) -> int:
    value = item_value(
        item,
        (
            "WEEK_DAY",
            "week_day",
            "weekday",
            "DAY_WEEK",
            "day_week",
            "DAY_OF_WEEK",
            "day_of_week",
            "DAY",
            "day",
            "DAY_NUMBER",
            "day_number",
        ),
    )
    number = as_int(value)
    if number:
        return number
    return {
        "понедельник": 1,
        "вторник": 2,
        "среда": 3,
        "четверг": 4,
        "пятница": 5,
        "суббота": 6,
        "воскресенье": 7,
        "monday": 1,
        "tuesday": 2,
        "wednesday": 3,
        "thursday": 4,
        "friday": 5,
        "saturday": 6,
        "sunday": 7,
    }.get(norm_text(value).lower(), 0)


def item_week(item: dict[str, Any]) -> int:
    value = item_value(
        item,
        (
            "WEEK",
            "week",
            "WEEK_NUMBER",
            "week_number",
            "WEEK_TYPE",
            "week_type",
            "PARITY",
            "parity",
            "WEEK_PARITY",
            "week_parity",
        ),
    )
    number = as_int(value)
    if number:
        return number
    text = norm_text(value).lower()
    if "нечет" in text or "нечёт" in text:
        return 1
    if "чет" in text:
        return 2
    return 0


def item_lesson_type(item: dict[str, Any]) -> str:
    return object_text(
        item_value(
            item,
            (
                "TYPE_LESSON",
                "type_lesson",
                "LESSON_TYPE",
                "lesson_type",
                "TYPE",
                "type",
                "kind",
            ),
        )
    )


def item_room(item: dict[str, Any]) -> str:
    return object_text(
        item_value(
            item,
            (
                "CLASSROOM",
                "classroom",
                "AUDITORIUM",
                "auditorium",
                "AUD",
                "aud",
                "ROOM",
                "room",
                "CABINET",
                "cabinet",
            ),
        )
    )


def item_date_value(item: dict[str, Any], keys: tuple[str, ...]) -> Optional[datetime]:
    for key in keys:
        value = object_text(item.get(key))
        if not value:
            continue
        parsed = parse_sibsutis_datetime(value)
        if parsed:
            return parsed
    return None


def item_start_date(item: dict[str, Any]) -> Optional[datetime]:
    return item_date_value(item, ("DATE_BEGIN", "date_begin", "DATE_START", "date_start", "START_DATE", "start_date", "date", "start"))


def item_end_date(item: dict[str, Any]) -> Optional[datetime]:
    return item_date_value(item, ("DATE_END", "date_end", "DATE_FINISH", "date_finish", "END_DATE", "end_date", "finish", "end"))


def item_subgroup(item: dict[str, Any]) -> str:
    """«Подгруппа 1» из плана СибГУТИ; голую цифру дополняем словом."""
    label = norm_text(item.get("SUBGROUP") or item.get("subgroup"))
    return f"Подгруппа {label}" if label.isdigit() else label


def lesson_from_item(item: dict[str, Any], with_subgroup: bool = True) -> Lesson:
    start = item_start_time(item)
    teachers = item_teachers(item)
    room = item_room(item)
    subgroup = item_subgroup(item) if with_subgroup else ""
    return Lesson(
        id=str(uuid4()),
        start=start,
        end=lesson_end_time(start),
        name=item_discipline(item) or "Занятие",
        type=item_lesson_type(item) or "Занятие",
        teachers=teachers,
        room=room,
        subgroups=[LessonPart(subgroup=subgroup, teachers=teachers, room=room)] if subgroup else None,
    )


def lesson_from_exam_item(item: dict[str, Any]) -> Optional[Lesson]:
    raw_date = norm_text(item.get("DATE_BEGIN") or item.get("date_begin") or item.get("date"))
    parsed = parse_sibsutis_datetime(raw_date)
    if not parsed:
        return None
    start = parsed.strftime("%H:%M")
    teacher = item_teacher(item)
    type_text = item_lesson_type(item) or "Экзамен"
    end_at = item_end_date(item)
    teachers = item_teachers(item) or ([teacher] if teacher else [])
    room = item_room(item)
    subgroup = item_subgroup(item)
    note = norm_text(item.get("NOTE") or item.get("note"))
    raw_status = norm_text(item.get("STATUS") or item.get("status"))
    return Lesson(
        id=str(uuid4()),
        start=start,
        end=end_at.strftime("%H:%M") if end_at and end_at.date() == parsed.date() and end_at > parsed else "",
        name=item_discipline(item) or "Экзамен",
        type=type_text,
        teachers=teachers,
        room=room,
        subgroups=[LessonPart(subgroup=subgroup, teachers=teachers, room=room)] if subgroup else None,
        kind=_winter_exam_kind(type_text),
        status=raw_status if raw_status in schedule_normalize.STATUSES else (
            schedule_normalize.status_of(type_text, raw_status, note) or None),
        note=note or None,
    )


def item_matches_day(item: dict[str, Any], day: date) -> bool:
    week_day = item_week_day(item)
    if week_day and week_day != day.isoweekday():
        return False
    starts_at = item_start_date(item)
    ends_at = item_end_date(item)
    if starts_at and ends_at:
        if not (starts_at.date() <= day <= ends_at.date()):
            return False
    elif starts_at and not week_day:
        if starts_at.date() != day:
            return False
    elif not within_teaching_period(day):
        # Шаблонная пара без явных дат: не проецируем за конец семестра (сессия/каникулы).
        return False
    week = item_week(item)
    return week in (0, parity_for_day(day))


def dedupe_lessons(lessons: list[Lesson]) -> list[Lesson]:
    """Схлопывает дубли пар — общие правила всех вузов (schedule_normalize.merge).

    В плане СибГУТИ одна и та же пара нередко продублирована десятки раз (особенно
    «Иностранный язык» — по числу подгрупп/преподавателей потока). У группы в один
    временной слот не может быть двух разных занятий, поэтому пары с одинаковыми
    (начало, конец, предмет, тип) — это один слот. Подгруппы с разными кабинетами
    остаются списком (ИП-514: Подгруппа 1 — а.422 (К.5), Подгруппа 2 — а.419 (К.1)),
    подгруппы в одном кабинете — одна пара с преподавателями через запятую, разные
    аудитории без подгрупп — через запятую.
    """
    prepared = []
    for lesson in lessons:
        item = schedule_normalize.prepare({
            "id": lesson.id, "start": lesson.start, "end": lesson.end, "name": lesson.name,
            "type": lesson.type, "kind": lesson.kind, "status": lesson.status or "", "note": lesson.note or "",
            "building": lesson.building or "", "teachers": lesson.teachers, "room": lesson.room,
            "groups": lesson.groups or [],
            "subgroups": [{"subgroup": p.subgroup, "teachers": p.teachers, "room": p.room}
                          for p in lesson.subgroups or []] or None,
        })
        if item is not None:
            item["type"] = lesson.type      # тип СибГУТИ отдаём как есть («Лекционные занятия»)
            prepared.append(item)
    result = []
    for merged in schedule_normalize.merge(prepared):
        result.append(Lesson(
            id=merged["id"] or str(uuid4()), start=merged["start"], end=merged["end"], name=merged["name"],
            type=merged["type"], teachers=merged["teachers"], room=merged["room"],
            groups=merged["groups"] or None, kind=merged["kind"], status=merged["status"] or None,
            note=merged["note"] or None, building=merged["building"] or None,
            subgroups=[LessonPart(**part) for part in merged["subgroups"]] if merged["subgroups"] else None,
        ))
    return result


def subgroup_order(name: str) -> tuple[int, str]:
    number = re.search(r"\d+", name)
    return (int(number.group()) if number else 999, name)


def lessons_for_group(plan: list[dict[str, Any]], group: str, day: date) -> list[Lesson]:
    wanted = canon_group(group)
    if not wanted:
        return []
    lessons = [
        lesson_from_item(item)
        for item in plan
        if wanted in {canon_group(name) for name in item_groups(item)} and item_matches_day(item, day)
    ]
    return dedupe_lessons(lessons)


def teacher_days(
    plan: list[dict[str, Any]],
    teacher_query: str,
    exam_plan: Optional[list[dict[str, Any]]] = None,
    week_start: Optional[date] = None,
) -> list[ScheduleDay]:
    query = norm_text(teacher_query).lower()
    if not query:
        return []
    monday = week_start or (nsk_today() - timedelta(days=nsk_today().weekday()))
    days: list[ScheduleDay] = []
    for offset in range(6):
        day = monday + timedelta(days=offset)
        matched = [
            item for item in plan
            if any(query in teacher.lower() for teacher in item_teachers(item)) and item_matches_day(item, day)
        ]
        # Подгруппы здесь не нужны: у преподавателя на паре один кабинет, а метки
        # «Подгруппа 1» разных групп склеились бы в одну.
        lessons = [lesson_from_item(item, with_subgroup=False) for item in matched]
        # Преподавателю важно, у каких групп пара: одна лекция идёт сразу у потока.
        groups_by_slot: dict[tuple, set[str]] = {}
        for item, lesson in zip(matched, lessons):
            slot = (lesson.start, lesson.end, norm_text(lesson.name).lower(), lesson.type)
            groups_by_slot.setdefault(slot, set()).update(g for g in item_groups(item) if g)
        if exam_plan:
            for item in exam_plan:
                raw_date = norm_text(item.get("DATE_BEGIN") or item.get("date_begin") or item.get("date"))
                parsed = parse_sibsutis_datetime(raw_date) if raw_date else None
                if any(query in teacher.lower() for teacher in item_teachers(item)) and parsed and parsed.date() == day:
                    lesson = lesson_from_exam_item(item)
                    if lesson:
                        lessons.append(lesson)
        # Одна лекция для нескольких групп повторяется в исходном плане.
        lessons = dedupe_lessons(lessons)
        for lesson in lessons:
            slot = (lesson.start, lesson.end, norm_text(lesson.name).lower(), lesson.type)
            if groups_by_slot.get(slot):
                lesson.groups = sorted(groups_by_slot[slot])
        days.append(
            ScheduleDay(
                id=str(uuid4()),
                title=weekday_title(day),
                date=day.strftime("%d.%m"),
                lessons=lessons,
            )
        )
    return days


def complete_week_days(days: list[ScheduleDay]) -> list[ScheduleDay]:
    order = ["Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота"]
    by_title = {day.title: day for day in days}
    monday = current_monday()
    return [
        by_title.get(title, ScheduleDay(id=str(uuid4()), title=title,
                                      date=(monday + timedelta(days=offset)).strftime("%d.%m"), lessons=[]))
        for offset, title in enumerate(order)
    ]


def schedule_day_to_json(day: ScheduleDay) -> dict[str, Any]:
    return {
        "title": day.title,
        "lessons": [lesson_to_json(lesson) for lesson in day.lessons],
    }


def teacher_pattern_days(query: str, week_start: date) -> Optional[list[ScheduleDay]]:
    if not within_teaching_period(week_start):
        return None
    key = teacher_pattern_key(query, parity_for_day(week_start))
    payload = _cached_pattern_payload(TEACHER_PATTERN_CACHE, key, f"teacher_pattern:{key}", "days")
    # Шаблон отвечает только за свою неделю: датозависимые пары плана и переносы одной
    # недели, показанные на каждой второй неделе той же чётности, выдавали бы чужие
    # даты и кабинеты за настоящее расписание (BE-API-1-01).
    if payload is None or payload.get("week") != week_start.isoformat():
        return None
    raw_days = [item for item in payload["days"] if isinstance(item, dict)]
    if not any(item.get("lessons") for item in raw_days):
        # Пустой шаблон не отвечает ни за какую неделю — убираем его совсем.
        TEACHER_PATTERN_CACHE.pop(key, None)
        db_delete_json(f"teacher_pattern:{key}")
        return None
    by_title = {norm_text(item.get("title")): item for item in raw_days}
    days: list[ScheduleDay] = []
    for offset in range(6):
        day = week_start + timedelta(days=offset)
        title = weekday_title(day)
        raw = by_title.get(title, {})
        raw_lessons = raw.get("lessons", []) if isinstance(raw, dict) else []
        lessons = lessons_from_raw_items([item for item in raw_lessons if isinstance(item, dict)])
        days.append(ScheduleDay(id=str(uuid4()), title=title, date=day.strftime("%d.%m"), lessons=lessons))
    return days


def set_teacher_pattern_days(query: str, week_start: date, days: list[ScheduleDay]) -> None:
    key = teacher_pattern_key(query, parity_for_day(week_start))
    if not any(day.lessons for day in days):
        TEACHER_PATTERN_CACHE.pop(key, None)
        db_delete_json(f"teacher_pattern:{key}")
        return
    # Записываем шаблон вместе с его неделей: воспроизвести его можно только на ней
    # (BE-API-1-01); потолок ограничивает перебор подстрок имени (BE-API-1-02).
    payload = {"week": week_start.isoformat(), "saved_at": time.time(),
               "days": [schedule_day_to_json(day) for day in days]}
    put_bounded(TEACHER_PATTERN_CACHE, key, payload, TEACHER_PATTERN_CACHE_LIMIT)
    db_set_json(f"teacher_pattern:{key}", payload)
    _bound_pattern_rows("teacher_pattern", TEACHER_PATTERN_CACHE_LIMIT)


def _bound_pattern_rows(prefix: str, limit: int) -> None:
    # Строк шаблона в settings — не больше потолка памяти: ключ — текст из запроса,
    # без потолка каждая подстрока имени преподавателя оставляла бы строку навсегда.
    if not DB_PATH:
        return
    try:
        connection = sqlite_db.connect(DB_PATH, timeout=10, row=False)
        connection.execute("PRAGMA journal_mode=WAL")
        rows = connection.execute(
            "SELECT key, value FROM settings WHERE key LIKE ?", (f"{prefix}:%",)
        ).fetchall()
        stale = sorted((_pattern_stamp(value), key) for key, value in rows)
        for _, key in stale[:max(0, len(stale) - limit)]:
            connection.execute("DELETE FROM settings WHERE key=?", (key,))
        connection.commit()
        connection.close()
    except Exception as e:
        log.warning("pattern rows bound failed: %r", e)


def teachers_from_plan(plan: list[dict[str, Any]]) -> list[Teacher]:
    teachers: dict[str, dict[str, Any]] = {}
    for item in plan:
        for name in item_teachers(item):
            if not name:
                continue
            data = teachers.setdefault(name, {"subjects": set(), "email": ""})
            subject = item_discipline(item)
            if subject:
                data["subjects"].add(subject)
            email = item_email(item)
            if email and not data["email"]:
                data["email"] = email
    return [
        Teacher(
            id=str(uuid4()),
            name=name,
            subjects=sorted(data["subjects"]),
            email=data["email"],
        )
        for name, data in sorted(teachers.items(), key=lambda pair: pair[0])
    ]


def groups_from_plan(plan: list[dict[str, Any]]) -> list[StudyGroup]:
    groups: dict[str, dict[str, Any]] = {}
    for item in plan:
        for name in item_groups(item):
            if not name:
                continue
            key = norm_group(name)
            if not key or key in groups:
                continue
            institute = norm_text(
                item.get("INSTITUTE")
                or item.get("FACULTY")
                or item.get("DEPARTMENT")
                or item.get("institute")
                or item.get("faculty")
                or item.get("department")
            )
            speciality = norm_text(
                item.get("SPECIALITY")
                or item.get("SPECIALTY")
                or item.get("DIRECTION")
                or item.get("speciality")
                or item.get("specialty")
                or item.get("direction")
            )
            # COURSE приходит от вуза («Первый»/«Третий») — ему и верим.
            course = course_from_word(
                item.get("COURSE") or item.get("course") or item.get("KURS")
            ) or group_course(name)
            groups[key] = {
                "name": name.upper(),
                "institute": institute,
                "course": course,
                "speciality": speciality,
            }
    return [
        study_group(
            value["name"],
            institute=value["institute"],
            course=value["course"],
            speciality=value["speciality"],
        )
        for key, value in sorted(groups.items(), key=lambda pair: pair[1]["name"])
    ]


def merge_exam_teachers(teachers: list[Teacher], exam_plan: Optional[list[dict[str, Any]]]) -> list[Teacher]:
    if not exam_plan:
        return teachers
    indexed: dict[str, dict[str, Any]] = {
        teacher.name: {"subjects": set(teacher.subjects), "email": teacher.email}
        for teacher in teachers
    }
    for item in exam_plan:
        for name in item_teachers(item):
            if not name:
                continue
            data = indexed.setdefault(name, {"subjects": set(), "email": ""})
            subject = item_discipline(item)
            if subject:
                data["subjects"].add(subject)
            email = item_email(item)
            if email and not data["email"]:
                data["email"] = email
    return [
        Teacher(
            id=str(uuid4()),
            name=name,
            subjects=sorted(data["subjects"]),
            email=data["email"],
        )
        for name, data in sorted(indexed.items(), key=lambda pair: pair[0])
    ]


# ── Подхват нового refresh-токена без перезапуска ────────────────────────────
# Токен СибГУТИ одноразовый и время от времени умирает: тогда расписание живёт
# только на кэше плана. Чтобы заменить его, не заходя в код и не перезапуская
# сервис, достаточно записать новый токен в файл на сервере:
#
#     echo "<новый refresh_token>" > /etc/timora/sibsutis_refresh_token
#
# Файл проверяется по времени изменения при каждом обращении к токену: как только
# он новее применённого, значение уходит в базу и сразу используется. Приложение и
# мини-апп берут расписание с сервера, поэтому обновление подхватывается везде само.
# Смотрим два места. Каталог данных надёжнее: он принадлежит пользователю сервиса,
# тогда как файл в /etc, созданный от root, сервис прочитать не сможет.
TOKEN_FILES = [
    path for path in (
        os.environ.get("SIBSUTIS_TOKEN_FILE", ""),
        os.path.join(os.path.dirname(DB_PATH) if DB_PATH else "/opt/timora/data", "sibsutis_refresh_token"),
        "/etc/timora/sibsutis_refresh_token",
    ) if path
]
_TOKEN_FILE_STATE: dict[str, float] = {}


def _token_from_file() -> str:
    """Новый токен из файла, если файл изменился с прошлой проверки.

    Принимает и «голый» токен, и целиком JSON, который отдаёт вуз
    ({"status_code":200,"access_token":…,"refresh_token":…}) — вставлять удобнее как есть.
    """
    raw = ""
    for path in TOKEN_FILES:
        try:
            mtime = os.path.getmtime(path)
        except OSError:
            continue
        if mtime <= _TOKEN_FILE_STATE.get(path, 0.0):
            continue
        try:
            with open(path, encoding="utf-8") as file:
                content = file.read().strip()
        except OSError as error:
            # Чаще всего это права: файл создан от root, а сервис работает под timora.
            log.warning("файл токена %s не читается: %s", path, type(error).__name__)
            continue
        _TOKEN_FILE_STATE[path] = mtime
        if content:
            raw = content
            break
    if not raw:
        return ""
    if raw.lstrip().startswith("{"):
        try:
            payload = json.loads(raw)
            raw = str(payload.get("refresh_token") or "").strip()
        except (ValueError, AttributeError):
            log.warning("файл токена: не удалось разобрать JSON")
            return ""
    return raw


def _apply_new_token(token: str) -> None:
    """Готовит новый токен к проверке и снимает паузу после прошлых неудач.

    В базу НЕ пишем: если источник токен отклонит, нельзя потерять прежний.
    Сохранит его успешный обмен в sibsutis_access_token — там же, где всегда.
    """
    REFRESH_TOKEN_STATE["pending"] = token
    REFRESH_TOKEN_STATE["failed_until"] = 0
    ACCESS_TOKEN_STATE["token"] = ""
    ACCESS_TOKEN_STATE["expires"] = 0
    # План и экзамены перечитаем при следующем обращении, уже с новым токеном.
    # Снимаем и паузу после прошлых неудач, иначе обновление ждало бы её конца.
    for cache in (PLAN_CACHE, EXAM_CACHE):
        cache["expires"] = 0
        cache["failed_until"] = 0
    log.warning("подхвачен новый refresh-токен СибГУТИ из файла")


# Обмен одноразового токена — отдельные параметры: 10 секунд через резидентский
# прокси мало, а потерянный ответ стоит порванной цепочки токенов.
TOKEN_EXCHANGE_TIMEOUT = 25   # заведомо меньше SCHEDULE_FETCH_TIMEOUT
TOKEN_NETWORK_BACKOFF = 120          # после сетевого сбоя ждём и пробуем ТОТ ЖЕ токен
# Все известные токены вуз явно отклонил — сами они не оживут. Раньше повтор шёл через
# минуту (UPSTREAM_FAILURE_TTL), и раз в минуту чьё-то открытие мини-аппа ждало 2–3 с,
# пока сервер перебирал мёртвые токены через прокси (121 попытка за сутки 16.09.2026).
# Новый токен из файла снимает паузу сразу (_apply_new_token), так что ждать его не придётся.
TOKEN_DEAD_BACKOFF = int(os.environ.get("SIBSUTIS_TOKEN_DEAD_BACKOFF", str(6 * 3600)))
TOKEN_HISTORY_KEY = "refresh_token_history"
TOKEN_HISTORY_SIZE = 5
_TOKEN_PROXY_INDEX = {"value": 0}


def _next_token_proxy():
    """Прокси по кругу — но по одному на попытку, а не перебором внутри одной."""
    proxies = proxy_list()
    if not proxies:
        return None
    index = _TOKEN_PROXY_INDEX["value"] % len(proxies)
    _TOKEN_PROXY_INDEX["value"] = index + 1
    return proxies[index]


def _token_history() -> list:
    history = db_get_json(TOKEN_HISTORY_KEY)
    return [t for t in history if isinstance(t, str) and t] if isinstance(history, list) else []


def _remember_token(token: str) -> None:
    """Хранит последние выданные токены.

    Зачем: если ответ на удачный обмен потерялся, в базе остался ПРЕДЫДУЩИЙ токен —
    и он, скорее всего, уже мёртв. История позволяет попробовать соседние значения,
    а не сдаваться на первом «Invalid refresh token».
    """
    history = [token] + [t for t in _token_history() if t != token]
    db_set_json(TOKEN_HISTORY_KEY, history[:TOKEN_HISTORY_SIZE])


def _refresh_candidates(primary: str) -> list:
    """Токены к проверке: сначала текущий, затем ранее выданные."""
    seen, out = set(), []
    for token in [primary] + _token_history():
        if token and token not in seen:
            seen.add(token)
            out.append(token)
    return out


async def sibsutis_access_token(force_refresh: bool = False, rejected_token: Optional[str] = None) -> Optional[str]:
    # План и экзамены часто запрашиваются одновременно; refresh-токен одноразовый.
    observed_token = rejected_token if rejected_token is not None else ACCESS_TOKEN_STATE["token"]
    # Быстрый путь ДО замка. Проверка паузы раньше стояла только внутри замка, и пока один
    # запрос менял токен (до 25 с на кандидата при медленном прокси), остальные студенты
    # ждали в очереди — хотя ответ им заведомо «токена нет, берите сохранённый план».
    if not force_refresh:
        now = time.time()
        if ACCESS_TOKEN_STATE["token"] and ACCESS_TOKEN_STATE["expires"] > now:
            return ACCESS_TOKEN_STATE["token"]
        if REFRESH_TOKEN_STATE.get("failed_until", 0) > now:
            return None
        if ACCESS_TOKEN_LOCK.locked() and REFRESH_TOKEN_STATE.get("dead_since"):
            return None
    async with ACCESS_TOKEN_LOCK:
        now = time.time()
        current = ACCESS_TOKEN_STATE["token"]
        if current and ACCESS_TOKEN_STATE["expires"] > now:
            if not force_refresh or current != observed_token:
                return current
        # Новый токен, положенный в файл, важнее и базы, и паузы после неудач.
        fresh = _token_from_file()
        if fresh:
            _apply_new_token(fresh)
            now = time.time()
        if REFRESH_TOKEN_STATE.get("failed_until", 0) > now:
            return None
        # Токен из файла проверяем первым — он и есть «свежий, только что положенный».
        refresh_token = REFRESH_TOKEN_STATE.pop("pending", "") or db_refresh_token() or REFRESH_TOKEN_STATE["token"]
        if not refresh_token:
            return None
        # Refresh-токен ОДНОРАЗОВЫЙ: удачный обмен гасит старый и выдаёт новый.
        # Поэтому его нельзя переотправлять «на всякий случай»: если первый запрос
        # дошёл до вуза, повтор гарантированно получит «Invalid refresh token»,
        # а цепочка окажется порванной навсегда. Отсюда два правила ниже:
        #   • сетевой сбой → НЕ повторяем этот же токен, ждём и пробуем позже;
        #   • явный отказ → токен точно мёртв, пробуем предыдущий из истории.
        for candidate in _refresh_candidates(refresh_token):
            proxy = _next_token_proxy()
            try:
                async with async_client(timeout=TOKEN_EXCHANGE_TIMEOUT, proxy=proxy) as client:
                    response = await client.post(
                        f"{SIBSUTIS_BASE}/update_tokens/",
                        data={"token": candidate},
                        headers={"Content-Type": "application/x-www-form-urlencoded"},
                    )
            except Exception as error:
                # Ответ мог потеряться уже ПОСЛЕ того, как вуз обменял токен, —
                # понять это нельзя. Второй раз тем же токеном не бьём.
                log.warning("update_tokens: связь оборвалась (%s), токен не тратим повторно",
                            type(error).__name__)
                REFRESH_TOKEN_STATE["failed_until"] = time.time() + TOKEN_NETWORK_BACKOFF
                return None

            if response.status_code != 200:
                log.warning("update_tokens: источник ответил HTTP %s — повтор позже",
                            response.status_code)
                REFRESH_TOKEN_STATE["failed_until"] = time.time() + TOKEN_NETWORK_BACKOFF
                return None

            try:
                payload = response.json()
            except ValueError:
                log.warning("update_tokens: ответ не JSON — повтор позже")
                REFRESH_TOKEN_STATE["failed_until"] = time.time() + TOKEN_NETWORK_BACKOFF
                return None

            if isinstance(payload, dict) and as_int(payload.get("status_code")) == 200:
                access_token = payload.get("access_token")
                if not access_token:
                    break
                rotated = payload.get("refresh_token") or candidate
                REFRESH_TOKEN_STATE["token"] = rotated
                REFRESH_TOKEN_STATE["failed_until"] = 0
                REFRESH_TOKEN_STATE["dead_since"] = 0     # источник снова отвечает
                db_set_json("sibsutis_token_dead_since", {"at": 0})
                save_refresh_token(rotated)
                _remember_token(rotated)
                ACCESS_TOKEN_STATE["token"] = access_token
                ACCESS_TOKEN_STATE["expires"] = time.time() + 50 * 60
                # Успех тоже пишем в лог: без этого невозможно понять, когда цепочка
                # оборвалась — именно этого не хватило при прошлом разборе.
                log.warning("update_tokens: токен обновлён (следующий …%s)", rotated[-6:])
                return access_token

            # Явный отказ — этот токен мёртв. Пробуем предыдущий: он мог остаться
            # живым, если ответ на прошлый обмен до нас не дошёл.
            log.warning("update_tokens отклонён источником (%s) для токена …%s",
                        (payload or {}).get("msg", "без причины"), candidate[-6:])

        log.warning(
            "все известные refresh-токены СибГУТИ отклонены — положите новый в "
            "/opt/timora/data/sibsutis_refresh_token (см. TOKEN.md)"
        )
        # Флаг для баннера в клиентах: расписание живёт на кэше, новых данных нет.
        REFRESH_TOKEN_STATE["dead_since"] = REFRESH_TOKEN_STATE.get("dead_since") or time.time()
        db_set_json("sibsutis_token_dead_since", {"at": REFRESH_TOKEN_STATE["dead_since"]})
        REFRESH_TOKEN_STATE["failed_until"] = time.time() + TOKEN_DEAD_BACKOFF
        return None


async def sibsutis_schedule_payload(endpoint: str, force_refresh: bool = False,
                                     rejected_token: Optional[str] = None) -> Optional[dict[str, Any]]:
    token = await sibsutis_access_token(force_refresh=force_refresh, rejected_token=rejected_token)
    if not token:
        return None
    for proxy in proxy_list():
        try:
            async with async_client(timeout=12, proxy=proxy) as client:
                response = await client.post(
                    f"{SIBSUTIS_BASE}/{endpoint}/",
                    data={"token": token},
                    headers={"Content-Type": "application/x-www-form-urlencoded"},
                )
            if response.status_code == 401 and not force_refresh:
                return await sibsutis_schedule_payload(endpoint, True, token)
            if response.status_code != 200:
                continue
            payload = response.json()
            if not isinstance(payload, dict):
                continue
            if as_int(payload.get("status_code")) == 401 and not force_refresh:
                return await sibsutis_schedule_payload(endpoint, True, token)
            if payload.get("status") == "error":
                return None
            return payload
        except Exception as error:
            log.warning("schedule failed: %s", type(error).__name__)
    return None


async def _refresh_schedule_cache(cache: dict[str, Any], endpoint: str, storage_key: str):
    async with SCHEDULE_LOCKS[endpoint]:
        now = time.time()
        if cache.get("expires", 0) > now or cache.get("failed_until", 0) > now:
            return cache.get("data")
        try:
            payload = await asyncio.wait_for(sibsutis_schedule_payload(endpoint), SCHEDULE_FETCH_TIMEOUT)
        except Exception as error:
            log.warning("schedule refresh failed: %s", type(error).__name__)
            payload = None
        now = time.time()
        schedule = payload.get("schedule") if isinstance(payload, dict) else None
        if endpoint == "get_exam_schedule":
            persisted = db_get_json(storage_key)
            if isinstance(persisted, dict) and persisted.get("source") == "eios" and isinstance(persisted.get("schedule"), list):
                saved_at = persisted.get("saved_at", 0)
                cache.update(data=persisted["schedule"], saved_at=saved_at, source="eios",
                             expires=saved_at + CACHE_TTL, stale=saved_at + CACHE_TTL <= now)
                return cache["data"]
        if isinstance(schedule, list) and all(isinstance(item, dict) for item in schedule):
            cache.update(data=schedule, expires=now + CACHE_TTL, stale=False, failed_until=0, saved_at=now)
            db_set_json(storage_key, {"saved_at": now, "schedule": schedule})
            # Производные ответы не должны ещё 15 минут отдавать прежний план.
            TEACHER_WEEK_CACHE.clear()
            TEACHERS_CACHE.update(data=None, expires=0)
            if endpoint == "get_plan_schedule":
                STUDENT_DAY_CACHE.clear()
            return schedule
        cache.update(stale=isinstance(cache.get("data"), list), failed_until=now + UPSTREAM_FAILURE_TTL)
        return cache.get("data")


def _start_schedule_refresh(cache: dict[str, Any], endpoint: str, storage_key: str) -> None:
    task = SCHEDULE_REFRESH_TASKS.get(endpoint)
    if (task is None or task.done()) and cache.get("failed_until", 0) <= time.time():
        SCHEDULE_REFRESH_TASKS[endpoint] = asyncio.create_task(_refresh_schedule_cache(cache, endpoint, storage_key))


async def _cached_sibsutis_schedule(cache: dict[str, Any], endpoint: str,
                                    storage_key: str, wait_for_initial: bool = True):
    now = time.time()
    status_key = SYNC_STATUS_KEYS.get(storage_key)
    if status_key and cache.get("data") is not None and PLAN_RELOAD_CHECK.get(storage_key, 0) <= now:
        # Синхронизация из ЭИОС пишет новый план и экзамены прямо в базу — подхватываем без перезапуска.
        PLAN_RELOAD_CHECK[storage_key] = now + 30
        status = db_get_json(status_key)
        stored_at = float(status.get("saved_at") or 0) if isinstance(status, dict) else 0.0
        if stored_at > float(cache.get("saved_at") or 0) + 1:
            cache.update(data=None)
            TEACHER_WEEK_CACHE.clear()
            TEACHERS_CACHE.update(data=None, expires=0)
            if storage_key == "sibsutis_plan_schedule":
                STUDENT_DAY_CACHE.clear()
                STUDENT_PATTERN_CACHE.clear()
                FACT_CACHE.clear()
    if cache.get("data") is None:
        persisted = db_get_json(storage_key)
        if isinstance(persisted, dict) and isinstance(persisted.get("schedule"), list):
            saved_at = persisted.get("saved_at", 0)
            expires = (saved_at if isinstance(saved_at, (int, float)) else 0) + CACHE_TTL
            cache.update(data=persisted["schedule"], expires=expires, stale=expires <= now,
                         saved_at=saved_at, source=persisted.get("source"))
    if isinstance(cache.get("data"), list):
        if cache["expires"] <= now:
            cache["stale"] = True
            if endpoint != "get_exam_schedule" or cache.get("source") != "eios":
                _start_schedule_refresh(cache, endpoint, storage_key)
        return cache["data"]
    if cache.get("failed_until", 0) > now:
        return None
    if not wait_for_initial:
        _start_schedule_refresh(cache, endpoint, storage_key)
        return None
    _start_schedule_refresh(cache, endpoint, storage_key)
    task = SCHEDULE_REFRESH_TASKS.get(endpoint)
    if task is None:
        return None
    try:
        # A slow first request must not monopolize every client's full deadline.
        # The single shared refresh keeps running after timeout/disconnection;
        # callers can use the group fallback meanwhile.
        return await asyncio.wait_for(asyncio.shield(task), SCHEDULE_INITIAL_WAIT)
    except TimeoutError:
        return None


async def sibsutis_plan_schedule() -> Optional[list[dict[str, Any]]]:
    return await _cached_sibsutis_schedule(PLAN_CACHE, "get_plan_schedule", "sibsutis_plan_schedule")


async def sibsutis_exam_schedule(wait_for_initial: bool = True) -> Optional[list[dict[str, Any]]]:
    return await _cached_sibsutis_schedule(EXAM_CACHE, "get_exam_schedule", "sibsutis_exam_schedule", wait_for_initial)


def normalize_exam_items(raw_items: list[dict[str, Any]], group: Optional[str]) -> list[Exam]:
    now = datetime.now(NSK).replace(tzinfo=None)
    past_cutoff = now - timedelta(days=366)
    future_cutoff = now + timedelta(days=183)
    normalized_group = canon_group(group)
    by_date: dict[date, list[Lesson]] = {}
    for item in raw_items:
        item_group_values = item_groups(item)
        # Строка без группы (252 выпускных экзамена весны 2026 из старого API вуза) ничья: раньше она
        # уходила КАЖДОЙ группе, и у всех в сессии были чужие консультации и экзамены. Группы сравниваем
        # каноническим ключом: в плане встречаются и «ИП-313», и «ИП313».
        if normalized_group and normalized_group not in {canon_group(value) for value in item_group_values}:
            continue
        raw_date = str(item.get("DATE_BEGIN") or item.get("date_begin") or item.get("date") or "")
        parsed = parse_sibsutis_datetime(raw_date)
        if not parsed or not past_cutoff <= parsed <= future_cutoff:
            continue
        lesson = lesson_from_exam_item(item)
        if lesson and lesson.kind in ("exam", "consultation", "credit"):
            by_date.setdefault(parsed.date(), []).append(lesson)
    exams: list[Exam] = []
    for day, lessons in sorted(by_date.items()):
        for lesson in dedupe_lessons(lessons):
            ended = datetime.fromisoformat(f"{day.isoformat()}T{lesson.end or lesson.start}")
            exams.append(Exam(
                id=schedule_normalize.lesson_id("sibsutis", normalized_group, day.isoformat(), lesson.model_dump()),
                discipline=lesson.name, date=day.strftime("%d.%m.%Y"), time=lesson.start, end=lesson.end,
                teacher=", ".join(lesson.teachers), room=lesson.room, status="past" if ended < now else "upcoming",
                kind="preexam" if lesson.kind == "consultation" else "exam", type=lesson.type, changeStatus=lesson.status or "",
            ))
    return exams


async def miniapp_struct(group: str, mode: str, day: str) -> Optional[dict]:
    # Шесть запросов дней из Mini App используют одну загрузку недельной сетки.
    key = (norm_group(group) if mode == "student" else norm_text(group), mode, day, current_monday())
    cached = MINIAPP_STRUCT_CACHE.get(key)
    if cached is not None and cached[0] > time.time():
        return cached[1]
    task = MINIAPP_STRUCT_TASKS.get(key)
    if task is None or task.done():
        if len(MINIAPP_STRUCT_TASKS) >= MINIAPP_TASK_LIMIT:
            return None
        async def load():
            try:
                async with asyncio.timeout(MINIAPP_FETCH_TIMEOUT):
                    async with MINIAPP_UPSTREAM_LIMIT:
                        result = await _fetch_miniapp_struct(group, mode, day)
            except (TimeoutError, httpx.HTTPError):
                result = None
            ttl = FAST_CACHE_TTL if result is not None else UPSTREAM_FAILURE_TTL
            MINIAPP_STRUCT_CACHE.pop(key, None)
            MINIAPP_STRUCT_CACHE[key] = (time.time() + ttl, result)
            while len(MINIAPP_STRUCT_CACHE) > MINIAPP_CACHE_LIMIT:
                MINIAPP_STRUCT_CACHE.pop(next(iter(MINIAPP_STRUCT_CACHE)))
            return result
        task = asyncio.create_task(load())
        MINIAPP_STRUCT_TASKS[key] = task
        task.add_done_callback(lambda finished: MINIAPP_STRUCT_TASKS.pop(key, None)
                               if MINIAPP_STRUCT_TASKS.get(key) is finished else None)
    # Отмена запроса одним клиентом не отменяет общую загрузку для остальных.
    return await asyncio.shield(task)


async def _fetch_miniapp_struct(group: str, mode: str, day: str) -> Optional[dict]:
    auth_payload = miniapp_auth_payload()
    if auth_payload:
        try:
            async with httpx.AsyncClient(timeout=8) as client:
                response = await client.post(
                    f"{MINIAPP_BASE}/api/schedule",
                    json={**auth_payload, "group": group, "mode": mode, "day": day},
                )
            if response.status_code == 200:
                payload = response.json()
                if isinstance(payload, dict) and not payload.get("error"):
                    return payload
        except Exception:
            pass

    if not INTERNAL_SECRET:
        return None
    try:
        async with httpx.AsyncClient(timeout=8) as client:
            response = await client.post(
                f"{MINIAPP_BASE}/internal/schedule",
                json={"initData": "", "group": group, "mode": mode, "day": day},
                headers={"X-Internal-Key": INTERNAL_SECRET},
            )
        if response.status_code == 200:
            payload = response.json()
            if isinstance(payload, dict) and not payload.get("error"):
                return payload
    except Exception:
        return None
    return None


def miniapp_auth_payload() -> Optional[dict[str, str]]:
    if not TG_API_KEY:
        return None
    user = json.dumps(
        {"id": 834642181, "first_name": "Native", "username": "native"},
        separators=(",", ":"),
        ensure_ascii=False,
    )
    pairs = {
        "auth_date": str(int(time.time())),
        "query_id": "native-api",
        "user": user,
    }
    data_check_string = "\n".join(f"{key}={pairs[key]}" for key in sorted(pairs))
    secret = hmac.new(b"WebAppData", TG_API_KEY.encode(), hashlib.sha256).digest()
    pairs["hash"] = hmac.new(secret, data_check_string.encode(), hashlib.sha256).hexdigest()
    return {"initData": urlencode(pairs)}


async def miniapp_teachers() -> Optional[list[Teacher]]:
    auth_payload = miniapp_auth_payload()
    if not auth_payload:
        return None
    try:
        async with httpx.AsyncClient(timeout=45) as client:
            response = await client.post(f"{MINIAPP_BASE}/api/teachers", json=auth_payload)
        if response.status_code != 200:
            return None
        payload = response.json()
        raw_teachers = payload.get("teachers")
        if not isinstance(raw_teachers, list):
            return None
        teachers: list[Teacher] = []
        for raw in raw_teachers:
            if not isinstance(raw, dict):
                continue
            name = norm_text(raw.get("name"))
            if not name:
                continue
            teachers.append(
                Teacher(
                    id=str(uuid4()),
                    name=name,
                    subjects=[norm_text(subject) for subject in raw.get("subjects", []) if norm_text(subject)],
                    email=norm_text(raw.get("email")),
                )
            )
        return teachers
    except Exception:
        return None


async def miniapp_certificates() -> Optional[list[CertificateRequest]]:
    auth_payload = miniapp_auth_payload()
    if not auth_payload:
        return None
    try:
        async with httpx.AsyncClient(timeout=45) as client:
            response = await client.post(f"{MINIAPP_BASE}/api/spravka-list", json=auth_payload)
        if response.status_code != 200:
            return None
        payload = response.json()
        raw_items = payload.get("items")
        if not isinstance(raw_items, list):
            return None
        return [
            CertificateRequest(
                id=str(uuid4()),
                text=norm_text(item.get("text")),
                status=norm_text(item.get("status")) or "В обработке",
                created=norm_text(item.get("created")),
            )
            for item in raw_items
            if isinstance(item, dict) and norm_text(item.get("text"))
        ]
    except Exception:
        return None


async def miniapp_create_certificate(text: str) -> bool:
    auth_payload = miniapp_auth_payload()
    if not auth_payload:
        return False
    try:
        async with httpx.AsyncClient(timeout=45) as client:
            response = await client.post(f"{MINIAPP_BASE}/api/spravka", json={**auth_payload, "text": text})
        if response.status_code != 200:
            return False
        return bool(response.json().get("ok"))
    except Exception:
        return False


def exams_from_miniapp(items: list[dict[str, Any]]) -> list[Exam]:
    exams: list[Exam] = []
    for item in items:
        if not isinstance(item, dict):
            continue
        status = norm_text(item.get("status")) or "upcoming"
        kind = "preexam" if "пред" in norm_text(item.get("type")).lower() else "exam"
        exams.append(
            Exam(
                id=str(uuid4()),
                discipline=norm_text(item.get("discipline")),
                date=norm_text(item.get("date")),
                time=norm_text(item.get("time")),
                teacher=norm_text(item.get("teacher")),
                room=norm_text(item.get("room")),
                status=status,
                kind=kind,
            )
        )
    return exams


def google_sheet_parts(url: str) -> Optional[tuple[str, str]]:
    match = re.search(r"/spreadsheets/d/([a-zA-Z0-9_-]+)", url)
    if not match:
        return None
    gid_match = re.search(r"[?#&]gid=(\d+)", url)
    return match.group(1), gid_match.group(1) if gid_match else "0"


async def fetch_sheet_rows(sheet_id: str, gid: str) -> list[list[str]]:
    urls = [
        f"https://docs.google.com/spreadsheets/d/{sheet_id}/export?format=csv&gid={gid}",
        f"https://docs.google.com/spreadsheets/d/{sheet_id}/gviz/tq?tqx=out:csv&gid={gid}",
    ]
    for u in urls:
        try:
            async with httpx.AsyncClient(timeout=45, follow_redirects=True) as client:
                response = await client.get(u)
            text = response.text
            head = text[:200].lower()
            if response.status_code == 200 and text.strip() and "<!doctype" not in head and "<html" not in head:
                rows = list(csv.reader(text.splitlines()))
                if rows:
                    return rows
        except Exception:
            log.debug("sheet fetch failed %s", u)
    return []


async def list_sheet_gids(sheet_id: str) -> list[str]:
    try:
        async with httpx.AsyncClient(timeout=25, follow_redirects=True) as client:
            response = await client.get(f"https://docs.google.com/spreadsheets/d/{sheet_id}/htmlview")
        gids: list[str] = []
        for g in re.findall(r"gid=(\d+)", response.text):
            if g not in gids:
                gids.append(g)
        return gids
    except Exception:
        log.debug("sheet gid list failed %s", sheet_id)
        return []


async def google_sheet_title(url: str) -> str:
    parts = google_sheet_parts(url)
    if not parts:
        return "Google таблица"
    sheet_id, _ = parts
    try:
        async with httpx.AsyncClient(timeout=25, follow_redirects=True) as client:
            response = await client.get(f"https://docs.google.com/spreadsheets/d/{sheet_id}/edit")
        text = response.text
        for pattern in (
            r'<meta property="og:title" content="([^"]+)"',
            r"<title>(.*?)</title>",
        ):
            match = re.search(pattern, text, re.S)
            if match:
                title = re.sub(r"\s+-\s+Google Таблицы\s*$|\s+-\s+Google Sheets\s*$", "", match.group(1).strip())
                return title or "Google таблица"
    except Exception:
        pass
    return "Google таблица"


def normalize_person(value: str) -> str:
    # «ё» сводим к «е» до очистки: иначе буква вне диапазона а-я вырезается целиком
    # («Пётр» → «птр») и своё имя в таблице оценок не сравнить с тем же через «е».
    return re.sub(r"[^а-яa-z0-9]+", "", value.lower().replace("ё", "е"))


def row_matches_person(row: list[str], full_name: str) -> bool:
    normalized_name = normalize_person(full_name)
    surname = normalize_person(full_name.split()[0]) if full_name.split() else ""
    row_text = normalize_person(" ".join(row))
    return bool(normalized_name and normalized_name in row_text) or bool(surname and surname in row_text)


def header_row_index(rows: list[list[str]], match_index: int) -> int:
    for index in range(match_index, -1, -1):
        if any("фио" in normalize_person(cell) or "фио" in cell.lower().replace(".", "") for cell in rows[index]):
            return index
    return 0


def header_for_column(rows: list[list[str]], header_index: int, column_index: int) -> str:
    parts: list[str] = []
    for index in range(header_index, -1, -1):
        if index >= len(rows):
            continue
        row = rows[index]
        # точное значение в столбце, иначе ближайшее непустое СЛЕВА (объединённая ячейка-заголовок)
        value = ""
        ci = min(column_index, len(row) - 1)
        while ci >= 0:
            cell = norm_text(row[ci])
            if cell:
                value = cell
                break
            ci -= 1
        if value and value not in parts:
            parts.insert(0, value)
        if len(parts) >= 2:
            break
    return " / ".join(parts) if parts else f"Столбец {column_index + 1}"


def fio_column_index(rows: list[list[str]], header_index: int) -> Optional[int]:
    if 0 <= header_index < len(rows):
        for ci, cell in enumerate(rows[header_index]):
            c = cell.lower().replace(".", "")
            if any(k in c for k in ("фио", "фамил", "студент", "ученик", "обучающ")):
                return ci
    return None


async def private_grades_from_source(source: PrivateGradeSource) -> list[Grade]:
    parts = google_sheet_parts(source.url)
    if not parts or not norm_text(source.fullName):
        return []
    sheet_id, url_gid = parts
    # ищем ФИО по ВСЕМ вкладкам листа (вкладка из ссылки — первой)
    candidate_gids = [url_gid]
    for g in await list_sheet_gids(sheet_id):
        if g not in candidate_gids:
            candidate_gids.append(g)
    rows: list[list[str]] = []
    for gid in candidate_gids:
        data = await fetch_sheet_rows(sheet_id, gid)
        if data and any(row_matches_person(r, source.fullName) for r in data):
            rows = data
            break
    if not rows:
        return []
    match_index = next((index for index, row in enumerate(rows) if row_matches_person(row, source.fullName)), None)
    if match_index is None:
        return []
    headers_at = header_row_index(rows, match_index)
    fio_col = fio_column_index(rows, headers_at)
    surname = normalize_person(source.fullName.split()[0]) if source.fullName.split() else ""
    # Блок "от моей фамилии до следующей фамилии": строка совпадения + строки-продолжения
    # (где колонка ФИО пустая); останавливаемся на строке со следующей (другой) фамилией.
    end = match_index + 1
    if fio_col is not None and surname:
        while end < len(rows):
            cell = normalize_person(rows[end][fio_col]) if fio_col < len(rows[end]) else ""
            if cell and surname not in cell:
                break
            end += 1
    block = rows[match_index:end]
    title = await google_sheet_title(source.url)
    grades: list[Grade] = []
    for row in block:
        for column_index, raw_value in enumerate(row):
            value = norm_text(raw_value)
            if not value:
                continue
            header = header_for_column(rows, headers_at, column_index)
            grades.append(
                Grade(
                    id=str(uuid4()),
                    discipline=header,
                    controlType="Частная таблица",
                    value=value,
                    points="",
                    date="",
                    teacher=title,
                    status="posted",
                    sourceTitle=title,
                    isPrivate=True,
                )
            )
    return grades


@app.get("/health")
def health(request: Request, response: Response) -> dict[str, Any]:
    """Подсказка для выбора точки входа по IP, который установил доверенный прокси."""
    response.headers["Cache-Control"] = "private, no-store"
    russian = geo_ru.is_russian(request.client.host if request.client else "")
    result = {"ok": True, "service": "native-api"}
    if russian is not None:
        result["preferredRegion"] = "nsk" if russian else "nl"
    return result


@app.get("/health/ready")
def health_ready() -> JSONResponse:
    """Готов ли сервер работать: база открывается и пишется, на диске есть место. Для мониторинга и балансировки."""
    checks: dict[str, bool] = {}
    try:
        connection = sqlite_db.connect(DB_PATH, timeout=3, row=False)
        try:
            connection.execute("SELECT 1").fetchone()
            checks["db"] = not connection.execute("PRAGMA query_only").fetchone()[0]
        finally:
            connection.close()
    except Exception:
        checks["db"] = False
    try:
        checks["disk"] = shutil.disk_usage(os.path.dirname(DB_PATH) or ".").free > 200 * 1024 * 1024
    except OSError:
        checks["disk"] = False
    ready = all(checks.values())
    return JSONResponse({"ok": ready, "service": "native-api", "checks": checks}, status_code=200 if ready else 503)


async def prewarm_group_week(group: str) -> None:
    if not group:
        return
    monday = current_monday()
    try:
        plan = await sibsutis_plan_schedule()
        await sibsutis_exam_schedule(wait_for_initial=False)
        if plan is not None:
            for offset in range(6):
                day = monday + timedelta(days=offset)
                set_cached_student_lessons(group, day, lessons_for_group(plan, group, day))
            return
        if cached_student_lessons(group, monday) is not None:
            return
        upstream = await miniapp_struct(group, "student", "week")
        if upstream and upstream.get("days"):
            for raw_day in upstream.get("days", []):
                day = week_day_by_title(raw_day.get("weekday", ""))
                if day:
                    lessons = lessons_from_raw_items(raw_day.get("lessons", []))
                    set_cached_student_lessons(group, day, lessons)
                    set_student_pattern_lessons(group, day, lessons)
    except Exception:
        return


# ── Еженедельный прогрев расписания ─────────────────────────────────────────
# План вуза приходит одним куском на все группы, но разбор «план → пары группы на
# день» делается на каждый запрос. Раз в неделю проходим по всем группам заранее:
# первое открытие приложения в понедельник перестаёт ждать разбора.
WARMUP_KEY = "schedule_warmup_at"
WARMUP_INTERVAL = 7 * 24 * 3600
WARMUP_PAUSE = 0.02          # уступаем цикл событий, чтобы не блокировать запросы


async def warm_all_groups(force: bool = False) -> dict[str, Any]:
    plan = await sibsutis_plan_schedule()
    if not plan:
        return {"ok": False, "reason": "план недоступен"}
    groups = [g.name for g in merge_groups(groups_from_plan(plan))]
    monday = current_monday()
    started = time.time()
    days = 0
    for index, group in enumerate(groups):
        for offset in range(6):
            day = monday + timedelta(days=offset)
            if not force and cached_student_lessons(group, day) is not None:
                continue
            set_cached_student_lessons(group, day, lessons_for_group(plan, group, day))
            days += 1
        if index % 10 == 9:
            await asyncio.sleep(WARMUP_PAUSE)
    db_set_json(WARMUP_KEY, {"at": time.time()})
    result = {"ok": True, "groups": len(groups), "days": days, "seconds": round(time.time() - started, 1)}
    log.info("прогрев расписания: %s групп, %s дней за %s с", result["groups"], result["days"], result["seconds"])
    return result


async def _weekly_warmup() -> None:
    """Раз в неделю прогревает расписание всех групп на текущую неделю."""
    while True:
        try:
            record = db_get_json(WARMUP_KEY) or {}
            last = float(record.get("at") or 0) if isinstance(record, dict) else 0
            if time.time() - last >= WARMUP_INTERVAL:
                await warm_all_groups()
        except asyncio.CancelledError:
            raise
        except Exception as error:
            log.warning("прогрев расписания не удался: %r", error)
        await asyncio.sleep(3600)


async def _watch_token_file() -> None:
    """Следит за файлом токена и применяет новый, как только он появился.

    Проверка внутри sibsutis_access_token срабатывает только когда токен реально
    понадобился, а при живом кэше расписания этого может не случиться часами.
    Поэтому смотрим файл отдельно — тогда замена токена применяется почти сразу.
    """
    # Первая итерация заодно выясняет, жив ли токен: без этого после перезапуска
    # состояние оставалось неизвестным до первого промаха кэша.
    probed = False
    while True:
        try:
            if not probed:
                probed = True
                await sibsutis_access_token()
            fresh = _token_from_file()
            if fresh:
                _apply_new_token(fresh)
                # Сразу пробуем получить доступ: в лог попадёт либо успех, либо причина отказа.
                token = await sibsutis_access_token(force_refresh=True)
                log.warning("новый токен %s", "принят источником" if token else "источником отклонён")
                if token:
                    await sibsutis_plan_schedule()
        except asyncio.CancelledError:
            raise
        except Exception as error:
            log.warning("проверка файла токена не удалась: %r", error)
        await asyncio.sleep(15)


@app.on_event("startup")
async def startup_ai_limits() -> None:
    ai_limits.configure(DB_PATH)


@app.on_event("startup")
async def startup_prewarm() -> None:
    prune_old_day_cache()
    asyncio.create_task(prewarm_group_week(os.environ.get("DEFAULT_STUDENT_GROUP", "ИП-514")))
    asyncio.create_task(_watch_token_file())
    asyncio.create_task(_weekly_warmup())


# Провайдеры расписания подключаются САМИ по реестру вузов: для записи с
# provider="nstu" импортируется модуль providers_nstu. Поэтому добавить вуз —
# это ровно два шага и ни одной правки здесь:
#   1) запись в institutions.py;
#   2) файл providers_<provider>.py с функциями groups() и lessons(group, "yyyy-mm-dd").
# Вуз с provider="sibsutis" обслуживается кодом ниже (API вуза), а не модулем.
def _load_html_providers() -> dict[str, Any]:
    found: dict[str, Any] = {}
    for entry in institutions.INSTITUTIONS.values():
        name = entry.get("provider") or ""
        if not name or name == institutions.DEFAULT_INSTITUTION or not entry.get("features"):
            continue
        try:
            module = importlib.import_module(f"providers_{name}")
        except ModuleNotFoundError:
            log.warning("вуз %s: модуль providers_%s не найден — расписание будет пустым", entry["id"], name)
            continue
        if not (hasattr(module, "lessons") and hasattr(module, "groups")):
            log.warning("вуз %s: providers_%s без lessons()/groups() — пропускаем", entry["id"], name)
            continue
        found[entry["id"]] = NormalizedProvider(entry["id"], module)
    return found


class NormalizedProvider:
    """Парсер вуза за общим слоем нормализации (schedule_normalize).

    Всё, что парсер отдаёт наружу, проходит одни правила для всех вузов: одинаковые пары
    в одно время сливаются, подгруппы и группы становятся списком внутри пары, разные
    аудитории — через запятую, тип пары получает смысл (kind) для цвета в клиентах.
    Остальное (groups, group_details, SNAPSHOT) берётся у модуля как есть.
    """
    def __init__(self, institution: str, module: Any):
        self.institution = institution
        self.module = module

    async def lessons(self, group: str, date_iso: str) -> list[dict[str, Any]]:
        items = await self.module.lessons(group, date_iso)
        return schedule_normalize.api_lessons(self.institution, group, date_iso, items)

    def __getattr__(self, name: str) -> Any:
        attr = getattr(self.module, name)          # нет у модуля — AttributeError, как у модуля
        if name != "range_lessons":
            return attr

        async def ranged(group: str, start_iso: str, end_iso: str) -> dict[str, list[dict[str, Any]]]:
            days = await attr(group, start_iso, end_iso)
            return {day: schedule_normalize.api_lessons(self.institution, group, day, items)
                    for day, items in days.items()}
        return ranged


HTML_PROVIDERS = _load_html_providers()


RANGE_MAX_DAYS = 140


@app.post("/api/schedule/range")
async def schedule_range(request: Request) -> dict[str, Any]:
    """Расписание группы сразу на много дней — одним ответом.

    Приложение предзагружает даты для офлайна одним запросом. СибГУТИ считает
    дни по общему плану; НГТУ и НГУАДИ загружают опубликованные недели через
    ограниченный общий кэш. Неизвестные даты не выдаём как дни без занятий.
    """
    try:
        body = await request.json()
    except Exception:
        raise HTTPException(status_code=400, detail="Некорректный запрос") from None
    if not isinstance(body, dict):
        raise HTTPException(status_code=400, detail="Некорректный запрос")
    institution = str(body.get("institution") or institutions.DEFAULT_INSTITUTION)
    start = parse_payload_date(str(body.get("from") or ""), institutions.institution_today(institution))
    end = parse_payload_date(str(body.get("to") or ""), start)
    return await _student_schedule_range(institution, str(body.get("group") or ""), start, end, RANGE_MAX_DAYS)


async def schedule_days(institution: str, group: str, start: date, end: date,
                        max_days: int = RANGE_MAX_DAYS) -> dict[str, Any]:
    """Расписание группы за диапазон дней: данные вуза плюс пары, добавленные старостой (group_lessons.py)."""
    result = await _schedule_days_plain(institution, group, start, end, max_days)
    if isinstance(result.get("days"), dict):
        result = {**result, "days": await asyncio.to_thread(
            group_lessons.overlay_days, institution, roles.norm_group(group), result["days"])}
    return result


async def _schedule_days_plain(institution: str, group: str, start: date, end: date,
                               max_days: int = RANGE_MAX_DAYS) -> dict[str, Any]:
    """Общая часть пакетной загрузки: её используют приложение и мини-апп."""
    _require_institution(institution)
    group = (group or "").strip()
    if not group:
        raise HTTPException(status_code=400, detail="Группа не указана")
    provider = HTML_PROVIDERS.get(institution)
    if end < start:
        start, end = end, start
    end = min(end, start + timedelta(days=max_days))
    days: dict[str, Any] = {}
    if provider is None and institution == institutions.DEFAULT_INSTITUTION:
        plan = await sibsutis_plan_schedule()
        if plan is not None:
            wanted = canon_group(group)
            # Строки плана этой группы выбираем один раз: иначе каждый из ~125 дней заново
            # перебирал весь план (~24 тыс. строк), и холодный запрос держал сервер 8 секунд.
            rows = await asyncio.to_thread(
                lambda: [item for item in plan if wanted in {canon_group(name) for name in item_groups(item)}]
            ) if wanted else []
            day = start
            while day <= end:
                lessons = month_lessons_for_group(group, day)
                if lessons is None:
                    lessons = [] if day.weekday() == 6 else cached_student_lessons(group, day)
                if lessons is None:
                    lessons = dedupe_lessons([lesson_from_item(item) for item in rows if item_matches_day(item, day)])
                    set_cached_student_lessons(group, day, lessons)
                days[day.strftime("%d.%m.%Y")] = overlay_fact(lessons, fact_lessons_for_group(group, day))
                day += timedelta(days=1)
            return {"days": days}
    if provider is not None and hasattr(provider, "range_lessons"):
        ranged = await provider.range_lessons(group, start.isoformat(), end.isoformat())
        return {"days": {
            date.fromisoformat(day).strftime("%d.%m.%Y"): lessons
            for day, lessons in sorted(ranged.items())
        }}
    if provider is not None and not getattr(provider, "SNAPSHOT", False):
        raise HTTPException(status_code=422, detail="Пакетная загрузка для этого вуза недоступна")
    day = start
    while day <= end:
        try:
            result = await schedule(GroupPayload(group=group, date=day.strftime("%d.%m.%Y"), institution=institution))
            days[day.strftime("%d.%m.%Y")] = result.get("lessons", [])
        except HTTPException:
            pass    # день без данных клиент догрузит отдельным запросом
        day += timedelta(days=1)
    return {"days": days}


@app.post("/api/schedule")
async def student_schedule(payload: GroupPayload) -> dict[str, Any]:
    _require_institution(payload.institution)
    return await _mini_schedule(payload.group or "", payload.date or "", payload.institution or institutions.DEFAULT_INSTITUTION)


async def schedule(payload: GroupPayload) -> dict[str, Any]:
    result = await _schedule_plain(payload)
    if isinstance(result.get("lessons"), list):
        day = parse_payload_date(payload.date, institutions.institution_today(payload.institution))
        result = {**result, "lessons": await asyncio.to_thread(
            group_lessons.overlay, payload.institution or institutions.DEFAULT_INSTITUTION,
            roles.norm_group(payload.group or ""), day, result["lessons"])}
    return result


async def _schedule_plain(payload: GroupPayload) -> dict[str, Any]:
    _require_institution(payload.institution)
    group = (payload.group or "").strip()
    if not group:
        raise HTTPException(status_code=400, detail="Группа не указана")
    target_day = parse_payload_date(payload.date, institutions.institution_today(payload.institution))
    # Выбираем источник расписания по вузу.
    provider = HTML_PROVIDERS.get(payload.institution or "")
    if provider is not None:
        return {
            "lessons": await provider.lessons(group, target_day.isoformat()),
            "source": payload.institution,
        }
    if payload.institution and payload.institution != "sibsutis":
        return {"lessons": [], "source": "soon"}  # парсер вуза ещё не подключён
    result = await _sibsutis_template_day(group, target_day)
    fact = fact_lessons_for_group(group, target_day)
    if fact is None:
        return result
    # Переносы и замены аудиторий — поверх шаблона: в факте только пары с записью на дату.
    return {"lessons": overlay_fact(result["lessons"], fact), "source": "sibsutis-fact"}


async def _sibsutis_template_day(group: str, target_day: date) -> dict[str, Any]:
    """День СибГУТИ без факта: шаблон месяца, кэш, план, запасные источники."""
    month = month_lessons_for_group(group, target_day)
    if month is not None:
        return {"lessons": month, "source": "sibsutis-month"}
    if target_day.weekday() == 6:
        return {"lessons": [], "source": "calendar"}

    cached = cached_student_lessons(group, target_day)
    if cached is not None:
        return {"lessons": cached, "source": "cache"}

    plan = await sibsutis_plan_schedule()
    if plan is not None:
        # Пока ждали общий cold fetch, другой запрос мог уже разобрать этот день.
        cached = cached_student_lessons(group, target_day)
        if cached is not None:
            return {"lessons": cached, "source": "cache"}
        lessons = lessons_for_group(plan, group, target_day)
        set_cached_student_lessons(group, target_day, lessons)
        if lessons:
            remember_seen_group(group)
        return {"lessons": lessons, "source": "sibsutis-cache" if PLAN_CACHE.get("stale") else "sibsutis"}

    pattern_lessons = cached_student_pattern_lessons(group, target_day)
    if pattern_lessons is not None:
        set_cached_student_lessons(group, target_day, pattern_lessons)
        if pattern_lessons:
            remember_seen_group(group)
        return {"lessons": pattern_lessons, "source": "miniapp-pattern"}

    seeded = seed_lessons(group, target_day)
    if seeded is not None:
        set_cached_student_lessons(group, target_day, seeded)
        if seeded:
            remember_seen_group(group)
        return {"lessons": seeded, "source": "seed-cache"}

    if group and target_day - timedelta(days=target_day.weekday()) == current_monday():
        upstream = await miniapp_struct(group, "student", "week")
        raw_lessons = upstream.get("lessons") if upstream else None
        if upstream is not None and isinstance(upstream.get("days"), list):
            for raw_day in upstream.get("days", []):
                if not isinstance(raw_day, dict) or not isinstance(raw_day.get("lessons"), list):
                    continue
                if not all(isinstance(item, dict) for item in raw_day["lessons"]):
                    continue
                day = week_day_by_title(raw_day.get("weekday", ""))
                lessons = lessons_from_raw_items(raw_day["lessons"])
                if day:
                    set_cached_student_lessons(group, day, lessons)
                    set_student_pattern_lessons(group, day, lessons)
                if lessons:
                    remember_seen_group(group)
            cached = cached_student_lessons(group, target_day)
            if cached is not None:
                return {"lessons": cached, "source": "miniapp"}
        if isinstance(raw_lessons, list) and all(isinstance(item, dict) for item in raw_lessons):
            lessons = lessons_from_raw_items(raw_lessons)
            set_cached_student_lessons(group, target_day, lessons)
            if lessons:
                remember_seen_group(group)
            return {"lessons": lessons, "source": "miniapp"}

    raise HTTPException(status_code=503, detail="Расписание временно недоступно. Попробуйте обновить позже.",
                        headers={"Retry-After": str(UPSTREAM_FAILURE_TTL)})


@app.post("/api/teacher-schedule")
async def teacher_schedule(payload: TeacherPayload) -> dict[str, Any]:
    if not norm_text(payload.teacher):
        raise HTTPException(status_code=400, detail="Преподаватель не указан")
    target_day = parse_payload_date(payload.date, nsk_today())
    week_start = target_day - timedelta(days=target_day.weekday())
    key = teacher_week_cache_key(payload.teacher, week_start)
    cached = TEACHER_WEEK_CACHE.get(key)
    if cached and cached[0] > time.time():
        return {"days": cached[1]}

    plan = await sibsutis_plan_schedule()
    exam_plan = await sibsutis_exam_schedule(wait_for_initial=False)
    if plan is not None or exam_plan is not None:
        days = teacher_days(plan or [], payload.teacher, exam_plan, week_start)
        # Экзамен имеет точную дату: его нельзя переносить в другую неделю через шаблон.
        if plan is not None:
            set_teacher_pattern_days(payload.teacher, week_start, teacher_days(plan, payload.teacher, None, week_start))
        if exam_plan is not None:
            put_bounded(TEACHER_WEEK_CACHE, key, (time.time() + FAST_CACHE_TTL, days), TEACHER_WEEK_CACHE_LIMIT)
        return {"days": days, "source": "sibsutis-cache" if PLAN_CACHE.get("stale") else "sibsutis",
                "examsPending": exam_plan is None}

    pattern_days = teacher_pattern_days(payload.teacher, week_start)
    if pattern_days is not None:
        put_bounded(TEACHER_WEEK_CACHE, key, (time.time() + FAST_CACHE_TTL, pattern_days), TEACHER_WEEK_CACHE_LIMIT)
        return {"days": pattern_days, "source": "miniapp-pattern"}

    seeded_days = seed_week_teacher_days(payload.teacher, week_start)
    if seeded_days is not None:
        put_bounded(TEACHER_WEEK_CACHE, key, (time.time() + FAST_CACHE_TTL, seeded_days), TEACHER_WEEK_CACHE_LIMIT)
        return {"days": seeded_days, "source": "seed-cache"}

    if week_start != current_monday():
        raise HTTPException(status_code=503, detail="Расписание преподавателя временно недоступно.")

    upstream = await miniapp_struct(payload.teacher, "teacher", "week")
    if upstream is not None and isinstance(upstream.get("days"), list):
        days = []
        for raw_day in upstream.get("days", []):
            day_date = week_day_by_title(raw_day.get("weekday", ""))
            lessons = [
                Lesson(
                    id=str(uuid4()),
                    start=item.get("start", ""),
                    end=item.get("end", ""),
                    name=item.get("name", ""),
                    type=item.get("type", "Занятие"),
                    teachers=item.get("teachers", []),
                    room=item.get("room", ""),
                )
                for item in raw_day.get("lessons", [])
            ]
            days.append(
                ScheduleDay(
                    id=str(uuid4()),
                    title=raw_day.get("weekday", "День"),
                    date=raw_day.get("date") or (day_date.strftime("%d.%m") if day_date else ""),
                    lessons=lessons,
                )
            )
        days = complete_week_days(days)
        set_teacher_pattern_days(payload.teacher, week_start, days)
        put_bounded(TEACHER_WEEK_CACHE, key, (time.time() + FAST_CACHE_TTL, days), TEACHER_WEEK_CACHE_LIMIT)
        return {"days": days, "source": "miniapp"}

    raise HTTPException(status_code=503, detail="Расписание преподавателя временно недоступно.",
                        headers={"Retry-After": str(UPSTREAM_FAILURE_TTL)})


# Списки групп вузов: свежий — 15 минут в памяти, последний удачный — в базе (settings `groups:<вуз>`).
# 27.10 сайт одного вуза пару минут не отвечал, и студент на экране выбора группы получил 44 ответа 503 подряд
# (запрос на каждую букву поиска) и «Ничего не найдено». Списки групп меняются раз в семестр — пока сайт вуза
# лежит, отдаём последний удачный список.
PROVIDER_GROUPS_CACHE: dict[str, tuple[float, list[dict[str, Any]]]] = {}


async def provider_group_items(institution: str, provider: Any) -> list[dict[str, Any]]:
    cached = PROVIDER_GROUPS_CACHE.get(institution)
    if cached and cached[0] > time.time():
        return cached[1]
    try:
        details = getattr(provider, "group_details", None)
        if details is not None:
            # Подпись у группы (институт, курс, направление) — клиенты уже умеют её показывать.
            items = [dict(item) for item in await details()]
        else:
            items = [{"id": name, "name": name} for name in await provider.groups()]
    except Exception as error:
        saved = cached[1] if cached else db_get_json("groups:" + institution)
        if not isinstance(saved, list) or not saved:
            raise
        log.warning("группы %s: сайт вуза не ответил (%r) — отдаём сохранённый список", institution, error)
        PROVIDER_GROUPS_CACHE[institution] = (time.time() + UPSTREAM_FAILURE_TTL, saved)
        return saved
    if items:
        PROVIDER_GROUPS_CACHE[institution] = (time.time() + FAST_CACHE_TTL, items)
        try:
            db_set_json("groups:" + institution, items)
        except Exception:
            pass
    return items


@app.get("/api/groups")
async def groups(institution: str = "sibsutis") -> dict[str, list[StudyGroup]]:
    provider = HTML_PROVIDERS.get(institution or "")
    if provider is not None:
        return {"groups": [StudyGroup(**item) for item in await provider_group_items(institution, provider)]}
    if institution and institution != "sibsutis":
        return {"groups": []}  # парсер вуза ещё не подключён
    plan = await sibsutis_plan_schedule()
    if plan:
        # Только реальные группы из плана: у каждой гарантированно есть расписание.
        # Синтетический реестр (20 префиксов × 85 суффиксов ≈ 1700 несуществующих
        # групп) больше не подмешиваем — он вытеснял настоящие группы из поиска.
        return {"groups": merge_groups(groups_from_plan(plan))}
    # План временно недоступен — отдаём только те группы, что реально встречались.
    return {"groups": merge_groups(seen_groups_from_db())}


@app.get("/api/teachers")
async def teachers(institution: str = "sibsutis") -> dict[str, list[Teacher]]:
    if institution and institution != "sibsutis":
        return {"teachers": []}  # у колледжей отдельных преподавателей в источнике нет
    if isinstance(TEACHERS_CACHE["data"], list) and TEACHERS_CACHE["expires"] > time.time():
        return {"teachers": TEACHERS_CACHE["data"]}

    plan = await sibsutis_plan_schedule()
    exam_plan = await sibsutis_exam_schedule(wait_for_initial=False)
    if plan is not None or exam_plan is not None:
        actual = merge_exam_teachers(teachers_from_plan(plan or []), exam_plan)
        if actual:
            TEACHERS_CACHE["data"] = actual
            TEACHERS_CACHE["expires"] = time.time() + CACHE_TTL
            return {"teachers": actual}

    upstream = await miniapp_teachers()
    if upstream:
        TEACHERS_CACHE["data"] = upstream
        TEACHERS_CACHE["expires"] = time.time() + CACHE_TTL
        return {"teachers": upstream}

    seeded = seed_teachers()
    if seeded:
        TEACHERS_CACHE["data"] = seeded
        TEACHERS_CACHE["expires"] = time.time() + FAST_CACHE_TTL
        return {"teachers": seeded}

    return {"teachers": []}


@app.post("/api/exams")
async def exams(payload: GroupPayload) -> dict[str, list[Exam]]:
    if payload.institution and payload.institution != "sibsutis":
        _require_institution(payload.institution)
        provider = HTML_PROVIDERS.get(payload.institution)
        if not provider or not payload.group or not hasattr(provider, "range_lessons"):
            return {"exams": []}
        today = institutions.institution_today(payload.institution)
        days = await provider.range_lessons(payload.group, (today - timedelta(days=31)).isoformat(),
                                           (today + timedelta(days=RANGE_MAX_DAYS)).isoformat())
        return {"exams": [Exam(**item) for item in schedule_normalize.assessments(
            payload.institution, payload.group, days, today)]}
    upstream = await sibsutis_exam_schedule()
    if upstream:
        actual = normalize_exam_items(upstream, payload.group)
        if actual:
            return {"exams": actual}

    retakes = await miniapp_struct(payload.group or "", "retake", "all")
    if retakes and isinstance(retakes.get("exams"), list):
        return {"exams": exams_from_miniapp(retakes.get("exams", []))}
    seeded = seed_exams(payload.group or "")
    if seeded:
        return {"exams": seeded}
    return {"exams": []}


# EIOS-BE-03: каждая ошибка ЭИОС отвечает стабильным машинным кодом рядом с detail (detail — по-прежнему строка
# с прежней формулировкой): 401 eios_auth — неверный логин или пароль; 429 eios_throttled — слишком много неверных
# входов; 502 eios_unavailable — ЭИОС не отвечает (сбой прокси или сайта); 403 eios_mobile_api_closed / eios_no_access —
# ЭИОС не пускает учётную запись в API приложений. Клиент различает причины по коду, не разбирая текст.
EIOS_AUTH, EIOS_THROTTLED, EIOS_UNAVAILABLE = "eios_auth", "eios_throttled", "eios_unavailable"


class EiosAnswer(HTTPException):
    """Ошибка ЭИОС с машинным кодом. Это HTTPException — её можно бросать отовсюду, где раньше бросали
    HTTPException (fetch_grades, хуки мини-аппа), а код в ответ клиенту добавляет _eios_error_answer."""

    def __init__(self, status_code: int, detail: str, code: str, headers: Optional[dict[str, str]] = None):
        super().__init__(status_code=status_code, detail=detail, headers=headers)
        self.code = code


@app.exception_handler(EiosAnswer)
async def _eios_error_answer(_request: Request, error: EiosAnswer) -> JSONResponse:
    return JSONResponse(status_code=error.status_code, headers=error.headers,
                        content={"detail": error.detail, "code": error.code})


def _eios_http_error(e: Exception) -> HTTPException:
    if isinstance(e, eios_client.CertificateFormError):
        return EiosAnswer(409, str(e), "eios_certificate_form")
    if isinstance(e, eios_client.CertificateRejected):
        return EiosAnswer(409, str(e), "eios_certificate_rejected")
    if isinstance(e, eios_client._SubmissionError):
        return EiosAnswer(409, str(e), "eios_certificate_unconfirmed")
    if isinstance(e, eios_client.EiosThrottled):
        # Слишком много неверных входов — не «неверный пароль» (401 просит переспросить пароль) и не сбой: ждём.
        # Мини-апп на 401 показывает «сеанс истёк», на 429 — наш текст.
        return EiosAnswer(429, str(e), EIOS_THROTTLED, headers={"Retry-After": "60"})
    if isinstance(e, (eios_client.EiosAuthError, ngmu_eios.NgmuAuthError, ngmu_certificates.NgmuCertAuthError)):
        # Контролируемое доменное сообщение («Неверный логин или пароль ЭИОС»).
        return EiosAnswer(401, str(e), EIOS_AUTH)
    if isinstance(e, ngmu_certificates.NgmuCertError):
        # Тексты кабинета НГМУ курируются в ngmu_certificates (готовые сообщения для человека):
        # «кабинет не принял заказ» студенту показать нужно, сетевые детали они не раскрывают.
        log.warning("ngmu certificate upstream error: %r", e)
        return EiosAnswer(502, str(e) or "Кабинет НГМУ временно недоступен", EIOS_UNAVAILABLE)
    # Прочие ошибки клиенту не раскрываем (могут содержать внутренние детали) — логируем.
    log.warning("eios upstream error: %r", e)
    return EiosAnswer(502, "ЭИОС временно недоступен", EIOS_UNAVAILABLE)


async def fetch_grades(login: str, password: str, allow_saved: bool = True, institution: str = "sibsutis") -> dict[str, list[Grade]]:
    """Оценки по готовой паре логин/пароль. Отдельно от эндпоинта, потому что
    этим же занимается мини-апп, у которого объекта Request нет.

    Сайт ЭИОС не ответил (не «неверный пароль») — отдаём последнюю удачную копию (grades_cache.py),
    если она есть и не старше двух недель: студент видит свои оценки, а не ошибку. Фоновая проверка
    оценок (grades_watch) зовёт с allow_saved=False — ей нужен настоящий ответ ЭИОС или ошибка."""
    institution = (institution or institutions.DEFAULT_INSTITUTION).lower()
    if institution not in {"sibsutis", "ngmu"}:
        raise HTTPException(status_code=404, detail="Оценки для этого вуза пока не подключены")
    source = ngmu_eios if institution == "ngmu" else eios_client
    from_cache = False
    try:
        rows = await source.semester_grades(login, password)
    except (eios_client.EiosError, ngmu_eios.NgmuError) as e:
        log.warning("grades failed: %r", e)
        saved = None
        auth_error = isinstance(e, (eios_client.EiosAuthError, ngmu_eios.NgmuAuthError))
        if allow_saved and not auth_error:
            saved = await asyncio.to_thread(grades_cache.load, login if institution == "sibsutis" else f"ngmu:{login}", password)
            if not saved and institution == "sibsutis":
                saved = await asyncio.to_thread(grades_cache.load, f"sibsutis:{login}", password)
        if not saved:
            raise _eios_http_error(e)
        rows, saved_at = saved
        from_cache = True
        log.info("grades: ЭИОС не ответил — отдана копия от %s", time.strftime("%d.%m %H:%M", time.localtime(saved_at)))
    else:
        await asyncio.to_thread(grades_cache.save, login if institution == "sibsutis" else f"ngmu:{login}", password, rows)
    # EIOS-BE-04: оценки из запасной копии (сайт не ответил) помечаем «cached», как и для НГМУ. Все клиенты
    # (iOS, Android, мини-апп) по пометке пишут «Показаны сохранённые оценки»; для СибГУТИ её не было, и студент
    # не видел, что оценки могли устареть.
    out = [
        Grade(id=r.get("id") or str(uuid4()), discipline=r.get("discipline", ""),
              controlType=r.get("controlType") or "Семестр", value=r.get("mark", ""),
              points=r.get("points", ""), date="", teacher=r.get("teacher", ""),
              status="cached" if from_cache else "posted",
              sourceTitle=r.get("semester") or ("ЭИОС НГМУ" if institution == "ngmu" else "ЭИОС"),
              isPrivate=False)
        for r in rows
    ]
    return {"grades": out}


@app.post("/api/grades")
async def grades(payload: CredentialsPayload, request: Request) -> dict[str, list[Grade]]:
    login, password = payload.login.strip(), payload.password

    # Пустой пароль означает «возьми сохранённый»: студент уже разрешил хранить его
    # на сервере (зашифрованным). Так оценки работают на новом устройстве сразу после
    # входа, без повторного ввода пароля ЭИОС. Ровно та же логика — в мини-аппе.
    device = request.scope.get("timora_device")
    profile = await asyncio.to_thread(users_service.profile, {"device_id": device}, include_secrets=not password) if device else None
    stored = profile or {}
    institution = await asyncio.to_thread(_academic_institution, stored, payload.institution)
    if not password:
        if not device:
            raise HTTPException(status_code=401, detail="session token required")
        # Чтение и расшифровка профиля — синхронный SQLite: в поток, чтобы не держать цикл событий.
        _require_saved_eios_institution(stored, institution)
        stored_login = stored.get("eiosLogin", "")
        if login and stored_login and login != stored_login:
            raise HTTPException(status_code=400, detail="Для другого логина ЭИОС нужно ввести пароль")
        login, password = stored_login, stored.get("eiosPassword", "")
        if not login or not password:
            raise HTTPException(status_code=400, detail="Пароль ЭИОС не сохранён — введите его")

    grades_found = await fetch_grades(login, password, institution=institution)
    _remember_eios_device(request, payload, login, institution)
    return grades_found


def _academic_institution(profile: dict[str, Any], explicit: str = "") -> str:
    selected = explicit or profile_sync.public(profile.get("id", "")).get("institution") or users_service.eios_institution(profile)
    return selected.strip().lower()


def _require_saved_eios_institution(profile: dict[str, Any], institution: str) -> None:
    if profile.get("eiosLogin") and users_service.eios_institution(profile) != institution:
        raise HTTPException(status_code=400, detail="Подключите ЭИОС выбранного вуза заново.")


@app.post("/api/auth/check")
async def auth_check(payload: CredentialsPayload, request: Request) -> dict[str, bool]:
    device = request.scope.get("timora_device")
    profile = await asyncio.to_thread(users_service.profile, {"device_id": device}) if device and not payload.institution else None
    institution = await asyncio.to_thread(_academic_institution, profile or {}, payload.institution)
    try:
        await _mini_auth_check(payload.login, payload.password, institution)
    except (eios_client.EiosError, ngmu_eios.NgmuError) as e:
        log.info("auth check failed: %r", e)
        raise _eios_http_error(e)
    if device:
        await asyncio.to_thread(sessions_service.record_eios_verification, device, payload.login.strip(), institution)
    return {"ok": True}


@app.get("/api/certificate-types")
async def certificate_types(request: Request, institution: str = "") -> dict[str, list[dict[str, str]]]:
    # Виды справок вуза студента. Клиент может передать institution, но старые сборки не
    # передают — тогда берём вуз из профиля устройства (iOS шлёт его только в самом заказе).
    device = request.scope.get("timora_device")
    profile = await asyncio.to_thread(users_service.profile, {"device_id": device}) if device and not institution else None
    inst = await asyncio.to_thread(_academic_institution, profile or {}, institution)
    return {"items": [{"id": t, "title": t} for t in _hook_certificate_types(inst)]}


def _plan_status() -> dict[str, Any]:
    metadata = db_get_json("sibsutis_plan_status")
    if not isinstance(metadata, dict):
        # One-time upgrade for snapshots written before the metadata existed.
        stored = db_get_json("sibsutis_plan_schedule")
        metadata = {"saved_at": stored.get("saved_at", 0) if isinstance(stored, dict) else 0,
                    "available": bool(stored.get("schedule")) if isinstance(stored, dict) else False}
        if DB_PATH:
            # A concurrent refresh may already have written newer metadata.
            connection = None
            try:
                connection = sqlite_db.connect(DB_PATH, timeout=5, row=False)
                connection.execute("INSERT OR IGNORE INTO settings(key,value) VALUES(?,?)",
                                   ("sibsutis_plan_status", json.dumps(metadata)))
                connection.commit()
                metadata = db_get_json("sibsutis_plan_status") or metadata
            except sqlite3.Error:
                pass
            finally:
                if connection is not None:
                    connection.close()
    return metadata


def _plan_available() -> bool:
    return bool(PLAN_CACHE.get("data")) or bool(_plan_status().get("available"))


@app.get("/api/status")
def service_status(request: Request) -> dict[str, Any]:
    status = _service_status()
    # Старая сборка, которую владелец уже отключил, видит вместо технических работ «Обновите Timora».
    notice = client_versions.status_notice(request.headers)
    if notice:
        status = {**status, "maintenance": notice}
    return {**status, "minVersion": client_versions.public()}


def _service_status() -> dict[str, Any]:
    """Состояние сервиса для баннера в приложении и мини-аппе.

    Расписание переживает потерю токена (работает на сохранённом плане), но новые
    данные от вуза не приходят — об этом честнее сказать, чем молчать. Как только
    токен обменивается успешно, флаг снимается и баннер исчезает сам.
    """
    # Список серверов: клиент замеряет их отклик и сам выбирает ближайший живой.
    # Задаётся переменной TIMORA_ENDPOINTS (через запятую) — добавить сервер можно
    # без обновления приложений.
    endpoints = [
        value.strip().rstrip("/")
        for value in runtime_config.get("TIMORA_ENDPOINTS", "").split(",")
        if value.strip()
    ]

    dead_since = float(REFRESH_TOKEN_STATE.get("dead_since") or 0)
    if not dead_since:
        stored = db_get_json("sibsutis_token_dead_since")
        if isinstance(stored, dict):
            dead_since = float(stored.get("at") or 0)

    snapshot = _plan_status()
    plan_ready = bool(PLAN_CACHE.get("data")) or bool(snapshot.get("available"))
    # Возраст снимка плана: если он старый, а токен мёртв, расписание отстаёт от
    # реальности — вуз мог что-то поменять, а мы об этом не узнаем.
    saved_at = float(snapshot.get("saved_at") or 0) if isinstance(snapshot, dict) else 0
    plan_age_hours = int((time.time() - saved_at) / 3600) if saved_at else -1
    # Плашку показываем ТОЛЬКО когда расписание взять действительно неоткуда.
    # Мёртвый токен сам по себе для студента ничего не значит: пары приходят из
    # сохранённого плана, и пугать людей «техническими работами» при работающем
    # расписании — вводить в заблуждение. Отсутствие свежих данных от вуза видно
    # в логах и админу, а не каждому студенту на главном экране.
    if not dead_since or plan_ready:
        return {"maintenance": None, "endpoints": endpoints, "planAgeHours": plan_age_hours}
    return {
        "endpoints": endpoints,
        "planAgeHours": plan_age_hours,
        "maintenance": {
            # Коротко: баннер живёт над контентом, длинный текст съедает экран
            # и читается как ошибка, хотя расписание при этом работает.
            "title": "Технические работы",
            "message": "Сервис вуза недоступен, расписание появится позже",
            "sinceSeconds": int(time.time() - dead_since),
            "scheduleWorks": plan_ready,
        }
    }


@app.get("/api/institutions")
def institutions_list() -> dict[str, list[dict[str, Any]]]:
    return {"items": institutions.public_list()}


def _require_institution(inst: Optional[str]) -> None:
    if not institutions.is_supported(inst):
        raise HTTPException(status_code=501, detail=f"Вуз '{inst}' пока не поддерживается")


@app.post("/api/private-grades")
async def private_grades(payload: PrivateGradesPayload) -> dict[str, list[Grade]]:
    result: list[Grade] = []
    for source in payload.sources:
        result.extend(await private_grades_from_source(source))
    return {"grades": result}


async def _certificate_credentials(request: Request, payload: Optional[CredentialsPayload] = None) -> tuple[str, str, str]:
    """Resolve only this device's verified EIOS identity; never use a global account.

    Третье значение — вуз для справок: сначала вуз из профиля устройства (студент мог
    переключить вуз после того, как сборка клиента прочитала его для запроса), затем
    то, что прислал клиент, затем вуз по умолчанию."""
    device = request.scope.get("timora_device")
    if not device:
        raise HTTPException(status_code=401, detail="session token required")
    stored = await asyncio.to_thread(users_service.profile, {"device_id": device}, include_secrets=True) or {}
    institution = await asyncio.to_thread(_academic_institution, stored, payload.institution if payload else "")
    stored_login = stored.get("eiosLogin", "")
    login = (payload.login.strip() if payload else "") or stored_login
    password = payload.password if payload else ""
    if not login:
        raise HTTPException(status_code=400, detail="Сначала подключите ЭИОС в профиле")
    if password:
        # Данные ЭИОС прислало само устройство (пароль из Keychain) — их при входе проверяет сам вуз,
        # сохранённый пароль здесь не используется. Подтверждение устройства не нужно: у большинства
        # студентов логин ЭИОС не дошёл до профиля на сервере, и «Задания и тесты» получали 403 всегда,
        # хотя оценки по тем же данным открывались.
        return login, password, institution
    linked = bool(stored_login and login == stored_login and users_service.eios_institution(stored) == institution)
    if not linked and sessions_service.eios_verified_institution(device, login) != institution:
        # В логах — только причина отказа, без логина.
        log.info("eios credentials: сохранённый пароль не отдан (профиль с логином=%s, логин другой=%s)",
                 bool(stored_login), bool(stored_login and login != stored_login))
        raise HTTPException(status_code=403, detail="Подтвердите вход в ЭИОС на этом устройстве")
    if not linked:
        # A supplied login must never be combined with another account's saved password.
        raise HTTPException(status_code=400, detail="Для другого логина ЭИОС нужно ввести пароль")
    password = stored.get("eiosPassword", "")
    if not password:
        raise HTTPException(status_code=400, detail="Пароль ЭИОС не сохранён — введите его")
    return login, password, institution


def _remember_eios_device(request: Request, payload: Any, login: str, institution: str) -> None:
    """Вуз принял данные ЭИОС, которые прислало само устройство (пароль — из Keychain, не из профиля):
    помним устройство 15 минут, как после /api/auth/check. Тогда повторная отправка логина в профиль
    (account/sync) пройдёт, даже если первая не успела, — и мини-аппы тоже получат оценки."""
    device = request.scope.get("timora_device")
    if device and payload is not None and getattr(payload, "password", ""):
        sessions_service.record_eios_verification(device, login.strip(), institution)


certificate_stage = certificate_flow.stage


def _certificate_items(orders: list[dict[str, Any]]) -> list[CertificateRequest]:
    items = []
    for index, item in enumerate(orders):
        text, created = str(item.get("type") or ""), str(item.get("created") or "")
        amount, status = str(item.get("amount") or ""), str(item.get("status") or "")
        # Нет номера заявки из ЭИОС — стабильный id по содержимому, а не случайный: иначе
        # список «перерисовывался» бы целиком при каждом обновлении.
        ident = str(item.get("task_id") or "") or hashlib.sha1(f"{text}|{created}|{amount}|{index}".encode()).hexdigest()[:16]
        items.append(CertificateRequest(id=ident, text=text, status=status, created=created, amount=amount,
                                        updated=str(item.get("updated") or ""), stage=certificate_stage(status)))
    # ЭИОС показывает заявки от старых к новым; приложениям и виджету нужны новые сверху.
    return sorted(items, key=lambda item: _certificate_moment(item.created), reverse=True)


def _certificate_moment(created: str) -> float:
    """«23.09.26 16:42» или «23.09.2026 16:42» → время; не разобрали — 0 (в конец списка)."""
    for fmt in ("%d.%m.%y %H:%M", "%d.%m.%Y %H:%M", "%d.%m.%y", "%d.%m.%Y"):
        try:
            return datetime.strptime(created.strip(), fmt).timestamp()
        except ValueError:
            continue
    return 0.0


# История заявок: ЭИОС отвечает по нескольку секунд, а экран справок открывают часто.
# Кэш по паре логин/пароль (хэш, в памяти), после заказа обновляется ответом ЭИОС.
CERT_CACHE_TTL = 90
_CERT_CACHE: dict[str, tuple[float, list[CertificateRequest]]] = {}


def _cert_key(login: str, password: str, institution: str = institutions.DEFAULT_INSTITUTION) -> str:
    return f"{(institution or '').strip().lower()}:" + hashlib.sha256(f"{login}\0{password}".encode()).hexdigest()


def _remember_certificates(key: str, items: list[CertificateRequest]) -> None:
    now = time.time()
    for stale in [k for k, (at, _) in _CERT_CACHE.items() if now - at >= CERT_CACHE_TTL]:
        _CERT_CACHE.pop(stale, None)
    if len(_CERT_CACHE) > 2000:
        _CERT_CACHE.clear()
    _CERT_CACHE[key] = (now, items)


def _certificates_backend(institution: str):
    """Модуль справок вуза: СибГУТИ — ЭИОС (sibsutis.ru), НГМУ — личный кабинет (ngmu.ru).
    У остальных вузов официального электронного маршрута нет — не имитируем его."""
    inst = (institution or "").strip().lower()
    if inst == "ngmu":
        return ngmu_certificates
    if inst == institutions.DEFAULT_INSTITUTION:
        return eios_client
    raise HTTPException(status_code=404, detail="Заказ справок для этого вуза пока не подключён")


def _hook_certificate_types(institution: str = institutions.DEFAULT_INSTITUTION) -> list[str]:
    """Виды справок вуза — для мини-аппа и чата с ботом."""
    if _certificates_backend(institution) is ngmu_certificates:
        return list(ngmu_certificates.CERT_TYPES)
    return list(eios_client.CERT_TYPES)


async def certificate_orders(login: str, password: str, force: bool = False,
                             institution: str = institutions.DEFAULT_INSTITUTION) -> list[CertificateRequest]:
    backend = _certificates_backend(institution)
    key = _cert_key(login, password, institution)
    hit = _CERT_CACHE.get(key)
    if hit and not force and time.time() - hit[0] < CERT_CACHE_TTL:
        return hit[1]
    try:
        orders = await backend.list_orders(login, password)
    except (eios_client.EiosError, ngmu_certificates.NgmuCertError) as error:
        # Do not turn an upstream failure into a successful, apparently empty history.
        raise _eios_http_error(error)
    if DB_PATH:
        try:
            journal = certificate_flow.OrderJournal(DB_PATH, login, institution.strip().lower())
            await asyncio.to_thread(journal.reconcile, orders)
        except sqlite3.Error:
            log.warning("certificate orders: could not reconcile history")
    # Запрос истории мог начаться до подтверждения нового заказа.
    current = _CERT_CACHE.get(key)
    if current is not None and current is not hit:
        return current[1]
    items = _certificate_items(orders)
    _remember_certificates(key, items)
    return items


# Повторный заказ того же вида в течение 3 минут почти всегда — двойное нажатие или повтор
# после оборванного ответа (ЭИОС отвечает медленно). Вторую такую заявку в ЭИОС не отправляем.
CERT_REPEAT_WINDOW = 180
_CERT_RECENT: dict[tuple[str, str, str], float] = {}    # (хэш логина, вуз, вид справки)
_CERT_LOCKS: dict[str, asyncio.Lock] = {}


async def _order_ngmu(login: str, password: str, kind: str, amount: int) -> list[CertificateRequest]:
    if not DB_PATH:
        raise HTTPException(status_code=503, detail="Заказ справок НГМУ временно недоступен")
    journal = certificate_flow.OrderJournal(DB_PATH, login)
    key = _cert_key(login, password, "ngmu")
    try:
        token = await asyncio.to_thread(journal.reserve, kind, amount)
    except certificate_flow.OrderBusy:
        raise HTTPException(status_code=409, detail="Уже есть недавняя попытка заказа. Проверьте историю справок.")
    except sqlite3.Error:
        raise HTTPException(status_code=503, detail="Заказ справок НГМУ временно недоступен")
    outcome = "unknown"

    async def record_submission(previous):
        await asyncio.to_thread(journal.sending, token, previous)
        _CERT_CACHE.pop(key, None)

    try:
        async with asyncio.timeout(90):
            result = await ngmu_certificates.order(login, password, kind, amount, on_submit=record_submission)
        outcome = "confirmed"
    except ngmu_certificates.NgmuOrderRejected as error:
        outcome = "rejected"
        raise HTTPException(status_code=409, detail=str(error))
    except (TimeoutError, ngmu_certificates.NgmuOrderUnconfirmed):
        raise HTTPException(status_code=502, detail="НГМУ не подтвердил заказ. Обновите историю справок перед повтором.")
    except ngmu_certificates.NgmuCertError as error:
        raise _eios_http_error(error)
    except (sqlite3.Error, certificate_flow.OrderBusy):
        raise HTTPException(status_code=503, detail="Заказ справок НГМУ временно недоступен. Проверьте историю.")
    finally:
        try:
            await asyncio.to_thread(journal.complete, token, outcome)
        except sqlite3.Error:
            log.warning("ngmu orders: could not finish attempt")
    items = _certificate_items(result["orders"])
    _remember_certificates(key, items)
    return items


async def _order_sibsutis(login: str, password: str, kind: str, amount: int) -> dict:
    journal = certificate_flow.OrderJournal(DB_PATH, login, "sibsutis")
    key = _cert_key(login, password, "sibsutis")
    token = None
    outcome = "unknown"
    before = None

    async def record_submission(orders):
        nonlocal before
        await asyncio.to_thread(journal.sending, token, certificate_flow.baseline(journal.history(orders), kind, amount))
        before = orders
        _CERT_CACHE.pop(key, None)

    try:
        token = await asyncio.to_thread(journal.reserve, kind, amount)
        try:
            result = await eios_client.order(login, password, kind, amount, on_submit=record_submission)
        except eios_client._SubmissionError as error:
            # При потере ответа проверяем историю в новой сессии. POST не повторяем.
            if before is None:
                raise
            try:
                async with asyncio.timeout(15):
                    orders = await eios_client.list_orders(login, password)
            except (TimeoutError, eios_client.EiosError):
                raise error from None
            found = eios_client._new_certificate(before, orders, kind, amount)
            if not found:
                raise
            if certificate_flow.stage(found.get("status")) == "rejected":
                raise eios_client.CertificateRejected("СибГУТИ отклонил заявку. Проверьте «Мои справки».")
            result = {"ok": True, "orders": orders}
        outcome = "confirmed"
        return result
    except eios_client.CertificateRejected:
        outcome = "rejected"
        raise
    except certificate_flow.OrderBusy:
        raise EiosAnswer(409, "Эту справку уже пытались заказать. Обновите «Мои справки» перед повтором.",
                         "eios_certificate_pending")
    except sqlite3.Error:
        raise HTTPException(status_code=503, detail="Не удалось проверить предыдущий заказ. Обновите историю справок.")
    finally:
        if token:
            try:
                await asyncio.to_thread(journal.complete, token, outcome)
            except sqlite3.Error:
                log.warning("sibsutis orders: could not finish attempt")
        if before is not None:
            _CERT_CACHE.pop(key, None)


async def order_certificate(login: str, password: str, text: str, amount: int = 1,
                            institution: str = institutions.DEFAULT_INSTITUTION) -> list[CertificateRequest]:
    """Заказ справки; ответ — свежая история заявок вуза (новая уже в ней)."""
    backend = _certificates_backend(institution)
    kind = text.strip()
    if backend is ngmu_certificates:
        # Старые сборки iOS показывали короткие id (study/military/period) — принимаем их тоже.
        kind = ngmu_certificates.resolve_type(kind) or kind
    if kind not in backend.CERT_TYPES:
        raise HTTPException(status_code=400, detail="Выберите вид справки из списка.")
    if not 1 <= amount <= backend.MAX_AMOUNT:
        raise HTTPException(status_code=400, detail=f"Можно заказать от 1 до {backend.MAX_AMOUNT} экземпляров.")
    if backend is ngmu_certificates:
        return await _order_ngmu(login, password, kind, amount)
    account = hashlib.sha256(login.strip().lower().encode()).hexdigest()
    # Заказы одного студента — по очереди: два одновременных нажатия не превратятся в две заявки.
    lock = _CERT_LOCKS.setdefault(account, asyncio.Lock())
    async with lock:
        now = time.time()
        for stale in [k for k, at in _CERT_RECENT.items() if now - at >= CERT_REPEAT_WINDOW]:
            _CERT_RECENT.pop(stale, None)
        repeat_key = (account, institution.strip().lower(), kind)
        if repeat_key in _CERT_RECENT:
            raise HTTPException(status_code=409, detail="Эту справку уже отправляли. Проверьте «Мои справки». "
                                                        "Повторить можно через пару минут.")
        try:
            if DB_PATH:
                result = await _order_sibsutis(login, password, kind, amount)
            else:
                result = await backend.order(login, password, kind, amount)
        except eios_client.EiosError as error:
            if isinstance(error, eios_client._SubmissionError) and not DB_PATH:
                _CERT_RECENT[repeat_key] = time.time()
                _CERT_CACHE.pop(_cert_key(login, password, institution), None)
            log.warning("certificate order failed: %s", type(error).__name__)
            raise _eios_http_error(error)
        _CERT_RECENT[repeat_key] = time.time()
    if len(_CERT_LOCKS) > 5000:          # свободные замки убираем, занятые — никогда
        for key in [k for k, held in _CERT_LOCKS.items() if not held.locked()]:
            _CERT_LOCKS.pop(key, None)
    items = _certificate_items(result.get("orders") or [])
    _remember_certificates(_cert_key(login, password, institution), items)
    return items


async def _certificate_history(request: Request, payload: Optional[CredentialsPayload] = None,
                               force: bool = False) -> dict[str, list[CertificateRequest]]:
    login, password, institution = await _certificate_credentials(request, payload)
    items = await certificate_orders(login, password, force, institution=institution)
    _remember_eios_device(request, payload, login, institution)
    return {"items": items}


@app.get("/api/certificates")
async def certificates(request: Request, force: bool = False) -> dict[str, list[CertificateRequest]]:
    return await _certificate_history(request, force=force)


@app.post("/api/certificates/list")
async def certificates_with_credentials(payload: CredentialsPayload, request: Request,
                                        force: bool = False) -> dict[str, list[CertificateRequest]]:
    # Clients that keep the password only in their Keychain/Keystore use a JSON body.
    # Вуз прислал клиент или профиль устройства; для НГМУ это кабинет ngmu.ru, для
    # остальных вузов без электронного маршрута — честный 404 (_certificates_backend).
    return await _certificate_history(request, payload, force)


class DeadlineTask(BaseModel):
    id: str
    kind: str                 # assign | quiz
    title: str
    course: str = ""
    courseId: int = 0
    cmid: int = 0
    due: int = 0              # срок, unix-время; 0 — без срока
    opens: int = 0            # откроется позже, unix-время
    status: str = ""          # new | draft | reopened | notstarted | inprogress
    statusText: str = ""
    overdue: bool = False
    url: str = ""


def _moodle_http_error(error: Exception) -> HTTPException:
    if isinstance(error, eios_moodle.MoodleThrottled):
        # Слишком много неверных входов — не «неверный пароль» и не сбой: ждём, не просим войти заново.
        return EiosAnswer(429, str(error), EIOS_THROTTLED, headers={"Retry-After": "60"})
    if isinstance(error, eios_moodle.MoodleAuthError):
        return EiosAnswer(401, str(error) or "Неверный e-mail или пароль ЭИОС", EIOS_AUTH)
    if isinstance(error, eios_moodle.MoodleNoAccess):
        # Отказ ЭИОС именно этой учётной записи — не сбой сервера: 403 с объяснением, без тревоги «ошибки 500».
        return EiosAnswer(403, str(error) or eios_moodle.NO_MOBILE_ACCESS, eios_moodle.refusal_code(error))
    log.warning("eios deadlines failed: %r", error)
    return EiosAnswer(502, "Курсы ЭИОС сейчас не отвечают. Попробуйте позже.", EIOS_UNAVAILABLE)


# Курсы ЭИОС для приложения (eios_app.py): данные ЭИОС устройства проверяет тот же
# механизм, что и для справок, — чужой логин не получит сохранённый пароль другого аккаунта.
eios_app.HOOKS["credentials"] = _certificate_credentials
# Вуз принял данные ЭИОС, присланные устройством, — устройство запоминают на 15 минут (_remember_eios_device).
eios_app.HOOKS["trusted"] = _remember_eios_device


@app.post("/api/eios/deadlines")
async def eios_deadlines(payload: CredentialsPayload, request: Request, force: bool = False) -> dict[str, Any]:
    """Несданные задания и тесты из всех курсов ЭИОС (eios.sibsutis.ru) — для «Ближайших дедлайнов».
    Пустой пароль — взять сохранённый на сервере, как для оценок и справок."""
    login, password, institution = await _certificate_credentials(request, payload)
    if institution != institutions.DEFAULT_INSTITUTION:
        raise HTTPException(status_code=404, detail="Задания курсов для этого вуза пока не подключены")
    try:
        found = await eios_moodle.deadlines(login, password, force=force)
        _remember_eios_device(request, payload, login, institution)
    except eios_moodle.MoodleError as error:
        raise _moodle_http_error(error)
    return {"items": [DeadlineTask(**item) for item in found["items"]],
            "updated": found["updated"], "partial": found["partial"]}


@app.post("/api/certificates")
async def create_certificate(payload: CertificatePayload, request: Request) -> dict[str, Any]:
    if len(payload.text.strip()) < 3:
        raise HTTPException(status_code=400, detail="empty certificate text")
    login, password, institution = await _certificate_credentials(
        request, CredentialsPayload(login=payload.login, password=payload.password, institution=payload.institution))
    items = await order_certificate(login, password, payload.text, payload.amount, institution=institution)
    _remember_eios_device(request, payload, login, institution)
    return {"ok": True, "items": items}


class ScreenPayload(BaseModel):
    screen: str = Field(default="", max_length=60)
    platform: Literal["android", "ios"]


class ClientErrorPayload(BaseModel):
    platform: Literal["android", "ios"]
    version: str = Field(default="", max_length=40)
    kind: Literal["crash", "hang", "error"] = "crash"
    message: str = Field(default="", max_length=2000)
    stack: str = Field(default="", max_length=20000)


@app.post("/api/diag/error")
async def client_error(payload: ClientErrorPayload) -> dict[str, Any]:
    """Отчёт о падении или зависании приложения (MetricKit на iOS, обработчик исключений на Android).
    Без идентификатора человека и устройства; ПДн из текста вычищаются (client_errors.scrub)."""
    stored = await asyncio.to_thread(client_errors.record, payload.platform, payload.version, payload.kind,
                                     payload.message, payload.stack)
    return {"ok": stored}


@app.post("/api/screen")
async def screen_view(payload: ScreenPayload, request: Request) -> dict[str, Any]:
    """Какой экран открыл человек в приложении (код экрана, без содержимого): статистика ./allstatick."""
    actor = str(request.scope.get("timora_actor") or "")
    await asyncio.to_thread(usage_stats.record_screen, actor, payload.platform, payload.screen)
    return {"ok": True}


class RetakesPayload(BaseModel):
    group: str = ""
    institution: str = ""
    # Новые клиенты: ещё и недавно прошедшие (past: true) и список сессий для переключателя.
    history: bool = False


@app.post("/api/retakes")
async def retakes(payload: RetakesPayload) -> dict[str, Any]:
    """Пересдачи из общей таблицы вуза. Пока такая таблица есть только у СибГУТИ."""
    institution = (payload.institution or institutions.DEFAULT_INSTITUTION).lower()
    if institution != institutions.DEFAULT_INSTITUTION:
        return {"retakes": [], "source": "unsupported"}
    try:
        items = await retakes_service.for_group(payload.group or "", history=payload.history)
    except retakes_service.RetakesUnavailable as error:
        raise HTTPException(503, str(error), headers={"Retry-After": "300"}) from error
    return {"retakes": items, "sessions": retakes_service.sessions_of(items), "source": "sheet"}


# «Сообщить о проблеме» приходит в Telegram только владельцу (решение 27.10.2026) — не всем администраторам бота.
REPORT_TELEGRAM_CHAT_ID = int(os.environ.get("REPORT_TELEGRAM_CHAT_ID", "834642181") or 0)


def _store_report(text: str) -> None:
    try:
        reports = db_get_json("user_reports")
        if not isinstance(reports, list):
            reports = []
        # Текст обращения может содержать ФИО или почту — в базе он зашифрован, в лог не пишется.
        reports.append({"text": field_crypto.seal(text[:2000]), "at": now_text()})
        db_set_json("user_reports", reports[-500:])  # храним последние 500
        log.info("user report: %d знаков", len(text))
    except Exception as e:
        log.warning("report store failed: %r", e)


def _report_message(text: str, actor: str, client: str, profile: Optional[dict[str, Any]]) -> str:
    """Обращение для владельца: текст и кто прислал (имя, группа, привязки, версия приложения)."""
    import html

    who = []
    if profile:
        name = " ".join(x for x in (profile.get("firstName"), profile.get("lastName")) if x)
        if name:
            who.append(name)
        if profile.get("group"):
            who.append(f"группа {profile['group']}")
        if profile.get("telegramUsername"):
            who.append(f"@{profile['telegramUsername']}")
        elif profile.get("telegramId"):
            who.append(f"Telegram id {profile['telegramId']}")
        if profile.get("vkId"):
            who.append(f"vk.com/id{profile['vkId']}")
    kind = actor.split(":", 1)[0] if actor else "ip"
    lines = ["📨 <b>Сообщение о проблеме</b>", "", html.escape(text[:3500]), ""]
    lines.append("От: " + html.escape(", ".join(who) if who else "без профиля"))
    lines.append("Откуда: " + html.escape(f"{kind} · {client}" if client else kind))
    return "\n".join(lines)


async def _forward_report(text: str, actor: str, client: str) -> None:
    if not REPORT_TELEGRAM_CHAT_ID or not telegram_link_service.enabled():
        return
    profile = None
    if actor.startswith("device:"):
        try:
            profile = await asyncio.to_thread(users_service.profile, {"device_id": actor.split(":", 1)[1]})
        except Exception as error:
            log.warning("report: профиль не найден: %r", error)
    try:
        await telegram_link_service.send_message(REPORT_TELEGRAM_CHAT_ID, _report_message(text, actor, client, profile))
    except Exception as error:
        log.warning("report: не отправлено в Telegram: %r", type(error).__name__)


@app.post("/api/report")
async def report(payload: TextPayload, request: Request) -> dict[str, bool]:
    text = (payload.text or "").strip()
    if text:
        await asyncio.to_thread(_store_report, text)
        # В Telegram — фоном: ответ приложению не ждёт сети Telegram.
        task = asyncio.create_task(_forward_report(
            text, str(request.scope.get("timora_actor") or ""), (request.headers.get("X-Timora-Client") or "")[:60]))
        _USAGE_TASKS.add(task)
        task.add_done_callback(_USAGE_TASKS.discard)
    return {"ok": True}


# ── Telegram: привязка аккаунта с обязательной подпиской на канал ────────────
# Токен бота живёт только в окружении сервера (TELEGRAM_BOT_TOKEN) и в клиент не попадает.

_DEVICE_ID_RE = re.compile(r"^[A-Za-z0-9:_-]{8,64}$")


def _device_id(value: str) -> str:
    """Идентификатор устройства — UUID приложения. Формат проверяем, чтобы сузить перебор."""
    cleaned = norm_text(value)
    if not _DEVICE_ID_RE.match(cleaned):
        raise HTTPException(status_code=400, detail="invalid device id")
    return cleaned


_PROFILE_PATHS = ("/api/account/me", "/api/account/sync", "/api/telegram/status", "/api/vk/status")


def _require_device(request: Request, value: str) -> str:
    """Устройство запроса — то, чей токен его подписал; идентификатор в теле должен называть его же.

    На остальных маршрутах (привязка, обмен кода, согласие, удаление) расхождение по-прежнему даёт 403:
    там номер в теле — часть действия. А для чтения и синхронизации своего профиля расхождение не отказ:
    так проявлялась ошибка старых сборок приложения (фоновый запуск на заблокированном телефоне заводил
    новый номер устройства, а токен оставался прежним) — человек не мог открыть свой профиль. Запрос
    выполняется от устройства сессии, то есть от того же устройства, что и раньше; чужой профиль
    по чужому номеру не открывается.
    """
    authenticated = request.scope.get("timora_device")
    if not authenticated:
        raise HTTPException(status_code=401, detail="session token required")
    device = _device_id(value)
    if device != authenticated:
        if request.scope.get("path", "").rstrip("/") not in _PROFILE_PATHS:
            raise HTTPException(status_code=403, detail="account device does not match session")
        log.info("account: номер устройства в запросе не совпал с сессией — запрос профиля выполнен "
                 "для устройства сессии")
    return authenticated


class DevicePayload(BaseModel):
    device_id: Short


@app.post("/api/telegram/link")
async def telegram_link(payload: DevicePayload, request: Request) -> dict[str, Any]:
    device_id = _require_device(request, payload.device_id)
    if not telegram_link_service.enabled():
        raise HTTPException(status_code=503, detail="telegram linking is not configured")
    return await telegram_link_service.start_link(device_id)


@app.get("/api/telegram/status")
async def telegram_status(request: Request, device_id: str = "") -> dict[str, Any]:
    device = _require_device(request, device_id)
    if not telegram_link_service.enabled():
        return {
            "state": "unavailable",
            "linked": False,
            "subscribed": False,
            "username": "",
            "channel": telegram_link_service.CHANNEL,
            "channelUrl": telegram_link_service.CHANNEL_URL,
        }
    return await telegram_link_service.status(device)


@app.post("/api/telegram/unlink")
def telegram_unlink(payload: DevicePayload, request: Request) -> dict[str, Any]:
    device_id = _require_device(request, payload.device_id)
    return telegram_link_service.unlink(device_id)


@app.on_event("startup")
async def startup_telegram() -> None:
    telegram_link_service.configure(DB_PATH)
    telegram_link_service.start_polling()


@app.on_event("startup")
async def startup_usage_stats() -> None:
    # Учёт запусков/посещений и утренний отчёт в Telegram (STATS_TELEGRAM_CHAT_IDS).
    usage_stats.configure(DB_PATH)
    usage_stats.start()
    # Баннеры мини-аппа (добавляются командой /reklama в боте). Картинки — рядом с базой.
    promo_banners.configure(DB_PATH, os.path.join(os.path.dirname(DB_PATH) or ".", "banners"))
    eios_moodle.configure(DB_PATH)
    # Сайт: обезличенные итоги опроса и счётчик просмотров (website.py).
    website.configure(DB_PATH)
    # Посещаемость: роли студента и старосты, подтверждение (roles.py), журнал (attendance.py).
    roles.configure(DB_PATH)
    attendance.configure(DB_PATH)
    # Личные заметки к парам (notes.py): зашифрованы, видит только владелец.
    notes.configure(DB_PATH)
    # Свои Google-таблицы в «Учёбе» (study_sheets.py): ссылки зашифрованы, видит только владелец.
    study_sheets.configure(DB_PATH)
    textbooks.configure(DB_PATH)
    study_practice.configure(DB_PATH)
    friends_service.configure(DB_PATH)
    retake_reminders.configure(DB_PATH)
    # Пары, добавленные старостой (group_lessons.py): накладываются на расписание группы при выдаче.
    group_lessons.configure(DB_PATH)
    _LOOP_WATCH.append(asyncio.create_task(_watch_event_loop()))
    mini_app.remember_loop()
    security_alerts.start()
    # Журнал аудита «как блокчейн»: цепочка отпечатков, якорь — в утреннем отчёте администратору.
    audit_chain.configure(DB_PATH)
    if audit_chain.report_line not in usage_stats.EXTRA_LINES:
        usage_stats.EXTRA_LINES.append(audit_chain.report_line)
    # Переводы названий предметов на языки интерфейса (translate.py) и язык сообщений ботов (bot_i18n.py).
    translate.configure(DB_PATH)
    bot_i18n.configure(DB_PATH)
    # Каналы под управлением администратора и пересылка постов из источников (channel_relay.py).
    channel_relay.configure(DB_PATH)
    # Вуз, общие настройки и фото профиля между приложением и мини-аппами (profile_sync.py).
    profile_sync.configure(DB_PATH)
    # Привязка почты кодом из письма (email_bind.py): работает, только когда задан MAIL_HOST.
    email_bind.configure(DB_PATH)
    # Push-уведомления в iOS-приложение (push.py): токены устройств и рассылка /uved из бота.
    push.configure(DB_PATH)
    # Бот Timora в групповых чатах: расписание по времени, изменения и реклама.
    schedule_changes.configure(DB_PATH)
    teacher_checks.configure(DB_PATH)
    schedule_changes.start(
        lambda institution, group, start, end: _mini_schedule_range(group, start, end, institution),
        lambda institution: (institutions.get(institution) or {}).get("short", ""),
    )
    group_chats.configure(DB_PATH)
    group_chats.start(
        lambda institution, group, start, end: _mini_schedule_range(group, start, end, institution),
        lambda institution: (institutions.get(institution) or {}).get("short", ""),
        promo_banners.active,
        push_groups=push.watched_groups,
        push_notify=push.notify_group,
    )
    # Беседы ВКонтакте: привязка администратором беседы и ежедневное расписание (vk_group_chats.py).
    vk_group_chats.configure(DB_PATH)
    vk_group_chats.start(
        lambda institution, group, start, end: _mini_schedule_range(group, start, end, institution),
        lambda institution: (institutions.get(institution) or {}).get("short", ""),
    )


@app.on_event("startup")
async def startup_retake_reminders() -> None:
    # Напоминания о пересдачах, на которые человек подписался колокольчиком (retake_reminders.py).
    import teacher_bot

    retake_reminders.start(teacher_bot.notify)


@app.on_event("startup")
async def startup_schedule_digest() -> None:
    # Утренняя рассылка «пары на сегодня» в чат с ботом (включается в профиле мини-аппа).
    schedule_digest.configure(DB_PATH)
    schedule_digest.start(
        _mini_schedule,
        schedule_digest.send_message,
        lambda institution: (institutions.get(institution) or {}).get("short", ""),
    )
    # Кнопки расписания под строкой сообщения в чате с ботом (переключатель в мини-аппе).
    # Справки в чате с ботом и уведомление «справка готова» (cert_bot.py): ЭИОС уже подключён, пароль — на сервере.
    cert_bot.configure(DB_PATH)
    cert_bot.HOOKS.update({"orders": certificate_orders, "order": order_certificate,
                           "types": lambda: list(eios_client.CERT_TYPES), "types_for": _hook_certificate_types})

    async def _cert_message(platform: str, messenger_id: int, text: str):
        return await schedule_digest.send_message(platform, messenger_id, text if platform == "telegram" else bot_keyboard._plain(text),
                                                  with_off_button=False)

    # Уведомления «справка готова / отклонена» отключены по просьбе владельца (15.11.2026): фоновую проверку
    # заявок не запускаем. Заказ справок в чате с ботом работает как раньше (cert_bot.start/handle).
    # cert_bot.start_watch(_cert_message)
    # Фоновое обновление оценок СибГУТИ и сообщение «новая оценка» (grades_watch.py): тот же круг людей
    # (ЭИОС подключён, пароль на сервере), раз в 2 часа днём, паузы после сбоев.
    grades_watch.configure(DB_PATH)
    grades_cache.configure(DB_PATH)
    client_errors.configure(DB_PATH)
    grades_watch.HOOKS.update({"grades": lambda login, password, institution="sibsutis":
                              fetch_grades(login, password, allow_saved=False, institution=institution)})
    grades_watch.start_watch(_cert_message)
    bot_keyboard.configure(DB_PATH)
    bot_keyboard.HOOKS.update({
        "range": lambda institution, group, start, end: _mini_schedule_range(group, start, end, institution),
        "schedule": _mini_schedule,
        "groups": _mini_groups,
        "teachers": _mini_teachers,
        "teacher_schedule": _mini_teacher_schedule,
    })


@app.on_event("shutdown")
async def shutdown_bots() -> None:
    # Гасим polling обоих ботов до выхода процесса, чтобы новый инстанс не ловил
    # 409 Conflict (Telegram) и параллельный long-poll (VK).
    await schedule_digest.stop()
    await cert_bot.stop()
    await grades_watch.stop()
    await usage_stats.stop()
    await group_chats.stop()
    await vk_group_chats.stop()
    await eios_moodle.close()
    for service in (telegram_link_service, vk_link_service):
        stop = getattr(service, "stop_polling", None)
        if not stop:
            continue
        try:
            await stop()
        except Exception:
            pass


# ── Timora AI: прокси к модели. Ключи провайдера живут только на сервере ─────

class AIAttachment(BaseModel):
    kind: str = "image"          # image | file | text
    name: str = ""
    data: str = ""               # base64 (data:...;base64,...) для картинок/файлов
    text: str = ""               # содержимое текстового файла (если извлечено на клиенте)
    mime: str = ""               # тип файла: image/*, application/pdf, …docx, text/plain


class AIChatPayload(BaseModel):
    question: str = Field(default="", max_length=24_000)
    group: str = ""
    today: list[dict[str, Any]] = []
    tomorrow: list[dict[str, Any]] = []
    exams: list[dict[str, Any]] = []
    grades: list[dict[str, Any]] = []
    average: float = 0
    gradeScaleMaximum: float = 2
    history: list[dict[str, str]] = Field(default_factory=list, max_length=40)
    attachments: list[AIAttachment] = Field(default_factory=list, max_length=4)
    reasoning: bool = False
    detailed: bool = False
    model: str = Field(default="", max_length=128)
    # BYOK: свой ключ/база tokenrouter. Не сохраняются на сервере и не логируются —
    # используются только для этого запроса вместо серверных ключей.
    apiKey: str = ""
    apiBase: str = ""


@app.post("/api/ai/chat")
async def ai_chat(payload: AIChatPayload, request: Request) -> dict[str, Any]:
    question = payload.question.strip()
    if len(question) < 2 and not payload.attachments:
        raise HTTPException(status_code=400, detail="empty question")
    if not ai_chat_service.enabled():
        raise HTTPException(status_code=503, detail="ai is not configured")
    # Вложения ограничиваем: четыре файла и 6 МБ суммарно — чтобы не грузить сервер и модель.
    total = sum(len(a.data) + len(a.text) for a in payload.attachments)
    if len(payload.attachments) > 4 or total > 12 * 1024 * 1024:
        raise HTTPException(status_code=413, detail="attachments are too large")
    data = payload.model_dump()
    async with ai_limits.budget(request.scope.get("timora_actor") or "",
                                ai_chat_service.reservation_cost(data)) as usage:
        answer, model = await ai_chat_service.answer(data)
        if not answer:
            raise HTTPException(status_code=502, detail="ai upstream unavailable")
        usage.commit(ai_limits.cost_of(model))
    return {"answer": answer, "model": model, "reasoning": payload.reasoning}


@app.post("/api/ai/stream")
async def ai_stream(payload: AIChatPayload, request: Request) -> StreamingResponse:
    """Стрим ответа Timora AI (SSE): текст приходит кусками по мере генерации,
    поэтому первые слова видны через пару секунд, а не после полного ответа."""
    question = payload.question.strip()
    if len(question) < 2 and not payload.attachments:
        raise HTTPException(status_code=400, detail="empty question")
    if not ai_chat_service.enabled():
        raise HTTPException(status_code=503, detail="ai is not configured")
    total = sum(len(a.data) + len(a.text) for a in payload.attachments)
    if len(payload.attachments) > 4 or total > 12 * 1024 * 1024:
        raise HTTPException(status_code=413, detail="attachments are too large")

    async def event_stream():
        produced = False
        received = 0
        try:
            data = payload.model_dump()
            async with ai_limits.budget(request.scope.get("timora_actor") or "",
                                        ai_chat_service.reservation_cost(data)) as usage:
                async for piece in ai_chat_service.stream_answer(data,
                        on_model=lambda model: usage.commit(ai_limits.cost_of(model))):
                    received += len(piece.encode("utf-8"))
                    if received > 192 * 1024:
                        raise ai_chat_service.AnswerLengthLimit
                    produced = True
                    yield "data: " + json.dumps({"delta": piece}, ensure_ascii=False) + "\n\n"
        except ai_chat_service.AnswerLengthLimit:
            yield 'data: {"error":"length"}\n\n'
            yield "data: [DONE]\n\n"
            return
        except HTTPException as error:
            yield "data: " + json.dumps({"error": "limit" if error.status_code == 429 else "upstream"}) + "\n\n"
            yield "data: [DONE]\n\n"
            return
        except Exception as error:
            log.warning("ai stream endpoint error (%s)", type(error).__name__)
            yield "data: " + json.dumps({"error": "upstream"}) + "\n\n"
            yield "data: [DONE]\n\n"
            return
        if not produced:
            yield "data: " + json.dumps({"error": "upstream"}, ensure_ascii=False) + "\n\n"
        yield "data: [DONE]\n\n"

    return StreamingResponse(
        event_stream(),
        media_type="text/event-stream",
        headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
    )


class AiKeyProbe(BaseModel):
    apiKey: str = ""
    apiBase: str = ""


@app.post("/api/ai/models")
async def ai_models(payload: AiKeyProbe) -> dict[str, Any]:
    """Проверка пользовательского ключа tokenrouter и список его моделей."""
    models = await ai_chat_service.probe_models(payload.apiKey.strip(), payload.apiBase.strip())
    return {"ok": bool(models), "models": models}


@app.post("/api/ai/limits")
async def ai_limits_status(request: Request) -> dict[str, Any]:
    """Личный остаток запросов Timora AI — приложение показывает его на экране."""
    return await asyncio.to_thread(ai_limits.status, request.scope.get("timora_actor") or "ip:unknown")


def _ads_key(request: Request) -> str:
    """Ключ выбора «показывать рекламу» для приложения: профиль, иначе устройство."""
    device = request.scope.get("timora_device") or ""
    if not device:
        return ""
    profile = users_service.profile({"device_id": device}) or {}
    return f"user:{profile['id']}" if profile.get("id") else f"device:{device}"


def _ads_institution(request: Request, requested: str) -> str:
    """Для каких вузов отдавать баннеры. Новые приложения просят «*» — все баннеры с вузами — и отбирают сами
    (смена вуза в приложении не требует нового запроса). Старые версии вуз не присылают: берём его из профиля,
    а если он неизвестен — отдаём только рекламу «для всех»."""
    requested = (requested or "").strip().lower()
    if requested:
        return requested
    device = request.scope.get("timora_device") or ""
    profile = users_service.profile({"device_id": device}) if device else None
    return profile_sync.public(profile["id"]).get("institution", "") if profile and profile.get("id") else ""


def _ads_platform(request: Request) -> str:
    platform = request.headers.get("x-timora-client", "").split("/", 1)[0].strip().lower()
    return platform if platform in ("ios", "android") else "app"


def _app_ads_payload(key: str, institution: str, platform: str) -> dict[str, Any]:
    return promo_banners.public_payload(promo_banners.app_ads_off(key), institution, platform)


@app.post("/api/ads")
async def app_ads(request: Request, institution: str = Query("", max_length=40)) -> dict[str, Any]:
    """Реклама для приложения: те же два баннера, что и в мини-аппах, и выбор студента."""
    target = await asyncio.to_thread(_ads_institution, request, institution)
    return await asyncio.to_thread(_app_ads_payload, _ads_key(request), target, _ads_platform(request))


class PushRegisterPayload(BaseModel):
    token: str = Field(max_length=200)
    platform: str = Field("ios", max_length=10)
    env: str = Field("production", max_length=20)
    institution: str = Field("", max_length=40)
    group: str = Field("", max_length=60)
    # «Изменения в расписании» в настройках: подписка на пуши о переносах своей группы.
    scheduleChanges: bool = False


@app.post("/api/push/register")
async def push_register(payload: PushRegisterPayload, request: Request) -> dict[str, Any]:
    """APNs-токен устройства. Приложение присылает его при каждом запуске."""
    try:
        await asyncio.to_thread(
            push.register, payload.token, env=payload.env, institution=payload.institution.strip(),
            group=payload.group.strip(), device_id=str(request.scope.get("timora_device") or ""),
            schedule_changes=payload.scheduleChanges)
    except push.PushOwned as error:
        # AUTH2-03: токен уже живёт на устройстве с активной сессией — перепривязка запрещена.
        raise HTTPException(status_code=409, detail=str(error))
    except push.PushError as error:
        raise HTTPException(status_code=400, detail=str(error))
    return {"ok": True}


class PushUnregisterPayload(BaseModel):
    token: str = Field(max_length=200)


@app.post("/api/push/unregister")
async def push_unregister(payload: PushUnregisterPayload, request: Request) -> dict[str, Any]:
    try:
        await asyncio.to_thread(push.unregister, payload.token,
                                device_id=str(request.scope.get("timora_device") or ""))
    except push.PushOwned as error:
        # AUTH2-03: чужой живой токен удалять нельзя — студент перестал бы получать пуши.
        raise HTTPException(status_code=403, detail=str(error))
    return {"ok": True}


class AppAdsSettingsPayload(BaseModel):
    off: bool


@app.post("/api/ads/settings")
async def app_ads_settings(payload: AppAdsSettingsPayload, request: Request,
                           institution: str = Query("", max_length=40)) -> dict[str, Any]:
    key = _ads_key(request)
    if not key:
        raise HTTPException(status_code=401, detail="session token required")
    await asyncio.to_thread(promo_banners.set_app_ads_off, key, payload.off)
    target = await asyncio.to_thread(_ads_institution, request, institution)
    return await asyncio.to_thread(_app_ads_payload, key, target, _ads_platform(request))


class AppAdEventPayload(BaseModel):
    id: str = Field(max_length=32)
    kind: str = "view"
    visible: bool = False


@app.post("/api/ads/event")
async def app_ad_event(payload: AppAdEventPayload, request: Request) -> dict[str, Any]:
    if payload.kind not in ("view", "click"):
        raise HTTPException(status_code=400, detail="unknown event")
    actor = request.scope.get("timora_actor", "")
    if not request.scope.get("timora_device") or not usage_stats.trackable(actor):
        raise HTTPException(status_code=401, detail="session token required")
    platform = _ads_platform(request)

    def record():
        if not promo_banners.app_ads_off(_ads_key(request)):
            promo_banners.record_delivery(payload.id, payload.kind, actor, platform, visible=payload.visible)
    await asyncio.to_thread(record)
    return {"ok": True}


class AiPromoPayload(BaseModel):
    code: str = ""


@app.post("/api/ai/promo")
async def ai_promo(payload: AiPromoPayload, request: Request) -> dict[str, Any]:
    """Активация промокода: расширяет лимит этого студента на срок из кода."""
    actor = request.scope.get("timora_actor") or ""
    if not actor or actor.startswith("ip:"):
        # Без подтверждённого устройства промокод привязать не к кому.
        raise HTTPException(status_code=401, detail="Сначала войдите в приложение")
    return await asyncio.to_thread(ai_limits.redeem, actor, payload.code)


@app.get("/api/ai/capabilities")
def ai_capabilities() -> dict[str, Any]:
    """Что умеет ассистент прямо сейчас — приложение показывает переключатели по факту."""
    limit = (ai_limits.default_limit(), ai_limits.window_seconds())
    return {
        "enabled": ai_chat_service.enabled(),
        "reasoning": ai_chat_service.reasoning_available(),
        "attachments": ai_chat_service.enabled(),
        "models": ai_chat_service.available_models(),
        # Цена обращения к каждой модели — приложение показывает её при выборе.
        "modelCosts": {m: ai_limits.cost_of(m) for m in ai_chat_service.available_models()},
        "limit": {"requests": limit[0], "windowSeconds": limit[1]},
        "timeoutSeconds": ai_chat_service.timeout(),
    }


# ── Telegram Mini App: статика и роуты ──────────────────────────────────────
# Мини-апп ходит в /api/mini/* и авторизуется подписью Telegram (initData),
# поэтому X-API-Key ему не нужен — см. mini_app.py.

def _mini_institution(value: str) -> str:
    """Вуз из мини-аппа: пустой или неизвестный id заменяем на вуз по умолчанию."""
    normalized = (value or "").strip().lower()
    return normalized if normalized and institutions.is_supported(normalized) else institutions.DEFAULT_INSTITUTION


async def _mini_retakes(group: str = "", institution: str = "", history: bool = False) -> dict[str, Any]:
    return await retakes(RetakesPayload(group=group, institution=_mini_institution(institution), history=history))


async def _mini_institutions() -> dict[str, Any]:
    return {"items": institutions.public_list()}


async def _mini_groups(institution: str = "") -> dict[str, Any]:
    return await groups(institution=_mini_institution(institution))


def _mini_winter_session(day: date) -> bool:
    return (day.month == 12 and day.day > 22) or (day.month == 1 and day.day <= 29)


def _winter_exam_rows(plan: list[dict[str, Any]], group: str, start: date, end: date) -> dict[str, list[Lesson]]:
    requested = {(start + timedelta(days=offset)): [] for offset in range((end - start).days + 1)}
    for item in plan:
        if group not in {canon_group(name) for name in item_groups(item)}:
            continue
        parsed = parse_sibsutis_datetime(str(item.get("DATE_BEGIN") or item.get("date_begin") or item.get("date") or ""))
        if not parsed or parsed.date() not in requested:
            continue
        lesson = lesson_from_exam_item(item)
        if lesson and lesson.kind in ("exam", "consultation"):
            requested[parsed.date()].append(lesson)
    result = {}
    for day, items in requested.items():
        entries = dedupe_lessons(items)
        for entry in entries:
            entry.id = schedule_normalize.lesson_id("sibsutis", group, day.isoformat(), entry.model_dump())
        result[day.strftime("%d.%m.%Y")] = entries
    return result


def _winter_exam_kind(title: str) -> Optional[str]:
    if re.search(r"пред[\s-]*экз|консульт.*экз", title, re.IGNORECASE):
        return "consultation"
    kind = schedule_normalize.kind_of(title)
    return kind if kind in ("exam", "consultation") else None


def _mini_winter_entry(lesson: Any) -> bool:
    if isinstance(lesson, dict):
        if lesson.get("custom") and _winter_exam_kind(lesson.get("type") or "") == "consultation":
            return bool(re.search(r"экз", lesson.get("type") or "", re.IGNORECASE))
        return lesson.get("kind") in ("exam", "consultation") or bool(_winter_exam_kind(lesson.get("type") or ""))
    return lesson.kind in ("exam", "consultation")


async def _mini_winter_days(group: str, start: date, end: date) -> dict[str, Any]:
    wanted = canon_group(group)
    if not wanted:
        raise HTTPException(status_code=400, detail="Группа не указана")
    plan = await sibsutis_exam_schedule()
    if plan is None:
        raise HTTPException(status_code=503, detail="Расписание сессии временно недоступно.",
                            headers={"Retry-After": str(UPSTREAM_FAILURE_TTL)})
    days = await asyncio.to_thread(_winter_exam_rows, plan, wanted, start, end)
    days = await asyncio.to_thread(group_lessons.overlay_days, institutions.DEFAULT_INSTITUTION, roles.norm_group(group), days)
    return {key: [lesson for lesson in lessons if _mini_winter_entry(lesson)] for key, lessons in days.items()}


async def _mini_add_official_exams(group: str, start: date, end: date, days: dict[str, Any]) -> dict[str, Any]:
    """До начала сессии показываем датированные экзамены рядом с обычным расписанием."""
    plan = await sibsutis_exam_schedule(wait_for_initial=False)
    if not plan:
        return days
    dates = await asyncio.to_thread(_winter_exam_rows, plan, canon_group(group), start, end)
    def identity(lesson: Any) -> tuple[str, str | None]:
        name, kind = (lesson.get("name"), lesson.get("type")) if isinstance(lesson, dict) else (lesson.name, lesson.type)
        return norm_text(name).casefold(), _winter_exam_kind(kind or "")

    updated = dict(days)
    for day, official in dates.items():
        if not official:
            continue
        keys = {identity(lesson) for lesson in official}
        ordinary = [lesson for lesson in days.get(day, []) if identity(lesson) not in keys]
        updated[day] = sorted(ordinary + official, key=lambda lesson: lesson.get("start", "") if isinstance(lesson, dict) else lesson.start)
    return updated


async def _mini_schedule(group: str, date_text: str, institution: str = "") -> dict[str, Any]:
    institution = _mini_institution(institution)
    day = parse_payload_date(date_text or None, institutions.institution_today(institution))
    if institution == institutions.DEFAULT_INSTITUTION and _mini_winter_session(day):
        days = await _mini_winter_days(group, day, day)
        return {"lessons": days[day.strftime("%d.%m.%Y")], "source": "sibsutis-exams"}
    result = await schedule(GroupPayload(
        group=group,
        date=day.strftime("%d.%m.%Y"),
        institution=institution,
    ))
    if institution == institutions.DEFAULT_INSTITUTION:
        date_key = day.strftime("%d.%m.%Y")
        days = await _mini_add_official_exams(group, day, day, {date_key: result["lessons"]})
        return {**result, "lessons": days[date_key]}
    return result


async def _mini_schedule_range(group: str, date_from: str, date_to: str, institution: str = "") -> dict[str, Any]:
    # Неделя одним запросом вместо семи: каждый запрос из России — это ещё ~0,3 с сети.
    inst = _mini_institution(institution)
    start = parse_payload_date(date_from or None, institutions.institution_today(inst))
    end = parse_payload_date(date_to or None, start)
    return await _student_schedule_range(inst, group, start, end, 13)


async def _student_schedule_range(institution: str, group: str, start: date, end: date, max_days: int) -> dict[str, Any]:
    if institution != institutions.DEFAULT_INSTITUTION:
        return await schedule_days(institution, group, start, end, max_days=max_days)
    start, end = sorted((start, end))
    end = min(end, start + timedelta(days=max_days))

    async def regular_range(first: date, last: date) -> dict[str, Any]:
        result = await schedule_days(institution, group, first, last, max_days=max_days)
        return {**result, "days": await _mini_add_official_exams(group, first, last, result["days"])}

    winter = [day for offset in range((end - start).days + 1)
              if _mini_winter_session(day := start + timedelta(days=offset))]
    if not winter:
        return await regular_range(start, end)
    winter_start, winter_end = winter[0], winter[-1]

    async def session_range() -> dict[str, Any]:
        try:
            return {"days": await _mini_winter_days(group, winter_start, winter_end)}
        except HTTPException as error:
            if error.status_code != 503:
                raise
            return {"days": {}, "sessionUnavailable": [day.strftime("%d.%m.%Y") for day in winter]}

    intervals = [(start, winter_start - timedelta(days=1)), (winter_end + timedelta(days=1), end)]
    ranges = [regular_range(first, last) for first, last in intervals if first <= last]
    session, *ordinary = await asyncio.gather(session_range(), *ranges, return_exceptions=True)
    if isinstance(session, BaseException):
        raise session
    days = {**session["days"]}
    errors = []
    for result in ordinary:
        if isinstance(result, HTTPException) and result.status_code >= 500:
            errors.append(result)
        elif isinstance(result, BaseException):
            raise result
        else:
            days.update(result["days"])
    if errors and not days:
        raise errors[0]
    return {**session, "days": days}


async def _mini_teachers(institution: str = "") -> dict[str, Any]:
    return await teachers(institution=_mini_institution(institution))


async def _mini_teacher_schedule(teacher: str, date_text: str = "") -> dict[str, Any]:
    return await teacher_schedule(TeacherPayload(teacher=teacher, date=date_text or None))


async def _mini_exams(group: str, institution: str = "", history: bool = False) -> dict[str, Any]:
    """Выдаём только предстоящие события, если клиент не запросил историю."""
    payload = await exams(GroupPayload(group=group, institution=_mini_institution(institution)))
    if history:
        return payload
    items = payload.get("exams") or []

    def is_past(item: Any) -> bool:
        # Элементы приходят и как модели Exam, и как словари — поддерживаем оба вида.
        status = item.get("status") if isinstance(item, dict) else getattr(item, "status", "")
        return (status or "") == "past"

    return {**payload, "exams": [item for item in items if not is_past(item)]}


async def _mini_grades(login: str, password: str, institution: str = "sibsutis",
                       allow_saved: bool = True) -> dict[str, Any]:
    return await fetch_grades(login, password, institution=institution, allow_saved=allow_saved)


async def _mini_auth_check(login: str, password: str, institution: str = "sibsutis") -> dict[str, Any]:
    if institution not in {"ngmu", institutions.DEFAULT_INSTITUTION}:
        raise HTTPException(status_code=404, detail="Вход в ЭИОС для этого вуза пока не подключён")
    try:
        await (ngmu_eios if institution == "ngmu" else eios_client).check_login(login, password)
    except (eios_client.EiosError, ngmu_eios.NgmuError) as error:
        raise _eios_http_error(error)
    return {"ok": True}


async def _teacher_name(login: str, password: str, fio: str) -> Optional[bool]:
    """Названное преподавателем ФИО — имя того аккаунта ЭИОС, чьи логин и пароль только что приняты.

    Без сверки любой сотрудник мог подтвердить чужое ФИО из открытого списка и получить галочку
    чужим именем. None — сверить не удалось: ЭИОС не пускает этот аккаунт в API приложений или не ответил;
    тогда остаётся прежняя проверка по открытому списку сотрудников.
    """
    try:
        found = await eios_moodle.login(login, password)
    except eios_moodle.MoodleError as error:
        log.info("teacher: ФИО не сверено с аккаунтом ЭИОС (%s)", getattr(error, "code", type(error).__name__))
        return None
    return teacher_checks.same_person(found.get("fullname", ""), fio)


async def _mini_route(payload: dict[str, Any]) -> dict[str, Any]:
    return await api_route(RoutePayload(**payload))


async def _semester_days(group: str) -> dict[str, Any]:
    """Расписание группы на весь семестр — из него журнал посещаемости берёт предметы и даты пар."""
    start = datetime.strptime(parity_base(), "%Y-%m-%d").date()
    if start.month == 8:
        # База чётности — понедельник недели 1 сентября, он бывает в августе; занятий тогда ещё нет.
        start = date(start.year, 9, 1)
    try:
        end = datetime.strptime(teaching_end(), "%Y-%m-%d").date()
    except (TypeError, ValueError):
        end = start + timedelta(days=120)
    result = await schedule_days(institutions.DEFAULT_INSTITUTION, group, start, end, max_days=200)
    return result.get("days", {})


def _mini_places() -> list[dict[str, Any]]:
    # Тот же справочник, что и в iOS: реальные координаты из OpenStreetMap.
    return places_service.places()


mini_app.HOOKS.update(
    {
        "groups": _mini_groups,
        "status": lambda: _service_status(),
        "retakes": _mini_retakes,
        "institutions": _mini_institutions,
        "schedule": _mini_schedule,
        "schedule_range": _mini_schedule_range,
        "teachers": _mini_teachers,
        "teacher_schedule": _mini_teacher_schedule,
        "exams": _mini_exams,
        "grades": _mini_grades,
        "certificates": certificate_orders,
        "certificate_order": order_certificate,
        "certificate_types": _hook_certificate_types,
        "auth_check": _mini_auth_check,
        "teacher_name": _teacher_name,
        "places": _mini_places,
        "route": _mini_route,
        "semester_days": _semester_days,
    }
)
app.include_router(mini_app.router)
# ATH-5-01: учебники лежат во втором маршрутизаторе — строгое окно подписи запуска (10 минут для записи)
# подключаем здесь, как и в mini_app.router.
app.include_router(mini_study.router, dependencies=[Depends(mini_app.launch_freshness)])
# Курсы ЭИОС в приложении iPhone/iPad — по токену устройства (eios_app.py).
app.include_router(eios_app.router)
# Те же посещаемость и заметки для приложения iOS — по токену устройства (app_bridge.py).
app.include_router(app_bridge.router)
app.include_router(textbooks.router)
app.include_router(study_practice.router)
# Подсказка Mind у вопроса теста ЭИОС — из того же дневного лимита, что и чат (mind_tutor.py).
app.include_router(mind_tutor.router)

_MINI_DIR = os.path.join(os.path.dirname(__file__), "miniapp")
if os.path.isdir(_MINI_DIR):
    # Кэш статики задаёт Caddy (versioned js/css — на месяц, html — no-cache),
    # см. /etc/caddy/Caddyfile: дублировать заголовок здесь нельзя — они склеиваются.
    app.mount("/app", StaticFiles(directory=_MINI_DIR, html=True), name="miniapp")


# ── ВКонтакте: привязка из приложения и вход через VK ID ────────────────────
# Секреты (VK_APP_SECRET / VK_CLIENT_SECRET / VK_GROUP_TOKEN) живут только на сервере.

@app.post("/api/vk/link")
async def vk_start_link(payload: DevicePayload, request: Request) -> dict[str, Any]:
    device_id = _require_device(request, payload.device_id)
    if not vk_link_service.bot_enabled() and not vk_link_service.mini_app_enabled():
        raise HTTPException(status_code=503, detail="vk linking is not configured")
    return await vk_link_service.start_link(device_id)


@app.get("/api/vk/status")
async def vk_status(request: Request, device_id: str = "") -> dict[str, Any]:
    device = _require_device(request, device_id)
    if not vk_link_service.bot_enabled() and not vk_link_service.mini_app_enabled():
        return {
            "state": "unavailable",
            "linked": False,
            "subscribed": False,
            "name": "",
            "group": vk_link_service.group_url(),
            "groupUrl": vk_link_service.group_url(),
        }
    return await vk_link_service.status(device)


@app.post("/api/vk/unlink")
def vk_unlink(payload: DevicePayload, request: Request) -> dict[str, Any]:
    device_id = _require_device(request, payload.device_id)
    return vk_link_service.unlink(device_id)


class VKExchangePayload(BaseModel):
    code: str = Field(max_length=2048)
    code_verifier: str = Field(max_length=256)
    redirect_uri: str = Field(max_length=500)      # не используется: адрес возврата задаёт сервер
    device_id: str = Field("", max_length=64)
    vk_device_id: str = Field("", max_length=512)
    state: str = Field("", max_length=128)


@app.post("/api/vk/exchange")
async def vk_exchange(payload: VKExchangePayload, request: Request) -> dict[str, Any]:
    """Обмен кода VK ID на профиль. client_secret остаётся на сервере."""
    device = _require_device(request, payload.device_id)
    if not payload.code.strip() or not payload.code_verifier.strip() or not payload.vk_device_id.strip():
        raise HTTPException(status_code=400, detail="ВК не передал полные данные входа. Начните вход заново.")
    try:
        # redirect_uri фиксируется на сервере: если принимать его от клиента,
        # подменённый адрес уведёт код авторизации на чужой ресурс.
        profile = await vk_link_service.exchange_code(
            code=payload.code.strip(),
            code_verifier=payload.code_verifier.strip(),
            redirect_uri=vk_link_service.redirect_uri(),
            device_id=payload.vk_device_id.strip(),
            state=payload.state.strip(),
        )
    except RuntimeError as error:
        log.warning("vk exchange failed: %s", type(error).__name__)
        raise HTTPException(status_code=502, detail="Не удалось войти через ВКонтакте")

    # Привязываем устройство сразу, чтобы вход через ВК работал как через Telegram.
    if profile.get("userId"):
        await vk_link_service.link_from_mini_app(int(profile["userId"]), device_id=device,
                                                 check_subscription=False)
        # Уже знакомый аккаунт: приложение сразу получает вуз, группу и имя — без лишнего запроса.
        profile = {**profile, "profile": await asyncio.to_thread(_account_payload, device)}
    return profile


@app.on_event("startup")
async def startup_vk() -> None:
    vk_link_service.configure(DB_PATH)
    vk_link_service.start_polling()


# ── Карта студента: справочник мест, векторная карта города и маршруты ──────
# Точки и геометрия города — OpenStreetMap (ODbL). Данные 2ГИС/Яндекс/Google
# не выкачиваются: туда ведут официальные ссылки на построение маршрута.

@app.get("/api/places")
def api_places(q: str = "", type: str = "") -> dict[str, Any]:
    return {
        "city": places_service.city(),
        "items": places_service.places(query=q, kind=type),
        "types": places_service.TYPE_TITLES,
    }


@app.get("/api/map/city")
def api_city_map():
    path = places_service.city_map_path()
    if not path:
        raise HTTPException(status_code=404, detail="city map is not built")
    return FileResponse(path, media_type="application/geo+json", filename="novosibirsk.geojson")


class RoutePayload(BaseModel):
    from_lat: float
    from_lon: float
    to_lat: float
    to_lon: float
    mode: str = "foot"


def _valid_coordinate(lat: float, lon: float) -> bool:
    return -90 <= lat <= 90 and -180 <= lon <= 180


@app.post("/api/route")
async def api_route(payload: RoutePayload) -> dict[str, Any]:
    if payload.mode not in ("foot", "car", "transit"):
        raise HTTPException(status_code=400, detail="unsupported mode")
    if not _valid_coordinate(payload.from_lat, payload.from_lon) or not _valid_coordinate(payload.to_lat, payload.to_lon):
        raise HTTPException(status_code=400, detail="invalid coordinates")
    # Маршруты строим только по региону: защита от использования сервиса как открытого прокси.
    if places_service.haversine(payload.from_lat, payload.from_lon, payload.to_lat, payload.to_lon) > 300_000:
        raise HTTPException(status_code=400, detail="route is too long")
    return await places_service.route(
        payload.from_lat, payload.from_lon, payload.to_lat, payload.to_lon, payload.mode
    )


# ── Единый профиль студента ─────────────────────────────────────────────────
# Один человек — одна запись, независимо от способа входа. Пароль ЭИОС хранится
# только зашифрованным (ключ USER_DATA_KEY в окружении), см. users.py.

class AccountIdentity(BaseModel):
    device_id: Short = ""
    telegram_id: Optional[int] = None
    telegram_username: TelegramUsername = ""
    vk_id: Optional[int] = None
    apple_id: str = Field("", max_length=256)
    eios_login: Login = ""


class AccountSyncPayload(AccountIdentity):
    first_name: PersonName = ""
    last_name: PersonName = ""
    email: Email = ""
    group: Short = ""
    # Вуз группы: без него группа из приложения не открылась бы в мини-аппе нужного вуза.
    institution: Short = ""
    eios_password: Password = ""
    forget_eios_password: bool = False


def _refuse_identity(status_code: int, detail: str) -> NoReturn:
    """Отказ по идентификаторам аккаунта. В журнале — только причина: без устройства, логинов и id мессенджеров."""
    log.info("account: идентификаторы не приняты (%d): %s", status_code, detail)
    raise HTTPException(status_code=status_code, detail=detail)


def _identity(payload: AccountIdentity, request: Request) -> dict[str, Any]:
    """Собирает идентификаторы и проверяет, что устройство имеет на них право.

    Telegram- и VK-id не секретны: их видно в любом чате. Поэтому принимаем их,
    только если привязка «устройство ↔ аккаунт» уже подтверждена ботом или мини-аппом.
    Иначе по чужому id можно было бы прочитать и перезаписать чужой профиль.
    """
    device = _require_device(request, payload.device_id)
    authenticated_device = request.scope.get("timora_device")
    if authenticated_device and authenticated_device != device:
        return _refuse_identity(status_code=403, detail="account device does not match session")

    if payload.telegram_id and not telegram_link_service.device_matches(device, payload.telegram_id):
        return _refuse_identity(status_code=403, detail="telegram account is not linked to this device")
    if payload.vk_id and not vk_link_service.device_matches(device, payload.vk_id):
        return _refuse_identity(status_code=403, detail="vk account is not linked to this device")

    apple_id = norm_text(payload.apple_id) or None
    eios_login = norm_text(payload.eios_login) or None
    if (apple_id or eios_login) and not device:
        return _refuse_identity(status_code=400, detail="device id is required")

    owner = users_service.profile({"device_id": device}) if device else None
    if apple_id:
        existing = users_service.profile({"apple_user_id": apple_id})
        if existing:
            if not owner or owner.get("id") != existing.get("id"):
                return _refuse_identity(status_code=403, detail="account belongs to another device")
        elif not (owner and owner.get("appleId") == apple_id):
            # Идентификатор Apple для этого устройства не подтверждён: его подтверждает только /api/auth/apple,
            # проверив подпись Apple и записав в профиль. По названному идентификатору аккаунт не занимают:
            # иначе профиль, заготовленный на чужой идентификатор, достался бы настоящему владельцу, когда
            # тот войдёт через Apple. Запрос выполняется от устройства — как у входа без Apple.
            log.info("account: Apple ID не подтверждён для устройства — идентификатор не принят")
            apple_id = None

    if eios_login:
        already_linked = owner and owner.get("eiosLogin") == eios_login
        verified = sessions_service.eios_verified_institution(device, eios_login) if authenticated_device == device else ""
        if not already_linked and not verified:
            return _refuse_identity(status_code=403, detail=EIOS_PROOF_REQUIRED)
        eios_login = users_service.eios_identity(eios_login, verified or users_service.eios_institution(owner or {}))

    identity = {
        "device_id": device or None,
        "tg_user_id": payload.telegram_id,
        "tg_username": norm_text(payload.telegram_username),
        "vk_user_id": payload.vk_id,
        "apple_user_id": apple_id,
        "eios_login": eios_login,
    }
    if not any(identity.get(key) for key in ("device_id", "tg_user_id", "vk_user_id", "apple_user_id", "eios_login")):
        return _refuse_identity(status_code=400, detail="no identity provided")
    return identity


@app.post("/api/account/sync")
def account_sync(payload: AccountSyncPayload, request: Request) -> dict[str, Any]:
    identity = _identity(payload, request)
    profile = {
        "firstName": payload.first_name,
        "lastName": payload.last_name,
        "email": payload.email,
        "group": payload.group,
        "eiosPassword": payload.eios_password,
        "forgetEiosPassword": payload.forget_eios_password,
    }
    result = users_service.sync(identity, profile)
    if not result.get("id"):
        # AUTH2-01: сбой записи — это 5xx, а не 200 с ошибкой в теле. Иначе приложение
        # считает профиль сохранённым, и имя, группа и пароль ЭИОС молча теряются.
        log.warning("account.sync: профиль не сохранён: %s", result.get("error") or "неизвестно")
        raise HTTPException(status_code=503, detail="Не удалось сохранить профиль: база данных временно "
                                                    "недоступна. Попробуйте ещё раз чуть позже.")
    if payload.group and payload.institution and result.get("id"):
        profile_sync.set_institution(result["id"], payload.institution)
    result = _account(result)
    # Диагностика без значения: раньше было невозможно понять, дошёл ли пароль
    # с телефона или клиент прислал пустую строку.
    log.info(
        "account.sync: устройство=%s пароль_прислан=%s забыть=%s логин_ЭИОС=%s",
        (identity.get("device_id") or "")[:8],
        bool(payload.eios_password),
        payload.forget_eios_password,
        bool(result.get("eiosLogin")),
    )
    audit_service.record("account.sync", device_id=identity.get("device_id"),
                         details={"provider": "telegram" if identity.get("tg_user_id") else
                                  "vk" if identity.get("vk_user_id") else
                                  "apple" if identity.get("apple_user_id") else "eios"})
    return result


def _account(found: dict[str, Any]) -> dict[str, Any]:
    """Профиль и то, что лежит рядом: вуз, настройки и фото (одни на приложение и мини-аппы),
    признак «почту можно привязать кодом из письма»."""
    return {**found, **profile_sync.public(found.get("id", "")), "emailBinding": email_bind.enabled()}


EIOS_PROOF_REQUIRED = "Подтвердите вход в ЭИОС на этом устройстве"


def _own_identity(payload: AccountIdentity, request: Request) -> dict[str, Any]:
    """Идентификаторы своего профиля: чтение, привязка почты, удаление данных.

    Приложение, вошедшее через ЭИОС, называет логин в каждом запросе профиля, и сервер принимает его,
    только если логин уже связан с устройством или проверен за последние 15 минут. Если отправка логина
    в профиль когда-то не удалась, каждый такой запрос отвечал 403: профиль не открывался, почту нельзя
    было привязать, данные — удалить. Когда у устройства уже есть свой профиль, работаем с ним: названный
    логин в поиск не участвует, а чужой профиль по логину не откроется. Устройству без профиля
    логин по-прежнему нужно подтвердить."""
    try:
        return _identity(payload, request)
    except HTTPException as error:
        if error.detail != EIOS_PROOF_REQUIRED:
            raise
        device = request.scope.get("timora_device")
        if not device or not users_service.profile({"device_id": device}):
            raise
        log.info("account: логин ЭИОС не подтверждён — запрос выполнен для профиля устройства")
        return {"device_id": device}


@app.post("/api/account/me")
def account_me(payload: AccountIdentity, request: Request) -> dict[str, Any]:
    identity = _own_identity(payload, request)
    found = users_service.profile(identity)
    if not found:
        raise HTTPException(status_code=404, detail="profile not found")
    return _account(found)


class EmailCodePayload(AccountIdentity):
    # Адрес проверяет email_bind и отвечает по-человечески; поле Email превратило бы опечатку в пустую строку.
    email: str = Field(min_length=3, max_length=254)
    code: str = Field("", max_length=12)


def _email_error(error: email_bind.EmailError) -> HTTPException:
    headers = {"Retry-After": str(error.retry_after)} if error.retry_after else None
    return HTTPException(status_code=error.status, detail=str(error), headers=headers)


@app.post("/api/account/email/start")
def account_email_start(payload: EmailCodePayload, request: Request) -> dict[str, Any]:
    """Привязка почты: выслать код из письма на адрес (email_bind.py). Подтверждение — /email/confirm."""
    identity = _own_identity(payload, request)
    found = users_service.profile(identity)
    if not found:
        raise HTTPException(status_code=404, detail="profile not found")
    try:
        return email_bind.start(found["id"], payload.email)
    except email_bind.EmailError as error:
        raise _email_error(error)


@app.post("/api/account/email/confirm")
def account_email_confirm(payload: EmailCodePayload, request: Request) -> dict[str, Any]:
    """Привязка почты: код верный — адрес сохраняется в профиль как подтверждённый, вернём профиль целиком."""
    identity = _own_identity(payload, request)
    found = users_service.profile(identity)
    if not found:
        raise HTTPException(status_code=404, detail="profile not found")
    try:
        email_bind.confirm(found["id"], payload.email, payload.code)
    except email_bind.EmailError as error:
        raise _email_error(error)
    return _account(users_service.profile(identity) or found)


class EmailSignInPayload(DevicePayload):
    email: str = Field(min_length=3, max_length=254)
    code: str = Field("", max_length=12)


@app.post("/api/auth/email/start")
def auth_email_start(payload: EmailSignInPayload, request: Request) -> dict[str, Any]:
    device = _require_device(request, payload.device_id)
    try:
        return email_bind.start_signin(device, payload.email)
    except email_bind.EmailError as error:
        raise _email_error(error)


@app.post("/api/auth/email/confirm")
def auth_email_confirm(payload: EmailSignInPayload, request: Request) -> dict[str, Any]:
    device = _require_device(request, payload.device_id)
    try:
        user_id = email_bind.confirm_signin(device, payload.email, payload.code)
    except email_bind.EmailError as error:
        raise _email_error(error)
    profile = users_service.profile_by_id(user_id)
    if not profile:
        raise HTTPException(status_code=503, detail="Профиль пока недоступен. Попробуйте ещё раз.")
    audit_service.record("account.oauth", device_id=device, details={"provider": "email"})
    return _account(profile)


class ConsentPayload(BaseModel):
    device_id: Short
    version: str = Field("", max_length=16)
    documents: list[Short] = Field(default_factory=list, max_length=8)


@app.post("/api/account/consent")
def account_consent(payload: ConsentPayload, request: Request) -> dict[str, Any]:
    """Человек принял правила, политику конфиденциальности и согласие на обработку данных — запись на АККАУНТ.

    Ответ профиля (`consent`) потом приходит на любом устройстве и при входе любым способом: вышел из всех привязанных
    аккаунтов и вошёл снова в тот, где согласия уже есть, — приложение их заново не спрашивает.
    """
    device = _require_device(request, payload.device_id)
    found = users_service.profile({"device_id": device})
    if not found:
        raise HTTPException(status_code=404, detail="profile not found")
    try:
        consent = profile_sync.record_consent(found["id"], payload.version, payload.documents)
    except profile_sync.SyncError as error:
        raise HTTPException(status_code=422, detail=str(error))
    audit_service.record("account.consent", device_id=device, details={"version": consent["version"]})
    return {"consent": consent}


@app.post("/api/account/forget")
def account_forget(payload: AccountIdentity, request: Request) -> dict[str, Any]:
    identity = _own_identity(payload, request)
    result = users_service.forget(identity)
    # Сессии устройства тоже закрываем: «удалить аккаунт» должно значить именно это.
    if identity.get("device_id"):
        sessions_service.revoke_device(identity["device_id"])
        telegram_link_service.unlink(identity["device_id"])
        vk_link_service.unlink(identity["device_id"])
    audit_service.record("account.forget", device_id=identity.get("device_id"), details=result)
    return result


@app.on_event("startup")
async def startup_users() -> None:
    users_service.configure(DB_PATH)
    social_auth.configure(DB_PATH)
    developer_api.configure(DB_PATH)


# ── Вход через Google, Яндекс ID и Apple (social_auth.py) ──────────────────

def _account_payload(device_id: str) -> Optional[dict[str, Any]]:
    """Профиль устройства целиком — как /api/account/me: имя, вуз, группа, подключения, настройки и фото.

    Отдаём его прямо в ответе на вход, чтобы приложение сразу открыло расписание, а не ходило за ним ещё раз.
    """
    found = users_service.profile({"device_id": device_id}) if device_id else None
    return {**found, **profile_sync.public(found["id"])} if found else None


def _auth_error(failure: social_auth.AuthFailed) -> HTTPException:
    return HTTPException(status_code=failure.status, detail=str(failure))


class OAuthStartPayload(BaseModel):
    device_id: Short
    provider: str = Field("", max_length=16)
    purpose: str = Field("signin", max_length=8)


@app.post("/api/oauth/start")
def oauth_start(payload: OAuthStartPayload, request: Request) -> dict[str, Any]:
    device = _require_device(request, payload.device_id)
    try:
        return social_auth.start(device, payload.provider.strip().lower(), payload.purpose.strip().lower())
    except social_auth.AuthFailed as failure:
        raise _auth_error(failure)


_OAUTH_EXPIRED_PAGE = """<!doctype html><html lang="ru"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Timora</title>
<style>body{font:16px/1.45 -apple-system,system-ui,sans-serif;margin:0;display:flex;min-height:100vh;
align-items:center;justify-content:center;background:#f6f6f7;color:#141414}main{max-width:340px;padding:24px;
text-align:center}@media(prefers-color-scheme:dark){body{background:#0f0f11;color:#f2f2f4}}</style></head>
<body><main><h1 style="font-size:20px">Вход устарел</h1><p>Вернитесь в Timora и нажмите кнопку входа ещё раз.</p>
</main></body></html>"""


@app.get("/api/oauth/{provider}/callback")
async def oauth_callback(provider: str, code: str = "", state: str = "", error: str = ""):
    """Браузер возвращается от Google или Яндекса. Код меняем на профиль и отправляем человека в приложение."""
    target = await social_auth.callback(provider, code[:2048], state[:128], error[:64])
    if not target:
        return HTMLResponse(_OAUTH_EXPIRED_PAGE, status_code=400)
    return RedirectResponse(target, status_code=302)


class OAuthFinishPayload(BaseModel):
    device_id: Short
    state: str = Field(..., max_length=128)
    code: str = Field("", max_length=128)


@app.post("/api/oauth/finish")
def oauth_finish(payload: OAuthFinishPayload, request: Request) -> dict[str, Any]:
    device = _require_device(request, payload.device_id)
    try:
        result = social_auth.finish(device, payload.state.strip(), payload.code.strip())
    except social_auth.AuthFailed as failure:
        raise _auth_error(failure)
    audit_service.record("account.oauth", device_id=device, details={"provider": result["provider"]})
    return {**result, "profile": _account_payload(device)}


class AppleAuthPayload(BaseModel):
    device_id: Short
    identity_token: str = Field(..., max_length=8192)
    nonce: str = Field("", max_length=256)
    first_name: PersonName = ""
    last_name: PersonName = ""
    email: Email = ""
    purpose: str = Field("signin", max_length=8)


@app.post("/api/auth/apple")
async def auth_apple(payload: AppleAuthPayload, request: Request) -> dict[str, Any]:
    """Вход через Apple с проверкой подписи: после неё Apple ID открывает свой профиль на любом устройстве."""
    device = _require_device(request, payload.device_id)
    try:
        claims = await social_auth.verify_apple(payload.identity_token, payload.nonce)
        # Имя Apple отдаёт только приложению и только при первом входе — оно приходит от клиента.
        identity = {"subject": claims["subject"], "firstName": payload.first_name, "lastName": payload.last_name,
                    "email": payload.email or claims.get("email", "")}
        purpose = payload.purpose if payload.purpose in social_auth.PURPOSES else "signin"
        result = await asyncio.to_thread(social_auth.link, device, "apple", identity, purpose)
    except social_auth.AuthFailed as failure:
        raise _auth_error(failure)
    await asyncio.to_thread(audit_service.record, "account.oauth", device_id=device, details={"provider": "apple"})
    return {**result, "profile": await asyncio.to_thread(_account_payload, device)}


class UnlinkPayload(BaseModel):
    device_id: Short
    provider: str = Field("", max_length=16)


@app.post("/api/account/unlink")
def account_unlink(payload: UnlinkPayload, request: Request) -> dict[str, Any]:
    """Отключает Google, Яндекс или Apple от профиля. Вход на этом устройстве остаётся."""
    device = _require_device(request, payload.device_id)
    provider = payload.provider.strip().lower()
    if provider not in social_auth.COLUMNS:
        raise HTTPException(status_code=400, detail="unknown provider")
    removed = social_auth.unlink(device, provider)
    audit_service.record("account.unlink", device_id=device, details={"provider": provider, "removed": removed})
    return {"ok": True, "removed": removed, "profile": _account_payload(device)}


@app.get("/api/auth/providers")
def auth_providers() -> dict[str, Any]:
    """Какие способы входа сервер уже умеет: у ненастроенных приложение объяснит, почему вход недоступен."""
    return social_auth.status()


# ── Сессии устройств, экспорт и удаление данных ─────────────────────────────

class SessionStartPayload(BaseModel):
    device_id: Short
    platform: Short = ""


@app.post("/api/session/start")
def session_start(payload: SessionStartPayload, request: Request) -> dict[str, Any]:
    """Выдаёт устройству собственный токен вместо общего ключа."""
    device_id = _device_id(payload.device_id)
    auth = request.headers.get("authorization", "")
    previous = auth[7:].strip() if auth[:7].lower() == "bearer " else ""
    known = bool(users_service.profile({"device_id": device_id}) or
                 telegram_link_service._fetch("device_id", device_id) or
                 vk_link_service._fetch("device_id", device_id))
    try:
        token = sessions_service.issue(device_id, norm_text(payload.platform)[:32], previous, known)
    except sessions_service.SessionProofRequired:
        raise HTTPException(status_code=403, detail="session proof required")
    if not token:
        raise HTTPException(status_code=503, detail="sessions are unavailable")
    audit_service.record("session.start", device_id=device_id, details={"platform": payload.platform})
    return token


@app.post("/api/session/revoke")
def session_revoke(request: Request, payload: DevicePayload) -> dict[str, Any]:
    """Отзывает сессии — только свои.

    Идентификатор устройства не секрет, поэтому доверяем не телу запроса, а токену:
    иначе, зная чужой device_id, можно было бы выкинуть человека из приложения.
    """
    authenticated = request.scope.get("timora_device")
    if not authenticated:
        raise HTTPException(status_code=401, detail="session token required")
    requested = _device_id(payload.device_id) if payload.device_id else authenticated
    if requested != authenticated:
        raise HTTPException(status_code=403, detail="can revoke only own sessions")

    # AUTH2-02: выход по своему токену оставляет «надгробие» revoked=2 — токен больше не работает,
    # но устройство сможет начать новую сессию, предъявив его как proof. Дистанционный отзыв
    # (sessions.revoke_device без by_owner) заканчивает токен навсегда.
    revoked = sessions_service.revoke_device(authenticated, by_owner=True)
    audit_service.record("session.revoke", device_id=authenticated, details={"revoked": revoked})
    return {"ok": True, "revoked": revoked}


@app.post("/api/account/export")
def account_export(payload: AccountIdentity, request: Request) -> dict[str, Any]:
    """Выгружает всё, что сервер знает о студенте — по запросу самого студента."""
    identity = _own_identity(payload, request)
    profile = users_service.profile(identity)
    if not profile:
        raise HTTPException(status_code=404, detail="profile not found")
    audit_service.record("account.export", device_id=identity.get("device_id"))
    return {
        "profile": profile,
        "consent": profile_sync.public(profile["id"])["consent"],      # какие документы и когда приняты
        "telegram": telegram_link_service.export_for(identity.get("device_id"), identity.get("tg_user_id")),
        "vk": vk_link_service.export_for(identity.get("device_id"), identity.get("vk_user_id")),
        "exportedAt": now_text(),
        "note": "Пароль ЭИОС в выгрузку не входит: он хранится зашифрованным и не выдаётся.",
    }


# ── Открытое API для сторонних приложений (developer_api.py, docs/open-api.md) ──
#
# Общедоступное (вузы, группы, расписание, экзамены) — по одному токену разработчика. Личное (профиль, своё
# расписание, оценки, дедлайны, справки) — только с согласия студента («Войти через Timora») и только чтение.

V1_SCHEDULE_DAYS = 31


# ── Сайт mytimora.ru (python_backend/site) ──────────────────────────────────
# Страницы сайта отдаёт Caddy с диска. Здесь — только опрос, статистика с согласия посетителя и ссылки.

async def _site_json(request: Request) -> Any:
    origin = request.headers.get("origin")
    if (origin and origin not in website.SITE_ORIGINS
            and not (origin == f"{request.url.scheme}://{request.url.netloc}"
                     and request.url.hostname in ("127.0.0.1", "localhost"))):
        raise HTTPException(status_code=403, detail="Источник запроса не разрешён")
    if request.headers.get("content-type", "").split(";", 1)[0].strip().lower() != "application/json":
        raise HTTPException(status_code=415, detail="Ожидается JSON")
    body = bytearray()
    async for chunk in request.stream():
        if len(body) + len(chunk) > website.MAX_JSON_BYTES:
            raise HTTPException(status_code=413, detail="Ответ слишком большой")
        body.extend(chunk)
    try:
        return json.loads(body)
    except (ValueError, RecursionError):
        raise HTTPException(status_code=400, detail="Неверный формат ответа") from None


@app.post("/api/site/survey")
async def site_survey(request: Request) -> dict[str, Any]:
    payload = await _site_json(request)
    try:
        return await website.submit(payload)
    except website.SurveyError as error:
        raise HTTPException(status_code=422, detail=str(error))


@app.post("/api/site/view")
async def site_view(request: Request) -> dict[str, Any]:
    payload = await _site_json(request)
    if request.cookies.get("timora_consent") not in ("v1.f0.s1", "v1.f1.s1"):
        return {"ok": False}
    page = payload.get("page") if isinstance(payload, dict) else None
    return {"ok": await asyncio.to_thread(website.record_view, page)}


@app.get("/api/site/links")
async def site_links() -> dict[str, str]:
    return website.links()


@app.get("/developers", response_class=HTMLResponse, include_in_schema=False)
@app.get("/developers.html", response_class=HTMLResponse, include_in_schema=False)
async def developers_page() -> HTMLResponse:
    """Условия и справочник открытого API — из developer_docs.md."""
    return HTMLResponse(await asyncio.to_thread(developer_docs.page),
                        headers={"Cache-Control": "public, max-age=600"})


def _v1_grant(request: Request, scope: str) -> dict[str, Any]:
    grant = request.scope.get("timora_grant")
    if not grant:
        raise HTTPException(status_code=401, detail="Нужен токен студента: заголовок X-Timora-User: tmu_… "
                                                    "(его выдаёт «Войти через Timora»)")
    if scope not in grant["scopes"]:
        raise HTTPException(status_code=403, detail=f"Студент не дал доступ к разделу «{scope}»")
    return grant


def _v1_profile(grant: dict[str, Any], secrets: bool = False) -> dict[str, Any]:
    found = users_service.profile_by_id(grant["userId"], include_secrets=secrets)
    if not found:
        raise HTTPException(status_code=410, detail="Аккаунт студента удалён")
    return {**found, "institution": profile_sync.public(found["id"]).get("institution", "")}


def _v1_eios(grant: dict[str, Any]) -> tuple[str, str, str]:
    """Пароль ЭИОС, который студент сам разрешил хранить в Timora. Наружу он не уходит никогда."""
    found = _v1_profile(grant, secrets=True)
    institution = _academic_institution(found, found["institution"])
    _require_saved_eios_institution(found, institution)
    if not found.get("eiosLogin") or not found.get("eiosPassword"):
        raise HTTPException(status_code=409, detail="Студент не подключил ЭИОС в Timora или не разрешил хранить "
                                                    "пароль на сервере")
    return found["eiosLogin"], found["eiosPassword"], institution


def _v1_range(start_raw: str, end_raw: str, institution: str = "") -> tuple[date, date]:
    start = parse_payload_date(start_raw, institutions.institution_today(institution))
    end = parse_payload_date(end_raw, start + timedelta(days=6))
    if end < start:
        start, end = end, start
    if (end - start).days >= V1_SCHEDULE_DAYS:
        raise HTTPException(status_code=400, detail=f"Не больше {V1_SCHEDULE_DAYS} дней за запрос")
    return start, end


@app.get("/api/v1/institutions")
async def v1_institutions() -> dict[str, Any]:
    return {"items": institutions.public_list()}


@app.get("/api/v1/groups")
async def v1_groups(institution: str = Query(..., max_length=40)) -> dict[str, Any]:
    _require_institution(institution)
    return {"items": (await groups(institution))["groups"]}


@app.get("/api/v1/schedule")
async def v1_schedule(institution: str = Query(..., max_length=40), group: str = Query(..., max_length=60),
                      start: str = Query("", alias="from", max_length=10),
                      end: str = Query("", alias="to", max_length=10)) -> dict[str, Any]:
    first, last = _v1_range(start, end, institution)
    return await schedule_days(institution, group, first, last, max_days=V1_SCHEDULE_DAYS)


@app.get("/api/v1/teachers")
async def v1_teachers(institution: str = Query(..., max_length=40)) -> dict[str, Any]:
    _require_institution(institution)
    return {"items": (await teachers(institution))["teachers"]}


@app.get("/api/v1/exams")
async def v1_exams(institution: str = Query(..., max_length=40),
                   group: str = Query(..., max_length=60)) -> dict[str, Any]:
    _require_institution(institution)
    return {"items": (await exams(GroupPayload(group=group, institution=institution)))["exams"]}


class V1ConnectStart(BaseModel):
    scopes: list[str] = Field(default_factory=list, max_length=10)


class V1ConnectPoll(BaseModel):
    deviceCode: str = Field(max_length=100)


def _connect_links(code: str) -> dict[str, str]:
    """Где студент может подтвердить код — везде, где он входит в Timora."""
    bot = telegram_link_service.cached_bot_username()
    vk = vk_link_service.mini_app_url()
    plain = code.replace("-", "")
    links = {"app": f"timora://connect?code={code}"}
    if bot:
        links["telegram"] = f"https://t.me/{bot}?start=connect_{plain}"
    if vk:
        links["vk"] = f"{vk}#connect={code}"
    return links


@app.post("/api/v1/connect/start")
async def v1_connect_start(payload: V1ConnectStart, request: Request) -> dict[str, Any]:
    try:
        started = await asyncio.to_thread(developer_api.connect_start, request.scope["timora_dev"], payload.scopes)
    except developer_api.DeveloperError as error:
        raise HTTPException(status_code=400, detail=str(error))
    return {**started, "links": _connect_links(started["userCode"])}


@app.post("/api/v1/connect/poll")
async def v1_connect_poll(payload: V1ConnectPoll, request: Request) -> dict[str, Any]:
    try:
        return await asyncio.to_thread(developer_api.connect_poll, request.scope["timora_dev"], payload.deviceCode)
    except developer_api.DeveloperError as error:
        raise HTTPException(status_code=400, detail=str(error))


@app.get("/api/v1/me")
async def v1_me(request: Request) -> dict[str, Any]:
    grant = _v1_grant(request, "profile")
    found = await asyncio.to_thread(_v1_profile, grant)
    methods = [name for name, linked in (
        ("eios", found.get("eiosLogin")), ("telegram", found.get("telegramId")), ("vk", found.get("vkId")),
        ("apple", found.get("appleId")), ("google", found.get("googleConnected")),
        ("yandex", found.get("yandexConnected"))) if linked]
    return {"id": developer_api.app_user_id(request.scope["timora_dev"]["id"], grant["userId"]),
            "firstName": found["firstName"], "lastName": found["lastName"], "group": found["group"],
            "institution": found["institution"], "signInMethods": methods, "scopes": grant["scopes"]}


@app.get("/api/v1/me/schedule")
async def v1_me_schedule(request: Request, start: str = Query("", alias="from", max_length=10),
                         end: str = Query("", alias="to", max_length=10)) -> dict[str, Any]:
    grant = _v1_grant(request, "schedule")
    found = await asyncio.to_thread(_v1_profile, grant)
    if not found["group"]:
        raise HTTPException(status_code=409, detail="Студент не выбрал группу в Timora")
    first, last = _v1_range(start, end, found["institution"])
    days = await schedule_days(found["institution"] or institutions.DEFAULT_INSTITUTION, found["group"], first, last,
                               max_days=V1_SCHEDULE_DAYS)
    return {"institution": found["institution"] or institutions.DEFAULT_INSTITUTION, "group": found["group"], **days}


@app.get("/api/v1/me/grades")
async def v1_me_grades(request: Request) -> dict[str, Any]:
    login, password, institution = await asyncio.to_thread(_v1_eios, _v1_grant(request, "grades"))
    kwargs = {"institution": institution} if institution != institutions.DEFAULT_INSTITUTION else {}
    found = await fetch_grades(login, password, **kwargs)
    return {"items": [{"discipline": g.discipline, "controlType": g.controlType, "value": g.value,
                       "teacher": g.teacher, "semester": g.sourceTitle} for g in found["grades"]]}


@app.get("/api/v1/me/deadlines")
async def v1_me_deadlines(request: Request) -> dict[str, Any]:
    login, password, institution = await asyncio.to_thread(_v1_eios, _v1_grant(request, "deadlines"))
    if institution != institutions.DEFAULT_INSTITUTION:
        raise HTTPException(status_code=404, detail="Задания курсов для этого вуза пока не подключены")
    try:
        found = await eios_moodle.deadlines(login, password)
    except eios_moodle.MoodleError as error:
        raise _moodle_http_error(error)
    return {"items": [DeadlineTask(**item) for item in found["items"]], "updated": found["updated"],
            "partial": found["partial"]}


@app.get("/api/v1/me/certificates")
async def v1_me_certificates(request: Request) -> dict[str, Any]:
    grant = _v1_grant(request, "certificates")
    login, password, institution = await asyncio.to_thread(_v1_eios, grant)
    return {"items": await certificate_orders(login, password, institution=institution)}


@app.post("/api/v1/me/disconnect")
async def v1_me_disconnect(request: Request) -> dict[str, Any]:
    """Выход из стороннего приложения: его доступ к аккаунту студента гаснет."""
    grant = request.scope.get("timora_grant")
    if not grant:
        raise HTTPException(status_code=401, detail="Нужен токен студента: заголовок X-Timora-User")
    return {"ok": await asyncio.to_thread(developer_api.disconnect, grant["id"])}


# Экран согласия в приложении Timora (iOS, Android): студент вошёл любым способом — ЭИОС, Apple, Google,
# Яндекс ID, Telegram или ВКонтакте — и подтверждает код стороннего приложения.

class ConnectCodePayload(BaseModel):
    code: str = Field(max_length=20)
    allow: bool = False


class ConnectionPayload(BaseModel):
    id: str = Field(max_length=20)


def _device_account(request: Request) -> dict[str, Any]:
    device = request.scope.get("timora_device")
    if not device:
        raise HTTPException(status_code=401, detail="session token required")
    found = users_service.profile({"device_id": device})
    if not found:
        raise HTTPException(status_code=403, detail="Войдите в Timora, чтобы подключать приложения")
    return found


@app.post("/api/account/connect/info")
async def account_connect_info(payload: ConnectCodePayload, request: Request) -> dict[str, Any]:
    await asyncio.to_thread(_device_account, request)
    info = await asyncio.to_thread(developer_api.connect_info, payload.code)
    if not info:
        raise HTTPException(status_code=404, detail="Код не найден или уже истёк — попросите приложение показать новый")
    return info


@app.post("/api/account/connect/decide")
async def account_connect_decide(payload: ConnectCodePayload, request: Request) -> dict[str, Any]:
    account = await asyncio.to_thread(_device_account, request)
    try:
        result = await asyncio.to_thread(developer_api.connect_decide, payload.code, account["id"], payload.allow)
    except developer_api.DeveloperError as error:
        raise HTTPException(status_code=400, detail=str(error))
    await asyncio.to_thread(audit_service.record, "developer.connect", device_id=request.scope.get("timora_device"),
                            details={"allowed": result["allowed"]})
    return result


@app.post("/api/account/connections")
async def account_connections(request: Request) -> dict[str, Any]:
    account = await asyncio.to_thread(_device_account, request)
    return {"items": await asyncio.to_thread(developer_api.connections, account["id"])}


@app.post("/api/account/connections/revoke")
async def account_connections_revoke(payload: ConnectionPayload, request: Request) -> dict[str, Any]:
    account = await asyncio.to_thread(_device_account, request)
    ok = await asyncio.to_thread(developer_api.disconnect, payload.id, account["id"])
    return {"ok": ok, "items": await asyncio.to_thread(developer_api.connections, account["id"])}


@app.on_event("startup")
async def startup_sessions() -> None:
    sessions_service.configure(DB_PATH)
    audit_service.configure(DB_PATH)
    sessions_service.cleanup()


# Keep this outermost: Mini App authentication parses JSON in the HTTP guard.
app.add_middleware(RequestSizeLimitMiddleware)


@app.on_event("startup")
async def startup_encrypt_pii() -> None:
    """Последним: все таблицы уже созданы. Шифрует ПДн, оставшиеся от старых версий."""
    if DB_PATH:
        await asyncio.to_thread(sqlite_db.encrypt_existing, DB_PATH)
