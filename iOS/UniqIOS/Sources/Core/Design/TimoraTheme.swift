import SwiftUI

/// Единая дизайн-система Timora: цвета, типографика, отступы, радиусы и тени.
/// Все экраны строятся только из этих токенов — новые «магические» константы не добавляем.
enum Timora {

    // MARK: - Цвета

    enum Color {
        /// Цвет, который сам подстраивается под светлую и тёмную тему устройства.
        /// Раньше палитра была только светлой, а приложение принудительно жило в
        /// светлом режиме — теперь оно следует настройке телефона.
        private static func adaptive(light: UInt32, dark: UInt32) -> SwiftUI.Color {
            SwiftUI.Color(UIColor { traits in
                UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
            })
        }

        /// Фон приложения: почти белый днём, почти чёрный ночью.
        static let background = adaptive(light: 0xF6F6F7, dark: 0x101012)
        /// Фон экранов онбординга/авторизации — на тон отличается от основного.
        static let elevatedBackground = adaptive(light: 0xFBFBFB, dark: 0x141418)
        /// Карточки.
        static let surface = adaptive(light: 0xFFFFFF, dark: 0x17171A)
        /// Нейтральная подложка (иконки, чипы).
        static let surfaceMuted = adaptive(light: 0xF2F2F3, dark: 0x212127)
        /// Основная типографика. В тёмной теме это светлый цвет — поэтому все
        /// акцентные плашки на нём должны использовать onInk, а не белый напрямую.
        static let ink = adaptive(light: 0x141414, dark: 0xF2F2F4)
        /// Вторичный текст.
        static let inkSecondary = adaptive(light: 0x808080, dark: 0x9A9AA2)
        /// Третичный текст и подписи.
        static let inkTertiary = adaptive(light: 0xA0A0A4, dark: 0x6E6E78)
        /// Тонкая обводка карточек.
        static let border = adaptive(light: 0xE2E2E4, dark: 0x2B2B32)
        /// Контрастный текст на акцентных карточках (инверсия ink).
        static let onInk = adaptive(light: 0xFFFFFF, dark: 0x101012)
        /// Включённый переключатель. Ночью не ink: на светлой дорожке белый кружок не виден.
        static let toggleOn = adaptive(light: 0x141414, dark: 0x4FB088)

        // Семантика — приглушённая, чтобы не спорить с минимализмом.
        // В тёмной теме те же цвета осветлены, иначе они тонут в фоне.
        static let positive = adaptive(light: 0x2E7D5B, dark: 0x4FB088)
        static let warning = adaptive(light: 0xB07B26, dark: 0xD9A441)
        static let critical = adaptive(light: 0xB3261E, dark: 0xE5645C)

        /// Цвета типов занятий (маркер слева у пары). Приглушённые, чтобы расписание не пестрело.
        static let lessonLecture = adaptive(light: 0x3B6EDC, dark: 0x6F9AF0)
        static let lessonPractice = adaptive(light: 0x2E7D5B, dark: 0x4FB088)
        static let lessonLab = adaptive(light: 0x7A56D1, dark: 0xA68CF2)
        static let lessonExam = adaptive(light: 0xB3261E, dark: 0xE5645C)
        static let lessonOther = adaptive(light: 0xA0A0A4, dark: 0x6E6E78)
        /// «Окно» между парами: тёплая подложка, заметная, но тихая.
        static let windowTint = adaptive(light: 0xB07B26, dark: 0xD9A441)
        /// Уровень среднего балла: красный — плохо, жёлтый — средне, зелёный — хорошо.
        static let levelLow = adaptive(light: 0xC62F25, dark: 0xF0665D)
        static let levelMiddle = adaptive(light: 0xC99A12, dark: 0xEDB92C)
        static let levelHigh = adaptive(light: 0x2E7D5B, dark: 0x4FB088)
        /// Те же цвета на «геройской» карточке: она тёмная днём и светлая ночью (цвет ink переворачивается), поэтому ярче днём и насыщеннее ночью.
        static let onInkLow = adaptive(light: 0xFF6B60, dark: 0xC62F25)
        static let onInkMiddle = adaptive(light: 0xF4C430, dark: 0xC99A12)
        static let onInkHigh = adaptive(light: 0x5FC79A, dark: 0x2E7D5B)
        /// Зелёный на «геройской» карточке (см. выше).
        static let onInkPositive = adaptive(light: 0x5FC79A, dark: 0x2E7D5B)
    }

