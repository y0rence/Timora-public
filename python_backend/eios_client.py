"""
ЭИОС СибГУТИ через сайт 1С-Битрикс (sibsutis.ru) — оценки за семестр и заказ справок.
Перенесено из рабочего miniapp/eios_client.py + добавлен разбор оценок (otsenki),
по образцу github.com/bakhtok/SibUtki SibsutisService.swift.

Флоу:
  1) Вход: POST /auth/?login=yes  (AUTH_FORM=Y, TYPE=AUTH, USER_LOGIN, USER_PASSWORD, Login=Войти) → cookie-сессия.
  2) Оценки: GET /students/eios/otsenki/ → ссылка «Зачётная книга» → таблица оценок.
  3) Справки: GET /students/certificate/ (RecordBook id, заказы); POST заказ/отмена.

sibsutis блокирует ДЦ-IP → ВСЕ запросы через резидентский RU-прокси (PROXY_*). Пароль НЕ сохраняется.
"""
import asyncio
import json
import logging
import os
import hashlib
import re
import time
from contextvars import ContextVar
from calendar import monthrange
from urllib.parse import quote, urljoin, urlsplit

import aiohttp
from collections import Counter

try:
    from bs4 import BeautifulSoup
    _HAVE_BS4 = True
except Exception:
    _HAVE_BS4 = False

log = logging.getLogger("native-api.eios")

BASE = "https://sibsutis.ru"
AUTH_URL = f"{BASE}/auth/?login=yes"
CERT_URL = f"{BASE}/students/certificate/"
GRADES_URL = f"{BASE}/students/eios/otsenki/"

UA =("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 "
      "(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1")

CERT_TYPES = [
    "В Пенсионный фонд",
    "По месту требования",
    "Результаты сессии",
    "История приказов",
    "В органы соцзащиты",
]
MAX_AMOUNT = 4


class EiosError(Exception):
    """Любая ошибка ЭИОС (сеть/прокси/парсинг)."""


class EiosAuthError(EiosError):
    """Неверный логин/пароль или сессия не поднялась."""


class EiosThrottled(EiosAuthError):
    """Слишком много неверных входов: в вуз не ходим. Это же защита от подбора паролей через Timora."""


# Подбор пароля к чужому логину через наши серверы (и через наши прокси: вуз видит их адрес) — не пропускаем.
# До вуза доходит не больше LOGIN_FAILURES неверных входов на один логин за LOGIN_WINDOW секунд, а всего —
# не больше GLOBAL_FAILURES за GLOBAL_WINDOW: иначе вуз заблокирует адрес Timora для всех студентов.
LOGIN_FAILURES, LOGIN_WINDOW = 5, 15 * 60
GLOBAL_FAILURES, GLOBAL_WINDOW = 120, 10 * 60
_FAILED_LOGINS: dict[str, list[float]] = {}
_FAILED_ALL: list[float] = []


def _login_key(email: str) -> str:
    return hashlib.sha256((email or "").strip().casefold().encode("utf-8")).hexdigest()[:24]   # логин в памяти не держим


def _recent(stamps: list[float], window: float, now: float) -> list[float]:
    return [at for at in stamps if now - at < window]


def login_blocked(email: str, now: float | None = None) -> bool:
    now = now or time.time()
    _FAILED_ALL[:] = _recent(_FAILED_ALL, GLOBAL_WINDOW, now)
    key = _login_key(email)
    recent = _recent(_FAILED_LOGINS.get(key, []), LOGIN_WINDOW, now)
    if recent:
        _FAILED_LOGINS[key] = recent
    else:
        _FAILED_LOGINS.pop(key, None)
    return len(recent) >= LOGIN_FAILURES or len(_FAILED_ALL) >= GLOBAL_FAILURES


def note_login_failure(email: str, now: float | None = None) -> None:
    now = now or time.time()
    _FAILED_LOGINS.setdefault(_login_key(email), []).append(now)
    _FAILED_ALL.append(now)
    if len(_FAILED_LOGINS) > 5000:           # память под ограничитель не растёт без границ
        for key in [k for k, v in _FAILED_LOGINS.items() if not _recent(v, LOGIN_WINDOW, now)]:
            _FAILED_LOGINS.pop(key, None)


def note_login_success(email: str) -> None:
    _FAILED_LOGINS.pop(_login_key(email), None)


class CertificateFormError(EiosError):
    """Безопасное для студента сообщение о недоступной форме."""


class CertificateRejected(EiosError):
    """В истории появилась отклонённая заявка."""


class _SubmissionError(EiosError):
    """POST мог выполниться; повторять заявку автоматически нельзя."""


def _proxies() -> list:
    """Все настроенные прокси (PROXY_*, PROXY_*_2, PROXY_*_3) для failover.
    Основной (без суффикса) — первым: пока он жив, ВСЕ запросы идут через него,
    т.е. IP сессии Bitrix остаётся консистентным (логин и страницы с одного IP)."""
    out = []
    for sfx in ("", "_2", "_3"):
        host = os.environ.get(f"PROXY_HOST{sfx}", "").strip()
        port = os.environ.get(f"PROXY_PORT{sfx}", "").strip()
        if not host or not port:
            continue
        user = os.environ.get(f"PROXY_USER{sfx}", "").strip()
        pwd = os.environ.get(f"PROXY_PASS{sfx}", "").strip()
        auth = f"{quote(user, safe='')}:{quote(pwd, safe='')}@" if user and pwd else ""
        out.append(f"http://{auth}{host}:{port}")
    return out


def available() -> bool:
    return bool(_proxies())


# Лимит на ОДИН прокси: если основной тормозит (видели 35 c), быстро уходим на второй,
# не упираясь в общий таймаут запроса приложения.
_PER_PROXY_TIMEOUT = aiohttp.ClientTimeout(total=14)
_ACTIVE_PROXY: ContextVar[str | None] = ContextVar("eios_proxy", default=None)
_TOTAL_TIMEOUT = 50

