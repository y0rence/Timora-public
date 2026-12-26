import Foundation

// MARK: - Режимы занятий

/// Режим занятия набором — как у карточек Quizlet.
enum StudyMode: String, CaseIterable, Identifiable {
    case flashcards
    case learn
    case test
    case write
    case match

    var id: String { rawValue }

    var title: String {
        switch self {
        case .flashcards: return "Карточки"
        case .learn: return "Заучивание"
        case .test: return "Тест"
        case .write: return "Письмо"
        case .match: return "Подбор"
        }
    }

    var symbol: String {
        switch self {
        case .flashcards: return "rectangle.on.rectangle"
        case .learn: return "graduationcap"
        case .test: return "list.clipboard"
        case .write: return "pencil.line"
        case .match: return "arrow.left.arrow.right"
        }
    }

    var subtitle: String {
        switch self {
        case .flashcards: return "Переверните карточку и проверьте себя"
        case .learn: return "Вопросы, пока не запомните всё"
        case .test: return "Выбор, письмо и правда или ложь"
        case .write: return "Напишите термин по определению"
        case .match: return "Найдите пары на время"
        }
    }
}

/// Что показываем на лицевой стороне: термин, определение — или вперемешку.
enum StudyDirection: String, CaseIterable, Identifiable {
    case forward, backward, both

    var id: String { rawValue }

    var title: String {
        switch self {
        case .forward: return "Термин → определение"
        case .backward: return "Определение → термин"
        case .both: return "В обе стороны"
        }
    }

    /// Показываем термин (а отвечаем определением)?
    func showsTerm(_ random: () -> Bool) -> Bool {
        switch self {
        case .forward: return true
        case .backward: return false
        case .both: return random()
        }
    }
}

enum StudySort: String, CaseIterable, Identifiable {
    case original, alphabetical, random

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: return "Как в наборе"
        case .alphabetical: return "По алфавиту"
        case .random: return "Вперемешку"
        }
    }
}

/// Настройки одного занятия.
struct StudyOptions: Hashable {
    var direction = StudyDirection.forward
    var starredOnly = false
    var sort = StudySort.random
    /// Тест из набора: сколько вопросов каждого вида.
    var choice = 5
    var typed = 3
    var trueFalse = 3
}

/// Вопрос занятия по набору: выбор из вариантов или свободный ответ.
enum StudyItem: Identifiable, Hashable {
    case choice(PracticeQuestion, term: String)
    case typed(prompt: String, answer: String, term: String)

    var id: String {
        switch self {
        case .choice(let question, let term): return "q:" + term + ":" + question.prompt
        case .typed(let prompt, _, let term): return "t:" + term + ":" + prompt
        }
    }

    /// Слово карточки, к которой относится вопрос, — по нему записываем прогресс.
    var term: String {
        switch self {
        case .choice(_, let term): return term
        case .typed(_, _, let term): return term
        }
    }
}

/// Доска «Заучивания»: у каждого термина `goal` точек; верный ответ закрывает следующую,
/// неверный — сбрасывает. Термин выучен, когда закрыты все.
struct LearnBoard: Hashable {
    let goal: Int
    private(set) var streak: [String: Int] = [:]

    init(goal: Int = StudyEngine.learnGoal) { self.goal = max(1, goal) }

    func points(of card: PracticeCard) -> Int { streak[card.studyKey] ?? 0 }
    func isDone(_ card: PracticeCard) -> Bool { points(of: card) >= goal }

    mutating func answered(_ card: PracticeCard, known: Bool) {
        streak[card.studyKey] = known ? min(goal, points(of: card) + 1) : 0
    }

    /// Закрытые точки по всем карточкам — для полосы прогресса.
    func filled(_ cards: [PracticeCard]) -> Int { cards.reduce(0) { $0 + points(of: $1) } }
}

// MARK: - Правила занятий

/// Вопросы и правила режимов — без интерфейса, чтобы проверять тестами.
enum StudyEngine {
    /// В «Заучивании»: столько верных ответов подряд, чтобы термин считать выученным.
    static let learnGoal = 2
    /// Пар в одном раунде «Подбора».
    static let matchRound = 5
    /// Длиннее — печатать неудобно, показываем варианты.
    static let typedLimit = 60
    static let letters = ["А", "Б", "В", "Г"]

