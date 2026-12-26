import SwiftUI

// MARK: - Общее

/// Куда открыть редактор: новый набор или существующий, в личном пространстве или у пары.
struct DeckEditorTarget: Identifiable {
    let id = UUID()
    var scope: PracticeScope
    /// Существующий набор: сохранение обновит его, а не создаст новый.
    var deck: PracticeDeck?
    /// Набор ещё не публиковали — он лежит в черновике на устройстве.
    var fromDraft = false
    /// Материал с другого экрана (страница курса): из него можно составить карточки с помощью ИИ.
    var seedText = ""
}

extension PracticeStore {
    /// Пространство существующего набора: личное или пары текущей группы.
    func scope(of deck: PracticeDeck, owner: String, institution: String, group: String) -> PracticeScope {
        deck.personal ? .own(owner: owner) : .lesson(deck.lesson, owner: owner, institution: institution, group: group)
    }
}

/// Строка набора: название, число карточек и что пора повторить.
struct PracticeDeckRow: View {
    let deck: PracticeDeck
    var subtitle: String? = nil
    var progress: DeckProgress? = nil

    private var due: Int {
        guard let progress, deck.size > 0 else { return 0 }
        return deck.cards.map { ReviewPlan.dueCount($0, progress, now: .timoraNow) } ?? 0
    }

    private var status: String {
        if let subtitle { return subtitle }
        let count = "\(deck.size) \(TimoraPlural.pick(deck.size, "карточка", "карточки", "карточек"))"
        // Что пора повторить — уже написано на бейдже; строка считает только выученное.
        guard let progress, deck.size > 0, progress.lastStudied != nil, due == 0 else { return count }
        return "\(count) · выучено \(ReviewPlan.mastery(deck.cards ?? [], progress))%"
    }

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            Image(systemName: deck.personal ? "rectangle.on.rectangle" : "person.2")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Timora.Color.ink)
                .frame(width: Timora.Size.icon, height: Timora.Size.icon)
                .background(Timora.Color.surfaceMuted)
                .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
            VStack(alignment: .leading, spacing: 2.5) {
                Text(deck.name.isEmpty ? "Без названия" : deck.name)
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(status)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: Timora.Spacing.s)
            if subtitle == nil, due > 0 {
                TimoraBadge(text: "повторить \(due)", style: .warning)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Timora.Color.inkTertiary)
        }
        .padding(.horizontal, Timora.Spacing.l - 2)
        .padding(.vertical, Timora.Spacing.m)
        .frame(minHeight: Timora.Size.row)
        .contentShape(Rectangle())
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
    }
}

/// Карточка в списках: обе стороны и звёздочка «в избранное».
struct PracticeCardRow: View {
    let card: PracticeCard
    var isStarred: Bool? = nil
    var onStar: (() -> Void)? = nil
    var onEdit: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: Timora.Spacing.s) {
            VStack(alignment: .leading, spacing: 3) {
                Text(card.word)
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                Text(card.translation)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: Timora.Spacing.s)
            if let onStar, let isStarred {
                Button(action: onStar) {
                    Image(systemName: isStarred ? "star.fill" : "star")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isStarred ? Timora.Color.warning : Timora.Color.inkTertiary)
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isStarred ? "Убрать из избранного" : "В избранное")
            }
            if let onEdit {
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Изменить карточку")
            }
            if let onDelete {
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Timora.Color.critical)
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Удалить карточку")
            }
        }
        .padding(.leading, Timora.Spacing.l)
        .padding(.trailing, Timora.Spacing.s)
        .padding(.vertical, Timora.Spacing.m - 2)
        .timoraCard(radius: Timora.Radius.medium)
    }
}

// MARK: - «Карточки» на вкладке «Учёба»

/// Строки «Карточки» и «Подготовка к тесту» в «Полезном» вкладки «Учёба».
struct PracticeToolRows: View {
    private var practice = PracticeStore.shared

