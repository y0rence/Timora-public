import AuthenticationServices
import CryptoKit
import Foundation

/// Вход через VK ID (OAuth 2.1 + PKCE).
///
/// Клиент открывает страницу VK ID в `ASWebAuthenticationSession`, получает код и отдаёт его
/// нашему бэкенду (`POST /api/vk/exchange`). Обмен кода на токен делает сервер — `client_secret`
/// в приложении не хранится.
///
/// Требуется идентификатор приложения VK: ключ `VK_APP_ID` в Info.plist (не секрет).
/// Схема редиректа `vk<APP_ID>://` должна быть зарегистрирована в CFBundleURLTypes.
enum VKAuth {

    struct Profile: Equatable {
        let userId: Int
        let firstName: String
        let lastName: String
        let subscribed: Bool
        let subscriptionVerifiable: Bool
        /// Профиль Timora этого аккаунта (новый сервер отдаёт его прямо в ответе на вход).
        var account: RemoteProfile? = nil

        var fullName: String {
            [firstName, lastName].filter { !$0.isEmpty }.joined(separator: " ")
        }
    }

    enum Error: LocalizedError {
        case notConfigured
        case cancelled
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .notConfigured:
                return "Вход через ВКонтакте не настроен: не задан VK_APP_ID."
            case .cancelled:
                return nil
            case .failed(let text):
                return text
            }
        }
    }

    /// Идентификатор приложения VK из Info.plist.
    static var appID: String {
        let value = Bundle.main.object(forInfoDictionaryKey: "VK_APP_ID") as? String ?? ""
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var isConfigured: Bool { !appID.isEmpty }

    static var redirectScheme: String { "vk\(appID)" }
    static var redirectURI: String { "\(redirectScheme)://vk.com/blank.html" }

    /// Полный цикл входа: авторизация в VK ID → обмен кода на профиль через наш бэкенд.
    @MainActor
    static func signIn(presentationAnchor: ASPresentationAnchor?) async throws -> Profile {
        guard isConfigured else { throw Error.notConfigured }

        let verifier = makeCodeVerifier()
        let challenge = codeChallenge(for: verifier)
        let state = UUID().uuidString

        var components = URLComponents(string: "https://id.vk.com/authorize")!
        components.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: appID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: "vkid.personal_info"),
        ]
        guard let url = components.url else { throw Error.failed("Не удалось собрать адрес авторизации.") }

        let callback = try await authenticate(url: url, anchor: presentationAnchor)
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard Set(items.map(\.name)).count == items.count, value("state") == state else {
            throw Error.failed("Ответ VK ID не прошёл проверку.")
        }

        if let error = value("error") {
            throw Error.failed(value("error_description") ?? error)
        }
        guard let code = value("code") else { throw Error.failed("VK ID не вернул код авторизации.") }
        guard let device = value("device_id"), !device.isEmpty else {
            throw Error.failed("VK ID не вернул идентификатор устройства. Повторите вход.")
        }
        return try await exchange(code: code, verifier: verifier, vkDeviceID: device, state: state)
    }

    // MARK: - Внутреннее

    @MainActor
    private static func authenticate(url: URL, anchor: ASPresentationAnchor?) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: redirectScheme
            ) { callbackURL, error in
                if let callbackURL {
                    continuation.resume(returning: callbackURL)
                    return
                }
                if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    continuation.resume(throwing: Error.cancelled)
                    return
                }
                continuation.resume(throwing: Error.failed(error?.localizedDescription ?? "Вход через ВКонтакте не удался."))
            }
            session.presentationContextProvider = AnchorProvider.shared(anchor)
            session.prefersEphemeralWebBrowserSession = false
            if !session.start() {
                continuation.resume(throwing: Error.failed("Не удалось открыть окно VK ID."))
            }
        }
    }

    private static func exchange(code: String, verifier: String, vkDeviceID: String, state: String) async throws -> Profile {
        guard await SessionToken.ensure() != nil else { throw Error.failed("Не удалось открыть сессию. Повторите вход.") }
        await TimoraEndpoints.ensureReachable()
        var request = URLRequest(url: AppConfig.nativeAPIBase.appending(path: "api/vk/exchange"))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.authorizeTimora()
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "code": code,
            "code_verifier": verifier,
            "redirect_uri": redirectURI,
            // Идентификатор устройства Timora — чтобы привязка сразу досталась этому телефону.
            "device_id": TimoraDeviceID.current,
            "vk_device_id": vkDeviceID,
            "state": state,
        ])

        let (data, response) = try await URLSession.shared.timoraData(for: request)
        guard let http = response as? HTTPURLResponse else { throw Error.failed("Нет ответа сервера.") }
        guard 200..<300 ~= http.statusCode else {
            struct Detail: Decodable { let detail: String? }
            let detail = (try? JSONDecoder().decode(Detail.self, from: data))?.detail
            throw Error.failed(detail ?? "Сервер отклонил вход через ВКонтакте (код \(http.statusCode)).")
        }

        struct Response: Decodable {
            let userId: Int
            let firstName: String
            let lastName: String
            let subscribed: Bool
            let subscriptionVerifiable: Bool
            let profile: RemoteProfile?
        }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        return Profile(
            userId: decoded.userId,
            firstName: decoded.firstName,
            lastName: decoded.lastName,
            subscribed: decoded.subscribed,
            subscriptionVerifiable: decoded.subscriptionVerifiable,
            account: decoded.profile
        )
    }

    private static func makeCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 64)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            return UUID().uuidString + UUID().uuidString
        }
        return base64URL(Data(bytes))
    }

    private static func codeChallenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Держит якорь презентации для веб-сессии VK ID.
    private final class AnchorProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
        private static var instance: AnchorProvider?
        private let anchor: ASPresentationAnchor?

        private init(anchor: ASPresentationAnchor?) { self.anchor = anchor }

        static func shared(_ anchor: ASPresentationAnchor?) -> AnchorProvider {
            let provider = AnchorProvider(anchor: anchor)
            instance = provider          // ASWebAuthenticationSession держит provider слабо
            return provider
        }

        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            if let anchor { return anchor }
            let scene = UIApplication.shared.connectedScenes.first { $0.activationState == .foregroundActive } as? UIWindowScene
            return scene?.keyWindow ?? ASPresentationAnchor()
        }
    }
}
