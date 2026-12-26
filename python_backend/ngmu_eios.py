"""ЭИОС НГМУ (cdo.ngmu.ru, Moodle): вход через ССО вуза и оценки из сессии студента.

Мобильный ключ Moodle (login/token.php) вуз больше не выдаёт: даже верные учётные
данные он отклоняет («invalidlogin»), поэтому прежний вход не работал вовсе. Входим
так же, как браузер студента: cdo.ngmu.ru отсылает на общий портал входа вуза
(auth2.ngmu.ru, LemonLDAP::NG) — те же учётные данные, что и для кабинета ngmu.ru
(ngmu_certificates.py), — портал возвращает в Moodle с билетом CAS, и у студента
заводится обычная сессия сайта.

Дальше только читаем страницы этой сессии (GET): единственный POST — сама форма
входа ССО. Мобильные веб-службы вуз отключил, а AJAX-точка сайта принимает только
POST, поэтому журнал оценок читается из «Отчёта по пользователю»
(/grade/report/user/index.php?id=<курс>) — по странице на курс; строки те же, что
давал прежний API (см. _grade_cells).

Сессия (cookie) держится в памяти процесса по аккаунту — с истечением и без пароля:
вход и оценки одного студента не входят дважды. Сессия помечена отпечатком того
пароля, которым она получена: с другим паролем (его сменили или ввели неверно) она
не переиспользуется — вход выполняется заново и проверяет пароль по-настоящему.
Защита от подбора — общая (eios_client.login_blocked / note_login_failure /
note_login_success). Проверку «я не робот» не обходим: появилась — честно отказываем.

Эту же сессию использует раздел курсов приложения (ngmu_moodle.py).
"""
from __future__ import annotations

import asyncio
import hashlib
import hmac
import json
import logging
import re
import secrets
import time
from copy import deepcopy
from datetime import datetime, timedelta, timezone
from typing import Any, Awaitable, Callable
from urllib.parse import parse_qs, urljoin, urlsplit
from zoneinfo import ZoneInfo

import httpx
from bs4 import BeautifulSoup

from eios_client import login_blocked, note_login_failure, note_login_success
import users

log = logging.getLogger("native-api.ngmu-eios")

BASE = "https://cdo.ngmu.ru"
HOST = "cdo.ngmu.ru"
SSO_HOST = "auth2.ngmu.ru"
ENTRY = f"{BASE}/login/index.php"
TIMEOUT = httpx.Timeout(25, connect=15)
UA = ("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 "
      "(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1")
MAX_HOPS = 10
# Страницы журнала вуз отдаёт по одной-две секунды, а перед этим ещё вход через ССО.
GRADE_TIMEOUT = 75
GRADE_CONCURRENCY = 4
# Сессия Moodle живёт, пока студент активен (у вуза — 3 часа бездействия). Держим её в памяти
# не дольше двух и каждую страницу всё равно проверяем: сайт мог закрыть её раньше.
SESSION_TTL = 2 * 60 * 60
SESSION_LIMIT = 500
# Портал не любит одновременных подключений: новые соединения открываем по одному.
RAMP_DELAY, RAMP_STEPS = 0.35, 8
DEFAULT_TZ = "Asia/Novosibirsk"
_PROCESS_KEY = secrets.token_bytes(32)
TEMPORARY = "ЭИОС НГМУ временно недоступна"


class NgmuError(Exception):
    pass


class NgmuAuthError(NgmuError):
    pass


class NgmuTemporaryError(NgmuError):
    pass


class _SessionLost(Exception):
    """Сайт закрыл сессию и снова просит войти."""


def _plain(value: Any) -> str:
    return re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", str(value or ""))).strip()


def _text(node: Any) -> str:
    return re.sub(r"\s+", " ", node.get_text(" ", strip=True)) if node is not None else ""


def _soup(html: str) -> BeautifulSoup:
    return BeautifulSoup(html or "", "html.parser")


# ── ключи аккаунта (без логина и пароля) ────────────────────────────────────

