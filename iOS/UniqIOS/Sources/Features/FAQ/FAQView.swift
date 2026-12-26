import SwiftUI

/// «FAQ и полезное»: места университета, карта и частые вопросы.
/// Открывается из профиля и никогда не является отдельной вкладкой.
struct FAQView: View {
    @Environment(\.timoraServices) private var services
    @State private var query = ""
    @State private var category: Category = .all
    @State private var places: [CampusPlace] = []
    @State private var isLoading = true

    enum Category: String, CaseIterable, Identifiable {
        case all = "Всё"
        case places = "Места"
        case questions = "Вопросы"

        var id: String { rawValue }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var filteredPlaces: [CampusPlace] {
        guard category != .questions else { return [] }
        guard !trimmedQuery.isEmpty else { return places }
        return places.filter { $0.searchText.contains(trimmedQuery) }
    }

    private var filteredQuestions: [FAQItem] {
        guard category != .places else { return [] }
        guard !trimmedQuery.isEmpty else { return FAQContent.items }
        return FAQContent.items.filter { $0.searchText.contains(trimmedQuery) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TimoraScreenTitle(title: "FAQ и полезное", subtitle: "Корпуса, службы и ответы на частые вопросы")
                    .padding(.top, Timora.Spacing.s)

                TimoraSearchField(placeholder: "Поиск по разделу", text: $query)
                    .padding(.top, Timora.Spacing.xl)

                HStack(spacing: Timora.Spacing.s) {
                    ForEach(Category.allCases) { value in
                        TimoraChip(title: value.rawValue, isSelected: category == value) {
                            category = value
                        }
                    }
                }
                .padding(.top, Timora.Spacing.l)

                TimoraSectionTitle(title: "Карта студента")
                    .padding(.top, Timora.Spacing.xxl)
                    .padding(.bottom, Timora.Spacing.m)

                CampusMapView(presentation: .preview)

                if !filteredPlaces.isEmpty || isLoading {
                    TimoraSectionTitle(title: "Места университета")
                        .padding(.top, Timora.Spacing.xxl)
                        .padding(.bottom, Timora.Spacing.m)

                    if isLoading {
                        TimoraSkeletonList(count: 3)
                    } else {
                        VStack(spacing: Timora.Spacing.m) {
                            ForEach(filteredPlaces) { place in
                                NavigationLink { PlaceDetailView(place: place) } label: {
                                    TimoraRow(
                                        title: place.name,
                                        subtitle: place.type.title,
                                        systemImage: place.type.systemImage,
                                        trailingText: place.isDemo ? "демо" : nil,
                                        trailingTint: Timora.Color.warning,
                                        showsChevron: true
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if !filteredQuestions.isEmpty {
                    TimoraSectionTitle(title: "Частые вопросы")
                        .padding(.top, Timora.Spacing.xxl)
                        .padding(.bottom, Timora.Spacing.m)

                    VStack(spacing: Timora.Spacing.m) {
                        ForEach(filteredQuestions) { item in
                            FAQCard(item: item)
                        }
                    }
                }

                if filteredPlaces.isEmpty && filteredQuestions.isEmpty && !isLoading {
                    TimoraEmptyState(
                        icon: "magnifyingglass",
                        title: "Ничего не найдено",
                        message: "Попробуйте другой запрос или снимите фильтр."
                    )
                    .padding(.top, Timora.Spacing.xxl)
                }
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .scrollDismissesKeyboard(.interactively)
        .timoraScreenBackground()
        .navigationTitle("FAQ")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            places = (try? await services.places.places(institution: "sibsutis")) ?? []
            isLoading = false
        }
    }

    private var mapCard: some View {
        HStack(spacing: Timora.Spacing.l) {
            Image(systemName: "map")
                .font(.system(size: 18.5, weight: .medium))
                .foregroundStyle(Timora.Color.onInk)
                .frame(width: 41, height: 41)
                .background(Timora.Color.ink)
                .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
            VStack(alignment: .leading, spacing: 2.5) {
                Text("Карта студента")
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                Text("Корпуса СибГУТИ, службы и маршруты по городу")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Timora.Color.inkTertiary)
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.card, shadow: true)
        .accessibilityElement(children: .combine)
    }
}

private struct FAQCard: View {
    let item: FAQItem
    @State private var isExpanded = false

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
        } label: {
            VStack(alignment: .leading, spacing: Timora.Spacing.s) {
                HStack(alignment: .top, spacing: Timora.Spacing.m) {
                    Text(item.question)
                        .font(Timora.Font.headline)
                        .foregroundStyle(Timora.Color.ink)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Timora.Color.inkTertiary)
                }
                if isExpanded {
                    Text(item.answer)
                        .font(Timora.Font.callout)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(Timora.Spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .timoraCard(radius: Timora.Radius.medium)
        }
        .buttonStyle(.plain)
        .accessibilityHint(isExpanded ? "Свернуть ответ" : "Показать ответ")
    }
}
