"""Рассылка «пары на сегодня»: временная база, расписание и отправка подменены — ботам ничего не уходит."""

import asyncio
import base64
from datetime import date, datetime
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import AsyncMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from fastapi import FastAPI
from fastapi.testclient import TestClient
import mini_app
import profile_sync
import schedule_digest
import telegram_link
import users
import vk_link
from test_mini_app import BOT_TOKEN, VK_SECRET, telegram_data

LESSONS = [
    {"start": "10:15", "end": "11:50", "name": "Физика", "type": "Практика", "room": "а.214", "teachers": ["Петров П. П."]},
    {"start": "08:30", "end": "10:05", "name": "Матанализ <b>", "type": "Лекция", "room": "1-402", "teachers": []},
]


def moment(hour, minute=0):
    return datetime(2026, 9, 17, hour, minute, tzinfo=schedule_digest.NSK)


class DigestTestCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        env = patch.dict(os.environ, {
            "TELEGRAM_BOT_TOKEN": BOT_TOKEN, "VK_APP_SECRET": VK_SECRET, "VK_APP_ID": "123",
            "USER_DATA_KEY": base64.urlsafe_b64encode(b"a" * 32).decode(),
        })
        env.start()
        self.addCleanup(env.stop)
        db = str(Path(self.tmp.name) / "test.sqlite")
        for module in (telegram_link, vk_link, users, profile_sync, schedule_digest):
            original = module._STATE.copy()
            self.addCleanup(lambda mod=module, state=original: mod._STATE.update(state))
            module.configure(db)
        mini_app._DIGEST_TOGGLES.clear()


class FormatTests(unittest.TestCase):
    def test_lessons_sorted_escaped_and_described(self):
        text = schedule_digest.format_digest(schedule_digest.normalize_lessons(LESSONS), date(2026, 9, 17), "ИП-514", "СибГУТИ")
        self.assertIn("Четверг, 17 сентября · ИП-514 · СибГУТИ", text)
        self.assertIn("2 пары, первая в 08:30", text)
        self.assertLess(text.index("08:30–10:05"), text.index("10:15–11:50"))
        self.assertIn("Матанализ &lt;b&gt; (лекция)", text)
        self.assertIn("📍 а.214 · Петров П. П.", text)
        self.assertNotIn("\n\n\n", text)

    def test_plain_text_for_vk_has_no_html(self):
        text = schedule_digest.format_digest(schedule_digest.normalize_lessons(LESSONS), date(2026, 9, 17), "ИП-514", rich=False)
        self.assertNotIn("<b>Пары", text)
        self.assertIn("📅 Пары на сегодня", text)
        self.assertIn("Матанализ <b> (лекция)", text)       # текст урока не экранируется и не теряется

    def test_canceled_lesson_does_not_count_as_first(self):
        lessons = schedule_digest.normalize_lessons([LESSONS[0], {**LESSONS[1], "status": "canceled"}])
        text = schedule_digest.format_digest(lessons, date(2026, 9, 17), "ИП-514")
        self.assertIn("Отменена", text)
        self.assertIn("1 пара, первая в 10:15", text)


