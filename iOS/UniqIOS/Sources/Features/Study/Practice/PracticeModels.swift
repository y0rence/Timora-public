import Foundation
import PDFKit

// MARK: - Данные

/// Карточка «термин — определение» (или слово — перевод).
struct PracticeCard: Codable, Hashable {
    var word: String
    var translation: String
    var payload: [String: String] { ["word": word, "translation": translation] }
    var studyKey: String { "\(word.utf8.count):\(word)\(translation)" }
}

/// Набор с сервера: в ленте приходят только сведения (число карточек), сами карточки — по запросу.
/// Кодируется тоже без карточек — так лента хранится офлайн-копией.
struct PracticeDeck: Codable, Identifiable, Hashable {
    let id: String
    var cards: [PracticeCard]?
    var count: Int?
    var canDelete = false
    var title = ""
    var lesson = ""
    var lessonName = ""
    var personal = false
    var mine = false
    var updated = 0

    enum CodingKeys: String, CodingKey { case id, cards, count, canDelete, title, lesson, lessonName, personal, mine, updated }

    init(id: String, cards: [PracticeCard]? = nil, title: String = "", lesson: String = "", personal: Bool = false,
         canDelete: Bool = true) {
        self.id = id
        self.cards = cards
        self.title = title
        self.lesson = lesson
        self.personal = personal
        self.canDelete = canDelete
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        // Старые ответы и другие платформы присылают разный набор полей — нехватка любого не роняет список.
        cards = try? c.decodeIfPresent([PracticeCard].self, forKey: .cards)
        count = try? c.decodeIfPresent(Int.self, forKey: .count)
        canDelete = (try? c.decodeIfPresent(Bool.self, forKey: .canDelete)) ?? false
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        lesson = (try? c.decodeIfPresent(String.self, forKey: .lesson)) ?? ""
        lessonName = (try? c.decodeIfPresent(String.self, forKey: .lessonName)) ?? ""
        personal = (try? c.decodeIfPresent(Bool.self, forKey: .personal)) ?? false
        mine = (try? c.decodeIfPresent(Bool.self, forKey: .mine)) ?? false
        updated = (try? c.decodeIfPresent(Int.self, forKey: .updated)) ?? 0
    }

    /// Название для списка: своё имя набора, иначе имя пары.
    var name: String { title.isEmpty ? lessonName : title }
    var size: Int { count ?? cards?.count ?? 0 }
}

struct PracticeDecks: Decodable { let items: [PracticeDeck] }

struct PracticeCardsResponse: Decodable { let cards: [PracticeCard] }

/// Вопрос с вариантами: из набора карточек или составленный ИИ (тогда с пояснением).
struct PracticeQuestion: Decodable, Hashable, Identifiable {
    let prompt: String
    let options: [String]
    let correct: Int
    var explain = ""

    var id: String { prompt }

    enum CodingKeys: String, CodingKey { case prompt, options, correct, explain }

    init(prompt: String, options: [String], correct: Int, explain: String = "") {
        self.prompt = prompt
        self.options = options
        self.correct = correct
        self.explain = explain
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        prompt = (try? c.decodeIfPresent(String.self, forKey: .prompt)) ?? ""
        options = (try? c.decodeIfPresent([String].self, forKey: .options)) ?? []
        correct = (try? c.decodeIfPresent(Int.self, forKey: .correct)) ?? -1
        explain = (try? c.decodeIfPresent(String.self, forKey: .explain)) ?? ""
    }

    /// Вопрос, на который можно ответить: четыре разных варианта и верный среди них.
    var isValid: Bool {
        options.count == 4 && Set(options).count == 4 && (0..<4).contains(correct) && !prompt.isEmpty
    }

    /// Те же вопрос и варианты в другом порядке — так повторное прохождение не заучивает позицию ответа.
    func permuted() -> PracticeQuestion {
        let order = options.indices.shuffled()
        return PracticeQuestion(prompt: prompt, options: order.map { options[$0] },
                                correct: order.firstIndex(of: correct) ?? correct, explain: explain)
    }
}

struct PracticeQuizResponse: Decodable { let questions: [PracticeQuestion] }

