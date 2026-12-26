import SwiftUI

// MARK: - Закладка

/// Кнопка-закладка. При добавлении контурная иконка превращается в заполненную, слегка увеличивается,
/// на мгновение вспыхивает подсветка — всё вместе около 200 мс. Срабатывает и от нажатия, и от свайпа,
/// потому что следит за самим состоянием, а не за касанием.
struct FavoriteBookmarkButton: View {
    let isOn: Bool
    var size: CGFloat = 15
    var addLabel = "В избранное"
    var removeLabel = "Убрать из избранного"
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pop = false

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            ZStack {
                Circle()
                    .fill(Timora.Color.warning.opacity(0.35))
                    .frame(width: 28, height: 28)
                    .scaleEffect(pop ? 1.15 : 0.5)
                    .opacity(pop ? 1 : 0)
                Image(systemName: isOn ? "bookmark.fill" : "bookmark")
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(isOn ? Timora.Color.warning : Timora.Color.inkTertiary)
                    .contentTransition(.symbolEffect(.replace))
                    .scaleEffect(pop ? 1.25 : 1)
            }
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isOn)
        .onChange(of: isOn) { _, on in
            guard on, !reduceMotion, TimoraMotion.enabled else { return }
            withAnimation(.easeOut(duration: 0.1)) { pop = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                withAnimation(.easeIn(duration: 0.1)) { pop = false }
            }
        }
        .accessibilityLabel(isOn ? removeLabel : addLabel)
    }
}

// MARK: - Свайп карточки

/// Действие, которое открывается свайпом влево. Только безопасные: ничего, что стирает важные данные.
struct SwipeAction: Identifiable {
    let title: String
    let icon: String
    var tint: Color = Timora.Color.ink
    var foreground: Color = Timora.Color.onInk
    let perform: () -> Void

    var id: String { title }
}

/// Действие по свайпу вправо: срабатывает, если дотянуть карточку за порог, и сразу возвращает её на место.
struct SwipeLeadingAction {
    let title: String
    let icon: String
    let activeIcon: String
    var tint: Color = Timora.Color.warning
    let isOn: Bool
    let perform: () -> Void
}

/// Карточка, которая едет за пальцем.
/// Вправо — быстрое действие (например, закладка): дотянул за порог, отпустил — выполнено, карточка вернулась.
/// Влево — открываются дополнительные кнопки; повторный свайп вправо или нажатие закрывает их.
/// Одновременно открыта только одна карточка (`openID`).
struct TimoraSwipeCard<Content: View>: View {
    let id: String
    @Binding var openID: String?
    var isEnabled = true
    var radius: CGFloat = Timora.Radius.medium
    var leading: SwipeLeadingAction?
    var trailing: [SwipeAction] = []
    var onTap: (() -> Void)?
    @ViewBuilder var content: () -> Content

    @State private var offset: CGFloat = 0
    @State private var lockedHorizontal: Bool?
    @State private var passedThreshold = false

    private let actionWidth: CGFloat = 72
    private let threshold: CGFloat = 84

    private var openWidth: CGFloat { actionWidth * CGFloat(trailing.count) }
    private var isOpen: Bool { openID == id }

    var body: some View {
        content()
            .offset(x: offset)
            // Подложка рисуется позади: она не едет вместе с карточкой и открывается по мере сдвига.
            .background { actionsLayer }
            .contentShape(Rectangle())
            .onTapGesture {
                if isOpen {
                    close()
                } else {
                    onTap?()
                }
            }
            .simultaneousGesture(isEnabled && (leading != nil || !trailing.isEmpty) ? drag : nil)
            .onChange(of: openID) { _, newValue in
                if newValue != id, offset != 0, lockedHorizontal == nil {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { offset = 0 }
                }
            }
            .accessibilityActions {
                if let leading {
                    Button(leading.title, action: leading.perform)
                }
                ForEach(trailing) { action in
                    Button(action.title, action: action.perform)
                }
            }
    }

    // MARK: Подложка

