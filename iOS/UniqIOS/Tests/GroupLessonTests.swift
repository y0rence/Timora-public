import XCTest
@testable import UniqIOS

/// 13.10: пары старосты в iOS — разбор ответа сервера, форма «Добавить пару» и подпись при слиянии с парой вуза.
final class GroupLessonTests: XCTestCase {
    func testScheduleLessonKeepsStarostaMark() throws {
        let json = """
        {"id":"7f1b7d2e-2d52-5a52-9f0b-4f2f4d6b2c11","start":"09:50","end":"11:25","name":"Математика",
         "type":"Лекция","teachers":[],"room":"","kind":"lecture",
         "custom":{"id":2,"by":"deputy","repeat":"once"}}
        """
        let lesson = try JSONDecoder().decode(Lesson.self, from: Data(json.utf8))
        XCTAssertEqual(lesson.custom?.id, 2)
        XCTAssertEqual(lesson.custom?.signature, "✏️ Добавил староста")
    }

    func testMergingWithOfficialPairKeepsStarostaMark() {
        let official = Lesson(start: "09:50", end: "11:25", name: "Математика", type: "Лекция", teachers: ["Иванов И. И."], room: "а.422")
        let added = Lesson(start: "09:50", end: "11:25", name: "математика", type: "Лекция", teachers: [], room: "а.422",
                           custom: LessonCustom(id: 2, by: "starosta"))
        let merged = Lesson.mergingDuplicates([official, added])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].custom?.id, 2)
    }

    func testEntryDecodesWithDefaultsAndDescribesRepeat() throws {
        let json = """
        {"items":[{"id":3,"name":"Базы данных","type":"Практика","teacher":"","room":"а.101","start":"13:45","end":"15:20",
                   "repeat":"weekly","date":"2026-10-14","until":"2026-12-01","next":"2026-10-14","by":"starosta"},
                  {"id":4,"name":"Физика"}],
         "canEdit":true}
        """
        let response = try JSONDecoder().decode(GroupLessonsResponse.self, from: Data(json.utf8))
        XCTAssertTrue(response.canEdit)
        XCTAssertEqual(response.items[0].repeating, .weekly)
        XCTAssertTrue(response.items[0].whenText.hasPrefix("Каждую неделю"))
        XCTAssertTrue(response.items[0].whenText.contains("до 1 декабря"))
        XCTAssertEqual(response.items[0].timeText, "13:45–15:20 · ауд. а.101")
        XCTAssertEqual(response.items[1].repeating, .once)          // урезанный ответ не роняет разбор
    }

    func testDraftBuildsServerBody() {
        var draft = GroupLessonDraft(date: GroupLessonDates.day("2026-10-14")!)
        draft.name = "  Базы данных "
        draft.startTime = GroupLessonDates.time("13:45")!
        draft.endTime = GroupLessonDates.time("15:20")!
        draft.repeating = .weekly
        draft.hasUntil = false
        XCTAssertTrue(draft.isValid)
        let body = draft.body(institution: "sibsutis", group: "ИП-514")
        XCTAssertEqual(body["name"] as? String, "Базы данных")
        XCTAssertEqual(body["start"] as? String, "13:45")
        XCTAssertEqual(body["end"] as? String, "15:20")
        XCTAssertEqual(body["date"] as? String, "2026-10-14")
        XCTAssertEqual(body["repeat"] as? String, "weekly")
        XCTAssertEqual(body["until"] as? String, "")
        draft.repeating = .once
        draft.hasUntil = true
        XCTAssertEqual(draft.body(institution: "sibsutis", group: "ИП-514")["until"] as? String, "")   // у разовой «до» не бывает
    }

    func testDraftRequiresNameAndOrderedTime() {
        var draft = GroupLessonDraft()
        XCTAssertFalse(draft.isValid)
        draft.name = "Физика"
        XCTAssertTrue(draft.isValid)
        draft.endTime = draft.startTime
        XCTAssertFalse(draft.isValid)
    }

    func testEditingExistingEntryKeepsItsId() throws {
        let json = #"{"id":5,"name":"Химия","start":"08:00","end":"09:35","repeat":"biweekly","date":"2026-10-20","until":"2026-12-15"}"#
        let entry = try JSONDecoder().decode(GroupLessonEntry.self, from: Data(json.utf8))
        let draft = GroupLessonDraft(entry: entry)
        XCTAssertEqual(draft.id, 5)
        XCTAssertEqual(draft.repeating, .biweekly)
        XCTAssertTrue(draft.hasUntil)
        XCTAssertEqual(draft.body(institution: "sibsutis", group: "ИП-514")["until"] as? String, "2026-12-15")
    }
}
