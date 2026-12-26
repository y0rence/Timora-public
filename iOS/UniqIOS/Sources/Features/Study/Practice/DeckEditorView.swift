import SwiftUI
import UniformTypeIdentifiers

// MARK: - Редактор набора

/// Набор карточек: добавить вручную, списком, изменить или удалить карточку, составить с помощью ИИ.
struct DeckEditorView: View {
    let target: DeckEditorTarget
    /// Возвращает сохранённый набор — экран набора показывает его сразу, без нового запроса.
    let onSaved: (PracticeDeck) -> Void
    @Environment(\.dismiss) private var dismiss
    private var practice = PracticeStore.shared
    @State private var title = ""
    @State private var cards: [PracticeCard] = []
    @State private var deckID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    @State private var word = ""
    @State private var translation = ""
    @State private var loaded = false
    @State private var saving = false
    @State private var failure: String?
    @State private var notice = ""
    @State private var editing: CardEditTarget?
    @State private var showsBulk = false
    @State private var showsAI = false
    @State private var showsRemove = false
    @State private var asksLeave = false
    @State private var baseline = ""

    private var isPersonal: Bool { target.scope.personal }
    /// Набор уже на сервере: черновик тут ни при чём, несохранённые изменения не теряем молча.
    private var isPublished: Bool { target.deck != nil && !target.fromDraft }

    private var isChanged: Bool { baseline != snapshot }

