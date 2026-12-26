import AuthenticationServices
import Foundation
import UIKit

/// Итог подтверждённого входа через Google, Яндекс ID или Apple: кто вошёл и весь его профиль Timora.
struct SocialSignInResult: Equatable {
    let provider: AuthProvider
    /// Идентификатор человека у провайдера (sub Google/Apple, id Яндекса).
    let subject: String
    let firstName: String
    let lastName: String
    let email: String
    /// Аккаунт с этим входом уже был — в `profile` пришли его вуз, группа, имя и подключения.
    let existing: Bool
    let profile: RemoteProfile?

    var fullName: String {
        [firstName, lastName].filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// Вход через Google и Яндекс ID и серверная проверка входа через Apple.
///
/// Google и Яндекс — веб-вход через наш сервер (`python_backend/social_auth.py`): приложение просит у сервера
/// адрес страницы входа, открывает его в системном окне, провайдер возвращает браузер на сервер, а сервер —
/// в приложение (`timora://oauth/<провайдер>?state&code`). Секреты Google и Яндекса есть только на сервере.
/// Привязка к аккаунту — в `POST /api/oauth/finish`, с одноразовым кодом и токеном этого устройства.
///
/// Apple: identityToken и сырой nonce уходят на сервер, он проверяет подпись Apple. Только так вход через Apple
/// на новом телефоне открывает уже существующий профиль.
enum SocialSignIn {
    enum Purpose: String {
        /// Вход в приложение: если аккаунт уже есть, открывается он.
        case signin
        /// Подключение из профиля: способ входа добавляется к текущему аккаунту.
        case link
    }

    enum Error: LocalizedError, Equatable {
        case cancelled
        /// Сервер ещё не умеет этот вход (старая версия или провайдер не настроен).
        case unavailable(String)
        /// Провайдер или сервер отверг вход (подпись, чужое устройство) — продолжать нельзя.
        case rejected(String)
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .cancelled: return nil
            case .unavailable(let text), .rejected(let text), .failed(let text): return text
            }
        }
    }

    // MARK: Google и Яндекс

    @MainActor
    static func signIn(_ provider: AuthProvider, purpose: Purpose = .signin) async throws -> SocialSignInResult {
        guard provider == .google || provider == .yandex else { throw Error.failed("Этот способ входа здесь не поддерживается.") }
        guard await SessionToken.ensure() != nil else {
            throw Error.failed("Нет связи с сервером Timora. Проверьте интернет и попробуйте ещё раз.")
        }
        struct Start: Decodable { let url: String; let state: String; let callbackScheme: String? }
        let start: Start = try await post("api/oauth/start", [
            "device_id": TimoraDeviceID.current, "provider": provider.rawValue, "purpose": purpose.rawValue,
        ], provider: provider)
        guard let url = URL(string: start.url) else { throw Error.failed("Сервер прислал неверный адрес входа.") }

        let callback = try await authenticate(url: url, scheme: start.callbackScheme ?? "timora")
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == start.state else { throw Error.failed("Ответ входа не прошёл проверку — попробуйте ещё раз.") }
        if let error = value("error") {
            if error == "cancelled" { throw Error.cancelled }
            throw Error.failed("Не удалось войти через \(provider.title). Попробуйте ещё раз.")
        }
        return try await finish(state: start.state, code: value("code") ?? "", provider: provider)
    }

    private static func finish(state: String, code: String, provider: AuthProvider) async throws -> SocialSignInResult {
        let response: Response = try await post("api/oauth/finish", [
            "device_id": TimoraDeviceID.current, "state": state, "code": code,
        ], provider: provider)
        return response.result(fallback: provider)
    }

    // MARK: Apple

    /// Проверка входа через Apple на сервере. `nonce` — сырое значение, в запрос к Apple ушёл его SHA-256.
    static func verifyApple(identityToken: String, nonce: String, firstName: String = "", lastName: String = "",
                            email: String = "", purpose: Purpose = .signin) async throws -> SocialSignInResult {
        guard await SessionToken.ensure() != nil else {
            throw Error.unavailable("Нет связи с сервером Timora.")
        }
        let response: Response = try await post("api/auth/apple", [
            "device_id": TimoraDeviceID.current, "identity_token": identityToken, "nonce": nonce,
            "first_name": firstName, "last_name": lastName, "email": email, "purpose": purpose.rawValue,
        ], provider: .apple)
        return response.result(fallback: .apple)
    }

    // MARK: Какие входы уже работают

