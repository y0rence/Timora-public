import Foundation

/// Токен сессии устройства: выдаётся сервером и заменяет общий API-ключ.
///
/// Ключ, вшитый в приложение, одинаков у всех и достаётся из бинарника — сменить его
/// нельзя, не сломав старые сборки. Токен принадлежит одному устройству, живёт
/// ограниченное время и отзывается по отдельности (например, при выходе из аккаунта).
enum SessionToken {
    static let keychainAccount = "timora.session.token.v1"
    private static let lock = NSLock()
    private static var cached: String?
    private static var refreshTask: Task<String?, Never>?
    private static var generation = UUID()
    private static let revocationsKey = "timora.session.pending-revocations"
    private static var volatileRevocations: [Revocation] = []
    private static var retryingRevocations = false

    private struct Revocation: Codable, Equatable {
        let token: String
        let deviceID: String
    }

    private static func pendingRevocationsLocked() -> [Revocation] {
        let saved = Keychain.load([Revocation].self, account: revocationsKey) ?? []
        return saved + volatileRevocations.filter { !saved.contains($0) }
    }

    private static func saveRevocationsLocked(_ items: [Revocation]) {
        if items.isEmpty, Keychain.delete(account: revocationsKey) {
            volatileRevocations = []
        } else if Keychain.save(items, account: revocationsKey) {
            volatileRevocations = []
        } else {
            volatileRevocations = items
        }
    }

    static var current: String? { lock.withLock { currentLocked() } }

    private static func currentLocked() -> String? {
        if case .value(let data) = storedLocked(), let token = String(data: data, encoding: .utf8), !token.isEmpty {
            cached = token
            return token
        }
        return nil
    }

    /// Запись токена: значение, «записи нет» или «сейчас не открывается» — телефон заблокирован.
    private static func storedLocked() -> Keychain.Reading {
        if let cached { return .value(Data(cached.utf8)) }
        let reading = Keychain.reading(account: keychainAccount)
        if case .value(let data) = reading, (String(data: data, encoding: .utf8) ?? "").isEmpty { return .missing }
        return reading
    }

    @discardableResult
    static func ensure(using session: URLSession = .shared) async -> String? {
        await refresh(force: false, rejectedToken: nil, session: session)
    }

    /// Сохраняет рабочий токен при сетевой ошибке и предъявляет его при продлении.
    @discardableResult
    static func renew(after rejectedToken: String? = nil, using session: URLSession = .shared) async -> String? {
        await refresh(force: true, rejectedToken: rejectedToken, session: session)
    }

    private static func refresh(force: Bool, rejectedToken: String?, session: URLSession) async -> String? {
        #if DEBUG
        // Съёмка для App Store (вымышленные данные): без токена устройства не создаются ни сессия, ни аккаунт
        // на боевом сервере — синхронизация профиля тоже ждёт токен. 20.10.2026 каждый перезапуск съёмки заводил
        // там новое устройство и пустой аккаунт: в статистике было +94 «человека».
        if DemoScreenshots.isOn { return nil }
        #endif
        let task = lock.withLock { () -> Task<String?, Never> in
            if let refreshTask { return refreshTask }
            let stored = storedLocked()
            if case .locked = stored {
                // Приложение запущено в фоне на заблокированном телефоне (обновление виджета): токен
                // прочитать нельзя. Новую сессию не начинаем — сервер не узнал бы устройство без прежнего
                // токена, и оно осталось бы без профиля. Сессию откроем, когда телефон разблокируют.
                return Task { nil }
            }
            var previous: String?
            if case .value(let data) = stored { previous = String(data: data, encoding: .utf8) }
            if let previous, !force || (rejectedToken != nil && rejectedToken != previous) {
                return Task { previous }
            }
            let requestGeneration = generation
            let task = Task<String?, Never> {
                let next = await request(previousToken: previous, generation: requestGeneration, session: session)
                return lock.withLock {
                    guard generation == requestGeneration else { return nil }
                    defer { refreshTask = nil }
                    guard let next else { return nil }
                    guard Keychain.save(Data(next.utf8), account: keychainAccount) else { return nil }
                    cached = next
                    return next
                }
            }
            refreshTask = task
            return task
        }
        return await task.value
    }

