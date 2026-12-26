import SwiftUI

// MARK: - Занятие

/// Одно занятие: какой набор, какие карточки, режим и настройки.
struct StudySessionTarget: Identifiable {
    let id = UUID()
    let deck: PracticeDeck
    var cards: [PracticeCard]
    /// Ключ, под которым хранится прогресс набора.
    let key: String
    let mode: StudyMode
    var options: StudyOptions
}

/// Ответы одного прохода: верные, ошибки и время — по ним строится итог.
@Observable
@MainActor
final class StudySessionModel {
    let mode: StudyMode
    let key: String
    private(set) var missed: [PracticeCard] = []
    private(set) var correct = 0
    private(set) var total = 0
    private(set) var started = Date.timoraNow
    private(set) var finished = false
    /// Строка итога, зависящая от режима (время «Подбора», число ошибок).
    var detail = ""

    init(mode: StudyMode, key: String) {
        self.mode = mode
        self.key = key
    }

    var accuracy: Int { total > 0 ? Int((Double(correct) / Double(total) * 100).rounded()) : 0 }
    var seconds: Int { Int(Date.timoraNow.timeIntervalSince(started)) }

    func answered(_ card: PracticeCard, known: Bool) {
        guard !finished else { return }
        total += 1
        if known { correct += 1 } else if !missed.contains(card) { missed.append(card) }
        PracticeStore.shared.change(key) { ReviewPlan.record(known, card, &$0, now: .timoraNow) }
    }

    func finish() {
        guard !finished else { return }
        finished = true
        PracticeStore.shared.change(key) { $0.sessions += 1 }
    }
}

/// Один проход режима. Новый проход (ещё раз, только ошибки) — новый `id`, игроки стартуют с чистого состояния.
struct StudyRun: Identifiable {
    let id = UUID()
    let mode: StudyMode
    let options: StudyOptions
    let cards: [PracticeCard]
    let model: StudySessionModel
}

/// Полный экран занятия: шапка с закрытием, игрок режима и итог.
struct StudySessionView: View {
    let target: StudySessionTarget
    @Environment(\.dismiss) private var dismiss
    @State private var run: StudyRun?
    @State private var asksLeave = false

    var body: some View {
        NavigationStack {
            Group {
                if let run {
                    if run.model.finished { summary(run) }
                    else { player(run).id(run.id) }
                }
            }
            .background(Timora.Color.background.ignoresSafeArea())
            .navigationTitle(target.deck.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Закрыть", systemImage: "xmark") { close() } }
            }
            .confirmationDialog("Закончить занятие?", isPresented: $asksLeave, titleVisibility: .visible) {
                Button("Выйти") { dismiss() }
                Button("Продолжить", role: .cancel) {}
            } message: { Text("Ответы до этого места уже записаны в прогресс.") }
        }
        .task { if run == nil { restart(with: target.cards) } }
    }

    @ViewBuilder
    private func player(_ run: StudyRun) -> some View {
        switch run.mode {
        case .flashcards: FlashcardsPlayer(run: run)
        case .learn: LearnPlayer(run: run)
        case .test: TestPlayer(run: run)
        case .write: WritePlayer(run: run)
        case .match: MatchGame(run: run)
        }
    }

    private func summary(_ run: StudyRun) -> some View {
        StudySummaryView(run: run) { cards in restart(with: cards) } onDone: { dismiss() }
    }

    private func restart(with cards: [PracticeCard]) {
        let model = StudySessionModel(mode: target.mode, key: target.key)
        run = StudyRun(mode: target.mode, options: target.options, cards: cards, model: model)
    }

    private func close() {
        if run?.model.finished ?? true { dismiss() } else { asksLeave = true }
    }
}

// MARK: - Общие детали

/// Полоса прогресса занятия и подпись справа.
struct StudyTopBar: View {
    let value: Double
    let total: Double
    var trailing = ""

