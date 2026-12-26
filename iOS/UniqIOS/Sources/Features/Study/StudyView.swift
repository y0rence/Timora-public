import SwiftUI

/// «Учёба» — единая вкладка: средний балл, оценки, предметы, пересдачи и дедлайны.
/// Оценки и пересдачи открываются отсюда через NavigationStack, а не отдельными вкладками.
struct StudyView: View {
    /// Предметы последнего периода контроля из зачётки («в этом семестре»); без периодов — за всё время.
    private var currentSubjects: (count: Int, period: String?) {
        guard let period = store.timoraGradePeriods.first else { return (store.timoraSubjects.count, nil) }
        return (store.timoraGradesSummary(period: period).subjects.count, period)
    }

    @Environment(AppStore.self) private var store
    @EnvironmentObject private var attendance: AttendanceStore
    @EnvironmentObject private var session: TimoraSession

    private var studyScope: StudySheetsScope {
        StudySheetsScope(owner: session.account?.id ?? TimoraDeviceID.current,
                         institution: store.currentInstitution.id, group: store.group)
    }

    @MainActor private func refreshSheets() async {
        let sheets = StudySheetsStore.shared
        sheets.configure(studyScope)
        await sheets.load(force: true)
    }
    @Environment(\.timoraContentWidth) private var contentWidth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TimoraWordmark()
                    .padding(.top, Timora.Spacing.s)

                TimoraScreenTitle(title: "Учёба", subtitle: "Оценки, предметы и сессия")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay { HolidayHeaderOverlay(tab: .study) }
                    .padding(.top, Timora.Spacing.l)