    var body: some View {
        VStack(spacing: Timora.Spacing.s + 1) {
            NavigationLink { FlashcardsHomeView() } label: {
                UsefulRow(title: "Карточки", systemImage: "rectangle.on.rectangle",
                          trailing: practice.dueTotal > 0 ? "\(practice.dueTotal)" : nil)
            }
            .buttonStyle(.timoraPressable)
            .accessibilityHint("Лента наборов и повторение карточек")

            NavigationLink { QuizPracticeView() } label: {
                UsefulRow(title: "Подготовка к тесту", systemImage: "list.clipboard")
            }
            .buttonStyle(.timoraPressable)
        }
        .task { if practice.feedState == .idle { await practice.loadFeed(force: false) } }
        .onChange(of: practice.generation) { _, _ in
            Task { if !practice.isDemo { await practice.loadFeed(force: true) } }
        }
    }
}

/// Все наборы студента: свои (в том числе личные) и наборы группы — с тем, что пора повторить.
struct FlashcardsHomeView: View {
    @EnvironmentObject private var session: TimoraSession
    @Environment(AppStore.self) private var store
    private var practice = PracticeStore.shared
    @State private var search = ""
    @State private var editor: DeckEditorTarget?
    @State private var removal: PracticeDeck?
    @State private var failure: String?

    private var owner: String { session.account?.id ?? TimoraDeviceID.current }
    private var ownScope: PracticeScope { .own(owner: owner) }

    private func scope(of deck: PracticeDeck) -> PracticeScope {
        practice.scope(of: deck, owner: owner, institution: store.currentInstitution.id, group: store.group)
    }

