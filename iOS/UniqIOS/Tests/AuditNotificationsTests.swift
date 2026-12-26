import UserNotifications
import XCTest
@testable import UniqIOS

/// Регрессии аудита 17.12: напоминания о парах, пересдачах и пуши (IOS-077 … IOS-084).
@MainActor
final class AuditNotificationsTests: XCTestCase {
    private let campusZone = TimeZone(identifier: "Asia/Novosibirsk")!
    private var savedZoneIdentifier: String?

    override func setUp() async throws {
        // Пояс вуза берётся из NSTimeZone.default — закрепляем Новосибирск на время теста.
        savedZoneIdentifier = NSTimeZone.default.identifier
        NSTimeZone.default = campusZone
        SessionToken.clear()
    }

    override func tearDown() async throws {
        if let savedZoneIdentifier, let zone = TimeZone(identifier: savedZoneIdentifier) {
            NSTimeZone.default = zone
        }
        SessionToken.clear()
        PushStubProtocol.reset()
    }

    // MARK: Заглушки

    /// Предельный срок ожидания событий заглушек («запрос дошёл», «add начался») в тестах класса:
    /// событие, которое не наступило, даёт явный упавший ассерт, а не вечное зависание всего прогона.
    /// Сами ворота — защёлки и открываются в defer теста, поэтому ожидание на них не может застрять.
    private static let waitTimeout: TimeInterval = 10

