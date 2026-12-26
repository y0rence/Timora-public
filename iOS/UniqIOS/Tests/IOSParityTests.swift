import XCTest
@testable import UniqIOS

/// 14.10: функции Android и мини-аппа в iOS — согласие на документы, выбор сервера, режим преподавателя.
final class IOSParityTests: XCTestCase {
    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: ServerPreference.storageKey)
        TimoraEndpoints.resetCache()
        super.tearDown()
    }

    // MARK: Согласие

    func testConsentIsAskedOnlyWhenTheAccountHasNone() {
        XCTAssertEqual(ConsentPolicy.decide(serverHasConsent: true, localAccountId: "", profileId: "p1"), .skip)
        XCTAssertEqual(ConsentPolicy.decide(serverHasConsent: false, localAccountId: "p1", profileId: "p1"), .skipAndUpload)
        XCTAssertEqual(ConsentPolicy.decide(serverHasConsent: false, localAccountId: "p2", profileId: "p1"), .ask)
        XCTAssertEqual(ConsentPolicy.decide(serverHasConsent: false, localAccountId: "", profileId: "p1"), .ask)
        XCTAssertEqual(ConsentPolicy.documents, ["terms", "privacy", "personal-data"])
    }

    @MainActor
    func testConsentSurvivesRestartWhenConfirmedWithoutAProfileLookup() async throws {
        let suite = "timora.tests.consent.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let account = TimoraAccount(id: "stable-local-account", provider: .email, identity: "fixture")
        let auth = ConsentAuth(account)
        let sync = ConsentSync()
        let first = TimoraSession(auth: auth, sync: sync, consentDefaults: defaults)
        first.requireConsentForNewAccount()
        XCTAssertTrue(first.consentRequired)
        await first.acceptConsent()
        XCTAssertEqual(sync.acceptCalls, 1)
        XCTAssertFalse(first.consentRequired)

        let restored = TimoraSession(auth: auth, sync: sync, consentDefaults: defaults)
        restored.requireConsentForNewAccount()
        XCTAssertFalse(restored.consentRequired)
        restored.evaluateConsent(try profileWithoutConsent(id: "confirmed-profile"))
        XCTAssertFalse(restored.consentRequired)

        let differentAccount = TimoraSession(auth: ConsentAuth(TimoraAccount(
            id: "another-local-account", provider: .email, identity: "different-fixture")), sync: sync, consentDefaults: defaults)
        differentAccount.evaluateConsent(try profileWithoutConsent(id: "another-profile"))
        XCTAssertTrue(differentAccount.consentRequired)
    }

    @MainActor
    func testARejectedConsentDoesNotCreateALocalReceipt() async throws {
        let suite = "timora.tests.consent.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let auth = ConsentAuth(TimoraAccount(provider: .vk, identity: "99"))
        let sync = ConsentSync(accepted: false)
        let session = TimoraSession(auth: auth, sync: sync, consentDefaults: defaults)
        session.requireConsentForNewAccount()
        await session.acceptConsent()
        XCTAssertTrue(session.consentRequired)
        let restored = TimoraSession(auth: auth, sync: sync, consentDefaults: defaults)
        restored.requireConsentForNewAccount()
        XCTAssertTrue(restored.consentRequired)
    }

    private func profileWithoutConsent(id: String) throws -> RemoteProfile {
        let json = #"{"id":"PROFILE","firstName":"","lastName":"","email":"","group":"","eiosLogin":"","hasEiosPassword":false,"telegramUsername":"","appleId":"","hasAvatar":false}"#
        return try JSONDecoder().decode(RemoteProfile.self, from: Data(json.replacingOccurrences(of: "PROFILE", with: id).utf8))
    }

    func testRemoteProfileReadsConsent() throws {
        let json = #"{"id":"p1","firstName":"","lastName":"","email":"","group":"","eiosLogin":"","hasEiosPassword":false,"telegramUsername":"","appleId":"","hasAvatar":false,"consent":{"version":"2026-10-13","at":1791900000}}"#
        let profile = try JSONDecoder().decode(RemoteProfile.self, from: Data(json.utf8))
        XCTAssertEqual(profile.consent?.version, "2026-10-13")
        let bare = try JSONDecoder().decode(RemoteProfile.self, from: Data(json.replacingOccurrences(
            of: #","consent":{"version":"2026-10-13","at":1791900000}"#, with: "").utf8))
        XCTAssertNil(bare.consent)
    }

    // MARK: Сервер

    func testAutomaticIsTheDefaultAndNovosibirskFallsBackToNetherlands() {
        XCTAssertEqual(ServerPreference.current, .automatic)
        UserDefaults.standard.set(ServerPreference.novosibirsk.rawValue, forKey: ServerPreference.storageKey)
        TimoraEndpoints.resetCache()
        XCTAssertEqual(TimoraEndpoints.current, TimoraEndpoints.novosibirsk)
        XCTAssertEqual(TimoraEndpoints.status.region, "Новосибирск")
        // Новосибирск упал — сначала пробуем его же на втором домене, потом Нидерланды, и честно говорим об этом.
        XCTAssertEqual(TimoraEndpoints.failover(from: TimoraEndpoints.novosibirsk), TimoraEndpoints.novosibirskMirror)
        let next = TimoraEndpoints.failover(from: TimoraEndpoints.novosibirskMirror)
        XCTAssertTrue(TimoraEndpoints.netherlands.contains(next ?? TimoraEndpoints.novosibirsk))
        XCTAssertTrue(TimoraEndpoints.netherlands.contains(TimoraEndpoints.current))
        XCTAssertTrue(TimoraEndpoints.status.fellBack)
        XCTAssertTrue(TimoraEndpoints.status.text.contains("недоступен"))
    }

    func testNetherlandsPreferenceNeverGoesToNovosibirsk() {
        UserDefaults.standard.set(ServerPreference.netherlands.rawValue, forKey: ServerPreference.storageKey)
        TimoraEndpoints.resetCache()
        XCTAssertTrue(TimoraEndpoints.netherlands.contains(TimoraEndpoints.current))
        let next = TimoraEndpoints.failover(from: TimoraEndpoints.netherlands[0])
        XCTAssertEqual(next, TimoraEndpoints.netherlands[1])
        XCTAssertNotEqual(TimoraEndpoints.current, TimoraEndpoints.novosibirsk)
    }

    /// 16.11: вечером у телефона не в поясе вуза «сегодня» было завтрашним днём. Теперь всё считается в поясе вуза.
    func testInstitutionTimeZoneDrivesDaysAndRequestDates() throws {
        defer { TimoraZone.apply(nil) }
        // 22:30 по Москве 16.11 = 02:30 17.11 по Новосибирску: по вузу в Новосибирске это уже 17-е.
        let moment = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-16T19:30:00Z"))
        TimoraZone.apply("Asia/Novosibirsk")
        let key = DateFormatter(); key.dateFormat = "yyyy-MM-dd"
        XCTAssertEqual(key.string(from: moment), "2026-11-17")
        XCTAssertEqual(Calendar.current.component(.day, from: moment), 17)       // день и ключ запроса совпадают
        XCTAssertEqual(TimoraClock.currentMinutes(moment), 2 * 60 + 30)
        TimoraZone.apply("Asia/Yekaterinburg")                                       // вуз в Екатеринбурге: 00:30 17-го
        XCTAssertEqual(key.string(from: moment), "2026-11-17")
        XCTAssertEqual(TimoraClock.currentMinutes(moment), 30)
        XCTAssertEqual(TimoraZone.identifier(forCity: "Омск"), "Asia/Omsk")
        let remote = try JSONDecoder().decode(RemoteInstitution.self, from: Data(
            #"{"id":"urfu","name":"УрФУ","short":"УрФУ","features":["schedule"],"logo":"","city":"Екатеринбург","tz":"Asia/Yekaterinburg"}"#.utf8))
        XCTAssertEqual(AcademicInstitution(remote: remote).scheduleTimeZoneID, "Asia/Yekaterinburg")
    }

    /// 15.11: без VPN провайдер режет путь до Нидерландов — перед входом запасной адрес берём в другом городе.
    func testSignInPreflightPrefersAnotherCity() {
        let afterNetherlands = TimoraEndpoints.preflightOrder(TimoraEndpoints.builtIn, after: TimoraEndpoints.netherlands[0])
        XCTAssertEqual(afterNetherlands.first, TimoraEndpoints.novosibirsk)
        XCTAssertFalse(afterNetherlands.contains(TimoraEndpoints.netherlands[0]))
        XCTAssertEqual(afterNetherlands.count, TimoraEndpoints.builtIn.count - 1)
        let afterNovosibirsk = TimoraEndpoints.preflightOrder(TimoraEndpoints.builtIn, after: TimoraEndpoints.novosibirsk)
        XCTAssertEqual(afterNovosibirsk.first, TimoraEndpoints.netherlands[0])
        XCTAssertEqual(afterNovosibirsk.last, TimoraEndpoints.novosibirskMirror)
    }

    /// Kimi 27.10: из списка сервера берём только корни сайтов по https.
    func testRemoteEndpointsMustBeHttpsRoots() {
        XCTAssertEqual(TimoraEndpoints.acceptedRemote(" https://reserve.example.org/ ")?.absoluteString,
                       "https://reserve.example.org")
        XCTAssertNotNil(TimoraEndpoints.acceptedRemote("https://reserve.example.org:8443"))
        for bad in ["http://reserve.example.org", "https://reserve.example.org/api", "https://reserve.example.org?x=1",
                    "https://user:pass@reserve.example.org", "https://reserve.example.org#a", "ftp://reserve.example.org",
                    "reserve.example.org", "https://", ""] {
            XCTAssertNil(TimoraEndpoints.acceptedRemote(bad), bad)
        }
        let before = TimoraEndpoints.all
        TimoraEndpoints.remember(list: ["http://evil.example.org", "https://evil.example.org/steal"])
        XCTAssertEqual(TimoraEndpoints.all, before)        // одни негодные адреса — список не меняется
    }

    func testRegionNames() {
        XCTAssertEqual(TimoraEndpoints.region(of: URL(string: "https://ru.mytimora.ru")!), "Новосибирск")
        XCTAssertEqual(TimoraEndpoints.region(of: URL(string: "https://mytimora.ru")!), "Нидерланды")
        XCTAssertEqual(TimoraEndpoints.region(of: URL(string: "https://timoratable.duckdns.org")!), "Нидерланды")
    }

    // MARK: Преподаватель

    func testTeacherStateAndJournalsDecode() throws {
        let state = try JSONDecoder().decode(TeacherState.self, from: Data("""
        {"verified": true, "invites": [{"id": 3, "institution": "sibsutis", "study_group": "ИП-514",
          "discipline": "Математика", "fio": "Карев Евгений Иванович"}],
         "scopes": [{"institution": "sibsutis", "group": "ИП-514", "discipline": "Физика"}]}
        """.utf8))
        XCTAssertTrue(state.verified)
        XCTAssertEqual(state.invites.first?.group, "ИП-514")
        XCTAssertEqual(state.scopes.first?.discipline, "Физика")
        let journals = try JSONDecoder().decode(TeacherJournals.self, from: Data("""
        {"groups": [{"group": "ИП-514", "unavailable": false, "subjects": [
          {"id": 7, "discipline": "Физика", "type": "Лекция", "subgroup": "", "held": 3, "total": 16}]},
          {"group": "ИП-515", "unavailable": true, "subjects": []}]}
        """.utf8))
        XCTAssertEqual(journals.groups.count, 2)
        XCTAssertEqual(journals.groups[0].subjects.first?.held, 3)
        XCTAssertTrue(journals.groups[1].unavailable)
        let overview = try JSONDecoder().decode(TeacherGroupOverview.self, from: Data("""
        {"invites": [{"id": 1, "discipline": "Физика", "fio": "Иванов И. И.", "email": "i@sibsutis.ru", "status": "pending"}],
         "access": [{"user_id": "u9", "discipline": "Физика", "fio": "Иванов И. И.", "email": "i@sibsutis.ru"}]}
        """.utf8))
        XCTAssertEqual(overview.invites.first?.statusTitle, "ждёт входа в ЭИОС")
        XCTAssertEqual(overview.access.first?.userId, "u9")
    }

    func testTeacherBadgeExists() {
        XCTAssertEqual(AttendanceBadge(rawValue: "teacher"), .teacher)
    }

    // MARK: Второй домен (timoraspace.dev)

    func testSecondDomainIsBuiltInButNeverBeforeTheMainOne() {
        let hosts = TimoraEndpoints.builtIn.compactMap(\.host)
        XCTAssertEqual(hosts.first, "mytimora.ru")
        XCTAssertTrue(hosts.contains("timoraspace.dev"))
        XCTAssertTrue(hosts.contains("ru.timoraspace.dev"))
    }

    func testRegionsOfTheSecondDomain() {
        XCTAssertEqual(TimoraEndpoints.region(of: URL(string: "https://timoraspace.dev")!), "Нидерланды")
        XCTAssertEqual(TimoraEndpoints.region(of: URL(string: "https://ru.timoraspace.dev")!), "Новосибирск")
    }
}


private final class ConsentAuth: AuthService {
    var currentAccount: TimoraAccount?
    init(_ account: TimoraAccount) { currentAccount = account }
    func signIn(provider: AuthProvider, identity: String, email: String?, suggestedName: String?) async throws -> TimoraAccount {
        throw AccountSyncError.server(501)
    }
    func updateProfile(firstName: String, lastName: String, email: String?) throws -> TimoraAccount {
        throw AccountSyncError.server(501)
    }
    func signOut() { currentAccount = nil }
}

private final class ConsentSync: AccountSyncService {
    let accepted: Bool
    var acceptCalls = 0
    init(accepted: Bool = true) { self.accepted = accepted }
    func sync(identity: AccountIdentity, profile: AccountProfileUpdate) async throws -> RemoteProfile {
        throw AccountSyncError.server(503)
    }
    func fetch(identity: AccountIdentity) async throws -> RemoteProfile? { throw AccountSyncError.server(503) }
    func forget(identity: AccountIdentity) async throws {}
    func acceptConsent(identity: AccountIdentity) async throws -> Bool {
        acceptCalls += 1
        return accepted
    }
}



/// CONSENT: «часто приходится заново принимать политику: человек уже принял, но при следующем переходе
/// приложение снова требует». Документы одной версии на одном телефоне принимают один раз — кем бы ни был вход.
///
/// Сервер здесь повторяет договорённость настоящих `native_api.account_me` / `account_consent` / `account_sync`
/// (проверена на реальном бэкенде): `/me` ищет аккаунт по устройству, а если устройства там ещё нет —
/// по подтверждённому логину ЭИОС; согласие пишется только на аккаунт УСТРОЙСТВА, поэтому непривязанному
/// устройству отвечается 404, и клиент сначала привязывается через `/account/sync`. Согласие гостя
/// (оно хранится только на телефоне) на сервер не попадает никогда.
@MainActor
final class ConsentCarryOverTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!
    private var server: ConsentCarryServer!

    override func setUp() async throws {
        suite = "timora.tests.consent.carry.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        server = ConsentCarryServer()
    }

    override func tearDown() async throws {
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    // MARK: Инструменты сценария

    /// Запущенное приложение с уже вошедшим аккаунтом (те же UserDefaults — тот же телефон).
    private func launched(_ account: TimoraAccount) -> TimoraSession {
        TimoraSession(auth: ConsentCarryAuth(account), sync: server, consentDefaults: defaults)
    }

    /// Человек открывает приложение гостем и принимает документы — они запоминаются только на телефоне.
    private func acceptAsGuest() async {
        let guest = launched(TimoraAccount(id: "local-guest", provider: .guest, identity: TimoraDeviceID.current))
        await guest.completeGuestSignIn()
        guest.evaluateLocalConsent()
        XCTAssertTrue(guest.consentRequired)                               // первый вход гостем — документы спрашивают
        await guest.acceptConsent()
        XCTAssertFalse(guest.consentRequired)
    }

    /// Вышел из гостя и вошёл по ЭИОС — на том же телефоне, поэтому аккаунт на сервере другой.
    private func signedInWithEIOS(_ login: String) async -> TimoraSession {
        let account = launched(TimoraAccount(id: "local-eios", provider: .eios, identity: login))
        await account.completeEIOSSignIn(login: login)
        XCTAssertTrue(account.isAuthenticated)
        return account
    }

    private func waitUntil(_ what: String, _ condition: @MainActor () -> Bool) async {
        for _ in 0..<300 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Не дождались: \(what)")
    }

    // MARK: CONSENT-01 — гость принял документы, вошёл в аккаунт — и их спрашивают снова

    /// Гость принял документы, затем вошёл по ЭИОС в аккаунт, у которого согласия ещё нет (например, профиль
    /// заведён в мини-аппе). Раньше экран «Прежде чем начать» показывался снова.
    func testCONSENT01GuestWhoAcceptedIsNotAskedAgainWhenSigningIntoAnAccount() async {
        await acceptAsGuest()
        server.add(profileID: "account-eios", login: "student-1", consent: false)
        server.attach(TimoraDeviceID.current, to: "account-eios")

        let account = await signedInWithEIOS("student-1")
        account.evaluateConsent(server.profile("account-eios"))          // RootView.restoreAccount после /api/account/me
        XCTAssertFalse(account.consentRequired, "Документы этой версии уже приняты на этом телефоне — второй раз не спрашиваем")

        // Согласие переносится на аккаунт тем же запросом, что и кнопка «Принять и продолжить», — без экрана.
        await waitUntil("сервер получает согласие аккаунта") { self.server.hasConsent("account-eios") }

        // Следующий запуск: сервер помнит согласие — экран не появляется.
        let nextLaunch = launched(TimoraAccount(id: "local-eios", provider: .eios, identity: "student-1"))
        nextLaunch.evaluateConsent(server.profile("account-eios"))
        XCTAssertFalse(nextLaunch.consentRequired)
    }

    func testFailedGuestTransferSavesReceiptOnlyAfterServerConfirmsRetry() async {
        await acceptAsGuest()
        server.add(profileID: "account-eios", login: "student-retry", consent: false)
        server.attach(TimoraDeviceID.current, to: "account-eios")
        server.acceptsConsent = false
        let account = await signedInWithEIOS("student-retry")

        account.evaluateConsent(server.profile("account-eios"))
        await waitUntil("первая отправка") { self.server.consentAttempts == 1 }
        XCTAssertFalse(account.consentRequired)
        XCTAssertNil(defaults.data(forKey: "timora.consent.receipt"))
        XCTAssertNil(defaults.string(forKey: "timora.consent.guestCarried"))

        server.acceptsConsent = true
        account.evaluateConsent(server.profile("account-eios"))
        await waitUntil("подтверждение после повторной отправки") {
            self.defaults.data(forKey: "timora.consent.receipt") != nil
        }
        XCTAssertTrue(server.hasConsent("account-eios"))
        XCTAssertEqual(defaults.string(forKey: "timora.consent.guestCarried"), ConsentPolicy.version)
    }

    /// Вход по ЭИОС с новым логином: аккаунта на сервере ещё нет, /api/account/me отвечает 404 — RootView зовёт
    /// `requireConsentForNewAccount`. Здесь гость тоже уже принял документы на этом телефоне.
    func testCONSENT01NewEiosAccountIsCreatedWithTheConsentWithoutAskingAgain() async throws {
        await acceptAsGuest()

        let account = await signedInWithEIOS("student-2")
        account.requireConsentForNewAccount()                            // RootView.restoreAccount: профиля ещё нет
        XCTAssertFalse(account.consentRequired, "Гость уже принял эти документы на этом телефоне")

        // Профиль заводится и согласие записывается на него — как если бы человек нажал «Принять и продолжить».
        await waitUntil("новый аккаунт получает согласие") {
            self.server.profileID(login: "student-2").map { self.server.hasConsent($0) } == true
        }
        let created = try XCTUnwrap(server.profileID(login: "student-2"))
        let nextLaunch = launched(TimoraAccount(id: "local-eios", provider: .eios, identity: "student-2"))
        nextLaunch.evaluateConsent(server.profile(created))
        XCTAssertFalse(nextLaunch.consentRequired)
    }

    /// Гостевое согласие переносится на первый аккаунт, в который вошли после гостя. Другой аккаунт
    /// (отдельная учётная запись) спрашивают отдельно — как и раньше.
    func testCONSENT01GuestAcceptanceIsCarriedToTheFirstAccountOnly() async {
        await acceptAsGuest()
        server.add(profileID: "account-first", login: "student-3", consent: false)
        server.add(profileID: "account-second", consent: false)
        server.attach(TimoraDeviceID.current, to: "account-first")

        let first = await signedInWithEIOS("student-3")
        first.evaluateConsent(server.profile("account-first"))
        XCTAssertFalse(first.consentRequired, "Первый после гостя аккаунт документы не переспрашивает")
        await waitUntil("сервер получает согласие первого аккаунта") { self.server.hasConsent("account-first") }

        let second = launched(TimoraAccount(id: "local-second", provider: .telegram, identity: "synthetic_user"))
        second.evaluateConsent(server.profile("account-second"))
        XCTAssertTrue(second.consentRequired, "У другого аккаунта своё согласие — его принимают отдельно")
        XCTAssertFalse(server.hasConsent("account-second"))
    }

    /// Согласие другой версии документов не переносится: новую версию принимают заново.
    func testGuestAcceptanceOfAnotherDocumentVersionIsNotCarried() async throws {
        defaults.set("2000-01-01", forKey: "timora.consent.guest")
        server.add(profileID: "account-eios", login: "student-4", consent: false)
        server.attach(TimoraDeviceID.current, to: "account-eios")

        let account = await signedInWithEIOS("student-4")
        account.evaluateConsent(server.profile("account-eios"))
        XCTAssertTrue(account.consentRequired)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(server.hasConsent("account-eios"))
    }

    // MARK: CONSENT-02 — принял в аккаунте, вышел и продолжает как гость — спрашивают снова

    /// Человек принял документы, войдя в аккаунт, позже вышел и продолжает как гость — на том же телефоне.
    /// Раньше гостевой вход смотрел только на свою отметку и показывал экран ещё раз.
    func testCONSENT02MemberIsNotAskedAgainWhenContinuingAsAGuest() async {
        server.add(profileID: "account-eios", login: "student-5", consent: false)
        server.attach(TimoraDeviceID.current, to: "account-eios")
        let member = launched(TimoraAccount(id: "local-eios", provider: .eios, identity: "student-5"))
        member.evaluateConsent(server.profile("account-eios"))
        XCTAssertTrue(member.consentRequired)                            // новый аккаунт — документы спрашивают один раз
        await member.acceptConsent()
        XCTAssertFalse(member.consentRequired)
        XCTAssertTrue(server.hasConsent("account-eios"))

        // Вышел («Профиль → Выйти») и продолжает гостем — RootView при входе зовёт evaluateLocalConsent.
        let guest = launched(TimoraAccount(id: "local-guest", provider: .guest, identity: TimoraDeviceID.current))
        guest.evaluateLocalConsent()
        XCTAssertFalse(guest.consentRequired, "Документы этой версии уже приняты на этом телефоне")
    }

    /// Телефон, где документы никто не принимал, гостевой вход по-прежнему спрашивает.
    func testPhoneWithoutAnyAcceptanceIsAskedWhenEnteringAsAGuest() async throws {
        let freshSuite = "timora.tests.consent.carry.fresh.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: freshSuite) }
        let freshDefaults = try XCTUnwrap(UserDefaults(suiteName: freshSuite))
        let fresh = TimoraSession(auth: ConsentCarryAuth(TimoraAccount(id: "local-guest", provider: .guest,
                                                                       identity: TimoraDeviceID.current)),
                                  sync: server, consentDefaults: freshDefaults)
        fresh.evaluateLocalConsent()
        XCTAssertTrue(fresh.consentRequired)
    }

    /// Принятое в аккаунте согласие не переносится на другой аккаунт: переносится только согласие гостя.
    func testMemberAcceptanceIsNotCarriedToAnotherAccount() async {
        server.add(profileID: "account-first", login: "student-6", consent: false)
        server.attach(TimoraDeviceID.current, to: "account-first")
        let first = launched(TimoraAccount(id: "local-eios", provider: .eios, identity: "student-6"))
        first.evaluateConsent(server.profile("account-first"))
        await first.acceptConsent()
        XCTAssertTrue(server.hasConsent("account-first"))

        server.add(profileID: "account-second", consent: false)
        let second = launched(TimoraAccount(id: "local-second", provider: .telegram, identity: "synthetic_user"))
        second.evaluateConsent(server.profile("account-second"))
        XCTAssertTrue(second.consentRequired, "Другой аккаунт принимает документы отдельно — как и раньше")
    }
}


/// Сервер аккаунтов в миниатюре — договорённость `native_api.account_me` / `account_consent` / `account_sync`:
/// профиль находят по устройству (или по подтверждённому при входе логину ЭИОС, если устройства там ещё нет),
/// согласие пишется только на аккаунт устройства, а `/account/sync` привязывает устройство к профилю
/// (или заводит новый).
@MainActor
private final class ConsentCarryServer: AccountSyncService {
    var acceptsConsent = true
    private(set) var consentAttempts = 0
    private var consent: [String: Bool] = [:]            // id профиля -> документы приняты
    private var device: [String: String] = [:]           // устройство -> профиль
    private var logins: [String: String] = [:]           // логин ЭИОС -> профиль
    private var serial = 0

    func add(profileID: String, login: String = "", consent accepted: Bool = false) {
        consent[profileID] = accepted
        if !login.isEmpty { logins[login] = profileID }
    }

    func attach(_ deviceID: String, to profileID: String) { device[deviceID] = profileID }
    func hasConsent(_ profileID: String) -> Bool { consent[profileID] == true }
    func profileID(login: String) -> String? { logins[login] }

    /// Профиль как его отдаёт `/api/account/me`: с полем consent, только если документы приняты.
    func profile(_ profileID: String) -> RemoteProfile {
        RemoteProfile(id: profileID, firstName: "", lastName: "", email: "", group: "", eiosLogin: "",
                      hasEiosPassword: false, telegramId: nil, telegramUsername: "", vkId: nil, appleId: "",
                      hasAvatar: false,
                      consent: hasConsent(profileID) ? RemoteConsent(version: ConsentPolicy.version, at: 1) : nil)
    }

    func fetch(identity: AccountIdentity) async throws -> RemoteProfile? {
        if let attached = device[identity.deviceId] { return profile(attached) }
        if !identity.eiosLogin.isEmpty, let known = logins[identity.eiosLogin] { return profile(known) }
        throw AccountSyncError.notFound                                        // профиля у устройства и логина нет
    }

    func acceptConsent(identity: AccountIdentity) async throws -> Bool {
        consentAttempts += 1
        guard acceptsConsent else { throw AccountSyncError.server(503) }
        guard let attached = device[identity.deviceId] else { throw AccountSyncError.notFound }
        consent[attached] = true
        return true
    }

    func sync(identity: AccountIdentity, profile update: AccountProfileUpdate) async throws -> RemoteProfile {
        let login = identity.eiosLogin.isEmpty ? nil : identity.eiosLogin
        let target: String
        if let known = login.flatMap({ logins[$0] }) {
            target = known
        } else if let attached = device[identity.deviceId] {
            target = attached
        } else {
            serial += 1
            target = "created-\(serial)"
            consent[target] = false
        }
        device[identity.deviceId] = target
        if let login { logins[login] = target }
        return profile(target)
    }

    func forget(identity: AccountIdentity) async throws {}
}


/// Вошедший аккаунт: `TimoraSession.signIn` получает от провайдера ровно тот аккаунт, что был заявлен.
private final class ConsentCarryAuth: AuthService {
    private(set) var currentAccount: TimoraAccount?

    init(_ account: TimoraAccount) { currentAccount = account }

    func signIn(provider: AuthProvider, identity: String, email: String?, suggestedName: String?) async throws -> TimoraAccount {
        guard let account = currentAccount, account.provider == provider, account.identity == identity else {
            throw AccountSyncError.server(501)
        }
        return account
    }

    func updateProfile(firstName: String, lastName: String, email: String?) throws -> TimoraAccount {
        throw AccountSyncError.server(501)
    }

    func signOut() { currentAccount = nil }
}