def account_key(login: str) -> str:
    """Ключ аккаунта в памяти и в подписанных ссылках на файлы: HMAC логина ключом сервера
    (пока ключа нет — случайным ключом процесса). Сам логин в ключе не виден."""
    login = " ".join((login or "").strip().casefold().split())
    key = users.derived_key(b"ngmu-eios-account") or _PROCESS_KEY
    return "ngmu:" + hmac.new(key, login.encode("utf-8"), hashlib.sha256).hexdigest()[:40]


def _fingerprint(login: str, password: str) -> str:
    """Отпечаток пароля (HMAC с ключом сервера): по нему узнаём, тем ли паролем получена
    сессия. Сам пароль не хранится и из отпечатка не восстанавливается."""
    login = " ".join((login or "").strip().casefold().split())
    key = users.derived_key(b"ngmu-eios-session") or _PROCESS_KEY
    return hmac.new(key, f"{login}\x00{password}".encode("utf-8"), hashlib.sha256).hexdigest()


# ── HTTP ─────────────────────────────────────────────────────────────────────

def _new_client(cookies: httpx.Cookies | None = None) -> httpx.AsyncClient:
    """Клиент как у браузера студента: без системных прокси; cookie — если сессия уже есть."""
    return httpx.AsyncClient(
        timeout=TIMEOUT, follow_redirects=False, trust_env=False, cookies=cookies,
        headers={"User-Agent": UA, "Accept-Language": "ru-RU,ru;q=0.9",
                 "Accept": "text/html,application/xhtml+xml,*/*;q=0.8"})


def _checked(url: str) -> str:
    """Идём только по адресам Moodle и портала ССО вуза — с cookie студента дальше не ходим."""
    try:
        parts = urlsplit(url)
        if parts.scheme == "https" and parts.hostname in {HOST, SSO_HOST} \
                and parts.username is None and parts.password is None and parts.port in (None, 443):
            return url
    except ValueError:
        pass
    raise NgmuError("ЭИОС НГМУ вернула неожиданный адрес")


def _at_home(url: str) -> bool:
    """Moodle отсылает на главную (3 МБ): после входа сам переход — вход состоялся,
    а в остальных случаях значит, что запрошенной страницы студенту не показали.
    «/?testsession=<id>» после входа — та же главная: id студента читаем из адреса,
    а саму страницу не грузим."""
    parts = urlsplit(url)
    if parts.hostname != HOST or parts.path not in ("", "/"):
        return False
    return not parts.query or set(parse_qs(parts.query)) == {"testsession"}


async def _walk(session: dict[str, Any] | None, client: httpx.AsyncClient, url: str, *,
                data: dict[str, str] | None = None) -> httpx.Response:
    """Переходы, как в браузере: после формы (302/303) уже GET. Перенаправления проходит сами:
    после входа цепочка ведёт через портал ССО назад в Moodle. До главной не доходит."""
    for _ in range(MAX_HOPS):
        response = await client.get(url) if data is None else await client.post(url, data=data)
        location = response.headers.get("location") or ""
        if not response.is_redirect or not location or (data is not None and response.status_code in (307, 308)):
            _keep_cookies(session, client)
            return response
        target = urljoin(str(response.url), location)
        if _at_home(target):
            _keep_cookies(session, client)
            return response
        url, data = _checked(target), None
    raise NgmuError("ЭИОС НГМУ не завершила переход")


def _keep_cookies(session: dict[str, Any] | None, client: httpx.AsyncClient) -> None:
    """Cookie сессии — назад в кэш: сайт мог обновить их или по «тихому» входу завести заново."""
    if session is None:
        return
    cookies = httpx.Cookies()
    cookies.update(client.cookies)
    session["cookies"] = cookies


_SSO_FORM_RE = re.compile(r"""id\s*=\s*["']?lform["'\s>]""")
_MOODLE_FORM_RE = re.compile(r"""id\s*=\s*["']?login["'\s>]""")