# Прокси, который только что отказал (нет соединения, его собственная ошибка, таймаут), на PROXY_COOLDOWN секунд
# пропускаем: иначе КАЖДЫЙ запрос студента снова ждёт полного таймаута на мёртвом прокси и лишь потом уходит
# на запасной (журнал сервера за 10 дней до 25.12.2026: 544 сбоя прокси и 268 отказов «Нет связи с сайтом
# СибГУТИ»). Пауза кончилась — прокси снова первый в списке: он мог подняться. Когда прокси один или на паузе все
# сразу, никого не пропускаем: число попыток и общий бюджет времени остаются прежними. Тем же пользуются курсы
# ЭИОС (eios_moodle).
PROXY_COOLDOWN = 60
_PROXY_PAUSED: dict[str, float] = {}      # прокси → до какого момента (monotonic) он считается выпавшим
_monotonic = time.monotonic


def _is_proxy_failure(error: BaseException | None) -> bool:
    """Ошибка значит «через этот прокси сейчас нет связи», а не «сайт через него ответил ошибкой»:
    статус сайта — это ClientResponseError, прокси при нём жив."""
    return isinstance(error, (aiohttp.ClientConnectionError, aiohttp.ClientHttpProxyError, asyncio.TimeoutError))


def _pause_proxy(proxy: str | None, error: BaseException | None) -> None:
    """Отметить прокси выпавшим на PROXY_COOLDOWN — если ошибка связана именно с ним."""
    if not proxy or not _is_proxy_failure(error):
        return
    _PROXY_PAUSED[proxy] = _monotonic() + PROXY_COOLDOWN
    if len(_PROXY_PAUSED) > 64:           # прокси в настройках единицы; память под паузы не растёт
        for key in [k for k, until in _PROXY_PAUSED.items() if until <= _monotonic()]:
            _PROXY_PAUSED.pop(key, None)


def _without_paused(proxies: list) -> list:
    """Прокси в порядке failover без тех, что на паузе. Если на паузе все — возвращаем всех:
    выбирать не из чего, пробуем, как раньше."""
    now = _monotonic()
    live = [proxy for proxy in proxies if _PROXY_PAUSED.get(proxy, 0.0) <= now]
    return live or proxies


def _new_session() -> aiohttp.ClientSession:
    return aiohttp.ClientSession(
        headers={"User-Agent": UA, "Accept-Language": "ru-RU,ru;q=0.9",
                 "Accept": "text/html,application/xhtml+xml"},
        cookie_jar=aiohttp.CookieJar(unsafe=True),
        timeout=aiohttp.ClientTimeout(total=60),
    )


async def _request(session, method, url, **kwargs):
    """Одна попытка на том же прокси, через который создана сессия Bitrix."""
    try:
        async with session.request(
            method, url, proxy=_ACTIVE_PROXY.get(), allow_redirects=True,
            timeout=_PER_PROXY_TIMEOUT, **kwargs
        ) as response:
            response.raise_for_status()
            return await response.text()
    except (aiohttp.ClientError, asyncio.TimeoutError) as error:
        # Исключения aiohttp могут содержать URL и учётные данные прокси.
        raise EiosError("Нет связи с сайтом СибГУТИ") from error


# Читающие операции (оценки, проверка входа, список справок) при сбое связи повторяем ещё одним
# входом с новой сессией: на сервере один прокси, и его короткие провалы (аудит 12.12.2026:
# 242 отказа «Нет связи с сайтом» за неделю, всплесками в отдельные часы) не должны сразу
# показываться студенту как «оценки не загрузились». Отправку заявки и отмену не повторяем никогда.
_RETRIES = 2
_RETRY_PAUSE = 1.2


async def _run_with_session(operation, *, readonly: bool = False, submitted=None):
    """Чтение и подготовку заявки можно повторить до первой отправки."""
    # Выпавший прокси пропускаем, пока есть живой (PROXY_COOLDOWN): запрос не ждёт его таймаута.
    proxies = _without_paused(_proxies())
    if not proxies:
        raise EiosError("ЭИОС временно недоступен")
    last = None
    # Запасной прокси уже даёт вторую попытку; повторяем сами только когда он один.
    attempts = _RETRIES if (readonly or submitted is not None) and len(proxies) == 1 else 1
    try:
        async with asyncio.timeout(_TOTAL_TIMEOUT * attempts):
            for attempt in range(attempts):
                for proxy in proxies:
                    marker = _ACTIVE_PROXY.set(proxy)
                    try:
                        async with _new_session() as session:
                            return await operation(session)
                    except (EiosAuthError, _SubmissionError, CertificateFormError, CertificateRejected):
                        raise
                    except EiosError as error:
                        if submitted and submitted():
                            raise
                        last = error
                        _pause_proxy(proxy, error.__cause__)
                        # Причина — в журнале сервера (без адресов и учётных данных): по ней видно,
                        # таймаут это, обрыв или ответ самого сайта.
                        cause = error.__cause__
                        log.warning("eios: операция не удалась (попытка %d/%d): %s", attempt + 1, attempts,
                                    type(cause).__name__ if cause else type(error).__name__)
                    finally:
                        _ACTIVE_PROXY.reset(marker)
                if attempt + 1 < attempts:
                    await asyncio.sleep(_RETRY_PAUSE)
    except TimeoutError as error:
        raise EiosError("Сайт СибГУТИ не ответил вовремя") from error
    raise last or EiosError("ЭИОС временно недоступен")


async def _get(session, url):
    return await _request(session, "GET", url)


async def _post(session, url, data):
    return await _request(session, "POST", url, data=data)


def _is_login_page(html_text: str) -> bool:
    if _HAVE_BS4:
        soup = BeautifulSoup(html_text, "html.parser")
        return bool(soup.find("input", attrs={"name": re.compile(r"^USER_PASSWORD$", re.I)}))
    return bool(re.search(r"name\s*=\s*['\"]?user_password\b", html_text, re.I))


