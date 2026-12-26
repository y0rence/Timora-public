import MapKit
import SwiftUI

/// Карточка места: адрес, часы работы, телефон и маршрут в Apple Картах.
struct PlaceDetailView: View {
    let place: CampusPlace

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.top, Timora.Spacing.s)

                if let coordinate = place.coordinate {
                    Map(initialPosition: .region(
                        MKCoordinateRegion(
                            center: coordinate,
                            span: MKCoordinateSpan(latitudeDelta: 0.006, longitudeDelta: 0.006)
                        )
                    )) {
                        Marker(place.name, systemImage: place.type.systemImage, coordinate: coordinate)
                            .tint(Timora.Color.ink)
                    }
                    .frame(height: 196.5)
                    .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.card, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Timora.Radius.card, style: .continuous)
                            .strokeBorder(Timora.Color.border, lineWidth: 1)
                    }
                    .padding(.top, Timora.Spacing.l)
                    .allowsHitTesting(false)
                }

                infoSection
                    .padding(.top, Timora.Spacing.l)

                if place.coordinate != nil {
                    TimoraPrimaryButton(title: "Построить маршрут", icon: "arrow.triangle.turn.up.right.diamond") {
                        openRoute()
                    }
                    .padding(.top, Timora.Spacing.l)
                }

                if place.isDemo {
                    TimoraOfflineNotice(
                        message: "Это демонстрационная точка — реальный адрес уточняйте в деканате"
                    )
                    .padding(.top, Timora.Spacing.l)
                }
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .timoraScreenBackground()
        .navigationTitle(place.type.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            HStack(spacing: Timora.Spacing.m) {
                Image(systemName: place.type.systemImage)
                    .font(.system(size: 18.5, weight: .medium))
                    .foregroundStyle(Timora.Color.ink)
                    .frame(width: 41, height: 41)
                    .background(Timora.Color.surfaceMuted)
                    .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(place.name)
                        .font(Timora.Font.cardTitle)
                        .foregroundStyle(Timora.Color.ink)
                    Text(place.type.title)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                }
                Spacer(minLength: 0)
                if place.isDemo {
                    TimoraBadge(text: "ДЕМО", style: .warning)
                }
            }
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.card, shadow: true)
    }

    private var infoSection: some View {
        VStack(spacing: Timora.Spacing.m) {
            InfoRow(icon: "mappin.and.ellipse", title: "Адрес", value: place.address)
            if let hours = place.workingHours, !hours.isEmpty {
                InfoRow(icon: "clock", title: "Часы работы", value: hours)
            }
            if let phone = place.phone, !phone.isEmpty {
                InfoRow(icon: "phone", title: "Телефон", value: phone)
            }
            if let note = place.note, !note.isEmpty {
                InfoRow(icon: "info.circle", title: "Дополнительно", value: note)
            }
        }
    }

    private func openRoute() {
        guard let coordinate = place.coordinate else { return }
        let item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        item.name = place.name
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
    }
}

private struct InfoRow: View {
    let icon: String
    let title: String
    let value: String

    var body: some View {
        HStack(alignment: .top, spacing: Timora.Spacing.m) {
            Image(systemName: icon)
                .font(.system(size: 13.5))
                .foregroundStyle(Timora.Color.inkSecondary)
                .frame(width: 19.5)
            VStack(alignment: .leading, spacing: 2.5) {
                Text(title)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                Text(value)
                    .font(Timora.Font.callout)
                    .foregroundStyle(Timora.Color.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
    }
}
