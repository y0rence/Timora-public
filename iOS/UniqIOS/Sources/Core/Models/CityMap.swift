import CoreLocation
import Foundation

/// Векторная карта города: линии и полигоны по слоям.
/// Данные — OpenStreetMap (ODbL), готовятся на бэкенде и отдаются как GeoJSON.
struct CityMap: Equatable {
    struct Shape: Equatable {
        let layer: Layer
        let isPolygon: Bool
        /// Название улицы — рисуется вдоль линии на крупном масштабе.
        let name: String
        /// Точки в проекции Меркатора, нормированные в 0…1.
        ///
        /// Считаются один раз при загрузке: на кадре остаётся умножение и сдвиг,
        /// без `sin`, `log` и `pow` на каждую точку — именно они и тормозили карту
        /// при перетаскивании (тысячи фигур × сотни точек × 60 кадров в секунду).
        let world: [CGPoint]
        /// Габариты в тех же координатах — для отсечения невидимого.
        let minX: Double
        let maxX: Double
        let minY: Double
        let maxY: Double

        init(layer: Layer, isPolygon: Bool, points: [CLLocationCoordinate2D], name: String = "") {
            self.layer = layer
            self.isPolygon = isPolygon
            self.name = name

            var world: [CGPoint] = []
            world.reserveCapacity(points.count)
            var minX = Double.greatestFiniteMagnitude, maxX = -Double.greatestFiniteMagnitude
            var minY = Double.greatestFiniteMagnitude, maxY = -Double.greatestFiniteMagnitude
            for point in points {
                let projected = CityMap.project(point)
                world.append(projected)
                minX = Swift.min(minX, Double(projected.x))
                maxX = Swift.max(maxX, Double(projected.x))
                minY = Swift.min(minY, Double(projected.y))
                maxY = Swift.max(maxY, Double(projected.y))
            }
            self.world = world
            self.minX = minX
            self.maxX = maxX
            self.minY = minY
            self.maxY = maxY
        }

        /// Пересекается ли фигура с видимой областью (в нормированных координатах).
        func intersects(minX: Double, maxX: Double, minY: Double, maxY: Double) -> Bool {
            !(self.maxX < minX || maxX < self.minX || self.maxY < minY || maxY < self.minY)
        }

        static func == (lhs: Shape, rhs: Shape) -> Bool {
            lhs.layer == rhs.layer && lhs.isPolygon == rhs.isPolygon && lhs.world.count == rhs.world.count
        }

        /// Шаг прореживания точек под масштаб: на мелком зуме соседние точки
        /// всё равно попадают в один пиксель, рисовать их незачем.
        func stride(for zoom: Double) -> Int {
            guard world.count > 24 else { return 1 }
            if zoom >= 15 { return 1 }
            if zoom >= 13 { return 2 }
            return 3
        }
    }

    /// Слои рисуются в этом порядке — снизу вверх.
    enum Layer: String, CaseIterable {
        case water
        case park
        case rail
        case subway
        case street
        case major
    }

    var shapes: [Shape] = []

    var isEmpty: Bool { shapes.isEmpty }

    /// Меркатор, нормированный в 0…1. Ось Y растёт вниз, как на экране.
    static func project(_ coordinate: CLLocationCoordinate2D) -> CGPoint {
        let x = (coordinate.longitude + 180) / 360
        let sinLat = sin(coordinate.latitude * .pi / 180)
        let y = 0.5 - log((1 + sinLat) / (1 - sinLat)) / (4 * .pi)
        return CGPoint(x: x, y: y)
    }

    /// Обратное преобразование — для перетаскивания карты.
    static func unproject(_ point: CGPoint) -> CLLocationCoordinate2D {
        let longitude = Double(point.x) * 360 - 180
        let n = Double.pi - 2 * Double.pi * Double(point.y)
        let latitude = 180 / Double.pi * atan(0.5 * (exp(n) - exp(-n)))
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    // MARK: - Разбор GeoJSON

    static func decode(_ data: Data) throws -> CityMap {
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let features = root["features"] as? [[String: Any]] ?? []
        var shapes: [Shape] = []
        shapes.reserveCapacity(features.count)

        for feature in features {
            guard let properties = feature["properties"] as? [String: Any],
                  let layerName = properties["layer"] as? String,
                  let layer = Layer(rawValue: layerName),
                  let geometry = feature["geometry"] as? [String: Any],
                  let type = geometry["type"] as? String else { continue }

            let name = properties["name"] as? String ?? ""
            if type == "LineString" {
                let raw = geometry["coordinates"] as? [[Double]] ?? []
                let points = raw.compactMap(Self.coordinate)
                if points.count > 1 {
                    shapes.append(Shape(layer: layer, isPolygon: false, points: points, name: name))
                }
            } else if type == "Polygon" {
                let rings = geometry["coordinates"] as? [[[Double]]] ?? []
                for ring in rings {
                    let points = ring.compactMap(Self.coordinate)
                    if points.count > 2 { shapes.append(Shape(layer: layer, isPolygon: true, points: points)) }
                }
            }
        }
        return CityMap(shapes: shapes)
    }

    private static func coordinate(_ pair: [Double]) -> CLLocationCoordinate2D? {
        guard pair.count >= 2 else { return nil }
        // GeoJSON — [долгота, широта].
        return CLLocationCoordinate2D(latitude: pair[1], longitude: pair[0])
    }
}

/// Маршрут между двумя точками.
struct MapRoute: Equatable {
    enum Mode: String, CaseIterable, Identifiable {
        case foot, transit, car

        var id: String { rawValue }

        var title: String {
            switch self {
            case .foot: return "Пешком"
            case .transit: return "Транспорт"
            case .car: return "На машине"
            }
        }

        var systemImage: String {
            switch self {
            case .foot: return "figure.walk"
            case .transit: return "tram"
            case .car: return "car"
            }
        }
    }

    let mode: Mode
    /// Метры.
    let distance: Int
    /// Секунды.
    let duration: Int
    let geometry: [CLLocationCoordinate2D]
    let links: [String: URL]
    /// «straight» — маршрутизатор не ответил, показано прямое направление.
    let engine: String

    var isStraightLine: Bool { engine == "straight" }

    var distanceText: String {
        distance >= 1000
            ? String(format: "%.1f км", Double(distance) / 1000)
            : "\(distance) м"
    }

    var durationText: String {
        let minutes = max(1, Int((Double(duration) / 60).rounded()))
        if minutes < 60 { return "\(minutes) мин" }
        return "\(minutes / 60) ч \(minutes % 60) мин"
    }

    static func == (lhs: MapRoute, rhs: MapRoute) -> Bool {
        lhs.mode == rhs.mode && lhs.distance == rhs.distance && lhs.geometry.count == rhs.geometry.count
    }
}
