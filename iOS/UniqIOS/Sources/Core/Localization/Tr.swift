import Foundation
import Observation

/// Языки интерфейса: русский — исходный, остальные — по словарям `tr_<код>.json` (их собирает tools/ios_i18n.py).
enum AppLanguage: String, CaseIterable, Identifiable {
    case ru, en, kk, be, hi, zh

    var id: String { rawValue }

    /// Название языка на нём самом — так человек находит свой язык, даже если интерфейс ему непонятен.
    var title: String {
        switch self {
        case .ru: "Русский"
        case .en: "English"
        case .kk: "Қазақша"
        case .be: "Беларуская"
        case .hi: "हिन्दी"
        case .zh: "中文"
        }
    }

    var locale: Locale {
        switch self {
        case .ru: Locale(identifier: "ru_RU")
        case .en: Locale(identifier: "en_GB")
        case .kk: Locale(identifier: "kk_KZ")
        case .be: Locale(identifier: "be_BY")
        case .hi: Locale(identifier: "hi_IN")
        case .zh: Locale(identifier: "zh_Hans_CN")
        }
    }

    /// Первый из языков телефона, который у нас есть; иначе русский.
    static func fromSystem(_ preferred: [String] = Locale.preferredLanguages) -> AppLanguage {
        for tag in preferred {
            let code = String(tag.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "")
            if let language = AppLanguage(rawValue: code) { return language }
        }
        return .ru
    }
}

/// Один шаблон словаря: «через {} мин» → регулярка с группами и перевод со вставками {1}, {2|p}, {3|r}.
struct TrTemplate {
    let regex: NSRegularExpression
    let target: String
    let weight: Int
    /// Сколько букв в постоянной части шаблона. Мало («{}.{} в {}») — шаблон «жадный» и принял бы целое предложение.
    var letters: Int = 99
    var isGreedy: Bool { letters < 8 }
    /// Самая длинная вставка у «жадного» шаблона — не длиннее этого, иначе совпадение ложное.
    static let greedyLimit = 28
}

/// Готовый словарь одного языка. Пустой для русского.
final class TrDictionary {
    let lang: String
    private let exact: [String: String]
    private let templates: [TrTemplate]
    private let translit: Translit
    private var cache: [String: String?] = [:]
    private let lock = NSLock()

    private static let slot = try! NSRegularExpression(pattern: "\\{(\\d)(?:\\|([pr]))?\\}")     // swiftlint:disable:this force_try

    static let russian = TrDictionary(lang: "ru", exact: [:], templates: [], translit: Translit(lang: "ru", tables: .empty))

    init(lang: String, exact: [String: String], templates: [TrTemplate], translit: Translit) {
        self.lang = lang
        self.exact = exact
        self.templates = templates
        self.translit = translit
    }

    func exact(_ text: String) -> String? { exact[text] }
    func person(_ text: String) -> String { translit.person(text) }
    func room(_ text: String) -> String { translit.room(text) }
    func looksLikePerson(_ text: String) -> Bool { translit.looksLikePerson(text) }

    /// Точное совпадение или шаблон; nil — слов нет в словаре.
    func lookup(_ core: String) -> String? {
        if let hit = exact[core] { return hit }
        lock.lock()
        if let cached = cache[core] { lock.unlock(); return cached }
        lock.unlock()
        var result: String?
        let whole = NSRange(core.startIndex..., in: core)
        for template in templates {
            guard let match = template.regex.firstMatch(in: core, range: whole), match.range == whole else { continue }
            if template.isGreedy, (1..<match.numberOfRanges).contains(where: { Self.isTooWide(core as NSString, match.range(at: $0)) }) { continue }
            result = fill(template.target, match: match, in: core, original: core)
            break
        }
        lock.lock()
        if cache.count > 6000 { cache.removeAll() }
        cache[core] = result
        lock.unlock()
        return result
    }

    private static let word = try! NSRegularExpression(pattern: "[А-Яа-яЁё]{2,}")      // swiftlint:disable:this force_try

    /// Вставка «жадного» шаблона — число, время, одно слово. Длинная или из нескольких слов — шаблон принял предложение.
    private static func isTooWide(_ text: NSString, _ range: NSRange) -> Bool {
        if range.location == NSNotFound { return false }
        if range.length > TrTemplate.greedyLimit { return true }
        let piece = text.substring(with: range)
        // Вставка со знаками «·», переноса строки или конца предложения — это уже несколько фраз, а не одно значение.
        if piece.contains(" · ") || piece.contains("\n") || piece.range(of: "[.!?…]\\s", options: .regularExpression) != nil { return true }
        return word.numberOfMatches(in: piece, range: NSRange(location: 0, length: (piece as NSString).length)) >= 2
    }

