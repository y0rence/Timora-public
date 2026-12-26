import Foundation

/// Соцсеть, к которой привязывается аккаунт. Отличаются только адреса и подписи.
enum SocialNetwork: String, CaseIterable, Identifiable {
    case telegram
    case vk

    var id: String { rawValue }

    var title: String {
        switch self {
        case .telegram: return "Telegram"
        case .vk: return "ВКонтакте"
        }
    }

    var systemImage: String {
        switch self {
        case .telegram: return "paperplane"
        case .vk: return "person.2.wave.2"
        }
    }

    /// Куда нужно подписаться, чтобы привязка активировалась.
    var subscriptionTarget: String {
        switch self {
        case .telegram: return "канал Timora"
        case .vk: return "сообщество Timora"
        }
    }

    var botTitle: String {
        switch self {
        case .telegram: return "Открыть бота"
        case .vk: return "Написать сообществу"
        }
    }

    fileprivate var apiPrefix: String {
        switch self {
        case .telegram: return "api/telegram"
        case .vk: return "api/vk"
        }
    }

    fileprivate var fallbackURL: URL {
        switch self {
        case .telegram: return URL(string: "https://t.me/TimoraTable")!
        case .vk: return URL(string: "https://vk.com")!
        }
    }
}

/// Состояние привязки соцсети.
enum SocialLinkState: Equatable {
    /// Привязки нет.
    case notLinked
    /// Код выдан — ждём, пока студент откроет бота.
    case awaitingConfirmation(code: String, deepLink: URL?)
    /// Бот узнал студента, но подписки на канал нет — без неё привязка не активируется.
    case awaitingSubscription(username: String)
    /// Аккаунт связан и подписка активна.
    case linked(username: String)
    /// Привязка не настроена на бэкенде.
    case unavailable(String)

    var isLinked: Bool {
        if case .linked = self { return true }
        return false
    }

    var title: String {
        switch self {
        case .notLinked: return "Не подключён"
        case .awaitingConfirmation: return "Ждёт подтверждения"
        case .awaitingSubscription: return "Нужна подписка"
        case .linked(let username): return username.isEmpty ? "Подключён" : "@\(username)"
        case .unavailable: return "Недоступно"
        }
    }
}

typealias TelegramLinkState = SocialLinkState

enum TelegramLinkError: LocalizedError {
    /// Бэкенд не сконфигурирован (нет токена бота).
    case notConfigured
    case server(Int)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Привязка Telegram ещё не включена на сервере."
        case .server(let code):
            return "Сервис привязки недоступен (код \(code))."
        case .badResponse:
            return "Сервер вернул неизвестный ответ."
        }
    }
}

/// Абстракция привязки Telegram-аккаунта к устройству.
protocol TelegramLinkService: AnyObject {
    var network: SocialNetwork { get }
    /// Публичная ссылка на канал/сообщество, подписка на который обязательна.
    var channelURL: URL { get }
    func currentState() async -> TelegramLinkState
    /// Запрашивает у бэкенда одноразовый код и deep link на бота.
    func startLinking() async throws -> TelegramLinkState
    func unlink() async throws
}

/// Реализация поверх нашего бэкенда.
///
/// Флоу: приложение получает одноразовый код → студент открывает бота по deep link →
/// бот связывает аккаунт и проверяет подписку на канал Timora через `getChatMember` →
/// приложение опрашивает статус и показывает «Подключён» только после подписки.
///
/// Токен бота живёт исключительно на сервере (`TELEGRAM_BOT_TOKEN`), в клиенте его нет.
final class BackendTelegramLinkService: TelegramLinkService {
    let network: SocialNetwork
    private let session: URLSession
    private var lastCode: String?
    private var lastDeepLink: URL?
    private var lastChannelURL: URL?

    init(network: SocialNetwork = .telegram, session: URLSession = .shared) {
        self.network = network
        self.session = session
    }

    var channelURL: URL {
        lastChannelURL ?? network.fallbackURL
    }

    func currentState() async -> TelegramLinkState {
        guard await SessionToken.ensure(using: session) != nil else { return .unavailable("Не удалось открыть сессию") }
        do {
            let response: StatusResponse = try await get(
                path: "\(network.apiPrefix)/status",
                query: [URLQueryItem(name: "device_id", value: TimoraDeviceID.current)]
            )
            return state(from: response)
        } catch {
            return .unavailable("Не удалось получить статус привязки")
        }
    }

    func startLinking() async throws -> TelegramLinkState {
        guard await SessionToken.ensure(using: session) != nil else { throw TelegramLinkError.server(503) }
        let response: LinkResponse = try await post(
            path: "\(network.apiPrefix)/link",
            body: ["device_id": TimoraDeviceID.current]
        )
        lastCode = response.code
        lastDeepLink = response.deepLink.flatMap(URL.init(string:)) ?? response.miniAppUrl.flatMap(URL.init(string:))
        lastChannelURL = (response.channelUrl ?? response.groupUrl).flatMap(URL.init(string:)) ?? lastChannelURL
        return .awaitingConfirmation(code: response.code, deepLink: lastDeepLink)
    }

    func unlink() async throws {
        guard await SessionToken.ensure(using: session) != nil else { throw TelegramLinkError.server(503) }
        let _: OkResponse = try await post(
            path: "\(network.apiPrefix)/unlink",
            body: ["device_id": TimoraDeviceID.current]
        )
        lastCode = nil
        lastDeepLink = nil
    }

    // MARK: - Разбор ответа

