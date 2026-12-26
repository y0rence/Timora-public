import CoreLocation
import SwiftUI

/// Карта студента: корпуса СибГУТИ и городские точки, маршрут до выбранного места.
/// Карта нарисована нами по данным OpenStreetMap — в том же стиле, что и всё приложение.
struct CampusMapView: View {
    /// Компактный фрагмент (в разделе FAQ) или полноэкранная карта с маршрутами.
    enum Presentation { case preview, full }

    var presentation: Presentation = .full

    @Environment(\.timoraServices) private var services
    @Environment(\.openURL) private var openURL
    @StateObject private var locator = MapLocator()

    @State private var places: [CampusPlace] = []
    @State private var cityMap = CityMap()
    @State private var state: TimoraLoadState = .loading
    @State private var query = ""
    @State private var typeFilter: CampusPlaceType?

    @State private var origin: CampusPlace?
    @State private var destination: CampusPlace?
    @State private var selected: CampusPlace?
    @State private var mode: MapRoute.Mode = .foot
    @State private var route: MapRoute?
    @State private var isRouting = false
    @State private var routeError: String?

    @State private var center = CLLocationCoordinate2D(latitude: 55.0135, longitude: 82.9500)
    @State private var zoom: Double = 15
    @State private var isExpanded = false

    private var filtered: [CampusPlace] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return places.filter { place in
            let matchesType = typeFilter == nil || place.type == typeFilter
            let matchesQuery = trimmed.isEmpty || place.searchText.contains(trimmed)
            return matchesType && matchesQuery
        }
    }

    var body: some View {
        Group {
            switch presentation {
            case .preview: previewBody
            case .full: fullBody
            }
        }
    }

    /// Фрагмент карты: показывает кампус и разворачивается на весь экран.
    private var previewBody: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            ZStack(alignment: .topTrailing) {
                TimoraMapCanvas(
                    map: cityMap,
                    places: places,
                    route: nil,
                    origin: nil,
                    destination: nil,
                    selected: nil,
                    userLocation: nil,
                    onSelect: { _ in isExpanded = true },
                    center: $center,
                    zoom: $zoom
                )
                .frame(height: 169.5)
                .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.card, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: Timora.Radius.card, style: .continuous)
                        .strokeBorder(Timora.Color.border, lineWidth: 1)
                }
                .allowsHitTesting(false)

                Button {
                    isExpanded = true
                } label: {
                    Text("Развернуть")
                        .font(Timora.Font.captionStrong)
                        .foregroundStyle(Timora.Color.ink)
                        .padding(.horizontal, Timora.Spacing.m)
                        .frame(height: 30.5)
                        .background(Color.white.opacity(0.94))
                        .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous)
                                .strokeBorder(Timora.Color.border, lineWidth: 1)
                        }
                }
                .buttonStyle(.plain)
                .padding(Timora.Spacing.m)
            }
            .contentShape(Rectangle())
            .onTapGesture { isExpanded = true }

            Text("Корпуса, общежития, военкомат и соцподдержка. Разверните карту, чтобы построить маршрут.")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task { await load() }
        .fullScreenCover(isPresented: $isExpanded) {
            NavigationStack {
                CampusMapView(presentation: .full)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Закрыть") { isExpanded = false }
                        }
                    }
            }
        }
    }

    private var fullBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                mapCard
                    .padding(.top, Timora.Spacing.s)

                routePanel
                    .padding(.top, Timora.Spacing.l)

                TimoraSearchField(placeholder: "Найти корпус, общежитие или службу", text: $query)
                    .padding(.top, Timora.Spacing.xl)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Timora.Spacing.s) {
                        TimoraChip(title: "Все", isSelected: typeFilter == nil) { typeFilter = nil }
                        ForEach(availableTypes) { type in
                            TimoraChip(title: type.title, isSelected: typeFilter == type) {
                                typeFilter = typeFilter == type ? nil : type
                            }
                        }
                    }
                    .padding(.horizontal, 1)
                }
                .padding(.top, Timora.Spacing.m)

                placesSection
                    .padding(.top, Timora.Spacing.l)
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .scrollDismissesKeyboard(.interactively)
        .timoraScreenBackground()
        .navigationTitle("Карта студента")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    // MARK: Карта

    private var mapCard: some View {
        ZStack(alignment: .bottomTrailing) {
            TimoraMapCanvas(
                map: cityMap,
                places: places,
                route: route,
                origin: origin,
                destination: destination,
                selected: selected,
                userLocation: locator.coordinate,
                onSelect: handleTap,
                center: $center,
                zoom: $zoom
            )
            .frame(height: 339)
            .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Timora.Radius.card, style: .continuous)
                    .strokeBorder(Timora.Color.border, lineWidth: 1)
            }
            .overlay(alignment: .topLeading) {
                if state.isLoading {
                    ProgressView().controlSize(.small).padding(Timora.Spacing.m)
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text("© OpenStreetMap")
                    .font(Timora.Font.custom(10.5))
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .padding(.horizontal, Timora.Spacing.s)
                    .padding(.vertical, 3.5)
                    .background(Color.white.opacity(0.8))
                    .clipShape(Capsule())
                    .padding(Timora.Spacing.m)
            }

            VStack(spacing: Timora.Spacing.s) {
                // Кнопки меняют масштаб плавно — резкий скачок сбивает ориентацию.
                mapButton("plus") { withAnimation(.easeOut(duration: 0.22)) { zoom = min(18, zoom + 0.6) } }
                mapButton("minus") { withAnimation(.easeOut(duration: 0.22)) { zoom = max(11, zoom - 0.6) } }
                mapButton("location") {
                    locator.request()
                    if let coordinate = locator.coordinate {
                        withAnimation(.easeInOut(duration: 0.3)) {
                            center = coordinate
                            zoom = max(zoom, 16)
                        }
                    }
                }
            }
            .padding(Timora.Spacing.m)
        }
    }

    private func mapButton(_ systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Timora.Color.ink)
                .frame(width: 34, height: 34)
                .background(Timora.Color.surface)
                .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous)
                        .strokeBorder(Timora.Color.border, lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
    }

    // MARK: Маршрут

    private var routePanel: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            HStack(spacing: Timora.Spacing.m) {
                endpointPicker(title: "Откуда", selection: $origin, allowsCurrentLocation: true)
                endpointPicker(title: "Куда", selection: $destination, allowsCurrentLocation: false)
            }

            HStack(spacing: Timora.Spacing.s) {
                ForEach(MapRoute.Mode.allCases) { value in
                    TimoraChip(title: value.title, isSelected: mode == value) {
                        mode = value
                        if destination != nil { Task { await buildRoute() } }
                    }
                }
            }

            TimoraPrimaryButton(
                title: "Построить маршрут",
                icon: "arrow.triangle.turn.up.right.diamond",
                isLoading: isRouting,
                isDisabled: destination == nil
            ) {
                Task { await buildRoute() }
            }

            if let route {
                VStack(alignment: .leading, spacing: Timora.Spacing.s) {
                    HStack(alignment: .firstTextBaseline, spacing: Timora.Spacing.m) {
                        Text(route.durationText)
                            .font(Timora.Font.custom(22, .bold))
                            .foregroundStyle(Timora.Color.ink)
                        Text("\(route.distanceText) · \(mode.title.lowercased())")
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.inkSecondary)
                    }
                    if route.isStraightLine {
                        Text("Маршрутизатор недоступен — показано прямое направление.")
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.warning)
                    }
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: Timora.Spacing.s) {
                        externalLink("2ГИС", key: "twogis")
                        externalLink("Яндекс.Карты", key: "yandex")
                        externalLink("Google Maps", key: "google")
                        externalLink("Apple Карты", key: "apple")
                    }
                }
            }

            if let routeError {
                Text(routeError)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.critical)
            }
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.card)
    }

    private func endpointPicker(title: String, selection: Binding<CampusPlace?>, allowsCurrentLocation: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(Timora.Font.captionStrong)
                .foregroundStyle(Timora.Color.inkSecondary)
            Menu {
                if allowsCurrentLocation {
                    Button("Моё местоположение") {
                        selection.wrappedValue = nil
                        locator.request()
                    }
                }
                ForEach(places) { place in
                    Button(place.name) { selection.wrappedValue = place }
                }
            } label: {
                HStack {
                    Text(selection.wrappedValue?.name ?? (allowsCurrentLocation ? "Моё местоположение" : "Выберите точку"))
                        .font(Timora.Font.callout)
                        .foregroundStyle(selection.wrappedValue == nil && !allowsCurrentLocation
                                         ? Timora.Color.inkTertiary : Timora.Color.ink)
                        .lineLimit(1)
                    Spacer(minLength: Timora.Spacing.xs)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Timora.Color.inkTertiary)
                }
                .padding(.horizontal, Timora.Spacing.m)
                .frame(height: 41)
                .frame(maxWidth: .infinity)
                .timoraCard(radius: Timora.Radius.small)
            }
        }
    }

    @ViewBuilder
    private func externalLink(_ title: String, key: String) -> some View {
        if let url = route?.links[key] {
            Button {
                openURL(url)
            } label: {
                Text(title)
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .frame(maxWidth: .infinity)
                    .frame(height: 39.5)
                    .timoraCard(radius: Timora.Radius.small)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: Список мест

    @ViewBuilder
    private var placesSection: some View {
        switch state {
        case .loading where places.isEmpty:
            TimoraSkeletonList(count: 3)
        case .failed(let message):
            TimoraErrorState(message: message) { Task { await load(force: true) } }
        default:
            if filtered.isEmpty {
                TimoraEmptyState(icon: "mappin.slash", title: "Мест не найдено", message: "Измените запрос или снимите фильтр.")
            } else {
                VStack(spacing: Timora.Spacing.m) {
                    ForEach(filtered) { place in
                        Button {
                            destination = place
                            selected = place
                            if let coordinate = place.coordinate { center = coordinate; zoom = max(zoom, 15.5) }
                            Task { await buildRoute() }
                        } label: {
                            TimoraRow(
                                title: place.name,
                                subtitle: [place.type.title, place.address].filter { !$0.isEmpty }.joined(separator: " · "),
                                systemImage: place.type.systemImage,
                                trailingText: "Маршрут",
                                showsChevron: true
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    /// Корпуса и общежития основного кампуса — без далеко стоящих объектов.
    static func campusCluster(_ places: [CampusPlace]) -> [CampusPlace] {
        let core = places.filter { $0.type == .building || $0.type == .dormitory }
        guard core.count > 1 else { return core }
        let lats = core.compactMap(\.latitude).sorted()
        let lons = core.compactMap(\.longitude).sorted()
        let midLat = lats[lats.count / 2]
        let midLon = lons[lons.count / 2]
        // Скобки принципиальны: `$0.latitude ?? midLat - midLat` разобралось бы
        // как `?? (midLat - midLat)` и фильтр отсеивал бы вообще всё.
        return core.filter {
            abs(($0.latitude ?? midLat) - midLat) < 0.02 && abs(($0.longitude ?? midLon) - midLon) < 0.03
        }
    }

    private var availableTypes: [CampusPlaceType] {
        var seen: Set<CampusPlaceType> = []
        return places.compactMap { place in
            guard !seen.contains(place.type) else { return nil }
            seen.insert(place.type)
            return place.type
        }
    }

    // MARK: Данные

    private func handleTap(_ place: CampusPlace) {
        selected = place
        if origin == nil && destination != nil {
            origin = place
        } else {
            destination = place
        }
        Task { await buildRoute() }
    }

    private func load(force: Bool = false) async {
        state = .loading
        do {
            async let placesTask = services.places.places(institution: "sibsutis")
            async let mapTask = services.places.cityMap()
            places = try await placesTask
            cityMap = (try? await mapTask) ?? cityMap
            state = places.isEmpty ? .empty : .loaded

            // Фитим по основному кампусу: КТИ на Выборной и соцзащита в другом районе
            // иначе уводят масштаб так, что подписи корпусов не читаются.
            let campus = Self.campusCluster(places).compactMap(\.coordinate)
            let height: CGFloat = presentation == .preview ? 190 : 380
            let fitted = TimoraMapCanvas.Projection.fit(campus, size: CGSize(width: 360, height: height), padding: 150)
            center = fitted.center
            zoom = fitted.zoom
        } catch {
            state = .failed(TimoraErrorText.describe(error))
        }
    }

    private func buildRoute() async {
        guard let destination, let to = destination.coordinate else { return }
        let from: CLLocationCoordinate2D
        if let origin, let coordinate = origin.coordinate {
            from = coordinate
        } else if let coordinate = locator.coordinate {
            from = coordinate
        } else {
            locator.request()
            routeError = "Не удалось определить местоположение — выберите точку «Откуда»."
            return
        }

        isRouting = true
        routeError = nil
        defer { isRouting = false }
        do {
            let built = try await services.places.route(from: from, to: to, mode: mode)
            route = built
            let fitted = TimoraMapCanvas.Projection.fit(built.geometry, size: CGSize(width: 360, height: 340))
            center = fitted.center
            zoom = fitted.zoom
        } catch {
            route = nil
            routeError = TimoraErrorText.describe(error)
        }
    }
}

/// Определение местоположения только по запросу — без фонового отслеживания.
@MainActor
final class MapLocator: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var coordinate: CLLocationCoordinate2D?

    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func request() {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            manager.requestLocation()
        default:
            break
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways {
                manager.requestLocation()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in self.coordinate = location.coordinate }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) { }
}
