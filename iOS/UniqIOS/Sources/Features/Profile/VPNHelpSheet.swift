import SwiftUI
import UIKit

/// «VPN не пускает к серверу Timora» — что делать.
///
/// Часть VPN-сервисов режет соединения с российскими сайтами и с серверами Timora (аудит 14.11.2026).
/// Решение на стороне человека — исключить Timora из VPN (раздельное туннелирование) или выключить VPN.
struct VPNHelpSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    static let domains = [
        "mytimora.ru", "ru.mytimora.ru", "vk.mytimora.ru",
        "timoraspace.dev", "ru.timoraspace.dev", "ios.timoraspace.dev", "edge.timoraspace.dev", "timoratable.duckdns.org",
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Timora.Spacing.l) {
                    Text("Интернет работает, но ваш VPN не пропускает соединения с сервером Timora. Так настроены многие VPN-сервисы: они не пускают к российским сайтам и серверам.")
                        .font(Timora.Font.body)
                        .foregroundStyle(Timora.Color.ink)

                    step(1, "Откройте приложение VPN и найдите раздел «Раздельное туннелирование», «Исключения», «Сайты не через VPN» или «Маршрутизация».")
                    step(2, "Добавьте туда адреса Timora из списка ниже — или само приложение Timora, если VPN умеет исключать приложения.")
                    step(3, "Вернитесь в Timora и нажмите «Обновить».")
                    Text("Если так сделать нельзя, выключите VPN на время, пока пользуетесь Timora.")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)

                    VStack(alignment: .leading, spacing: Timora.Spacing.xs) {
                        Text("Адреса Timora")
                            .font(Timora.Font.captionStrong)
                            .foregroundStyle(Timora.Color.inkSecondary)
                        Text(Self.domains.joined(separator: "\n"))
                            .font(.system(.footnote, design: .monospaced))
                            .foregroundStyle(Timora.Color.ink)
                            .textSelection(.enabled)
                    }
                    .padding(Timora.Spacing.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .timoraCard(radius: Timora.Radius.medium)

                    Button(copied ? "Скопировано" : "Скопировать адреса") {
                        UIPasteboard.general.string = Self.domains.joined(separator: "\n")
                        copied = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Timora.Color.ink)
                }
                .padding(Timora.Spacing.xl)
            }
            .navigationTitle("VPN и Timora")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Timora.Spacing.m) {
            Text("\(number)")
                .font(Timora.Font.captionStrong)
                .foregroundStyle(Timora.Color.inkSecondary)
            Text(text)
                .font(Timora.Font.body)
                .foregroundStyle(Timora.Color.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
