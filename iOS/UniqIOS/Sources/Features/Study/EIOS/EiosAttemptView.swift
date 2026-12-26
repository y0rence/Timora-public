import SwiftUI

/// Логика прохождения теста ЭИОС без SwiftUI: фазы, страницы, ответы, пароль и время.
/// Экран (`EiosAttemptView`) только показывает это состояние. Запросы по умолчанию идут через
/// общий `EiosStore.shared`, а в тестах подставляются заглушки — так сценарии «пароль спросили
/// повторно», «время вышло во время сохранения» и «сохранение при выходе» проверяются без сети.
@MainActor
@Observable
final class EiosAttemptFlow {
    enum Phase: Equatable {
        case loading
        case ready
        case saving
        case review
        case failed(String)
    }

    struct SaveRequest {
        let quiz: Int
        let attempt: Int
        let data: [[String: String]]
        let finish: Bool
        let timeup: Bool
        let goto: Int
        let password: String
    }

    struct PageRequest {
        let quiz: Int
        let attempt: Int
        let page: Int
        let password: String
    }

    typealias Save = (SaveRequest) async throws -> EiosSaveResponse
    typealias LoadPage = (PageRequest) async throws -> EiosAttemptPage

    let quizID: Int
    let attemptID: Int
    let startPage: Int
    let sequential: Bool
    /// Все тексты страницы: экран показывает их в карточках, отсюда собираются ответы.
    let controller = EiosWebController()
    private let readAnswers: (Int) async throws -> [[String: String]]
    private let save: Save
    private let loadPage: LoadPage
    /// Попытка закрыта (разбор показан или студент вышел) — экран закрывается.
    var onFinished: () -> Void = {}

    private(set) var phase: Phase = .loading
    private(set) var page: EiosAttemptPage?
    private(set) var review: EiosReview?
    /// Когда сервер показал страницу: таймер считается от него, расхождение часов не сбивает.
    private(set) var receivedAt = Date.timoraNow
    var failure: String?
    var leaveFailure: String?
    var asksPassword = false
    var asksFinish = false
    var asksLeave = false
    /// Пароль теста: экран привязывает поле ввода, запросы подставляют текущее значение.
    var password = ""
    /// Время вышло во время сохранения или при открытом пароле: дожимаем отправку, когда фаза вернётся в .ready.
    private(set) var pendingExpiration = false
    /// Повторная отправка тех же ответов после ввода пароля — без перезагрузки страницы.
    var passwordRetry: (() async -> Void)?

    /// Время попытки вышло: Moodle ждёт отправки с признаком timeup.
    var overdue: Bool { page?.attempt.state == "overdue" }

    init(quizID: Int, attempt: Int, startPage: Int = 0, password: String = "", sequential: Bool = false,
         readAnswers: ((Int) async throws -> [[String: String]])? = nil,
         save: @escaping Save = { try await EiosStore.shared.save(quiz: $0.quiz, attempt: $0.attempt, data: $0.data,
                                                                   finish: $0.finish, timeup: $0.timeup,
                                                                   goto: $0.goto, password: $0.password) },
         loadPage: @escaping LoadPage = { try await EiosStore.shared.attemptPage(quiz: $0.quiz, attempt: $0.attempt,
                                                                                 page: $0.page, password: $0.password) }) {
        self.quizID = quizID
        self.attemptID = attempt
        self.startPage = startPage
        self.sequential = sequential
        self.password = password
        self.readAnswers = readAnswers ?? { [controller] count in try await controller.answers(expecting: count) }
        self.save = save
        self.loadPage = loadPage
    }

    /// Попытка из раздела «Задания и тесты»: обычный путь через общий EiosStore.
    convenience init(quiz: EiosQuiz, attempt: Int, startPage: Int, password: String) {
        self.init(quizID: quiz.id, attempt: attempt, startPage: startPage, password: password, sequential: quiz.sequential)
    }

    // MARK: Действия

    func load(_ number: Int) async {
        phase = .loading
        do {
            let value = try await loadPage(PageRequest(quiz: quizID, attempt: attemptID, page: number, password: password))
            guard !Task.isCancelled else { return }
            page = value
            receivedAt = .timoraNow
            enterReady()
        } catch let error as EiosAPIError where error.code == "needpassword" {
            password = ""
            asksPassword = true
        } catch {
            if !Task.isCancelled { phase = .failed(EiosAPIError.describe(error)) }
        }
    }

