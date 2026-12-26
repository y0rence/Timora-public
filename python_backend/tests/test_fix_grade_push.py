"""GRADE-PUSH: пуш в приложение о новой оценке (gradePush) и работа переключателя gradeNotify end-to-end.

Пуш идёт на все устройства аккаунта (push_devices связаны с пользователем через user_devices.device_id)
независимо от сообщения бота в Telegram/VK: у каждой из двух настроек свой выключатель. Транспорт APNs и
отправка бота подменены — ничего никуда не уходит.
"""

import asyncio
from datetime import datetime
from pathlib import Path
import sys
import unittest
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch
from zoneinfo import ZoneInfo

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import grades_watch
import profile_sync
import push
import users
from test_roles import RolesTestCase

NOON = datetime(2026, 10, 20, 12, 0, tzinfo=ZoneInfo("Asia/Novosibirsk")).timestamp()
TOKEN_A, TOKEN_B, TOKEN_C = "a" * 64, "b" * 64, "c" * 64


def grade(discipline="Физика", control="Экзамен", value="", semester="1 семестр 2026/2027"):
    return SimpleNamespace(discipline=discipline, controlType=control, value=value, sourceTitle=semester)


def recording_apns(answers, calls):
    """httpx.AsyncClient без сети: (среда, токен) -> (код, причина). Запоминает и тело пуша."""
    class Response:
        def __init__(self, status, reason):
            self.status_code, self.reason = status, reason
        def json(self):
            return {"reason": self.reason} if self.reason else {}

    class Client:
        def __init__(self, **kwargs):
            pass
        async def __aenter__(self):
            return self
        async def __aexit__(self, *args):
            return False
        async def post(self, url, content, headers):
            import json as json_module
            env = "development" if "sandbox" in url else "production"
            token = url.rsplit("/", 1)[1]
            calls.append((env, token, json_module.loads(content)))
            status, reason = answers.get((env, token), (200, ""))
            if status == 0:                      # «0» — сеть легла: запрос не дошёл
                raise ConnectionError("offline")
            return Response(status, reason)

    return Client


class PushTextTests(unittest.TestCase):
    """GRADE-PUSH-01: заголовок и текст пуша об оценках."""

    def test_one_grade_is_one_discipline_and_mark(self):
        self.assertEqual(grades_watch.push_text([("Физика", "Экзамен", "5")]),
                         ("📘 Новая оценка", "Физика — 5"))

    def test_several_grades_show_the_first_and_how_many_more(self):
        title, body = grades_watch.push_text([("Физика", "Экзамен", "5"), ("Химия", "Зачёт", "зачтено"),
                                              ("История", "КТ1", "2")])
        self.assertEqual(title, "📘 Новые оценки")
        self.assertEqual(body, "Физика — 5\n…и ещё 2")


