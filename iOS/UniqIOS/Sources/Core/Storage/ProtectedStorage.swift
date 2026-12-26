import Foundation
import Security

struct CacheRecord<Value: Codable>: Codable {
    var value: Value
    var savedAt: Date
    var expiresAt: Date?

    var isExpired: Bool {
        guard let expiresAt else { return false }
        return expiresAt <= Date()
    }
}

enum SecureCredentialStore {
    private static let account = "sibsutis.credentials"

    // Резервное защищённое хранилище на случай, когда Keychain недоступен на устройстве
    // (частая ситуация из-за provisioning/entitlements). Файл шифруется на устройстве.
    private static let fallbackNamespace = "sibsutis-credentials"
    private static let fallbackKey = "creds"

    static func load() -> SibsutisCredentials {
        if let credentials = loadFromKeychain() {
            removeLegacyUserDefaults()
            return credentials
        }
        if let fromFile = ProtectedFileCache.read(SibsutisCredentials.self, namespace: fallbackNamespace, key: fallbackKey)?.value,
           fromFile.isComplete {
            return fromFile
        }
        let legacy = SibsutisCredentials(
            login: UserDefaults.standard.string(forKey: "sibsutis.login") ?? "",
            password: UserDefaults.standard.string(forKey: "sibsutis.password") ?? ""
        )
        guard legacy.isComplete else {
            removeLegacyUserDefaults()
            return SibsutisCredentials(login: "", password: "")
        }
        try? save(legacy)
        return legacy
    }

    static func save(_ credentials: SibsutisCredentials) throws {
        let data = try JSONEncoder().encode(credentials)
        if Keychain.save(data, account: account) {
            ProtectedFileCache.remove(namespace: fallbackNamespace, key: fallbackKey)
        } else {
            // Если старая запись ещё существует, не подменяем её файлом, который она скрыла бы при чтении.
            guard case .missing = Keychain.reading(account: account) else { throw KeychainError.writeFailed }
            let record = CacheRecord(value: credentials, savedAt: Date(), expiresAt: nil)
            try ProtectedFileCache.writeChecked(record, namespace: fallbackNamespace, key: fallbackKey)
        }
        removeLegacyUserDefaults()
    }

    static func delete() {
        Keychain.delete(account: account)
        ProtectedFileCache.remove(namespace: fallbackNamespace, key: fallbackKey)
        removeLegacyUserDefaults()
    }

    private static func loadFromKeychain() -> SibsutisCredentials? {
        Keychain.load(SibsutisCredentials.self, account: account)
    }

    private static func removeLegacyUserDefaults() {
        UserDefaults.standard.removeObject(forKey: "sibsutis.login")
        UserDefaults.standard.removeObject(forKey: "sibsutis.password")
    }

    enum KeychainError: Error {
        case writeFailed
    }
}

/// Разовая уборка после удаления Timora AI из приложения: история чата, свой ключ Gemini
/// и настройки ассистента больше не нужны — стираем их с устройства.
enum LegacyDataCleanup {
    private static let doneKey = "timora.cleanup.ai.v1"

    static func run() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }
        ProtectedFileCache.remove(namespace: "ai-gemini", key: "apikey")
        ProtectedFileCache.remove(namespace: "timora-ai", key: "messages")
        for key in ["timora.ai.model", "feature.testAI", "ai.googleEmail"] { defaults.removeObject(forKey: key) }
        defaults.set(true, forKey: doneKey)
    }
}

