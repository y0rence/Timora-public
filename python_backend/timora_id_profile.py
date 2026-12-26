"""Shared Timora account and provider linking for the Timora ID Mini App."""

import hmac
import os
import secrets
import sqlite3
import time
from contextlib import closing
from urllib.parse import parse_qsl, urlencode

from fastapi import APIRouter, Header, HTTPException
from pydantic import BaseModel, Field

import institutions
import profile_sync
import social_auth
import telegram_link
import users
import vk_link

LINK_TTL = 600
APPLE_RETURN = "https://id.timoraspace.dev/id/apple/callback"


def _actor(init_data: str) -> dict:
    # Only the Timora ID bot can initiate a cross-service account link.
    try:
        pairs = parse_qsl(init_data, keep_blank_values=True, max_num_fields=32)
    except ValueError:
        raise HTTPException(401, "telegram_required") from None
    data = dict(pairs)
    if (len(pairs) != len(data) or not telegram_link._verify_timora_id(
            {key: value for key, value in data.items() if key != "hash"})):
        raise HTTPException(401, "telegram_required")
    user = telegram_link.verify_init_data(init_data)
    if not user:
        raise HTTPException(401, "telegram_required")
    return user


def _connection():
    db = users._connection()
    if db is None:
        raise HTTPException(503, "profile_unavailable")
    try:
        db.execute("""CREATE TABLE IF NOT EXISTS timora_id_links(
            id TEXT PRIMARY KEY, user_id INTEGER NOT NULL, provider TEXT NOT NULL,
            proof TEXT NOT NULL, expires REAL NOT NULL, status TEXT NOT NULL DEFAULT 'pending')""")
    except Exception:
        db.close()
        raise
    return db


def _apple_client() -> str:
    return os.environ.get("TIMORA_ID_APPLE_SERVICE_ID", "").strip()


def _profile(user_id: int) -> dict:
    profile = users.profile({"tg_user_id": user_id}) or {}
    sync = profile_sync.public(profile["id"]) if profile.get("id") else {}
    institution = sync.get("institution")
    return {
        "name": " ".join(value for value in (profile.get("firstName"), profile.get("lastName")) if value),
        "institution": institutions.get(institution).get("short", "") if institution else "",
        "group": profile.get("group") or "",
        "providers": {
            "telegram": {"linked": True, "available": True},
            "vk": {"linked": bool(profile.get("vkId")), "available": vk_link.bot_enabled() and bool(vk_link.group_id())},
            "apple": {"linked": bool(profile.get("appleId")), "available": bool(_apple_client())},
        },
    }


def _devices(user_id: int) -> list[dict]:
    db = users._connection()
    if db is None:
        raise HTTPException(503, "profile_unavailable")
    with closing(db):
        rows = db.execute("""
            SELECT platform, MAX(last_seen) AS last_seen, device_id
            FROM device_sessions
            WHERE revoked=0 AND expires_at>? AND device_id IN (
                SELECT d.device_id FROM user_devices d JOIN users u ON u.id=d.user_id WHERE u.tg_user_id=?
                UNION SELECT device_id FROM users WHERE tg_user_id=?
            )
            GROUP BY device_id,platform
            ORDER BY last_seen DESC
            LIMIT 51
        """, (time.time(), user_id, user_id)).fetchall()
    platforms = {"ios": "iPhone / iPad", "android": "Android", "web": "Веб", "macos": "Mac"}
    return [{"platform": platforms.get((row["platform"] or "").lower(), "Устройство Timora"),
             "lastSeen": row["last_seen"]} for row in rows]


def read_profile(x_telegram_init_data: str = Header(default="")) -> dict:
    user_id = _actor(x_telegram_init_data)["id"]
    result = _profile(user_id)
    try:
        result["devices"] = _devices(user_id)
    except (HTTPException, sqlite3.Error):
        result["devices"] = None
    return result


class LinkRequest(BaseModel):
    initData: str = Field(max_length=10000)
    provider: str = Field(max_length=16)
    action: str = Field(max_length=16)
    link: str = Field(default="", max_length=64)


def _pending(user_id: int, provider: str, proof: str) -> str:
    identifier = secrets.token_urlsafe(32)
    now = time.time()
    with closing(_connection()) as db, db:
        db.execute("""DELETE FROM vk_links WHERE device_id IN (
            SELECT proof FROM timora_id_links WHERE provider='vk' AND expires<=?)""", (now,))
        db.execute("DELETE FROM timora_id_links WHERE expires <= ?", (now,))
        recent = db.execute("SELECT count(*) FROM timora_id_links WHERE user_id=?", (user_id,)).fetchone()[0]
        if recent >= 6:
            raise HTTPException(429, "too_many_requests")
        if provider == "vk":
            db.execute("""DELETE FROM vk_links WHERE device_id IN (
                SELECT proof FROM timora_id_links WHERE user_id=? AND provider='vk' AND status='pending')""",
                       (user_id,))
        db.execute("UPDATE timora_id_links SET status='cancelled' WHERE user_id=? AND provider=? AND status='pending'",
                   (user_id, provider))
        db.execute("INSERT INTO timora_id_links(id,user_id,provider,proof,expires) VALUES(?,?,?,?,?)",
                   (identifier, user_id, provider, proof, now + LINK_TTL))
    return identifier


