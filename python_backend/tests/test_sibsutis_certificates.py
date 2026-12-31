"""Справки СибГУТИ. Синтетическая форма, временная БД, без доступа к вузу."""
import asyncio
from contextlib import ExitStack
import tempfile
import unittest
from unittest.mock import AsyncMock, patch

from fastapi import HTTPException

import certificate_flow
import eios_client as eios
import native_api as api

KIND = "По месту требования"
FORM = f"""<form method="post"><input type="hidden" name="sessid" value="current">
<select name="RecordBook"><option value="">Выбрать</option><option value="123">Зачётка</option></select>
<select name="typeOf"><option value="doc">{KIND}</option></select>
<select name="amount"><option value="2">2</option></select>
<button name="field" value="yes">Да</button></form>"""
TABLE = """<table><tr><th>Вид справки</th><th>Количество</th><th>Создана</th><th>Статус</th></tr>
<tr><td>По месту требования</td><td>2</td><td>31.12.26 14:00</td><td>Новая</td></tr></table>"""
HISTORY = eios._parse_orders(TABLE)


class SibCertificates(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        folder = stack.enter_context(tempfile.TemporaryDirectory())
        stack.enter_context(patch.object(api, "DB_PATH", folder + "/test.db"))
        for key in ("_CERT_CACHE", "_CERT_RECENT", "_CERT_LOCKS"):
            stack.enter_context(patch.object(api, key, {}))
        stack.enter_context(patch.object(eios, "_new_session", side_effect=AssertionError("unexpected network")))
        stack.enter_context(patch.object(eios, "_proxies", return_value=["first", "second"]))
        stack.enter_context(patch.object(eios, "_authed_cert_page", AsyncMock(return_value=FORM)))
        self.post = stack.enter_context(patch.object(eios, "_post", AsyncMock(return_value=FORM)))
        self.get = stack.enter_context(patch.object(eios, "_get", AsyncMock(return_value=FORM + TABLE)))
        self.session = stack.enter_context(patch.object(eios, "_new_session", return_value=AsyncMock()))
        self.listing = stack.enter_context(patch.object(eios, "list_orders", AsyncMock(return_value=[])))

    async def order(self):
        return await api.order_certificate("student", "test", KIND, 2)

    async def test_post_uses_current_form_and_ignores_login_in_header(self):
        self.post.return_value = '<input name="USER_PASSWORD">' + FORM + TABLE
        self.get.return_value = FORM
        with patch.object(eios.asyncio, "sleep", AsyncMock()):
            items = await self.order()
        self.assertEqual(items[0].text, KIND)
        self.assertEqual(self.post.await_count, 1)
        data = dict(self.post.await_args.args[2])
        self.assertEqual([data[k] for k in ("typeOf", "amount", "RecordBook", "field", "sessid")],
                         ["doc", "2", "123", "yes", "current"])

    async def test_lost_post_response_recovers_by_reading_history_once(self):
        self.post.side_effect = eios.EiosError("lost reply")
        self.listing.return_value = HISTORY
        self.assertEqual((await self.order())[0].amount, "2")
        self.assertEqual(self.post.await_count, 1)
        self.listing.assert_awaited_once()
        api._CERT_RECENT.clear()
        with self.assertRaises(HTTPException) as raised:
            await self.order()
        self.assertEqual(raised.exception.status_code, 409)
        self.assertEqual(self.post.await_count, 1)

    async def test_silent_response_does_not_replay_with_next_proxy_or_after_restart(self):
        self.get.return_value = FORM
        with patch.object(eios.asyncio, "sleep", AsyncMock()):
            with self.assertRaises(HTTPException) as raised:
                await self.order()
        self.assertEqual(raised.exception.code, "eios_certificate_unconfirmed")
        api._CERT_RECENT.clear()
        with self.assertRaises(HTTPException) as blocked:
            await self.order()
        self.assertEqual(blocked.exception.code, "eios_certificate_pending")
        self.assertEqual(self.post.await_count, 1)
        self.assertEqual(self.session.call_count, 1)

    async def test_rejected_order_is_not_success_and_can_be_corrected(self):
        self.get.return_value = FORM + TABLE.replace("Новая", "Отклонена")
        with self.assertRaises(HTTPException) as raised:
            await self.order()
        self.assertEqual(raised.exception.code, "eios_certificate_rejected")
        self.get.return_value = FORM + TABLE
        self.assertEqual((await self.order())[0].text, KIND)

    async def test_unavailable_type_does_not_submit_or_block_the_next_attempt(self):
        with patch.object(eios, "_authed_cert_page", AsyncMock(return_value=FORM.replace(KIND, "Другая"))):
            with self.assertRaises(HTTPException) as raised:
                await self.order()
        self.assertEqual(raised.exception.code, "eios_certificate_form")
        self.post.assert_not_awaited()
        self.assertEqual(len(await self.order()), 1)

    async def test_double_tap_only_creates_one_order(self):
        results = await asyncio.gather(self.order(), self.order(), return_exceptions=True)
        self.assertEqual(sum(isinstance(i, list) for i in results), 1)
        self.assertEqual([i.status_code for i in results if isinstance(i, HTTPException)], [409])
        self.assertEqual(self.post.await_count, 1)

    async def test_late_history_does_not_erase_confirmation(self):
        started, finish = asyncio.Event(), asyncio.Event()

        async def slow(*args):
            started.set()
            await finish.wait()
            return []

        self.listing.side_effect = slow
        old = asyncio.create_task(api.certificate_orders("student", "test", force=True))
        await started.wait()
        fresh = await self.order()
        finish.set()
        self.assertEqual(await old, fresh)

    def test_old_row_losing_its_cancel_button_does_not_confirm_a_new_order(self):
        before = [dict(HISTORY[0], task_id="321")]
        self.assertFalse(eios._order_added(before, HISTORY, KIND, 2))
        self.assertEqual(certificate_flow.stage("Выполнено"), "ready")
        self.assertEqual(certificate_flow.stage("Не выполнено"), "processing")

    def test_universities_do_not_share_reservations(self):
        for inst in ("sibsutis", "ngmu"):
            journal = certificate_flow.OrderJournal(api.DB_PATH, "student", inst)
            self.assertTrue(journal.reserve(KIND, 2))