    /// Локальный выход синхронный: старый запрос отзыва содержит прежние токен и device ID.
    static func signOut() {
        lock.withLock {
            if let token = currentLocked() {
                var pending = pendingRevocationsLocked()
                let item = Revocation(token: token, deviceID: TimoraDeviceID.current)
                if !pending.contains(item) { pending.append(item) }
                saveRevocationsLocked(pending)
            }
            clearLocked()
            TimoraDeviceID.rotate()
        }
        Task { await retryRevocations() }
    }

    static func retryRevocations(using session: URLSession = .shared) async {
        let pending = lock.withLock { () -> [Revocation] in
            guard !retryingRevocations else { return [] }
            let pending = pendingRevocationsLocked()
            retryingRevocations = !pending.isEmpty
            return pending
        }
        guard !pending.isEmpty else { return }
        defer { lock.withLock { retryingRevocations = false } }
        for item in pending {
            if Task.isCancelled { return }
            guard await revoke(item, using: session) else { return }
            lock.withLock { saveRevocationsLocked(pendingRevocationsLocked().filter { $0 != item }) }
        }
    }

    private static func revoke(_ item: Revocation, using session: URLSession) async -> Bool {
        var request = URLRequest(url: AppConfig.nativeAPIBase.appending(path: "api/session/revoke"))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(item.token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["device_id": item.deviceID])
        guard let (_, response) = try? await session.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return false }
        return 200..<300 ~= status || status == 401
    }

    static func clear() { lock.withLock { clearLocked() } }

    private static func clearLocked() {
        generation = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        cached = nil
        Keychain.delete(account: keychainAccount)
    }

    private static func request(previousToken: String?, generation requestGeneration: UUID, session: URLSession) async -> String? {
        var deviceID = TimoraDeviceID.current
        var bearer = previousToken
        var proofRetried = false
        var serverSwitched = false
        // Без токена не работает ни один вход: сначала убеждаемся, что сервер отвечает (TimoraEndpoints.ensureReachable).
        await TimoraEndpoints.ensureReachable(using: session)
        while true {
            let base = AppConfig.nativeAPIBase
            var request = URLRequest(url: base.appending(path: "api/session/start"))
            request.httpMethod = "POST"
            request.timeoutInterval = 20
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
            request.httpBody = try? JSONSerialization.data(withJSONObject: ["device_id": deviceID, "platform": "ios"])
            do {
                try Task.checkCancellation()
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { return nil }
                if http.statusCode == 403, !proofRetried,
                   let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   payload["detail"] as? String == "session proof required" {
                    let nextID = lock.withLock { () -> String? in
                        guard generation == requestGeneration else { return nil }
                        return TimoraDeviceID.rotate(ifCurrent: deviceID)
                    }
                    guard let nextID else { return nil }
                    deviceID = nextID
                    bearer = nil
                    proofRetried = true
                    continue
                }
                guard 200..<300 ~= http.statusCode else { return nil }
                struct Payload: Decodable { let token: String }
                let token = try JSONDecoder().decode(Payload.self, from: data).token
                return token.isEmpty ? nil : token
            } catch let error as URLError where URLSession.isReachabilityFailure(error) && !serverSwitched {
                // Сервер не ответил (соединение отброшено по пути) — один повтор на другом адресе, сначала в другом городе.
                await TimoraEndpoints.ensureReachable(using: session, failed: base)
                guard AppConfig.nativeAPIBase.baseEndpoint != base.baseEndpoint else { return nil }
                serverSwitched = true
            } catch {
                return nil
            }
        }
    }
}

