import Foundation

// Посещаемость (СибГУТИ), кабинет старосты и личные заметки — те же данные, что у мини-аппов.
// Сервер общий (/api/app/* ↔ /api/mini/*), поэтому поля названы так же, как в JSON.

extension KeyedDecodingContainer {
    /// Поле с запасным значением: новое поле сервера или null не ломают экран.
    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }
}

private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

// MARK: - Роль и подтверждение

enum AttendanceBadge: String, Codable {
    /// teacher — красная галочка преподавателя СибГУТИ (вход в ЭИОС почтой @sibsutis.ru).
    case none, blue, gold, teacher
}

struct RolesState: Decodable, Equatable {
    var available = false
    var number = 0
    var enabled = false
    var consent = false
    var badge: AttendanceBadge = .none
    var verified = false
    var role = "student"
    var request = ""
    var note = ""
    var lastName = ""
    var firstName = ""
    var middleName = ""
    var group = ""
    /// Вуз, в котором выдана роль: староста вне СибГУТИ подаёт заявку для своего вуза (пары в расписании).
    var institution = ""
    var blocked = false
    var approvers = 0
    var supportUrl = ""

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        available = c.value(AnyKey("available"), false)
        number = c.value(AnyKey("number"), 0)
        enabled = c.value(AnyKey("enabled"), false)
        consent = c.value(AnyKey("consent"), false)
        badge = AttendanceBadge(rawValue: c.value(AnyKey("badge"), "none")) ?? .none
        verified = c.value(AnyKey("verified"), false)
        role = c.value(AnyKey("role"), "student")
        request = c.value(AnyKey("request"), "")
        note = c.value(AnyKey("note"), "")
        lastName = c.value(AnyKey("lastName"), "")
        firstName = c.value(AnyKey("firstName"), "")
        middleName = c.value(AnyKey("middleName"), "")
        group = c.value(AnyKey("group"), "")
        institution = c.value(AnyKey("institution"), "")
        blocked = c.value(AnyKey("blocked"), false)
        approvers = c.value(AnyKey("approvers"), 0)
        supportUrl = c.value(AnyKey("supportUrl"), "")
    }

    var fullName: String { [lastName, firstName, middleName].filter { !$0.isEmpty }.joined(separator: " ") }
    var isLeader: Bool { verified && !blocked && (role == "starosta" || role == "deputy") }
    /// Отмечаться и видеть свою посещаемость может подтверждённый студент.
    var isActive: Bool { enabled && verified && !blocked }

    var roleTitle: String {
        switch role {
        case "starosta": return "Староста"
        case "deputy": return "Заместитель старосты"
        default: return "Студент"
        }
    }

    /// Текст для поддержки: администратор находит заявку по ID.
    var supportText: String { "Я староста группы \(group), мой ID в Timora \(number)" }
}

struct GroupPerson: Decodable, Identifiable, Equatable {
    var userId = ""
    var number = 0
    var fullName = ""
    var role = "student"
    var badge: AttendanceBadge = .none
    var request = ""
    var duplicate = false
    var isSelf = false
    var inRoster: Bool?
    /// Как подтверждён: «code» — вступил по коду группы, «starosta» — подтвердил староста.
    var method = ""

    var id: String { userId }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        userId = c.value(AnyKey("userId"), "")
        number = c.value(AnyKey("number"), 0)
        fullName = c.value(AnyKey("fullName"), "")
        role = c.value(AnyKey("role"), "student")
        badge = AttendanceBadge(rawValue: c.value(AnyKey("badge"), "none")) ?? .none
        request = c.value(AnyKey("request"), "")
        duplicate = c.value(AnyKey("duplicate"), false)
        isSelf = c.value(AnyKey("self"), false)
        inRoster = try? c.decodeIfPresent(Bool.self, forKey: AnyKey("inRoster"))
        method = c.value(AnyKey("method"), "")
    }
}

/// Код группы для старосты и ссылки-приглашения с ним.
struct GroupInvite: Decodable, Equatable {
    var code = ""
    var group = ""
    var telegramLink = ""
    var vkLink = ""

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        code = c.value(AnyKey("code"), "")
        group = c.value(AnyKey("group"), "")
        telegramLink = c.value(AnyKey("telegramLink"), "")
        vkLink = c.value(AnyKey("vkLink"), "")
    }

    var pretty: String { code.count == 6 ? "\(code.prefix(3)) \(code.suffix(3))" : code }

    var shareText: String {
        "Вступайте в группу \(group) в Timora: отмечаться на парах и видеть заметки старосты. "
            + "Профиль → Посещаемость → код группы: \(code)"
            + (telegramLink.isEmpty ? "" : "\n\(telegramLink)")
    }
}