    private var visible: [PracticeDeck] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return practice.feed }
        return practice.feed.filter { $0.name.lowercased().contains(query) || $0.lessonName.lowercased().contains(query) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !practice.feed.isEmpty {
                        TimoraSearchField(placeholder: "Набор или пара", text: $search)
                            .padding(.top, Timora.Spacing.l)
                    }
                    content
                }
                .timoraScreenPadding()
                .padding(.bottom, Timora.Spacing.xxl)
            }
            .refreshable { await practice.loadFeed(force: true) }
            .timoraScreenBackground()
            .navigationTitle("Карточки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { editor = DeckEditorTarget(scope: ownScope) } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Новый набор")
                }
            }
            .task(id: practice.isDemo) { if practice.feedState == .idle { await practice.loadFeed(force: false) } }
            .onChange(of: practice.generation) { _, _ in
                Task { if !practice.isDemo { await practice.loadFeed(force: true) } }
            }
            .sheet(item: $editor) { target in
                DeckEditorView(target: target) { _ in }
            }
            .confirmationDialog("Удалить набор?", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
                                presenting: removal) { deck in
                Button("Удалить", systemImage: "trash", role: .destructive) { Task { await remove(deck) } }
            } message: { _ in
                Text("Набор исчезнет у всех, кто им пользуется. Прогресс повторения тоже удалится.")
            }
            .alert("Карточки", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("ОК", role: .cancel) {}
            } message: { Text(failure ?? "") }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch practice.feedState {
        case .idle, .loading:
            TimoraSkeletonList(count: 3)
                .padding(.top, Timora.Spacing.l)
        case .failed(let message):
            TimoraErrorState(message: message) { Task { await practice.loadFeed(force: true) } }
                .padding(.top, Timora.Spacing.xxl)
        default:
            if practice.feed.isEmpty {
                TimoraEmptyState(icon: "rectangle.on.rectangle", title: "Карточек пока нет",
                                 message: "Создайте набор — вручную, списком или из конспекта с помощью ИИ. Участвовать могут и одногруппники.",
                                 actionTitle: "Создать набор") { editor = DeckEditorTarget(scope: ownScope) }
                    .padding(.top, Timora.Spacing.xxl)
            } else {
                if practice.feedState == .offline(cached: true) {
                    TimoraOfflineNotice { Task { await practice.loadFeed(force: true) } }
                        .padding(.top, Timora.Spacing.m)
                }
                if practice.dueTotal > 0 { summary.padding(.top, Timora.Spacing.l) }
                if let draft = PracticeDrafts.draft(for: ownScope) { draftRow(draft).padding(.top, Timora.Spacing.l) }
                list
            }
        }
    }

    private var summary: some View {
        let size = practice.feed.reduce(0) { $0 + $1.size }
        return NavigationLink {
            if let deck = firstDue { DeckView(deck: deck, scope: scope(of: deck)) }
            else { FlashcardsHomeView() }
        } label: {
            EiosSummaryCard(caption: "Пора повторить", value: "\(practice.dueTotal)",
                            note: "из \(size) карточек · \(practice.feed.count) \(TimoraPlural.pick(practice.feed.count, "набор", "набора", "наборов"))",
                            pill: "на сегодня")
        }
        .buttonStyle(.timoraPressable)
        .disabled(firstDue == nil)
        .accessibilityHint("Откроет первый набор, где есть что повторить")
    }

    /// Первый набор, где есть карточки на сегодня.
    private var firstDue: PracticeDeck? {
        practice.feed.first { ReviewPlan.dueCount($0.cards ?? [], practice.progress(for: $0.id), now: .timoraNow) > 0 }
    }

    private func draftRow(_ draft: PracticeDraft) -> some View {
        Button {
            editor = DeckEditorTarget(scope: ownScope, deck: PracticeDeck(id: draft.id, cards: draft.cards, title: draft.title, personal: true),
                                      fromDraft: true)
        } label: {
            PracticeDeckRow(deck: PracticeDeck(id: draft.id, title: draft.title.isEmpty ? "Черновик" : draft.title, personal: true),
                            subtitle: "не опубликован · \(draft.cards.count) \(TimoraPlural.pick(draft.cards.count, "карточка", "карточки", "карточек"))")
        }
        .buttonStyle(.timoraPressable)
    }

    @ViewBuilder
    private var list: some View {
        let decks = visible
        let mine = decks.filter(\.mine)
        let others = decks.filter { !$0.mine }
        if !mine.isEmpty { section("Мои наборы", mine) }
        if !others.isEmpty { section("Наборы группы", others) }
        if decks.isEmpty {
            Text("Ничего не нашлось. Попробуйте другое слово.")
                .font(Timora.Font.callout)
                .foregroundStyle(Timora.Color.inkSecondary)
                .padding(.top, Timora.Spacing.xxl)
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ decks: [PracticeDeck]) -> some View {
        TimoraSectionTitle(title: title, trailing: "\(decks.count)")
            .padding(.top, Timora.Spacing.xxl)
            .padding(.bottom, Timora.Spacing.m)
        VStack(spacing: Timora.Spacing.m) {
            ForEach(decks) { deck in
                NavigationLink { DeckView(deck: deck, scope: scope(of: deck)) } label: {
                    PracticeDeckRow(deck: deck, progress: practice.progress(for: deck.id))
                }
                .buttonStyle(.timoraPressable)
                .contextMenu {
                    if deck.mine || deck.canDelete {
                        Button("Удалить набор", systemImage: "trash", role: .destructive) { removal = deck }
                    }
                }
            }
        }
    }

    private func remove(_ deck: PracticeDeck) async {
        do { try await practice.remove(deck.id, scope: scope(of: deck)) }
        catch { failure = TimoraAppError.describe(error) }
    }
}

// MARK: - Наборы пары

/// Карточки конкретной пары: наборы группы и свой черновик. Открывается из расписания.
struct LessonFlashcardsView: View {
    let scope: PracticeScope
    @Environment(\.dismiss) private var dismiss
    private var practice = PracticeStore.shared
    @State private var decks: [PracticeDeck] = []
    @State private var state: TimoraLoadState = .idle
    @State private var editor: DeckEditorTarget?
    @State private var removal: PracticeDeck?
    @State private var failure: String?

