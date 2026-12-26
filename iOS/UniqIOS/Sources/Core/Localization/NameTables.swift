import Foundation

/// Таблицы букв и имён для языка — те же, что python_backend/translit.py отдаёт мини-аппу (translit.tables) и
/// что лежат в словаре Android. Приложение пишет ФИО буквами языка прямо на телефоне, без сети.
struct NameTables {
    var titles: [(String, String)] = []
    var latin: [String: String] = [:]
    var extra: [String: String] = [:]
    var cons: [String: String] = [:]
    var vow: [String: [String]] = [:]
    var final: [String: String] = [:]
    var syl: [String: [String: String]] = [:]
    var nasal: [String: String] = [:]
    var names: [String: String] = [:]
    var endings: [(String, String)] = []

    static let empty = NameTables()

    init() {}

    init(json: [String: Any]?) {
        guard let json else { return }
        titles = Self.pairs(json["titles"])
        latin = Self.strings(json["latin"])
        extra = Self.strings(json["extra"])
        cons = Self.strings(json["cons"])
        vow = Self.lists(json["vow"])
        final = Self.strings(json["final"])
        syl = Self.nested(json["syl"])
        nasal = Self.strings(json["nasal"])
        names = Self.strings(json["names"])
        endings = Self.pairs(json["endings"])
    }

    private static func strings(_ value: Any?) -> [String: String] {
        guard let object = value as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        out.reserveCapacity(object.count)
        for (key, item) in object { out[key] = (item as? String) ?? "" }
        return out
    }

    /// В китайском гласная — одна строка, в хинди — пара (отдельная и знак при согласной).
    private static func lists(_ value: Any?) -> [String: [String]] {
        guard let object = value as? [String: Any] else { return [:] }
        var out: [String: [String]] = [:]
        for (key, item) in object {
            if let array = item as? [Any] {
                out[key] = array.map { ($0 as? String) ?? "" }
            } else {
                out[key] = [(item as? String) ?? ""]
            }
        }
        return out
    }

    private static func nested(_ value: Any?) -> [String: [String: String]] {
        guard let object = value as? [String: Any] else { return [:] }
        var out: [String: [String: String]] = [:]
        for (key, item) in object { out[key] = strings(item) }
        return out
    }

    private static func pairs(_ value: Any?) -> [(String, String)] {
        guard let array = value as? [Any] else { return [] }
        return array.map { item in
            let pair = item as? [Any] ?? []
            return ((pair.first as? String) ?? "", (pair.count > 1 ? pair[1] as? String : nil) ?? "")
        }
    }
}
