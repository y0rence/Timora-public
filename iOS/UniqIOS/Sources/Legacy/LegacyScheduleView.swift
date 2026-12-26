// Прежний дизайн (6.5, ветка ios-6.5-baseline): копия экрана для переключателя «Дизайн» в профиле.
// Сгенерирована из коммита feeb30d — не править вручную; новый дизайн живёт в одноимённых файлах без суффикса Legacy.
import SwiftUI

/// Расписание группы: неделя, выбранный день, пары и экспорт в Apple Календарь.
struct ScheduleViewLegacy: View {
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var notes: NotesStore
    @EnvironmentObject private var attendance: AttendanceStore
    @State private var isExporting = false
    @State private var noteEditor: NoteEditorContext?
    @State private var lessonsEditor: GroupLessonsContext?
    /// Сдвиг пар во время свайпа: небольшой, чтобы жест чувствовался, но не «таскал» экран.
    @State private var swipeOffset: CGFloat = 0
    /// iPad: пара, открытая с доски «Неделя».
    @State private var boardLesson: BoardLessonContext?
    /// iPad: «День» или «Неделя» (столбцами). Запоминается; на узком экране всегда «День».
    @AppStorage(ScheduleLayoutModeLegacy.storageKey) private var layoutMode = ScheduleLayoutModeLegacy.week.rawValue
    @Environment(\.timoraContentWidth) private var contentWidth
    @Environment(\.openURL) private var openURL

    /// Пары в расписание добавляют староста и заместитель — им показываем «Добавить пару» и «Изменить».
    private var canEditGroupLessons: Bool { attendance.roles.isLeader }

    /// Неделя столбцами помещается: iPad рядом с боковой панелью и достаточно широкая область.
    private var boardFits: Bool {
        contentWidth.map { TimoraLayout.fitsWeekBoard(TimoraLayout.usableWidth($0, .wide)) } ?? false
    }
    private var showsBoard: Bool { boardFits && layoutMode == ScheduleLayoutModeLegacy.week.rawValue }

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

                if !showsBoard {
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
                }

                if showsBoard {
                    weekBoard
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
            await store.invalidateSchedule()
            if showsBoard { await store.timoraLoadWeekBoard(force: true) }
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

    /// Пары выбранного дня со свайпом по дням.
    private var dayLessons: some View {
        lessonsSection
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
            ForEach(ScheduleLayoutModeLegacy.allCases) { mode in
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
            Button("Сегодня", systemImage: "calendar.badge.clock") {
                Task { await store.timoraGoToToday() }
            }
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

    private var weekStrip: some View {
        HStack(spacing: Timora.Spacing.s) {
            ForEach(store.timoraVisibleWeek, id: \.timeIntervalSince1970) { day in
                Button {
                    Task { await store.timoraSelectDate(day) }
                } label: {
                    DayPillLegacy(
                        date: day,
                        isSelected: Calendar.current.isDate(day, inSameDayAs: store.selectedDate),
                        isToday: Calendar.current.isDateInToday(day),
                        hasNotes: notes.hasNotes(on: NSKDate.key(day))
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var weekNavigation: some View {
        HStack {
            Button {
                Task { await store.timoraShiftWeek(by: -1) }
            } label: {
                Label("Прошлая", systemImage: "chevron.left")
            }
            Spacer()
            Button("Сегодня") {
                Task { await store.timoraGoToToday() }
            }
            Spacer()
            Button {
                Task { await store.timoraShiftWeek(by: 1) }
            } label: {
                Label("Следующая", systemImage: "chevron.right")
                    .labelStyle(TrailingIconLabelLegacy())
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
        case .loading where store.lessons.isEmpty:
            TimoraSkeletonList(count: 4)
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
                let dayNotes = notes.notes(on: selectedDay, lessons: store.lessons)
                VStack(spacing: Timora.Spacing.m) {
                    if !dayNotes.orphans.isEmpty {
                        OrphanNotesCard(notes: dayNotes.orphans) { openNote($0) }
                    }
                        ForEach(Array(store.lessons.enumerated()), id: \.element.id) { index, lesson in
                        LessonCardLegacy(
                            lesson: lesson,
                            isChanged: store.isLessonChanged(signature: lesson.signature),
                            isNow: isNow(lesson),
                            onEditCustom: editAction(for: lesson),
                            overlapsTeaching: TeacherSchedule.overlapsTeaching(lesson, in: store.lessons),
                            onOpen: { boardLesson = BoardLessonContext(day: store.selectedDate, lesson: lesson) }
                        ) {
                            if notes.showsNotes {
                                LessonNotesAccessory(lesson: lesson, notes: dayNotes.byLesson[lesson.id] ?? []) { note in
                                    noteEditor = NoteEditorContext(day: selectedDay, lesson: lesson, note: note)
                                }
                            }
                        }

                        // Окно показываем сразу после пары, за которой оно идёт.
                        if store.windowsEnabled,
                           let window = ScheduleWindows.window(after: lesson, in: store.lessons) {
                            WindowCardLegacy(window: window)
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

private struct DayPillLegacy: View {
    let date: Date
    let isSelected: Bool
    let isToday: Bool
    var hasNotes = false

    var body: some View {
        VStack(spacing: Timora.Spacing.s) {
            Text(DateFormatter.timoraWeekdayShort.string(from: date).uppercased())
                .font(Timora.Font.custom(10.5, .semibold))
                .foregroundStyle(isSelected ? Timora.Color.onInk.opacity(0.75) : Timora.Color.inkSecondary)
            Text("\(Calendar.current.component(.day, from: date))")
                .font(Timora.Font.custom(17, .bold))
                .foregroundStyle(isSelected ? Timora.Color.onInk : Timora.Color.ink)
                // Точка — в этот день есть личные заметки.
                .overlay(alignment: .bottom) {
                    if hasNotes {
                        Circle().fill(Timora.Color.warning).frame(width: 4, height: 4).offset(y: 7.5)
                    }
                }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 57)
        .background(isSelected ? Timora.Color.ink : Timora.Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.clear : (isToday ? Timora.Color.ink.opacity(0.35) : Timora.Color.border),
                    lineWidth: 1
                )
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(DateFormatter.timoraFullDay.string(from: date))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Label с иконкой справа от текста.
struct TrailingIconLabelLegacy: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Timora.Spacing.xs) {
            configuration.title
            configuration.icon
        }
    }
}

/// Вид расписания на iPad: один день или вся неделя столбцами.
enum ScheduleLayoutModeLegacy: String, CaseIterable, Identifiable {
    case day, week

    static let storageKey = "schedule.ipadLayout"

    var id: String { rawValue }
    var title: String { self == .day ? "День" : "Неделя" }
}