def _login_form(html: str) -> Any:
    """Форма входа ССО вуза (id=lform, поля user и password) — или None, если её на странице нет."""
    if not _SSO_FORM_RE.search(html or ""):
        return None
    form = _soup(html).find("form", id="lform")
    if form is None or not form.find("input", attrs={"name": "user"}) \
            or not form.find("input", attrs={"type": "password"}):
        return None
    return form


def _moodle_login(html: str) -> bool:
    """Собственная форма входа Moodle (id=login): студент не вошёл."""
    if not _MOODLE_FORM_RE.search(html or ""):
        return False
    form = _soup(html).find("form", id="login")
    return form is not None and form.find("input", attrs={"type": "password"}) is not None


def _is_login(response: httpx.Response) -> bool:
    parts = urlsplit(str(response.url))
    return parts.hostname == SSO_HOST or parts.path.startswith("/login/") \
        or _login_form(response.text) is not None or _moodle_login(response.text)


def _captcha(html: str) -> bool:
    return bool(_soup(html).select(
        "iframe[src*='recaptcha'], iframe[src*='hcaptcha'], iframe[src*='turnstile'], "
        ".g-recaptcha, .h-captcha, .cf-turnstile, img[src*='captcha']"))


async def fetch(session: dict[str, Any], client: httpx.AsyncClient, path: str) -> httpx.Response:
    """GET страницы личной сессии. Нет связи или сбой сервера — один повтор (только чтение:
    вход и формы не повторяются). Страница со входом — _SessionLost; страница, которую сайт
    подменил другой, — ошибка, а не «пустые данные»."""
    url = urljoin(BASE + "/", path)
    for attempt in range(2):
        try:
            response = await _walk(session, client, url)
        except httpx.HTTPError as error:
            if attempt:
                raise NgmuTemporaryError(TEMPORARY) from error
            await asyncio.sleep(0.4)
            continue
        if _is_login(response):
            raise _SessionLost()
        if response.status_code in (403, 429) or response.status_code >= 500:
            if attempt:
                raise NgmuTemporaryError(TEMPORARY)
            await asyncio.sleep(0.4)
            continue
        if urlsplit(str(response.url)).path != urlsplit(url).path:
            # Сайт увёл на другую страницу. По пути сессия могла завестись заново — пробуем ещё раз.
            if attempt:
                raise NgmuError("ЭИОС НГМУ не открыла страницу")
            await asyncio.sleep(0.2)
            continue
        _absorb(session, response.text)
        return response
    raise NgmuTemporaryError(TEMPORARY)


async def stagger(index: int) -> None:
    """Запросы одного обхода запускаем не разом, а лесенкой: новое соединение открывается
    по одному, дальше они уже переиспользуются."""
    await asyncio.sleep(min(index, RAMP_STEPS) * RAMP_DELAY)


# ── настройки страницы (M.cfg): часовой пояс студента, срок сессии, id ───────

_CFG_RE = re.compile(r"M\.cfg\s*=\s*(\{.*?\});", re.S)
_CONTINENTS = {"азия": "Asia", "европа": "Europe", "америка": "America", "африка": "Africa",
               "австралия": "Australia", "антарктика": "Antarctica", "арктика": "Arctic",
               "атлантика": "Atlantic", "атлантический": "Atlantic", "тихий": "Pacific",
               "тихоокеанский": "Pacific", "индийский": "Indian"}
