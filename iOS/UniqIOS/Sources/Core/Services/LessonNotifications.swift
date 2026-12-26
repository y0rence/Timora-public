import Foundation
import UserNotifications

/// Шов для тестов (аудит 17.12): настоящий UNUserNotificationCenter в unit-тестах не ведётся,
/// поэтому все вызовы идут через протокол; по умолчанию везде подставляется настоящий центр.
protocol NotificationScheduling: AnyObject {
    func pendingRequests() async -> [UNNotificationRequest]
    func add(_ request: UNNotificationRequest) async throws
    func removePendingRequests(withIdentifiers identifiers: [String]) async
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
}

/// Настоящий центр уведомлений — значение по умолчанию для всех вызовов.
final class SystemNotificationCenter: NotificationScheduling {
    private var center: UNUserNotificationCenter { UNUserNotificationCenter.current() }
    func pendingRequests() async -> [UNNotificationRequest] { await center.pendingNotificationRequests() }
    func add(_ request: UNNotificationRequest) async throws { try await center.add(request) }
    func removePendingRequests(withIdentifiers identifiers: [String]) async {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }
    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        try await center.requestAuthorization(options: options)
    }
}

/// Напоминания о парах — локальные, на самом устройстве.
///
/// Раньше уведомления были только серверные (пуш при изменении расписания), а самого
/// нужного — «через 15 минут пара» — не было. Локальные надёжнее для этой задачи:
/// работают без сети и без сервера, и планируются ровно по тому расписанию, которое
/// студент уже видит в приложении.
///
/// Планируем на сегодня и завтра: iOS держит не больше 64 ожидающих уведомлений,
/// а перепланирование происходит при каждой загрузке расписания.
@MainActor
enum LessonNotifications {
    /// За сколько минут предупреждать. Значения показываются в настройках.
    static let leadOptions = [5, 10, 15, 30]
    private static let prefix = "timora.lesson."
    private static var generation = UUID()

    /// Планирует напоминания заново. Пустой список просто снимает старые.
    static func reschedule(today: [Lesson], tomorrow: [Lesson], leadMinutes: Int, enabled: Bool,
                           center: NotificationScheduling = SystemNotificationCenter()) async {
        let revision = UUID()
        generation = revision
        let pending = await center.pendingRequests()
        guard generation == revision else { return }
        await center.removePendingRequests(
            withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(prefix) }
        )
        guard enabled else { return }

        // Разрешение спрашиваем молча: если его нет, планировать бессмысленно.
        let status = await center.authorizationStatus()
        guard status == .authorized || status == .provisional else { return }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimoraClock.scheduleTimeZone
        let now = Date()

        for (offset, lessons) in [(0, today), (1, tomorrow)] {
            guard let day = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
            for (index, lesson) in lessons.enumerated() {
                guard generation == revision, !Task.isCancelled else { return }
                guard let startMinutes = lesson.startMinutes else { continue }
                var components = calendar.dateComponents([.year, .month, .day], from: day)
                components.hour = (startMinutes - leadMinutes) / 60
                components.minute = (startMinutes - leadMinutes) % 60
                components.timeZone = TimoraClock.scheduleTimeZone
                guard let fireAt = calendar.date(from: components), fireAt > now.addingTimeInterval(60) else { continue }

                let content = UNMutableNotificationContent()
                content.title = Tr.subject(lesson.name)
                content.body = body(for: lesson, leadMinutes: leadMinutes)
                content.sound = .default
                content.interruptionLevel = .timeSensitive   // пара начнётся скоро — это не фон
                content.threadIdentifier = "timora.schedule"  // группируем в одну ветку

                let trigger = UNCalendarNotificationTrigger(
                    dateMatching: triggerComponents(for: fireAt, calendar: calendar),
                    repeats: false
                )
                let id = "\(prefix)\(revision).\(offset).\(index)"
                try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
                if generation != revision || Task.isCancelled {
                    await center.removePendingRequests(withIdentifiers: [id])
                    return
                }
            }
        }
    }

    static func triggerComponents(for date: Date, calendar: Calendar) -> DateComponents {
        calendar.dateComponents([.year, .month, .day, .hour, .minute, .timeZone], from: date)
    }

    /// «Через 15 мин · 09:50 — 11:25 · ауд. 210» — всё, что нужно на бегу.
    private static func body(for lesson: Lesson, leadMinutes: Int) -> String {
        // Тексты переводятся здесь, при планировании: напоминание уходит на языке, выбранном на тот момент.
        var parts = [Tr.t("Через \(leadMinutes) \(TimoraPlural.pick(leadMinutes, "минуту", "минуты", "минут"))")]
        parts.append("\(lesson.start) — \(lesson.end)")
        if !lesson.room.isEmpty { parts.append(Tr.t("ауд. \(lesson.room)")) }
        return parts.joined(separator: " · ")
    }

    /// Снимает все запланированные напоминания (выход из аккаунта, смена вуза).
    static func clear(center: NotificationScheduling = SystemNotificationCenter()) async {
        let revision = UUID()
        generation = revision
        let pending = await center.pendingRequests()
        guard generation == revision else { return }
        await center.removePendingRequests(
            withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(prefix) }
        )
    }

    /// Сколько напоминаний сейчас стоит — показываем в настройках, чтобы студент
    /// видел, что они действительно запланированы, а не «включены на словах».
    static func pendingCount(center: NotificationScheduling = SystemNotificationCenter()) async -> Int {
        await center.pendingRequests()
            .filter { $0.identifier.hasPrefix(prefix) }
            .count
    }
}
