"""
Привязка почты к аккаунту: «ввели адрес → письмо с кодом → ввели код».

Почта в профиле (users.py) — просто текстовое поле: вписать можно любой адрес, чужой в том числе.
Здесь адрес подтверждается владением ящиком: человек получает письмо с шестизначным кодом и
вводит его в приложении. Подтверждение хранится в самой записи пользователя
(users.email_verified_at) и сбрасывается, как только адрес в профиле сменился.

Правила отправки — чтобы сервис не превращали в рассылку:
- одному аккаунту — письмо не чаще раза в минуту и не больше пяти за час;
- на один адрес (со всех аккаунтов) — тоже не больше пяти за час;
- код живёт 10 минут, попыток ввода — не больше пяти. В базе лежит его отпечаток (HMAC), не сам код;
- адрес в базе зашифрован, как и остальная почта в users.py.

Письмо уходит через SMTP (на сервере — postfix). Пока MAIL_HOST не задан, привязка отвечает
«почта пока не подключена», и приложение не показывает экран привязки.
"""

from __future__ import annotations

import hashlib
import hmac
import logging
import os
import re
import secrets
import smtplib
import sqlite3
import string
import time
from datetime import datetime, timezone
from email.message import EmailMessage
from email.utils import format_datetime, make_msgid
from typing import Any, Callable, Mapping, Optional

import field_crypto
import sqlite_db
import users

log = logging.getLogger("native-api.email_bind")

_STATE: dict[str, Any] = {"db_path": "", "sender": None, "code_key": None}

# (кому, тема, текст, html). Отправка синхронная: маршрут, который зовёт start, работает в потоке.
Sender = Callable[[str, str, str, str], None]

CODE_MINUTES = 10
ATTEMPTS = 5
RESEND_SECONDS = 60
HOUR = 3600
HOUR_LIMIT = 5
SEND_SECONDS = 15
SUBJECT = "Код для привязки почты — Timora"
SIGNIN_SUBJECT = "Код для входа — Timora"
# Вход по почте — одноразовый код вместо пароля. Новое устройство заводится за пару секунд, поэтому
# кроме личных лимитов (одно письмо в минуту, пять в час) есть два общих: не больше SIGNIN_BURST_LIMIT
# писем входа на всех за SIGNIN_BURST_WINDOW секунд — иначе сервис превращают в рассылку; и после
# SIGNIN_ADDRESS_FAILS неверных кодов по одному адресу за час вход по нему закрыт до конца часа.
SIGNIN_BURST_LIMIT, SIGNIN_BURST_WINDOW = 40, 10 * 60
SIGNIN_ADDRESS_FAILS = 10

# Слова письма для двух случаев: привязка почты к профилю и вход по почте.
_WORDS = {
    "bind": {
        "subject": SUBJECT, "title": "Привязка почты",
        "intro_text": "Вы привязываете эту почту к аккаунту Timora. Введите этот код в приложении:",
        "intro_html": 'Вы привязываете эту почту к аккаунту <span class="t-ink" style="color:#141414;'
                      'font-weight:600;">Timora</span>. Введите код в приложении:',
        "warn_text": "Никому его не называйте — даже если просят «из поддержки»: сотрудникам Timora код не нужен",
        "warn_tail": " — даже если просят «из поддержки». Сотрудникам Timora он не нужен.",
        "ignore": "Если вы ничего не привязывали, просто игнорируйте письмо: без кода ничего не изменится.",
    },
    "signin": {
        "subject": SIGNIN_SUBJECT, "title": "Вход в Timora",
        "intro_text": "Вы входите в Timora по этой почте. Введите этот код в приложении:",
        "intro_html": 'Вы входите в <span class="t-ink" style="color:#141414;font-weight:600;">Timora</span>'
                      ' по этой почте. Введите код в приложении:',
        "warn_text": "Никому его не называйте — даже если просят «из поддержки»: с кодом можно войти "
                     "в ваш аккаунт, сотрудникам Timora он не нужен",
        "warn_tail": " — даже если просят «из поддержки». С его помощью можно войти в ваш аккаунт, "
                     "сотрудникам Timora он не нужен.",
        "ignore": "Если вы не пытались войти в Timora, просто игнорируйте письмо: "
                  "без кода в аккаунт никто не войдёт.",
    },
}

