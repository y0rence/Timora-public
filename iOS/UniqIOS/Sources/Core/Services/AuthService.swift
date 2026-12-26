import Foundation

/// Способ входа в Timora.
enum AuthProvider: String, Codable, CaseIterable, Identifiable {
    case eios
    case email
    case telegram
    case vk
    case apple
    /// Google и Яндекс ID — веб-вход через сервер Timora (SocialSignIn).
    case google
    case yandex
    /// Вход без данных: расписание и поиск группы работают сразу, а личные
    /// разделы (оценки, справки) просят подключить ЭИОС или соцсеть.
    case guest

    var id: String { rawValue }

    var title: String {
        switch self {
        case .eios: return "ЭИОС"
        case .email: return "Почта"
        case .telegram: return "Telegram"
        case .vk: return "ВКонтакте"
        case .apple: return "Apple"
        case .google: return "Google"
        case .yandex: return "Яндекс ID"
        case .guest: return "Без регистрации"
        }
    }

    var subtitle: String {
        switch self {
        case .email: return "Одноразовый код из письма"
        case .eios: return "Логин и пароль от сайта вуза — сразу подтянутся оценки и справки"
        case .telegram: return "Подтверждение в боте и подписка на канал Timora"
        case .vk: return "Вход через VK ID и подписка на сообщество Timora"
        case .apple: return "Быстрый вход через Apple ID"
        case .google: return "Вход через аккаунт Google"
        case .yandex: return "Вход через Яндекс ID"
        case .guest: return "Сразу к расписанию — данные вводить не нужно"
        }
    }

    var systemImage: String {
        switch self {
        case .eios: return "graduationcap"
        case .email: return "envelope"
        case .telegram: return "paperplane"
        case .vk: return "person.2.wave.2"
        case .apple: return "apple.logo"
        case .google: return "g.circle"
        case .yandex: return "y.circle"
        case .guest: return "figure.walk"
        }
    }
}

/// Аккаунт студента. Личность подтверждается провайдером входа,
/// имя и фамилию студент указывает сам на следующем шаге.
struct TimoraAccount: Codable, Equatable {
    var id: String
    var provider: AuthProvider
    /// Логин ЭИОС / username Telegram / идентификатор Apple, Google или Яндекса.
    var identity: String
    var firstName: String
    var lastName: String
    var email: String

    init(
        id: String = UUID().uuidString,
        provider: AuthProvider,
        identity: String,
        firstName: String = "",
        lastName: String = "",
        email: String = ""
    ) {
        self.id = id
        self.provider = provider
        self.identity = identity
        self.firstName = firstName
        self.lastName = lastName
        self.email = email
    }

