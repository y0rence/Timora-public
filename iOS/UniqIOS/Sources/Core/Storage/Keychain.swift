import Foundation
import Security

/// Тонкая обёртка над Keychain для чувствительных данных Timora.
/// Всё, что связано с паролями, токенами и профилем, идёт только сюда — никогда в UserDefaults.
/// Все записи — «ThisDeviceOnly»: не попадают в резервные копии и не переезжают на другой телефон.
enum Keychain {
    private static var service: String { Bundle.main.bundleIdentifier ?? "ru.timora.ios" }

    /// Уровень доступа записи.
    enum Access {
        /// Только пока телефон разблокирован — пароли и токены (по умолчанию).
        case whenUnlocked
        /// После первой разблокировки с момента включения — то, что нужно и в фоне (профиль).
        case afterFirstUnlock

        fileprivate var attribute: CFString {
            switch self {
            case .whenUnlocked: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            case .afterFirstUnlock: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            }
        }
    }

    static func save(_ data: Data, account: String, access: Access = .whenUnlocked) -> Bool {
        #if DEBUG
        if let forced = forcedSave?(account) { return forced }
        if inMemoryStore != nil { inMemoryStore?[account] = data; return true }
        #endif
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let values: [String: Any] = [
            kSecAttrAccessible as String: access.attribute,
            kSecValueData as String: data
        ]
        let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        let added = SecItemAdd(query.merging(values) { _, value in value } as CFDictionary, nil)
        if added == errSecDuplicateItem {
            return SecItemUpdate(query as CFDictionary, values as CFDictionary) == errSecSuccess
        }
        return added == errSecSuccess
    }

    /// Итог чтения записи.
    enum Reading: Equatable {
        case value(Data)
        case missing
        /// Запись есть, но сейчас не открывается: телефон заблокирован, а у записи уровень «только разблокированный».
        case locked
    }

    #if DEBUG
    /// Тестам: ответ системы для записи (например, «заблокировано»), nil — как есть.
    static var forcedReading: ((String) -> Reading?)?
    /// Тестам: исход записи (false — отказ, как у настоящего Keychain без entitlements), nil — как есть.
    static var forcedSave: ((String) -> Bool)?
    /// Тестам: полная подмена Keychain хранилищем в памяти. Тестовый хост — unsigned-сборка симулятора
    /// без entitlements, настоящий Keychain там не читается и не пишется. nil — настоящий Keychain.
    static var inMemoryStore: [String: Data]?
    #endif

    /// Чтение с различением «записи нет» и «сейчас не открывается». `load` их не различает, и фоновый запуск
    /// на заблокированном телефоне выглядел как первый запуск приложения.
    static func reading(account: String) -> Reading {
        #if DEBUG
        if let forced = forcedReading?(account) { return forced }
        if let store = inMemoryStore { return store[account].map(Reading.value) ?? .missing }
        #endif
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecInteractionNotAllowed { return .locked }
        guard status == errSecSuccess, let data = item as? Data else { return .missing }
        return .value(data)
    }

    static func load(account: String) -> Data? {
        if case .value(let data) = reading(account: account) { return data }
        return nil
    }

    @discardableResult
    static func delete(account: String) -> Bool {
        #if DEBUG
        if inMemoryStore != nil { return inMemoryStore?.removeValue(forKey: account) != nil }
        #endif
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        return SecItemDelete(query as CFDictionary) == errSecSuccess
    }

    // MARK: - Codable

    static func save<Value: Encodable>(_ value: Value, account: String, access: Access = .whenUnlocked) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        return save(data, account: account, access: access)
    }

    static func load<Value: Decodable>(_ type: Value.Type, account: String) -> Value? {
        guard let data = load(account: account) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
