import SwiftUI

/// Границы уровней среднего балла в долях от максимальной оценки вуза. У каждого вуза своя система оценивания,
/// поэтому границы заданы таблицей по вузу; для остальных действуют 60 % и 80 % (на пятибалльной — тройка и четвёрка).
/// Чтобы настроить новый вуз, достаточно добавить строку в `overrides`.
struct GradeThresholds: Equatable {
    /// Ниже этой доли — низкий результат (красный).
    let lowBelow: Double
    /// С этой доли — хороший (зелёный); между границами — средний (жёлтый).
    let goodFrom: Double
    /// С этой доли — отличный (тоже зелёный, но с отдельной подписью).
    let excellentFrom: Double

    static let standard = GradeThresholds(lowBelow: 0.6, goodFrom: 0.8, excellentFrom: 0.95)

    /// СибГУТИ, шкала 0–2: 1,0 — красный, 1,5 — жёлтый, 1,8 — зелёный, 2,0 — отличный.
    static let sibsutis = GradeThresholds(lowBelow: 1.25 / 2, goodFrom: 1.7 / 2, excellentFrom: 1.95 / 2)

    /// Границы по id вуза. Вузам не из таблицы достаётся `standard`.
    static var overrides: [String: GradeThresholds] = [AcademicInstitution.sibsutisID: .sibsutis]

    /// Вуз, выбранный сейчас: ставит AppStore при смене вуза.
    static var institutionID = AcademicInstitution.sibsutisID

    static var active: GradeThresholds { overrides[institutionID] ?? .standard }
}

/// Уровень среднего балла: низкий — красный, средний — жёлтый, хороший и отличный — зелёные.
enum GradeLevel: Equatable {
    case low, middle, high, excellent

    init(average: Double, maximum: Double) {
        let ratio = average / max(maximum, 0.01)
        let limits = GradeThresholds.active
        if ratio < limits.lowBelow {
            self = .low
        } else if ratio < limits.goodFrom {
            self = .middle
        } else if ratio < limits.excellentFrom {
            self = .high
        } else {
            self = .excellent
        }
    }

    /// Границы зон шкалы (доли 0…1): где кончается красная и жёлтая.
    static func zones(maximum: Double) -> (low: Double, high: Double) {
        let limits = GradeThresholds.active
        return (limits.lowBelow, limits.goodFrom)
    }

    var title: String {
        switch self {
        case .low: return "Низкий"
        case .middle: return "Средний"
        case .high: return "Хороший"
        case .excellent: return "Отличный"
        }
    }

    var tint: Color {
        switch self {
        case .low: return Timora.Color.levelLow
        case .middle: return Timora.Color.levelMiddle
        case .high, .excellent: return Timora.Color.levelHigh
        }
    }

    /// На тёмной карточке цвета ярче — иначе тонут.
    var heroTint: Color {
        switch self {
        case .low: return Timora.Color.onInkLow
        case .middle: return Timora.Color.onInkMiddle
        case .high, .excellent: return Timora.Color.onInkHigh
        }
    }
}

/// Лёгкая «пульсация» метки («СЕЙЧАС», индикатор): едва заметное дыхание. При включённом «Уменьшении движения» — статично.
struct TimoraPulse: ViewModifier {
    var scale: CGFloat = 1.05
    var dim: Double = 0.75

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOn = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(isOn ? scale : 1)
            .opacity(isOn ? dim : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 1.15).repeatForever(autoreverses: true), value: isOn)
            .onAppear { isOn = true }
    }
}

extension View {
    func timoraPulse(scale: CGFloat = 1.05, dim: Double = 0.75) -> some View {
        modifier(TimoraPulse(scale: scale, dim: dim))
    }
}

/// «Живой» средний балл: цифры прокручиваются при изменении, цвет плавно меняется с уровнем (красный → жёлтый →
/// зелёный), под числом — шкала с маркером, а при новой оценке появляется всплывашка с изменением («+0.05»).
struct LiveAverageView: View {
    let value: Double?
    let maximum: Double
    /// Тёмная «геройская» карточка (по умолчанию) или светлая.
    var onDark = true
    /// Крупное число и шкала; compact — число поменьше, без «из N».
    var compact = false

