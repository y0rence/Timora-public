import XCTest
@testable import UniqIOS

/// Режим «Расписание преподавателя»: сопоставление ФИО с сокращениями и объединение с парами своей группы.
final class TeacherScheduleTests: XCTestCase {
    private func lesson(_ start: String, _ end: String, _ name: String, teacher: String = "", groups: [String]? = nil) -> Lesson {
        var lesson = Lesson(start: start, end: end, name: name, type: "Лекция", teachers: teacher.isEmpty ? [] : [teacher],
                            room: "402")
        lesson.groups = groups
        return lesson
    }

    func testNameMatchesAbbreviationsAndTitles() {
        XCTAssertTrue(TeacherName.matches("Иванов И.И.", "Иванов Иван Иванович"))
        XCTAssertTrue(TeacherName.matches("доц. Иванов И. И.", "Иванов Иван Иванович"))
        XCTAssertTrue(TeacherName.matches("ИВАНОВ ИВАН ИВАНОВИЧ", "Иванов И.И."))
        XCTAssertTrue(TeacherName.matches("Ёлкин А.Б.", "Елкин Андрей Борисович"))
        XCTAssertFalse(TeacherName.matches("Иванов А.П.", "Иванов Иван Иванович"))
        XCTAssertFalse(TeacherName.matches("Петров И.И.", "Иванов Иван Иванович"))
    }

    func testSearchFindsAbbreviatedTeacherByFullName() {
        let teachers = [Teacher(name: "Иванов И.И.", subjects: ["Физика"], email: ""),
                        Teacher(name: "Иванова М.С.", subjects: ["Химия"], email: ""),
                        Teacher(name: "Петров П.П.", subjects: [], email: "")]
        let found = TeacherName.search("Иванов Иван Иванович", in: teachers)
        XCTAssertEqual(found.first?.name, "Иванов И.И.")
        XCTAssertFalse(found.contains { $0.name == "Петров П.П." })
        XCTAssertEqual(TeacherName.search("иванов", in: teachers).count, 2)
    }

    func testMergeMarksStudyingLessonsAndDeduplicatesOwnLessons() {
        let teaching = [lesson("10:15", "11:50", "Физика", groups: ["ИП-511", "ИП-512"])]
        let studying = [
            lesson("08:30", "10:05", "Матанализ", teacher: "Петров П.П."),
            // Свою группу он ведёт сам — эта пара уже есть среди его пар.
            lesson("10:15", "11:50", "Физика", teacher: "Иванов И.И."),
            lesson("12:00", "13:35", "Физика (лаб.)", teacher: "Иванов И. И."),
        ]
        let merged = TeacherSchedule.merge(teaching: teaching, studying: studying, teacher: "Иванов И.И.",
                                           studentGroup: "ИП-514")
        XCTAssertEqual(merged.map(\.start), ["08:30", "10:15", "12:00"])
        XCTAssertEqual(merged[0].origin, .studying)
        XCTAssertEqual(merged[0].groups, ["ИП-514"])
        XCTAssertEqual(merged[1].origin, .teaching)
        XCTAssertEqual(merged[1].groups, ["ИП-511", "ИП-512"])
        XCTAssertEqual(merged[2].origin, .teaching)
    }

    func testOverlapWarningOnlyForStudyingLessons() {
        let day = TeacherSchedule.merge(teaching: [lesson("10:15", "11:50", "Физика")],
                                        studying: [lesson("11:00", "12:35", "Английский", teacher: "Смит Д.")],
                                        teacher: "Иванов И.И.")
        let studying = day.first { $0.origin == .studying }!
        let teaching = day.first { $0.origin == .teaching }!
        XCTAssertTrue(TeacherSchedule.overlapsTeaching(studying, in: day))
        XCTAssertFalse(TeacherSchedule.overlapsTeaching(teaching, in: day))
    }

    func testCacheSuffixSeparatesSources() {
        var settings = TeacherScheduleSettings(enabled: true, name: "Иванов И.И.", studentGroup: "")
        XCTAssertFalse(settings.cacheSuffix.isEmpty)
        let alone = settings.cacheSuffix
        settings.studentGroup = "ИП-514"
        XCTAssertNotEqual(settings.cacheSuffix, alone)
        settings.enabled = false
        XCTAssertEqual(settings.cacheSuffix, "")
        XCTAssertEqual(TeacherScheduleSettings(enabled: true, name: "  ").cacheSuffix, "")
    }

    func testLessonOriginSurvivesCacheRoundTrip() throws {
        let original = lesson("10:15", "11:50", "Физика", groups: ["ИП-514"]).with(origin: .studying)
        let decoded = try JSONDecoder().decode(Lesson.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded.origin, .studying)
        XCTAssertEqual(decoded.groups, ["ИП-514"])
        // Ответ сервера без новых полей по-прежнему читается.
        let server = #"{"id":"\#(UUID().uuidString)","start":"08:30","end":"10:05","name":"Физика","type":"Лекция","teachers":[],"room":"1"}"#
        XCTAssertNil(try JSONDecoder().decode(Lesson.self, from: Data(server.utf8)).origin)
    }
}