    /// Сохраняет ответы страницы; goto >= 0 — сразу открыть ту страницу, finish — завершить.
    func submit(finish: Bool, timeup: Bool = false, goto: Int = -1, extra: [[String: String]] = []) async {
        guard phase == .ready, let current = page else { return }
        phase = .saving
        do {
            let answers = try await readAnswers(current.questions.count) + extra
            await send(answers, current: current, finish: finish, timeup: timeup, goto: goto)
        } catch {
            enterReady()
            if !Task.isCancelled { failure = EiosAPIError.describe(error) }
        }
    }

    private func send(_ answers: [[String: String]], current: EiosAttemptPage, finish: Bool,
                      timeup: Bool, goto: Int) async {
        phase = .saving
        do {
            let result = try await save(SaveRequest(quiz: quizID, attempt: attemptID, data: answers, finish: finish,
                                                    timeup: timeup, goto: goto, password: password))
            if finish {
                guard let review = result.review else {
                    // ЭИОС не завершил попытку (например, время уже вышло) — показываем текущее состояние.
                    await load(current.attempt.page)
                    return
                }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                self.review = review
                phase = .review
            } else if let next = result.page {
                if next.attempt.page != current.attempt.page { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                page = next
                receivedAt = .timoraNow
                enterReady()
            } else {
                await load(goto >= 0 ? goto : current.attempt.page)
            }
        } catch let error as EiosAPIError where error.code == "needpassword" {
            // Страница не перемонтируется: введённые ответы остаются в WebView и уходят повторно.
            password = ""
            passwordRetry = { [weak self] in
                await self?.send(answers, current: current, finish: finish, timeup: timeup, goto: goto)
            }
            asksPassword = true
            enterReady()
        } catch {
            // Ответы остаются на странице — студент может нажать ещё раз.
            if !Task.isCancelled { enterReady() }
            failure = EiosAPIError.describe(error)
        }
    }

    /// «Продолжить» после пароля: повторная отправка собранных ответов или обычная загрузка страницы.
    func continueAfterPassword() async {
        if let retry = passwordRetry {
            passwordRetry = nil
            await retry()
        } else {
            await load(page?.attempt.page ?? startPage)
        }
    }

    func next() {
        guard let page, phase == .ready else { return }
        if overdue { finish() }
        else if page.attempt.nextPage >= 0 { go(to: page.attempt.nextPage) }
        else { asksFinish = true }
    }

    func back() {
        guard let page else { return }
        go(to: page.attempt.page - 1)
    }

    func go(to index: Int) {
        guard let page, phase == .ready else { return }
        // В последовательном режиме Moodle не отдаёт пройденные страницы.
        if sequential, index < page.attempt.page { return }
        guard index >= 0, index != page.attempt.page else { return }
        Task { await submit(finish: false, goto: index) }
    }

    func finish() {
        Task { await submit(finish: true) }
    }

    func timeUp() {
        guard phase == .ready, !asksPassword else {
            pendingExpiration = phase == .saving || asksPassword
            return
        }
        pendingExpiration = false
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        Task { await submit(finish: true, timeup: true) }
    }

    func leave() {
        switch phase {
        case .review, .failed, .loading:
            // Попытка уже начата на сервере — к ней можно вернуться из экрана теста.
            onFinished()
        default:
            asksLeave = true
        }
    }

    /// Перед выходом сохраняем ответы — попытка остаётся начатой, и к ней вернёшься с того же места.
    /// Фаза .saving до первого await: пока сохранение идёт, время, переходы и новая отправка отклоняются.
    func saveAndLeave() async {
        guard phase == .ready, let page else { return }
        phase = .saving
        do {
            let answers = try await readAnswers(page.questions.count)
            _ = try await save(SaveRequest(quiz: quizID, attempt: attemptID, data: answers, finish: false,
                                           timeup: false, goto: -1, password: password))
            onFinished()
        } catch {
            enterReady()
            if !Task.isCancelled {
                leaveFailure = "ЭИОС не принял ответы: \(EiosAPIError.describe(error)) Попытка останется начатой, но ответы этой страницы могут не сохраниться."
            }
        }
    }

    /// Фаза вернулась в .ready: если время успело выйти во время сохранения — дожимаем отправку.
    /// Раньше за этим следил onChange(of: phase) экрана, теперь состояние меняется в одном месте.
    private func enterReady() {
        phase = .ready
        if pendingExpiration, !asksPassword { timeUp() }
    }
}

/// Прохождение теста ЭИОС — на весь экран, не выходя из приложения. Вопросы показывает WebView
/// (разметка Moodle в оформлении Timora), ответы собираются с полей и сохраняются через сервер
/// Timora; переход между страницами, завершение по кнопке и по таймеру, разбор — здесь же.
struct EiosAttemptView: View {
    let quiz: EiosQuiz
    let name: String
    let attempt: Int
    let startPage: Int
    let onFinished: () -> Void