    private func fill(_ target: String, match: NSTextCheckingResult, in core: String, original: String) -> String {
        let nsTarget = target as NSString
        let nsCore = core as NSString
        var out = ""
        var cursor = 0
        for slot in Self.slot.matches(in: target, range: NSRange(location: 0, length: nsTarget.length)) {
            out += nsTarget.substring(with: NSRange(location: cursor, length: slot.range.location - cursor))
            cursor = slot.range.location + slot.range.length
            let index = Int(nsTarget.substring(with: slot.range(at: 1))) ?? 0
            let flag = slot.range(at: 2).location == NSNotFound ? "" : nsTarget.substring(with: slot.range(at: 2))
            let value = index < match.numberOfRanges && match.range(at: index).location != NSNotFound
                ? nsCore.substring(with: match.range(at: index)) : ""
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            // Вставку переводим тем же словарём целиком: не только точным совпадением, но и шаблоном («2 ч 20 мин»).
            var inner = exact[trimmed]
            if inner == nil, !trimmed.isEmpty, trimmed != original { inner = lookup(trimmed) }
            if flag == "p", inner == nil { out += translit.person(value) }       // «студент» до загрузки профиля — слово, не имя
            else if flag == "r", inner == nil { out += translit.room(value) }
            else if let inner { out += value.replacingOccurrences(of: trimmed, with: inner) }
            else { out += value }
        }
        out += nsTarget.substring(from: cursor)
        return out
    }

    static func parse(lang: String, data: Data) -> TrDictionary? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let exact = (root["exact"] as? [String: String]) ?? [:]
        var list: [TrTemplate] = []
        for pair in (root["templates"] as? [[String]]) ?? [] where pair.count == 2 {
            if let template = compile(pair[0], pair[1]) { list.append(template) }
        }
        // Самые «буквальные» шаблоны первыми: «через {} мин» раньше, чем «через {} {}».
        list.sort { $0.weight > $1.weight }
        return TrDictionary(lang: lang, exact: exact, templates: list,
                            translit: Translit(lang: lang, tables: NameTables(json: root["names"] as? [String: Any])))
    }

    static func compile(_ source: String, _ target: String) -> TrTemplate? {
        if source.hasPrefix("re:") {
            guard let regex = try? NSRegularExpression(pattern: String(source.dropFirst(3))) else { return nil }
            return TrTemplate(regex: regex, target: target, weight: source.count)
        }
        let parts = source.components(separatedBy: "{}")
        let letters = parts.joined().unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        let pattern = "^" + parts.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "(.+?)") + "$"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        return TrTemplate(regex: regex, target: target, weight: parts.reduce(0) { $0 + $1.count }, letters: letters)
    }
}

/// Состояние для SwiftUI: экраны читают его при отрисовке (через Tr.t), поэтому смена языка перерисовывает их сама.
@Observable
final class TrState {
    static let shared = TrState()
    var language: AppLanguage = .ru
    var generation = 0
    private init() {}
}

/// Перевод интерфейса, как в мини-аппе и на Android: ключ — русский текст, перевод — по словарю языка.
/// Текст на экране часто склеен из нескольких фраз («Нет сети · показано сохранённое расписание»),
/// поэтому, если целиком его в словаре нет, переводим по предложениям и склеиваем обратно.
/// ФИО узнаются сами и пишутся буквами языка; названия предметов приходят с сервера (см. `subject`).
enum Tr {
    /// Общая группа приложения и виджета: выбранный язык виден обоим.
    static let appGroup = "group.ru.timora.ios"
    static let choiceKey = "timora_language"
    private static let subjectsKey = "timora_subjects."

    private static let cyrillic = try! NSRegularExpression(pattern: "[А-Яа-яЁё]")          // swiftlint:disable:this force_try
    private static let counted = try! NSRegularExpression(pattern: "^(-?\\d+)\\s+(\\S[^\\d]*)$")   // swiftlint:disable:this force_try
    private static let split = try! NSRegularExpression(pattern: "(?<=[.!?…])\\s+|\\n+| · ")     // swiftlint:disable:this force_try

    private static let lock = NSLock()
    nonisolated(unsafe) private static var dictionary: TrDictionary = .russian
    nonisolated(unsafe) private static var loaded: String?
    nonisolated(unsafe) private static var subjects: [String: String] = [:]
    nonisolated(unsafe) private static var asked: [String: (count: Int, at: Date)] = [:]
    nonisolated(unsafe) private static var queue: [String] = []
    nonisolated(unsafe) private static var flushing = false
    /// Присылает названия предметов с сервера; задаёт приложение (там сеть и адрес сервера).
    nonisolated(unsafe) static var remote: ((_ lang: String, _ texts: [String]) async -> [String: String])?
    /// Откуда брать словари: приложение — главный пакет, тесты подставляют свой.
    nonisolated(unsafe) static var bundle: Bundle = .main

