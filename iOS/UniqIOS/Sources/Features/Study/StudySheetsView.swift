import SwiftUI

/// Свои Google-таблицы в «Учёбе» (22.10.2026) — то же, что в мини-аппе (miniapp/sheets.js), через /api/app/sheets/*.
///
/// Студент добавляет ссылку на таблицу и подпись (предмет). Сервер скачивает лист у Google и отдаёт всю таблицу:
/// заголовки, строки и номера строк с ФИО студента. Здесь — таблица с закреплённой строкой заголовков и выделенной
/// своей строкой, и режим «Моя строка»: каждая колонка своей строки с подписью из заголовка.
struct StudySheet: Codable, Identifiable, Equatable {
    let id: String
    var title: String
    var match: String
    /// Таблицу группы добавил староста (11.11). Старый сервер этих полей не присылает.
    var shared: Bool? = nil
    /// Пока студент не ввёл своё ФИО для этой таблицы, строку не найти: в списке горит жёлтый «!».
    var needsName: Bool? = nil

    var isShared: Bool { shared == true }
    var needsAttention: Bool { isShared && needsName == true }
}

/// Лист таблицы (вкладка Google Таблиц). Старый сервер листов не присылает — тогда переключателя нет.
struct StudySheetTab: Decodable, Equatable, Identifiable, Sendable {
    let gid: String
    let name: String
    let current: Bool
    var id: String { gid }
}

/// Какой лист (вкладку) таблицы человек открывал последним. Таблиц может быть несколько, и у каждой — свои листы
/// (семестры, группы): без запоминания каждый раз открывался бы лист из ссылки.
enum StudySheetGidMemory {
    static func key(_ sheetID: String) -> String { "studySheet.gid.\(sheetID)" }

    static func load(_ sheetID: String, defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: key(sheetID)) ?? ""
    }

    static func save(_ gid: String, sheetID: String, defaults: UserDefaults = .standard) {
        if gid.isEmpty { defaults.removeObject(forKey: key(sheetID)) } else { defaults.set(gid, forKey: key(sheetID)) }
    }

    static func shouldReset(after error: Error) -> Bool {
        guard let error = error as? TimoraAppError else { return false }
        return error.status == 400 && error.message == "Такого листа нет в таблице."
    }
}

extension StudySheetData {
    /// Номера своих строк, которые действительно есть в таблице: сервер мог прислать номер за пределами ответа.
    var validMine: [Int] { mine.filter { rows.indices.contains($0) } }
}

struct StudySheetData: Decodable, Equatable, Sendable {
    let id: String
    let title: String
    let preamble: [String]
    let header: [String]
    let rows: [[String]]
    let mine: [Int]
    let matchedBy: String
    let truncated: Bool
    let fetchedAt: Double
    let tabs: [StudySheetTab]?
    let gid: String?
}

struct StudySheetTableLayout: Sendable {
    let widths: [CGFloat]
    let rows: [Int]
    let mine: Set<Int>

    init(data: StudySheetData) {
        let columns = max(data.header.count, data.rows.lazy.map(\.count).max() ?? 0)
        var widest = Array(repeating: 0, count: columns)
        func measure(_ row: [String]) {
            for (column, cell) in row.enumerated() where widest[column] < 29 {
                widest[column] = max(widest[column], cell.prefix(29).count)
            }
        }
        measure(data.header)
        var nonempty: [Int] = []
        for (index, row) in data.rows.enumerated() {
            guard row.contains(where: { !$0.isEmpty }) else { continue }
            nonempty.append(index)
            if index < 200 { measure(row) }
        }
        widths = widest.map { min(220, max(58, CGFloat($0) * 7.2 + 18)) }
        rows = nonempty
        mine = Set(data.validMine)
    }

    var scrollTarget: Int? { rows.first(where: mine.contains) }
}

struct StudySheetsScope: Equatable {
    let owner: String
    let institution: String
    let group: String

