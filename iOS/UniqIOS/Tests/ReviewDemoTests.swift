import XCTest
@testable import UniqIOS

/// Демо-аккаунт для проверки App Store: включается только своей парой, ничего не отправляет в ЭИОС и на сервер.
final class ReviewDemoTests: XCTestCase {
    override func tearDown() {
        ReviewDemo.setActive(false)
        super.tearDown()
    }

    func testOnlyTheExactDemoPairMatches() {
        let normalized = SibsutisCredentials(login: " \(ReviewDemo.login.uppercased()) ", password: ReviewDemo.password)
        XCTAssertTrue(ReviewDemo.matches(normalized))
        XCTAssertFalse(ReviewDemo.matches(SibsutisCredentials(login: ReviewDemo.login, password: "wrong")))
        XCTAssertFalse(ReviewDemo.matches(SibsutisCredentials(login: "student@sibsutis.ru", password: ReviewDemo.password)))
        // Флаг без демо-логина не делает чужой аккаунт демонстрационным.
        ReviewDemo.setActive(true)
        XCTAssertFalse(ReviewDemo.covers(SibsutisCredentials(login: "student@sibsutis.ru", password: "x")))
        XCTAssertTrue(ReviewDemo.covers(SibsutisCredentials(login: ReviewDemo.login, password: "")))
    }

    func testDemoSignInNeedsNoNetworkAndServesFictionalData() async throws {
        let demo = SibsutisCredentials(login: ReviewDemo.login, password: ReviewDemo.password)
        // Сеть запрещена: демо отвечает раньше, чем дело доходит до запроса.
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NoNetwork.self]
        let api = NativeAPI(session: URLSession(configuration: config))
        let accepted = try await api.validateCredentials(demo)
        XCTAssertTrue(accepted)
        ReviewDemo.setActive(true)
        let grades = try await api.grades(credentials: demo)
        XCTAssertFalse(grades.isEmpty)
        let history = try await api.certificates(credentials: demo, force: true)
        XCTAssertEqual(history.count, 3)
        let exams = try await api.exams(group: "ИП-514")
        XCTAssertFalse(exams.isEmpty)
    }

    /// Полный путь экрана «Вход через ЭИОС»: демо-пара принимается без сети, открывает оценки и заказ справки.
    @MainActor
    func testEIOSScreenSignsInWithDemoAccountOffline() async {
        SecureCredentialStore.delete()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NoNetwork.self]
        let store = AppStore(api: NativeAPI(session: URLSession(configuration: config)))
        let accepted = await store.saveCredentials(login: ReviewDemo.login, password: ReviewDemo.password)
        XCTAssertTrue(accepted)
        XCTAssertTrue(ReviewDemo.isActive)
        XCTAssertTrue(store.isEIOSConnected)
        XCTAssertEqual(store.toast, "Демо-аккаунт: данные вымышленные")
        let order = await store.createCertificate(type: "По месту требования", amount: 1)
        XCTAssertEqual(order?.stageCode, "submitted")
        // Настоящий логин выключает демо, даже если ЭИОС его не принял.
        store.timoraDisconnectEIOS()
        XCTAssertFalse(ReviewDemo.isActive)
        SecureCredentialStore.delete()
    }

    /// После входа любым способом: сначала вуз, потом группа — даже если они уже известны.
    @MainActor
    func testOnboardingAlwaysAsksInstitutionThenGroup() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NoNetwork.self]
        let store = AppStore(api: NativeAPI(session: URLSession(configuration: config)))
        store.beginOnboarding()
        XCTAssertEqual(store.onboardingStep, .institution)
        store.completeInstitutionStep(AcademicInstitution.all.first { $0.id == AcademicInstitution.sibsutisID }!)
        XCTAssertEqual(store.onboardingStep, .group)
        store.backToInstitutionStep()
        XCTAssertEqual(store.onboardingStep, .institution)
        store.completeInstitutionStep(AcademicInstitution.all.first { $0.id == AcademicInstitution.sibsutisID }!)
        store.completeGroupStep()
        XCTAssertNil(store.onboardingStep)
    }

    func testDemoCertificateOrderStaysOnThePhone() {
        ReviewDemo.setActive(true)
        let after = ReviewDemo.order(type: "По месту требования", amount: 2, now: Date(timeIntervalSince1970: 1_790_000_000))
        XCTAssertEqual(after.count, 4)
        XCTAssertEqual(after.first?.text, "По месту требования")
        XCTAssertEqual(after.first?.stageCode, "submitted")
        XCTAssertEqual(after.first?.amount, "2")
        // Выход из демо стирает заказы.
        ReviewDemo.setActive(false)
        XCTAssertEqual(ReviewDemo.certificates.count, 3)
    }

    func testDemoAttendanceFollowsTheDemoAccount() {
        ReviewDemo.setActive(true)
        XCTAssertTrue(DemoAttendance.isOn)
        ReviewDemo.setActive(false)
        XCTAssertFalse(DemoAttendance.isOn)
    }
}

/// Любой запрос сразу падает: если демо-путь пропустит проверку, тест это увидит.
private final class NoNetwork: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