    var body: some View {
        VStack(spacing: Timora.Spacing.s) {
            TimoraCardProgress(value: value, total: total)
            HStack {
                Text("\(Int(value)) из \(Int(total))")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .monospacedDigit()
                Spacer()
                if !trailing.isEmpty {
                    Text(trailing)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .monospacedDigit()
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// Тонкая полоска прогресса в стиле Timora.
struct TimoraCardProgress: View {
    let value: Double
    let total: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Timora.Color.surfaceMuted)
                Capsule().fill(Timora.Color.ink)
                    .frame(width: total > 0 ? max(geometry.size.width * value / total, 4) : 0)
            }
        }
        .frame(height: 6)
        .animation(.easeOut(duration: 0.25), value: value)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Пройдено \(Int(value)) из \(Int(total))")
    }
}

/// Тёмная карточка с вопросом: подпись над вопросом и сам вопрос крупно.
struct QuestionCard: View {
    let caption: String
    let prompt: String

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            Text(caption)
                .font(Timora.Font.overline)
                .tracking(0.6)
                .foregroundStyle(Timora.Color.onInk.opacity(0.6))
            Text(prompt)
                .font(prompt.count > 140 ? Timora.Font.headline : Timora.Font.title)
                .foregroundStyle(Timora.Color.onInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Timora.Spacing.xl)
        .timoraDarkCard()
        .accessibilityElement(children: .combine)
    }
}

/// Вариант ответа: буква, текст и подсветка после ответа. У «верно / неверно» буквы не нужны.
struct ChoiceOptionButton: View {
    let index: Int
    let text: String
    var isCorrect = false
    var isChosen = false
    var revealed = false
    var lettered = true
    let action: () -> Void

    private var outline: Color {
        if revealed && isCorrect { return Timora.Color.positive }
        if revealed && isChosen { return Timora.Color.critical }
        return Timora.Color.border
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: Timora.Spacing.m) {
                if lettered {
                    Text(StudyEngine.letters.indices.contains(index) ? StudyEngine.letters[index] : "\(index + 1)")
                        .font(Timora.Font.captionStrong)
                        .foregroundStyle(revealed && isCorrect ? Timora.Color.positive : Timora.Color.inkSecondary)
                        .frame(width: 26, height: 26)
                        .background(revealed && isCorrect ? Timora.Color.positive.opacity(0.12) : Timora.Color.surfaceMuted,
                                    in: Circle())
                }
                Text(text)
                    .font(Timora.Font.callout)
                    .foregroundStyle(Timora.Color.ink)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if revealed {
                    Image(systemName: isCorrect ? "checkmark.circle.fill" : (isChosen ? "xmark.circle.fill" : "circle"))
                        .foregroundStyle(isCorrect ? Timora.Color.positive
                                          : (isChosen ? Timora.Color.critical : Timora.Color.inkTertiary))
                }
            }
            .padding(.horizontal, Timora.Spacing.l - 2)
            .padding(.vertical, Timora.Spacing.m - 2)
            .frame(minHeight: Timora.Size.control)
            .background(revealed && isCorrect ? Timora.Color.positive.opacity(0.06) : Timora.Color.surface)
            .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                    .strokeBorder(outline, lineWidth: revealed && (isCorrect || isChosen) ? 2 : 1)
            }
        }
        .buttonStyle(.plain)
        .disabled(revealed)
        .opacity(revealed && !isCorrect && !isChosen ? 0.55 : 1)
        .accessibilityElement(children: .combine)
    }
}

/// Блок вопроса с вариантами; после ответа показывает верный и выбранный.
struct ChoiceQuestionView: View {
    let caption: String
    let question: PracticeQuestion
    @Binding var chosen: Int?
    let onChoose: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            QuestionCard(caption: caption, prompt: question.prompt)
            VStack(spacing: Timora.Spacing.s) {
                ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                    ChoiceOptionButton(index: index, text: option, isCorrect: index == question.correct,
                                       isChosen: chosen == index, revealed: chosen != nil,
                                       lettered: question.options.count > 2) {
                        guard chosen == nil else { return }
                        onChoose(index)
                    }
                }
            }
        }
    }
}

/// Свободный ответ: поле и проверка. Верный ответ сразу засчитывается; неверный или «не помню» —
/// показываем правильный, студент едет дальше или засчитывает свой ответ, если проверка ошиблась.
struct TypedQuestionView: View {
    let caption: String
    let prompt: String
    let answer: String
    /// Вызывается один раз, когда ответ решён (верно / неверно).
    let onResolved: (Bool) -> Void