# Буквы латиницей, цифры и «.-_+%» в имени, обычный домен. Без кавычек, запятых и не-ASCII:
# такие символы меняют разбор адреса при отправке, а поедет письмо не туда, куда ввели.
_ADDRESS = re.compile(r"^[A-Za-z0-9](?:[A-Za-z0-9._%+-]*[A-Za-z0-9])?"
                      r"@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+$")

SITE = "https://timoraspace.dev"
# Та же система, что в оформлении приложения (Timora.Color): светлый фон #F6F6F7, белая карточка,
# чёрный «чернильный» текст и перевёрнутая тёмная тема. Шрифт — системный: письма не грузят свои.
FONT = ("-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,'Helvetica Neue',Arial,"
        "sans-serif")

# Подстановки через string.Template: в письме есть CSS со скобками, .format() их бы трогал.
TEXT = string.Template("""Здравствуйте!

$intro_text

    $code

Код действует $minutes $unit. $warn_text.

$ignore

— Timora, timoraspace.dev
""")

# Письмо в стиле Timora. Всё нарисовано средствами CSS, без картинок: логотип виден и тогда,
# когда почтовая программа не загрузила изображения, и в письме нет ни одного внешнего запроса.
# Знак — календарь с галочкой, как на значке приложения. Код — одним словом без пробелов:
# долгое нажатие в почте копирует ровно «012345».
HTML = string.Template("""<!doctype html>
<html lang="ru">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<meta name="supported-color-schemes" content="light dark">
<title>$subject</title>
<style>
  @media only screen and (prefers-color-scheme: dark) {
    .t-page { background-color: #101012 !important; }
    .t-card { background-color: #17171a !important; }
    .t-ink { color: #f2f2f4 !important; }
    .t-muted { color: #9a9aa2 !important; }
    .t-line { background-color: #212127 !important; }
    .t-code { background-color: #f2f2f4 !important; }
    .t-code-digits { color: #101012 !important; }
    .t-mark { background-color: #101012 !important; border-color: #f2f2f4 !important; }
    .t-mark-bar, .t-mark-ring { background-color: #f2f2f4 !important; }
    .t-mark-check { color: #f2f2f4 !important; }
    .t-link { color: #f2f2f4 !important; }
  }
</style>
</head>
<body class="t-page" style="margin:0;padding:0;background-color:#f6f6f7;-webkit-text-size-adjust:100%;">
  <div style="display:none;font-size:1px;line-height:1px;max-height:0;max-width:0;opacity:0;overflow:hidden;">Код: $code. Действует $minutes $unit.</div>
  <table role="presentation" class="t-page" width="100%" cellspacing="0" cellpadding="0" border="0" style="background-color:#f6f6f7;">
    <tr>
      <td align="center" style="padding:28px 16px 32px;">
        <table role="presentation" width="100%" cellspacing="0" cellpadding="0" border="0" style="max-width:440px;">
          <tr>
            <td style="padding:0 4px 16px;font-size:0;line-height:1;">
              <div style="display:inline-block;vertical-align:middle;">
                <div style="height:6px;font-size:0;line-height:0;">
                  <div class="t-mark-ring" style="display:inline-block;width:3px;height:6px;margin-left:5px;border-radius:2px;background-color:#141414;"></div>
                  <div class="t-mark-ring" style="display:inline-block;width:3px;height:6px;margin-left:11px;border-radius:2px;background-color:#141414;"></div>
                </div>
                <div class="t-mark" style="width:28px;height:28px;border:3px solid #141414;border-radius:9px;box-sizing:border-box;background-color:#f6f6f7;">
                  <div class="t-mark-bar" style="height:3px;margin:-3px -3px 0;border-radius:6px 6px 0 0;background-color:#141414;font-size:0;line-height:0;">&nbsp;</div>
                  <div class="t-mark-check" style="height:19px;font:bold 14px/20px $font;color:#141414;text-align:center;">&#10003;</div>
                </div>
              </div>
              <span class="t-ink" style="display:inline-block;vertical-align:middle;margin-left:10px;font:700 20px/1 $font;letter-spacing:-0.3px;color:#141414;">Timora</span>
            </td>
          </tr>
          <tr>
            <td>
              <table role="presentation" class="t-card" width="100%" cellspacing="0" cellpadding="0" border="0" style="background-color:#ffffff;border-radius:20px;">
                <tr>
                  <td style="padding:28px 24px 24px;">
                    <h1 class="t-ink" style="margin:0 0 8px;font:600 22px/1.3 $font;color:#141414;">$title</h1>
                    <p class="t-muted" style="margin:0;font:400 15px/1.5 $font;color:#6e6e73;">$intro_html</p>
                    <div class="t-code" style="margin:18px 0 12px;padding:19px 10px 20px;border-radius:16px;background-color:#141414;text-align:center;">
                      <div class="t-code-digits" style="font:600 32px/1.2 $font;letter-spacing:10px;text-indent:10px;color:#ffffff;font-variant-numeric:tabular-nums;">$code</div>
                    </div>
                    <p class="t-muted" style="margin:0;font:400 13px/1.5 $font;color:#6e6e73;">Код действует <span class="t-ink" style="color:#141414;font-weight:600;">$minutes&#160;$unit</span>. Потом можно запросить новый в приложении.</p>
                    <div class="t-line" style="height:1px;margin:20px 0 16px;background-color:#f2f2f3;font-size:0;line-height:0;">&nbsp;</div>
                    <p class="t-muted" style="margin:0;font:400 13px/1.55 $font;color:#6e6e73;"><span class="t-ink" style="color:#141414;font-weight:600;">Никому не называйте код</span>$warn_tail</p>
                  </td>
                </tr>
              </table>
            </td>
          </tr>
          <tr>
            <td class="t-muted" style="padding:18px 20px 0;font:400 13px/1.55 $font;color:#6e6e73;text-align:center;">
              $ignore<br>
              <a href="$site" class="t-link" style="color:#141414;font-weight:600;text-decoration:none;">timoraspace.dev</a>
            </td>
          </tr>
        </table>
      </td>
    </tr>
  </table>
</body>
</html>
""")