                // У вузов без подключённого ЭИОС брать оценки неоткуда — честно говорим об этом
                // вместо пустых карточек с нулями.
                if !store.eiosAvailable {
                    TimoraEmptyState(
                        icon: "clock.badge",
                        title: "Оценки и справки пока недоступны",
                        message: "Для \(store.currentInstitution.title) ЭИОС пока не подключён."
                    )
                    .padding(.top, Timora.Spacing.xl)

                    StudyDeadlinesSection()
                        .padding(.top, Timora.Spacing.xl)

                    // Свои Google-таблицы работают и без ЭИОС: ведомость или рейтинг от преподавателя.
                    StudySheetsSection()
                        .padding(.top, Timora.Spacing.xxxl)
                    TextbooksLink()
                        .padding(.top, Timora.Spacing.l)
                } else {

                if case .offline(let cached) = store.studyState {
                    TimoraOfflineNotice(issue: store.studyIssue, cached: cached, what: "данные") {
                        Task { await store.timoraLoadStudy(force: true) }
                    }
                    .padding(.top, Timora.Spacing.l)
                } else if case .failed(let message) = store.studyState {
                    TimoraEmptyState(icon: "exclamationmark.arrow.circlepath",
                                     title: "Данные не загрузились", message: message,
                                     actionTitle: "Повторить") {
                        Task { await store.timoraLoadStudy(force: true) }
                    }
                    .padding(.top, Timora.Spacing.l)
                }

                if isTwoColumn {
                    HStack(alignment: .top, spacing: Timora.Spacing.xxl) {
                        summaryColumn
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        detailsColumn(firstTop: Timora.Spacing.xl)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                } else {
                    summaryColumn
                    detailsColumn(firstTop: Timora.Spacing.xxl)
                }
                }
            }
            .timoraScreenPadding(.wide)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .refreshable {
            async let sheets: Void = refreshSheets()
            await store.timoraLoadStudy(force: true)
            await sheets
        }
        .timoraScreenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .timoraStatusBarFade()
        .task(id: studyScope) {
            await store.timoraLoadStudy()
        }
    }

    // MARK: Колонки

    private var isTwoColumn: Bool { !dynamicTypeSize.isAccessibilitySize && TimoraLayout.isTwoColumn(contentWidth: contentWidth) }

    /// Иерархия раздела: 1) средний балл и его динамика, 2) предметы и оценки — главное,
    /// 3) ближайшие экзамены и зачёты, 4) посещаемость, 5) преподаватели. Долги — сразу под баллом: они важнее остального.
    /// На телефоне — одна колонка в этом порядке; на iPad — две: сводка слева, предметы и сессия справа.
    private var summaryColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            NavigationLink { GradesView() } label: { averageCard }
                .buttonStyle(.plain)
                .padding(.top, Timora.Spacing.xl)
            // «Мои таблицы» — первыми после среднего балла (решение владельца 11.11).
            StudySheetsSection()
                .padding(.top, Timora.Spacing.xxl)
            TextbooksLink()
                .padding(.top, Timora.Spacing.l)
            debtsBlock(top: Timora.Spacing.xxl)
            if !isTwoColumn { primaryBlocks(firstTop: Timora.Spacing.xxl) }
            if isTwoColumn { toolsBlocks(firstTop: Timora.Spacing.xxl) }
        }
    }

    /// Предметы и сессия — на телефоне продолжают единую колонку, на iPad — правая колонка.
    private func detailsColumn(firstTop: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if isTwoColumn { primaryBlocks(firstTop: firstTop) }
            if !isTwoColumn { toolsBlocks(firstTop: Timora.Spacing.xxl) }
        }
    }

    /// Ближайшие экзамены и зачёты.
    private func primaryBlocks(firstTop: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Предметы и оценки открываются по нажатию на карточку среднего балла; динамику по семестрам и список
            // предметов с экрана убрали (решение владельца 11.11).
            TimoraSectionTitle(title: "Ближайшие экзамены и дедлайны")
                .padding(.top, firstTop)
                .padding(.bottom, Timora.Spacing.m)
            StudyDeadlinesSection()
        }
    }

    /// «Полезное»: пересдачи, преподаватели, избранное и (подтверждённому студенту СибГУТИ) посещаемость — компактными
    /// строками одной группы; ниже — свои таблицы.
    private func toolsBlocks(firstTop: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            TimoraSectionTitle(title: "Полезное")
                .padding(.bottom, Timora.Spacing.m)

            VStack(spacing: Timora.Spacing.s + 1) {
                NavigationLink { RetakesView() } label: {
                    UsefulRow(title: "Пересдачи и экзамены", systemImage: "calendar.badge.clock",
                              trailing: store.timoraUpcomingExams.isEmpty ? nil : "\(store.timoraUpcomingExams.count)")
                }
                .buttonStyle(.timoraPressable)

                NavigationLink { TeachersView() } label: {
                    UsefulRow(title: "Преподаватели", systemImage: "person.2")
                }
                .buttonStyle(.timoraPressable)

                NavigationLink { FavoritesView() } label: {
                    let total = store.favoriteLessons.count + store.favoriteTeacherNames.count
                    UsefulRow(title: "Избранное", systemImage: "bookmark", trailing: total == 0 ? nil : "\(total)")
                }
                .buttonStyle(.timoraPressable)

                // Карточки (в том числе личные наборы) и подготовка к тесту — из любого вуза.
                PracticeToolRows()

                // Подтверждённому студенту СибГУТИ — его отметки по предметам.
                if attendance.roles.isActive, store.currentInstitution.id == AcademicInstitution.sibsutisID {
                    NavigationLink { MyAttendanceView() } label: {
                        UsefulRow(title: "Моя посещаемость", systemImage: "chart.bar")
                    }
                    .buttonStyle(.timoraPressable)
                }
            }

        }
        .padding(.top, firstTop)
    }

    // MARK: Средний балл и динамика

    /// Динамика среднего балла по семестрам: нужна минимум два семестра с числовыми оценками.
    @ViewBuilder
    private var trendBlock: some View {
        let points = AverageTrend.points(periods: store.timoraGradePeriods) {
            store.timoraGradesSummary(period: $0).average
        }
        if points.count >= 2 {
            AverageTrendCard(points: points, maximum: store.timoraGradeScale.maximum)
                .padding(.top, Timora.Spacing.m)
        }
    }

    @ViewBuilder
    private func debtsBlock(top: CGFloat) -> some View {
        if !store.timoraDebts.isEmpty {
            TimoraSectionTitle(title: "Долги", trailing: "\(store.timoraDebts.count)")
                .padding(.top, top)
                .padding(.bottom, Timora.Spacing.m)

            VStack(spacing: Timora.Spacing.s + 1) {
                ForEach(store.timoraDebts) { grade in
                    HStack(spacing: Timora.Spacing.m) {
                        Capsule().fill(Timora.Color.critical).frame(width: 3.5)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(grade.discipline)
                                .font(Timora.Font.calloutStrong)
                                .foregroundStyle(Timora.Color.ink)
                                .lineLimit(2)
                            Text(grade.controlType.isEmpty ? "Контроль" : grade.controlType)
                                .font(Timora.Font.caption)
                                .foregroundStyle(Timora.Color.inkSecondary)
                        }
                        Spacer(minLength: Timora.Spacing.s)
                        if let mark = grade.mark {
                            TimoraBadge(text: mark.title.uppercased(), style: .critical)
                        }
                    }
                    .padding(.horizontal, Timora.Spacing.l)
                    .padding(.vertical, Timora.Spacing.m)
                    .frame(minHeight: Timora.Size.row - 4)
                    .timoraCard(radius: Timora.Radius.medium)
                }
            }
        }
    }

    // MARK: Карточки

    /// Крупный блок: «живой» средний балл (цифры прокручиваются, цвет и шкала показывают уровень), число оценок и предметов.
    private var averageCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Text("Средний балл · за всё время")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.onInk.opacity(0.7))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Timora.Color.onInk.opacity(0.8))
            }
            LiveAverageView(value: store.timoraGrades.isEmpty ? nil : store.timoraAverageGrade,
                            maximum: store.timoraGradeScale.maximum)
                .padding(.top, Timora.Spacing.xs)

            if !store.timoraGrades.isEmpty {
                HStack(spacing: Timora.Spacing.s) {
                    heroPill("\(store.timoraGrades.count) \(TimoraPlural.grades(store.timoraGrades.count))")
                    heroPill("\(currentSubjects.count) \(TimoraPlural.pick(currentSubjects.count, "предмет", "предмета", "предметов"))"
                             + (currentSubjects.period == nil ? "" : " в семестре"))
                    if !store.isEIOSConnected { heroPill("ЭИОС не подключён") }
                }
                .padding(.top, Timora.Spacing.s + 2)
            }
        }
        .padding(.horizontal, Timora.Spacing.xl)
        .padding(.vertical, Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .timoraDarkCard()
        .overlay { HolidayGradeFrame() }
        .accessibilityElement(children: .contain)
    }

    private func heroPill(_ text: String) -> some View {
        Text(text)
            .font(Timora.Font.captionStrong)
            .foregroundStyle(Timora.Color.onInk)
            .padding(.horizontal, Timora.Spacing.m)
            .frame(height: 24)
            .background(Timora.Color.onInk.opacity(0.16), in: Capsule())
    }

    // MARK: Секции

    /// Предметы последнего периода контроля; без периодов — все предметы.
    private var semesterSubjects: [SubjectSummary] {
        guard let period = store.timoraGradePeriods.first else { return store.timoraSubjects }
        return store.timoraGradesSummary(period: period).subjects
    }

    @ViewBuilder
    private var subjectsSection: some View {
        if store.timoraSubjects.isEmpty, store.isGradesFetching {
            TimoraSkeletonList(count: 3, style: .grade)
        } else if store.timoraSubjects.isEmpty {
            TimoraEmptyState(
                icon: "book.closed",
                title: "Предметов пока нет",
                message: store.isEIOSConnected
                    ? "Оценки появятся после ближайшей синхронизации с ЭИОС."
                    : "Подключите ЭИОС в профиле, чтобы увидеть предметы и оценки.",
                actionTitle: store.isEIOSConnected ? "Обновить" : nil,
                action: store.isEIOSConnected ? { Task { await store.refreshGrades() } } : nil
            )
        } else {
            VStack(spacing: Timora.Spacing.m) {
                // Под заголовком «в этом семестре» — предметы этого семестра, столько же, сколько в карточке среднего балла.
                let list = semesterSubjects
                ForEach(list.prefix(5)) { subject in
                    NavigationLink { SubjectDetailView(subject: subject) } label: {
                        SubjectRow(subject: subject)
                    }
                    .buttonStyle(.timoraPressable)
                }
                if store.timoraSubjects.count > min(list.count, 5) {
                    NavigationLink { GradesView() } label: {
                        Text("Все предметы · \(store.timoraSubjects.count)")
                            .font(Timora.Font.calloutStrong)
                            .foregroundStyle(Timora.Color.ink)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44.5)
                            .timoraCard(radius: Timora.Radius.medium)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct StudyDeadlinesSection: View {
    @Environment(AppStore.self) private var store
    @State private var selectedExam: Exam?
    private let previewLimit = 4

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            let exams = store.timoraUpcomingExams
            TimoraSectionTitle(title: "Предстоящие экзамены")
            if !exams.isEmpty {
                ForEach(exams.prefix(previewLimit)) { exam in
                    Button { selectedExam = exam } label: { DeadlineRow(exam: exam) }
                        .buttonStyle(.timoraPressable)
                }
                if exams.count > previewLimit {
                    NavigationLink { RetakesView() } label: {
                        UsefulRow(title: "Все экзамены и пересдачи", systemImage: "calendar",
                                  trailing: "\(exams.count)")
                    }
                    .buttonStyle(.timoraPressable)
                }
            } else {
                examPlaceholder
            }
            if store.courseTasksAvailable { courseDeadlines }
        }
        .sheet(item: $selectedExam) { exam in
            DeadlineDetailSheet(exam: exam)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    @ViewBuilder
    private var examPlaceholder: some View {
        if store.group.isEmpty {
            TimoraEmptyState(icon: "person.2", title: "Выберите группу",
                             message: "Расписание экзаменов появится после выбора группы в профиле.")
        } else {
            switch store.studyState {
            case .idle, .loading:
                TimoraSkeletonList(count: 2)
            case .offline, .failed:
                TimoraEmptyState(icon: "calendar.badge.exclamationmark",
                                 title: "Расписание экзаменов недоступно",
                                 message: "Попробуйте обновить данные.")
            default:
                TimoraEmptyState(icon: "calendar", title: "Предстоящих экзаменов пока нет",
                                 message: "Экзамены и консультации появятся после публикации расписания вузом.")
            }
        }
    }

    @ViewBuilder
    private var courseDeadlines: some View {
        let tasks = store.timoraCourseDeadlines
        TimoraSectionTitle(title: "Дедлайны ЭИОС")
            .padding(.top, Timora.Spacing.s)
        if !tasks.isEmpty {
            ForEach(tasks.prefix(previewLimit)) { task in
                NavigationLink { EiosHubView(focus: task.id) } label: { DeadlineRow(entry: .task(task)) }
                    .buttonStyle(.timoraPressable)
            }
        } else {
            switch store.courseTasksState {
            case .idle, .loading:
                TimoraSkeletonList(count: 1)
            case .failed, .offline:
                TimoraEmptyState(icon: "clock.badge.exclamationmark", title: "Дедлайны ЭИОС недоступны")
            default:
                TimoraEmptyState(icon: "checkmark.circle", title: "Заданий со сроком сдачи нет")
            }
        }
        NavigationLink { CourseTasksView() } label: { CourseTasksLinkRow() }
            .buttonStyle(.plain)
    }
}


extension DeadlineEntry {
    /// Сколько полных дней осталось (по календарным суткам); nil — срока нет.
    var daysLeft: Int? {
        switch self {
        case .exam(let exam): return exam.daysRemaining
        case .task(let task):
            guard let due = task.dueDate else { return nil }
            let calendar = Calendar.current
            return calendar.dateComponents([.day], from: calendar.startOfDay(for: .timoraNow),
                                           to: calendar.startOfDay(for: due)).day
        }
    }

    /// Цвет счётчика по мере приближения срока: больше 30 дней — серый, 7–30 — жёлтый, меньше 7 — красный.
    var urgencyTint: Color {
        guard let days = daysLeft else { return Timora.Color.inkSecondary }
        if isOverdue || days < 7 { return Timora.Color.critical }
        if days <= 30 { return Timora.Color.warning }
        return Timora.Color.inkSecondary
    }

    /// Небольшой цветной акцент: экзамен — красноватый, зачёт — синий, дедлайн — оранжевый, пересдача — красный.
    var accent: Color {
        switch self {
        case .exam(let exam):
            switch exam.kind.lowercased() {
            case "credit": return Color(hex: 0x4C8DF6)
            case "retake": return Timora.Color.critical
            default: return Color(hex: 0xE0675D)
            }
        case .task:
            return Color(hex: 0xF08A3C)
        }
    }
}

/// Строка «Ближайших дедлайнов»: слева дата и время, в центре название (до двух строк) и тип события,
/// справа компактный счётчик дней. Цвет типа — только тонкой чертой и точкой, карточка не закрашивается.
struct DeadlineRow: View {
    let entry: DeadlineEntry

    init(entry: DeadlineEntry) { self.entry = entry }
    init(exam: Exam) { self.entry = .exam(exam) }

    /// «через 85 дней» → «85 дн.»; «сегодня», «завтра», «просрочено» — как есть.
    private var daysCompact: String? {
        guard let text = entry.daysText else { return nil }
        let digits = text.filter(\.isNumber)
        return digits.isEmpty ? text : "\(digits) дн."
    }

    private var subtitle: String {
        guard case .exam(let exam) = entry, !exam.room.isEmpty else { return entry.subtitle }
        return "\(entry.subtitle) · \(exam.room)"
    }

    private var changeTitle: String? {
        if case .exam(let exam) = entry { return exam.changeTitle }
        return nil
    }

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            Capsule().fill(entry.accent).frame(width: 3)
                .padding(.vertical, Timora.Spacing.m)

            VStack(alignment: .leading, spacing: 2) {
                // Дата целиком в одну строку: в узкой колонке «24.12.2026» ломалась на «24.12.20 / 26».
                Text(entry.dateText)
                    .font(Timora.Font.captionStrong)
                    .monospacedDigit()
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(1)
                    .fixedSize()
                if !entry.timeText.isEmpty {
                    Text(entry.timeText)
                        .font(Timora.Font.custom(11.5))
                        .foregroundStyle(Timora.Color.inkTertiary)
                }
            }
            .frame(minWidth: 66, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title)
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 5) {
                    Circle().fill(entry.accent).frame(width: 6, height: 6)
                    Text(subtitle)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: Timora.Spacing.xs)

            if let change = changeTitle {
                TimoraBadge(text: change, style: .neutral)
                    .fixedSize()
            } else if let days = daysCompact {
                Text(days)
                    .font(Timora.Font.captionStrong)
                    .monospacedDigit()
                    .foregroundStyle(entry.urgencyTint)
                    .padding(.horizontal, Timora.Spacing.s + 1)
                    .frame(height: 24)
                    .background(entry.urgencyTint.opacity(0.14), in: Capsule())
                    .fixedSize()
            }
        }
        .padding(.leading, Timora.Spacing.m)
        .padding(.trailing, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.xs)
        .frame(minHeight: 62)
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
    }
}

/// Цвет отметки в строке предмета: по уровню среднего балла (зачёт даёт высший балл шкалы — зелёный);
/// если считать нечего — только долг или ещё не выставлено, — у долга красный, иначе зелёный.
/// Отдельная функция, а не свойство View: так цвет проверяется тестом без отрисовки интерфейса.
func subjectGradeTint(_ subject: SubjectSummary, scale: GradeScale) -> Color {
    if let average = subject.average {
        return GradeLevel(average: average, maximum: scale.maximum).tint
    }
    return subject.hasDebt ? Timora.Color.critical : Timora.Color.positive
}

/// Строка предмета: слева название и число оценок, справа средний балл в отдельной плашке — число оценок и сам
/// балл больше не сливаются в одну строку.
struct SubjectRow: View {
    let subject: SubjectSummary
    @Environment(AppStore.self) private var store

    private var gradeTint: Color { subjectGradeTint(subject, scale: store.timoraGradeScale) }

    private var lastDate: String? {
        subject.grades.map(\.date).first { !$0.isEmpty }
    }

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            VStack(alignment: .leading, spacing: 3) {
                Text(Tr.subject(subject.name))
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: Timora.Spacing.xs + 1) {
                    Image(systemName: "list.number")
                        .font(.system(size: 10, weight: .semibold))
                    Text("\(subject.count) \(TimoraPlural.grades(subject.count))" + (lastDate.map { " · \($0)" } ?? ""))
                }
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkSecondary)
            }
            Spacer(minLength: Timora.Spacing.s)
            Text(subject.averageText)
                .font(Timora.Font.custom(17, .bold))
                .monospacedDigit()
                .foregroundStyle(gradeTint)
                .contentTransition(.numericText())
                .animation(.snappy, value: subject.averageText)
                .minimumScaleFactor(0.7)
                .lineLimit(1)
                .frame(minWidth: 50, minHeight: 34)
                .padding(.horizontal, Timora.Spacing.xs)
                .background(gradeTint.opacity(0.14), in: RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Timora.Color.inkTertiary)
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.s + 1)
        .frame(minHeight: 56)
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(subject.name), средний балл \(subject.averageText), \(subject.count) \(TimoraPlural.grades(subject.count))")
    }
}


/// Компактная строка раздела «Полезное»: значок, название, число (если есть) и стрелка.
struct UsefulRow: View {
    let title: String
    let systemImage: String
    var trailing: String?

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Timora.Color.ink)
                .frame(width: 30, height: 30)
                .background(Timora.Color.surfaceMuted, in: RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
            Text(title)
                .font(Timora.Font.calloutStrong)
                .foregroundStyle(Timora.Color.ink)
            Spacer(minLength: Timora.Spacing.s)
            if let trailing {
                Text(trailing)
                    .font(Timora.Font.captionStrong)
                    .monospacedDigit()
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Timora.Color.inkTertiary)
        }
        .padding(.horizontal, Timora.Spacing.l)
        .frame(minHeight: 48)
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
    }
}
