import SwiftUI

/// Сервисы, через которые можно войти, — в том порядке, в каком кнопки стоят на экране входа.
enum BrandMark: String, CaseIterable, Identifiable {
    case vk, telegram, google, yandex, apple

    var id: String { rawValue }

    var title: String {
        switch self {
        case .vk: return "ВКонтакте"
        case .telegram: return "Telegram"
        case .google: return "Google"
        case .yandex: return "Яндекс ID"
        case .apple: return "Apple"
        }
    }
}

/// Круглый знак сервиса: фирменный круг и логотип.
///
/// Логотипы — официальные векторные знаки (SVG в Assets: VK, Telegram, Google «G», Яндекс «Я»),
/// Apple — системный символ. Цвета — по брендбукам для обеих тем: фирменные круги ВКонтакте, Telegram
/// и Яндекса одинаковы в светлой и тёмной теме, у Google светлая подложка превращается в тёмную (#131314)
/// с серой обводкой, у Apple чёрный круг становится белым.
struct BrandCircle: View {
    let mark: BrandMark
    var size: CGFloat = 52
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            switch mark {
            case .vk:
                Circle().fill(Color(hex: 0x0077FF))
                Image("BrandVKMark")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white)
                    .frame(width: size * 0.56)
            case .telegram:
                Image("BrandTelegram").resizable().scaledToFit()
            case .yandex:
                Image("BrandYandex").resizable().scaledToFit()
            case .google:
                Circle().fill(scheme == .dark ? Color(hex: 0x131314) : .white)
                Circle().strokeBorder(scheme == .dark ? Color(hex: 0x8E918F) : Color(hex: 0xDADCE0), lineWidth: 1)
                Image("BrandGoogle")
                    .resizable()
                    .scaledToFit()
                    .frame(width: size * 0.42)
            case .apple:
                Circle().fill(scheme == .dark ? Color.white : Color.black)
                Image(systemName: "apple.logo")
                    .font(.system(size: size * 0.42, weight: .medium))
                    .foregroundStyle(scheme == .dark ? Color.black : Color.white)
                    .offset(y: -size * 0.02)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Значок сервиса в строках настроек (вместо системного символа) — того же размера, что и `SettingsIcon`.
struct BrandRowIcon: View {
    let mark: BrandMark

    var body: some View {
        BrandCircle(mark: mark, size: Timora.Size.icon - 3)
            .frame(width: Timora.Size.icon, height: Timora.Size.icon)
    }
}
