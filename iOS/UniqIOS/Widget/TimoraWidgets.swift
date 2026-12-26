import SwiftUI
import WidgetKit

/// Все виджеты Timora: расписание на сегодня, ближайшая пара и мои справки.
@main
struct SibutkiWidgetBundle: WidgetBundle {
    init() {
        TimoraZone.applyStored()     // дни виджета — в поясе вуза, как в приложении
        Tr.start()
    }

    var body: some Widget {
        ScheduleWidget()
        NextLessonWidget()
        CertificatesWidget()
    }
}

enum TimoraWidgetSize {
    static func includingExtraLarge(_ families: [WidgetFamily]) -> [WidgetFamily] {
        let supported = families + [.systemExtraLarge]
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) { return supported + [.systemExtraLargePortrait] }
        #endif
        return supported
    }

    static func isPortrait(_ family: WidgetFamily) -> Bool {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) { return family == .systemExtraLargePortrait }
        #endif
        return false
    }
}
