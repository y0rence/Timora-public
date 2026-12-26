import Foundation

// MARK: - Устойчивый разбор ответов

/// Поле ответа ЭИОС: если ключа нет или значение неожиданного типа — берётся значение по умолчанию,
/// а не роняется весь список. Moodle наращивает ответы плагинами факультетов.
@propertyWrapper
struct EiosDefault<Value: Codable & Hashable & EiosFallback>: Codable, Hashable {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    init(from decoder: Decoder) throws { wrappedValue = (try? Value(from: decoder)) ?? Value.eiosFallback }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

protocol EiosFallback { static var eiosFallback: Self { get } }

extension String: EiosFallback { static var eiosFallback: String { "" } }
extension Int: EiosFallback { static var eiosFallback: Int { 0 } }
extension Double: EiosFallback { static var eiosFallback: Double { 0 } }
extension Bool: EiosFallback { static var eiosFallback: Bool { false } }
extension Array: EiosFallback where Element: Codable & Hashable { static var eiosFallback: Self { [] } }
extension Optional: EiosFallback where Wrapped: Codable & Hashable { static var eiosFallback: Wrapped? { nil } }

/// Номер вопроса: Moodle присылает его то числом, то строкой, то null.
@propertyWrapper
struct EiosLenientText: Codable, Hashable {
    var wrappedValue: String?
    init(wrappedValue: String?) { self.wrappedValue = wrappedValue }
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            wrappedValue = text.isEmpty ? nil : text
        } else if let number = try? container.decode(Double.self) {
            wrappedValue = number == number.rounded() ? String(Int(number)) : String(number)
        } else {
            wrappedValue = nil
        }
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

/// Балл («maxmark», «mark»): то 1, то «1.00000», то null.
@propertyWrapper
struct EiosLenientNumber: Codable, Hashable {
    var wrappedValue: Double?
    init(wrappedValue: Double?) { self.wrappedValue = wrappedValue }
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Double.self) {
            wrappedValue = value
        } else if let text = try? container.decode(String.self) {
            wrappedValue = Double(text.replacingOccurrences(of: ",", with: "."))
        } else {
            wrappedValue = nil
        }
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

// MARK: - Разбор ответов сервера

extension KeyedDecodingContainer {
    /// Поле ответа ЭИОС: нет ключа, null или неожиданный тип — значение по умолчанию, а не ошибка.
    /// Синтез Decodable такого не даёт: один отсутствующий ключ ронял бы весь список работ.
    func eios<T: Codable & Hashable & EiosFallback>(_ type: T.Type, forKey key: Key, or fallback: T? = nil) -> T {
        ((try? decodeIfPresent(EiosDefault<T>.self, forKey: key)) ?? nil)?.wrappedValue
            ?? fallback ?? T.eiosFallback
    }

    func eiosText(_ key: Key) -> String? {
        (try? decodeIfPresent(EiosLenientText.self, forKey: key))??.wrappedValue
    }

    func eiosNumber(_ key: Key) -> Double? {
        (try? decodeIfPresent(EiosLenientNumber.self, forKey: key))??.wrappedValue
    }
}

// MARK: - «Мои курсы»

/// Курс с «Моих курсов» (eios.sibsutis.ru). Файлы и обложка — подписанные ссылки на прокси Timora.
struct EiosCourse: Codable, Identifiable, Hashable {
    var id = 0
    @EiosDefault var name = ""
    @EiosDefault var short = ""
    @EiosDefault var summary = ""
    @EiosDefault var image = ""
    @EiosDefault var progress: Int? = nil
    @EiosDefault var favourite = false
    @EiosDefault var lastAccess = 0
    @EiosDefault var past = false
    enum CodingKeys: String, CodingKey { case id, name, short, summary, image, progress, favourite, lastAccess, past }
}

// Разбор ответа — в расширении, чтобы у модели остался обычный инициализатор.
extension EiosCourse {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.eios(Int.self, forKey: .id)
        name = c.eios(String.self, forKey: .name)
        short = c.eios(String.self, forKey: .short)
        summary = c.eios(String.self, forKey: .summary)
        image = c.eios(String.self, forKey: .image)
        progress = c.eios(Int?.self, forKey: .progress)
        favourite = c.eios(Bool.self, forKey: .favourite, or: false)
        lastAccess = c.eios(Int.self, forKey: .lastAccess)
        past = c.eios(Bool.self, forKey: .past, or: false)
    }
}