    var cacheKey: String { "studySheets.v1." + [owner, institution, group].map {
        Data($0.utf8).base64EncodedString()
    }.joined(separator: ".") }
}

@MainActor
@Observable
final class StudySheetsStore {
    static let shared = StudySheetsStore()

    private(set) var sheets: [StudySheet] = []
    private(set) var loaded = false
    private(set) var loadError: String?
    @ObservationIgnored private let client = TimoraAppClient.shared
    private(set) var selectedScope = StudySheetsScope(owner: "", institution: "", group: "")
    @ObservationIgnored private var revision = UUID()

    var needsAttentionCount: Int { sheets.filter(\.needsAttention).count }

    func configure(_ next: StudySheetsScope) {
        guard next != selectedScope else { return }
        selectedScope = next
        revision = UUID()
        let saved = UserDefaults.standard.data(forKey: next.cacheKey)
        sheets = saved.flatMap { try? JSONDecoder().decode([StudySheet].self, from: $0) } ?? []
        loaded = false
        loadError = nil
    }

    private func remember() {
        revision = UUID()
        if let data = try? JSONEncoder().encode(sheets) {
            UserDefaults.standard.set(data, forKey: selectedScope.cacheKey)
        }
    }

    private var scope: [String: Any] { ["institution": selectedScope.institution, "group": selectedScope.group] }
    private func body(_ values: [String: Any]) -> [String: Any] { values.merging(scope) { current, _ in current } }

    /// Таблицы, которым нужно ФИО, — первыми: так «!» виден сразу.
    private func ordered(_ items: [StudySheet]) -> [StudySheet] {
        items.filter(\.needsAttention) + items.filter { !$0.needsAttention }
    }

    private struct ListResponse: Decodable { let sheets: [StudySheet] }
    private struct AddResponse: Decodable { let sheet: StudySheet }

    func load(force: Bool = false) async {
        if loaded && !force { return }
        let request = UUID()
        revision = request
        do {
            let response: ListResponse = try await client.post("sheets/list", scope)
            guard revision == request, !Task.isCancelled else { return }
            sheets = ordered(response.sheets)
            loaded = true
            loadError = nil
            remember()
        } catch {
            guard revision == request, !Task.isCancelled else { return }
            loadError = TimoraAppError.describe(error)
        }
    }

    func add(url: String, title: String, match: String) async throws -> StudySheet {
        let requestedScope = selectedScope
        let response: AddResponse = try await client.post("sheets/add", ["url": url, "title": title, "match": match])
        if selectedScope == requestedScope {
            sheets = ordered(sheets.filter { $0.id != response.sheet.id } + [response.sheet])
            remember()
        }
        return response.sheet
    }

    func update(_ sheet: StudySheet, title: String, match: String) async throws {
        let requestedScope = selectedScope
        try await client.send("sheets/update", body(["id": sheet.id, "title": title, "match": match]))
        if selectedScope == requestedScope, let index = sheets.firstIndex(where: { $0.id == sheet.id }) {
            if !sheets[index].isShared { sheets[index].title = title.isEmpty ? "Таблица" : title }
            sheets[index].match = match
            if sheets[index].isShared { sheets[index].needsName = match.isEmpty }
            sheets = ordered(sheets)
            remember()
        }
    }

    func remove(_ sheet: StudySheet) async throws {
        let requestedScope = selectedScope
        try await client.send("sheets/remove", body(["id": sheet.id]))
        if selectedScope == requestedScope {
            sheets.removeAll { $0.id == sheet.id }
            remember()
        }
    }

    /// gid — лист таблицы; пусто — лист из ссылки.
    func view(_ id: String, force: Bool, gid: String = "") async throws -> StudySheetData {
        try await client.post("sheets/view", body(["id": id, "force": force, "gid": gid]), timeout: 30)
    }

    // MARK: Таблицы группы (староста и заместитель)

    struct GroupSheet: Decodable, Identifiable, Equatable {
        let id: String
        let title: String
    }
    private struct GroupListResponse: Decodable { let items: [GroupSheet] }

