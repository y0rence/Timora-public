"""
Вход через Google и Яндекс ID и проверка входа через Apple.

Google и Яндекс — обычный веб-OAuth через наш сервер, секреты приложения только здесь:
  1. приложение: POST /api/oauth/start {device_id, provider, purpose} → адрес страницы входа;
  2. приложение открывает его в системном окне (ASWebAuthenticationSession на iOS, Custom Tabs на Android);
  3. провайдер возвращает браузер на GET /api/oauth/<provider>/callback?code&state. Сервер меняет код
     на профиль (PKCE + client_secret) и отправляет браузер в приложение: timora://oauth/<provider>?state&code,
     где code — наш одноразовый код, а не код провайдера;
  4. приложение: POST /api/oauth/finish {device_id, state, code} — только тогда устройство привязывается
     к аккаунту Timora, а в ответ приходит профиль (имя, вуз, группа, подключения).

Почему привязка на шаге 4, а не в callback. Если бы сервер привязывал аккаунт сразу, злоумышленник мог бы
начать вход на своём телефоне и подсунуть ссылку жертве: жертва вошла бы в свой Google, а её профиль
достался бы чужому устройству. Одноразовый код уходит только в приложение на том телефоне, где человек
вошёл, и без него (и без токена сессии того устройства, которое начало вход) finish не сработает.

Apple: приложение присылает identityToken (JWT, подписан Apple) и сырой nonce. Подпись проверяем открытыми
ключами Apple (https://appleid.apple.com/auth/keys), aud — bundle id приложения, nonce — SHA-256 от сырого
значения. Только после такой проверки вход через Apple на НОВОМ устройстве открывает уже существующий профиль.

Env:
  GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET  клиент OAuth «Веб-приложение» в Google Cloud Console
  YANDEX_CLIENT_ID, YANDEX_CLIENT_SECRET  приложение на oauth.yandex.ru (платформа «Веб-сервисы»)
  OAUTH_PUBLIC_BASE                       https://mytimora.ru — адреса возврата, которые регистрируются у
                                          провайдеров: <base>/api/oauth/google/callback и …/yandex/callback
  OAUTH_APP_SCHEME                        timora — схема, по которой браузер возвращает в приложение
  APPLE_BUNDLE_IDS                        ru.timora.ios (через запятую) — допустимые aud в токене Apple
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import json
import logging
import os
import secrets
import sqlite3
import time
from typing import Any, Optional
from urllib.parse import urlencode

import httpx

import field_crypto
import sqlite_db
import users

log = logging.getLogger("native-api.social-auth")

PROVIDERS = ("google", "yandex")
# Колонка профиля (users), в которой лежит идентификатор человека у провайдера.
COLUMNS = {"google": "google_sub", "yandex": "yandex_id", "apple": "apple_user_id"}
TITLES = {"google": "Google", "yandex": "Яндекс ID", "apple": "Apple"}
PURPOSES = ("signin", "link")
STATE_TTL = 10 * 60          # столько живёт незавершённый вход
KEYS_TTL = 6 * 3600          # открытые ключи Apple и Google
LEEWAY = 120                 # расхождение часов, секунды

GOOGLE_AUTHORIZE = "https://accounts.google.com/o/oauth2/v2/auth"
GOOGLE_TOKEN = "https://oauth2.googleapis.com/token"
GOOGLE_KEYS = "https://www.googleapis.com/oauth2/v3/certs"
GOOGLE_ISSUERS = ("https://accounts.google.com", "accounts.google.com")
YANDEX_AUTHORIZE = "https://oauth.yandex.ru/authorize"
YANDEX_TOKEN = "https://oauth.yandex.ru/token"
YANDEX_INFO = "https://login.yandex.ru/info"
APPLE_KEYS = "https://appleid.apple.com/auth/keys"
APPLE_ISSUER = "https://appleid.apple.com"

_STATE: dict[str, Any] = {"db_path": ""}
# url набора ключей → (когда загружен, {kid: jwk}, когда последний раз искали неизвестный kid)
_KEYS: dict[str, tuple[float, dict[str, dict[str, Any]], float]] = {}


class AuthFailed(Exception):
    """Понятная человеку причина, по которой вход не удался (уходит в ответ как detail)."""

    def __init__(self, message: str, status: int = 400):
        super().__init__(message)
        self.status = status


# ── Настройки ───────────────────────────────────────────────────────────────

def _env(name: str) -> str:
    return os.environ.get(name, "").strip()


def client_id(provider: str) -> str:
    return _env(f"{provider.upper()}_CLIENT_ID")


def client_secret(provider: str) -> str:
    return _env(f"{provider.upper()}_CLIENT_SECRET")


def configured(provider: str) -> bool:
    return provider in PROVIDERS and bool(client_id(provider) and client_secret(provider))


def public_base() -> str:
    return (_env("OAUTH_PUBLIC_BASE") or "https://mytimora.ru").rstrip("/")


def redirect_uri(provider: str) -> str:
    """Адрес возврата фиксирован сервером: подменённый адрес увёл бы код авторизации на чужой ресурс."""
    return f"{public_base()}/api/oauth/{provider}/callback"


def app_scheme() -> str:
    return _env("OAUTH_APP_SCHEME") or "timora"


def apple_audiences() -> tuple[str, ...]:
    raw = _env("APPLE_BUNDLE_IDS") or "ru.timora.ios"
    return tuple(part.strip() for part in raw.split(",") if part.strip())


def status() -> dict[str, bool]:
    """Какие способы входа сервер готов принять — клиентам и утреннему отчёту."""
    return {"google": configured("google"), "yandex": configured("yandex"), "apple": True}


# ── Хранилище незавершённых входов ─────────────────────────────────────────

def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            "CREATE TABLE IF NOT EXISTS oauth_states("
            "state TEXT PRIMARY KEY, device_id TEXT NOT NULL, provider TEXT NOT NULL, purpose TEXT NOT NULL, "
            "verifier TEXT NOT NULL, created_at REAL NOT NULL, status TEXT NOT NULL DEFAULT 'pending', "
            "claim_hash TEXT, result TEXT, error TEXT)"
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
    except Exception as error:  # pragma: no cover - защита от битой БД
        log.warning("social-auth: db unavailable: %r", error)
        return None


def _b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def _unb64url(text: str) -> bytes:
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


def _hash(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()


def start(device_id: str, provider: str, purpose: str = "signin") -> dict[str, Any]:
    """Новый вход: адрес страницы провайдера. state одноразовый и принадлежит этому устройству."""
    if provider not in PROVIDERS:
        raise AuthFailed("Неизвестный способ входа.")
    if not configured(provider):
        # 404, а не 503: ключей провайдера на сервере просто нет — это не сбой (тревога «ошибки сервера» молчит).
        # Приложения iOS и Android на 404 и 503 одинаково пишут «Вход через … подключается и скоро заработает».
        raise AuthFailed(f"Вход через {TITLES[provider]} ещё не настроен на сервере.", status=404)
    purpose = purpose if purpose in PURPOSES else "signin"
    state = secrets.token_urlsafe(32)
    verifier = secrets.token_urlsafe(48)
    challenge = _b64url(hashlib.sha256(verifier.encode()).digest())
    sealed = field_crypto.seal_secret(verifier)
    connection = _connection()
    if not connection or not sealed:
        # Без USER_DATA_KEY незавершённый вход негде хранить зашифрованным — открытым текстом не храним.
        if connection:
            connection.close()
        raise AuthFailed("Сервер временно недоступен. Попробуйте позже.", status=503)
    try:
        now = time.time()
        # Старые незавершённые входы больше не нужны.
        connection.execute("DELETE FROM oauth_states WHERE created_at<?", (now - 3600,))
        connection.execute(
            "INSERT INTO oauth_states(state, device_id, provider, purpose, verifier, created_at) VALUES(?,?,?,?,?,?)",
            (state, device_id, provider, purpose, sealed, now))
        connection.commit()
    finally:
        connection.close()
    if provider == "google":
        query = {
            "client_id": client_id(provider), "redirect_uri": redirect_uri(provider), "response_type": "code",
            "scope": "openid email profile", "state": state, "code_challenge": challenge,
            "code_challenge_method": "S256", "prompt": "select_account", "access_type": "online",
        }
        url = f"{GOOGLE_AUTHORIZE}?{urlencode(query)}"
    else:
        query = {
            "response_type": "code", "client_id": client_id(provider), "redirect_uri": redirect_uri(provider),
            "state": state, "code_challenge": challenge, "code_challenge_method": "S256",
        }
        url = f"{YANDEX_AUTHORIZE}?{urlencode(query)}"
    return {"url": url, "state": state, "callbackScheme": app_scheme(), "expiresIn": STATE_TTL}


def _load_state(connection: sqlite3.Connection, state: str) -> Optional[sqlite3.Row]:
    if not state or len(state) > 128:
        return None
    return connection.execute("SELECT * FROM oauth_states WHERE state=?", (state,)).fetchone()


def _app_link(provider: str, **params: str) -> str:
    return f"{app_scheme()}://oauth/{provider}?{urlencode(params)}"


async def callback(provider: str, code: str, state: str, error: str = "") -> Optional[str]:
    """Возврат браузера от провайдера. Возвращает адрес для перехода в приложение (None — state чужой/устарел)."""
    if provider not in PROVIDERS:
        return None
    connection = _connection()
    if not connection:
        return None
    try:
        row = _load_state(connection, state)
        if not row or row["provider"] != provider or row["status"] != "pending" \
                or row["created_at"] < time.time() - STATE_TTL:
            return None
        verifier = field_crypto.open_secret(row["verifier"])
    finally:
        connection.close()

    if error or not code:
        # access_denied — человек нажал «Отмена» на странице провайдера.
        reason = "cancelled" if error in ("access_denied", "") else "failed"
        _finish_state(state, "error", error=reason)
        return _app_link(provider, state=state, error=reason)
    try:
        identity = await (_google_identity(code, verifier) if provider == "google"
                          else _yandex_identity(code, verifier))
    except AuthFailed as failure:
        log.warning("social-auth: %s exchange failed: %s", provider, failure)
        _finish_state(state, "error", error="failed")
        return _app_link(provider, state=state, error="failed")
    claim = secrets.token_urlsafe(32)
    _finish_state(state, "done", result=identity, claim_hash=_hash(claim))
    return _app_link(provider, state=state, code=claim)


def _finish_state(state: str, status: str, *, result: Optional[dict[str, Any]] = None,
                  claim_hash: str = "", error: str = "") -> None:
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            "UPDATE oauth_states SET status=?, result=?, claim_hash=?, error=? WHERE state=? AND status='pending'",
            (status, field_crypto.seal_secret(json.dumps(result, ensure_ascii=False)) if result else None,
             claim_hash or None, error or None, state))
        connection.commit()
    finally:
        connection.close()


def finish(device_id: str, state: str, claim: str) -> dict[str, Any]:
    """Приложение забирает результат входа. state и code — одноразовые, только для начавшего вход устройства."""
    connection = _connection()
    if not connection:
        raise AuthFailed("Сервер временно недоступен. Попробуйте позже.", status=503)
    try:
        connection.execute("BEGIN IMMEDIATE")
        row = _load_state(connection, state)
        if not row or row["device_id"] != device_id or row["created_at"] < time.time() - STATE_TTL:
            connection.rollback()
            raise AuthFailed("Вход устарел — попробуйте ещё раз.", status=410)
        if row["status"] == "pending":
            connection.rollback()
            raise AuthFailed("Вход ещё не завершён.", status=409)
        if row["status"] == "error":
            connection.execute("DELETE FROM oauth_states WHERE state=?", (state,))
            connection.commit()
            title = TITLES.get(row["provider"], "")
            raise AuthFailed("Вход отменён." if row["error"] == "cancelled"
                             else f"Не удалось войти через {title}. Попробуйте ещё раз.")
        if not claim or not hmac.compare_digest(row["claim_hash"] or "", _hash(claim)):
            connection.rollback()
            raise AuthFailed("Вход не подтверждён — попробуйте ещё раз.", status=403)
        identity = json.loads(field_crypto.open_secret(row["result"]) or "{}")
        provider, purpose = row["provider"], row["purpose"]
        connection.execute("DELETE FROM oauth_states WHERE state=?", (state,))
        connection.commit()
    finally:
        connection.close()
    return link(device_id, provider, identity, purpose)


# ── Привязка к общему профилю ───────────────────────────────────────────────

def link(device_id: str, provider: str, identity: dict[str, Any], purpose: str = "signin") -> dict[str, Any]:
    """Подтверждённый вход: устройство и идентификатор провайдера — в один профиль Timora.

    Вход (signin): если у человека уже есть аккаунт с этим Google/Яндекс/Apple, главным остаётся он —
    его вуз, группа и имя, а гостевые данные этого телефона дописываются к нему.
    Подключение из профиля (link): главным остаётся текущий профиль устройства.
    """
    column = COLUMNS[provider]
    subject = str(identity.get("subject") or "").strip()
    if not subject:
        raise AuthFailed(f"{TITLES[provider]} не прислал идентификатор аккаунта.")
    existing = users.profile({column: subject})
    current = users.profile({"device_id": device_id})
    primary = (current if purpose == "link" else existing) or existing or current
    base = existing or current or {}
    profile = {
        # Имя и почту берём у провайдера, только если в профиле их ещё нет: студент мог поправить их сам.
        "firstName": "" if base.get("firstName") else identity.get("firstName", ""),
        "lastName": "" if base.get("lastName") else identity.get("lastName", ""),
        "email": "" if base.get("email") else identity.get("email", ""),
    }
    result = users.sync({"device_id": device_id, column: subject}, profile,
                        primary_id=(primary or {}).get("id"))
    if not result.get("id"):
        raise AuthFailed("Не удалось сохранить вход. Попробуйте ещё раз.", status=503)
    log.info("social-auth: %s %s (аккаунт %s)", provider, "вход" if purpose == "signin" else "подключение",
             "найден" if existing else "новый")
    return {
        "provider": provider,
        "subject": subject,
        "firstName": identity.get("firstName", ""),
        "lastName": identity.get("lastName", ""),
        "email": identity.get("email", ""),
        "existing": bool(existing),
    }


def unlink(device_id: str, provider: str) -> bool:
    """Отключает Google, Яндекс или Apple от профиля этого устройства (само устройство остаётся в профиле)."""
    column = COLUMNS.get(provider)
    current = users.profile({"device_id": device_id})
    if not column or not current:
        return False
    return users.clear_identity(current["id"], column)


# ── Google ──────────────────────────────────────────────────────────────────

async def _post_form(url: str, data: dict[str, str]) -> dict[str, Any]:
    try:
        async with httpx.AsyncClient(timeout=20) as client:
            response = await client.post(url, data=data, headers={"Accept": "application/json"})
        payload = response.json()
    except Exception as error:
        raise AuthFailed(f"provider request failed: {error!r}") from error
    if not isinstance(payload, dict) or response.status_code >= 400:
        detail = payload.get("error_description") or payload.get("error") if isinstance(payload, dict) else ""
        raise AuthFailed(f"provider rejected the code: {response.status_code} {detail}")
    return payload


async def _google_identity(code: str, verifier: str) -> dict[str, Any]:
    tokens = await _post_form(GOOGLE_TOKEN, {
        "code": code, "client_id": client_id("google"), "client_secret": client_secret("google"),
        "redirect_uri": redirect_uri("google"), "grant_type": "authorization_code", "code_verifier": verifier,
    })
    token = tokens.get("id_token") or ""
    claims = verify_jwt(token, await _keys(GOOGLE_KEYS, _header_kid(token)))
    check_claims(claims, issuers=GOOGLE_ISSUERS, audiences=(client_id("google"),))
    email = claims.get("email", "") if claims.get("email_verified") in (True, "true") else ""
    return {
        "subject": str(claims.get("sub") or ""),
        "firstName": claims.get("given_name", "") or "",
        "lastName": claims.get("family_name", "") or "",
        "email": email,
    }


# ── Яндекс ID ───────────────────────────────────────────────────────────────

async def _yandex_identity(code: str, verifier: str) -> dict[str, Any]:
    tokens = await _post_form(YANDEX_TOKEN, {
        "grant_type": "authorization_code", "code": code, "client_id": client_id("yandex"),
        "client_secret": client_secret("yandex"), "code_verifier": verifier,
    })
    access = tokens.get("access_token") or ""
    if not access:
        raise AuthFailed("yandex returned no access token")
    try:
        async with httpx.AsyncClient(timeout=20) as client:
            response = await client.get(YANDEX_INFO, params={"format": "json"},
                                        headers={"Authorization": f"OAuth {access}"})
        info = response.json()
    except Exception as error:
        raise AuthFailed(f"yandex info failed: {error!r}") from error
    if response.status_code >= 400 or not isinstance(info, dict) or not info.get("id"):
        raise AuthFailed(f"yandex info rejected: {response.status_code}")
    return {
        "subject": str(info["id"]),
        "firstName": info.get("first_name", "") or "",
        "lastName": info.get("last_name", "") or "",
        "email": info.get("default_email", "") or "",
    }


# ── Apple ───────────────────────────────────────────────────────────────────

async def verify_apple(identity_token: str, raw_nonce: str) -> dict[str, Any]:
    """Проверенный вход через Apple: подпись, выдавший, получатель (наше приложение), срок и nonce."""
    token = (identity_token or "").strip()
    if not token:
        raise AuthFailed("Apple не прислал токен входа.")
    try:
        claims = verify_jwt(token, await _keys(APPLE_KEYS, _header_kid(token)))
        check_claims(claims, issuers=(APPLE_ISSUER,), audiences=apple_audiences())
    except AuthFailed as failure:
        log.warning("social-auth: apple token rejected: %s", failure)
        raise AuthFailed("Apple не подтвердил вход. Попробуйте ещё раз.", status=401)
    # В запрос приложение кладёт SHA-256 от сырого nonce (hex) — Apple возвращает его в токене.
    # Приложение шлёт nonce всегда (и вход, и подключение из профиля), поэтому токен без claim nonce
    # привязать не к чему: перехваченный identity token можно переиграть на другом устройстве,
    # пока он не истёк. Такой вход отклоняем.
    expected = claims.get("nonce")
    if not expected or not hmac.compare_digest(str(expected), _hash(raw_nonce or "")):
        raise AuthFailed("Apple не подтвердил вход. Попробуйте ещё раз.", status=401)
    return {"subject": str(claims.get("sub") or ""), "email": claims.get("email", "") or ""}


# ── JWT (RS256) ─────────────────────────────────────────────────────────────

def _header_kid(token: str) -> str:
    try:
        header = json.loads(_unb64url(token.split(".")[0]))
    except Exception:
        return ""
    return str(header.get("kid") or "") if isinstance(header, dict) else ""


async def _keys(url: str, kid: str = "") -> dict[str, dict[str, Any]]:
    """Открытые ключи провайдера. Неизвестный kid — провайдер сменил ключи: перечитываем, но не чаще раза в минуту."""
    loaded, keys, missed = _KEYS.get(url, (0.0, {}, 0.0))
    now = time.time()
    stale = now - loaded > KEYS_TTL
    unknown = bool(kid) and kid not in keys and now - missed > 60
    if keys and not stale and not unknown:
        return keys
    try:
        async with httpx.AsyncClient(timeout=10) as client:
            response = await client.get(url)
        fresh = {key["kid"]: key for key in response.json().get("keys", []) if key.get("kid")}
    except Exception as error:
        if keys:
            return keys
        raise AuthFailed(f"keys unavailable: {error!r}") from error
    _KEYS[url] = (now, fresh or keys, now if unknown else missed)
    return fresh or keys


def verify_jwt(token: str, keys: dict[str, dict[str, Any]]) -> dict[str, Any]:
    from cryptography.exceptions import InvalidSignature
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.asymmetric import padding, rsa

    parts = (token or "").split(".")
    if len(parts) != 3:
        raise AuthFailed("malformed token")
    try:
        header = json.loads(_unb64url(parts[0]))
        claims = json.loads(_unb64url(parts[1]))
        signature = _unb64url(parts[2])
    except Exception:
        raise AuthFailed("malformed token")
    if not isinstance(header, dict) or not isinstance(claims, dict) or header.get("alg") != "RS256":
        raise AuthFailed("unsupported token")
    jwk = keys.get(str(header.get("kid") or ""))
    if not jwk or jwk.get("kty") != "RSA":
        raise AuthFailed("unknown signing key")
    public_key = rsa.RSAPublicNumbers(int.from_bytes(_unb64url(jwk["e"]), "big"),
                                      int.from_bytes(_unb64url(jwk["n"]), "big")).public_key()
    try:
        public_key.verify(signature, f"{parts[0]}.{parts[1]}".encode(), padding.PKCS1v15(), hashes.SHA256())
    except InvalidSignature:
        raise AuthFailed("bad signature")
    return claims


def check_claims(claims: dict[str, Any], *, issuers: tuple[str, ...], audiences: tuple[str, ...],
                 now: Optional[float] = None) -> None:
    now = time.time() if now is None else now
    if claims.get("iss") not in issuers:
        raise AuthFailed("wrong issuer")
    audience = claims.get("aud")
    audience_list = audience if isinstance(audience, list) else [audience]
    if not any(item in audiences for item in audience_list):
        raise AuthFailed("wrong audience")
    try:
        expires = float(claims.get("exp") or 0)
    except (TypeError, ValueError):
        expires = 0
    if expires + LEEWAY < now:
        raise AuthFailed("token expired")
    if not str(claims.get("sub") or "").strip():
        raise AuthFailed("no subject")
