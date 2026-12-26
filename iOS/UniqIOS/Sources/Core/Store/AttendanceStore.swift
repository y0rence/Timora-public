import Foundation
import SwiftUI

/// Civil date keys use the university's current schedule time zone.
enum NSKDate {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimoraClock.scheduleTimeZone
        return calendar
    }

    /// Same yyyy-MM-dd key as the server and the notes store.
    static func key(_ date: Date) -> String {
        key(calendar.dateComponents([.year, .month, .day], from: date))
    }

    static func stamp(_ date: Date = .timoraNow) -> String {
        let value = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return key(value) + String(format: "T%02d:%02d", value.hour ?? 0, value.minute ?? 0)
    }

    static func date(_ key: String) -> Date? {
        let fields = key.split(separator: "-")
        guard fields.count == 3, let year = Int(fields[0]), let month = Int(fields[1]), let day = Int(fields[2]),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              Self.key(date) == key else { return nil }
        return date
    }

    private static func key(_ value: DateComponents) -> String {
        String(format: "%04d-%02d-%02d", value.year ?? 0, value.month ?? 0, value.day ?? 0)
    }
    /// «ср, 30.09».
    static func label(_ key: String) -> String {
        guard let date = date(key) else { return key }
        return DateFormatter.timoraDisplay("EE, dd.MM", template: "EEddMM").string(from: date)
    }
}

/// Посещаемость со стороны студента: роль и подтверждение, отметка на паре, «Моя посещаемость».
/// Отдельно от AppStore: обновления посещаемости не перерисовывают остальные экраны.
@MainActor
final class AttendanceStore: ObservableObject {
    @Published private(set) var roles = RolesState()
    @Published private(set) var rolesLoaded = false
    @Published private(set) var rolesError: String?
    @Published private(set) var isSaving = false

    @Published private(set) var today: MyClassesResponse?
    /// Ошибка отметки у конкретной пары — показывается прямо в карточке.
    @Published var checkinErrors: [String: String] = [:]
    @Published var settingsHint: String?
    @Published private(set) var checkingIn: String?
    /// Лист с кодом старосты. Для «геолокация и код» место уже определено.
    @Published var codeTarget: MyClass?
    @Published var codeError: String?

    @Published private(set) var stats: MyStatsResponse?
    @Published private(set) var statsError: String?

    private let client: TimoraAppClient
    private var todayLoadedAt: Date?
    private var loadedAttendanceDay: String?
    private var roleLoad: Task<Void, Never>?
    private var todayLoad: Task<Void, Never>?
    private var scopeGeneration = UUID()
    private var pendingFix: CheckinLocation.Fix?
    private lazy var location = CheckinLocation()

    init(client: TimoraAppClient = .shared) {
        self.client = client
    }

    // MARK: Роль

    func loadRoles() async {
        if let roleLoad { return await roleLoad.value }
        let generation = scopeGeneration
        let task = Task { await fetchRoles(generation: generation) }
        roleLoad = task
        await task.value
        if generation == scopeGeneration { roleLoad = nil }
    }

    private func fetchRoles(generation: UUID) async {
        do {
            let fresh: RolesState = try await client.post("roles")
            guard generation == scopeGeneration, !Task.isCancelled, !isSaving else { return }
            apply(fresh)
            rolesError = nil
        } catch {
            guard generation == scopeGeneration, !Task.isCancelled else { return }
            let message = TimoraAppError.describe(error)
            if !message.isEmpty { rolesError = message }
        }
        rolesLoaded = true
    }

    private func apply(_ fresh: RolesState) {
        let becameActive = fresh.isActive && !roles.isActive
        if fresh != roles { roles = fresh }
        if !fresh.isActive {
            today = nil
            stats = nil
        } else if becameActive {
            Task { await loadToday(force: true) }
        }
    }

    /// Первое включение — только с согласием на обработку ФИО и группы.
    func setEnabled(_ enabled: Bool, consent: Bool = false) async -> String? {
        await saving {
            let fresh: RolesState = try await self.client.post("roles/settings", ["enabled": enabled, "consent": consent])
            self.apply(fresh)
        }
    }

    /// Итог заявки: сразу подтверждён по коду группы, или заявка ушла старосте (с причиной, если код не помог).
    struct ApplyOutcome: Equatable {
        var joined = false
        var codeNote = ""
    }

    func applyForRole(_ role: String, lastName: String, firstName: String, middleName: String, group: String,
                      code: String = "") async -> Result<ApplyOutcome, ApplyError> {
        var outcome = ApplyOutcome()
        let error = await saving {
            let response: ApplyResponse = try await self.client.post("roles/apply", [
                "role": role, "lastName": lastName, "firstName": firstName, "middleName": middleName, "group": group,
                "code": code,
            ])
            self.apply(response.state)
            outcome = ApplyOutcome(joined: response.joined, codeNote: response.codeNote)
        }
        if let error { return .failure(ApplyError(message: error)) }
        return .success(outcome)
    }

    struct ApplyError: Error, Equatable { let message: String }