    @State private var text = ""
    @State private var checked = false
    @State private var accepted = false

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            QuestionCard(caption: caption, prompt: prompt)
            if !checked {
                TimoraTextField(placeholder: "Ваш ответ", text: $text, onSubmit: check)
                HStack(spacing: Timora.Spacing.m) {
                    TimoraSecondaryButton(title: "Не помню", icon: "questionmark") {
                        withAnimation { checked = true }
                    }
                    TimoraPrimaryButton(title: "Проверить", icon: "checkmark", isDisabled: trimmed.isEmpty, action: check)
                }
            } else if accepted {
                EiosNotice(text: "Верно!", style: .positive, icon: "checkmark.circle")
            } else {
                EiosNotice(text: "Правильный ответ: \(answer)", style: .critical, icon: "xmark.circle")
                HStack(spacing: Timora.Spacing.m) {
                    TimoraSecondaryButton(title: "Дальше", icon: "chevron.right") { onResolved(false) }
                    TimoraPrimaryButton(title: "Я ответил верно", icon: "checkmark") { onResolved(true) }
                }
            }
        }
        .animation(.snappy, value: checked)
    }

    private func check() {
        guard !trimmed.isEmpty, !checked else { return }
        accepted = StudyEngine.isAccepted(trimmed, answer)
        withAnimation { checked = true }
        if accepted { onResolved(true) }
    }
}

/// Итог занятия: результат, что повторить и что дальше.
struct StudySummaryView: View {
    let run: StudyRun
    let onMissed: ([PracticeCard]) -> Void
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    private var practice = PracticeStore.shared
    private var model: StudySessionModel { run.model }

    private var caption: String { run.mode == .match ? "Подбор завершён" : "Занятие завершено" }

    private var value: String {
        run.mode == .match ? EiosFormat.clock(model.seconds) : "\(model.accuracy)%"
    }

    private var note: String {
        if run.mode == .match { return model.detail.isEmpty ? "пар: \(run.cards.count)" : model.detail }
        return "верно \(model.correct) из \(model.total) · \(EiosFormat.duration(max(1, model.seconds)))"
    }

    private var pill: String {
        model.missed.isEmpty ? "без ошибок" : "ошибок \(model.missed.count)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                EiosSummaryCard(caption: caption, value: value, note: note, pill: pill)
                if run.mode == .match, let best = practice.progress(for: run.model.key).bestMatch, best < model.seconds {
                    Text("Лучшее время: \(EiosFormat.clock(best))")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                }
                if !model.missed.isEmpty {
                    TimoraSectionTitle(title: "Что повторить", trailing: "\(model.missed.count)")
                        .padding(.top, Timora.Spacing.s)
                    VStack(spacing: Timora.Spacing.s) {
                        ForEach(Array(model.missed.enumerated()), id: \.offset) { _, card in
                            PracticeCardRow(card: card)
                        }
                    }
                    TimoraPrimaryButton(title: "Повторить ошибки (\(model.missed.count))", icon: "arrow.counterclockwise") {
                        onMissed(model.missed)
                    }
                    .padding(.top, Timora.Spacing.s)
                }
                TimoraSecondaryButton(title: "Ещё раз", icon: "arrow.counterclockwise") { onMissed(run.cards) }
                    .padding(.top, Timora.Spacing.s)
                TimoraSecondaryButton(title: "Готово", icon: "checkmark") { dismiss() }
            }
            .timoraScreenPadding()
            .padding(.top, Timora.Spacing.l)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .timoraScreenBackground()
        .onAppear { model.finish() }
    }
}

// MARK: - Карточки

/// Карточки: переверните, вспомните ответ и скажите, знали ли. Вправо — «знаю», влево — «не знаю».
struct FlashcardsPlayer: View {
    let run: StudyRun
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState(resetTransaction: Transaction(animation: .spring(response: 0.28, dampingFraction: 0.82)))
    private var dragOffset: CGFloat = 0
    @State private var queue: [PracticeCard] = []
    @State private var position = 0
    @State private var flipped = false
    @State private var showsTerm = true
    @State private var exitOffset: CGFloat?
    @State private var direction: StudyDirection