extension URLRequest {
    /// Подставляет токен устройства, а если его ещё нет — общий ключ.
    mutating func authorizeTimora() {
        setValue(nil, forHTTPHeaderField: "Authorization")
        setValue(nil, forHTTPHeaderField: AppConfig.apiKeyHeader)
        // Номер сборки: по нему сервер отключает устаревшие версии, когда владелец задаст порог (client_versions.py).
        setValue(AppConfig.clientHeader, forHTTPHeaderField: "X-Timora-Client")
        if let token = SessionToken.current {
            setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            return
        }
        guard !AppConfig.apiKey.isEmpty else { return }
        setValue(AppConfig.apiKey, forHTTPHeaderField: AppConfig.apiKeyHeader)
        setValue("Bearer \(AppConfig.apiKey)", forHTTPHeaderField: "Authorization")
    }
}

extension URL {
    /// Только схема, хост и порт — без пути: маршрутизатор оперирует адресами серверов.
    var baseEndpoint: URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        return components.url ?? self
    }
}

extension URLSession {
    /// Запросы только на чтение: их можно продублировать на запасной сервер, если основной молчит.
    /// Оценки и справки сюда не входят — каждый их запрос идёт во вход ЭИОС через прокси.
    private static let hedgeablePaths: Set<String> = [
        "/api/schedule", "/api/schedule/range", "/api/exams", "/api/groups", "/api/teachers",
        "/api/teacher-schedule", "/api/institutions", "/api/retakes", "/api/status",
        "/api/app/textbooks/list", "/api/app/study-practice/list", "/api/app/study-practice/get",
        "/api/app/sheets/list", "/api/app/sheets/group/list",
    ]
    /// Запрос с учётом здоровья серверов: время ответа идёт в статистику адреса, а сбой связи и 502–504 — как сбой.
    func measuredData(for request: URLRequest, generation: UUID = TimoraEndpoints.requestGeneration) async throws -> (Data, URLResponse) {
        let endpoint = request.url?.baseEndpoint
        let started = Date()
        do {
            let (data, response) = try await self.data(for: request)
            if let endpoint {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 200
                let broken = [502, 503, 504].contains(code)
                TimoraEndpoints.record(endpoint, seconds: broken ? nil : Date().timeIntervalSince(started), generation: generation)
            }
            return (data, response)
        } catch let error as URLError where Self.isReachabilityFailure(error) {
            if let endpoint { TimoraEndpoints.record(endpoint, seconds: nil, generation: generation) }
            throw error
        }
    }

    /// Расписание при плохой связи (только что включили VPN, сервер далеко или соединение подвисло):
    /// если основной сервер молчит дольше своего обычного ответа (0,4–1,5 с, по статистике адреса; раньше всегда 2 с),
    /// тот же запрос уходит на запасной сервер, побеждает первый ответ. Ответил запасной — дальше работаем с ним.
    func hedgedData(for request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url, Self.hedgeablePaths.contains(url.path) else {
            return try await measuredData(for: request)
        }
        let generation = TimoraEndpoints.requestGeneration
        let primary = url.baseEndpoint
        let endpoints = [primary] + TimoraEndpoints.backups(for: primary)
        guard endpoints.count > 1 else { return try await measuredData(for: request) }
        let delay = UInt64(TimoraEndpoints.hedgeDelay(for: primary) * 1_000_000_000)
        return try await withThrowingTaskGroup(of: (Data, URLResponse, URL).self) { group in
            for (index, endpoint) in endpoints.prefix(6).enumerated() {
                guard var scoped = TimoraEndpoints.rewrite(request, to: endpoint) else { continue }
                scoped.timeoutInterval = min(request.timeoutInterval, max(3, 12 - Double(index) * Double(delay) / 1_000_000_000))
                scoped.authorizeTimora()
                let attempt = scoped
                group.addTask {
                    if index > 0 { try await Task.sleep(nanoseconds: UInt64(index) * delay) }
                    let (data, response) = try await self.measuredData(for: attempt, generation: generation)
                    return (data, response, endpoint)
                }
            }
            var lastError: Error = URLError(.cannotConnectToHost)
            var gatewayError: (Data, URLResponse)?
            while !group.isEmpty {
                do {
                    guard let (data, response, endpoint) = try await group.next() else { break }
                    if let code = (response as? HTTPURLResponse)?.statusCode, [502, 503, 504].contains(code) {
                        if gatewayError == nil { gatewayError = (data, response) }
                        continue
                    }
                    group.cancelAll()
                    if endpoint != primary, ServerPreference.current == .automatic {
                        TimoraEndpoints.select(endpoint, generation: generation)
                    }
                    return (data, response)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    lastError = error     // один сервер не ответил — ждём второй
                }
            }
            if let gatewayError { return gatewayError }
            throw lastError
        }
    }

