import SwiftUI
import UniformTypeIdentifiers

/// Кабинет старосты: журнал по предметам (с «Сегодня» и кодом для пары), список группы,
/// заявки одногруппников и заместители, настройки. Всё то же, что в мини-аппах.
struct StarostaCabinetView: View {
    @Environment(AppStore.self) private var store
    @StateObject private var cabinet = CabinetStore()
    @State private var codeEntry: TodayClass?
    @State private var shared: SharedFile?
    @State private var lessonsEditor: GroupLessonsContext?
    @State private var groupSheetsOpen = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TimoraScreenTitle(title: "Кабинет старосты", subtitle: subtitle)
                lessonsRow
                    .padding(.top, Timora.Spacing.l)
                groupSheetsRow
                    .padding(.top, Timora.Spacing.s)
                NavigationLink {
                    TextbooksView(groupOnly: true)
                } label: {
                    UsefulRow(title: "Учебники группы", systemImage: "books.vertical")
                }
                .buttonStyle(.timoraPressable)
                .padding(.top, Timora.Spacing.s)
                tabs
                    .padding(.top, Timora.Spacing.l)
                Group {
                    switch cabinet.tab {
                    case .journal: CabinetJournalTab(openCode: { codeEntry = $0 }, share: share)
                    case .roster: CabinetRosterTab()
                    case .requests: CabinetRequestsTab()
                    case .teachers: CabinetTeachersTab()
                    case .settings: CabinetSettingsTab()
                    }
                }
                .padding(.top, Timora.Spacing.l)
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .scrollDismissesKeyboard(.interactively)
        .timoraScreenBackground()
        .navigationBarTitleDisplayMode(.inline)
        .environmentObject(cabinet)
        .task { await cabinet.load() }
        .refreshable { await cabinet.load() }
        .onChange(of: cabinet.toast) { _, message in
            guard let message, !message.isEmpty else { return }
            store.toast = message
            cabinet.toast = nil
        }
        .fullScreenCover(item: $codeEntry) { entry in
            CodeScreenView(entry: entry)
        }
        .sheet(item: $shared) { file in
            ShareSheet(items: [file.url])
        }
        .sheet(isPresented: $groupSheetsOpen) {
            GroupSheetsSheet()
                .presentationDetents([.large])
        }
        .sheet(item: $lessonsEditor) { context in
            GroupLessonsSheet(context: context)
                .presentationDetents([.large])
        }
    }

    /// Пары, которых ещё нет на сайте вуза: староста добавляет их сам, и они появляются у всей группы.
    private var lessonsRow: some View {
        Button { lessonsEditor = GroupLessonsContext(focusID: 0, focusDay: store.selectedDate) } label: {
            HStack(spacing: Timora.Spacing.m) {
                Image(systemName: "plus.square.on.square")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Timora.Color.ink)
                VStack(alignment: .leading, spacing: 2.5) {
                    Text("Пары в расписании")
                        .font(Timora.Font.headline)
                        .foregroundStyle(Timora.Color.ink)
                    Text("Добавьте пару, которой ещё нет на сайте вуза")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Timora.Color.inkTertiary)
            }
            .padding(Timora.Spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .timoraCard(radius: Timora.Radius.medium)
        }
        .buttonStyle(.plain)
    }

    /// Google Таблицы группы: появляются в «Моих таблицах» у всех, у кого не введено ФИО, горит жёлтый «!».
    private var groupSheetsRow: some View {
        Button { groupSheetsOpen = true } label: {
            HStack(spacing: Timora.Spacing.m) {
                Image(systemName: "tablecells.badge.ellipsis")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Timora.Color.ink)
                VStack(alignment: .leading, spacing: 2.5) {
                    Text("Таблицы группы")
                        .font(Timora.Font.headline)
                        .foregroundStyle(Timora.Color.ink)
                    Text("Рейтинг или ведомость: попадёт в «Мои таблицы» всем в группе")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Timora.Color.inkTertiary)
            }
            .padding(Timora.Spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .timoraCard(radius: Timora.Radius.medium)
        }
        .buttonStyle(.plain)
    }

    private var subtitle: String {
        guard let overview = cabinet.overview else { return "" }
        return "Группа \(overview.group) · \(overview.isStarosta ? "староста" : "заместитель")"
    }

    private func share(_ url: URL) { shared = SharedFile(url: url) }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(CabinetStore.Tab.allCases) { tab in
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    cabinet.tab = tab
                } label: {
                    HStack(spacing: 3.5) {
                        Text(tab.title)
                        if tab == .requests, cabinet.requestsCount > 0 {
                            Text("\(cabinet.requestsCount)")
                                .font(Timora.Font.custom(10.5, .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .frame(minWidth: 14, minHeight: 14)
                                .background(Timora.Color.critical)
                                .clipShape(Capsule())
                        }
                    }
                    .font(Timora.Font.custom(12, .semibold))
                    .foregroundStyle(cabinet.tab == tab ? Timora.Color.ink : Timora.Color.inkSecondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background(cabinet.tab == tab ? Timora.Color.surface : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(cabinet.tab == tab ? 0.08 : 0), radius: 3, y: 1)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(cabinet.tab == tab ? .isSelected : [])
            }
        }
        .padding(3.5)
        .background(Timora.Color.surfaceMuted)
        .clipShape(RoundedRectangle(cornerRadius: 12.5, style: .continuous))
    }
}

