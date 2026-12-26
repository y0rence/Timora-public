"""Личный кабинет НГМУ (ngmu.ru) — официальный заказ справок.

У НГМУ, в отличие от СибГУТИ, нет отдельной страницы ЭИОС с формой заказа: справка
заказывается в личном кабинете на ngmu.ru («список приказов» → «заказать справку»,
скан приходит электронно). Вход в кабинет — через общий портал ССО вуза
(auth2.ngmu.ru, LemonLDAP::NG), это те же учётные данные, что и у ЭИОС НГМУ
(cdo.ngmu.ru), поэтому студент вводит их один раз.

Маршрут полностью официальный: обычная форма входа ССО (проверено 03.12.2026 — на
POST портал отвечает обычной страницей «неверные учётные данные», без капчи) и
обычная форма заявки в кабинете. Ничего не обходим и никакую защиту не снимаем —
входим учётными данными самого студента, как он делает это в браузере.

Правила надёжности — те же, что у ЭИОС СибГУТИ (eios_client.py):
  • заказ считается удавшимся, только если заявка реально появилась в списке
    (сравнение «до» и «после», общие функции из eios_client);
  • разметка кабинета — обычный HTML: парсер смотрит на подписи колонок, тексты
    ссылок и поля формы, а не на точную структуру страницы; если кабинет изменился,
    получаем честную ошибку, а не «отправлено» впустую;
  • логин и пароль наружу не уходят и в логи не пишутся.

Статус заявки переводится в этап общим certificate_stage() (native_api), он уже
умеет русские статусы.
"""
from __future__ import annotations

import logging
import re
from typing import Any
from urllib.parse import urljoin, urlsplit

import httpx
from bs4 import BeautifulSoup

# Опознавание новой заявки и разбор таблицы заявок — общие с ЭИОС СибГУТИ: правила
# («заявка появилась», скрытые ячейки в начале строки) одинаковые, держим одну реализацию.
from eios_client import _parse_orders
from eios_client import login_blocked, note_login_failure, note_login_success
import certificate_flow

log = logging.getLogger("native-api.ngmu-cert")

PORTAL = "https://ngmu.ru"
SSO_ENTRY = f"{PORTAL}/login"          # редиректит на портал ССО вуза с service=ngmu.ru
PORTAL_HOSTS = {"ngmu.ru", "new.ngmu.ru"}
SSO_HOST = "auth2.ngmu.ru"
UA = ("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 "
      "(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1")
TIMEOUT = httpx.Timeout(30, connect=10)

# Виды справок кабинета НГМУ (те же, что сервер показывал и раньше — /api/certificate-types).
CERT_TYPES = [
    "Справка об обучении",
    "Справка для военкомата",
    "Справка о периоде обучения",
]
MAX_AMOUNT = 4

# До электронного заказа сервер показывал виды с короткими id; старые сборки iOS могут
# прислать их в заказе — принимаем, но дальше работаем только с полными названиями.
_LEGACY_TYPE_IDS = {
    "study": "Справка об обучении",
    "military": "Справка для военкомата",
    "period": "Справка о периоде обучения",
}


def resolve_type(text: str) -> str | None:
    """Каноническое название вида: строка из CERT_TYPES или старый короткий id."""
    text = (text or "").strip()
    if text in CERT_TYPES:
        return text
    return _LEGACY_TYPE_IDS.get(text.lower())

# Страница приказов/справок в кабинете ищется по подписи ссылки: «список приказов»
# описан в инструкции НГМУ; «справк»/«заявк» — запасные подписи. «Нормативные документы»
# (публичный раздел сайта) исключаем, чтобы не уйти не туда.
_ORDER_LINK_TEXT = re.compile(r"приказ|справк|заявк", re.I)
_ORDER_LINK_EXCLUDE = re.compile(r"нормативн", re.I)
_ORDER_LINK_HREF = re.compile(r"prikaz|order|request|spravka|cert", re.I)


class NgmuCertError(Exception):
    """Кабинет НГМУ не ответил или не принял запрос."""


class NgmuCertAuthError(NgmuCertError):
    """Неверный логин/пароль или сессия кабинета не поднялась."""


class NgmuOrderUnconfirmed(NgmuCertError):
    """Запрос мог дойти до вуза, повторять его сразу нельзя."""


class NgmuOrderRejected(NgmuCertError):
    """НГМУ зарегистрировал заявку как отклонённую."""


