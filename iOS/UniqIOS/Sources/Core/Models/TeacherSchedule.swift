import Foundation

/// Режим «Расписание преподавателя» (Настройки → Расписание), 27.10.2026.
///
/// Включил — вводит ФИО, выбирает себя из преподавателей вуза, и главная, «Расписание», неделя, виджет и
/// напоминания показывают его пары (с группами, у которых они идут). Если он ещё и учится, добавляет номер своей
/// группы: оба расписания объединяются только для него, пары, где он студент, обведены красным, а пары его группы,
/// которые он ведёт сам, отмечены как его и не повторяются дважды.
///
/// Остальное приложение работает как раньше: оценки, сессия, посещаемость и заметки старосты идут по учебной
/// группе из настроек «Учёба». Кэш объединённого расписания хранится под своим ключом (`cacheSuffix`), поэтому
/// включение и выключение режима не смешивает его с расписанием группы.
struct TeacherScheduleSettings: Equatable, Sendable {
    var enabled = false
    /// ФИО так, как оно записано в расписании вуза (выбрано из списка преподавателей).
    var name = ""
    /// Группа, где он учится сам. Пусто — только расписание преподавателя.
    var studentGroup = ""

    static let enabledKey = "timora.teacherSchedule.on"
    static let nameKey = "timora.teacherSchedule.name"
    static let groupKey = "timora.teacherSchedule.group"

    /// Режим работает: включён и выбран преподаватель.
    var isActive: Bool { enabled && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Добавка к ключу кэша расписания: пары преподавателя не путаются с парами группы.
    var cacheSuffix: String {
        guard isActive else { return "" }
        return "|teacher:\(name.lowercased())|\(studentGroup.uppercased())"
    }

    static func load(_ defaults: UserDefaults = .standard) -> TeacherScheduleSettings {
        TeacherScheduleSettings(enabled: defaults.bool(forKey: enabledKey),
                                name: defaults.string(forKey: nameKey) ?? "",
                                studentGroup: defaults.string(forKey: groupKey) ?? "")
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: Self.enabledKey)
        defaults.set(name, forKey: Self.nameKey)
        defaults.set(studentGroup, forKey: Self.groupKey)
    }
}

/// ФИО преподавателя в разных записях: «Иванов Иван Иванович», «Иванов И. И.», «ИВАНОВ И.И.», «доц. Иванов И.И.».
/// В расписании вуза ФИО часто сокращено — сравниваем по фамилии и тем инициалам, что есть в обеих записях.
enum TeacherName {
    struct Parts: Equatable {
        let surname: String
        let initials: [Character]
    }

    private static func words(_ raw: String) -> [String] {
        raw.lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: ".", with: " ")
            .split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\u{00A0}" || $0 == "\t" })
            .map(String.init)
    }

    /// Фамилия и инициалы из записи, где фамилия первая (так ФИО вводят и так оно в списке преподавателей).
    static func parts(_ raw: String) -> Parts? {
        let list = words(raw)
        guard let surname = list.first, surname.count >= 2 else { return nil }
        return Parts(surname: surname, initials: Array(list.dropFirst().prefix(2).compactMap(\.first)))
    }

    /// Совпадает ли запись из расписания (может начинаться с должности) с ФИО преподавателя.
    static func matches(_ scheduleName: String, _ teacher: String) -> Bool {
        guard let wanted = parts(teacher) else { return false }
        let list = words(scheduleName)
        for (index, word) in list.enumerated() where word == wanted.surname {
            let initials = list.dropFirst(index + 1).prefix(2).compactMap(\.first)
            if zip(initials, wanted.initials).allSatisfy({ $0 == $1 }) { return true }
        }
        return false
    }

    /// Ведёт ли этот преподаватель пару (с учётом подгрупп — у каждой может быть свой преподаватель).
    static func teaches(_ lesson: Lesson, _ teacher: String) -> Bool {
        lesson.teachers.contains { matches($0, teacher) }
            || (lesson.subgroups ?? []).contains { part in part.teachers.contains { matches($0, teacher) } }
    }

    /// Поиск в списке преподавателей по введённому ФИО — полному, сокращённому или части фамилии.
    static func search(_ query: String, in teachers: [Teacher], limit: Int = 30) -> [Teacher] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "ё", with: "е")
        guard text.count >= 2 else { return [] }
        let exact = teachers.filter { matches($0.name, query) || matches(query, $0.name) }
        let partial = teachers.filter { teacher in
            !exact.contains(teacher) && teacher.name.lowercased().replacingOccurrences(of: "ё", with: "е").contains(text)
        }
        return Array((exact + partial).prefix(limit))
    }
}

enum TeacherSchedule {
    /// День из недели преподавателя (`/api/teacher-schedule` отдаёт дни с датой «дд.ММ»).
    static func lessons(in week: [ScheduleDay], on date: Date) -> [Lesson] {
        let key = dayKey.string(from: date)
        return week.first { $0.date == key }?.lessons ?? []
    }

    private static let dayKey: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd.MM"
        return formatter
    }()

    /// Объединённый день: пары, которые он ведёт, и пары его группы. Пара группы, которую ведёт он сам, — его пара
    /// (и не повторяется, если уже есть в расписании преподавателя); остальные пары группы — «как студент».
    static func merge(teaching: [Lesson], studying: [Lesson], teacher: String, studentGroup: String = "") -> [Lesson] {
        var result = teaching.map { $0.with(origin: .teaching) }
        let own = studentGroup.isEmpty ? nil : [studentGroup]
        for lesson in studying {
            if TeacherName.teaches(lesson, teacher) {
                let duplicate = result.contains { own in
                    own.start == lesson.start && own.name.lowercased() == lesson.name.lowercased()
                }
                if !duplicate { result.append(lesson.with(origin: .teaching, groups: lesson.groups ?? own)) }
            } else {
                result.append(lesson.with(origin: .studying, groups: lesson.groups ?? own))
            }
        }
        return result.sorted { left, right in
            let a = left.startMinutes ?? 0, b = right.startMinutes ?? 0
            return a == b ? (left.origin == .teaching && right.origin != .teaching) : a < b
        }
    }

    /// Пара «как студент» идёт одновременно с парой, которую он ведёт, — подсказка в карточке.
    static func overlapsTeaching(_ lesson: Lesson, in day: [Lesson]) -> Bool {
        guard lesson.origin == .studying, let start = lesson.startMinutes, let end = lesson.endMinutes else { return false }
        return day.contains { other in
            guard other.origin == .teaching, let otherStart = other.startMinutes, let otherEnd = other.endMinutes else {
                return false
            }
            return otherStart < end && start < otherEnd
        }
    }
}

extension Lesson {
    func with(origin: LessonOrigin, groups: [String]? = nil) -> Lesson {
        var copy = self
        copy.origin = origin
        if let groups { copy.groups = groups }
        return copy
    }

    /// «ИП-514, ИП-515» — у каких групп пара преподавателя.
    var groupsText: String { (groups ?? []).filter { !$0.isEmpty }.joined(separator: ", ") }
}