    private var canSave: Bool {
        !cards.isEmpty && !saving && (!isPersonal || !title.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    private var saveTitle: String {
        isPersonal ? (isPublished ? "Сохранить изменения" : "Создать набор")
            : (isPublished ? "Сохранить для группы" : "Показать группе")
    }

    private var snapshot: String { title + "\u{1F}" + cards.map { $0.word + "\u{1F}" + $0.translation }.joined(separator: "\u{1E}") }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                    if isPersonal {
                        TimoraTextField(label: "Название набора", placeholder: "Например, термины к экзамену", text: $title)
                            .onChange(of: title) { _, _ in keepDraft() }
                    } else {
                        EiosNotice(text: "Набор пары «\(target.scope.lessonTitle)» увидит вся группа.", style: .neutral, icon: "person.2")
                    }

                    TimoraSectionTitle(title: "Новая карточка")
                    TimoraTextField(placeholder: "Термин или слово", text: $word, onSubmit: add)
                    TimoraTextField(placeholder: "Определение или перевод", text: $translation, onSubmit: add)
                    TimoraSecondaryButton(title: "Добавить", icon: "plus", action: add)
                        .disabled(!canAddPair)

                    if !target.seedText.isEmpty && cards.isEmpty {
                        EiosNotice(text: "Материал принесли со страницы курса — из него можно составить карточки.",
                                   style: .neutral, icon: "doc.text")
                    }

                    TimoraSectionTitle(title: "Карточки", trailing: "\(cards.count) из 100")
                        .padding(.top, Timora.Spacing.s)
                    if cards.isEmpty {
                        Text("Добавьте первую пару «термин — определение» или возьмите готовый список.")
                            .font(Timora.Font.callout)
                            .foregroundStyle(Timora.Color.inkTertiary)
                    }
                    VStack(spacing: Timora.Spacing.s) {
                        ForEach(Array(cards.enumerated()), id: \.offset) { index, card in
                            PracticeCardRow(card: card, onEdit: { editing = CardEditTarget(card: card, index: index) },
                                            onDelete: { cards.remove(at: index); keepDraft() })
                        }
                    }

                    if !notice.isEmpty {
                        Text(notice).font(Timora.Font.caption).foregroundStyle(Timora.Color.critical)
                    }
                    TimoraPrimaryButton(title: saveTitle, icon: isPublished ? "checkmark" : (isPersonal ? "plus" : "person.2"),
                                        isLoading: saving, isDisabled: !canSave) { Task { await save() } }
                    if isPersonal, !isPublished {
                        Text("Личный набор виден только вам.")
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.inkTertiary)
                    }
                    if let deck = target.deck, deck.canDelete, isPublished {
                        Button(role: .destructive) { showsRemove = true } label: {
                            Label("Удалить набор", systemImage: "trash")
                                .font(Timora.Font.calloutStrong)
                                .foregroundStyle(Timora.Color.critical)
                                .frame(maxWidth: .infinity)
                                .frame(height: Timora.Size.control)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .timoraScreenPadding()
                .padding(.top, Timora.Spacing.l)
                .padding(.bottom, Timora.Spacing.xxl)
            }
            .timoraScreenBackground()
            .navigationTitle(isPersonal ? (isPublished ? "Набор" : "Новый набор") : "Карточки пары")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Закрыть", systemImage: "xmark") { close() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Вставить списком", systemImage: "list.bullet") { showsBulk = true }
                        Button("Составить с помощью ИИ", systemImage: "sparkles") { showsAI = true }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .accessibilityLabel("Добавить карточки")
                }
            }
            .task { await load() }
            .interactiveDismissDisabled(isPublished && isChanged)
            .sheet(isPresented: $showsBulk) {
                BulkCardsSheet { parsed in cards += parsed; keepDraft() }
            }
            .sheet(isPresented: $showsAI) {
                CardGeneratorSheet(initialText: target.seedText) { generated in cards += generated; keepDraft() }
            }
            .sheet(item: $editing) { item in
                CardEditSheet(target: item) { updated in
                    cards = Self.applying(item, updated: updated, to: cards)
                    keepDraft()
                }
            }
            .confirmationDialog("Удалить набор?", isPresented: $showsRemove, titleVisibility: .visible) {
                Button("Удалить", systemImage: "trash", role: .destructive) {
                    Task {
                        do { try await practice.remove(target.deck?.id ?? "", scope: target.scope); dismiss() }
                        catch { failure = TimoraAppError.describe(error) }
                    }
                }
            } message: { Text("Набор исчезнет у всех, кто им пользуется.") }
            .confirmationDialog("Сохранить изменения?", isPresented: $asksLeave, titleVisibility: .visible) {
                Button("Сохранить") { Task { await save() } }
                Button("Выйти без сохранения", role: .destructive) { dismiss() }
                Button("Отмена", role: .cancel) {}
            } message: { Text("Изменения набора ещё не отправлены.") }
            .alert("Карточки", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("ОК", role: .cancel) {}
            } message: { Text(failure ?? "") }
        }
        .presentationDetents([.large])
    }

    private var canAddPair: Bool {
        cards.count < 100 && !word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func load() async {
        guard !loaded else { return }
        loaded = true
        if let deck = target.deck {
            deckID = deck.id
            title = deck.title
            if let cards = deck.cards {
                self.cards = cards
            } else {
                do { cards = try await practice.deck(deck.id, scope: target.scope).cards ?? [] }
                catch { failure = TimoraAppError.describe(error) }
            }
        } else if let draft = PracticeDrafts.draft(for: target.scope) {
            // Прежний недоделанный набор этого пространства продолжаем, а не начинаем заново.
            deckID = draft.id
            title = draft.title
            cards = draft.cards
        }
        baseline = snapshot
    }

    private func add() {
        let pair = [word, translation].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard pair.allSatisfy({ !$0.isEmpty && $0.count <= 500 }), cards.count < 100 else {
            notice = "Обе стороны карточки нужны, до 500 знаков каждая. В наборе — до 100 карточек."
            return
        }
        cards.append(PracticeCard(word: pair[0], translation: pair[1]))
        word = ""
        translation = ""
        notice = ""
        keepDraft()
    }

    /// Неопубликованный набор лежит на устройстве: закрыли экран — карточки остались.
    private func keepDraft() {
        guard !isPublished else { return }
        if cards.isEmpty {
            if target.deck == nil { PracticeDrafts.remove(scope: target.scope) }
        } else {
            PracticeDrafts.store(cards, title: title, id: deckID, scope: target.scope)
        }
    }

    private func close() {
        if isPublished && isChanged { asksLeave = true } else { dismiss() }
    }

    /// Правка применяется к точной строке списка: у двух одинаковых карточек меняется та,
    /// из строки которой открыли редактор, а не первая похожая.
    static func applying(_ target: CardEditTarget, updated: PracticeCard, to cards: [PracticeCard]) -> [PracticeCard] {
        var cards = cards
        if cards.indices.contains(target.index) { cards[target.index] = updated }
        return cards
    }

    private func save() async {
        guard canSave else { return }
        saving = true
        defer { saving = false }
        let name = title.trimmingCharacters(in: .whitespaces)
        do {
            try await practice.publish(id: deckID, title: isPersonal ? name : target.scope.lessonTitle,
                                       cards: cards, scope: target.scope)
            PracticeDrafts.remove(scope: target.scope)
            var saved = PracticeDeck(id: deckID, cards: cards, title: isPersonal ? String(name.prefix(80)) : target.scope.lessonTitle,
                                     lesson: target.scope.lesson, personal: isPersonal)
            saved.mine = true
            onSaved(saved)
            dismiss()
        } catch {
            keepDraft()
            failure = TimoraAppError.describe(error)
        }
    }
}