def _attach(user_id: int, column: str, subject) -> str:
    current = users.profile({"tg_user_id": user_id}) or {}
    result = users.sync({"tg_user_id": user_id, column: subject}, {},
                        primary_id=current.get("id"), protect_identities=True)
    if result.get("id"):
        return "linked"
    return "conflict" if result.get("error") == "identity conflict" else "unavailable"


def _claim(identifier: str, provider: str, user_id: int, status: str = "processing") -> bool:
    with closing(_connection()) as db, db:
        changed = db.execute(
            """UPDATE timora_id_links SET status=?
               WHERE id=? AND provider=? AND user_id=? AND status='pending' AND expires > ?""",
            (status, identifier, provider, user_id, time.time()),
        ).rowcount == 1
        if changed and provider == "vk" and status == "cancelled":
            db.execute("DELETE FROM vk_links WHERE device_id=(SELECT proof FROM timora_id_links WHERE id=?)",
                       (identifier,))
        return changed


def _finish(identifier: str, status: str) -> None:
    with closing(_connection()) as db, db:
        db.execute("UPDATE timora_id_links SET status=? WHERE id=? AND status='processing'", (status, identifier))
        db.execute("""DELETE FROM vk_links WHERE device_id=(
            SELECT proof FROM timora_id_links WHERE id=? AND provider='vk')""", (identifier,))


async def edit_profile(payload: LinkRequest) -> dict:
    user_id = _actor(payload.initData)["id"]
    provider = payload.provider
    if provider not in ("apple", "vk"):
        raise HTTPException(400, "unknown_provider")

    if payload.action == "start":
        settings = _profile(user_id)["providers"][provider]
        if settings["linked"]:
            raise HTTPException(409, "already_linked")
        if not settings["available"]:
            raise HTTPException(503, "provider_unavailable")
        if provider == "vk":
            device = "timora-id-vk-" + secrets.token_hex(20)
            identifier = _pending(user_id, provider, device)
            try:
                proof = await vk_link.start_link(device)
            except Exception:
                _claim(identifier, provider, user_id, "unavailable")
                raise
            return {"link": identifier, "code": proof["code"], "url": proof["deepLink"], "expiresIn": LINK_TTL}

        nonce = secrets.token_urlsafe(32)
        identifier = _pending(user_id, provider, nonce)
        query = urlencode({"client_id": _apple_client(), "redirect_uri": APPLE_RETURN,
                           "response_type": "code id_token", "response_mode": "form_post",
                           "state": identifier, "nonce": nonce})
        return {"link": identifier, "url": "https://appleid.apple.com/auth/authorize?" + query, "expiresIn": LINK_TTL}

    if payload.action == "cancel":
        _claim(payload.link, provider, user_id, "cancelled")
        return {"status": "cancelled"}

    if payload.action != "check":
        raise HTTPException(400, "invalid_action")
    with closing(_connection()) as db:
        link = db.execute("SELECT * FROM timora_id_links WHERE id=? AND provider=? AND user_id=? AND expires>?",
                          (payload.link, provider, user_id, time.time())).fetchone()
    if not link:
        return {"status": "expired"}

    status = link["status"]
    if status == "pending" and provider == "vk":
        record = vk_link._fetch("device_id", link["proof"]) or {}
        subject = record.get("vk_user_id")
        if subject and _claim(payload.link, provider, user_id):
            status = _attach(user_id, "vk_user_id", subject)
            _finish(payload.link, status)
    return {"status": status}


class AppleCallback(BaseModel):
    state: str = Field(max_length=64)
    token: str = Field(default="", max_length=8192)
    error: str = Field(default="", max_length=128)


async def apple_callback(payload: AppleCallback) -> dict:
    client = _apple_client()
    if not client:
        raise HTTPException(503, "provider_unavailable")
    with closing(_connection()) as db:
        link = db.execute("""SELECT * FROM timora_id_links
            WHERE id=? AND provider='apple' AND status='pending' AND expires>?""",
                          (payload.state, time.time())).fetchone()
    if not link:
        raise HTTPException(400, "request_finished")
    if payload.error:
        # A provider cancellation carries no signed proof. Leave the request retryable.
        return {"status": "cancelled"}
    token = payload.token
    try:
        keys = await social_auth._keys(social_auth.APPLE_KEYS, social_auth._header_kid(token))
        claims = social_auth.verify_jwt(token, keys)
        social_auth.check_claims(claims, issuers=(social_auth.APPLE_ISSUER,), audiences=(client,))
        nonce = claims.get("nonce")
        if not isinstance(nonce, str) or not hmac.compare_digest(nonce.encode(), link["proof"].encode()):
            raise social_auth.AuthFailed("nonce mismatch")
    except social_auth.AuthFailed:
        raise HTTPException(401, "apple_verification_failed") from None
    if not _claim(payload.state, "apple", link["user_id"]):
        raise HTTPException(400, "request_finished")
    status = _attach(link["user_id"], "apple_user_id", claims["sub"])
    _finish(payload.state, status)
    return {"status": status}


def register(router: APIRouter) -> None:
    router.add_api_route("/id-profile", read_profile, methods=["GET"], tags=["timora-id"])
    router.add_api_route("/id-profile", edit_profile, methods=["POST"], tags=["timora-id"])
    router.add_api_route("/id-profile/apple/callback", apple_callback, methods=["POST"], tags=["timora-id"])