/// Файл курса: url — адрес через прокси Timora (/api/mini/eios/file/…), сайт вуза не нужен.
struct EiosFile: Codable, Hashable, Identifiable {
    var id: String { url }
    @EiosDefault var name = ""
    @EiosDefault var path = "/"
    @EiosDefault var size = 0
    @EiosDefault var mime = ""
    @EiosDefault var url = ""
    @EiosDefault var modified = 0

    init(name: String = "", url: String = "", size: Int = 0, mime: String = "", modified: Int = 0) {
        self.name = name
        self.url = url
        self.size = size
        self.mime = mime
        self.modified = modified
    }

    var isPDF: Bool { mime == "application/pdf" || name.lowercased().hasSuffix(".pdf") }
    var isImage: Bool {
        mime.hasPrefix("image/") || ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "svg"].contains(
            (name as NSString).pathExtension.lowercased())
    }

    /// «1,4 МБ», «320 КБ».
    var sizeText: String? {
        guard size > 0 else { return nil }
        let units = ["Б", "КБ", "МБ", "ГБ"]
        var value = Double(size)
        var unit = 0
        while value >= 1024, unit < units.count - 1 { value /= 1024; unit += 1 }
        let text = unit == 0 ? String(Int(value)) : String(format: value >= 10 ? "%.0f" : "%.1f", value)
        return (text + " " + units[unit]).replacingOccurrences(of: ",", with: ".")
    }

    /// Значок по расширению: документы, таблицы, архивы, презентации.
    var symbol: String {
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": return "doc.richtext"
        case "doc", "docx", "rtf", "odt", "txt": return "doc.text"
        case "xls", "xlsx", "csv", "ods": return "tablecells"
        case "ppt", "pptx", "odp": return "rectangle.on.rectangle.angled"
        case "zip", "rar", "7z": return "doc.zipper"
        case "mp4", "mov", "avi", "mkv", "webm": return "film"
        case "mp3", "wav", "m4a", "ogg": return "waveform"
        default: return isImage ? "photo" : "doc"
        }
    }
    enum CodingKeys: String, CodingKey { case name, path, size, mime, url, modified }

init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.eios(String.self, forKey: .name)
        path = c.eios(String.self, forKey: .path, or: "/")
        size = c.eios(Int.self, forKey: .size)
        mime = c.eios(String.self, forKey: .mime)
        url = c.eios(String.self, forKey: .url)
        modified = c.eios(Int.self, forKey: .modified)
    }
}

// MARK: - Материалы курса

struct EiosDate: Codable, Hashable {
    @EiosDefault var label = ""
    @EiosDefault var time = 0
    enum CodingKeys: String, CodingKey { case label, time }
}

// Разбор ответа — в расширении, чтобы у модели остался обычный инициализатор.
extension EiosDate {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = c.eios(String.self, forKey: .label)
        time = c.eios(Int.self, forKey: .time)
    }
}

/// Элемент раздела курса: файл, папка, страница, ссылка, пояснение, задание, тест или другой модуль Moodle.
struct EiosModule: Codable, Identifiable, Hashable {
    let id: Int              // cmid
    @EiosDefault var type = ""
    @EiosDefault var typeName = ""
    @EiosDefault var name = ""
    @EiosDefault var instance = 0
    @EiosDefault var available = true
    @EiosDefault var restriction = ""
    @EiosDefault var description = ""
    @EiosDefault var native = false
    @EiosDefault var site = ""
    @EiosDefault var dates: [EiosDate] = []
    @EiosDefault var completed = false
    @EiosDefault var files: [EiosFile] = []
    @EiosDefault var link = ""

    init(id: Int, type: String = "resource", name: String = "", typeName: String = "", files: [EiosFile] = [],
         description: String = "", site: String = "", link: String = "", available: Bool = true, restriction: String = "") {
        self.id = id
        self.type = type
        self.name = name
        self.typeName = typeName
        self.files = files
        self.description = description
        self.site = site
        self.link = link
        self.available = available
        self.restriction = restriction
    }

    var isQuiz: Bool { type == "quiz" }
    var isAssignment: Bool { type == "assign" }