    func groupSheets() async throws -> [GroupSheet] {
        let response: GroupListResponse = try await client.post("sheets/group/list", scope)
        return response.items
    }

    func addGroupSheet(url: String, title: String) async throws {
        try await client.send("sheets/group/add", body(["url": url, "title": title]))
        await load(force: true)
    }

    func removeGroupSheet(_ id: String) async throws {
        try await client.send("sheets/group/remove", body(["id": id]))
        await load(force: true)
    }
}

/// Раздел «Мои таблицы» на экране «Учёба»: пока таблиц нет — спокойное пустое состояние с кнопкой «Подключить таблицу»;
/// когда есть — компактный список с переходом на отдельный экран «Все таблицы».
struct StudySheetsSection: View {
    @Environment(AppStore.self) private var appStore
    @State private var store = StudySheetsStore.shared
    @State private var adding = false

    @EnvironmentObject private var session: TimoraSession

    private var scope: StudySheetsScope {
        StudySheetsScope(owner: session.account?.id ?? TimoraDeviceID.current,
                         institution: appStore.currentInstitution.id, group: appStore.group)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            if store.selectedScope != scope || store.sheets.isEmpty {
                TimoraSectionTitle(title: "Мои таблицы")
                if store.selectedScope == scope, let error = store.loadError {
                    StudySheetsLoadNotice(error: error) { await store.load(force: true) }
                } else if store.selectedScope == scope && store.loaded {
                    emptyState
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding()
                }
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text("Мои таблицы").font(Timora.Font.section).foregroundStyle(Timora.Color.ink)
                    if store.needsAttentionCount > 0 {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Timora.Color.warning)
                            .accessibilityLabel("Есть таблицы, где нужно ввести ФИО")
                    }
                    Spacer()
                    NavigationLink { StudySheetsScreen() } label: {
                        HStack(spacing: 4) {
                            Text(store.sheets.count > 2 ? "Все · \(store.sheets.count)" : "Открыть")
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                        }
                        .font(Timora.Font.captionStrong)
                        .foregroundStyle(Timora.Color.inkSecondary)
                    }
                    .buttonStyle(.plain)
                }
                VStack(spacing: Timora.Spacing.s + 1) {
                    ForEach(store.sheets.prefix(2)) { sheet in
                        NavigationLink { StudySheetView(sheet: sheet) } label: { StudySheetRow(sheet: sheet) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
        .task(id: scope) {
            store.configure(scope)
            await store.load(force: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NetworkWatcher.changed)) { _ in
            guard store.selectedScope == scope else { return }
            Task { await store.load(force: true) }
        }
        .sheet(isPresented: $adding) { StudySheetForm(sheet: nil) }
    }

    private var emptyState: some View {
        VStack(spacing: Timora.Spacing.m) {
            Image(systemName: "tablecells.badge.ellipsis")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Timora.Color.inkSecondary)
            Text("Ведомость, рейтинг или график отработок из Google Таблиц: вся таблица, а ваша строка выделена.")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button { adding = true } label: {
                Label("Подключить таблицу", systemImage: "plus")
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.onInk)
                    .padding(.horizontal, Timora.Spacing.xl)
                    .frame(height: 40)
                    .background(Timora.Color.ink, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(Timora.Spacing.l)
        .timoraCard(radius: Timora.Radius.medium)
    }
}

private struct StudySheetsLoadNotice: View {
    let error: String
    let retry: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            Text(error).font(Timora.Font.caption).foregroundStyle(Timora.Color.inkSecondary)
            Button("Повторить") { Task { await retry() } }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Timora.Spacing.l)
        .timoraCard(radius: Timora.Radius.medium)
    }
}

/// Строка подключённой таблицы.
struct StudySheetRow: View {
    let sheet: StudySheet

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            Image(systemName: "tablecells")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Timora.Color.ink)
                .frame(width: 30, height: 30)
                .background(Timora.Color.surfaceMuted, in: RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(sheet.title)
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(1)
                Text(rowSubtitle)
                    .font(Timora.Font.caption)
                    .foregroundStyle(sheet.needsAttention ? Timora.Color.warning : Timora.Color.inkSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: Timora.Spacing.s)
            if sheet.needsAttention {
                // Жёлтый «!»: староста добавил таблицу, а своё ФИО студент ещё не ввёл.
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Timora.Color.warning)
                    .accessibilityLabel("Нужно ввести ФИО")
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Timora.Color.inkTertiary)
        }
        .padding(.horizontal, Timora.Spacing.l)
        .frame(minHeight: 52)
        .timoraCard(radius: Timora.Radius.medium)
        .overlay(
            RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                .stroke(Timora.Color.warning.opacity(sheet.needsAttention ? 0.7 : 0), lineWidth: 1.5)
        )
        .accessibilityElement(children: .combine)
    }

    private var rowSubtitle: String {
        if sheet.needsAttention { return "От старосты · введите своё ФИО" }
        if sheet.isShared { return sheet.match.isEmpty ? "От старосты" : "От старосты · ищем: \(sheet.match)" }
        return sheet.match.isEmpty ? "Ищем по ФИО из профиля" : "Ищем: \(sheet.match)"
    }
}