    /// Карточки занятия: все или только избранные, в выбранном порядке.
    static func cards(_ deck: [PracticeCard], options: StudyOptions, progress: DeckProgress) -> [PracticeCard] {
        let legacyOwners = Set(Dictionary(grouping: deck, by: \.word).values.compactMap { $0.first?.studyKey })
        var cards = options.starredOnly ? deck.filter {
            progress.starred.contains($0.studyKey) || (legacyOwners.contains($0.studyKey) && progress.starred.contains($0.word))
        } : deck
        switch options.sort {
        case .original: break
        case .alphabetical: cards.sort { $0.word.localizedCaseInsensitiveCompare($1.word) == .orderedAscending }
        case .random: cards.shuffle()
        }
        return cards
    }

    /// Сторона вопроса с учётом направления: `true` — спрашиваем термин, отвечаем определением.
    static func asksTerm(_ direction: StudyDirection) -> Bool {
        direction.showsTerm { Bool.random() }
    }

    /// Вопрос с вариантами: термин и до трёх чужих определений (или наоборот).
    /// Для «правды или лжи» нужен только один чужой вариант — его передаём в `distractors`.
    static func choice(for card: PracticeCard, in deck: [PracticeCard], asksTerm: Bool, distractors limit: Int = 3) -> PracticeQuestion? {
        let answer = asksTerm ? card.translation : card.word
        guard !answer.isEmpty else { return nil }
        let others = Set(deck.filter { $0.word != card.word }.map { asksTerm ? $0.translation : $0.word })
        let wrong = others.filter { !$0.isEmpty && $0 != answer }.shuffled().prefix(max(1, limit))
        guard !wrong.isEmpty else { return nil }
        let options = (wrong + [answer]).shuffled()
        return PracticeQuestion(prompt: asksTerm ? card.word : card.translation, options: options,
                                correct: options.firstIndex(of: answer) ?? 0)
    }

    /// «Правда или ложь»: настоящая пара или термин с чужим определением.
    static func trueFalse(for card: PracticeCard, in deck: [PracticeCard], truth: Bool) -> PracticeQuestion? {
        let statement: String
        if truth {
            statement = "\(card.word) — \(card.translation)"
        } else {
            let validAnswers = Set(deck.filter { $0.word == card.word }.map { normalize($0.translation) })
            guard let other = deck.first(where: { !$0.translation.isEmpty && !validAnswers.contains(normalize($0.translation)) })
            else { return nil }
            statement = "\(card.word) — \(other.translation)"
        }
        return PracticeQuestion(prompt: statement, options: ["Верно", "Неверно"], correct: truth ? 0 : 1)
    }

    /// Свободный ответ: спрашиваем одну сторону, печатаем другую.
    static func typed(for card: PracticeCard, asksTerm: Bool) -> StudyItem {
        asksTerm ? .typed(prompt: card.word, answer: card.translation, term: card.word)
                 : .typed(prompt: card.translation, answer: card.word, term: card.word)
    }

    /// Для этого термина печатать неудобно (определение длинное) — лучше варианты.
    static func prefersTyped(_ card: PracticeCard, asksTerm: Bool) -> Bool {
        (asksTerm ? card.translation.count : card.word.count) <= typedLimit
    }

    /// Тест из набора: вопросы перемешаны; карточки для разных видов по возможности разные.
    static func test(from deck: [PracticeCard], options: StudyOptions) -> [StudyItem] {
        guard !deck.isEmpty else { return [] }
        let shift = max(1, deck.count / 3)
        let row = { (offset: Int) in (0..<deck.count).map { deck[($0 + offset) % deck.count] } }
        let choiceCards = row(0), typedCards = row(shift), factCards = row(shift * 2)
        var items: [StudyItem] = []

        for (index, _) in (0..<max(0, options.choice)).enumerated() {
            let card = choiceCards[index % deck.count]
            let asksTerm = asksTerm(options.direction)
            if let question = choice(for: card, in: deck, asksTerm: asksTerm) {
                items.append(.choice(question, term: card.word))
            } else {
                items.append(typed(for: card, asksTerm: asksTerm))
            }
        }
        for (index, _) in (0..<max(0, options.typed)).enumerated() {
            items.append(typed(for: typedCards[index % deck.count], asksTerm: asksTerm(options.direction)))
        }
        // Чередуем настоящие и поддельные пары, чтобы «верно» не было ответом по умолчанию.
        for (index, _) in (0..<max(0, options.trueFalse)).enumerated() {
            let card = factCards[index % deck.count]
            if let question = trueFalse(for: card, in: deck, truth: index % 2 == 0)
                ?? trueFalse(for: card, in: deck, truth: true) {
                items.append(.choice(question, term: card.word))
            }
        }
        return items.shuffled()
    }

    /// «Подбор»: до `matchRound` пар за раунд, раунды идут подряд, время общее.
    static func matchRounds(_ cards: [PracticeCard]) -> [[PracticeCard]] {
        guard !cards.isEmpty else { return [] }
        let size = min(matchRound, cards.count)
        return stride(from: 0, to: cards.count, by: size).map { Array(cards[$0..<min($0 + size, cards.count)]) }
    }