    static var language: AppLanguage { TrState.shared.language }
    static var locale: Locale { language.locale }
    static var isRussian: Bool { language == .ru }

    private static var defaults: UserDefaults { UserDefaults(suiteName: appGroup) ?? .standard }

    // MARK: Выбор языка

    /// Выбор в настройках: "" — как на телефоне.
    static var savedChoice: String { defaults.string(forKey: choiceKey) ?? "" }

    /// Запуск для проверки: `xcrun simctl launch … -timora.language en` — язык на этот запуск, в аккаунт он не уходит.
    private static var forcedChoice: String? {
        #if DEBUG
        if let forced = UserDefaults.standard.string(forKey: "timora.language"), AppLanguage(rawValue: forced) != nil { return forced }
        #endif
        return nil
    }

    /// Вызвать до показа первого экрана и в виджете перед сборкой текста.
    static func start() {
        let target = AppLanguage(rawValue: forcedChoice ?? savedChoice) ?? AppLanguage.fromSystem()
        if loaded == target.rawValue, target == .ru || dictionary !== TrDictionary.russian { return }
        apply(target)
    }

    /// Выбрать язык; пустая строка — язык телефона.
    static func choose(_ code: String) {
        defaults.set(code, forKey: choiceKey)
        apply(AppLanguage(rawValue: code) ?? AppLanguage.fromSystem())
    }

    private static func apply(_ target: AppLanguage) {
        let loadedDictionary = target == .ru ? TrDictionary.russian : load(target.rawValue)
        lock.lock()
        dictionary = loadedDictionary
        loaded = target.rawValue
        lock.unlock()
        loadSubjects(target.rawValue)
        let effective: AppLanguage = loadedDictionary === TrDictionary.russian ? .ru : target
        publish { state in
            state.language = effective
            state.generation += 1
        }
    }

    private static func publish(_ change: @escaping (TrState) -> Void) {
        if Thread.isMainThread { change(.shared) } else { DispatchQueue.main.async { change(.shared) } }
    }

