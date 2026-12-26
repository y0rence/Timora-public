import SwiftUI

/// Преподаватели: поиск, избранное и недельное расписание конкретного преподавателя.
/// Экран открывается из «Учёбы» — отдельной вкладкой, как раньше, он больше не является.
struct TeachersView: View {
    @Environment(AppStore.self) private var store
    @State private var query = ""
    @State private var swipeOpenID: String?

    private var teachers: [Teacher] {
        store.orderedTeachers(matching: query)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TimoraSearchField(placeholder: "Поиск по фамилии", text: $query)
                    .padding(.top, Timora.Spacing.s)

                if !store.teachersLoadingMessage.isEmpty {
                    Text(store.teachersLoadingMessage)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .padding(.top, Timora.Spacing.m)
                }

                content
                    .padding(.top, Timora.Spacing.l)
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await store.timoraLoadTeachers(force: true) }
        .timoraScreenBackground()
        .navigationTitle("Преподаватели")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if store.teachers.isEmpty { await store.timoraLoadTeachers() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.teachers.isEmpty {
            if store.teachersLoadingMessage.contains("Загружаем") {
                TimoraSkeletonList(count: 4)
            } else {
                TimoraEmptyState(
                    icon: "person.2",
                    title: "Список пуст",
                    message: "Не удалось загрузить преподавателей. Проверьте соединение.",
                    actionTitle: "Повторить",
                    action: { Task { await store.timoraLoadTeachers(force: true) } }
                )
            }
        } else if teachers.isEmpty {
            TimoraEmptyState(
                icon: "magnifyingglass",
                title: "Никого не найдено",
                message: "Попробуйте другую фамилию."
            )
        } else {
            LazyVStack(spacing: Timora.Spacing.m) {
                ForEach(teachers) { teacher in
                    // Свайп вправо — в избранное (то же, что закладка справа).
                    TimoraSwipeCard(
                        id: teacher.name,
                        openID: $swipeOpenID,
                        leading: SwipeLeadingAction(title: store.isFavorite(teacher) ? "Убрать из избранного" : "В избранное",
                                                    icon: "bookmark", activeIcon: "bookmark.fill",
                                                    isOn: store.isFavorite(teacher)) {
                            store.toggleFavorite(teacher)
                        }
                    ) {
                        NavigationLink { TeacherScheduleView(teacher: teacher) } label: {
                            TeacherRow(teacher: teacher, isFavorite: store.isFavorite(teacher)) {
                                store.toggleFavorite(teacher)
                            }
                            .favoriteTrace(isOn: store.isFavorite(teacher))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            // Добавленный в избранное преподаватель плавно уезжает наверх списка.
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: store.favoriteTeacherNames)
        }
    }
}

private struct TeacherRow: View {
    let teacher: Teacher
    let isFavorite: Bool
    let toggleFavorite: () -> Void

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            VStack(alignment: .leading, spacing: 3.5) {
                Text(teacher.name)
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                    .multilineTextAlignment(.leading)
                if !teacher.subjects.isEmpty {
                    Text(teacher.subjects.prefix(2).joined(separator: " · "))
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: Timora.Spacing.s)
            FavoriteBookmarkButton(isOn: isFavorite, action: toggleFavorite)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Timora.Color.inkTertiary)
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
        .frame(minHeight: Timora.Size.row)
        .timoraCard(radius: Timora.Radius.medium)
    }
}

/// Недельное расписание преподавателя (использует существующий `teacherWeek` из AppStore).
struct TeacherScheduleView: View {
    let teacher: Teacher

    @Environment(AppStore.self) private var store
    @State private var days: [ScheduleDay] = []
    @State private var state: TimoraLoadState = .loading
    @State private var weekOf = Date()
    @State private var loadID = UUID()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.top, Timora.Spacing.s)

                weekNavigation
                    .padding(.top, Timora.Spacing.l)

                content
                    .padding(.top, Timora.Spacing.l)
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .refreshable { await load(force: true) }
        .timoraScreenBackground()
        .navigationTitle("Расписание")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: weekOf) { await load() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            Text(teacher.name)
                .font(Timora.Font.cardTitle)
                .foregroundStyle(Timora.Color.ink)
            if !teacher.subjects.isEmpty {
                Text(teacher.subjects.joined(separator: " · "))
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !teacher.email.isEmpty {
                Text(teacher.email)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .textSelection(.enabled)
            }
        }
        .padding(Timora.Spacing.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.card, shadow: true)
    }

    private var weekRange: String {
        let calendar = Calendar(identifier: .iso8601)
        let monday = calendar.date(from: calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: weekOf)) ?? weekOf
        let saturday = calendar.date(byAdding: .day, value: 5, to: monday) ?? monday
        guard calendar.component(.month, from: monday) == calendar.component(.month, from: saturday) else {
            return "\(DateFormatter.timoraDayMonth.string(from: monday)) – \(DateFormatter.timoraDayMonth.string(from: saturday))"
        }
        return "\(calendar.component(.day, from: monday))–\(DateFormatter.timoraDayMonth.string(from: saturday))"
    }

    private var weekNavigation: some View {
        HStack {
            Button {
                shiftWeek(-1)
            } label: {
                Label("Прошлая", systemImage: "chevron.left")
            }
            Spacer()
            // По-русски при любом языке телефона: «21–26 сентября».
            Text(weekRange)
                .accessibilityLabel("Неделя \(weekRange)")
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

    @ViewBuilder
    private var content: some View {
        switch state {
        case .loading:
            TimoraSkeletonList(count: 3)
        case .failed(let message):
            TimoraErrorState(message: message) {
                Task { await load(force: true) }
            }
        default:
            if days.allSatisfy({ $0.lessons.isEmpty }) {
                TimoraEmptyState(
                    icon: "calendar.badge.checkmark",
                    title: "Пар на этой неделе нет",
                    message: "Попробуйте другую неделю."
                )
            } else {
                VStack(alignment: .leading, spacing: Timora.Spacing.xl) {
                    ForEach(days.filter { !$0.lessons.isEmpty }) { day in
                        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                            TimoraSectionTitle(title: day.title, trailing: day.date)
                            ForEach(day.lessons) { lesson in
                                LessonCard(lesson: lesson)
                            }
                        }
                    }
                }
            }
        }
    }

    private func shiftWeek(_ value: Int) {
        guard let next = Calendar.current.date(byAdding: .day, value: value * 7, to: weekOf) else { return }
        days = []
        state = .loading
        weekOf = next
    }

    private func load(force: Bool = false) async {
        let requestID = UUID()
        loadID = requestID
        let requestedWeek = weekOf
        if days.isEmpty { state = .loading }
        do {
            let loaded = try await store.teacherWeek(for: teacher.name, weekOf: requestedWeek, force: force)
            guard !Task.isCancelled, loadID == requestID, weekOf == requestedWeek else { return }
            days = loaded
            state = loaded.allSatisfy { $0.lessons.isEmpty } ? .empty : .loaded
        } catch {
            guard !Task.isCancelled, loadID == requestID, weekOf == requestedWeek else { return }
            state = .failed(TimoraErrorText.describe(error))
        }
    }
}