/// Итог тренировочного теста — для истории на экране подготовки.
struct QuizRecord: Codable, Identifiable, Hashable {
    let id: String
    let date: Date
    let total: Int
    let correct: Int
    let seconds: Int
    var title = ""

    var score: Int { total > 0 ? Int((Double(correct) / Double(total) * 100).rounded()) : 0 }
}

// MARK: - Где лежит набор

/// Набор живёт у пары учебной группы или в личном пространстве — без пары, виден только владельцу.
struct PracticeScope: Hashable {
    static let personalLesson = "personal"

    var owner: String
    var lesson: String
    var personal: Bool
    var institution: String
    var group: String

    /// Ключ пары — «дата|время|название», как в расписании.
    static func lesson(_ key: String, owner: String, institution: String, group: String) -> PracticeScope {
        PracticeScope(owner: owner, lesson: key, personal: false, institution: institution, group: group)
    }

    static func own(owner: String) -> PracticeScope {
        PracticeScope(owner: owner, lesson: personalLesson, personal: true, institution: "", group: "")
    }

    /// Тот же ключ, что у прежних черновиков карточек, — после обновления они остаются на месте.
    var draftKey: String {
        let parts = personal ? [owner, Self.personalLesson] : [owner, institution, group, lesson]
        return "v2:" + parts.map { "\($0.utf8.count):\($0)" }.joined()
    }

    var request: [String: Any] {
        var body: [String: Any] = ["lesson": personal ? Self.personalLesson : lesson]
        if personal {
            body["personal"] = true
        } else {
            // Страховка от чужой группы: сервер сверит с той, что подтверждена у устройства.
            body["expectedInstitution"] = institution
            body["expectedGroup"] = group
        }
        return body
    }

    /// Название пары без даты и времени.
    var lessonTitle: String {
        let parts = lesson.split(separator: "|", maxSplits: 2).map(String.init)
        return parts.count == 3 ? parts[2] : lesson
    }
}

/// Прежнее имя пространства набора — так его знают расписание и заметки.
typealias StudyPracticeScope = PracticeScope

extension PracticeScope {
    init(owner: String, institution: String, group: String, lesson: String) {
        self = .lesson(lesson, owner: owner, institution: institution, group: group)
    }
}

// MARK: - Черновики

/// Ещё не опубликованный набор: те же карточки, что увидит группа после «Показать группе».
struct PracticeDraft: Codable, Hashable {
    var id: String
    var title = ""
    var cards: [PracticeCard]

    init(id: String, title: String = "", cards: [PracticeCard]) {
        self.id = id
        self.title = title
        self.cards = cards
    }

    enum CodingKeys: String, CodingKey { case id, title, cards }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        cards = try c.decode([PracticeCard].self, forKey: .cards)
    }
}

enum PracticeDrafts {
    static let key = "studyPracticeDrafts"

    static func load() -> [String: PracticeDraft] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: PracticeDraft].self, from: data)) ?? [:]
    }

    static func save(_ drafts: [String: PracticeDraft]) {
        if let data = try? JSONEncoder().encode(drafts) { UserDefaults.standard.set(data, forKey: key) }
    }

    /// Черновик пространства. Прежние сборки хранили его под ключом самой пары — переносим, чтобы наборы не пропали.
    static func draft(for scope: PracticeScope) -> PracticeDraft? {
        var drafts = load()
        if let current = drafts[scope.draftKey] { return current }
        guard !scope.personal, let legacy = drafts.removeValue(forKey: scope.lesson) else { return nil }
        drafts[scope.draftKey] = legacy
        save(drafts)
        return legacy
    }

    /// id остаётся прежним, чтобы опубликованный набор обновлялся, а не плодился.
    static func store(_ cards: [PracticeCard], title: String, id: String, scope: PracticeScope) {
        var drafts = load()
        drafts[scope.draftKey] = PracticeDraft(id: id, title: title, cards: cards)
        save(drafts)
    }

    static func remove(scope: PracticeScope) {
        var drafts = load()
        drafts.removeValue(forKey: scope.draftKey)
        save(drafts)
    }
}

// MARK: - Повторение

