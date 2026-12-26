import Foundation
import SwiftUI

/// Кабинет старосты: журнал по предметам, «Сегодня» с кодом, список группы, заявки и заместители,
/// настройки, выгрузка в Excel. Живёт, пока открыт кабинет (создаётся экраном).
@MainActor
final class CabinetStore: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case journal, roster, requests, teachers, settings
        var id: String { rawValue }
        var title: String {
            switch self {
            case .journal: return "Журнал"
            case .roster: return "Список"
            case .requests: return "Заявки"
            case .teachers: return "Педагоги"
            case .settings: return "Настройки"
            }
        }
    }

    /// Журнал преподавателя: группа, где ему открыт предмет. Пусто — кабинет старосты своей группы.
    var teacherGroup = ""
    @Published private(set) var teacherOverview: TeacherGroupOverview?
    @Published private(set) var teacherOverviewError: String?

    @Published var tab: Tab = .journal
    @Published private(set) var overview: AttOverview?
    @Published private(set) var error: String?
    @Published private(set) var requests: GroupRequests?
    @Published private(set) var requestsError: String?
    @Published private(set) var journal: Journal?
    @Published private(set) var journalError: String?
    /// Пары, добавленные старостой в расписание группы; nil — список ещё не загружен.
    @Published private(set) var groupLessons: [GroupLessonEntry]?
    @Published private(set) var groupLessonsError: String?
    @Published var preview: RosterPreview?
    @Published private(set) var busy = false
    @Published var toast: String?

    private let client: TimoraAppClient

    init(client: TimoraAppClient = .shared) {
        self.client = client
    }

    // MARK: Загрузка

    func load() async {
        do {
            let fresh: AttOverview = try await client.post("att/overview", timeout: 40)
            if fresh != overview { overview = fresh }
            error = nil
        } catch {
            let message = TimoraAppError.describe(error)
            if !message.isEmpty { self.error = message }
        }
        await loadRequests()
    }

    func loadRequests() async {
        do {
            let fresh: GroupRequests = try await client.post("roles/group")
            if fresh != requests { requests = fresh }
            requestsError = nil
        } catch {
            let message = TimoraAppError.describe(error)
            if !message.isEmpty { requestsError = message }
        }
    }

    // MARK: Пары старосты

    func loadGroupLessons(institution: String, group: String) async {
        do {
            let response: GroupLessonsResponse = try await client.post(
                "lessons/list", ["institution": institution, "group": group])
            if response.items != groupLessons { groupLessons = response.items }
            groupLessonsError = nil
        } catch {
            let message = TimoraAppError.describe(error)
            if !message.isEmpty { groupLessonsError = message }
        }
    }

    /// nil — пара сохранена; иначе текст ошибки, который показывает форма (сервер пишет понятно: «Время окончания…»).
    func saveGroupLesson(_ draft: GroupLessonDraft, institution: String, group: String) async -> String? {
        do {
            let _: GroupLessonItemResponse = try await client.post(
                "lessons/save", draft.body(institution: institution, group: group))
            await loadGroupLessons(institution: institution, group: group)
            NotificationCenter.default.post(name: .timoraGroupLessonsChanged, object: nil)
            toast = "Пару увидит вся группа"
            return nil
        } catch {
            let message = TimoraAppError.describe(error)
            return message.isEmpty ? "Не удалось сохранить пару. Попробуйте ещё раз." : message
        }
    }

    /// `day` — «ГГГГ-ММ-ДД»: убрать повторяющуюся пару только в этот день. Пусто — пару целиком.
    func deleteGroupLesson(id: Int, day: String = "", institution: String, group: String) async -> String? {
        do {
            try await client.send("lessons/delete", ["institution": institution, "group": group, "id": id, "day": day])
            await loadGroupLessons(institution: institution, group: group)
            NotificationCenter.default.post(name: .timoraGroupLessonsChanged, object: nil)
            toast = day.isEmpty ? "Пару убрали" : "Пару убрали на этот день"
            return nil
        } catch {
            let message = TimoraAppError.describe(error)
            return message.isEmpty ? "Не удалось убрать пару. Попробуйте ещё раз." : message
        }
    }

    /// У преподавателя каждый запрос журнала несёт группу: сервер проверяет, что предмет ему открыт.
    private func withGroup(_ body: [String: Any]) -> [String: Any] {
        guard !teacherGroup.isEmpty else { return body }
        var copy = body
        copy["group"] = teacherGroup
        return copy
    }

    // MARK: Преподаватели (кабинет старосты)

    func loadTeacherOverview() async {
        teacherOverviewError = nil
        do {
            let fresh: TeacherGroupOverview = try await client.post("teacher/group")
            if fresh != teacherOverview { teacherOverview = fresh }
        } catch {
            let message = TimoraAppError.describe(error)
            if !message.isEmpty { teacherOverviewError = message }
        }
    }

    /// nil — приглашение отправлено: появится у преподавателя в профиле и в боте.
    func inviteTeacher(discipline: String, fio: String, email: String) async -> String? {
        let fio = fio.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !discipline.isEmpty else { return "Выберите предмет" }
        guard !fio.isEmpty else { return "Укажите ФИО преподавателя" }
        guard email.hasSuffix("@sibsutis.ru") else { return "Нужна почта @sibsutis.ru" }
        guard let group = overview?.group, !group.isEmpty else { return "Группа ещё не загрузилась" }
        busy = true
        defer { busy = false }
        do {
            try await client.send("teacher/invite", ["group": group, "discipline": discipline, "fio": fio, "email": email])
            await loadTeacherOverview()
            toast = "Приглашение отправлено"
            return nil
        } catch {
            let message = TimoraAppError.describe(error)
            return message.isEmpty ? "Приглашение не отправилось" : message
        }
    }

    func revokeTeacher(_ access: TeacherAccess) async {
        await run {
            self.teacherOverview = try await self.client.post("teacher/revoke", ["userId": access.userId,
                                                                                 "discipline": access.discipline])
            self.toast = "Доступ снят. Преподаватель получил уведомление"
        }
    }

    var requestsCount: Int { requests?.requests.count ?? 0 }
    var isStarosta: Bool { overview?.isStarosta ?? (requests?.role == "starosta") }

    // MARK: Журнал

    func openSubject(_ id: Int) async {
        journal = nil
        journalError = nil
        do {
            journal = try await client.post("att/journal", withGroup(["subjectId": id]))
        } catch {
            journalError = TimoraAppError.describe(error)
        }
    }

    func closeSubject() {
        journal = nil
        journalError = nil
    }

    /// Нажатие по клетке: следующая отметка по кругу выбранного вида. Сразу показываем,
    /// при ошибке возвращаем как было.
    func cycle(row: Int, column: Int) async {
        guard var current = journal, current.students.indices.contains(row),
              current.columns.indices.contains(column) else { return }
        let cycle = current.journalScheme.cycle
        guard current.students[row].marks.indices.contains(column) else { return }
        let old = current.students[row].marks[column]
        let next = cycle[((cycle.firstIndex(of: old) ?? 0) + 1) % cycle.count]
        current.students[row].marks[column] = next
        if current.students[row].via.indices.contains(column) { current.students[row].via[column] = "" }
        journal = current
        UISelectionFeedbackGenerator().selectionChanged()
        let student = current.students[row], col = current.columns[column]
        do {
            let result: MarkResult = try await client.post("att/mark", withGroup([
                "subjectId": current.subject.id, "date": col.date, "start": col.start,
                "studentId": student.id, "status": next,
            ]))
            guard var updated = journal, updated.students.indices.contains(row) else { return }
            updated.students[row].percent = result.percent
            journal = updated
        } catch {
            guard var reverted = journal, reverted.students.indices.contains(row) else { return }
            reverted.students[row].marks[column] = old
            journal = reverted
            toast = TimoraAppError.describe(error)
        }
    }

    /// «Отметить всех «был»» на одну пару — заполняет пустые клетки столбца.
    func markColumn(_ column: Int) async {
        guard let current = journal, current.columns.indices.contains(column) else { return }
        let col = current.columns[column]
        await run {
            self.journal = try await self.client.post("att/column", self.withGroup([
                "subjectId": current.subject.id, "date": col.date, "start": col.start, "status": "present",
            ]))
            self.toast = "Отмечены все, у кого было пусто"
        }
    }

    func setSubjectMode(_ mode: String) async {
        guard let subject = journal?.subject else { return }
        await run {
            self.overview = try await self.client.post("att/settings", ["subjectId": subject.id, "subjectMode": mode])
            self.journal?.subject.mode = mode
        }
    }

    // MARK: Настройки

    func saveSettings(_ body: [String: Any]) async {
        await run {
            self.overview = try await self.client.post("att/settings", body)
            if let scheme = body["scheme"] as? String { self.journal?.scheme = scheme }
        }
    }

    // MARK: Список группы

    func previewRoster(source: String, text: String = "", url: String = "", fileName: String = "", data: Data? = nil) async {
        await run {
            var body: [String: Any] = ["source": source]
            if !text.isEmpty { body["text"] = text }
            if !url.isEmpty { body["url"] = url }
            if let data {
                body["fileName"] = fileName
                body["fileBase64"] = data.base64EncodedString()
            }
            let result: RosterPreview = try await self.client.post("att/roster/preview", body, timeout: 40)
            self.preview = result
            if result.rows.isEmpty { self.toast = "В списке не нашлось ни одного ФИО" }
        }
    }

    func saveRoster() async {
        guard let rows = preview?.rows, !rows.isEmpty else { return }
        await run {
            let fresh: AttOverview = try await self.client.post("att/roster/save", [
                "rows": rows.map { ["fullName": $0.fullName, "subgroup": $0.subgroup] },
            ], timeout: 40)
            self.overview = fresh
            self.preview = nil
            let counts = fresh.counts
            self.toast = "Список сохранён: новых \(counts["added"] ?? 0), обновлено \(counts["updated"] ?? 0)"
                + ((counts["removed"] ?? 0) > 0 ? ", убрано \(counts["removed"] ?? 0)" : "")
        }
    }

    func setSubgroup(_ person: RosterPerson, to subgroup: String) async {
        await run {
            self.overview = try await self.client.post("att/roster/student", ["studentId": person.id, "subgroup": subgroup])
        }
    }

    func remove(_ person: RosterPerson) async {
        await run {
            self.overview = try await self.client.post("att/roster/student", ["studentId": person.id, "remove": true])
            self.toast = "\(person.fullName) убран(а) из списка"
        }
    }

    // MARK: Заявки и заместители

    func decide(_ person: GroupPerson, approve: Bool) async {
        await run {
            self.requests = try await self.client.post("roles/decide", ["userId": person.userId, "approve": approve])
            self.toast = approve ? "Подтверждено" : "Заявка отклонена"
        }
        // Подтверждённый мог найтись в списке группы — обновляем отметку «есть в Timora».
        if approve, let fresh: AttOverview = try? await client.post("att/overview", timeout: 40) { overview = fresh }
    }

    /// Новый код группы — старый перестаёт работать.
    func resetInvite() async {
        await run {
            self.requests = try await self.client.post("roles/invite", ["reset": true])
            self.toast = "Новый код готов — старый больше не работает"
        }
    }

    /// «Подтвердить всех из списка группы».
    func approveRoster() async {
        await run {
            let fresh: GroupRequests = try await self.client.post("roles/approve_roster", timeout: 40)
            self.requests = fresh
            self.toast = fresh.approved > 0 ? "Подтверждено: \(fresh.approved)" : "Некого подтверждать"
        }
        if let fresh: AttOverview = try? await client.post("att/overview", timeout: 40) { overview = fresh }
    }

    /// Убрать из группы того, кто в ней не учится.
    func revoke(_ person: GroupPerson) async {
        await run {
            self.requests = try await self.client.post("roles/revoke", ["userId": person.userId])
            self.toast = "\(person.fullName) убран(а) из группы"
        }
    }

    /// Места отметки по геолокации (до трёх). Пустой список — снова у корпусов вуза.
    func savePoints(_ points: [GeoPoint]) async -> Bool {
        var saved = false
        await run {
            self.overview = try await self.client.post("att/points", [
                "points": points.map { ["lat": $0.lat, "lon": $0.lon, "title": $0.title] },
            ])
            self.toast = points.isEmpty ? "Снова отмечаются у корпусов вуза" : "Места сохранены — отмечаться можно рядом с ними"
            saved = true
        }
        return saved
    }

    func setDeputy(_ person: GroupPerson, on: Bool) async {
        await run {
            self.overview = try await self.client.post("att/deputy", ["userId": person.userId, "on": on])
            self.toast = on ? "Назначен заместитель" : "Заместитель снят"
        }
        await loadRequests()
    }

    // MARK: Выгрузка

    /// Excel-файл во временной папке — его отдаём в системное «Поделиться».
    func export(subjectId: Int = 0) async -> URL? {
        var file: URL?
        await run {
            let result: ExportResult = try await self.client.post("att/export", self.withGroup(["subjectId": subjectId]), timeout: 60)
            let data = try await self.client.download(result.url)
            let name = result.fileName.isEmpty ? "Посещаемость.xlsx" : result.fileName
            // В журнале ФИО всей группы: своя временная папка, старые выгрузки удаляем,
            // файл закрыт классом защиты .complete — не читается на заблокированном телефоне.
            let folder = FileManager.default.temporaryDirectory.appending(path: "attendance-export", directoryHint: .isDirectory)
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: name.replacingOccurrences(of: "/", with: " "))
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            file = url
        }
        return file
    }

    private func run(_ work: @escaping () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await work()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } catch {
            let message = TimoraAppError.describe(error)
            if !message.isEmpty { toast = message }
        }
    }
}