class EmailError(Exception):
    """Ошибка, которую можно показать человеку как есть."""

    def __init__(self, message: str, status: int = 400, retry_after: int = 0):
        super().__init__(message)
        self.status = status
        self.retry_after = retry_after


def normalize(email: Any) -> str:
    return field_crypto.normalize(email)


def valid(email: str) -> bool:
    """Пригоден ли адрес для письма: строже, чем поле профиля (там опечатка просто не сохраняется)."""
    local, _, domain = email.rpartition("@")
    labels = domain.split(".")
    return (len(email) <= 254 and len(local) <= 64 and ".." not in email and bool(_ADDRESS.match(email))
            and all(len(label) <= 63 for label in labels))


# ── Письмо ──────────────────────────────────────────────────────────────────

def _unit(count: int) -> str:
    """10 минут, 21 минута, 2 минуты."""
    if count % 10 == 1 and count % 100 != 11:
        return "минута"
    if 2 <= count % 10 <= 4 and not 12 <= count % 100 <= 14:
        return "минуты"
    return "минут"


def letter(code: str, minutes: int = CODE_MINUTES, purpose: str = "bind") -> tuple[str, str]:
    values = {**_WORDS[purpose], "code": code, "minutes": minutes, "unit": _unit(minutes),
              "font": FONT, "site": SITE}
    return (TEXT.substitute(values), HTML.substitute(values))


