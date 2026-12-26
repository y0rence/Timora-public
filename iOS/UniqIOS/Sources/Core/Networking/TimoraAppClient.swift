import Foundation

/// Ошибка сервера с текстом для человека: «Отметка откроется в 10:05», «Код не подошёл…».
/// Посещаемость и заметки общие с мини-аппами, и тексты ошибок сервер пишет сам.
struct TimoraAppError: LocalizedError, Equatable {
    let status: Int
    let message: String
    /// Машинный код причины из тела ответа («eios_auth», … — EIOS-BE кладёт его рядом с detail).
    /// Пустая строка — кода не было.
    var code: String

    init(status: Int, message: String, code: String = "") {
        self.status = status
        self.message = message
        self.code = code
    }

    var errorDescription: String? { message }

    static func describe(_ error: Error) -> String {
        if let app = error as? TimoraAppError { return app.message }
        if error is CancellationError { return "" }
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .networkConnectionLost: return "Нет соединения с интернетом"
            case .timedOut: return "Сервер долго не отвечает. Попробуйте ещё раз."
            case .cancelled: return ""
            default: return "Не удалось связаться с сервером"
            }
        }
        return "Что-то пошло не так. Попробуйте ещё раз."
    }
}

/// Клиент возможностей, общих с мини-аппами: посещаемость, кабинет старосты, заметки.
/// Ходит в /api/app/* с токеном устройства — сервер сам находит профиль владельца.
final class TimoraAppClient {
    static let shared = TimoraAppClient()

    /// Сессия доступна внутренним экранам (Mind читает стрим ответа байтами).
    let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.default
            configuration.timeoutIntervalForRequest = 20
            configuration.timeoutIntervalForResource = 60
            configuration.waitsForConnectivity = false
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: configuration)
        }
        NetworkWatcher.flushOnChange(self.session)
    }

    /// Декодер без стратегии дат: даты сервер присылает строками «2026-09-23».
    private let decoder = JSONDecoder()

    func post<T: Decodable>(_ path: String, _ body: [String: Any] = [:], timeout: TimeInterval = 20,
                            prefix: String = "api/app/") async throws -> T {
        let data = try await raw(path, body, timeout: timeout, prefix: prefix)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw TimoraAppError(status: 502, message: "Сервер прислал неполный или неожиданный ответ. Попробуйте ещё раз.")
        }
    }

    /// Запрос без разбора ответа (удаление и т. п.).
    func send(_ path: String, _ body: [String: Any] = [:]) async throws {
        _ = try await raw(path, body, timeout: 20)
    }

    /// «Сырой» запрос — Mind передаёт содержимое и проверяет ответ сам.
    func raw(_ path: String, _ body: [String: Any], timeout: TimeInterval,
             prefix: String = "api/app/") async throws -> Data {
        // Демо-посещаемость (отладка и демо-аккаунт для App Store): ответы с телефона, настоящие люди не затрагиваются.
        if prefix == "api/app/", DemoAttendance.isOn, !path.hasPrefix("notes/"),
           let data = DemoAttendance.answer(path, body) {
            try await Task.sleep(nanoseconds: 250_000_000)
            return data
        }
        var request = URLRequest(url: AppConfig.nativeAPIBase.appending(path: "\(prefix)\(path)"))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.authorizeTimora()
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.timoraData(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard 200..<300 ~= http.statusCode else {
            throw TimoraAppError(status: http.statusCode, message: Self.message(from: data, status: http.statusCode),
                                 code: Self.code(in: data))
        }
        return data
    }

    /// Файл по одноразовой ссылке (выгрузка журнала в Excel).
    func download(_ path: String) async throws -> Data {
        if NetworkWatcher.usesVPN { await TimoraEndpoints.ensureReachable(using: session) }
        try Task.checkCancellation()
        let url = AppConfig.nativeAPIBase.appending(path: path.hasPrefix("/") ? String(path.dropFirst()) : path)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(from: url)
        } catch let error as URLError where URLSession.isBeforeHTTP(error) {
            await TimoraEndpoints.ensureReachable(using: session, failed: url.baseEndpoint)
            try Task.checkCancellation()
            let preferred = TimoraEndpoints.current
            let target = preferred.baseEndpoint == url.baseEndpoint ? TimoraEndpoints.failover(from: url.baseEndpoint) : preferred
            guard let target, let retry = TimoraEndpoints.rewrite(URLRequest(url: url), to: target) else { throw error }
            (data, response) = try await session.data(for: retry)
        }
        guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else {
            throw TimoraAppError(status: (response as? HTTPURLResponse)?.statusCode ?? 0,
                                 message: "Файл не скачался — выгрузите журнал ещё раз.")
        }
        return data
    }

    /// Машинный код причины из тела ответа ({"detail": …, "code": …}); пусто, если кода нет.
    static func code(in data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = object["code"] as? String else { return "" }
        return code
    }

    static func message(from data: Data, status: Int) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let detail = object["detail"] as? String, !detail.isEmpty,
           !["unauthorized", "session token required"].contains(detail.lowercased()) {
            return detail
        }
        switch status {
        case 401: return "Сессия устарела. Перезапустите приложение."
        case 403: return "Нет доступа."
        case 404: return "Не найдено — возможно, данные уже удалили."
        case 422: return "Сервер не понял запрос. Обновите приложение."
        case 429: return "Слишком много запросов. Попробуйте через минуту."
        case 500...599: return "Сервер временно недоступен. Попробуйте позже."
        default: return "Что-то пошло не так (\(status))."
        }
    }
}