def _is_logged_in(html_text: str) -> bool:
    if _record_book_id(html_text)[0]:
        return True
    if not _HAVE_BS4:
        return bool(re.search(r"logout(?:=|%3d)yes", html_text, re.I))
    soup = BeautifulSoup(html_text, "html.parser")
    return any(re.search(r"(?:[?&])logout=yes(?:&|$)", link["href"], re.I)
               for link in soup.find_all("a", href=True))


def _auth_state(html_text: str) -> tuple[bool, bool]:
    """(на странице форма входа, студент вошёл) — за ОДИН разбор страницы.

    Раньше `_is_login_page` и `_is_logged_in` (а внутри ещё `_record_book_id`) разбирали одну и ту же
    страницу ЭИОС по очереди — три полных прохода BeautifulSoup по сотням килобайт.
    """
    if not _HAVE_BS4:
        return _is_login_page(html_text), _is_logged_in(html_text)
    soup = BeautifulSoup(html_text, "html.parser")
    login_page = bool(soup.find("input", attrs={"name": re.compile(r"^USER_PASSWORD$", re.I)}))
    logged_in = bool(_book(soup)[0]) or any(
        re.search(r"(?:[?&])logout=yes(?:&|$)", link["href"], re.I) for link in soup.find_all("a", href=True))
    return login_page, logged_in


async def _off(func, *args):
    """Тяжёлый разбор HTML — в поток, а не в цикл событий.

    Страница ЭИОС — сотни килобайт; BeautifulSoup на ней занимает 0,3–0,5 с, и всё это время
    сервер (один процесс uvicorn) не отвечал никому. Это были «зависания цикла событий»
    из журнала: ~600 в неделю, по ритму фоновой проверки оценок (аудит 14.11.2026).
    """
    return await asyncio.to_thread(func, *args)


async def _needs_login(html_text: str) -> bool:
    """Страница — форма входа, а не кабинет: сессия истекла или пароль неверный."""
    login_page, logged_in = await _off(_auth_state, html_text)
    return login_page and not logged_in


def _login_error(html_text: str):
    low = html_text.lower()
    for marker in ("неверный логин или пароль", "неверное имя пользователя или пароль",
                   "неправильный логин или пароль", "пользователь не найден", "заблокирован"):
        if marker in low:
            return "Неверный логин или пароль ЭИОС"
    return None


async def _login(session, email: str, password: str):
    if not (email or "").strip() or not password:
        raise EiosAuthError("Укажите логин и пароль ЭИОС")
    if login_blocked(email):
        raise EiosThrottled("Слишком много неверных попыток входа в ЭИОС. Подождите 15 минут и проверьте пароль.")
    data = {
        "AUTH_FORM": "Y", "TYPE": "AUTH",
        "USER_LOGIN": (email or "").strip(),
        "USER_PASSWORD": password or "",
        "Login": "Войти",
    }
    try:
        html_text = await _post(session, AUTH_URL, data)
    except aiohttp.ClientError as e:
        raise EiosError(f"Нет связи с сайтом СибГУТИ: {e}") from e
    err = _login_error(html_text)
    if err:
        note_login_failure(email)
        raise EiosAuthError(err)
    # СибГУТИ при неверных данных не пишет текст ошибки, а молча возвращает ту же
    # форму входа. Поэтому «после POST снова форма и мы не авторизованы» —
    # это именно неверный логин/пароль, а не сбой связи. Проверка `_is_logged_in`
    # страхует от страниц, где форма входа висит в шапке уже авторизованного сайта.
    if await _needs_login(html_text):
        note_login_failure(email)
        raise EiosAuthError("Неверный логин или пароль ЭИОС")
    note_login_success(email)
    return html_text


# ---------- справки ----------
def _book(soup):
    select = soup.find("select", attrs={"name": "RecordBook"})
    if select:
        options = [opt for opt in select.find_all("option")
                   if opt.get("value", "").strip() and not opt.has_attr("disabled")]
        option = next((opt for opt in options if opt.has_attr("selected")), None)
        if option is None and len(options) == 1:
            option = options[0]
        if option:
            return option["value"].strip(), option.get_text(strip=True)
    hidden = soup.select_one('input[type="hidden"][name="RecordBook"][value]')
    if hidden and not select:
        return hidden["value"].strip(), ""
    return None, None


def _record_book_id(html_text: str):
    if _HAVE_BS4:
        return _book(BeautifulSoup(html_text, "html.parser"))
    m = re.search(r'name="RecordBook".*?<option[^>]*value="([^"]+)"[^>]*>([^<]*)', html_text, re.S | re.I)
    return (m.group(1).strip(), m.group(2).strip()) if m else (None, None)


# Колонки таблицы заявок по заголовкам. С осени 2026 сайт добавил в начало каждой строки скрытую ячейку
# (GUID студента, class="d-none"), которой нет в шапке, и старый разбор «по номеру столбца» перестал видеть
# заявки вовсе: «до» и «после» заказа было 0, и каждый заказ объявлялся непринятым (аудит 14.11.2026).
_ORDER_COLUMNS = {
    "type": ("тип справки", "вид справки"),
    "amount": ("количеств", "кол-во"),
    "created": ("создан",),
    "updated": ("изменен", "изменён"),
    "status": ("статус", "состояние"),
}
_TASK_ID = re.compile(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}|\d{3,}")