    private func state(from response: StatusResponse) -> TelegramLinkState {
        if let url = response.channelUrl.flatMap(URL.init(string:)) ?? response.groupUrl.flatMap(URL.init(string:)) {
            lastChannelURL = url
        }
        let displayName = response.username ?? response.name ?? ""
        switch response.state {
        case "linked":
            return .linked(username: displayName)
        case "awaitingSubscription":
            return .awaitingSubscription(username: displayName)
        case "pending":
            if let code = lastCode {
                return .awaitingConfirmation(code: code, deepLink: lastDeepLink)
            }
            return .notLinked
        case "unverifiable":
            // Бот не может читать участников канала — обычно он не админ в @TimoraTable.
            return .unavailable(response.detail ?? "Не удалось проверить подписку на канал")
        case "unavailable":
            return .unavailable("Привязка \(network.title) ещё не включена на сервере")
        default:
            return .notLinked
        }
    }

    // MARK: - HTTP

    private func get<Response: Decodable>(path: String, query: [URLQueryItem]) async throws -> Response {
        await TimoraEndpoints.ensureReachable(using: session)
        var request = URLRequest(
            url: AppConfig.nativeAPIBase.appending(path: path).appending(queryItems: query)
        )
        request.timeoutInterval = 15
        authorize(&request)
        return try await send(request)
    }

    private func post<Response: Decodable>(path: String, body: [String: String]) async throws -> Response {
        // Перед привязкой — живой ли сервер (без VPN соединение с Нидерландами бывает отброшено по пути).
        await TimoraEndpoints.ensureReachable(using: session)
        var request = URLRequest(url: AppConfig.nativeAPIBase.appending(path: path))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        authorize(&request)
        return try await send(request)
    }

    private func authorize(_ request: inout URLRequest) {
        request.authorizeTimora()
    }

    private func send<Response: Decodable>(_ request: URLRequest) async throws -> Response {
        let (data, response) = try await session.timoraData(for: request)
        guard let http = response as? HTTPURLResponse else { throw TelegramLinkError.badResponse }
        if http.statusCode == 503 { throw TelegramLinkError.notConfigured }
        guard 200..<300 ~= http.statusCode else { throw TelegramLinkError.server(http.statusCode) }
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw TelegramLinkError.badResponse
        }
    }

    private struct LinkResponse: Decodable {
        let code: String
        let deepLink: String?
        let botUsername: String?
        let channelUrl: String?
        let groupUrl: String?
        let miniAppUrl: String?
    }

    private struct StatusResponse: Decodable {
        let state: String
        let linked: Bool
        let subscribed: Bool
        let username: String?
        /// ВКонтакте отдаёт имя вместо username.
        let name: String?
        let channelUrl: String?
        let groupUrl: String?
        /// Пояснение для состояний, которые сервер не может подтвердить.
        let detail: String?
    }

    private struct OkResponse: Decodable {
        let ok: Bool
    }
}

/// Случайный идентификатор текущего сеанса устройства. После выхода создаётся заново.
///
/// По нему сервер узнаёт профиль устройства, поэтому номер должен переживать всё, что приложение
/// не контролирует. iOS запускает приложение в фоне на заблокированном телефоне (обновление виджета):
/// запись с уровнем «только разблокированный» в этот момент не открывается, и старый код принимал
/// это за «записи нет» — заводил новый номер, а с ним сервер заводил пустой профиль. Человек
/// открывал приложение уже без аккаунта.
enum TimoraDeviceID {
    static let keychainAccount = "timora.device.id.v1"
    private static let lock = NSLock()
    private static var cached: String?
    /// Номер для запросов до первой разблокировки после включения: в Keychain его не пишем и не запоминаем.
    private static var standby: String?
    /// Запись ранних сборок лежала с уровнем «только разблокированный»; для этого запуска уровень уже поднят.
    private static var relaxed = false

    static var current: String { lock.withLock { currentLocked() } }

    private static func currentLocked() -> String {
        if let cached { return cached }
        switch Keychain.reading(account: keychainAccount) {
        case .value(let data):
            if let value = String(data: data, encoding: .utf8), !value.isEmpty {
                cached = value
                relaxProtection(value)
                return value
            }
        case .locked:
            // Запись есть, но телефон ждёт первой разблокировки. Новый номер не заводим: запросы до
            // разблокировки уходят с одноразовым, а сессию без токена сервер не начинает.
            if standby == nil { standby = UUID().uuidString }
            return standby ?? ""
        case .missing:
            break
        }
        return rotateLocked()
    }

    @discardableResult
    static func rotate(ifCurrent expected: String? = nil) -> String {
        lock.withLock {
            if let expected, currentLocked() != expected { return currentLocked() }
            return rotateLocked()
        }
    }

    #if DEBUG
    /// Тестам: забыть номер, записанный в памяти, и прочитать его заново.
    static func reread() {
        lock.withLock {
            cached = nil
            standby = nil
            relaxed = false
        }
    }
    #endif

    /// Номер устройства — не секрет: он в теле каждого запроса. Фоновому обновлению виджета он нужен и на
    /// заблокированном телефоне, поэтому один раз за запуск просим уровень «после первой разблокировки».
    /// Запись при этом читается на разблокированном телефоне — поднять уровень можно только там.
    private static func relaxProtection(_ value: String) {
        guard !relaxed else { return }
        relaxed = Keychain.save(Data(value.utf8), account: keychainAccount, access: .afterFirstUnlock)
    }

    private static func rotateLocked() -> String {
        let value = UUID().uuidString
        cached = value
        standby = nil
        relaxed = true
        _ = Keychain.save(Data(value.utf8), account: keychainAccount, access: .afterFirstUnlock)
        return value
    }
}
