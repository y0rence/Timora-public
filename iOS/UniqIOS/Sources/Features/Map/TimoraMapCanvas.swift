import CoreLocation
import SwiftUI

/// Векторная карта города в стиле Timora: тот же рендер, что в мини-аппе,
/// только на SwiftUI Canvas. Данные — OpenStreetMap (ODbL).
struct TimoraMapCanvas: View {
    let map: CityMap
    let places: [CampusPlace]
    var route: MapRoute?
    var origin: CampusPlace?
    var destination: CampusPlace?
    var selected: CampusPlace?
    var userLocation: CLLocationCoordinate2D?
    var onSelect: (CampusPlace) -> Void = { _ in }

    @Binding var center: CLLocationCoordinate2D
    @Binding var zoom: Double

    @State private var dragAnchor: CLLocationCoordinate2D?
    @State private var zoomAnchor: Double?

    private enum Palette {
        // Фон карты чуть темнее интерфейса, иначе белые улицы не читаются.
        static let background = Color(hex: 0xECECEF)
        static let water = Color(hex: 0xD6DFE7)
        static let park = Color(hex: 0xDFE7DC)
        static let rail = Color(hex: 0xD2D2D6)
        static let subway = Color(hex: 0xBFBFC6)
        static let street = Color.white
        static let streetEdge = Color(hex: 0xDDDDE1)
        static let majorEdge = Color(hex: 0xCFCFD5)
    }

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Palette.background))
                let projection = Projection(center: center, zoom: zoom, size: size)

                let view = projection.visibleWorldBounds(padding: 0.35)
                for layer in CityMap.Layer.allCases {
                    draw(layer: layer, in: &context, projection: projection, size: size, view: view)
                }
                if zoom >= 15 {
                    drawStreetNames(in: &context, projection: projection, size: size, view: view)
                }
                drawRoute(in: &context, projection: projection)
                drawUserLocation(in: &context, projection: projection)
                drawPlaces(in: &context, projection: projection, size: size)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        let projection = Projection(center: dragAnchor ?? center, zoom: zoom, size: geometry.size)
                        if dragAnchor == nil { dragAnchor = center }
                        center = projection.shift(by: value.translation)
                    }
                    .onEnded { _ in dragAnchor = nil }
            )
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        if zoomAnchor == nil { zoomAnchor = zoom }
                        zoom = min(18, max(11, (zoomAnchor ?? zoom) + log2(value)))
                    }
                    .onEnded { _ in zoomAnchor = nil }
            )
            .onTapGesture { location in
                let projection = Projection(center: center, zoom: zoom, size: geometry.size)
                if let hit = places.min(by: { first, second in
                    projection.distance(to: first, from: location) < projection.distance(to: second, from: location)
                }), projection.distance(to: hit, from: location) < 28 {
                    onSelect(hit)
                }
            }
        }
    }

    // MARK: - Слои

    private func draw(
        layer: CityMap.Layer,
        in context: inout GraphicsContext,
        projection: Projection,
        size: CGSize,
        view: (minX: Double, maxX: Double, minY: Double, maxY: Double)
    ) {
        let zoomFactor = max(0.45, (zoom - 11) / 4)
        for shape in map.shapes where shape.layer == layer {
            // Отсекаем по заранее посчитанным габаритам — без обхода точек фигуры.
            guard shape.intersects(minX: view.minX, maxX: view.maxX,
                                   minY: view.minY, maxY: view.maxY) else { continue }

            let step = shape.stride(for: zoom)
            var path = Path()
            var index = 0
            let count = shape.world.count
            while index < count {
                let position = projection.screen(shape.world[index])
                index == 0 ? path.move(to: position) : path.addLine(to: position)
                index += step
            }
            // Последнюю точку добавляем всегда, иначе линия оборвётся раньше времени.
            if (count - 1) % step != 0 {
                path.addLine(to: projection.screen(shape.world[count - 1]))
            }

            if shape.isPolygon {
                path.closeSubpath()
                context.fill(path, with: .color(layer == .water ? Palette.water : Palette.park))
                continue
            }

            switch layer {
            case .major, .street:
                let width: CGFloat = layer == .major ? 3.2 : 1.8
                context.stroke(path, with: .color(layer == .major ? Palette.majorEdge : Palette.streetEdge),
                               style: StrokeStyle(lineWidth: (width + 1.2) * zoomFactor, lineCap: .round, lineJoin: .round))
                context.stroke(path, with: .color(Palette.street),
                               style: StrokeStyle(lineWidth: width * zoomFactor, lineCap: .round, lineJoin: .round))
            case .subway:
                context.stroke(path, with: .color(Palette.subway),
                               style: StrokeStyle(lineWidth: 1.4 * zoomFactor, lineCap: .round, dash: [6, 4]))
            case .rail:
                context.stroke(path, with: .color(Palette.rail),
                               style: StrokeStyle(lineWidth: 0.8 * zoomFactor, lineCap: .round))
            default:
                break
            }
        }
    }

    /// Подписи улиц вдоль линий: по одной на улицу, без наложений.
    private func drawStreetNames(
        in context: inout GraphicsContext,
        projection: Projection,
        size: CGSize,
        view: (minX: Double, maxX: Double, minY: Double, maxY: Double)
    ) {
        var taken: [CGRect] = []
        var seen: Set<String> = []

        for shape in map.shapes {
            guard shape.layer == .street || shape.layer == .major,
                  !shape.name.isEmpty, !seen.contains(shape.name),
                  shape.intersects(minX: view.minX, maxX: view.maxX,
                                   minY: view.minY, maxY: view.maxY) else { continue }

            // Самый длинный отрезок на экране — на нём подпись читается лучше всего.
            var best: (CGPoint, CGPoint)?
            var bestLength: CGFloat = 60
            for index in 0..<(shape.world.count - 1) {
                let a = projection.screen(shape.world[index])
                let b = projection.screen(shape.world[index + 1])
                guard max(a.x, b.x) > 0, min(a.x, b.x) < size.width,
                      max(a.y, b.y) > 0, min(a.y, b.y) < size.height else { continue }
                let length = hypot(b.x - a.x, b.y - a.y)
                if length > bestLength { bestLength = length; best = (a, b) }
            }
            guard let (a, b) = best else { continue }

            let resolved = context.resolve(
                Text(shape.name)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(Color(hex: 0x6E6E73))
            )
            let textSize = resolved.measure(in: CGSize(width: 260, height: 20))
            guard textSize.width + 12 < bestLength else { continue }

            let center = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            let box = CGRect(x: center.x - textSize.width / 2, y: center.y - 7,
                             width: textSize.width, height: 14)
            guard !taken.contains(where: { $0.intersects(box) }) else { continue }
            taken.append(box)
            seen.insert(shape.name)

            var angle = atan2(b.y - a.y, b.x - a.x)
            if angle > .pi / 2 || angle < -.pi / 2 { angle += .pi }   // текст не вверх ногами

            context.drawLayer { layer in
                layer.translateBy(x: center.x, y: center.y)
                layer.rotate(by: .radians(angle))
                layer.draw(resolved, at: .zero)
            }
        }
    }

    private func drawRoute(in context: inout GraphicsContext, projection: Projection) {
        guard let route, route.geometry.count > 1 else { return }
        var path = Path()
        for (index, point) in route.geometry.enumerated() {
            let position = projection.point(point)
            index == 0 ? path.move(to: position) : path.addLine(to: position)
        }
        context.stroke(path, with: .color(.white.opacity(0.9)),
                       style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
        context.stroke(path, with: .color(Timora.Color.ink),
                       style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round,
                                          dash: route.isStraightLine ? [8, 6] : []))
    }

    private func drawUserLocation(in context: inout GraphicsContext, projection: Projection) {
        guard let userLocation else { return }
        let position = projection.point(userLocation)
        let outer = CGRect(x: position.x - 11, y: position.y - 11, width: 22, height: 22)
        context.fill(Path(ellipseIn: outer), with: .color(Timora.Color.ink.opacity(0.15)))
        let inner = CGRect(x: position.x - 6, y: position.y - 6, width: 12, height: 12)
        context.fill(Path(ellipseIn: inner), with: .color(Timora.Color.ink))
        context.stroke(Path(ellipseIn: inner), with: .color(.white), lineWidth: 2)
    }

    private func drawPlaces(in context: inout GraphicsContext, projection: Projection, size: CGSize) {
        // Корпуса и общежития видны всегда, остальное — только на крупном масштабе.
        let allowed: Set<CampusPlaceType>? = zoom >= 14.5 ? nil : [.building, .dormitory]
        var takenLabels: [CGRect] = []

        for place in places {
            let isEndpoint = place.id == origin?.id || place.id == destination?.id
            if let allowed, !isEndpoint, !allowed.contains(place.type) { continue }
            guard let coordinate = place.coordinate else { continue }

            let position = projection.point(coordinate)
            guard position.x > -40, position.x < size.width + 40,
                  position.y > -40, position.y < size.height + 40 else { continue }

            let isSelected = place.id == selected?.id
            let radius: CGFloat = isEndpoint ? 15 : isSelected ? 14 : 11
            let circle = CGRect(x: position.x - radius, y: position.y - radius, width: radius * 2, height: radius * 2)
            let highlighted = isEndpoint || isSelected

            context.fill(Path(ellipseIn: circle), with: .color(highlighted ? Timora.Color.ink : .white))
            context.stroke(Path(ellipseIn: circle),
                           with: .color(highlighted ? .white : Color(hex: 0xD9D9DD)), lineWidth: 1.5)

            context.draw(
                Text(place.type.marker)
                    .font(.system(size: isEndpoint ? 12.5 : 10.5, weight: .semibold))
                    .foregroundColor(highlighted ? .white : Timora.Color.ink),
                at: position
            )

            // Корпуса и общежития подписаны всегда — по ним и ориентируются.
            let alwaysLabeled = place.type == .building || place.type == .dormitory
            if (highlighted || (alwaysLabeled && zoom >= 14)), zoom >= 13 {
                let source = highlighted ? place.name : (place.shortName ?? place.name)
                let label = source.count > 24 ? String(source.prefix(23)) + "…" : source
                let resolved = context.resolve(
                    Text(label)
                        .font(.system(size: highlighted ? 11.5 : 10.5, weight: .semibold))
                        .foregroundColor(Timora.Color.ink)
                )
                let textSize = resolved.measure(in: CGSize(width: 220, height: 40))
                let boxWidth = textSize.width + 14
                let x = min(max(boxWidth / 2 + 6, position.x), size.width - boxWidth / 2 - 6)
                let box = CGRect(x: x - boxWidth / 2, y: position.y + radius + 5, width: boxWidth, height: 22)
                // Подписи не должны наезжать друг на друга.
                if !highlighted, takenLabels.contains(where: { $0.intersects(box) }) { continue }
                takenLabels.append(box)
                let rounded = Path(roundedRect: box, cornerRadius: 8.5)
                context.fill(rounded, with: .color(.white.opacity(0.95)))
                context.stroke(rounded, with: .color(Timora.Color.border), lineWidth: 1)
                context.draw(resolved, at: CGPoint(x: x, y: box.midY))
            }
        }
    }

    // MARK: - Проекция Web Mercator

    struct Projection {
        let center: CLLocationCoordinate2D
        let zoom: Double
        let size: CGSize

        /// Масштаб и смещение считаются один раз на кадр, дальше — только умножение.
        let scale: Double
        private let originX: Double
        private let originY: Double

        init(center: CLLocationCoordinate2D, zoom: Double, size: CGSize) {
            self.center = center
            self.zoom = zoom
            self.size = size
            let scale = 256 * pow(2, zoom)
            self.scale = scale
            let world = CityMap.project(center)
            self.originX = Double(world.x) * scale - Double(size.width) / 2
            self.originY = Double(world.y) * scale - Double(size.height) / 2
        }

        /// Экранная точка из нормированной мировой — без тригонометрии.
        @inline(__always)
        func screen(_ world: CGPoint) -> CGPoint {
            CGPoint(x: Double(world.x) * scale - originX, y: Double(world.y) * scale - originY)
        }

        func point(_ coordinate: CLLocationCoordinate2D) -> CGPoint {
            screen(CityMap.project(coordinate))
        }

        func shift(by translation: CGSize) -> CLLocationCoordinate2D {
            let world = CityMap.project(center)
            return CityMap.unproject(CGPoint(
                x: Double(world.x) - Double(translation.width) / scale,
                y: Double(world.y) - Double(translation.height) / scale
            ))
        }

        /// Видимая область в нормированных координатах с запасом (доля экрана).
        func visibleWorldBounds(padding: Double) -> (minX: Double, maxX: Double, minY: Double, maxY: Double) {
            let halfWidth = Double(size.width) * (0.5 + padding) / scale
            let halfHeight = Double(size.height) * (0.5 + padding) / scale
            let world = CityMap.project(center)
            return (Double(world.x) - halfWidth, Double(world.x) + halfWidth,
                    Double(world.y) - halfHeight, Double(world.y) + halfHeight)
        }

        func distance(to place: CampusPlace, from location: CGPoint) -> CGFloat {
            guard let coordinate = place.coordinate else { return .greatestFiniteMagnitude }
            let position = point(coordinate)
            return hypot(position.x - location.x, position.y - location.y)
        }

        /// Масштаб и центр, при которых все точки помещаются на экране.
        static func fit(_ points: [CLLocationCoordinate2D], size: CGSize, padding: CGFloat = 100)
            -> (center: CLLocationCoordinate2D, zoom: Double) {
            guard !points.isEmpty else {
                return (CLLocationCoordinate2D(latitude: 55.0135, longitude: 82.95), 15)
            }
            let lats = points.map(\.latitude), lons = points.map(\.longitude)
            let center = CLLocationCoordinate2D(
                latitude: ((lats.min() ?? 0) + (lats.max() ?? 0)) / 2,
                longitude: ((lons.min() ?? 0) + (lons.max() ?? 0)) / 2
            )
            guard size.width > 1, size.height > 1 else { return (center, 15) }

            var zoom = 18.0
            while zoom > 11 {
                let projection = Projection(center: center, zoom: zoom, size: size)
                let a = projection.point(CLLocationCoordinate2D(latitude: lats.min() ?? 0, longitude: lons.min() ?? 0))
                let b = projection.point(CLLocationCoordinate2D(latitude: lats.max() ?? 0, longitude: lons.max() ?? 0))
                if abs(a.x - b.x) <= size.width - padding && abs(a.y - b.y) <= size.height - padding { break }
                zoom -= 0.25
            }
            return (center, zoom)
        }
    }
}