def _row_task_id(tr) -> str | None:
    """Номер заявки для отмены: из data-атрибутов, value/onclick кнопок или скрытого поля taskId в строке."""
    node = tr.find(attrs={"data-target": True}) or tr.find(attrs={"data-id": True})
    if node:
        found = _TASK_ID.search(node.get("data-target") or node.get("data-id") or "")
        if found:
            return found.group(0)
    # Кнопка отмены: <input name="taskId" value=…>, onclick="…task…(…)" или ссылка с taskId. Прочие числа в строке
    # (номер зачётки) номером заявки не считаем.
    for field in tr.find_all(["input", "button", "a"]):
        named = str(field.get("name") or "").lower() in ("taskid", "task_id", "task")
        for attr in ("value", "onclick", "href"):
            raw = str(field.get(attr) or "")
            if (named and attr == "value") or "task" in raw.lower():
                found = _TASK_ID.search(raw)
                if found:
                    return found.group(0)
    return None


def _parse_orders(html_text: str, *, legacy: bool = True):
    """Заявки на справки со страницы ЭИОС: [{type, amount, created, updated, status, task_id}] в порядке сайта."""
    orders = []
    if not _HAVE_BS4:
        return orders
    soup = BeautifulSoup(html_text, "html.parser")
    for table in soup.find_all("table"):
        rows = table.find_all("tr")
        if not rows:
            continue
        header = [cell.get_text(" ", strip=True).lower() for cell in rows[0].find_all(["th", "td"])]
        index = {field: next((i for i, h in enumerate(header) if any(k in h for k in keys)), None)
                 for field, keys in _ORDER_COLUMNS.items()}
        if index["type"] is None or index["status"] is None:
            continue
        for tr in rows[1:]:
            tds = tr.find_all("td")
            offset = len(tds) - len(header)      # скрытые ячейки в начале строки, которых нет в шапке
            if not tds or offset < 0:
                continue
            cells = [td.get_text(" ", strip=True) for td in tds]

            def cell(field):
                i = index.get(field)
                return cells[i + offset] if i is not None and i + offset < len(cells) else ""

            if not cell("type"):
                continue
            orders.append({"type": cell("type"), "amount": cell("amount"), "created": cell("created"),
                           "updated": cell("updated"), "status": cell("status"), "task_id": _row_task_id(tr)})
        return orders
    if not legacy:
        return orders
    # Старая разметка (до осени 2026): номер заявки в первом столбце, без строки заголовков.
    for tr in soup.find_all("tr"):
        tds = tr.find_all("td")
        if len(tds) < 7:
            continue
        cells = [td.get_text(" ", strip=True) for td in tds]
        if not re.match(r"^\d{5,}$", cells[0]):
            continue
        orders.append({"type": cells[2], "amount": cells[3], "created": cells[4],
                       "updated": cells[5], "status": cells[6], "task_id": _row_task_id(tr)})
    return orders


_PAGER = re.compile(r"[?&](PAGEN_\d+)=(\d+)")
MAX_ORDER_PAGES = 15


def _next_order_page(html_text: str, current: int) -> tuple[str, int] | None:
    """(параметр, номер) следующей страницы списка заявок, если сайт на неё ссылается."""
    best = None
    for param, number in _PAGER.findall(html_text):
        if int(number) == current + 1:
            best = (param, current + 1)
    return best


async def _all_orders(session, first_page: str) -> list:
    """Все заявки со всех страниц. Сайт показывает по 20, от старых к новым — новые на ПОСЛЕДНЕЙ странице;
    раньше читалась только первая, и у кого больше 20 заявок, новых не видел ни в приложении, ни при заказе."""
    orders = await _off(_parse_orders, first_page)
    page, current = first_page, 1
    while current < MAX_ORDER_PAGES:
        following = _next_order_page(page, current)
        if not following:
            break
        param, current = following
        page = await _get(session, f"{CERT_URL}?{param}={current}")
        if await _needs_login(page):
            raise EiosAuthError("Сессия истекла, попробуйте снова")
        orders += await _off(_parse_orders, page)
    return orders


def _normalized_label(value):
    return " ".join(str(value or "").replace("ё", "е").casefold().split())


def _new_certificate(before, after, type_text, amount):
    # Кнопка отмены с task_id может исчезнуть при смене статуса старой заявки.
    def matches(item):
        return (_normalized_label(item.get("type")) == _normalized_label(type_text)
                and str(item.get("amount", "")).strip() == str(amount))

    def key(item):
        return " ".join(str(item.get("created") or "").split())

    previous = Counter(key(item) for item in before if matches(item))
    for item in after:
        if matches(item):
            stamp = key(item)
            if previous[stamp]:
                previous[stamp] -= 1
            else:
                return item
    return None


def _order_added(before: list, after: list, type_text: str, amount: int = 1) -> bool:
    return _new_certificate(before, after, type_text, amount) is not None


def _pending_same_type(before: list, type_text: str) -> bool:
    from certificate_flow import stage
    return any(_normalized_label(item.get("type")) == _normalized_label(type_text)
               and stage(item.get("status")) in ("submitted", "processing") for item in before)


async def _authed_cert_page(session, email, password):
    await _login(session, email, password)
    try:
        html_text = await _get(session, CERT_URL)
    except aiohttp.ClientError as e:
        raise EiosError(f"Не удалось открыть страницу справок: {e}") from e
    # надёжный признак авторизации: в форме есть select[name=RecordBook] (зачётка).
    # Без логина страница «Заказ справок» публична, но RecordBook отсутствует.
    rb_id, _ = await _off(_record_book_id, html_text)
    if not rb_id:
        if _login_error(html_text) or await _needs_login(html_text):
            raise EiosAuthError("Неверный логин или пароль ЭИОС")
        raise CertificateFormError("ЭИОС не показал активную зачётку. Проверьте доступ к заказу справок на сайте СибГУТИ.")
    return html_text


SCHEDULE_URL = f"{BASE}/students/schedule/"
GROUPS_AJAX = f"{BASE}/ajax/get_groups_soap.php"

