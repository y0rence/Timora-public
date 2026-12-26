import Foundation
import EventKit

enum CalendarExportError: LocalizedError {
    case accessDenied

    var errorDescription: String? {
        "Нет доступа к Календарю. Разрешите его в Настройках iOS."
    }
}

/// Шов над EventKit для регрессионных тестов: настоящий Календарь в unit-тестах не управляем
/// (доступ не запросить, события не подложить), поэтому экспорт и синхронизация работают через
/// этот протокол, а в приложении получают настоящий EKEventStore (LiveCalendarEventStore — по умолчанию).
@MainActor
protocol CalendarEventStore: AnyObject {
    /// Запрос доступа на запись: write-only не даёт читать чужие события (event(withIdentifier:)
    /// вернёт nil), поэтому синхронизации, которая обязана удалять прежние события, нужен полный доступ.
    func requestWriteOnlyAccessToEvents() async throws -> Bool
    func requestFullAccessToEvents() async throws -> Bool
    func defaultCalendarForNewEvents() -> EKCalendar?
    func makeEvent() -> EKEvent
    func save(_ event: EKEvent, span: EKSpan, commit: Bool) throws
    /// Фиксирует накопленные изменения и возвращает идентификаторы событий этой пачки:
    /// у нефиксированного EKEvent идентификатора ещё нет, он появляется только после commit.
    @discardableResult
    func commit() throws -> [String]
    func event(withIdentifier identifier: String) -> EKEvent?
    func remove(_ event: EKEvent, span: EKSpan, commit: Bool) throws
}

/// Обёртка над настоящим EKEventStore — поведение до появления протокола, без изменений.
@MainActor
private final class LiveCalendarEventStore: CalendarEventStore {
    private let store = EKEventStore()
    /// События пачки, сохранённые с commit: false: после commit() у них появляются идентификаторы.
    private var staged: [EKEvent] = []

    func requestWriteOnlyAccessToEvents() async throws -> Bool {
        try await store.requestWriteOnlyAccessToEvents()
    }

    func requestFullAccessToEvents() async throws -> Bool {
        try await store.requestFullAccessToEvents()
    }

    func defaultCalendarForNewEvents() -> EKCalendar? { store.defaultCalendarForNewEvents }

    func makeEvent() -> EKEvent { EKEvent(eventStore: store) }

    func save(_ event: EKEvent, span: EKSpan, commit: Bool) throws {
        try store.save(event, span: span, commit: commit)
        if !commit { staged.append(event) }
    }

    func commit() throws -> [String] {
        try store.commit()
        let identifiers = staged.compactMap(\.eventIdentifier)
        staged.removeAll()
        return identifiers
    }

    func event(withIdentifier identifier: String) -> EKEvent? {
        store.event(withIdentifier: identifier)
    }

    func remove(_ event: EKEvent, span: EKSpan, commit: Bool) throws {
        try store.remove(event, span: span, commit: commit)
    }
}

@MainActor
enum CalendarExporter {
    @discardableResult
    static func addLessons(_ lessons: [Lesson], on day: Date,
                           makeStore: (() -> any CalendarEventStore)? = nil) async throws -> Int {
        // Стор создаётся здесь, в MainActor-контексте: выражения значений по умолчанию вне актора.
        let store = makeStore?() ?? LiveCalendarEventStore()
        guard try await store.requestWriteOnlyAccessToEvents() else { throw CalendarExportError.accessDenied }
        let events = try stageLessons(lessons, on: day, in: store, timeZone: TimoraClock.scheduleTimeZone)
        try store.commit()
        return events.count
    }

