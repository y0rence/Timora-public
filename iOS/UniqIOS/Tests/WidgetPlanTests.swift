import XCTest
@testable import UniqIOS

/// Виджет: днём — сегодня, через 3 часа после последней пары — завтра с подписью «Завтра».
final class WidgetPlanTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Novosibirsk")!
        return calendar
    }()

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 9, day: day, hour: hour, minute: minute))!
    }

    private func lesson(_ start: String, _ end: String, _ name: String) -> WidgetLesson {
        WidgetLesson(start: start, end: end, name: name, room: "а.422", type: "Лекция")
    }

    private func schedule(today: [WidgetLesson]?, tomorrow: [WidgetLesson]?, day: Int = 28) -> WidgetSchedule {
        var days: [WidgetDay] = []
        if let today { days.append(WidgetDay(date: "2026-09-\(day)", lessons: today)) }
        if let tomorrow { days.append(WidgetDay(date: "2026-09-\(day + 1)", lessons: tomorrow)) }
        return WidgetSchedule(group: "ИП-514", dayTitle: "Сегодня", lessons: today ?? [], updatedAt: at(day, 7), days: days)
    }

    private lazy var monday = [lesson("08:00", "09:35", "Физика"), lesson("09:50", "11:25", "Математика")]
    private lazy var tuesday = [lesson("10:00", "11:35", "Программирование")]

    func testTodayDuringTheDayWithCurrentLessonInFocus() {
        let plan = WidgetPlan.display(schedule(today: monday, tomorrow: tuesday), now: at(28, 10), calendar: calendar)
        XCTAssertEqual(plan.kind, .today)
        XCTAssertFalse(plan.todayFinished)
        let focus = WidgetPlan.focus(plan.lessons, now: at(28, 10), calendar: calendar)
        XCTAssertEqual(focus?.lesson.name, "Математика")
        XCTAssertEqual(focus?.isNow, true)
    }

    func testTodayStaysThreeHoursAfterTheLastLessonThenTomorrow() {
        let data = schedule(today: monday, tomorrow: tuesday)
        let afterClasses = WidgetPlan.display(data, now: at(28, 12), calendar: calendar)
        XCTAssertEqual(afterClasses.kind, .today)
        XCTAssertTrue(afterClasses.todayFinished)
        XCTAssertEqual(WidgetPlan.display(data, now: at(28, 14, 24), calendar: calendar).kind, .today)
        let evening = WidgetPlan.display(data, now: at(28, 14, 25), calendar: calendar)
        XCTAssertEqual(evening.kind, .tomorrow)
        XCTAssertEqual(evening.lessons.map(\.name), ["Программирование"])
        XCTAssertEqual(evening.day, at(29, 0))
        // После полуночи завтрашний день становится «сегодня».
        let nextMorning = WidgetPlan.display(schedule(today: tuesday, tomorrow: nil, day: 29), now: at(29, 0, 30), calendar: calendar)
        XCTAssertEqual(nextMorning.kind, .today)
    }

    func testFreeDayShowsTomorrowAtOnce() {
        let plan = WidgetPlan.display(schedule(today: [], tomorrow: tuesday), now: at(28, 9), calendar: calendar)
        XCTAssertEqual(plan.kind, .tomorrow)
        XCTAssertTrue(plan.todayFree)
        XCTAssertTrue(plan.known)
        // Завтра не загружено — виджет просит открыть приложение, а не пишет «пар нет».
        let unknown = WidgetPlan.display(schedule(today: [], tomorrow: nil), now: at(28, 9), calendar: calendar)
        XCTAssertFalse(unknown.known)
    }

    func testStaleSnapshotIsNotShownAsToday() {
        let old = schedule(today: monday, tomorrow: tuesday, day: 21)
        let plan = WidgetPlan.display(old, now: at(28, 10), calendar: calendar)
        XCTAssertEqual(plan.kind, .today)
        XCTAssertFalse(plan.known)
        // Прежний формат без дат — «сегодня» только в день сохранения.
        let legacy = WidgetSchedule(group: "ИП-514", dayTitle: "Сегодня", lessons: monday, updatedAt: at(28, 7))
        XCTAssertTrue(WidgetPlan.display(legacy, now: at(28, 10), calendar: calendar).known)
        XCTAssertFalse(WidgetPlan.display(legacy, now: at(29, 10), calendar: calendar).known)
    }

    func testDelayChosenInSettings() {
        let data = schedule(today: monday, tomorrow: tuesday)
        // «Сразу после пар».
        XCTAssertEqual(WidgetPlan.display(data, now: at(28, 11, 25), delay: 0, calendar: calendar).kind, .tomorrow)
        // «Через 30 минут».
        XCTAssertEqual(WidgetPlan.display(data, now: at(28, 11, 54), delay: 30 * 60, calendar: calendar).kind, .today)
        XCTAssertEqual(WidgetPlan.display(data, now: at(28, 11, 55), delay: 30 * 60, calendar: calendar).kind, .tomorrow)
        // «На следующий день»: до полуночи — сегодня, свободный день тоже сегодня.
        let late = WidgetPlan.display(data, now: at(28, 23, 50), delay: nil, calendar: calendar)
        XCTAssertEqual(late.kind, .today)
        XCTAssertTrue(late.todayFinished)
        let free = WidgetPlan.display(schedule(today: [], tomorrow: tuesday), now: at(28, 12), delay: nil, calendar: calendar)
        XCTAssertEqual(free.kind, .today)
        XCTAssertTrue(free.todayFree)
        XCTAssertFalse(WidgetPlan.refreshMoments(data, now: at(28, 12), delay: nil, calendar: calendar).contains(at(28, 14, 25)))
    }

    func testTimelineRefreshesAtLessonEdgesSwitchAndMidnight() {
        let moments = WidgetPlan.refreshMoments(schedule(today: monday, tomorrow: tuesday), now: at(28, 9), calendar: calendar)
        XCTAssertEqual(moments.first, at(28, 9, 35))
        XCTAssertTrue(moments.contains(at(28, 14, 25)))
        XCTAssertTrue(moments.contains(at(29, 0)))
        XCTAssertFalse(moments.contains(at(28, 8)))            // прошедшее не планируем
        XCTAssertEqual(moments, moments.sorted())
    }
}

extension WidgetPlanTests {
    func testNextLessonDistinguishesUnknownDaysFromFreeWeek() {
        let partial = schedule(today: [], tomorrow: nil)
        guard case .unknown = NextLessonPlan.state(partial, now: at(28, 9), calendar: calendar) else {
            return XCTFail("Неизвестные дни нельзя объявлять свободными")
        }
        let next = schedule(today: nil, tomorrow: tuesday)
        guard case .lesson(let item) = NextLessonPlan.state(next, now: at(28, 9), calendar: calendar) else {
            return XCTFail("Известное занятие завтра должно быть видно")
        }
        XCTAssertEqual(item.day, at(29, 0))
        XCTAssertEqual(item.lesson.name, tuesday[0].name)
    }

    func testWidgetIdentityDistinguishesParallelRooms() {
        let first = lesson("10:00", "11:25", "Физика")
        let second = WidgetLesson(start: first.start, end: first.end, name: first.name, room: "102", type: first.type)
        XCTAssertNotEqual(first.id, second.id)
    }
}
