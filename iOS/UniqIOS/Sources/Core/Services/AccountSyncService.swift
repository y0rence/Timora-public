import Foundation

/// Профиль, каким его хранит сервер: один человек — одна запись,
/// сколько бы способов входа и устройств он ни использовал.
struct RemoteProfile: Decodable, Equatable {
    let id: String
    let firstName: String
    let lastName: String
    let email: String
    let group: String
    let eiosLogin: String
    var eiosInstitution: String? = nil
    let hasEiosPassword: Bool
    let telegramId: Int?
    let telegramUsername: String
    let vkId: Int?
    let appleId: String
    /// Подключены ли Google и Яндекс ID (сами идентификаторы сервер не отдаёт). У старого сервера полей нет.
    var googleConnected: Bool? = nil
    var yandexConnected: Bool? = nil
    let hasAvatar: Bool
    /// Вуз, общие настройки и версия фото — общие с мини-аппами (profile_sync.py на сервере).
    var institution: String? = nil
    var settings: [String: SyncedSetting]? = nil
    var avatar: RemoteAvatarInfo? = nil
    /// Принятые документы (правила, политика, согласие на обработку данных). nil — аккаунт их ещё не принимал.
    var consent: RemoteConsent? = nil
    /// Язык интерфейса аккаунта: общий с мини-аппами и ботами. У старого сервера поля нет.
    var language: SyncedLanguage? = nil
    /// Почта подтверждена кодом из письма и можно ли привязать её (на сервере настроена отправка).
    /// У старого сервера полей нет — тогда почта остаётся обычным текстовым полем.
    var emailVerified: Bool? = nil
    var emailBinding: Bool? = nil

    /// Сведения о почте, если сервер их прислал.
    var emailStatus: EmailStatus? {
        guard let emailVerified, let emailBinding else { return nil }
        return EmailStatus(binding: emailBinding, verified: emailVerified)
    }

    /// Способы входа, которыми этот профиль уже подтверждён. По ним приложение
    /// показывает «подключено», даже если сейчас вошли другим способом.
    var connectedProviders: Set<AuthProvider> {
        var found: Set<AuthProvider> = []
        if telegramId != nil || !telegramUsername.isEmpty { found.insert(.telegram) }
        if vkId != nil { found.insert(.vk) }
        if !appleId.isEmpty { found.insert(.apple) }
        if googleConnected == true { found.insert(.google) }
        if yandexConnected == true { found.insert(.yandex) }
        if !eiosLogin.isEmpty { found.insert(.eios) }
        // Почта становится способом входа, только когда подтверждена кодом из письма.
        if emailVerified == true, !email.isEmpty { found.insert(.email) }
        return found
    }
}

/// Почта аккаунта по данным сервера: настроена ли отправка писем и подтверждён ли текущий адрес.
struct EmailStatus: Equatable {
    var binding: Bool
    var verified: Bool
}

/// Общая настройка из аккаунта: значение и когда его поменяли (секунды с 1970).
struct SyncedSetting: Decodable, Equatable {
    let value: Bool
    let at: Double
}

/// Выбор языка в аккаунте: код («en») или пустая строка — «как на телефоне»; и когда выбрали (секунды с 1970).
struct SyncedLanguage: Decodable, Equatable {
    let value: String
    let at: Double
}

/// Согласие, записанное на аккаунт (`profile_sync.record_consent`): версия документов и когда приняли.
struct RemoteConsent: Decodable, Equatable {
    var version: String? = nil
    var at: Double? = nil
}

/// Документы, которые принимают при входе: правила, политика конфиденциальности и согласие на обработку данных.
/// Те же коды и версия, что в Android (`ConsentPolicy`) — сервер требует принять все сразу.
enum ConsentPolicy {
    static let version = "2026-10-13"
    static let documents = ["terms", "privacy", "personal-data"]
    static let terms = URL(string: "https://mytimora.ru/terms")!
    static let privacy = URL(string: "https://mytimora.ru/privacy")!

    enum Decision: Equatable { case ask, skip, skipAndUpload }

    /// Главное правило: знакомый аккаунт (сервер знает о согласии) не спрашиваем, даже после выхода из всех входов.
    /// Отметка на телефоне — подстраховка, если сервер отметку не вернул.
    static func decide(serverHasConsent: Bool, localAccountId: String, profileId: String) -> Decision {
        if serverHasConsent { return .skip }
        if !localAccountId.isEmpty, localAccountId == profileId { return .skipAndUpload }
        return .ask
    }
}

