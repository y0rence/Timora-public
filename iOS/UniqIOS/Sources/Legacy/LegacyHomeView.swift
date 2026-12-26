// Прежний дизайн (6.5, ветка ios-6.5-baseline): копия экрана для переключателя «Дизайн» в профиле.
// Сгенерирована из коммита feeb30d — не править вручную; новый дизайн живёт в одноимённых файлах без суффикса Legacy.
import SwiftUI

/// Главная: «что у меня сегодня» — следующая пара, короткая статистика и расписание на день.
struct HomeViewLegacy: View {
    let openTab: (TimoraTab) -> Void

    @Environment(AppStore.self) private var store
    @EnvironmentObject private var session: TimoraSession
    @EnvironmentObject private var attendance: AttendanceStore
    @EnvironmentObject private var notes: NotesStore
    @Environment(\.openURL) private var openURL
    @State private var noteEditor: NoteEditorContext?
    @Environment(\.timoraContentWidth) private var contentWidth
    @EnvironmentObject private var router: TimoraRouter
    // Праздничное оформление: настройки читаем через @AppStorage, чтобы главная перерисовалась сразу.
    @Environment(\.timoraHolidayVisible) private var isVisible
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.timoraCurrentHoliday) private var holiday

    private var upcomingRefresh: String? {
        guard isVisible, scenePhase == .active, columns >= 2 else { return nil }
        return "\(store.currentInstitution.id)|\(store.group)|\(store.clockScheduleDay)|\(store.clockMinute / 30)"
    }

    private var attendanceRefresh: String? {
        guard isVisible, scenePhase == .active else { return nil }
        return "\(store.clockScheduleDay)|\(store.clockMinute / 2)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Верхняя рекламная полоска (как в мини-аппе). Нет рекламы — места не занимает.
                if let top = store.topPromo {
                    PromoTopBanner(banner: top, onShow: store.promoShown, onTap: openPromo)
                        .padding(.top, Timora.Spacing.s)
                        .padding(.bottom, Timora.Spacing.xs)
                }

                VStack(alignment: .leading, spacing: 0) {
                TimoraWordmark()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay { HolidayHeaderOverlay(tab: .home) }
                    .padding(.top, Timora.Spacing.s)

                HStack(alignment: .bottom, spacing: Timora.Spacing.l) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(greetingLine)
                            .font(Timora.Font.display)
                            .foregroundStyle(Timora.Color.ink)
                        Text(DateFormatter.timoraFullDay.string(from: .timoraNow).capitalizedFirst)
                            .font(Timora.Font.body)
                            .foregroundStyle(Timora.Color.inkSecondary)
                    }
                    // iPad: справа от приветствия — чья это главная, группа и вуз.
                    if columns >= 2, !store.group.isEmpty {
                        Spacer(minLength: Timora.Spacing.l)
                        Button { openTab(.profile) } label: { groupChip }
                            .buttonStyle(.plain)
                            .hoverEffect(.highlight)
                    }
                }
                .padding(.top, Timora.Spacing.l)

                if store.teacherSchedule.isActive {
                    TeacherScheduleBadge(settings: store.teacherSchedule)
                        .padding(.top, Timora.Spacing.s)
                }
                }

                if case .offline(let cached) = store.homeState {
                    TimoraOfflineNotice(issue: store.homeIssue, cached: cached, what: "расписание") {
                        Task { await store.timoraLoadHome(force: true) }
                    }
                    .padding(.top, Timora.Spacing.l)
                }

                if columns >= 2 {
                    dashboard
                        .padding(.top, Timora.Spacing.xl)
                } else {
                    overviewColumn
                        .padding(.top, Timora.Spacing.xl)

                    todayTitle
                        .padding(.top, Timora.Spacing.xxxl)
                        .padding(.bottom, Timora.Spacing.m)

                    todaySection
                }
            }
            .timoraScreenPadding(.wide)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .refreshable {
            async let ads: Void = store.refreshAds(force: true)
            await store.timoraLoadHome(force: true)
            await ads
        }
        .timoraScreenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .timoraStatusBarFade()
        // iPad: следующий учебный день — при открытии, смене группы и раз в полчаса (вечером он сменится).
        .task(id: upcomingRefresh) {
            if upcomingRefresh != nil { await store.timoraLoadUpcomingDay() }
        }
        .task(id: attendanceRefresh) {
            guard attendanceRefresh != nil else { return }
            // Отметка открывается за 10 минут до пары: раз в пару минут сверяемся с сервером.
            await attendance.loadToday()
        }
        .sheet(item: $attendance.codeTarget) { entry in
            CheckinCodeSheet(entry: entry)
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $noteEditor) { context in
            NoteEditorSheet(context: context)
                .presentationDetents([.large])
        }
        .animation(.easeOut(duration: 0.3), value: store.promoBanners)
        .animation(.easeOut(duration: 0.3), value: store.adsOff)
    }

    /// Следующая пара, статистика и баннер — верх главной на телефоне и левая колонка на iPad.
    private var overviewColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            nextLessonSection

            statsSection
                .padding(.top, Timora.Spacing.l)

            // Слоты центрального баннера 2:1 — листаются и сами сменяются, как в мини-аппе.
            if !store.mainPromos.isEmpty {
                PromoCarousel(banners: store.mainPromos, rotateSeconds: store.promoRotateSeconds,
                              onShow: store.promoShown, onTap: openPromo)
                    .padding(.top, Timora.Spacing.l)
            }
        }
    }

    private var todayTitle: some View {
        TimoraSectionTitle(title: "Сегодня", trailing: store.group.isEmpty ? nil : store.group)
    }

    /// iPad: 2 колонки в портрете, 3 — в альбомной ориентации; iPhone и узкое окно — 1.
    private var columns: Int { TimoraLayout.columns(contentWidth: contentWidth) }

    // MARK: iPad: главная на весь экран

    /// На iPad экран больше — показываем больше: сегодня и следующий учебный день, дедлайны, сессию,
    /// оценки и быстрые переходы. В портрете две колонки, в альбомной — три.
    @ViewBuilder
    private var dashboard: some View {
        if columns >= 3 {
            HStack(alignment: .top, spacing: Timora.Spacing.xxl) {
                dashboardColumn {
                    nextLessonSection
                    todayBlock
                }
                dashboardColumn {
                    upcomingBlock
                    deadlinesBlock
                }
                dashboardColumn {
                    statCards
                    quickActions
                    promoBlock
                }
            }
        } else {
            HStack(alignment: .top, spacing: Timora.Spacing.xxl) {
                dashboardColumn {
                    nextLessonSection
                    todayBlock
                    upcomingBlock
                }
                dashboardColumn {
                    statCards
                    deadlinesBlock
                    quickActions
                    promoBlock
                }
            }
        }
    }

    private func dashboardColumn<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.xxl, content: content)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var groupChip: some View {
        HStack(spacing: Timora.Spacing.s) {
            Image(systemName: "person.2")
                .font(.system(size: 12, weight: .semibold))
            Text(store.group)
                .font(Timora.Font.calloutStrong)
            Text("·")
                .foregroundStyle(Timora.Color.inkTertiary)
            Text(store.currentInstitution.title)
                .font(Timora.Font.callout)
                .foregroundStyle(Timora.Color.inkSecondary)
                .lineLimit(1)
        }
        .foregroundStyle(Timora.Color.ink)
        .padding(.horizontal, Timora.Spacing.l)
        .frame(height: 38)
        .background(Timora.Color.surface)
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(Timora.Color.border, lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Открыть профиль")
    }

    private var todayBlock: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            todayTitle
            todaySection
        }
    }

    /// Следующий учебный день: вечером не нужно переключаться в расписание, чтобы понять, что завтра.
    @ViewBuilder
    private var upcomingBlock: some View {
        if let day = store.upcomingStudyDay {
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                TimoraSectionTitle(title: day.title,
                                   trailing: "\(day.lessons.count) \(TimoraPlural.pick(day.lessons.count, "пара", "пары", "пар"))")
                ForEach(day.lessons) { lesson in
                    LessonCompactRowLegacy(lesson: lesson, isNow: false)
                }
                Button {
                    Task { await store.timoraSelectDate(day.date) }
                    openTab(.schedule)
                } label: {
                    Label("Открыть в расписании", systemImage: "calendar")
                        .font(Timora.Font.captionStrong)
                        .foregroundStyle(Timora.Color.inkSecondary)
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
            }
        }
    }

    private var statCards: some View {
        HStack(spacing: Timora.Spacing.m) {
            Button { openTab(.study) } label: {
                StatCardLegacy(
                    value: "\(store.timoraUpcomingExams.count)",
                    title: TimoraPlural.sessionEvents(store.timoraUpcomingExams.count),
                    footer: store.timoraUpcomingExams.first.map { "Ближайшее · \($0.date)" } ?? "Пока нет"
                )
            }
            .buttonStyle(.plain)

            Button { openTab(.study) } label: {
                StatCardLegacy(
                    value: store.timoraAverageGrade.map { String(format: "%.1f", $0) } ?? "—",
                    title: "средний балл",
                    footer: store.timoraGrades.isEmpty
                        ? "Подключите ЭИОС"
                        : "из \(Int(store.timoraGradeScale.maximum)) · \(store.timoraGrades.count) \(TimoraPlural.grades(store.timoraGrades.count))"
                )
            }
            .buttonStyle(.plain)
        }
    }

    /// Дедлайны списком, а не одной карточкой: на iPad есть место для четырёх ближайших.
    @ViewBuilder
    private var deadlinesBlock: some View {
        let deadlines = Array(store.timoraDeadlines.filter { !$0.isOverdue }.prefix(4))
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            if FriendsStore.shared.isEnabled {
                friendsCard
            }
            TimoraSectionTitle(title: "Дедлайны", trailing: deadlines.isEmpty ? nil : "\(deadlines.count)")
            if deadlines.isEmpty {
                Button { openTab(.study) } label: { deadlineCard }
                    .buttonStyle(.plain)
            } else {
                ForEach(deadlines) { entry in
                    NavigationLink {
                        switch entry {
                        case .exam: RetakesView()
                        case .task: CourseTasksView()
                        }
                    } label: {
                        DeadlineRowLegacy(entry: entry)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// Частые переходы плитками — то, что на телефоне спрятано во вкладках и профиле.
    private var quickActions: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            TimoraSectionTitle(title: "Быстро")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: Timora.Spacing.m),
                                GridItem(.flexible(), spacing: Timora.Spacing.m)],
                      spacing: Timora.Spacing.m) {
                Button { openTab(.schedule) } label: {
                    QuickActionTileLegacy(title: "Неделя", subtitle: "Расписание", systemImage: "calendar")
                }
                .buttonStyle(.plain)
                if store.eiosAvailable {
                    NavigationLink { GradesViewLegacy() } label: {
                        QuickActionTileLegacy(title: "Оценки", subtitle: "Зачётка", systemImage: "chart.bar.doc.horizontal")
                    }
                    .buttonStyle(.plain)
                    NavigationLink { CertificatesViewLegacy() } label: {
                        QuickActionTileLegacy(title: "Справки", subtitle: "Заказ и статус", systemImage: "doc.text")
                    }
                    .buttonStyle(.plain)
                    Button { router.showsMap = true } label: {
                        QuickActionTileLegacy(title: "Карта", subtitle: "Корпуса и места", systemImage: "map")
                    }
                    .buttonStyle(.plain)
                }
                if store.teachersAvailable {
                    NavigationLink { TeachersView() } label: {
                        QuickActionTileLegacy(title: "Преподаватели", subtitle: "Где и когда", systemImage: "person.2")
                    }
                    .buttonStyle(.plain)
                }
                if attendance.roles.isActive, store.currentInstitution.id == AcademicInstitution.sibsutisID {
                    NavigationLink { MyAttendanceView() } label: {
                        QuickActionTileLegacy(title: "Посещаемость", subtitle: "Мои отметки", systemImage: "checkmark.circle")
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var promoBlock: some View {
        if !store.mainPromos.isEmpty {
            PromoCarousel(banners: store.mainPromos, rotateSeconds: store.promoRotateSeconds,
                          onShow: store.promoShown, onTap: openPromo)
        }
    }

    private func openPromo(_ banner: PromoBanner) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if let url = store.promoTapped(banner) { openURL(url) }
    }

    // MARK: Следующая пара

    @ViewBuilder
    private var nextLessonSection: some View {
        switch store.homeState {
        case .loading where store.todayLessons.isEmpty:
            TimoraSkeletonRow()
        case .failed(let message):
            TimoraErrorState(message: message) {
                Task { await store.timoraLoadHome(force: true) }
            }
        default:
            if let next = store.timoraNextLesson {
                nextLessonCard(next.lesson, isNow: next.isNow)
            } else {
                TimoraEmptyState(
                    icon: store.todayLessons.isEmpty ? "calendar.badge.checkmark" : "moon.stars",
                    title: store.todayLessons.isEmpty ? "Сегодня пар нет" : "Учебный день завершён",
                    message: store.todayLessons.isEmpty
                        ? "Можно выдохнуть. Расписание на другие дни — во вкладке «Расписание»."
                        : "Все пары на сегодня уже прошли."
                )
            }
        }
    }

    private func nextLessonCard(_ lesson: Lesson, isNow: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            nextLessonInfo(lesson, isNow: isNow)
                .accessibilityElement(children: .combine)

            // Личные заметки к этой паре — чтобы не забыть перед началом.
            let today = NSKDate.key(.timoraNow)
            let lessonNotes = notes.notes(on: today, lessons: store.todayLessons).byLesson[lesson.id] ?? []
            // Как на Android: под следующей парой — плашка «Добавить заметку к паре», если заметки включены.
            if notes.showsNotes || !lessonNotes.isEmpty {
                LessonNotesAccessory(lesson: lesson, notes: lessonNotes, showsAddButton: notes.showsNotes) { note in
                    noteEditor = NoteEditorContext(day: today, lesson: lesson, note: note)
                }
                .padding(.top, Timora.Spacing.m)
            }

            LessonPracticeAccessory(day: today, lesson: lesson, compact: true)

            // Отметка на паре — студенческая: на своей паре преподавателю она не нужна.
            if lesson.origin != .teaching {
                LessonCheckinView(lesson: lesson)
                    .padding(.top, Timora.Spacing.l)
            }
        }
        .padding(Timora.Spacing.xl)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .timoraCard(radius: Timora.Radius.hero, shadow: true)
        .overlay(alignment: .topTrailing) {
            if holiday == .newyear { HolidayBaubles() }
        }
        .lessonOriginFrame(lesson.origin, radius: Timora.Radius.hero)
    }

    @ViewBuilder
    private func nextLessonInfo(_ lesson: Lesson, isNow: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                TimoraOverline(text: isNow ? "Идёт сейчас" : "Следующая пара")
                if isNow, store.showsLessonCountdown, let left = store.minutesLeftInLesson {
                    Text("· осталось \(left) \(TimoraPlural.pick(left, "минута", "минуты", "минут"))")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                }
                Spacer()
                if !isNow, let countdown = TimoraClock.countdownText(to: lesson.start) {
                    TimoraBadge(text: countdown.uppercased(), style: .neutral)
                }
            }

            Text(Tr.subject(lesson.name))
                .font(Timora.Font.custom(21, .bold))
                .foregroundStyle(Timora.Color.ink)
                .padding(.top, Timora.Spacing.l)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: Timora.Spacing.s) {
                Label("\(lesson.start) — \(lesson.end)", systemImage: "clock")
                if !lesson.roomText.isEmpty, lesson.subgroupParts.isEmpty {
                    Label("ауд. \(lesson.roomText)", systemImage: "mappin.and.ellipse")
                }
            }
            .font(Timora.Font.callout)
            .foregroundStyle(Timora.Color.inkSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, Timora.Spacing.m)
            .overlay(alignment: .bottomTrailing) {
                if isNow, let theme = holiday, theme != .easter {
                    LessonTimerProgress(lesson: lesson, holiday: theme, showsRail: false)
                        .frame(width: 64, height: 5)
                        .offset(y: 4)
                        .allowsHitTesting(false)
                }
            }

            if lesson.origin == .teaching, !lesson.groupsText.isEmpty {
                Label("Группы: \(lesson.groupsText)", systemImage: "person.3")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .padding(.top, Timora.Spacing.s)
            } else if !lesson.subgroupParts.isEmpty {
                // У подгрупп свои кабинеты и преподаватели — показываем каждую.
                LessonSubgroupsViewLegacy(parts: lesson.subgroupParts)
                    .padding(.top, Timora.Spacing.m)
            } else if !lesson.teacherText.isEmpty {
                Label(Tr.person(lesson.teacherText), systemImage: "person")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .padding(.top, Timora.Spacing.s)
            }
            LessonOriginNoteLegacy(lesson: lesson,
                             overlapsTeaching: TeacherSchedule.overlapsTeaching(lesson, in: store.todayLessons))
                .padding(.top, lesson.origin == .studying ? Timora.Spacing.s : 0)
        }
    }

    // MARK: Короткая статистика

    private var statsSection: some View {
        VStack(spacing: Timora.Spacing.m) {
            HStack(spacing: Timora.Spacing.m) {
                Button { openTab(.study) } label: {
                    StatCardLegacy(
                        // Все события сессии (экзамены, зачёты, консультации), а не только пересдачи.
                        value: "\(store.timoraUpcomingExams.count)",
                        title: TimoraPlural.sessionEvents(store.timoraUpcomingExams.count),
                        footer: store.timoraUpcomingExams.first.map {
                            "Ближайшее · \($0.date)"
                        } ?? "Пока нет"
                    )
                }
                .buttonStyle(.plain)

                Button { openTab(.study) } label: {
                    StatCardLegacy(
                        value: store.timoraAverageGrade.map { String(format: "%.1f", $0) } ?? "—",
                        title: "средний балл",
                        footer: store.timoraGrades.isEmpty
                            ? "Подключите ЭИОС"
                            : "из \(Int(store.timoraGradeScale.maximum)) · \(store.timoraGrades.count) \(TimoraPlural.grades(store.timoraGrades.count))"
                    )
                }
                .buttonStyle(.plain)
            }

            // Друзья вместо «Ближайшего дедлайна» — если включены в настройках (по умолчанию дедлайн).
            if FriendsStore.shared.isEnabled {
                friendsCard
            } else {
                Button { openTab(.study) } label: {
                    deadlineCard
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Избранные друзья: кто сейчас на паре, у кого следующая, кто отдыхает. Нажатие — все друзья.
    private var friendsCard: some View {
        let friends = FriendsStore.shared
        let favorites = Array(friends.favoriteFriends.prefix(3))
        return NavigationLink { FriendsView() } label: {
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                HStack {
                    TimoraOverline(text: "Друзья")
                    Spacer()
                    if !friends.incoming.isEmpty {
                        TimoraBadge(text: "ЗАПРОСЫ: \(friends.incoming.count)", style: .ink)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Timora.Color.inkTertiary)
                }
                if favorites.isEmpty {
                    Text(friends.all.isEmpty ? "Добавьте друзей" : "Отметьте друзей звёздочкой")
                        .font(Timora.Font.headline)
                        .foregroundStyle(Timora.Color.ink)
                    Text(friends.all.isEmpty
                         ? "По ID из профиля Timora или вручную — здесь будет видно, кто из них сейчас на паре"
                         : "Избранные появятся здесь: кто на паре, а кто сегодня отдыхает")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(favorites) { friend in
                        FriendRow(friend: friend, status: friends.status(of: friend), compact: true)
                    }
                }
            }
            .padding(Timora.Spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .timoraCard(radius: Timora.Radius.large, shadow: true)
        }
        .buttonStyle(.plain)
        .task(id: favorites.map(\.id)) {
            await friends.refresh()
            await friends.loadToday(for: friends.favoriteFriends)
        }
    }

    private var deadlineCard: some View {
        HStack(spacing: Timora.Spacing.l) {
            VStack(alignment: .leading, spacing: Timora.Spacing.xs) {
                TimoraOverline(text: "Ближайший дедлайн")
                if let deadline = store.timoraNextDeadline {
                    Text(deadline.title)
                        .font(Timora.Font.headline)
                        .foregroundStyle(Timora.Color.ink)
                        .lineLimit(1)
                    Text(deadline.detail)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(1)
                } else {
                    Text("Пока ничего не горит")
                        .font(Timora.Font.headline)
                        .foregroundStyle(Timora.Color.ink)
                    Text(store.courseTasksAvailable
                         ? "Здесь появятся экзамены, пересдачи и несданные задания и тесты из ЭИОС"
                         : "Здесь появятся экзамены, зачёты и пересдачи из расписания сессии")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: Timora.Spacing.s)
            if let days = store.timoraNextDeadline?.daysText {
                TimoraBadge(text: days.uppercased(), style: .ink)
            }
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.large, shadow: true)
        .accessibilityElement(children: .combine)
    }

    // MARK: Сегодня

    @ViewBuilder
    private var todaySection: some View {
        switch store.homeState {
        case .loading where store.todayLessons.isEmpty:
            TimoraSkeletonList(count: 3)
        case .failed(let message):
            TimoraErrorState(message: message) {
                Task { await store.timoraLoadToday(force: true) }
            }
        default:
            if store.todayLessons.isEmpty {
                TimoraEmptyState(
                    icon: "calendar",
                    title: "Пар на сегодня нет",
                    message: "Проверьте другой день во вкладке «Расписание».",
                    actionTitle: "Обновить",
                    action: { Task { await store.timoraLoadToday(force: true) } }
                )
            } else {
                VStack(spacing: Timora.Spacing.m) {
                    ForEach(store.todayLessons) { lesson in
                        LessonCompactRowLegacy(
                            lesson: lesson,
                            isNow: store.timoraNextLesson?.isNow == true && store.timoraNextLesson?.lesson.id == lesson.id
                        )
                        // Окна на главной включаются отдельным тумблером: список за день
                        // короткий, и не всем нужно видеть в нём пустые промежутки.
                        if store.windowsOnHomeEnabled,
                           let window = ScheduleWindows.window(after: lesson, in: store.todayLessons) {
                            WindowCardLegacy(window: window)
                        }
                    }
                }
            }
        }
    }

    /// «Доброе утро, Иван». Без имени (гость) — просто «Доброе утро»: без висящей запятой.
    private var greetingLine: String {
        let name = session.account?.firstName.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? greeting : "\(greeting), \(name)"
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date.timoraNow) {
        case 5..<12: return "Доброе утро"
        case 12..<18: return "Добрый день"
        case 18..<23: return "Добрый вечер"
        default: return "Доброй ночи"
        }
    }
}

/// Небольшая карточка-метрика на главной.
struct StatCardLegacy: View {
    let value: String
    let title: String
    let footer: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value)
                .font(Timora.Font.metric)
                .foregroundStyle(Timora.Color.ink)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text(title)
                .font(Timora.Font.callout)
                .foregroundStyle(Timora.Color.inkSecondary)
                .padding(.top, 2)
            Text(footer)
                .font(Timora.Font.custom(11.5))
                .foregroundStyle(Timora.Color.inkTertiary)
                .padding(.top, Timora.Spacing.s)
                .lineLimit(1)
        }
        .padding(Timora.Spacing.l + 2)
        .frame(maxWidth: .infinity, minHeight: 112.5, alignment: .topLeading)
        .timoraCard(radius: Timora.Radius.card, shadow: true)
        .accessibilityElement(children: .combine)
    }
}


/// Плитка быстрого перехода на главной iPad: значок, название, подпись.
private struct QuickActionTileLegacy: View {
    let title: String
    let subtitle: String
    let systemImage: String

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Timora.Color.ink)
                .frame(width: 34, height: 34)
                .background(Timora.Color.surfaceMuted)
                .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(subtitle)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(Timora.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.large, shadow: true)
        .contentShape(RoundedRectangle(cornerRadius: Timora.Radius.large, style: .continuous))
        .hoverEffect(.lift)
        .accessibilityElement(children: .combine)
    }
}
