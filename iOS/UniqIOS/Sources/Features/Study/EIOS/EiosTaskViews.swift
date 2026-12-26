import SwiftUI

// MARK: - Общие карточки

/// Тёмная карточка-итог: крупная величина (оценка или состояние) и пояснение.
struct EiosSummaryCard: View {
    let caption: String
    let value: String
    var note = ""
    /// Замечание справа («просрочено», «осталось 2 попытки»).
    var pill = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.xs) {
            HStack(spacing: Timora.Spacing.s) {
                Text(caption)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.onInk.opacity(0.7))
                Spacer(minLength: 0)
                if !pill.isEmpty {
                    Text(pill)
                        .font(Timora.Font.captionStrong)
                        .foregroundStyle(Timora.Color.onInk)
                        .padding(.horizontal, Timora.Spacing.m)
                        .frame(height: 24)
                        .background(Timora.Color.onInk.opacity(0.18), in: Capsule())
                }
            }
            Text(value)
                .font(value.count > 16 ? Timora.Font.title : Timora.Font.metricLarge)
                .monospacedDigit()
                .foregroundStyle(Timora.Color.onInk)
                .fixedSize(horizontal: false, vertical: true)
            if !note.isEmpty {
                Text(note)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.onInk.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Timora.Spacing.xl)
        .padding(.vertical, Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraDarkCard()
        .accessibilityElement(children: .combine)
    }
}

/// Строка «название — значение» в карточке условий.
private struct EiosFactRow: View {
    let label: String
    let value: String
    var tint: Color = Timora.Color.ink

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Timora.Spacing.l) {
            Text(label)
                .font(Timora.Font.callout)
                .foregroundStyle(Timora.Color.inkSecondary)
            Spacer(minLength: Timora.Spacing.s)
            Text(value)
                .font(Timora.Font.calloutStrong)
                .foregroundStyle(tint)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m - 2)
        .accessibilityElement(children: .combine)
    }
}

/// Карточка условий теста или задания: сроки, попытки, оценка.
private struct EiosFactsCard: View {
    let rows: [(label: String, value: String, tint: Color)]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 {
                    Rectangle()
                        .fill(Timora.Color.border)
                        .frame(height: 1)
                        .padding(.leading, Timora.Spacing.l)
                }
                EiosFactRow(label: row.label, value: row.value, tint: row.tint)
            }
        }
        .timoraCard(radius: Timora.Radius.medium)
    }
}

/// Ссылка на страницу элемента на сайте ЭИОС — для того, что в приложении сделать нельзя.
private struct EiosSiteButton: View {
    let title: String
    let site: String
    @Environment(EiosRouter.self) private var router

    var body: some View {
        TimoraSecondaryButton(title: title, icon: "safari") { router.openSite(site) }
    }
}

/// Загрузка материала: заглушка, ошибка или данные.
private struct EiosLoadContainer<Content: View>: View {
    let state: TimoraLoadState
    let retry: () async -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        switch state {
        case .idle, .loading:
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                Text("Открываем…")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
                TimoraSkeletonList(count: 2)
            }
            .padding(.top, Timora.Spacing.l)
        case .failed(let message):
            TimoraErrorState(message: message) { Task { await retry() } }
                .padding(.top, Timora.Spacing.xxl)
        default:
            content()
        }
    }
}

// MARK: - Задание

/// Задание ЭИОС: условие, файлы, сроки, состояние сдачи, оценка и комментарий преподавателя.
/// Сам ответ (файл или текст) принимает сайт ЭИОС — кнопка открывает его поверх приложения.
struct EiosAssignmentView: View {
    let course: Int
    let cmid: Int
    var fallbackTitle = ""
    @Environment(EiosRouter.self) private var router
    @State private var info: EiosAssignment?
    @State private var state: TimoraLoadState = .idle
    private let eios = EiosStore.shared

    private var site: String { EiosFormat.site(mod: "assign", cmid: cmid) }
    private var status: String { info?.status ?? "" }
    private var grading: String { info?.grading ?? "" }

    /// Ответ ещё можно отправить: ничего не сдано, черновик или преподаватель вернул на доработку.
    private var submittable: Bool {
        ["", "new", "draft", "reopened"].contains(status)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                EiosLoadContainer(state: state, retry: { await load(force: true) }) {
                    if let info { content(info) }
                }
            }
            .timoraScreenPadding()
            .padding(.top, state == .idle || state == .loading ? 0 : Timora.Spacing.l)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .refreshable { await load(force: true) }
        .timoraScreenBackground()
        .navigationTitle(fallbackTitle.isEmpty ? (info?.name ?? "Задание") : fallbackTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(course):\(cmid)") { await load(force: false) }
    }