def smtp_sender(environ: Optional[Mapping[str, str]] = None) -> Optional[Sender]:
    """Отправка через SMTP. Без MAIL_HOST возвращает None — почта не подключена.

    MAIL_HOST, MAIL_PORT (по умолчанию 25), MAIL_FROM (по умолчанию noreply@timoraspace.dev),
    MAIL_HELO — имя, которым сервер представляется; MAIL_USER и MAIL_PASSWORD — если SMTP требует вход;
    MAIL_TLS — «starttls» или «ssl», для своего postfix на localhost не нужен.
    """
    env = os.environ if environ is None else environ
    host = (env.get("MAIL_HOST") or "").strip()
    if not host:
        return None
    port = int(env.get("MAIL_PORT") or "25")
    sender = (env.get("MAIL_FROM") or "").strip() or "Timora <noreply@timoraspace.dev>"
    user, password = env.get("MAIL_USER") or "", env.get("MAIL_PASSWORD") or ""
    tls = (env.get("MAIL_TLS") or "").strip().lower()
    helo = (env.get("MAIL_HELO") or "").strip() or None
    domain = sender.rpartition("@")[2].rstrip(">").strip()

    def send(to: str, subject: str, text: str, html: str) -> None:
        message = EmailMessage()
        message["From"], message["To"], message["Subject"] = sender, to, subject
        message["Date"] = format_datetime(datetime.now(timezone.utc))
        message["Message-ID"] = make_msgid(domain=domain)
        message.set_content(text)
        message.add_alternative(html, subtype="html")
        kind = smtplib.SMTP_SSL if tls == "ssl" else smtplib.SMTP
        with kind(host, port, local_hostname=helo, timeout=SEND_SECONDS) as client:
            if tls == "starttls":
                client.starttls()
            if user:
                client.login(user, password)
            client.send_message(message)

    return send


def enabled() -> bool:
    return bool(_STATE.get("sender"))


# ── База ────────────────────────────────────────────────────────────────────

def configure(db_path: str, sender: Optional[Sender] = None) -> None:
    _STATE["db_path"] = db_path or ""
    _STATE["sender"] = smtp_sender() if sender is None else sender
    _STATE["code_key"] = None
    connection = _connection()
    if not connection:
        return
    try:
        connection.executescript(
            """
            CREATE TABLE IF NOT EXISTS email_codes(
                user_id TEXT PRIMARY KEY,
                email TEXT NOT NULL,
                code_hash TEXT NOT NULL,
                attempts INTEGER NOT NULL DEFAULT 0,
                created_at REAL NOT NULL,
                expires_at REAL NOT NULL);
            CREATE TABLE IF NOT EXISTS email_sends(
                user_id TEXT NOT NULL,
                email_idx TEXT NOT NULL,
                at REAL NOT NULL);
            CREATE INDEX IF NOT EXISTS idx_email_sends_user ON email_sends(user_id, at);
            CREATE INDEX IF NOT EXISTS idx_email_sends_email ON email_sends(email_idx, at);
            CREATE TABLE IF NOT EXISTS email_signin_fails(
                email_idx TEXT NOT NULL,
                at REAL NOT NULL);
            CREATE INDEX IF NOT EXISTS idx_email_signin_fails_email ON email_signin_fails(email_idx, at);
            """
        )
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path") or ""
    if not path:
        return None
    try:
        return sqlite_db.connect(path, timeout=10)
    except sqlite3.Error as error:
        log.warning("email_bind: db unavailable: %r", error)
        return None


def _digest(user_id: str, email: str, code: str) -> str:
    # Ключ выводим при первом обращении: users.configure() вызывается позже, чем email_bind.configure().
    key = _STATE.get("code_key")
    if key is None:
        key = _STATE["code_key"] = users.derived_key(b"email-bind-code") or os.urandom(32)
    return hmac.new(key, f"{user_id}\x00{email}\x00{code}".encode(), hashlib.sha256).hexdigest()


def _retry_after(seconds: float) -> int:
    return max(1, int(seconds) + 1)


# ── Запрос и подтверждение кода ─────────────────────────────────────────────

def start(user_id: str, email: str, at: Optional[float] = None) -> dict[str, Any]:
    """Высылает код на адрес. Один аккаунт — один ждущий код: новое письмо заменяет прежнее."""
    address = normalize(email)
    if not valid(address):
        raise EmailError("Похоже, в адресе опечатка. Проверьте его и попробуйте ещё раз.")
    current = users.profile_by_id(user_id) or {}
    if current.get("emailVerified") and normalize(current.get("email")) == address:
        if not enabled():
            raise EmailError("Отправка писем пока не настроена. Попробуйте позже.", 503)
        return {"sent": False, "already": True}
    return _start(user_id, address, at)


