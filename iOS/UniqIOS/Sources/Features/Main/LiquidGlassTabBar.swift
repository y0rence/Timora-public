import SwiftUI

/// Плавающая нижняя панель Timora в стиле Liquid Glass: полупрозрачное стекло
/// (`.ultraThinMaterial`) с мягкой тенью и «таблеткой» под активной вкладкой.
/// Динамический режим добавляет живую подсветку под выбранной вкладкой.
struct LiquidGlassTabBar: View {
    var tabs: [TimoraTab] = TimoraTab.allCases
    @Binding var selection: TimoraTab
    var isDynamic: Bool
    /// Повторный тап по активной вкладке — например, «наверх» / в корень.
    var onReselect: (TimoraTab) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(tabs) { tab in
                item(tab)
            }
        }
        .background { selectionIndicator }
        .padding(.horizontal, 5)
        .frame(height: 55)
        .background(
            RoundedRectangle(cornerRadius: 25, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 25, style: .continuous)
                        .strokeBorder(.white.opacity(0.5), lineWidth: 1)
                )
                // Тень от подложки, а не от всей панели с иконками: панель висит над
                // прокручиваемым содержимым и перерисовывается на каждом кадре.
                .shadow(color: .black.opacity(0.1), radius: 10, y: 5)
        )
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.bottom, 5)
    }

    private var selectionIndicator: some View {
        GeometryReader { proxy in
            if let index = tabs.firstIndex(of: selection) {
                let width = proxy.size.width / CGFloat(tabs.count)
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Timora.Color.surface.opacity(isDynamic ? 0.96 : 0.80))
                    .shadow(color: isDynamic ? Timora.Color.ink.opacity(0.1) : .clear, radius: 5, y: 2)
                    .frame(width: width, height: 41)
                    .position(x: (CGFloat(index) + 0.5) * width, y: proxy.size.height / 2)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: index)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func item(_ tab: TimoraTab) -> some View {
        let isSelected = selection == tab
        return Button {
            if isSelected {
                onReselect(tab)
            } else {
                selection = tab
            }
        } label: {
            VStack(spacing: 2.5) {
                if tab == .mind {
                    // Знак Mind — «m»: рисуется кодом (картинка из ассетов в таб-баре собиралась в битые
                    // полосы) и становится жирнее на выбранной вкладке — как .fill у системных значков.
                    MindGlyphShape(weight: isSelected ? 1.14 : 1)
                        .fill(isSelected ? Timora.Color.ink : Timora.Color.inkTertiary)
                        .frame(width: 27, height: 22)
                } else {
                    Image(systemName: tab.systemImage)
                        .font(.system(size: 18.5, weight: .medium))
                        .symbolVariant(isSelected ? .fill : .none)
                        .frame(height: 22)
                }
                Text(tab.title)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(isSelected ? Timora.Color.ink : Timora.Color.inkTertiary)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.title)
        .accessibilityIdentifier("tab.\(tab.screenCode)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
