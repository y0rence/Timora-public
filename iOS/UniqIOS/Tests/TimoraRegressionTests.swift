import UIKit
import XCTest
@testable import UniqIOS

@MainActor
final class TimoraRegressionTests: XCTestCase {
    func testScheduleNoticeUsesLastConfirmedPlanAgeForSibsutisOnly() async throws {
        let api = StubAPI()
        let store = AppStore(api: api)
        store.selectedInstitution = AcademicInstitution.institution(id: AcademicInstitution.sibsutisID)
        store.group = "ИП-514"

        api.status = ServiceStatus(planAgeHours: 47)
        await store.refreshServiceStatus()
        XCTAssertFalse(store.showsStaleScheduleNotice)

        api.status = ServiceStatus(planAgeHours: 48)
        await store.refreshServiceStatus()
        XCTAssertTrue(store.showsStaleScheduleNotice)

        api.status = nil
        await store.refreshServiceStatus()
        XCTAssertTrue(store.showsStaleScheduleNotice)

        store.selectedInstitution = try XCTUnwrap(AcademicInstitution.institution(id: "ngmu"))
        XCTAssertFalse(store.showsStaleScheduleNotice)

        store.selectedInstitution = AcademicInstitution.institution(id: AcademicInstitution.sibsutisID)
        api.status = ServiceStatus(planAgeHours: 1)
        await store.refreshServiceStatus()
        XCTAssertFalse(store.showsStaleScheduleNotice)
    }

    private static let defaultsKeys = ["student.group", "selectedStudyGroup", "student.institution",
                                       "timora.promo", "timora.ads.off", "timora.promo.rotate"]

