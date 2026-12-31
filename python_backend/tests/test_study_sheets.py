"""Свои Google-таблицы в «Учёбе» (22.10.2026): ссылка, строка заголовков, строка студента, хранение."""
import asyncio
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import AsyncMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import study_sheets


class LinkTests(unittest.TestCase):
    def test_edit_link_with_gid(self):
        source = study_sheets.parse_link(
            "https://docs.google.com/spreadsheets/d/1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789/edit#gid=123456")
        self.assertEqual(source, {"kind": "d", "id": "1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789", "gid": "123456"})
        self.assertEqual(study_sheets.export_url(source),
                         "https://docs.google.com/spreadsheets/d/1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789/export?format=csv&gid=123456")

    def test_published_link(self):
        source = study_sheets.parse_link(
            "docs.google.com/spreadsheets/d/e/2PACX-1vSabcdefghijklmnopqrstuvwxyz/pubhtml?gid=7&single=true")
        self.assertEqual(source["kind"], "e")
        self.assertIn("/pub?output=csv&gid=7", study_sheets.export_url(source))

    def test_other_hosts_are_refused(self):
        for url in ("https://evil.example/spreadsheets/d/1AbCdEfGhIjKlMnOpQrStUv/edit",
                    "https://docs.google.com.evil.example/spreadsheets/d/1AbCdEfGhIjKlMnOpQrStUv/edit",
                    "https://docs.google.com/document/d/1AbCdEfGhIjKlMnOpQrStUv/edit",
                    "https://docs.google.com/spreadsheets/d/../../etc/edit"):
            with self.assertRaises(study_sheets.SheetError, msg=url):
                study_sheets.parse_link(url)

    def test_redirects_only_to_google_hosts(self):
        self.assertTrue(study_sheets._redirect_ok("https://doc-0g-0s-sheets.googleusercontent.com/export/x"))
        self.assertFalse(study_sheets._redirect_ok("http://doc-0g.googleusercontent.com/x"))
        self.assertFalse(study_sheets._redirect_ok("https://169.254.169.254/latest"))
        self.assertFalse(study_sheets._redirect_ok("https://googleusercontent.com.evil.example/x"))


class TableTests(unittest.TestCase):
    CSV = ("Ведомость по физике,,,\n"
           ",,,\n"
           "№,ФИО,Лаб 1,Лаб 2\n"
           "1,Иванов Иван Иванович,5,4\n"
           "2,Петров П. С.,3,\n"
           "3,Иванова Анна,5,5\n,,,\n").encode()

    def test_parse_and_header(self):
        rows = study_sheets.parse_csv(self.CSV)
        self.assertEqual(len(rows), 6)                    # пустые строки в конце отброшены
        self.assertEqual(study_sheets.header_row(rows), 2)
        self.assertEqual(rows[2], ["№", "ФИО", "Лаб 1", "Лаб 2"])

    def test_find_person_by_name_and_initial(self):
        body = study_sheets.parse_csv(self.CSV)[3:]
        self.assertEqual(study_sheets.find_person(body, "Иванов", "Иван"), [0])
        self.assertEqual(study_sheets.find_person(body, "Петров", "Павел"), [1])        # «Петров П.»
        self.assertEqual(study_sheets.find_person(body, "Сидоров", "Олег"), [])
        self.assertEqual(study_sheets.find_person(body, "", "", custom="иванова ан"), [2])

    def test_cells_and_size_are_limited(self):
        wide = (",".join(f"c{i}" for i in range(100)) + "\n").encode()
        rows = study_sheets.parse_csv(wide)
        self.assertEqual(len(rows[0]), study_sheets.MAX_COLS)


    def test_first_row_of_headerless_table_is_a_record(self):
        rows = [["1", "Иванов Иван", "зачёт"], ["2", "Петров Пётр", "не зачёт"]]
        result = study_sheets._sheet_payload("1", "Таблица", "",
                                             {"firstName": "Иван", "lastName": "Иванов"},
                                             rows, 1.0, [], "", False)
        self.assertEqual(result["rows"], rows)
        self.assertEqual(result["mine"], [0])

    def test_comments_and_another_first_name_do_not_match(self):
        header = ["Имя", "Фамилия", "Комментарий", "Отчество"]
        rows = [["Олег", "Иванов", "Иван", "Иванович"],
                ["Иван", "Петров", "Иванов Иван Иванович", "Иванович"],
                ["Иван", "Иванов", "", "Петрович"],
                ["И.", "Иванов", "", "Иванович"]]
        self.assertEqual(study_sheets.find_person(rows, "Иванов", "Иван", "Иванович", header=header), [3])

    def test_truncation_distinguishes_limits_from_exact_fit(self):
        with patch.multiple(study_sheets, MAX_ROWS=2, MAX_COLS=2, MAX_CELL=3):
            self.assertFalse(study_sheets._parse_csv(b"abc,2\nghi,4\n\n")[1])
            for malformed in (b"abcd,2", b"abc,2,3", b"abc,2\nghi,4\n5,6"):
                self.assertTrue(study_sheets._parse_csv(malformed)[1])


