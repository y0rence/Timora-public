import XCTest
@testable import UniqIOS

/// 29.09: вход в знакомый аккаунт без настройки, Google и Яндекс в подключениях, тёмные баннеры,
/// статусы справок и новые виджеты.
final class SignInAndWidgetsTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Novosibirsk")!
        return calendar
    }()

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 9, day: day, hour: hour, minute: minute))!
    }

    private func lesson(_ start: String, _ end: String, _ name: String) -> WidgetLesson {
        WidgetLesson(start: start, end: end, name: name, room: "а.422", type: "Лекция", teacher: "Иванов И.И.")
    }

    private func schedule(_ days: [(Int, [WidgetLesson])]) -> WidgetSchedule {
        WidgetSchedule(group: "ИП-514", dayTitle: "Сегодня", lessons: [], updatedAt: at(28, 7),
                       days: days.map { WidgetDay(date: String(format: "2026-09-%02d", $0.0), lessons: $0.1) })
    }

    // MARK: Ближайшая пара

    func testNextLessonShowsCurrentThenNextThenTheNearestStudyDay() {
        let monday = [lesson("08:00", "09:35", "Физика"), lesson("09:50", "11:25", "Математика")]
        let wednesday = [lesson("10:00", "11:35", "Программирование")]
        // Вторник свободен — вечером понедельника виджет показывает среду.
        let data = schedule([(28, monday), (29, []), (30, wednesday)])

        guard case .lesson(let now) = NextLessonPlan.state(data, now: at(28, 8, 30), calendar: calendar) else {
            return XCTFail("ожидалась пара")
        }
        XCTAssertTrue(now.isNow)
        XCTAssertEqual(now.lesson.name, "Физика")
        XCTAssertEqual(now.following?.name, "Математика")
        XCTAssertEqual(now.end, at(28, 9, 35))

        guard case .lesson(let next) = NextLessonPlan.state(data, now: at(28, 9, 40), calendar: calendar) else {
            return XCTFail("ожидалась пара")
        }
        XCTAssertFalse(next.isNow)
        XCTAssertFalse(next.isLater)
        XCTAssertEqual(next.lesson.name, "Математика")
        XCTAssertEqual(next.start, at(28, 9, 50))

        guard case .lesson(let later) = NextLessonPlan.state(data, now: at(28, 18), calendar: calendar) else {
            return XCTFail("ожидалась пара")
        }
        XCTAssertTrue(later.isLater)
        XCTAssertEqual(later.lesson.name, "Программирование")
        XCTAssertEqual(later.day, at(30, 0))
        XCTAssertEqual(later.lesson.teacher, "Иванов И.И.")
    }

    func testNextLessonWithoutDataOrLessons() {
        XCTAssertEqual(NextLessonPlan.state(nil, now: at(28, 10), calendar: calendar), .unknown)
        XCTAssertEqual(NextLessonPlan.state(schedule([(28, []), (29, [])]), now: at(28, 10), calendar: calendar), .unknown)
        let now = at(28, 10)
        let fullWeek = (0...7).map { offset in
            let date = calendar.date(byAdding: .day, value: offset, to: now)!
            return WidgetDay(date: WidgetPlan.key(date, calendar: calendar), lessons: [])
        }
        let known = WidgetSchedule(group: "ИП-514", dayTitle: "Сегодня", lessons: [], updatedAt: now, days: fullWeek)
        XCTAssertEqual(NextLessonPlan.state(known, now: now, calendar: calendar), .free)
        // Снимок старого формата без преподавателя тоже читается.
        let old = try? JSONDecoder().decode(WidgetLesson.self, from: Data(#"{"start":"08:00","end":"09:35","name":"Физика","room":"","type":""}"#.utf8))
        XCTAssertNil(old?.teacher)
    }

    // MARK: Справки

    func testCertificateStatusesAreSubmittedProcessingReady() {
        XCTAssertEqual(CertificateStage.steps.map(\.title), ["Подана", "Принята в обработку", "Готова"])
        XCTAssertEqual(CertificateStage.issued.step, 2)
        XCTAssertEqual(CertificateStage.timeline(for: .rejected), [.submitted, .rejected])
        XCTAssertEqual(CertificateStage.timeline(for: .issued).last, .issued)
        let items = ["submitted", "processing", "ready", "issued", "rejected"].map {
            WidgetCertificate(id: $0, title: "Справка", stage: $0, created: "")
        }
        XCTAssertEqual(items.map(\.stageTitle), ["Подана", "Принята в обработку", "Готова", "Выдана", "Отклонена"])
        XCTAssertEqual(items.map(\.step), [0, 1, 2, 2, 0])
    }

    // MARK: Подключения и реклама

    func testGoogleAndYandexCountAsConnectedProviders() throws {
        let json = #"""
        {"id":"u1","firstName":"Анна","lastName":"","email":"","group":"ИП-514","eiosLogin":"","hasEiosPassword":false,
         "telegramId":null,"telegramUsername":"","vkId":null,"appleId":"","hasAvatar":false,
         "googleConnected":true,"yandexConnected":false,"institution":"sibsutis"}
        """#
        let profile = try JSONDecoder().decode(RemoteProfile.self, from: Data(json.utf8))
        XCTAssertEqual(profile.connectedProviders, [.google])
        // Ответ старого сервера — без этих полей.
        let old = try JSONDecoder().decode(RemoteProfile.self, from: Data(json.replacingOccurrences(
            of: #""googleConnected":true,"yandexConnected":false,"#, with: "").utf8))
        XCTAssertTrue(old.connectedProviders.isEmpty)
    }

    func testBannerPicksTheDarkImageOnlyWhenItExists() {
        let both = PromoBanner(id: "a", image: "/api/mini/media/banners/a.jpg", imageDark: "/api/mini/media/banners/ad.jpg",
                               link: "https://example.com", place: "main", slot: 1)
        XCTAssertEqual(both.imageURL(dark: true)?.lastPathComponent, "ad.jpg")
        XCTAssertEqual(both.imageURL(dark: false)?.lastPathComponent, "a.jpg")
        let old = PromoBanner(id: "b", image: "/api/mini/media/banners/b.jpg", link: "https://example.com", place: "top")
        XCTAssertEqual(old.imageURL(dark: true)?.lastPathComponent, "b.jpg")
    }

    // MARK: Вход в знакомый аккаунт

    @MainActor
    func testKnownAccountSkipsInstitutionAndGroupSetup() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineProtocol.self]
        let store = AppStore(api: NativeAPI(session: URLSession(configuration: config)))
        store.beginOnboarding()
        let adopted = await store.adoptAccount(group: "ИП-514", institutionID: AcademicInstitution.sibsutisID)
        XCTAssertTrue(adopted)
        XCTAssertNil(store.onboardingStep)
        XCTAssertFalse(store.needsInstitutionSetup)
        XCTAssertEqual(store.group, "ИП-514")
        // Без группы в аккаунте — обычная настройка.
        store.beginOnboarding()
        let empty = await store.adoptAccount(group: " ", institutionID: nil)
        XCTAssertFalse(empty)
        XCTAssertEqual(store.onboardingStep, .institution)
    }
}

/// Любой запрос сразу падает: тест не ходит на боевой сервер.
private final class OfflineProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