def _new_client() -> httpx.AsyncClient:
    return httpx.AsyncClient(timeout=TIMEOUT, headers={"User-Agent": UA}, trust_env=False)


def _checked_url(url: str, hosts: set[str]) -> str:
    try:
        parsed = urlsplit(url)
        if (parsed.scheme == "https" and parsed.hostname in hosts and parsed.username is None
                and parsed.password is None and parsed.port in (None, 443)):
            return url
    except ValueError:
        pass
    raise NgmuCertError("Кабинет НГМУ вернул неожиданный адрес")


async def _request(client, method: str, url: str, *, hosts: set[str], data=None) -> httpx.Response:
    for _ in range(7):
        page = await client.request(method, _checked_url(url, hosts), data=data, follow_redirects=False)
        if not page.is_redirect:
            if not page.is_success:
                raise NgmuCertError("Кабинет НГМУ временно недоступен")
            return page
        location = page.headers.get("location")
        if not location or (method == "POST" and page.status_code in (307, 308)):
            break
        url, method, data = urljoin(str(page.url), location), "GET", None
    raise NgmuCertError("Кабинет НГМУ не завершил переход")


def _norm(text: str) -> str:
    return re.sub(r"\s+", " ", (text or "").replace("ё", "е")).strip().lower()


def _plain(value: Any) -> str:
    return re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", str(value or ""))).strip()


def _soup(html_text: str) -> BeautifulSoup:
    return BeautifulSoup(html_text or "", "html.parser")


def _has_password_field(page: str) -> bool:
    """Страница со входом (ССО или сайт вуза) содержит поле пароля; кабинет — нет."""
    return _soup(page).find("input", attrs={"type": "password"}) is not None


# ── вход через ССО вуза ─────────────────────────────────────────────────────

def _sso_hidden_fields(page: str) -> list[tuple[str, str]]:
    """Скрытые поля формы ССО (inProgress, url, skin, …) — как их отдаёт портал."""
    fields = []
    form = _soup(page).find("form", id="lform") or _soup(page).find("form")
    if form:
        for field in form.find_all("input", attrs={"type": "hidden"}):
            name = str(field.get("name") or "")
            if name:
                fields.append((name, str(field.get("value") or "")))
    return fields


async def _login(client: httpx.AsyncClient, login: str, password: str) -> httpx.Response:
    """Вход студента в кабинет через ССО вуза. На выходе — главная ngmu.ru под его сессией."""
    if login_blocked(login):
        # Подбор пароля через Timora не пропускаем: до вуза доходит не больше попыток,
        # чем разрешено (общий счётчик с ЭИОС СибГУТИ — защита одна на все входы).
        raise NgmuCertAuthError("Слишком много неверных входов. Попробуйте через несколько минут.")
    try:
        page = await _request(client, "GET", SSO_ENTRY, hosts=PORTAL_HOSTS | {SSO_HOST})
    except httpx.HTTPError as error:
        raise NgmuCertError("Кабинет НГМУ временно недоступен") from error
    if not _has_password_field(page.text):
        _checked_url(str(page.url), PORTAL_HOSTS)
        return page
    form = _soup(page.text).find("form", id="lform")
    if not form or not form.find("input", attrs={"name": "user"}) or not form.find("input", attrs={"name": "password"}):
        raise NgmuCertError("Портал входа НГМУ изменил форму авторизации")
    action = _checked_url(urljoin(str(page.url), form.get("action") or str(page.url)), {SSO_HOST})
    data = dict(_sso_hidden_fields(page.text))
    data["user"] = login.strip()
    data["password"] = password
    try:
        page = await _request(client, "POST", action, hosts=PORTAL_HOSTS | {SSO_HOST}, data=data)
    except httpx.HTTPError as error:
        raise NgmuCertError("Портал ССО НГМУ временно недоступен") from error
    if _has_password_field(page.text):
        note_login_failure(login)
        raise NgmuCertAuthError("Неверный логин или пароль кабинета НГМУ")
    _checked_url(str(page.url), PORTAL_HOSTS)
    note_login_success(login)
    return page


# ── страница приказов и форма заказа ────────────────────────────────────────

