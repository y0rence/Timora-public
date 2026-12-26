import SwiftUI

/// Выбор учебной группы. Один и тот же экран используется на онбординге
/// и при смене группы из настроек — отличается только оформление шапки.
struct GroupSelectionView: View {
    enum Mode {
        /// Шаг онбординга: кнопка «Продолжить» внизу.
        case onboarding
        /// Смена группы из профиля: выбор сразу применяется и экран закрывается.
        case change
    }

    let mode: Mode

    @Environment(AppStore.self) private var store
    @EnvironmentObject private var session: TimoraSession
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selected: StudyGroup?
    @State private var isApplying = false

    private var results: [StudyGroup] {
        let filtered = store.filteredStudyGroups(query: query)
        guard query.trimmingCharacters(in: .whitespaces).isEmpty else { return filtered }
        // Пустой поиск: сперва избранные и текущая группа, затем остальные.
        let favorites = store.favoriteStudyGroups
        let favoriteNames = Set(favorites.map(\.name))
        return favorites + filtered.filter { !favoriteNames.contains($0.name) }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if mode == .onboarding {
                        TimoraBrandMark(size: 37.5)
                            .padding(.top, Timora.Spacing.l)
                    }

                    TimoraScreenTitle(
                        title: "Выберите группу",
                        subtitle: "Найдите свою учебную группу — расписание подтянется автоматически"
                    )
                    .padding(.top, mode == .onboarding ? Timora.Spacing.xxl : Timora.Spacing.s)

                    if mode == .onboarding {
                        // Шаг назад к выбору вуза: группы у каждого вуза свои.
                        Button { store.backToInstitutionStep() } label: {
                            Label("\(store.currentInstitution.title) · сменить вуз", systemImage: "chevron.left")
                                .font(Timora.Font.captionStrong)
                                .foregroundStyle(Timora.Color.inkSecondary)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, Timora.Spacing.s)
                    }

                    TimoraSearchField(placeholder: "Поиск по номеру или названию", text: $query)
                        .padding(.top, Timora.Spacing.xxl)

                    HStack {
                        TimoraSectionLabel(title: sectionTitle)
                        if store.isGroupsLoading {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .padding(.top, Timora.Spacing.xxl)
                    .padding(.bottom, Timora.Spacing.m)

                    if let message = store.groupsErrorMessage,
                       store.groupsUsingCache || (results.isEmpty && !store.isGroupsLoading) {
                        TimoraOfflineNotice(message: message) {
                            Task { await store.fetchGroups(force: true) }
                        }
                        .padding(.bottom, Timora.Spacing.m)
                    }

                    if results.isEmpty {
                        if store.isGroupsLoading {
                            TimoraSkeletonList(count: 4)
                        } else {
                            TimoraEmptyState(
                                icon: "magnifyingglass",
                                title: "Группа не найдена",
                                message: "Проверьте номер группы или попробуйте другой запрос.",
                                actionTitle: "Обновить список",
                                action: { Task { await store.fetchGroups(force: true) } }
                            )
                        }
                    } else {
                        LazyVStack(spacing: Timora.Spacing.m) {
                            ForEach(results) { group in
                                Button {
                                    handleTap(group)
                                } label: {
                                    GroupRow(
                                        group: group,
                                        isSelected: selected?.name == group.name || store.group == group.name,
                                        isFavorite: store.isFavoriteGroup(group)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .timoraScreenPadding(.form, margin: Timora.Spacing.screenWide)
                .padding(.bottom, Timora.Spacing.xxl)
            }
            .scrollDismissesKeyboard(.interactively)

            if mode == .onboarding {
                TimoraPrimaryButton(
                    title: "Продолжить",
                    isLoading: isApplying,
                    isDisabled: selected == nil && store.group.isEmpty
                ) {
                    apply()
                }
                .timoraScreenPadding(.form, margin: Timora.Spacing.screenWide)
                .padding(.top, Timora.Spacing.m)
                .padding(.bottom, Timora.Spacing.xxl)
                .background(Timora.Color.elevatedBackground)
            }
        }
        .timoraScreenBackground(mode == .onboarding ? Timora.Color.elevatedBackground : Timora.Color.background)
        .navigationTitle(mode == .change ? "Группа" : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(mode == .onboarding ? .hidden : .visible, for: .navigationBar)
        .task { await store.fetchGroups() }
    }

    private var sectionTitle: String {
        if !query.trimmingCharacters(in: .whitespaces).isEmpty { return "Результаты поиска" }
        return store.favoriteStudyGroups.isEmpty ? "Все группы" : "Избранные и все группы"
    }

    private func handleTap(_ group: StudyGroup) {
        selected = group
        if mode == .change {
            apply()
        }
    }

    private func apply() {
        // Уже выбранную группу (например, из профиля на сервере) можно подтвердить одним нажатием.
        guard let group = selected ?? (store.group.isEmpty ? nil : StudyGroup(name: store.group)) else { return }
        isApplying = true
        Task {
            await store.timoraSelectGroup(group)
            // Группа должна совпадать в приложении и мини-аппах.
            session.pushProfile(group: group.name)
            isApplying = false
            if mode == .change { dismiss() } else { store.completeGroupStep() }
        }
    }
}

private struct GroupRow: View {
    let group: StudyGroup
    let isSelected: Bool
    let isFavorite: Bool

    var body: some View {
        HStack(spacing: Timora.Spacing.l) {
            Text(abbreviation)
                .font(Timora.Font.captionStrong)
                .foregroundStyle(isSelected ? Timora.Color.onInk : Timora.Color.ink)
                .frame(width: 35.5, height: 35.5)
                .background(isSelected ? Timora.Color.ink : Timora.Color.surfaceMuted)
                .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: Timora.Spacing.xs) {
                    Text(group.name)
                        .font(Timora.Font.custom(16, .semibold))
                        .foregroundStyle(Timora.Color.ink)
                    if isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Timora.Color.warning)
                    }
                }
                Text(subtitle)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: Timora.Spacing.s)

            Image(systemName: isSelected ? "checkmark" : "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isSelected ? Timora.Color.ink : Timora.Color.inkTertiary)
        }
        .padding(.horizontal, Timora.Spacing.l)
        .frame(height: 64)
        .timoraCard(radius: Timora.Radius.medium)
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                    .strokeBorder(Timora.Color.ink, lineWidth: 1.5)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var abbreviation: String {
        let letters = group.name.split(whereSeparator: { !$0.isLetter }).compactMap(\.first)
        if letters.count >= 2 { return String(letters.prefix(2)).uppercased() }
        return String(group.name.prefix(2)).uppercased()
    }

    private var subtitle: String {
        let text = group.subtitle
        return text.isEmpty ? "Учебная группа" : text
    }
}
