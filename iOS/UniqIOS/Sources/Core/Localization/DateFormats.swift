import Foundation

extension DateFormatter {
    private static let displayLock = NSLock()
    nonisolated(unsafe) private static var displayCache: [String: DateFormatter] = [:]

    /// Форматтер для показа дат на языке интерфейса. Русский — формат как раньше (`ruFormat`); остальные языки —
    /// по шаблону: порядок слов, падежи и знаки подбирает система («20 October», «10月20日», «20 अक्तूबर»).
    /// Форматтеры кэшируются по языку, поэтому после смены языка сразу берутся новые.
    static func timoraDisplay(_ ruFormat: String, template: String) -> DateFormatter {
        let language = Tr.language
        let key = language.rawValue + "|" + ruFormat
        displayLock.lock()
        defer { displayLock.unlock() }
        if let hit = displayCache[key] { return hit }
        let formatter = DateFormatter()
        formatter.locale = language.locale
        if language == .ru {
            formatter.dateFormat = ruFormat
        } else {
            formatter.setLocalizedDateFormatFromTemplate(template)
        }
        displayCache[key] = formatter
        return formatter
    }
}