/// Ответ /roles/apply: то же состояние роли и признак «подтверждён по коду группы».
struct ApplyResponse: Decodable {
    let state: RolesState
    let joined: Bool
    let codeNote: String

    init(from decoder: Decoder) throws {
        state = try RolesState(from: decoder)
        let c = try decoder.container(keyedBy: AnyKey.self)
        joined = c.value(AnyKey("joined"), false)
        codeNote = c.value(AnyKey("codeNote"), "")
    }
}

/// Место отметки по геолокации, выбранное старостой на карте.
struct GeoPoint: Codable, Equatable, Hashable {
    var lat: Double
    var lon: Double
    var title: String = ""
}

struct GroupRequests: Decodable, Equatable {
    var group = ""
    var role = ""
    var requests: [GroupPerson] = []
    var members: [GroupPerson] = []
    var invite: GroupInvite?
    /// Ответ «Подтвердить всех из списка»: сколько подтверждено.
    var approved = 0

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        group = c.value(AnyKey("group"), "")
        role = c.value(AnyKey("role"), "")
        requests = c.value(AnyKey("requests"), [])
        members = c.value(AnyKey("members"), [])
        invite = try? c.decodeIfPresent(GroupInvite.self, forKey: AnyKey("invite"))
        approved = c.value(AnyKey("approved"), 0)
    }

    /// Заявки, которые можно подтвердить разом: ФИО есть в списке группы и не занято.
    var rosterMatches: Int { requests.filter { $0.inRoster == true && !$0.duplicate && !$0.isSelf }.count }
}

// MARK: - Способы отметки и вид таблицы

enum CheckinMode: String, CaseIterable, Identifiable {
    case tap, code, geo, geoCode = "geo_code", starosta

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tap: return "Просто отметиться"
        case .code: return "Код в аудитории"
        case .geo: return "По геолокации"
        case .geoCode: return "Геолокация и код"
        case .starosta: return "Отмечает только староста"
        }
    }

    var short: String {
        switch self {
        case .tap: return "Кнопкой"
        case .code: return "Код"
        case .geo: return "Гео"
        case .geoCode: return "Гео + код"
        case .starosta: return "Староста"
        }
    }

    var hint: String {
        switch self {
        case .tap: return "Кнопка «Отметиться» в карточке пары"
        case .code: return "Студент вводит 4 цифры с вашего экрана"
        case .geo: return "Кнопка сработает только у корпуса, где идёт пара"
        case .geoCode: return "У корпуса и с кодом с вашего экрана — строже всего"
        case .starosta: return "Студенты не отмечаются, журнал ведёте вы"
        }
    }

    var systemImage: String {
        switch self {
        case .tap: return "hand.raised"
        case .code: return "number.square"
        case .geo: return "location"
        case .geoCode: return "checkmark.shield"
        case .starosta: return "list.clipboard"
        }
    }

    var needsCode: Bool { self == .code || self == .geoCode }
    var needsLocation: Bool { self == .geo || self == .geoCode }
}

enum MarkStatus: String {
    case present, absent, excused

    var word: String {
        switch self {
        case .present: return "был"
        case .absent: return "не был"
        case .excused: return "уважительная причина"
        }
    }
}

/// Вид таблицы: отметки хранятся как «был / не был / уважительная», вид — только значки.
enum JournalScheme: String, CaseIterable, Identifiable {
    case plusMinus = "plus_minus", n, check

    var id: String { rawValue }

    func symbol(_ status: String) -> String {
        switch (self, status) {
        case (.plusMinus, "present"): return "+"
        case (.plusMinus, "absent"): return "−"
        case (.n, "absent"): return "н"
        case (.check, "present"): return "✓"
        case (_, "excused"): return "у"
        default: return ""
        }
    }

    /// Порядок нажатий по клетке — как в мини-аппе.
    var cycle: [String] {
        switch self {
        case .plusMinus: return ["", "present", "absent", "excused"]
        case .n: return ["", "absent", "excused"]
        case .check: return ["", "present", "excused"]
        }
    }

    var sample: String {
        switch self {
        case .plusMinus: return "+ − у"
        case .n: return "н у"
        case .check: return "✓ у"
        }
    }
}

// MARK: - Кабинет старосты

