import SwiftUI

// MARK: - Навигация раздела

/// Куда можно перейти внутри раздела ЭИОС. Один тип — все переходы в «стеке» раздела:
/// так ссылка из любого материала открывает следующий экран в приложении.
enum EiosDestination: Hashable {
    case work(EiosWork)
    case course(Int)
    /// known — элемент из списка курса: тогда его не нужно запрашивать заново.
    case module(course: Int, cmid: Int, known: EiosModule?)
    case file(EiosFile)
    case review(course: Int, cmid: Int, quiz: Int, attempt: Int)
}

/// Модальные экраны: файл и внешняя ссылка во встроенном браузере.
enum EiosSheet: Identifiable, Hashable {
    case file(EiosFile)
    case safari(URL)

    var id: String {
        switch self {
        case .file(let file): return "file:" + file.url
        case .safari(let url): return "safari:" + url.absoluteString
        }
    }
}

/// Навигация раздела ЭИОС: ею пользуются и экраны, и ссылки внутри материалов.
@Observable
@MainActor
final class EiosRouter {
    var path: [EiosDestination] = []
    var sheet: EiosSheet?

    /// Элемент курса: одиночный файл показываем сразу, остальное — своим экраном.
    func open(_ module: EiosModule, course: Int) {
        if module.type == "resource", module.files.count == 1 {
            sheet = .file(module.files[0])
        } else {
            path.append(.module(course: course, cmid: module.id, known: module))
        }
    }

    /// Ссылка из текста материала. Адрес элемента и курса известен из атрибутов — сайт вуза не нужен.
    func open(_ link: EiosLink, course: Int) {
        switch link {
        case .file(let href, let name):
            let decoded = URL(string: href)?.lastPathComponent.removingPercentEncoding
            let title = decoded.flatMap { $0.isEmpty ? nil : $0 } ?? name
            sheet = .file(EiosFile(name: title.isEmpty ? "Файл" : title, url: href))
        case .module(let cm, let mod):
            // Тип известен из ссылки, но не содержимое (файлы, текст) — элемент всё равно читаем у сервера.
            path.append(.module(course: course, cmid: cm, known: nil))
        case .course(let id):
            path.append(.course(id))
        case .external(let href):
            openSite(href)
        case .submit:
            break
        }
    }

    /// Страница на сайте вуза — во встроенном браузере поверх приложения.
    func openSite(_ link: String) {
        guard let url = URL(string: link), ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return }
        sheet = .safari(url)
    }
}

// MARK: - Общие подписи

enum EiosFormat {
    /// «4,5», «5».
    static func grade(_ value: Double?) -> String {
        guard let value else { return "" }
        if value.truncatingRemainder(dividingBy: 1) == 0 { return String(Int(value)) }
        return String(format: "%.1f", value).replacingOccurrences(of: ".", with: ",")
    }

    /// «5 окт» / «03.10.2026» — по языку интерфейса.
    static func day(_ date: Date) -> String { DateFormatter.timoraShortDay.string(from: date) }
    static func full(_ date: Date) -> String { DateFormatter.timoraLocalDate.string(from: date) }
    static func time(_ date: Date) -> String { DateFormatter.timoraTime.string(from: date) }

    /// «12:40».
    static func clock(_ date: Date) -> String { DateFormatter.timoraTime.string(from: date) }

    /// Ограничение времени попытки: «45 минут».
    static func minutes(_ seconds: Int) -> String {
        TimoraPlural.pick(seconds / 60, "\(seconds / 60) минута", "\(seconds / 60) минуты", "\(seconds / 60) минут")
    }
}

// MARK: - Экран «Задания и тесты ЭИОС»

/// «Задания и тесты ЭИОС» и «Мои курсы» — внутри приложения. Сервер читает ЭИОС через прокси
/// Timora и отдаёт готовые данные, поэтому сайт вуза, доступный не из всех сетей, не нужен.
struct EiosHubView: View {
    enum Segment: String, CaseIterable, Identifiable {
        case work = "Задания и тесты"
        case courses = "Мои курсы"
        var id: String { rawValue }
    }
    enum Filter: String, CaseIterable, Identifiable {
        case todo = "Надо сделать"
        case all = "Все"
        case done = "Сделано"
        var id: String { rawValue }
    }

