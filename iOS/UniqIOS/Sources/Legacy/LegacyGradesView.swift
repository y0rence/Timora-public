// Прежний дизайн (6.5, ветка ios-6.5-baseline): копия экрана для переключателя «Дизайн» в профиле.
// Сгенерирована из коммита feeb30d — не править вручную; новый дизайн живёт в одноимённых файлах без суффикса Legacy.
import SwiftUI

/// Оценки: общий средний балл, список предметов и переход в историю по предмету.
struct GradesViewLegacy: View {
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

                if !store.timoraGradePeriods.isEmpty {
                    periodFilter
                        .padding(.top, Timora.Spacing.l)
                }

                if !store.timoraSubjects.isEmpty {
                    TimoraSearchField(placeholder: "Поиск по предмету", text: $query)
                        .padding(.top, Timora.Spacing.xl)
                }

                TimoraSectionTitle(title: "Предметы", trailing: "\(subjects.count)")
                    .padding(.top, Timora.Spacing.xxl)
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

    private var periodFilter: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Timora.Spacing.s) {
                TimoraChip(title: "Всё время", isSelected: filterScope == .all) { filterScope = .all }
                ForEach(store.timoraGradeYears, id: \.self) { year in
                    TimoraChip(title: year, isSelected: filterScope == .year(year)) { filterScope = .year(year) }
                }
                ForEach(store.timoraGradePeriods, id: \.self) { period in
                    TimoraChip(title: period, isSelected: filterScope == .period(period)) { filterScope = .period(period) }
                }
            }
        }
    }

    private var averageCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Средний балл")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.onInk.opacity(0.7))
            HStack(alignment: .firstTextBaseline) {
                HStack(alignment: .firstTextBaseline, spacing: Timora.Spacing.xs) {
                    Text(summary.average.map { String(format: "%.2f", $0) } ?? "—")
                        .font(Timora.Font.metricLarge)
                        .foregroundStyle(Timora.Color.onInk)
                    Text("из \(Int(store.timoraGradeScale.maximum))")
                        .font(Timora.Font.callout)
                        .foregroundStyle(Timora.Color.onInk.opacity(0.6))
                }
                Spacer()
                Text(store.isEIOSConnected ? "ЭИОС подключён" : "ЭИОС не подключён")
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(Timora.Color.onInk.opacity(0.75))
            }
            .padding(.top, Timora.Spacing.s)

            if !store.gradesLoadingMessage.isEmpty {
                Text(store.gradesLoadingMessage)
                    .font(Timora.Font.custom(11.5))
                    .foregroundStyle(Timora.Color.onInk.opacity(0.55))
                    .padding(.top, Timora.Spacing.m)
            }
        }
        .padding(Timora.Spacing.xl)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .timoraInkCard(radius: Timora.Radius.hero)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var content: some View {
        if subjects.isEmpty {
            if store.timoraSubjects.isEmpty {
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
                    NavigationLink { SubjectDetailViewLegacy(subject: subject) } label: {
                        SubjectRowLegacy(subject: subject)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
