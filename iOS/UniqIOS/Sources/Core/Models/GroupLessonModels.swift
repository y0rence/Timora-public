import Foundation

extension Notification.Name {
    /// Староста добавил, изменил или убрал пару: кэш расписания устарел, его надо загрузить заново.
    static let timoraGroupLessonsChanged = Notification.Name("timora.groupLessonsChanged")
}

/// Как часто бывает пара, добавленная старостой.
enum GroupLessonRepeat: String, CaseIterable, Identifiable {
    case once, weekly, biweekly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .once: return "Один раз"
        case .weekly: return "Каждую неделю"
        case .biweekly: return "Раз в 2 недели"
        }
    }
}

/// Правило пары, которую добавил староста или заместитель (сервер: group_lessons.py, `/api/app/lessons/*`).
struct GroupLessonEntry: Identifiable, Decodable, Equatable {
    let id: Int
    let name: String
    let type: String
    let teacher: String
    let room: String
    let start: String
    let end: String
    /// once / weekly / biweekly.
    let repeatRule: String
    /// Дата первой пары, ГГГГ-ММ-ДД.
    let date: String
    /// Повторять до (включительно), ГГГГ-ММ-ДД; пусто — без конца.
    let until: String
    /// Ближайшая дата пары начиная с сегодня.
    let next: String
    let by: String

    private enum CodingKeys: String, CodingKey {
        case id, name, type, teacher, room, start, end, date, until, next, by
        case repeatRule = "repeat"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? ""
        teacher = try c.decodeIfPresent(String.self, forKey: .teacher) ?? ""
        room = try c.decodeIfPresent(String.self, forKey: .room) ?? ""
        start = try c.decodeIfPresent(String.self, forKey: .start) ?? ""
        end = try c.decodeIfPresent(String.self, forKey: .end) ?? ""
        repeatRule = try c.decodeIfPresent(String.self, forKey: .repeatRule) ?? "once"
        date = try c.decodeIfPresent(String.self, forKey: .date) ?? ""
        until = try c.decodeIfPresent(String.self, forKey: .until) ?? ""
        next = try c.decodeIfPresent(String.self, forKey: .next) ?? ""
        by = try c.decodeIfPresent(String.self, forKey: .by) ?? "starosta"
    }

    var repeating: GroupLessonRepeat { GroupLessonRepeat(rawValue: repeatRule) ?? .once }
    var isRecurring: Bool { repeating != .once }

    /// «вт, 13 октября» или «Каждую неделю · вт · до 1 декабря».
    var whenText: String {
        let first = GroupLessonDates.day(date)
        guard isRecurring else { return first.map { GroupLessonDates.weekdayAndDay.string(from: $0) } ?? "" }
        let anchor = GroupLessonDates.day(next) ?? first
        var parts = [repeating.title]
        if let anchor { parts.append(GroupLessonDates.weekday.string(from: anchor)) }
        if let last = GroupLessonDates.day(until) { parts.append("до \(GroupLessonDates.dayMonth.string(from: last))") }
        return parts.joined(separator: " · ")
    }

    var timeText: String { "\(start)–\(end)" + (room.isEmpty ? "" : " · ауд. \(room)") }
}

struct GroupLessonsResponse: Decodable {
    let items: [GroupLessonEntry]
    let canEdit: Bool

    private enum CodingKeys: String, CodingKey { case items, canEdit }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([GroupLessonEntry].self, forKey: .items) ?? []
        canEdit = try c.decodeIfPresent(Bool.self, forKey: .canEdit) ?? false
    }
}

struct GroupLessonItemResponse: Decodable {
    let item: GroupLessonEntry
}

/// Поля формы «Добавить пару». Даты и время превращаются в ГГГГ-ММ-ДД и ЧЧ:ММ, как ждёт сервер.
struct GroupLessonDraft: Equatable {
    var id = 0
    var name = ""
    var type = ""
    var teacher = ""
    var room = ""
    var startTime = GroupLessonDates.time("09:50") ?? Date()
    var endTime = GroupLessonDates.time("11:25") ?? Date()
    var repeating = GroupLessonRepeat.once
    var date = Date()
    var hasUntil = false
    var until = Date()

    init(date: Date = Date()) {
        self.date = date
        self.until = Calendar.current.date(byAdding: .month, value: 3, to: date) ?? date
    }

    init(entry: GroupLessonEntry) {
        self.init(date: GroupLessonDates.day(entry.date) ?? Date())
        id = entry.id
        name = entry.name
        type = entry.type
        teacher = entry.teacher
        room = entry.room
        startTime = GroupLessonDates.time(entry.start) ?? startTime
        endTime = GroupLessonDates.time(entry.end) ?? endTime
        repeating = entry.repeating
        if let last = GroupLessonDates.day(entry.until) {
            hasUntil = true
            until = last
        }
    }

    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && GroupLessonDates.clock.string(from: startTime) < GroupLessonDates.clock.string(from: endTime)
    }

    func body(institution: String, group: String) -> [String: Any] {
        [
            "institution": institution,
            "group": group,
            "id": id,
            "name": name.trimmingCharacters(in: .whitespacesAndNewlines),
            "type": type.trimmingCharacters(in: .whitespacesAndNewlines),
            "teacher": teacher.trimmingCharacters(in: .whitespacesAndNewlines),
            "room": room.trimmingCharacters(in: .whitespacesAndNewlines),
            "start": GroupLessonDates.clock.string(from: startTime),
            "end": GroupLessonDates.clock.string(from: endTime),
            "repeat": repeating.rawValue,
            "date": GroupLessonDates.iso.string(from: date),
            "until": repeating != .once && hasUntil ? GroupLessonDates.iso.string(from: until) : ""
        ]
    }
}

/// Форматы дат формы: серверные («2026-10-14», «09:50») и русские подписи.
enum GroupLessonDates {
    static let iso: DateFormatter = make("yyyy-MM-dd", posix: true)
    static let clock: DateFormatter = make("HH:mm", posix: true)
    static var weekdayAndDay: DateFormatter { DateFormatter.timoraDisplay("EE, d MMMM", template: "EEdMMMM") }
    static var weekday: DateFormatter { DateFormatter.timoraDisplay("EE", template: "EE") }
    static var dayMonth: DateFormatter { DateFormatter.timoraDisplay("d MMMM", template: "dMMMM") }
    static var fullDay: DateFormatter { DateFormatter.timoraDisplay("EE, d MMMM yyyy", template: "EEdMMMMy") }

    static func day(_ text: String) -> Date? { text.isEmpty ? nil : iso.date(from: text) }
    static func time(_ text: String) -> Date? { text.isEmpty ? nil : clock.date(from: text) }

    private static func make(_ format: String, posix: Bool = false) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }
}
