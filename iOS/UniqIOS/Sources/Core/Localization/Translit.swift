import Foundation

/// ФИО и номера аудиторий буквами языка интерфейса: «доц. Иванов И. И.» → «Assoc. Prof. Ivanov I. I.».
/// Порт Translit.kt (Android) и translit.py / i18n.js (мини-апп): одни и те же правила и таблицы.
/// Русский — исходный язык и не меняется.
final class Translit {
    private static let vowels = Array("аеёиоуыэюя")
    private static let iotated = Array("еёюя")
    private static let hard = Array("жшчцр")

    private static func regex(_ pattern: String, ignoreCase: Bool = false) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: ignoreCase ? [.caseInsensitive] : [])
    }

    private static let word = regex("[а-яёәғқңөұүһіїєґў’'ʼ]+", ignoreCase: true)
    private static let cyrillic = regex("[А-Яа-яЁё]")
    private static let initial = regex("([А-ЯЁ])\\.")
    private static let zhGap = regex("([一-鿿]) (?=[一-鿿])")
    private static let slot = regex("\u{0}(\\d+)\u{0}")
    private static let ruLetter = regex("^[а-яё]$", ignoreCase: true)
    private static let latinLetter = regex("^[а-яёa-z]$", ignoreCase: true)

    // Как узнать ФИО без пометки: «Иванов И. И.», «И. И. Иванов», «Иванов Иван Иванович», несколько через запятую.
    private static let titleRu = "(?:(?:доц|проф|ст\\.\\s?преп|преп|асс|зав\\.\\s?каф)\\.?,?\\s+)*"
    private static let surname = "[А-ЯЁ][а-яё]+(?:-[А-ЯЁ][а-яё]+)?"
    private static let initials = "[А-ЯЁ]\\.\\s?(?:[А-ЯЁ]\\.)?"
    private static let strict = titleRu + "(?:" + surname + "\\s+" + initials + "|" + initials + "\\s?" + surname + "|" + surname
        + "\\s+[А-ЯЁ][а-яё]+\\s+[А-ЯЁ][а-яё]+(?:вич|вна|чна|оглы|кызы|улы|қызы))"
    private static let loose = titleRu + "(?:" + surname + "(?:\\s+(?:" + initials + "|[А-ЯЁ][а-яё]+)){0,2}|" + initials + "\\s?" + surname + ")"
    private static let personStrict = regex("^" + strict + "(?:,\\s*" + strict + ")*$")
    private static let personLoose = regex("^" + loose + "(?:,\\s*" + loose + ")*$")

    private let lang: String
    private let tables: NameTables
    private lazy var titles: [(NSRegularExpression, String)] = tables.titles.compactMap { pattern, name in
        guard let compiled = try? NSRegularExpression(pattern: "(?:\(pattern))(?![а-яё])", options: [.caseInsensitive]) else { return nil }
        return (compiled, name)
    }

    init(lang: String, tables: NameTables) {
        self.lang = lang
        self.tables = tables
    }

    static func hasCyrillic(_ text: String) -> Bool {
        cyrillic.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Похоже ли на ФИО (строго: фамилия + инициалы или фамилия-имя-отчество) — такое переводим и без пометки.
    func looksLikePerson(_ text: String) -> Bool { Self.matches(Self.personStrict, text.trimmingCharacters(in: .whitespacesAndNewlines)) }

    /// Мягче: для полей, про которые известно, что это ФИО (преподаватель, студент).
    func looksLikeKnownPerson(_ text: String) -> Bool { Self.matches(Self.personLoose, text.trimmingCharacters(in: .whitespacesAndNewlines)) }

    private func isIn(_ ch: Character?, _ letters: [Character]) -> Bool {
        guard let ch else { return false }
        return letters.contains(ch)
    }

    private func isUpper(_ s: String) -> Bool { s != s.lowercased() && s == s.uppercased() }

    private func capitalFirst(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    private func latin(_ word: String) -> String {
        let whole = word.count > 1 && isUpper(word)
        var out = ""
        for ch in word {
            let s = String(ch)
            let m = tables.latin[s.lowercased()] ?? s
            if !isUpper(s) { out += m } else if whole { out += m.uppercased() } else { out += capitalFirst(m) }
        }
        return out
    }

    private func plain(_ word: String) -> String {
        var out = ""
        for ch in word.lowercased() { out += tables.extra[String(ch)] ?? String(ch) }
        return out.replacingOccurrences(of: "ъ", with: "ь")
    }

    private func be(_ word: String) -> String {
        let low = word.lowercased()
        var out = tables.names[low]
        if out == nil {
            var stem = Array(low)
            var tail = ""
            for (ending, replacement) in tables.endings where low.count > ending.count + 1 && low.hasSuffix(ending) {
                stem = Array(low.dropLast(ending.count))
                tail = replacement
                break
            }
            var chars = ""
            for index in stem.indices {
                let ch = stem[index]
                let prev: Character? = index > 0 ? stem[index - 1] : nil
                let next: Character? = index + 1 < stem.count ? stem[index + 1] : tail.first
                if ch == "щ" { chars += "шч" }
                else if ch == "ъ" { chars += "’" }
                else if ch == "ь" && isIn(prev, Self.hard) { continue }
                else if ch == "и" { chars += isIn(prev, Self.hard + ["щ"]) ? "ы" : "і" }
                else if ch == "е" && isIn(prev, Self.hard) { chars += "э" }
                else if ch == "ё" && isIn(prev, Self.hard) { chars += "о" }
                else if ch == "д" && isIn(next, Array("еёюяиіь")) { chars += "дз" }
                else if ch == "т" && isIn(next, Array("еёюяиіь")) { chars += "ц" }
                else if ch == "в" && isIn(prev, Self.vowels) && !isIn(next, Self.vowels + ["ь"]) { chars += "ў" }
                else { chars.append(ch) }
            }
            out = chars + tail
        }
        let result = out ?? ""
        if word.count > 1 && isUpper(word) { return result.uppercased() }
        return isUpper(String(word.prefix(1))) ? capitalFirst(result) : result
    }

    private func hi(_ word: String) -> String {
        let s = Array(plain(word))
        var out = ""
        var i = 0
        let n = s.count
        let virama = "्"
        let long: [Character: String] = ["и": "ई", "у": "ऊ", "ы": "ई"]
        while i < n {
            let ch = s[i]
            var last = i == n - 1
            if let cons = tables.cons[String(ch)], ch != "й" {
                var next: Character? = i + 1 < n ? s[i + 1] : nil
                out += cons
                if next == "ь" {
                    let after: Character? = i + 2 < n ? s[i + 2] : nil
                    if isIn(after, Self.iotated), let after {
                        out += virama
                        out += after != "е" ? (tables.vow[String(after)]?.first ?? "") : "ये"
                        i += 3
                        continue
                    }
                    i += 1
                    next = after
                    last = i == n - 1
                }
                if let nx = next, let forms = tables.vow[String(nx)] {
                    let fin = i + 1 == n - 1 || (i + 2 < n && s[i + 2] == "й" && i + 2 == n - 1)
                    let second = forms.count > 1 ? forms[1] : ""
                    out += fin ? (tables.final[String(nx)] ?? second) : second
                    i += 2
                    if fin && i < n && s[i] == "й" && isIn(nx, Array("иы")) { i += 1 }       // Дмитрий → द्मित्री
                    continue
                }
                if !last && next != nil && next != "ь" { out += virama }                      // стык согласных
                i += 1
                continue
            }
            if ch == "й" {
                out += out.isEmpty ? "य" : "ई"
                i += 1
                continue
            }
            if let vowel = tables.vow[String(ch)] {
                if ch == "е" && (i == 0 || isIn(s[i - 1], Self.vowels)) { out += "ये" }
                else if last && tables.final[String(ch)] != nil && i > 0 { out += long[ch] ?? "" }
                else { out += vowel.first ?? "" }
                i += 1
                continue
            }
            if ch != "ь" { out.append(ch) }
            i += 1
        }
        return out
    }

    private func zh(_ word: String) -> String {
        let low = word.lowercased()
        if let known = tables.names[low] { return known }
        // Фамилия или отчество от известного имени: Иван-ов → 伊万诺夫, Борис-ов → 鲍里索夫.
        let chars = Array(low)
        var cut = chars.count - 2
        while cut > 2 {
            let stem = String(chars[0..<cut])
            if let known = tables.names[stem], isIn(chars[cut], Self.vowels) {
                var base = known
                let last = String(stem.last ?? " ")
                let bare = tables.syl[last]?[""] ?? ""
                if last != "н" && !bare.isEmpty && base.hasSuffix(bare) { base = String(base.dropLast(bare.count)) }
                return base + zhSyllables(last + String(chars[cut...]))
            }
            cut -= 1
        }
        return zhSyllables(plain(word))
    }

    private func zhSyllables(_ input: String) -> String {
        var chars = Array(input)
        if chars.count > 3, ["ий", "ый", "ей"].contains(String(chars.suffix(2))) { chars.removeLast() }   // Дмитрий → 德米特里
        let s = chars
        var out: [String] = []
        var i = 0
        let n = s.count
        func closed(_ at: Int) -> Bool { at < n && s[at] == "н" && (at + 1 >= n || !isIn(s[at + 1], Self.vowels + ["ь"])) }
        while i < n {
            let ch = s[i]
            if let syllables = tables.syl[String(ch)], ch != "й" {
                var next: Character? = i + 1 < n ? s[i + 1] : nil
                if next == "ь" {
                    let after: Character? = i + 2 < n ? s[i + 2] : nil
                    if isIn(after, Self.iotated + ["и"]) { out.append(syllables["и"] ?? ""); i += 2; continue }
                    i += 1
                    next = after
                }
                if let nx = next, isIn(nx, Self.vowels) {
                    if closed(i + 2), let nasal = tables.nasal["\(ch)\(nx)"] { out.append(nasal); i += 3; continue }
                    out.append(syllables[String(nx)] ?? ""); i += 2; continue
                }
                out.append(syllables[""] ?? ""); i += 1; continue
            }
            if ch == "й" {
                let nx: Character? = i + 1 < n ? s[i + 1] : nil
                if let nx, isIn(nx, Self.vowels) { out.append(tables.syl["й"]?[String(nx)] ?? ""); i += 2 } else { out.append("伊"); i += 1 }
                continue
            }
            if isIn(ch, Self.vowels) {
                if closed(i + 1), let nasal = tables.nasal[String(ch)] { out.append(nasal); i += 2; continue }
                out.append(ch == "е" && i == 0 ? "叶" : (tables.vow[String(ch)]?.first ?? "")); i += 1; continue
            }
            if ch != "ь" { out.append(String(ch)) }
            i += 1
        }
        if out.count > 1 {
            let lastSyllable = out[out.count - 1]
            let end = String(lastSyllable.suffix(1))
            if let replacement = tables.final[end] { out[out.count - 1] = String(lastSyllable.dropLast(1)) + replacement }      // Иванова → 伊瓦诺娃
        }
        return out.joined()
    }

    private func nameWord(_ word: String) -> String {
        switch lang {
        case "en": return latin(word)
        case "be": return be(word)
        case "hi": return hi(word)
        case "zh": return zh(word)
        default: return word
        }
    }

    private func initialLetter(_ letter: String) -> String {
        switch lang {
        case "en", "zh": return latin(letter)
        case "hi":
            let p = plain(letter)
            return tables.cons[p] ?? tables.vow[p]?.first ?? letter
        case "be": return letter == "И" ? "І" : letter
        default: return letter
        }
    }

    /// Замена по регулярке с функцией: closure видит найденное и символ перед ним.
    private static func replace(_ regex: NSRegularExpression, in text: String, _ transform: (NSTextCheckingResult, String, String?) -> String) -> String {
        let ns = text as NSString
        var out = ""
        var cursor = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let before: String? = match.range.location > 0 ? ns.substring(with: NSRange(location: match.range.location - 1, length: 1)) : nil
            out += transform(match, ns.substring(with: match.range), before)
            cursor = match.range.location + match.range.length
        }
        out += ns.substring(from: cursor)
        return out
    }

    /// Номер аудитории — латиницей там, где кириллицу не читают (en, hi, zh); казахский и белорусский — как есть.
    func room(_ value: String) -> String {
        if tables.latin.isEmpty || !Self.hasCyrillic(value) { return value }
        return Self.replace(Self.word, in: value) { _, found, _ in self.latin(found) }
    }

    /// ФИО, одно или несколько, с должностями: «доц. Иванов И. И.» → «Assoc. Prof. Ivanov I. I.».
    func person(_ text: String) -> String {
        if lang == "ru" || text.isEmpty || !Self.hasCyrillic(text) { return text }
        var kept: [String] = []
        var value = text
        for (regex, replacement) in titles {
            let source = value
            value = Self.replace(regex, in: source) { _, found, before in
                if let before, Self.matches(Self.ruLetter, before) { return found }          // часть слова — не должность
                kept.append(replacement)
                return "\u{0}\(kept.count - 1)\u{0}"
            }
        }
        if lang != "kk" {
            let source = value
            value = Self.replace(Self.initial, in: source) { match, found, before in
                if let before, Self.matches(Self.latinLetter, before) { return found }
                let letter = (source as NSString).substring(with: match.range(at: 1))
                return self.initialLetter(letter) + "."
            }
            value = Self.replace(Self.word, in: value) { _, found, _ in self.nameWord(found) }
            if lang == "zh" {
                let source = value
                value = Self.replace(Self.zhGap, in: source) { match, _, _ in (source as NSString).substring(with: match.range(at: 1)) + "·" }
            }
        }
        let source = value
        return Self.replace(Self.slot, in: source) { match, _, _ in
            let index = Int((source as NSString).substring(with: match.range(at: 1))) ?? 0
            return index < kept.count ? kept[index] : ""
        }
    }
}
