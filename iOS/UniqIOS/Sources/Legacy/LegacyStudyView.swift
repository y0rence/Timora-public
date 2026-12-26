// Прежний дизайн (6.5, ветка ios-6.5-baseline): копия экрана для переключателя «Дизайн» в профиле.
// Сгенерирована из коммита feeb30d — не править вручную; новый дизайн живёт в одноимённых файлах без суффикса Legacy.
import SwiftUI

/// «Учёба» — единая вкладка: средний балл, оценки, предметы, пересдачи и дедлайны.
/// Оценки и пересдачи открываются отсюда через NavigationStack, а не отдельными вкладками.
struct StudyViewLegacy: View {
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
                        title: "Учёба будет доступна скоро",
                        message: "Для \(store.currentInstitution.title) уже работает расписание. Оценки, сессия и справки появятся в одном из ближайших обновлений."
                    )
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
                    detailsColumn(firstTop: Timora.Spacing.xxxl)
                }
                }
            }
            .timoraScreenPadding(.wide)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .refreshable {
            async let sheets: Void = refreshSheets()
            if store.eiosAvailable { await store.timoraLoadStudy(force: true) }
            await sheets
        }
        .timoraScreenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .timoraStatusBarFade()
        .task(id: studyScope) {
            if store.eiosAvailable { await store.timoraLoadStudy() }
        }
    }

    // MARK: Колонки

    private var isTwoColumn: Bool { TimoraLayout.isTwoColumn(contentWidth: contentWidth) }

    /// Средний балл, оценки, пересдачи, преподаватели — на телефоне верх экрана, на iPad левая колонка.
    private var summaryColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            NavigationLink { GradesViewLegacy() } label: { averageCard }
                .buttonStyle(.plain)
                .padding(.top, Timora.Spacing.xl)

            HStack(spacing: Timora.Spacing.m) {
                NavigationLink { GradesViewLegacy() } label: {
                    StatCardLegacy(
                        value: "\(store.timoraGrades.count)",
                        title: TimoraPlural.grades(store.timoraGrades.count),
                        footer: store.isEIOSConnected ? "ЭИОС подключён" : "Подключите ЭИОС"
                    )
                }
                .buttonStyle(.plain)

                NavigationLink { GradesViewLegacy() } label: {
                    StatCardLegacy(
                        value: "\(currentSubjects.count)",
                        title: TimoraPlural.pick(currentSubjects.count, "предмет", "предмета", "предметов"),
                        footer: currentSubjects.period == nil ? "За всё время" : "В этом семестре"
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(.top, Timora.Spacing.m)

            NavigationLink { RetakesView() } label: { retakesCard }
                .buttonStyle(.plain)
                .padding(.top, Timora.Spacing.m)

            NavigationLink { TeachersView() } label: {
                TimoraRow(
                    title: "Преподаватели",
                    subtitle: "Расписание преподавателя и контакты",
                    systemImage: "person.2",
                    showsChevron: true
                )
            }
            .buttonStyle(.plain)
            .padding(.top, Timora.Spacing.m)

            // Подтверждённому студенту СибГУТИ — его отметки по предметам.
            if attendance.roles.isActive, store.currentInstitution.id == AcademicInstitution.sibsutisID {
                NavigationLink { MyAttendanceView() } label: {
                    TimoraRow(
                        title: "Моя посещаемость",
                        subtitle: "Отметки старосты и процент по каждому предмету",
                        systemImage: "chart.bar",
                        showsChevron: true
                    )
                }
                .buttonStyle(.plain)
                .padding(.top, Timora.Spacing.m)
            }

            StudySheetsSection()
                .padding(.top, Timora.Spacing.xxxl)
            TextbooksLink()
                .padding(.top, Timora.Spacing.l)
        }
    }

    /// Долги, дедлайны и предметы — на iPad правая колонка.
    private func detailsColumn(firstTop: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !store.timoraDebts.isEmpty {
                TimoraSectionTitle(title: "Долги", trailing: "\(store.timoraDebts.count)")
                    .padding(.top, firstTop)
                    .padding(.bottom, Timora.Spacing.m)

                VStack(spacing: Timora.Spacing.m) {
                    ForEach(store.timoraDebts) { grade in
                        HStack(spacing: Timora.Spacing.m) {
                            VStack(alignment: .leading, spacing: 2.5) {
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
                        .frame(minHeight: Timora.Size.row)
                        .timoraCard(radius: Timora.Radius.medium)
                    }
                }
            }

            TimoraSectionTitle(title: "Ближайшие экзамены и дедлайны")
                .padding(.top, store.timoraDebts.isEmpty ? firstTop : Timora.Spacing.xxxl)
                .padding(.bottom, Timora.Spacing.m)

            StudyDeadlinesSection()

            TimoraSectionTitle(title: "Предметы")
                .padding(.top, Timora.Spacing.xxxl)
                .padding(.bottom, Timora.Spacing.m)

            subjectsSection
        }
    }

    // MARK: Карточки

    private var averageCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Средний балл")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.onInk.opacity(0.7))
            HStack(alignment: .firstTextBaseline, spacing: Timora.Spacing.m) {
                Text(store.timoraAverageGrade.map { String(format: "%.1f", $0) } ?? "—")
                    .font(Timora.Font.metricLarge)
                    .foregroundStyle(Timora.Color.onInk)
                Text(store.timoraGrades.isEmpty
                     ? "нет данных"
                     : "из \(Int(store.timoraGradeScale.maximum)) · \(store.timoraGrades.count) \(TimoraPlural.grades(store.timoraGrades.count))")
                    .font(Timora.Font.callout)
                    .foregroundStyle(Timora.Color.onInk.opacity(0.7))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Timora.Color.onInk.opacity(0.8))
            }
            .padding(.top, Timora.Spacing.m)
        }
        .padding(Timora.Spacing.xl)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .timoraInkCard()
        .overlay { HolidayGradeFrame() }
        .accessibilityElement(children: .combine)
    }

    private var retakesCard: some View {
        HStack(spacing: Timora.Spacing.l) {
            VStack(alignment: .leading, spacing: Timora.Spacing.xs) {
                TimoraOverline(text: "Пересдачи и экзамены")
                Text("\(store.timoraUpcomingExams.count) \(TimoraPlural.pick(store.timoraUpcomingExams.count, "событие", "события", "событий"))")
                    .font(Timora.Font.cardTitle)
                    .foregroundStyle(Timora.Color.ink)
                Text(store.timoraUpcomingExams.first.map { "Ближайшее · \($0.discipline)" } ?? "Активных событий сессии нет")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: Timora.Spacing.s)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Timora.Color.inkTertiary)
        }
        .padding(Timora.Spacing.l + 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.card, shadow: true)
        .accessibilityElement(children: .combine)
    }

    // MARK: Секции

    @ViewBuilder
    private var subjectsSection: some View {
        if store.timoraSubjects.isEmpty {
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
                ForEach(store.timoraSubjects.prefix(4)) { subject in
                    NavigationLink { SubjectDetailViewLegacy(subject: subject) } label: {
                        SubjectRowLegacy(subject: subject)
                    }
                    .buttonStyle(.plain)
                }
                if store.timoraSubjects.count > 4 {
                    NavigationLink { GradesViewLegacy() } label: {
                        Text("Все предметы")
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

/// Строка «Ближайших дедлайнов»: событие сессии или несданная работа из ЭИОС.
struct DeadlineRowLegacy: View {
    let entry: DeadlineEntry

    init(entry: DeadlineEntry) { self.entry = entry }
    init(exam: Exam) { self.entry = .exam(exam) }

    var body: some View {
        HStack(spacing: Timora.Spacing.l) {
            VStack(alignment: .leading, spacing: 2) {
                // Дата целиком в одну строку: в колонке 55 pt «24.12.2026» ломалась на «24.12.20 / 26».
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
            .frame(minWidth: 55, alignment: .leading)

            VStack(alignment: .leading, spacing: 2.5) {
                Text(entry.title)
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(1)
                Text(entry.subtitle)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: Timora.Spacing.s)

            if let days = entry.daysText {
                TimoraBadge(text: days.uppercased(), style: entry.isOverdue ? .critical : .neutral)
            }
        }
        .padding(.horizontal, Timora.Spacing.l)
        .frame(minHeight: 59)
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
    }
}

/// Строка предмета со средним баллом.
struct SubjectRowLegacy: View {
    let subject: SubjectSummary

    var body: some View {
        HStack(spacing: Timora.Spacing.l) {
            VStack(alignment: .leading, spacing: 3.5) {
                Text(Tr.subject(subject.name))
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text("\(subject.count) \(TimoraPlural.grades(subject.count))")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            Spacer(minLength: Timora.Spacing.s)
            Text(subject.averageText)
                .font(Timora.Font.custom(19.5, .bold))
                .foregroundStyle(Timora.Color.ink)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Timora.Color.inkTertiary)
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
        .frame(minHeight: 61)
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
    }
}
