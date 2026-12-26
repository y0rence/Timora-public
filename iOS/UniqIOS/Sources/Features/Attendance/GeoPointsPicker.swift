import MapKit
import SwiftUI

extension GeoPoint {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

/// Староста отмечает на карте до трёх мест, у которых группа отмечается по геолокации.
/// Проще всего — «Где я сейчас», стоя в аудитории: точка встаёт ровно туда, где идут пары.
struct GeoPointsPicker: View {
    let initial: [GeoPoint]
    let maxPoints: Int
    let radius: Int
    let onSave: ([GeoPoint]) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var points: [GeoPoint] = []
    @State private var camera: MapCameraPosition = .automatic
    @State private var locating = false
    @State private var saving = false
    @State private var message: String?
    @State private var loaded = false

    private static let campus = CLLocationCoordinate2D(latitude: 55.0136, longitude: 82.9495)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                    Text("Нажмите на карту — появится точка (до \(maxPoints)). Нажмите на номер точки, чтобы убрать её. Кружок — радиус отметки \(radius) м.")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    map
                    if let message {
                        Text(message)
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.warning)
                    }
                    rows
                    TimoraPrimaryButton(title: "Сохранить", isLoading: saving) { save(points) }
                    TimoraSecondaryButton(title: "Отмечаться у корпусов вуза") { save([]) }
                        .disabled(saving)
                }
                .timoraScreenPadding()
                .padding(.vertical, Timora.Spacing.l)
            }
            .timoraScreenBackground()
            .navigationTitle("Где можно отметиться")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            points = initial
            camera = .region(region(around: initial.map(\.coordinate)))
        }
    }

    private var map: some View {
        MapReader { proxy in
            Map(position: $camera) {
                ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                    MapCircle(center: point.coordinate, radius: CLLocationDistance(radius))
                        .foregroundStyle(Timora.Color.positive.opacity(0.14))
                        .stroke(Timora.Color.positive.opacity(0.6), lineWidth: 1.5)
                    Annotation(point.title.isEmpty ? "Точка \(index + 1)" : point.title, coordinate: point.coordinate) {
                        Button { remove(index) } label: { number(index + 1) }
                            .accessibilityLabel("Убрать точку \(index + 1)")
                    }
                }
                UserAnnotation()
            }
            .mapStyle(.standard(pointsOfInterest: .excludingAll))
            .onTapGesture { location in
                guard let coordinate = proxy.convert(location, from: .local) else { return }
                add(coordinate)
            }
        }
        .frame(height: 320)
        .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Timora.Radius.card, style: .continuous)
                .strokeBorder(Timora.Color.border, lineWidth: 1)
        }
        .overlay(alignment: .bottomLeading) {
            Button(action: addHere) {
                HStack(spacing: Timora.Spacing.xs) {
                    if locating { ProgressView().controlSize(.small) } else { Image(systemName: "location.fill") }
                    Text("Где я сейчас")
                }
                .font(Timora.Font.captionStrong)
                .foregroundStyle(Timora.Color.ink)
                .padding(.horizontal, Timora.Spacing.m)
                .frame(height: 34)
                .background(.regularMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(locating)
            .padding(Timora.Spacing.m)
        }
    }

    private func number(_ value: Int) -> some View {
        Text("\(value)")
            .font(Timora.Font.captionStrong)
            .foregroundStyle(.white)
            .frame(width: 27, height: 27)
            .background(Timora.Color.positive, in: Circle())
            .overlay(Circle().strokeBorder(.white, lineWidth: 2))
    }

    @ViewBuilder
    private var rows: some View {
        if points.isEmpty {
            Text("Точек нет — студенты отмечаются у корпусов вуза, как раньше.")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkSecondary)
                .frame(maxWidth: .infinity)
        } else {
            ForEach(points.indices, id: \.self) { index in
                HStack(spacing: Timora.Spacing.m) {
                    number(index + 1)
                    TimoraTextField(placeholder: "Название, например «Корпус 1»", text: Binding(
                        get: { points.indices.contains(index) ? points[index].title : "" },
                        set: { value in if points.indices.contains(index) { points[index].title = String(value.prefix(40)) } }
                    ))
                    Button { remove(index) } label: {
                        Image(systemName: "xmark")
                            .font(Timora.Font.captionStrong)
                            .foregroundStyle(Timora.Color.inkSecondary)
                            .frame(width: 38, height: 38)
                            .background(Timora.Color.surfaceMuted, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Убрать точку \(index + 1)")
                }
            }
        }
    }

    private func add(_ coordinate: CLLocationCoordinate2D) {
        guard points.count < maxPoints else {
            message = "Не больше \(maxPoints) мест — уберите одно, нажав на его номер."
            return
        }
        message = nil
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        points.append(GeoPoint(lat: coordinate.latitude, lon: coordinate.longitude))
    }

    private func remove(_ index: Int) {
        guard points.indices.contains(index) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        points.remove(at: index)
        message = nil
    }

    private func addHere() {
        locating = true
        Task {
            defer { locating = false }
            do {
                let fix = try await CheckinLocation().current()
                let coordinate = CLLocationCoordinate2D(latitude: fix.latitude, longitude: fix.longitude)
                add(coordinate)
                if fix.accuracy > 100 { message = "Геолокация неточная (±\(Int(fix.accuracy)) м) — проверьте точку на карте." }
                withAnimation { camera = .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 500, longitudinalMeters: 500)) }
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func save(_ list: [GeoPoint]) {
        guard !saving else { return }
        saving = true
        Task {
            let cleaned = list.map { GeoPoint(lat: $0.lat, lon: $0.lon, title: $0.title.trimmingCharacters(in: .whitespaces)) }
            let ok = await onSave(cleaned)
            saving = false
            if ok { dismiss() }
        }
    }

    private func region(around coordinates: [CLLocationCoordinate2D]) -> MKCoordinateRegion {
        guard let first = coordinates.first else {
            return MKCoordinateRegion(center: Self.campus, latitudinalMeters: 900, longitudinalMeters: 900)
        }
        let lats = coordinates.map(\.latitude), lons = coordinates.map(\.longitude)
        let center = CLLocationCoordinate2D(latitude: (lats.min()! + lats.max()!) / 2, longitude: (lons.min()! + lons.max()!) / 2)
        guard coordinates.count > 1 else {
            return MKCoordinateRegion(center: first, latitudinalMeters: 600, longitudinalMeters: 600)
        }
        let span = MKCoordinateSpan(latitudeDelta: max(0.004, (lats.max()! - lats.min()!) * 1.8),
                                    longitudeDelta: max(0.004, (lons.max()! - lons.min()!) * 1.8))
        return MKCoordinateRegion(center: center, span: span)
    }
}