    override func setUp() async throws {
        SecureCredentialStore.delete()
        SessionToken.clear()
        for key in Self.defaultsKeys {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    override func tearDown() async throws {
        SecureCredentialStore.delete()
        SessionToken.clear()
        for key in Self.defaultsKeys {
            UserDefaults.standard.removeObject(forKey: key)
        }
        MockURLProtocol.handler = nil
        Keychain.forcedReading = nil
        Keychain.inMemoryStore = nil
        AppStore.forcedProtectedDataUnreadable = nil
        TimoraDeviceID.reread()
    }

    // MARK: Фоновый запуск на заблокированном телефоне

    /// iOS запускает приложение в фоне (обновление виджета), когда телефон заблокирован. Записи Keychain
    /// уровня «только разблокированный» и файлы класса `.complete` в этот момент не открываются. Раньше
    /// это принимали за «данных нет»: заводили новый номер устройства и сессию, сервер по ним не находил
    /// профиль — и человек открывал приложение без аккаунта.

    func testDeviceIDIsNotReplacedWhileThePhoneIsLocked() {
        let stored = Data("device-stable-0001".utf8)
        defer {
            Keychain.forcedReading = nil
            TimoraDeviceID.reread()
            TimoraDeviceID.rotate()                               // тестовый номер не остаётся в Keychain
        }
        Keychain.forcedReading = { _ in .locked }
        TimoraDeviceID.reread()
        let standby = TimoraDeviceID.current
        XCTAssertNotEqual(standby, "device-stable-0001")
        XCTAssertEqual(TimoraDeviceID.current, standby)          // один номер на все запросы до разблокировки
        // Телефон разблокировали: номер прежний — временное значение его не вытеснило.
        Keychain.forcedReading = { $0 == TimoraDeviceID.keychainAccount ? .value(stored) : nil }
        TimoraDeviceID.reread()
        XCTAssertEqual(TimoraDeviceID.current, "device-stable-0001")
    }

    func testNoSessionIsStartedWhileThePhoneIsLocked() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        var requests = 0
        MockURLProtocol.handler = { _ in
            requests += 1
            return (200, Data("{\"ok\":true,\"token\":\"issued\"}".utf8))
        }
        defer { Keychain.forcedReading = nil }
        Keychain.forcedReading = { $0 == SessionToken.keychainAccount ? .locked : nil }
        let refused = await SessionToken.ensure(using: session)
        XCTAssertNil(refused)
        XCTAssertEqual(requests, 0, "новая сессия без прежнего токена — новый пустой профиль на сервере")
        XCTAssertNil(SessionToken.current)
        // Телефон разблокировали — сессия открывается как обычно. Keychain подменяем хранилищем
        // в памяти: настоящий в тестовом хосте не работает (нет entitlements), а сохранённый токен
        // обязан возвращаться (IOS-007) — иначе выдача сессии после разблокировки всегда «терялась» бы.
        Keychain.forcedReading = nil
        Keychain.inMemoryStore = [:]
        let token = await SessionToken.ensure(using: session)
        XCTAssertEqual(token, "issued")
    }

    func testPrivateDataIsReadWhenTheAppOpensAfterLockedLaunch() {
        let namespace = ProtectedFileCache.Namespace.privateGrades.rawValue
        let rows = [Grade(discipline: "Матанализ", controlType: "Экзамен", value: "5", points: "", date: "",
                          teacher: "", status: UUID().uuidString, isPrivate: true)]
        ProtectedFileCache.write(rows, namespace: namespace, key: "rows")
        XCTAssertNoThrow(try SecureCredentialStore.save(SibsutisCredentials(login: "student", password: "secret")))
        defer {
            AppStore.forcedProtectedDataUnreadable = nil
            ProtectedFileCache.remove(namespace: namespace, key: "rows")
        }
        // Приложение запущено в фоне: телефон заблокирован, личные данные не читаются.
        AppStore.forcedProtectedDataUnreadable = true
        let store = AppStore(api: StubAPI())
        XCTAssertTrue(store.protectedDataUnreadable)
        XCTAssertTrue(store.privateGrades.isEmpty)
        XCTAssertFalse(store.credentialsVerified)
        // Человек открыл приложение и разблокировал телефон.
        AppStore.forcedProtectedDataUnreadable = nil
        store.unlockProtectedData()
        XCTAssertFalse(store.protectedDataUnreadable)
        XCTAssertEqual(store.privateGrades, rows)
        XCTAssertEqual(store.credentials.login, "student")
        XCTAssertTrue(store.credentialsVerified)
        // Повторный вызов уже ничего не перечитывает.
        store.privateGrades = []
        store.unlockProtectedData()
        XCTAssertTrue(store.privateGrades.isEmpty)
    }

    // MARK: Выбор сервера

    /// Гость без имени не должен вылетать на экран входа, когда у его устройства есть профиль на сервере.
    func testGuestStaysSignedInAfterPullingRemoteProfile() async {
        let auth = GuestOnlyAuth()
        let session = TimoraSession(auth: auth, sync: RemoteProfileStub())
        XCTAssertTrue(session.isAuthenticated)
        await session.pullRemoteProfile()
        XCTAssertTrue(session.isAuthenticated)
        XCTAssertEqual(session.account?.provider, .guest)
    }

    func testOfflineProfileUpdateSurvivesRelaunch() async {
        UserDefaults.standard.set("rgup", forKey: "student.institution")
        var storedDraft: Data?
        let storage = ProfileDraftStorage(read: { storedDraft }, write: { storedDraft = $0 })
        let auth = GuestOnlyAuth()
        auth.currentAccount?.firstName = "Анна"
        let sync = ProfileUploadStub()
        let first = TimoraSession(auth: auth, sync: sync, profileDrafts: storage)
        first.pushProfile(group: "Ю-101")
        await first.retryPendingProfile()
        XCTAssertEqual(sync.updates.map(\.group), ["Ю-101"])
        XCTAssertNotNil(storedDraft)

        sync.available = true
        let relaunched = TimoraSession(auth: auth, sync: sync, profileDrafts: storage)
        await relaunched.retryPendingProfile()
        XCTAssertEqual(sync.updates.last?.firstName, "Анна")
        XCTAssertEqual(sync.updates.last?.group, "Ю-101")
        XCTAssertEqual(sync.updates.last?.institution, "rgup")
        XCTAssertNil(storedDraft)
    }

    /// ЭИОС подключён, а профиль на сервере его не знает (первая отправка не успела за 15 минут) —
    /// логин уходит ещё раз вместе с паролем; если логин уже в профиле, ничего не шлём.
    func testEiosLoginIsSentAgainWhileTheRemoteProfileHasNone() async {
        XCTAssertTrue(ProfileSync.needsEiosLink(remoteLogin: "", localLogin: "student@sibsutis.ru", connected: true))
        XCTAssertFalse(ProfileSync.needsEiosLink(remoteLogin: "student@sibsutis.ru", localLogin: "student@sibsutis.ru",
                                                  connected: true))
        XCTAssertFalse(ProfileSync.needsEiosLink(remoteLogin: "", localLogin: "", connected: true))     // ЭИОС не подключён
        XCTAssertFalse(ProfileSync.needsEiosLink(remoteLogin: "", localLogin: "student@sibsutis.ru", connected: false))

        let storesPassword = ProfileSyncSettings.storePasswordOnServer
        ProfileSyncSettings.storePasswordOnServer = true
        defer { ProfileSyncSettings.storePasswordOnServer = storesPassword }
        var storedDraft: Data?
        let sync = ProfileUploadStub()
        sync.available = true
        let session = TimoraSession(auth: GuestOnlyAuth(), sync: sync,
                                    profileDrafts: ProfileDraftStorage(read: { storedDraft }, write: { storedDraft = $0 }))
        session.pushProfile(group: "ИП-514", eiosLogin: "student@sibsutis.ru", eiosPassword: " secret ")
        await session.retryPendingProfile()
        XCTAssertEqual(sync.logins, ["student@sibsutis.ru"])
        XCTAssertEqual(sync.updates.map(\.eiosPassword), [" secret "])
        XCTAssertNil(storedDraft)
    }

    /// Вход через ЭИОС, а сервер не связывает переустановленное приложение с аккаунтом (403 на профиль).
    /// Пока логин не подтверждён, профиль недоступен; после повторной проверки данных ЭИОС и отправки
    /// логина в профиль он открывается. Сбой сети за «нужно подтвердить» не считается.
    func testEiosAccountIsRelinkedWhenTheServerDoesNotKnowTheDevice() async {
        let sync = RefusingProfileStub()
        sync.available = true
        var storedDraft: Data?
        let session = TimoraSession(auth: GuestOnlyAuth(provider: .eios, identity: "student@sibsutis.ru"), sync: sync,
                                    profileDrafts: ProfileDraftStorage(read: { storedDraft }, write: { storedDraft = $0 }))
        let api = StubAPI()
        let store = AppStore(api: api)
        let noCredentials = await store.revalidateEIOSCredentials()
        XCTAssertFalse(noCredentials)                                      // данных ЭИОС на телефоне нет

        sync.failure = URLError(.notConnectedToInternet)
        let offline = await session.pullRemoteProfile()
        XCTAssertNil(offline)
        XCTAssertFalse(session.eiosProofRequired)

        sync.failure = AccountSyncError.server(403)
        let refused = await session.pullRemoteProfile()
        XCTAssertNil(refused)
        XCTAssertTrue(session.eiosProofRequired)

        store.credentials = SibsutisCredentials(login: "student@sibsutis.ru", password: "secret")
        api.authResult = true
        let confirmed = await store.revalidateEIOSCredentials()           // вуз подтвердил пару
        XCTAssertTrue(confirmed)
        XCTAssertEqual(api.checkedCredentials, store.credentials)
        session.pushProfile(group: "ИП-514", eiosLogin: store.credentials.login, eiosPassword: "secret")
        await session.retryPendingProfile()
        sync.failure = nil
        let remote = await session.pullRemoteProfile()
        XCTAssertEqual(remote?.eiosLogin, "student@sibsutis.ru")
        XCTAssertFalse(session.eiosProofRequired)
    }

    /// Разбор ответов посещаемости не ломается на пропущенных полях и null.
    func testAttendanceModelsTolerateMissingFields() throws {
        let data = Data(#"{"state":"ok","group":"ИП-514","classes":[{"subjectId":13,"name":"ООП","date":"2026-09-24","start":"10:15","mode":"geo_code","radius":null}]}"#.utf8)
        let response = try JSONDecoder().decode(MyClassesResponse.self, from: data)
        XCTAssertEqual(response.classes.first?.checkinMode, .geoCode)
        XCTAssertTrue(response.classes.first?.checkinMode.needsCode == true)
        XCTAssertNil(response.classes.first?.radius)
        XCTAssertEqual(JournalScheme.n.symbol("absent"), "н")
        XCTAssertEqual(JournalScheme.check.cycle, ["", "present", "excused"])
        XCTAssertEqual(AttText.via("geo:42"), "По геолокации · 42 м от корпуса")
    }

    /// Настройки из аккаунта: новее местных — применяются без отправки обратно; старые — нет;
    /// своя настройка, которой нет в аккаунте, уходит туда.
    func testProfileSyncAppliesNewerSettingsAndSeedsMissingOnes() async throws {
        let session = await makeSyncSession()
        ProfileSync.client = TimoraAppClient(session: session)
        defer { ProfileSync.client = .shared }
        let keys = ["feature.windows", "feature.highlightChanges", "timora.lessonCountdown", NotesStore.enabledKey]
            + ["windows", "highlightChanges", "lessonCountdown", "notes"].map { "timora.sync.at.\($0)" }
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        defer { keys.forEach { UserDefaults.standard.removeObject(forKey: $0) } }

        let store = AppStore(api: StubAPI())
        let notes = NotesStore(client: TimoraAppClient(session: session), api: StubAPI())
        store.setWindowsEnabled(true)                           // выбрано на этом телефоне
        UserDefaults.standard.set(500.0, forKey: "timora.sync.at.windows")
        let pushed = expectation(description: "своя настройка ушла в аккаунт")
        // Кроме «окон» в аккаунт уходят и другие местные настройки, которых там ещё нет (режим преподавателя, 11.10).
        pushed.assertForOverFulfill = false
        var bodies: [[String: Any]] = []
        MockURLProtocol.handler = { request in
            if request.url?.path == "/api/app/sync/settings",
               let body = try? JSONSerialization.jsonObject(with: Self.body(of: request)) as? [String: Any] {
                bodies.append(body)
                pushed.fulfill()
            }
            return (200, Data("{\"settings\":{}}".utf8))
        }
        ProfileSync.apply([
            "windows": SyncedSetting(value: false, at: 400),             // старее местного — не трогаем
            "lessonCountdown": SyncedSetting(value: true, at: 900),      // местной отметки нет — берём
        ], store: store, notes: notes)
        XCTAssertTrue(store.windowsEnabled)
        XCTAssertTrue(store.showsLessonCountdown)
        await fulfillment(of: [pushed], timeout: 3)
        let changes = bodies.compactMap { $0["changes"] as? [String: Bool] }
        XCTAssertTrue(changes.contains { $0["windows"] == true })
        XCTAssertFalse(changes.contains { $0["lessonCountdown"] != nil })   // пришла из аккаунта — обратно не шлём
    }

    /// Фото удалили в другом месте — удаляется и на телефоне.
    func testRemovedAvatarInAccountClearsLocalPhoto() async throws {
        UserDefaults.standard.set(1.0, forKey: "timora.avatar.version")
        defer { UserDefaults.standard.removeObject(forKey: "timora.avatar.version") }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        ProfileAvatar.save(image, syncing: false)
        XCTAssertNotNil(ProfileAvatar.load())
        await ProfileSync.applyAvatar(RemoteAvatarInfo(version: 2, source: "removed"))
        XCTAssertNil(ProfileAvatar.load())
        XCTAssertEqual(UserDefaults.standard.double(forKey: "timora.avatar.version"), 2)
    }

    func testHolidayWindowsAndBundledArtwork() {
        let calendar = Calendar(identifier: .gregorian)
        func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 13))!
        }
        XCTAssertEqual(Holiday.all, [.newyear, .easter, .halloween])
        XCTAssertTrue(HolidayCalendar.enabledByDefault)
        XCTAssertNil(HolidayCalendar.automatic(at: day(2026, 11, 24)))
        XCTAssertEqual(HolidayCalendar.automatic(at: day(2026, 11, 25))?.holiday, .newyear)
        XCTAssertEqual(HolidayCalendar.automatic(at: day(2027, 1, 12))?.holiday, .newyear)
        XCTAssertNil(HolidayCalendar.automatic(at: day(2027, 1, 13)))
        XCTAssertNil(HolidayCalendar.automatic(at: day(2026, 10, 23)))
        XCTAssertEqual(HolidayCalendar.automatic(at: day(2026, 10, 24))?.holiday, .halloween)
        XCTAssertEqual(HolidayCalendar.automatic(at: day(2026, 11, 5))?.holiday, .halloween)
        XCTAssertNil(HolidayCalendar.automatic(at: day(2026, 11, 6)))
        XCTAssertNil(HolidayCalendar.automatic(at: day(2027, 4, 24)))
        XCTAssertEqual(HolidayCalendar.automatic(at: day(2027, 4, 25))?.holiday, .easter)
        XCTAssertEqual(HolidayCalendar.automatic(at: day(2027, 5, 7))?.holiday, .easter)
        XCTAssertNil(HolidayCalendar.automatic(at: day(2027, 5, 8)))
        XCTAssertNil(HolidayCalendar.selected(on: false, mode: "manual", pick: "easter", at: day(2026, 12, 1)))
        XCTAssertEqual(HolidayCalendar.selected(on: true, mode: "manual", pick: "may1", at: day(2026, 12, 1)), .newyear)