    @State private var flow: EiosAttemptFlow
    @State private var site: Site?
    @State private var file: EiosFile?
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let eios = EiosStore.shared

    private struct Site: Identifiable {
        let id = UUID()
        let url: URL
    }

    init(quiz: EiosQuiz, name: String, attempt: Int, startPage: Int, password: String,
         onFinished: @escaping () -> Void) {
        self.quiz = quiz
        self.name = name
        self.attempt = attempt
        self.startPage = startPage
        self.onFinished = onFinished
        let flow = EiosAttemptFlow(quiz: quiz, attempt: attempt, startPage: startPage, password: password)
        flow.onFinished = onFinished
        _flow = State(initialValue: flow)
    }

    var body: some View {
        dialogs
            .task { await flow.load(startPage) }
    }

    /// Экран + системные окна; alert и dialog разбиты на группы, чтобы выражение оставалось читаемым.
    private var dialogs: some View {
        sheets
            .alert("Пароль теста", isPresented: Binding(get: { flow.asksPassword }, set: { flow.asksPassword = $0 })) {
                SecureField("Пароль", text: Binding(get: { flow.password }, set: { flow.password = $0 }))
                Button("Закрыть тест", role: .cancel) { onFinished() }
                Button("Продолжить") { Task { await flow.continueAfterPassword() } }
            } message: {
                Text("ЭИОС просит пароль теста ещё раз — его дают на занятии или пишут в курсе.")
            }
            .alert("Ответы не сохранились", isPresented: Binding(get: { flow.failure != nil },
                                                                set: { if !$0 { flow.failure = nil } })) {
                Button("ОК", role: .cancel) {}
            } message: {
                Text(flow.failure ?? "")
            }
            .alert("Выйти без сохранения?", isPresented: Binding(get: { flow.leaveFailure != nil },
                                                                set: { if !$0 { flow.leaveFailure = nil } })) {
                Button("Остаться", role: .cancel) {}
                Button("Выйти", role: .destructive) { onFinished() }
            } message: {
                Text(flow.leaveFailure ?? "")
            }
            .confirmationDialog("Завершить попытку?", isPresented: Binding(get: { flow.asksFinish },
                                                                          set: { flow.asksFinish = $0 }),
                                titleVisibility: .visible) {
                Button("Завершить попытку") { Task { await flow.submit(finish: true) } }
                Button("Продолжить решать", role: .cancel) {}
            } message: {
                Text(finishMessage)
            }
            .confirmationDialog("Выйти из теста?", isPresented: Binding(get: { flow.asksLeave },
                                                                       set: { flow.asksLeave = $0 }),
                                titleVisibility: .visible) {
                Button("Продолжить решать", role: .cancel) {}
                Button("Выйти") { Task { await flow.saveAndLeave() } }
            } message: {
                Text("Ответы сохранятся, а попытка останется начатой — к ней можно вернуться с этого же места, пока идёт время.")
            }
    }

    private var sheets: some View {
        screens
            .sheet(item: $site) { TimoraSafariView(url: $0.url).ignoresSafeArea() }
            .sheet(item: $file) { item in
                NavigationStack { EiosFileView(file: item) { file = nil } }
            }
    }

    private var screens: some View {
        ZStack {
            Timora.Color.background.ignoresSafeArea()
            switch flow.phase {
            case .review:
                if let review = flow.review { reviewScreen(review) }
            case .failed(let message):
                failedScreen(message)
            default:
                attemptScreen
            }
        }
    }

    // MARK: Экран попытки