    private var actionsLayer: some View {
        ZStack {
            if let leading, offset > 0 {
                let progress = min(1, offset / threshold)
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(leading.tint.opacity(0.12 + 0.18 * progress))
                    .overlay(alignment: .leading) {
                        Image(systemName: leading.isOn ? leading.icon : leading.activeIcon)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(leading.tint)
                            .scaleEffect(passedThreshold ? 1.25 : 0.8 + 0.2 * progress)
                            .opacity(progress)
                            .padding(.leading, Timora.Spacing.xl)
                            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: passedThreshold)
                    }
            }
            if !trailing.isEmpty, offset < 0 {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    ForEach(trailing) { action in
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            action.perform()
                            close()
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: action.icon)
                                    .font(.system(size: 16, weight: .semibold))
                                Text(action.title)
                                    .font(Timora.Font.custom(10.5, .semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(action.foreground)
                            .frame(width: actionWidth)
                            .frame(maxHeight: .infinity)
                            .background(action.tint)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .allowsHitTesting(isOpen)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    // MARK: Жест

    private var drag: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                let dx = value.translation.width, dy = value.translation.height
                if lockedHorizontal == nil {
                    guard max(abs(dx), abs(dy)) > 8 else { return }
                    lockedHorizontal = abs(dx) > abs(dy) * 1.3
                    if lockedHorizontal == true, let open = openID, open != id { openID = nil }
                }
                guard lockedHorizontal == true else { return }
                offset = resisted((isOpen ? -openWidth : 0) + dx)
                let past = leading != nil && offset >= threshold
                if past != passedThreshold {
                    passedThreshold = past
                    if past { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
                }
            }
            .onEnded { value in
                defer { lockedHorizontal = nil; passedThreshold = false }
                guard lockedHorizontal == true else { return }
                let predicted = (isOpen ? -openWidth : 0) + value.predictedEndTranslation.width
                if let leading, offset >= threshold {
                    leading.perform()
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) { offset = 0 }
                    openID = nil
                } else if !trailing.isEmpty, offset < -openWidth * 0.45 || predicted < -openWidth * 1.4 {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) { offset = -openWidth }
                    openID = id
                } else {
                    close()
                }
            }
    }

    /// Карточка тянется за пальцем, но за краями возможных действий упирается, как резинка.
    private func resisted(_ raw: CGFloat) -> CGFloat {
        let maxRight: CGFloat = leading == nil ? 0 : threshold * 1.5
        let maxLeft: CGFloat = trailing.isEmpty ? 0 : openWidth + 24
        if raw > maxRight { return maxRight + (raw - maxRight) * 0.15 }
        if raw < -maxLeft { return -maxLeft + (raw + maxLeft) * 0.15 }
        return raw
    }

    private func close() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { offset = 0 }
        if openID == id { openID = nil }
    }
}

// MARK: - Контур при добавлении в избранное

/// При добавлении в избранное карточка на пару секунд обводится жёлтым контуром, а по нему бежит яркая жёлтая линия.
/// Срабатывает от самого состояния, поэтому одинаково работает от закладки и от свайпа.
private struct FavoriteTraceModifier: ViewModifier {
    let isOn: Bool
    let radius: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @State private var startedAt = Date()
    @State private var generation = 0

    private let duration: Double = 2

    func body(content: Content) -> some View {
        content
            .overlay {
                if visible {
                    TimelineView(.animation) { context in
                        let elapsed = context.date.timeIntervalSince(startedAt)
                        // Полный оборот за 0,9 с: линия успевает обежать карточку больше двух раз.
                        let angle = reduceMotion ? 0 : elapsed / 0.9 * 360
                        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
                        shape
                            .strokeBorder(Timora.Color.warning.opacity(0.5), lineWidth: 1.5)
                            .overlay {
                                if !reduceMotion {
                                    shape.strokeBorder(
                                        AngularGradient(
                                            gradient: Gradient(stops: [
                                                .init(color: .clear, location: 0),
                                                .init(color: .clear, location: 0.62),
                                                .init(color: Timora.Color.warning, location: 0.98),
                                                .init(color: .clear, location: 1),
                                            ]),
                                            center: .center, angle: .degrees(angle)),
                                        lineWidth: 3)
                                }
                            }
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .onChange(of: isOn) { _, on in
                guard on, TimoraMotion.enabled else { return }
                generation += 1
                let mine = generation
                startedAt = Date()
                withAnimation(.easeIn(duration: 0.15)) { visible = true }
                Task {
                    try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
                    guard mine == generation else { return }
                    withAnimation(.easeOut(duration: 0.4)) { visible = false }
                }
            }
    }
}

extension View {
    /// Жёлтый контур с бегущей линией, когда `isOn` становится true (добавление в избранное).
    func favoriteTrace(isOn: Bool, radius: CGFloat = Timora.Radius.medium) -> some View {
        modifier(FavoriteTraceModifier(isOn: isOn, radius: radius))
    }
}


/// Общий выключатель декоративных анимаций (профиль → «Под себя»): блик загрузки, контур избранного, «всплеск» закладки.
/// Системное «Уменьшение движения» действует независимо.
enum TimoraMotion {
    static let storageKey = "feature.animations"
    static var enabled: Bool { UserDefaults.standard.object(forKey: storageKey) as? Bool ?? true }
}