/// Изменить обе стороны карточки.
struct CardEditTarget: Identifiable {
    let card: PracticeCard
    let index: Int
    var id: Int { index }
}

struct CardEditSheet: View {
    let target: CardEditTarget
    let onSave: (PracticeCard) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var word: String
    @State private var translation: String

    init(target: CardEditTarget, onSave: @escaping (PracticeCard) -> Void) {
        self.target = target
        self.onSave = onSave
        _word = State(initialValue: target.card.word)
        _translation = State(initialValue: target.card.translation)
    }

    private var canSave: Bool {
        !word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && word.count <= 500 && translation.count <= 500
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                    TimoraSectionTitle(title: "Термин")
                    TimoraTextField(placeholder: "Термин или слово", text: $word)
                    TimoraSectionTitle(title: "Определение").padding(.top, Timora.Spacing.s)
                    TimoraTextField(placeholder: "Определение или перевод", text: $translation)
                    TimoraPrimaryButton(title: "Сохранить", icon: "checkmark", isDisabled: !canSave) {
                        onSave(PracticeCard(word: word.trimmingCharacters(in: .whitespacesAndNewlines),
                                            translation: translation.trimmingCharacters(in: .whitespacesAndNewlines)))
                        dismiss()
                    }
                }
                .timoraScreenPadding()
                .padding(.top, Timora.Spacing.l)
            }
            .timoraScreenBackground()
            .navigationTitle("Карточка")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена", role: .cancel) { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Одна строка — «термин — определение» (подходит табуляция из таблицы, тире любого вида и стрелка).
struct BulkCardsSheet: View {
    let onAdd: ([PracticeCard]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var notice = ""

    private var parsed: (cards: [PracticeCard], bad: Int) { StudyEngine.parsePairs(text) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                    Text("Одна пара на строку: термин — определение. Подходит и табуляция из таблицы.")
                        .font(Timora.Font.callout)
                        .foregroundStyle(Timora.Color.inkSecondary)
                    TextEditor(text: $text)
                        .font(Timora.Font.custom(14.5))
                        .foregroundStyle(Timora.Color.ink)
                        .frame(minHeight: 220)
                        .padding(.horizontal, Timora.Spacing.m)
                        .timoraCard(radius: Timora.Radius.medium)
                        .accessibilityLabel("Список пар")
                    if !notice.isEmpty { Text(notice).font(Timora.Font.caption).foregroundStyle(Timora.Color.critical) }
                    TimoraPrimaryButton(title: "Добавить", icon: "plus", isDisabled: parsed.cards.isEmpty) {
                        let result = parsed
                        guard result.bad == 0 else {
                            notice = "Не разобралось строк: \(result.bad). В каждой нужны термин и определение."
                            return
                        }
                        onAdd(Array(result.cards.prefix(100)))
                        dismiss()
                    }
                    Text("Строк без пары: \(parsed.bad)")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkTertiary)
                }
                .timoraScreenPadding()
                .padding(.top, Timora.Spacing.l)
            }
            .timoraScreenBackground()
            .navigationTitle("Вставить списком")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена", role: .cancel) { dismiss() } }
            }
        }
        .presentationDetents([.large])
    }
}

