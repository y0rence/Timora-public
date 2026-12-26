import Foundation
import Network

/// Смена сети: Wi-Fi ↔ сотовая, включили или выключили VPN.
///
/// После неё прежние соединения с сервером молча мертвы: запрос по такому соединению ждал таймаута 8 с,
/// потом ещё столько же на запасном сервере — главная «долго подгружалась» при каждом включении VPN.
/// Теперь при смене сети забываем прежние сбои и замеры серверов, закрываем старые соединения (новые запросы
/// откроют свежие), заново выбираем быстрый сервер и просим экраны обновить данные (`changed`).
enum NetworkWatcher {
    /// Сеть сменилась и снова доступна. Экраны обновляют данные, сессии закрывают старые соединения.
    static let changed = Notification.Name("timora.network.changed")

    private static let monitor = NWPathMonitor()
    private static let queue = DispatchQueue(label: "ru.timora.network-watcher")
    /// Меняются только на `queue`.
    nonisolated(unsafe) private static var lastSignature: String?
    nonisolated(unsafe) private static var pending: DispatchWorkItem?
    nonisolated(unsafe) private static var started = false

    private static let stateLock = NSLock()
    nonisolated(unsafe) private static var online = true
    nonisolated(unsafe) private static var vpn = false
    nonisolated(unsafe) private static var unmetered = false

    /// Есть ли сейчас сеть вообще (по NWPathMonitor). До первого ответа монитора считаем, что есть.
    static var isOnline: Bool { stateLock.withLock { online } }

    /// Трафик идёт через VPN: путь использует туннель (utun/ipsec — тип `.other`) или в системных настройках
    /// прокси есть туннельный интерфейс. Нужен, чтобы сказать «VPN не пускает к Timora», а не «нет сети».
    static var usesVPN: Bool { stateLock.withLock { vpn } }
    static var isUnmetered: Bool { stateLock.withLock { unmetered } }

    private static func remember(_ path: NWPath) {
        let tunnel = path.usesInterfaceType(.other) || systemProxyHasTunnel()
        stateLock.withLock {
            online = path.status == .satisfied
            vpn = tunnel
            unmetered = online && !path.isExpensive && !path.isConstrained &&
                (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
        }
    }

    /// Классический признак VPN на iOS: в `__SCOPED__` системных настроек прокси есть tun/tap/ppp/ipsec/utun.
    private static func systemProxyHasTunnel() -> Bool {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any],
              let scoped = settings["__SCOPED__"] as? [String: Any] else { return false }
        return scoped.keys.contains { key in
            ["tap", "tun", "ppp", "ipsec", "utun"].contains { key.lowercased().hasPrefix($0) }
        }
    }

    /// Запуск при старте приложения; повторный вызов ничего не делает.
    static func start() {
        queue.async {
            guard !started else { return }
            started = true
            monitor.pathUpdateHandler = { path in handle(path) }
            monitor.start(queue: queue)
        }
    }

    /// Какая сеть сейчас: доступность и набор интерфейсов (VPN добавляет свой utun).
    private static func signature(_ path: NWPath) -> String {
        let interfaces = path.availableInterfaces.map { "\($0.type):\($0.name)" }.sorted().joined(separator: ",")
        return "\(path.status)|\(interfaces)|\(path.isExpensive)|\(path.isConstrained)|\(usesVPN)"
    }

    /// Ключ сети для памяти «в этой сети быстрее такой сервер».
    private static func networkKey(_ path: NWPath) -> String {
        NetworkKey.make(wifi: path.usesInterfaceType(.wifi), cellular: path.usesInterfaceType(.cellular),
                        wired: path.usesInterfaceType(.wiredEthernet), vpn: usesVPN)
    }

    private static func handle(_ path: NWPath) {
        remember(path)
        let current = signature(path)
        defer { lastSignature = current }
        // Первый ответ монитора приходит сразу при старте — это не смена сети, но сеть уже известна.
        guard let previous = lastSignature else {
            if path.status == .satisfied { TimoraEndpoints.networkStarted(key: networkKey(path)) }
            return
        }
        guard previous != current else { return }
        pending?.cancel()
        guard path.status == .satisfied else { return }
        // Сервер, который в такой сети был быстрее, берём сразу — не ждём ни паузы, ни замера.
        TimoraEndpoints.networkChanged(key: networkKey(path))
        // VPN при включении шлёт несколько обновлений подряд — реагируем на последнее.
        let generation = TimoraEndpoints.requestGeneration
        let work = DispatchWorkItem { Task { await networkChanged(generation: generation) } }
        pending = work
        queue.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    private static func networkChanged(generation: UUID) async {
        guard generation == TimoraEndpoints.requestGeneration, isOnline else { return }
        await URLSession.shared.flush()
        guard generation == TimoraEndpoints.requestGeneration, isOnline else { return }
        await MainActor.run { NotificationCenter.default.post(name: changed, object: nil) }
        await TimoraEndpoints.ensureReachable()
    }

    /// Закрывать старые соединения сессии при смене сети.
    static func flushOnChange(_ session: URLSession) {
        NotificationCenter.default.addObserver(forName: changed, object: nil, queue: nil) { [weak session] _ in
            session?.flush {}
        }
    }
}
