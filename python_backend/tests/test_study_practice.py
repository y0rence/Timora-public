import tempfile
from pathlib import Path
import unittest
from unittest.mock import patch

from fastapi import FastAPI
from fastapi.testclient import TestClient

import study_practice
from security import RequestSizeLimitMiddleware


class StudyPracticeTests(unittest.TestCase):
    def test_visibility_retries_and_authorized_removal(self):
        session = ("nstu", "AA", False, "owner")
        app = FastAPI()
        app.include_router(study_practice.router)
        body = {"lesson": "2026-11-24|08:30|English", "id": "a" * 32,
                "cards": [{"word": "apple", "translation": "яблоко"}]}
        with tempfile.TemporaryDirectory() as directory, patch.object(study_practice, "scope") as scope:
            scope.return_value = session
            study_practice.configure(str(Path(directory) / "study.db"))
            with TestClient(app) as client:
                def post(action):
                    return client.post("/api/app/study-practice/" + action, json=body)
                self.assertEqual(post("publish").status_code, 200)
                self.assertEqual(post("publish").status_code, 200)
                body["cards"] = [{"word": "pear", "translation": "груша"}]
                self.assertEqual(post("publish").status_code, 200)
                self.assertEqual(post("get").json()["cards"], body["cards"])
                metadata = client.post("/api/app/study-practice/list", json={"lesson": body["lesson"], "metadata": True})
                self.assertNotIn("cards", metadata.json()["items"][0])
                scope.return_value = ("nstu", "BB", True, "other")
                self.assertEqual(post("list").json()["items"], [])
                self.assertEqual(post("remove").status_code, 404)
                scope.return_value = ("nstu", "AA", False, "peer")
                decks = post("list").json()["items"]
                self.assertEqual(len(decks), 1)
                self.assertFalse(decks[0]["canDelete"])
                self.assertEqual(post("remove").status_code, 404)
                scope.return_value = ("nstu", "AA", True, "leader")
                self.assertEqual(post("remove").status_code, 200)
                self.assertEqual(post("list").json()["items"], [])

    def test_supplied_schedule_must_match_authenticated_group(self):
        app = FastAPI()
        app.include_router(study_practice.router)
        body = {"lesson": "2026-11-24|08:30|English", "id": "a" * 32,
                "cards": [{"word": "apple", "translation": "яблоко"}]}
        with tempfile.TemporaryDirectory() as directory, patch.object(
                study_practice, "scope", return_value=("nstu", "AA-123", True, "owner")):
            study_practice.configure(str(Path(directory) / "study.db"))
            with TestClient(app) as client:
                def post(action, **fields):
                    return client.post(f"/api/app/study-practice/{action}", json={**body, **fields})

                self.assertEqual(post("publish", expectedInstitution="nstu", expectedGroup="aa 123").status_code, 200)
                for action in ("publish", "get", "list", "remove"):
                    with self.subTest(action=action):
                        self.assertEqual(post(action, expectedInstitution="nspu", expectedGroup="AA-123").status_code, 409)
                        self.assertEqual(post(action, expectedInstitution="nstu", expectedGroup="BB-123").status_code, 409)
                self.assertEqual(post("get").json()["cards"], body["cards"])

    def test_quiz_validates_generated_questions(self):
        import json
        from unittest.mock import AsyncMock

        app = FastAPI()
        app.include_router(study_practice.router)
        questions = [{"prompt": f"Вопрос {i}", "options": ["a", "b", "c", "d"], "correct": i % 4, "explain": "Так"}
                     for i in range(5)]
        response = AsyncMock(return_value=json.dumps(questions))
        with patch.object(study_practice, "_device_or_401", return_value="device"), \
             patch.object(study_practice.ai_chat, "routes", return_value=[("china-haiku-5-5", "test", "")]), \
             patch.object(study_practice.ai_chat, "_ask_model", response), TestClient(app) as client:
            endpoint = "/api/app/study-practice/quiz"
            self.assertEqual(client.post(endpoint, json={"text": "Математика"}).json(), {"questions": questions})
            response.return_value = '{"invalid": true}'
            self.assertEqual(client.post(endpoint, json={"text": "Математика"}).status_code, 502)

    def test_long_material_is_asked_in_parts_and_trimmed_to_count(self):
        import json
        from unittest.mock import AsyncMock

        app = FastAPI()
        app.include_router(study_practice.router)
        calls = []

        async def answer(model, key, material, *_args, **options):
            calls.append(material)
            count = int(options["system_prompt"].split("ровно из ")[1].split(" ")[0])
            return json.dumps([{"prompt": f"Часть {len(calls)}, вопрос {n}", "options": ["a", "b", "c", "d"], "correct": 0, "explain": "да"}
                               for n in range(count)])

        paragraph = "Абзац конспекта про пределы. " * 200 + "\n"
        with patch.object(study_practice, "_device_or_401", return_value="device"), \
             patch.object(study_practice.ai_chat, "routes", return_value=[("china-haiku-5-5", "test", "")]), \
             patch.object(study_practice.ai_chat, "_ask_model", AsyncMock(side_effect=answer)), TestClient(app) as client:
            # 40 000 знаков — три части по абзацам: в каждую приходит непрерывный отрывок, а не только начало.
            text = paragraph * 7
            found = client.post("/api/app/study-practice/quiz", json={"text": text, "count": 10}).json()
            self.assertEqual(len(found["questions"]), 10)
            expected = len(study_practice._chunks(text, study_practice.QUIZ_CHUNK))
            self.assertEqual((expected, len(calls)), (4, 4))                     # по два абзаца на часть
            self.assertEqual("".join(calls).strip(), text.strip())
            self.assertLessEqual(max(map(len, calls)), study_practice.QUIZ_CHUNK + len(paragraph))
            self.assertTrue(all(chunk.startswith("Абзац конспекта") for chunk in calls))
            self.assertGreater(len(calls[1]), study_practice.QUIZ_CHUNK // 2)
            self.assertEqual(found["questions"][0]["explain"], "да")
            calls.clear()
            found = client.post("/api/app/study-practice/quiz",
                                json={"text": "Короткая тема", "count": 3, "explain": False}).json()
            self.assertEqual([question["explain"] for question in found["questions"]], ["", "", ""])
            self.assertEqual(client.post("/api/app/study-practice/quiz", json={"text": "x", "count": 2}).status_code, 422)

    def test_generated_cards_are_cleaned_and_deduplicated(self):
        import json
        from unittest.mock import AsyncMock

        app = FastAPI()
        app.include_router(study_practice.router)
        raw = json.dumps([{"word": " Предел ", "translation": "Число, к которому стремится функция."},
                          {"word": "предел", "translation": "Повтор"},
                          {"word": "", "translation": "Пустое слово"},
                          {"word": "Производная", "translation": "Скорость изменения функции."}])
        response = AsyncMock(return_value=raw)
        with patch.object(study_practice, "_device_or_401", return_value="device"), \
             patch.object(study_practice.ai_chat, "routes", return_value=[("china-haiku-5-5", "test", "")]), \
             patch.object(study_practice.ai_chat, "_ask_model", response), TestClient(app) as client:
            endpoint = "/api/app/study-practice/cards"
            found = client.post(endpoint, json={"text": "Пределы и производные", "count": 4}).json()["cards"]
            self.assertEqual(found, [{"word": "Предел", "translation": "Число, к которому стремится функция."},
                                     {"word": "Производная", "translation": "Скорость изменения функции."}])
            self.assertEqual(client.post(endpoint, json={"text": ""}).status_code, 422)
            response.return_value = "не JSON"
            self.assertEqual(client.post(endpoint, json={"text": "Пределы", "count": 40}).status_code, 502)

    def test_personal_deck_needs_no_group_and_is_visible_to_owner_only(self):
        app = FastAPI()
        app.include_router(study_practice.router)
        key = {"lesson": "personal", "personal": True, "id": "c" * 32, "title": "  Мои   термины ",
               "cards": [{"word": "apple", "translation": "яблоко"}]}
        with tempfile.TemporaryDirectory() as directory, patch.object(
                study_practice, "_device_or_401", return_value="device"), patch.object(
                study_practice, "device_profile", return_value="owner") as who, patch.object(
                study_practice, "member", return_value=("", "", False)):
            study_practice.configure(str(Path(directory) / "study.db"))
            with TestClient(app) as client:
                endpoint = "/api/app/study-practice/"
                # Без группы набор для пары недоступен, личный — доступен.
                self.assertEqual(client.post(endpoint + "publish", json={**key, "personal": False}).status_code, 403)
                self.assertEqual(client.post(endpoint + "publish", json=key).status_code, 200)
                self.assertEqual(client.post(endpoint + "get", json=key).json()["cards"], key["cards"])
                listed = client.post(endpoint + "list", json={"lesson": "personal", "personal": True}).json()["items"]
                self.assertEqual([item["title"] for item in listed], ["Мои термины"])
                self.assertTrue(listed[0]["canDelete"])
                # Чужой набор в том же пространстве «personal» не виден ни списком, ни по id.
                who.return_value = "other"
                self.assertEqual(client.post(endpoint + "list", json={"lesson": "personal", "personal": True}).json()["items"], [])
                self.assertEqual(client.post(endpoint + "get", json=key).status_code, 404)
                self.assertEqual(client.post(endpoint + "remove", json=key).status_code, 404)

    def test_feed_lists_own_and_group_decks_with_flags(self):
        app = FastAPI()
        app.include_router(study_practice.router)
        lesson = "2026-11-24|08:30|English"
        with tempfile.TemporaryDirectory() as directory, patch.object(
                study_practice, "_device_or_401", return_value="device"), patch.object(
                study_practice, "device_profile", return_value="student") as who, patch.object(
                study_practice, "member", return_value=("nstu", "AA", False)), patch.object(
                study_practice, "scope", return_value=("nstu", "AA", False, "student")) as scopes:
            study_practice.configure(str(Path(directory) / "study.db"))
            with TestClient(app) as client:
                endpoint = "/api/app/study-practice/"
                client.post(endpoint + "publish", json={"lesson": lesson, "id": "1" * 32,
                                                        "cards": [{"word": "a", "translation": "б"}]})
                # Личный набор хранится вне группы: для него сервер выбирает пространство «-».
                scopes.return_value = ("-", "", False, "student")
                client.post(endpoint + "publish", json={"lesson": "personal", "personal": True, "id": "2" * 32,
                                                        "title": "Своё", "cards": [{"word": "x", "translation": "y"}]})
                # Набор одногруппницы: виден в ленте, но не даёт права удалять.
                scopes.return_value = ("nstu", "AA", False, "peer")
                client.post(endpoint + "publish", json={"lesson": lesson, "id": "3" * 32,
                                                        "cards": [{"word": "c", "translation": "д"}] * 2})
                items = client.post(endpoint + "all", json={}).json()["items"]
                self.assertEqual([item["id"][0] for item in items], ["3", "2", "1"])     # свежие сверху
                by_id = {item["id"][0]: item for item in items}
                self.assertEqual((by_id["3"]["count"], by_id["3"]["mine"], by_id["3"]["canDelete"]), (2, False, False))
                self.assertEqual((by_id["3"]["lessonName"], by_id["3"]["title"]), ("English", "English"))
                self.assertEqual((by_id["1"]["mine"], by_id["1"]["personal"], by_id["1"]["canDelete"]), (True, False, True))
                self.assertEqual((by_id["2"]["personal"], by_id["2"]["title"]), (True, "Своё"))
                # Группа сменилась: чужой набор прежней группы из ленты пропадает, свои остаются.
                who.return_value = "student"
                scopes.return_value = ("nstu", "AA", False, "student")
                with patch.object(study_practice, "member", return_value=("nstu", "BB", False)):
                    self.assertEqual([item["id"][0] for item in client.post(endpoint + "all", json={}).json()["items"]],
                                     ["2", "1"])

    def test_pdf_upload_passes_real_request_size_middleware(self):
        app = FastAPI()
        app.include_router(study_practice.router)
        app.add_middleware(RequestSizeLimitMiddleware)
        with patch.object(study_practice, "_device_or_401", return_value="device"), TestClient(app) as client:
            rejected_as_pdf = client.post("/api/app/study-practice/quiz", json={"pdf": "A" * 70_000})
            self.assertEqual(rejected_as_pdf.status_code, 422)
            too_large = client.post("/api/app/study-practice/quiz", json={"pdf": "A" * (9 * 1024 * 1024)})
            self.assertEqual(too_large.status_code, 413)

    def test_normalized_duplicate_choices_are_rejected(self):
        import json
        question = {"prompt": "Вопрос?", "options": ["A", " A ", "B", "C"], "correct": 0}
        self.assertIsNone(study_practice._parse_questions(json.dumps([question] * 5)))

    def test_concurrent_publications_remain_one_complete_deck(self):
        from concurrent.futures import ThreadPoolExecutor

        app = FastAPI()
        app.include_router(study_practice.router)
        with tempfile.TemporaryDirectory() as directory, patch.object(
                study_practice, "scope", return_value=("nstu", "AA", False, "owner")):
            study_practice.configure(str(Path(directory) / "study.db"))
            with TestClient(app) as client, ThreadPoolExecutor(max_workers=4) as pool:
                key = {"lesson": "2026-11-24|08:30|English", "id": "b" * 32}
                editions = [[{"word": f"word {n}", "translation": f"translation {n}"}] for n in range(8)]
                statuses = list(pool.map(lambda cards: client.post(
                    "/api/app/study-practice/publish", json={**key, "cards": cards}).status_code, editions))
                self.assertEqual(statuses, [200] * len(editions))
                decks = client.post("/api/app/study-practice/list", json=key).json()["items"]
                self.assertEqual(len(decks), 1)
                self.assertIn(decks[0]["cards"], editions)


class GenerationTests(unittest.IsolatedAsyncioTestCase):
    @staticmethod
    def question(text):
        return {"prompt": text, "options": ["А", "Б", "В", "Г"], "correct": 0, "explain": "Ответ"}

    async def test_quiz_samples_late_sections_and_omits_duplicate_questions(self):
        import json
        from unittest.mock import AsyncMock

        material = "\n".join(letter * 100 for letter in "ABC")

        async def ask(route, chunk, prompt, tokens):
            return json.dumps([self.question("Общий вопрос?"), self.question(chunk[0] + "1"),
                               self.question(chunk[0] + "2")])

        with patch.multiple(study_practice, QUIZ_CHUNK=110, _route=lambda: ("model", "key", ""),
                            _ask=AsyncMock(side_effect=ask)):
            result = await study_practice.generate_quiz(study_practice.QuizRequest(text=material, count=5))
        self.assertEqual([q["prompt"] for q in result["questions"]], ["Общий вопрос?", "A1", "B1", "C1", "A2"])

    async def test_quiz_deadline_includes_second_wave(self):
        import asyncio
        from fastapi import HTTPException
        from unittest.mock import AsyncMock

        async def ask(*args):
            await asyncio.Event().wait()

        with patch.multiple(study_practice, QUIZ_DEADLINE=0.01, QUIZ_CHUNK=10,
                            _route=lambda: ("model", "key", ""), _ask=AsyncMock(side_effect=ask)):
            with self.assertRaises(HTTPException) as raised:
                await study_practice.generate_quiz(study_practice.QuizRequest(text="A " * 100, count=5))
        self.assertEqual(raised.exception.status_code, 504)

    async def test_busy_pdf_returns_retryable_error(self):
        from fastapi import HTTPException

        with patch.object(study_practice.attachments, "extract", side_effect=study_practice.attachments.PdfBusy):
            with self.assertRaises(HTTPException) as raised:
                await study_practice._material(study_practice.QuizRequest(pdf="A"))
        self.assertEqual(raised.exception.status_code, 503)
        self.assertEqual(raised.exception.headers, {"Retry-After": "5"})

    def test_blank_question_is_rejected(self):
        import json
        self.assertIsNone(study_practice._parse_questions(json.dumps([self.question("   ")]), 1))

    def test_flashcards_limit_and_invalid_field_types(self):
        import json

        data = [{"word": [], "translation": "Invalid"},
                {"word": "Invalid", "translation": {"value": "not a string"}}]
        data += [{"word": str(n), "translation": "Ответ"} for n in range(6)]
        cards = study_practice._parse_cards(json.dumps(data), 4)
        self.assertEqual([card.word for card in cards], ["0", "1", "2", "3"])