# Сайт переводит имена поясов на язык студента («Азия/Новосибирск»), а в базе поясов
# города записаны по-английски. Русские названия городов, которые встречаются в tzdata.
_CITIES = {
    "москва": "Moscow", "санкт-петербург": "Saint_Petersburg", "минск": "Minsk", "киев": "Kyiv",
    "новосибирск": "Novosibirsk", "екатеринбург": "Yekaterinburg", "красноярск": "Krasnoyarsk",
    "иркутск": "Irkutsk", "омск": "Omsk", "самара": "Samara", "казань": "Kazan",
    "калининград": "Kaliningrad", "волгоград": "Volgograd", "астрахань": "Astrakhan",
    "ульяновск": "Ulyanovsk", "саратов": "Saratov", "уфа": "Ufa", "пермь": "Perm",
    "оренбург": "Orenburg", "тюмень": "Tyumen", "чита": "Chita", "якутск": "Yakutsk",
    "магадан": "Magadan", "петропавловск-камчатский": "Kamchatka", "анадырь": "Anadyr",
    "хабаровск": "Khabarovsk", "южно-сахалинск": "Sakhalin", "благовещенск": "Blagoveshchensk",
    "кемерово": "Kemerovo", "барнаул": "Barnaul", "томск": "Tomsk", "новокузнецк": "Novokuznetsk",
    "курган": "Kurgan", "киров": "Kirov", "ижевск": "Izhevsk", "ваново": "Ivanovo",
    "кострома": "Kostroma", "рязань": "Ryazan", "смоленск": "Smolensk", "тула": "Tula",
    "тверь": "Tver", "ярославль": "Yaroslavl", "вологда": "Vologda", "архангельск": "Moscow",
    "воронеж": "Voronezh", "симферополь": "Simferopol", "севастополь": "Simferopol",
    "кишинев": "Chisinau", "таллин": "Tallinn", "рига": "Riga", "вильнюс": "Vilnius",
    "тбилиси": "Tbilisi", "ереван": "Yerevan", "баку": "Baku", "алматы": "Almaty",
    "астана": "Almaty", "ташкент": "Tashkent", "бишкек": "Bishkek", "душанбе": "Dushanbe",
    "ашхабад": "Ashgabat",
}
_OFFSET_RE = re.compile(r"^(?:UTC)?\s*([+-])(\d{1,2})(?::?(\d{2}))?$", re.I)


def _zone(name: Any) -> Any:
    """Имя пояса из M.cfg (сайт перевёл его на свой язык: «Азия/Новосибирск») → часовой пояс."""
    name = str(name or "").strip()
    if not name:
        return None
    if name.upper() == "UTC":
        return timezone.utc
    offset = _OFFSET_RE.match(name)
    if offset:
        minutes = int(offset.group(2)) * 60 + int(offset.group(3) or 0)
        return timezone((-1 if offset.group(1) == "-" else 1) * timedelta(minutes=minutes))
    if re.fullmatch(r"\d+(?:\.\d+)?", name):          # старые числовые зоны Moodle (часы)
        try:
            return timezone(timedelta(hours=float(name)))
        except (ValueError, OverflowError):
            return None
    parts = name.split("/", 1)
    latin = "/".join(
        _CONTINENTS.get(part.casefold().replace("ё", "е"), part) if index == 0
        else _CITIES.get(part.casefold().replace("ё", "е"), part)
        for index, part in enumerate(parts))
    for candidate in dict.fromkeys((latin, name)):
        try:
            return ZoneInfo(candidate)
        except Exception:
            continue
    return None


def timezone_of(session: dict[str, Any]) -> Any:
    """Пояс, в котором сайт показывает студенту даты; не узнали — пояс вуза (Новосибирск)."""
    zone = _zone(session.get("tz")) or _zone(DEFAULT_TZ)
    return zone if zone is not None else timezone(timedelta(hours=7))


def _absorb(session: dict[str, Any], html: str) -> None:
    """Из настроек страницы — то, что нужно для чтения данных: пояс дат и срок сессии."""
    match = _CFG_RE.search(html or "")
    if not match:
        return
    try:
        config = json.loads(match.group(1))
    except ValueError:
        return
    if not isinstance(config, dict):
        return
    if not session.get("tz") and config.get("usertimezone"):
        session["tz"] = config["usertimezone"]
    if str(config.get("userId") or "").isdigit():
        session["userid"] = int(config["userId"])
    if str(config.get("sessiontimeout") or "").isdigit():
        # Сайт сам говорит, сколько живёт сессия: не держим дольше (с запасом в 5 минут).
        session["ttl"] = max(60, min(int(config["sessiontimeout"]), SESSION_TTL) - 300)