    init(run: StudyRun) {
        self.run = run
        _direction = State(initialValue: run.options.direction)
        // Вперемешку — сначала то, что пора повторить; выбранный порядок (как в наборе, по алфавиту) не трогаем.
        let progress = PracticeStore.shared.progress(for: run.model.key)
        _queue = State(initialValue: run.options.sort == .random
                       ? ReviewPlan.dueFirst(run.cards, progress: progress, now: .timoraNow, shuffled: true)
                       : run.cards)
    }

    private var offset: CGFloat { exitOffset ?? dragOffset }
    private var card: PracticeCard? { position < queue.count ? queue[position] : nil }
    private var known: Int { run.model.correct }
    private var missed: Int { run.model.missed.count }

    var body: some View {
        VStack(spacing: Timora.Spacing.l) {
            StudyTopBar(value: Double(position), total: Double(queue.count),
                        trailing: "знаю \(known) · не знаю \(missed)")
            Spacer(minLength: Timora.Spacing.s)
            if let card { cardView(card) }
            Spacer(minLength: Timora.Spacing.s)
            if flipped {
                HStack(spacing: Timora.Spacing.m) {
                    TimoraSecondaryButton(title: "Не знаю", icon: "xmark", tint: Timora.Color.critical) { answer(false) }
                    TimoraPrimaryButton(title: "Знаю", icon: "checkmark") { answer(true) }
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else {
                Text("Вспомните ответ и переверните карточку")
                    .font(Timora.Font.callout)
                    .foregroundStyle(Timora.Color.inkTertiary)
            }
        }
        .padding(.horizontal, Timora.Spacing.xl)
        .padding(.bottom, Timora.Spacing.l)
        .animation(reduceMotion ? nil : .snappy, value: flipped)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Сторона", selection: $direction) {
                        ForEach(StudyDirection.allCases) { Text($0.title).tag($0) }
                    }
                    Button("Начать заново", systemImage: "arrow.counterclockwise") { restart(run.cards) }
                } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("Настройки карточек")
            }
        }
    }

    private var front: String { showsTerm ? (card?.word ?? "") : (card?.translation ?? "") }
    private var back: String { showsTerm ? (card?.translation ?? "") : (card?.word ?? "") }

    private func cardView(_ card: PracticeCard) -> some View {
        let outline: Color = offset > 0 ? Timora.Color.positive : offset < 0 ? Timora.Color.critical : Timora.Color.border
        return ZStack {
            RoundedRectangle(cornerRadius: Timora.Radius.hero, style: .continuous)
                .fill(Timora.Color.surfaceMuted)
                .offset(y: 8)
                .opacity(0.7)
            Button {
                guard exitOffset == nil, dragOffset == 0 else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { flipped.toggle() }
            } label: {
                ZStack {
                    face(front, caption: showsTerm ? "Термин" : "Определение").opacity(flipped ? 0 : 1)
                    face(back, caption: showsTerm ? "Определение" : "Термин")
                        .rotation3DEffect(.degrees(180), axis: (0, 1, 0))
                        .opacity(flipped ? 1 : 0)
                }
                .background(Timora.Color.surface, in: RoundedRectangle(cornerRadius: Timora.Radius.hero, style: .continuous))
                .rotation3DEffect(.degrees(flipped ? 180 : 0), axis: (0, 1, 0))
                .overlay {
                    RoundedRectangle(cornerRadius: Timora.Radius.hero, style: .continuous)
                        .strokeBorder(outline, lineWidth: offset == 0 ? 1 : 3)
                        .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.hero, style: .continuous))
            }
            .buttonStyle(.plain)
            .offset(x: offset)
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .updating($dragOffset) { value, drag, _ in
                        drag = abs(value.translation.width) > abs(value.translation.height) ? value.translation.width : 0
                    }
                    .onEnded { value in
                        let width = value.translation.width
                        guard flipped, abs(width) >= 70, abs(width) > abs(value.translation.height) else { return }
                        answer(width > 0)
                    }
            )
            .disabled(exitOffset != nil)
            .accessibilityLabel(flipped ? back : front)
            .accessibilityHint("Нажмите, чтобы перевернуть карточку")
        }
        .frame(height: 300)
    }

    private func face(_ text: String, caption: String) -> some View {
        VStack(spacing: Timora.Spacing.m) {
            Text(caption)
                .font(Timora.Font.overline)
                .tracking(0.6)
                .foregroundStyle(Timora.Color.inkTertiary)
            Text(text)
                .font(text.count > 90 ? Timora.Font.headline : Timora.Font.title)
                .foregroundStyle(Timora.Color.ink)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Timora.Spacing.xl)
            Spacer(minLength: 0)
        }
        .padding(.top, Timora.Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func answer(_ right: Bool) {
        guard let card, exitOffset == nil else { return }
        run.model.answered(card, known: right)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let advance = {
            position += 1
            flipped = false
            showsTerm = StudyEngine.asksTerm(direction)
            exitOffset = nil
            if position >= queue.count { run.model.finish() }
        }
        guard !reduceMotion else {
            advance()
            return
        }
        withAnimation(.easeOut(duration: 0.22), completionCriteria: .logicallyComplete) {
            exitOffset = (right ? 1 : -1) * 500
        } completion: {
            withTransaction(Transaction(animation: nil)) { advance() }
        }
    }

    private func restart(_ cards: [PracticeCard]) {
        withTransaction(Transaction(animation: nil)) {
            queue = cards
            position = 0
            flipped = false
            showsTerm = StudyEngine.asksTerm(direction)
        }
    }
}

