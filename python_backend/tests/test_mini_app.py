"""Regression checks use temporary databases and mocked upstreams; no bot messages are sent."""

import base64
import asyncio
from concurrent.futures import ThreadPoolExecutor
import hashlib
import hmac
import json
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest.mock import AsyncMock, patch
from urllib.parse import urlencode

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient
import mini_app
import profile_sync
import schedule_digest
import telegram_link
import users
import vk_link

BOT_TOKEN = "123:unit-test-token"
VK_SECRET = "unit-test-vk-secret"


def telegram_data(fields=None):
    values = {"auth_date": str(int(time.time())), "user": json.dumps({"id": 42, "first_name": "Test User"})}
    if fields:
        values.update(fields)
    check = "\n".join(f"{name}={values[name]}" for name in sorted(values))
    secret = hmac.new(b"WebAppData", BOT_TOKEN.encode(), hashlib.sha256).digest()
    values["hash"] = hmac.new(secret, check.encode(), hashlib.sha256).hexdigest()
    return urlencode(values)


def vk_data(fields=None):
    values = {"vk_ts": str(int(time.time())), "vk_user_id": "42", "vk_app_id": "123"}
    values.update(fields or {})
    check = urlencode(sorted(values.items()))
    signature = hmac.new(VK_SECRET.encode(), check.encode(), hashlib.sha256).digest()
    values["sign"] = base64.urlsafe_b64encode(signature).decode().rstrip("=")
    return urlencode(values)


class MiniAppTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        env = patch.dict(os.environ, {
            "TELEGRAM_BOT_TOKEN": BOT_TOKEN, "VK_APP_SECRET": VK_SECRET, "VK_APP_ID": "123",
            "USER_DATA_KEY": base64.urlsafe_b64encode(b"a" * 32).decode(),
        })
        env.start()
        self.addCleanup(env.stop)
        for module in (telegram_link, vk_link, users, profile_sync, schedule_digest):
            original = module._STATE.copy()
            self.addCleanup(lambda mod=module, state=original: mod._STATE.update(state))
            module.configure(str(Path(self.tmp.name) / "test.sqlite"))
        telegram_link._CODE_ATTEMPTS.clear()
        vk_link._CODE_ATTEMPTS.clear()
        self.grades = AsyncMock(return_value={"grades": []})
        self.auth_check = AsyncMock(return_value={"ok": True})
        hooks = patch.dict(mini_app.HOOKS, {
            "grades": self.grades, "auth_check": self.auth_check, "places": lambda: [{"id": "campus"}],
            "status": lambda: {},
            "route": AsyncMock(return_value={"distance": 100}),
        })
        hooks.start()
        self.addCleanup(hooks.stop)
        subscription = patch.object(telegram_link, "is_subscribed", AsyncMock(return_value=True))
        subscription.start()
        self.addCleanup(subscription.stop)
        self.app = FastAPI()
        self.app.include_router(mini_app.router)
        self.client = TestClient(self.app)
        self.addCleanup(self.client.close)

    def post(self, path, **body):
        return self.client.post(f"/api/mini/{path}", json={"initData": telegram_data(), **body})

    def test_group_change_preserves_profile_and_digest_on_rejection(self):
        profile = users.sync({"tg_user_id": 42}, {"group": "ИП-514"})
        profile_sync.set_institution(profile["id"], "sibsutis")
        schedule_digest.save("telegram", 42, True, "sibsutis", "ИП-514")
        groups = AsyncMock(return_value={"groups": [{"name": "АВТ-421"}]})
        with patch.dict(mini_app.HOOKS, {"groups": groups}):
            self.assertEqual(self.post("group", group="АВТ-421", institution="unknown").status_code, 422)
            self.assertEqual(self.post("group", group=" ", institution="nstu").status_code, 422)
            self.assertEqual(self.post("group", group="Несуществующая", institution="nstu").status_code, 400)
            self.assertEqual(users.profile_by_id(profile["id"])["group"], "ИП-514")
            self.assertEqual(profile_sync.public(profile["id"])["institution"], "sibsutis")
            self.assertEqual(schedule_digest.status("telegram", 42)["group"], "ИП-514")

            self.assertEqual(self.post("group", group="авт421", institution="nstu").json()["group"], "АВТ-421")
            self.assertEqual(self.post("group", group="АВТ-421").status_code, 200)
        self.assertEqual(users.profile_by_id(profile["id"])["group"], "АВТ-421")
        self.assertEqual(profile_sync.public(profile["id"])["institution"], "nstu")
        self.assertEqual(schedule_digest.status("telegram", 42)["institution"], "nstu")
        self.assertEqual(schedule_digest.status("telegram", 42)["group"], "АВТ-421")

    def test_manual_grades_preserve_password(self):
        response = self.post("grades", login=" student ", password=" pass word ")
        self.assertEqual(response.status_code, 200)
        self.grades.assert_awaited_once_with("student", " pass word ")

    def test_saved_password_only_applies_to_its_own_login(self):
        users.sync({"tg_user_id": 42, "eios_login": "student"}, {"eiosPassword": "saved-pass"})
        self.assertEqual(self.post("grades", login="another", password="").status_code, 400)
        self.grades.assert_not_awaited()
        self.assertEqual(self.post("grades", login="", password="").status_code, 200)
        self.grades.assert_awaited_once_with("student", "saved-pass")

    def test_remembered_password_is_saved_after_grades_load(self):
        response = self.post("grades", login="student", password="pw", remember=True)
        self.assertEqual(response.json()["saved"], True)
        stored = users.profile({"tg_user_id": 42}, include_secrets=True)
        self.assertEqual((stored["eiosLogin"], stored["eiosPassword"]), ("student", "pw"))
        # Дальше — без ввода: пустой пароль берётся из профиля.
        self.assertEqual(self.post("grades", login="", password="").status_code, 200)
        self.assertEqual(self.grades.await_args.args, ("student", "pw"))

    def test_grades_without_remember_do_not_store_password(self):
        response = self.post("grades", login="student", password="pw")
        self.assertNotIn("saved", response.json())
        self.assertFalse((users.profile({"tg_user_id": 42}, include_secrets=True) or {}).get("eiosPassword"))

    def test_rejected_grades_login_is_not_remembered(self):
        victim = users.sync({"eios_login": "victim"}, {"email": "private@example.test"})
        self.grades.side_effect = HTTPException(status_code=401, detail="Неверный логин или пароль ЭИОС")
        response = self.post("grades", login="victim", password="wrong", remember=True)
        self.assertEqual(response.status_code, 401)
        self.assertIsNone(users.profile({"tg_user_id": 42}))
        self.assertFalse(users.profile({"eios_login": "victim"}, include_secrets=True).get("eiosPassword"))
        self.assertEqual(users.profile({"eios_login": "victim"})["id"], victim["id"])

    def test_profile_cannot_claim_an_eios_account_by_login_alone(self):
        victim = users.sync({"eios_login": "victim"}, {"email": "private@example.test", "eiosPassword": "private"})
        response = self.post("profile", eiosLogin="victim")
        self.assertEqual(response.status_code, 400)
        self.assertIsNone(users.profile({"tg_user_id": 42}))
        self.assertEqual(users.profile({"eios_login": "victim"})["id"], victim["id"])

    def test_rejected_eios_credentials_do_not_merge_profiles(self):
        users.sync({"eios_login": "victim"}, {"email": "private@example.test"})
        self.auth_check.side_effect = HTTPException(status_code=401, detail="Неверный пароль")
        response = self.post("profile", eiosLogin="victim", eiosPassword="wrong")
        self.assertEqual(response.status_code, 401)
        self.assertIsNone(users.profile({"tg_user_id": 42}))

    def test_verified_eios_credentials_can_be_saved_then_forgotten(self):
        response = self.post("profile", eiosLogin="student", eiosPassword="saved-pass")
        self.assertEqual(response.status_code, 200)
        self.auth_check.assert_awaited_once_with("student", "saved-pass")
        self.assertTrue(users.profile({"tg_user_id": 42})["hasEiosPassword"])
        self.assertNotIn("saved-pass", response.text)
        response = self.post("profile", forgetEiosPassword=True)
        self.assertEqual(response.status_code, 200)
        self.assertFalse(users.profile({"tg_user_id": 42})["hasEiosPassword"])

    def test_session_does_not_decrypt_or_expose_saved_password(self):
        users.sync({"tg_user_id": 42, "eios_login": "student"}, {"eiosPassword": "saved-pass"})
        with patch.object(users, "decrypt", side_effect=AssertionError("unnecessary decryption")):
            response = self.post("session")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["eios"], {"login": "student", "saved": True})
        self.assertNotIn("saved-pass", response.text)

    def test_session_with_telegram_photo_starts_avatar_download_in_background(self):
        # 13.10: тело /session собирается в потоке; фоновая загрузка фото падала там «no running event loop»,
        # и мини-апп получал 500 у всех, у кого в Telegram есть фото профиля.
        import profile_sync

        fetched = AsyncMock(return_value=None)
        user = json.dumps({"id": 42, "first_name": "Test User", "photo_url": "https://t.me/i/userpic/320/x.jpg"})
        with patch.object(profile_sync, "fetch_messenger_avatar", fetched):
            response = self.client.post("/api/mini/session", json={"initData": telegram_data({"user": user})})
            deadline = time.time() + 2
            while not fetched.await_count and time.time() < deadline:
                time.sleep(0.02)
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(fetched.await_count, 1)
        self.assertEqual(fetched.await_args.args[1:], ("telegram", "https://t.me/i/userpic/320/x.jpg"))

    def test_background_from_thread_without_loop_does_not_raise(self):
        async def job():
            return None

        with patch.dict(mini_app._LOOP, {}, clear=True):
            coroutine = job()
            mini_app._background(coroutine)          # нет ни своего, ни главного цикла — тихо пропускаем
        self.assertIsNone(coroutine.cr_frame)        # корутина закрыта, предупреждения «never awaited» нет

    def test_invalid_link_code_never_reports_success_and_is_rate_limited(self):
        for _ in range(10):
            self.assertEqual(self.post("session", code="ABCDEF").status_code, 400)
        self.assertEqual(self.post("session", code="ABCDEF").status_code, 429)

    def test_places_and_route_are_available_through_signed_mini_requests(self):
        self.assertEqual(self.post("places").json(), {"items": [{"id": "campus"}]})
        result = self.post("route", from_lat=55, from_lon=82, to_lat=55.1, to_lon=83, mode="foot")
        self.assertEqual(result.status_code, 200)
        self.assertEqual(result.json()["distance"], 100)
        self.assertEqual(self.client.post("/api/mini/places", json={"initData": "forged"}).status_code, 401)
        self.assertEqual(self.post("route", from_lat=100, from_lon=82, to_lat=55, to_lon=83).status_code, 422)

    def test_telegram_verification_accepts_form_encoding_and_rejects_expired_data(self):
        self.assertEqual(telegram_link.verify_init_data(telegram_data())["first_name"], "Test User")
        for timestamp in ("0", "bad", str(int(time.time()) - 90000), str(int(time.time()) + 3600)):
            with self.subTest(timestamp=timestamp):
                self.assertIsNone(telegram_link.verify_init_data(telegram_data({"auth_date": timestamp})))
        self.assertIsNone(telegram_link.verify_init_data(telegram_data() + "&auth_date=1"))
        self.assertIsNone(telegram_link.verify_init_data("hash=ю"))
        for user in ([], {"id": -1}, {"id": "42"}, {"id": True}):
            self.assertIsNone(telegram_link.verify_init_data(telegram_data({"user": json.dumps(user)})))

    def test_vk_verification_rejects_invalid_identity_time_and_app(self):
        self.assertEqual(vk_link.verify_launch_params(vk_data())["id"], 42)
        for fields in ({"vk_ts": "0"}, {"vk_ts": "bad"}, {"vk_ts": str(int(time.time()) + 3600)},
                       {"vk_user_id": "bad"}, {"vk_user_id": "0"}, {"vk_app_id": "another"}):
            with self.subTest(fields=fields):
                self.assertIsNone(vk_link.verify_launch_params(vk_data(fields)))
        self.assertIsNone(vk_link.verify_launch_params(vk_data() + "&vk_user_id=42"))

    def test_vk_session_uses_saved_name_and_skips_subscription_lookup(self):
        users.sync({"vk_user_id": 42, "eios_login": "student"},
                   {"firstName": "My name", "lastName": "My surname", "group": "ИП-514", "eiosPassword": "secret"})
        vk_link._save({"device_id": "vk:42", "vk_user_id": 42, "vk_name": "Network Name"})
        with patch.object(vk_link, "is_member", AsyncMock(side_effect=AssertionError("startup network"))), \
             patch.object(vk_link, "user_name", AsyncMock(side_effect=AssertionError("uncached name"))), \
             patch.object(users, "decrypt", side_effect=AssertionError("unnecessary decryption")):
            response = self.client.post("/api/mini/session", json={"initData": vk_data()})
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(response.json()["profile"]["firstName"], "My name")
        self.assertEqual(response.json()["group"], "ИП-514")
        self.assertNotIn("secret", response.text)

    def test_vk_link_code_can_be_consumed_by_only_one_concurrent_identity(self):
        vk_link._save({"device_id": "phone", "code": "ABCDEF", "code_expires": time.time() + 60})
        with ThreadPoolExecutor(max_workers=8) as executor:
            results = list(executor.map(lambda uid: vk_link.consume_code("abcdef", uid), range(1, 9)))
        claimed = [result for result in results if result]
        self.assertEqual(len(claimed), 1)
        self.assertEqual(vk_link._fetch("device_id", "phone")["vk_user_id"], claimed[0]["vk_user_id"])
        self.assertIsNone(vk_link.find_by_code("ABCDEF"))

    def test_vk_mini_code_replay_returns_existing_binding(self):
        vk_link._save({"device_id": "phone", "code": "ABCDEF", "code_expires": time.time() + 60})
        first = vk_link.consume_code("abcdef", 42, allow_replay=True)
        self.assertEqual(first, vk_link.consume_code("abcdef", 42, allow_replay=True))
        self.assertIsNone(vk_link.consume_code("abcdef", 43, allow_replay=True))

    def test_vk_start_retries_code_collision_without_changing_other_device(self):
        vk_link._save({"device_id": "other", "code": "ABCDEF", "code_expires": time.time() + 60})
        with patch("secrets.token_hex", side_effect=["abcdef", "123456"]):
            result = asyncio.run(vk_link.start_link("phone"))
        self.assertEqual(result["code"], "123456")
        self.assertEqual(vk_link.find_by_code("ABCDEF")["device_id"], "other")

    def test_timora_ai_is_not_served_to_mini_apps(self):
        # Timora AI убран из мини-аппов Telegram и ВК (24.09): ни чата, ни лимитов, ни промокодов.
        paths = {route.path for route in mini_app.router.routes}
        self.assertFalse({"/api/mini/ai", "/api/mini/ai/meta", "/api/mini/ai/promo"} & paths)
        self.assertEqual(self.post("ai", question="hello").status_code, 404)


