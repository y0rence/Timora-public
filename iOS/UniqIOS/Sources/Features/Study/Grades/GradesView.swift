import SwiftUI

/// Оценки: общий средний балл, список предметов и переход в историю по предмету.
struct GradesView: View {
    @Environment(AppStore.self) private var store
    @State private var query = ""
    @State private var filterScope: GradeFilterScope = .all

    private enum GradeFilterScope: Equatable {
        case all, year(String), period(String)
    }

    private var summary: (subjects: [SubjectSummary], average: Double?) {
        switch filterScope {
        case .all: return (store.timoraSubjects, store.timoraAverageGrade)
        case .year(let year): return store.timoraGradesSummary(year: year)
        case .period(let period): return store.timoraGradesSummary(period: period)
        }
    }

    private var subjects: [SubjectSummary] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return summary.subjects }
        return summary.subjects.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                averageCard
                    .padding(.top, Timora.Spacing.s)

                // Поиск и фильтры — один блок: поле поиска, под ним лента периодов.
                if !store.timoraSubjects.isEmpty {
                    VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                        TimoraSearchField(placeholder: "Поиск по предмету", text: $query)
                        if !store.timoraGradePeriods.isEmpty { periodFilter }
                    }
                    .padding(.top, Timora.Spacing.l)
                }

                TimoraSectionTitle(title: filterTitle, trailing: "\(subjects.count)")
                    .padding(.top, Timora.Spacing.xl)
                    .padding(.bottom, Timora.Spacing.m)

                content

                NavigationLink { PrivateSheetsView() } label: {
                    TimoraRow(
                        title: "Частные таблицы",
                        subtitle: "Оценки из Google-таблиц преподавателей",
                        systemImage: "tablecells",
                        trailingText: store.privateGradeSheets.isEmpty ? nil : "\(store.privateGradeSheets.count)",
                        showsChevron: true
                    )
                }
                .buttonStyle(.plain)
                .padding(.top, Timora.Spacing.xl)
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await store.refreshGrades() }
        .task { if store.isEIOSConnected, store.grades.isEmpty { await store.loadGrades(force: false) } }
        .timoraScreenBackground()
        .navigationTitle("Оценки")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var filterTitle: String {
        switch filterScope {
        case .all: return "Предметы"
        case .year(let year): return "Предметы · \(year)"
        case .period(let period): return "Предметы · \(AverageTrend.shortLabel(period))"
        }
    }

    /// Лента периодов: прокручивается до краёв экрана, выбранный период ведёт себя как выбранный (чёрная плашка +
    /// галочка) и сам прокручивается в видимую область; у правого края — затухание, подсказка, что лента длиннее.
    private var periodFilter: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Timora.Spacing.s) {
                    filterChip(id: "all", title: "Всё время", selected: filterScope == .all) { filterScope = .all }
                    ForEach(store.timoraGradeYears, id: \.self) { year in
                        filterChip(id: "y\(year)", title: year, selected: filterScope == .year(year)) { filterScope = .year(year) }
                    }
                    ForEach(store.timoraGradePeriods, id: \.self) { period in
                        filterChip(id: "p\(period)", title: period, selected: filterScope == .period(period)) {
                            filterScope = .period(period)
                        }
                    }
                }
                .padding(.horizontal, Timora.Spacing.screen)
            }
            // Лента выходит за поля экрана, поэтому крайние плашки не обрезаются, а уходят под край.
            .padding(.horizontal, -Timora.Spacing.screen)
            .mask {
                HStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 22)
                }
            }
            .onChange(of: filterScope) { _, scope in
                let id: String
                switch scope {
                case .all: id = "all"
                case .year(let year): id = "y\(year)"
                case .period(let period): id = "p\(period)"
                }
                withAnimation(.snappy) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private func filterChip(id: String, title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            action()
        } label: {
            HStack(spacing: Timora.Spacing.xs + 1) {
                if selected { Image(systemName: "checkmark").font(.system(size: 10.5, weight: .bold)) }
                Text(title).lineLimit(1)
            }
            .font(Timora.Font.captionStrong)
            .foregroundStyle(selected ? Timora.Color.onInk : Timora.Color.ink)
            .padding(.horizontal, Timora.Spacing.l)
            .frame(height: 32)
            .background(selected ? Timora.Color.ink : Timora.Color.surface, in: Capsule())
            .overlay { if !selected { Capsule().strokeBorder(Timora.Color.border, lineWidth: 1) } }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .id(id)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// Компактная карточка: «живое» число со шкалой слева, подписи справа — вдвое ниже прежней.
    private var averageCard: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            HStack(alignment: .firstTextBaseline) {
                Text("Средний балл")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.onInk.opacity(0.7))
                Spacer(minLength: Timora.Spacing.s)
                Text(store.isEIOSConnected ? "ЭИОС подключён" : "ЭИОС не подключён")
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(Timora.Color.onInk.opacity(0.75))
            }
            LiveAverageView(value: summary.average, maximum: store.timoraGradeScale.maximum, compact: true)
            HStack {
                Text("\(subjects.count) \(TimoraPlural.pick(subjects.count, "предмет", "предмета", "предметов"))")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.onInk.opacity(0.6))
                if !store.gradesLoadingMessage.isEmpty {
                    Text("· \(store.gradesLoadingMessage)")
                        .font(Timora.Font.custom(10.5))
                        .foregroundStyle(Timora.Color.onInk.opacity(0.55))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, Timora.Spacing.xl)
        .padding(.vertical, Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .timoraDarkCard(radius: Timora.Radius.card)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var content: some View {
        if subjects.isEmpty {
            if store.timoraSubjects.isEmpty, store.isGradesFetching {
                TimoraSkeletonList(count: 5, style: .grade)
            } else if store.timoraSubjects.isEmpty {
                TimoraEmptyState(
                    icon: "chart.bar.doc.horizontal",
                    title: "Оценок пока нет",
                    message: store.isEIOSConnected
                        ? "ЭИОС не вернул оценки за текущий семестр."
                        : "Подключите ЭИОС в профиле, чтобы видеть успеваемость.",
                    actionTitle: store.isEIOSConnected ? "Обновить" : nil,
                    action: store.isEIOSConnected ? { Task { await store.refreshGrades() } } : nil
                )
            } else if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                TimoraEmptyState(
                    icon: "calendar",
                    title: "За этот период пусто",
                    message: "ЭИОС не выставлял сюда оценки. Попробуйте другой период."
                )
            } else {
                TimoraEmptyState(
                    icon: "magnifyingglass",
                    title: "Ничего не найдено",
                    message: "Попробуйте другой запрос."
                )
            }
        } else {
            LazyVStack(spacing: Timora.Spacing.m) {
                ForEach(subjects) { subject in
                    NavigationLink { SubjectDetailView(subject: subject) } label: {
                        SubjectRow(subject: subject)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