// MARK: - Заучивание

/// Заучивание: вопрос снова и снова, пока термин не будет отвечен верно дважды подряд.
/// Первая встреча — с вариантами, при повторе — печатаем ответ (если это удобно).
struct LearnPlayer: View {
    let run: StudyRun
    @State private var queue: [Int] = []
    @State private var board = LearnBoard()
    @State private var item: StudyItem?
    @State private var caption = ""
    @State private var chosen: Int?
    @State private var answered: Bool?

    private var cards: [PracticeCard] { run.cards }
    private var points: Int { board.filled(cards) }
    private var left: Int { cards.filter { !board.isDone($0) }.count }

    init(run: StudyRun) {
        self.run = run
        _queue = State(initialValue: Array(run.cards.indices))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.l) {
                StudyTopBar(value: Double(points), total: Double(StudyEngine.learnGoal * cards.count),
                            trailing: "осталось \(left)")
                if let item {
                    question(item)
                    if let answered {
                        // После неверного ответа верный вариант подсвечен — студент видит его, прежде чем идти дальше.
                        if answered {
                            TimoraPrimaryButton(title: "Дальше", icon: "chevron.right") { proceed() }
                        } else {
                            TimoraSecondaryButton(title: "Понятно, поехали дальше", icon: "chevron.right") { proceed() }
                        }
                    }
                }
            }
            .padding(.horizontal, Timora.Spacing.xxl)
            .padding(.top, Timora.Spacing.xl)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .onAppear { if item == nil { next() } }
    }

    @ViewBuilder
    private func question(_ item: StudyItem) -> some View {
        switch item {
        case .choice(let question, _):
            ChoiceQuestionView(caption: caption, question: question, chosen: $chosen) { index in
                record(index == question.correct)
                if index == question.correct { chosen = question.correct }
            }
        case .typed(let prompt, let answer, let term):
            TypedQuestionView(caption: caption, prompt: prompt, answer: answer) { known in
                record(known)
                // Верный печатный ответ показываем миг — и сразу следующий вопрос.
                if known {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(450))
                        guard !Task.isCancelled else { return }
                        proceed()
                    }
                } else {
                    proceed()
                }
            }
            .id("typed:" + term + ":" + String(queue.count))
        }
    }

    private func next() {
        guard let index = queue.first else {
            run.model.finish()
            return
        }
        let card = cards[index]
        let asksTerm = StudyEngine.asksTerm(run.options.direction)
        caption = asksTerm ? "Выберите определение" : "Выберите термин"
        if board.points(of: card) > 0, StudyEngine.prefersTyped(card, asksTerm: asksTerm) {
            item = StudyEngine.typed(for: card, asksTerm: asksTerm)
            caption = asksTerm ? "Напишите определение" : "Напишите термин"
        } else if let question = StudyEngine.choice(for: card, in: cards, asksTerm: asksTerm) {
            item = .choice(question, term: card.word)
        } else {
            item = StudyEngine.typed(for: card, asksTerm: asksTerm)
            caption = asksTerm ? "Напишите определение" : "Напишите термин"
        }
        chosen = nil
        answered = nil
    }

    private func record(_ known: Bool) {
        guard answered == nil, let index = queue.first else { return }
        answered = known
        let card = cards[index]
        run.model.answered(card, known: known)
        board.answered(card, known: known)
        // Неверный ответ возвращает термин в конец очереди — он ещё вернётся, пока не выучится.
        queue.removeFirst()
        if !known { queue.append(index) }
    }

    private func proceed() {
        if queue.isEmpty { run.model.finish() } else { next() }
    }
}

