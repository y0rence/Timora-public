"""Факт СибГУТИ на дату — только пары с записью на эту дату, а не весь день.

14.10.2026 у ИП-415 по шаблону было четыре пары, в факте вуза — одна (лекция 09:50), и сервер
заменял фактом весь день: студенты видели одну пару. Тесты держат правило «факт поверх шаблона».
"""
from __future__ import annotations

import asyncio
import builtins
from datetime import date
import importlib
import json
import os
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest
from unittest.mock import AsyncMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
_real_open = builtins.open


def _without_env(path, *args, **kwargs):
    if isinstance(path, (str, os.PathLike)) and str(path).endswith('.env'):
        raise FileNotFoundError(path)
    return _real_open(path, *args, **kwargs)


with patch('builtins.open', side_effect=_without_env):
    api = importlib.import_module('native_api')
import sibsutis_sync  # noqa: E402

DAY = date(2026, 10, 14)        # среда нечётной недели


def plan_row(start, discipline, kind='Лекционные занятия', room='а.218 (К.1)', **overrides):
    """Строка недельного шаблона — как её собирает sibsutis_sync."""
    base = {'ID': '', 'DATE_BEGIN': f'0001-01-03 {start}:00', 'WEEK_DAY': 'Среда', 'WEEK': 'Нечетная',
            'COURSE': '', 'GROUP': 'ИП-415', 'TEACHER': 'Иванов Иван Иванович', 'CLASSROOM': room,
            'TYPE_LESSON': kind, 'DISCIPLINE': discipline, 'SUBGROUP': None, 'PROJECT_SCHEDULE': None}
    base.update(overrides)
    return base


def fact_row(start, discipline, kind='Лекционные занятия', room='а.218 (К.1)', day=DAY, **overrides):
    """Строка факта на дату — как её отдаёт eios_client.parse_fact_days."""
    return plan_row(start, discipline, kind, room, DATE_BEGIN=f'{day.isoformat()} {start}:00', WEEK='', **overrides)


TEMPLATE = [
    plan_row('09:50', 'Архитектура распределенных приложений'),
    plan_row('13:45', 'Архитектура распределенных приложений', 'Практические занятия', 'а.402 (К.1)'),
    plan_row('13:45', 'Визуальное программирование', 'Практические занятия', 'а.420 (К.5)'),
    plan_row('15:35', 'Операционные системы'),
]


def starts(lessons):
    return [(lesson.start, lesson.name, lesson.room) for lesson in lessons]


class OverlayTests(unittest.TestCase):
    def setUp(self):
        self.addCleanup(patch.stopall)
        patch.object(api, 'parity_base', return_value='2026-08-31').start()
        patch.object(api, 'teaching_end', return_value='2026-12-31').start()
        self.template = api.lessons_for_group(TEMPLATE, 'ИП-415', DAY)

    def overlay(self, rows):
        return api.overlay_fact(self.template, api.dedupe_lessons([api.lesson_from_item(r) for r in rows]))

    def test_partial_fact_keeps_the_rest_of_the_day(self):
        merged = self.overlay([fact_row('09:50', 'Архитектура распределенных приложений')])
        self.assertEqual([lesson.start for lesson in merged], ['09:50', '13:45', '13:45', '15:35'])

    def test_fact_replaces_only_its_own_slot(self):
        merged = self.overlay([fact_row('15:35', 'Операционные системы', room='а.459 (К.3)')])
        self.assertEqual(starts(merged)[-1], ('15:35', 'Операционные системы', 'а.459 (К.3)'))
        self.assertEqual(len(merged), 4)

    def test_fact_adds_a_moved_lesson_into_a_free_slot(self):
        merged = self.overlay([fact_row('11:40', 'Экономика', 'Практические занятия', 'а.211 (К.1)')])
        self.assertEqual([lesson.start for lesson in merged], ['09:50', '11:40', '13:45', '13:45', '15:35'])

    def test_empty_fact_does_not_cancel_the_day(self):
        self.assertEqual(starts(api.overlay_fact(self.template, [])), starts(self.template))
        self.assertEqual(starts(api.overlay_fact(self.template, None)), starts(self.template))


class CacheLimitTests(unittest.TestCase):
    def test_bounded_cache_drops_the_oldest(self):
        cache = {}
        for key in ['a', 'b', 'c']:
            api.put_bounded(cache, key, key.upper(), 2)
        self.assertEqual(list(cache), ['b', 'c'])
        api.put_bounded(cache, 'b', 'B2', 2)              # обновлённая запись становится самой свежей
        api.put_bounded(cache, 'd', 'D', 2)
        self.assertEqual(cache, {'b': 'B2', 'd': 'D'})

    def test_day_cache_never_grows_past_its_limit(self):
        self.addCleanup(api.STUDENT_DAY_CACHE.clear)
        with patch.object(api, 'STUDENT_DAY_CACHE_LIMIT', 3), patch.object(api, 'db_set_json'):
            for number in range(10):
                api.set_cached_student_lessons(f'ИП-{number}', DAY, [])
        self.assertEqual(len(api.STUDENT_DAY_CACHE), 3)


