import Foundation
import SwiftUI

/// Личные заметки к парам (Профиль → Настройки → «Заметки к парам»).
///
/// Заметки хранятся в аккаунте Timora (общие с мини-аппами Telegram и ВК), текст на сервере
/// зашифрован, видит их только владелец. «Следующая» и «Через одну» — ближайшие дни, когда
/// снова есть этот предмет того же типа (вторая пара того же предмета в тот же день — то же занятие).
@MainActor
final class NotesStore: ObservableObject {
    static let enabledKey = "timora.notes"
    static let groupEnabledKey = "timora.groupNotes"
    static let maxLength = 500
    static let lookaheadDays = 56

    /// Включены по умолчанию (27.10.2026): пока человек сам не выключил, ключа нет — значит «да».
    @Published private(set) var isEnabled = (UserDefaults.standard.string(forKey: NotesStore.enabledKey) ?? "1") == "1"
    /// «Заметки старосты»: показывать объявления старосты у пар (а старосте — писать их).
    @Published private(set) var isGroupEnabled = (UserDefaults.standard.string(forKey: NotesStore.groupEnabledKey) ?? "1") == "1"
    @Published private(set) var notes: [LessonNote] = []
    @Published private(set) var groupNotes: [LessonNote] = []
    /// Можно писать заметки для группы — вы староста или заместитель этой группы.
    @Published private(set) var canShare = false
    /// Вы подтверждённый студент этой группы — заметки старосты вам видны.
    @Published private(set) var groupMember = false
    @Published private(set) var isSaving = false

    /// Показывать ли заметки у пар вообще.
    var showsNotes: Bool { isEnabled || isGroupEnabled }
    /// Кнопка «Заметка»: своя — если включены личные, для группы — если вы староста.
    var canWrite: Bool { isEnabled || (isGroupEnabled && canShare) }
    /// Что видно у пар: сначала заметки старосты, потом свои.
    var visible: [LessonNote] { (isGroupEnabled ? groupNotes : []) + (isEnabled ? notes : []) }

    private let client: TimoraAppClient
    private let api: AppAPI
    private var context = ""
    private var loading: Task<Void, Never>?
    private var ranges: [String: (savedAt: Date, days: [String: [Lesson]])] = [:]
    private var loadedContext: String?
    private var generation = UUID()

    init(client: TimoraAppClient = .shared, api: AppAPI = NativeAPI()) {
        self.client = client
        self.api = api
    }

    func setEnabled(_ on: Bool, institution: String, group: String) {
        isEnabled = on
        UserDefaults.standard.set(on ? "1" : "0", forKey: Self.enabledKey)
        if on { load(institution: institution, group: group, force: true) }
    }

    func setGroupEnabled(_ on: Bool, institution: String, group: String) {
        isGroupEnabled = on
        UserDefaults.standard.set(on ? "1" : "0", forKey: Self.groupEnabledKey)
        if on { load(institution: institution, group: group, force: true) }
    }

    /// Заметки уже есть в аккаунте (писали в мини-аппе) — включаем, если человек сам не выключал.
    func adoptServerNotes(count: Int, institution: String, group: String) {
        if count > 0, UserDefaults.standard.string(forKey: Self.enabledKey) == nil {
            isEnabled = true
            UserDefaults.standard.set("1", forKey: Self.enabledKey)
        }
        load(institution: institution, group: group, force: true)
    }

    func load(institution: String, group: String, force: Bool = false) {
        guard showsNotes, !group.isEmpty else { return }
        let wanted = "\(institution)|\(group)|\(isGroupEnabled)"
        if !force, wanted == context && (loadedContext == wanted || loading != nil) { return }
        if wanted != context {                       // заметки другой группы не показываем
            notes = []
            groupNotes = []
            canShare = false
            groupMember = false
            loadedContext = nil
            generation = UUID()
        }
        context = wanted
        loading?.cancel()
        let withGroup = isGroupEnabled
        loading = Task {
            defer { if !Task.isCancelled && self.context == wanted { self.loading = nil } }
            guard let response: NotesResponse = try? await client.post("notes/list", [
                "institution": institution, "group": group, "withGroup": withGroup,
            ]) else { return }
            guard !Task.isCancelled, self.context == wanted else { return }
            let sorted = Self.sorted(response.notes)
            if sorted != self.notes { self.notes = sorted }
            let shared = Self.sorted(response.groupNotes ?? [])
            if shared != self.groupNotes { self.groupNotes = shared }
            self.canShare = response.canShare ?? false
            self.groupMember = response.groupMember ?? false
            self.loadedContext = wanted
        }
    }

    /// Есть ли в аккаунте заметки — для первого включения на новом устройстве.
    func serverCount(institution: String, group: String) async -> Int {
        guard !group.isEmpty,
              let response: NotesResponse = try? await client.post("notes/list", [
                  "institution": institution, "group": group,
              ]) else { return 0 }
        return response.notes.count
    }

    // MARK: Раскладка по парам

    struct DayNotes {
        var byLesson: [UUID: [LessonNote]] = [:]
        var orphans: [LessonNote] = []
    }

