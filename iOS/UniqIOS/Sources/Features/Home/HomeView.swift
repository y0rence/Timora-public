import SwiftUI

/// Главная: «что у меня сегодня» — следующая пара, короткая статистика и расписание на день.
struct HomeView: View {
    let openTab: (TimoraTab) -> Void

    @Environment(AppStore.self) private var store
    @EnvironmentObject private var session: TimoraSession
    @EnvironmentObject private var attendance: AttendanceStore
    @EnvironmentObject private var notes: NotesStore
    @Environment(\.openURL) private var openURL
    /// Пара, которая только что закончилась: карточка на несколько секунд показывает «Завершено» с полной полоской.
    @State private var finishedHold: Lesson?
    /// Идущая сейчас пара — чтобы заметить момент, когда она закончилась.
    @State private var liveLesson: Lesson?
    @State private var noteEditor: NoteEditorContext?
    @State private var planLesson: Lesson?
    @Environment(\.timoraContentWidth) private var contentWidth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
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
                } else if store.showsStaleScheduleNotice {
                    TimoraOfflineNotice(issue: .server("Данные расписания СибГУТИ старше двух суток."),
                                        cached: true, what: "расписание") {
                        Task { await store.refreshServiceStatus() }
                    }
                    .padding(.top, Timora.Spacing.l)
                }

                if columns >= 2 {
                    dashboard
                        .padding(.top, Timora.Spacing.xxl)
                } else {
                    overviewColumn
                        .padding(.top, Timora.Spacing.xl)

                    // В сессию (с 22 декабря по 30 января) экзамены — на главную, под ближайшей парой.
                    SessionExamsBlock()
                        .padding(.top, Timora.Spacing.xxxl)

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
        .sheet(item: $planLesson) { lesson in
            RoomPlanSheet(lesson: lesson)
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
                .padding(.top, Timora.Spacing.m)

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
    private var columns: Int { dynamicTypeSize.isAccessibilitySize ? 1 : TimoraLayout.columns(contentWidth: contentWidth) }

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
                    SessionExamsBlock()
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
                    SessionExamsBlock()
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
                    LessonCompactRow(lesson: lesson, isNow: false)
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
                StatCard(
                    value: "\(store.timoraUpcomingExams.count)",
                    title: TimoraPlural.sessionEvents(store.timoraUpcomingExams.count),
                    footer: store.timoraUpcomingExams.first.map { "Ближайшее · \($0.date)" } ?? "Пока нет"
                )
            }
            .buttonStyle(.plain)

            Button { openTab(.study) } label: {
                StatCard(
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

    /// Блок под парами на iPad: только друзья (если включены). Дедлайны живут на экране «Учёба».
    @ViewBuilder
    private var deadlinesBlock: some View {
        if FriendsStore.shared.isEnabled {
            friendsCard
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
                    QuickActionTile(title: "Неделя", subtitle: "Расписание", systemImage: "calendar")
                }
                .buttonStyle(.plain)
                if store.eiosAvailable {
                    NavigationLink { GradesView() } label: {
                        QuickActionTile(title: "Оценки", subtitle: "Зачётка", systemImage: "chart.bar.doc.horizontal")
                    }
                    .buttonStyle(.plain)
                    NavigationLink { CertificatesView() } label: {
                        QuickActionTile(title: "Справки", subtitle: "Заказ и статус", systemImage: "doc.text")
                    }
                    .buttonStyle(.plain)
                    Button { router.showsMap = true } label: {
                        QuickActionTile(title: "Карта", subtitle: "Корпуса и места", systemImage: "map")
                    }
                    .buttonStyle(.plain)
                }
                if store.teachersAvailable {
                    NavigationLink { TeachersView() } label: {
                        QuickActionTile(title: "Преподаватели", subtitle: "Где и когда", systemImage: "person.2")
                    }
                    .buttonStyle(.plain)
                }
                if attendance.roles.isActive, store.currentInstitution.id == AcademicInstitution.sibsutisID {
                    NavigationLink { MyAttendanceView() } label: {
                        QuickActionTile(title: "Посещаемость", subtitle: "Мои отметки", systemImage: "checkmark.circle")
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

    private var nextLessonSection: some View {
        Group {
            switch store.homeState {
            case .loading where store.todayLessons.isEmpty:
                TimoraSkeletonRow()
            case .failed(let message):
                TimoraErrorState(message: message) {
                    Task { await store.timoraLoadHome(force: true) }
                }
            default:
                if let done = finishedHold {
                    VStack(alignment: .leading, spacing: Timora.Spacing.s + 1) {
                        nextLessonCard(done, isNow: false, finished: true)
                            .id("done|\(lessonKey(done))")
                            .transition(.opacity)
                    }
                } else if let next = store.timoraNextLesson {
                    VStack(alignment: .leading, spacing: Timora.Spacing.s + 1) {
                        nextLessonCard(next.lesson, isNow: next.isNow)
                            // Закончилась пара — карточка уезжает, на её месте следующая со своим статусом.
                            .id("\(lessonKey(next.lesson))|\(next.isNow)")
                            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                                    removal: .move(edge: .leading).combined(with: .opacity)))
                    }
                    .animation(.spring(response: 0.55, dampingFraction: 0.86),
                               value: "\(lessonKey(next.lesson))|\(next.isNow)")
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
        .onChange(of: heroKey) { _, _ in noteLessonEnded() }
        .onAppear { liveLesson = store.timoraNextLesson.flatMap { $0.isNow ? $0.lesson : nil } }
    }

    /// Какая пара и в каком статусе сейчас в карточке: смена ключа — начало, конец или переход к следующей паре.
    private var heroKey: String {
        guard let next = store.timoraNextLesson else { return "none" }
        return "\(lessonKey(next.lesson))|\(next.isNow)"
    }

    /// Пара между перезагрузками списка получает новый UUID, поэтому узнаём её по времени и названию.
    private func lessonKey(_ lesson: Lesson) -> String { "\(lesson.start)|\(lesson.name)" }

    /// Идущая пара закончилась — на несколько секунд карточка остаётся с «Завершено», потом уступает следующей.
    private func noteLessonEnded() {
        let current = store.timoraNextLesson
        if let previous = liveLesson, current.map({ lessonKey($0.lesson) }) != lessonKey(previous) || current?.isNow != true {
            withAnimation(.easeInOut(duration: 0.4)) { finishedHold = previous }
            Task {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                withAnimation(.easeInOut(duration: 0.5)) { finishedHold = nil }
            }
        }
        liveLesson = current.flatMap { $0.isNow ? $0.lesson : nil }
    }

    /// Главное на экране: пара, которая идёт сейчас или будет следующей. Тёмная карточка с крупным названием,
    /// временем, аудиторией и быстрыми действиями — за пару секунд видно, где быть и что делать.
    private func nextLessonCard(_ lesson: Lesson, isNow: Bool, finished: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            nextLessonInfo(lesson, isNow: isNow, finished: finished)
                .accessibilityElement(children: .combine)

            if !finished {
                heroActions(lesson)
                    .padding(.top, Timora.Spacing.l)

                // Отметка на паре — студенческая: на своей паре преподавателю она не нужна.
                if lesson.origin != .teaching {
                    LessonCheckinView(lesson: lesson, onDark: true)
                        .padding(.top, Timora.Spacing.m)
                }
            }
        }
        .padding(Timora.Spacing.xl)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .timoraDarkCard(radius: Timora.Radius.hero)
        .overlay(alignment: .topTrailing) {
            if holiday == .newyear { HolidayBaubles() }
        }
        .lessonOriginFrame(lesson.origin, radius: Timora.Radius.hero)
    }

    @ViewBuilder
    private func nextLessonInfo(_ lesson: Lesson, isNow: Bool, finished: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Timora.Spacing.s) {
                // Спокойный статус без мигания: зелёная точка — идёт, серая — закончилась.
                Circle()
                    .fill(isNow ? Timora.Color.onInkHigh : finished ? Timora.Color.onInk.opacity(0.4) : lesson.kind.tint)
                    .frame(width: 8, height: 8)
                Text(finished ? "ЗАВЕРШЕНО" : isNow ? "ИДЁТ СЕЙЧАС" : "СЛЕДУЮЩАЯ ПАРА")
                    .font(Timora.Font.overline)
                    .tracking(0.6)
                    .foregroundStyle(isNow ? Timora.Color.onInkHigh : Timora.Color.onInk.opacity(0.72))
                    .contentTransition(.opacity)
                Spacer(minLength: Timora.Spacing.s)
                if let pill = heroPill(lesson, isNow: isNow) {
                    Text(pill)
                        .font(Timora.Font.captionStrong)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(.snappy, value: pill)
                        .foregroundStyle(Timora.Color.onInk)
                        .padding(.horizontal, Timora.Spacing.m)
                        .frame(height: 26)
                        .background(Timora.Color.onInk.opacity(0.16), in: Capsule())
                }
            }

            Text(Tr.subject(lesson.name))
                .font(Timora.Font.custom(22, .bold))
                .foregroundStyle(Timora.Color.onInk)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Timora.Spacing.m + 1)

            HStack(spacing: Timora.Spacing.l) {
                Label("\(lesson.start) — \(lesson.end)", systemImage: "clock")
                if !lesson.roomText.isEmpty, lesson.subgroupParts.isEmpty {
                    Label("ауд. \(lesson.roomText)", systemImage: "mappin.and.ellipse")
                }
            }
            .font(Timora.Font.custom(14, .semibold))
            .foregroundStyle(Timora.Color.onInk.opacity(0.9))
            .padding(.top, Timora.Spacing.m)

            if isNow || finished {
                LessonTimerProgress(lesson: lesson, finished: finished, holiday: holiday)
                    .padding(.top, Timora.Spacing.m + 1)
            }

            if lesson.origin == .teaching, !lesson.groupsText.isEmpty {
                Label("Группы: \(lesson.groupsText)", systemImage: "person.3")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.onInk.opacity(0.7))
                    .padding(.top, Timora.Spacing.m)
            } else if !lesson.subgroupParts.isEmpty {
                // У подгрупп свои кабинеты и преподаватели — показываем каждую.
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(lesson.subgroupParts.enumerated()), id: \.offset) { _, part in
                        Text(heroSubgroupLine(part))
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.onInk.opacity(0.78))
                            .lineLimit(2)
                    }
                }
                .padding(.top, Timora.Spacing.m)
            } else {
                let meta = heroMeta(lesson)
                if !meta.isEmpty {
                    Text(meta)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.onInk.opacity(0.68))
                        .lineLimit(2)
                        .padding(.top, Timora.Spacing.m)
                }
            }
            LessonOriginNote(lesson: lesson,
                             overlapsTeaching: TeacherSchedule.overlapsTeaching(lesson, in: store.todayLessons))
                .padding(.top, lesson.origin == .studying ? Timora.Spacing.s : 0)
        }
    }

    /// «Лекция · Иванов И. И.» — тип занятия и преподаватель тихой строкой.
    private func heroMeta(_ lesson: Lesson) -> String {
        var pieces: [String] = []
        let type = lesson.type.trimmingCharacters(in: .whitespaces)
        if !type.isEmpty { pieces.append(type) }
        if !lesson.teacherText.isEmpty { pieces.append(Tr.person(lesson.teacherText)) }
        return pieces.joined(separator: " · ")
    }

    private func heroSubgroupLine(_ part: LessonPart) -> String {
        var pieces: [String] = []
        if !part.subgroup.isEmpty { pieces.append(part.subgroup) }
        if !part.room.isEmpty { pieces.append("ауд. \(part.room)") }
        if !part.teacherText.isEmpty { pieces.append(Tr.person(part.teacherText)) }
        return pieces.joined(separator: " · ")
    }

    /// «ещё 40 мин» у идущей пары и «через 25 мин» у следующей.
    private func heroPill(_ lesson: Lesson, isNow: Bool) -> String? {
        if isNow {
            guard store.showsLessonCountdown, let left = store.minutesLeftInLesson else { return nil }
            return "ещё \(left) мин"
        }
        return TimoraClock.countdownText(to: lesson.start)
    }

    /// Есть ли у пары аудитория, которую можно показать на плане (общая или у подгрупп).
    private func lessonHasRoom(_ lesson: Lesson) -> Bool {
        // Планы этажей есть только у СибГУТИ (и в демо-режиме для App Review) — у остальных вузов кнопки нет.
        let institution = store.currentInstitution.id
        guard institution == AcademicInstitution.sibsutisID || institution == "demo" else { return false }
        if !lesson.roomText.isEmpty { return true }
        return lesson.subgroupParts.contains { !$0.room.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// Быстрые действия: куда идти (аудитория → карта) и заметка к паре.
    @ViewBuilder
    private func heroActions(_ lesson: Lesson) -> some View {
        let today = NSKDate.key(.timoraNow)
        let lessonNotes = notes.notes(on: today, lessons: store.todayLessons).byLesson[lesson.id] ?? []
        HStack(spacing: Timora.Spacing.s) {
            // Как на Android: «Добавить заметку к паре», если заметки включены; уже есть — «Заметки · N».
            if notes.showsNotes || !lessonNotes.isEmpty {
                HeroActionButton(title: lessonNotes.isEmpty ? "Заметка" : "Заметки · \(lessonNotes.count)", icon: "note.text") {
                    noteEditor = NoteEditorContext(day: today, lesson: lesson, note: lessonNotes.first)
                }
            }
            // «Карта»: план этажа с аудиторией; у пары по подгруппам внутри переключатель подгрупп.
            if lessonHasRoom(lesson) {
                HeroActionButton(title: "Карта", icon: "map") {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    planLesson = lesson
                }
            }
            LessonPracticeAccessory(day: today, lesson: lesson, compact: true, onHero: true)
            Spacer(minLength: 0)
        }
    }

    /// Следующая пара после героя — маленьким блоком: «Далее» (если сейчас идёт пара) или «Затем».
    @ViewBuilder
    private func nextUpRow(after lesson: Lesson, isNow: Bool) -> some View {
        let anchor = lesson.startMinutes ?? 0
        if let upcoming = store.todayLessons.first(where: { ($0.startMinutes ?? 0) > anchor }) {
            HStack(spacing: Timora.Spacing.m) {
                Text(isNow ? "ДАЛЕЕ" : "ЗАТЕМ")
                    .font(Timora.Font.custom(10.5, .bold))
                    .tracking(0.5)
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .frame(width: 42, alignment: .leading)
                LessonKindMarker(kind: upcoming.kind, width: 3)
                    .frame(height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(Tr.subject(upcoming.name))
                        .font(Timora.Font.custom(13.5, .semibold))
                        .foregroundStyle(Timora.Color.ink)
                        .lineLimit(1)
                    Text(nextUpDetail(upcoming))
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Timora.Spacing.l)
            .padding(.vertical, Timora.Spacing.s + 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .timoraCard(radius: Timora.Radius.medium)
            .accessibilityElement(children: .combine)
        }
    }

    private func nextUpDetail(_ lesson: Lesson) -> String {
        var pieces = ["\(lesson.start) — \(lesson.end)"]
        if !lesson.roomText.isEmpty, lesson.subgroupParts.isEmpty { pieces.append("ауд. \(lesson.roomText)") }
        return pieces.joined(separator: " · ")
    }

    // MARK: Короткая статистика

    /// Под карточкой пары на главной — только друзья (если включены в настройках). События сессии, средний балл,
    /// «Затем» и ближайший дедлайн убраны (решение владельца 11.11): всё это — на экране «Учёба».
    @ViewBuilder
    private var statsSection: some View {
        if FriendsStore.shared.isEnabled {
            friendsCard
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

    /// Ближайший дедлайн одной строкой: значок, название, срок. Подробности — во вкладке «Учёба».
    private var deadlineCard: some View {
        HStack(spacing: Timora.Spacing.m) {
            Image(systemName: store.timoraNextDeadline == nil ? "checkmark.circle" : "flag.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(store.timoraNextDeadline == nil ? Timora.Color.positive : Timora.Color.warning)
                .frame(width: 30, height: 30)
                .background((store.timoraNextDeadline == nil ? Timora.Color.positive : Timora.Color.warning).opacity(0.13),
                            in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                if let deadline = store.timoraNextDeadline {
                    Text(deadline.title)
                        .font(Timora.Font.custom(13.5, .semibold))
                        .foregroundStyle(Timora.Color.ink)
                        .lineLimit(1)
                    Text(deadline.detail)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(1)
                } else {
                    Text("Пока ничего не горит")
                        .font(Timora.Font.custom(13.5, .semibold))
                        .foregroundStyle(Timora.Color.ink)
                    Text("Экзамены, пересдачи и несданные работы появятся здесь")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: Timora.Spacing.s)
            if let days = store.timoraNextDeadline?.daysText {
                TimoraBadge(text: days.uppercased(), style: .ink)
            }
        }
        .padding(.horizontal, Timora.Spacing.m + 1)
        .padding(.vertical, Timora.Spacing.s + 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.medium)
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
                let lessons = store.todayLessons
                let current = store.timoraNextLesson
                let liveID = current?.isNow == true ? current?.lesson.id : nil
                let windows = store.windowsOnHomeEnabled ? ScheduleWindows.between(lessons) : []
                VStack(spacing: Timora.Spacing.m) {
                    ForEach(lessons) { lesson in
                        let isLive = lesson.id == liveID
                        // Идущая пара подробно показана в карточке сверху — в списке она одной строкой.
                        LessonCompactRow(lesson: lesson, isNow: isLive, condensed: isLive)
                        // Окна на главной включаются отдельным тумблером: список за день
                        // короткий, и не всем нужно видеть в нём пустые промежутки.
                        if let window = windows.first(where: { $0.start == lesson.end }) {
                            WindowCard(window: window)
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

/// Небольшая карточка-метрика (iPad и вкладка «Учёба»).
struct StatCard: View {
    let value: String
    let title: String
    let footer: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value)
                .font(Timora.Font.custom(28, .bold))
                .foregroundStyle(Timora.Color.ink)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text(title)
                .font(Timora.Font.callout)
                .foregroundStyle(Timora.Color.inkSecondary)
                .padding(.top, 1)
            Text(footer)
                .font(Timora.Font.custom(11.5))
                .foregroundStyle(Timora.Color.inkTertiary)
                .padding(.top, Timora.Spacing.xs + 1)
                .lineLimit(1)
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
        .timoraCard(radius: Timora.Radius.large, shadow: true)
        .accessibilityElement(children: .combine)
    }
}

/// Метрика одной строкой для главной: число слева, подпись справа. Занимает вдвое меньше места, чем StatCard.
struct CompactStat: View {
    let value: String
    /// Цвет числа (у среднего балла — по уровню); nil — обычный.
    var tint: Color? = nil
    let title: String
    let footer: String

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            Text(value)
                .font(Timora.Font.custom(24, .bold))
                .monospacedDigit()
                .foregroundStyle(tint ?? Timora.Color.ink)
                .contentTransition(.numericText())
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(footer)
                    .font(Timora.Font.custom(10.5))
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Timora.Spacing.m + 1)
        .padding(.vertical, Timora.Spacing.s + 1)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
    }
}

/// Кнопка быстрого действия на тёмной карточке пары.
struct HeroActionButton: View {
    let title: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(Timora.Font.captionStrong)
                .foregroundStyle(Timora.Color.onInk)
                .padding(.horizontal, Timora.Spacing.l)
                .frame(height: 34)
                .background(Timora.Color.onInk.opacity(0.16), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Тонкая полоска прогресса на тёмной карточке.
struct LessonTimerProgress: View {
    let lesson: Lesson
    var finished = false
    var holiday: Holiday? = nil
    var showsRail = true
    @Environment(\.timoraHolidayVisible) private var visible
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TimelineView(.animation(minimumInterval: 1, paused: finished || !visible || phase != .active)) { _ in
            let fraction = finished ? 1 : progress(at: .timoraNow)
            if showsRail {
                ProgressView(value: fraction)
                    .progressViewStyle(HeroProgressStyle())
                    .accessibilityLabel("Прошло времени пары")
                    .overlay { marker(fraction) }
            } else {
                marker(fraction)
            }
        }
    }

    @ViewBuilder
    private func marker(_ fraction: Double) -> some View {
        if let holiday, holiday != .easter {
            HolidayLessonMarker(fraction: fraction, holiday: holiday, finished: finished)
        }
    }

    private func progress(at now: Date) -> Double {
        guard let start = lesson.startMinutes, let end = lesson.endMinutes, end > start else { return 0 }
        let seconds = Double(Calendar.current.component(.second, from: now)) / 60
        let passed = Double(TimoraClock.currentMinutes(now) - start) + seconds
        return min(1, max(0, passed / Double(end - start)))
    }
}

struct HeroProgressStyle: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        HeroProgressBar(fraction: configuration.fractionCompleted ?? 0)
    }
}

/// Полоска сразу показывает текущее значение (без «заполнения» при запуске), дальше плавно подтягивается раз в секунду.
private struct HeroProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Timora.Color.onInk.opacity(0.2))
                Capsule().fill(Timora.Color.onInk)
                    .frame(width: proxy.size.width * CGFloat(fraction))
                    .animation(.linear(duration: 1), value: fraction)
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}

extension String {
    /// «понедельник, 8 сентября» → «Понедельник, 8 сентября».
    var capitalizedFirst: String {
        guard let first else { return self }
        return first.uppercased() + dropFirst()
    }
}

/// Плитка быстрого перехода на главной iPad: значок, название, подпись.
private struct QuickActionTile: View {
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