    /// Сбой связи, а не ответ сервера: только на таких переключаемся на резервный адрес.
    static func isReachabilityFailure(_ error: URLError) -> Bool {
        isBeforeHTTP(error) || [.timedOut, .networkConnectionLost].contains(error.code)
    }

    static func isBeforeHTTP(_ error: URLError) -> Bool {
        [.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet, .secureConnectionFailed,
         .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate,
         .serverCertificateNotYetValid].contains(error.code)
    }

    /// Повторяет только отказ в сессии устройства; неверный пароль ЭИОС не запускает повторный вход.
    func timoraData(for original: URLRequest) async throws -> (Data, URLResponse) {
        guard let originalURL = original.url, TimoraEndpoints.acceptsRequest(to: originalURL) else {
            return try await data(for: original)
        }
        _ = await SessionToken.ensure(using: self)
        let method = original.httpMethod ?? "GET"
        let readOnly = method == "GET" || method == "HEAD" || Self.hedgeablePaths.contains(originalURL.path)
        if !readOnly && NetworkWatcher.usesVPN { await TimoraEndpoints.ensureReachable(using: self) }
        try Task.checkCancellation()
        var request = TimoraEndpoints.rewrite(original, to: AppConfig.nativeAPIBase) ?? original
        request.authorizeTimora()

        let result: (Data, URLResponse)
        do {
            result = try await hedgedData(for: request)
        } catch let error as URLError where Self.isReachabilityFailure(error) {
            guard readOnly || Self.isBeforeHTTP(error) else { throw error }
            // Сервер не отвечает — пробуем резервный и повторяем запрос один раз.
            // Ошибки уровня приложения (404, 401) сюда не попадают: переключаться
            // из-за них нельзя, ответ пришёл и он осмысленный.
            // Сначала ищем первый отвечающий адрес среди всех (в том числе обход VPN): при включённом VPN оба основных
            // сервера молчат, и перебор по одному потребовал бы несколько запросов подряд (16.11.2026).
            guard let broken = request.url else { throw error }
            await TimoraEndpoints.ensureReachable(using: self, failed: broken.baseEndpoint)
            var target = TimoraEndpoints.current
            if target.baseEndpoint == broken.baseEndpoint {
                guard let fallback = TimoraEndpoints.failover(from: broken.baseEndpoint) else { throw error }
                target = fallback
            }
            guard let retry = TimoraEndpoints.rewrite(request, to: target) else { throw error }
            var retryRequest = retry
            retryRequest.authorizeTimora()
            return try await measuredData(for: retryRequest)
        }
        guard let http = result.1 as? HTTPURLResponse, http.statusCode == 401,
              let payload = try? JSONSerialization.jsonObject(with: result.0) as? [String: Any],
              let detail = payload["detail"] as? String,
              ["unauthorized", "session token required"].contains(detail.lowercased()) else {
            return result
        }
        let rejected = request.value(forHTTPHeaderField: "Authorization")
            .flatMap { $0.hasPrefix("Bearer ") ? String($0.dropFirst(7)) : nil }
        guard await SessionToken.renew(after: rejected, using: self) != nil else { return result }
        try Task.checkCancellation()
        var retry = TimoraEndpoints.rewrite(request, to: AppConfig.nativeAPIBase) ?? request
        retry.authorizeTimora()
        return try await measuredData(for: retry)
    }
}