/// Карточки из конспекта: вставьте текст или загрузите PDF — ИИ составит пары «термин — определение».
struct CardGeneratorSheet: View {
    var initialText = ""
    let onAdd: ([PracticeCard]) -> Void
    @Environment(\.dismiss) private var dismiss
    private var practice = PracticeStore.shared
    @State private var text: String
    @State private var count = 20
    @State private var importing = false
    @State private var busy = false
    @State private var failure: String?
    @State private var preview: [PracticeCard] = []

    init(initialText: String = "", onAdd: @escaping ([PracticeCard]) -> Void) {
        self.initialText = initialText
        self.onAdd = onAdd
        _text = State(initialValue: initialText)
    }

    private var tooLong: Bool { text.count > PracticeMaterial.limit }
    private var material: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                    if preview.isEmpty {
                        TimoraSectionTitle(title: "Материал")
                        TextEditor(text: $text)
                            .font(Timora.Font.custom(14.5))
                            .foregroundStyle(Timora.Color.ink)
                            .frame(minHeight: 200)
                            .padding(.horizontal, Timora.Spacing.m)
                            .timoraCard(radius: Timora.Radius.medium)
                            .accessibilityLabel("Текст материала")
                        if !initialText.isEmpty {
                            Text("Материал вставлен со страницы курса — можно дополнить.")
                                .font(Timora.Font.caption)
                                .foregroundStyle(Timora.Color.inkTertiary)
                        }
                        TimoraSecondaryButton(title: "Загрузить PDF", icon: "doc") { importing = true }
                        HStack(spacing: Timora.Spacing.s) {
                            ForEach([10, 20, 30], id: \.self) { number in
                                TimoraChip(title: "\(number)", isSelected: count == number) { count = number }
                            }
                            Text("карточек")
                                .font(Timora.Font.caption)
                                .foregroundStyle(Timora.Color.inkSecondary)
                        }
                        if tooLong {
                            Text(PracticeError.tooLong.localizedDescription).font(Timora.Font.caption).foregroundStyle(Timora.Color.critical)
                        }
                        TimoraPrimaryButton(title: "Составить карточки", icon: "sparkles",
                                            isDisabled: busy || material.isEmpty || tooLong) {
                            Task { await generate() }
                        }
                        Text("ИИ выделяет главное, но ошибается. Просмотрите карточки перед тем, как учить.")
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.inkTertiary)
                    } else {
                        TimoraScreenTitle(title: "Готово", subtitle: "Удалите лишнее — остальное добавится в набор")
                        VStack(spacing: Timora.Spacing.s) {
                            ForEach(Array(preview.enumerated()), id: \.offset) { index, card in
                                PracticeCardRow(card: card, onDelete: { preview.remove(at: index) })
                            }
                        }
                        TimoraPrimaryButton(title: "Добавить \(preview.count) \(TimoraPlural.pick(preview.count, "карточку", "карточки", "карточек"))",
                                            icon: "plus", isDisabled: preview.isEmpty) {
                            onAdd(preview)
                            dismiss()
                        }
                    }
                    if busy { TimoraBusyRow(title: "Составляем карточки") }
                    if let failure { Text(failure).font(Timora.Font.caption).foregroundStyle(Timora.Color.critical) }
                }
                .timoraScreenPadding()
                .padding(.top, Timora.Spacing.l)
            }
            .timoraScreenBackground()
            .navigationTitle("Карточки с помощью ИИ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Закрыть", systemImage: "xmark") { dismiss() } }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf]) { result in
                do { text = try PracticeMaterial.pdf(try result.get()) }
                catch { failure = error.localizedDescription }
            }
        }
        .presentationDetents([.large])
    }

    private func generate() async {
        busy = true
        failure = nil
        defer { busy = false }
        do {
            preview = try await practice.generateCards(text: material, count: count, topic: "")
            if preview.isEmpty { failure = "Не получилось составить карточки. Попробуйте другой фрагмент." }
        } catch { failure = TimoraAppError.describe(error) }
    }
}

/// Строка ожидания с пояснением — для длительных запросов (генерация занимает десятки секунд).
struct TimoraBusyRow: View {
    let title: String

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            ProgressView()
                .tint(Timora.Color.ink)
            Text(title)
                .font(Timora.Font.callout)
                .foregroundStyle(Timora.Color.inkSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Timora.Spacing.s)
        .accessibilityElement(children: .combine)
    }
}
