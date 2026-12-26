import XCTest
@testable import UniqIOS

/// Регрессии аудита 17.12: защищённое хранилище, токен сессии и восстановление аккаунта (IOS-001 … IOS-013, IOS-020 … IOS-022).
final class AuditAccountStorageTests: XCTestCase {
    /// Тестовый хост — unsigned-сборка симулятора без entitlements: настоящий Keychain там не читается
    /// и не пишется. Подменяем его хранилищем в памяти (тем же швом, что и TimoraRegressionTests).
    override func setUp() async throws {
        SecureCredentialStore.delete()
        SessionToken.clear()
        Keychain.inMemoryStore = [:]
    }

    override func tearDown() async throws {
        SecureCredentialStore.delete()
        SessionToken.clear()
        AuditMockURLProtocol.handler = nil
        Keychain.forcedReading = nil
        Keychain.forcedSave = nil
        Keychain.inMemoryStore = nil
        ProtectedFileCache.forcedBackupExclusionError = nil
        TimoraDeviceID.reread()
    }

    /// Каталог namespace в защищённом кэше (directoryURL у ProtectedFileCache приватная).
    private func cacheDirectory(_ namespace: String) -> URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return root.appendingPathComponent("SibutkiProtectedCache", isDirectory: true)
            .appendingPathComponent(namespace, isDirectory: true)
    }

    /// Запись, закрывающая namespace: каталог по этому пути создать нельзя, writeChecked обязан бросить.
    private func blockDirectory(_ url: URL) throws {
        try? FileManager.default.removeItem(at: url)            // не наткнуться на leftovers прошлых тестов
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url, options: .atomic)
    }

    private func unblock(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: IOS-001 — сохранение пароля ЭИОС сначала удаляло старую запись

    /// Раньше save делал delete() перед записью: при отказе Keychain старый пароль исчезал, а на его место
    /// молча подменялся файловый запасной. Теперь запись обновляется на месте (SecItemUpdate), а при отказе
    /// Keychain, пока в нём живёт старая запись, бросается ошибка — вызывающий показывает «не удалось
    /// сохранить», и старый пароль остаётся.
    func testFailedKeychainReplacementKeepsTheOldPassword() throws {
        let old = SibsutisCredentials(login: "student", password: "old-password")
        try SecureCredentialStore.save(old)
        defer {
            Keychain.forcedSave = nil
            SecureCredentialStore.delete()
        }
        Keychain.forcedSave = { _ in false }                    // Keychain писать отказался
        XCTAssertThrowsError(try SecureCredentialStore.save(SibsutisCredentials(login: "student", password: "new-password")),
                             "IOS-001: при живой старой записи запасной файл поверх неё не пишут — save бросает") {
            XCTAssertEqual($0 as? SecureCredentialStore.KeychainError, .writeFailed)
        }
        XCTAssertEqual(SecureCredentialStore.load().password, "old-password",
                       "IOS-001: старый пароль переживает неудачную замену")
    }

    // MARK: IOS-002 — резервная запись пароля завершалась ложным успехом

    /// Креденциалы идут через writeChecked: если запасной файл записать нельзя (здесь — каталог namespace
    /// закрыт регулярным файлом), save бросает ошибку. Раньше write глотал её и вход «успешно» завершался
    /// без пароля.
    func testFailedFallbackWriteIsReportedAsFailure() throws {
        let blocked = cacheDirectory("sibsutis-credentials")
        try blockDirectory(blocked)
        defer { unblock(blocked); SecureCredentialStore.delete() }
        Keychain.forcedSave = { _ in false }                    // Keychain недоступен — путь запасного файла
        XCTAssertThrowsError(try SecureCredentialStore.save(SibsutisCredentials(login: "student", password: "secret")),
                             "IOS-002: запись запасного файла не удалась — save бросает, а не молчит")
    }

    // MARK: IOS-003 — миграция кэша удаляла исходник после неуспешной записи

    /// Раньше migrateUserDefaultsCodable удалял легаси-ключ через defer — даже когда запись в защищённый
    /// файл не удалась, и данные пропадали. Теперь исходник удаляется только после успешной записи.
    func testMigrationKeepsLegacyDataWhenTheWriteFails() throws {
        let legacyKey = "test.migration.legacy." + UUID().uuidString
        let namespace = "test-migration-" + String(UUID().uuidString.prefix(8))
        let blocked = cacheDirectory(namespace)
        let payload = try JSONEncoder().encode(["первая", "вторая"])
        UserDefaults.standard.set(payload, forKey: legacyKey)
        defer {
            unblock(blocked)
            ProtectedFileCache.removeNamespace(namespace)
            UserDefaults.standard.removeObject(forKey: legacyKey)
        }
        try blockDirectory(blocked)
        ProtectedFileCache.migrateUserDefaultsCodable(legacyKey: legacyKey, namespace: namespace,
                                                      key: "migration", as: [String].self)
        XCTAssertEqual(UserDefaults.standard.data(forKey: legacyKey), payload,
                       "IOS-003: запись не удалась — легаси-данные остаются в UserDefaults")

        // Запись прошла — исходник удаляется, файл читается.
        unblock(blocked)
        ProtectedFileCache.migrateUserDefaultsCodable(legacyKey: legacyKey, namespace: namespace,
                                                      key: "migration", as: [String].self)
        XCTAssertNil(UserDefaults.standard.data(forKey: legacyKey))
        XCTAssertEqual(ProtectedFileCache.read([String].self, namespace: namespace, key: "migration")?.value,
                       ["первая", "вторая"])
    }

    // MARK: IOS-004 — миграция защиты файлов помечалась завершённой при ошибках

    /// Раньше каждый файл обрабатывался через try?, и флаг «timora.fileProtection.v2» выставлялся всегда —
    /// сломанная уборка больше никогда не повторялась. Теперь любая ошибка (кроме «каталога нет») прерывает
    /// блок до выставления флага, и уборка повторится при следующем запуске.
    func testFailedProtectionUpgradeDoesNotMarkItselfDone() throws {
        let defaults = UserDefaults.standard
        let doneKey = "timora.fileProtection.v2"
        let previousFlag = defaults.object(forKey: doneKey)
        let directory = cacheDirectory("profile")
        let file = directory.appendingPathComponent("upgrade-test.json")
        let existed = FileManager.default.fileExists(atPath: directory.path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data().write(to: file, options: .atomic)
        defer {
            chmod(directory.path, 0o755)
            if !existed {
                try? FileManager.default.removeItem(at: directory)
            } else {
                try? FileManager.default.removeItem(at: file)
            }
            if let previousFlag { defaults.set(previousFlag, forKey: doneKey) } else { defaults.removeObject(forKey: doneKey) }
        }
        // Каталог недоступен: перечисление бросает не-NoSuchFile ошибку, флаг не выставляется.
        chmod(directory.path, 0o000)
        defaults.removeObject(forKey: doneKey)
        ProtectedFileCache.upgradeStrictProtection()
        ProtectedFileCache.queue.sync {}                        // барьер: уборка идёт в фоновом queue
        XCTAssertFalse(defaults.bool(forKey: doneKey),
                       "IOS-004: ошибка уборки — флаг «сделано» не выставляется")
        // Права вернули — уборка проходит и помечается завершённой.
        chmod(directory.path, 0o755)
        defaults.removeObject(forKey: doneKey)
        ProtectedFileCache.upgradeStrictProtection()
        ProtectedFileCache.queue.sync {}
        XCTAssertTrue(defaults.bool(forKey: doneKey))
    }

    // MARK: IOS-005 — ошибка исключения приватного кэша из резервной копии игнорировалась

    /// Раньше сбой setResourceValues(isExcludedFromBackup) глотался: пароль оказывался в файле, который
    /// не исключён из бэкапа, а вызывающий считал запись успешной. Теперь ошибка доходит через
    /// prepareDirectory/writeChecked до вызывающего.
    func testBackupExclusionFailureIsReportedInsteadOfSilentSuccess() throws {
        defer { ProtectedFileCache.forcedBackupExclusionError = nil; SecureCredentialStore.delete() }
        Keychain.forcedSave = { _ in false }                    // Keychain недоступен — путь запасного файла
        Keychain.inMemoryStore = [:]                            // в Keychain записи нет — идём в запасной файл
        ProtectedFileCache.forcedBackupExclusionError =
            NSError(domain: NSCocoaErrorDomain, code: CocoaError.Code.fileWriteUnknown.rawValue)
        XCTAssertThrowsError(try SecureCredentialStore.save(SibsutisCredentials(login: "student", password: "secret")),
                             "IOS-005: отказ «исключить из бэкапа» доходит до вызывающего, а не глотается")
    }

    // MARK: IOS-006 — отзыв токена при выходе не возобновлялся после потери сети

    /// Отзыв при выходе кладётся в очередь и повторяется, пока не пройдёт: сетевой сбой оставляет запись
    /// в очереди со СТАРЫМ токеном и номером устройства, успех снимает её с очереди. Раньше результат
    /// одиночного запроса игнорировался — при потере сети токен оставался действительным навсегда.
    /// Очередь сеем напрямую в Keychain (то, что оставил бы signOut); сам signOut не вызываем — его
    /// повтор шёл бы через общий URLSession на боевой сервер.
    func testFailedTokenRevocationIsRetriedUntilItSucceeds() async {
        let queueAccount = "timora.session.pending-revocations"
        let queueJSON = #"[{"token":"revoked-session-token","deviceID":"revoked-device-id"}]"#
        XCTAssertTrue(Keychain.save(Data(queueJSON.utf8), account: queueAccount))
        defer { Keychain.delete(account: queueAccount) }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AuditMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let lock = NSLock()
        var revocations = 0
        var authHeaders: [String] = []
        var deviceIDs: [String] = []
        AuditMockURLProtocol.handler = { request in
            guard request.url?.path == "/api/session/revoke" else { return (200, Data(#"{"ok":true}"#.utf8)) }
            let (count, auth, device) = lock.withLock {
                revocations += 1
                authHeaders.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
                let body = (try? JSONSerialization.jsonObject(with: TimoraRegressionTests.body(of: request))) as? [String: Any]
                deviceIDs.append(body?["device_id"] as? String ?? "")
                return (revocations, authHeaders.last ?? "", deviceIDs.last ?? "")
            }
            if count == 1 { throw URLError(.notConnectedToInternet) }     // сеть потерялась
            return (200, Data(#"{"ok":true}"#.utf8))
        }
        await SessionToken.retryRevocations(using: session)
        XCTAssertEqual(lock.withLock { revocations }, 1, "первая попытка: ровно один запрос отзыва")
        XCTAssertEqual(lock.withLock { authHeaders.last }, "Bearer revoked-session-token")

        // Сеть вернулась — повтор с теми же токеном и номером устройства.
        await SessionToken.retryRevocations(using: session)
        XCTAssertEqual(lock.withLock { revocations }, 2, "IOS-006: сбой не снимает отзыв с очереди — он повторяется")
        XCTAssertEqual(lock.withLock { authHeaders.last }, "Bearer revoked-session-token")
        XCTAssertEqual(lock.withLock { deviceIDs.last }, "revoked-device-id")

        // После успеха отзыв из очереди снят — больше не шлём (1, 1, 0).
        await SessionToken.retryRevocations(using: session)
        XCTAssertEqual(lock.withLock { revocations }, 2, "IOS-006: успешный отзыв не повторяется")
    }

    // MARK: IOS-007 — в памяти токен заменялся, даже если Keychain его не сохранил

    /// Свежевыданный токен обязан сначала попасть в Keychain: если сохранить его нельзя, ensure возвращает
    /// nil и токена нет ни в памяти, ни на диске — процесс не остаётся с «памятью, которой нет на диске»,
    /// а после перезапуска не всплывает устаревшая запись Keychain, затенённая кэшем. Раньше токен оседал
    /// в кэше даже при несохранённом Keychain. Когда Keychain работает — сессия открывается как обычно.
    func testTokenIsNotKeptWhenTheKeychainCannotSaveIt() async {
        // Keychain тест-хоста не работает сам по себе; отказ делаем детерминированным швами.
        Keychain.inMemoryStore = nil
        Keychain.forcedReading = { $0 == SessionToken.keychainAccount ? .missing : nil }
        Keychain.forcedSave = { _ in false }
        defer {
            Keychain.forcedReading = nil
            Keychain.forcedSave = nil
            Keychain.inMemoryStore = [:]
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AuditMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let lock = NSLock()
        var starts = 0
        AuditMockURLProtocol.handler = { request in
            if request.url?.path == "/health" { return (200, Data(#"{"ok":true,"service":"native-api"}"#.utf8)) }
            if request.url?.path == "/api/session/start" {
                lock.withLock { starts += 1 }
                return (200, Data(#"{"token":"witness-token"}"#.utf8))
            }
            return (200, Data(#"{"ok":true}"#.utf8))
        }
        let token = await SessionToken.ensure(using: session)
        XCTAssertNil(token, "IOS-007: несохранённый Keychain'ом токен не выдаётся")
        XCTAssertNil(SessionToken.current, "IOS-007: токена нет и в памяти")
        XCTAssertEqual(lock.withLock { starts }, 1, "сессия запрашивалась: nil пришёл из-за отказа записи")

        // Keychain заработал — повторная выдача сохраняет и возвращает токен.
        Keychain.forcedReading = nil
        Keychain.forcedSave = nil
        Keychain.inMemoryStore = [:]
        let issued = await SessionToken.ensure(using: session)
        XCTAssertEqual(issued, "witness-token")
        XCTAssertEqual(SessionToken.current, "witness-token")
    }
}

/// Локальный экземпляр перехватчика сети (MockURLProtocol в TimoraRegressionTests.swift приватный для своего файла).
private final class AuditMockURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw URLError(.badServerResponse) }
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}