def start_signin(device: str, email: str, at: Optional[float] = None) -> dict[str, Any]:
    address = normalize(email)
    if not valid(address):
        raise EmailError("Похоже, в адресе опечатка. Проверьте его и попробуйте ещё раз.")
    return _start(f"signin:{device}", address, at, purpose="signin")


def _start(user_id: str, address: str, at: Optional[float], *, purpose: str = "bind") -> dict[str, Any]:
    sender = _STATE.get("sender")
    if not sender:
        raise EmailError("Отправка писем пока не настроена. Попробуйте позже.", 503)
    connection = _connection()
    if not connection or not user_id:
        raise EmailError("Не получилось сохранить код. Попробуйте позже.", 503)
    now = time.time() if at is None else at
    code = f"{secrets.randbelow(1_000_000):06d}"
    try:
        connection.execute("BEGIN IMMEDIATE")
        pending = connection.execute("SELECT created_at FROM email_codes WHERE user_id=?", (user_id,)).fetchone()
        if pending and now - pending["created_at"] < RESEND_SECONDS:
            raise EmailError("Письмо уже отправлено. Новое можно запросить через минуту.", 429,
                             _retry_after(RESEND_SECONDS - (now - pending["created_at"])))
        if purpose == "signin":
            # Общий клапан: устройства бесплатные, личные лимиты здесь ничего не сдерживают.
            burst = connection.execute("SELECT count(*) FROM email_sends WHERE user_id LIKE 'signin:%' AND at>=?",
                                       (now - SIGNIN_BURST_WINDOW,)).fetchone()[0]
            if burst >= SIGNIN_BURST_LIMIT:
                raise EmailError("Слишком много писем входа прямо сейчас. Попробуйте через пару минут.", 429,
                                 _retry_after(SIGNIN_BURST_WINDOW))
        connection.execute("DELETE FROM email_sends WHERE at<?", (now - HOUR,))
        index = field_crypto.blind(address, "email_bind")
        mine = connection.execute("SELECT at FROM email_sends WHERE user_id=? ORDER BY at", (user_id,)).fetchall()
        theirs = connection.execute("SELECT at FROM email_sends WHERE email_idx=? ORDER BY at", (index,)).fetchall()
        if len(mine) >= HOUR_LIMIT:
            raise EmailError("Слишком много писем за час. Попробуйте позже.", 429, _retry_after(mine[0]["at"] + HOUR - now))
        if len(theirs) >= HOUR_LIMIT:
            raise EmailError("На этот адрес пришло слишком много писем. Попробуйте через час.", 429,
                             _retry_after(theirs[0]["at"] + HOUR - now))
        connection.execute(
            "INSERT INTO email_codes(user_id, email, code_hash, attempts, created_at, expires_at) VALUES(?,?,?,0,?,?) "
            "ON CONFLICT(user_id) DO UPDATE SET email=excluded.email, code_hash=excluded.code_hash, attempts=0, "
            "created_at=excluded.created_at, expires_at=excluded.expires_at",
            (user_id, field_crypto.seal(address), _digest(user_id, address, code), now, now + CODE_MINUTES * 60),
        )
        connection.execute("INSERT INTO email_sends(user_id, email_idx, at) VALUES(?,?,?)", (user_id, index, now))
        connection.commit()
    except sqlite3.Error as error:
        connection.rollback()
        log.warning("email_bind: start failed: %r", error)
        raise EmailError("Не получилось сохранить код. Попробуйте позже.", 503) from None
    finally:
        connection.close()

    text, html = letter(code, purpose=purpose)
    try:
        sender(address, _WORDS[purpose]["subject"], text, html)
    except Exception as error:
        # Код, до которого письмо не дошло, подтверждать нельзя — убираем, чтобы человек сразу запросил новый.
        log.warning("email_bind: письмо не ушло: %s", type(error).__name__)
        _forget_code(user_id, now)
        raise EmailError("Письмо отправить не получилось. Проверьте адрес и попробуйте ещё раз.", 502) from None
    return {"sent": True, "resendAfter": RESEND_SECONDS}


