import XCTest
@testable import UniqIOS

/// Одинаковые пары в одно время — одна карточка: преподаватели через запятую, аудитория один раз.
final class LessonMergeTests: XCTestCase {
    private func lesson(_ teachers: [String], room: String, type: String = "Лабораторная работа",
                        subgroups: [LessonPart]? = nil) -> Lesson {
        Lesson(start: "10:15", end: "11:50", name: "Программирование", type: type, teachers: teachers, room: room,
               subgroups: subgroups)
    }

    func testSameNameAndRoomWithDifferentTeachersBecomeOneLesson() {
        let merged = Lesson.mergingDuplicates([lesson(["Иванов И. И."], room: "а.422"), lesson(["Петров П. П."], room: "а.422"),
                                               Lesson(start: "12:10", end: "13:45", name: "Математика", type: "Лекция",
                                                      teachers: ["Смирнова А. А."], room: "а.301")])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].teachers, ["Иванов И. И.", "Петров П. П."])
        XCTAssertEqual(merged[0].room, "а.422")
        XCTAssertNil(merged[0].subgroups)
    }

    func testSubgroupsInOneRoomCollapseDifferentRoomsStay() {
        let sameRoom = lesson([], room: "а.422 / а.422", subgroups: [
            LessonPart(subgroup: "Подгруппа 1", teachers: ["Иванов И. И."], room: "а.422"),
            LessonPart(subgroup: "Подгруппа 2", teachers: ["Петров П. П."], room: "а.422"),
        ])
        let collapsed = Lesson.mergingDuplicates([sameRoom])[0]
        XCTAssertNil(collapsed.subgroups)
        XCTAssertEqual(collapsed.teachers, ["Иванов И. И.", "Петров П. П."])
        XCTAssertEqual(collapsed.room, "а.422")

        let twoRooms = lesson([], room: "а.422 / а.419", subgroups: [
            LessonPart(subgroup: "Подгруппа 1", teachers: ["Иванов И. И."], room: "а.422"),
            LessonPart(subgroup: "Подгруппа 2", teachers: ["Петров П. П."], room: "а.419"),
        ])
        XCTAssertEqual(Lesson.mergingDuplicates([twoRooms])[0].subgroupParts.count, 2)
    }

    func testDifferentRoomsAreNotMerged() {
        XCTAssertEqual(Lesson.mergingDuplicates([lesson(["Иванов И. И."], room: "а.422"), lesson(["Петров П. П."], room: "а.419")]).count, 2)
    }
}