    /// Заметки дня по парам. Пару перенесли на другое время — находим её по названию;
    /// пары в этот день больше нет — заметка «без пары», её можно перенести или удалить.
    func notes(on day: String, lessons: [Lesson]) -> DayNotes {
        guard showsNotes else { return DayNotes() }
        var result = DayNotes()
        for note in visible where note.date == day {
            let lesson = lessons.first { $0.start == note.start && Self.same($0.name, note.name) }
                ?? lessons.first { Self.same($0.name, note.name) }
            if let lesson {
                result.byLesson[lesson.id, default: []].append(note)
            } else {
                result.orphans.append(note)
            }
        }
        return result
    }

    func hasNotes(on day: String) -> Bool {
        showsNotes && visible.contains { $0.date == day }
    }

    static func same(_ left: String, _ right: String) -> Bool {
        left.trimmingCharacters(in: .whitespaces).lowercased() == right.trimmingCharacters(in: .whitespaces).lowercased()
    }

    // MARK: Куда сохранить

    struct Target: Equatable {
        let date: String
        let start: String
        let name: String
        let type: String

        var label: String { "\(NSKDate.label(date)) · \(start)" }
    }

    /// Две ближайшие следующие пары того же предмета и типа: одним запросом на 8 недель вперёд.
    func nextTargets(after lesson: Lesson, on day: String, institution: String, group: String) async -> [Target] {
        guard let date = NSKDate.date(day) else { return [] }
        let cacheKey = "\(institution)|\(group)|\(day)"
        let requestedGeneration = generation
        var days = ranges[cacheKey].flatMap { Date().timeIntervalSince($0.savedAt) < 300 ? $0.days : nil }
        if days == nil {
            let calendar = Calendar.current
            let dates = (1...Self.lookaheadDays).compactMap { calendar.date(byAdding: .day, value: $0, to: date) }
            if let loaded = try? await api.lessonsRange(for: dates, group: group, institutionID: institution) {
                let mapped = Dictionary(loaded.map { (NSKDate.key($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
                guard !Task.isCancelled, generation == requestedGeneration else { return [] }
                ranges[cacheKey] = (Date(), mapped)
                days = mapped
            }
        }
        guard let days else { return [] }
        var found: [Target] = []
        for key in days.keys.sorted() where key > day {
            var times = Set<String>()
            for match in (days[key] ?? []).sorted(by: { $0.start < $1.start })
                where Self.same(match.name, lesson.name) && Self.same(match.type, lesson.type) {
                guard times.insert(match.start).inserted else { continue }
                found.append(Target(date: key, start: match.start, name: match.name, type: match.type))
                if found.count == 2 { return found }
            }
        }
        return found
    }

    // MARK: Запись

    func save(text: String, to target: Target, editing: LessonNote?, shared: Bool = false,
              institution: String, group: String) async -> String? {
        guard !isSaving else { return "Дождитесь завершения предыдущего действия с заметкой" }
        let requestedGeneration = generation
        isSaving = true
        defer { isSaving = false }
        do {
            let response: NoteResponse = try await client.post("notes/save", [
                "id": editing?.id ?? 0, "institution": institution, "group": group, "date": target.date,
                "start": target.start, "name": target.name, "type": target.type, "text": text, "shared": shared,
            ])
            guard !Task.isCancelled, generation == requestedGeneration else { return nil }
            if shared {
                groupNotes = Self.sorted(groupNotes.filter { $0.id != response.note.id } + [response.note])
            } else {
                notes = Self.sorted(notes.filter { $0.id != response.note.id } + [response.note])
            }
            return nil
        } catch {
            return TimoraAppError.describe(error)
        }
    }

    func delete(_ note: LessonNote, institution: String = "", group: String = "") async -> String? {
        guard !isSaving else { return "Дождитесь завершения предыдущего действия с заметкой" }
        let requestedGeneration = generation
        isSaving = true
        defer { isSaving = false }
        do {
            let body: [String: Any] = note.shared
                ? ["id": note.id, "shared": true, "institution": institution, "group": group]
                : ["id": note.id]
            try await client.send("notes/delete", body)
        } catch let error as TimoraAppError where error.status == 404 {
            // Уже удалена на другом устройстве — просто убираем.
        } catch {
            return TimoraAppError.describe(error)
        }
        guard !Task.isCancelled, generation == requestedGeneration else { return nil }
        if note.shared { groupNotes.removeAll { $0.id == note.id } } else { notes.removeAll { $0.id == note.id } }
        return nil
    }

    func reset() {
        notes = []
        groupNotes = []
        canShare = false
        groupMember = false
        context = ""
        loadedContext = nil
        loading?.cancel()
        loading = nil
        generation = UUID()
        ranges = [:]
    }

    private static func sorted(_ list: [LessonNote]) -> [LessonNote] {
        list.sorted { ($0.date, $0.start, $0.id) < ($1.date, $1.start, $1.id) }
    }
}

private struct NotesResponse: Decodable {
    let notes: [LessonNote]
    var groupNotes: [LessonNote]?
    var canShare: Bool?
    var groupMember: Bool?
}
private struct NoteResponse: Decodable { let note: LessonNote }