class TelegramBotTests(unittest.IsolatedAsyncioTestCase):
    async def test_subscription_callback_is_acknowledged_before_network_lookup(self):
        events = []

        async def ack(*args):
            events.append("ack")

        async def subscription(*args):
            events.append("lookup")
            return None

        with patch.object(telegram_link, "_fetch", return_value={"device_id": "test"}), \
             patch.object(telegram_link, "answer_callback", side_effect=ack), \
             patch.object(telegram_link, "is_subscribed", side_effect=subscription), \
             patch.object(telegram_link, "send_message", new_callable=AsyncMock) as send:
            await telegram_link._handle_check(42, 42, "callback")
        self.assertEqual(events, ["ack", "lookup"])
        # Подписка необязательна (27.10.2026): кнопка из старых сообщений просто подтверждает привязку.
        self.assertIn("Telegram подключён", send.await_args.args[1])

    async def test_status_does_not_claim_unsubscribed_when_telegram_is_unavailable(self):
        update = {"message": {"text": "/status", "from": {"id": 42}, "chat": {"id": 42}}}
        with patch.object(telegram_link, "_fetch", return_value={"device_id": "test"}), \
             patch.object(telegram_link, "is_subscribed", AsyncMock(return_value=None)), \
             patch.object(telegram_link, "send_message", new_callable=AsyncMock) as send:
            await telegram_link._handle_update(update)
        self.assertIn("подключена", send.await_args.args[1])
        self.assertNotIn("подписки", send.await_args.args[1])

    async def test_linking_does_not_require_channel_subscription(self):
        """Привязка активна и без подписки на канал (решение владельца 27.10.2026)."""
        record = {"device_id": "dev", "tg_user_id": 42, "tg_username": "student", "subscribed": 0, "checked_at": 0}
        with patch.object(telegram_link, "_fetch", return_value=record), \
             patch.object(telegram_link, "is_subscribed", AsyncMock(side_effect=AssertionError("network"))):
            state = await telegram_link.status("dev")
        self.assertEqual(state["state"], "linked")
        self.assertTrue(state["linked"])
        self.assertEqual(vk_link._state_payload({"vk_user_id": 7, "device_id": "dev"}, False)["state"], "linked")

    async def test_lowercase_plain_link_codes_are_accepted(self):
        update = {"message": {"text": "ab123c", "from": {"id": 42}, "chat": {"id": 42}}}
        with patch.object(telegram_link, "_handle_start", new_callable=AsyncMock) as link:
            await telegram_link._handle_update(update)
        link.assert_awaited_once_with(42, {"id": 42}, "ab123c")

    async def test_restricted_nonmember_does_not_count_as_subscribed(self):
        with patch.object(telegram_link, "_call_raw", AsyncMock(return_value=({"status": "restricted", "is_member": False}, None))):
            self.assertFalse(await telegram_link.is_subscribed(42))


if __name__ == "__main__":
    unittest.main()