    private static func load(_ code: String) -> TrDictionary {
        guard let url = bundle.url(forResource: "tr_\(code)", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let parsed = TrDictionary.parse(lang: code, data: data) else { return .russian }
        return parsed
    }

    /// Для тестов: словарь без файлов пакета.
    static func use(_ language: AppLanguage, dictionary: TrDictionary) {
        lock.lock()
        self.dictionary = dictionary
        loaded = language.rawValue
        subjects.removeAll()
        lock.unlock()
        publish { state in
            state.language = language
            state.generation += 1
        }
    }

    // MARK: Перевод

    private static func hasCyrillic(_ text: String) -> Bool {
        cyrillic.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func current() -> TrDictionary {
        lock.lock(); defer { lock.unlock() }
        return dictionary
    }

    /// Перевод строки интерфейса. Пустые, без кириллицы и русский язык возвращаются как есть.
    static func t(_ text: String) -> String {
        _ = TrState.shared.generation          // чтение состояния: SwiftUI перерисует текст при смене языка
        let dict = current()
        if dict === TrDictionary.russian || text.isEmpty { return text }
        let core = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if core.isEmpty || !hasCyrillic(core) { return text }
        guard let out = dict.lookup(core) ?? shouted(dict, core) ?? personOrNil(dict, core) ?? counted(dict, core) ?? bySentence(dict, core)
        else { return text }
        return core.count == text.count ? out : text.replacingOccurrences(of: core, with: out)
    }

    /// Бейджи пишутся ЗАГЛАВНЫМИ («ЧЕРЕЗ 3 ДНЯ»): ищем перевод обычного написания и снова делаем его заглавным.
    private static func shouted(_ dict: TrDictionary, _ core: String) -> String? {
        guard core == core.uppercased(), core != core.lowercased() else { return nil }
        let low = core.lowercased()
        guard let found = dict.lookup(low) ?? dict.lookup(low.prefix(1).uppercased() + low.dropFirst()) else { return nil }
        return found.uppercased()
    }

    /// «3 пары», «0 событий»: число и слово в русской форме — слово есть в словаре отдельно (одна/несколько форм).
    private static func counted(_ dict: TrDictionary, _ core: String) -> String? {
        let ns = core as NSString
        guard let match = counted.firstMatch(in: core, range: NSRange(location: 0, length: ns.length)),
              let word = dict.exact(ns.substring(with: match.range(at: 2))) else { return nil }
        let number = ns.substring(with: match.range(at: 1))
        // По-китайски число и счётное слово пишутся слитно; в остальных языках — через пробел.
        return dict.lang == "zh" ? number + word : number + " " + word
    }

    private static func personOrNil(_ dict: TrDictionary, _ core: String) -> String? {
        dict.looksLikePerson(core) ? dict.person(core) : nil
    }

    private static func bySentence(_ dict: TrDictionary, _ core: String) -> String? {
        let ns = core as NSString
        var pieces: [String] = []
        var separators: [String] = []
        var from = 0
        for match in split.matches(in: core, range: NSRange(location: 0, length: ns.length)) {
            pieces.append(ns.substring(with: NSRange(location: from, length: match.range.location - from)))
            separators.append(ns.substring(with: match.range))
            from = match.range.location + match.range.length
        }
        pieces.append(ns.substring(from: from))
        if pieces.count == 1 { return nil }
        var any = false
        var out = ""
        for (index, piece) in pieces.enumerated() {
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            var translated: String?
            if !trimmed.isEmpty, hasCyrillic(trimmed) { translated = dict.lookup(trimmed) ?? personOrNil(dict, trimmed) }
            if let translated { any = true; out += piece.replacingOccurrences(of: trimmed, with: translated) } else { out += piece }
            if index < separators.count { out += separators[index] }
        }
        return any ? out : nil
    }

    /// ФИО буквами языка (известно, что это человек: преподаватель, староста).
    static func person(_ text: String) -> String { isRussian || text.isEmpty ? text : current().person(text) }

    /// Номер аудитории или корпуса: «а.422 (К.5)» → «a.422 (K.5)» в английском, хинди и китайском.
    static func room(_ text: String) -> String { isRussian || text.isEmpty ? text : current().room(text) }

    // MARK: Названия предметов, корпусов и типов занятий

    /// Название предмета на языке интерфейса: из словаря (типы занятий), из памяти телефона или с сервера.
    /// Пока перевода нет — исходный текст; когда он придёт, экран перерисуется.
    static func subject(_ text: String) -> String {
        _ = TrState.shared.generation
        let dict = current()
        if dict === TrDictionary.russian || text.isEmpty { return text }
        return text.components(separatedBy: " · ").map { part in
            let core = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if core.isEmpty || !hasCyrillic(core) { return part }
            lock.lock()
            let known = dict.lookup(core) ?? subjects[core]
            lock.unlock()
            if let known { return part.replacingOccurrences(of: core, with: known) }
            want(core)
            return part
        }.joined(separator: " · ")
    }

    private static func want(_ source: String) {
        lock.lock()
        let previous = asked[source]
        let now = Date()
        if let previous, previous.count >= 3 || now.timeIntervalSince(previous.at) < 120 { lock.unlock(); return }
        asked[source] = ((previous?.count ?? 0) + 1, now)
        queue.append(source)
        let alreadyFlushing = flushing
        flushing = true
        lock.unlock()
        if alreadyFlushing { return }
        let code = current().lang
        Task.detached {
            try? await Task.sleep(nanoseconds: 150_000_000)
            await flush(code)
        }
    }

    private static func flush(_ code: String) async {
        guard let fetch = remote else { lock.lock(); flushing = false; lock.unlock(); return }
        lock.lock()
        let batch = Array(queue.prefix(60))
        queue.removeFirst(batch.count)
        lock.unlock()
        if !batch.isEmpty {
            let items = await fetch(code, batch)
            var any = false
            lock.lock()
            for (source, translated) in items where !translated.trimmingCharacters(in: .whitespaces).isEmpty {
                subjects[source] = translated
                any = true
            }
            lock.unlock()
            if any, current().lang == code {
                persistSubjects(code)
                publish { $0.generation += 1 }
            }
        }
        lock.lock()
        let more = !queue.isEmpty
        if !more { flushing = false }
        lock.unlock()
        if more {
            try? await Task.sleep(nanoseconds: 500_000_000)
            await flush(code)
        }
    }

    private static func loadSubjects(_ code: String) {
        lock.lock(); defer { lock.unlock() }
        subjects.removeAll()
        guard code != "ru", let raw = defaults.string(forKey: subjectsKey + code),
              let json = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: String] else { return }
        subjects = json
    }

    private static func persistSubjects(_ code: String) {
        lock.lock()
        let keys = Array(subjects.keys.suffix(3000))
        let slice = Dictionary(uniqueKeysWithValues: keys.map { ($0, subjects[$0] ?? "") })
        lock.unlock()
        if let data = try? JSONSerialization.data(withJSONObject: slice), let text = String(data: data, encoding: .utf8) {
            defaults.set(text, forKey: subjectsKey + code)
        }
    }
}