    /// Значок элемента в списке курса.
    var symbol: String {
        switch type {
        case "resource": return files.first?.symbol ?? "doc"
        case "folder": return "folder"
        case "page": return "doc.text"
        case "book": return "book"
        case "url": return "link"
        case "label": return "text.alignleft"
        case "quiz": return "checklist"
        case "assign": return "pencil.and.list.clipboard"
        case "forum": return "bubble.left.and.bubble.right"
        case "lesson": return "rectangle.stack"
        case "bigbluebuttonbn": return "video"
        case "choice", "feedback", "survey", "questionnaire": return "list.clipboard"
        case "glossary": return "character.book.closed"
        case "wiki": return "book.pages"
        case "workshop": return "person.2"
        case "scorm", "imscp", "h5pactivity", "lti": return "play.rectangle"
        case "attendance": return "person.crop.rectangle"
        default: return "square.grid.2x2"
        }
    }
    enum CodingKeys: String, CodingKey { case id, type, typeName, name, instance, available, restriction, description, native, site, dates, completed, files, link }

init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.eios(Int.self, forKey: .id)
        type = c.eios(String.self, forKey: .type)
        typeName = c.eios(String.self, forKey: .typeName)
        name = c.eios(String.self, forKey: .name)
        instance = c.eios(Int.self, forKey: .instance)
        available = c.eios(Bool.self, forKey: .available, or: true)
        restriction = c.eios(String.self, forKey: .restriction)
        description = c.eios(String.self, forKey: .description)
        native = c.eios(Bool.self, forKey: .native, or: false)
        site = c.eios(String.self, forKey: .site)
        dates = c.eios([EiosDate].self, forKey: .dates)
        completed = c.eios(Bool.self, forKey: .completed, or: false)
        files = c.eios([EiosFile].self, forKey: .files)
        link = c.eios(String.self, forKey: .link)
    }
}

struct EiosSection: Codable, Identifiable, Hashable {
    var id = 0
    @EiosDefault var name = ""
    @EiosDefault var summary = ""
    @EiosDefault var restriction = ""
    @EiosDefault var modules: [EiosModule] = []
    enum CodingKeys: String, CodingKey { case id, name, summary, restriction, modules }
}

// Разбор ответа — в расширении, чтобы у модели остался обычный инициализатор.
extension EiosSection {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.eios(Int.self, forKey: .id)
        name = c.eios(String.self, forKey: .name)
        summary = c.eios(String.self, forKey: .summary)
        restriction = c.eios(String.self, forKey: .restriction)
        modules = c.eios([EiosModule].self, forKey: .modules)
    }
}

struct EiosCourseContent: Codable, Hashable {
    var id = 0
    @EiosDefault var sections: [EiosSection] = []
    enum CodingKeys: String, CodingKey { case id, sections }
}

// Разбор ответа — в расширении, чтобы у модели остался обычный инициализатор.
extension EiosCourseContent {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.eios(Int.self, forKey: .id)
        sections = c.eios([EiosSection].self, forKey: .sections)
    }
}

struct EiosChapter: Codable, Hashable {
    @EiosDefault var title = ""
    @EiosDefault var html = ""
    enum CodingKeys: String, CodingKey { case title, html }
}

// Разбор ответа — в расширении, чтобы у модели остался обычный инициализатор.
extension EiosChapter {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = c.eios(String.self, forKey: .title)
        html = c.eios(String.self, forKey: .html)
    }
}

/// Страница курса или книга: готовый очищенный HTML в стиле Timora.
struct EiosPage: Codable, Hashable {
    @EiosDefault var name = ""
    @EiosDefault var html = ""
    @EiosDefault var intro = ""
    @EiosDefault var chapters: [EiosChapter] = []
    enum CodingKeys: String, CodingKey { case name, html, intro, chapters }
}

// Разбор ответа — в расширении, чтобы у модели остался обычный инициализатор.
extension EiosPage {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.eios(String.self, forKey: .name)
        html = c.eios(String.self, forKey: .html)
        intro = c.eios(String.self, forKey: .intro)
        chapters = c.eios([EiosChapter].self, forKey: .chapters)
    }
}

// MARK: - Задание

/// Задание ЭИОС: условие, файлы, сроки, состояние сдачи, оценка и комментарий преподавателя.
struct EiosAssignment: Codable, Hashable {
    @EiosDefault var name = ""
    @EiosDefault var intro = ""
    @EiosDefault var files: [EiosFile] = []
    @EiosDefault var due = 0
    @EiosDefault var cutoff = 0
    @EiosDefault var opens = 0
    @EiosDefault var status = ""
    @EiosDefault var grading = ""
    @EiosDefault var grade = ""
    @EiosDefault var feedback = ""
    enum CodingKeys: String, CodingKey { case name, intro, files, due, cutoff, opens, status, grading, grade, feedback }
}