    /// Профиль заполнен, если известно хотя бы имя. Гость проходит дальше без него —
    /// смысл гостевого входа в том, чтобы ничего не вводить.
    var isProfileComplete: Bool {
        provider == .guest || !firstName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Личные разделы (оценки, справки, синхронизация) требуют подтверждённой личности.
    var isGuest: Bool { provider == .guest }

    var fullName: String {
        [firstName, lastName]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    var displayName: String {
        if !fullName.isEmpty { return fullName }
        return provider == .guest ? "Гость" : "Студент"
    }

    var initials: String {
        let parts = [firstName, lastName].compactMap { $0.trimmingCharacters(in: .whitespaces).first }
        if !parts.isEmpty { return String(parts).uppercased() }
        return provider == .guest ? "Г" : "С"
    }

    /// Подпись под именем в профиле: чем именно подтверждён вход.
    var providerSubtitle: String {
        switch provider {
        case .email: return email.isEmpty ? "Вход по почте" : email
        case .eios: return identity.isEmpty ? "Вход через ЭИОС" : "ЭИОС · \(identity)"
        case .telegram: return identity.isEmpty ? "Вход через Telegram" : "Telegram · @\(identity)"
        case .vk: return identity.isEmpty ? "Вход через ВКонтакте" : "ВКонтакте · \(identity)"
        case .apple: return email.isEmpty ? "Вход через Apple" : email
        case .google: return email.isEmpty ? "Вход через Google" : "Google · \(email)"
        case .yandex: return email.isEmpty ? "Вход через Яндекс ID" : "Яндекс ID · \(email)"
        case .guest: return "Без регистрации"
        }
    }
}

enum AuthError: LocalizedError, Equatable {
    case emptyName
    case providerFailed(String)
    /// Серверная учётная запись ещё не реализована на бэкенде.
    case notImplemented

    var errorDescription: String? {
        switch self {
        case .emptyName: return "Введите имя."
        case .providerFailed(let text): return text
        case .notImplemented: return "Серверная авторизация ещё не подключена."
        }
    }
}

/// Абстракция авторизации: экраны знают только про неё.
protocol AuthService: AnyObject {
    var currentAccount: TimoraAccount? { get }
    /// Завершает вход после того, как провайдер подтвердил личность.
    func signIn(provider: AuthProvider, identity: String, email: String?, suggestedName: String?) async throws -> TimoraAccount
    func updateProfile(firstName: String, lastName: String, email: String?) throws -> TimoraAccount
    func signOut()
}

/// Локальный аккаунт: личность подтверждается провайдером (ЭИОС/Telegram/Apple),
/// а сам профиль хранится на устройстве.
///
/// Учётной записи на бэкенде пока нет: `python_backend/native_api.py` умеет проверять
/// логин ЭИОС (`POST /api/auth/check`) и привязывать Telegram (`/api/telegram/*`), но
/// своих аккаунтов не заводит. Пароль ЭИОС хранится отдельно, в Keychain
/// (`SecureCredentialStore`), и сюда не попадает.
///
/// TODO(backend): когда появится `POST /api/account/*`, добавить синхронизацию профиля
/// между устройствами — экраны менять не придётся.
final class LocalAuthService: AuthService {
    private(set) var currentAccount: TimoraAccount? {
        get { AccountStorage.load() }
        set { AccountStorage.save(newValue) }
    }

    func signIn(
        provider: AuthProvider,
        identity: String,
        email: String?,
        suggestedName: String?
    ) async throws -> TimoraAccount {
        var account = currentAccount.map { existing -> TimoraAccount in
            var updated = existing
            updated.provider = provider
            updated.identity = identity
            return updated
        } ?? TimoraAccount(provider: provider, identity: identity)

        if let email, !email.isEmpty {
            account.email = email
        }
        // Имя из Apple ID подставляем как черновик — студент подтвердит его на следующем шаге.
        if let suggestedName, account.firstName.isEmpty {
            let parts = suggestedName.split(separator: " ").map(String.init)
            account.firstName = parts.first ?? ""
            account.lastName = parts.dropFirst().joined(separator: " ")
        }
        currentAccount = account
        return account
    }

    @discardableResult
    func updateProfile(firstName: String, lastName: String, email: String?) throws -> TimoraAccount {
        let cleanFirst = firstName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanLast = lastName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanFirst.count >= 2 else { throw AuthError.emptyName }
        guard var account = currentAccount else { throw AuthError.providerFailed("Сначала войдите в аккаунт.") }
        account.firstName = cleanFirst
        account.lastName = cleanLast
        if let email {
            account.email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        currentAccount = account
        return account
    }

    func signOut() {
        currentAccount = nil
    }
}


/// Где лежит профиль на телефоне: имя, почта и идентификатор входа — персональные данные,
/// поэтому в Keychain («только это устройство», доступ после первой разблокировки: профиль
/// нужен и фоновым задачам), а не в UserDefaults, который попадает в резервные копии.
///
/// Keychain переживает удаление приложения. Чтобы после переустановки не «воскрес» старый
/// профиль, рядом в UserDefaults (он удаляется вместе с приложением) лежит метка установки:
/// нет метки — значит, приложение поставили заново, и запись в Keychain устарела.
enum AccountStorage {
    static let keychainAccount = "timora.account.v3"
    static let legacyDefaultsKey = "timora.account.v2"
    static let installMarkerKey = "timora.account.installMarker"

    /// Внутри замка — только Keychain и файлы. В UserDefaults пишем после него: запись будит SwiftUI
    /// (@AppStorage), а главный поток мог ждать этот замок посреди отрисовки — взаимная блокировка.
    private static let lock = NSLock()
    private static var cached: TimoraAccount??
    /// Разовая подготовка уже сделана в этом запуске.
    private static var prepared = false

    static func load(defaults: UserDefaults = .standard) -> TimoraAccount? {
        let (account, markInstall) = lock.withLock { () -> (TimoraAccount?, Bool) in
            if let cached { return (cached, false) }
            let markInstall = prepareLocked(defaults: defaults)
            let account = Keychain.load(TimoraAccount.self, account: keychainAccount)
                ?? ProtectedFileCache.read(TimoraAccount.self, namespace: fallbackNamespace, key: fallbackKey)?.value
            cached = .some(account)
            return (account, markInstall)
        }
        if markInstall { finishPrepare(defaults: defaults) }
        return account
    }

    static func save(_ account: TimoraAccount?, defaults: UserDefaults = .standard) {
        let markInstall = lock.withLock { () -> Bool in
            let markInstall = prepareLocked(defaults: defaults)
            if let account {
                store(account)
            } else {
                Keychain.delete(account: keychainAccount)
                ProtectedFileCache.remove(namespace: fallbackNamespace, key: fallbackKey)
            }
            cached = .some(account)
            return markInstall
        }
        if markInstall { finishPrepare(defaults: defaults) }
    }

    /// Разовый переезд из UserDefaults и уборка записи от прошлой установки (под замком, без записи
    /// в UserDefaults). true — метку установки нужно поставить уже после замка (`finishPrepare`).
    private static func prepareLocked(defaults: UserDefaults) -> Bool {
        guard !prepared else { return false }
        prepared = true
        guard !defaults.bool(forKey: installMarkerKey) else { return false }
        if let data = defaults.data(forKey: legacyDefaultsKey),
           let legacy = try? JSONDecoder().decode(TimoraAccount.self, from: data) {
            store(legacy)
        } else {
            Keychain.delete(account: keychainAccount)
            ProtectedFileCache.remove(namespace: fallbackNamespace, key: fallbackKey)
        }
        return true
    }

    private static func finishPrepare(defaults: UserDefaults) {
        defaults.removeObject(forKey: legacyDefaultsKey)
        defaults.set(true, forKey: installMarkerKey)
    }

    /// Keychain недоступен (бывает на симуляторе без подписи) — не разлогиниваем, а кладём профиль
    /// в защищённый файл вне резервных копий.
    private static let fallbackNamespace = "account"
    private static let fallbackKey = "current"

    private static func store(_ account: TimoraAccount) {
        if Keychain.save(account, account: keychainAccount, access: .afterFirstUnlock) {
            ProtectedFileCache.remove(namespace: fallbackNamespace, key: fallbackKey)
        } else {
            ProtectedFileCache.write(account, namespace: fallbackNamespace, key: fallbackKey)
        }
    }

    /// Для тестов: забыть кэш в памяти.
    static func resetCache() {
        lock.withLock {
            cached = nil
            prepared = false
        }
    }
}