// MARK: - Письмо

/// Письмо: определение на экране — термин печатаем. Не помните — покажем ответ, термин вернётся в итог.
struct WritePlayer: View {
    let run: StudyRun
    @State private var position = 0

    private var cards: [PracticeCard] { run.cards }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.l) {
                StudyTopBar(value: Double(run.model.total), total: Double(cards.count))
                if position < cards.count {
                    let card = cards[position]
                    let asksTerm = StudyEngine.asksTerm(run.options.direction)
                    TypedQuestionView(caption: asksTerm ? "Напишите определение термина" : "Напишите термин по определению",
                                      prompt: asksTerm ? card.word : card.translation,
                                      answer: asksTerm ? card.translation : card.word) { known in
                        run.model.answered(card, known: known)
                        let advance = { position += 1 }
                        // Верный печатный ответ показываем миг — и следующая карточка.
                        if known {
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(450))
                                guard !Task.isCancelled else { return }
                                advance()
                            }
                        } else {
                            advance()
                        }
                    }
                    .id("write:" + card.word)
                }
            }
            .padding(.horizontal, Timora.Spacing.xxl)
            .padding(.top, Timora.Spacing.xl)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .onChange(of: position) { _, value in
            if value >= cards.count { run.model.finish() }
        }
    }
}

// MARK: - Тест из набора

/// Тест из набора: выбор, письмо и «правда или ложь». Отвечаем по очереди, в конце — процент.
struct TestPlayer: View {
    let run: StudyRun
    @State private var items: [StudyItem] = []
    @State private var position = 0
    @State private var chosen: Int?

    private var item: StudyItem? { position < items.count ? items[position] : nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.l) {
                StudyTopBar(value: Double(run.model.total), total: Double(items.count))
                if let item { question(item) }
            }
            .padding(.horizontal, Timora.Spacing.xxl)
            .padding(.top, Timora.Spacing.xl)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .onAppear { if items.isEmpty { items = StudyEngine.test(from: run.cards, options: run.options) } }
    }

    @ViewBuilder
    private func question(_ item: StudyItem) -> some View {
        switch item {
        case .choice(let question, let term):
            ChoiceQuestionView(caption: question.options.count == 2 ? "Правда или ложь" : "Выберите ответ",
                               question: question, chosen: $chosen) { index in
                advance(known: index == question.correct, term: term)
            }
        case .typed(let prompt, let answer, let term):
            TypedQuestionView(caption: "Напишите ответ", prompt: prompt, answer: answer) { known in
                advance(known: known, term: term)
            }
        }
    }

    /// Сразу к следующему вопросу — верный и неверный варианты подсвечены на миг, чтобы увидеть ошибку.
    private func advance(known: Bool, term: String) {
        let current = position
        if let card = run.cards.first(where: { $0.word == term }) { run.model.answered(card, known: known) }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(known ? 350 : 1_300))
            guard !Task.isCancelled else { return }
            withAnimation(.snappy) {
                position = current + 1
                chosen = nil
            }
            if current + 1 >= items.count { run.model.finish() }
        }
    }
}

// MARK: - Подбор