struct AttSubject: Decodable, Identifiable, Equatable {
    var id = 0
    var discipline = ""
    var type = ""
    var subgroup = ""
    var tracked = true
    var mode = ""
    var held = 0
    var total = 0

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = c.value(AnyKey("id"), 0)
        discipline = c.value(AnyKey("discipline"), "")
        type = c.value(AnyKey("type"), "")
        subgroup = c.value(AnyKey("subgroup"), "")
        tracked = c.value(AnyKey("tracked"), true)
        mode = c.value(AnyKey("mode"), "")
        held = c.value(AnyKey("held"), 0)
        total = c.value(AnyKey("total"), 0)
    }

    var label: String { AttText.subjectLabel(type: type, subgroup: subgroup) }
}

struct RosterPerson: Decodable, Identifiable, Equatable {
    var id = 0
    var fullName = ""
    var subgroup = ""
    var linked = false
    var badge: AttendanceBadge = .none

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = c.value(AnyKey("id"), 0)
        fullName = c.value(AnyKey("fullName"), "")
        subgroup = c.value(AnyKey("subgroup"), "")
        linked = c.value(AnyKey("linked"), false)
        badge = AttendanceBadge(rawValue: c.value(AnyKey("badge"), "none")) ?? .none
    }
}

struct TodayClass: Decodable, Identifiable, Equatable {
    var subjectId = 0
    var discipline = ""
    var type = ""
    var subgroup = ""
    var date = ""
    var start = ""
    var end = ""
    var mode = "tap"
    var open = false
    var opens = ""
    var closes = ""
    var present = 0
    var total = 0

    var id: String { "\(subjectId)|\(date)|\(start)" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        subjectId = c.value(AnyKey("subjectId"), 0)
        discipline = c.value(AnyKey("discipline"), "")
        type = c.value(AnyKey("type"), "")
        subgroup = c.value(AnyKey("subgroup"), "")
        date = c.value(AnyKey("date"), "")
        start = c.value(AnyKey("start"), "")
        end = c.value(AnyKey("end"), "")
        mode = c.value(AnyKey("mode"), "tap")
        open = c.value(AnyKey("open"), false)
        opens = c.value(AnyKey("opens"), "")
        closes = c.value(AnyKey("closes"), "")
        present = c.value(AnyKey("present"), 0)
        total = c.value(AnyKey("total"), 0)
    }

    var checkinMode: CheckinMode { CheckinMode(rawValue: mode) ?? .tap }
}

struct AttOverview: Decodable, Equatable {
    var group = ""
    var role = ""
    var isStarosta = false
    var scheme = "plus_minus"
    var schemes: [String: String] = [:]
    var mode = "tap"
    var modes: [String: String] = [:]
    var radius = 75
    var radii: [Int] = []
    var points: [GeoPoint] = []
    var maxPoints = 3
    var today: [TodayClass] = []
    var subjects: [AttSubject] = []
    var roster: [RosterPerson] = []
    var members: [GroupPerson] = []
    var subgroups: [String] = []
    /// Ответ сохранения списка: сколько добавили, обновили, убрали.
    var counts: [String: Int] = [:]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        group = c.value(AnyKey("group"), "")
        role = c.value(AnyKey("role"), "")
        isStarosta = c.value(AnyKey("isStarosta"), false)
        scheme = c.value(AnyKey("scheme"), "plus_minus")
        schemes = c.value(AnyKey("schemes"), [:])
        mode = c.value(AnyKey("mode"), "tap")
        modes = c.value(AnyKey("modes"), [:])
        radius = c.value(AnyKey("radius"), 75)
        radii = c.value(AnyKey("radii"), [])
        points = c.value(AnyKey("points"), [])
        maxPoints = c.value(AnyKey("maxPoints"), 3)
        today = c.value(AnyKey("today"), [])
        subjects = c.value(AnyKey("subjects"), [])
        roster = c.value(AnyKey("roster"), [])
        members = c.value(AnyKey("members"), [])
        subgroups = c.value(AnyKey("subgroups"), [])
        counts = c.value(AnyKey("counts"), [:])
    }

    var journalScheme: JournalScheme { JournalScheme(rawValue: scheme) ?? .plusMinus }
    var checkinMode: CheckinMode { CheckinMode(rawValue: mode) ?? .tap }
}

struct JournalColumn: Decodable, Equatable {
    var date = ""
    var start = ""

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        date = c.value(AnyKey("date"), "")
        start = c.value(AnyKey("start"), "")
    }
}