        let artwork = ["santa_sleigh", "wreath", "bauble_gold", "bauble_blue", "elf_green", "elf_red", "deer",
                       "gift_wagon", "snowman", "snowflake", "vampire", "bat", "mummy", "sarcophagus",
                       "pumpkin", "skeleton_head", "skeleton_ribs", "skeleton_hips", "egg_blue", "egg_red", "egg_gold", "frost_side",
                       "frost_bottom", "frost_top", "web_upper", "web_lower", "coffin_open", "coffin_lid",
                       "vampire_torso", "vampire_cape", "vampire_trouser", "vampire_shoe"]
        for art in artwork {
            XCTAssertNotNil(UIImage(named: "holiday_\(art)"), art)
        }
    }

    func testHolidaySwitchesAtDeviceMidnightAndKeepsTheLastHolidayDay() throws {
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let moscow = try XCTUnwrap(TimeZone(identifier: "Europe/Moscow"))
        let iso = ISO8601DateFormatter()
        let justBefore = try XCTUnwrap(iso.date(from: "2026-11-24T20:59:59Z"))
        let midnight = try XCTUnwrap(iso.date(from: "2026-11-24T21:00:00Z"))
        let newYearEnd = try XCTUnwrap(iso.date(from: "2027-01-12T21:00:00Z"))

        let before = HolidayCalendar.snapshot(at: justBefore, timeZone: moscow)
        XCTAssertNil(before.active)
        XCTAssertEqual(before.nextTransition, midnight)
        XCTAssertEqual(before.upcoming?.holiday, .newyear)
        let local = HolidayCalendar.snapshot(at: midnight, timeZone: moscow)
        XCTAssertEqual(local.active?.holiday, .newyear)
        XCTAssertEqual(local.nextTransition, newYearEnd)
        XCTAssertNil(HolidayCalendar.snapshot(at: midnight, timeZone: utc).active)
        XCTAssertNil(HolidayCalendar.snapshot(at: newYearEnd, timeZone: moscow).active)
        XCTAssertNil(local.selected(on: false, mode: "auto", pick: "newyear"))
        XCTAssertEqual(local.selected(on: true, mode: "manual", pick: "halloween"), .halloween)
    }

    @MainActor func testCalendarRolloverReplacesHomeButRespectsAnExplicitScheduleDate() throws {
        let calendar = Calendar.current
        let now = Date.timoraNow
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: now))
        let old = try XCTUnwrap(calendar.date(byAdding: .day, value: -3, to: now))
        let lesson = Lesson(start: "09:00", end: "10:30", name: "Математика", type: "", teachers: [], room: "")
        let store = AppStore(api: StubAPI())
        store.group = ""
        store.selectedDate = now
        store.todayLessons = [lesson]
        store.lessons = [lesson]
        store.refreshClock(now: tomorrow)
        XCTAssertEqual(NSKDate.key(store.selectedDate), NSKDate.key(tomorrow))
        XCTAssertTrue(store.todayLessons.isEmpty)
        XCTAssertTrue(store.lessons.isEmpty)

        store.selectedDate = old
        store.todayLessons = [lesson]
        store.lessons = [lesson]
        let nextDay = try XCTUnwrap(calendar.date(byAdding: .day, value: 2, to: now))
        store.refreshClock(now: nextDay)
        XCTAssertEqual(store.selectedDate, old)
        XCTAssertEqual(store.lessons.map(\.name), ["Математика"])
        XCTAssertTrue(store.todayLessons.isEmpty)
    }

    func testScheduleClockRejectsImpossibleTimes() {
        XCTAssertNil(TimoraClock.minutes(from: "09:60"))
        XCTAssertNil(TimoraClock.minutes(from: "-1:15"))
        XCTAssertNil(TimoraClock.minutes(from: "24:00"))
        XCTAssertEqual(TimoraClock.minutes(from: "9:05"), 545)
    }

    func testHalloweenDanceMovesEachJointAndAlternatesTheKickingLeg() {
        let rightBeat = SkeletonDancePose(time: .pi / 2 / 3.2)
        let leftBeat = SkeletonDancePose(time: 3 * .pi / 2 / 3.2)
        XCTAssertLessThan(rightBeat.leg(side: 1).end.y, rightBeat.leg(side: -1).end.y)
        XCTAssertLessThan(leftBeat.leg(side: -1).end.y, leftBeat.leg(side: 1).end.y)

        for side in [-1.0, 1.0] {
            let a = rightBeat.arm(side: side)
            let b = leftBeat.arm(side: side)
            XCTAssertNotEqual(a.hinge.y - a.root.y, b.hinge.y - b.root.y)
            XCTAssertNotEqual(a.end.y - a.hinge.y, b.end.y - b.hinge.y)
            XCTAssertNotEqual(a.tip.y - a.end.y, b.tip.y - b.end.y)
        }
    }

    func testSkeletonOpensTheCoffinAndClearsItBeforeDancing() {
        let closed = SkeletonEntrance(time: 0)
        XCTAssertEqual(closed.opening, 0)
        XCTAssertEqual(closed.emergence, 0)
        XCTAssertEqual(closed.clearance, 0)

        let climbing = SkeletonEntrance(time: 1)
        XCTAssertEqual(climbing.opening, 1)
        XCTAssertGreaterThan(climbing.emergence, 0)
        XCTAssertEqual(climbing.danceTime, 0)

        let dancing = SkeletonEntrance(time: 3.4)
        XCTAssertEqual(dancing.clearance, 1)
        XCTAssertEqual(dancing.energy, 1)
        XCTAssertGreaterThan(dancing.danceTime, 0)
        let steps = SkeletonDancePose(time: 0.5, dance: .sideSteps)
        let taps = SkeletonDancePose(time: 0.5, dance: .heelTaps)
        XCTAssertNotEqual(steps.leg(side: 1).hinge, taps.leg(side: 1).hinge)
        XCTAssertNotEqual(steps.arm(side: -1).end, taps.arm(side: -1).end)
    }

    func testVampireStrideAlternatesFeetAndKeepsThePlantedFootOnTheRail() {
        let halfCycle = 0.5 / 1.36
        for (time, rear) in [(0.80 / 1.36, false), (0.80 / 1.36 + halfCycle, true)] {
            let moving = VampireStride(time: time, rear: rear, moving: true)
            let planted = VampireStride(time: time, rear: !rear, moving: true)
            XCTAssertLessThan(moving.ankle.y, planted.ankle.y)
            XCTAssertEqual(planted.ankle.y, 92, accuracy: 0.001)
            XCTAssertNotEqual(moving.knee, planted.knee)
        }
        let idle = VampireStride(time: 0.80 / 1.36, rear: false, moving: false)
        XCTAssertEqual(idle.ankle.y, 92)
        XCTAssertEqual(idle.shoeAngle, 0)
    }

    func testEndpointChoiceKeepsCurrentUnlessAnotherIsClearlyFaster() {
        let main = URL(string: "https://mytimora.ru")!
        let reserve = URL(string: "https://timoratable.duckdns.org")!
        let order = [main, reserve]
        // Разница в пределах шума — остаёмся на текущем, не прыгаем.
        XCTAssertEqual(TimoraEndpoints.choose(from: [(main, 0.20), (reserve, 0.18)], current: main, order: order), main)
        // Заметно быстрее (больше 20% и 30 мс) — переходим.
        XCTAssertEqual(TimoraEndpoints.choose(from: [(main, 0.40), (reserve, 0.15)], current: main, order: order), reserve)
        // Текущий не ответил — берём ответивший.
        XCTAssertEqual(TimoraEndpoints.choose(from: [(reserve, 0.90)], current: main, order: order), reserve)
        // Никто не ответил — выбор не меняем.
        XCTAssertNil(TimoraEndpoints.choose(from: [], current: main, order: order))
        // Равное время — первый в списке.
        XCTAssertEqual(TimoraEndpoints.choose(from: [(reserve, 0.2), (main, 0.2)], current: URL(string: "https://old.example")!, order: order), main)
    }

    func testNewDomainIsFirstAndOldOneStaysAsReserve() {
        XCTAssertEqual(TimoraEndpoints.builtIn.first?.host, "mytimora.ru")
        XCTAssertTrue(TimoraEndpoints.builtIn.contains { $0.host == "timoratable.duckdns.org" })
    }

    // MARK: Реклама

    private func banner(_ id: String, _ place: String, link: String = "https://example.com/promo") -> PromoBanner {
        PromoBanner(id: id, image: "/api/mini/media/banners/\(id).jpg", link: link, place: place)
    }

    // MARK: Пары по подгруппам

    func testLessonWithSubgroupsShowsRoomPerSubgroup() throws {
        let json = """
        {"id": "5C1F7E0A-8C57-4F55-9F3B-3E4B8C1A2B3C", "start": "09:50", "end": "11:25",
         "name": "Объектно-ориентированное программирование", "type": "Практические занятия",
         "teachers": ["Сороковых Дарья Анатольевна", "Бублей Дмитрий Александрович"],
         "room": "а.422 (К.5) / а.419 (К.1)", "groups": null,
         "subgroups": [
           {"subgroup": "Подгруппа 1", "teachers": ["Сороковых Дарья Анатольевна"], "room": "а.422 (К.5)"},
           {"subgroup": "Подгруппа 2", "teachers": ["Бублей Дмитрий Александрович"], "room": "а.419 (К.1)"}
         ]}
        """
        let lesson = try JSONDecoder().decode(Lesson.self, from: Data(json.utf8))
        XCTAssertEqual(lesson.subgroupParts.map(\.title),
                       ["Подгруппа 1 · ауд. а.422 (К.5)", "Подгруппа 2 · ауд. а.419 (К.1)"])
        XCTAssertEqual(lesson.subgroupParts.map(\.teacherText),
                       ["Сороковых Дарья Анатольевна", "Бублей Дмитрий Александрович"])
        // Общий кабинет «а.422 / а.419» не дублирует строки подгрупп.
        XCTAssertEqual(lesson.detailText, "Практические занятия")
        // Кэш на устройстве хранит подгруппы и после перезапуска.
        let restored = try JSONDecoder().decode(Lesson.self, from: JSONEncoder().encode(lesson))
        XCTAssertEqual(restored.subgroupParts, lesson.subgroupParts)
    }

    func testCommonLessonAndOldCacheKeepRoomInDetails() throws {
        let json = """
        {"id": "5C1F7E0A-8C57-4F55-9F3B-3E4B8C1A2B3D", "start": "13:45", "end": "15:20", "name": "Математика",
         "type": "Лекционные занятия", "teachers": ["Трофимов Виктор Куприянович"], "room": "а.218 (К.1)"}
        """
        let lesson = try JSONDecoder().decode(Lesson.self, from: Data(json.utf8))
        XCTAssertNil(lesson.subgroups)
        XCTAssertTrue(lesson.subgroupParts.isEmpty)
        XCTAssertEqual(lesson.detailText, "Лекционные занятия · ауд. а.218 (К.1)")
    }

    // MARK: Реклама

    func testSlotRotationIntervalComesFromServerAndIsRemembered() async throws {
        let api = StubAPI()
        let decoded = try JSONDecoder().decode(AdsState.self, from: Data("""
        {"adsOff": false, "rotateSeconds": 8, "banners": [
          {"id": "s1", "image": "/api/mini/media/banners/s1.jpg", "link": "https://example.com/1", "place": "main", "slot": 1},
          {"id": "s2", "image": "/api/mini/media/banners/s2.jpg", "link": "https://example.com/2", "place": "main", "slot": 2}
        ]}
        """.utf8))
        XCTAssertEqual(decoded.banners.map(\.slot), [1, 2])
        api.adsState = decoded
        let store = AppStore(api: api)
        XCTAssertEqual(store.promoRotateSeconds, 10)            // по умолчанию — каждые 10 секунд
        await store.refreshAds(force: true)
        XCTAssertEqual(store.promoRotateSeconds, 8)
        XCTAssertEqual(AppStore(api: StubAPI()).promoRotateSeconds, 8)
    }

    func testPromoBannerResolvesImageOnServerAndOpensOnlyWebLinks() {
        let good = banner("a1", "main")
        XCTAssertEqual(good.imageURL?.host, AppConfig.nativeAPIBase.host)
        XCTAssertEqual(good.imageURL?.path, "/api/mini/media/banners/a1.jpg")
        XCTAssertEqual(good.linkURL?.absoluteString, "https://example.com/promo")
        XCTAssertNil(banner("a2", "main", link: "javascript:alert(1)").linkURL)
        XCTAssertNil(banner("a3", "main", link: "tel:+70000000000").linkURL)
    }

    func testAdsAreSplitByPlaceAndHiddenWhenOff() async {
        let api = StubAPI()
        api.adsState = AdsState(adsOff: false, banners: [
            banner("top1", "top"), banner("main1", "main"), banner("main2", "main"),
            banner("bad", "main", link: "ftp://example.com"),       // небезопасная ссылка — не показываем
        ])
        let store = AppStore(api: api)
        await store.refreshAds(force: true)
        XCTAssertEqual(store.topPromo?.id, "top1")
        XCTAssertEqual(Set(store.mainPromos.map(\.id)), ["main1", "main2"])

        await store.setAdsEnabled(false)
        XCTAssertTrue(store.adsOff)
        XCTAssertNil(store.topPromo)
        XCTAssertTrue(store.mainPromos.isEmpty)
        XCTAssertEqual(store.toast, "Реклама отключена")
        // Выбор переживает перезапуск приложения.
        XCTAssertTrue(AppStore(api: StubAPI()).adsOff)
    }

    func testAdsAreShownOnlyForTheirInstitutions() async throws {
        let decoded = try JSONDecoder().decode(AdsState.self, from: Data("""
        {"adsOff": false, "rotateSeconds": 10, "banners": [
          {"id": "all", "image": "/api/mini/media/banners/all.jpg", "link": "https://example.com/a", "place": "main", "slot": 1, "institutions": []},
          {"id": "nstu", "image": "/api/mini/media/banners/nstu.jpg", "link": "https://example.com/n", "place": "main", "slot": 2, "institutions": ["nstu"]},
          {"id": "top", "image": "/api/mini/media/banners/top.jpg", "link": "https://example.com/t", "place": "top", "slot": 0, "institutions": ["nstu", "kemsu"]},
          {"id": "old", "image": "/api/mini/media/banners/old.jpg", "link": "https://example.com/o", "place": "main", "slot": 3}
        ]}
        """.utf8))
        let api = StubAPI()
        api.adsState = decoded
        let store = AppStore(api: api)
        store.chooseInstitution(AcademicInstitution.institution(id: "sibsutis")!)
        await store.refreshAds(force: true)
        XCTAssertEqual(Set(store.mainPromos.map(\.id)), ["all", "old"])     // без поля — для всех
        XCTAssertNil(store.topPromo)
        // Смена вуза показывает его рекламу сразу, без нового запроса.
        store.chooseInstitution(AcademicInstitution.institution(id: "nstu")!)
        XCTAssertEqual(Set(store.mainPromos.map(\.id)), ["all", "old", "nstu"])
        XCTAssertEqual(store.topPromo?.id, "top")
        XCTAssertTrue(decoded.banners[2].isShown(for: "kemsu"))
        XCTAssertFalse(decoded.banners[2].isShown(for: ""))
    }

    func testFailedAdsSettingKeepsPreviousChoice() async {
        let api = StubAPI()
        api.adsState = AdsState(adsOff: false, banners: [banner("main1", "main")])
        api.adsSettingsError = URLError(.notConnectedToInternet)
        let store = AppStore(api: api)
        await store.refreshAds(force: true)
        await store.setAdsEnabled(false)
        XCTAssertFalse(store.adsOff)
        XCTAssertEqual(store.mainPromos.map(\.id), ["main1"])
        XCTAssertEqual(store.toast, "Не удалось сохранить настройку")
    }

    func testPromoViewIsCountedOncePerLaunch() async throws {
        let api = StubAPI()
        let store = AppStore(api: api)
        let promo = banner("main1", "main")
        store.promoShown(promo)
        store.promoShown(promo)
        _ = store.promoTapped(promo)
        // События уходят фоном: ждём их, а не фиксированную паузу.
        for _ in 0..<100 where api.adEvents.count < 2 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try await Task.sleep(nanoseconds: 100_000_000)      // повторного показа быть не должно
        XCTAssertEqual(api.adEvents.sorted(), ["click:main1", "view:main1"])
    }

    func testUnavailableEIOSDoesNotAuthenticateOrReplaceCredentials() async {
        for error in [URLError(.timedOut), BackendStatusError(statusCode: 503), BackendStatusError(statusCode: 429)] as [Error] {
            let api = StubAPI()
            api.authError = error
            let store = AppStore(api: api)
            let success = await store.saveCredentials(login: "student", password: "wrong")
            XCTAssertFalse(success)
            XCTAssertFalse(store.credentialsVerified)
            XCTAssertFalse(store.credentials.isComplete)
            XCTAssertFalse(SecureCredentialStore.load().isComplete)
        }
    }

    func testFailedReconnectDoesNotAuthenticateSubmittedIdentity() async {
        let api = StubAPI()
        api.authResult = false
        let store = AppStore(api: api)
        store.credentials = .init(login: "existing", password: "existing-password")
        store.credentialsVerified = true
        let success = await store.saveCredentials(login: "someone-else", password: "wrong")
        XCTAssertFalse(success)
        XCTAssertEqual(store.credentials.login, "existing")
    }

    func testSuccessfulLoginPreservesPasswordWhitespace() async {
        let api = StubAPI()
        let store = AppStore(api: api)
        let success = await store.saveCredentials(login: " student \n", password: " pass with spaces ")
        XCTAssertTrue(success)
        XCTAssertTrue(store.credentialsVerified)
        XCTAssertEqual(api.checkedCredentials?.login, "student")
        XCTAssertEqual(api.checkedCredentials?.password, " pass with spaces ")
        XCTAssertEqual(SecureCredentialStore.load().password, " pass with spaces ")
    }

    func testTeacherFailureIsNotAnEmptyWeekAndDoesNotChangeStudentWeek() async {
        let api = StubAPI()
        api.teacherError = URLError(.notConnectedToInternet)
        let store = AppStore(api: api)
        let studentWeek = store.visibleWeekStartDate
        do {
            _ = try await store.teacherWeek(for: "Преподаватель", weekOf: Date(), force: true)
            XCTFail("Network failure must reach the teacher screen")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
        }
        XCTAssertEqual(store.visibleWeekStartDate, studentWeek)
    }

    func testLogoutDoesNotRestorePreviousGroup() {
        let savedGroup = StudyGroup(name: "ИВ-123")
        UserDefaults.standard.set(try! JSONEncoder().encode(savedGroup), forKey: "selectedStudyGroup")
        let store = AppStore(api: StubAPI())
        XCTAssertEqual(store.group, "ИВ-123")
        store.timoraResetStudentData()
        XCTAssertNil(UserDefaults.standard.data(forKey: "selectedStudyGroup"))
        XCTAssertTrue(AppStore(api: StubAPI()).group.isEmpty)
    }

    func testFailedAccountDeletionKeepsLoginAndReportsFailure() async {
        let auth = DeletionAuthStub()
        let sync = DeletionSyncStub()
        sync.failure = URLError(.notConnectedToInternet)
        let session = TimoraSession(auth: auth, sync: sync)
        let deleted = await session.forgetRemoteProfile()
        XCTAssertFalse(deleted)
        XCTAssertTrue(session.isAuthenticated)
        XCTAssertNotNil(session.errorMessage)
        XCTAssertFalse(session.isBusy)
        XCTAssertEqual(auth.signOutCount, 0)
    }

    func testAccountDeletionWaitsForConfirmationAndRejectsDuplicateAttempt() async {
        let auth = DeletionAuthStub()
        let sync = DeletionSyncStub()
        sync.paused = true
        let session = TimoraSession(auth: auth, sync: sync)
        let task = Task { await session.forgetRemoteProfile() }
        while sync.pending == nil { await Task.yield() }
        XCTAssertTrue(session.isBusy)
        XCTAssertTrue(session.isAuthenticated)
        let duplicate = await session.forgetRemoteProfile()
        XCTAssertFalse(duplicate)
        XCTAssertEqual(sync.calls, 1)
        sync.pending?.resume()
        sync.pending = nil
        let deleted = await task.value
        XCTAssertTrue(deleted)
        XCTAssertFalse(session.isBusy)
        XCTAssertNil(session.errorMessage)
        XCTAssertEqual(auth.signOutCount, 0)
    }

    func testSeptemberScheduleAndTeacherLessonsAreNotFilteredOnDevice() async throws {
        let api = await makeNetworkAPI()
        let lesson = Lesson(start: "09:00", end: "10:30", name: "Математика", type: "лекция", teachers: ["Преподаватель"], room: "101")
        let day = ScheduleDay(title: "Понедельник", date: "07.09", lessons: [lesson])
        MockURLProtocol.handler = { request in
            if request.url?.path == "/api/schedule" {
                return (200, try JSONSerialization.data(withJSONObject: ["lessons": JSONSerialization.jsonObject(with: JSONEncoder().encode([lesson]))]))
            }
            return (200, try JSONSerialization.data(withJSONObject: ["days": JSONSerialization.jsonObject(with: JSONEncoder().encode([day]))]))
        }
        let date = ISO8601DateFormatter().date(from: "2026-09-07T12:00:00Z")!
        let studentLessons = try await api.lessons(for: date, group: "ИВ-123")
        let teacherDays = try await api.teacherWeek(for: "Преподаватель", weekOf: date)
        XCTAssertEqual(studentLessons, [lesson])
        XCTAssertEqual(teacherDays.first?.lessons, [lesson])
    }

    func testGradeFailureIsNotReportedAsSuccessfulEmptyGrades() async {
        let api = await makeNetworkAPI()
        MockURLProtocol.handler = { _ in (503, Data("{\"detail\":\"unavailable\"}".utf8)) }
        do {
            _ = try await api.grades(credentials: .init(login: "student", password: "password"))
            XCTFail("Upstream failure must not erase saved grades")
        } catch {
            XCTAssertEqual((error as? BackendStatusError)?.statusCode, 503)
        }
    }

    func testInvalidEIOSPasswordDoesNotRenewDeviceSession() async {
        let api = await makeNetworkAPI()
        var requests = 0
        MockURLProtocol.handler = { _ in
            requests += 1
            return (401, Data("{\"detail\":\"invalid eios credentials\"}".utf8))
        }
        do {
            _ = try await api.validateCredentials(.init(login: "student", password: "wrong"))
            XCTFail("Invalid credentials must be rejected")
        } catch {
            XCTAssertEqual((error as? BackendStatusError)?.statusCode, 401)
        }
        XCTAssertEqual(requests, 1)
    }

    func testSelectedDayRequestsShareOneNetworkLoad() async {
        let probe = ScheduleProbe(delay: 80_000_000)
        let api = StubAPI()
        api.lessonHandler = { date, group, institution in
            await probe.lessons(date: date, group: group, institution: institution)
        }
        let store = AppStore(api: api)
        store.group = "DEDUPE-" + UUID().uuidString
        store.schedulePreloadRange = .day
        async let first: Void = store.timoraLoadSelectedDay(force: true)
        async let second: Void = store.timoraLoadSelectedDay(force: true)
        _ = await (first, second)
        let calls = await probe.calls
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(store.lessons.first?.name, AcademicInstitution.sibsutisID)
    }

    func testRepeatedPreloadsUseAtMostTwoRequestsAndFetchEachDayOnce() async {
        let probe = ScheduleProbe(delay: 10_000_000)
        let api = StubAPI()
        api.lessonHandler = { date, group, institution in
            await probe.lessons(date: date, group: group, institution: institution)
        }
        let store = AppStore(api: api)
        store.group = "PRELOAD-" + UUID().uuidString
        store.schedulePreloadRange = .week
        async let first: Void = store.prefetchScheduleRange()
        async let second: Void = store.prefetchScheduleRange()
        async let third: Void = store.prefetchScheduleRange()
        _ = await (first, second, third)
        let calls = await probe.calls
        let maximum = await probe.maximumActive
        XCTAssertGreaterThan(calls.count, 2)
        XCTAssertLessThanOrEqual(maximum, 2)
        XCTAssertEqual(Set(calls).count, calls.count)
    }

    func testPrivateSheetCSVSplitsWindowsLineEndings() {
        let rows = AppStore.parsePrivateCSV("ФИО,Оценка\r\n\"Иванов, И.\",2\r\nПетров,1")
        XCTAssertEqual(rows, [["ФИО", "Оценка"], ["Иванов, И.", "2"], ["Петров", "1"]])
    }

    func testPromoImageCacheKeyIgnoresTheServerAddress() {
        // Приложение переключается между двумя адресами одного сервера; раньше это сбрасывало кэш рекламы.
        let main = URL(string: "https://mytimora.ru/api/mini/media/banners/605be308b088f56e.jpg")!
        let spare = URL(string: "https://timoratable.duckdns.org/api/mini/media/banners/605be308b088f56e.jpg")!
        XCTAssertEqual(PromoImageCache.key(main), PromoImageCache.key(spare))
        XCTAssertEqual(PromoImageCache.sources(for: main).map { $0.host }, ["vk.mytimora.ru", "mytimora.ru"])
        let foreign = URL(string: "https://example.com/banner.jpg")!
        XCTAssertEqual(PromoImageCache.sources(for: foreign), [foreign])
    }

    func testPromoCacheRetentionIncludesPhoneAndIPadInBothThemes() {
        let path = "/api/mini/media/banners/1234567890123456"
        let old = PromoBanner(id: "1", image: "\(path).jpg", link: "https://example.com", place: "main")
        XCTAssertEqual(Set(old.imageVariants.map(\.path)), ["\(path).jpg"])
        var banner = old
        banner.imageDark = "\(path)d.jpg"
        banner.imageIpad = "\(path)p.jpg"
        banner.imageIpadDark = "\(path)pd.jpg"
        XCTAssertEqual(Set(banner.imageVariants.map(\.path)), ["\(path).jpg", "\(path)d.jpg", "\(path)p.jpg", "\(path)pd.jpg"])
    }

    func testProfileSearchFindsCheckinAndSettingsFromCommonPhrases() {
        XCTAssertTrue(ProfileTopic.attendance.matches("как включить отмечать меня на парах"))
        XCTAssertTrue(ProfileTopic.widgets.matches("ВИДЖЕТ НА IPAD"))
        XCTAssertTrue(ProfileTopic.connections.matches("привязать Telegram"))
        XCTAssertFalse(ProfileTopic.notifications.matches("сменить учебную группу"))
    }

    func testFriendSearchUsesNameGroupAndTimoraID() {
        let friend = Friend(id: "acc:42", number: 42, firstName: "Иван", lastName: "Петров",
                            institutionID: "sibsutis", group: "ИП-514")
        XCTAssertTrue(friend.matches("ПЕТРОВ 514"))
        XCTAssertTrue(friend.matches("   42 "))
        XCTAssertFalse(friend.matches("Петров 515"))
    }

    func testARequestCreatedBeforeFailoverUsesTheNewRoute() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)
        let original = TimoraEndpoints.netherlands[0]
        let reserve = TimoraEndpoints.novosibirsk
        let key = "timora.endpoint.selected.v2"
        let previous = UserDefaults.standard.string(forKey: key)
        defer {
            UserDefaults.standard.set(previous, forKey: key)
            TimoraEndpoints.resetCache()
        }
        TimoraEndpoints.select(original)
        // Keychain подменяем хранилищем в памяти: в тестовом хосте настоящий не работает (нет entitlements),
        // а выданный токен обязан сохраняться и предъявляться запросу (IOS-007).
        Keychain.inMemoryStore = [:]
        MockURLProtocol.handler = { request in
            if request.url?.path == "/health" {
                guard request.url?.baseEndpoint == reserve else { throw URLError(.cannotConnectToHost) }
                return (200, Data(#"{"ok":true,"service":"native-api"}"#.utf8))
            }
            guard request.url?.baseEndpoint == reserve else { throw URLError(.cannotConnectToHost) }
            if request.url?.path == "/api/session/start" {
                return (200, Data(#"{"token":"regression-test-session"}"#.utf8))
            }
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer regression-test-session" else {
                return (401, Data())
            }
            return (200, Data(#"{"ok":true}"#.utf8))
        }
        let request = URLRequest(url: original.appending(path: "api/app/roles"))
        let (_, response) = try await session.timoraData(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(response.url?.baseEndpoint, reserve)
    }

    func testAttendanceSharesOverlappingRoleRequests() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)
        let lock = NSLock()
        var count = 0
        MockURLProtocol.handler = { request in
            guard request.url?.path == "/api/app/roles" else {
                return (200, Data(#"{"token":"regression-test-session"}"#.utf8))
            }
            lock.withLock { count += 1 }
            Thread.sleep(forTimeInterval: 0.05)
            return (200, Data(#"{"available":true,"enabled":false}"#.utf8))
        }
        let attendance = AttendanceStore(client: TimoraAppClient(session: session))
        async let first: Void = attendance.loadRoles()
        async let second: Void = attendance.loadRoles()
        _ = await (first, second)
        XCTAssertTrue(attendance.rolesLoaded)
        XCTAssertTrue(attendance.roles.available)
        XCTAssertEqual(lock.withLock { count }, 1)
    }

    func testPracticeDraftKeySeparatesGroupInstitutionAndAccount() {
        let lesson = "29-11|08:00|Алгебра"
        let main = StudyPracticeScope(owner: "A", institution: "uni", group: "1|2", lesson: lesson)
        let scopes = [main, StudyPracticeScope(owner: "A", institution: "uni", group: "2", lesson: lesson),
                      StudyPracticeScope(owner: "B", institution: "uni", group: "1|2", lesson: lesson),
                      StudyPracticeScope(owner: "A", institution: "other", group: "1|2", lesson: lesson)]
        XCTAssertEqual(Set(scopes.map(\.draftKey)).count, scopes.count)
        XCTAssertTrue(main.draftKey.hasSuffix(lesson))
        XCTAssertFalse(scopes.map(\.draftKey).contains(lesson))
    }

    func testDaysMissingFromTheRangeAreNotFetchedOneByOneBeyondTheVisibleWeek() async {
        // Неопубликованных недель нет в ответе /schedule/range. Раньше приложение запрашивало
        // каждый такой день отдельно на весь период предзагрузки и получало 503 (23.09: 304 запроса).
        let probe = ScheduleProbe(delay: 1_000_000)
        let api = StubAPI()
        api.lessonHandler = { date, group, institution in
            await probe.lessons(date: date, group: group, institution: institution)
        }
        api.rangeHandler = { _ in [:] }
        let store = AppStore(api: api)
        store.group = "RANGE-" + UUID().uuidString
        store.schedulePreloadRange = .month
        await store.prefetchScheduleRange()
        let calls = await probe.calls
        XCTAssertGreaterThan(calls.count, 0)
        XCTAssertLessThanOrEqual(calls.count, 7)
    }

    func testLatePreviousInstitutionCannotReplaceSelectedSchedule() async throws {
        let probe = ScheduleProbe(delay: 100_000_000)
        let api = StubAPI()
        api.lessonHandler = { date, group, institution in
            await probe.lessons(date: date, group: group, institution: institution)
        }
        let store = AppStore(api: api)
        store.chooseInstitution(AcademicInstitution.institution(id: AcademicInstitution.sibsutisID)!)
        let group = "SHARED-NAME-" + UUID().uuidString
        store.group = group
        store.schedulePreloadRange = .day
        let old = Task { await store.timoraLoadSelectedDay(force: true) }
        while await probe.calls.isEmpty { await Task.yield() }
        store.chooseInstitution(AcademicInstitution.institution(id: "nstu")!)
        store.group = group
        await store.timoraLoadSelectedDay(force: true)
        await old.value
        XCTAssertEqual(store.lessons.first?.name, "nstu")
        XCTAssertEqual(store.currentInstitution.id, "nstu")
        let campuses = await probe.institutions
        XCTAssertEqual(Set(campuses), Set(["sibsutis", "nstu"]))
    }

    func testGroupsFromPreviousInstitutionAreIgnored() async {
        let api = StubAPI()
        api.groupHandler = { institution in
            try? await Task.sleep(nanoseconds: institution == "sibsutis" ? 80_000_000 : 1_000_000)
            return [StudyGroup(name: institution.uppercased() + "-GROUP")]
        }
        let store = AppStore(api: api)
        store.chooseInstitution(AcademicInstitution.institution(id: "sibsutis")!)
        let old = Task { await store.fetchGroups(force: true) }
        try? await Task.sleep(nanoseconds: 10_000_000)
        store.chooseInstitution(AcademicInstitution.institution(id: "nstu")!)
        await store.fetchGroups(force: true)
        await old.value
        XCTAssertEqual(store.studyGroups.map(\.name), ["NSTU-GROUP"])
    }

    func testNativeScheduleUsesCapturedInstitutionAfterDefaultsChange() async throws {
        let api = await makeNetworkAPI()
        UserDefaults.standard.set("nsuada", forKey: "student.institution")
        var captured: String?
        MockURLProtocol.handler = { request in
            let body: Data
            if let data = request.httpBody { body = data }
            else if let stream = request.httpBodyStream {
                stream.open(); defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    data.append(contentsOf: buffer.prefix(count))
                }
                body = data
            } else { body = Data() }
            captured = (try JSONSerialization.jsonObject(with: body) as? [String: String])?["institution"]
            return (200, Data("{\"lessons\":[]}".utf8))
        }
        _ = try await api.lessons(for: Date(), group: "TEST-GROUP", institutionID: "nstu")
        XCTAssertEqual(captured, "nstu")
    }

    private func makeSyncSession() async -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        MockURLProtocol.handler = { _ in (200, Data("{\"token\":\"regression-test-session\"}".utf8)) }
        // Keychain подменяем хранилищем в памяти: настоящий в тестовом хосте не работает (нет entitlements).
        Keychain.inMemoryStore = [:]
        _ = await SessionToken.ensure(using: session)
        return session
    }

    nonisolated static func body(of request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }

    private func makeNetworkAPI() async -> NativeAPI {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        MockURLProtocol.handler = { request in
            // Перед выдачей токена приложение проверяет, отвечает ли сервер (TimoraEndpoints.ensureReachable, 15.11).
            if request.url?.path == "/health" { return (200, Data("{\"ok\":true,\"service\":\"native-api\"}".utf8)) }
            XCTAssertEqual(request.url?.path, "/api/session/start")
            return (200, Data("{\"token\":\"regression-test-session\"}".utf8))
        }
        // Unsigned simulator builds may not have Keychain entitlements. Use the same
        // session-issuance path as the app, entirely intercepted by URLProtocol.
        // Keychain подменяем хранилищем в памяти: выданный токен должен сохраняться (IOS-007),
        // иначе ensure честно вернёт nil и все запросы уйдут без токена устройства.
        Keychain.inMemoryStore = [:]
        let token = await SessionToken.ensure(using: session)
        XCTAssertEqual(token, "regression-test-session")
        return NativeAPI(session: session)
    }

    func testAppearanceModeDefaultsToSystemAndMapsStyles() {
        let defaults = UserDefaults.standard
        defer { defaults.removeObject(forKey: AppearanceMode.storageKey) }
        defaults.removeObject(forKey: AppearanceMode.storageKey)
        XCTAssertEqual(AppearanceMode.current, .system)
        XCTAssertEqual(AppearanceMode.current.interfaceStyle, .unspecified)
        defaults.set("dark", forKey: AppearanceMode.storageKey)
        XCTAssertEqual(AppearanceMode.current.interfaceStyle, .dark)
        defaults.set("light", forKey: AppearanceMode.storageKey)
        XCTAssertEqual(AppearanceMode.current.interfaceStyle, .light)
        defaults.set("neon", forKey: AppearanceMode.storageKey)
        XCTAssertEqual(AppearanceMode.current, .system)
    }

    func testGradeAverageUsesZeroToTwoScaleAndIgnoresCheckpointsWhenFinalGradeExists() {
        let store = AppStore(api: StubAPI())
        store.grades = [
            Grade(discipline: "Матанализ", controlType: "Контрольная точка", value: "0", points: "", date: "01.09.2026", teacher: ""),
            Grade(discipline: "Матанализ", controlType: "Контрольная точка", value: "1", points: "", date: "15.09.2026", teacher: ""),
            Grade(discipline: "Матанализ", controlType: "Экзамен", value: "2", points: "", date: "20.12.2026", teacher: ""),
            Grade(discipline: "Физика", controlType: "Контрольная точка", value: "1", points: "", date: "10.09.2026", teacher: ""),
        ]
        XCTAssertEqual(store.timoraGradeScale, .sibsutis)
        // Матанализ: экзамен есть → точки (0 и 1) в средний не входят, средний = 2.
        // Физика: экзамена нет → берётся точка, средний = 1. Общий средний = (2+1)/2 = 1.5.
        XCTAssertEqual(store.timoraAverageGrade, 1.5)
        let matan = store.timoraSubjects.first { $0.name == "Матанализ" }
        XCTAssertEqual(matan?.average, 2)
        XCTAssertEqual(matan?.count, 3, "история должна показывать все строки, включая точки")
    }

    /// Номер заявки ЭИОС — число; раньше id читался как UUID, и история справок была пустой.
    func testCertificateHistoryDecodesEiosNumbersAndStages() throws {
        let json = #"{"items":[{"id":"5512","text":"Результаты сессии","status":"Новая","created":"24.09.2026","amount":"2","stage":"submitted"},{"id":77,"text":"По месту требования","status":"Готова к выдаче","created":"20.09.2026"},{"id":"a1","text":"В органы соцзащиты","status":"Отклонена","created":""}]}"#
        struct Response: Decodable { let items: [CertificateRequest] }
        let items = try JSONDecoder().decode(Response.self, from: Data(json.utf8)).items
        XCTAssertEqual(items.map(\.id), ["5512", "77", "a1"])
        XCTAssertEqual(items.map(\.stage), [.submitted, .ready, .rejected])
        XCTAssertEqual(items[0].subtitle, "от 24.09.2026 · 2 экз.")
        XCTAssertEqual(CertificateStage.ready.step, 2)
    }

    func testAccountMovesFromUserDefaultsToKeychainAndIsDroppedAfterReinstall() throws {
        let suite = "timora.tests.account.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        Keychain.delete(account: AccountStorage.keychainAccount)
        AccountStorage.resetCache()
        defer { Keychain.delete(account: AccountStorage.keychainAccount); AccountStorage.resetCache() }

        var legacy = TimoraAccount(provider: .telegram, identity: "student_tg")
        legacy.firstName = "Иван"
        legacy.email = "ivan@example.com"
        defaults.set(try JSONEncoder().encode(legacy), forKey: AccountStorage.legacyDefaultsKey)

        XCTAssertEqual(AccountStorage.load(defaults: defaults), legacy)
        XCTAssertNil(defaults.data(forKey: AccountStorage.legacyDefaultsKey), "ПДн не должны остаться в UserDefaults")
        XCTAssertTrue(defaults.bool(forKey: AccountStorage.installMarkerKey))
        AccountStorage.resetCache()
        XCTAssertEqual(AccountStorage.load(defaults: defaults), legacy, "профиль читается из Keychain")

        // Приложение удалили и поставили заново: UserDefaults пуст, запись в Keychain устарела.
        let reinstall = "timora.tests.account.\(UUID().uuidString)"
        let fresh = try XCTUnwrap(UserDefaults(suiteName: reinstall))
        defer { fresh.removePersistentDomain(forName: reinstall) }
        AccountStorage.resetCache()
        XCTAssertNil(AccountStorage.load(defaults: fresh))

        AccountStorage.save(legacy, defaults: fresh)
        AccountStorage.save(nil, defaults: fresh)
        AccountStorage.resetCache()
        XCTAssertNil(AccountStorage.load(defaults: fresh), "выход стирает профиль")
    }

    func testSensitiveCachesUseCompleteFileProtection() {
        XCTAssertEqual(ProtectedFileCache.protection(for: ProtectedFileCache.Namespace.grades.rawValue), .complete)
        XCTAssertEqual(ProtectedFileCache.protection(for: ProtectedFileCache.Namespace.privateGrades.rawValue), .complete)
        XCTAssertEqual(ProtectedFileCache.protection(for: "sibsutis-credentials"), .complete)
        XCTAssertEqual(ProtectedFileCache.protection(for: "profile"), .complete)
        // Расписание читают виджет и фоновое обновление на заблокированном телефоне.
        XCTAssertEqual(ProtectedFileCache.protection(for: ProtectedFileCache.Namespace.lessons.rawValue),
                       .completeUntilFirstUserAuthentication)
    }

    func testGradeFilteringByPeriodAndAcademicYear() {
        let store = AppStore(api: StubAPI())
        store.grades = [
            Grade(discipline: "Матанализ", controlType: "Экзамен", value: "2", points: "", date: "20.12.2025", teacher: "", sourceTitle: "1 семестр 2025/2026"),
            Grade(discipline: "Физика", controlType: "Экзамен", value: "1", points: "", date: "20.12.2025", teacher: "", sourceTitle: "1 семестр 2025/2026"),
            Grade(discipline: "История", controlType: "Экзамен", value: "0", points: "", date: "20.06.2026", teacher: "", sourceTitle: "2 семестр 2025/2026"),
        ]
        XCTAssertEqual(store.timoraGradePeriods.count, 2)
        XCTAssertEqual(store.timoraGradeYears, ["2025/2026"])
        let firstSemester = store.timoraGradesSummary(period: "1 семестр 2025/2026")
        XCTAssertEqual(firstSemester.subjects.count, 2)
        XCTAssertEqual(firstSemester.average, 1.5)
        let year = store.timoraGradesSummary(year: "2025/2026")
        XCTAssertEqual(year.subjects.count, 3)
        XCTAssertEqual(year.average, 1.0)
        XCTAssertEqual(store.timoraAverageGrade, 1.0, "без фильтра — средний за всё время")
    }
}

private final class MockURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw URLError(.badServerResponse) }
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}

private actor ScheduleProbe {
    let delay: UInt64
    var calls: [String] = []
    var institutions: [String] = []
    var maximumActive = 0
    private var active = 0
    init(delay: UInt64) { self.delay = delay }
    func lessons(date: Date, group: String, institution: String) async -> [Lesson] {
        calls.append("\(institution)|\(group)|\(Calendar.current.startOfDay(for: date).timeIntervalSince1970)")
        institutions.append(institution)
        active += 1
        maximumActive = max(maximumActive, active)
        // Return even after cancellation to prove stale responses cannot update the screen.
        try? await Task.sleep(nanoseconds: delay)
        active -= 1
        return [Lesson(start: "09:00", end: "10:30", name: institution, type: "lecture", teachers: [], room: "101")]
    }
}

/// Заглушка API для тестов, которым нужен настоящий AppStore (без сети); используется и в MindTests.
final class StubAPI: AppAPI {
    var status: ServiceStatus?
    func serviceStatus() async -> ServiceStatus? { status }
    var adsState: AdsState?
    var adsSettingsError: Error?
    // События приходят из параллельных задач — пишем под замком.
    private let adEventsLock = NSLock()
    private var recordedAdEvents: [String] = []
    var adEvents: [String] { adEventsLock.withLock { recordedAdEvents } }
    func ads() async -> AdsState? { adsState }
    func setAdsOff(_ off: Bool) async throws -> AdsState {
        if let adsSettingsError { throw adsSettingsError }
        return AdsState(adsOff: off, banners: off ? [] : (adsState?.banners ?? []))
    }
    func adEvent(id: String, kind: String) async {
        adEventsLock.withLock { recordedAdEvents.append("\(kind):\(id)") }
    }
    var lessonHandler: ((Date, String, String) async -> [Lesson])?
    var groupHandler: ((String) async -> [StudyGroup])?
    var rangeHandler: (([Date]) async -> [Date: [Lesson]]?)?
    func lessonsRange(for days: [Date], group: String, institutionID: String) async throws -> [Date: [Lesson]]? {
        await rangeHandler?(days) ?? nil
    }
    func lessons(for day: Date, group: String, institutionID: String) async throws -> [Lesson] {
        await lessonHandler?(day, group, institutionID) ?? []
    }
    func groups(institutionID: String) async throws -> [StudyGroup] {
        await groupHandler?(institutionID) ?? []
    }

    func retakes(group: String) async throws -> [Retake] { [] }
    func institutions() async throws -> [AcademicInstitution] { AcademicInstitution.all }
    var authError: Error?
    var authResult = true
    var checkedCredentials: SibsutisCredentials?
    var teacherError: Error?
    func validateCredentials(_ credentials: SibsutisCredentials) async throws -> Bool {
        checkedCredentials = credentials
        if let authError { throw authError }
        return authResult
    }
    func groups() async throws -> [StudyGroup] { [] }
    func lessons(for day: Date, group: String) async throws -> [Lesson] { [] }
    func teacherWeek(for teacherQuery: String, weekOf date: Date) async throws -> [ScheduleDay] {
        if let teacherError { throw teacherError }
        return []
    }
    func teachers() async throws -> [Teacher] { [] }
    func exams(group: String) async throws -> [Exam] { [] }
    func grades(credentials: SibsutisCredentials) async throws -> [Grade] { [] }
    func privateGrades(sheets: [PrivateGradeSheet]) async throws -> [Grade] { [] }
    func backendPrivateGrades(fullName: String, url: String) async -> [Grade] { [] }
    func certificates(credentials: SibsutisCredentials, force: Bool) async throws -> [CertificateRequest] { [] }
    func certificateTypes() async throws -> [CertificateType] { [] }
    func createCertificate(type: String, amount: Int, credentials: SibsutisCredentials) async throws -> [CertificateRequest] { [] }
    func reportError(text: String) async throws {}
}

private final class DeletionAuthStub: AuthService {
    var currentAccount: TimoraAccount? = TimoraAccount(provider: .guest, identity: "test")
    var signOutCount = 0
    func signIn(provider: AuthProvider, identity: String, email: String?, suggestedName: String?) async throws -> TimoraAccount {
        currentAccount!
    }
    func updateProfile(firstName: String, lastName: String, email: String?) throws -> TimoraAccount {
        currentAccount!
    }
    func signOut() { signOutCount += 1; currentAccount = nil }
}

private final class DeletionSyncStub: AccountSyncService {
    var failure: Error?
    var paused = false
    var calls = 0
    var pending: CheckedContinuation<Void, Never>?
    func sync(identity: AccountIdentity, profile: AccountProfileUpdate) async throws -> RemoteProfile {
        throw AccountSyncError.badResponse
    }
    func fetch(identity: AccountIdentity) async throws -> RemoteProfile? { nil }
    func forget(identity: AccountIdentity) async throws {
        calls += 1
        if let failure { throw failure }
        if paused { await withCheckedContinuation { pending = $0 } }
    }
}

private final class GuestOnlyAuth: AuthService {
    var currentAccount: TimoraAccount?

    init(provider: AuthProvider = .guest, identity: String = "device-1") {
        currentAccount = TimoraAccount(provider: provider, identity: identity)
    }

    func signIn(provider: AuthProvider, identity: String, email: String?, suggestedName: String?) async throws -> TimoraAccount {
        let account = TimoraAccount(provider: provider, identity: identity)
        currentAccount = account
        return account
    }
    func updateProfile(firstName: String, lastName: String, email: String?) throws -> TimoraAccount {
        guard firstName.count >= 2, let account = currentAccount else { throw AuthError.emptyName }
        return account
    }
    func signOut() { currentAccount = nil }
}

private final class RemoteProfileStub: AccountSyncService {
    let remote = RemoteProfile(id: "p-1", firstName: "", lastName: "", email: "", group: "", eiosLogin: "",
                               hasEiosPassword: false, telegramId: nil, telegramUsername: "", vkId: nil, appleId: "",
                               hasAvatar: false)
    func sync(identity: AccountIdentity, profile: AccountProfileUpdate) async throws -> RemoteProfile { remote }
    func fetch(identity: AccountIdentity) async throws -> RemoteProfile? { remote }
    func forget(identity: AccountIdentity) async throws {}
}

/// Сервер после переустановки приложения: устройство с новым идентификатором он не знает, поэтому
/// профиль по логину ЭИОС не отдаёт, пока логин не пришёл в профиле этого устройства.
private final class RefusingProfileStub: AccountSyncService {
    var available = false
    var failure: Error?
    var logins: [String] = []
    let remote = RemoteProfile(id: "p-eios", firstName: "Иван", lastName: "", email: "", group: "ИП-514",
                               eiosLogin: "student@sibsutis.ru", hasEiosPassword: true, telegramId: nil,
                               telegramUsername: "", vkId: nil, appleId: "", hasAvatar: false)

    func sync(identity: AccountIdentity, profile: AccountProfileUpdate) async throws -> RemoteProfile {
        logins.append(identity.eiosLogin)
        guard available else { throw URLError(.notConnectedToInternet) }
        return remote
    }

    func fetch(identity: AccountIdentity) async throws -> RemoteProfile? {
        if let failure { throw failure }
        guard logins.contains(identity.eiosLogin) else { throw AccountSyncError.server(403) }
        return remote
    }

    func forget(identity: AccountIdentity) async throws {}
}

private final class ProfileUploadStub: AccountSyncService {
    var available = false
    var updates: [AccountProfileUpdate] = []
    var logins: [String] = []

    func sync(identity: AccountIdentity, profile: AccountProfileUpdate) async throws -> RemoteProfile {
        updates.append(profile)
        logins.append(identity.eiosLogin)
        guard available else { throw URLError(.notConnectedToInternet) }
        return RemoteProfileStub().remote
    }

    func fetch(identity: AccountIdentity) async throws -> RemoteProfile? { nil }
    func forget(identity: AccountIdentity) async throws {}
}

extension TimoraRegressionTests {
    func testScheduleDoesNotInventWindowsInsideOverlappingClasses() {
        let long = Lesson(start: "09:00", end: "12:00", name: "Физика", type: "", teachers: [], room: "")
        let short = Lesson(start: "10:00", end: "10:20", name: "Практика", type: "", teachers: [], room: "")
        let overlap = Lesson(start: "11:30", end: "12:30", name: "Лекция", type: "", teachers: [], room: "")
        let malformed = Lesson(start: "13:00", end: "09:00", name: "Ошибка источника", type: "", teachers: [], room: "")
        XCTAssertTrue(ScheduleWindows.between([long, short, overlap, malformed]).isEmpty)
    }

    func testScheduleGapHasOnlyOnePrecedingLesson() {
        let one = Lesson(start: "08:00", end: "10:00", name: "Одна", type: "", teachers: [], room: "")
        let two = Lesson(start: "09:00", end: "10:00", name: "Другая", type: "", teachers: [], room: "")
        let later = Lesson(start: "11:30", end: "13:00", name: "Следующая", type: "", teachers: [], room: "")
        let lessons = [one, two, later]
        XCTAssertNil(ScheduleWindows.window(after: one, in: lessons))
        XCTAssertEqual(ScheduleWindows.window(after: two, in: lessons)?.minutes, 90)
    }

    func testCalendarExportUsesCampusTimeZoneAndScope() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Novosibirsk"))
        let iso = ISO8601DateFormatter()
        let day = try XCTUnwrap(iso.date(from: "2026-12-17T02:00:00Z"))
        XCTAssertEqual(CalendarExporter.lessonDate(on: day, time: "10:00", timeZone: zone),
                       iso.date(from: "2026-12-17T03:00:00Z"))
        XCTAssertNil(CalendarExporter.lessonDate(on: day, time: "27:00", timeZone: zone))
        XCTAssertNotEqual(CalendarSync.key(for: day, institution: "a", group: "101", timeZone: zone),
                          CalendarSync.key(for: day, institution: "b", group: "101", timeZone: zone))
    }

    func testReminderTriggerCarriesTheCampusTimeZone() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Novosibirsk"))
        let components = LessonNotifications.triggerComponents(for: Date(timeIntervalSince1970: 0), calendar: calendar)
        XCTAssertEqual(components.timeZone, calendar.timeZone)
        XCTAssertEqual(components.hour, 7)
    }

    func testCertificateConfirmationRequiresANewIDOfTheRequestedType() {
        let previous = CertificateRequest(id: "old", text: "По месту требования", status: "", created: "",
                                          amount: "1", updated: "", stage: "submitted")
        let created = CertificateRequest(id: "new", text: "По месту требования", status: "", created: "",
                                         amount: "1", updated: "", stage: "submitted")
        XCTAssertNil(AppStore.newCertificate(in: [previous], previousIDs: ["old"], type: previous.text))
        XCTAssertNil(AppStore.newCertificate(in: [created], previousIDs: ["old"], type: "Военкомат"))
        XCTAssertEqual(AppStore.newCertificate(in: [previous, created], previousIDs: ["old"], type: created.text)?.id, "new")
    }

    func testTimeoutReturnsBeforeAnOperationThatIgnoresCancellation() async {
        let finished = expectation(description: "callback completed")
        var callbackRan = false
        let value = await withTimeout(seconds: 0.015) {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    callbackRan = true
                    continuation.resume()
                    finished.fulfill()
                }
            }
            return 42
        }
        XCTAssertNil(value)
        XCTAssertFalse(callbackRan)
        await fulfillment(of: [finished], timeout: 1)
    }

    func testBadLegacyCacheIsRetainedForRecovery() {
        let key = "test.legacy.bad." + UUID().uuidString
        let defaults = UserDefaults.standard
        let original = Data("{ malformed".utf8)
        defaults.set(original, forKey: key)
        defer { defaults.removeObject(forKey: key) }
        ProtectedFileCache.migrateUserDefaultsCodable(legacyKey: key, namespace: "test-migration", key: key, as: [String].self)
        XCTAssertEqual(defaults.data(forKey: key), original)
    }
}