def _orders_link(page: str) -> str:
    """Ссылка на «список приказов» из меню кабинета; пусто — не нашли."""
    candidates: list[tuple[int, str]] = []
    for link in _soup(page).find_all("a", href=True):
        href = str(link.get("href") or "").strip()
        text = _plain(link.get_text(" "))
        if not href or href.startswith(("#", "javascript:")):
            continue
        if _ORDER_LINK_EXCLUDE.search(text):
            continue
        matched = _ORDER_LINK_TEXT.search(text) or _ORDER_LINK_HREF.search(href)
        if not matched:
            continue
        priority = 0 if _ORDER_LINK_TEXT.match(text) and "приказ" in _norm(text) else 1
        candidates.append((priority, href))
    if not candidates:
        return ""
    candidates.sort(key=lambda item: item[0])
    return candidates[0][1]


def _find_order_form(page: str):
    """Принимаем только однозначную форму заказа."""
    matches = []
    for form in _soup(page).find_all("form", method=re.compile("^post$", re.I)):
        for select in form.find_all("select", attrs={"name": True}):
            if not select.has_attr("disabled") and any(_type_option(select, kind) for kind in CERT_TYPES):
                matches.append((form, select))
    return matches[0] if len(matches) == 1 else (None, None)


def _type_option(select, kind: str) -> str | None:
    """value варианта формы, соответствующего выбранному виду справки. Без выбора вида
    (нет списка в форме) возвращаем None — заказ вслепую не отправляем."""
    if select is None:
        return None
    wanted = _norm(kind)
    for option in select.find_all("option"):
        text = _plain(option.get_text(" "))
        value = str(option.get("value", text))
        if wanted and value and _norm(text) == wanted and not option.has_attr("disabled"):
            return value
    return None


def _amount_field(form) -> Any:
    """Поле количества: по имени (amount/kol/count/экз) или числовой ввод."""
    for field in form.find_all(["input", "select"]):
        name = _norm(str(field.get("name") or ""))
        if any(word in name for word in ("amount", "kol", "count", "quant", "ekz", "экз")):
            return field
    for field in form.find_all("input"):
        if str(field.get("type") or "").lower() in {"number", "range"}:
            return field
    return None


def _form_data(form, amount: int) -> dict[str, str]:
    """Все поля формы (как их отправил бы браузер) с подставленным видом и количеством."""
    data: dict[str, str] = {}
    amount_input = _amount_field(form)
    for field in form.find_all(["input", "select", "textarea"]):
        name = str(field.get("name") or "")
        if not name or field is amount_input or field.has_attr("disabled"):
            continue
        if field.name == "select":
            option = field.find("option", selected=True) or field.find("option")
            data[name] = str(option.get("value") if option else "")
        elif field.name == "textarea":
            data[name] = field.get_text() or ""
        elif str(field.get("type") or "").lower() in {"submit", "button", "image", "file", "reset"}:
            continue
        elif field.get("type") in {"radio", "checkbox"} and not field.has_attr("checked"):
            continue
        else:
            data[name] = str(field.get("value") or "")
    if amount_input is not None and amount_input.name == "select":
        if not amount_input.get("name") or amount_input.has_attr("disabled"):
            raise NgmuCertError("Кабинет НГМУ изменил поле количества")
        option = next((opt for opt in amount_input.find_all("option")
                       if not opt.has_attr("disabled") and _norm(opt.get_text(" ")) == str(amount)), None)
        if option is None:
            raise NgmuCertError(f"Кабинет НГМУ не даёт заказать {amount} экз. — выберите меньше.")
        data[str(amount_input.get("name"))] = str(option.get("value") or amount)
    elif amount_input is not None:
        if not amount_input.get("name") or amount_input.has_attr("disabled"):
            raise NgmuCertError("Кабинет НГМУ изменил поле количества")
        if str(amount_input.get("max") or "").isdigit() and amount > int(amount_input["max"]):
            raise NgmuCertError("Кабинет НГМУ ограничивает количество экземпляров")
        data[str(amount_input.get("name"))] = str(amount)
    elif amount != 1:
        raise NgmuCertError("Форма НГМУ принимает один экземпляр за заявку")
    return data


# ── публичные операции: история и заказ ─────────────────────────────────────

async def _run(operation) -> Any:
    client = _new_client()
    try:
        return await operation(client)
    except httpx.HTTPError as error:
        raise NgmuCertError("Кабинет НГМУ временно недоступен") from error
    finally:
        await client.aclose()