/// Подбор: колонка терминов и колонка определений; найдите пары. Ошибочная пара трясётся и считается ошибкой.
struct MatchGame: View {
    let run: StudyRun
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var round = 0
    @State private var terms: [PracticeCard] = []
    @State private var definitions: [PracticeCard] = []
    @State private var matched: Set<String> = []
    @State private var wrong: Set<String> = []
    @State private var selectedTerm: String?
    @State private var selectedDefinition: String?
    @State private var misses = 0
    @State private var startedAt = Date.timoraNow
    @State private var finishedAt: Date?

    private var rounds: [[PracticeCard]] { StudyEngine.matchRounds(run.cards) }
    private var seconds: Int { Int((finishedAt ?? Date.timoraNow).timeIntervalSince(startedAt)) }
    private var done: Bool { !terms.isEmpty && matched.count == terms.count }

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.l) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                StudyTopBar(value: Double(run.model.correct), total: Double(run.cards.count),
                            trailing: "\(EiosFormat.clock(seconds)) · ошибок \(misses)")
            }
            HStack(alignment: .top, spacing: Timora.Spacing.m) {
                column(of: terms, isTerm: true)
                column(of: definitions, isTerm: false)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.top, Timora.Spacing.l)
        .onAppear { if terms.isEmpty { loadRound(0) } }
        .onChange(of: done) { _, isDone in
            guard isDone else { return }
            // Пару мгновений показываем пустое поле, потом следующий раунд — или итог.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                if round + 1 < rounds.count {
                    round += 1
                    loadRound(round)
                } else {
                    finish()
                }
            }
        }
    }

    private func loadRound(_ index: Int) {
        let pairs = rounds.indices.contains(index) ? rounds[index] : []
        terms = pairs.shuffled()
        definitions = pairs.shuffled()
        matched = []
        wrong = []
        selectedTerm = nil
        selectedDefinition = nil
    }

    private func finish() {
        finishedAt = .timoraNow
        run.model.detail = "пар: \(run.cards.count) · ошибок \(misses)"
        PracticeStore.shared.change(run.model.key) { progress in
            if progress.bestMatch == nil || seconds < progress.bestMatch ?? seconds { progress.bestMatch = seconds }
        }
        run.model.finish()
    }

    private func column(of cards: [PracticeCard], isTerm: Bool) -> some View {
        LazyVStack(spacing: Timora.Spacing.m) {
            ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                cell(card, isTerm: isTerm)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func cell(_ card: PracticeCard, isTerm: Bool) -> some View {
        let word = card.word
        let isMatched = matched.contains(word)
        let isSelected = isTerm ? selectedTerm == word : selectedDefinition == word
        return Button {
            tap(card, isTerm: isTerm)
        } label: {
            Text(isTerm ? card.word : card.translation)
                .font(Timora.Font.calloutStrong)
                .foregroundStyle(isSelected ? Timora.Color.onInk : Timora.Color.ink)
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 72)
                .padding(.vertical, Timora.Spacing.s)
                .padding(.horizontal, Timora.Spacing.m - 2)
                .background(isSelected ? Timora.Color.ink : Timora.Color.surface,
                            in: RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                        .strokeBorder(wrong.contains(word) ? Timora.Color.critical : Timora.Color.border,
                                      lineWidth: wrong.contains(word) ? 2 : 1)
                }
                .shake(active: wrong.contains(word) && !reduceMotion)
        }
        .buttonStyle(.plain)
        .disabled(isMatched || !wrong.isEmpty)
        .opacity(isMatched ? 0 : 1)
        .animation(.easeOut(duration: 0.25), value: isMatched)
        .accessibilityLabel(isTerm ? "Термин: \(card.word)" : "Определение: \(card.translation)")
    }

    private func tap(_ card: PracticeCard, isTerm: Bool) {
        guard !done, wrong.isEmpty else { return }
        if isTerm {
            selectedTerm = selectedTerm == card.word ? nil : card.word
        } else {
            selectedDefinition = selectedDefinition == card.word ? nil : card.word
        }
        guard let term = selectedTerm, let definition = selectedDefinition,
              let termCard = terms.first(where: { $0.word == term }),
              let definitionCard = definitions.first(where: { $0.word == definition }) else { return }
        selectedTerm = nil
        selectedDefinition = nil
        if termCard.word == definitionCard.word {
            run.model.answered(termCard, known: true)
            matched.insert(termCard.word)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } else {
            run.model.answered(termCard, known: false)
            misses += 1
            wrong = [termCard.word, definitionCard.word]
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(550))
                guard !Task.isCancelled else { return }
                wrong = []
            }
        }
    }
}