    @State private var shown: Double = 0
    /// Значение, по которому считается уровень и цвет: меняется сразу с новой оценкой, без «пролёта» через промежуточные цвета при первом показе.
    @State private var levelValue: Double?
    @State private var delta: Double?
    @State private var started = false
    @State private var hideTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var level: GradeLevel? { (levelValue ?? value).map { GradeLevel(average: $0, maximum: maximum) } }
    private var levelTint: Color { (onDark ? level?.heroTint : level?.tint) ?? (onDark ? Timora.Color.onInk : Timora.Color.ink) }
    private var textColor: Color { onDark ? Timora.Color.onInk : Timora.Color.ink }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? Timora.Spacing.s : Timora.Spacing.m) {
            HStack(alignment: .firstTextBaseline, spacing: Timora.Spacing.m) {
                Text(value == nil ? "—" : String(format: "%.2f", shown))
                    .font(compact ? Timora.Font.metric : Timora.Font.metricLarge)
                    .monospacedDigit()
                    .foregroundStyle(textColor)
                    .contentTransition(.numericText(value: shown))
                if !compact {
                    Text(value == nil ? "нет данных" : "из \(Int(maximum))")
                        .font(Timora.Font.callout)
                        .foregroundStyle(textColor.opacity(0.7))
                }
                Spacer(minLength: Timora.Spacing.s)
                if let level {
                    HStack(spacing: Timora.Spacing.xs + 1) {
                        Circle().fill(levelTint).frame(width: 8, height: 8)
                        Text(level.title)
                            .font(Timora.Font.captionStrong)
                            .foregroundStyle(textColor)
                    }
                    .padding(.horizontal, Timora.Spacing.m)
                    .frame(height: 26)
                    .background(levelTint.opacity(onDark ? 0.22 : 0.14), in: Capsule())
                    .animation(.easeInOut(duration: 0.8), value: level)
                }
            }
            .overlay(alignment: .topTrailing) { deltaBubble }

            if value != nil { gauge }
        }
        .onAppear(perform: start)
        .onChange(of: value) { old, new in changed(from: old, to: new) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Средний балл")
        .accessibilityValue(value.map { String(format: "%.2f, %@", $0, level?.title ?? "") } ?? "нет данных")
    }

    // MARK: Шкала

    /// Три зоны (красная, жёлтая, зелёная) и маркер на текущем значении; маркер перемещается пружиной,
    /// а его цвет — плавно перетекает вместе с уровнем.
    private var gauge: some View {
        let zones = GradeLevel.zones(maximum: maximum)
        return GeometryReader { proxy in
            let width = proxy.size.width
            let position = CGFloat(min(1, max(0, shown / max(maximum, 0.01)))) * width
            ZStack(alignment: .leading) {
                HStack(spacing: 2) {
                    zone(Timora.Color.onInkLow, width: width * zones.low)
                    zone(Timora.Color.onInkMiddle, width: width * (zones.high - zones.low))
                    zone(Timora.Color.onInkHigh, width: width * (1 - zones.high))
                }
                Circle()
                    .fill(levelTint)
                    .frame(width: 14, height: 14)
                    .overlay(Circle().strokeBorder(onDark ? Timora.Color.ink : Timora.Color.surface, lineWidth: 2.5))
                    .offset(x: position - 7)
                    .shadow(color: levelTint.opacity(0.5), radius: 5)
                    .animation(.easeInOut(duration: 0.8), value: level)
            }
        }
        .frame(height: 14)
        .accessibilityHidden(true)
    }

    private func zone(_ color: Color, width: CGFloat) -> some View {
        Capsule()
            .fill(color.opacity(onDark ? 0.42 : 0.5))
            .frame(width: max(0, width - 2), height: 5)
            .frame(maxHeight: .infinity)
    }

    // MARK: Изменение

    @ViewBuilder
    private var deltaBubble: some View {
        if let delta, abs(delta) >= 0.005 {
            Label(String(format: "%+.2f", delta), systemImage: delta > 0 ? "arrow.up" : "arrow.down")
                .font(Timora.Font.custom(12, .bold))
                .monospacedDigit()
                .foregroundStyle(delta > 0 ? (onDark ? Timora.Color.onInkHigh : Timora.Color.levelHigh)
                                          : (onDark ? Timora.Color.onInkLow : Timora.Color.levelLow))
                .padding(.horizontal, Timora.Spacing.m)
                .frame(height: 24)
                .background(.regularMaterial, in: Capsule())
                .offset(y: -30)
                .transition(.scale(scale: 0.6).combined(with: .move(edge: .bottom)).combined(with: .opacity))
        }
    }

    /// Первый показ: число «набегает» от нуля до текущего значения (один раз за жизнь экрана).
    private func start() {
        guard !started else { return }
        started = true
        guard let value else { return }
        levelValue = value
        // При запуске число показывается сразу, без «вылета» цифр; плавно меняется только при новой оценке.
        shown = value
        #if DEBUG
        // Для проверки анимации на симуляторе: `-timora.demoAverageBump YES` через 3 секунды добавляет к баллу 0,05.
        if UserDefaults.standard.bool(forKey: "timora.demoAverageBump") {
            Task {
                try? await Task.sleep(for: .seconds(3))
                changed(from: value, to: min(maximum, value + 0.12))
            }
        }
        #endif
    }

    private func changed(from old: Double?, to new: Double?) {
        guard let new else { return }
        let before = old ?? shown
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.8)) {
            shown = new
            levelValue = new
        }
        guard abs(new - before) >= 0.005 else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { delta = new - before }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { delta = nil }
        }
    }
}

extension View {
    /// Пульсация только когда `condition` истинно (например, у идущей пары).
    @ViewBuilder
    func timoraPulseIf(_ condition: Bool, scale: CGFloat = 1.05, dim: Double = 0.75) -> some View {
        if condition { timoraPulse(scale: scale, dim: dim) } else { self }
    }
}

/// Живая точка у статуса «Идёт сейчас»: от точки расходится кольцо. Без движения, если пара не идёт.
struct HeroLiveDot: ViewModifier {
    let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ring = false

    func body(content: Content) -> some View {
        content
            .background {
                if isActive && !reduceMotion {
                    Circle()
                        .stroke(Timora.Color.onInkHigh.opacity(ring ? 0 : 0.7), lineWidth: 2)
                        .scaleEffect(ring ? 2.6 : 1)
                        .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: ring)
                        .onAppear { ring = true }
                }
            }
    }
}