struct JournalRow: Decodable, Identifiable, Equatable {
    var id = 0
    var fullName = ""
    var subgroup = ""
    var marks: [String] = []
    var via: [String] = []
    var percent: Int?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = c.value(AnyKey("id"), 0)
        fullName = c.value(AnyKey("fullName"), "")
        subgroup = c.value(AnyKey("subgroup"), "")
        marks = c.value(AnyKey("marks"), [])
        via = c.value(AnyKey("via"), [])
        percent = try? c.decodeIfPresent(Int.self, forKey: AnyKey("percent"))
    }
}

struct Journal: Decodable, Equatable {
    var subject: AttSubject
    var scheme = "plus_minus"
    var columns: [JournalColumn] = []
    var students: [JournalRow] = []
    var upcoming = 0

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        subject = try c.decode(AttSubject.self, forKey: AnyKey("subject"))
        scheme = c.value(AnyKey("scheme"), "plus_minus")
        columns = c.value(AnyKey("columns"), [])
        students = c.value(AnyKey("students"), [])
        upcoming = c.value(AnyKey("upcoming"), 0)
    }

    var journalScheme: JournalScheme { JournalScheme(rawValue: scheme) ?? .plusMinus }
}

struct RosterDraftRow: Codable, Equatable, Identifiable {
    var fullName: String
    var subgroup: String
    var id: String { fullName + "|" + subgroup }
}

struct RosterPreview: Decodable, Equatable {
    var rows: [RosterDraftRow] = []
    var skipped: [String] = []
    var subgroups: [String: Int] = [:]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        rows = c.value(AnyKey("rows"), [])
        skipped = c.value(AnyKey("skipped"), [])
        subgroups = c.value(AnyKey("subgroups"), [:])
    }
}

struct CodeScreen: Decodable, Equatable {
    var code = ""
    var secondsLeft = 30
    var period = 30
    var present = 0
    var total = 0
    var open = false
    var closes = ""

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        code = c.value(AnyKey("code"), "")
        secondsLeft = c.value(AnyKey("secondsLeft"), 30)
        period = c.value(AnyKey("period"), 30)
        present = c.value(AnyKey("present"), 0)
        total = c.value(AnyKey("total"), 0)
        open = c.value(AnyKey("open"), false)
        closes = c.value(AnyKey("closes"), "")
    }
}

struct ExportResult: Decodable {
    var url = ""
    var fileName = ""
    var sent = false

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        url = c.value(AnyKey("url"), "")
        fileName = c.value(AnyKey("fileName"), "")
        sent = c.value(AnyKey("sent"), false)
    }
}

// MARK: - Студент: отметка и «Моя посещаемость»

struct MyClass: Decodable, Identifiable, Equatable {
    var subjectId = 0
    var name = ""
    var type = ""
    var subgroup = ""
    var date = ""
    var start = ""
    var end = ""
    var mode = "tap"
    var room = ""
    var place = ""
    var radius: Int?
    var opens = ""
    var closes = ""
    var status = ""

    var id: String { "\(subjectId)|\(date)|\(start)" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        subjectId = c.value(AnyKey("subjectId"), 0)
        name = c.value(AnyKey("name"), "")
        type = c.value(AnyKey("type"), "")
        subgroup = c.value(AnyKey("subgroup"), "")
        date = c.value(AnyKey("date"), "")
        start = c.value(AnyKey("start"), "")
        end = c.value(AnyKey("end"), "")
        mode = c.value(AnyKey("mode"), "tap")
        room = c.value(AnyKey("room"), "")
        place = c.value(AnyKey("place"), "")
        radius = try? c.decodeIfPresent(Int.self, forKey: AnyKey("radius"))
        opens = c.value(AnyKey("opens"), "")
        closes = c.value(AnyKey("closes"), "")
        status = c.value(AnyKey("status"), "")
    }

    var checkinMode: CheckinMode { CheckinMode(rawValue: mode) ?? .tap }
}

struct MyClassesResponse: Decodable, Equatable {
    var state = "ok"
    var group = ""
    var classes: [MyClass] = []

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        state = c.value(AnyKey("state"), "ok")
        group = c.value(AnyKey("group"), "")
        classes = c.value(AnyKey("classes"), [])
    }
}

struct MyMark: Decodable, Equatable {
    var date = ""
    var start = ""
    var status = ""

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        date = c.value(AnyKey("date"), "")
        start = c.value(AnyKey("start"), "")
        status = c.value(AnyKey("status"), "")
    }
}

struct MySubjectStats: Decodable, Identifiable, Equatable {
    var subjectId = 0
    var discipline = ""
    var type = ""
    var subgroup = ""
    var held = 0
    var total = 0
    var present = 0
    var absent = 0
    var excused = 0
    var percent: Int?
    var classes: [MyMark] = []