// Разбор ответа — в расширении, чтобы у модели остался обычный инициализатор.
extension EiosAssignment {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.eios(String.self, forKey: .name)
        intro = c.eios(String.self, forKey: .intro)
        files = c.eios([EiosFile].self, forKey: .files)
        due = c.eios(Int.self, forKey: .due)
        cutoff = c.eios(Int.self, forKey: .cutoff)
        opens = c.eios(Int.self, forKey: .opens)
        status = c.eios(String.self, forKey: .status)
        grading = c.eios(String.self, forKey: .grading)
        grade = c.eios(String.self, forKey: .grade)
        feedback = c.eios(String.self, forKey: .feedback)
    }
}

// MARK: - Тест

struct EiosQuiz: Codable, Hashable {
    @EiosDefault var id = 0
    @EiosDefault var cmid = 0
    @EiosDefault var name = ""
    @EiosDefault var intro = ""
    @EiosDefault var opens = 0
    @EiosDefault var closes = 0
    @EiosDefault var timeLimit = 0            // секунды; 0 — без ограничения
    @EiosDefault var attemptsAllowed = 0     // 0 — без ограничения
    @EiosDefault var gradeMethod = ""
    @EiosDefault var maxGrade: Double = 0
    @EiosDefault var sequential = false
    @EiosDefault var hasQuestions = true
    enum CodingKeys: String, CodingKey { case id, cmid, name, intro, opens, closes, timeLimit, attemptsAllowed, gradeMethod, maxGrade, sequential, hasQuestions }
}

// Разбор ответа — в расширении, чтобы у модели остался обычный инициализатор.
extension EiosQuiz {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.eios(Int.self, forKey: .id)
        cmid = c.eios(Int.self, forKey: .cmid)
        name = c.eios(String.self, forKey: .name)
        intro = c.eios(String.self, forKey: .intro)
        opens = c.eios(Int.self, forKey: .opens)
        closes = c.eios(Int.self, forKey: .closes)
        timeLimit = c.eios(Int.self, forKey: .timeLimit)
        attemptsAllowed = c.eios(Int.self, forKey: .attemptsAllowed)
        gradeMethod = c.eios(String.self, forKey: .gradeMethod)
        maxGrade = c.eios(Double.self, forKey: .maxGrade)
        sequential = c.eios(Bool.self, forKey: .sequential, or: false)
        hasQuestions = c.eios(Bool.self, forKey: .hasQuestions, or: true)
    }
}

struct EiosAttempt: Codable, Identifiable, Hashable {
    var id = 0
    @EiosDefault var number = 0
    @EiosDefault var state = ""
    @EiosDefault var stateName = ""
    @EiosDefault var start = 0
    @EiosDefault var finish = 0
    @EiosDefault var grade: Double? = nil
    @EiosDefault var page = 0

    var isOpen: Bool { state == "inprogress" || state == "overdue" }
    enum CodingKeys: String, CodingKey { case id, number, state, stateName, start, finish, grade, page }
}

// Разбор ответа — в расширении, чтобы у модели остался обычный инициализатор.
extension EiosAttempt {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.eios(Int.self, forKey: .id)
        number = c.eios(Int.self, forKey: .number)
        state = c.eios(String.self, forKey: .state)
        stateName = c.eios(String.self, forKey: .stateName)
        start = c.eios(Int.self, forKey: .start)
        finish = c.eios(Int.self, forKey: .finish)
        grade = c.eios(Double?.self, forKey: .grade)
        page = c.eios(Int.self, forKey: .page)
    }
}

/// Тест: условия, попытки и оценки, можно ли начать или продолжить.
struct EiosQuizInfo: Codable, Hashable {
    @EiosDefault var quiz = EiosQuiz()
    @EiosDefault var attempts: [EiosAttempt] = []
    @EiosDefault var best: Double? = nil
    @EiosDefault var canAttempt = true
    @EiosDefault var canReview = true
    @EiosDefault var reasons: [String] = []
    @EiosDefault var rules: [String] = []
    @EiosDefault var inProgress: Int? = nil
    @EiosDefault var inProgressPage = 0
    @EiosDefault var needsPassword = false
    @EiosDefault var sebRequired = false
    @EiosDefault var unsupported: [String] = []
    enum CodingKeys: String, CodingKey { case quiz, attempts, best, canAttempt, canReview, reasons, rules, inProgress, inProgressPage, needsPassword, sebRequired, unsupported }
}