/// Отдельный экран со всеми таблицами и кнопкой «Добавить».
struct StudySheetsScreen: View {
    @Environment(AppStore.self) private var appStore
    @State private var store = StudySheetsStore.shared
    @State private var adding = false

    @EnvironmentObject private var session: TimoraSession

    private var scope: StudySheetsScope {
        StudySheetsScope(owner: session.account?.id ?? TimoraDeviceID.current,
                         institution: appStore.currentInstitution.id, group: appStore.group)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: Timora.Spacing.s + 1) {
                if store.selectedScope == scope, let error = store.loadError {
                    StudySheetsLoadNotice(error: error) { await store.load(force: true) }
                }
                ForEach(store.selectedScope == scope ? store.sheets : []) { sheet in
                    NavigationLink { StudySheetView(sheet: sheet) } label: { StudySheetRow(sheet: sheet) }
                        .buttonStyle(.plain)
                }
                Button { adding = true } label: {
                    Label("Подключить таблицу", systemImage: "plus")
                        .font(Timora.Font.calloutStrong)
                        .foregroundStyle(Timora.Color.ink)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .timoraCard(radius: Timora.Radius.medium)
                }
                .buttonStyle(.plain)
                .padding(.top, Timora.Spacing.s)
            }
            .timoraScreenPadding()
            .padding(.top, Timora.Spacing.s)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .timoraScreenBackground()
        .navigationTitle("Мои таблицы")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scope) {
            store.configure(scope)
            await store.load(force: true)
        }
        .refreshable { if store.selectedScope == scope { await store.load(force: true) } }
        .sheet(isPresented: $adding) { StudySheetForm(sheet: nil) }
    }
}

/// Добавление и правка таблицы.
struct StudySheetForm: View {
    let sheet: StudySheet?
    var onRemoved: (() -> Void)? = nil
    @State private var url = ""
    @State private var title = ""
    @State private var match = ""
    @State private var saving = false
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss
    private var store: StudySheetsStore { .shared }