class WatchPushTests(RolesTestCase):
    def setUp(self):
        super().setUp()
        for module in (grades_watch, profile_sync, push):
            original = module._STATE.copy()
            self.addCleanup(lambda mod=module, state=original: mod._STATE.update(state))
        grades_watch.configure(users._STATE["db_path"])
        profile_sync.configure(users._STATE["db_path"])
        push._STATE.update({"jwt": "", "jwt_at": 0.0, "key": None, "key_source": ""})
        push.configure(users._STATE["db_path"])
        self.fetch = AsyncMock(return_value={"grades": [grade()]})
        old = dict(grades_watch.HOOKS)
        grades_watch.HOOKS.update({"grades": self.fetch})
        self.addCleanup(lambda: (grades_watch.HOOKS.clear(), grades_watch.HOOKS.update(old)))
        self.messages = []

    async def notify(self, platform, messenger_id, text):
        self.messages.append((platform, messenger_id, text))

    def cycle(self, at, transport=None):
        """Круг наблюдателя; transport — подменённый httpx.AsyncClient для APNs (None — без пуша в сеть)."""
        if transport is None:
            return asyncio.run(grades_watch.run_once(self.notify, at))
        with patch("httpx.AsyncClient", transport):
            return asyncio.run(grades_watch.run_once(self.notify, at))

    def apns_calls(self, answers=None):
        calls = []
        return calls, recording_apns(answers or {}, calls)

    def with_key(self):
        """Настоящий ES256-ключ из тестовой директории: push.send требует настроенный APNs."""
        from cryptography.hazmat.primitives import serialization
        from cryptography.hazmat.primitives.asymmetric import ec

        key = ec.generate_private_key(ec.SECP256R1())
        path = Path(self.tmp.name) / "AuthKey_GRADE.p8"
        path.write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                           serialization.NoEncryption()))
        env = patch.dict("os.environ", {"APNS_KEY_PATH": str(path), "APNS_KEY_ID": "KEYGRD", "APNS_TEAM_ID": "TEAMG"})
        env.start()
        self.addCleanup(env.stop)

    def linked(self, tg_id=1, vk_id=2, device="phone-1"):
        identity = {"tg_user_id": tg_id, "eios_login": "student@sibsutis.ru"}
        if vk_id:
            identity["vk_user_id"] = vk_id
        if device:
            identity["device_id"] = device
        return users.sync(identity, {"eiosPassword": "секрет"})["id"]

    def bind_device(self, user_id: str, device: str) -> None:
        """Второе устройство того же аккаунта: привязка происходит при входе (users.sync с device_id)."""
        users.sync({"tg_user_id": 1, "device_id": device}, {})

    def new_grade(self):
        self.fetch.return_value = {"grades": [grade(value="5")]}

    # GRADE-PUSH-01: новая оценка — и сообщение бота, и пуш на каждое устройство.

    def test_new_grade_sends_bot_message_and_push_to_every_device(self):
        self.with_key()
        user = self.linked()
        self.bind_device(user, "phone-1b")                                     # второй телефон того же студента
        push.register(TOKEN_A, device_id="phone-1", institution="sibsutis", group="ИП-514")
        push.register(TOKEN_B, device_id="phone-1b")
        calls, transport = self.apns_calls()
        self.assertEqual(self.cycle(NOON, transport), 0)                       # первый снимок молчит
        self.assertEqual(calls, [])
        self.new_grade()
        calls, transport = self.apns_calls()
        self.assertEqual(self.cycle(NOON + grades_watch.CHECK_EVERY + 5, transport), 2)   # TG + VK
        self.assertEqual(sorted(token for _, token, _ in calls), sorted([TOKEN_A, TOKEN_B]))
        env, token, alert = calls[0]
        self.assertEqual(alert["aps"]["category"], "grades")                   # тап открывает «Учёба»
        self.assertEqual(alert["aps"]["alert"]["title"], "📘 Новая оценка")
        self.assertEqual(alert["aps"]["alert"]["body"], "Физика — 5")
        # Пуш ушёл в ту же среду, в которой зарегистрировано устройство.
        envs = {target["token"]: target["env"] for target in push.user_devices(user)}
        self.assertEqual({token: env for _, token, _ in calls}, envs)

    def test_push_title_and_body_for_several_grades(self):
        self.with_key()
        self.linked()
        push.register(TOKEN_A, device_id="phone-1")
        self.cycle(NOON)
        self.fetch.return_value = {"grades": [grade(value="5"), grade(discipline="Химия", control="Зачёт", value="зачтено")]}
        calls, transport = self.apns_calls()
        self.cycle(NOON + grades_watch.CHECK_EVERY + 5, transport)
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0][2]["aps"]["alert"]["title"], "📘 Новые оценки")
        self.assertEqual(calls[0][2]["aps"]["alert"]["body"], "Физика — 5\n…и ещё 1")

    def test_first_snapshot_is_silent_even_with_devices(self):
        self.with_key()
        self.linked()
        push.register(TOKEN_A, device_id="phone-1")
        calls, transport = self.apns_calls()
        self.assertEqual(self.cycle(NOON, transport), 0)
        self.assertEqual(self.messages, [])
        self.assertEqual(calls, [])

    def test_grade_notify_off_silences_bot_but_push_still_goes(self):
        # Переключатель мини-аппа «Уведомлять о новых оценках» глушит только сообщение бота.
        self.with_key()
        user = self.linked()
        push.register(TOKEN_A, device_id="phone-1")
        self.cycle(NOON)
        profile_sync.set_settings(user, {"gradeNotify": False})
        self.new_grade()
        calls, transport = self.apns_calls()
        self.assertEqual(self.cycle(NOON + grades_watch.CHECK_EVERY + 5, transport), 0)
        self.assertEqual(self.messages, [])
        self.assertEqual([token for _, token, _ in calls], [TOKEN_A])

    def test_grade_push_off_silences_push_but_bot_still_writes(self):
        self.with_key()
        user = self.linked()
        push.register(TOKEN_A, device_id="phone-1")
        self.cycle(NOON)
        profile_sync.set_settings(user, {"gradePush": False})
        self.new_grade()
        calls, transport = self.apns_calls()
        self.assertEqual(self.cycle(NOON + grades_watch.CHECK_EVERY + 5, transport), 2)
        self.assertEqual({(p, i) for p, i, _ in self.messages}, {("telegram", 1), ("vk", 2)})
        self.assertEqual(calls, [])

    def test_failed_push_keeps_bot_message_and_the_watcher_going(self):
        self.with_key()
        user = self.linked()
        push.register(TOKEN_A, device_id="phone-1")
        self.cycle(NOON)
        self.new_grade()
        calls, transport = self.apns_calls({("production", TOKEN_A): (0, "")})     # сеть APNs легла
        self.assertEqual(self.cycle(NOON + grades_watch.CHECK_EVERY + 5, transport), 2)
        self.assertEqual(len(self.messages), 2)
        # Следующий круг по-прежнему пишет и пушит — сбой не сломал наблюдателя.
        self.fetch.return_value = {"grades": [grade(value="5"), grade(discipline="Химия", value="4")]}
        self.cycle(NOON + 2 * grades_watch.CHECK_EVERY + 10)
        self.assertEqual(len(self.messages), 4)

    def test_unconfigured_apns_keeps_bot_message(self):
        # Ключа APNs на сервере нет: push.send падает с PushError, но сообщение бота должно уйти.
        self.linked()
        self.cycle(NOON)
        self.new_grade()
        calls, transport = self.apns_calls()
        self.assertEqual(self.cycle(NOON + grades_watch.CHECK_EVERY + 5, transport), 2)
        self.assertEqual(len(self.messages), 2)
        self.assertEqual(calls, [])

    def test_devices_of_other_people_get_nothing(self):
        self.with_key()
        self.linked(tg_id=1, vk_id=2, device="phone-1")
        other = users.sync({"tg_user_id": 7, "device_id": "phone-9"}, {})["id"]
        push.register(TOKEN_A, device_id="phone-1")
        push.register(TOKEN_C, device_id="phone-9")
        self.cycle(NOON)
        self.new_grade()
        calls, transport = self.apns_calls()
        self.cycle(NOON + grades_watch.CHECK_EVERY + 5, transport)
        self.assertEqual([token for _, token, _ in calls], [TOKEN_A])
        self.assertNotIn(TOKEN_C, [token for _, token, _ in calls])

    def test_no_devices_no_push_and_no_crash(self):
        self.with_key()
        self.linked(device="")                       # аккаунт без зарегистрированных устройств
        self.cycle(NOON)
        self.new_grade()
        self.assertEqual(self.cycle(NOON + grades_watch.CHECK_EVERY + 5), 2)
        self.assertEqual(len(self.messages), 2)

    def test_user_devices_join_devices_to_the_account(self):
        user = self.linked()
        self.bind_device(user, "phone-1b")
        push.register(TOKEN_A, device_id="phone-1")
        push.register(TOKEN_B, device_id="phone-1b")
        found = push.user_devices(user)
        self.assertEqual(sorted(row["token"] for row in found), [TOKEN_A, TOKEN_B])
        self.assertEqual({row["env"] for row in found}, {"production"})
        push.unregister(TOKEN_A)
        self.assertEqual([row["token"] for row in push.user_devices(user)], [TOKEN_B])

    # GRADE-PUSH-02: настройки приходят от клиентов через sync/settings (profile_sync.set_settings) и
    # наблюдатель слушается их.

    def test_sync_settings_accepts_both_grade_keys_and_the_watcher_obey(self):
        self.with_key()
        user = self.linked()
        push.register(TOKEN_A, device_id="phone-1")
        self.cycle(NOON)
        # Ровно то, что делает /sync/settings (мини-апп и приложение) при выключении обоих тумблеров.
        profile_sync.set_settings(user, {"gradeNotify": False}, at=NOON)
        self.new_grade()
        calls, transport = self.apns_calls()
        self.assertEqual(self.cycle(NOON + grades_watch.CHECK_EVERY + 5, transport), 0)
        self.assertEqual(self.messages, [], "gradeNotify=false глушит сообщение бота")
        self.assertEqual([token for _, token, _ in calls], [TOKEN_A], "пуш при gradeNotify=false продолжается")

    def test_sync_settings_stores_grade_push_and_watcher_drops_the_push(self):
        user = self.linked()
        # gradePush — такая же общая настройка, как gradeNotify: endpoint sync/settings принимает её.
        profile_sync.set_settings(user, {"gradePush": False}, at=NOON)
        stored = profile_sync.public(user)["settings"]["gradePush"]
        self.assertFalse(stored["value"])
        self.assertFalse(profile_sync.setting(user, "gradePush", True))
        # Пока человек настройку не трогал — включена.
        newcomer = users.sync({"tg_user_id": 9}, {})["id"]
        self.assertTrue(profile_sync.setting(newcomer, "gradePush", True))


if __name__ == "__main__":
    unittest.main()