_MONTHS: dict[str, int] = {}
for _number, _names in enumerate([
        ("января", "январь", "jan", "january"), ("февраля", "февраль", "feb", "february"),
        ("марта", "март", "mar", "march"), ("апреля", "апрель", "apr", "april"),
        ("мая", "май", "may"), ("июня", "июнь", "jun", "june"), ("июля", "июль", "jul", "july"),
        ("августа", "август", "aug", "august"), ("сентября", "сентябрь", "sep", "sept", "september"),
        ("октября", "октябрь", "oct", "october"), ("ноября", "ноябрь", "nov", "november"),
        ("декабря", "декабрь", "dec", "december")], start=1):
    for _name in _names:
        _MONTHS[_name] = _number
_DATE_RE = re.compile(r"(\d{1,2})\s+([A-Za-zА-Яа-яЁё]+)\.?\s+(\d{4})"
                      r"(?:\s*,?\s*(\d{1,2}):(\d{2})(?:\s*([APap])\.?[Mm]\.?)?)?")


def timestamp(text: str, zone: Any) -> int:
    """«понедельник, 28 сентября 2026, 00:00» в поясе студента → unix-время; не разобралось — 0."""
    match = _DATE_RE.search(text or "")
    if not match or zone is None:
        return 0
    day, month_name, year, hour, minute, meridiem = match.groups()
    month = _MONTHS.get(month_name.lower())
    if month is None:
        return 0
    hours = int(hour or 0) % 12 + (12 if meridiem.upper() == "P" else 0) if meridiem else int(hour or 0)
    try:
        moment = datetime(int(year), month, int(day), hours, int(minute or 0))
        return int(moment.replace(tzinfo=zone).timestamp())
    except ValueError:
        return 0


# ── сессия студента ─────────────────────────────────────────────────────────

_SESSIONS: dict[str, dict[str, Any]] = {}
_LOCKS: dict[str, asyncio.Lock] = {}


def _live(key: str, fingerprint: str | None = None) -> dict[str, Any] | None:
    """Сессия аккаунта, если она жива и получена тем же паролем. Для файлов пароля нет —
    там достаточно самой сессии: ссылку на файл подписывает сервер."""
    state = _SESSIONS.get(key)
    if state and state["expires"] > time.time() \
            and (fingerprint is None or hmac.compare_digest(state["print"], fingerprint)):
        return state
    return None


def live_session(owner: str) -> dict[str, Any] | None:
    return _live(owner)


def _prune() -> None:
    now = time.time()
    for key in [key for key, state in _SESSIONS.items() if state["expires"] <= now]:
        _SESSIONS.pop(key, None)
    while len(_SESSIONS) > SESSION_LIMIT:
        _SESSIONS.pop(min(_SESSIONS, key=lambda key: _SESSIONS[key]["expires"]), None)
    if len(_LOCKS) > 2000:
        for key in [key for key, held in _LOCKS.items() if not held.locked()]:
            _LOCKS.pop(key, None)