// Разбор ответа — в расширении, чтобы у модели остался обычный инициализатор.
extension EiosQuizInfo {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        quiz = c.eios(EiosQuiz.self, forKey: .quiz)
        attempts = c.eios([EiosAttempt].self, forKey: .attempts)
        best = c.eios(Double?.self, forKey: .best)
        canAttempt = c.eios(Bool.self, forKey: .canAttempt, or: true)
        canReview = c.eios(Bool.self, forKey: .canReview, or: true)
        reasons = c.eios([String].self, forKey: .reasons)
        rules = c.eios([String].self, forKey: .rules)
        inProgress = c.eios(Int?.self, forKey: .inProgress)
        inProgressPage = c.eios(Int.self, forKey: .inProgressPage)
        needsPassword = c.eios(Bool.self, forKey: .needsPassword, or: false)
        sebRequired = c.eios(Bool.self, forKey: .sebRequired, or: false)
        unsupported = c.eios([String].self, forKey: .unsupported)
    }
}

struct EiosQuestion: Codable, Hashable {
    @EiosDefault var slot = 0
    @EiosLenientText var number: String? = nil
    @EiosDefault var type = ""
    @EiosDefault var html = ""
    @EiosDefault var status = ""
    @EiosDefault var state = ""
    @EiosLenientNumber var maxMark: Double? = nil
    @EiosDefault var blocked = false
    @EiosDefault var supported = true
    enum CodingKeys: String, CodingKey { case slot, number, type, html, status, state, maxMark, blocked, supported }
}

// Разбор ответа — в расширении, чтобы у модели остался обычный инициализатор.
extension EiosQuestion {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slot = c.eios(Int.self, forKey: .slot)
        number = c.eiosText(.number)
        type = c.eios(String.self, forKey: .type)
        html = c.eios(String.self, forKey: .html)
        status = c.eios(String.self, forKey: .status)
        state = c.eios(String.self, forKey: .state)
        maxMark = c.eiosNumber(.maxMark)
        blocked = c.eios(Bool.self, forKey: .blocked, or: false)
        supported = c.eios(Bool.self, forKey: .supported, or: true)
    }
}

struct EiosNav: Codable, Hashable, Identifiable {
    var id: Int { slot }
    @EiosDefault var slot = 0
    @EiosLenientText var number: String? = nil
    @EiosDefault var page = 0
    @EiosDefault var answered = false
    @EiosDefault var status = ""
    enum CodingKeys: String, CodingKey { case slot, number, page, answered, status }
}

// Разбор ответа — в расширении, чтобы у модели остался обычный инициализатор.
extension EiosNav {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slot = c.eios(Int.self, forKey: .slot)
        number = c.eiosText(.number)
        page = c.eios(Int.self, forKey: .page)
        answered = c.eios(Bool.self, forKey: .answered, or: false)
        status = c.eios(String.self, forKey: .status)
    }
}

struct EiosAttemptState: Codable, Hashable {
    @EiosDefault var id = 0
    @EiosDefault var state = ""
    @EiosDefault var page = 0
    @EiosDefault var nextPage = -1
    @EiosDefault var pages = 0
    enum CodingKeys: String, CodingKey { case id, state, page, nextPage, pages }
}

// Разбор ответа — в расширении, чтобы у модели остался обычный инициализатор.
extension EiosAttemptState {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.eios(Int.self, forKey: .id)
        state = c.eios(String.self, forKey: .state)
        page = c.eios(Int.self, forKey: .page)
        nextPage = c.eios(Int.self, forKey: .nextPage, or: -1)
        pages = c.eios(Int.self, forKey: .pages)
    }
}

extension EiosQuiz: EiosFallback { static var eiosFallback: EiosQuiz { EiosQuiz() } }
extension EiosAttemptState: EiosFallback { static var eiosFallback: EiosAttemptState { EiosAttemptState() } }