    var body: some View {
        NavigationStack {
            Form {
                if sheet == nil {
                    Section {
                        TextField("https://docs.google.com/spreadsheets/d/…", text: $url)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    } header: { Text("Ссылка на Google Таблицу") } footer: {
                        Text("Откройте нужный лист и скопируйте адрес. Доступ — «Всем, у кого есть ссылка» (просмотр) или «Опубликовать в интернете».")
                    }
                }
                if sheet?.isShared != true {
                    Section("Предмет или подпись") { TextField("Например: Физика — лабораторные", text: $title) }
                }
                Section {
                    TextField(sheet?.isShared == true ? "Как вы записаны в таблице: «Иванов Иван»" : "Если записано не как в профиле: «Иванов И.»", text: $match)
                } header: {
                    Text(sheet?.isShared == true ? "Ваше ФИО в таблице" : "ФИО в таблице (необязательно)")
                } footer: {
                    Text(sheet?.isShared == true
                         ? "Таблицу добавил староста. Укажите ФИО, как оно записано в ней, — Timora выделит вашу строку. Это видно только вам."
                         : "🔒 Ссылку видите только вы. Таблицу Timora не сохраняет — только показывает.")
                }
                if !error.isEmpty {
                    Section { Text(error).foregroundStyle(Timora.Color.critical) }
                }
                if let sheet {
                    Section {
                        Button(sheet.isShared ? "Скрыть у меня" : "Убрать таблицу", role: .destructive) {
                            Task {
                                do { try await store.remove(sheet); dismiss(); onRemoved?() }
                                catch { self.error = TimoraAppError.describe(error) }
                            }
                        }
                    }
                }
            }
            .navigationTitle(sheet == nil ? "Добавить таблицу" : "Таблица")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Сохраняем…" : "Сохранить") { save() }
                        .disabled(saving || (sheet == nil && url.trimmingCharacters(in: .whitespaces).isEmpty)
                                  || (sheet?.isShared == true && match.trimmingCharacters(in: .whitespaces).isEmpty))
                }
            }
            .onAppear {
                title = sheet?.title ?? ""
                match = sheet?.match ?? ""
                // У новой таблицы группы ФИО подсказываем из профиля — остаётся проверить и сохранить.
            }
        }
    }

    private func save() {
        saving = true
        error = ""
        Task {
            defer { saving = false }
            do {
                let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanMatch = match.trimmingCharacters(in: .whitespacesAndNewlines)
                if let sheet {
                    try await store.update(sheet, title: cleanTitle, match: cleanMatch)
                } else {
                    _ = try await store.add(url: url.trimmingCharacters(in: .whitespacesAndNewlines),
                                            title: cleanTitle, match: cleanMatch)
                }
                dismiss()
            } catch {
                self.error = TimoraAppError.describe(error)
            }
        }
    }
}

/// Просмотр таблицы.
struct StudySheetView: View {
    let sheet: StudySheet
    @State private var sheetsStore = StudySheetsStore.shared
    @State private var data: StudySheetData?
    @State private var tableLayout: StudySheetTableLayout?
    @State private var error = ""
    @State private var loading = false
    @State private var showMine = false
    @State private var editing = false
    @State private var gid: String
    /// Номер последнего запроса: ответ на прежний (после быстрого переключения листов) не должен затирать новый.
    @State private var requestID = 0
    @State private var tabError = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(AppStore.self) private var appStore
    @EnvironmentObject private var session: TimoraSession

    private var scope: StudySheetsScope {
        StudySheetsScope(owner: session.account?.id ?? TimoraDeviceID.current,
                         institution: appStore.currentInstitution.id, group: appStore.group)
    }

