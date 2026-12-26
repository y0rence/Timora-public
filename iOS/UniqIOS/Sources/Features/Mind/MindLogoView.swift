import SwiftUI
import UIKit

/// Знак Mind — плавная строчная «m» с тремя ножками: тем же контуром рисуются частицы на экране
/// и значок вкладки (Resources/Assets.xcassets/MindMark.imageset — растры 1x/2x/3x для системного
/// таб-бара, где значок может быть только картинкой или системным символом).
enum MindGlyph {
    static let width: CGFloat = 184
    static let height: CGFloat = 148
    static let strokeWidth: CGFloat = 24

    /// Центрлайн буквы в координатах своего прямоугольника (184×148).
    static func path() -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 22, y: 122))
        path.addLine(to: CGPoint(x: 22, y: 60))
        path.addCurve(to: CGPoint(x: 58, y: 24), control1: CGPoint(x: 22, y: 36), control2: CGPoint(x: 40, y: 24))
        path.addCurve(to: CGPoint(x: 92, y: 60), control1: CGPoint(x: 80, y: 24), control2: CGPoint(x: 92, y: 40))
        path.addLine(to: CGPoint(x: 92, y: 122))
        path.move(to: CGPoint(x: 92, y: 60))
        path.addCurve(to: CGPoint(x: 128, y: 24), control1: CGPoint(x: 92, y: 36), control2: CGPoint(x: 110, y: 24))
        path.addCurve(to: CGPoint(x: 162, y: 60), control1: CGPoint(x: 150, y: 24), control2: CGPoint(x: 162, y: 40))
        path.addLine(to: CGPoint(x: 162, y: 122))
        return path
    }

    /// Точки внутри буквы — растеризуем контур один раз и берём детерминированную выборку:
    /// облако не «дёргается» между запусками и повторяет форму знака.
    static func particles(_ count: Int) -> [CGPoint] {
        let w = Int(width), h = Int(height)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.setLineWidth(strokeWidth)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.addPath(path())
            context.strokePath()
        }
        var generator = SeededRandom(seed: 0x6D696E64)       // «mind»
        var points: [CGPoint] = []
        var guardCounter = 0
        while points.count < count, guardCounter < 400_000 {
            guardCounter += 1
            let x = Int(generator.next(0...(width - 1))), y = Int(generator.next(0...(height - 1)))
            if pixels[(y * w + x) * 4 + 3] > 128 { points.append(CGPoint(x: x, y: y)) }
        }
        return points
    }

    /// Одинаковая последовательность на всех устройствах.
    private struct SeededRandom {
        private var state: UInt64

        init(seed: UInt64) {
            state = seed &* 0x9E3779B97F4A7C15
        }

        mutating func next(_ range: ClosedRange<CGFloat>) -> CGFloat {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let unit = Double((state >> 11) & 0x1F_FFFF_FFFF_FFFF) / Double(0x20_0000_0000_0000)
            return range.lowerBound + CGFloat(unit) * (range.upperBound - range.lowerBound)
        }
    }
}

/// Контур знака Mind как фигура SwiftUI: начерчен в координатах знака и превращён в замкнутую фигуру
/// заданной толщины — знак можно заливать (.fill), как системные иконки выбранной вкладки.
/// Значок вкладки рисуется этим кодом, а не картинкой из ассетов: SVG в таб-баре собирался в битые полосы.
struct MindGlyphShape: Shape {
    /// Толщина линии в долях от собственной: выбранная вкладка — чуть жирнее, как .fill у системных.
    var weight: CGFloat = 1

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width / MindGlyph.width, rect.height / MindGlyph.height)
        let placement = CGAffineTransform(translationX: rect.midX - MindGlyph.width * scale / 2,
                                          y: rect.midY - MindGlyph.height * scale / 2)
        let outline = MindGlyph.path().copy(
            strokingWithWidth: MindGlyph.strokeWidth * weight, lineCap: .round, lineJoin: .round, miterLimit: 2)
        return Path(outline).applying(CGAffineTransform(scaleX: scale, y: scale).concatenating(placement))
    }
}

/// Знак Mind: большой — анимированные частицы внутри буквы с медленным дрейфом и связями между близкими точками;
/// маленький (у сообщения в чате) — чёткий контур, тот же, что у иконки вкладки.
/// Движение мягкое и экономное: 20 кадров в секунду и только пока знак виден; при «уменьшить движение» — стоит.
struct MindLogoView: View {
    var size: CGFloat = 120
    var tint: Color = .white
    /// В списках частицы стоят: там много знаков сразу, и лишние кадры ни к чему.
    var animated = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Облако общее для всех знаков на экране: растр считается один, а не при каждом обновлении чата.
    private static let particles = MindGlyph.particles(96)

    init(size: CGFloat = 120, tint: Color = .white, animated: Bool = true) {
        self.size = size
        self.tint = tint
        self.animated = animated
    }

    private var frame: CGSize {
        CGSize(width: size, height: size * MindGlyph.height / MindGlyph.width)
    }

    var body: some View {
        if reduceMotion || !animated {
            Canvas { context, canvasSize in
                draw(&context, size: canvasSize, time: 1.6)
            }
            .frame(width: frame.width, height: frame.height)
            .accessibilityHidden(true)
        } else {
            TimelineView(.animation(minimumInterval: 1 / 20)) { moment in
                Canvas { context, canvasSize in
                    draw(&context, size: canvasSize, time: moment.date.timeIntervalSinceReferenceDate)
                }
            }
            .frame(width: frame.width, height: frame.height)
            .accessibilityHidden(true)
        }
    }

    /// Меньше этого — чёткий контур: в 30 пунктов частицы читаются как россыпь точек, а не как буква.
    private static let outlineLimit: CGFloat = 60

    private func draw(_ context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let scale = min(size.width / MindGlyph.width, size.height / MindGlyph.height)
        let origin = CGPoint(x: size.width / 2 - MindGlyph.width * scale / 2, y: size.height / 2 - MindGlyph.height * scale / 2)
        if max(size.width, size.height) < Self.outlineLimit {
            let glyph = Path(MindGlyph.path()).applying(
                CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(translationX: origin.x, y: origin.y)))
            context.stroke(glyph, with: .color(tint),
                           style: StrokeStyle(lineWidth: MindGlyph.strokeWidth * scale, lineCap: .round, lineJoin: .round))
            return
        }
        var points: [CGPoint] = []
        for (index, base) in Self.particles.enumerated() {
            let wobble = Double(index) * 1.37
            let dx = sin(time * 0.6 + wobble) * 2.2 + sin(time * 0.23 + wobble * 2) * 1.6
            let dy = cos(time * 0.5 + wobble) * 2.2 + cos(time * 0.19 + wobble) * 1.6
            points.append(CGPoint(x: origin.x + (base.x + dx) * scale, y: origin.y + (base.y + dy) * scale))
        }
        // Связи между близкими частицами — тонкая «сеть».
        var net = Path()
        let reach = 20 * scale
        let reachSquared = reach * reach
        for i in points.indices {
            for j in (i + 1)..<points.count where abs(points[i].x - points[j].x) < reach {
                let dx = points[i].x - points[j].x, dy = points[i].y - points[j].y
                if dx * dx + dy * dy < reachSquared {
                    net.move(to: points[i])
                    net.addLine(to: points[j])
                }
            }
        }
        context.stroke(net, with: .color(tint.opacity(0.14)), lineWidth: 0.7)
        var dots = Path()
        let radius = max(1.1, 2.6 * scale)
        for point in points {
            dots.addEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
        }
        context.fill(dots, with: .color(tint.opacity(0.82)))
    }
}