struct SharedFile: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// Системное «Поделиться» (сохранить в Файлы, отправить в Telegram и т. д.).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Общие состояния вкладок: загрузка и ошибка обзора кабинета.
private struct CabinetState<Content: View>: View {
    @EnvironmentObject private var cabinet: CabinetStore
    @ViewBuilder let content: (AttOverview) -> Content

    var body: some View {
        if let overview = cabinet.overview {
            content(overview)
        } else if let error = cabinet.error {
            TimoraErrorState(message: error) { Task { await cabinet.load() } }
        } else {
            TimoraSkeletonList(count: 4)
        }
    }
}

// MARK: - Журнал

private struct CabinetJournalTab: View {
    let openCode: (TodayClass) -> Void
    let share: (URL) -> Void

    @EnvironmentObject private var cabinet: CabinetStore

    var body: some View {
        CabinetState { overview in
            if overview.roster.isEmpty {
                TimoraEmptyState(icon: "list.bullet.clipboard", title: "Сначала загрузите список группы",
                                 message: "Журналы появятся, когда в Timora будет список группы.",
                                 actionTitle: "Загрузить список", action: { cabinet.tab = .roster })
            } else {
                VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                    if !overview.today.isEmpty {
                        TimoraSectionTitle(title: "Сегодня")
                        ForEach(overview.today) { today in todayRow(today) }
                    }
                    let tracked = overview.subjects.filter(\.tracked)
                    TimoraSectionTitle(title: "Предметы")
                        .padding(.top, overview.today.isEmpty ? 0 : Timora.Spacing.m)
                    if tracked.isEmpty {
                        TimoraEmptyState(icon: "calendar", title: "Предметов нет",
                                         message: "В расписании группы на семестр нет пар или все предметы скрыты в «Настройках».")
                    } else {
                        ForEach(tracked) { subject in
                            NavigationLink { JournalView(subject: subject, share: share).environmentObject(cabinet) } label: {
                                subjectRow(subject)
                            }
                            .buttonStyle(.plain)
                        }
                        TimoraSecondaryButton(title: "Скачать все журналы (.xlsx)", icon: "square.and.arrow.down") {
                            Task { if let url = await cabinet.export() { share(url) } }
                        }
                        .padding(.top, Timora.Spacing.s)
                        .disabled(cabinet.busy)
                    }
                }
            }
        }
    }

    private func todayRow(_ today: TodayClass) -> some View {
        HStack(spacing: Timora.Spacing.m) {
            VStack(alignment: .leading, spacing: 2.5) {
                Text("\(today.start) · \(today.discipline)")
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                Text(todayText(today))
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            Spacer(minLength: Timora.Spacing.s)
            if today.checkinMode.needsCode {
                Button("Показать код") {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    openCode(today)
                }
                .font(Timora.Font.captionStrong)
                .foregroundStyle(Timora.Color.onInk)
                .padding(.horizontal, Timora.Spacing.m)
                .frame(height: 30.5)
                .background(Timora.Color.ink)
                .clipShape(Capsule())
            } else {
                TimoraBadge(text: today.checkinMode.short.uppercased())
            }
        }
        .padding(Timora.Spacing.l)
        .timoraCard(radius: Timora.Radius.medium)
    }

    private func todayText(_ today: TodayClass) -> String {
        var text = [AttText.subjectLabel(type: today.type, subgroup: today.subgroup),
                    "отметились \(today.present) из \(today.total)"].filter { !$0.isEmpty }.joined(separator: " · ")
        if !today.open {
            text += NSKDate.stamp() < today.opens ? " · с \(AttText.time(today.opens))" : " · отметка закрыта"
        }
        return text
    }

    private func subjectRow(_ subject: AttSubject) -> some View {
        HStack(spacing: Timora.Spacing.m) {
            VStack(alignment: .leading, spacing: 2.5) {
                Text(Tr.subject(subject.discipline))
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                    .multilineTextAlignment(.leading)
                Text(subject.label)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            Spacer(minLength: Timora.Spacing.s)
            Text("\(subject.held) из \(subject.total)")
                .font(Timora.Font.captionStrong)
                .foregroundStyle(Timora.Color.inkSecondary)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Timora.Color.inkTertiary)
        }
        .padding(Timora.Spacing.l)
        .contentShape(Rectangle())
        .timoraCard(radius: Timora.Radius.medium)
    }
}