# Страница расписания не содержит таблицы: она отдаёт недельный шаблон в скрипте,
# как `days[1] = '{...}'` … `days[14] = '{...}'`. Индексы 1–7 — нечётная неделя
# (Пн…Вс), 8–14 — чётная. Тот же порядок продублирован в DATE_BEGIN: «0001-01-06»
# — суббота нечётной недели, «0001-01-13» — суббота чётной. Позиция в массиве
# главнее поля WEEK_DAY: именно по ней вуз раскладывает пары в календаре.
_DAYS_RE = re.compile(r"(?<![\w_])days\[(\d+)\]\s*=\s*'(.*?)'\s*$", re.M)
_WEEKDAYS_RU = ("Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота", "Воскресенье")
# Первая буква каждого названия группы обязательно попадает в этот набор, а поиск
# ищет подстроку — значит, объединение выдач по всем буквам даёт полный список.
_SEARCH_ALPHABET = "АБВГДЕЖЗИКЛМНОПРСТУФХЦЧШЩЭЮЯ"

_BULK_TIMEOUT = float(os.environ.get("EIOS_BULK_TIMEOUT", "3600"))


async def _bulk_session(email: str, password: str, worker):
    """Один вход — много запросов.

    `_run_with_session` рассчитан на короткую операцию (50 с на всё) и перебирает
    прокси. Для обхода сотен групп нужен собственный бюджет времени, поэтому вход
    делается один раз, а `worker(session)` уже сам ходит по страницам.
    """
    proxies = _without_paused(_proxies())
    if not proxies:
        raise EiosError("ЭИОС временно недоступен")
    last = None
    async with asyncio.timeout(_BULK_TIMEOUT):
        for proxy in proxies:
            marker = _ACTIVE_PROXY.set(proxy)
            try:
                async with _new_session() as session:
                    await _login(session, email, password)
                    return await worker(session)
            except (EiosAuthError, _SubmissionError):
                raise
            except EiosError as error:
                last = error
                _pause_proxy(proxy, error.__cause__)
            finally:
                _ACTIVE_PROXY.reset(marker)
    raise last or EiosError("ЭИОС временно недоступен")


async def _search_groups(session) -> dict[str, str]:
    found: dict[str, str] = {}
    for letter in _SEARCH_ALPHABET:
        raw = await _get(session, f"{GROUPS_AJAX}?search_group={quote(letter)}")
        try:
            results = json.loads(raw).get("results") or []
        except ValueError:
            continue
        for item in results:
            name = re.sub(r"\s+", " ", str(item.get("text") or "")).strip()
            ident = str(item.get("id") or "").strip()
            if name and ident:
                found[name] = ident
    return found


async def schedule_groups(email: str, password: str) -> dict[str, str]:
    """Соответствие «название группы → идентификатор на сайте».

    Список групп не лежит в разметке: `<select name="group">` пустой, а варианты
    подгружает select2 через /ajax/get_groups_soap.php по введённой подстроке.
    """
    return await _bulk_session(email, password, _search_groups)


def _parse_schedule_page(html_text: str, group: str = "") -> list[dict]:
    """Достаёт недельный шаблон из скриптов страницы расписания.

    Возвращает строки в том же виде, что и план из API вуза (ID, DATE_BEGIN,
    WEEK_DAY, WEEK, GROUP, TEACHER, CLASSROOM, TYPE_LESSON, DISCIPLINE), чтобы
    данные ложились в общий конвейер без отдельной ветки разбора.
    """
    rows: list[dict] = []
    for match in _DAYS_RE.finditer(html_text):
        index = int(match.group(1))
        if not 1 <= index <= 14:
            continue
        try:
            payload = json.loads(match.group(2))
        except ValueError:
            continue
        weekday = _WEEKDAYS_RU[(index - 1) % 7]
        week = "Нечетная" if index <= 7 else "Четная"
        for cell in payload.get("ScheduleCell") or []:
            if not isinstance(cell, dict):
                continue
            begin = str(cell.get("DateBegin") or "").replace("T", " ")
            for lesson in cell.get("Subgroup") or []:
                if not isinstance(lesson, dict):
                    continue
                discipline = re.sub(r"\s+", " ", str(lesson.get("DISCIPLINE") or "")).strip()
                if not discipline:
                    continue
                teachers = lesson.get("TEACHER")
                if isinstance(teachers, list):
                    teacher = ", ".join(str(t).strip() for t in teachers if str(t).strip())
                else:
                    teacher = str(teachers or "").strip()
                names = lesson.get("GROUP")
                if isinstance(names, list):
                    owners = [str(g).strip() for g in names if str(g).strip()]
                else:
                    owners = [str(names).strip()] if names else []
                if group and group not in owners:
                    owners.append(group)
                for owner in owners or [group]:
                    rows.append({
                        "ID": "",
                        "DATE_BEGIN": str(lesson.get("DATE_BEGIN") or begin),
                        "WEEK_DAY": weekday,
                        "WEEK": week,
                        "COURSE": "",
                        "GROUP": owner,
                        "TEACHER": teacher,
                        "CLASSROOM": str(lesson.get("CLASSROOM") or "").strip(),
                        "TYPE_LESSON": str(lesson.get("TYPE_LESSON") or "").strip(),
                        "DISCIPLINE": discipline,
                        "SUBGROUP": lesson.get("SUBGROUP"),
                        "PROJECT_SCHEDULE": None,
                    })
    return rows


_FACT_RE = re.compile(r"(?<![\w_])fact_schedule_days\[(\d+)\]\s*=\s*'(.*?)'\s*$", re.M)
_EXAM_RE = re.compile(r"(?<![\w_])exam_schedule_days\[(\d+)\]\s*=\s*'(.*?)'\s*;?[ \t]*$", re.M)


def page_month(html_text: str) -> tuple[int, int] | None:
    """Год и месяц (1–12), за которые отрисована страница расписания."""
    year = re.search(r"currentYear\s*=\s*(\d{4})", html_text)
    month = re.search(r"currentMonth\s*=\s*(\d{1,2})", html_text)
    return (int(year.group(1)), int(month.group(1))) if year and month else None


