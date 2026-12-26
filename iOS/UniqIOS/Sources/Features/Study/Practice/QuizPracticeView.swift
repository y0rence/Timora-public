import SwiftUI
import UniformTypeIdentifiers

/// Подготовка к тесту: тренировочный тест из конспекта, темы или PDF — с пояснением к каждому ответу,
/// разбором ошибок и историей попыток.
struct QuizPracticeView: View {
    /// Материал, принесённый с другого экрана (страница курса).
    var initialSource = ""
    /// Открыт поверх другого экрана (из пары, со страницы курса) — показываем «Закрыть».
    var isModal = false
    @Environment(\.dismiss) private var dismiss
    private var practice = PracticeStore.shared

    private enum Phase { case setup, taking, result }

    @State private var source = ""
    @State private var count = 10
    /// Полный состав теста — по нему «пройти ещё раз»; `round` — что проходим сейчас.
    @State private var questions: [PracticeQuestion] = []
    @State private var round: [PracticeQuestion] = []
    @State private var index = 0
    @State private var answers: [Int?] = []
    @State private var started = ContinuousClock.now
    @State private var recordsResult = true
    @State private var seconds = 0
    @State private var phase: Phase = .setup
    @State private var busy = false
    @State private var importing = false
    @State private var failure: String?
    @State private var showsLeave = false