def confirm(user_id: str, email: str, code: str, at: Optional[float] = None) -> None:
    """Сверяет код и, если он верный, сохраняет адрес в профиль как подтверждённый."""
    address = normalize(email)
    _consume(user_id, address, code, at)
    if not users.confirm_email(user_id, address, at):
        raise EmailError("Не получилось сохранить почту. Попробуйте позже.", 503)


def confirm_signin(device: str, email: str, code: str, at: Optional[float] = None) -> str:
    account = _consume(f"signin:{device}", normalize(email), code, at, device=device)
    if not account:
        raise EmailError("Не удалось открыть аккаунт. Попробуйте позже.", 503)
    return account


def _consume(user_id: str, address: str, code: str, at: Optional[float], *, device: str = "") -> Optional[str]:
    entered = (code or "").strip()
    if not valid(address) or not entered:
        raise EmailError("Код неверный. Проверьте письмо и попробуйте ещё раз.")
    connection = _connection()
    if not connection or not user_id:
        raise EmailError("Не получилось подтвердить почту. Попробуйте позже.", 503)
    now = time.time() if at is None else at
    try:
        connection.execute("BEGIN IMMEDIATE")
        row = connection.execute("SELECT * FROM email_codes WHERE user_id=?", (user_id,)).fetchone()
        if not row or normalize(row["email"]) != address:
            raise EmailError("На этот адрес не запрашивали код. Запросите и проверьте письмо.")
        if device:
            # Устройства бесплатные, счётчик попыток у каждого свой — поэтому неверные коды считаем по адресу.
            connection.execute("DELETE FROM email_signin_fails WHERE at<?", (now - HOUR,))
            misses = connection.execute(
                "SELECT at FROM email_signin_fails WHERE email_idx=? ORDER BY at",
                (field_crypto.blind(address, "email_bind"),)).fetchall()
            if len(misses) >= SIGNIN_ADDRESS_FAILS:
                raise EmailError("Слишком много неверных попыток входа. Попробуйте через час.", 429,
                                 _retry_after(misses[0]["at"] + HOUR - now))
        if now >= row["expires_at"]:
            connection.execute("DELETE FROM email_codes WHERE user_id=?", (user_id,))
            connection.commit()
            raise EmailError("Код больше не действует. Запросите новый.", 410)
        if row["attempts"] >= ATTEMPTS:
            connection.execute("DELETE FROM email_codes WHERE user_id=?", (user_id,))
            connection.commit()
            raise EmailError("Слишком много неверных попыток. Запросите новый код.", 410)
        if not hmac.compare_digest(_digest(user_id, address, entered), row["code_hash"]):
            if device:
                connection.execute("INSERT INTO email_signin_fails(email_idx, at) VALUES(?,?)",
                                   (field_crypto.blind(address, "email_bind"), now))
            connection.execute("UPDATE email_codes SET attempts=attempts+1 WHERE user_id=?", (user_id,))
            connection.commit()
            raise EmailError("Код неверный. Проверьте письмо и попробуйте ещё раз.")
        account = None
        if device:
            try:
                account = users.sign_in_verified_email(connection, device, address, now)
            except users.EmailAccountConflict:
                connection.execute("DELETE FROM email_codes WHERE user_id=?", (user_id,))
                connection.commit()
                raise EmailError("Не удалось выбрать аккаунт для этого адреса. Войдите прежним способом и проверьте почту в профиле.", 409) from None
        connection.execute("DELETE FROM email_codes WHERE user_id=?", (user_id,))
        connection.commit()
        return account
    except sqlite3.Error as error:
        connection.rollback()
        log.warning("email_bind: confirm failed: %r", error)
        raise EmailError("Не получилось подтвердить почту. Попробуйте позже.", 503) from None
    finally:
        connection.close()

def _forget_code(user_id: str, created_at: float) -> None:
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("DELETE FROM email_codes WHERE user_id=? AND created_at=?", (user_id, created_at))
        connection.commit()
    except sqlite3.Error as error:
        log.warning("email_bind: forget code failed: %r", error)
    finally:
        connection.close()