/// Состояние одной карточки: ступень интервала и счётчики.
struct CardProgress: Codable, Hashable {
    var box = 0
    var streak = 0
    var lapses = 0
    var reviews = 0
    var due = Date.distantPast
}

/// Прогресс набора: карточки (по слову на лицевой стороне), избранные термины и итоги занятий.
struct DeckProgress: Codable, Hashable {
    var cards: [String: CardProgress] = [:]
    var sessions = 0
    var lastStudied: Date?
    var known = 0
    var seen = 0
    var starred: Set<String> = []
    /// Лучшее время в «Подборе», секунды.
    var bestMatch: Int?

    init() {}

    private enum CodingKeys: String, CodingKey { case cards, sessions, lastStudied, known, seen, starred, bestMatch }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cards = (try? c.decodeIfPresent([String: CardProgress].self, forKey: .cards)) ?? [:]
        sessions = (try? c.decodeIfPresent(Int.self, forKey: .sessions)) ?? 0
        lastStudied = (try? c.decodeIfPresent(Date.self, forKey: .lastStudied)) ?? nil
        known = (try? c.decodeIfPresent(Int.self, forKey: .known)) ?? 0
        seen = (try? c.decodeIfPresent(Int.self, forKey: .seen)) ?? 0
        starred = (try? c.decodeIfPresent(Set<String>.self, forKey: .starred)) ?? []
        bestMatch = (try? c.decodeIfPresent(Int.self, forKey: .bestMatch)) ?? nil
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(cards, forKey: .cards)
        try c.encode(sessions, forKey: .sessions)
        try c.encodeIfPresent(lastStudied, forKey: .lastStudied)
        try c.encode(known, forKey: .known)
        try c.encode(seen, forKey: .seen)
        try c.encode(starred, forKey: .starred)
        try c.encodeIfPresent(bestMatch, forKey: .bestMatch)
    }
}

/// Расписание повторений: верный ответ отодвигает карточку на следующую ступень, неверный — возвращает к «сегодня».
/// На раунд берём то, что пора повторить, потом новое — студент не перечитывает выученное каждый день.
enum ReviewPlan {
    /// 0 — сегодня, затем через день, 3, 7, 14 и 30 дней.
    static let intervals: [TimeInterval] = [0, 86_400, 3 * 86_400, 7 * 86_400, 14 * 86_400, 30 * 86_400]
    static let masteredBox = 3

    static func state(_ card: PracticeCard, _ progress: DeckProgress) -> CardProgress {
        progress.cards[card.studyKey] ?? progress.cards[card.word] ?? CardProgress()
    }

    /// Пора повторять: карточки без записи и те, у кого подошёл срок.
    static func isDue(_ card: PracticeCard, _ progress: DeckProgress, now: Date) -> Bool {
        state(card, progress).due <= now
    }

    static func dueCount(_ cards: [PracticeCard], _ progress: DeckProgress, now: Date) -> Int {
        cards.filter { isDue($0, progress, now: now) }.count
    }

    /// Сначала то, что пора повторить, затем остальное; вперемешку — если включили.
    static func dueFirst(_ cards: [PracticeCard], progress: DeckProgress, now: Date, shuffled: Bool) -> [PracticeCard] {
        var due = cards.filter { isDue($0, progress, now: now) }
        var later = cards.filter { !isDue($0, progress, now: now) }
        if shuffled {
            due.shuffle()
            later.shuffle()
        }
        return due + later
    }

    /// Ответ студента: «знаю» — ступень выше и новый срок, «не знаю» — снова сегодня.
    static func record(_ known: Bool, _ card: PracticeCard, _ progress: inout DeckProgress, now: Date) {
        var state = state(card, progress)
        progress.cards[card.word] = nil
        state.reviews += 1
        if known {
            state.streak += 1
            state.box = min(intervals.count - 1, state.box + 1)
        } else {
            state.streak = 0
            state.lapses += 1
            state.box = 0
        }
        state.due = now.addingTimeInterval(intervals[state.box])
        progress.cards[card.studyKey] = state
        progress.seen += 1
        if known { progress.known += 1 }
        progress.lastStudied = now
    }