    private var draft: PracticeDraft? { PracticeDrafts.draft(for: scope) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch state {
                    case .idle, .loading:
                        TimoraScreenTitle(title: scope.lessonTitle, subtitle: "Наборы пары видны всей группе")
                            .padding(.top, Timora.Spacing.s)
                        TimoraSkeletonList(count: 2).padding(.top, Timora.Spacing.xl)
                    case .failed(let message):
                        TimoraErrorState(message: message) { Task { await load() } }
                            .padding(.top, Timora.Spacing.xxl)
                    default:
                        TimoraScreenTitle(title: scope.lessonTitle, subtitle: "Наборы пары видны всей группе")
                            .padding(.top, Timora.Spacing.s)
                        if let draft {
                            TimoraSectionTitle(title: "Мой черновик")
                                .padding(.top, Timora.Spacing.xl).padding(.bottom, Timora.Spacing.m)
                            Button {
                                editor = DeckEditorTarget(scope: scope, deck: PracticeDeck(id: draft.id, cards: draft.cards, title: draft.title),
                                                          fromDraft: true)
                            } label: {
                                PracticeDeckRow(deck: PracticeDeck(id: draft.id, title: draft.title.isEmpty ? "Без названия" : draft.title, lesson: scope.lesson),
                                                subtitle: "ещё не показан группе · \(draft.cards.count) \(TimoraPlural.pick(draft.cards.count, "карточка", "карточки", "карточек"))")
                            }
                            .buttonStyle(.timoraPressable)
                        }
                        TimoraSectionTitle(title: "Наборы группы", trailing: "\(decks.count)")
                            .padding(.top, Timora.Spacing.xl).padding(.bottom, Timora.Spacing.m)
                        if decks.isEmpty {
                            Text(draft == nil ? "Пока никто не добавил карточки к этой паре." : "Кроме черновика, наборов пока нет.")
                                .font(Timora.Font.callout)
                                .foregroundStyle(Timora.Color.inkSecondary)
                        }
                        VStack(spacing: Timora.Spacing.m) {
                            ForEach(decks) { deck in
                                NavigationLink { DeckView(deck: deck, scope: scope) } label: {
                                    PracticeDeckRow(deck: deck,
                                                    subtitle: deck.mine || deck.title.isEmpty ? nil : "составил одногруппник")
                                }
                                .buttonStyle(.timoraPressable)
                                .contextMenu {
                                    if deck.canDelete {
                                        Button("Удалить набор у группы", systemImage: "trash", role: .destructive) { removal = deck }
                                    }
                                }
                            }
                        }
                        TimoraSecondaryButton(title: "Новый набор", icon: "plus") { editor = DeckEditorTarget(scope: scope) }
                            .padding(.top, Timora.Spacing.l)
                    }
                }
                .timoraScreenPadding()
                .padding(.bottom, Timora.Spacing.xxl)
            }
            .refreshable { await load() }
            .timoraScreenBackground()
            .navigationTitle("Карточки пары")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Закрыть", systemImage: "xmark") { dismiss() } }
            }
            .task { await load() }
            .onChange(of: practice.generation) { _, _ in Task { await load() } }
            .sheet(item: $editor) { target in DeckEditorView(target: target) { _ in } }
            .confirmationDialog("Удалить набор у всей группы?", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
                                presenting: removal) { deck in
                Button("Удалить", systemImage: "trash", role: .destructive) {
                    Task {
                        do { try await practice.remove(deck.id, scope: scope); await load() }
                        catch { failure = TimoraAppError.describe(error) }
                    }
                }
            }
            .alert("Карточки", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("ОК", role: .cancel) {}
            } message: { Text(failure ?? "") }
        }
    }

    private func load() async {
        if decks.isEmpty { state = .loading }
        do {
            decks = try await practice.decks(in: scope)
            state = .loaded
        } catch {
            if decks.isEmpty { state = .failed(TimoraAppError.describe(error)) }
        }
    }
}

// MARK: - Экран набора