    // MARK: Свободный ответ

    /// Список пар: по строке «термин — определение». Разделитель — табуляция, тире любого вида или стрелка.
    /// Возвращает готовые карточки и число строк, которые разобрать не удалось.
    static func parsePairs(_ text: String) -> (cards: [PracticeCard], bad: Int) {
        var cards: [PracticeCard] = []
        var bad = 0
        for row in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            if let pair = parsePair(String(row)) { cards.append(pair) } else { bad += 1 }
        }
        return (cards, bad)
    }

    static func parsePair(_ row: String) -> PracticeCard? {
        let parts: [String]
        if row.contains("\t") {
            parts = row.components(separatedBy: "\t")
        } else if let separator = [" — ", " – ", " - ", "→", "—", "–"].first(where: { row.contains($0) }),
                  let range = row.range(of: separator) {
            parts = [String(row[..<range.lowerBound]), String(row[range.upperBound...])]
        } else {
            return nil
        }
        let trimmed = parts.map { $0.trimmingCharacters(in: .whitespaces) }
        guard trimmed.count == 2, trimmed.allSatisfy({ !$0.isEmpty && $0.count <= 500 }) else { return nil }
        return PracticeCard(word: trimmed[0], translation: trimmed[1])
    }

    /// Сравниваем без учёта регистра, «ё», знаков препинания и лишних пробелов.
    static func normalize(_ text: String) -> String {
        let lowered = text.lowercased().replacingOccurrences(of: "ё", with: "е")
        let kept = lowered.unicodeScalars.filter { $0 == " " || CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(kept)).split(separator: " ").joined(separator: " ")
    }

    /// Засчитываем ответ: точное совпадение, любой из синонимов через запятую (в коротком определении —
    /// с любой из сторон) или близость в 85% у длинного — мелкая опечатка не должна ломать занятие.
    static func isAccepted(_ typed: String, _ expected: String) -> Bool {
        if isMathAnswer(expected) || isMathAnswer(typed) {
            let given = mathAnswer(typed), right = mathAnswer(expected)
            return !given.isEmpty && given == right
        }
        let given = normalize(typed), right = normalize(expected)
        guard !given.isEmpty, !right.isEmpty else { return false }
        if given == right { return true }
        if right.count <= 40, alternatives(expected).contains(given) { return true }
        if given.count <= 40, alternatives(typed).contains(right) { return true }
        return right.count >= 12 && similarity(given, right) >= 0.85
    }

    private static func isMathAnswer(_ text: String) -> Bool {
        let normalized = mathAnswer(text)
        if normalized.range(of: #"^[+-]?[0-9]+([.,][0-9]+)?(/[+-]?[0-9]+([.,][0-9]+)?)?$"#,
                            options: .regularExpression) != nil { return true }
        if normalized.range(of: #"^[+-][a-z]$|^[+-]?[a-z](?:[+*/-][+-]?[a-z0-9])+$"#,
                            options: .regularExpression) != nil { return true }
        return text.contains { "=±×÷√∑∫^²³".contains($0) }
            || (normalized.rangeOfCharacter(from: .decimalDigits) != nil &&
                normalized.range(of: #"[0-9a-z][+*/-][0-9a-z]"#, options: .regularExpression) != nil)
    }

    private static func mathAnswer(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace }
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
    }

    /// Части короткого текста, перечисленные через запятую, точку с запятой, слеш или вертикальную черту.
    private static func alternatives(_ text: String) -> [String] {
        text.replacingOccurrences(of: "ё", with: "е")
            .components(separatedBy: CharacterSet(charactersIn: ",;/|"))
            .map(normalize)
            .filter { !$0.isEmpty }
    }

    /// Похожесть строк 0…1 по расстоянию Левенштейна.
    static func similarity(_ lhs: String, _ rhs: String) -> Double {
        let a = Array(lhs), b = Array(rhs)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let longest = max(a.count, b.count)
        // Разница длины больше четверти — уже дальше порога, считать нечего.
        guard abs(a.count - b.count) * 4 <= longest else { return 0 }
        var previous = Array(0...b.count)
        for (i, left) in a.enumerated() {
            var current = [i + 1] + Array(repeating: 0, count: b.count)
            for (j, right) in b.enumerated() {
                current[j + 1] = min(previous[j + 1] + 1, current[j] + 1, previous[j] + (left == right ? 0 : 1))
            }
            previous = current
        }
        return 1 - Double(previous[b.count]) / Double(longest)
    }
}
