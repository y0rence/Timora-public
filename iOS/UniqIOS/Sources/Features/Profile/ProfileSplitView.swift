import SwiftUI

struct ProfileSplitView: View {
    @StateObject private var detail = ProfileDetailRouter()
    @State private var compactColumn: NavigationSplitViewColumn = .sidebar

    var body: some View {
        NavigationSplitView(preferredCompactColumn: $compactColumn) {
            DesignedProfileView()
                .environment(\.timoraContentWidth, nil)
                .environment(\.profileDetailRouter, detail)
                .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 408)
        } detail: {
            GeometryReader { proxy in
                NavigationStack {
                    detail.selection.content
                        .id(detail.selection.generation)
                }
                .environment(\.timoraContentWidth, proxy.size.width)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: detail.selection.generation) { compactColumn = .detail }
    }
}

/// Что открыто справа в профиле iPad. Новый выбор — новый корень правой колонки.
@MainActor
final class ProfileDetailRouter: ObservableObject {
    struct Selection {
        let id: String
        let content: AnyView
        let generation = UUID()
    }

    @Published private(set) var selection = Selection(id: "settings-schedule", content: AnyView(SettingsView(focus: .schedule)))

    func open(_ id: String, _ view: AnyView) {
        // Повторное нажатие на открытый раздел возвращает его к началу.
        selection = Selection(id: id, content: view)
    }
}

private struct ProfileDetailRouterKey: EnvironmentKey {
    static let defaultValue: ProfileDetailRouter? = nil
}

extension EnvironmentValues {
    /// Задан только в профиле iPad: ссылки профиля открывают экран справа, а не поверх.
    var profileDetailRouter: ProfileDetailRouter? {
        get { self[ProfileDetailRouterKey.self] }
        set { self[ProfileDetailRouterKey.self] = newValue }
    }
}

/// Ссылка профиля: на iPhone — обычный переход, на iPad — экран в правой колонке с подсветкой выбранного.
struct ProfileLink<Destination: View, Label: View>: View {
    let id: String
    var onOpen: () -> Void = {}
    @ViewBuilder var destination: () -> Destination
    @ViewBuilder var label: () -> Label

    @Environment(\.profileDetailRouter) private var router

    var body: some View {
        if let router {
            ProfileDetailButton(id: id, router: router, onOpen: onOpen, destination: { AnyView(destination()) }, label: label)
        } else {
            NavigationLink(destination: destination, label: label)
        }
    }
}

private struct ProfileDetailButton<Label: View>: View {
    let id: String
    @ObservedObject var router: ProfileDetailRouter
    @Environment(\.horizontalSizeClass) private var sizeClass
    let onOpen: () -> Void
    let destination: () -> AnyView
    @ViewBuilder var label: () -> Label

    var body: some View {
        let isSelected = sizeClass == .regular && router.selection.id == id
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            onOpen()
            router.open(id, destination())
        } label: {
            label()
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                            .fill(Timora.Color.surfaceMuted)
                    }
                }
                .overlay(alignment: .leading) {
                    if isSelected {
                        Capsule().fill(Timora.Color.ink).frame(width: 3).padding(.vertical, Timora.Spacing.m)
                    }
                }
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