    private func load(force: Bool) async {
        if !force, info != nil { return }
        if info == nil { state = .loading }
        do {
            let value = try await eios.assignment(course: course, cmid: cmid, force: force)
            guard !Task.isCancelled else { return }
            info = value
            state = .loaded
        } catch {
            guard !Task.isCancelled, info == nil else { return }
            state = .failed(EiosAPIError.describe(error))
        }
    }

    @ViewBuilder
    private func content(_ info: EiosAssignment) -> some View {
        EiosSummaryCard(caption: grading == "graded" ? "Оценено" : "Состояние", value: summary(info),
                        note: note(info), pill: pill(info))

        notices(info)

        if grading == "graded" || !info.grade.isEmpty || !info.feedback.isEmpty {
            result(info)
        }

        if !info.intro.isEmpty {
            EiosHTMLBlock(html: info.intro, course: course)
                .padding(Timora.Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
                .timoraCard(radius: Timora.Radius.medium)
        } else {
            Text("Условие задания — на сайте ЭИОС.")
                .font(Timora.Font.callout)
                .foregroundStyle(Timora.Color.inkSecondary)
        }

        if !info.files.isEmpty {
            TimoraSectionTitle(title: "Файлы задания", trailing: "\(info.files.count)")
                .padding(.top, Timora.Spacing.s)
            VStack(spacing: Timora.Spacing.s) {
                ForEach(info.files) { file in
                    EiosFileRow(file: file) { router.sheet = .file(file) }
                }
            }
        }

        if submittable {
            EiosNotice(text: "Ответ принимает сайт ЭИОС: он откроется поверх приложения, выходить из Timora не нужно.",
                       style: .neutral, icon: "info.circle")
            TimoraPrimaryButton(title: "Сдать работу", icon: "arrow.up.right.square") { router.openSite(site) }
        }
    }

    private func summary(_ info: EiosAssignment) -> String {
        if grading == "graded" { return info.grade.isEmpty ? "Оценено" : info.grade }
        switch status {
        case "submitted": return "Отправлено на проверку"
        case "draft": return "Черновик — не отправлен"
        case "reopened": return "Нужна повторная сдача"
        case "new": return "Не отправлено"
        default: return "Уточняем…"
        }
    }

    private func note(_ info: EiosAssignment) -> String {
        var parts: [String] = []
        if let work = eios.work?.items.first(where: { $0.cmid == cmid && $0.courseId == course }), !work.course.isEmpty {
            parts.append(work.course)
        }
        if info.due > 0 { parts.append("до \(EiosFormat.day(info.due))") }
        return parts.joined(separator: " · ")
    }

    private func pill(_ info: EiosAssignment) -> String {
        if grading == "graded" || !submittable { return "" }
        return task(info).isOverdue ? "просрочено" : ""
    }

    @ViewBuilder
    private func notices(_ info: EiosAssignment) -> some View {
        if let opens = task(info).opensDate, opens > .timoraNow {
            EiosNotice(text: "Задание откроется \(EiosFormat.day(info.opens)) — сейчас принять ответ нельзя.",
                       style: .neutral, icon: "clock")
        }
        if info.cutoff > 0, TimeInterval(info.cutoff) < Date.timoraNow.timeIntervalSince1970, submittable {
            EiosNotice(text: "Приём работ закрыт \(EiosFormat.day(info.cutoff)) — отправить ответ уже нельзя.",
                       style: .critical, icon: "lock")
        } else if task(info).isOverdue, submittable {
            EiosNotice(text: "Срок прошёл, но работу ещё принимают — лучше сдать как можно скорее.",
                       style: .critical, icon: "exclamationmark.triangle")
        }
        if status == "reopened" {
            EiosNotice(text: "Преподаватель вернул работу на доработку. Посмотрите комментарий и сдайте заново.",
                       style: .warning)
        }
        if status.isEmpty {
            EiosNotice(text: "ЭИОС не ответил о состоянии работы. Потяните экран вниз, чтобы обновить.",
                       style: .neutral, icon: "arrow.clockwise")
        }
    }

    private func task(_ info: EiosAssignment) -> CourseTask {
        CourseTask(id: "assign:\(cmid)", kind: "assign", title: "", due: info.due, opens: info.opens)
    }

    @ViewBuilder
    private func result(_ info: EiosAssignment) -> some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            Text("Результат")
                .font(Timora.Font.section)
                .foregroundStyle(Timora.Color.ink)
                .accessibilityAddTraits(.isHeader)
            if grading == "notgraded" {
                Text("Ещё не оценено")
                    .font(Timora.Font.callout)
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            if !info.feedback.isEmpty {
                Text("Комментарий преподавателя")
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(Timora.Color.inkSecondary)
                EiosHTMLBlock(html: info.feedback, course: course)
                    .padding(Timora.Spacing.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .timoraCard(radius: Timora.Radius.medium)
            }
        }
        .padding(.top, Timora.Spacing.s)
    }
}

// MARK: - Тест

/// Тест ЭИОС: условия, попытки и оценки. Попытка проходит в приложении (EiosAttemptView);
/// на сайт ведём только то, что показать сами не можем.
struct EiosQuizView: View {
    let course: Int
    let cmid: Int
    var fallbackTitle = ""
    @Environment(EiosRouter.self) private var router
    @State private var info: EiosQuizInfo?
    @State private var state: TimoraLoadState = .idle
    @State private var active: Active?
    @State private var asksPassword = false
    @State private var asksUnsupported = false
    @State private var starting = false
    @State private var password = ""
    @State private var failure: String?
    private let eios = EiosStore.shared