/// Фото профиля в аккаунте: версия (время изменения) и откуда оно («upload», «telegram», «vk», «removed»).
struct RemoteAvatarInfo: Decodable, Equatable {
    var version: Double = 0
    var source: String = ""
}

/// Чем подтверждён вход и на каком устройстве.
struct AccountIdentity: Equatable {
    let deviceId = TimoraDeviceID.current
    var telegramId: Int?
    var telegramUsername: String = ""
    var vkId: Int?
    var appleId: String = ""
    var eiosLogin: String = ""
}

/// Что отправляем в профиль. Пустые поля сервер не затирает.
struct AccountProfileUpdate: Equatable {
    var firstName: String = ""
    var lastName: String = ""
    var email: String = ""
    var group: String = ""
    /// Вуз группы — чтобы в мини-аппе открылось расписание того же вуза.
    var institution: String = ""
    /// Пароль ЭИОС уходит на сервер только с явного согласия студента.
    var eiosPassword: String = ""
    var forgetEiosPassword = false
}

enum AccountSyncError: LocalizedError, Equatable {
    case notFound
    case badResponse
    case server(Int)

    var errorDescription: String? {
        switch self {
        case .notFound: return "Профиль на сервере не найден."
        case .badResponse: return "Сервер вернул неизвестный ответ."
        case .server(let code): return "Сервер профиля недоступен (код \(code))."
        }
    }
}

/// Отказ при привязке почты. В отличие от остальных запросов профиля, причина приходит с сервера
/// уже словами для человека («Код неверный…») — её и показываем вместо «код 400».
enum EmailBindingError: LocalizedError {
    case refused(String)
    case server(Int)

    var errorDescription: String? {
        switch self {
        case .refused(let message): return message
        case .server(let code): return "Сервер недоступен (код \(code)). Попробуйте ещё раз."
        }
    }
}

protocol AccountSyncService: AnyObject {
    @discardableResult
    func sync(identity: AccountIdentity, profile: AccountProfileUpdate) async throws -> RemoteProfile
    func fetch(identity: AccountIdentity) async throws -> RemoteProfile?
    func forget(identity: AccountIdentity) async throws
    /// Записать на аккаунт, что человек принял документы. true — сервер подтвердил.
    func acceptConsent(identity: AccountIdentity) async throws -> Bool
    /// Привязка почты: выслать на адрес код из письма. false — адрес уже подтверждён, письма не было.
    func sendEmailCode(identity: AccountIdentity, email: String) async throws -> Bool
    /// Привязка почты: сверить код. Сервер сохраняет адрес в профиль и возвращает его целиком.
    func confirmEmail(identity: AccountIdentity, email: String, code: String) async throws -> RemoteProfile
}

extension AccountSyncService {
    func acceptConsent(identity: AccountIdentity) async throws -> Bool { true }
    func sendEmailCode(identity: AccountIdentity, email: String) async throws -> Bool { throw AccountSyncError.server(501) }
    func confirmEmail(identity: AccountIdentity, email: String, code: String) async throws -> RemoteProfile {
        throw AccountSyncError.server(501)
    }
}

/// Синхронизация с `POST /api/account/*`.
///
/// Пароль ЭИОС отправляется только если студент включил это в настройках: на сервере он
/// лежит зашифрованным и нужен, чтобы оценки работали в мини-аппах, где Keychain нет.
final class BackendAccountSyncService: AccountSyncService {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    @discardableResult
    func sync(identity: AccountIdentity, profile: AccountProfileUpdate) async throws -> RemoteProfile {
        guard await SessionToken.ensure(using: session) != nil else { throw AccountSyncError.server(503) }
        var body = identityBody(identity)
        body["first_name"] = profile.firstName
        body["last_name"] = profile.lastName
        body["email"] = profile.email
        body["group"] = profile.group
        if !profile.institution.isEmpty { body["institution"] = profile.institution }
        if !profile.eiosPassword.isEmpty { body["eios_password"] = profile.eiosPassword }
        if profile.forgetEiosPassword { body["forget_eios_password"] = true }
        return try await post(path: "api/account/sync", body: body)
    }