extension TimoraRegressionTests {
    func testNextTargetsIncludeTwoLessonsOnTheSameDay() async {
        let api = StubAPI()
        let first = Lesson(start: "09:00", end: "10:30", name: "Физика", type: "лекция", teachers: [], room: "")
        let second = Lesson(start: "11:00", end: "12:30", name: first.name, type: first.type, teachers: [], room: "")
        api.rangeHandler = { dates in dates.first.map { [$0: [second, first]] } }
        let notes = NotesStore(api: api)
        let targets = await notes.nextTargets(after: first, on: "2026-12-17", institution: "test", group: "101")
        XCTAssertEqual(targets.map(\.start), ["09:00", "11:00"])
        XCTAssertEqual(Set(targets.map(\.date)).count, 1)
    }

    func testFavoriteLessonSurvivesSeparatelyInTwoInstitutions() {
        let id = "favorite-test-" + UUID().uuidString
        defer {
            for institution in ["a", "b"] {
                UserDefaults.standard.removeObject(forKey: FavoriteLesson.scopeKey(institution: institution, group: id))
            }
        }
        let lesson = Lesson(start: "10:00", end: "12:00", name: "Физика", type: "лекция", teachers: [], room: "")
        FavoriteLesson.save([FavoriteLesson(lesson)], institution: "a", group: id)
        XCTAssertEqual(FavoriteLesson.load(institution: "a", group: id).count, 1)
        XCTAssertTrue(FavoriteLesson.load(institution: "b", group: id).isEmpty)
    }
}