async def _login(login: str, password: str, fingerprint: str) -> dict[str, Any]:
    """Вход студента через ССО вуза. На выходе — сессия Moodle (cookie), не страница."""
    if login_blocked(login):
        # Подбор пароля через Timora не пропускаем: до вуза доходит не больше попыток, чем разрешено.
        raise NgmuAuthError("Слишком много неверных входов. Попробуйте позже.")
    captcha = ("Портал входа НГМУ просит проверку «я не робот». "
               "Войдите один раз на сайте cdo.ngmu.ru, потом повторите.")
    client = _new_client()
    try:
        page = await _walk(None, client, ENTRY)
        if page.status_code >= 500:
            raise NgmuTemporaryError("Портал входа НГМУ временно недоступен")
        form = _login_form(page.text)
        if form is None or urlsplit(str(page.url)).hostname != SSO_HOST:
            raise NgmuError("Портал входа НГМУ изменил форму авторизации")
        if _captcha(page.text):
            raise NgmuError(captcha)
        data = {str(field.get("name")): str(field.get("value") or "")
                for field in form.find_all("input", attrs={"type": "hidden"}) if field.get("name")}
        data["user"] = login
        data["password"] = password
        # Единственный POST в ЭИОС: форма входа туда же, откуда пришла.
        result = await _walk(None, client, str(page.url), data=data)
        if result.status_code >= 500:
            raise NgmuTemporaryError("Портал входа НГМУ временно недоступен")
        final = urlsplit(str(result.url))
        if final.hostname == SSO_HOST or _login_form(result.text) is not None:
            note_login_failure(login)
            raise NgmuAuthError("Неверный логин или пароль ЭИОС НГМУ")
        if _captcha(result.text):
            raise NgmuError(captcha)
        home = urljoin(str(result.url), result.headers.get("location") or "")
        # Вход состоялся, когда Moodle вернул нас с портала к себе: на главную он отсылает сам,
        # и мы не успели бы сделать это, если бы билет CAS не приняли.
        if final.hostname != HOST or (result.is_redirect and not _at_home(home)):
            raise NgmuError("ЭИОС НГМУ не разрешила вход")
        cookies = httpx.Cookies()
        cookies.update(client.cookies)
    except httpx.HTTPError as error:
        raise NgmuTemporaryError("Портал входа НГМУ временно недоступен") from error
    finally:
        await client.aclose()
    note_login_success(login)
    now = time.time()
    # testsession=<id> — так Moodle в адресе главной называет, под кем открылась сессия.
    userid = (parse_qs(urlsplit(home).query).get("testsession") or [""])[0]
    return {"cookies": cookies, "print": fingerprint, "ttl": SESSION_TTL, "tz": "", "userid": userid if userid.isdigit() else 0,
            "born": now, "expires": now + SESSION_TTL}


async def _enter(login: str, password: str, key: str, fingerprint: str) -> dict[str, Any]:
    """Вход по аккаунту — по очереди: одновременные проверка пароля и запрос оценок входят один раз."""
    lock = _LOCKS.setdefault(key, asyncio.Lock())
    async with lock:
        state = _live(key, fingerprint)
        if state is None:
            state = await _login(login, password, fingerprint)
            _SESSIONS[key] = state
            _prune()
    return state


async def open(login: str, password: str, work: Callable[[httpx.AsyncClient, dict[str, Any]], Awaitable[Any]]) -> Any:
    """work(client, session) в сессии студента. Сессия берётся из кэша; закрытую сайт
    сессию пробуем вернуть без пароля (портал умеет заводить её заново сам), не выйдет —
    один настоящий вход."""
    login = (login or "").strip()
    if not login or not password:
        raise NgmuAuthError("Введите логин и пароль ЭИОС НГМУ")
    key, fingerprint = account_key(login), _fingerprint(login, password)
    state, logins = _live(key, fingerprint), 0
    for attempt in range(3):
        if state is None:
            state = await _enter(login, password, key, fingerprint)
            logins += 1
        try:
            return await _visit(state, work)
        except _SessionLost:
            if logins:
                break                             # только что вошли — и снова «нет сессии»
            if attempt:                           # обновлённых cookie не хватило — кэш не годится
                if _SESSIONS.get(key) is state:
                    _SESSIONS.pop(key, None)
                state = None
    raise NgmuTemporaryError("ЭИОС НГМУ не удержала вход. Попробуйте ещё раз.")


async def _visit(state: dict[str, Any], work: Callable[[httpx.AsyncClient, dict[str, Any]], Awaitable[Any]]) -> Any:
    client = _new_client(state["cookies"])
    try:
        return await work(client, state)
    finally:
        try:
            await client.aclose()
        finally:
            _keep_cookies(state, client)
            state["expires"] = time.time() + state["ttl"]


# ── курсы студента («Мои курсы») ────────────────────────────────────────────

_COURSE_LINK_RE = re.compile(r"/course/view\.php\?id=(\d+)")