/// Набор: пять режимов занятий, прогресс и состав карточек.
struct DeckView: View {
    @State private var deck: PracticeDeck
    let scope: PracticeScope
    @Environment(\.dismiss) private var dismiss
    private var practice = PracticeStore.shared
    @State private var state: TimoraLoadState = .idle
    @State private var mode: StudyMode?
    @State private var options = StudyOptions()
    @State private var showsOptions = false
    @State private var startPending = false
    @State private var session: StudySessionTarget?
    @State private var editor: DeckEditorTarget?
    @State private var showsRemoval = false
    @State private var failure: String?

    init(deck: PracticeDeck, scope: PracticeScope) {
        _deck = State(initialValue: deck)
        self.scope = scope
    }

    private var key: String { deck.id }
    private var cards: [PracticeCard] { deck.cards ?? [] }
    private var progress: DeckProgress { practice.progress(for: key) }
    private var canEdit: Bool { deck.mine || deck.canDelete }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                switch state {
                case .idle, .loading:
                    TimoraScreenTitle(title: deck.name, subtitle: "Карточки")
                        .padding(.top, Timora.Spacing.s)
                    TimoraSkeletonList(count: 3).padding(.top, Timora.Spacing.xl)
                case .failed(let message):
                    TimoraErrorState(message: message) { Task { await load() } }
                        .padding(.top, Timora.Spacing.xxl)
                default:
                    content
                }
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .refreshable { await load(force: true) }
        .timoraScreenBackground()
        .navigationTitle(deck.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if canEdit && state != .loading && state != .idle {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Изменить набор", systemImage: "pencil") { edit() }
                        Button("Удалить набор", systemImage: "trash", role: .destructive) { showsRemoval = true }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .accessibilityLabel("Действия с набором")
                }
            }
        }
        .task(id: deck.id) { await load() }
        .sheet(isPresented: $showsOptions, onDismiss: {
            // Занятие открываем, только когда лист настроек уже закрылся — иначе система не покажет экран.
            if startPending {
                startPending = false
                start()
            }
        }) {
            StudyOptionsSheet(deck: deck, mode: mode ?? .learn, options: $options) { startPending = true }
        }
        .fullScreenCover(item: $session) { target in StudySessionView(target: target) }
        .sheet(item: $editor) { target in
            DeckEditorView(target: target) { saved in deck = saved; state = .loaded }
        }
        .confirmationDialog("Удалить набор?", isPresented: $showsRemoval, titleVisibility: .visible) {
            Button("Удалить", systemImage: "trash", role: .destructive) {
                Task {
                    do { try await practice.remove(deck.id, scope: scope); dismiss() }
                    catch { failure = TimoraAppError.describe(error) }
                }
            }
        } message: { Text("Набор исчезнет у всех, кто им пользуется. Прогресс повторения тоже удалится.") }
        .alert("Карточки", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("ОК", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }

    @ViewBuilder
    private var content: some View {
        let size = cards.count
        TimoraScreenTitle(title: deck.name,
                          subtitle: "\(size) \(TimoraPlural.pick(size, "карточка", "карточки", "карточек"))" +
                                     (deck.personal ? " · только у вас" : (deck.lessonName.isEmpty ? "" : " · \(deck.lessonName)")))
            .padding(.top, Timora.Spacing.s)

        VStack(spacing: Timora.Spacing.m) {
            StudyModeCard(mode: .learn, prominent: true) { begin(.learn) }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: Timora.Spacing.m), GridItem(.flexible(), spacing: Timora.Spacing.m)],
                      spacing: Timora.Spacing.m) {
                ForEach([StudyMode.flashcards, .match, .test, .write]) { item in
                    StudyModeCard(mode: item, isDisabled: item == .match && size < 2) { begin(item) }
                }
            }
        }
        .padding(.top, Timora.Spacing.xl)

        DeckStatsView(cards: cards, progress: progress)
            .padding(.top, Timora.Spacing.l)

        TimoraSectionTitle(title: "Карточки", trailing: progress.starred.isEmpty ? nil : "избранное: \(starredCount)")
            .padding(.top, Timora.Spacing.xxl)
            .padding(.bottom, Timora.Spacing.m)
        VStack(spacing: Timora.Spacing.s) {
            ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                PracticeCardRow(card: card, isStarred: progress.starred.contains(card.studyKey), onStar: {
                    practice.change(key) { progress in
                        if progress.starred.contains(card.studyKey) { progress.starred.remove(card.studyKey) }
                        else { progress.starred.insert(card.studyKey) }
                    }
                })
            }
        }
    }

    private var starredCount: Int { cards.filter { progress.starred.contains($0.studyKey) }.count }

    private func load(force: Bool = false) async {
        guard force || deck.cards == nil else {
            state = .loaded
            return
        }
        if deck.cards == nil { state = .loading }
        do {
            var full = try await practice.deck(deck.id, scope: scope)
            full.mine = deck.mine
            full.personal = deck.personal
            full.lessonName = deck.lessonName
            full.canDelete = deck.canDelete || full.canDelete
            deck = full
            state = .loaded
        } catch {
            if deck.cards == nil { state = .failed(TimoraAppError.describe(error)) }
        }
    }

    private func begin(_ next: StudyMode) {
        mode = next
        showsOptions = true
    }

    private func start() {
        let cards = StudyEngine.cards(cards, options: options, progress: progress)
        guard !cards.isEmpty, let mode else { return }
        session = StudySessionTarget(deck: deck, cards: cards, key: key, mode: mode, options: options)
    }

    private func edit() {
        editor = DeckEditorTarget(scope: scope, deck: deck)
    }
}

