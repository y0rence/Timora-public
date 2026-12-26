import Foundation
import UserNotifications

/// Шов для тестов (аудит 17.12): запросы на сервер о подписках напоминаний пересдач.
/// Настоящий клиент — TimoraAppClient; в тестах подставляется заглушка с управляемыми ответами.
protocol RetakesServing {
    func post<T: Decodable>(_ path: String, _ body: [String: Any], timeout: TimeInterval, prefix: String) async throws -> T
}

extension TimoraAppClient: RetakesServing {}

/// Напоминания о пересдачах (27.10.2026): колокольчик у пересдачи.
///
/// Подписка хранится на сервере (retake_reminders.py) — бот в Telegram и ВК напомнит накануне вечером и за пару
/// часов. На телефоне ставятся те же два напоминания локально: дойдут и без бота, и без сети.
@MainActor
@Observable
final class RetakeReminders {
    static let shared = RetakeReminders()

    private(set) var keys: Set<String> = []
    @ObservationIgnored private var loadedGroup = ""
    @ObservationIgnored private var requestedGroup = ""
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var updating = Set<String>()
    @ObservationIgnored private let client: RetakesServing
    @ObservationIgnored private let center: NotificationScheduling

    /// Инъекция для тестов (аудит 17.12): по умолчанию — настоящий клиент и центр уведомлений.
    init(client: RetakesServing = TimoraAppClient.shared, center: NotificationScheduling = SystemNotificationCenter()) {
        self.client = client
        self.center = center
    }

    private struct KeysResponse: Decodable { let keys: [String] }
    private struct OkResponse: Decodable { let ok: Bool? }

    func load(group: String) async {
        guard !group.isEmpty else { return }
        if requestedGroup != group {
            requestedGroup = group
            loadedGroup = ""
            keys = []
        }
        guard group != loadedGroup else { return }
        let request = UUID()
        revision = request
        guard let response: KeysResponse = try? await client.post("retakes/subscriptions", ["group": group], timeout: 20, prefix: "api/app/"),
              !Task.isCancelled, revision == request, requestedGroup == group else { return }
        loadedGroup = group
        keys = Set(response.keys)
    }

    func isOn(_ retake: Retake) -> Bool { retake.key.map(keys.contains) ?? false }

    /// Включить или выключить напоминание. Возвращает текст для подсказки.
    func toggle(_ retake: Retake, group: String) async -> String {
        guard let key = retake.key else { return "Обновите список пересдач" }
        if requestedGroup != group { await load(group: group) }
        guard !Task.isCancelled, requestedGroup == group, loadedGroup == group else { return "Не удалось загрузить напоминания группы" }
        let action = "\(group)|\(key)"
        guard updating.insert(action).inserted else { return "Сохраняем напоминание…" }
        defer { updating.remove(action) }
        let on = !keys.contains(key)
        if on { keys.insert(key) } else { keys.remove(key) }
        do {
            let _: OkResponse = try await client.post("retakes/subscribe", ["group": group, "key": key, "on": on], timeout: 20, prefix: "api/app/")
        } catch {
            if requestedGroup == group {
                if on { keys.remove(key) } else { keys.insert(key) }
            }
            return TimoraErrorText.describe(error)
        }
        if on {
            let local = await scheduleLocal(retake, key: key)
            return local ? "Напоминания включены в приложении и в боте" : "Подписка в боте сохранена. Уведомления в приложении не запланированы."
        }
        await center.removePendingRequests(withIdentifiers: ["retake-\(key)-eve", "retake-\(key)-soon"])
        return "Напоминание выключено"
    }

    /// Локальные напоминания: накануне в 18:00 и за 2 часа (если известно время) — по Новосибирску.
    private func scheduleLocal(_ retake: Retake, key: String) async -> Bool {
        guard let day = retake.day, !day.isEmpty else { return false }
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimoraClock.scheduleTimeZone
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return false }
        let time = (retake.time ?? "").split(separator: ":").compactMap { Int($0) }
        let starts = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2],
                                                        hour: time.first ?? 9, minute: time.count > 1 ? time[1] : 0))
        guard let starts else { return false }
        let place = [retake.time, retake.room.isEmpty ? nil : "ауд. \(retake.room)"].compactMap { $0 }.joined(separator: " · ")
        var plans: [(String, Date, String)] = []
        if let eve = calendar.date(byAdding: .day, value: -1, to: starts).flatMap({
            calendar.date(bySettingHour: 18, minute: 0, second: 0, of: $0)
        }) {
            plans.append(("eve", eve, "Завтра пересдача: \(retake.discipline)"))
        }
        if time.count > 1 { plans.append(("soon", starts.addingTimeInterval(-2 * 3600), "Через 2 часа пересдача: \(retake.discipline)")) }
        var scheduled = false
        for (suffix, date, title) in plans where date > Date() {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = place.isEmpty ? "Время уточните на кафедре" : place
            content.sound = .default
            let trigger = UNCalendarNotificationTrigger(
                dateMatching: LessonNotifications.triggerComponents(for: date, calendar: calendar), repeats: false)
            do {
                try await center.add(UNNotificationRequest(identifier: "retake-\(key)-\(suffix)", content: content, trigger: trigger))
                scheduled = true
            } catch { continue }
        }
        return scheduled
    }
}
