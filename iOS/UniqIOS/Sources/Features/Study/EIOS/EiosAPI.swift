import Foundation
import UIKit

/// Ошибка сервера с текстом для студента и кодом для экрана («needpassword», «login», «auth»).
struct EiosAPIError: LocalizedError, Equatable {
    let status: Int
    let code: String
    let message: String

    var errorDescription: String? { message }

    /// Сессия ЭИОС отозвана — нужно войти в ЭИОС заново (пароль сменился на сайте).
    var needsLogin: Bool { code == "login" || status == 401 }
    var mobileAccessRestricted: Bool {
        status == 403 && (code == "eios_mobile_api_closed" || code == "eios_no_access")
    }

    static func describe(_ error: Error) -> String {
        if let eios = error as? EiosAPIError { return eios.message }
        if error is CancellationError { return "" }
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .networkConnectionLost: return "Нет соединения с интернетом."
            case .timedOut: return "ЭИОС долго не отвечает. Попробуйте ещё раз."
            case .cancelled: return ""
            default: return "Не удалось связаться с сервером."
            }
        }
        return "Не удалось загрузить. Попробуйте ещё раз."
    }
}

/// Запросы к курсам ЭИОС через бэкенд Timora: сервер сам ходит в eios.sibsutis.ru через свои
/// прокси и отдаёт готовые данные, поэтому приложению не нужен доступ к сайту вуза.
struct EiosAPI {
    var credentials: SibsutisCredentials
    var institution: String
    var session: URLSession

    /// ЭИОС отвечает медленно (резидентский прокси, обход курсов) — как у оценок и справок.
    static let timeout: TimeInterval = 95

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = timeout + 5
        configuration.timeoutIntervalForResource = timeout + 15
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration)
        NetworkWatcher.flushOnChange(session)
        return session
    }

    private func body(_ extra: [String: Any]) -> [String: Any] {
        ["login": credentials.login, "password": credentials.password, "institution": institution]
            .merging(extra) { _, new in new }
    }

    func post<T: Decodable>(_ path: String, _ extra: [String: Any] = [:]) async throws -> T {
        var request = URLRequest(url: AppConfig.nativeAPIBase.appending(path: "api/eios/\(path)"))
        request.httpMethod = "POST"
        request.timeoutInterval = Self.timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.authorizeTimora()
        request.httpBody = try JSONSerialization.data(withJSONObject: body(extra))
        let (data, response) = try await session.timoraData(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard 200..<300 ~= http.statusCode else { throw Self.error(from: data, status: http.statusCode) }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw EiosAPIError(status: 200, code: "decode", message: "Сервер ответил непонятно. Обновите приложение.")
        }
    }

    static func error(from data: Data, status: Int) -> EiosAPIError {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let detail = object?["detail"] as? String ?? ""
        let code = object?["code"] as? String ?? ""
        if ["unauthorized", "session token required"].contains(detail.lowercased()) {
            return EiosAPIError(status: status, code: "session", message: "Сессия устарела. Перезапустите приложение.")
        }
        return EiosAPIError(status: status, code: code, message: detail.isEmpty ? fallbackMessage(status) : detail)
    }

    private static func fallbackMessage(_ status: Int) -> String {
        switch status {
        case 401: return "ЭИОС не принял логин или пароль."
        case 403: return "Нет доступа к курсам ЭИОС."
        case 404: return "Не найдено — возможно, материал удалили."
        case 429: return "Слишком много запросов. Попробуйте через минуту."
        case 500...: return "ЭИОС сейчас не отвечает. Попробуйте позже."
        default: return "Не удалось загрузить. Попробуйте ещё раз."
        }
    }

    // MARK: Файлы

    /// Файл курса через прокси. Подписанная ссылка работает без токена — её же видит WebView.
    func download(_ link: String, progress: ((Double) -> Void)? = nil) async throws -> Data {
        guard let url = Self.resolve(link) else {
            throw EiosAPIError(status: 404, code: "file", message: "Ссылка на файл устарела — откройте материал заново.")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        if let progress {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else {
                throw Self.fileError((response as? HTTPURLResponse)?.statusCode ?? 0)
            }
            let expected = http.expectedContentLength
            var data = Data()
            if expected > 0 { data.reserveCapacity(Int(expected)) }
            for try await byte in bytes {
                data.append(byte)
                if data.count % 262_144 == 0, expected > 0 { progress(Double(data.count) / Double(expected)) }
            }
            return data
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else {
            throw Self.fileError((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return data
    }

    private static func fileError(_ status: Int) -> EiosAPIError {
        status == 410
            ? EiosAPIError(status: status, code: "file", message: "Вход в ЭИОС устарел. Обновите список работ и откройте файл снова.")
            : EiosAPIError(status: status, code: "file", message: "Файл недоступен — откройте материал заново.")
    }

    /// Адрес файла: относительные ссылки (/api/mini/eios/file/…) — на тот сервер Timora,
    /// который выбран сейчас; остальное — только https.
    static func resolve(_ link: String, base: URL = AppConfig.nativeAPIBase) -> URL? {
        if link.hasPrefix("/api/mini/eios/file/") { return URL(string: base.absoluteString + link) }
        guard let url = URL(string: link), url.scheme == "https" else { return nil }
        return url
    }
}