async def _orders_page(client: httpx.AsyncClient, home: httpx.Response) -> httpx.Response:
    href = _orders_link(home.text)
    if not href:
        raise NgmuCertError("Кабинет НГМУ не открыл список приказов. Попробуйте позже или закажите на сайте вуза.")
    return await _request(client, "GET", urljoin(str(home.url), href), hosts=PORTAL_HOSTS)


def _history(page: httpx.Response) -> list[dict[str, str]]:
    if _has_password_field(page.text):
        raise NgmuCertError("Сессия кабинета НГМУ истекла. Откройте справки заново.")
    orders = _parse_orders(page.text, legacy=False)
    if orders:
        return orders
    soup = _soup(page.text)
    if re.search(r"нет (?:заявок|заказанных справок)|заявок (?:пока )?нет|заявки отсутствуют", _norm(soup.get_text(" "))):
        return []
    for table in soup.find_all("table"):
        rows = table.find_all("tr")
        if len(rows) != 1:
            continue
        headers = {_norm(cell.get_text(" ")) for cell in rows[0].find_all("th")}
        if "статус" in headers and headers.intersection({"вид справки", "тип справки"}):
            return []
    raise NgmuCertError("Не удалось прочитать историю справок НГМУ. Проверьте её в кабинете вуза.")


async def list_orders(login: str, password: str) -> list[dict[str, str]]:
    """Заявки кабинета: [{type, amount, created, updated, status, task_id}] — как у ЭИОС СибГУТИ."""
    async def run(client: httpx.AsyncClient):
        home = await _login(client, login, password)
        page = await _orders_page(client, home)
        return _history(page)
    return await _run(run)


async def order(login: str, password: str, type_text: str, amount: int = 1, *, on_submit=None) -> dict[str, Any]:
    """Заказ справки; ответ — свежий список заявок, где новая уже есть."""
    type_text = (type_text or "").strip()
    if type_text not in CERT_TYPES:
        raise NgmuCertError("Неизвестный вид справки")
    if not 1 <= amount <= MAX_AMOUNT:
        raise NgmuCertError("Некорректное количество экземпляров")

    async def run(client: httpx.AsyncClient):
        home = await _login(client, login, password)
        page = await _orders_page(client, home)
        before = _history(page)
        if any(_norm(item.get("type") or "") == _norm(type_text) and
               certificate_flow.stage(item.get("status", "")) in {"submitted", "processing"} for item in before):
            raise NgmuCertError("Заявка такого вида уже в работе. Проверьте её в списке справок.")
        form, type_select = _find_order_form(page.text)
        if form is None or str(form.get("method") or "").lower() != "post":
            raise NgmuCertError("Кабинет НГМУ не показал форму заказа справки. Попробуйте позже или закажите на сайте вуза.")
        option_value = _type_option(type_select, type_text)
        if option_value is None:
            raise NgmuCertError("Кабинет НГМУ не предлагает такой вид справки — выберите вид из списка.")
        data = _form_data(form, amount)
        type_name = str(type_select.get("name") or "") if type_select is not None else ""
        if not type_name:
            raise NgmuCertError("Кабинет НГМУ изменил поле вида справки")
        data[type_name] = option_value
        submit = form.find(["button", "input"], attrs={"type": "submit"})
        if submit is not None and str(submit.get("name") or ""):
            data[str(submit.get("name"))] = str(submit.get("value") or "")
        action = _checked_url(urljoin(str(page.url), form.get("action") or str(page.url)), PORTAL_HOSTS)
        previous = certificate_flow.baseline(before, type_text, amount)
        if on_submit:
            await on_submit(previous)
        try:
            await _request(client, "POST", action, hosts=PORTAL_HOSTS, data=data)
        except (httpx.HTTPError, NgmuCertError):
            log.info("ngmu certificate submit: checking history after an uncertain response")
        for _ in range(2):
            try:
                after = _history(await _request(client, "GET", str(page.url), hosts=PORTAL_HOSTS))
            except (httpx.HTTPError, NgmuCertError):
                continue
            found = certificate_flow.new_order(previous, after, type_text, amount)
            if found and certificate_flow.stage(found.get("status", "")) == "rejected":
                raise NgmuOrderRejected("Вуз отклонил заявку. Подробности доступны в истории справок.")
            if found:
                return {"ok": True, "orders": after}
        raise NgmuOrderUnconfirmed("Кабинет НГМУ не подтвердил заказ. Обновите историю перед повтором.")
    return await _run(run)
