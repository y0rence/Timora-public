import SwiftUI
import UIKit

/// Как назвать устройство в текстах: на iPad не «телефон». «iPad» не склоняется.
enum TimoraDevice {
    static let isPad = UIDevice.current.userInterfaceIdiom == .pad
    /// «этого телефона» / «этого iPad»
    static var genitive: String { isPad ? "iPad" : "телефона" }
    /// «на телефоне» / «на iPad»
    static var prepositional: String { isPad ? "iPad" : "телефоне" }
    /// «вместе с телефоном» / «вместе с iPad»
    static var instrumental: String { isPad ? "iPad" : "телефоном" }
}

/// iPad: ширина колонок и пороги раскладки. На iPhone (compact) всё ведёт себя как раньше.
enum TimoraLayout {
    /// Колонка контента на iPad. Шире — строки читаются хуже, а карточки выглядят пустыми.
    enum Column {
        /// Вход, согласие, выбор вуза и группы — короткие формы.
        case form
        /// Профиль, настройки, оценки, справки — списки и карточки.
        case readable
        /// Главная, расписание, учёба — две колонки и неделя целиком.
        case wide

        var maxWidth: CGFloat {
            switch self {
            case .form: return 540
            case .readable: return 760
            case .wide: return 1240
            }
        }
    }

    /// Поля по бокам на iPad: шире, чем на телефоне, — экран больше.
    static let regularMargin: CGFloat = 28
    /// Нижняя панель вкладок на iPad — капсула по центру, а не полоса во всю ширину.
    static let tabBarMaxWidth: CGFloat = 560
    /// Две читаемые колонки помещаются на внутреннем экране iPhone Duo и на iPad.
    static let twoColumnsFrom: CGFloat = 590
    /// С этой ширины — в три (iPad в альбомной ориентации).
    static let threeColumnsFrom: CGFloat = 1100
    /// С этой ширины расписание может показать всю неделю столбцами.
    static let weekBoardFrom: CGFloat = 860

    /// Сколько колонок карточек помещается на экране: 1 на iPhone и в узком окне iPad.
    static func columns(contentWidth: CGFloat?, _ column: Column = .wide) -> Int {
        guard let contentWidth else { return 1 }
        let width = usableWidth(contentWidth, column)
        if width >= threeColumnsFrom { return 3 }
        return width >= twoColumnsFrom ? 2 : 1
    }

    static func showsTwoColumns(_ width: CGFloat) -> Bool { width >= twoColumnsFrom }

    /// Ширина колонки на iPad: область контента минус поля, но не шире самой колонки.
    static func usableWidth(_ contentWidth: CGFloat, _ column: Column) -> CGFloat {
        min(column.maxWidth, max(0, contentWidth - regularMargin * 2))
    }

    /// Две колонки на экране: только рядом с боковой панелью iPad и только если колонка достаточно широкая.
    static func isTwoColumn(contentWidth: CGFloat?, _ column: Column = .wide) -> Bool {
        guard let contentWidth else { return false }
        return showsTwoColumns(usableWidth(contentWidth, column))
    }
    static func fitsWeekBoard(_ width: CGFloat) -> Bool { width >= weekBoardFrom }
}

/// Поля экрана: на iPhone — прежние 18 pt по бокам, на iPad — колонка нужной ширины по центру.
private struct TimoraScreenPadding: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    let column: TimoraLayout.Column
    let margin: CGFloat

    func body(content: Content) -> some View {
        if sizeClass == .regular {
            content
                .padding(.horizontal, TimoraLayout.regularMargin)
                .frame(maxWidth: column.maxWidth + TimoraLayout.regularMargin * 2, alignment: .topLeading)
                .frame(maxWidth: .infinity, alignment: .top)
        } else {
            content.padding(.horizontal, margin)
        }
    }
}

extension View {
    /// Боковые поля экрана. На iPhone равно `.padding(.horizontal, margin)`; на iPad ограничивает ширину колонки.
    func timoraScreenPadding(_ column: TimoraLayout.Column = .readable,
                             margin: CGFloat = Timora.Spacing.screen) -> some View {
        modifier(TimoraScreenPadding(column: column, margin: margin))
    }
}

/// Ширина окна на iPad. По ней главная, учёба и расписание решают, ставить ли карточки в колонки и помещается ли
/// неделя столбцами. На iPhone и в узком окне iPad (Split View, Slide Over) не задаётся.
private struct TimoraContentWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var timoraContentWidth: CGFloat? {
        get { self[TimoraContentWidthKey.self] }
        set { self[TimoraContentWidthKey.self] = newValue }
    }
}