/// Карточка режима на экране набора.
struct StudyModeCard: View {
    let mode: StudyMode
    var prominent = false
    var isDisabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: Timora.Spacing.xs) {
                Image(systemName: mode.symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .frame(height: 22)
                Text(mode.title)
                    .font(Timora.Font.cardTitle)
                Text(isDisabled ? "Нужно хотя бы две карточки" : mode.subtitle)
                    .font(Timora.Font.caption)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(height: 32, alignment: .top)
            }
            .foregroundStyle(prominent ? Timora.Color.onInk : Timora.Color.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Timora.Spacing.l)
            .frame(height: 126, alignment: .top)
            .background(prominent ? Timora.Color.ink : Timora.Color.surface,
                        in: RoundedRectangle(cornerRadius: Timora.Radius.card, style: .continuous))
            .overlay {
                if prominent {
                    RoundedRectangle(cornerRadius: Timora.Radius.card, style: .continuous)
                        .strokeBorder(Timora.Color.onInk.opacity(0.12), lineWidth: 1)
                }
            }
        }
        .buttonStyle(.timoraPressable)
        .disabled(isDisabled)
        .accessibilityHint(mode.subtitle)
    }
}

/// Показатели набора: сколько выучено, что пора повторить и сколько было занятий.
struct DeckStatsView: View {
    let cards: [PracticeCard]
    let progress: DeckProgress

    private var due: Int { ReviewPlan.dueCount(cards, progress, now: .timoraNow) }

    private var tiles: [(value: String, caption: String, symbol: String)] {
        var list = [("\(ReviewPlan.mastery(cards, progress))%", "выучено", "checkmark.circle"),
                    ("\(due)", "повторить", "arrow.clockwise")]
        if let last = progress.lastStudied {
            list.append((EiosFormat.day(Int(last.timeIntervalSince1970)), "занимались", "calendar"))
        } else {
            list.append(("\(progress.sessions)", "занятий", "graduationcap"))
        }
        return list
    }

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            ForEach(Array(tiles.enumerated()), id: \.offset) { _, tile in
                VStack(alignment: .leading, spacing: Timora.Spacing.xs) {
                    Image(systemName: tile.symbol)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Timora.Color.inkSecondary)
                    Text(tile.value)
                        .font(Timora.Font.custom(20, .bold))
                        .monospacedDigit()
                        .foregroundStyle(Timora.Color.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(tile.caption)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Timora.Spacing.m + 2)
                .timoraCard(radius: Timora.Radius.medium)
            }
        }
    }
}
