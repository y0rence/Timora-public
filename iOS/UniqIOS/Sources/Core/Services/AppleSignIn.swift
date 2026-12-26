import AuthenticationServices
import CryptoKit
import Foundation

/// Вход через Apple: одноразовый nonce, разбор ответа и проверка состояния учётки.
///
/// Nonce и identityToken нужны, чтобы сервер мог проверить подпись Apple, когда появится
/// серверная учётная запись. Пока аккаунт локальный, токен просто сохраняется в Keychain
/// и не покидает устройство.
enum AppleSignIn {
    private static let identityTokenAccount = "timora.apple.identityToken"
    private static let nonceAccount = "timora.apple.nonce"

    /// Доступен ли вход через Apple в этой сборке.
    ///
    /// Кнопку показываем только когда у App ID включена возможность Sign in with Apple:
    /// без неё запрос всё равно завершится ошибкой, и честнее не предлагать этот путь.
    static var isAvailable: Bool {
        (Bundle.main.object(forInfoDictionaryKey: "APPLE_SIGN_IN_ENABLED") as? String) == "1"
    }

    /// Случайный nonce для запроса. Сырое значение сохраняем, в запрос уходит SHA-256.
    static func makeNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            // Резервный путь: UUID тоже даёт достаточную энтропию для одноразового nonce.
            return UUID().uuidString + UUID().uuidString
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func sha256(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func rememberNonce(_ nonce: String) {
        _ = Keychain.save(Data(nonce.utf8), account: nonceAccount)
    }

    static func storeIdentityToken(_ token: Data?) {
        guard let token else { return }
        _ = Keychain.save(token, account: identityTokenAccount)
    }

    /// JWT от Apple — понадобится серверу для проверки входа.
    /// TODO(backend): отправлять его в `POST /api/account/apple` вместе с сохранённым nonce.
    static var identityToken: String? {
        Keychain.load(account: identityTokenAccount).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func clear() {
        Keychain.delete(account: identityTokenAccount)
        Keychain.delete(account: nonceAccount)
    }

    /// Действует ли ещё Apple ID: пользователь мог отозвать доступ в настройках iOS.
    static func credentialState(for userID: String) async -> ASAuthorizationAppleIDProvider.CredentialState {
        guard !userID.isEmpty else { return .notFound }
        return await withCheckedContinuation { continuation in
            ASAuthorizationAppleIDProvider().getCredentialState(forUserID: userID) { state, _ in
                continuation.resume(returning: state)
            }
        }
    }

    /// Уведомление, которое Apple шлёт при отзыве доступа.
    static var revocationNotification: Notification.Name {
        ASAuthorizationAppleIDProvider.credentialRevokedNotification
    }

    /// Разбирает успешный ответ Apple в данные для сессии.
    static func parse(_ authorization: ASAuthorization) -> (userID: String, fullName: String?, email: String?)? {
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else { return nil }
        storeIdentityToken(credential.identityToken)
        let name = [credential.fullName?.givenName, credential.fullName?.familyName]
            .compactMap { $0 }
            .joined(separator: " ")
        return (
            userID: credential.user,
            fullName: name.isEmpty ? nil : name,
            email: credential.email
        )
    }
}