def courses(html: str) -> list[dict[str, Any]]:
    """Курсы со страницы «Мои курсы»: [{id, name, progress, image}] в порядке сайта.
    Карточки рисует скрипт, но те же курсы лежат в странице запасным списком."""
    soup = _soup(html)
    if soup.body is None or "myoverview" not in html:
        raise NgmuError("ЭИОС НГМУ не показала список курсов")
    found: dict[int, dict[str, Any]] = {}
    for link in soup.find_all("a", href=True):
        matched = _COURSE_LINK_RE.search(link["href"])
        if not matched:
            continue
        course_id = int(matched.group(1))
        name = _text(link)
        if not name and course_id in found:
            continue
        card = link.find_parent(["li", "div"])
        progress_text = _text(card.select_one(".progress-text")) if card is not None else ""
        progress = re.match(r"\s*(\d+)\s*%", progress_text)
        image = ""
        picture = card.select_one(".card-img") if card is not None else None
        if picture is not None:
            url = re.search(r"url\(['\"]?(.*?)['\"]?\)", str(picture.get("style") or ""))
            image = url.group(1) if url else str(picture.get("src") or "")
        found.setdefault(course_id, {"id": course_id, "name": "", "progress": None, "image": image})
        found[course_id]["name"] = name or found[course_id]["name"]
        found[course_id]["progress"] = int(progress.group(1)) if progress else found[course_id]["progress"]
    return list(found.values())


# ── оценки: «Отчёт по пользователю» по каждому курсу ────────────────────────

_PERCENT_RE = re.compile(r"^(.*?)\s*\((\d+(?:[,.]\d+)?)\s*%\)$", re.S)
_RANGE_RE = re.compile(r"(\d+(?:[,.]\d+)?)\s*[–—-]\s*(\d+(?:[,.]\d+)?)")
_MARK_RE = re.compile(r"^(?:отл|хор|удов|неуд|зач|незач|не зач)", re.I)
_FIVE_RE = re.compile(r"[2-5](?:[,.]0+)?")


_ITEM_ID_RE = re.compile(r"grade_item_(\d+)\Z")
# Шапка таблицы и отступы; строки категории опознаём отдельно — у её итога тот же адрес ячейки,
# что у задания, и он не должен попадать в журнал.
_NOT_ITEM = {"header", "range", "spacer"}
_CATEGORY = {"category", "categoryitem"}


def _number(text: str) -> float | None:
    try:
        return float(text.replace(" ", "").replace(",", "."))
    except ValueError:
        return None


def _grade_value(cell: Any) -> str:
    """Оценка из ячейки — «80,00 (80,00 %)», «Зачтено» или «-»; значки и меню действий не считаются."""
    cell = deepcopy(cell)
    for node in cell.select(".action-menu, .moodle-actionmenu, i, img"):
        node.decompose()
    return _plain(str(cell))