def parse_fact_days(html_text: str, group: str = "") -> dict[str, list[dict]]:
    """Фактическое расписание по датам (`fact_schedule_days[день]`).

    В отличие от недельного шаблона, здесь переносы и замены аудиторий на конкретный
    день; вуз обычно публикует факт только на сегодня. Пустой список — занятий нет.
    Строки — в формате плана, с настоящей датой в DATE_BEGIN.
    """
    return _parse_dated_days(html_text, group, _FACT_RE) or {}


def parse_exam_days(html_text: str, group: str) -> dict[str, list[dict]] | None:
    """Отдельный блок «Расписание экзаменов». None — месяц не подтверждён источником."""
    return _parse_dated_days(html_text, group, _EXAM_RE, strict=True)


def _parse_dated_days(html_text: str, group: str, pattern: re.Pattern, *, strict: bool = False) -> dict[str, list[dict]] | None:
    ym = page_month(html_text)
    if not ym:
        return None
    year, month = ym
    out: dict[str, list[dict]] = {}
    matches = list(pattern.finditer(html_text))
    if strict and not set(range(1, monthrange(year, month)[1] + 1)) <= {int(match.group(1)) for match in matches}:
        return None
    def group_key(name):
        return "".join(ch for ch in str(name or "").casefold() if ch.isalnum())
    wanted = group_key(group)
    for match in matches:
        raw = match.group(2)
        if raw in ("null", ""):
            continue
        try:
            payload = json.loads(raw)
            iso = f"{year:04d}-{month:02d}-{int(match.group(1)):02d}"
        except ValueError:
            if strict:
                return None
            continue
        if not isinstance(payload, dict) or not isinstance(payload.get("ScheduleCell"), list):
            if strict:
                return None
            continue
        rows: list[dict] = []
        for slot in payload.get("ScheduleCell") or []:
            for lesson in slot if isinstance(slot, list) else [slot]:
                if not isinstance(lesson, dict):
                    continue    # в ячейке бывает служебный список фамилий без занятия
                discipline = re.sub(r"\s+", " ", str(lesson.get("DISCIPLINE") or "")).strip()
                begin = str(lesson.get("DATE_BEGIN") or "")
                if not discipline or not begin.startswith(iso):
                    continue
                owners = lesson.get("GROUP")
                if strict and wanted and owners:
                    if not isinstance(owners, list):
                        owners = re.split(r"[,;]", str(owners))
                    if wanted not in {group_key(owner) for owner in owners}:
                        continue
                teachers = lesson.get("TEACHER")
                if isinstance(teachers, list):
                    teacher = ", ".join(str(t).strip() for t in teachers if str(t).strip())
                else:
                    teacher = str(teachers or "").strip()
                row = {
                    "ID": "", "DATE_BEGIN": begin, "WEEK_DAY": str(lesson.get("WEEK_DAY") or ""), "WEEK": "",
                    "COURSE": "", "GROUP": group, "TEACHER": teacher,
                    "CLASSROOM": str(lesson.get("CLASSROOM") or "").strip(),
                    "TYPE_LESSON": str(lesson.get("TYPE_LESSON") or "").strip(),
                    "DISCIPLINE": discipline, "SUBGROUP": lesson.get("SUBGROUP"), "PROJECT_SCHEDULE": None,
                }
                for field in ("DATE_END", "STATUS", "NOTE"):
                    if lesson.get(field):
                        row[field] = lesson[field]
                rows.append(row)
        out[iso] = rows
    return out


async def fetch_schedule_page(session, group_id: str, month: int | None = None) -> str:
    """Страница расписания группы за месяц (1–12); без месяца — текущий."""
    url = f"{SCHEDULE_URL}?type=student&group={quote(str(group_id))}"
    if month:
        url += f"&month={int(month)}"
    html_text = await _get(session, url)
    if await _needs_login(html_text):
        raise EiosAuthError("Сессия ЭИОС истекла")
    return html_text


async def _fetch_group(session, group: str, group_id: str) -> list[dict]:
    html_text = await _get(session, f"{SCHEDULE_URL}?type=student&group={quote(str(group_id))}")
    if await _needs_login(html_text):
        raise EiosAuthError("Сессия ЭИОС истекла")
    return await _off(_parse_schedule_page, html_text, group)


async def schedule_for_group(email: str, password: str, group_id: str, group: str = "") -> list[dict]:
    """Недельный шаблон одной группы со страницы вуза."""
    return await _bulk_session(email, password, lambda s: _fetch_group(s, group, group_id))


async def schedule_plan(email: str, password: str, progress=None) -> tuple[list[dict], dict[str, str]]:
    """Полный план по всем группам вуза — прямо со страниц расписания.

    Это независимый от одноразового refresh-токена источник: пока работает вход
    в ЭИОС, расписание можно собрать целиком. Возвращает (строки плана, группы).
    """
    async def worker(session):
        groups = await _search_groups(session)
        rows: list[dict] = []
        failed: dict[str, str] = {}
        for number, (name, ident) in enumerate(sorted(groups.items()), 1):
            try:
                got = await _fetch_group(session, name, ident)
            except EiosAuthError:
                raise
            except EiosError as error:
                failed[name] = str(error)
                got = []
            rows.extend(got)
            if progress:
                progress(number, len(groups), name, len(got), failed)
        return rows, groups, failed

    rows, groups, failed = await _bulk_session(email, password, worker)
    if failed:
        log.warning("расписание не получено для %d групп: %s", len(failed), ", ".join(sorted(failed)[:10]))
    return rows, groups



