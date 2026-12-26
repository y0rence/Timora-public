import Foundation

/// Режим «Я преподаватель» (только СибГУТИ): проверка через ЭИОС почтой @sibsutis.ru, приглашения старост и журналы
/// открытых предметов. Сервер: `teachers.py`, маршруты `/api/app/teacher*` и `/api/app/att/teacher` — те же, что у мини-аппа.

private struct TeacherKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Состояние преподавателя: подтверждён ли и какие приглашения ждут ответа.
struct TeacherState: Decodable, Equatable {
    var verified = false
    var invites: [TeacherInvite] = []
    var scopes: [TeacherScope] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: TeacherKey.self)
        verified = c.value(TeacherKey("verified"), false)
        invites = c.value(TeacherKey("invites"), [])
        scopes = c.value(TeacherKey("scopes"), [])
    }
}

/// Приглашение старосты: вести журнал предмета в группе.
struct TeacherInvite: Decodable, Identifiable, Equatable {
    var id = 0
    var group = ""
    var discipline = ""

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: TeacherKey.self)
        id = c.value(TeacherKey("id"), 0)
        group = c.value(TeacherKey("study_group"), "")
        discipline = c.value(TeacherKey("discipline"), "")
    }
}

/// Предмет, открытый преподавателю.
struct TeacherScope: Decodable, Equatable {
    var group = ""
    var discipline = ""

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: TeacherKey.self)
        group = c.value(TeacherKey("group"), "")
        discipline = c.value(TeacherKey("discipline"), "")
    }
}

/// Журналы преподавателя по группам: только предметы, которые открыл староста.
struct TeacherJournals: Decodable, Equatable {
    var groups: [TeacherJournalGroup] = []

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: TeacherKey.self)
        groups = c.value(TeacherKey("groups"), [])
    }
}

struct TeacherJournalGroup: Decodable, Identifiable, Equatable {
    var group = ""
    /// Расписание группы сейчас недоступно — предметы покажем позже.
    var unavailable = false
    var subjects: [AttSubject] = []

    var id: String { group }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: TeacherKey.self)
        group = c.value(TeacherKey("group"), "")
        unavailable = c.value(TeacherKey("unavailable"), false)
        subjects = c.value(TeacherKey("subjects"), [])
    }
}

/// Кабинет старосты → «Преподаватели»: отправленные приглашения и кому открыт журнал.
struct TeacherGroupOverview: Decodable, Equatable {
    var invites: [TeacherGroupInvite] = []
    var access: [TeacherAccess] = []

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: TeacherKey.self)
        invites = c.value(TeacherKey("invites"), [])
        access = c.value(TeacherKey("access"), [])
    }
}

struct TeacherGroupInvite: Decodable, Identifiable, Equatable {
    var id = 0
    var discipline = ""
    var fio = ""
    var email = ""
    var status = ""

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: TeacherKey.self)
        id = c.value(TeacherKey("id"), 0)
        discipline = c.value(TeacherKey("discipline"), "")
        fio = c.value(TeacherKey("fio"), "")
        email = c.value(TeacherKey("email"), "")
        status = c.value(TeacherKey("status"), "")
    }

    var statusTitle: String {
        switch status {
        case "pending": return "ждёт входа в ЭИОС"
        case "accepted": return "принял"
        case "declined": return "отклонил"
        default: return status
        }
    }
}

struct TeacherAccess: Decodable, Identifiable, Equatable {
    var userId = ""
    var discipline = ""
    var fio = ""
    var email = ""

    var id: String { "\(userId)|\(discipline)" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: TeacherKey.self)
        userId = c.value(TeacherKey("user_id"), "")
        discipline = c.value(TeacherKey("discipline"), "")
        fio = c.value(TeacherKey("fio"), "")
        email = c.value(TeacherKey("email"), "")
    }
}
