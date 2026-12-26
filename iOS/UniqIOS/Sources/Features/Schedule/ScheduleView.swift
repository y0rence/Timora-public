import SwiftUI

/// Расписание группы: неделя, выбранный день, пары и экспорт в Apple Календарь.
struct ScheduleView: View {
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var notes: NotesStore
    @EnvironmentObject private var attendance: AttendanceStore
    @EnvironmentObject private var router: TimoraRouter
    @State private var isExporting = false
    @State private var noteEditor: NoteEditorContext?
    @State private var lessonsEditor: GroupLessonsContext?
    /// Сдвиг пар во время свайпа: небольшой, чтобы жест чувствовался, но не «таскал» экран.
    @State private var swipeOffset: CGFloat = 0
    /// Полоска недели: сдвиг за пальцем, направление последней смены недели и общее пространство для «чёрной подложки».
    @State private var stripDrag: CGFloat = 0
    @State private var weekDirection: CGFloat = 1
    @Namespace private var weekSpace
    /// iPad: пара, открытая с доски «Неделя».
    @State private var boardLesson: BoardLessonContext?
    /// Какая карточка расписания сейчас раскрыта свайпом влево (одна на весь список).
    @State private var swipeOpenID: String?
    /// iPad: «День» или «Неделя» (столбцами). Запоминается; на узком экране всегда «День».
    @AppStorage(ScheduleLayoutMode.storageKey) private var layoutMode = ScheduleLayoutMode.week.rawValue
    @Environment(\.timoraContentWidth) private var contentWidth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL

    /// Пары в расписание добавляют староста и заместитель — им показываем «Добавить пару» и «Изменить».
    private var canEditGroupLessons: Bool { attendance.roles.isLeader }

    /// Неделя столбцами помещается: iPad рядом с боковой панелью и достаточно широкая область.
    private var boardFits: Bool {
        guard !dynamicTypeSize.isAccessibilitySize, let contentWidth else { return false }
        return TimoraLayout.fitsWeekBoard(TimoraLayout.usableWidth(contentWidth, .wide))
    }
    private var showsBoard: Bool { boardFits && layoutMode == ScheduleLayoutMode.week.rawValue }
    private var showsDaySidebar: Bool {
        !showsBoard && !dynamicTypeSize.isAccessibilitySize && TimoraLayout.isTwoColumn(contentWidth: contentWidth)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TimoraWordmark()
                    .padding(.top, Timora.Spacing.s)

                HStack(alignment: .center, spacing: Timora.Spacing.s) {
                    TimoraScreenTitle(title: "Расписание", subtitle: weekTitle)
                        .overlay {
                            HolidayHeaderOverlay(tab: .schedule)
                                .padding(.leading, 154)
                        }
                    Spacer(minLength: Timora.Spacing.s)
                    if boardFits { layoutPicker }
                    if canEditGroupLessons { addLessonButton }
                    scheduleMenu
                }
                .padding(.top, Timora.Spacing.l)

                if store.teacherSchedule.isActive {
                    TeacherScheduleBadge(settings: store.teacherSchedule)
                        .padding(.top, Timora.Spacing.s)
                }

                if !showsBoard && !showsDaySidebar {
                    weekStrip
                        .padding(.top, Timora.Spacing.xl)
                }

                weekNavigation
                    .padding(.top, showsBoard ? Timora.Spacing.xl : Timora.Spacing.m)

                if case .offline(let cached) = store.scheduleState {
                    TimoraOfflineNotice(issue: store.scheduleIssue, cached: cached, what: "расписание") {
                        Task { await store.timoraLoadSelectedDay(force: true) }
                    }
                    .padding(.top, Timora.Spacing.l)
                } else if store.showsStaleScheduleNotice {
                    TimoraOfflineNotice(issue: .server("Данные расписания СибГУТИ старше двух суток."),
                                        cached: true, what: "расписание") {
                        Task { await store.refreshServiceStatus() }
                    }
                    .padding(.top, Timora.Spacing.l)
                }

                if showsBoard {
                    weekBoard
                        .padding(.top, Timora.Spacing.l)
                } else if showsDaySidebar {
                    HStack(alignment: .top, spacing: Timora.Spacing.l) {
                        daySidebar.frame(width: 176)
                        dayLessons.frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    .padding(.top, Timora.Spacing.l)
                } else {
                    dayLessons
                        .padding(.top, Timora.Spacing.xl)
                }
            }
            .timoraScreenPadding(.wide)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .refreshable {
            async let status: Void = store.refreshServiceStatus()
            await store.invalidateSchedule()
            if showsBoard { await store.timoraLoadWeekBoard(force: true) }
            await status
        }
        .timoraScreenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .timoraStatusBarFade()
        .task(id: "\(store.currentInstitution.id)|\(store.group)") {
            await store.timoraLoadSelectedDay()
        }
        // Доска «Неделя»: при её появлении, смене недели, группы или вуза.
        .task(id: "\(showsBoard)|\(store.visibleWeekStartDate.timeIntervalSince1970)|\(store.currentInstitution.id)|\(store.group)") {
            if showsBoard { await store.timoraLoadWeekBoard() }
        }
        .sheet(item: $boardLesson) { context in
            BoardLessonSheet(context: context, isNow: isNow(context.lesson, on: context.day),
                             isChanged: store.isLessonChanged(signature: context.lesson.signature))
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $noteEditor) { context in
            NoteEditorSheet(context: context)
                .presentationDetents([.large])
        }
        .sheet(item: $lessonsEditor) { context in
            GroupLessonsSheet(context: context)
                .presentationDetents([.large])
        }
    }