    private var attemptScreen: some View {
        VStack(spacing: 0) {
            topBar
            if let page = flow.page {
                questions(page)
                controls(page)
            } else {
                // Первая страница ещё едет: заглушка повторяет будущий вопрос.
                ScrollView {
                    VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                        Text("Открываем вопросы…")
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.inkTertiary)
                        TimoraSkeletonList(count: 3)
                    }
                    .padding(.horizontal, Timora.Spacing.l)
                    .padding(.top, Timora.Spacing.m)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Загрузка")
            }
        }
        .overlay {
            // Следующая страница: прежняя гаснет, на её месте — заглушка, пока едут новые вопросы.
            if flow.phase == .loading, flow.page != nil {
                ZStack {
                    Timora.Color.background.opacity(0.94).ignoresSafeArea()
                    ScrollView {
                        TimoraSkeletonList(count: 3)
                            .padding(.horizontal, Timora.Spacing.l)
                            .padding(.top, Timora.Spacing.l)
                    }
                    .allowsHitTesting(true)
                }
                .transition(.opacity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Загрузка")
            }
        }
        .animation(.easeOut(duration: 0.18), value: flow.phase == .loading)
    }

    private var topBar: some View {
        HStack(spacing: Timora.Spacing.m) {
            Button { flow.leave() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Timora.Color.ink)
                    .frame(width: Timora.Size.icon, height: Timora.Size.icon)
                    .background(Timora.Color.surface, in: Circle())
                    .overlay(Circle().strokeBorder(Timora.Color.border, lineWidth: 1))
            }
            .buttonStyle(.timoraPressable)
            .accessibilityLabel("Выйти из теста")

            VStack(spacing: 1) {
                Text(name)
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(1)
                if let page = flow.page {
                    Text("Страница \(page.attempt.page + 1) из \(page.attempt.pages)")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .monospacedDigit()
                }
            }
            Spacer(minLength: Timora.Spacing.s)
            timer
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
    }

    /// Сколько осталось, — по часам сервера: расхождение с телефоном не сбивает таймер.
    private func remaining(_ now: Date) -> Int {
        guard let page = flow.page, page.endTime > 0 else { return 0 }
        return page.endTime - (page.now + Int(now.timeIntervalSince(flow.receivedAt)))
    }

    @ViewBuilder
    private var timer: some View {
        if let page = flow.page, page.endTime > 0 {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = max(0, remaining(context.date))
                let urgent = left < 60
                Text(EiosFormat.clock(left))
                    .font(Timora.Font.calloutStrong)
                    .monospacedDigit()
                    .foregroundStyle(urgent ? Timora.Color.critical : Timora.Color.ink)
                    .padding(.horizontal, Timora.Spacing.m)
                    .frame(height: 28)
                    .background(Timora.Color.surface, in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(urgent ? Timora.Color.critical.opacity(0.45) : Timora.Color.border, lineWidth: 1)
                    }
                    .scaleEffect(urgent && pulse && !reduceMotion ? 1.06 : 1)
                    .animation(urgent && !reduceMotion ? .easeInOut(duration: 0.7).repeatForever(autoreverses: true) : .default,
                               value: pulse)
                    .onAppear { pulse = true }
                    .onChange(of: left, initial: true) { _, value in
                        if value <= 0 { flow.timeUp() }
                    }
                    .accessibilityLabel("Осталось \(EiosFormat.clock(left))")
            }
        }
    }