    /// Доля выученных (третья ступень и выше), в процентах.
    static func mastery(_ cards: [PracticeCard], _ progress: DeckProgress) -> Int {
        guard !cards.isEmpty else { return 0 }
        let learned = cards.filter { state($0, progress).box >= masteredBox }.count
        return Int((Double(learned) / Double(cards.count) * 100).rounded())
    }

    /// Когда карточка снова попадёт в раунд.
    static func when(_ card: PracticeCard, _ progress: DeckProgress, now: Date) -> String {
        let left = state(card, progress).due.timeIntervalSince(now)
        if left <= 0 { return "сегодня" }
        let days = Int((left / 86_400).rounded(.up))
        if days == 1 { return "завтра" }
        if days < 7 { return "через \(days) \(TimoraPlural.days(days))" }
        if days < 28 { return "через \(days / 7) \(TimoraPlural.pick(days / 7, "неделю", "недели", "недель"))" }
        return "через месяц"
    }
}

// MARK: - Материал для ИИ

enum PracticeMaterial {
    /// Предел запроса к модели на сервере.
    static let limit = 60_000

    /// Выделяемый текст PDF: первые `limit` знаков, чтобы уложиться в запрос.
    static func pdf(_ url: URL) throws -> String {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 40 * 1024 * 1024, let document = PDFDocument(url: url), !document.isLocked,
              let text = document.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            throw PracticeError.pdf
        }
        return String(text.prefix(limit))
    }

    /// Текст HTML-материала (страницы курса) с переносами между абзацами — так модели проще видеть структуру.
    static func plainText(_ html: String) -> String {
        let breaks = html.replacingOccurrences(
            of: "(?i)</(p|li|div|h[1-6]|tr|table|blockquote|pre)>|<br\\s*/?>",
            with: "\n", options: .regularExpression)
        return EiosFormat.plainKeepingLines(breaks).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Короткое название материала — первая осмысленная строка (для истории тестов).
    static func title(for text: String) -> String {
        for line in text.split(whereSeparator: \.isNewline) {
            var title = line.trimmingCharacters(in: .whitespaces)
            if title.lowercased().hasPrefix("тема:") { title = String(title.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
            guard !title.isEmpty else { continue }
            return title.count > 60 ? String(title.prefix(60)) + "…" : title
        }
        return ""
    }
}

enum PracticeError: LocalizedError {
    case pdf, tooLong, missing

    var errorDescription: String? {
        switch self {
        case .pdf: return "Выберите PDF с выделяемым текстом до 40 МБ."
        case .tooLong: return "Материал длиннее 60 000 знаков. Возьмите часть текста или одну главу."
        case .missing: return "Набор не найден. Возможно, его уже удалили."
        }
    }
}

// MARK: - Хранилище

/// Карточки и подготовка к тесту: лента наборов, прогресс повторений, история тестов, генерация ИИ.
@Observable
@MainActor
final class PracticeStore {
    static let shared = PracticeStore()
    static let historyLimit = 50

    private(set) var progress: [String: DeckProgress] = [:]
    private(set) var feed: [PracticeDeck] = []
    /// Прошедшие тренировочные тесты — новые первыми.
    private(set) var quizHistory: [QuizRecord] = []
    var feedState: TimoraLoadState = .idle
    var feedError = ""
    /// Сменился состав наборов — списки перечитывают.
    private(set) var generation = 0
    private var loading = false
    /// Демо включён принудительно — отладочными ссылками; иначе смотрим на флаг демо-аккаунта.
    private var forcedDemo = false

    @ObservationIgnored private let client = TimoraAppClient.shared
    @ObservationIgnored private let namespace = ProtectedFileCache.Namespace.practice.rawValue

    private init() {
        progress = Self.cached("progress") ?? [:]
        quizHistory = Self.cached("quizzes") ?? []
        if !ReviewDemo.isActive { feed = Self.cached("feed") ?? [] }
    }

    private static func cached<T: Codable>(_ key: String) -> T? {
        ProtectedFileCache.read(T.self, namespace: ProtectedFileCache.Namespace.practice.rawValue, key: key)?.value
    }

    private func persist() {
        let progress = progress, quizzes = quizHistory
        ProtectedFileCache.writeInBackground(CacheRecord(value: progress, savedAt: .timoraNow, expiresAt: nil),
                                              namespace: namespace, key: "progress")
        ProtectedFileCache.writeInBackground(CacheRecord(value: quizzes, savedAt: .timoraNow, expiresAt: nil),
                                              namespace: namespace, key: "quizzes")
    }

    var isDemo: Bool { forcedDemo || ReviewDemo.isActive }

    /// Ответы приложения на вымышленных данных (отладочные ссылки, съёмка экранов).
    func useDemo() {
        guard !forcedDemo else { return }
        forcedDemo = true
        feed = []
        feedState = .idle
        generation += 1
    }

    /// Суммарно карточек на сегодня во всех наборах ленты.
    var dueTotal: Int {
        feed.reduce(0) { $0 + ReviewPlan.dueCount($1.cards ?? [], progress(for: $1.id), now: .timoraNow) }
    }

    func progress(for id: String) -> DeckProgress { progress[id] ?? DeckProgress() }

    func change(_ id: String, _ update: (inout DeckProgress) -> Void) {
        var next = progress[id] ?? DeckProgress()
        update(&next)
        progress[id] = next
        persist()
    }

    func forget() {
        progress = [:]
        quizHistory = []
        feed = []
        feedState = .idle
        feedError = ""
        forcedDemo = false
        generation += 1
    }

    func recordQuiz(total: Int, correct: Int, seconds: Int, title: String) {
        quizHistory.insert(QuizRecord(id: UUID().uuidString, date: .timoraNow, total: total, correct: correct,
                                      seconds: seconds, title: title), at: 0)
        quizHistory = Array(quizHistory.prefix(Self.historyLimit))
        persist()
    }

    func clearQuizHistory() {
        quizHistory = []
        persist()
    }

    /// Лента наборов: свои (в том числе личные) и наборы группы. `force` — переспросить сервер.
    func loadFeed(force: Bool) async {
        if isDemo {
            feed = PracticeDemo.decks()
            feedState = .loaded
            return
        }
        if loading { return }
        loading = true
        defer { loading = false }
        if feed.isEmpty { feedState = .loading }
        do {
            let result: PracticeDecks = try await client.post("study-practice/all", [:], timeout: 30)
            feed = result.items
            feedError = ""
            feedState = result.items.isEmpty ? .empty : .loaded
            ProtectedFileCache.writeInBackground(CacheRecord(value: feed, savedAt: .timoraNow, expiresAt: nil),
                                                  namespace: namespace, key: "feed")
        } catch {
            feedError = TimoraAppError.describe(error)
            // Сохранённая лента остаётся: учить карточки можно и без сети.
            if feed.isEmpty { feedState = .failed(feedError) } else { feedState = .offline(cached: true) }
        }
    }

    func decks(in scope: PracticeScope) async throws -> [PracticeDeck] {
        if isDemo { return PracticeDemo.decks().filter { $0.personal == scope.personal && (scope.personal || $0.lesson == scope.lesson) } }
        var body = scope.request
        body["metadata"] = true
        let result: PracticeDecks = try await client.post("study-practice/list", body, timeout: 30)
        return result.items.map { deck in
            var deck = deck
            deck.lesson = scope.lesson
            deck.personal = scope.personal
            return deck
        }
    }

    func deck(_ id: String, scope: PracticeScope) async throws -> PracticeDeck {
        if isDemo {
            guard let deck = PracticeDemo.decks().first(where: { $0.id == id }) else { throw PracticeError.missing }
            return deck
        }
        var body = scope.request
        body["id"] = id
        let result: PracticeDeck = try await client.post("study-practice/get", body, timeout: 30)
        var deck = result
        deck.lesson = scope.lesson
        deck.personal = scope.personal
        if let cards = deck.cards, let saved = progress[id] {
            var migrated = saved
            for card in cards {
                if let previous = migrated.cards.removeValue(forKey: card.word) {
                    migrated.cards[card.studyKey] = migrated.cards[card.studyKey] ?? previous
                }
                if migrated.starred.remove(card.word) != nil { migrated.starred.insert(card.studyKey) }
            }
            if migrated != saved {
                progress[id] = migrated
                persist()
            }
        }
        return deck
    }

    func publish(id: String, title: String, cards: [PracticeCard], scope: PracticeScope) async throws {
        if isDemo {
            PracticeDemo.save(id: id, title: title, cards: cards, scope: scope)
            feed = PracticeDemo.decks()
            feedState = .loaded
            generation += 1
            return
        }
        var body = scope.request
        body["id"] = id
        body["title"] = String(title.trimmingCharacters(in: .whitespaces).prefix(80))
        body["cards"] = cards.prefix(100).map(\.payload)
        try await client.send("study-practice/publish", body)
        generation += 1
    }

    func remove(_ id: String, scope: PracticeScope) async throws {
        if isDemo {
            PracticeDemo.remove(id: id)
            feed = PracticeDemo.decks()
            generation += 1
            return
        }
        var body = scope.request
        body["id"] = id
        try await client.send("study-practice/remove", body)
        feed.removeAll { $0.id == id }
        progress[id] = nil
        persist()
        generation += 1
    }

    /// Карточки из конспекта: пары «термин — определение».
    func generateCards(text: String, count: Int, topic: String) async throws -> [PracticeCard] {
        if isDemo { return PracticeDemo.cards(count: count) }
        let result: PracticeCardsResponse = try await client.post(
            "study-practice/cards", ["text": text, "count": count, "topic": topic], timeout: 100)
        return result.cards
    }

    /// Тренировочный тест из материала: вопросы с вариантами и пояснениями.
    func generateQuiz(text: String, count: Int) async throws -> [PracticeQuestion] {
        if isDemo { return Array(PracticeDemo.questions.shuffled().prefix(count)) }
        let result: PracticeQuizResponse = try await client.post(
            "study-practice/quiz", ["text": text, "count": count], timeout: 150)
        var seen: Set<String> = []
        // Повторяющиеся и битые вопросы (модель иногда путает номер ответа) в тест не попадают.
        return result.questions.filter { $0.isValid && seen.insert($0.prompt).inserted }
    }
}

/// Вымышленные наборы и вопросы демо-аккаунта: приложение отвечает само, генерация не уходит в модель.
enum PracticeDemo {
    private static var owned: [(scope: PracticeScope, deck: PracticeDeck)] = []
    private static var removed: Set<String> = []

    static func decks() -> [PracticeDeck] {
        // Набор группы составил одногруппник: открыть и учить можно, изменить — нет.
        var english = PracticeDeck(id: "demo-deck-1", cards: self.english, lesson: "2026-12-04|10:00|English",
                                   personal: false, canDelete: false)
        english.lessonName = "English"
        let base = [english, personal("demo-deck-2", "Термины ООП", terms), personal("demo-deck-3", "Пределы", limits)]
        return (owned.map(\.deck) + base).filter { !removed.contains($0.id) }
    }

    private static func personal(_ id: String, _ title: String, _ cards: [PracticeCard]) -> PracticeDeck {
        var deck = PracticeDeck(id: id, cards: cards, title: title, lesson: PracticeScope.personalLesson, personal: true)
        deck.mine = true
        return deck
    }

    static func save(id: String, title: String, cards: [PracticeCard], scope: PracticeScope) {
        owned.removeAll { $0.deck.id == id }
        removed.remove(id)
        var deck = PracticeDeck(id: id, cards: cards, title: title, lesson: scope.lesson, personal: scope.personal)
        deck.mine = true
        deck.lessonName = scope.personal ? "" : scope.lessonTitle
        owned.append((scope, deck))
    }

    static func remove(id: String) {
        owned.removeAll { $0.deck.id == id }
        removed.insert(id)
    }

    static func cards(count: Int) -> [PracticeCard] {
        let pool = terms + limits + english
        return (0..<max(0, count)).map { pool[$0 % pool.count] }
    }

    static let questions: [PracticeQuestion] = [
        PracticeQuestion(prompt: "Чему равен предел sin x / x при x → 0?", options: ["0", "1", "∞", "не существует"],
                         correct: 1, explain: "Первый замечательный предел: отношение стремится к единице."),
        PracticeQuestion(prompt: "Что такое полиморфизм?", options: [
            "Сокрытие полей класса", "Выполнение метода наследника через указатель на базовый класс",
            "Копирование объекта", "Объединение классов в модуль"],
                         correct: 1, explain: "Виртуальный метод выбирается по реальному типу объекта."),
        PracticeQuestion(prompt: "Какая сложность поиска в хеш-таблице в среднем?", options: ["O(1)", "O(log n)", "O(n)", "O(n²)"],
                         correct: 0, explain: "При хорошей хеш-функции доступ идёт напрямую по индексу."),
        PracticeQuestion(prompt: "Код состояния HTTP «не найдено»:", options: ["200", "301", "404", "500"],
                         correct: 2, explain: "404 Not Found — сервер не нашёл ресурс по адресу."),
        PracticeQuestion(prompt: "Кто базовый класс в записи class Student : public Person?",
                         options: ["Student", "Person", "public", "классов нет"],
                         correct: 1, explain: "После двоеточия указывается базовый класс."),
        PracticeQuestion(prompt: "Производная константы равна:", options: ["самой константе", "единице", "нулю", "не существует"],
                         correct: 2, explain: "Константа не меняется, поэтому скорость её изменения — ноль."),
        PracticeQuestion(prompt: "Что делает инкапсуляция?", options: [
            "Создаёт объекты в памяти", "Объединяет данные и методы и скрывает внутренние поля",
            "Удаляет неиспользуемые классы", "Ускоряет компиляцию"],
                         correct: 1, explain: "Поля доступны только через методы класса."),
        PracticeQuestion(prompt: "sin x / x при x → 0 — это…", options: [
            "второй замечательный предел", "первый замечательный предел", "правило Лопиталя", "ряд Тейлора"],
                         correct: 1, explain: "Первый замечательный предел равен единице."),
        PracticeQuestion(prompt: "Непрерывна ли функция в точке, где предел равен её значению?", options: [
            "да, по определению", "нет, нужны производные", "только слева", "только для многочленов"],
                         correct: 0, explain: "Равенство предела значению — определение непрерывности."),
        PracticeQuestion(prompt: "Чему равно «to assess»?", options: [
            "оценивать", "внедрять", "наследовать", "скрывать"],
                         correct: 0, explain: "to assess — оценивать, определять значение."),
    ]

    static let english: [PracticeCard] = [
        PracticeCard(word: "to assess", translation: "оценивать"),
        PracticeCard(word: "accurate", translation: "точный"),
        PracticeCard(word: "to implement", translation: "внедрять, реализовывать"),
        PracticeCard(word: "framework", translation: "каркас, инфраструктура"),
        PracticeCard(word: "to derive", translation: "выводить, происходить"),
        PracticeCard(word: "roughly", translation: "грубо, приблизительно"),
        PracticeCard(word: "to enhance", translation: "улучшать, усиливать"),
        PracticeCard(word: "reliable", translation: "надёжный"),
    ]

    static let terms: [PracticeCard] = [
        PracticeCard(word: "Наследование", translation: "Класс-наследник получает поля и методы базового класса."),
        PracticeCard(word: "Инкапсуляция", translation: "Скрытие внутренних полей за методами доступа."),
        PracticeCard(word: "Полиморфизм", translation: "Один интерфейс — разное поведение у разных типов."),
        PracticeCard(word: "Абстрактный класс", translation: "Класс с хотя бы одним чисто виртуальным методом."),
        PracticeCard(word: "Виртуальный метод", translation: "Метод, который переопределяется в наследнике."),
        PracticeCard(word: "Конструктор", translation: "Метод, который создаёт и настраивает объект."),
    ]

    static let limits: [PracticeCard] = [
        PracticeCard(word: "Предел функции", translation: "Число, к которому значения функции приближаются у точки."),
        PracticeCard(word: "Бесконечно малая", translation: "Величина, стремящаяся к нулю."),
        PracticeCard(word: "Замечательный предел", translation: "sin x / x → 1 при x → 0."),
        PracticeCard(word: "Непрерывность", translation: "Предел в точке равен значению функции в ней."),
        PracticeCard(word: "Производная", translation: "Скорость изменения функции в точке."),
    ]
}