class ProviderGroupsTests(unittest.TestCase):
    """27.10: сайт вуза пару минут не отвечал — список групп берётся из последнего удачного."""

    def setUp(self):
        api.PROVIDER_GROUPS_CACHE.clear()
        self.addCleanup(api.PROVIDER_GROUPS_CACHE.clear)
        self.saved = {}
        patch.object(api, 'db_set_json', side_effect=self.saved.__setitem__).start()
        patch.object(api, 'db_get_json', side_effect=self.saved.get).start()
        self.addCleanup(patch.stopall)

    def test_last_good_list_survives_a_site_outage(self):
        class Provider:
            down = False

            async def group_details(self):
                if self.down:
                    raise api.HTTPException(503, 'Сайт вуза временно недоступен.')
                return [{'id': 'ЛД-201', 'name': 'ЛД-201', 'institute': 'Лечебный', 'course': 2}]

        provider = Provider()
        first = asyncio.run(api.provider_group_items('ngmu', provider))
        self.assertEqual(self.saved['groups:ngmu'], first)
        provider.down = True
        api.PROVIDER_GROUPS_CACHE.clear()                      # как после перезапуска — остаётся только база
        self.assertEqual(asyncio.run(api.provider_group_items('ngmu', provider)), first)

    def test_outage_without_a_saved_list_is_still_reported(self):
        class Provider:
            async def groups(self):
                raise api.HTTPException(503, 'Сайт вуза временно недоступен.')

        with self.assertRaises(api.HTTPException):
            asyncio.run(api.provider_group_items('nstu', Provider()))


class EndpointTests(unittest.IsolatedAsyncioTestCase):
    """Один день и диапазон дней должны отдавать одно и то же — их смотрят разные клиенты."""

    def setUp(self):
        self.addCleanup(patch.stopall)
        patch.object(api, 'parity_base', return_value='2026-08-31').start()
        patch.object(api, 'teaching_end', return_value='2026-12-31').start()
        patch.object(api, 'STUDENT_DAY_CACHE', {}).start()
        patch.object(api, 'FACT_CACHE', {}).start()
        patch.object(api, 'db_get_json', return_value=None).start()
        patch.object(api, 'db_set_json').start()
        patch.object(api, 'sibsutis_plan_schedule', AsyncMock(return_value=TEMPLATE)).start()
        patch.object(api, 'nsk_today', return_value=date(2026, 10, 13)).start()
        self.dated = {'sibsutis_fact': {}, 'sibsutis_month': {}}
        patch.object(api, 'sibsutis_dated_groups', side_effect=lambda day, prefix='sibsutis_fact': {
            api.canon_group(name): rows for name, rows in self.dated[prefix].get(day, {}).items()}).start()

    async def both(self):
        day = await api._schedule_plain(api.GroupPayload(group='ИП-415', date='14.10.2026', institution='sibsutis'))
        ranged = await api._schedule_days_plain('sibsutis', 'ИП-415', DAY, DAY)
        return starts(day['lessons']), starts(ranged['days']['14.10.2026'])

    async def test_ip415_sees_all_four_lessons_with_a_one_lesson_fact(self):
        self.dated['sibsutis_fact'][DAY] = {'ИП-415': [fact_row('09:50', 'Архитектура распределенных приложений')]}
        day, ranged = await self.both()
        self.assertEqual(day, ranged)
        self.assertEqual([start for start, _, _ in day], ['09:50', '13:45', '13:45', '15:35'])

    async def test_room_change_from_fact_wins_in_both_paths(self):
        self.dated['sibsutis_fact'][DAY] = {'ИП-415': [fact_row('09:50', 'Архитектура распределенных приложений',
                                                                room='а.459 (К.3)')]}
        day, ranged = await self.both()
        self.assertEqual(day, ranged)
        self.assertEqual(day[0], ('09:50', 'Архитектура распределенных приложений', 'а.459 (К.3)'))

    async def test_month_template_is_the_whole_day_and_fact_goes_on_top(self):
        self.dated['sibsutis_month'][DAY] = {'ИП-415': [fact_row('08:00', 'Физика')]}
        self.dated['sibsutis_fact'][DAY] = {'ИП-415': [fact_row('11:40', 'Экономика')]}
        day, ranged = await self.both()
        self.assertEqual(day, ranged)
        self.assertEqual([(start, name) for start, name, _ in day], [('08:00', 'Физика'), ('11:40', 'Экономика')])


