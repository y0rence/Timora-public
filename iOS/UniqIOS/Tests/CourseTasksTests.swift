import Observation
import XCTest
@testable import UniqIOS

/// 30.09: несданные задания и тесты из курсов ЭИОС в «Ближайших дедлайнах» рядом с сессией.
final class CourseTasksTests: XCTestCase {
    private func unix(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }

    private func examDate(daysFromNow days: Int) -> String {
        let day = Calendar.current.date(byAdding: .day, value: days, to: .timoraNow)!
        return DateFormatter.timoraExamDate.string(from: day)
    }

    @MainActor
    func testWarmDeadlineListStillObservesNewAssignments() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NoNetworkProtocol.self]
        let store = AppStore(api: NativeAPI(session: URLSession(configuration: config)))
        _ = store.timoraDeadlines
        let updated = expectation(description: "deadline reader invalidated")
        withObservationTracking {
            XCTAssertTrue(store.timoraDeadlines.isEmpty)
        } onChange: {
            updated.fulfill()
        }
        store.courseTasks = [CourseTask(id: "assign:1", kind: "assign", title: "Новый срок",
                                        due: unix(.timoraNow) + 3600)]
        wait(for: [updated], timeout: 1)
        XCTAssertEqual(store.timoraNextDeadline?.title, "Новый срок")
    }

    func testServerAnswerDecodesWithDefaults() throws {
        let json = """
        [{"id":"assign:5","kind":"assign","title":"Реферат","course":"История","courseId":3,"cmid":1005,
          "due":1790000000,"opens":0,"status":"new","statusText":"Не отправлено","overdue":true,
          "url":"https://eios.sibsutis.ru/mod/assign/view.php?id=1005"},
         {"id":"quiz:1","title":"Тест"}]
        """
        let tasks = try JSONDecoder().decode([CourseTask].self, from: Data(json.utf8))
        XCTAssertEqual(tasks.count, 2)
        XCTAssertEqual(tasks[0].course, "История")
        XCTAssertEqual(tasks[0].link?.absoluteString, "https://eios.sibsutis.ru/mod/assign/view.php?id=1005")
        XCTAssertEqual(tasks[1].kind, "assign")          // старый или урезанный ответ не роняет разбор
        XCTAssertEqual(tasks[1].due, 0)
        XCTAssertNil(tasks[1].dueDate)
    }

    func testOnlyEiosLinksAreOpened() {
        let foreign = CourseTask(id: "a", kind: "assign", title: "x", url: "https://evil.example/mod/assign/view.php?id=1")
        let plain = CourseTask(id: "b", kind: "assign", title: "x", url: "http://eios.sibsutis.ru/mod/assign/view.php?id=1")
        XCTAssertNil(foreign.link)
        XCTAssertNil(plain.link)
    }

    func testDueTextsAndStatusLine() {
        let now = Date.timoraNow
        let overdue = CourseTask(id: "1", kind: "assign", title: "a", due: unix(now.addingTimeInterval(-3600)))
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now))!
            .addingTimeInterval(12 * 3600)
        let soon = CourseTask(id: "2", kind: "quiz", title: "b", due: unix(tomorrow), statusText: "Тест не пройден")
        XCTAssertEqual(overdue.daysRemainingText, "просрочено")
        XCTAssertTrue(overdue.isOverdue)
        XCTAssertEqual(soon.daysRemainingText, "завтра")
        XCTAssertEqual(soon.kindTitle, "Тест")
        XCTAssertEqual(soon.statusLine, "Тест не пройден")
        let later = CourseTask(id: "3", kind: "assign", title: "c", opens: unix(now.addingTimeInterval(3 * 86400)))
        XCTAssertTrue(later.statusLine.hasPrefix("Не сдано · откроется "))
    }

    @MainActor
    func testDeadlinesMergeSessionAndCourseTasksByTime() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NoNetworkProtocol.self]
        let store = AppStore(api: NativeAPI(session: URLSession(configuration: config)))
        let now = Date.timoraNow
        store.exams = [
            Exam(discipline: "Математика", date: examDate(daysFromNow: 4), time: "09:00", teacher: "", room: ""),
            Exam(discipline: "Физика", date: examDate(daysFromNow: -3), time: "09:00", teacher: "", room: ""),
        ]
        store.courseTasks = [
            CourseTask(id: "assign:1", kind: "assign", title: "Лабораторная", course: "ООП",
                       due: unix(now.addingTimeInterval(2 * 86400))),
            CourseTask(id: "assign:2", kind: "assign", title: "Просроченный реферат",
                       due: unix(now.addingTimeInterval(-86400))),
            CourseTask(id: "assign:3", kind: "assign", title: "Без срока"),
        ]
        let titles = store.timoraDeadlines.map(\.title)
        // Прошедший экзамен и работа без срока сюда не входят; просроченная работа — первой.
        XCTAssertEqual(titles, ["Просроченный реферат", "Лабораторная", "Математика"])
        // На главной — ближайшее, что ещё впереди.
        XCTAssertEqual(store.timoraNextDeadline?.title, "Лабораторная")
        XCTAssertEqual(store.timoraNextDeadline?.subtitle, "Задание · ООП")
        XCTAssertTrue(store.timoraNextDeadline?.detail.contains("ООП") == true)
        // Счётчик событий сессии не смешивается с работами из ЭИОС.
        XCTAssertEqual(store.timoraUpcomingExams.count, 1)

        store.courseTasks = []
        XCTAssertEqual(store.timoraNextDeadline?.title, "Математика")
    }

    @MainActor
    func testStudyExamListIsOrderedByStartAndIndependentOfCourseTasks() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NoNetworkProtocol.self]
        let store = AppStore(api: NativeAPI(session: URLSession(configuration: config)))
        let tomorrow = examDate(daysFromNow: 1)
        store.exams = [
            Exam(discipline: "Консультация", date: tomorrow, time: "13:00", teacher: "", room: "а.420", kind: "preexam"),
            Exam(discipline: "Экзамен", date: tomorrow, time: "09:50", teacher: "", room: ""),
            Exam(discipline: "Прошедший", date: examDate(daysFromNow: -1), time: "13:00", teacher: "", room: ""),
        ]
        store.courseTasks = (1...6).map { number in
            CourseTask(id: "task:\(number)", kind: "assign", title: "Задание \(number)",
                       due: unix(.timoraNow) - number * 60)
        } + [CourseTask(id: "task:open", kind: "quiz", title: "Без срока")]

        XCTAssertEqual(store.timoraUpcomingExams.map(\.time), ["09:50", "13:00"])
        XCTAssertEqual(store.timoraCourseDeadlines.map(\.id), (1...6).reversed().map { "task:\($0)" })
        XCTAssertTrue(store.timoraDeadlines.prefix(4).allSatisfy { $0.title.hasPrefix("Задание") })
    }

    func testExamDecodesTheOfficialTypeAndUnknownEnd() throws {
        let current = #"{"discipline":"Математика","date":"25.12.2026","time":"13:00","type":"Предэкзаменационные консультации","changeStatus":"moved"}"#
        let exam = try JSONDecoder().decode(Exam.self, from: Data(current.utf8))
        XCTAssertEqual(DeadlineEntry.exam(exam).timeText, "13:00")
        XCTAssertEqual(exam.end, "")
        XCTAssertEqual(exam.kindTitle, "Предэкзаменационные консультации")
        XCTAssertEqual(exam.changeTitle, "Перенесено")

        let old = #"{"discipline":"Математика","date":"25.12.2026","kind":"preexam"}"#
        let cached = try JSONDecoder().decode(Exam.self, from: Data(old.utf8))
        XCTAssertEqual(cached.kindTitle, "Предэкзаменационная консультация")
        XCTAssertNil(cached.changeTitle)
    }

    func testReviewDemoHasTasksWithoutNetwork() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NoNetworkProtocol.self]
        let api = NativeAPI(session: URLSession(configuration: config))
        let demo = SibsutisCredentials(login: ReviewDemo.login, password: ReviewDemo.password)
        let tasks = try await api.courseTasks(credentials: demo, force: false)
        XCTAssertEqual(tasks.count, 4)
        XCTAssertTrue(tasks.contains { $0.due == 0 })
        XCTAssertTrue(tasks.allSatisfy { !$0.isOverdue })
    }
}

private final class NoNetworkProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

/// 01.10: «Войти через Timora» — ссылка из стороннего приложения открывает экран согласия.
final class ConnectLinkTests: XCTestCase {
    @MainActor
    func testConnectLinkOpensConsentWithCleanCode() {
        let router = TimoraRouter()
        router.handle(URL(string: "timora://connect?code=abcd-ef23")!)
        XCTAssertEqual(router.connectRequest?.code, "ABCD-EF23")
        router.connectRequest = nil
        router.handle(URL(string: "timora://connect?code=ABCDEF23")!)        // без дефиса — тоже
        XCTAssertEqual(router.connectRequest?.code, "ABCD-EF23")
        router.connectRequest = nil
        router.handle(URL(string: "timora://connect?code=bad")!)             // мусор — экран не открывается
        XCTAssertNil(router.connectRequest)
        XCTAssertNil(ConnectRequest(code: "АБВГДЕЖЗ"))                        // только латиница и цифры
    }
}