    /// Идентификатор работы («quiz:34»), которую нужно открыть сразу, — когда пришли с дедлайна.
    var focus: String?
    /// Отладочная ссылка timora://debug/eios/…: открыть раздел сразу на нужном экране.
    var debugPath: [EiosDestination] = []
    var debugSegment: Segment?
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var router = EiosRouter()
    @State private var segment: Segment = .work
    @State private var debugOpened = false
    @State private var filter: Filter = .todo
    @State private var focusOpened = false
    private let eios = EiosStore.shared

    private var scope: EiosStore.Scope {
        EiosStore.Scope(credentials: store.credentials, institution: store.currentInstitution.id)
    }

    var body: some View {
        NavigationStack(path: $router.path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !store.courseTasksAvailable && !eios.isDemo {
                        TimoraEmptyState(
                            icon: "person.crop.circle.badge.questionmark",
                            title: "ЭИОС не подключён",
                            message: "Подключите ЭИОС в профиле — здесь появятся задания, тесты и материалы ваших курсов."
                        )
                        .padding(.top, Timora.Spacing.xxl)
                    } else {
                        segmentPicker
                        if eios.workAccessRestricted {
                            mobileAccessNotice
                        }
                        switch segment {
                        case .work: workTab
                        case .courses: coursesTab
                        }
                    }
                }
                .timoraScreenPadding()
                .padding(.bottom, Timora.Spacing.xxl)
            }
            .refreshable { await eios.loadWork(force: true) }
            .timoraScreenBackground()
            .navigationTitle("Задания и тесты ЭИОС")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: EiosDestination.self) { destination in
                switch destination {
                case .work(let work): EiosWorkView(work: work)
                case .course(let id): EiosCourseView(courseID: id)
                case .module(let course, let cmid, let known): EiosModuleView(course: course, cmid: cmid, known: known)
                case .file(let file): EiosFileView(file: file)
                case .review(let course, let cmid, let quiz, let attempt):
                    EiosReviewScreen(course: course, cmid: cmid, quiz: quiz, attempt: attempt)
                }
            }
            .sheet(item: $router.sheet) { sheet in
                switch sheet {
                case .file(let file):
                    // Окно не наследует окружение раздела — навигация у него своя.
                    NavigationStack { EiosFileView(file: file) { router.sheet = nil } }
                case .safari(let url):
                    TimoraSafariView(url: url).ignoresSafeArea()
                }
            }
        }
        .environment(router)
        .task(id: scope) {
            guard eios.configure(scope) else { return }
            if let debugSegment { segment = debugSegment }
            await eios.loadWork()
            // Пришли по отладочной ссылке — сразу нужный экран (таблица работ должна быть готова).
            if !debugPath.isEmpty, !debugOpened, eios.work != nil {
                debugOpened = true
                router.path = debugPath
            }
            openFocus()
        }
        .onChange(of: scope) { _, next in
            // Другой аккаунт или вуз — прежние работы и открытые экраны уже не его.
            eios.configure(next)
            router.path.removeAll()
            router.sheet = nil
        }
        .onDisappear {
            // В курсе что-то сдали или прошли тест — «Ближайшие дедлайны» на главной берут другой список.
            guard eios.homeNeedsRefresh else { return }
            eios.homeRefreshed()
            store.startCourseTasksRefresh(force: true)
        }
    }

    /// Пришли с «дедлайна» — открываем саму работу, список остаётся под ней.
    private func openFocus() {
        guard let focus, !focusOpened, let work = eios.work?.items.first(where: { $0.id == focus }) else { return }
        focusOpened = true
        router.path.append(.work(work))
    }

    private var segmentPicker: some View {
        HStack(spacing: Timora.Spacing.s) {
            ForEach(Segment.allCases) { item in
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(reduceMotion ? nil : .snappy) { segment = item }
                } label: {
                    Text(item.rawValue)
                        .font(Timora.Font.captionStrong)
                        .foregroundStyle(segment == item ? Timora.Color.onInk : Timora.Color.ink)
                        .padding(.horizontal, Timora.Spacing.l)
                        .frame(maxWidth: .infinity)
                        .frame(height: 35.5)
                        .background(segment == item ? Timora.Color.ink : Timora.Color.surface, in: Capsule())
                        .overlay {
                            if segment != item { Capsule().strokeBorder(Timora.Color.border, lineWidth: 1) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(segment == item ? .isSelected : [])
            }
        }
        .padding(.top, Timora.Spacing.s)
    }

    // MARK: Работы

    private var mobileAccessNotice: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            Text("ЭИОС ограничил доступ из приложения. Курсы и задания можно открыть на сайте вуза.")
                .font(Timora.Font.callout)
                .foregroundStyle(Timora.Color.inkSecondary)
            Button {
                router.openSite("https://eios.sibsutis.ru/")
            } label: {
                Label("Открыть сайт ЭИОС", systemImage: "arrow.up.right.square")
                    .font(Timora.Font.calloutStrong)
            }
        }
        .padding(.top, Timora.Spacing.l)
    }

    @ViewBuilder
    private var workTab: some View {
        if let work = eios.work {
            summaryCard(work).padding(.top, Timora.Spacing.l)
            filterChips.padding(.top, Timora.Spacing.l)
            if work.partial {
                notice("Часть курсов не ответила. Обновите список через пару минут.")
                    .padding(.top, Timora.Spacing.m)
            }
            if case .offline = eios.workState {
                notice("\(eios.workError ?? "Нет сети") Показан сохранённый список.")
                    .padding(.top, Timora.Spacing.m)
            }
            workSections(work)
        } else if !eios.workAccessRestricted {
            switch eios.workState {
            case .idle, .loading:
                TimoraSkeletonList(count: 4)
                    .padding(.top, Timora.Spacing.l)
                Text("Собираем задания и тесты из всех курсов — до минуты.")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
            case .failed(let message):
                TimoraErrorState(message: message) {
                    Task { await eios.loadWork(force: true) }
                }
                .padding(.top, Timora.Spacing.xxl)
            default:
                EmptyView()
            }
        }
    }

    /// Тёмная карточка-сводка: сколько нужно сделать и сколько просрочено.
    private func summaryCard(_ work: EiosWorkResponse) -> some View {
        let todo = work.items.filter(\.actionable)
        let overdue = work.items.filter(\.overdue).count
        return VStack(alignment: .leading, spacing: Timora.Spacing.xs) {
            Text("Надо сделать")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.onInk.opacity(0.7))
            HStack(alignment: .firstTextBaseline, spacing: Timora.Spacing.m) {
                Text("\(todo.count)")
                    .font(Timora.Font.metricLarge)
                    .monospacedDigit()
                    .foregroundStyle(Timora.Color.onInk)
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : .snappy, value: todo.count)
                Text(TimoraPlural.pick(todo.count, "работа", "работы", "работ"))
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.onInk)
                Spacer(minLength: 0)
                if overdue > 0 {
                    Text("просрочено \(overdue)")
                        .font(Timora.Font.captionStrong)
                        .foregroundStyle(Timora.Color.onInk)
                        .padding(.horizontal, Timora.Spacing.m)
                        .frame(height: 24)
                        .background(Timora.Color.onInk.opacity(0.18), in: Capsule())
                }
            }
            HStack(spacing: 0) {
                Text("\(work.courses.count) \(TimoraPlural.pick(work.courses.count, "курс", "курса", "курсов"))")
                if let updated = eios.workUpdatedAt { Text(" · обновлено \(EiosFormat.clock(updated))") }
            }
            .font(Timora.Font.caption)
            .foregroundStyle(Timora.Color.onInk.opacity(0.7))
        }
        .padding(.horizontal, Timora.Spacing.xl)
        .padding(.vertical, Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraDarkCard()
        .accessibilityElement(children: .combine)
    }

    private var filterChips: some View {
        HStack(spacing: Timora.Spacing.s) {
            ForEach(Filter.allCases) { item in
                TimoraChip(title: item.rawValue, isSelected: filter == item) {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(reduceMotion ? nil : .snappy) { filter = item }
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func workSections(_ work: EiosWorkResponse) -> some View {
        let items = work.items
        let todo = items.filter(\.actionable)
        let showsTodo = filter == .todo || filter == .all
        let showsDone = filter == .done || filter == .all
        if showsTodo {
            section("Просрочено", todo.filter(\.overdue))
            section("Сдать", todo.filter { !$0.overdue && $0.due > 0 })
            section("Без срока", todo.filter { $0.due == 0 })
        }
        if showsDone {
            section("Сделано и закрыто", items.filter { !$0.actionable })
        }
        if items.isEmpty {
            TimoraEmptyState(icon: "checkmark.circle", title: "Работ пока нет",
                             message: "Задания и тесты из ваших курсов появятся здесь.")
                .padding(.top, Timora.Spacing.xxl)
        } else if showsTodo, todo.isEmpty, !showsDone {
            TimoraEmptyState(icon: "checkmark.circle", title: "Всё сделано",
                             message: "Во всех курсах ЭИОС нет незакрытых заданий и начатых тестов.")
                .padding(.top, Timora.Spacing.xxl)
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [EiosWork]) -> some View {
        if !items.isEmpty {
            TimoraSectionTitle(title: title, trailing: "\(items.count)")
                .padding(.top, Timora.Spacing.xxl)
                .padding(.bottom, Timora.Spacing.m)
            VStack(spacing: Timora.Spacing.m) {
                ForEach(items) { work in
                    Button {
                        router.path.append(.work(work))
                    } label: {
                        EiosWorkRow(work: work)
                    }
                    .buttonStyle(.timoraPressable)
                }
            }
        }
    }

    private func notice(_ text: String) -> some View {
        HStack(spacing: Timora.Spacing.s) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 13, weight: .semibold))
            Text(text)
                .font(Timora.Font.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Timora.Color.warning)
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Timora.Color.warning.opacity(0.1), in: RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: Курсы

    @ViewBuilder
    private var coursesTab: some View {
        if let work = eios.work {
            let current = work.courses.filter { !$0.past }
            let past = work.courses.filter(\.past)
            if work.courses.isEmpty {
                TimoraEmptyState(icon: "graduationcap", title: "Курсов пока нет",
                                 message: "Когда преподаватель откроет доступ, курс появится здесь.")
                    .padding(.top, Timora.Spacing.xxl)
            }
            VStack(spacing: Timora.Spacing.m) {
                ForEach(current) { course in
                    Button {
                        router.path.append(.course(course.id))
                    } label: {
                        EiosCourseRow(course: course)
                    }
                    .buttonStyle(.timoraPressable)
                }
            }
            .padding(.top, Timora.Spacing.l)
            if !past.isEmpty {
                TimoraSectionTitle(title: "Прошлые курсы", trailing: "\(past.count)")
                    .padding(.top, Timora.Spacing.xxl)
                    .padding(.bottom, Timora.Spacing.m)
                VStack(spacing: Timora.Spacing.m) {
                    ForEach(past) { course in
                        Button {
                            router.path.append(.course(course.id))
                        } label: {
                            EiosCourseRow(course: course)
                        }
                        .buttonStyle(.timoraPressable)
                    }
                }
            }
        } else if eios.workAccessRestricted {
            EmptyView()
        } else if case .failed(let message) = eios.workState {
            TimoraErrorState(message: message) {
                Task { await eios.loadWork(force: true) }
            }
            .padding(.top, Timora.Spacing.xxl)
        } else {
            TimoraSkeletonList(count: 3).padding(.top, Timora.Spacing.l)
        }
    }
}

// MARK: - Строки

/// Работа в курсе: тип, название, курс, состояние и срок.
struct EiosWorkRow: View {
    let work: EiosWork
    private let task: CourseTask

    init(work: EiosWork) {
        self.work = work
        self.task = work.task
    }

    private var badge: (text: String, style: TimoraBadge.Style) { work.badge }

    private var detail: String {
        guard work.isQuiz, !work.actionable else { return task.statusLine }
        var parts = [task.statusLine]
        if let attempts = work.attempts { parts.append("попыток: \(attempts)") }
        if let best = work.best { parts.append("лучшая оценка \(EiosFormat.grade(best))") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: Timora.Spacing.m) {
            Image(systemName: work.isQuiz ? "checklist" : "pencil.and.list.clipboard")
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(work.overdue ? Timora.Color.critical : Timora.Color.ink)
                .frame(width: 34, height: 34)
                .background(work.overdue ? Timora.Color.critical.opacity(0.12) : Timora.Color.surfaceMuted,
                            in: RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text(work.title)
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !work.course.isEmpty {
                    Text(work.course)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(1)
                }
                Text(detail)
                    .font(Timora.Font.caption)
                    .foregroundStyle(work.overdue ? Timora.Color.critical : Timora.Color.inkTertiary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: Timora.Spacing.s) {
                if !badge.text.isEmpty { TimoraBadge(text: badge.text, style: badge.style) }
                if work.actionable, let due = task.dueDate {
                    VStack(spacing: 0) {
                        Text(EiosFormat.day(due))
                            .font(Timora.Font.captionStrong)
                            .monospacedDigit()
                            .foregroundStyle(Timora.Color.ink)
                        Text(EiosFormat.time(due))
                            .font(Timora.Font.custom(11.5))
                            .foregroundStyle(Timora.Color.inkTertiary)
                    }
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
        .frame(minHeight: 62)
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Откроет \(work.isQuiz ? "тест" : "задание") в приложении")
    }
}

/// Курс: обложка (или значок), название, краткое имя и прогресс.
struct EiosCourseRow: View {
    let course: EiosCourse
    @State private var cover: UIImage?
    private let eios = EiosStore.shared

    var body: some View {
        HStack(spacing: Timora.Spacing.m + 2) {
            Group {
                if let cover {
                    Image(uiImage: cover).resizable().scaledToFill()
                } else {
                    ZStack {
                        Timora.Color.surfaceMuted
                        Image(systemName: "graduationcap")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Timora.Color.ink)
                    }
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(course.name)
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: Timora.Spacing.s) {
                    if course.favourite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Timora.Color.warning)
                    }
                    if let progress = course.progress {
                        Text("Пройдено \(progress)%")
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.inkSecondary)
                            .monospacedDigit()
                    } else if !course.short.isEmpty {
                        Text(course.short)
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.inkSecondary)
                            .lineLimit(1)
                    }
                }
                if let progress = course.progress {
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Timora.Color.surfaceMuted)
                            Capsule().fill(Timora.Color.ink)
                                .frame(width: max(progress == 0 ? 0 : 4, geometry.size.width * CGFloat(progress) / 100))
                        }
                    }
                    .frame(height: 5)
                    .animation(.easeOut(duration: 0.5), value: progress)
                    .accessibilityHidden(true)
                }
            }
            Spacer(minLength: Timora.Spacing.s)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Timora.Color.inkTertiary)
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
        .frame(minHeight: Timora.Size.row + 8)
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
        .task(id: course.image) {
            guard !course.image.isEmpty else { return }
            cover = await eios.image(course.image)
        }
    }
}

/// Работа из списка: тест или задание — своим экраном.
struct EiosWorkView: View {
    let work: EiosWork

    var body: some View {
        if work.isQuiz {
            EiosQuizView(course: work.courseId, cmid: work.cmid, fallbackTitle: work.title)
        } else {
            EiosAssignmentView(course: work.courseId, cmid: work.cmid, fallbackTitle: work.title)
        }
    }
}