    /// Староста вне СибГУТИ: посещаемости там нет, роль нужна для пар в расписании. Команда Timora подтверждает заявку.
    func applyStarostaElsewhere(lastName: String, firstName: String, middleName: String, group: String,
                                institution: String, role: String = "starosta", code: String = "") async -> String? {
        await saving {
            let _: RolesState = try await self.client.post("roles/settings", ["enabled": true, "consent": true])
            let response: ApplyResponse = try await self.client.post("roles/apply", [
                "role": role, "lastName": lastName, "firstName": firstName, "middleName": middleName,
                "group": group, "institution": institution, "code": code,
            ])
            self.apply(response.state)
        }
    }

    private func saving(_ work: @escaping () async throws -> Void) async -> String? {
        guard !isSaving else { return nil }
        isSaving = true
        defer { isSaving = false }
        do {
            try await work()
            return nil
        } catch {
            return TimoraAppError.describe(error)
        }
    }

    // MARK: Отметка на паре

    /// Сегодняшние пары студента, которые ведёт староста. Кэш — 2 минуты.
    func loadToday(force: Bool = false) async {
        guard roles.isActive else { return }
        if let todayLoad { return await todayLoad.value }
        let day = NSKDate.key(.timoraNow)
        if !force, loadedAttendanceDay == day, let loaded = todayLoadedAt, Date().timeIntervalSince(loaded) < 120 { return }
        let generation = scopeGeneration
        let group = roles.group
        let task = Task {
            guard let fresh: MyClassesResponse = try? await client.post("att/me"),
                  generation == scopeGeneration, roles.isActive, roles.group == group, !Task.isCancelled,
                  NSKDate.key(.timoraNow) == day else { return }
            todayLoadedAt = Date()
            loadedAttendanceDay = day
            if fresh != today { today = fresh }
        }
        todayLoad = task
        await task.value
        if generation == scopeGeneration { todayLoad = nil }
    }

    /// Запись посещаемости для пары на главной: сегодня, то же время и название.
    func entry(for lesson: Lesson) -> MyClass? {
        guard let today, today.state == "ok" else { return nil }
        let day = NSKDate.key(.timoraNow)
        return today.classes.first { $0.date == day && $0.start == lesson.start && $0.name == lesson.name }
    }

    func checkin(_ entry: MyClass) async {
        guard checkingIn == nil else { return }
        checkinErrors[entry.id] = nil
        settingsHint = nil
        let mode = entry.checkinMode
        var fix: CheckinLocation.Fix?
        if mode.needsLocation {
            checkingIn = entry.id
            do {
                fix = try await location.current()
            } catch {
                checkingIn = nil
                let failure = error as? CheckinLocation.Failure
                checkinErrors[entry.id] = failure?.errorDescription ?? TimoraAppError.describe(error)
                if failure?.opensSettings == true { settingsHint = entry.id }
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                return
            }
            checkingIn = nil
        }
        if mode.needsCode {
            pendingFix = fix
            codeError = nil
            codeTarget = entry
            return
        }
        _ = await submit(entry, code: "", fix: fix)
    }

    /// Код из листа: четыре цифры отправляются сразу.
    func submitCode(_ code: String) async -> Bool {
        guard let entry = codeTarget else { return false }
        return await submit(entry, code: code, fix: pendingFix)
    }

    private func submit(_ entry: MyClass, code: String, fix: CheckinLocation.Fix?) async -> Bool {
        guard checkingIn == nil else { return false }
        checkingIn = entry.id
        defer { checkingIn = nil }
        var body: [String: Any] = ["subjectId": entry.subjectId, "date": entry.date, "start": entry.start, "code": code]
        if let fix {
            body["lat"] = fix.latitude
            body["lon"] = fix.longitude
            body["accuracy"] = fix.accuracy
        }
        do {
            let _: [String: String] = try await client.post("att/checkin", body)
            markPresent(entry)
            codeTarget = nil
            pendingFix = nil
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return true
        } catch {
            let message = TimoraAppError.describe(error)
            if code.isEmpty { checkinErrors[entry.id] = message } else { codeError = message }
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return false
        }
    }

    private func markPresent(_ entry: MyClass) {
        guard var fresh = today, let index = fresh.classes.firstIndex(where: { $0.id == entry.id }) else { return }
        fresh.classes[index].status = "present"
        today = fresh
        checkinErrors[entry.id] = nil
    }

    // MARK: «Моя посещаемость»

    func loadStats() async {
        statsError = nil
        do {
            let fresh: MyStatsResponse = try await client.post("att/my")
            if fresh != stats { stats = fresh }
        } catch {
            let message = TimoraAppError.describe(error)
            if !message.isEmpty { statsError = message }
        }
    }

    func reset() {
        scopeGeneration = UUID()
        roleLoad?.cancel()
        todayLoad?.cancel()
        roleLoad = nil
        todayLoad = nil
        roles = RolesState()
        rolesLoaded = false
        rolesError = nil
        today = nil
        stats = nil
        checkinErrors = [:]
        codeTarget = nil
        codeError = nil
        pendingFix = nil
        settingsHint = nil
        todayLoadedAt = nil
    }
}