    /// Защёлка ворот: держит продолжения, пока её не откроют. Открывается один раз и навсегда — кто дошёл
    /// до уже открытых ворот, проходит сразу, поэтому освобождение не теряется, в каком бы порядке ни
    /// дошли задачи. Состояние живёт только на главном актёре — как и у кода, который в ворота встаёт.
    @MainActor
    private final class Gate {
        private var opened = false
        private var held: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            guard !opened else { return }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                // Проверка и регистрация — одним синхронным куском: «уже открыто» и «встал в очередь» не разнесены.
                if opened { continuation.resume() } else { held.append(continuation) }
            }
        }

        func open() {
            opened = true
            let released = held
            held = []
            released.forEach { $0.resume() }
        }
    }

    /// Центр уведомлений под контролем теста: записывает каждое добавление, умеет отказывать в разрешении,
    /// ронять add и придержать его в полёте. Пометка главным актёром стоит явно (вложенный тип её не
    /// наследует): иначе состояние центра читают и тест, и фоновый исполнитель, и «запрос дошёл» /
    /// «ворота заняты» перестают быть упорядоченными.
    @MainActor
    private final class FakeNotificationCenter: NotificationScheduling {
        private(set) var addedIdentifiers: [String] = []             // всё, что центр принял
        private(set) var requests: [UNNotificationRequest] = []      // стоят сейчас
        private(set) var removedIdentifiers: [String] = []
        private(set) var authorizationOptions: [UNAuthorizationOptions] = []
        var authorizationGranted = true
        var addError: Error?
        var holdAdds = false
        private let addGate = Gate()
        private var addStarted = 0
        private var addExpectations: [XCTestExpectation] = []

        func pendingRequests() async -> [UNNotificationRequest] { requests }

        func add(_ request: UNNotificationRequest) async throws {
            addStarted += 1
            let reached = addExpectations
            addExpectations = []
            reached.forEach { $0.fulfill() }
            if holdAdds { await addGate.wait() }
            if let addError { throw addError }
            addedIdentifiers.append(request.identifier)
            requests.append(request)
        }

        /// Ожидание «планировщик дошёл до add» — тест ждёт его с таймаутом waitTimeout.
        func addStartedExpectation() -> XCTestExpectation {
            let expectation = XCTestExpectation(description: "планировщик дошёл до add")
            if addStarted > 0 { expectation.fulfill() }
            addExpectations.append(expectation)
            return expectation
        }

        /// Отпускает придержанный add. Безвредно звать повторно и до того, как add дошёл до ворот.
        func releaseAdds() {
            holdAdds = false
            addGate.open()
        }

        func removePendingRequests(withIdentifiers identifiers: [String]) async {
            removedIdentifiers += identifiers
            requests.removeAll { identifiers.contains($0.identifier) }
        }

        func authorizationStatus() async -> UNAuthorizationStatus { authorizationGranted ? .authorized : .denied }

        func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
            authorizationOptions.append(options)
            return authorizationGranted
        }
    }

    /// Клиент пересдач под контролем теста: ответы решает handler (по пути и телу), первый
    /// subscriptions-запрос можно придержать в воротах. Главный актёр — как у хранилища, которое его зовёт.
    @MainActor
    private final class StubRetakesClient: RetakesServing {
        var handler: ((String, [String: Any]) async throws -> Data)?
        private(set) var requests: [(path: String, body: [String: Any])] = []
        var holdSubscriptions = false
        private let subscriptionsGate = Gate()
        private var heldCount = 0
        private var heldExpectations: [XCTestExpectation] = []

        func post<T: Decodable>(_ path: String, _ body: [String: Any], timeout: TimeInterval, prefix: String) async throws -> T {
            requests.append((path, body))
            if path == "retakes/subscriptions", holdSubscriptions {
                holdSubscriptions = false      // придерживаем только первый запрос
                heldCount += 1
                let reached = heldExpectations
                heldExpectations = []
                reached.forEach { $0.fulfill() }
                await subscriptionsGate.wait()
            }
            guard let handler else { throw URLError(.unsupportedURL) }
            let data = try await handler(path, body)
            return try JSONDecoder().decode(T.self, from: data)
        }

        /// Ожидание «subscriptions-запрос дошёл до ворот» — тест ждёт его с таймаутом waitTimeout.
        func subscriptionsHeldExpectation() -> XCTestExpectation {
            let expectation = XCTestExpectation(description: "запрос подписок дошёл до ворот")
            if heldCount > 0 { expectation.fulfill() }
            heldExpectations.append(expectation)
            return expectation
        }

        /// Отпускает придержанный запрос. Безвредно звать повторно и до того, как запрос дошёл до ворот.
        func releaseSubscriptions() {
            holdSubscriptions = false
            subscriptionsGate.open()
        }
    }

    /// URLProtocol-заглушка для PushManager: отвечает на session/start, /health, push/register,
    /// push/unregister. Регистрацию можно придержать в воротах, статусы ответов — переключать.
    /// URLProtocol зовёт заглушку со своей очереди, поэтому состояние — под замком, а не на актёре.
    private final class PushStubProtocol: URLProtocol {
        static let lock = NSLock()
        static var registerStatus = 200
        static var unregisterStatus = 200
        static var holdRegister = false
        static var registerRequests: [URLRequest] = []
        static var unregisterRequests: [URLRequest] = []
        static var sessionRequests: [URLRequest] = []
        static var watchers: [(path: String, count: Int, expectation: XCTestExpectation)] = []
        static var registerGate: CheckedContinuation<Void, Never>?

        static func reset() {
            lock.lock()
            registerStatus = 200
            unregisterStatus = 200
            holdRegister = false
            registerRequests = []
            unregisterRequests = []
            sessionRequests = []
            watchers = []
            let gate = registerGate
            registerGate = nil
            lock.unlock()
            gate?.resume()
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            Task { await Self.serve(request: request, target: self) }
        }

        override func stopLoading() {}

        private static func countLocked(path: String) -> Int {
            switch path {
            case "/api/push/register": return registerRequests.count
            case "/api/push/unregister": return unregisterRequests.count
            case "/api/session/start": return sessionRequests.count
            default: return 0
            }
        }

        /// Ожидание нужного числа запросов по пути — тест ждёт его с таймаутом waitTimeout.
        /// Наблюдатель встаёт под тем же замком, что и учёт запросов, поэтому событие не теряется.
        static func requestsExpectation(path: String, count: Int = 1) -> XCTestExpectation {
            let expectation = XCTestExpectation(description: "запросов «\(path)» дошло до заглушки: \(count)")
            lock.lock()
            defer { lock.unlock() }
            if countLocked(path: path) >= count { expectation.fulfill() } else {
                watchers.append((path, count, expectation))
            }
            return expectation
        }

        /// Фиксирует запрос и, если он должен ждать, встаёт в ворота одним куском под замком —
        /// между «запрос зафиксирован» и «ворота заняты» нет окна.
        private static func serve(request: URLRequest, target: URLProtocol) async {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                var reached: [XCTestExpectation] = []
                lock.lock()
                switch request.url?.path {
                case "/api/push/register": registerRequests.append(request)
                case "/api/push/unregister": unregisterRequests.append(request)
                case "/api/session/start": sessionRequests.append(request)
                default: break
                }
                watchers = watchers.filter { watcher in
                    guard watcher.path == request.url?.path, countLocked(path: watcher.path) >= watcher.count else { return true }
                    reached.append(watcher.expectation)
                    return false
                }
                var releaseGate: CheckedContinuation<Void, Never>?
                if request.url?.path == "/api/push/register", holdRegister {
                    if let waiting = registerGate {
                        registerGate = nil
                        releaseGate = waiting
                        c.resume()               // ворота уже разжаты — ждём зря
                    } else {
                        registerGate = c         // встаём в ворота вместе с фиксацией запроса
                    }
                } else {
                    c.resume()
                }
                lock.unlock()
                reached.forEach { $0.fulfill() }
                releaseGate?.resume()
            }
            lock.lock()
            let status: Int
            let data: Data
            switch request.url?.path {
            case "/api/push/register": status = registerStatus; data = Data(#"{"ok":true}"#.utf8)
            case "/api/push/unregister": status = unregisterStatus; data = Data(#"{"ok":true}"#.utf8)
            case "/api/session/start": status = 200; data = Data(#"{"token":"audit-notifications-stub"}"#.utf8)
            case "/health": status = 200; data = Data(#"{"ok":true,"service":"native-api"}"#.utf8)
            default: status = 404; data = Data()
            }
            lock.unlock()
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            target.client?.urlProtocol(target, didReceive: response, cacheStoragePolicy: .notAllowed)
            target.client?.urlProtocol(target, didLoad: data)
            target.client?.urlProtocolDidFinishLoading(target)
        }

        static func releaseRegisterGate() {
            lock.lock()
            holdRegister = false
            let gate = registerGate
            registerGate = nil
            lock.unlock()
            gate?.resume()
        }

        static func requests(path: String) -> [URLRequest] {
            lock.lock()
            defer { lock.unlock() }
            switch path {
            case "/api/push/register": return registerRequests
            case "/api/push/unregister": return unregisterRequests
            case "/api/session/start": return sessionRequests
            default: return []
            }
        }
    }

    private func makeStubSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PushStubProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func makeRetake() -> Retake {
        Retake(discipline: "Физика", teacher: "Преподаватель П. П.", date: "20.05", room: "а.301",
               department: "каф. физики", semester: "2", key: "retake-key-1", day: "2030-05-20", time: "10:00")
    }

    // MARK: IOS-078 — параллельные занятия заменяют напоминания друг друга

    /// Две пары с одинаковым началом и названием, но разными аудиториями (подгруппы — так же),
    /// должны получить разные идентификаторы: раньше id строился по старту и имени — второе
    /// add затирало первое, и напоминание о второй паре не приходило вовсе.
    func testParallelLessonsGetDistinctReminderIdentifiers() async throws {
        let auditorium = Lesson(start: "10:00", end: "11:30", name: "Физика", type: "лекция", teachers: [], room: "а.422")
        let lab = Lesson(start: "10:00", end: "11:30", name: "Физика", type: "лекция", teachers: [], room: "а.102")
        let center = FakeNotificationCenter()

        await LessonNotifications.reschedule(today: [], tomorrow: [auditorium, lab], leadMinutes: 10, enabled: true, center: center)

        let identifiers = center.requests.map(\.identifier)
        XCTAssertEqual(identifiers.count, 2, "обе пары должны получить своё напоминание")
        XCTAssertEqual(Set(identifiers).count, 2, "параллельные пары не должны заменять напоминания друг друга")
        // Триггеры несут пояс вуза и время «пара − 10 минут».
        for request in center.requests {
            let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
            XCTAssertEqual(trigger.dateComponents.timeZone, campusZone)
            XCTAssertEqual(trigger.dateComponents.hour, 9)
            XCTAssertEqual(trigger.dateComponents.minute, 50)
        }
    }

    // MARK: IOS-079 — устаревшее перепланирование переживает отключение

    /// «Выключили» (или вышли из аккаунта) в тот момент, когда старое перепланирование ещё ждёт
    /// ответа центра: добавленное прямо перед этим напоминание должно быть снято, а новых после
    /// устаревания быть не должно. Раньше ответ add просто доживал в центре.
    func testTurningRemindersOffRemovesAnInFlightScheduling() async throws {
        let lesson = Lesson(start: "10:00", end: "11:30", name: "Физика", type: "лекция", teachers: [], room: "а.422")

        // Сценарий 1: выключение в середине планирования.
        let center = FakeNotificationCenter()
        center.holdAdds = true
        defer { center.releaseAdds() }                 // ворота открываются при любом исходе теста
        let reachedAdd = center.addStartedExpectation()
        let planning = Task { await LessonNotifications.reschedule(today: [], tomorrow: [lesson], leadMinutes: 10, enabled: true, center: center) }
        await fulfillment(of: [reachedAdd], timeout: Self.waitTimeout)
        await LessonNotifications.reschedule(today: [], tomorrow: [], leadMinutes: 10, enabled: false, center: center)
        center.releaseAdds()
        await planning.value
        XCTAssertEqual(center.addedIdentifiers.count, 1, "само добавление до устаревания состоялось")
        let staleIdentifier = try XCTUnwrap(center.addedIdentifiers.first, "само добавление до устаревания состоялось")
        XCTAssertTrue(center.removedIdentifiers.contains(staleIdentifier),
                      "добавленное перед устареванием напоминание должно быть снято")
        let stillPending = await center.pendingRequests()
        XCTAssertTrue(stillPending.isEmpty, "после «выключено» напоминаний быть не должно")

        // Сценарий 2: то же при выходе из аккаунта (clear поднимает generation так же).
        let exitCenter = FakeNotificationCenter()
        exitCenter.holdAdds = true
        defer { exitCenter.releaseAdds() }
        let exitReachedAdd = exitCenter.addStartedExpectation()
        let exiting = Task { await LessonNotifications.reschedule(today: [], tomorrow: [lesson], leadMinutes: 10, enabled: true, center: exitCenter) }
        await fulfillment(of: [exitReachedAdd], timeout: Self.waitTimeout)
        await LessonNotifications.clear(center: exitCenter)
        exitCenter.releaseAdds()
        await exiting.value
        let exitPending = await exitCenter.pendingRequests()
        XCTAssertTrue(exitPending.isEmpty, "после clear() напоминание выживать не должно")
        XCTAssertEqual(exitCenter.removedIdentifiers, exitCenter.addedIdentifiers,
                       "сняться должен именно зависший в полёте запрос")
    }

    // MARK: IOS-080 — подтверждение обещает напоминания при запрете iOS

    /// iOS запретил уведомления — экран подтверждения не должен обещать «напоминания включены»:
    /// текст обязан честно говорить, что локально ничего не запланировано.
    func testConfirmationDoesNotPromiseRemindersWhenIOSDeniesPermission() async {
        let client = StubRetakesClient()
        client.handler = { path, _ in
            switch path {
            case "retakes/subscriptions": return Data(#"{"keys":[]}"#.utf8)
            default: return Data(#"{"ok":true}"#.utf8)
            }
        }
        let center = FakeNotificationCenter()
        center.authorizationGranted = false
        let store = RetakeReminders(client: client, center: center)

        let text = await store.toggle(makeRetake(), group: "ГР-101")

        XCTAssertEqual(text, "Подписка в боте сохранена. Уведомления в приложении не запланированы.", text)
        XCTAssertTrue(center.requests.isEmpty, "при запрете iOS планировать нечего")
    }

    /// Центр уведомлений отверг add — обещать «напоминания включены» тоже нельзя.
    func testConfirmationDoesNotPromiseRemindersWhenAddingFails() async {
        let client = StubRetakesClient()
        client.handler = { path, _ in
            switch path {
            case "retakes/subscriptions": return Data(#"{"keys":[]}"#.utf8)
            default: return Data(#"{"ok":true}"#.utf8)
            }
        }
        let center = FakeNotificationCenter()
        center.addError = URLError(.badServerResponse)
        let store = RetakeReminders(client: client, center: center)

        let text = await store.toggle(makeRetake(), group: "ГР-101")

        XCTAssertEqual(text, "Подписка в боте сохранена. Уведомления в приложении не запланированы.", text)
        XCTAssertTrue(center.requests.isEmpty, "неудавшееся планирование не должно попадать в центр")
    }

    /// Дано разрешение и add прошёл — тогда обещание честное, и оба напоминания (накануне в 18:00
    /// и за 2 часа) стоят в поясе вуза.
    func testConfirmationPromisesRemindersOnlyWhenTheyWereActuallyScheduled() async throws {
        let client = StubRetakesClient()
        client.handler = { path, _ in
            switch path {
            case "retakes/subscriptions": return Data(#"{"keys":[]}"#.utf8)
            default: return Data(#"{"ok":true}"#.utf8)
            }
        }
        let center = FakeNotificationCenter()
        let store = RetakeReminders(client: client, center: center)

        let text = await store.toggle(makeRetake(), group: "ГР-101")

        XCTAssertEqual(text, "Напоминания включены в приложении и в боте", text)
        let identifiers = Set(center.requests.map(\.identifier))
        XCTAssertEqual(identifiers, ["retake-retake-key-1-eve", "retake-retake-key-1-soon"])
        for request in center.requests {
            let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
            XCTAssertEqual(trigger.dateComponents.timeZone, campusZone)
            XCTAssertEqual(trigger.dateComponents.minute, 0)
        }
        let eve = try XCTUnwrap(center.requests.first { $0.identifier.hasSuffix("-eve") })
        XCTAssertEqual((eve.trigger as? UNCalendarNotificationTrigger)?.dateComponents.hour, 18, "накануне в 18:00")
        let soon = try XCTUnwrap(center.requests.first { $0.identifier.hasSuffix("-soon") })
        XCTAssertEqual((soon.trigger as? UNCalendarNotificationTrigger)?.dateComponents.hour, 8, "за 2 часа до 10:00")
    }

    // MARK: IOS-082 — медленный ответ по старой группе заменяет подписки новой

    /// Ответ сервера по старой группе приходит позже мгновенного ответа по новой — он должен быть
    /// отброшен: keys остаются новыми. Раньше порядок завершения решал всё, и старый ответ затирал новый.
    func testSlowAnswerForTheOldGroupDoesNotReplaceTheNewGroupSubscriptions() async throws {
        let client = StubRetakesClient()
        client.handler = { path, body in
            guard path == "retakes/subscriptions" else { return Data(#"{"ok":true}"#.utf8) }
            if body["group"] as? String == "СТАРАЯ-ГР" { return Data(#"{"keys":["key-old"]}"#.utf8) }
            return Data(#"{"keys":["key-new"]}"#.utf8)
        }
        client.holdSubscriptions = true
        defer { client.releaseSubscriptions() }            // ворота открываются при любом исходе теста
        let held = client.subscriptionsHeldExpectation()
        let store = RetakeReminders(client: client, center: FakeNotificationCenter())

        let oldLoad = Task { await store.load(group: "СТАРАЯ-ГР") }
        await fulfillment(of: [held], timeout: Self.waitTimeout)   // старый запрос стоит в воротах
        await store.load(group: "НОВАЯ-ГР")                // мгновенный ответ по новой группе
        client.releaseSubscriptions()                      // старый ответ догоняет последним
        await oldLoad.value

        XCTAssertEqual(store.keys, ["key-new"], "поздний ответ по старой группе не должен заменять подписки новой")
        let retake = Retake(discipline: "Физика", teacher: "П. П.", date: "20.05", room: "а.301",
                            department: "каф", semester: "2", key: "key-new")
        XCTAssertTrue(store.isOn(retake), "напоминание новой группы должно остаться включённым")
    }

    // MARK: IOS-083 — позднее подтверждение сохраняет устаревшую регистрацию

    /// Ответ на регистрацию за старое состояние (группа до выхода) приходит после unregister —
    /// сохранять его нельзя: сервер считал бы устройство в старой группе вместо честной отписки.
    func testLateRegisterAnswerForTheOldStateDoesNotStoreTheRegistration() async throws {
        let suiteName = "audit-push-083-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("ИНСТИТУТ-1", forKey: "student.institution")
        defaults.set("ГРУППА-1", forKey: "student.group")

        PushStubProtocol.holdRegister = true
        defer { PushStubProtocol.releaseRegisterGate() }  // ворота открываются при любом исходе теста
        let registerSent = PushStubProtocol.requestsExpectation(path: "/api/push/register")
        let manager = PushManager(session: makeStubSession(), defaults: defaults)

        // Регистрация ушла на сервер и зависла в воротах — ответ ещё не пришёл.
        manager.didRegister(deviceToken: Data("device-token-083".utf8))
        await fulfillment(of: [registerSent], timeout: Self.waitTimeout)
        let sentBody = String(decoding: PushStubProtocol.requests(path: "/api/push/register")[0].stubBody, as: UTF8.self)
        XCTAssertTrue(sentBody.contains("ГРУППА-1"), sentBody)

        // Пока ответ в пути, студент вышел из аккаунта: регистрация устарела.
        let signingOut = Task { await manager.unregister() }
        var pendingSeen = false
        for _ in 0..<2000 {
            if defaults.string(forKey: "push.pending-unregister") != nil { pendingSeen = true; break }
            await Task.yield()
        }
        XCTAssertTrue(pendingSeen, "unregister обязан сперва зафиксировать отложенную отписку")

        // Поздний ответ по старому состоянию — сохранить его нельзя.
        PushStubProtocol.releaseRegisterGate()
        await signingOut.value
        // На исправленном коде ответ обработан строго до возврата unregister (пост-проверка → отписка);
        // на устаревшем коде даём позднему ответу шанс доехать, прежде чем судить о сохранённом.
        for _ in 0..<2000 {
            if defaults.string(forKey: "push.registered.signature") != nil { break }
            await Task.yield()
        }

        XCTAssertNil(defaults.string(forKey: "push.registered.signature"),
                     "поздний ответ по старому состоянию не должен сохраняться")
        XCTAssertNil(defaults.string(forKey: "push.pending-unregister"), "отписка должна долететь до сервера")
        XCTAssertEqual(PushStubProtocol.requests(path: "/api/push/register").count, 1,
                       "после выхода новых регистраций быть не должно")
    }

    // MARK: IOS-084 — отказ снять пуш-регистрацию незаметен

    /// Сервер не принял отписку (500): токен должен остаться в «отложенной отписке» и долететь при
    /// следующем sync. Раньше одиночная отправка без проверки ответа теряла отписку молча.
    func testFailedUnregistrationIsKeptForRetryAndFlushedOnTheNextSync() async {
        let suiteName = "audit-push-084-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        PushStubProtocol.unregisterStatus = 500
        let manager = PushManager(session: makeStubSession(), defaults: defaults)

        // Сначала обычная регистрация проходит: подпись сохранена.
        manager.didRegister(deviceToken: Data("device-token-084".utf8))
        await manager.syncRegistration()   // ждёт завершения авто-регистрации, затем лишь проверяет дедуп
        XCTAssertNotNil(defaults.string(forKey: "push.registered.signature"), "предусловие: регистрация сохранена")

        // Отписка не принята сервером — забыть её нельзя.
        await manager.unregister()
        XCTAssertEqual(defaults.string(forKey: "push.pending-unregister"), manager.deviceToken,
                       "неудачную отписку нужно хранить для повторной попытки")
        XCTAssertNil(defaults.string(forKey: "push.registered.signature"),
                     "пока отписка не долетела, регистрация числиться не должна")

        // Следующий sync долетает: ключ снят, устройство снова зарегистрировано.
        PushStubProtocol.unregisterStatus = 200
        await manager.syncRegistration()
        XCTAssertNil(defaults.string(forKey: "push.pending-unregister"), "отложенная отписка должна выполниться")
        XCTAssertNotNil(defaults.string(forKey: "push.registered.signature"), "устройство снова зарегистрировано")
        XCTAssertEqual(PushStubProtocol.requests(path: "/api/push/register").count, 2)
    }

    func testNewPushTokenRegistersWhenTheOldTokenCannotBeUnregistered() async throws {
        let suiteName = "audit-push-token-replaced-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("aabb", forKey: "push.pending-unregister")
        PushStubProtocol.unregisterStatus = 403
        let manager = PushManager(session: makeStubSession(), defaults: defaults)

        manager.didRegister(deviceToken: Data([0xcc, 0xdd]))
        await manager.syncRegistration()

        XCTAssertNil(defaults.string(forKey: "push.pending-unregister"))
        XCTAssertNotNil(defaults.string(forKey: "push.registered.signature"))
        XCTAssertEqual(PushStubProtocol.requests(path: "/api/push/register").count, 1)
    }
}

private extension URLRequest {
    /// URLSession отдаёт в URLProtocol тело иногда потоком — читаем оба варианта.
    var stubBody: Data {
        if let httpBody { return httpBody }
        guard let stream = httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        let bufferSize = 16 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        var data = Data()
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

/// GRADE-PUSH-03: переключатели «Оценки в Telegram/VK» (gradeNotify) и «Пуш об оценках» (gradePush),
/// значения этих настроек из аккаунта и маршрут тапа по пушу об оценке.
@MainActor
final class GradePushSettingsTests: XCTestCase {
    private let defaultsKeys = ["timora.gradeNotify", "timora.gradePush",
                                "timora.sync.at.gradeNotify", "timora.sync.at.gradePush"]

    override func setUp() async throws {
        SessionToken.clear()
        for key in defaultsKeys { UserDefaults.standard.removeObject(forKey: key) }
        GradeSyncStubProtocol.reset()
    }

    override func tearDown() async throws {
        SessionToken.clear()
        for key in defaultsKeys { UserDefaults.standard.removeObject(forKey: key) }
        GradeSyncStubProtocol.reset()
        ProfileSync.client = .shared
    }

    /// URLProtocol, запоминающий тело sync/settings: сеть не трогаем, «сервер» всегда принимает.
    private final class GradeSyncStubProtocol: URLProtocol {
        static let lock = NSLock()
        static var bodies: [[String: Any]] = []

        static func reset() {
            lock.lock(); bodies = []; lock.unlock()
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            var recorded: [String: Any] = [:]
            if let object = try? JSONSerialization.jsonObject(with: request.stubBody) as? [String: Any] {
                recorded = object
            }
            Self.lock.lock(); Self.bodies.append(recorded); Self.lock.unlock()
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"settings":{}}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}

        static func changes() -> [[String: Bool]] {
            lock.lock(); defer { lock.unlock() }
            return bodies.compactMap { $0["changes"] as? [String: Bool] }
        }

        /// Ждёт, пока не придёт нужное число запросов («отправка идёт в фоновой задаче»).
        static func waitChanges(_ count: Int, timeout: TimeInterval = 5) async -> [[String: Bool]] {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                let found = changes()
                if found.count >= count { return found }
                await Task.yield()
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            return changes()
        }
    }

    private func stubbedClient() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GradeSyncStubProtocol.self]
        ProfileSync.client = TimoraAppClient(session: URLSession(configuration: configuration))
    }

    // Тумблер в настройках — две строки биндинга (store.set… + ProfileSync.push), проверяем обе.

    func testTogglingGradeSettingsStoresFlagsAndSendsTheSyncedKeys() async throws {
        let store = AppStore(api: StubAPI())
        stubbedClient()
        XCTAssertTrue(store.gradeNotifyEnabled, "по умолчанию оба включены")
        XCTAssertTrue(store.gradePushEnabled)

        store.setGradeNotifyEnabled(false)
        ProfileSync.push("gradeNotify", false)
        store.setGradePushEnabled(false)
        ProfileSync.push("gradePush", false)
        XCTAssertFalse(UserDefaults.standard.bool(forKey: "timora.gradeNotify"))
        XCTAssertFalse(store.gradeNotifyEnabled)
        XCTAssertFalse(store.gradePushEnabled)

        let changes = await GradeSyncStubProtocol.waitChanges(2)
        // Отправки уходят в фоновых задачах — порядок до заглушки не гарантирован, важен сам набор.
        XCTAssertEqual(Set(changes), Set([["gradeNotify": false], ["gradePush": false]]),
                       "в аккаунт уходят ровно ключи gradeNotify/gradePush")
    }

    // Значения из аккаунта: новее местных — применяются; при запуске их приносит RemoteProfile.settings.

    func testNewerServerValuesApplyOnLaunch() async throws {
        let store = AppStore(api: StubAPI())
        stubbedClient()
        store.setGradeNotifyEnabled(true)
        store.applySyncedGradeSettings([
            "gradeNotify": SyncedSetting(value: false, at: 900),
            "gradePush": SyncedSetting(value: true, at: 900),
        ])
        XCTAssertFalse(store.gradeNotifyEnabled, "выключенное в мини-аппе значение применяется и здесь")
        XCTAssertTrue(store.gradePushEnabled)
        XCTAssertEqual(UserDefaults.standard.double(forKey: "timora.sync.at.gradeNotify"), 900)
        // Свежее из аккаунта не эхо-ится обратно.
        let changes = await GradeSyncStubProtocol.waitChanges(1, timeout: 0.5)
        XCTAssertEqual(changes.filter { $0["gradeNotify"] != nil }, [])
    }

    func testOlderServerValueLosesToLocalChoiceAndLocalChoiceGoesBack() async throws {
        UserDefaults.standard.set(true, forKey: "timora.gradeNotify")
        UserDefaults.standard.set(500.0, forKey: "timora.sync.at.gradeNotify")
        let store = AppStore(api: StubAPI())
        stubbedClient()
        store.applySyncedGradeSettings(["gradeNotify": SyncedSetting(value: false, at: 400)])
        XCTAssertTrue(store.gradeNotifyEnabled, "местное значение новее — оно остаётся")
        let changes = await GradeSyncStubProtocol.waitChanges(1)
        XCTAssertEqual(changes, [["gradeNotify": true]], "местный выбор уходит в аккаунт")
    }

    func testLocalChoiceWithoutServerValueIsSeededToTheAccount() async throws {
        UserDefaults.standard.set(false, forKey: "timora.gradePush")
        let store = AppStore(api: StubAPI())
        stubbedClient()
        store.applySyncedGradeSettings([:])
        XCTAssertFalse(store.gradePushEnabled)
        let changes = await GradeSyncStubProtocol.waitChanges(1)
        XCTAssertEqual(changes, [["gradePush": false]])
    }

    // Тап по пушу об оценке: категория «grades» → «Учёба» (timora://grades разбирает TimoraRouter).

    func testGradePushTapRoutesToTheStudyTab() {
        XCTAssertEqual(PushManager.routeURL(forCategory: "grades"), URL(string: "timora://grades"))
        XCTAssertNil(PushManager.routeURL(forCategory: ""), "прочие пуши просто открывают приложение")
        XCTAssertNil(PushManager.routeURL(forCategory: "schedule"))
        let router = TimoraRouter()
        router.handle(URL(string: "timora://grades")!)
        XCTAssertEqual(router.tab, .study, "«Учёба» — вкладка с оценками")
    }

    // Русские строки настроек переведены во всех словарях приложения.

    func testGradeSettingStringsExistInEveryDictionary() throws {
        for lang in ["en", "kk", "be", "hi", "zh"] {
            guard let url = Bundle.main.url(forResource: "tr_\(lang)", withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let document = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let exact = document["exact"] as? [String: String] else {
                XCTFail("словарь tr_\(lang).json не найден или не читается"); continue
            }
            for key in ["Оценки в Telegram/VK", "Бот пришлёт сообщение, когда в ЭИОС появится новая оценка",
                        "Пуш об оценках", "Уведомление в приложении, когда в ЭИОС появится новая оценка"] {
                XCTAssertNotNil(exact[key], "в tr_\(lang).json нет перевода «\(key)»")
                XCTAssertFalse(exact[key]?.isEmpty ?? true)
            }
        }
    }
}