def _grade_cells(html: str, course_id: int, title: str) -> list[dict[str, str]]:
    """Строки отчёта одного курса — той же формы, что раньше собирал API Moodle: итог по
    курсу даёт оценку (пятибалльную или текстовую), элементы — баллы."""
    table = _soup(html).find("table", class_="user-grade")
    if table is None:
        raise NgmuError("ЭИОС НГМУ вернула непонятный отчёт")
    rows: list[dict[str, str]] = []
    unexpected = False
    for row in table.find_all("tr"):
        head = row.find(["th", "td"], class_="column-itemname")
        if head is None:                      # без ячеек — скрытый преподавателем элемент
            continue
        classes = {str(c) for c in (row.get("class") or []) + (head.get("class") or [])}
        # Элемент узнаём по устройству строки, а не по одному классу разметки: у задания и у итога
        # ячейка названа grade_item_<id>, у задания есть заголовок элемента.
        ident = _ITEM_ID_RE.fullmatch(str(head.get("id") or "")) \
            or _ITEM_ID_RE.fullmatch(str(row.get("id") or ""))
        total = "courseitem" in classes or head.select_one(".courseitem") is not None
        category = not total and bool(classes & _CATEGORY or any(c.startswith("bag") for c in classes)
                                      or head.select_one(".categoryitem") is not None)
        item = total or not category and (ident is not None or "item" in classes
                                          or head.select_one(".gradeitemheader") is not None)
        if not item:
            if category:
                continue                      # название категории и её промежуточный итог не входят в журнал
            if classes & _NOT_ITEM:
                continue                      # шапка таблицы и отступы
            grade = row.find("td", class_="column-grade")
            unexpected = unexpected or bool(grade is not None and _grade_value(grade) not in ("", "-", "—", "–"))
            continue                              # незнакомая строка с оценкой — журнал был бы неполным
        grade = row.find("td", class_="column-grade")
        value = _grade_value(grade) if grade is not None else ""
        if not value or value in ("-", "—", "–"):
            continue                             # ещё не оценено
        matched = _PERCENT_RE.match(value)
        value = (matched.group(1) if matched else value).strip()
        name = _text(head.select_one(".gradeitemheader") or head)
        # Баллы заданий и проценты не равны оценке по пятибалльной шкале.
        maximum = _RANGE_RE.search(_text(row.find("td", class_="column-range")))
        five_point = total and maximum is not None and _number(maximum.group(2)) == 5 and _FIVE_RE.fullmatch(value)
        final = total and bool(five_point or _MARK_RE.match(value))
        rows.append({"id": f"ngmu:{course_id}:{int(ident.group(1)) if ident else len(rows)}",
                     "discipline": title or name, "mark": value if final else "Баллы",
                     "controlType": "Итог по курсу" if final else f"Текущий контроль · {name or 'Итог по курсу'}",
                     "points": "" if final else value, "semester": "", "teacher": ""})
    if unexpected:
        raise NgmuError("ЭИОС НГМУ вернула неожиданный отчёт")
    return rows


def _refused(page: httpx.Response) -> bool:
    """Страница ошибки самого Moodle — например, журнал этого курса студенту недоступен
    (он не записан на курс). Это не сбой: на сайте этому студенту журнал тоже не показывают."""
    return page.status_code == 404 and "sesskey" in page.text


async def _load_gradebook(client: httpx.AsyncClient, session: dict[str, Any]) -> list[dict[str, str]]:
    listing = await fetch(session, client, "/my/courses.php")
    if listing.status_code != 200:
        raise NgmuTemporaryError(TEMPORARY)
    listing = courses(listing.text)
    gate = asyncio.Semaphore(GRADE_CONCURRENCY)
    opened: list[bool] = []

    async def course_grades(index: int, course: dict[str, Any]) -> list[dict[str, str]]:
        await stagger(index)
        async with gate:
            page = await fetch(session, client, f"/grade/report/user/index.php?id={int(course['id'])}")
            if page.status_code != 200:
                if _refused(page):
                    log.info("ngmu grades: gradebook of course %s is not shown to this student", course["id"])
                    return []
                raise NgmuError("ЭИОС НГМУ вернула непонятный ответ")
            opened.append(True)
            return _grade_cells(page.text, int(course["id"]), _plain(course.get("name")))

    tasks = [asyncio.create_task(course_grades(index, course)) for index, course in enumerate(listing)]
    try:
        reports = await asyncio.gather(*tasks)
    except BaseException:
        # Один курс не открылся — журнал неполный и не годится: остальные страницы больше не спрашиваем.
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        raise
    if listing and not opened:
        # Ни один журнал не открылся — это не «оценок нет», а отчёт вуз не отдал.
        raise NgmuError("ЭИОС НГМУ не открыла журнал оценок")
    return [row for report in reports for row in report]


async def semester_grades(login: str, password: str) -> list[dict[str, str]]:
    """При сбое сохраняем полный журнал оценок, чтобы среднее не считалось по обрывку."""
    try:
        async with asyncio.timeout(GRADE_TIMEOUT):
            return await open(login, password, _load_gradebook)
    except TimeoutError as error:
        raise NgmuTemporaryError("ЭИОС НГМУ не успела загрузить оценки") from error


async def check_login(login: str, password: str) -> None:
    """Проверка учётных данных — вход через ССО; сессия остаётся в кэше для оценок и курсов."""

    async def entered(client: httpx.AsyncClient, session: dict[str, Any]) -> None:
        return None

    await open(login, password, entered)