    /// Какую попытку открываем на весь экран.
    private struct Active: Identifiable {
        let id = UUID()
        let quiz: EiosQuiz
        let attempt: Int
        let page: Int
    }

    private var site: String { EiosFormat.site(mod: "quiz", cmid: cmid) }
    private var quiz: EiosQuiz { info?.quiz ?? EiosQuiz() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                EiosLoadContainer(state: state, retry: { await load(force: true) }) {
                    if let info { content(info) }
                }
            }
            .timoraScreenPadding()
            .padding(.top, state == .idle || state == .loading ? 0 : Timora.Spacing.l)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .refreshable { await load(force: true) }
        .timoraScreenBackground()
        .navigationTitle(fallbackTitle.isEmpty ? quiz.name : fallbackTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(course):\(cmid)") { await load(force: false) }
        .fullScreenCover(item: $active) { active in
            EiosAttemptView(quiz: active.quiz, name: quiz.name.isEmpty ? fallbackTitle : quiz.name,
                            attempt: active.attempt, startPage: active.page, password: password,
                            onFinished: finished)
                // Полный экран не наследует окружение раздела — навигация внутри текста нужна и там.
                .environment(router)
        }
        .alert("Пароль теста", isPresented: $asksPassword) {
            SecureField("Пароль", text: $password)
            Button("Отмена", role: .cancel) {}
            Button("Продолжить") { begin() }
        } message: {
            Text("Преподаватель задал пароль для этого теста. Его дают на занятии или пишут в курсе.")
        }
        .confirmationDialog("В приложении часть вопросов недоступна", isPresented: $asksUnsupported,
                            titleVisibility: .visible) {
            Button("Открыть тест на сайте ЭИОС") { router.openSite(site) }
            Button("Начать в приложении") { begin() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("В тесте есть вопросы, которые приложение показать не может (\(Self.names(info?.unsupported ?? []))). Их можно решить только на сайте.")
        }
        .alert("Не удалось начать попытку", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("ОК", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    /// Правила доступа Moodle, которые не повторяют строки «До», «Попытки» и «Время на попытку».
    static func otherRules(_ rules: [String]) -> [String] {
        let covered = ["попыт", "ограничение по времени", "откр", "закрыва", "время"]
        return rules.filter { rule in
            let lower = rule.lowercased()
            return !covered.contains { lower.contains($0) }
        }
    }

    /// Названия типов вопросов, которые приложение не показывает.
    static func names(_ kinds: [String]) -> String {
        let titles = ["ddimageortext": "перетаскивание по картинке", "ddmarker": "метки на рисунке",
                      "ordering": "расстановка по порядку", "drawlines": "соединение линиями"]
        return kinds.compactMap { titles[$0] }.joined(separator: ", ")
    }

    private func load(force: Bool) async {
        if !force, info != nil { return }
        if info == nil { state = .loading }
        do {
            let value = try await eios.quiz(course: course, cmid: cmid, force: force)
            guard !Task.isCancelled else { return }
            info = value
            state = .loaded
            if eios.debugAttempt {
                eios.debugAttempt = false
                start()
            }
        } catch {
            guard !Task.isCancelled, info == nil else { return }
            state = .failed(EiosAPIError.describe(error))
        }
    }

    @ViewBuilder
    private func content(_ info: EiosQuizInfo) -> some View {
        summary(info)
        notices(info)

        if !quiz.intro.isEmpty {
            EiosHTMLBlock(html: quiz.intro, course: course)
                .padding(Timora.Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
                .timoraCard(radius: Timora.Radius.medium)
        }

        TimoraSectionTitle(title: "Условия")
            .padding(.top, Timora.Spacing.s)
        EiosFactsCard(rows: facts(info))

        if !info.attempts.isEmpty {
            TimoraSectionTitle(title: "Попытки", trailing: "\(info.attempts.count)")
                .padding(.top, Timora.Spacing.s)
            VStack(spacing: Timora.Spacing.s) {
                ForEach(info.attempts.reversed()) { attempt in
                    Button {
                        if attempt.isOpen {
                            continueAttempt(attempt)
                        } else if info.canReview {
                            router.path.append(.review(course: course, cmid: cmid, quiz: info.quiz.id, attempt: attempt.id))
                        }
                    } label: {
                        EiosAttemptRow(attempt: attempt, canOpen: attempt.isOpen || info.canReview)
                    }
                    .buttonStyle(.timoraPressable)
                    .disabled(!(attempt.isOpen || info.canReview))
                }
            }
        }

        action(info)
    }

    private func summary(_ info: EiosQuizInfo) -> some View {
        let finished = info.attempts.filter { $0.state == "finished" }
        let value: String
        let caption: String
        if info.inProgress != nil {
            caption = "Продолжите с того же места"
            value = "Попытка не завершена"
        } else if let best = info.best {
            caption = "Лучшая оценка"
            value = EiosFormat.grade(best)
        } else if !finished.isEmpty {
            caption = "Попытки сданы"
            value = "Оценки пока нет"
        } else {
            caption = "Тест ещё не начат"
            value = "Нет попыток"
        }
        var note = "из \(EiosFormat.grade(quiz.maxGrade))"
        if !quiz.gradeMethod.isEmpty { note += " · " + quiz.gradeMethod.lowercased() }
        var pill = ""
        if quiz.attemptsAllowed > 0 {
            let left = quiz.attemptsAllowed - finished.count
            pill = "осталось \(left) \(TimoraPlural.pick(left, "попытка", "попытки", "попыток"))"
        }
        return EiosSummaryCard(caption: caption, value: value, note: note, pill: pill)
    }

    private func facts(_ info: EiosQuizInfo) -> [(label: String, value: String, tint: Color)] {
        var rows: [(label: String, value: String, tint: Color)] = []
        if quiz.closes > 0 {
            let overdue = TimeInterval(quiz.closes) < Date.timoraNow.timeIntervalSince1970
            rows.append(("До", EiosFormat.day(quiz.closes), overdue ? Timora.Color.critical : Timora.Color.ink))
        }
        if quiz.opens > 0 {
            rows.append(("Откроется", EiosFormat.day(quiz.opens), Timora.Color.ink))
        }
        let limit = EiosFormat.duration(quiz.timeLimit)
        rows.append(("Время на попытку", limit.isEmpty ? "без ограничения" : limit, Timora.Color.ink))
        rows.append(("Попытки", EiosFormat.attempts(quiz.attemptsAllowed), Timora.Color.ink))
        if !quiz.gradeMethod.isEmpty { rows.append(("В зачёт идёт", quiz.gradeMethod, Timora.Color.ink)) }
        rows.append(("Оценка", "из \(EiosFormat.grade(quiz.maxGrade))", Timora.Color.ink))
        if info.needsPassword { rows.append(("Вход", "по паролю", Timora.Color.ink)) }
        if quiz.sequential { rows.append(("Порядок", "по очереди, назад нельзя", Timora.Color.ink)) }
        // Сроки, попытки и время уже названы выше строками выше — оставляем только остальные правила.
        let rest = Self.otherRules(info.rules)
        if !rest.isEmpty {
            rows.append(("Правила", rest.joined(separator: "; "), Timora.Color.inkSecondary))
        }
        return rows
    }

    @ViewBuilder
    private func notices(_ info: EiosQuizInfo) -> some View {
        if info.sebRequired {
            EiosNotice(text: "Преподаватель требует безопасный браузер — попытку можно пройти только на сайте ЭИОС.",
                       style: .critical, icon: "lock")
        }
        if !info.reasons.isEmpty, info.inProgress == nil {
            EiosNotice(text: info.reasons.joined(separator: " "), style: .neutral, icon: "lock")
        }
        if !info.unsupported.isEmpty {
            EiosNotice(text: "Есть вопросы, которые приложение не покажет: \(Self.names(info.unsupported)). Остальные можно решить здесь.",
                       style: .warning, icon: "exclamationmark.triangle")
        }
        if quiz.hasQuestions == false {
            EiosNotice(text: "В тесте пока нет вопросов.", style: .neutral)
        }
    }

    @ViewBuilder
    private func action(_ info: EiosQuizInfo) -> some View {
        if info.inProgress != nil {
            TimoraPrimaryButton(title: "Продолжить попытку", icon: "play.fill") { start() }
                .padding(.top, Timora.Spacing.s)
        } else if info.canAttempt, !info.sebRequired {
            TimoraPrimaryButton(title: "Начать попытку", icon: "play.fill", isLoading: starting) { start() }
                .padding(.top, Timora.Spacing.s)
        }
        if info.sebRequired || (!info.reasons.isEmpty && info.inProgress == nil) {
            EiosSiteButton(title: "Открыть тест на сайте ЭИОС", site: site)
        }
    }

    private func start() {
        guard let info, !starting else { return }
        if let open = info.inProgress {
            continueAttempt(id: open, page: info.inProgressPage)
            return
        }
        if !info.unsupported.isEmpty {
            asksUnsupported = true
            return
        }
        begin()
    }

    private func continueAttempt(_ attempt: EiosAttempt) {
        continueAttempt(id: attempt.id, page: attempt.page)
    }

    private func continueAttempt(id: Int, page: Int) {
        active = Active(quiz: quiz, attempt: id, page: page)
    }

    /// Начать новую попытку: сначала пароль, если тест его требует.
    private func begin() {
        guard let info else { return }
        if info.needsPassword, password.isEmpty {
            asksPassword = true
            return
        }
        starting = true
        Task {
            defer { starting = false }
            do {
                let id = try await eios.startAttempt(quiz: info.quiz.id, password: password)
                active = Active(quiz: info.quiz, attempt: id, page: 0)
            } catch let error as EiosAPIError {
                if error.code == "needpassword" {
                    password = ""
                    asksPassword = true
                } else {
                    failure = error.message
                }
            } catch {
                failure = EiosAPIError.describe(error)
            }
        }
    }

    /// Попытка завершена: состояние теста и список работ перечитываем.
    private func finished() {
        password = ""
        eios.quizChanged(course: course, cmid: cmid)
        Task {
            await load(force: true)
            await eios.workChanged()
        }
    }
}

/// Попытка в списке: номер, состояние, дата и оценка.
private struct EiosAttemptRow: View {
    let attempt: EiosAttempt
    var canOpen = true

    private var subtitle: String {
        var parts = [attempt.start > 0 ? EiosFormat.moment(attempt.start) : ""]
        if !attempt.stateName.isEmpty { parts.append(attempt.stateName) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: Timora.Spacing.m + 2) {
            VStack(alignment: .leading, spacing: 2.5) {
                Text("Попытка \(attempt.number)")
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                Text(subtitle)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            Spacer(minLength: Timora.Spacing.s)
            if attempt.isOpen {
                TimoraBadge(text: "продолжить", style: .warning)
            } else if let grade = attempt.grade {
                Text(EiosFormat.grade(grade))
                    .font(Timora.Font.cardTitle)
                    .monospacedDigit()
                    .foregroundStyle(Timora.Color.ink)
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(canOpen ? Timora.Color.inkTertiary : Timora.Color.border)
            }
        }
        .padding(.horizontal, Timora.Spacing.l - 2)
        .padding(.vertical, Timora.Spacing.m)
        .frame(minHeight: Timora.Size.row)
        .contentShape(Rectangle())
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Разбор попытки

/// Прошлую попытку открываем из списка: загрузка и разбор.
struct EiosReviewScreen: View {
    let course: Int
    let cmid: Int
    /// Идентификатор теста (не элемента курса) — тот же, что в попытках.
    let quiz: Int
    let attempt: Int
    @State private var review: EiosReview?
    @State private var state: TimoraLoadState = .idle
    private let eios = EiosStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                if let review {
                    EiosReviewView(review: review, title: "Попытка")
                } else if case .failed(let message) = state {
                    TimoraErrorState(message: message) { Task { await load() } }
                        .padding(.top, Timora.Spacing.xxl)
                } else {
                    VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                        Text("Открываем разбор…")
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.inkTertiary)
                        TimoraSkeletonList(count: 2)
                    }
                    .padding(.top, Timora.Spacing.l)
                }
            }
            .timoraScreenPadding()
            .padding(.top, Timora.Spacing.l)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .refreshable { await load() }
        .timoraScreenBackground()
        .navigationTitle("Разбор попытки")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(course):\(cmid):\(attempt)") { await load() }
    }

    private func load() async {
        do {
            let value = try await eios.review(quiz: quiz, attempt: attempt)
            guard !Task.isCancelled else { return }
            review = value
            state = .loaded
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(EiosAPIError.describe(error))
        }
    }
}

/// Результат попытки: оценка, комментарии и вопросы с верными ответами.
struct EiosReviewView: View {
    let review: EiosReview
    let title: String
    /// В полном экране после завершения попытки — кнопка «Готово».
    var onDone: (() -> Void)? = nil

    var body: some View {
        if review.canReview == false {
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                EiosNotice(text: review.message.isEmpty ? "Преподаватель пока закрыл просмотр попытки." : review.message,
                           style: .neutral, icon: "lock")
                if let onDone { TimoraPrimaryButton(title: "Готово", icon: "checkmark") { onDone() } }
            }
        } else {
            details
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            EiosSummaryCard(caption: "Результат попытки", value: review.grade.isEmpty ? "—" : review.grade,
                            note: period, pill: statePill)

            ForEach(Array(review.feedback.enumerated()), id: \.offset) { _, item in
                if !item.html.isEmpty {
                    VStack(alignment: .leading, spacing: Timora.Spacing.s) {
                        if !item.title.isEmpty {
                            Text(item.title)
                                .font(Timora.Font.section)
                                .foregroundStyle(Timora.Color.ink)
                        }
                        EiosHTMLBlock(html: item.html)
                            .padding(Timora.Spacing.l)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .timoraCard(radius: Timora.Radius.medium)
                    }
                }
            }

            if !review.questions.isEmpty {
                TimoraSectionTitle(title: "Вопросы", trailing: "\(review.questions.count)")
                    .padding(.top, Timora.Spacing.s)
                ForEach(Array(review.questions.enumerated()), id: \.offset) { _, question in
                    EiosReviewQuestionCard(question: question)
                }
            }

            if let onDone {
                TimoraPrimaryButton(title: "Готово", icon: "checkmark", action: onDone)
                    .padding(.top, Timora.Spacing.s)
            }
        }
    }

    private var period: String {
        let start = review.start > 0 ? EiosFormat.moment(review.start) : ""
        let end = review.finish > 0 ? EiosFormat.time(Date(timeIntervalSince1970: TimeInterval(review.finish))) : ""
        return [start, end.isEmpty ? "" : "– \(end)"].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private var statePill: String {
        switch review.state {
        case "finished": return ""
        case "abandoned": return "не отправлена"
        case "overdue": return "время вышло"
        default: return review.state
        }
    }
}

/// Вопрос в разборе: номер, баллы, текст с правильным ответом и пояснением.
private struct EiosReviewQuestionCard: View {
    let question: EiosReviewQuestion

    private var marks: String {
        var parts: [String] = []
        if let mark = question.mark { parts.append(EiosFormat.points(mark)) }
        if let max = question.maxMark, max > 0 { parts.append("из \(EiosFormat.points(max))") }
        return parts.joined(separator: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            HStack(alignment: .firstTextBaseline, spacing: Timora.Spacing.s) {
                Text("Вопрос \(question.number ?? "—")")
                    .font(Timora.Font.overline)
                    .tracking(0.6)
                    .foregroundStyle(Timora.Color.inkSecondary)
                Spacer(minLength: Timora.Spacing.s)
                if !marks.isEmpty {
                    Text(marks)
                        .font(Timora.Font.captionStrong)
                        .foregroundStyle(Timora.Color.ink)
                        .monospacedDigit()
                }
            }
            EiosHTMLBlock(html: question.html)
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
    }
}