    func fetch(identity: AccountIdentity) async throws -> RemoteProfile? {
        guard await SessionToken.ensure(using: session) != nil else { throw AccountSyncError.server(503) }
        do {
            return try await post(path: "api/account/me", body: identityBody(identity))
        } catch AccountSyncError.notFound {
            return nil
        }
    }

    func forget(identity: AccountIdentity) async throws {
        guard await SessionToken.ensure(using: session) != nil else { throw AccountSyncError.server(503) }
        struct Ok: Decodable { let ok: Bool }
        let _: Ok = try await post(path: "api/account/forget", body: identityBody(identity))
    }

    func acceptConsent(identity: AccountIdentity) async throws -> Bool {
        guard await SessionToken.ensure(using: session) != nil else { throw AccountSyncError.server(503) }
        struct Answer: Decodable { let consent: RemoteConsent? }
        let answer: Answer = try await post(path: "api/account/consent", body: [
            "device_id": identity.deviceId, "version": ConsentPolicy.version, "documents": ConsentPolicy.documents,
        ])
        return answer.consent != nil
    }

    func sendEmailCode(identity: AccountIdentity, email: String) async throws -> Bool {
        struct Started: Decodable { let sent: Bool }
        // Письмо отправляется, пока идёт запрос, — даём серверу больше обычных 20 секунд.
        let answer: Started = try await post(path: "api/account/email/start", body: emailBody(identity, email: email),
                                             timeout: 30, explained: true)
        return answer.sent
    }

    func confirmEmail(identity: AccountIdentity, email: String, code: String) async throws -> RemoteProfile {
        try await post(path: "api/account/email/confirm", body: emailBody(identity, email: email, code: code),
                       timeout: 30, explained: true)
    }

    private func identityBody(_ identity: AccountIdentity) -> [String: Any] {
        var body: [String: Any] = ["device_id": identity.deviceId]
        if let telegramId = identity.telegramId { body["telegram_id"] = telegramId }
        if !identity.telegramUsername.isEmpty { body["telegram_username"] = identity.telegramUsername }
        if let vkId = identity.vkId { body["vk_id"] = vkId }
        if !identity.appleId.isEmpty { body["apple_id"] = identity.appleId }
        if !identity.eiosLogin.isEmpty { body["eios_login"] = identity.eiosLogin }
        return body
    }

    private func emailBody(_ identity: AccountIdentity, email: String, code: String? = nil) -> [String: Any] {
        var body = identityBody(identity)
        body["email"] = email
        if let code { body["code"] = code }
        return body
    }

    private func post<Response: Decodable>(path: String, body: [String: Any], timeout: TimeInterval = 20,
                                           explained: Bool = false) async throws -> Response {
        var request = URLRequest(url: AppConfig.nativeAPIBase.appending(path: path))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.authorizeTimora()
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.timoraData(for: request)
        guard let http = response as? HTTPURLResponse else { throw AccountSyncError.badResponse }
        if http.statusCode == 404 { throw AccountSyncError.notFound }
        guard 200..<300 ~= http.statusCode else {
            if explained, 400..<500 ~= http.statusCode, let detail = refusal(in: data) {
                throw EmailBindingError.refused(detail)
            }
            throw AccountSyncError.server(http.statusCode)
        }
        return try JSONDecoder().decode(Response.self, from: data)
    }

    /// Причина отказа текстом. Ответ проверки полей — список, его не берём: там «value_error» машинными словами.
    private func refusal(in data: Data) -> String? {
        struct Detail: Decodable { let detail: String? }
        guard let detail = (try? JSONDecoder().decode(Detail.self, from: data))?.detail else { return nil }
        return detail.isEmpty ? nil : detail
    }
}

/// Настройки синхронизации. Пароль ЭИОС хранится на сервере зашифрованным по умолчанию —
/// как и в мини-аппах: иначе в Telegram и ВК оценки пришлось бы открывать вводом пароля.
/// Выключить можно в Настройках → Аккаунт; тогда пароль останется только в Keychain.
enum ProfileSyncSettings {
    private static let passwordKey = "timora.sync.storeEiosPassword"

    static var storePasswordOnServer: Bool {
        get { UserDefaults.standard.object(forKey: passwordKey) == nil ? true : UserDefaults.standard.bool(forKey: passwordKey) }
        set { UserDefaults.standard.set(newValue, forKey: passwordKey) }
    }
}