    init(sheet: StudySheet) {
        self.sheet = sheet
        _gid = State(initialValue: StudySheetGidMemory.load(sheet.id))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            if currentSheet.needsAttention {
                Button { editing = true } label: {
                    HStack(spacing: Timora.Spacing.s) {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Timora.Color.warning)
                        Text("Введите своё ФИО, как в таблице, и мы выделим вашу строку")
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.ink)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Timora.Color.inkTertiary)
                    }
                    .padding(Timora.Spacing.m)
                    .background(Timora.Color.warning.opacity(0.14), in: RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            if let data {
                if let tabs = data.tabs, tabs.count > 1 { tabsBar(tabs) }
                if !tabError.isEmpty {
                    Text(tabError).font(Timora.Font.caption).foregroundStyle(Timora.Color.critical)
                }
                Text(note(data)).font(Timora.Font.caption).foregroundStyle(Timora.Color.inkSecondary)
                if !data.validMine.isEmpty {
                    Picker("", selection: $showMine) {
                        Text("Вся таблица").tag(false)
                        Text("Моя строка").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
                ForEach(data.preamble, id: \.self) { line in
                    Text(line).font(Timora.Font.caption).foregroundStyle(Timora.Color.inkSecondary)
                }
                if showMine && !data.validMine.isEmpty {
                    ScrollView {
                        VStack(spacing: Timora.Spacing.m) {
                            ForEach(data.validMine, id: \.self) { index in mineCard(data, row: data.rows[index]) }
                        }
                    }
                } else if let tableLayout {
                    SheetTable(data: data, layout: tableLayout)
                }
            } else if !error.isEmpty {
                TimoraEmptyState(icon: "tablecells", title: "Таблица не открылась", message: error)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, Timora.Spacing.screen)
        .padding(.top, Timora.Spacing.s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .timoraScreenBackground()
        .overlay(alignment: .top) {
            // Лист меняется, а прежний ещё на экране: тонкая полоска вместо «зависшей» таблицы.
            if loading, data != nil { ProgressView().controlSize(.small).padding(.top, Timora.Spacing.xs) }
        }
        .navigationTitle(currentTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { Task { await load(force: true) } } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(loading)
                Button { editing = true } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .task { await load(force: false) }
        .onChange(of: scope) {
            requestID += 1
            data = nil
            tableLayout = nil
            editing = false
            dismiss()
        }
        .sheet(isPresented: $editing, onDismiss: { Task { await load(force: false) } }) {
            StudySheetForm(sheet: currentSheet, onRemoved: { dismiss() })
        }
    }

    private var currentSheet: StudySheet {
        sheetsStore.sheets.first { $0.id == sheet.id } ?? sheet
    }

    private var currentTitle: String { currentSheet.title }

    private func note(_ data: StudySheetData) -> String {
        let time = Date(timeIntervalSince1970: data.fetchedAt).formatted(date: .omitted, time: .shortened)
        let mine = data.validMine
        if mine.isEmpty {
            return "«\(data.matchedBy.isEmpty ? "ФИО" : data.matchedBy)» в таблице не нашли — укажите ФИО, как в таблице · \(time)"
        }
        return "\(data.matchedBy): \(mine.count == 1 ? "строка выделена" : "строк: \(mine.count)") · \(time)"
    }

    /// Листы таблицы: переключение без новой ссылки. Лист — тот, что выбран, или лист из ссылки.
    private func tabsBar(_ tabs: [StudySheetTab]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Timora.Spacing.s) {
                ForEach(tabs) { tab in
                    // Выбранный лист подсвечивается сразу, не дожидаясь ответа сервера.
                    let isChosen = gid.isEmpty ? tab.current : tab.gid == gid
                    Button {
                        guard !isChosen else { return }
                        UISelectionFeedbackGenerator().selectionChanged()
                        let previous = gid
                        gid = tab.gid
                        Task { await load(force: false, fallbackGid: previous) }
                    } label: {
                        Text(tab.name)
                            .font(Timora.Font.calloutStrong)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .foregroundStyle(isChosen ? Timora.Color.surface : Timora.Color.ink)
                            .background(Capsule().fill(isChosen ? Timora.Color.ink : Timora.Color.surface))
                            .overlay(Capsule().stroke(Timora.Color.border))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                }
            }
        }
    }

    /// `fallbackGid` — лист, на котором человек был до переключения: если новый не открылся, возвращаемся на него.
    private func load(force: Bool, fallbackGid: String? = nil) async {
        let requestedScope = scope
        guard sheetsStore.selectedScope == requestedScope, !Task.isCancelled else { return }
        requestID += 1
        let mine = requestID
        loading = true
        defer { if mine == requestID { loading = false } }
        do {
            let fresh = try await StudySheetsStore.shared.view(sheet.id, force: force, gid: gid)
            guard mine == requestID, scope == requestedScope, !Task.isCancelled else { return }
            let layout = await Task.detached(priority: .userInitiated) {
                StudySheetTableLayout(data: fresh)
            }.value
            guard mine == requestID, scope == requestedScope, !Task.isCancelled else { return }
            data = fresh
            tableLayout = layout
            if let current = fresh.gid { gid = current }
            StudySheetGidMemory.save(gid, sheetID: sheet.id)
            error = ""
            tabError = ""
            if fresh.validMine.isEmpty { showMine = false }
        } catch {
            guard mine == requestID, scope == requestedScope, !Task.isCancelled else { return }
            if let fallbackGid {
                // Лист не открылся: остаёмся на прежнем и говорим об этом, а не молча показываем не тот.
                gid = fallbackGid
                tabError = "Лист не открылся: \(TimoraAppError.describe(error))"
            } else if data == nil {
                if !gid.isEmpty, StudySheetGidMemory.shouldReset(after: error) {
                    // The server confirmed the saved tab no longer exists.
                    gid = ""
                    StudySheetGidMemory.save("", sheetID: sheet.id)
                    await load(force: force)
                    return
                }
                self.error = TimoraAppError.describe(error)
            } else {
                tabError = TimoraAppError.describe(error)
            }
        }
    }

    private func mineCard(_ data: StudySheetData, row: [String]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(row.enumerated()), id: \.offset) { column, value in
                let label = column < data.header.count ? data.header[column] : ""
                if !(value.isEmpty && label.isEmpty) {
                    HStack(alignment: .top, spacing: Timora.Spacing.m) {
                        Text(label.isEmpty ? "Колонка \(column + 1)" : label)
                            .font(Timora.Font.callout).foregroundStyle(Timora.Color.inkSecondary)
                        Spacer(minLength: Timora.Spacing.m)
                        Text(value.isEmpty ? "—" : value)
                            .font(Timora.Font.calloutStrong).foregroundStyle(Timora.Color.ink)
                            .multilineTextAlignment(.trailing)
                    }
                    .padding(.vertical, 8)
                    if column < row.count - 1 { Divider() }
                }
            }
        }
        .padding(Timora.Spacing.l)
        .background(RoundedRectangle(cornerRadius: Timora.Radius.large, style: .continuous).fill(Timora.Color.surface))
    }
}

/// Таблица: строка заголовков закреплена сверху, номер строки — слева, своя строка выделена.
private struct SheetTable: View {
    let data: StudySheetData
    let layout: StudySheetTableLayout