/// Страница попытки: вопросы с полями ответа и навигация по тесту.
struct EiosAttemptPage: Codable, Hashable {
    @EiosDefault var attempt = EiosAttemptState()
    @EiosDefault var questions: [EiosQuestion] = []
    @EiosDefault var nav: [EiosNav] = []
    @EiosDefault var endTime = 0
    @EiosDefault var now = 0
    @EiosDefault var messages: [String] = []
    enum CodingKeys: String, CodingKey { case attempt, questions, nav, endTime, now, messages }
}

// Разбор ответа — в расширении, чтобы у модели остался обычный инициализатор.
extension EiosAttemptPage {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        attempt = c.eios(EiosAttemptState.self, forKey: .attempt)
        questions = c.eios([EiosQuestion].self, forKey: .questions)
        nav = c.eios([EiosNav].self, forKey: .nav)
        endTime = c.eios(Int.self, forKey: .endTime)
        now = c.eios(Int.self, forKey: .now)
        messages = c.eios([String].self, forKey: .messages)
    }
}

struct EiosFeedback: Codable, Hashable {
    @EiosDefault var title = ""
    @EiosDefault var html = ""
    enum CodingKeys: String, CodingKey { case title, html }
}

// Разбор ответа — в расширении, чтобы у модели остался обычный инициализатор.
extension EiosFeedback {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = c.eios(String.self, forKey: .title)
        html = c.eios(String.self, forKey: .html)
    }
}

struct EiosReviewQuestion: Codable, Hashable {
    @EiosDefault var slot = 0
    @EiosLenientText var number: String? = nil
    @EiosDefault var html = ""
    @EiosDefault var status = ""
    @EiosDefault var state = ""
    @EiosLenientNumber var mark: Double? = nil
    @EiosLenientNumber var maxMark: Double? = nil
    enum CodingKeys: String, CodingKey { case slot, number, html, status, state, mark, maxMark }
}

// Разбор ответа — в расширении, чтобы у модели остался обычный инициализатор.
extension EiosReviewQuestion {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slot = c.eios(Int.self, forKey: .slot)
        number = c.eiosText(.number)
        html = c.eios(String.self, forKey: .html)
        status = c.eios(String.self, forKey: .status)
        state = c.eios(String.self, forKey: .state)
        mark = c.eiosNumber(.mark)
        maxMark = c.eiosNumber(.maxMark)
    }
}

/// Разбор попытки: оценка, комментарии и ответы на вопросы.
struct EiosReview: Codable, Hashable {
    @EiosDefault var canReview = true
    @EiosDefault var grade = ""
    @EiosDefault var state = ""
    @EiosDefault var start = 0
    @EiosDefault var finish = 0
    @EiosDefault var feedback: [EiosFeedback] = []
    @EiosDefault var questions: [EiosReviewQuestion] = []
    @EiosDefault var message = ""
    enum CodingKeys: String, CodingKey { case canReview, grade, state, start, finish, feedback, questions, message }
}

// Разбор ответа — в расширении, чтобы у модели остался обычный инициализатор.
extension EiosReview {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        canReview = c.eios(Bool.self, forKey: .canReview, or: true)
        grade = c.eios(String.self, forKey: .grade)
        state = c.eios(String.self, forKey: .state)
        start = c.eios(Int.self, forKey: .start)
        finish = c.eios(Int.self, forKey: .finish)
        feedback = c.eios([EiosFeedback].self, forKey: .feedback)
        questions = c.eios([EiosReviewQuestion].self, forKey: .questions)
        message = c.eios(String.self, forKey: .message)
    }
}

/// Ответ «сохранить страницу»: состояние + следующая страница или разбор после завершения.
struct EiosSaveResponse: Decodable, Hashable {
    @EiosDefault var state = ""
    @EiosDefault var page: EiosAttemptPage? = nil
    @EiosDefault var review: EiosReview? = nil
    enum CodingKeys: String, CodingKey { case state, page, review }
}

// Разбор ответа — в расширении, чтобы у модели остался обычный инициализатор.
extension EiosSaveResponse {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = c.eios(String.self, forKey: .state)
        page = c.eios(EiosAttemptPage?.self, forKey: .page)
        review = c.eios(EiosReview?.self, forKey: .review)
    }
}

// MARK: - Работы студента

