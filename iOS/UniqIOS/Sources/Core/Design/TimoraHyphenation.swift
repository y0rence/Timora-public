import Foundation

/// Мягкие переносы для русских слов в узких колонках (неделя столбцами на iPad).
/// Без них «телекоммуникационных» рвётся посреди слога и без дефиса; с ними — «телекоммуника-ционных».
/// Знак U+00AD невидим, пока строка не переносится, поэтому в широкой карточке текст не меняется.
enum TimoraHyphenation {
    static let softHyphen: Character = "\u{00AD}"
    private static let vowels = Set("аеёиоуыэюяАЕЁИОУЫЭЮЯ")
    private static let consonants = Set("бвгджзклмнпрстфхцчшщБВГДЖЗКЛМНПРСТФХЦЧШЩ")
    private static let tails = Set("ьъйЬЪЙ")
    /// Короче — переносить незачем.
    private static let minWordLength = 8
    /// Минимум букв по обе стороны переноса.
    private static let minPart = 2

    /// Строка с мягкими переносами в длинных русских словах.
    static func hyphenate(_ text: String) -> String {
        var result = ""
        var word: [Character] = []
        func flush() {
            result += word.count >= minWordLength ? hyphenateWord(word) : String(word)
            word.removeAll(keepingCapacity: true)
        }
        for character in text {
            if character.isLetter { word.append(character) } else { flush(); result.append(character) }
        }
        flush()
        return result
    }

    /// Упрощённые правила русской слоговой разбивки: «гласная | согласная+гласная», «согласная | согласная»
    /// между гласными, «гласная | гласная»; «ь», «ъ», «й» не начинают новую часть.
    private static func hyphenateWord(_ letters: [Character]) -> String {
        guard letters.contains(where: { vowels.contains($0) }) else { return String(letters) }
        var breaks = Set<Int>()   // перенос ПЕРЕД буквой с этим индексом
        func vowelBefore(_ index: Int) -> Bool { letters[..<index].contains { vowels.contains($0) } }
        func vowelFrom(_ index: Int) -> Bool { letters[index...].contains { vowels.contains($0) } }
        for i in 1..<letters.count {
            let previous = letters[i - 1], current = letters[i]
            guard !tails.contains(current), vowelBefore(i), vowelFrom(i) else { continue }
            let next: Character? = i + 1 < letters.count ? letters[i + 1] : nil
            if vowels.contains(previous), consonants.contains(current), let next, vowels.contains(next) {
                breaks.insert(i)                       // те|ле
            } else if consonants.contains(current),
                      tails.contains(previous) || (consonants.contains(previous) && i >= 2 && vowels.contains(letters[i - 2])) {
                breaks.insert(i)                       // ком|му, здрав|ствуйте, конь|ки
            } else if vowels.contains(previous), vowels.contains(current) {
                breaks.insert(i)                       // ци|он
            }
        }
        var output = ""
        for (index, letter) in letters.enumerated() {
            if breaks.contains(index), index >= minPart, letters.count - index >= minPart { output.append(softHyphen) }
            output.append(letter)
        }
        return output
    }
}