class CachedTableTests(unittest.IsolatedAsyncioTestCase):
    async def test_temporary_failure_preserves_cached_rows_but_refusal_does_not(self):
        source = {"kind": "d", "id": "test_sheet_example", "gid": ""}
        with patch.dict(study_sheets._CACHE, clear=True), patch.dict(study_sheets._LOCKS, clear=True):
            with patch.object(study_sheets, "_download", new=AsyncMock(return_value=b"1,2")):
                original = await study_sheets.fetch(source)
            with patch.object(study_sheets, "_download",
                              new=AsyncMock(side_effect=study_sheets.SheetUnavailable("temporarily unavailable"))):
                self.assertEqual(await study_sheets.fetch(source, force=True), original)
            with patch.object(study_sheets, "_download", new=AsyncMock(side_effect=study_sheets.SheetError("no access"))):
                with self.assertRaises(study_sheets.SheetError):
                    await study_sheets.fetch(source, force=True)
                with self.assertRaises(study_sheets.SheetError):
                    await study_sheets.fetch(source)



class StorageTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        study_sheets.configure(os.path.join(self.tmp.name, "db.sqlite3"))
        patcher_e = patch.object(study_sheets.users, "encrypt", side_effect=lambda text: "enc:" + text)
        patcher_d = patch.object(study_sheets.users, "decrypt", side_effect=lambda text: text[4:] if text else "")
        patcher_e.start(); patcher_d.start()
        self.addCleanup(patcher_e.stop); self.addCleanup(patcher_d.stop)
        self.addCleanup(self.tmp.cleanup)

    def test_add_view_remove_and_privacy(self):
        url = "https://docs.google.com/spreadsheets/d/1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789/edit#gid=5"
        added = study_sheets.add_sheet("user-1", url, "  Физика  ")
        self.assertEqual(added["title"], "Физика")
        self.assertEqual([s["title"] for s in study_sheets.list_sheets("user-1")], ["Физика"])
        self.assertEqual(study_sheets.list_sheets("user-2"), [])                      # чужие не видны
        with self.assertRaises(study_sheets.SheetError):
            asyncio.run(study_sheets.view("user-2", added["id"], {}))
        rows = study_sheets.parse_csv(TableTests.CSV)
        with patch.object(study_sheets, "fetch", AsyncMock(return_value=(rows, 1.0, False))):
            result = asyncio.run(study_sheets.view("user-1", added["id"], {"lastName": "Иванов", "firstName": "Иван"}))
        self.assertEqual(result["header"], ["№", "ФИО", "Лаб 1", "Лаб 2"])
        self.assertEqual(result["mine"], [0])
        self.assertEqual(result["preamble"], ["Ведомость по физике"])
        with self.assertRaises(study_sheets.SheetError):                                # чужой не удалит — и узнает об этом
            study_sheets.remove_sheet("user-2", added["id"])
        self.assertEqual(len(study_sheets.list_sheets("user-1")), 1)
        study_sheets.remove_sheet("user-1", added["id"])
        self.assertEqual(study_sheets.list_sheets("user-1"), [])


    def test_corrupted_saved_link_has_readable_error(self):
        added = study_sheets.add_sheet("user-1", GroupSheetTests.URL, "Таблица")
        with study_sheets._require() as db:
            db.execute("UPDATE study_sheets SET source=? WHERE id=?", ("enc:invalid", added["id"]))
        with self.assertRaisesRegex(study_sheets.SheetError, "повреждена"):
            study_sheets._record("user-1", added["id"])

    def test_concurrent_additions_respect_both_limits(self):
        from concurrent.futures import ThreadPoolExecutor

        def attempt(add):
            try:
                add()
                return True
            except study_sheets.SheetError as error:
                self.assertIn("не больше", str(error))
                return False

        operations = (
            lambda: study_sheets.add_sheet("user-1", GroupSheetTests.URL, "Личная"),
            lambda: study_sheets.add_group_sheet("leader", "sibsutis", "ИП-514", GroupSheetTests.URL, "Общая"),
        )
        with patch.multiple(study_sheets, MAX_SHEETS=2, MAX_GROUP_SHEETS=2):
            for add in operations:
                with ThreadPoolExecutor(max_workers=6) as pool:
                    self.assertEqual(sum(pool.map(attempt, [add] * 6)), 2)