class RunOnceTests(DigestTestCase):
    def run_once(self, fetch, send, at):
        return asyncio.run(schedule_digest.run_once(fetch, send, lambda _: "СибГУТИ", moment=at, pause=0))

    def test_sends_once_per_day_and_shares_fetch_per_group(self):
        schedule_digest.save("telegram", 1, True, "sibsutis", "ип-514")
        schedule_digest.save("telegram", 2, True, "sibsutis", "ИП-514")
        schedule_digest.save("vk", 3, False, "sibsutis", "ИП-514")
        fetch = AsyncMock(return_value={"lessons": LESSONS})
        send = AsyncMock(return_value=(True, False))
        stats = self.run_once(fetch, send, moment(7, 5))
        self.assertEqual(stats["sent"], 2)
        fetch.assert_awaited_once_with("ИП-514", "17.09.2026", "sibsutis")
        self.assertEqual(self.run_once(fetch, send, moment(7, 10))["sent"], 0)
        self.assertEqual(send.await_count, 2)

    def test_outside_window_nothing_happens(self):
        schedule_digest.save("telegram", 1, True, "sibsutis", "ИП-514")
        fetch = AsyncMock(return_value={"lessons": LESSONS})
        send = AsyncMock(return_value=(True, False))
        self.run_once(fetch, send, moment(6, 59))
        self.run_once(fetch, send, moment(11, 0))
        fetch.assert_not_awaited()
        send.assert_not_awaited()

    def test_day_without_lessons_is_silent(self):
        schedule_digest.save("telegram", 1, True, "sibsutis", "ИП-514")
        send = AsyncMock(return_value=(True, False))
        stats = self.run_once(AsyncMock(return_value={"lessons": []}), send, moment(7))
        self.assertEqual(stats["empty"], 1)
        send.assert_not_awaited()

    def test_unavailable_source_retries_later_instead_of_claiming_the_day(self):
        schedule_digest.save("telegram", 1, True, "sibsutis", "ИП-514")
        send = AsyncMock(return_value=(True, False))
        self.assertEqual(self.run_once(AsyncMock(side_effect=RuntimeError("down")), send, moment(7))["failed"], 1)
        self.assertEqual(self.run_once(AsyncMock(return_value={"lessons": LESSONS}), send, moment(7, 5))["sent"], 1)

    def test_group_change_while_fetching_does_not_send_old_schedule(self):
        schedule_digest.save("telegram", 1, True, "sibsutis", "ИП-514")

        async def fetch(*args):
            schedule_digest.update_target("telegram", 1, "nstu", "АВТ-421")
            return {"lessons": LESSONS}

        send = AsyncMock(return_value=(True, False))
        self.assertEqual(self.run_once(fetch, send, moment(7))["sent"], 0)
        send.assert_not_awaited()
        self.assertEqual(self.run_once(AsyncMock(return_value={"lessons": LESSONS}), send, moment(7, 5))["sent"], 1)
        self.assertIn("АВТ-421", send.await_args.args[2])
    def test_confirmed_rejection_retries_but_unknown_delivery_does_not(self):
        schedule_digest.save("telegram", 1, True, "sibsutis", "ИП-514")
        schedule_digest.save("telegram", 2, True, "sibsutis", "ИП-514")
        fetch = AsyncMock(return_value={"lessons": LESSONS})
        send = AsyncMock(side_effect=[(False, False), OSError("test"), (True, False)])
        self.assertEqual(self.run_once(fetch, send, moment(7))["failed"], 2)
        self.assertEqual(self.run_once(fetch, send, moment(7, 5))["sent"], 1)
        self.assertEqual(send.await_args.args[1], send.await_args_list[0].args[1])

    def test_old_delivery_result_does_not_disable_new_selection(self):
        schedule_digest.save("telegram", 1, True, "sibsutis", "ИП-514")

        async def send(*args):
            schedule_digest.update_target("telegram", 1, "nstu", "АВТ-421")
            return False, True

        fetch = AsyncMock(return_value={"lessons": LESSONS})
        self.run_once(fetch, send, moment(7))
        self.assertTrue(schedule_digest.status("telegram", 1)["enabled"])
        self.assertEqual(self.run_once(fetch, AsyncMock(return_value=(True, False)), moment(7, 5))["sent"], 1)

    def test_blocked_bot_disables_subscription(self):
        schedule_digest.save("telegram", 1, True, "sibsutis", "ИП-514")
        self.run_once(AsyncMock(return_value={"lessons": LESSONS}), AsyncMock(return_value=(False, True)), moment(7))
        self.assertFalse(schedule_digest.status("telegram", 1)["enabled"])