    private struct ScrollTarget: Equatable {
        let tab: String?
        let row: Int?
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        Section {
                            ForEach(layout.rows, id: \.self) { index in
                                line(number: "\(index + 1)", cells: data.rows[index], widths: layout.widths,
                                     bold: layout.mine.contains(index))
                                    .background(layout.mine.contains(index) ? Timora.Color.positive.opacity(0.16) : Color.clear)
                                    .id(index)
                            }
                        } header: {
                            line(number: "#", cells: data.header, widths: layout.widths, bold: true)
                                .background(Timora.Color.surfaceMuted)
                        }
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Timora.Color.surface))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Timora.Color.border))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .task(id: ScrollTarget(tab: data.gid, row: layout.scrollTarget)) {
                await Task.yield()
                guard !Task.isCancelled else { return }
                if let row = layout.scrollTarget { proxy.scrollTo(row, anchor: .center) }
            }
        }
    }

    private func line(number: String, cells: [String], widths: [CGFloat], bold: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text(number)
                .font(Timora.Font.caption).foregroundStyle(Timora.Color.inkTertiary)
                .frame(width: 34, alignment: .trailing)
                .padding(.vertical, 7)
            ForEach(Array(widths.enumerated()), id: \.offset) { column, width in
                Text(column < cells.count ? cells[column] : "")
                    .font(bold ? Timora.Font.captionStrong : Timora.Font.caption)
                    .foregroundStyle(Timora.Color.ink)
                    .frame(width: width, alignment: .leading)
                    .padding(.horizontal, 8).padding(.vertical, 7)
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Timora.Color.border).frame(height: 0.5) }
    }
}
