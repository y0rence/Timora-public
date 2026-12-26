import Charts
import SwiftUI

/// Точка графика: средний балл за один семестр.
struct SemesterPoint: Identifiable, Equatable {
    let id: Int
    let label: String
    let value: Double
}

enum AverageTrend {
    /// «1 семестр 2025/2026» → «1 сем · 25/26»; непонятное название — первые символы как есть.
    static func shortLabel(_ period: String) -> String {
        let semester = period.range(of: #"(\d)\s*сем"#, options: .regularExpression)
            .flatMap { period[$0].first(where: \.isNumber) }
        let year = period.range(of: #"(\d{4})\s*[/\-–]\s*(\d{4})"#, options: .regularExpression)
            .map { String(period[$0]) }
            .map { text -> String in
                let digits = text.filter(\.isNumber)
                guard digits.count == 8 else { return text }
                return "\(digits.prefix(4).suffix(2))/\(digits.suffix(2))"
            }
        switch (semester, year) {
        case let (semester?, year?): return "\(semester) сем · \(year)"
        case let (nil, year?): return year
        case let (semester?, nil): return "\(semester) сем"
        default: return String(period.prefix(10))
        }
    }

    /// Точки от старого семестра к новому. Семестры без числовых оценок пропускаются.
    static func points(periods: [String], average: (String) -> Double?) -> [SemesterPoint] {
        periods.reversed().compactMap { period in
            average(period).map { (period, $0) }
        }
        .enumerated()
        .map { SemesterPoint(id: $0.offset, label: shortLabel($0.element.0), value: $0.element.1) }
    }
}

/// «Динамика по семестрам»: тонкая линия среднего балла от левого края карточки до правого.
/// Нажатие на точку или проведение пальцем по графику выбирает семестр: сверху — точный балл (две цифры) и
/// изменение относительно предыдущего семестра. Без выбора показан последний семестр.
struct AverageTrendCard: View {
    let points: [SemesterPoint]
    let maximum: Double

    @State private var selectedIndex: Int?
    @State private var dragX: Double?

    private var index: Int { min(max(selectedIndex ?? points.count - 1, 0), points.count - 1) }
    private var shown: SemesterPoint { points[index] }

    /// Изменение к предыдущему семестру по точным значениям.
    private var delta: Double? {
        index > 0 ? shown.value - points[index - 1].value : nil
    }

    /// Нижняя граница оси: график не должен прижиматься к верху, если баллы близки к максимуму.
    private var lowerBound: Double {
        max(0, (points.map(\.value).min() ?? 0) - 0.5 * max(maximum, 1) / 2)
    }

    private var tint: Color { GradeLevel(average: shown.value, maximum: maximum).tint }

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            header
                .padding(.horizontal, Timora.Spacing.l)
                .padding(.top, Timora.Spacing.l)
            chart
                .padding(.bottom, Timora.Spacing.s)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.card)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Динамика среднего балла по семестрам")
        .accessibilityValue(points.map { "\($0.label): \(String(format: "%.2f", $0.value))" }.joined(separator: "; "))
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Динамика по семестрам")
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                Text(shown.label)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: Timora.Spacing.s)
            VStack(alignment: .trailing, spacing: 3) {
                Text(String(format: "%.2f", shown.value))
                    .font(Timora.Font.custom(22, .bold))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .contentTransition(.numericText())
                if let delta, abs(delta) >= 0.005 {
                    Label(String(format: "%+.2f к прошлому", delta), systemImage: delta > 0 ? "arrow.up.right" : "arrow.down.right")
                        .font(Timora.Font.custom(11, .semibold))
                        .foregroundStyle(delta > 0 ? Timora.Color.positive : Timora.Color.critical)
                        .contentTransition(.numericText())
                } else if index == 0 {
                    Text("первый семестр")
                        .font(Timora.Font.custom(11, .semibold))
                        .foregroundStyle(Timora.Color.inkTertiary)
                }
            }
        }
        .animation(.snappy(duration: 0.25), value: index)
    }

    private var chart: some View {
        let count = points.count
        let last = Double(count) - 0.5
        return Chart {
            // Линия идёт от края до края карточки: до первого и после последнего семестра — тонкий пунктир без данных.
            // Заливка тоже от края до края: к настоящим точкам добавлены плоские продолжения.
            let areaPoints: [(x: Double, y: Double)] =
                (points.first.map { [(-0.5, $0.value)] } ?? []) + points.map { (Double($0.id), $0.value) }
                + (points.last.map { [(last, $0.value)] } ?? [])
            ForEach(Array(areaPoints.enumerated()), id: \.offset) { _, point in
                AreaMark(x: .value("Семестр", point.x), y: .value("Балл", point.y), series: .value("s", "area"))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(LinearGradient(colors: [tint.opacity(0.12), tint.opacity(0)],
                                                    startPoint: .top, endPoint: .bottom))
            }
            ForEach(points) { point in
                LineMark(x: .value("Семестр", Double(point.id)), y: .value("Балл", point.value), series: .value("s", "line"))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(tint)
            }
            if let first = points.first {
                LineMark(x: .value("Семестр", -0.5), y: .value("Балл", first.value), series: .value("s", "lead"))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
                    .foregroundStyle(tint.opacity(0.35))
                LineMark(x: .value("Семестр", 0.0), y: .value("Балл", first.value), series: .value("s", "lead"))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
                    .foregroundStyle(tint.opacity(0.35))
            }
            if let tail = points.last {
                LineMark(x: .value("Семестр", Double(tail.id)), y: .value("Балл", tail.value), series: .value("s", "tail"))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
                    .foregroundStyle(tint.opacity(0.35))
                LineMark(x: .value("Семестр", last), y: .value("Балл", tail.value), series: .value("s", "tail"))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
                    .foregroundStyle(tint.opacity(0.35))
            }
            ForEach(points) { point in
                let isShown = point.id == index
                if isShown {
                    RuleMark(x: .value("Семестр", Double(point.id)))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        .foregroundStyle(Timora.Color.inkTertiary.opacity(0.6))
                }
                PointMark(x: .value("Семестр", Double(point.id)), y: .value("Балл", point.value))
                    .symbolSize(isShown ? 70 : 26)
                    .foregroundStyle(isShown ? tint : Timora.Color.inkTertiary)
            }
        }
        .chartXScale(domain: -0.5...last, range: .plotDimension(padding: 0))
        .chartYScale(domain: lowerBound...max(maximum, lowerBound + 0.5))
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: points.map { Double($0.id) }) { value in
                AxisValueLabel(anchor: .top) {
                    if let x = value.as(Double.self), points.indices.contains(Int(x)),
                       count <= 4 || Int(x) % 2 == (count - 1) % 2 {
                        Text(points[Int(x)].label.replacingOccurrences(of: " · ", with: "\n"))
                            .font(Timora.Font.custom(10, Int(x) == index ? .bold : .regular))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(Int(x) == index ? Timora.Color.ink : Timora.Color.inkSecondary)
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard let plot = proxy.plotFrame else { return }
                                let x = value.location.x - geo[plot].origin.x
                                guard let raw: Double = proxy.value(atX: x) else { return }
                                let next = min(max(Int(raw.rounded()), 0), count - 1)
                                if next != selectedIndex {
                                    selectedIndex = next
                                    UISelectionFeedbackGenerator().selectionChanged()
                                }
                            }
                    )
            }
        }
        .frame(height: 120)
    }
}