class GroupSheetTests(StorageTests):
    """Таблицы группы: добавляет староста, видят студенты группы, ФИО у каждого своё, «!» до ввода ФИО."""
    URL = "https://docs.google.com/spreadsheets/d/1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789/edit#gid=5"

    def test_group_members_see_it_with_attention_until_name_is_set(self):
        added = study_sheets.add_group_sheet("starosta", "sibsutis", "ИП-514", self.URL, " Рейтинг ")
        self.assertTrue(added["id"].startswith("g"))
        mine = study_sheets.list_sheets("student", "sibsutis", "ип-514")
        self.assertEqual([(s["title"], s.get("shared"), s.get("needsName")) for s in mine], [("Рейтинг", True, True)])
        self.assertEqual(study_sheets.list_sheets("outsider", "sibsutis", "ИП-515"), [])      # чужая группа
        self.assertEqual(study_sheets.list_sheets("student"), [])                              # без группы — только личные

        study_sheets.update_sheet("student", added["id"], "", "Иванов Иван", "sibsutis", "ИП-514")
        again = study_sheets.list_sheets("student", "sibsutis", "ИП-514")[0]
        self.assertFalse(again["needsName"])
        self.assertEqual(again["match"], "Иванов Иван")
        self.assertTrue(study_sheets.list_sheets("friend", "sibsutis", "ИП-514")[0]["needsName"])  # у других своё

    def test_view_uses_personal_name_and_refuses_outsiders(self):
        added = study_sheets.add_group_sheet("starosta", "sibsutis", "ИП-514", self.URL, "Рейтинг")
        study_sheets.update_sheet("student", added["id"], "", "Петров П.", "sibsutis", "ИП-514")
        rows = study_sheets.parse_csv(TableTests.CSV)
        with patch.object(study_sheets, "fetch", AsyncMock(return_value=(rows, 1.0, False))):
            result = asyncio.run(study_sheets.view("student", added["id"], {"lastName": "Иванов", "firstName": "Иван"},
                                                   False, "", "sibsutis", "ИП-514"))
            self.assertEqual(result["mine"], [1])
            with self.assertRaises(study_sheets.SheetError):
                asyncio.run(study_sheets.view("outsider", added["id"], {}, False, "", "sibsutis", "ИП-515"))

    def test_hiding_is_personal_and_leader_removal_is_for_everyone(self):
        added = study_sheets.add_group_sheet("starosta", "sibsutis", "ИП-514", self.URL, "Рейтинг")
        study_sheets.remove_sheet("student", added["id"], "sibsutis", "ИП-514")
        self.assertEqual(study_sheets.list_sheets("student", "sibsutis", "ИП-514"), [])
        self.assertEqual(len(study_sheets.list_sheets("friend", "sibsutis", "ИП-514")), 1)
        self.assertEqual([i["title"] for i in study_sheets.list_group_sheets("sibsutis", "ИП-514")], ["Рейтинг"])
        self.assertTrue(study_sheets.remove_group_sheet("sibsutis", "ИП-514", added["id"]))
        self.assertEqual(study_sheets.list_sheets("friend", "sibsutis", "ИП-514"), [])
        self.assertFalse(study_sheets.remove_group_sheet("sibsutis", "ИП-514", added["id"]))

    def test_limit_and_bad_links(self):
        for index in range(study_sheets.MAX_GROUP_SHEETS):
            study_sheets.add_group_sheet("starosta", "sibsutis", "ИП-514", self.URL, f"T{index}")
        with self.assertRaises(study_sheets.SheetError):
            study_sheets.add_group_sheet("starosta", "sibsutis", "ИП-514", self.URL, "лишняя")
        with self.assertRaises(study_sheets.SheetError):
            study_sheets.add_group_sheet("starosta", "sibsutis", "ИП-516", "https://evil.example/x", "x")


class TabTests(StorageTests):
    """Несколько листов в одной таблице: список листов, выбор листа, чужой лист — отказ."""
    HTML = ('items.push({name: "Зимняя сессия", pageUrl: "x", gid: "78101039"});'
            'items.push({name: "Летняя сессия\\/2026", pageUrl: "y", gid: "942061179"});')

    def test_tabs_are_listed_and_switching_fetches_the_chosen_sheet(self):
        self.assertEqual(study_sheets._tabs_from(self.HTML),
                         [{"gid": "78101039", "name": "Зимняя сессия"},
                          {"gid": "942061179", "name": "Летняя сессия/2026"}])
        url = "https://docs.google.com/spreadsheets/d/1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789/edit#gid=78101039"
        added = study_sheets.add_sheet("user-1", url, "Экзамены")
        rows = study_sheets.parse_csv(TableTests.CSV)
        tabs = study_sheets._tabs_from(self.HTML)
        fetch = AsyncMock(return_value=(rows, 1.0, False))
        with patch.object(study_sheets, "tabs_of", AsyncMock(return_value=tabs)), \
             patch.object(study_sheets, "fetch", fetch):
            first = asyncio.run(study_sheets.view("user-1", added["id"], {}))
            second = asyncio.run(study_sheets.view("user-1", added["id"], {}, False, "942061179"))
            with self.assertRaises(study_sheets.SheetError):
                asyncio.run(study_sheets.view("user-1", added["id"], {}, False, "999"))
            with self.assertRaises(study_sheets.SheetError):
                asyncio.run(study_sheets.view("user-1", added["id"], {}, False, "12x"))
        self.assertEqual(first["gid"], "78101039")
        self.assertEqual([t["current"] for t in first["tabs"]], [True, False])
        self.assertEqual(second["gid"], "942061179")
        self.assertEqual([t["current"] for t in second["tabs"]], [False, True])
        self.assertEqual(fetch.await_args_list[-1].args[0]["gid"], "942061179")


if __name__ == "__main__":
    unittest.main()