class SyncStorageTests(unittest.TestCase):
    """Отменённый перенос не должен висеть в расписании, а история прошлых дней — пропадать."""

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.db = sqlite3.connect(str(Path(self.directory.name) / 'sync.sqlite'))
        self.db.execute('CREATE TABLE settings(key TEXT PRIMARY KEY, value TEXT)')
        self.addCleanup(self.db.close)

    def put(self, iso, groups):
        sibsutis_sync.upsert(self.db, f'sibsutis_fact:{iso}', {'saved_at': 1, 'groups': groups})

    def groups(self, iso):
        row = self.db.execute('SELECT value FROM settings WHERE key=?', (f'sibsutis_fact:{iso}',)).fetchone()
        return json.loads(row[0])['groups'] if row else None

    def test_future_facts_follow_the_site_and_past_ones_are_kept(self):
        self.put('2026-10-10', {'ИП-415': ['прошлый перенос']})
        self.put('2026-10-15', {'ИП-415': ['перенос отменён'], 'ИП-514': ['сбой скачивания'], 'ИВ-221': ['старое']})
        self.put('2026-10-20', {'ИП-415': ['перенос отменён']})
        fresh = {'2026-10-15': {'ИВ-221': ['новое']}}
        sibsutis_sync.store_dated(self.db, 'sibsutis_fact', fresh, '2026-10-14',
                                  fetched={'ИП-415', 'ИВ-221'}, replace_months={'2026-10'})
        self.assertEqual(self.groups('2026-10-10'), {'ИП-415': ['прошлый перенос']})
        self.assertEqual(self.groups('2026-10-15'), {'ИП-514': ['сбой скачивания'], 'ИВ-221': ['новое']})
        self.assertIsNone(self.groups('2026-10-20'))

    def test_months_outside_the_crawl_are_not_touched(self):
        self.put('2027-01-12', {'ИП-415': ['экзамен']})
        sibsutis_sync.store_dated(self.db, 'sibsutis_fact', {}, '2026-10-14',
                                  fetched={'ИП-415'}, replace_months={'2026-10'})
        self.assertEqual(self.groups('2027-01-12'), {'ИП-415': ['экзамен']})


if __name__ == '__main__':
    unittest.main()


class SyncRetryTests(unittest.TestCase):
    """15.10.2026 сайт СибГУТИ лежал утром: сбор упал за 9 секунд и не пробовал снова до следующей ночи."""

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.report = Path(self.directory.name) / "sibsutis_sync_last.json"
        self.addCleanup(patch.stopall)
        patch.object(sibsutis_sync, "REPORT_PATH", self.report).start()
        patch.object(sibsutis_sync, "DB", str(Path(self.directory.name) / "none.sqlite")).start()
        patch.object(sibsutis_sync, "credentials", return_value=("owner", "secret")).start()
        patch.object(sibsutis_sync, "semester_months", return_value=([(2026, 10)], date(2026, 8, 31))).start()
        patch.object(sibsutis_sync, "session_months", return_value=[]).start()
        patch.object(sibsutis_sync, "RETRY_MINUTES", (10, 20)).start()
        self.sleep = patch.object(sibsutis_sync.time, "sleep").start()

    def run_with(self, collect):
        with patch.object(sibsutis_sync, "collect", collect), patch.dict(os.environ, {"EIOS_SYNC_ONLY": ""}):
            return sibsutis_sync.main()

    def test_unreachable_site_is_retried_and_reported_plainly(self):
        collect = AsyncMock(side_effect=sibsutis_sync.eios_client.EiosError("Нет связи с сайтом СибГУТИ"))
        self.assertEqual(self.run_with(collect), 1)
        self.assertEqual(collect.await_count, 3)                       # первая попытка и ещё две
        self.assertEqual([call.args[0] for call in self.sleep.call_args_list], [600, 1200])
        report = json.loads(self.report.read_text())
        self.assertTrue(report["unreachable"])
        self.assertIn("сайт СибГУТИ не отвечает", report["error"])
        self.assertIn("попыток: 3", report["error"])

    def test_wrong_password_is_not_retried(self):
        collect = AsyncMock(side_effect=sibsutis_sync.eios_client.EiosAuthError("Неверный логин или пароль ЭИОС"))
        self.assertEqual(self.run_with(collect), 1)
        self.assertEqual(collect.await_count, 1)
        self.sleep.assert_not_called()
        self.assertIn("Неверный логин", json.loads(self.report.read_text())["error"])

    def test_backup_run_skips_when_today_is_already_done(self):
        today = sibsutis_sync.datetime.now(sibsutis_sync.NSK).date().isoformat()
        self.report.write_text(json.dumps({"started": f"{today}T06:01:59+07:00", "applied": True}))
        collect = AsyncMock()
        self.assertEqual(self.run_with(collect), 0)
        collect.assert_not_awaited()
        # Вчерашний удачный сбор не мешает сегодняшнему; принудительный запуск — всегда.
        self.report.write_text(json.dumps({"started": "2026-10-14T06:01:59+07:00", "applied": True}))
        self.assertFalse(sibsutis_sync.already_done_today())
        self.report.write_text(json.dumps({"started": f"{today}T06:01:59+07:00", "applied": True}))
        with patch.dict(os.environ, {"EIOS_SYNC_FORCE": "1"}):
            self.assertFalse(sibsutis_sync.already_done_today())