    private var selectedDay: String { NSKDate.key(store.selectedDate) }

    private var daySidebar: some View {
        let calendar = Calendar.current
        return VStack(alignment: .leading, spacing: Timora.Spacing.xs) {
            ForEach(store.timoraVisibleWeek, id: \.timeIntervalSince1970) { day in
                let selected = calendar.isDate(day, inSameDayAs: store.selectedDate)
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    Task { await store.timoraSelectDate(day) }
                } label: {
                    HStack(spacing: Timora.Spacing.xs) {
                        Text(day, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated))
                            .font(Timora.Font.calloutStrong)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if notes.hasNotes(on: NSKDate.key(day)) {
                            Image(systemName: "note.text").font(.caption2)
                                .accessibilityLabel("Есть заметки")
                        }
                    }
                    .foregroundStyle(selected ? Timora.Color.onInk : Timora.Color.ink)
                    .padding(.horizontal, Timora.Spacing.m)
                    .frame(minHeight: 44)
                    .background(selected ? Timora.Color.ink : Color.clear,
                                in: RoundedRectangle(cornerRadius: Timora.Radius.medium))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .hoverEffect(.highlight)
            }
        }
        .padding(Timora.Spacing.s)
        .timoraCard(radius: Timora.Radius.large)
    }

    /// Пары выбранного дня со свайпом по дням.
    private var dayLessons: some View {
        lessonsSection
            .id(selectedDay)
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.22), value: selectedDay)
            // Скелетон растворяется, настоящие карточки проступают на его месте.
            .animation(.easeInOut(duration: 0.3), value: store.scheduleState)
            .offset(x: swipeOffset)
            .contentShape(Rectangle())
            .simultaneousGesture(store.swipeDaysEnabled ? daySwipe : nil)
    }

    /// После какой пары встаёт баннер: посередине дня (1–3 пары — после первой, 4–5 — после второй).
    private var promoIndex: Int { max(0, store.lessons.count / 2 - 1) }

    /// Основной баннер главной (слоты 2:1, листаются и сменяются сами) — тот же, что на главной.
    /// На iPad не растягивается на всю ширину расписания: иначе одна реклама заняла бы пол-экрана.
    private var dayPromo: some View {
        PromoCarousel(banners: store.mainPromos, rotateSeconds: store.promoRotateSeconds,
                      onShow: store.promoShown, onTap: openPromo)
            // Телефонная картинка 2:1 на всю ширину iPad заняла бы пол-экрана; iPad-версия (3:1) — во всю ширину.
            .frame(maxWidth: contentWidth == nil || store.mainPromos.allSatisfy(\.hasPadImage) ? .infinity : 620)
            .frame(maxWidth: .infinity)
            .transition(.opacity)
    }

    private func openPromo(_ banner: PromoBanner) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if let url = store.promoTapped(banner) { openURL(url) }
    }

    // MARK: iPad: неделя столбцами

    private var weekBoard: some View {
        WeekBoardView(
            days: store.timoraVisibleWeek,
            selectedDate: store.selectedDate,
            lessonsByDay: store.weekBoardDays,
            pending: store.weekBoardPending,
            hasNotes: { notes.hasNotes(on: $0) },
            isChanged: { store.isLessonChanged(signature: $0.signature) },
            isNow: { day, lesson in isNow(lesson, on: day) },
            onSelectDay: { day in Task { await store.timoraSelectDate(day) } },
            onOpenLesson: { day, lesson in boardLesson = BoardLessonContext(day: day, lesson: lesson) }
        )
    }

    /// «День · Неделя» — два режима расписания на iPad, в том же языке, что круглые кнопки шапки.
    private var layoutPicker: some View {
        HStack(spacing: 2) {
            ForEach(ScheduleLayoutMode.allCases) { mode in
                let isSelected = layoutMode == mode.rawValue
                Button {
                    withAnimation(.snappy(duration: 0.2)) { layoutMode = mode.rawValue }
                } label: {
                    Text(mode.title)
                        .font(Timora.Font.custom(13, .semibold))
                        .foregroundStyle(isSelected ? Timora.Color.onInk : Timora.Color.inkSecondary)
                        .padding(.horizontal, Timora.Spacing.m)
                        .frame(height: Timora.Size.icon - 6)
                        .background {
                            if isSelected { Capsule().fill(Timora.Color.ink) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(3)
        .background(Timora.Color.surface)
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(Timora.Color.border, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Вид расписания")
    }

    // MARK: Шапка

    private var scheduleMenu: some View {
        Menu {
            Button("Сегодня", systemImage: "calendar.badge.clock") { goToToday() }
            Button("Обновить", systemImage: "arrow.clockwise") {
                Task { await store.invalidateSchedule() }
            }
            Button("Добавить день в Календарь", systemImage: "calendar.badge.plus") {
                exportDay()
            }
            .disabled(store.lessons.isEmpty || isExporting)

        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Timora.Color.ink)
                .frame(width: Timora.Size.icon, height: Timora.Size.icon)
                .background(Timora.Color.surface)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Timora.Color.border, lineWidth: 1))
        }
        .accessibilityLabel("Действия с расписанием")
    }

    /// Карандаш старосты: добавить пару, которой ещё нет на сайте вуза. Тот же круг, что у меню, но тише.
    private var addLessonButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            lessonsEditor = GroupLessonsContext(focusID: 0, focusDay: store.selectedDate)
        } label: {
            Image(systemName: "pencil")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Timora.Color.ink)
                .frame(width: Timora.Size.icon, height: Timora.Size.icon)
                .background(Timora.Color.surface)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Timora.Color.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Добавить пару в расписание группы")
    }

    /// Свайп по парам: влево — следующий день, вправо — предыдущий. Срабатывает только на явно горизонтальный жест,
    /// чтобы не мешать прокрутке; пары слегка сдвигаются за пальцем и возвращаются на место.
    private var daySwipe: some Gesture {
        DragGesture(minimumDistance: 24, coordinateSpace: .local)
            .onChanged { value in
                let dx = value.translation.width, dy = value.translation.height
                guard abs(dx) > abs(dy) * 1.4 else { return }
                swipeOffset = max(-36, min(36, dx * 0.18))
            }
            .onEnded { value in
                let dx = value.translation.width, dy = value.translation.height
                let predicted = value.predictedEndTranslation.width
                withAnimation(.spring(response: 0.22, dampingFraction: 0.9)) { swipeOffset = 0 }
                guard abs(dx) > abs(dy) * 1.4, abs(dx) > 60 || abs(predicted) > 160 else { return }
                let step = dx < 0 ? 1 : -1
                guard let next = Calendar.current.date(byAdding: .day, value: step, to: store.selectedDate) else { return }
                UISelectionFeedbackGenerator().selectionChanged()
                Task { await store.timoraSelectDate(next) }
            }
    }

    /// Полоска дней: свайп по ней листает недели, даты едут за пальцем, а чёрная подложка выбранного дня
    /// плавно перетекает от дня к дню (matchedGeometryEffect). Новая неделя въезжает со стороны жеста.
    private var weekStrip: some View {
        let slide: AnyTransition = .asymmetric(
            insertion: .move(edge: weekDirection > 0 ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: weekDirection > 0 ? .leading : .trailing).combined(with: .opacity)
        )
        return HStack(spacing: Timora.Spacing.s) {
            ForEach(store.timoraVisibleWeek, id: \.timeIntervalSince1970) { day in
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    Task { await store.timoraSelectDate(day) }
                } label: {
                    DayPill(
                        date: day,
                        isSelected: Calendar.current.isDate(day, inSameDayAs: store.selectedDate),
                        isToday: Calendar.current.isDateInToday(day),
                        hasNotes: notes.hasNotes(on: NSKDate.key(day)),
                        namespace: weekSpace
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .id(store.visibleWeekStartDate)
        .transition(slide)
        .offset(x: stripDrag)
        .frame(maxWidth: .infinity)
        .clipped()
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: store.visibleWeekStartDate)
        .animation(.spring(response: 0.38, dampingFraction: 0.82), value: store.selectedDate)
        .simultaneousGesture(weekSwipe)
    }

    /// Свайп по полоске: влево — следующая неделя, вправо — прошлая. Полоска тянется за пальцем с сопротивлением.
    private var weekSwipe: some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .local)
            .onChanged { value in
                let dx = value.translation.width, dy = value.translation.height
                guard abs(dx) > abs(dy) * 1.2 else { return }
                stripDrag = max(-90, min(90, dx * 0.5))
            }
            .onEnded { value in
                let dx = value.translation.width, dy = value.translation.height
                let predicted = value.predictedEndTranslation.width
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { stripDrag = 0 }
                guard abs(dx) > abs(dy) * 1.2, abs(dx) > 50 || abs(predicted) > 130 else { return }
                shiftWeek(dx < 0 ? 1 : -1)
            }
    }

    private func shiftWeek(_ step: Int) {
        weekDirection = CGFloat(step)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task { await store.timoraShiftWeek(by: step) }
    }

    /// «Сегодня»: календарь мягко возвращается к текущей дате — с той стороны, где она находится.
    private func goToToday() {
        let start = store.visibleWeekStartDate
        let end = Calendar.current.date(byAdding: .day, value: 7, to: start) ?? start
        let now = Date.timoraNow
        if now < start { weekDirection = -1 } else if now >= end { weekDirection = 1 }
        UISelectionFeedbackGenerator().selectionChanged()
        Task { await store.timoraGoToToday() }
    }

    private var weekNavigation: some View {
        HStack {
            Button {
                shiftWeek(-1)
            } label: {
                Label("Прошлая", systemImage: "chevron.left")
            }
            Spacer()
            Button("Сегодня") { goToToday() }
            Spacer()
            Button {
                shiftWeek(1)
            } label: {
                Label("Следующая", systemImage: "chevron.right")
                    .labelStyle(TrailingIconLabel())
            }
        }
        .font(Timora.Font.captionStrong)
        .foregroundStyle(Timora.Color.inkSecondary)
        .buttonStyle(.plain)
    }

    // MARK: Пары

    @ViewBuilder
    private var lessonsSection: some View {
        switch store.scheduleState {
        #if DEBUG
        case _ where UserDefaults.standard.bool(forKey: "timora.demoSkeleton"):
            TimoraSkeletonList(count: 4, style: .lesson)
        #endif
        case .loading where store.lessons.isEmpty:
            TimoraSkeletonList(count: 4, style: .lesson)
        case .failed(let message):
            TimoraErrorState(message: message) {
                Task { await store.timoraLoadSelectedDay(force: true) }
            }
        default:
            if store.lessons.isEmpty {
                // Пару отменили, а заметка к ней осталась — показываем её над «Пар нет».
                let orphans = notes.notes(on: selectedDay, lessons: []).orphans
                if !orphans.isEmpty {
                    OrphanNotesCard(notes: orphans) { openNote($0) }
                        .padding(.bottom, Timora.Spacing.m)
                }
                TimoraEmptyState(
                    icon: "calendar.badge.checkmark",
                    title: "Пар нет",
                    message: "На \(DateFormatter.timoraShortDay.string(from: store.selectedDate)) занятий не найдено.",
                    actionTitle: "Обновить",
                    action: { Task { await store.timoraLoadSelectedDay(force: true) } }
                )
                if !store.mainPromos.isEmpty {
                    dayPromo
                        .padding(.top, Timora.Spacing.l)
                }
            } else {
                let lessons = store.lessons
                let dayNotes = notes.notes(on: selectedDay, lessons: lessons)
                let windows = store.windowsEnabled ? ScheduleWindows.between(lessons) : []
                VStack(spacing: Timora.Spacing.s + 1) {
                    if !dayNotes.orphans.isEmpty {
                        OrphanNotesCard(notes: dayNotes.orphans) { openNote($0) }
                    }
                    ForEach(Array(lessons.enumerated()), id: \.element.id) { index, lesson in
                        lessonRow(lesson, dayNotes: dayNotes)

                        // Окно показываем сразу после пары, за которой оно идёт.
                        if let window = windows.first(where: { $0.start == lesson.end }) {
                            WindowCard(window: window)
                        }
                        // Основной баннер главной — между парами, примерно посередине дня.
                        if index == promoIndex, !store.mainPromos.isEmpty {
                            dayPromo
                                .padding(.vertical, Timora.Spacing.xs)
                        }
                    }
                }
            }
        }
    }

    /// Карточка пары в списке. Нажатие открывает подробности; свайп вправо кладёт пару в избранное,
    /// свайп влево открывает «Заметку» и «Аудиторию» — ничего, что удаляет данные.
    private func lessonRow(_ lesson: Lesson, dayNotes: NotesStore.DayNotes) -> some View {
        let favorite = store.isFavorite(lesson)
        var actions: [SwipeAction] = []
        if notes.showsNotes {
            actions.append(SwipeAction(title: "Заметка", icon: "note.text", tint: Timora.Color.ink) {
                noteEditor = NoteEditorContext(day: selectedDay, lesson: lesson, note: nil)
            })
        }
        if store.roomButtonEnabled, !lesson.roomText.isEmpty {
            actions.append(SwipeAction(title: "Аудитория", icon: "mappin.and.ellipse", tint: Timora.Color.inkSecondary) {
                router.showsMap = true
            })
        }
        return TimoraSwipeCard(
            id: lesson.id.uuidString,
            openID: $swipeOpenID,
            // Свайп по дням уже занимает горизонталь — не спорим с ним.
            isEnabled: !store.swipeDaysEnabled,
            leading: SwipeLeadingAction(title: favorite ? "Убрать из избранного" : "В избранное",
                                        icon: "bookmark", activeIcon: "bookmark.fill", isOn: favorite) {
                store.toggleFavorite(lesson)
            },
            trailing: actions,
            onTap: {
                UISelectionFeedbackGenerator().selectionChanged()
                boardLesson = BoardLessonContext(day: store.selectedDate, lesson: lesson)
            }
        ) {
            LessonCard(
                lesson: lesson,
                isChanged: store.isLessonChanged(signature: lesson.signature),
                isNow: isNow(lesson),
                hasNotes: notes.showsNotes && !(dayNotes.byLesson[lesson.id] ?? []).isEmpty,
                // Карандаш старосты — кнопка внутри карточки: нажатие на карточку целиком обрабатывает свайп-контейнер.
                onEditCustom: editAction(for: lesson),
                overlapsTeaching: TeacherSchedule.overlapsTeaching(lesson, in: store.lessons),
                isFavorite: favorite,
                onToggleFavorite: { store.toggleFavorite(lesson) }
            )
            .favoriteTrace(isOn: favorite)
        }
    }

    /// Карандаш в строке «Добавил староста»: только у старосты и заместителя и только у их пар.
    private func editAction(for lesson: Lesson) -> (() -> Void)? {
        guard let custom = lesson.custom, custom.id > 0, canEditGroupLessons else { return nil }
        return {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            lessonsEditor = GroupLessonsContext(focusID: custom.id, focusDay: store.selectedDate)
        }
    }

    /// Заметка без пары в этот день: правка относительно той пары, к которой её писали.
    private func openNote(_ note: LessonNote) {
        let lesson = store.lessons.first { $0.start == note.start && NotesStore.same($0.name, note.name) }
            ?? Lesson(start: note.start, end: "", name: note.name, type: note.type, teachers: [], room: "")
        noteEditor = NoteEditorContext(day: note.date, lesson: lesson, note: note)
    }

    private func isNow(_ lesson: Lesson) -> Bool {
        isNow(lesson, on: store.selectedDate)
    }

    private func isNow(_ lesson: Lesson, on day: Date) -> Bool {
        // Подписка на минутные часы: с @Observable экран перерисовывается только от того, что читает.
        _ = store.clockMinute
        guard Calendar.current.isDateInToday(day),
              let start = lesson.startMinutes,
              let end = lesson.endMinutes else { return false }
        let now = TimoraClock.currentMinutes()
        return start <= now && now < end
    }

    private var weekTitle: String {
        let week = store.timoraVisibleWeek
        guard let first = week.first, let last = week.last else { return "" }
        // «21–26 сентября»; неделя на стыке месяцев — «29 сентября – 4 октября».
        let calendar = Calendar.current
        guard calendar.component(.month, from: first) == calendar.component(.month, from: last) else {
            return "\(DateFormatter.timoraDayMonth.string(from: first)) – \(DateFormatter.timoraDayMonth.string(from: last))"
        }
        return "\(calendar.component(.day, from: first))–\(DateFormatter.timoraDayMonth.string(from: last))"
    }

    private func exportDay() {
        guard !store.lessons.isEmpty else { return }
        isExporting = true
        Task {
            do {
                let added = try await CalendarExporter.addLessons(store.lessons, on: store.selectedDate)
                store.toast = added > 0 ? "Добавлено в Календарь: \(added)" : "Нечего добавлять"
            } catch {
                store.toast = (error as? LocalizedError)?.errorDescription ?? "Не удалось добавить в Календарь"
            }
            isExporting = false
        }
    }
}