    // MARK: - Типографика

    enum Font {
        static let display = SwiftUI.Font.system(size: 28, weight: .bold)
        static let title = SwiftUI.Font.system(size: 22, weight: .bold)
        static let section = SwiftUI.Font.system(size: 19.5, weight: .bold)
        static let cardTitle = SwiftUI.Font.system(size: 17, weight: .bold)
        static let headline = SwiftUI.Font.system(size: 14.5, weight: .semibold)
        static let body = SwiftUI.Font.system(size: 13.5, weight: .regular)
        static let callout = SwiftUI.Font.system(size: 13, weight: .regular)
        static let calloutStrong = SwiftUI.Font.system(size: 13, weight: .semibold)
        static let caption = SwiftUI.Font.system(size: 11.5, weight: .regular)
        static let captionStrong = SwiftUI.Font.system(size: 11.5, weight: .semibold)
        /// Мелкий заголовок-«надпись» над числом: КАПСОМ, с трекингом.
        static let overline = SwiftUI.Font.system(size: 11.5, weight: .bold)
        static let metric = SwiftUI.Font.system(size: 34, weight: .bold)
        static let metricLarge = SwiftUI.Font.system(size: 40.5, weight: .bold)

        static func custom(_ size: CGFloat, _ weight: SwiftUI.Font.Weight = .regular) -> SwiftUI.Font {
            .system(size: size, weight: weight)
        }
    }

    // MARK: - Метрики

    enum Spacing {
        static let xs: CGFloat = 3.5
        static let s: CGFloat = 7.5
        static let m: CGFloat = 10.5
        static let l: CGFloat = 14
        static let xl: CGFloat = 18
        static let xxl: CGFloat = 21.5
        static let xxxl: CGFloat = 28.5
        /// Горизонтальные поля экрана.
        static let screen: CGFloat = 18
        /// Горизонтальные поля экранов авторизации (шире).
        static let screenWide: CGFloat = 21.5
    }

    enum Radius {
        static let small: CGFloat = 10.5
        static let medium: CGFloat = 16.5
        static let large: CGFloat = 19.5
        static let card: CGFloat = 21.5
        static let hero: CGFloat = 25
        static let control: CGFloat = 15
    }

    enum Shadow {
        /// На тёмном фоне мягкая тень не видна — делаем её заметно плотнее.
        private static func shadowColor(light: Double, dark: Double) -> SwiftUI.Color {
            SwiftUI.Color(UIColor { traits in
                UIColor.black.withAlphaComponent(traits.userInterfaceStyle == .dark ? dark : light)
            })
        }

        static let card = (color: shadowColor(light: 0.085, dark: 0.5), radius: CGFloat(14.5), y: CGFloat(9.5))
        static let subtle = (color: shadowColor(light: 0.05, dark: 0.35), radius: CGFloat(8.5), y: CGFloat(4))
    }

    /// Высота стандартных контролов (кнопки, поля ввода).
    enum Size {
        static let control: CGFloat = 52
        static let field: CGFloat = 52
        static let search: CGFloat = 48.5
        static let row: CGFloat = 57
        static let icon: CGFloat = 34
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}


extension UIColor {
    /// Тот же разбор HEX, что и у SwiftUI.Color — нужен для динамических цветов,
    /// которые умеет строить только UIKit.
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