/// Дрожание ошибочной пары в «Подборе».
private struct ShakeEffect: GeometryEffect {
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 7 * sin(animatableData * .pi * 4), y: 0))
    }
}

private extension View {
    func shake(active: Bool) -> some View {
        modifier(ShakeEffect(animatableData: active ? 1 : 0))
            .animation(.easeInOut(duration: 0.4), value: active)
    }
}

// MARK: - Настройки занятия

/// Строки-«чипы», которые переносятся на новую строку, когда не помещаются.
struct TimoraFlowLayout: Layout {
    var spacing: CGFloat = Timora.Spacing.s

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Настройки перед занятием: что спрашиваем, какие карточки и в каком порядке.
struct StudyOptionsSheet: View {
    let deck: PracticeDeck
    let mode: StudyMode
    @Binding var options: StudyOptions
    /// Нажали «Начать»: экран набора дождётся закрытия листа и откроет занятие.
    let onStart: () -> Void
    @Environment(\.dismiss) private var dismiss
    private var practice = PracticeStore.shared

    private var cards: [PracticeCard] { deck.cards ?? [] }
    private var starred: Int { cards.filter { practice.progress(for: deck.id).starred.contains($0.studyKey) }.count }
    private var testTotal: Int { options.choice + options.typed + options.trueFalse }

    private var canStart: Bool {
        if mode == .test { return testTotal > 0 }
        return !StudyEngine.cards(cards, options: options, progress: practice.progress(for: deck.id)).isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Timora.Spacing.l) {
                    TimoraScreenTitle(title: mode.title, subtitle: mode.subtitle)

                    TimoraSectionTitle(title: "Что спрашиваем")
                    TimoraFlowLayout {
                        ForEach(StudyDirection.allCases) { direction in
                            TimoraChip(title: direction.title, isSelected: options.direction == direction) {
                                options.direction = direction
                            }
                        }
                    }

                    TimoraSectionTitle(title: "Порядок карточек")
                    TimoraFlowLayout {
                        ForEach(StudySort.allCases) { sort in
                            TimoraChip(title: sort.title, isSelected: options.sort == sort) { options.sort = sort }
                        }
                    }

                    if starred > 0 {
                        Toggle("Только избранные (\(starred))", isOn: $options.starredOnly)
                            .font(Timora.Font.callout)
                            .foregroundStyle(Timora.Color.ink)
                            .padding(.vertical, Timora.Spacing.xs)
                    } else {
                        Text("Отметьте термины звёздочкой в наборе — появится занятие только по избранному.")
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.inkTertiary)
                    }

                    if mode == .test {
                        TimoraSectionTitle(title: "Вопросы в тесте", trailing: "всего \(testTotal)")
                            .padding(.top, Timora.Spacing.s)
                        Stepper("С выбором ответа: \(options.choice)", value: $options.choice, in: 0...10)
                            .font(Timora.Font.callout)
                        Stepper("С печатным ответом: \(options.typed)", value: $options.typed, in: 0...10)
                            .font(Timora.Font.callout)
                        Stepper("Правда или ложь: \(options.trueFalse)", value: $options.trueFalse, in: 0...10)
                            .font(Timora.Font.callout)
                    }

                    TimoraPrimaryButton(title: "Начать", icon: "play.fill", isDisabled: !canStart) {
                        dismiss()
                        onStart()
                    }
                        .padding(.top, Timora.Spacing.s)
                }
                .timoraScreenPadding()
                .padding(.top, Timora.Spacing.l)
                .padding(.bottom, Timora.Spacing.xxl)
            }
            .timoraScreenBackground()
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена", role: .cancel) { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