enum ProtectedFileCache {
    static func read<Value: Codable>(
        _ type: Value.Type,
        namespace: String,
        key: String
    ) -> CacheRecord<Value>? {
        let url = fileURL(namespace: namespace, key: key)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CacheRecord<Value>.self, from: data)
    }

    static func write<Value: Codable>(
        _ value: Value,
        namespace: String,
        key: String,
        ttl: TimeInterval? = nil
    ) {
        let record = CacheRecord(
            value: value,
            savedAt: Date(),
            expiresAt: ttl.map { Date().addingTimeInterval($0) }
        )
        write(record, namespace: namespace, key: key)
    }

    static func write<Value: Codable>(
        _ record: CacheRecord<Value>,
        namespace: String,
        key: String
    ) {
        try? writeChecked(record, namespace: namespace, key: key)
    }

    static func writeChecked<Value: Codable>(_ record: CacheRecord<Value>, namespace: String, key: String) throws {
        let url = fileURL(namespace: namespace, key: key)
        let protection = protection(for: namespace)
        try prepareDirectory(url.deletingLastPathComponent(), protection: protection)
        let data = try JSONEncoder().encode(record)
        let writing: Data.WritingOptions = protection == .complete
            ? [.atomic, .completeFileProtection]
            : [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        try data.write(to: url, options: writing)
    }

    /// Самый строгий класс, при котором сценарий ещё работает.
    ///
    /// `.complete` — файл недоступен, пока телефон заблокирован: запасная копия пароля ЭИОС,
    /// оценки, приватные оценки и фото профиля нужны только на открытом экране приложения.
    /// Остальное (расписание, преподаватели, карта, профиль для фоновых задач) читают виджет и
    /// фоновое обновление на заблокированном телефоне — им `.completeUntilFirstUserAuthentication`.
    static func protection(for namespace: String) -> FileProtectionType {
        (strictNamespaces.contains(namespace) || namespace.hasPrefix("mind-")) ? .complete : .completeUntilFirstUserAuthentication
    }

    static let strictNamespaces: Set<String> = [
        "sibsutis-credentials", Namespace.grades.rawValue, Namespace.privateGrades.rawValue, "profile"
    ]

    /// Разово поднимает класс защиты у файлов, записанных прежними версиями под более слабым.
    static func upgradeStrictProtection() {
        let doneKey = "timora.fileProtection.v2"
        guard !UserDefaults.standard.bool(forKey: doneKey) else { return }
        queue.async {
            do {
                for namespace in strictNamespaces {
                    let directory = directoryURL(namespace: namespace)
                    do {
                        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                        try protectItem(at: directory, protection: .complete)
                        for file in files { try protectItem(at: file, protection: .complete) }
                    } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                        continue
                    }
                }
                UserDefaults.standard.set(true, forKey: doneKey)
            } catch { return }
        }
    }

    /// Запись, удаление и уборка кэша расписания — в фоне, по порядку: на телефоне с защитой
    /// файлов каждая атомарная запись заметно дороже, а предзагрузка пишет десятки дней подряд.
    /// Читатели сначала смотрят в память, поэтому отложенная запись им не мешает.
    static let queue = DispatchQueue(label: "ru.timora.filecache", qos: .utility)

    static func writeInBackground<Value: Codable>(_ record: CacheRecord<Value>, namespace: String, key: String) {
        queue.async { write(record, namespace: namespace, key: key) }
    }

    static func removeInBackground(namespace: String, key: String) {
        queue.async { remove(namespace: namespace, key: key) }
    }

    static func trimInBackground(namespace: String, maxEntries: Int) {
        queue.async { trim(namespace: namespace, maxEntries: maxEntries) }
    }

    static func remove(namespace: String, key: String) {
        try? FileManager.default.removeItem(at: fileURL(namespace: namespace, key: key))
    }

    static func removeNamespace(_ namespace: String) {
        try? FileManager.default.removeItem(at: directoryURL(namespace: namespace))
    }

    static func trim(namespace: String, maxEntries: Int) {
        guard maxEntries > 0 else {
            removeNamespace(namespace)
            return
        }
        let directory = directoryURL(namespace: namespace)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ), files.count > maxEntries else {
            return
        }
        // Дата каждого файла — один раз, а не дважды в каждом сравнении сортировки.
        let dated = files.map { file in
            (file, (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }
        let sorted = dated.sorted { $0.1 < $1.1 }.map(\.0)
        sorted.prefix(files.count - maxEntries).forEach { try? FileManager.default.removeItem(at: $0) }
    }

    static func migrateUserDefaultsCodable<Value: Codable>(
        legacyKey: String,
        namespace: String,
        key: String,
        as type: Value.Type,
        ttl: TimeInterval? = nil
    ) {
        if read(type, namespace: namespace, key: key) != nil {
            UserDefaults.standard.removeObject(forKey: legacyKey)
            return
        }
        guard let data = UserDefaults.standard.data(forKey: legacyKey),
              let value = try? JSONDecoder().decode(type, from: data) else { return }
        let record = CacheRecord(value: value, savedAt: Date(), expiresAt: ttl.map { Date().addingTimeInterval($0) })
        do {
            try writeChecked(record, namespace: namespace, key: key)
            UserDefaults.standard.removeObject(forKey: legacyKey)
        } catch { return }
    }

    static func removePrivateApplicationData() {
        // Сначала дописываем отложенные записи — иначе они вернули бы файлы после удаления.
        queue.sync {}
        [
            Namespace.lessons,
            Namespace.teacherWeeks,
            Namespace.teachers,
            Namespace.exams,
            Namespace.grades,
            Namespace.privateGrades,
            Namespace.courseTasks,
            Namespace.eiosWork,
            Namespace.practice
        ].forEach { removeNamespace($0.rawValue) }

        [
            "schedule.lessonCache",
            "schedule.teacherWeekCache",
            "grades.privateSheets",
            "grades.privateRows",
            "grades.privateRows.cacheVersion",
            // Неопубликованные наборы карточек — тоже личные данные студента.
            "studyPracticeDrafts"
        ].forEach { UserDefaults.standard.removeObject(forKey: $0) }
    }

    enum Namespace: String {
        case lessons = "schedule-lessons"
        case teacherWeeks = "teacher-weeks"
        case teachers = "teachers"
        case exams = "exams"
        case grades = "grades"
        case privateGrades = "private-grades"
        case courseTasks = "course-tasks"
        /// Работы и курсы ЭИОС для раздела «Задания и тесты»: офлайн-копия списка того же студента.
        case eiosWork = "eios-work"
        /// Карточки и подготовка к тесту: прогресс повторений, лента наборов и история тестов.
        case practice = "study-practice"
    }

    private static func fileURL(namespace: String, key: String) -> URL {
        directoryURL(namespace: namespace)
            .appendingPathComponent(fingerprint(key), isDirectory: false)
            .appendingPathExtension("json")
    }

    private static func directoryURL(namespace: String) -> URL {
        baseURL.appendingPathComponent(namespace, isDirectory: true)
    }

    private static var baseURL: URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return root.appendingPathComponent("SibutkiProtectedCache", isDirectory: true)
    }

    private static func prepareDirectory(_ url: URL, protection: FileProtectionType) throws {
        try ensureBaseExcludedFromBackup()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try protectItem(at: url, protection: protection)
    }

    #if DEBUG
    /// Тестам: отказ выставления «исключить из резервной копии» — симулятор не умеет вызвать настоящий отказ
    /// `setResourceValues`. nil — как есть.
    static var forcedBackupExclusionError: Error?
    #endif

    /// Весь защищённый кэш (включая fallback-креды и приватные оценки) исключаем из
    /// резервных копий iCloud/iTunes — иначе пароль и оценки попадают в бэкап.
    private static func ensureBaseExcludedFromBackup() throws {
        #if DEBUG
        if let forcedBackupExclusionError { throw forcedBackupExclusionError }
        #endif
        var base = baseURL
        if !FileManager.default.fileExists(atPath: base.path) {
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try base.setResourceValues(values)
    }

    private static func protectItem(at url: URL, protection: FileProtectionType) throws {
        try FileManager.default.setAttributes([.protectionKey: protection], ofItemAtPath: url.path)
    }

    private static func fingerprint(_ value: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }
}