    static func stageLessons(_ lessons: [Lesson], on day: Date, in store: any CalendarEventStore,
                             timeZone: TimeZone) throws -> [EKEvent] {
        guard !lessons.isEmpty else { return [] }
        guard let calendar = store.defaultCalendarForNewEvents() else { throw CalendarExportError.accessDenied }
        var events: [EKEvent] = []
        for lesson in lessons {
            guard let start = lessonDate(on: day, time: lesson.start, timeZone: timeZone),
                  let end = lessonDate(on: day, time: lesson.end, timeZone: timeZone),
                  end > start else { continue }
            let event = store.makeEvent()
            event.title = lesson.name
            event.startDate = start
            event.endDate = end
            event.timeZone = timeZone
            event.calendar = calendar
            if !lesson.room.trimmingCharacters(in: .whitespaces).isEmpty { event.location = "Ауд. \(lesson.room)" }
            let notes = [lesson.type, lesson.teachers.joined(separator: ", ")].filter {
                !$0.trimmingCharacters(in: .whitespaces).isEmpty
            }
            if !notes.isEmpty { event.notes = notes.joined(separator: " · ") }
            event.addAlarm(EKAlarm(relativeOffset: -15 * 60))
            try store.save(event, span: .thisEvent, commit: false)
            events.append(event)
        }
        return events
    }

    static func lessonDate(on day: Date, time: String, timeZone: TimeZone) -> Date? {
        guard let minutes = ScheduleWindows.minutes(from: time) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)
    }
}

@MainActor
enum CalendarSync {
    private static let identifiersKey = "calendar.eventIdentifiers"
    private static var generation = UUID()

    private static var syncedDays: [String: [String]] {
        get { UserDefaults.standard.dictionary(forKey: identifiersKey) as? [String: [String]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: identifiersKey) }
    }

    static func key(for day: Date, institution: String, group: String, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return "v2|\(formatter.string(from: day))|\(institution)|\(group)"
    }

    static func adoptLegacyRecords(institution: String, group: String) {
        guard !group.isEmpty else { return }
        var records = syncedDays
        var changed = false
        for (key, ids) in syncedDays where !key.hasPrefix("v2|") {
            guard let separator = key.firstIndex(of: "|"), key.distance(from: key.startIndex, to: separator) == 10,
                  key[key.index(after: separator)...] == group else { continue }
            let scoped = "v2|\(key[..<separator])|\(institution)|\(group)"
            records[scoped] = Array(Set((records[scoped] ?? []) + ids))
            records[key] = nil
            changed = true
        }
        if changed { syncedDays = records }
    }

    @discardableResult
    static func sync(_ lessons: [Lesson], on day: Date, institution: String, group: String, timeZone: TimeZone,
                     makeStore: (() -> any CalendarEventStore)? = nil) async throws -> Int {
        let identifier = key(for: day, institution: institution, group: group, timeZone: timeZone)
        let requestGeneration = generation
        guard !lessons.isEmpty || syncedDays[identifier] != nil else { return 0 }
        let store = makeStore?() ?? LiveCalendarEventStore()
        guard try await store.requestFullAccessToEvents() else { throw CalendarExportError.accessDenied }
        try Task.checkCancellation()
        guard generation == requestGeneration else { return 0 }

        var days = syncedDays
        try stageRemoval(days[identifier] ?? [], from: store)
        let events = try CalendarExporter.stageLessons(lessons, on: day, in: store, timeZone: timeZone)
        let identifiers = try store.commit()
        days[identifier] = events.isEmpty ? nil : identifiers
        syncedDays = days
        return events.count
    }

    static func removeAll(makeStore: (() -> any CalendarEventStore)? = nil) async throws {
        generation = UUID()
        guard !syncedDays.isEmpty else { return }
        let store = makeStore?() ?? LiveCalendarEventStore()
        guard try await store.requestFullAccessToEvents() else { throw CalendarExportError.accessDenied }
        try stageRemoval(syncedDays.values.flatMap { $0 }, from: store)
        try store.commit()
        syncedDays = [:]
        UserDefaults.standard.removeObject(forKey: "calendar.syncedDays")
    }

    private static func stageRemoval(_ identifiers: [String], from store: any CalendarEventStore) throws {
        for identifier in identifiers {
            if let event = store.event(withIdentifier: identifier) {
                try store.remove(event, span: .thisEvent, commit: false)
            }
        }
    }
}