async def check_login(email: str, password: str) -> dict:
    async def run(s):
        html_text = await _login(s, email, password)
        login_page, logged_in = await _off(_auth_state, html_text)
        if not logged_in:
            html_text = await _get(s, CERT_URL)
            login_page, logged_in = await _off(_auth_state, html_text)
        if not logged_in:
            if _login_error(html_text) or login_page:
                raise EiosAuthError("Неверный логин или пароль ЭИОС")
            raise EiosError("Не удалось подтвердить вход в ЭИОС")
        rb_id, rb_num = await _off(_record_book_id, html_text)
        orders = await _all_orders(s, html_text) if rb_id else []
        return {"record_book": rb_num or "", "record_book_id": rb_id or "", "orders": orders}
    return await _run_with_session(run, readonly=True)


async def list_orders(email: str, password: str) -> list:
    async def run(s):
        return await _all_orders(s, await _authed_cert_page(s, email, password))
    return await _run_with_session(run, readonly=True)


TIME_FIELDS = 12


def _order_form(type_text: str, amount: int, record_book: str) -> list[tuple[str, str]]:
    """Поля формы заказа — так, как их отправляет браузер со страницы ЭИОС (проверено 14.11.2026):
    вид, количество, зачётка, 12 полей периода time[] (пустые — период не выбран) и кнопка «Да» name="field".
    Без "field" сайт, судя по форме, заявку не создаёт: её отправляет только эта кнопка окна подтверждения."""
    return ([("typeOf", type_text), ("amount", str(amount)), ("RecordBook", record_book)]
            + [("time[]", "")] * TIME_FIELDS + [("field", "")])


def _certificate_form(page, kind, amount, book):
    fields = _order_form(kind, amount, book)
    if not _HAVE_BS4:
        return fields
    soup = BeautifulSoup(page, "html.parser")
    book_field = soup.find(["select", "input"], attrs={"name": "RecordBook"})
    form = book_field and book_field.find_parent("form")
    if not form:
        return fields
    for index, name, label in ((0, "typeOf", kind), (1, "amount", str(amount))):
        select = form.find("select", attrs={"name": name})
        if not select:
            continue
        option = next((opt for opt in select.find_all("option") if not opt.has_attr("disabled")
                       and _normalized_label(label) in (_normalized_label(opt.get("value")),
                                                        _normalized_label(opt.get_text(" ", strip=True)))), None)
        if option is None:
            raise CertificateFormError("Этот вид справки или количество экземпляров сейчас недоступны в ЭИОС.")
        fields[index] = (name, option.get("value") or option.get_text(" ", strip=True))
    for node in form.select('input[type="hidden"][name]'):
        if node["name"].casefold() in ("sessid", "csrf", "csrf_token", "_token"):
            fields.append((node["name"], node.get("value", "")))
    submit = form.find(["input", "button"], attrs={"name": "field"})
    if submit:
        fields[3 + TIME_FIELDS] = ("field", submit.get("value", ""))
    return fields


async def order(email: str, password: str, type_text: str, amount: int = 1, *, on_submit=None) -> dict:
    from certificate_flow import stage
    type_text = (type_text or "").strip()
    if type_text not in CERT_TYPES or type(amount) is not int or not 1 <= amount <= MAX_AMOUNT:
        raise CertificateFormError("Проверьте вид справки и количество экземпляров.")
    submitted = False
    before = []
    unknown = "ЭИОС пока не подтвердил заказ. Обновите «Мои справки» перед повторной отправкой."

    def confirmed(orders):
        found = _new_certificate(before, orders, type_text, amount)
        if not found:
            return False
        if stage(found.get("status")) == "rejected":
            raise CertificateRejected("СибГУТИ отклонил заявку. Проверьте статус в разделе «Мои справки».")
        return True

    async def run(s):
        nonlocal submitted, before
        if submitted:
            raise _SubmissionError(unknown)
        page = await _authed_cert_page(s, email, password)
        book, _ = await _off(_record_book_id, page)
        if not book:
            raise CertificateFormError("Выберите активную зачётку на сайте СибГУТИ.")
        before = await _all_orders(s, page)
        form = await _off(_certificate_form, page, type_text, amount, book)
        if on_submit:
            await on_submit(before)
        submitted = True
        try:
            reply = await _post(s, CERT_URL, form)
        except (EiosError, aiohttp.ClientError, TimeoutError) as error:
            raise _SubmissionError(unknown) from error
        # После отправки допустимо повторять только чтение истории.
        for delay in (0, 0.8):
            if delay:
                await asyncio.sleep(delay)
            try:
                page = await _get(s, CERT_URL)
                if await _needs_login(page):
                    break
                orders = await _all_orders(s, page)
            except (EiosError, aiohttp.ClientError, TimeoutError):
                break
            if confirmed(orders):
                return {"ok": True, "orders": orders}
        if not await _needs_login(reply):
            try:
                orders = await _all_orders(s, reply)
            except (EiosError, aiohttp.ClientError, TimeoutError):
                orders = []
            if confirmed(orders):
                return {"ok": True, "orders": orders}
        if _pending_same_type(before, type_text):
            raise _SubmissionError("Заявка такого вида уже была в работе. Проверьте раздел «Мои справки».")
        raise _SubmissionError(unknown)

    try:
        async with asyncio.timeout(85):
            return await _run_with_session(run, submitted=lambda: submitted)
    except (CertificateRejected, CertificateFormError, _SubmissionError):
        raise
    except (EiosError, TimeoutError) as error:
        if submitted:
            raise _SubmissionError(unknown) from error
        if isinstance(error, TimeoutError):
            raise EiosError("Сайт СибГУТИ не ответил вовремя") from error
        raise