    /// Google и Яндекс, которые сервер уже умеет (у него есть ключи провайдера). nil — сервер не ответил
    /// или он старый (без `/api/auth/providers`): тогда кнопки не показываем, чтобы не вести в тупик.
    static func availableProviders() async -> Set<AuthProvider>? {
        guard await SessionToken.ensure() != nil else { return nil }
        await TimoraEndpoints.ensureReachable()
        var request = URLRequest(url: AppConfig.nativeAPIBase.appending(path: "api/auth/providers"))
        request.timeoutInterval = 15
        request.authorizeTimora()
        guard let (data, response) = try? await URLSession.shared.timoraData(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let flags = try? JSONDecoder().decode([String: Bool].self, from: data) else { return nil }
        return Set([AuthProvider.google, .yandex].filter { flags[$0.rawValue] == true })
    }

    // MARK: Отключение

    /// Отключает Google, Яндекс или Apple от профиля. Возвращает обновлённый профиль.
    static func unlink(_ provider: AuthProvider) async throws -> RemoteProfile? {
        guard await SessionToken.ensure() != nil else { throw Error.failed("Нет связи с сервером Timora.") }
        struct Unlinked: Decodable { let profile: RemoteProfile? }
        let response: Unlinked = try await post("api/account/unlink", [
            "device_id": TimoraDeviceID.current, "provider": provider.rawValue,
        ], provider: provider)
        return response.profile
    }

    // MARK: Сеть

    private struct ErrorDetail: Decodable { let detail: String? }

    private struct Response: Decodable {
        let provider: String?
        let subject: String
        let firstName: String?
        let lastName: String?
        let email: String?
        let existing: Bool?
        let profile: RemoteProfile?

        func result(fallback: AuthProvider) -> SocialSignInResult {
            SocialSignInResult(
                provider: provider.flatMap(AuthProvider.init(rawValue:)) ?? fallback,
                subject: subject,
                firstName: firstName ?? "",
                lastName: lastName ?? "",
                email: email ?? "",
                existing: existing ?? false,
                profile: profile
            )
        }
    }

    private static func post<Result: Decodable>(_ path: String, _ body: [String: String],
                                                provider: AuthProvider) async throws -> Result {
        // Без VPN соединение с сервером в Нидерландах бывает отброшено по пути — вход ушёл бы в таймаут на 30 с.
        await TimoraEndpoints.ensureReachable()
        var request = URLRequest(url: AppConfig.nativeAPIBase.appending(path: path))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.authorizeTimora()
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.timoraData(for: request)
        } catch {
            throw Error.failed("Нет связи с сервером Timora. Проверьте интернет и попробуйте ещё раз.")
        }
        guard let http = response as? HTTPURLResponse else { throw Error.failed("Нет ответа сервера.") }
        guard 200..<300 ~= http.statusCode else {
            let detail = (try? JSONDecoder().decode(ErrorDetail.self, from: data))?.detail
            // 404 — сервер ещё не обновлён; 503 — вход через этого провайдера на сервере не настроен.
            // Текст сервера показываем, только если он написан для человека (по-русски), а не служебный.
            let readable = detail.flatMap { $0.range(of: "[А-Яа-яЁё]", options: .regularExpression) != nil ? $0 : nil }
            if http.statusCode == 404 || http.statusCode == 503 {
                // Сервер ещё без этого входа (не выложен или нет ключей провайдера): говорим по-человечески.
                throw Error.unavailable("Вход через \(provider.title) подключается и скоро заработает. "
                                        + "Пока войдите другим способом — потом \(provider.title) можно будет подключить в профиле.")
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                throw Error.rejected(readable ?? "\(provider.title) не подтвердил вход. Попробуйте ещё раз.")
            }
            throw Error.failed(readable ?? "Не удалось войти через \(provider.title) (код \(http.statusCode)).")
        }
        do {
            return try JSONDecoder().decode(Result.self, from: data)
        } catch {
            throw Error.failed("Сервер вернул неизвестный ответ.")
        }
    }

    // MARK: Системное окно входа

    @MainActor
    private static func authenticate(url: URL, scheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let completion: ASWebAuthenticationSession.CompletionHandler = { callbackURL, error in
                if let callbackURL {
                    continuation.resume(returning: callbackURL)
                } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    continuation.resume(throwing: Error.cancelled)
                } else {
                    continuation.resume(throwing: Error.failed("Окно входа закрылось с ошибкой. Попробуйте ещё раз."))
                }
            }
            let session: ASWebAuthenticationSession
            if #available(iOS 17.4, *) {
                session = ASWebAuthenticationSession(url: url, callback: .customScheme(scheme), completionHandler: completion)
            } else {
                session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme, completionHandler: completion)
            }
            session.presentationContextProvider = WindowAnchor.shared
            // Общие cookie с Safari: если человек уже вошёл в Google или Яндекс, пароль вводить не придётся.
            session.prefersEphemeralWebBrowserSession = false
            if !session.start() {
                continuation.resume(throwing: Error.failed("Не удалось открыть окно входа."))
            }
        }
    }

    /// Окно, над которым показывается системный вход.
    private final class WindowAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
        static let shared = WindowAnchor()

        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            MainActor.assumeIsolated { keyWindow() }
        }
    }
}

/// Системный запрос Sign in with Apple без стандартной кнопки: на экране входа Apple — такой же круглый знак,
/// как остальные сервисы (логотип Apple на чёрном или белом круге — вариант из Human Interface Guidelines).
final class AppleAuthorizationFlow: NSObject, ASAuthorizationControllerDelegate,
                                    ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<ASAuthorization, Swift.Error>?
    /// ASAuthorizationController держит делегата слабо — живём, пока идёт запрос.
    private static var running: AppleAuthorizationFlow?

    @MainActor
    static func run(scopes: [ASAuthorization.Scope], nonce: String) async throws -> ASAuthorization {
        let flow = AppleAuthorizationFlow()
        running = flow
        defer { running = nil }
        return try await withCheckedThrowingContinuation { continuation in
            flow.continuation = continuation
            let request = ASAuthorizationAppleIDProvider().createRequest()
            request.requestedScopes = scopes
            request.nonce = AppleSignIn.sha256(nonce)
            AppleSignIn.rememberNonce(nonce)
            let controller = ASAuthorizationController(authorizationRequests: [request])
            controller.delegate = flow
            controller.presentationContextProvider = flow
            controller.performRequests()
        }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        continuation?.resume(returning: authorization)
        continuation = nil
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Swift.Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        MainActor.assumeIsolated { keyWindow() }
    }
}

@MainActor
private func keyWindow() -> ASPresentationAnchor {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let active = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    return active?.keyWindow ?? active?.windows.first ?? ASPresentationAnchor()
}
