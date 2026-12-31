"""Посещаемость, этап 1: роли, подтверждение, команды администратора. Telegram подменён."""

import asyncio
import base64
import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import unittest
from unittest.mock import AsyncMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from fastapi import FastAPI
from fastapi.testclient import TestClient

import admin_bot
import mini_app
import roles
import roles_bot
import telegram_link
import users
import vk_link
from test_mini_app import BOT_TOKEN, VK_SECRET, telegram_data

ADMIN = 834642181


class RolesTestCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        env = patch.dict(os.environ, {
            "TELEGRAM_BOT_TOKEN": BOT_TOKEN, "VK_APP_SECRET": VK_SECRET, "VK_APP_ID": "123",
            "USER_DATA_KEY": base64.urlsafe_b64encode(b"a" * 32).decode(),
            "STATS_TELEGRAM_CHAT_IDS": str(ADMIN),
        })
        env.start()
        self.addCleanup(env.stop)
        db = str(Path(self.tmp.name) / "test.sqlite")
        for module in (telegram_link, vk_link, users, roles):
            original = module._STATE.copy()
            self.addCleanup(lambda mod=module, state=original: mod._STATE.update(state))
            module.configure(db)
        # Никаких настоящих сообщений: всё, что ушло бы в Telegram и ВК, собираем здесь.
        self.sent = []
        self.welcomes = []

        async def send_message(chat_id, text, keyboard=None):
            self.sent.append((chat_id, text, keyboard))
            return True

        async def send_welcome(chat_id):
            self.welcomes.append((chat_id, telegram_link.welcome_keyboard(cabinet=roles.is_leader_tg(chat_id))))

        for target, name, value in ((telegram_link, "send_message", send_message),
                                    (telegram_link, "send_welcome", send_welcome),
                                    (telegram_link, "answer_callback", AsyncMock()),
                                    (vk_link, "send", AsyncMock())):
            patcher = patch.object(target, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def person(self, tg_id, username=""):
        return users.sync({"tg_user_id": tg_id, "tg_username": username}, {})["id"]

    def student(self, tg_id, last="Иванов", first="Иван", group="ИП-514", role="student", username=""):
        user_id = self.person(tg_id, username)
        roles.set_enabled(user_id, True, consent=True)
        roles.apply(user_id, role, last, first, "Иванович", group)
        return user_id


class RoleRulesTests(RolesTestCase):
    def test_numbers_are_short_stable_and_sequential(self):
        a, b = self.person(1), self.person(2)
        self.assertEqual((roles.number_for(a), roles.number_for(b), roles.number_for(a)), (1001, 1002, 1001))

    def test_concurrent_requests_for_a_new_account_get_one_number_without_errors(self):
        # Приложение при старте шлёт несколько запросов одновременно. Для нового аккаунта они соперничали
        # за выдачу номера (UNIQUE constraint failed → 500 в /api/app/roles). 12.12.2026: три таких падения в журнале.
        user_id = self.person(1)
        numbers, errors = [], []

        def read_state(barrier):
            try:
                barrier.wait(timeout=10)
                numbers.append(roles.state(user_id)["number"])
            except Exception as error:  # noqa: BLE001 - любая ошибка здесь стала бы HTTP 500
                errors.append(repr(error))

        for _ in range(6):
            barrier = threading.Barrier(8)
            threads = [threading.Thread(target=read_state, args=(barrier,)) for _ in range(8)]
            for thread in threads:
                thread.start()
            for thread in threads:
                thread.join(timeout=20)
        self.assertEqual(errors, [])
        self.assertEqual(numbers, [1001] * 48)

    def test_enabling_needs_consent_and_application_needs_enabling(self):
        user_id = self.person(1)
        with self.assertRaisesRegex(roles.RoleError, "согласие"):
            roles.set_enabled(user_id, True)
        with self.assertRaisesRegex(roles.RoleError, "включите посещаемость"):
            roles.apply(user_id, "student", "Иванов", "Иван", "", "ИП-514")
        state = roles.set_enabled(user_id, True, consent=True)
        self.assertEqual((state["enabled"], state["consent"], state["badge"]), (True, True, "none"))
        # Выключить можно без согласия, и повторное включение его уже не спрашивает.
        roles.set_enabled(user_id, False)
        self.assertTrue(roles.set_enabled(user_id, True)["enabled"])

    def test_names_and_groups_are_normalized_and_validated(self):
        user_id = self.person(1)
        roles.set_enabled(user_id, True, consent=True)
        state = roles.apply(user_id, "student", " иВАНОВ-петров ", "анна", "", "ип 514")
        self.assertEqual((state["lastName"], state["firstName"], state["group"], state["request"]),
                         ("Иванов-Петров", "Анна", "ИП-514", "student"))
        for bad in ("Иванов1", "<b>", "x" * 41):
            with self.assertRaises(roles.RoleError):
                roles.apply(user_id, "student", bad, "Анна", "", "ИП-514")
        with self.assertRaisesRegex(roles.RoleError, "заявку старосты"):          # вне СибГУТИ — только староста
            roles.apply(user_id, "student", "Иванов", "Иван", "", "ИП-514", institution="nstu")
        with self.assertRaisesRegex(roles.RoleError, "Вуз не найден"):
            roles.apply(user_id, "starosta", "Иванов", "Иван", "", "ИП-514", institution="нет-такого")

    def test_only_a_leader_of_the_same_group_confirms_students(self):
        starosta = self.student(1, "Старостин", "Пётр", role="starosta")
        roles.assign_starosta(starosta, "admin:1")
        pupil = self.student(2, "Учеников", "Семён")
        stranger = self.student(3, "Чужой", "Лидер", group="ИП-515", role="starosta")
        roles.assign_starosta(stranger, "admin:1")
        self.assertFalse(roles.can_decide(stranger, pupil))                  # другая группа
        self.assertFalse(roles.can_decide(pupil, pupil))                     # сам себя
        with self.assertRaisesRegex(roles.RoleError, "старост"):
            roles.decide_student(pupil, True, f"user:{stranger}", stranger)
        card = roles.decide_student(pupil, True, f"user:{starosta}", starosta)
        self.assertEqual((card["badge"], card["method"], card["request"]), ("blue", "starosta", ""))
        with self.assertRaisesRegex(roles.RoleError, "Заявки уже нет"):
            roles.decide_student(pupil, False, f"user:{starosta}", starosta)

    def test_one_starosta_per_group_and_replacement(self):
        first = self.student(1, "Первый", "Староста", role="starosta")
        second = self.student(2, "Второй", "Староста", role="starosta")
        self.assertEqual(roles.assign_starosta(first, "admin:1")["badge"], "gold")
        with self.assertRaises(roles.StarostaConflict) as conflict:
            roles.assign_starosta(second, "admin:1")
        self.assertEqual(conflict.exception.existing["userId"], first)
        roles.assign_starosta(second, "admin:1", replace=True)
        self.assertEqual((roles.card(first)["badge"], roles.card(second)["badge"]), ("blue", "gold"))
        self.assertEqual(roles.remove_starosta(second, "admin:1")["badge"], "blue")

    def test_new_details_drop_verification_but_starosta_request_keeps_blue(self):
        user_id = self.student(1)
        roles.verify(user_id, "admin:1")
        state = roles.apply(user_id, "starosta", "Иванов", "Иван", "Иванович", "ИП-514")
        self.assertEqual((state["badge"], state["request"]), ("blue", "starosta"))
        state = roles.apply(user_id, "student", "Иванов", "Иван", "Иванович", "ИП-515")
        self.assertEqual((state["badge"], state["request"]), ("none", "student"))

    def test_unverify_block_and_lookup(self):
        user_id = self.student(555, username="Ivan_S")
        roles.verify(user_id, "admin:1")
        self.assertEqual(roles.resolve("@ivan_s"), user_id)
        self.assertEqual(roles.resolve(str(roles.number_for(user_id))), user_id)
        self.assertEqual(roles.resolve("#1001"), user_id)
        self.assertEqual(roles.resolve("555"), user_id)
        self.assertIsNone(roles.resolve("@nobody"))
        self.assertEqual(roles.unverify(user_id, "admin:1", "чужой профиль")["badge"], "none")
        self.assertEqual(roles.card(user_id)["note"], "чужой профиль")
        self.assertTrue(roles.set_blocked(user_id, True, "admin:1")["blocked"])
        with self.assertRaisesRegex(roles.RoleError, "отключена"):
            roles.apply(user_id, "student", "Иванов", "Иван", "", "ИП-514")

    def test_search_pending_and_duplicates(self):
        starosta = self.student(1, "Старостин", "Пётр", role="starosta")
        roles.assign_starosta(starosta, "admin:1")
        real = self.student(2, "Иванов", "Иван")
        roles.verify(real, "admin:1")
        fake = self.student(3, "Иванов", "Иван")                  # то же ФИО с другого аккаунта
        members = roles.group_members("ИП-514")
        self.assertEqual([(r["userId"], r["duplicate"]) for r in members["requests"]], [(fake, True)])
        self.assertEqual({m["userId"] for m in members["members"]}, {starosta, real})
        self.assertEqual([c["userId"] for c in roles.search("ип514")][:1], [real])
        self.assertEqual([c["userId"] for c in roles.search("старосты")], [starosta])
        self.assertEqual([c["userId"] for c in roles.pending("student")], [fake])
        self.assertEqual(roles.summary()["students"], 1)

    def test_profile_merge_keeps_verification_and_forget_erases_it(self):
        phone = users.sync({"device_id": "device-1"}, {})["id"]
        roles.set_enabled(phone, True, consent=True)
        roles.apply(phone, "student", "Иванов", "Иван", "", "ИП-514")
        roles.verify(phone, "admin:1")
        number = roles.number_for(phone)
        telegram = users.sync({"tg_user_id": 42}, {})["id"]
        roles.number_for(telegram)
        merged = users.sync({"tg_user_id": 42, "device_id": "device-1"}, {})["id"]
        self.assertEqual(roles.card(merged)["badge"], "blue")
        self.assertEqual(roles.number_for(merged), number)
        users.forget({"tg_user_id": 42})
        self.assertIsNone(roles.card(merged))
        self.assertIsNone(roles.resolve(str(number)))


class MiniAppRoleTests(RolesTestCase):
    def setUp(self):
        super().setUp()

        class Group:
            def __init__(self, name):
                self.name = name

        hooks = patch.dict(mini_app.HOOKS, {
            "status": lambda: {},
            "groups": AsyncMock(return_value={"groups": [Group("ИП-514"), Group("ИП-515")]}),
        })
        hooks.start()
        self.addCleanup(hooks.stop)
        subscription = patch.object(telegram_link, "is_subscribed", AsyncMock(return_value=True))
        subscription.start()
        self.addCleanup(subscription.stop)
        # Уведомления мини-апп шлёт фоном; в тесте прогоняем их явно, чтобы не зависеть от таймингов.
        self.pending = []
        background = patch.object(mini_app, "_background", self.pending.append)
        background.start()
        self.addCleanup(background.stop)
        self.addCleanup(lambda: [coroutine.close() for coroutine in self.pending])
        app = FastAPI()
        app.include_router(mini_app.router)
        self.client = TestClient(app)
        self.addCleanup(self.client.close)

    def post(self, path, tg_id=42, **body):
        init = telegram_data({"user": json.dumps({"id": tg_id, "first_name": "Тест"})})
        response = self.client.post(f"/api/mini/{path}", json={"initData": init, **body})
        while self.pending:
            asyncio.run(self.pending.pop(0))
        return response

    def apply(self, tg_id, role="student", last="Иванов", group="ип514"):
        self.post("roles/settings", tg_id, enabled=True, consent=True)
        return self.post("roles/apply", tg_id, role=role, lastName=last, firstName="Иван",
                         middleName="Иванович", group=group)

    def test_session_carries_state_and_consent_is_required(self):
        session = self.post("session").json()
        self.assertEqual((session["roles"]["number"], session["roles"]["enabled"]), (1001, False))
        self.assertIn("t.me", session["roles"]["supportUrl"])
        response = self.post("roles/settings", enabled=True)
        self.assertEqual(response.status_code, 400)
        self.assertIn("согласие", response.json()["detail"])

    def test_student_request_reaches_the_starosta_who_confirms_in_the_cabinet(self):
        self.apply(7, role="starosta", last="Старостин")
        starosta_id = roles.resolve("7")
        self.assertIn("Заявка на роль старосты", self.sent[-1][1])
        self.assertEqual(self.sent[-1][0], ADMIN)
        roles.assign_starosta(starosta_id, "admin:1")

        response = self.apply(42)
        self.assertEqual((response.json()["request"], response.json()["group"], response.json()["approvers"]),
                         ("student", "ИП-514", 1))
        note = next(item for item in self.sent if item[0] == 7)
        self.assertIn("просит подтвердить", note[1])
        self.assertEqual(note[2][0][0]["callback_data"], f"role_ok:{roles.resolve('42')}")

        self.assertEqual(self.post("roles/group", 42).status_code, 403)       # не староста
        cabinet = self.post("roles/group", 7).json()
        self.assertEqual([r["fullName"] for r in cabinet["requests"]], ["Иванов Иван Иванович"])
        after = self.post("roles/decide", 7, userId=cabinet["requests"][0]["userId"], approve=True).json()
        self.assertEqual(after["requests"], [])
        self.assertEqual(self.post("roles", 42).json()["badge"], "blue")
        self.assertTrue(any("подтверждены как студент" in text for chat, text, _ in self.sent if chat == 42))
        self.assertEqual(self.welcomes[-1][0], 42)

    def test_unknown_group_is_rejected(self):
        response = self.apply(42, group="ЯЯ-999")
        self.assertEqual(response.status_code, 400)
        self.assertIn("нет в расписании", response.json()["detail"])


class BotRoleTests(RolesTestCase):
    def admin(self, text):
        return asyncio.run(admin_bot.handle_message({"from": {"id": ADMIN}, "chat": {"id": ADMIN}, "text": text}))

    def callback(self, data, user=ADMIN):
        return asyncio.run(telegram_link_callback({"id": "c", "data": data, "from": {"id": user},
                                                   "message": {"chat": {"id": user}}}))

    def test_admin_assigns_replaces_and_removes_starosta(self):
        first = self.student(11, "Первый", "Староста", role="starosta")
        second = self.student(12, "Второй", "Староста", role="starosta")
        self.assertTrue(self.admin(f"/starosta {roles.number_for(first)}"))
        self.assertTrue(any(chat == ADMIN and "староста группы ИП-514" in text for chat, text, _ in self.sent))
        self.assertEqual(self.welcomes[-1][0], 11)
        # В /start у старосты кнопок кабинета больше нет (убраны 11.11.2026): кабинет открывается из мини-аппа.
        self.assertFalse(any("Кабинет старосты" in button["text"] for row in self.welcomes[-1][1] for button in row))
        self.admin("/starosta 12")
        self.assertIn("уже есть староста", self.sent[-1][1])
        self.assertEqual(self.sent[-1][2][0][0]["callback_data"], f"admin_star_replace:{second}")
        self.callback(f"admin_star_replace:{second}")
        self.assertEqual((roles.card(first)["badge"], roles.card(second)["badge"]), ("blue", "gold"))
        self.admin("/nestarosta 12")
        self.assertEqual(roles.card(second)["badge"], "blue")

    def test_admin_verifies_revokes_and_lists(self):
        pupil = self.student(21, username="pupil")
        self.admin("/verify @pupil")
        self.assertEqual(roles.card(pupil)["badge"], "blue")
        self.admin("/unverify @pupil фото не совпало")
        self.assertEqual(roles.card(pupil)["note"], "фото не совпало")
        self.assertIn("Причина: фото не совпало", next(t for c, t, _ in reversed(self.sent) if c == 21))
        self.admin("/user 21")
        self.assertIn("Иванов Иван Иванович", self.sent[-1][1])
        self.assertIn("История", self.sent[-1][1])
        self.admin("/users")
        self.assertIn("Посещаемость", self.sent[-1][1])
        self.admin("/users ИП-514")
        self.assertIn("Найдено: 1", self.sent[-1][1])
        self.admin("/user @nobody")
        self.assertIn("не найден", self.sent[-1][1])
        self.admin("/block 21")
        self.assertTrue(roles.card(pupil)["blocked"])

    def test_requests_list_and_decisions_by_buttons(self):
        applicant = self.student(31, role="starosta")
        pupil = self.student(32, "Учеников", "Семён")
        self.admin("/requests")
        keyboards = [kb for chat, text, kb in self.sent if chat == ADMIN and kb]
        self.assertEqual({kb[0][0]["callback_data"] for kb in keyboards},
                         {f"admin_star_ok:{applicant}", f"admin_verify:{pupil}"})
        self.callback(f"admin_star_no:{applicant}")
        self.assertEqual(roles.card(applicant)["request"], "")
        self.assertIn("не подтверждена", next(t for c, t, _ in reversed(self.sent) if c == 31))
        self.callback(f"admin_verify:{pupil}")
        self.assertEqual(roles.card(pupil)["badge"], "blue")

    def test_starosta_confirms_by_telegram_button_only_for_own_group(self):
        starosta = self.student(41, "Старостин", "Пётр", role="starosta")
        roles.assign_starosta(starosta, "admin:1")
        pupil = self.student(42, "Учеников", "Семён")
        self.callback(f"role_ok:{pupil}", user=99)                  # чужой человек
        self.assertEqual(roles.card(pupil)["badge"], "none")
        self.callback(f"role_ok:{pupil}", user=41)
        self.assertEqual(roles.card(pupil)["badge"], "blue")
        self.assertEqual(self.welcomes[-1][0], 42)

    def test_welcome_menu_has_no_cabinet_or_editor_buttons(self):
        for leader in (False, True):
            menu = telegram_link.welcome_keyboard(cabinet=leader, editor=leader)
            texts = [b["text"] for row in menu for b in row]
            self.assertFalse(any("Кабинет" in t or "Изменить расписание" in t for t in texts), texts)
            self.assertTrue(any("Открыть Timora AI" in t for t in texts))
        self.assertIn("#starosta", json.dumps(json.loads(vk_link._keyboard(cabinet=True)), ensure_ascii=False)
                      if vk_link.mini_app_url() else "#starosta")

    def test_ai_button_can_be_switched_off_for_everyone(self):
        with patch.object(telegram_link.runtime_config, "get", return_value="off"):
            menu = telegram_link.welcome_keyboard(cabinet=True)
            self.assertFalse(any("Timora AI" in b["text"] for row in menu for b in row))
            self.assertEqual(menu[0][0]["text"], "🚀 Открыть Timora")


async def telegram_link_callback(callback):
    """Тот же порядок, что в telegram_link: сначала команды администратора, потом старосты."""
    if await admin_bot.handle_callback(callback):
        return True
    return await roles_bot.handle_callback(callback)


if __name__ == "__main__":
    unittest.main()