async def cancel(email: str, password: str, task_id: str) -> dict:
    if not available():
        raise EiosError("ЭИОС временно недоступен")
    # Номер заявки — число (старая разметка) или GUID (новая): буквы a–f и дефисы не выбрасываем.
    task_id = re.sub(r"[^0-9A-Fa-f-]", "", str(task_id or ""))[:64]
    if not task_id:
        raise EiosError("Нет идентификатора заявки")
    async def run(s):
        await _authed_cert_page(s, email, password)
        try:
            after = await _post(s, CERT_URL, {"action": "1", "taskId": task_id})
        except EiosError as error:
            raise _SubmissionError("Не удалось подтвердить отмену справки") from error
        if await _needs_login(after):
            raise EiosAuthError("Сессия истекла, попробуйте снова")
        return {"ok": True, "orders": await _all_orders(s, await _get(s, CERT_URL))}
    return await _run_with_session(run)


# ---------- оценки за семестр ----------
def _span(cell, name: str) -> int:
    """rowspan/colspan ячейки; мусор в атрибуте трактуем как 1."""
    try:
        return max(1, int(cell.get(name, 1)))
    except (TypeError, ValueError):
        return 1


def _table_matrix(table) -> list:
    """Таблица как ровная матрица строк с учётом rowspan/colspan.

    Зачем: в зачётной книге ЭИОС ячейка «Дисциплина» объединена по нескольким
    строкам (экзамен, зачёт, курсовая по одному предмету). Если читать только
    `<td>` текущей строки, то в строках-продолжениях колонки съезжают влево —
    и оценка приписывается ЧУЖОЙ дисциплине (предметы «склеиваются», средний
    балл считается не по тем оценкам). Здесь протягиваем объединённые ячейки вниз.
    """
    matrix = []
    pending = {}  # индекс колонки -> [текст, сколько строк ещё занимает]
    for row in table.find_all("tr"):
        cells = row.find_all(["td", "th"])
        out, col, index = [], 0, 0
        while True:
            if col in pending:  # колонка занята ячейкой из строки выше
                text, left = pending[col]
                out.append(text)
                if left - 1 > 0:
                    pending[col] = [text, left - 1]
                else:
                    pending.pop(col)
                col += 1
                continue
            if index >= len(cells):
                break
            cell = cells[index]
            index += 1
            text = cell.get_text(" ", strip=True)
            rowspan, colspan = _span(cell, "rowspan"), _span(cell, "colspan")
            for _ in range(colspan):
                out.append(text)
                if rowspan > 1:
                    pending[col] = [text, rowspan - 1]
                col += 1
        matrix.append(out)
    return matrix


def _parse_grades_table(html_text: str) -> list:
    """Разбор таблицы зачётной книги ЭИОС ПО ЗАГОЛОВКАМ столбцов.
    Реальная шапка: Дисциплина | Период контроля | Вид контроля | Отметка | Преподаватели | Зачётная книга | Учебные годы | Компетенции."""
    out = []
    if not _HAVE_BS4:
        return out
    soup = BeautifulSoup(html_text, "html.parser")
    for tbl in soup.find_all("table"):
        matrix = _table_matrix(tbl)
        if not matrix:
            continue
        header = [text.lower() for text in matrix[0]]

        def col(*keys):
            for i, h in enumerate(header):
                if any(k in h for k in keys):
                    return i
            return None

        ci_disc = col("дисциплин", "предмет")
        ci_mark = col("отметк", "оценк", "балл")
        if ci_disc is None or ci_mark is None:
            continue  # не таблица оценок
        ci_period = col("период", "семестр")
        ci_control = col("вид контр")  # не "контрол" — иначе ловит «Период контроля»
        ci_teacher = col("преподав")
        for cells in matrix[1:]:
            if ci_disc >= len(cells) or ci_mark >= len(cells):
                continue
            disc, mark = cells[ci_disc], cells[ci_mark]
            if not disc or not mark:
                continue
            out.append({
                "discipline": disc,
                "mark": mark,
                "semester": cells[ci_period] if ci_period is not None and ci_period < len(cells) else "",
                "controlType": cells[ci_control] if ci_control is not None and ci_control < len(cells) else "",
                "teacher": cells[ci_teacher] if ci_teacher is not None and ci_teacher < len(cells) else "",
            })
    return out


def _grades_index(index: str) -> tuple[list, str | None]:
    """Оценки со страницы «Оценки» и ссылка на зачётную книгу — один синхронный проход (вызывается в потоке)."""
    book_url = None
    if _HAVE_BS4:
        soup = BeautifulSoup(index, "html.parser")
        for a in soup.find_all("a", href=True):
            t = a.get_text(" ", strip=True).lower()
            if "книг" in t and ("зачет" in t or "зачёт" in t):  # «Зачётная книга № ...»
                book_url = a["href"]
                break
        if not book_url:
            for a in soup.find_all("a", href=True):
                if re.search(r"/otsenki/\d+/?$", a["href"]):
                    book_url = a["href"]
                    break
    return _parse_grades_table(index), book_url


async def semester_grades(email: str, password: str) -> list:
    """Оценки за семестр из зачётной книги ЭИОС (sibsutis.ru/students/eios/otsenki/)."""
    if not available():
        raise EiosError("ЭИОС временно недоступен")
    async def run(s):
        await _login(s, email, password)
        try:
            index = await _get(s, GRADES_URL)
        except aiohttp.ClientError as e:
            raise EiosError(f"Не удалось открыть страницу оценок: {e}") from e
        if await _needs_login(index):
            raise EiosAuthError("Неверный логин или пароль ЭИОС")
        rows, book_url = await _off(_grades_index, index)
        if not rows and book_url:
            url = urljoin(GRADES_URL, book_url)
            if urlsplit(url).scheme != "https" or urlsplit(url).netloc != urlsplit(BASE).netloc:
                raise EiosError("Некорректная ссылка на зачётную книгу ЭИОС")
            try:
                book = await _get(s, url)
                if await _needs_login(book):
                    raise EiosAuthError("Сессия истекла, попробуйте снова")
                rows = await _off(_parse_grades_table, book)
            except aiohttp.ClientError as e:
                raise EiosError(f"Не удалось открыть зачётную книгу: {e}") from e
        return rows
    return await _run_with_session(run, readonly=True)