    var id: Int { subjectId }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        subjectId = c.value(AnyKey("subjectId"), 0)
        discipline = c.value(AnyKey("discipline"), "")
        type = c.value(AnyKey("type"), "")
        subgroup = c.value(AnyKey("subgroup"), "")
        held = c.value(AnyKey("held"), 0)
        total = c.value(AnyKey("total"), 0)
        present = c.value(AnyKey("present"), 0)
        absent = c.value(AnyKey("absent"), 0)
        excused = c.value(AnyKey("excused"), 0)
        percent = try? c.decodeIfPresent(Int.self, forKey: AnyKey("percent"))
        classes = c.value(AnyKey("classes"), [])
    }

    var label: String { AttText.subjectLabel(type: type, subgroup: subgroup) }
}

struct MyStatsResponse: Decodable, Equatable {
    var state = "ok"
    var group = ""
    var scheme = "plus_minus"
    var subjects: [MySubjectStats] = []

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        state = c.value(AnyKey("state"), "ok")
        group = c.value(AnyKey("group"), "")
        scheme = c.value(AnyKey("scheme"), "plus_minus")
        subjects = c.value(AnyKey("subjects"), [])
    }
}

// MARK: - Заметки к парам

struct LessonNote: Decodable, Identifiable, Equatable, Hashable {
    var id = 0
    var date = ""
    var start = ""
    var name = ""
    var type = ""
    var text = ""
    /// Заметка старосты для всей группы (а не личная).
    var shared = false
    var author = ""

    /// id личных заметок и заметок группы — из разных таблиц и могут совпасть.
    var key: String { shared ? "g\(id)" : "p\(id)" }

    init(id: Int, date: String, start: String, name: String, type: String, text: String,
         shared: Bool = false, author: String = "") {
        self.id = id
        self.date = date
        self.start = start
        self.name = name
        self.type = type
        self.text = text
        self.shared = shared
        self.author = author
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = c.value(AnyKey("id"), 0)
        date = c.value(AnyKey("date"), "")
        start = c.value(AnyKey("start"), "")
        name = c.value(AnyKey("name"), "")
        type = c.value(AnyKey("type"), "")
        text = c.value(AnyKey("text"), "")
        shared = c.value(AnyKey("shared"), false)
        author = c.value(AnyKey("author"), "")
    }
}

// MARK: - Тексты

enum AttText {
    static func subjectLabel(type: String, subgroup: String) -> String {
        [shortType(type), subgroup].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func shortType(_ type: String) -> String {
        let lower = type.lowercased()
        if lower.hasPrefix("лек") { return "Лекция" }
        if lower.hasPrefix("лаб") { return "Лабораторная" }
        if lower.hasPrefix("практ") { return "Практика" }
        return type
    }

    /// «2026-09-23» → «23.09».
    static func shortDate(_ iso: String) -> String {
        let parts = iso.split(separator: "-")
        guard parts.count == 3 else { return iso }
        return "\(parts[2]).\(parts[1])"
    }

    /// «2026-09-23T10:05» → «10:05».
    static func time(_ stamp: String) -> String {
        stamp.count >= 16 ? String(stamp.suffix(5)) : stamp
    }

    static let states: [String: (icon: String, title: String, text: String)] = [
        "not_verified": ("person.badge.clock", "Нужно подтверждение",
                         "Посещаемость видят подтверждённые студенты: отправьте заявку в профиле."),
        "blocked": ("hand.raised.slash", "Отметки отключены",
                    "Администратор отключил вам посещаемость. Вопросы — в поддержку."),
        "no_roster": ("list.bullet.clipboard", "Журнала пока нет", "Староста ещё не загрузил список группы в Timora."),
        "not_in_roster": ("magnifyingglass", "Вас нет в списке группы",
                          "У старосты в списке нет вашего ФИО — проверьте, как вы его указали, или скажите старосте."),
    ]

    /// Как студент отметился сам — подсказка на клетке журнала.
    static func via(_ via: String) -> String {
        let parts = via.split(separator: ":")
        let meters = parts.count > 1 ? " · \(parts[1]) м от корпуса" : ""
        switch parts.first.map(String.init) ?? "" {
        case "self": return "Отметился сам"
        case "code": return "Отметился по коду"
        case "geo": return "По геолокации\(meters)"
        case "geo_code": return "Геолокация и код\(meters)"
        default: return ""
        }
    }
}