class EndpointTests(DigestTestCase):
    def setUp(self):
        super().setUp()
        self.schedule = AsyncMock(return_value={"lessons": LESSONS})
        groups = AsyncMock(return_value={"groups": [{"name": "ИП-515"}]})
        hooks = patch.dict(mini_app.HOOKS, {"schedule": self.schedule, "groups": groups, "status": lambda: {}})
        hooks.start()
        self.addCleanup(hooks.stop)
        self.send = AsyncMock(return_value=(True, False))
        sender = patch.object(schedule_digest, "send_message", self.send)
        sender.start()
        self.addCleanup(sender.stop)
        app = FastAPI()
        app.include_router(mini_app.router)
        self.client = TestClient(app)
        self.addCleanup(self.client.close)

    def post(self, path, **body):
        return self.client.post(f"/api/mini/{path}", json={"initData": telegram_data(), **body})

    def test_enable_sends_confirmation_and_upcoming_lessons_then_skips_today(self):
        with patch.object(schedule_digest, "now_nsk", return_value=moment(9)):
            response = self.post("digest", enabled=True, institution="sibsutis", group="ип-514")
        self.assertEqual(response.status_code, 200, response.text)
        self.assertTrue(response.json()["enabled"])
        self.assertEqual(self.send.await_count, 2)          # подтверждение + пары, которые ещё впереди
        self.assertIn("Рассылка расписания включена", self.send.await_args_list[0].args[2])
        self.assertIn("10:15–11:50", self.send.await_args_list[1].args[2])
        self.assertEqual(schedule_digest._due("2026-09-17"), [])

    def test_enable_requires_group_and_institution(self):
        self.assertEqual(self.post("digest", enabled=True, institution="sibsutis", group="").status_code, 400)
        self.assertEqual(self.post("digest", enabled=True, institution="", group="ИП-514").status_code, 400)
        self.send.assert_not_awaited()

    def test_bot_that_cannot_write_is_not_enabled(self):
        self.send.return_value = (False, True)
        response = self.post("digest", enabled=True, institution="sibsutis", group="ИП-514")
        self.assertEqual(response.status_code, 409)
        self.assertFalse(schedule_digest.status("telegram", 42)["enabled"])

    def test_disable_and_group_change_and_session_state(self):
        with patch.object(schedule_digest, "now_nsk", return_value=moment(6)):
            self.post("digest", enabled=True, institution="sibsutis", group="ИП-514")
        self.assertEqual(self.post("group", group="ип-515", institution="nstu").status_code, 200)
        self.assertEqual(schedule_digest.status("telegram", 42), {"enabled": True, "institution": "nstu", "group": "ИП-515"})
        with patch.object(telegram_link, "is_subscribed", AsyncMock(return_value=True)):
            session = self.post("session").json()
        self.assertTrue(session["digest"]["enabled"])
        self.assertFalse(self.post("digest", enabled=False).json()["enabled"])
        self.assertEqual(schedule_digest.status("telegram", 42)["group"], "ИП-515")

    def test_account_deletion_removes_subscription(self):
        users.sync({"tg_user_id": 42}, {"firstName": "Test"})
        schedule_digest.save("telegram", 42, True, "sibsutis", "ИП-514")
        users.forget({"tg_user_id": 42})
        self.assertEqual(schedule_digest.status("telegram", 42), {"enabled": False})


if __name__ == "__main__":
    unittest.main()


class DigestPagesTests(unittest.IsolatedAsyncioTestCase):
    async def test_long_digest_splits_in_order_and_partial_delivery_is_not_retried(self):
        lesson = {"start": "10:00", "end": "11:00", "name": "Физика", "type": "", "teachers": [],
                  "room": "", "subgroups": [{"subgroup": "", "teachers": ["Иванов И.И."], "room": "<А>" * 300}]}
        text = schedule_digest.format_digest([lesson] * 8, date(2026, 12, 31), "Тест")
        send = AsyncMock(return_value=(True, False))
        self.assertEqual(await schedule_digest.send_digest("telegram", 1, text, send), (True, False))
        pages = [call.args[2] for call in send.await_args_list]
        self.assertGreater(len(pages), 1)
        self.assertTrue(all(pages) and all(len(page) < 4096 for page in pages))
        self.assertEqual("\n".join(pages), text)
        send = AsyncMock(side_effect=[(True, False), (False, False)])
        self.assertEqual(await schedule_digest.send_digest("telegram", 1, text, send), (None, False))

    async def test_string_teacher_in_subgroup_is_one_name(self):
        [part] = schedule_digest._parts([{"teachers": "Иванов Иван Петрович", "subgroup": "1"}])
        self.assertEqual(part["teachers"], ["Иванов Иван Петрович"])
