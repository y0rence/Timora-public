import XCTest
@testable import UniqIOS

/// Экзамены на главной в сессию: границы периода и подписи «сколько осталось».
final class SessionWindowTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    func testSessionRunsFromDecember22ToJanuary30() {
        XCTAssertFalse(SessionWindow.isSession(date(2026, 12, 21), calendar: calendar))
        XCTAssertTrue(SessionWindow.isSession(date(2026, 12, 22), calendar: calendar))
        XCTAssertTrue(SessionWindow.isSession(date(2026, 12, 31), calendar: calendar))
        XCTAssertTrue(SessionWindow.isSession(date(2027, 1, 1), calendar: calendar))
        XCTAssertTrue(SessionWindow.isSession(date(2027, 1, 30), calendar: calendar))
        XCTAssertFalse(SessionWindow.isSession(date(2027, 1, 31), calendar: calendar))
        XCTAssertFalse(SessionWindow.isSession(date(2027, 6, 15), calendar: calendar))
    }

    func testCountdownNamesTheNearDaysAndCountsTheFarOnes() {
        XCTAssertEqual(SessionWindow.countdown(0), "сегодня")
        XCTAssertEqual(SessionWindow.countdown(-1), "сегодня")
        XCTAssertEqual(SessionWindow.countdown(1), "завтра")
        XCTAssertEqual(SessionWindow.countdown(2), "послезавтра")
        XCTAssertEqual(SessionWindow.countdown(3), "через 3 дня")
        XCTAssertEqual(SessionWindow.countdown(11), "через 11 дней")
        XCTAssertEqual(SessionWindow.countdown(21), "через 21 день")
    }

    func testDayTitleNamesTheWeekdayAndTheDay() throws {
        guard Tr.language == .ru else { throw XCTSkip("проверяем русский формат") }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateFormat = "EEE, d MMM"
        let day = date(2026, 12, 23)
        let title = SessionWindow.dayTitle(day)
        XCTAssertEqual(title, formatter.string(from: day))        // «ср, 23 дек»
        XCTAssertTrue(title.contains("23"))
        XCTAssertNotEqual(title, SessionWindow.dayTitle(date(2026, 12, 24)))
    }
}
