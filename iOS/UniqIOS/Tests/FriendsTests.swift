import UIKit
import XCTest
@testable import UniqIOS

/// Друзья: что делает друг сейчас — по его расписанию на сегодня.
final class FriendsTests: XCTestCase {
    private func lesson(_ start: String, _ end: String, _ name: String) -> Lesson {
        Lesson(start: start, end: end, name: name, type: "Лекция", teachers: [], room: "1")
    }

    private func at(_ time: String) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimoraClock.scheduleTimeZone
        let parts = time.split(separator: ":").compactMap { Int($0) }
        return calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: Date())!
    }

    func testStatusFollowsTheDay() {
        let day = [lesson("10:15", "11:50", "Физика"), lesson("08:30", "10:05", "Матанализ")]
        XCTAssertEqual(FriendStatus.of(day, at: at("07:50")), .next(day[1]))
        XCTAssertEqual(FriendStatus.of(day, at: at("09:00")), .inLesson(day[1]))
        XCTAssertEqual(FriendStatus.of(day, at: at("10:10")), .next(day[0]))
        XCTAssertEqual(FriendStatus.of(day, at: at("12:00")), .finished)
        XCTAssertEqual(FriendStatus.of([], at: at("12:00")), .resting)
        XCTAssertTrue(FriendStatus.of(day, at: at("11:00")).isBusy)
        XCTAssertEqual(FriendStatus.resting.text, "Сегодня пар нет — отдыхает")
    }

    func testFriendNameAndInitials() {
        let friend = Friend(id: "man:1", number: nil, firstName: "Аня", lastName: "Петрова", institutionID: "sibsutis",
                            group: "ИП-514")
        XCTAssertEqual(friend.name, "Аня Петрова")
        XCTAssertEqual(friend.initials, "АП")
        XCTAssertTrue(friend.isManual)
    }

    // MARK: — Аудит 17.12 (IOS-097 «расписание друга устаревает при возвращении на дату»,
    // IOS-098 «выход не останавливает старые загрузки», IOS-099 «кэш аватаров без TTL и квоты»)

    /// Гейт: держит ответ заглушки, пока тест не разрешит его отпустить, — порядок завершений детерминированный,
    /// без sleep'ов.
    private final class AuditGate {
        private let semaphore = DispatchSemaphore(value: 0)
        func open() { semaphore.signal() }
        func wait() { semaphore.wait() }

        /// Доставить ответ только после открытия гейта — на глобальной очереди,
        /// чтобы не блокировать поток, на котором идёт загрузка (иначе следующие запросы сессии голодают).
        func deliver(_ respond: @escaping (Int, Data) -> Void, status: Int, data: Data) {
            DispatchQueue.global().async {
                self.wait()
                respond(status, data)
            }
        }
    }

    /// Счётчик запросов, который инкрементируется из потоков URLProtocol, — под замком.
    private final class AuditCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
    }

    /// URLProtocol-стаб аудита: отвечает по суффиксу пути (адрес сервера не важен — сессия перехватывает всё).
    /// Ответ доставляется через completion, который handler может отложить (дождаться гейта теста),
    /// не блокируя поток загрузки.
    private final class AuditStubProtocol: URLProtocol {
        static var handler: ((URLRequest, @escaping (Int, Data) -> Void) -> Void)?
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let handler = Self.handler else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            handler(request) { [weak self] status, data in
                guard let self else { return }
                let response = HTTPURLResponse(url: self.request.url!, statusCode: status, httpVersion: nil,
                                               headerFields: ["Content-Type": "application/json"])!
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: data)
                self.client?.urlProtocolDidFinishLoading(self)
            }
        }
        override func stopLoading() {}
    }

    /// Сессия с заглушкой: сначала выдаём токен устройства тем же путём, что и приложение
    /// (прецедент — makeSyncSession в TimoraRegressionTests), затем тест подменяет handler под свой сценарий.
    private func makeAuditSession() async -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AuditStubProtocol.self]
        let session = URLSession(configuration: configuration)
        AuditStubProtocol.handler = { request, respond in
            let path = request.url?.path ?? ""
            if path.hasSuffix("session/start") { respond(200, Data("{\"token\":\"audit-friends-17-12\"}".utf8)); return }
            if path == "/health" { respond(200, Data("{\"ok\":true}".utf8)); return }
            respond(200, Data("{}".utf8))
        }
        _ = await SessionToken.ensure(using: session)
        return session
    }

    /// 6×6 PNG-картинка для аватаров.
    private func auditAvatarPNG() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 6, height: 6)).image { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 6, height: 6))
        }.pngData()!
    }

    /// Ответ friends/avatar с картинкой в base64.
    private func auditAvatarResponse(_ png: Data) -> Data {
        try! JSONSerialization.data(withJSONObject: ["avatar": ["data": png.base64EncodedString()]])
    }

    /// Дождаться очереди записи аватаров: она serial, значит все поставленные ранее блоки уже выполнились.
    private func drainAvatarQueue() async {
        await withCheckedContinuation { continuation in
            FriendsStore.avatarQueue.async { continuation.resume() }
        }
    }

    /// Ключи FriendsStore в стандартном домене UserDefaults: чистим до и после, чтобы не наследить другим тестам.
    private func cleanFriendsDefaults() {
        for key in [FriendsStore.enabledKey, "timora.friends.accounts", "timora.friends.manual", "timora.friends.favorites"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// Временная папка кэша аватаров для одного теста.
    @MainActor
    private func makeAvatarFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "audit-friend-avatars-\(UUID().uuidString)")
        FriendsStore.avatarFolderOverride = folder
        return folder
    }

    @MainActor
    private func dropAvatarFolder(_ folder: URL) {
        FriendsStore.avatarFolderOverride = nil
        try? FileManager.default.removeItem(at: folder)
    }

    /// IOS-097: возвращение на дату должно перезагружать расписание друга (не чаще раза в 5 минут),
    /// иначе при повторном открытии дня друг показывает устаревшее расписание.
    @MainActor
    func testIOS097ReturningToADayReloadsItAfterTheTTLOnly() async throws {
        let scheduleCalls = AuditCounter()
        let session = await makeAuditSession()
        defer { AuditStubProtocol.handler = nil }
        AuditStubProtocol.handler = { request, respond in
            if request.url?.path.hasSuffix("api/schedule") == true {
                scheduleCalls.increment()
                respond(200, Data(#"{"lessons":[{"id":"12345678-1234-1234-1234-123456789012","start":"10:00","end":"11:30","name":"Физика","type":"Лекция","teachers":[],"room":"101"}]}"#.utf8))
                return
            }
            respond(200, Data("{}".utf8))
        }
        let loader = FriendScheduleLoader(api: NativeAPI(session: session))
        let day = Date(timeIntervalSince1970: 1_799_000_000)                 // любой день — ключ стабильный

        await loader.load(day: day, group: "ТТ-101", institutionID: "sibsutis")
        XCTAssertEqual(scheduleCalls.value, 1)
        XCTAssertEqual(loader.loaded[NSKDate.key(day)]?.first?.name, "Физика")

        await loader.load(day: day, group: "ТТ-101", institutionID: "sibsutis")     // повторный заход в пределах TTL
        XCTAssertEqual(scheduleCalls.value, 1, "возврат на дату в пределах 5 минут не должен бить по сети")

        loader.loadedAt[NSKDate.key(day)] = .now.advanced(by: .seconds(-301))       // прошло больше 5 минут
        await loader.load(day: day, group: "ТТ-101", institutionID: "sibsutis")
        XCTAssertEqual(scheduleCalls.value, 2, "возврат на дату после TTL должен перезагрузить расписание")
        XCTAssertEqual(loader.loaded[NSKDate.key(day)]?.first?.name, "Физика")
    }

    /// IOS-097: сбой принудительной загрузки (pull-to-refresh) не должен «молча» оставлять снимок:
    /// день помечается ошибкой при сохранённых данных — вид показывает баннер «обновить не удалось».
    @MainActor
    func testIOS097FailedForcedLoadMarksTheDayAndKeepsTheSnapshot() async throws {
        let session = await makeAuditSession()
        defer { AuditStubProtocol.handler = nil }
        AuditStubProtocol.handler = { request, respond in
            if request.url?.path.hasSuffix("api/schedule") == true {
                respond(500, Data("{\"detail\":\"audit-stub\"}".utf8))      // отказ уровня приложения — без перемитывания адресов
                return
            }
            respond(200, Data("{}".utf8))
        }
        let loader = FriendScheduleLoader(api: NativeAPI(session: session))
        let day = Date(timeIntervalSince1970: 1_799_000_000)
        let key = NSKDate.key(day)
        loader.loaded[key] = [lesson("10:00", "11:30", "Физика")]           // прошлый успешный показ дня

        await loader.load(day: day, group: "ТТ-101", institutionID: "sibsutis", force: true)
        XCTAssertTrue(loader.failedDays.contains(key), "сбой принудительной загрузки должен пометить день ошибкой")
        XCTAssertEqual(loader.loaded[key]?.first?.name, "Физика", "уже показанный снимок при сбое не должен пропасть")
    }

    /// IOS-098 (приватность): после выхода (reset) поздний ответ списка и аватара, запрошенные ДО выхода,
    /// не должен попасть к новому аккаунту — ни в состояние стора, ни в файловый кэш аватаров.
    @MainActor
    func testIOS098ResetDropsTheLateAnswersOfTheOldAccount() async throws {
        cleanFriendsDefaults()
        defer { cleanFriendsDefaults() }
        let folder = makeAvatarFolder()
        defer { dropAvatarFolder(folder) }

        let listGate = AuditGate(), avatarGate = AuditGate()
        let listStarted = expectation(description: "запрос списка друзей в полёте")
        let avatarStarted = expectation(description: "запрос аватара в полёте")
        let listJSON = #"{"friends":[{"number":42,"firstName":"Син","lastName":"Тестовый","group":"ТТ-101","institution":"sibsutis","avatarVersion":1}],"incoming":[],"outgoing":[],"number":777}"#
        let avatarJSON = auditAvatarResponse(auditAvatarPNG())
        let session = await makeAuditSession()
        defer { AuditStubProtocol.handler = nil }
        AuditStubProtocol.handler = { request, respond in
            let path = request.url?.path ?? ""
            if path.hasSuffix("friends/list") {
                listStarted.fulfill()
                listGate.deliver(respond, status: 200, data: Data(listJSON.utf8))
                return
            }
            if path.hasSuffix("friends/avatar") {
                avatarStarted.fulfill()
                avatarGate.deliver(respond, status: 200, data: avatarJSON)
                return
            }
            respond(200, Data("{}".utf8))
        }
        let store = FriendsStore(client: TimoraAppClient(session: session), api: NativeAPI(session: session))
        let friend = Friend(id: "acc:42", number: 42, firstName: "Син", lastName: "Тестовый",
                            institutionID: "sibsutis", group: "ТТ-101", avatarVersion: 1)

        let listTask = Task { await store.refresh() }
        await fulfillment(of: [listStarted], timeout: 10)
        let avatarTask = Task { await store.loadAvatar(for: friend) }
        await fulfillment(of: [avatarStarted], timeout: 10)

        store.reset()                                                       // выход: ответы старого аккаунта ещё в полёте
        listGate.open()
        avatarGate.open()
        await listTask.value
        await avatarTask.value
        await drainAvatarQueue()

        XCTAssertTrue(store.accountFriends.isEmpty, "поздний ответ списка старого аккаунта не должен заполнить список")
        XCTAssertNil(store.myNumber, "номер старого аккаунта не должен остаться после сброса")
        XCTAssertNil(store.errorText)
        XCTAssertTrue(store.avatars.isEmpty, "поздний аватар старого аккаунта не должен попасть в память")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "42-1.jpg").path),
                       "поздний аватар старого аккаунта не должен записаться в файловый кэш")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path),
                       "файловый кэш аватаров после выхода должен быть стёрт")
    }

    /// IOS-099: файл аватара старше 7 суток не должен выдаваться из кэша за свежий (TTL кэша).
    @MainActor
    func testIOS099AvatarCacheFileExpiresAfterAWeek() async throws {
        let folder = makeAvatarFolder()
        defer { dropAvatarFolder(folder) }
        let friend = Friend(id: "acc:42", number: 42, firstName: "Син", lastName: "Тестовый",
                            institutionID: "sibsutis", group: "ТТ-101", avatarVersion: 1)
        let key = friend.avatarKey ?? "42-1"
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let staleFile = folder.appending(path: "\(key).jpg")
        try auditAvatarPNG().write(to: staleFile)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-8 * 86_400)],
                                              ofItemAtPath: staleFile.path)

        let session = await makeAuditSession()
        defer { AuditStubProtocol.handler = nil }
        AuditStubProtocol.handler = { request, respond in
            if request.url?.path.hasSuffix("friends/avatar") == true {
                respond(500, Data("{\"detail\":\"audit-stub\"}".utf8))      // сеть недоступна — из кэша ничего
                return
            }
            respond(200, Data("{}".utf8))
        }
        let store = FriendsStore(client: TimoraAppClient(session: session), api: NativeAPI(session: session))
        await store.loadAvatar(for: friend)
        await drainAvatarQueue()

        XCTAssertNil(store.avatars[key], "устаревший файл кэша не должен выдаваться за свежий аватар")
        XCTAssertNil(store.avatar(for: friend))
    }

    /// IOS-099: запись нового аватара урезает папку до квоты (64 файла), вытесняя самые старые (LRU).
    @MainActor
    func testIOS099AvatarFolderIsTrimmedToQuotaOldestFirst() async throws {
        let folder = makeAvatarFolder()
        defer { dropAvatarFolder(folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 1...65 {
            let file = folder.appending(path: "занято-\(index).jpg")
            try auditAvatarPNG().write(to: file)
            // «занято-1» — самый старый: он вытесняется первым
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(TimeInterval(-(66 - index)) * 60)],
                ofItemAtPath: file.path)
        }
        let friend = Friend(id: "acc:42", number: 42, firstName: "Син", lastName: "Тестовый",
                            institutionID: "sibsutis", group: "ТТ-101", avatarVersion: 1)
        let avatarJSON = auditAvatarResponse(auditAvatarPNG())
        let session = await makeAuditSession()
        defer { AuditStubProtocol.handler = nil }
        AuditStubProtocol.handler = { request, respond in
            if request.url?.path.hasSuffix("friends/avatar") == true {
                respond(200, avatarJSON)
                return
            }
            respond(200, Data("{}".utf8))
        }
        let store = FriendsStore(client: TimoraAppClient(session: session), api: NativeAPI(session: session))
        await store.loadAvatar(for: friend)
        await drainAvatarQueue()

        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .map(\.lastPathComponent)
        XCTAssertLessThanOrEqual(files.count, 64, "квота папки аватаров — 64 файла")
        XCTAssertFalse(files.contains("занято-1.jpg"), "самый старый файл вытесняется первым (LRU)")
        XCTAssertTrue(files.contains("занято-65.jpg"), "свежие файлы остаются")
        XCTAssertTrue(files.contains("42-1.jpg"), "новый аватар записан")
    }

    /// IOS-099: выход из аккаунта стирает файловый кэш аватаров друзей.
    @MainActor
    func testIOS099ResetRemovesTheAvatarFileCache() async throws {
        cleanFriendsDefaults()
        defer { cleanFriendsDefaults() }
        let folder = makeAvatarFolder()
        defer { dropAvatarFolder(folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try auditAvatarPNG().write(to: folder.appending(path: "42-1.jpg"))

        let session = await makeAuditSession()
        let store = FriendsStore(client: TimoraAppClient(session: session), api: NativeAPI(session: session))
        store.reset()
        await drainAvatarQueue()

        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path),
                       "выход должен стереть файловый кэш аватаров")
    }

    /// IOS-099 (фикс был неполным): удаление одного друга должно стирать и его файл аватара —
    /// reset чистил всю папку, а при удалении друга фото оставалось на устройстве.
    @MainActor
    func testIOS099UnfriendingDeletesTheFriendAvatarFile() async throws {
        cleanFriendsDefaults()
        defer { cleanFriendsDefaults() }
        let folder = makeAvatarFolder()
        defer { dropAvatarFolder(folder) }
        let friend = Friend(id: "acc:42", number: 42, firstName: "Син", lastName: "Тестовый",
                            institutionID: "sibsutis", group: "ТТ-101", avatarVersion: 1)
        let avatarJSON = auditAvatarResponse(auditAvatarPNG())
        let session = await makeAuditSession()
        defer { AuditStubProtocol.handler = nil }
        AuditStubProtocol.handler = { request, respond in
            let path = request.url?.path ?? ""
            if path.hasSuffix("friends/avatar") {
                respond(200, avatarJSON)
                return
            }
            respond(200, Data("{}".utf8))                                   // friends/remove и всё прочее — ok
        }
        let store = FriendsStore(client: TimoraAppClient(session: session), api: NativeAPI(session: session))
        await store.loadAvatar(for: friend)
        await drainAvatarQueue()
        let file = folder.appending(path: "42-1.jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "аватар должен записаться до удаления друга")

        await store.remove(friend)
        await drainAvatarQueue()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path),
                       "файл аватара удалённого друга должен стираться с устройства")
    }
}