/// Работа в курсе — задание или тест — и её состояние (все курсы сразу).
struct EiosWork: Codable, Identifiable, Hashable {
    let id: String                       // «assign:12» / «quiz:34»
    @EiosDefault var kind = "assign"
    @EiosDefault var title = ""
    @EiosDefault var course = ""
    @EiosDefault var courseId = 0
    @EiosDefault var cmid = 0
    @EiosDefault var due = 0
    @EiosDefault var opens = 0
    @EiosDefault var status = ""
    @EiosDefault var statusText = ""
    @EiosDefault var overdue = false
    @EiosDefault var actionable = false
    @EiosDefault var url = ""
    @EiosDefault var attempts: Int? = nil     // тест: завершённых попыток
    @EiosDefault var allowed: Int? = nil      // тест: сколько всего (0 — без ограничения)
    @EiosDefault var best: Double? = nil      // тест: лучшая оценка
    @EiosDefault var grade: Double? = nil     // тест: максимальная оценка

    init(id: String, kind: String = "assign", title: String = "", course: String = "", courseId: Int = 0,
         cmid: Int = 0, due: Int = 0, status: String = "", statusText: String = "", overdue: Bool = false,
         actionable: Bool = false) {
        self.id = id
        self.kind = kind
        self.title = title
        self.course = course
        self.courseId = courseId
        self.cmid = cmid
        self.due = due
        self.status = status
        self.statusText = statusText
        self.overdue = overdue
        self.actionable = actionable
    }

    var isQuiz: Bool { kind == "quiz" }

    /// Те же подписи срока и состояния, что у «Ближайших дедлайнов» на главной.
    var task: CourseTask {
        CourseTask(id: id, kind: kind, title: title, course: course, due: due, opens: opens,
                   status: status, statusText: statusText, url: url)
    }

    /// Плашка состояния: цвет — по смыслу (сделано — зелёным, просрочено — красным).
    var badge: (text: String, style: TimoraBadge.Style) {
        if !actionable {
            if status == "graded" || status == "finished" { return (statusText, .positive) }
            if status == "closed" || status == "quizclosed" { return (statusText, .neutral) }
            return (statusText, .neutral)
        }
        if overdue { return ("просрочено", .critical) }
        // Короткие подписи: в плачке длинная фраза «Черновик — не отправлен» не помещается.
        switch status {
        case "inprogress": return ("не завершён", .warning)
        case "draft": return ("черновик", .warning)
        case "reopened": return ("на доработку", .warning)
        default: break
        }
        // Без срока остаётся только состояние — нейтральной плашкой, тёмная здесь слишком тяжёлая.
        return (task.daysRemainingText ?? statusText, task.dueDate == nil || statusText.isEmpty ? .neutral : .ink)
    }
    enum CodingKeys: String, CodingKey { case id, kind, title, course, courseId, cmid, due, opens, status, statusText, overdue, actionable, url, attempts, allowed, best, grade }

init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.eios(String.self, forKey: .id)
        kind = c.eios(String.self, forKey: .kind, or: "assign")
        title = c.eios(String.self, forKey: .title)
        course = c.eios(String.self, forKey: .course)
        courseId = c.eios(Int.self, forKey: .courseId)
        cmid = c.eios(Int.self, forKey: .cmid)
        due = c.eios(Int.self, forKey: .due)
        opens = c.eios(Int.self, forKey: .opens)
        status = c.eios(String.self, forKey: .status)
        statusText = c.eios(String.self, forKey: .statusText)
        overdue = c.eios(Bool.self, forKey: .overdue, or: false)
        actionable = c.eios(Bool.self, forKey: .actionable, or: false)
        url = c.eios(String.self, forKey: .url)
        attempts = c.eios(Int?.self, forKey: .attempts)
        allowed = c.eios(Int?.self, forKey: .allowed)
        best = c.eios(Double?.self, forKey: .best)
        grade = c.eios(Double?.self, forKey: .grade)
    }
}

struct EiosWorkResponse: Codable, Hashable {
    @EiosDefault var items: [EiosWork] = []
    @EiosDefault var courses: [EiosCourse] = []
    @EiosDefault var updated = 0
    @EiosDefault var partial = false
    enum CodingKeys: String, CodingKey { case items, courses, updated, partial }
}

// Разбор ответа — в расширении, чтобы у модели остался обычный инициализатор.
extension EiosWorkResponse {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = c.eios([EiosWork].self, forKey: .items)
        courses = c.eios([EiosCourse].self, forKey: .courses)
        updated = c.eios(Int.self, forKey: .updated)
        partial = c.eios(Bool.self, forKey: .partial, or: false)
    }
}