/// Экран «Код для пары»: код меняется каждые 30 секунд, счётчик «отметились» — раз в 5 секунд.
@MainActor
final class CodeScreenModel: ObservableObject {
    let entry: TodayClass
    @Published private(set) var screen: CodeScreen?
    @Published private(set) var secondsLeft = 0
    @Published private(set) var error: String?

    private let client: TimoraAppClient
    private var fetchedAt = Date.distantPast

    init(entry: TodayClass, client: TimoraAppClient = .shared) {
        self.entry = entry
        self.client = client
    }

    func run() async {
        await refresh()
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            if secondsLeft > 0 { secondsLeft -= 1 }
            if secondsLeft <= 0 || Date().timeIntervalSince(fetchedAt) >= 5 { await refresh() }
        }
    }

    private func refresh() async {
        do {
            let fresh: CodeScreen = try await client.post("att/code", [
                "subjectId": entry.subjectId, "date": entry.date, "start": entry.start,
            ])
            fetchedAt = Date()
            screen = fresh
            secondsLeft = fresh.secondsLeft
            error = nil
        } catch {
            let message = TimoraAppError.describe(error)
            if !message.isEmpty { self.error = message }
            fetchedAt = Date()
        }
    }
}

private struct MarkResult: Decodable {
    let percent: Int?
}