    private func questions(_ page: EiosAttemptPage) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                    Color.clear.frame(height: 0).id("top")
                    ForEach(Array(page.messages.enumerated()), id: \.offset) { _, message in
                        EiosNotice(text: message, style: .neutral, icon: "info.circle")
                    }
                    if flow.overdue {
                        EiosNotice(text: "Время на попытку вышло. Отправьте то, что успели.",
                                   style: .critical, icon: "exclamationmark.triangle")
                    }
                    ForEach(Array(page.questions.enumerated()), id: \.offset) { index, question in
                        EiosQuestionCard(
                            question: question,
                            controller: flow.controller,
                            onLink: handle,
                            onUnsupported: {
                                if let url = URL(string: EiosFormat.site(mod: "quiz", cmid: quiz.cmid)) { site = Site(url: url) }
                            },
                            onFocus: {
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                                    proxy.scrollTo("q\(index)", anchor: .top)
                                }
                            },
                            about: name,
                            opensTutor: eios.debugTutor && question.slot == page.questions.first?.slot
                        )
                        .id("q\(index)")
                    }
                    // Последняя страница: снизу остаётся место, чтобы вопрос не уходил под панель.
                    Color.clear.frame(height: Timora.Spacing.s).id("bottom")
                }
                .padding(.horizontal, Timora.Spacing.l)
                .padding(.top, Timora.Spacing.s)
                .padding(.bottom, Timora.Spacing.l)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: page.attempt.page) { _, _ in
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                proxy.scrollTo("top", anchor: .top)
            }
        }
    }

    private func controls(_ page: EiosAttemptPage) -> some View {
        VStack(spacing: Timora.Spacing.m) {
            navGrid(page)
            HStack(spacing: Timora.Spacing.m) {
                if page.attempt.page > 0, !quiz.sequential, !flow.overdue {
                    TimoraSecondaryButton(title: "Назад", icon: "chevron.left", action: { flow.back() })
                }
                TimoraPrimaryButton(
                    title: flow.overdue ? "Отправить ответы" : (page.attempt.nextPage >= 0 ? "Далее" : "Завершить попытку"),
                    icon: flow.overdue ? "arrow.up.doc" : (page.attempt.nextPage >= 0 ? "chevron.right" : "checkmark"),
                    isLoading: flow.phase == .saving,
                    action: { flow.next() }
                )
            }
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.top, Timora.Spacing.m)
        .padding(.bottom, Timora.Spacing.s)
        .background(.regularMaterial)
    }

    /// Номера вопросов всех страниц: заполненные — тёмные, текущая страница — в обводке.
    private func navGrid(_ page: EiosAttemptPage) -> some View {
        let answered = page.nav.filter(\.answered).count
        return VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            HStack(spacing: Timora.Spacing.s) {
                Text("Отвечено \(answered) из \(page.nav.count)")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .monospacedDigit()
                Spacer(minLength: Timora.Spacing.s)
                if quiz.sequential {
                    Text("По очереди, назад нельзя")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkTertiary)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 38), spacing: 6)], spacing: 6) {
                ForEach(page.nav) { item in
                    navItem(item, page: page)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func navItem(_ item: EiosNav, page: EiosAttemptPage) -> some View {
        let current = item.page == page.attempt.page
        let reachable = !quiz.sequential || item.page >= page.attempt.page
        return Button {
            flow.go(to: item.page)
        } label: {
            Text(item.number ?? "·")
                .font(Timora.Font.captionStrong)
                .monospacedDigit()
                .foregroundStyle(item.answered ? Timora.Color.onInk : Timora.Color.inkSecondary)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(item.answered ? Timora.Color.ink : Timora.Color.surface,
                            in: RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
                .overlay {
                    if current {
                        RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous)
                            .strokeBorder(Timora.Color.ink, lineWidth: item.answered ? 0 : 1.5)
                    } else if !item.answered {
                        RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous)
                            .strokeBorder(Timora.Color.border, lineWidth: 1)
                    }
                }
        }
        .buttonStyle(.plain)
        .disabled(!reachable || flow.overdue)
        .accessibilityLabel("Вопрос \(item.number ?? ""), страница \(item.page + 1)")
        .accessibilityValue(item.answered ? "отвечен" : "не отвечен")
    }

    // MARK: Разбор и ошибки

    private func reviewScreen(_ review: EiosReview) -> some View {
        ScrollView {
            EiosReviewView(review: review, title: name, onDone: onFinished)
                .padding(.horizontal, Timora.Spacing.l)
                .padding(.top, Timora.Spacing.l)
                .padding(.bottom, Timora.Spacing.xxl)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            Color.clear.frame(height: 0).background(.regularMaterial)
        }
    }

    private func failedScreen(_ message: String) -> some View {
        ScrollView {
            VStack(spacing: Timora.Spacing.l) {
                TimoraErrorState(message: message) {
                    Task { await flow.load(flow.page?.attempt.page ?? startPage) }
                }
                TimoraSecondaryButton(title: "Закрыть тест", icon: "xmark") { onFinished() }
                Text("Попытка остаётся начатой — к ней можно вернуться с того же места.")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .multilineTextAlignment(.center)
            }
            .timoraScreenPadding()
            .padding(.top, Timora.Spacing.xxl)
        }
    }

    private var finishMessage: String {
        guard let page = flow.page else { return "После завершения изменить ответы нельзя." }
        let answered = page.nav.filter(\.answered).count
        return "Отвечено \(answered) из \(page.nav.count) вопросов. После завершения изменить ответы нельзя."
    }

    // MARK: Действия

    private func handle(_ link: EiosLink) {
        switch link {
        case .submit(let name):
            // «Проверить» в вопросе: сохраняем страницу с этим полем и показываем её же с результатом.
            Task { await flow.submit(finish: false, goto: flow.page?.attempt.page ?? startPage, extra: [[name: "1"]]) }
        case .file(let href, let title):
            guard let url = EiosAPI.resolve(href) else { return }
            file = EiosFile(name: title.isEmpty ? "Файл" : title, url: url.absoluteString)
        case .module(let cm, let mod):
            if let url = URL(string: EiosFormat.site(mod: mod, cmid: cm)) { site = Site(url: url) }
        case .course(let id):
            if let url = URL(string: "https://eios.sibsutis.ru/course/view.php?id=\(id)") { site = Site(url: url) }
        case .external(let href):
            if let url = URL(string: href), ["https", "http"].contains(url.scheme ?? "") { site = Site(url: url) }
        }
    }
}

