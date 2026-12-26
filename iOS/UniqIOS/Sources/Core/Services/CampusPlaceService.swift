import CoreLocation
import Foundation

enum CampusPlaceError: LocalizedError {
    case notConfigured
    case badResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Справочник корпусов пока не приходит с сервера."
        case .badResponse: return "Сервер вернул неизвестный формат справочника."
        }
    }
}

/// Источник мест университета и маршрутов между ними.
protocol CampusPlaceService: AnyObject {
    func places(institution: String) async throws -> [CampusPlace]
    /// Векторная карта города (OpenStreetMap, ODbL) — рисуется в стиле Timora.
    func cityMap() async throws -> CityMap
    func route(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, mode: MapRoute.Mode) async throws -> MapRoute
}

/// Реализация поверх нашего бэкенда: `GET /api/places`, `GET /api/map/city`, `POST /api/route`.
final class BackendCampusPlaceService: CampusPlaceService {
    private let session: URLSession
    private var cachedMap: CityMap?

    init(session: URLSession = .shared) {
        self.session = session
    }

    func places(institution: String) async throws -> [CampusPlace] {
        #if DEBUG
        if DemoScreenshots.isOn { return DemoScreenshots.places }
        #endif
        var request = URLRequest(
            url: AppConfig.nativeAPIBase
                .appending(path: "api/places")
                .appending(queryItems: [URLQueryItem(name: "institution", value: institution)])
        )
        request.timeoutInterval = 20
        authorize(&request)

        let (data, response) = try await session.timoraData(for: request)
        try validate(response)

        struct Payload: Decodable {
            struct Item: Decodable {
                let id: String
                let name: String
                let shortName: String?
                let type: String
                let address: String?
                let lat: Double
                let lon: Double
                let note: String?
                let phone: String?
                let hours: String?
                let source: String?
            }
            let items: [Item]
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        return payload.items.map { item in
            CampusPlace(
                id: item.id,
                name: item.name,
                shortName: item.shortName,
                type: CampusPlaceType(rawValue: item.type) ?? .other,
                address: item.address ?? "",
                latitude: item.lat,
                longitude: item.lon,
                workingHours: item.hours,
                phone: item.phone,
                note: item.note,
                // Точки из OpenStreetMap — реальные, отметку «демо» не ставим.
                isDemo: (item.source ?? "") != "osm"
            )
        }
    }

    func cityMap() async throws -> CityMap {
        if let cachedMap { return cachedMap }
        // Карта города меняется редко — держим её в защищённом кэше между запусками.
        if let stored = ProtectedFileCache.read(Data.self, namespace: "city-map", key: "novosibirsk")?.value,
           let decoded = try? CityMap.decode(stored) {
            cachedMap = decoded
            return decoded
        }

        var request = URLRequest(url: AppConfig.nativeAPIBase.appending(path: "api/map/city"))
        request.timeoutInterval = 40
        authorize(&request)

        let (data, response) = try await session.timoraData(for: request)
        try validate(response)
        let map = try CityMap.decode(data)
        cachedMap = map
        ProtectedFileCache.write(data, namespace: "city-map", key: "novosibirsk", ttl: 60 * 60 * 24 * 30)
        return map
    }

    func route(
        from: CLLocationCoordinate2D,
        to: CLLocationCoordinate2D,
        mode: MapRoute.Mode
    ) async throws -> MapRoute {
        var request = URLRequest(url: AppConfig.nativeAPIBase.appending(path: "api/route"))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        authorize(&request)
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "from_lat": from.latitude, "from_lon": from.longitude,
            "to_lat": to.latitude, "to_lon": to.longitude,
            "mode": mode.rawValue,
        ])

        let (data, response) = try await session.timoraData(for: request)
        try validate(response)

        struct Payload: Decodable {
            let distance: Int
            let duration: Int
            let geometry: [[Double]]
            let links: [String: String]
            let engine: String
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        return MapRoute(
            mode: mode,
            distance: payload.distance,
            duration: payload.duration,
            geometry: payload.geometry.compactMap {
                $0.count >= 2 ? CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) : nil
            },
            links: payload.links.compactMapValues(URL.init(string:)),
            engine: payload.engine
        )
    }

    private func authorize(_ request: inout URLRequest) {
        request.authorizeTimora()
    }

    private func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw CampusPlaceError.badResponse }
        guard 200..<300 ~= http.statusCode else {
            throw http.statusCode == 404 ? CampusPlaceError.notConfigured : CampusPlaceError.badResponse
        }
    }
}