    private var question: PracticeQuestion? { index < round.count ? round[index] : nil }
    private var correct: Int { zip(answers, round).filter { $0.0 == $0.1.correct }.count }
    private var wrong: [PracticeQuestion] {
        zip(answers, round).compactMap { pair in pair.0 == nil || pair.0 == pair.1.correct ? nil : pair.1 }
    }
    private var score: Int { round.isEmpty ? 0 : Int((Double(correct) / Double(round.count) * 100).rounded()) }
    private var material: String { source.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var tooLong: Bool { source.count > PracticeMaterial.limit }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Timora.Spacing.l) {
                    switch phase {
                    case .setup: setup
                    case .taking: taking
                    case .result: result
                    }
                }
                .timoraScreenPadding()
                .padding(.top, Timora.Spacing.l)
                .padding(.bottom, Timora.Spacing.xxl)
            }
            .timoraScreenBackground()
            .navigationTitle("Подготовка к тесту")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isModal {
                    ToolbarItem(placement: .cancellationAction) { Button("Закрыть", systemImage: "xmark") { close() } }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf]) { result in
                do { source = try PracticeMaterial.pdf(try result.get()) }
                catch { failure = error.localizedDescription }
            }
            .confirmationDialog("Закончить тест?", isPresented: $showsLeave, titleVisibility: .visible) {
                Button("Выйти", role: .destructive) { dismiss() }
                Button("Продолжить", role: .cancel) {}
            } message: { Text("Ответы этого теста не сохранятся.") }
            .onAppear { if source.isEmpty { source = initialSource } }
        }
    }

    // MARK: Материал

    private var setup: some View {
        Group {
            TimoraScreenTitle(title: "Подготовка к тесту",
                              subtitle: "ИИ составит тренировочный тест по вашему материалу и объяснит каждый ответ")

            TimoraSectionTitle(title: "Материал")
            TextEditor(text: $source)
                .font(Timora.Font.custom(14.5))
                .foregroundStyle(Timora.Color.ink)
                .frame(minHeight: 190)
                .padding(.horizontal, Timora.Spacing.m)
                .timoraCard(radius: Timora.Radius.medium)
                .accessibilityLabel("Текст материала")
            HStack(spacing: Timora.Spacing.m) {
                TimoraSecondaryButton(title: "Загрузить PDF", icon: "doc") { importing = true }
                TimoraSecondaryButton(title: "Очистить", icon: "xmark") { source = "" }
                    .disabled(source.isEmpty)
            }

            TimoraSectionTitle(title: "Вопросов в тесте")
            HStack(spacing: Timora.Spacing.s) {
                ForEach([5, 10, 15], id: \.self) { number in
                    TimoraChip(title: "\(number)", isSelected: count == number) { count = number }
                }
                Spacer()
                Text("до \(PracticeMaterial.limit / 1000) тыс. знаков материала")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
            }

            if tooLong {
                Text(PracticeError.tooLong.localizedDescription)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.critical)
            }
            if let failure {
                Text(failure)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.critical)
            }
            TimoraPrimaryButton(title: "Составить тест", icon: "sparkles", isLoading: busy,
                                isDisabled: material.isEmpty || tooLong) {
                Task { await generate() }
            }
            if busy {
                TimoraBusyRow(title: "Составляем тест — обычно меньше минуты")
            }
            Text("ИИ может ошибаться. Проверяйте спорные ответы по конспекту.")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkTertiary)

            if !practice.quizHistory.isEmpty { history }
        }
    }

    private var history: some View {
        Group {
            TimoraSectionTitle(title: "Прошедшие тесты", trailing: "\(practice.quizHistory.count)")
                .padding(.top, Timora.Spacing.s)
            VStack(spacing: Timora.Spacing.s) {
                ForEach(practice.quizHistory.prefix(5)) { record in
                    HStack(alignment: .firstTextBaseline, spacing: Timora.Spacing.m) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(record.title.isEmpty ? "Тест" : record.title)
                                .font(Timora.Font.calloutStrong)
                                .foregroundStyle(Timora.Color.ink)
                                .lineLimit(2)
                            Text("\(EiosFormat.day(Int(record.date.timeIntervalSince1970))) · \(DateFormatter.timoraTime.string(from: record.date)) · верно \(record.correct) из \(record.total)")
                                .font(Timora.Font.caption)
                                .foregroundStyle(Timora.Color.inkSecondary)
                        }
                        Spacer(minLength: Timora.Spacing.s)
                        Text("\(record.score)%")
                            .font(Timora.Font.headline)
                            .monospacedDigit()
                            .foregroundStyle(record.score >= 80 ? Timora.Color.positive : Timora.Color.ink)
                    }
                    .padding(.horizontal, Timora.Spacing.l)
                    .padding(.vertical, Timora.Spacing.m - 2)
                    .timoraCard(radius: Timora.Radius.medium)
                }
            }
            Button(role: .destructive) { practice.clearQuizHistory() } label: {
                Text("Очистить историю")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.critical)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: Тест

    private var taking: some View {
        Group {
            if let question {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    StudyTopBar(value: Double(index), total: Double(round.count),
                                trailing: EiosFormat.clock(Self.elapsedSeconds(since: started, now: .now)))
                }
                ChoiceQuestionView(caption: "Вопрос \(index + 1) из \(round.count)", question: question,
                                   chosen: Binding(get: { index < answers.count ? answers[index] : nil },
                                                   set: { if index < answers.count { answers[index] = $0 } })) { _ in }
                if index < answers.count, answers[index] != nil {
                    if !question.explain.isEmpty {
                        EiosNotice(text: question.explain, style: .neutral, icon: "sparkles")
                    }
                    TimoraPrimaryButton(title: index + 1 == round.count ? "Завершить тест" : "Следующий вопрос",
                                        icon: "chevron.right") { next() }
                }
            }
        }
        .animation(.snappy, value: index)
    }

    private var result: some View {
        Group {
            EiosSummaryCard(caption: "Тест пройден", value: "\(score)%",
                            note: "верно \(correct) из \(round.count) · \(EiosFormat.duration(max(1, seconds)))",
                            pill: verdict)
            if !wrong.isEmpty {
                TimoraSectionTitle(title: "Разбор ошибок", trailing: "\(wrong.count)")
                VStack(spacing: Timora.Spacing.s) {
                    ForEach(wrong) { question in mistake(question) }
                }
                TimoraPrimaryButton(title: "Повторить ошибки (\(wrong.count))", icon: "arrow.counterclockwise") {
                    begin(wrong.map { $0.permuted() }, recordsResult: false)
                }
                    .padding(.top, Timora.Spacing.s)
            }
            TimoraSecondaryButton(title: "Пройти ещё раз", icon: "arrow.counterclockwise") {
                begin(questions.map { $0.permuted() })
            }
            TimoraSecondaryButton(title: "Новый тест", icon: "plus") { phase = .setup }
            if isModal {
                TimoraSecondaryButton(title: "Готово", icon: "checkmark") { dismiss() }
            }
        }
    }

    private var verdict: String {
        switch score {
        case 100: return "отлично"
        case 80...: return "хорошо"
        case 60...: return "неплохо"
        default: return "есть над чем поработать"
        }
    }

    private func mistake(_ question: PracticeQuestion) -> some View {
        let given = zip(answers, round).first { $0.1 == question }?.0
        return VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            Text(question.prompt)
                .font(Timora.Font.calloutStrong)
                .foregroundStyle(Timora.Color.ink)
                .fixedSize(horizontal: false, vertical: true)
            if let given, question.options.indices.contains(given) {
                Text("Ваш ответ: \(question.options[given])")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.critical)
            }
            if question.options.indices.contains(question.correct) {
                Text("Правильный ответ: \(question.options[question.correct])")
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(Timora.Color.positive)
            }
            if !question.explain.isEmpty {
                Text(question.explain)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.medium)
    }

    // MARK: Действия

    private func generate() async {
        busy = true
        failure = nil
        defer { busy = false }
        do {
            let made = try await practice.generateQuiz(text: material, count: count)
            if made.isEmpty {
                failure = "Не получилось составить тест по этому материалу. Добавьте текст или возьмите другой фрагмент."
            } else {
                begin(made)
                questions = made
            }
        } catch {
            failure = TimoraAppError.describe(error)
        }
    }

    /// Начать проходить `list`; полный тест (а не повтор ошибок) попадает в историю.
    private func begin(_ list: [PracticeQuestion], recordsResult: Bool = true) {
        self.recordsResult = recordsResult
        round = list
        index = 0
        answers = Array(repeating: nil, count: list.count)
        started = .now
        withAnimation(.snappy) { phase = .taking }
    }

    private func next() {
        if index + 1 >= round.count { finish() } else { index += 1 }
    }

    private func finish() {
        seconds = Self.elapsedSeconds(since: started, now: .now)
        if let record = Self.quizRecord(correct: correct, round: round, recordsResult: recordsResult,
                                        seconds: seconds, title: PracticeMaterial.title(for: source)) {
            practice.recordQuiz(total: record.total, correct: record.correct, seconds: record.seconds, title: record.title)
        }
        withAnimation(.snappy) { phase = .result }
    }

    private func close() {
        if phase == .taking { showsLeave = true } else { dismiss() }
    }

    // MARK: Чистые правила

    /// Секунды прохождения: только монотонные `ContinuousClock` — перевод системных часов
    /// не завышает время и не делает его отрицательным.
    static func elapsedSeconds(since start: ContinuousClock.Instant, now: ContinuousClock.Instant) -> Int {
        max(0, Int(start.duration(to: now).components.seconds))
    }

    /// Что попадает в историю: полный тест — записывается, повтор ошибок (даже той же длины,
    /// что исходный проход) и пустой проход — нет.
    static func quizRecord(correct: Int, round: [PracticeQuestion], recordsResult: Bool, seconds: Int, title: String) -> QuizRecord? {
        guard recordsResult, !round.isEmpty else { return nil }
        return QuizRecord(id: UUID().uuidString, date: .timoraNow, total: round.count, correct: correct,
                          seconds: seconds, title: title)
    }
}
