import Foundation
import SwiftUI

/// Навигация по ссылкам `timora://…`.
///
/// Нужна для возврата из Telegram-бота и мини-аппа («открыть расписание», «открыть карту»),
/// а также для быстрых переходов из виджета и уведомлений.
@MainActor
final class TimoraRouter: ObservableObject {
    @Published var tab: TimoraTab = .home
    /// Карта открывается поверх текущей вкладки.
    @Published var showsMap = false
    /// «Мои справки» — поверх вкладок, по нажатию на виджет справок.
    @Published var showsCertificates = false
    /// «Войти через Timora»: стороннее приложение прислало код (timora://connect?code=ABCD-EFGH).
    @Published var connectRequest: ConnectRequest?
    #if DEBUG
    /// Экран для съёмки App Store: «code» или «grades» (timora://debug/…). В релизе не существует.
    @Published var debugScreen: String?
    #endif
    /// Ссылка, пришедшая до того, как основной экран смонтирован (холодный старт).
    private var pending: URL?
    /// Вкладки уже на экране: ссылку из виджета можно применить сразу, а не ждать следующего запуска.
    private var isReady = false

    /// Запоминает ссылку до готовности интерфейса и применяет её из `MainTabView`.
    func schedule(_ url: URL) {
        guard url.scheme?.lowercased() == "timora" else { return }
        if isReady { handle(url) } else { pending = url }
    }

    /// Применяет отложенную ссылку — вызывается, когда вкладки уже на экране.
    func applyPending() {
        isReady = true
        guard let url = pending else { return }
        pending = nil
        handle(url)
    }

    /// Разбирает ссылку вида `timora://map`, `timora://tab/schedule`, `timora://profile`.
    func handle(_ url: URL) {
        guard url.scheme?.lowercased() == "timora" else { return }
        let parts = ([url.host] + url.pathComponents)
            .compactMap { $0 }
            .filter { $0 != "/" && !$0.isEmpty }
            .map { $0.lowercased() }
        guard let first = parts.first else { return }

        switch first {
        case "map":
            tab = .profile
            showsMap = true
        case "faq":
            tab = .profile
        case "certificates":
            tab = .profile
            showsMap = false
            showsCertificates = true
        case "debug":
            #if DEBUG
            // Вся оставшаяся часть: у отладочного экрана могут быть свои параметры (eios/course/101).
            debugScreen = parts.dropFirst().joined(separator: "/")
            #endif
        case "oauth":
            break   // возврат со страницы Google/Яндекса — его забирает окно входа
        case "connect":
            let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "code" }?.value ?? ""
            if let request = ConnectRequest(code: code) { connectRequest = request }
        case "tab":
            if let name = parts.dropFirst().first, let target = TimoraTab(name: name) {
                tab = target
                showsMap = false
            }
        default:
            if let target = TimoraTab(name: first) {
                tab = target
                showsMap = false
            }
        }
    }
}

extension TimoraTab {
    init?(name: String) {
        switch name {
        // Раздела Timora AI в приложении больше нет — старые ссылки ведут на главную.
        // Mind — отдельная вкладка: открывается ссылкой, только если включена в настройках (см. MainTabView).
        case "home", "main", "ai", "assistant": self = .home
        case "schedule": self = .schedule
        case "study", "grades": self = .study
        case "mind": self = .mind
        case "profile": self = .profile
        default: return nil
        }
    }
}

/// Код «Войти через Timora» из ссылки стороннего приложения: 8 знаков, «ABCD-EFGH».
struct ConnectRequest: Identifiable, Equatable {
    let code: String
    var id: String { code }

    init?(code raw: String) {
        let letters = raw.uppercased().filter { $0.isLetter || $0.isNumber }
        guard letters.count == 8, letters.allSatisfy({ $0.isASCII }) else { return nil }
        code = "\(letters.prefix(4))-\(letters.suffix(4))"
    }
}
