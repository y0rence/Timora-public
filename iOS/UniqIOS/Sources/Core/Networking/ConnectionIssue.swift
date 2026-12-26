import Foundation

/// Почему данные не загрузились — чтобы не писать «Нет сети», когда интернет есть.
///
/// Аудит 14.11.2026: часть VPN-сервисов молча отбрасывает соединения с серверами Timora (и с российскими
/// сайтами вообще). Запрос висел до таймаута, приложение писало «Нет сети», а человек искал проблему в телефоне.
/// Теперь причина различается: интернета нет / сеть есть, но включён VPN и сервер недоступен / сервер не отвечает /
/// сервер ответил ошибкой.
enum ConnectionIssue: Equatable {
    case noInternet
    case vpnBlocks
    case serverUnreachable
    case server(String)

    /// Разбор ошибки запроса с учётом текущей сети (NetworkWatcher).
    static func classify(_ error: Error, online: Bool = NetworkWatcher.isOnline,
                         vpn: Bool = NetworkWatcher.usesVPN) -> ConnectionIssue {
        if let status = error as? BackendStatusError {
            return .server(TimoraErrorText.describe(status))
        }
        guard let urlError = error as? URLError else {
            return online ? .server(TimoraErrorText.describe(error)) : .noInternet
        }
        switch urlError.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
            return .noInternet
        case .timedOut, .cannotConnectToHost, .networkConnectionLost, .cannotFindHost, .dnsLookupFailed,
             .secureConnectionFailed, .cannotLoadFromNetwork:
            if !online { return .noInternet }
            return vpn ? .vpnBlocks : .serverUnreachable
        default:
            return online ? .server(TimoraErrorText.describe(error)) : .noInternet
        }
    }

    /// Текст полоски. `cached` — показаны сохранённые данные; `what` — «расписание» или «данные».
    func notice(cached: Bool, what: String = "данные") -> String {
        let saved = what == "расписание" ? "показано сохранённое расписание" : "показаны сохранённые данные"
        switch self {
        case .noInternet:
            return cached ? "Нет сети — \(saved)" : "Нет соединения с интернетом"
        case .vpnBlocks:
            return cached ? "VPN не пускает к серверу Timora — \(saved)" : "VPN не пускает к серверу Timora"
        case .serverUnreachable:
            return cached ? "Сервер Timora не отвечает — \(saved)" : "Сервер Timora не отвечает. Попробуйте позже."
        case .server(let text):
            return cached ? "\(text) Сейчас \(saved)." : text
        }
    }

    var icon: String {
        switch self {
        case .noInternet: return "wifi.slash"
        case .vpnBlocks: return "lock.shield"
        case .serverUnreachable, .server: return "exclamationmark.icloud"
        }
    }
}
