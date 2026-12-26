import SwiftUI

/// Выбор учебного заведения — первый экран при запуске.
/// Тот же экран открывается из настроек при смене вуза, отличается только шапка,
/// как это сделано в `GroupSelectionView`.
struct InstitutionSelectionView: View {
    enum Mode {
        /// Шаг онбординга: кнопка «Продолжить» внизу.
        case onboarding
        /// Смена вуза из настроек: выбор применяется сразу и экран закрывается.
        case change
    }

    let mode: Mode

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selected: AcademicInstitution?

    /// Доступные заведения — сверху, «скоро» — в конце: список длинный,
    /// и подключённые вузы не должны тонуть среди заглушек.
    private var results: [AcademicInstitution] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        let source = store.availableInstitutions
        let matched = needle.isEmpty ? source : source.filter { $0.searchText.contains(needle) }
        return matched.filter(\.isEnabled) + matched.filter { !$0.isEnabled }
    }

    private var current: AcademicInstitution? { selected ?? store.selectedInstitution }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if mode == .onboarding {
                        TimoraBrandMark(size: 37.5)
                            .padding(.top, Timora.Spacing.l)
                    }

                    TimoraScreenTitle(
                        title: "Выберите вуз",
                        subtitle: "От него зависят расписание, группы и доступные сервисы"
                    )
                    .padding(.top, mode == .onboarding ? Timora.Spacing.xxl : Timora.Spacing.s)

                    TimoraSearchField(placeholder: "Поиск по названию или городу", text: $query)
                        .padding(.top, Timora.Spacing.xxl)

                    TimoraSectionLabel(title: results.isEmpty ? "Ничего не найдено" : "Учебные заведения")
                        .padding(.top, Timora.Spacing.xxl)
                        .padding(.bottom, Timora.Spacing.m)

                    if results.isEmpty {
                        TimoraEmptyState(
                            icon: "magnifyingglass",
                            title: "Вуз не найден",
                            message: "Попробуйте другой запрос — например, «НГТУ» или «Новосибирск»."
                        )
                    } else {
                        LazyVStack(spacing: Timora.Spacing.m) {
                            ForEach(results) { institution in
                                Button {
                                    handleTap(institution)
                                } label: {
                                    InstitutionRow(
                                        institution: institution,
                                        isSelected: current?.id == institution.id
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
                    isDisabled: current == nil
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
        .navigationTitle(mode == .change ? "Учебное заведение" : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(mode == .onboarding ? .hidden : .visible, for: .navigationBar)
        .task { await store.fetchInstitutions() }
    }

    private func handleTap(_ institution: AcademicInstitution) {
        guard institution.isEnabled else {
            store.toast = "Это учебное заведение скоро появится"
            return
        }
        selected = institution
        if mode == .change {
            store.chooseInstitution(institution)
            dismiss()
        }
    }

    private func apply() {
        // Уже выбранный раньше вуз (или из профиля) подтверждается одним нажатием.
        guard let institution = current, institution.isEnabled else { return }
        store.completeInstitutionStep(institution)
    }
}

private struct InstitutionRow: View {
    let institution: AcademicInstitution
    let isSelected: Bool

    var body: some View {
        HStack(spacing: Timora.Spacing.l) {
            logo
                .frame(width: 35.5, height: 35.5)
                .background(logoBackground)
                .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: Timora.Spacing.xs) {
                    Text(institution.title)
                        .font(Timora.Font.custom(16, .semibold))
                        .foregroundStyle(institution.isEnabled ? Timora.Color.ink : Timora.Color.inkSecondary)
                        .lineLimit(1)
                    if !institution.isEnabled {
                        TimoraBadge(text: "Скоро")
                    }
                }
                Text(subtitle)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }

            Spacer(minLength: Timora.Spacing.s)

            if institution.isEnabled {
                Image(systemName: isSelected ? "checkmark" : "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isSelected ? Timora.Color.ink : Timora.Color.inkTertiary)
            }
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
        .frame(minHeight: 64)
        .timoraCard(radius: Timora.Radius.medium)
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                    .strokeBorder(Timora.Color.ink, lineWidth: 1.5)
            }
        }
        .opacity(institution.isEnabled ? 1 : 0.55)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    /// Логотип вуза с нашего сервера. Пока он грузится (и если его нет) —
    /// прежние буквы: экран не должен «прыгать» пустыми плашками.
    @ViewBuilder
    private var logo: some View {
        if let url = institution.logoURL {
            AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.18))) { phase in
                switch phase {
                case .success(let image):
                    image.resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(2.5)
                        .grayscale(institution.isEnabled ? 0 : 1)
                default:
                    letters
                }
            }
        } else {
            letters
        }
    }

    private var letters: some View {
        Text(abbreviation)
            .font(Timora.Font.custom(11.5, .bold))
            .foregroundStyle(badgeForeground)
            .minimumScaleFactor(0.7)
            .lineLimit(1)
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// У логотипа своя подложка: фирменные знаки нарисованы на белом.
    private var logoBackground: Color {
        if institution.logoURL != nil { return .white }
        return isSelected ? Timora.Color.ink : Timora.Color.surfaceMuted
    }

    private var badgeForeground: Color {
        isSelected ? Timora.Color.onInk : (institution.isEnabled ? Timora.Color.ink : Timora.Color.inkSecondary)
    }

    /// Метка слева. Названия вузов сами по себе аббревиатуры («НГТУ», «НГУАДИ»), поэтому
    /// берём первые четыре буквы: двух не хватает — НГТУ и НГУАДИ дали бы одинаковое «НГ».
    /// У заведений с настоящим названием («Кемеровский музыкальный колледж») — инициалы слов.
    private var abbreviation: String {
        let title = institution.title
        let words = title.split(separator: " ")
        if words.count >= 2 {
            return words.prefix(3).compactMap(\.first).map(String.init).joined().uppercased()
        }
        return String(title.prefix(4)).uppercased()
    }

    private var subtitle: String {
        // Для подключённых вузов сразу говорим, что уже работает, а что появится позже.
        guard institution.isEnabled else { return institution.subtitle }
        let note = institution.comingSoonNote
        return note.isEmpty ? institution.subtitle : "\(institution.city) · \(note)"
    }
}