/// Вопрос попытки: номер и баллы — нативно, текст и поля ответа — WebView в стиле Timora.
private struct EiosQuestionCard: View {
    let question: EiosQuestion
    let controller: EiosWebController
    let onLink: (EiosLink) -> Void
    let onUnsupported: () -> Void
    let onFocus: () -> Void
    /// Название теста: наставнику нужна тема, к которой относится вопрос.
    var about = ""
    /// Отладочная ссылка: подсказка к первому вопросу открывается сама.
    var opensTutor = false
    @State private var height: CGFloat = 0
    @State private var asksTutor = false
    @State private var openedAutomatically = false
    @Environment(AppStore.self) private var store
    private let eios = EiosStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var head: String { "Вопрос \(question.number ?? String(question.slot))" }

    /// Подсказка Mind — когда её включили в настройках (на отладочном экране видна всегда); заблокированному вопросу не бывает.
    private var showsTutor: Bool { !question.blocked && (store.mindTutorEnabled || eios.debugTutor) }

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            HStack(alignment: .firstTextBaseline, spacing: Timora.Spacing.s) {
                Text(head)
                    .font(Timora.Font.overline)
                    .tracking(0.6)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Timora.Spacing.s)
                if showsTutor { tutorButton }
                if let mark = question.maxMark, mark > 0 {
                    Text(EiosFormat.points(mark))
                        .font(Timora.Font.captionStrong)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .monospacedDigit()
                }
            }
            if question.blocked {
                EiosNotice(text: "Вопрос откроется, когда вы ответите на предыдущий.", style: .neutral, icon: "lock")
            }
            if !question.supported {
                EiosNotice(text: "Этот вопрос можно решить только на сайте ЭИОС — здесь он недоступен.",
                           style: .warning, icon: "safari")
                Button("Открыть тест на сайте ЭИОС", action: onUnsupported)
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .buttonStyle(.plain)
            }
            EiosHTMLView(html: question.html, fill: false, interactive: question.supported,
                         height: $height, controller: controller, onLink: onLink, onFocus: onFocus)
                .frame(height: max(height, 12))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: height)
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.medium)
        .sheet(isPresented: $asksTutor) { tutorSheet }
        .onAppear {
            // Один раз за показ попытки: смена страницы заново спрашивает тот же вопрос.
            if opensTutor, !openedAutomatically {
                openedAutomatically = true
                asksTutor = true
            }
        }
    }

    // MARK: Подсказка Mind

    /// Знак Mind и подпись — в одну строку с номером вопроса.
    private var tutorButton: some View {
        Button { asksTutor = true } label: {
            HStack(spacing: 5) {
                Image("MindMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 15, height: 12)
                Text("Подсказка")
                    .font(Timora.Font.captionStrong)
            }
            .foregroundStyle(Timora.Color.ink)
            .padding(.horizontal, Timora.Spacing.m)
            .frame(height: 28)
            .background(Timora.Color.surface, in: Capsule())
            .overlay { Capsule().strokeBorder(Timora.Color.border, lineWidth: 1) }
        }
        .buttonStyle(.timoraPressable)
        .accessibilityLabel("Подсказка Mind к \(head.lowercased())")
        .accessibilityHint("Объяснит тему и подскажет, как рассуждать, не называя ответ")
    }

    private var tutorSheet: some View {
        let request = MindTutorQuestion.make(from: question.html)
        return MindTutorSheet(question: request.question, options: request.options, about: about)
    }
}
