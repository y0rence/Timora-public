import XCTest
@testable import UniqIOS

/// Листы таблицы в «Учёбе»: новый ответ сервера с листами и старый без них декодируются одинаково.
final class StudySheetTabsTests: XCTestCase {
    @MainActor func testCachedTableListDoesNotCrossGroupOrAccount() throws {
        let owner = UUID().uuidString
        let saved = StudySheetsScope(owner: owner, institution: "test", group: "01")
        let anotherGroup = StudySheetsScope(owner: owner, institution: "test", group: "02")
        let anotherOwner = StudySheetsScope(owner: owner + "2", institution: "test", group: "01")
        let sheet = StudySheet(id: "a", title: "Ведомость", match: "")
        let defaults = UserDefaults.standard
        defaults.set(try JSONEncoder().encode([sheet]), forKey: saved.cacheKey)
        defer { defaults.removeObject(forKey: saved.cacheKey) }
        let store = StudySheetsStore()
        store.configure(saved)
        XCTAssertEqual(store.sheets, [sheet])
        store.configure(anotherGroup)
        XCTAssertTrue(store.sheets.isEmpty)
        store.configure(anotherOwner)
        XCTAssertTrue(store.sheets.isEmpty)
        store.configure(saved)
        XCTAssertEqual(store.sheets, [sheet])
    }

    func testNarrowHeaderRetainsLaterColumnsAndSkipsEmptyRows() throws {
        let json = #"{"id":"a","title":"Физика","preamble":[],"header":["№"],"rows":[[],["1"],["2","Иванов","5"]],"mine":[0,2,42],"matchedBy":"","truncated":false,"fetchedAt":1}"#
        let data = try JSONDecoder().decode(StudySheetData.self, from: Data(json.utf8))
        let layout = StudySheetTableLayout(data: data)
        XCTAssertEqual(layout.widths.count, 3)
        XCTAssertEqual(layout.rows, [1, 2])
        XCTAssertEqual(layout.scrollTarget, 2)
    }

    func testSavedTabSurvivesOfflineAndOtherFailures() {
        XCTAssertTrue(StudySheetGidMemory.shouldReset(after: TimoraAppError(status: 400, message: "Такого листа нет в таблице.")))
        XCTAssertFalse(StudySheetGidMemory.shouldReset(after: URLError(.notConnectedToInternet)))
        XCTAssertFalse(StudySheetGidMemory.shouldReset(after: TimoraAppError(status: 400, message: "Google не ответил. Попробуйте позже.")))
    }

    func testOldServerWithoutTabsStillDecodes() throws {
        let json = #"{"id":"a","title":"Физика","preamble":[],"header":["№"],"rows":[["1"]],"mine":[],"matchedBy":"","truncated":false,"fetchedAt":1}"#
        let data = try JSONDecoder().decode(StudySheetData.self, from: Data(json.utf8))
        XCTAssertNil(data.tabs)
        XCTAssertNil(data.gid)
        XCTAssertEqual(data.rows, [["1"]])
    }

    func testTabsAndCurrentSheetAreDecoded() throws {
        let json = #"""
        {"id":"a","title":"Физика","preamble":[],"header":[],"rows":[],"mine":[],"matchedBy":"","truncated":false,"fetchedAt":1,
         "tabs":[{"gid":"1","name":"Осень 2026","current":true},{"gid":"2","name":"Весна 2026","current":false}],"gid":"1"}
        """#
        let data = try JSONDecoder().decode(StudySheetData.self, from: Data(json.utf8))
        XCTAssertEqual(data.tabs?.map(\.name), ["Осень 2026", "Весна 2026"])
        XCTAssertEqual(data.tabs?.map(\.current), [true, false])
        XCTAssertEqual(data.gid, "1")
    }
}

/// Несколько таблиц, у каждой свои листы: выбранный лист помнится для каждой таблицы отдельно, а лишние номера строк отбрасываются.
final class StudySheetMultipleTablesTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let name = "StudySheetMultipleTablesTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testGidIsRememberedPerTable() {
        let defaults = makeDefaults()
        StudySheetGidMemory.save("10", sheetID: "physics", defaults: defaults)
        StudySheetGidMemory.save("20", sheetID: "math", defaults: defaults)
        XCTAssertEqual(StudySheetGidMemory.load("physics", defaults: defaults), "10")
        XCTAssertEqual(StudySheetGidMemory.load("math", defaults: defaults), "20")
        XCTAssertEqual(StudySheetGidMemory.load("other", defaults: defaults), "")
    }

    func testSavingEmptyGidForgetsTheChoice() {
        let defaults = makeDefaults()
        StudySheetGidMemory.save("10", sheetID: "physics", defaults: defaults)
        StudySheetGidMemory.save("", sheetID: "physics", defaults: defaults)
        XCTAssertEqual(StudySheetGidMemory.load("physics", defaults: defaults), "")
    }

    func testOutOfRangeMineRowsAreDropped() throws {
        let json = #"{"id":"a","title":"T","preamble":[],"header":["№"],"rows":[["1"],["2"]],"mine":[0,5,1,-1],"matchedBy":"Иванов","truncated":false,"fetchedAt":1}"#
        let data = try JSONDecoder().decode(StudySheetData.self, from: Data(json.utf8))
        XCTAssertEqual(data.validMine, [0, 1])
    }
}

/// Версия дизайна: у тех, кто уже пользовался Timora, по умолчанию прежний, у новых людей — новый.
final class TimoraDesignDefaultTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let name = "TimoraDesignDefaultTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testFreshInstallGetsNewDesign() {
        let defaults = makeDefaults()
        TimoraDesign.registerDefault(defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: TimoraDesign.storageKey), TimoraDesign.new.rawValue)
    }

    func testExistingUserWithoutChoiceGetsNewDesign() {
        let defaults = makeDefaults()
        defaults.set("sibsutis", forKey: "student.institution")
        TimoraDesign.registerDefault(defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: TimoraDesign.storageKey), TimoraDesign.new.rawValue)
    }

    func testExistingGuestWithoutChoiceGetsNewDesign() {
        let defaults = makeDefaults()
        defaults.set("2026-10-13", forKey: "timora.consent.guest")
        TimoraDesign.registerDefault(defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: TimoraDesign.storageKey), TimoraDesign.new.rawValue)
    }

    func testChosenDesignIsNeverOverwritten() {
        let defaults = makeDefaults()
        defaults.set("student.institution", forKey: "student.institution")
        defaults.set(TimoraDesign.new.rawValue, forKey: TimoraDesign.storageKey)
        TimoraDesign.registerDefault(defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: TimoraDesign.storageKey), TimoraDesign.new.rawValue)
    }
}