private struct DayPill: View {
    let date: Date
    let isSelected: Bool
    let isToday: Bool
    var hasNotes = false
    let namespace: Namespace.ID
    var body: some View {
        let selectedInk = Timora.Color.onInk
        VStack(spacing: Timora.Spacing.s) {
            Text(DateFormatter.timoraWeekdayShort.string(from: date).uppercased())
                .font(Timora.Font.custom(10.5, .semibold))
                .foregroundStyle(isSelected ? selectedInk.opacity(0.80) : Timora.Color.inkSecondary)
            Text("\(Calendar.current.component(.day, from: date))")
                .font(Timora.Font.custom(17, .bold))
                .foregroundStyle(isSelected ? selectedInk : Timora.Color.ink)
                // Точка — в этот день есть личные заметки.
                .overlay(alignment: .bottom) {
                    if hasNotes {
                        Circle().fill(Timora.Color.warning).frame(width: 4, height: 4).offset(y: 7.5)
                    }
                }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 57)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                    .fill(Timora.Color.surface)
                RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                    .strokeBorder(isToday ? Timora.Color.ink.opacity(0.35) : Timora.Color.border, lineWidth: 1)
                // Чёрная подложка одна на всю полоску и перетекает между днями.
                if isSelected {
                    RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                        .fill(Timora.Color.ink)
                        .matchedGeometryEffect(id: "selectedDay", in: namespace)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(DateFormatter.timoraFullDay.string(from: date))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Label с иконкой справа от текста.
struct TrailingIconLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Timora.Spacing.xs) {
            configuration.title
            configuration.icon
        }
    }
}

/// Вид расписания на iPad: один день или вся неделя столбцами.
enum ScheduleLayoutMode: String, CaseIterable, Identifiable {
    case day, week

    static let storageKey = "schedule.ipadLayout"

    var id: String { rawValue }
    var title: String { self == .day ? "День" : "Неделя" }
}