// MARK: - Список группы

private struct CabinetRosterTab: View {
    enum Source: String { case google, file, text }

    @EnvironmentObject private var cabinet: CabinetStore
    @State private var source: Source?
    @State private var link = ""
    @State private var text = ""
    @State private var importsFile = false
    @State private var removing: RosterPerson?

    var body: some View {
        CabinetState { overview in
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                if let preview = cabinet.preview {
                    previewCard(preview, hasRoster: !overview.roster.isEmpty)
                } else {
                    importer(overview)
                    if !overview.roster.isEmpty {
                        TimoraSectionTitle(title: "В списке — \(overview.roster.count)")
                            .padding(.top, Timora.Spacing.m)
                        ForEach(overview.roster) { person in row(person, overview: overview) }
                    }
                }
            }
        }
        .fileImporter(isPresented: $importsFile, allowedContentTypes: Self.fileTypes) { result in
            guard case .success(let url) = result else { return }
            Task {
                do {
                    let data = try await Task.detached(priority: .userInitiated) {
                        let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        let file = try FileHandle(forReadingFrom: url)
                        defer { try? file.close() }
                        return try file.read(upToCount: 2 * 1024 * 1024 + 1) ?? Data()
                    }.value
                    guard data.count <= 2 * 1024 * 1024 else {
                        cabinet.toast = "Файл больше 2 МБ — для списка группы это слишком много"
                        return
                    }
                    await cabinet.previewRoster(source: "file", fileName: url.lastPathComponent, data: data)
                } catch { cabinet.toast = "Файл не открылся" }
            }
        }
        .confirmationDialog("Убрать из списка?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { person in
            Button("Убрать \(person.fullName)", role: .destructive) { Task { await cabinet.remove(person) } }
        } message: { _ in
            Text("Из журналов человек пропадёт, а его отметки сохранятся.")
        }
    }

    static let fileTypes: [UTType] = [UTType(filenameExtension: "xlsx"), UTType(filenameExtension: "xls"),
                                      .commaSeparatedText].compactMap { $0 }

    private func importer(_ overview: AttOverview) -> some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            Text(overview.roster.isEmpty ? "Загрузите список группы" : "Обновить список группы")
                .font(Timora.Font.headline)
                .foregroundStyle(Timora.Color.ink)
            Text("ФИО и, если есть, подгруппа. Отметки уже внесённых студентов сохранятся.")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkSecondary)
            HStack(spacing: Timora.Spacing.s) {
                sourceButton("Google Таблица", .google)
                sourceButton("Файл Excel", .file)
                sourceButton("Текстом", .text)
            }
            if source == .google {
                TextField("https://docs.google.com/spreadsheets/d/…", text: $link)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(Timora.Spacing.m)
                    .background(Timora.Color.surfaceMuted)
                    .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
                Text("Доступ к таблице: «Все, у кого есть ссылка» — просмотр.")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                TimoraPrimaryButton(title: "Загрузить", isLoading: cabinet.busy,
                                    isDisabled: link.trimmingCharacters(in: .whitespaces).isEmpty) {
                    Task { await cabinet.previewRoster(source: "google", url: link.trimmingCharacters(in: .whitespaces)) }
                }
            } else if source == .text {
                TextEditor(text: $text)
                    .font(Timora.Font.body)
                    .frame(minHeight: 134)
                    .scrollContentBackground(.hidden)
                    .padding(Timora.Spacing.s)
                    .background(Timora.Color.surfaceMuted)
                    .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text("Иванов Иван Иванович 1\nПетрова Анна Сергеевна 2")
                                .font(Timora.Font.body)
                                .foregroundStyle(Timora.Color.inkTertiary)
                                .padding(Timora.Spacing.m + 2)
                                .allowsHitTesting(false)
                        }
                    }
                Text("По человеку в строке. Подгруппу можно указать цифрой в конце строки.")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                TimoraPrimaryButton(title: "Разобрать список", isLoading: cabinet.busy,
                                    isDisabled: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                    Task { await cabinet.previewRoster(source: "text", text: text) }
                }
            }
        }
        .padding(Timora.Spacing.l)
        .timoraCard(radius: Timora.Radius.large)
    }

    private func sourceButton(_ title: String, _ value: Source) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            if value == .file { importsFile = true } else { source = source == value ? nil : value }
        } label: {
            Text(title)
                .font(Timora.Font.custom(12, .semibold))
                .foregroundStyle(source == value ? Timora.Color.onInk : Timora.Color.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 5)
                .frame(maxWidth: .infinity)
                .frame(height: 35.5)
                .background(source == value ? Timora.Color.ink : Timora.Color.surfaceMuted)
                .clipShape(RoundedRectangle(cornerRadius: 10.5, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func previewCard(_ preview: RosterPreview, hasRoster: Bool) -> some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            Text("Нашли \(preview.rows.count) \(TimoraPlural.pick(preview.rows.count, "человека", "человека", "человек"))")
                .font(Timora.Font.headline)
                .foregroundStyle(Timora.Color.ink)
            if !preview.subgroups.isEmpty {
                Text(preview.subgroups.sorted { $0.key < $1.key }.map { "\($0.key) — \($0.value)" }.joined(separator: ", "))
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            if !preview.skipped.isEmpty {
                Text("Не похоже на ФИО, пропущено: \(preview.skipped.prefix(5).joined(separator: "; "))\(preview.skipped.count > 5 ? "…" : "")")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.warning)
            }
            if hasRoster {
                Text("Кого нет в новом списке, пропадут из журналов — их отметки сохранятся.")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            VStack(spacing: 0) {
                ForEach(preview.rows) { row in
                    HStack {
                        Text(row.fullName).font(Timora.Font.callout).foregroundStyle(Timora.Color.ink)
                        Spacer()
                        Text(row.subgroup).font(Timora.Font.caption).foregroundStyle(Timora.Color.inkTertiary)
                    }
                    .padding(.vertical, 5)
                    Divider()
                }
            }
            .padding(.top, Timora.Spacing.s)
            TimoraPrimaryButton(title: "Сохранить список", isLoading: cabinet.busy, isDisabled: preview.rows.isEmpty) {
                Task { await cabinet.saveRoster() }
            }
            .padding(.top, Timora.Spacing.s)
            TimoraSecondaryButton(title: "Отмена") { cabinet.preview = nil }
        }
        .padding(Timora.Spacing.l)
        .timoraCard(radius: Timora.Radius.large)
    }

    private func row(_ person: RosterPerson, overview: AttOverview) -> some View {
        let options = [""] + (overview.subgroups.isEmpty ? ["Подгруппа 1", "Подгруппа 2"] : overview.subgroups)
        return HStack(spacing: Timora.Spacing.m) {
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 4) {
                    Text(person.fullName)
                        .font(Timora.Font.calloutStrong)
                        .foregroundStyle(Timora.Color.ink)
                    if person.linked { VerifyBadge(badge: person.badge, size: 12) }
                }
                Text(person.linked ? "есть в Timora" : "ещё не в Timora")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
            }
            Spacer(minLength: Timora.Spacing.s)
            Menu {
                ForEach(options, id: \.self) { option in
                    Button(option.isEmpty ? "Без подгруппы" : option) {
                        Task { await cabinet.setSubgroup(person, to: option) }
                    }
                }
            } label: {
                Text(person.subgroup.isEmpty ? "Подгр." : person.subgroup.replacingOccurrences(of: "Подгруппа ", with: "П"))
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(person.subgroup.isEmpty ? Timora.Color.inkTertiary : Timora.Color.ink)
                    .padding(.horizontal, 9)
                    .frame(height: 27)
                    .background(Timora.Color.surfaceMuted)
                    .clipShape(Capsule())
            }
            Button {
                removing = person
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .frame(width: 27, height: 27)
                    .background(Timora.Color.surfaceMuted)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Убрать из списка")
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
        .timoraCard(radius: Timora.Radius.medium)
    }
}

// MARK: - Заявки и заместители

private struct CabinetRequestsTab: View {
    @EnvironmentObject private var cabinet: CabinetStore
    @Environment(AppStore.self) private var store
    @State private var confirmsReset = false
    @State private var revoking: GroupPerson?

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            if let error = cabinet.requestsError, cabinet.requests == nil {
                TimoraErrorState(message: error) { Task { await cabinet.loadRequests() } }
            } else if let data = cabinet.requests {
                if let invite = data.invite, !invite.code.isEmpty { inviteCard(invite) }
                TimoraSectionTitle(title: "Заявки")
                    .padding(.top, Timora.Spacing.s)
                if data.requests.isEmpty {
                    TimoraEmptyState(icon: "leaf", title: "Новых заявок нет",
                                     message: "Проще всего — поделиться кодом группы выше: одногруппники вступят сами, без заявок.")
                } else {
                    if data.rosterMatches > 1 {
                        TimoraPrimaryButton(title: "Подтвердить всех из списка группы (\(data.rosterMatches))") {
                            Task { await cabinet.approveRoster() }
                        }
                    }
                    ForEach(data.requests) { person in
                        personCard(person) {
                            HStack(spacing: Timora.Spacing.s) {
                                smallButton("Подтвердить", primary: true) { Task { await cabinet.decide(person, approve: true) } }
                                smallButton("Нет") { Task { await cabinet.decide(person, approve: false) } }
                            }
                        }
                    }
                }
                TimoraSectionTitle(title: "Подтверждённые")
                    .padding(.top, Timora.Spacing.m)
                if cabinet.isStarosta {
                    Text("Заместители (до двух) ведут журнал вместе с вами и подтверждают заявки.")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                }
                if data.members.isEmpty {
                    TimoraEmptyState(icon: "person.2", title: "Пока никого", message: "Подтверждённые одногруппники появятся здесь.")
                } else {
                    ForEach(data.members) { person in
                        personCard(person) {
                            HStack(spacing: Timora.Spacing.s) {
                                if cabinet.isStarosta, !person.isSelf, person.role != "starosta" {
                                    smallButton(person.role == "deputy" ? "Снять заместителя" : "Сделать заместителем") {
                                        Task { await cabinet.setDeputy(person, on: person.role != "deputy") }
                                    }
                                }
                                if !person.isSelf, person.role == "student" {
                                    smallButton("Убрать") { revoking = person }
                                }
                            }
                        }
                    }
                }
            } else {
                TimoraSkeletonList(count: 3)
            }
        }
        .disabled(cabinet.busy)
        .confirmationDialog("Сменить код группы?", isPresented: $confirmsReset, titleVisibility: .visible) {
            Button("Сменить код", role: .destructive) { Task { await cabinet.resetInvite() } }
        } message: {
            Text("Старый код перестанет работать. Уже вступившие останутся в группе.")
        }
        .confirmationDialog("Убрать из группы?", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
                            titleVisibility: .visible, presenting: revoking) { person in
            Button("Убрать \(person.fullName)", role: .destructive) { Task { await cabinet.revoke(person) } }
        } message: { _ in
            Text("Галочка подтверждения снимется, отмечаться он больше не сможет. Вернуть — только новой заявкой.")
        }
    }

    private func inviteCard(_ invite: GroupInvite) -> some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            TimoraOverline(text: "Код группы")
            Text(invite.pretty)
                .font(Timora.Font.metric)
                .monospacedDigit()
                .tracking(3)
                .foregroundStyle(Timora.Color.ink)
                .accessibilityLabel("Код группы \(invite.code)")
            Text("Одногруппник вводит код в «Профиль → Посещаемость» и подтверждается сразу — без заявки. Если загружен список группы, по коду проходят только те, кто в нём есть; остальные попадут в заявки.")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Timora.Spacing.s) {
                ShareLink(item: invite.shareText) {
                    Label("Поделиться", systemImage: "square.and.arrow.up")
                        .font(Timora.Font.headline)
                        .foregroundStyle(Timora.Color.onInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 43)
                        .background(Timora.Color.ink, in: RoundedRectangle(cornerRadius: Timora.Radius.control, style: .continuous))
                }
                Button {
                    UIPasteboard.general.string = invite.shareText
                    store.toast = "Приглашение скопировано — отправьте его в чат группы"
                } label: {
                    Label("Скопировать", systemImage: "doc.on.doc")
                        .font(Timora.Font.headline)
                        .foregroundStyle(Timora.Color.ink)
                        .frame(maxWidth: .infinity)
                        .frame(height: 43)
                        .background(Timora.Color.surfaceMuted, in: RoundedRectangle(cornerRadius: Timora.Radius.control, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, Timora.Spacing.xs)
            Button("Сменить код") { confirmsReset = true }
                .font(Timora.Font.captionStrong)
                .foregroundStyle(Timora.Color.inkSecondary)
                .frame(maxWidth: .infinity)
                .padding(.top, Timora.Spacing.xs)
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.medium)
    }

    private func personCard<Actions: View>(_ person: GroupPerson, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            HStack(spacing: 4) {
                Text(person.fullName)
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                VerifyBadge(badge: person.badge, size: 13)
            }
            // verbatim: иначе SwiftUI печатает номер с разделителем тысяч — «ID 1 043».
            Text(verbatim: "ID \(person.number)\(person.role == "student" ? "" : " · \(person.role == "starosta" ? "староста" : "заместитель")")\(person.isSelf ? " · это вы" : "")")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkTertiary)
            if person.request == "student", let inRoster = person.inRoster {
                Text(inRoster ? "✓ есть в списке группы" : "нет в списке группы")
                    .font(Timora.Font.caption)
                    .foregroundStyle(inRoster ? Timora.Color.inkTertiary : Timora.Color.warning)
            }
            if person.duplicate {
                Text("Такое ФИО уже подтверждено у другого аккаунта")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.warning)
            }
            if person.method == "code" {
                Text("вступил по коду группы")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
            }
            actions()
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.medium)
    }

    private func smallButton(_ title: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Text(title)
                .font(Timora.Font.captionStrong)
                .foregroundStyle(primary ? Timora.Color.onInk : Timora.Color.ink)
                .padding(.horizontal, Timora.Spacing.l)
                .frame(height: 32)
                .background(primary ? Timora.Color.ink : Timora.Color.surfaceMuted)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Настройки

private struct CabinetSettingsTab: View {
    @EnvironmentObject private var cabinet: CabinetStore
    @State private var editsPoints = false

    var body: some View {
        content
            .sheet(isPresented: $editsPoints) {
                if let overview = cabinet.overview {
                    GeoPointsPicker(initial: overview.points, maxPoints: overview.maxPoints, radius: overview.radius) {
                        await cabinet.savePoints($0)
                    }
                }
            }
    }

    private var content: some View {
        CabinetState { overview in
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                TimoraSectionTitle(title: "Как отмечаются студенты")
                Text("Для всех предметов; у отдельного предмета можно выбрать своё — в его журнале. Отметка открыта от 10 минут до начала пары до 20 минут после.")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                ForEach(CheckinMode.allCases) { mode in
                    option(title: mode.title, hint: mode.hint, icon: mode.systemImage, selected: overview.mode == mode.rawValue) {
                        Task { await cabinet.saveSettings(["mode": mode.rawValue]) }
                    }
                }

                if !overview.radii.isEmpty {
                    TimoraSectionTitle(title: "Радиус геолокации")
                        .padding(.top, Timora.Spacing.m)
                    Text("Для способов «По геолокации» и «Геолокация и код». Считаем от \(overview.points.isEmpty ? "корпуса, где идёт пара (по номеру аудитории)" : "ближайшего из выбранных вами мест"). У студентов сохраняется только расстояние, координаты — нет.")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                    Picker("Радиус", selection: Binding(
                        get: { overview.radius },
                        set: { value in Task { await cabinet.saveSettings(["radius": value]) } }
                    )) {
                        ForEach(overview.radii, id: \.self) { Text("\($0) м").tag($0) }
                    }
                    .pickerStyle(.segmented)

                    TimoraSectionTitle(title: "Где можно отметиться")
                        .padding(.top, Timora.Spacing.m)
                    Text("До \(overview.maxPoints) мест на карте для всех пар группы — например, ваш корпус и соседний. Проще всего — нажать «Где я сейчас», стоя в аудитории.")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                    VStack(alignment: .leading, spacing: Timora.Spacing.s) {
                        if overview.points.isEmpty {
                            Text("Сейчас — у корпуса, где идёт пара (по номеру аудитории).")
                                .font(Timora.Font.callout)
                                .foregroundStyle(Timora.Color.inkSecondary)
                        }
                        ForEach(Array(overview.points.enumerated()), id: \.offset) { index, point in
                            HStack(spacing: Timora.Spacing.m) {
                                Text("\(index + 1)")
                                    .font(Timora.Font.captionStrong)
                                    .foregroundStyle(.white)
                                    .frame(width: 25, height: 25)
                                    .background(Timora.Color.positive, in: Circle())
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(point.title).font(Timora.Font.calloutStrong).foregroundStyle(Timora.Color.ink)
                                    Text(String(format: "%.5f, %.5f", point.lat, point.lon))
                                        .font(Timora.Font.caption).foregroundStyle(Timora.Color.inkTertiary)
                                }
                            }
                        }
                        TimoraSecondaryButton(title: overview.points.isEmpty ? "Выбрать места на карте" : "Изменить на карте") {
                            editsPoints = true
                        }
                        .padding(.top, Timora.Spacing.xs)
                    }
                    .padding(Timora.Spacing.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .timoraCard(radius: Timora.Radius.medium)
                }

                TimoraSectionTitle(title: "Вид таблицы")
                    .padding(.top, Timora.Spacing.m)
                Text("Отметки не теряются: при смене вида меняются только значки.")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                ForEach(JournalScheme.allCases) { scheme in
                    option(title: overview.schemes[scheme.rawValue] ?? scheme.sample, hint: "", sample: scheme.sample,
                           selected: overview.scheme == scheme.rawValue) {
                        Task { await cabinet.saveSettings(["scheme": scheme.rawValue]) }
                    }
                }

                TimoraSectionTitle(title: "Предметы в журнале")
                    .padding(.top, Timora.Spacing.m)
                if overview.subjects.isEmpty {
                    Text("В расписании группы пока нет пар.")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                }
                ForEach(overview.subjects) { subject in
                    Toggle(isOn: Binding(
                        get: { subject.tracked },
                        set: { value in Task { await cabinet.saveSettings(["subjectId": subject.id, "tracked": value]) } }
                    )) {
                        VStack(alignment: .leading, spacing: 2.5) {
                            Text(Tr.subject(subject.discipline)).font(Timora.Font.calloutStrong).foregroundStyle(Timora.Color.ink)
                            Text(subject.label).font(Timora.Font.caption).foregroundStyle(Timora.Color.inkSecondary)
                        }
                    }
                    .tint(Timora.Color.toggleOn)
                    .padding(.horizontal, Timora.Spacing.l)
                    .padding(.vertical, Timora.Spacing.m)
                    .timoraCard(radius: Timora.Radius.medium)
                }
            }
            .disabled(cabinet.busy)
        }
    }

    private func option(title: String, hint: String, icon: String? = nil, sample: String? = nil, selected: Bool,
                        action: @escaping () -> Void) -> some View {
        Button {
            guard !selected else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            action()
        } label: {
            HStack(spacing: Timora.Spacing.m) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Timora.Color.ink)
                        .frame(width: 27)
                }
                if let sample {
                    Text(sample)
                        .font(Timora.Font.custom(13.5, .bold))
                        .foregroundStyle(Timora.Color.ink)
                        .frame(width: 50, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Timora.Font.headline).foregroundStyle(Timora.Color.ink)
                    if !hint.isEmpty {
                        Text(hint).font(Timora.Font.caption).foregroundStyle(Timora.Color.inkSecondary)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: Timora.Spacing.s)
                if selected { TimoraBadge(text: "ВЫБРАНО", style: .ink) }
            }
            .padding(Timora.Spacing.l)
            .contentShape(Rectangle())
            .timoraCard(radius: Timora.Radius.medium)
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                        .strokeBorder(Timora.Color.ink, lineWidth: 1.5)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
