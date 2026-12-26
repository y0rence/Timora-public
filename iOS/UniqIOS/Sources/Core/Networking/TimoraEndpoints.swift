import Foundation

/// Выбор сервера, к которому идут запросы.
///
/// Раньше адрес был один: если он не отвечал, приложение просто переставало работать.
/// Теперь их несколько — основной и резервный в Новосибирске. Логика простая и
/// предсказуемая:
///   • при запуске замеряем отклик всех адресов и выбираем самый быстрый живой;
///   • если запрос сорвался по сети — переключаемся на следующий и повторяем;
///   • выбор помним между запусками, чтобы не замерять каждый раз заново.
///
/// Список можно расширять с сервера (`/api/status` → `endpoints`), поэтому новый
/// сервер появляется у студентов без обновления приложения.
/// Какой сервер выбрал человек в настройках. По умолчанию — автоматически: приложение само замеряет отклик.
enum ServerPreference: String, CaseIterable, Identifiable {
    case automatic, novosibirsk, netherlands

    static let storageKey = "timora.server.preference"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return "Автоматически"
        case .novosibirsk: return "Новосибирск"
        case .netherlands: return "Нидерланды"
        }
    }

    var subtitle: String {
        switch self {
        case .automatic: return "По вашему IP: Россия — Новосибирск, другие страны — Нидерланды"
        case .novosibirsk: return "Ближе к студентам в Сибири"
        case .netherlands: return "Основной сервер Timora"
        }
    }

    var systemImage: String {
        switch self {
        case .automatic: return "wand.and.stars"
        case .novosibirsk: return "mappin.and.ellipse"
        case .netherlands: return "server.rack"
        }
    }

    static var current: ServerPreference {
        ServerPreference(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .automatic
    }
}

enum TimoraEndpoints {
    /// Сервер в Нидерландах (основной): mytimora.ru — DNS у российского регистратора отвечает из России быстрее
    /// DuckDNS; старый адрес — тот же сервер, остаётся запасным.
    static let netherlands: [URL] = [
        URL(string: "https://mytimora.ru")!,
        URL(string: "https://timoratable.duckdns.org")!,
        // Второй домен того же сервера (с 03.11.2026): если один из них недоступен из какой-то сети, ответит другой.
        URL(string: "https://timoraspace.dev")!,
        URL(string: "https://ios.timoraspace.dev")!,
    ]
    /// Новосибирск: пропускает API к основному серверу через уже открытое соединение (tools/nsk_api_proxy.sh).
    /// Пока он не отвечает на /health, автоматический выбор его не берёт, а ручной — тихо переходит на Нидерланды.
    static let novosibirsk = URL(string: "https://ru.mytimora.ru")!
    /// Тот же новосибирский узел на втором домене.
    static let novosibirskMirror = URL(string: "https://ru.timoraspace.dev")!
    static var novosibirskAll: [URL] { [novosibirsk, novosibirskMirror] }

    /// Обход для VPN, которые не пускают к основным IP Timora (аудит 14.11.2026): ретранслятор TLS без расшифровки —
    /// шифрование заканчивается на основном сервере, как и для прямых адресов. Без VPN он не быстрее, поэтому последний.
    static let edge = URL(string: "https://edge.timoraspace.dev")!

    /// Вшитый список — работает, даже если сервер со списком недоступен.
    static let builtIn: [URL] = netherlands + novosibirskAll + [edge]

    /// v2: после перехода на mytimora.ru прежний выбор (старый адрес) не наследуем —
    /// обновлённое приложение начинает с нового домена.
    private static let selectedKey = "timora.endpoint.selected.v2"
    private static let listKey = "timora.endpoint.list"
    /// Замок охраняет только значения в памяти. Внутри него НИКОГДА не пишем в UserDefaults: запись
    /// синхронно рассылает уведомление, на него подписан SwiftUI (@AppStorage), и тот ждёт главный поток.
    /// А главный поток, рисуя экран, читает `current` и ждёт этот замок, — взаимная блокировка. Именно так
    /// приложение и «замирало» при запуске: выбор быстрого сервера (фон) против карусели рекламы (главный
    /// поток), iOS убивала его как «stuck (deadlock)» — отчёты с телефона владельца 25–29.09.
    private static let lock = NSLock()
    private static var failures: [String: Date] = [:]
    /// Выбранный адрес и список с сервера — копии UserDefaults в памяти (nil — ещё не читали).
    private static var selectedCache: String??
    private static var remoteCache: [String]?
    /// Сколько адрес считается нерабочим после сбоя.
    private static let cooldown: TimeInterval = 30
    /// Последние замеры: адрес → секунды до ответа /health.
    private static var timings: [String: TimeInterval] = [:]
    /// Статистика настоящих запросов по адресам (см. EndpointHealth.swift); сбрасывается при смене сети.
    private static var stats: [String: EndpointStats] = [:]
    private static var networkKey = ""
    private static var lastDegradedPick = Date.distantPast
    enum EntryRegion: String, Decodable {
        case nsk, nl
        var endpoints: [URL] { self == .nsk ? novosibirskAll : netherlands }
    }
    private static var preferredRegion: EntryRegion?
    private static var measurementID = UUID()
    private static var networkGeneration = UUID()
    private static var preflight: (id: UUID, task: Task<Void, Never>)?

    private static let bestByNetworkKey = "timora.endpoint.byNetwork"
    private static var monitorTask: Task<Void, Never>?
    /// Когда адрес последний раз точно ответил (настоящий запрос или проверка перед входом).
    private static var confirmed: [String: Date] = [:]

    /// Все известные адреса: вшитые плюс присланные сервером.
    static var all: [URL] {
        // Сохранённый раньше список тоже пропускаем через проверку: в нём мог остаться адрес до неё.
        let remote = lock.withLock { remoteLocked() }.compactMap(acceptedRemote)
        var seen = Set<String>()
        return (builtIn + remote).filter { seen.insert($0.absoluteString).inserted }
    }

    private static func remoteLocked() -> [String] {
        if let remoteCache { return remoteCache }
        let saved = UserDefaults.standard.stringArray(forKey: listKey) ?? []   // чтение уведомлений не шлёт
        remoteCache = saved
        return saved
    }

    /// Текущий адрес. Ручной выбор в настройках главнее: Новосибирск — пока он отвечает, иначе Нидерланды;
    /// Нидерланды — последний живой из их адресов. Автоматически — выбранный по замерам, если его нет в списке — первый.
    static var current: URL {
        switch ServerPreference.current {
        case .automatic: return automaticCurrent
        case .netherlands: return preferredNetherlands ?? verifiedEdge ?? netherlands[0]
        case .novosibirsk: return novosibirskAll.first(where: isUsable) ?? preferredNetherlands ?? verifiedEdge ?? novosibirsk
        }
    }

    private static var verifiedEdge: URL? {
        isUsable(edge) && lock.withLock { confirmed[edge.absoluteString] != nil } ? edge : nil
    }

    private static var preferredNetherlands: URL? {
        let auto = automaticCurrent
        return netherlands.contains(auto) && isUsable(auto) ? auto : netherlands.first(where: isUsable)
    }

    static func acceptsRequest(to url: URL) -> Bool {
        if let override = AppConfig.apiOverride { return url.baseEndpoint == override.baseEndpoint }
        return all.contains(url.baseEndpoint)
    }

    static var requestGeneration: UUID { lock.withLock { networkGeneration } }

    /// После ошибки адрес ненадолго пропускаем, затем разрешаем проверить его снова.
    static func isUsable(_ url: URL) -> Bool {
        let key = url.absoluteString
        return lock.withLock {
            if let failedAt = failures[key], Date().timeIntervalSince(failedAt) <= cooldown { return false }
            return true
        }
    }

    private static var automaticCurrent: URL {
        let saved = lock.withLock { () -> String? in
            if let selectedCache { return selectedCache }
            let value = UserDefaults.standard.string(forKey: selectedKey)
            selectedCache = .some(value)
            return value
        }
        let list = all
        if let region = lock.withLock({ preferredRegion }) {
            if let saved, let url = URL(string: saved), region.endpoints.contains(url), isUsable(url) { return url }
            if let available = region.endpoints.first(where: { isUsable($0) && recentlyConfirmed($0, within: 120) }) { return available }
        }
        if let saved, let url = URL(string: saved), list.contains(url), isUsable(url) {
            return url
        }
        return list.first(where: isUsable) ?? list.first ?? builtIn[0]
    }

    static func select(_ url: URL, generation: UUID? = nil) {
        let value = url.absoluteString
        let changed = lock.withLock { () -> Bool in
            guard generation == nil || generation == networkGeneration,
                  selectedCache != .some(value) else { return false }
            selectedCache = .some(value)
            return true
        }
        // Сохраняем уже без замка (см. комментарий к `lock`) и только если выбор изменился.
        if changed { UserDefaults.standard.set(value, forKey: selectedKey) }
    }

    /// Запоминает список, присланный сервером, — так новый сервер подхватывается сам.
    static func remember(list: [String]) {
        var seen = Set<String>()
        let cleaned = list.compactMap(acceptedRemote).map(\.absoluteString).filter { seen.insert($0).inserted }
        guard !cleaned.isEmpty else { return }
        let changed = lock.withLock { () -> Bool in
            guard remoteLocked() != cleaned else { return false }
            remoteCache = cleaned
            return true
        }
        if changed { UserDefaults.standard.set(cleaned, forKey: listKey) }
    }

    /// Адрес из списка сервера годится, только если это корень сайта по https: без пути, параметров, якоря
    /// и логина в адресе. Иначе подменённый ответ мог бы увести запросы (вместе с токеном) на http или чужой путь.
    /// Так же проверяет Android (Network.cleanEndpoints).
    static func acceptedRemote(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard let parts = URLComponents(string: text), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.path.isEmpty,
              parts.query == nil, parts.fragment == nil, parts.user == nil, parts.password == nil else { return nil }
        return parts.url
    }

    /// Для тестов: забыть копии в памяти.
    static func resetCache() {
        forgetMeasurements()
        lock.withLock {
            selectedCache = nil
            remoteCache = nil
            networkKey = ""
        }
    }

    /// Сеть сменилась (VPN, Wi-Fi ↔ сотовая): прежние сбои и замеры относятся к старой сети — забываем их.
    static func forgetMeasurements() {
        lock.withLock {
            networkGeneration = UUID()
            preflight?.task.cancel()
            preflight = nil
            failures = [:]
            preferredRegion = nil
            measurementID = UUID()
            timings = [:]
            stats = [:]
            confirmed = [:]
        }
    }

    // MARK: Устойчивость: настоящие запросы, память по сетям, фоновая проверка

    /// Итог настоящего запроса к серверу: время ответа или сбой (нет связи, 502–504). Дальше по этим данным
    /// подбирается задержка дублирования, а просевший текущий адрес запускает переизмерение.
    static func record(_ endpoint: URL, seconds: TimeInterval?, generation: UUID) {
        let key = endpoint.baseEndpoint.absoluteString
        let shouldRepick = lock.withLock { () -> Bool in
            guard generation == networkGeneration else { return false }
            var item = stats[key] ?? EndpointStats()
            if let seconds { item.recordSuccess(seconds); confirmed[key] = Date(); failures[key] = nil }
            else { item.recordFailure(); confirmed[key] = nil }
            stats[key] = item
            guard item.isDegraded, Date().timeIntervalSince(lastDegradedPick) > 10 else { return false }
            lastDegradedPick = Date()
            return true
        }
        guard shouldRepick, ServerPreference.current == .automatic, endpoint.baseEndpoint == current.baseEndpoint else { return }
        Task.detached(priority: .utility) { await pickFastest(eager: true) }
    }

    /// Через сколько секунд дублировать чтение на запасной сервер: по типичному ответу этого адреса.
    static func hedgeDelay(for endpoint: URL) -> TimeInterval {
        let delay = lock.withLock { stats[endpoint.baseEndpoint.absoluteString]?.hedgeDelay ?? 1.0 }
        return NetworkWatcher.usesVPN ? min(delay, 0.35) : delay
    }

    /// Приложение запустилось в сети с таким ключом: если для неё уже знаем лучший сервер — берём его сразу,
    /// не дожидаясь замера.
    static func networkStarted(key: String) {
        lock.withLock { networkKey = key }
        applyRemembered(for: key)
    }

    /// Сеть сменилась: статистика прежней сети не нужна, а лучший сервер новой — часто уже известен (был в ней раньше).
    static func networkChanged(key: String) {
        forgetMeasurements()
        lock.withLock { networkKey = key }
        applyRemembered(for: key)
    }

    private static func applyRemembered(for key: String) {
        guard AppConfig.apiOverride == nil, ServerPreference.current == .automatic else { return }
        let saved = (UserDefaults.standard.dictionary(forKey: bestByNetworkKey) as? [String: String])?[key]
        guard let saved, let url = URL(string: saved), all.contains(url), isUsable(url) else { return }
        select(url)
    }

    /// Запоминает лучший сервер для текущей сети (после замера). Запись в UserDefaults — вне замка.
    private static func rememberBestForNetwork() {
        let (key, active) = (lock.withLock { networkKey }, automaticCurrent)
        guard !key.isEmpty else { return }
        var saved = (UserDefaults.standard.dictionary(forKey: bestByNetworkKey) as? [String: String]) ?? [:]
        guard saved[key] != active.absoluteString else { return }
        saved[key] = active.absoluteString
        UserDefaults.standard.set(saved, forKey: bestByNetworkKey)
    }

    /// Пока приложение открыто, раз в полторы минуты переизмеряем серверы: если какой-то стал заметно быстрее
    /// (или текущий начал сбоить), переключаемся до того, как это заметит человек.
    static func startMonitoring() {
        guard lock.withLock({ () -> Bool in
            guard monitorTask == nil else { return false }
            monitorTask = Task.detached(priority: .utility) {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(90))
                    guard !Task.isCancelled else { return }
                    if NetworkWatcher.isOnline && !recentlyConfirmed(current, within: 60) { await pickFastest() }
                }
            }
            return true
        }) else { return }
    }

    static func stopMonitoring() {
        lock.withLock {
            monitorTask?.cancel()
            monitorTask = nil
        }
    }

    /// Куда продублировать запрос на чтение, если текущий сервер молчит (`URLSession.timoraData`).
    /// Учитывает ручной выбор так же, как `failover`, но сбоем текущий сервер не помечает. nil — дублировать некуда.
    static func backups(for endpoint: URL) -> [URL] {
        guard AppConfig.apiOverride == nil else { return [] }
        let candidates = routingCandidates.filter(isUsable)
        let preference = ServerPreference.current
        let usable = preference == .automatic
            ? preflightOrder(candidates, after: endpoint)
            : candidates.filter { $0 != endpoint }
        let preferred = preference == .automatic ? lock.withLock { preferredRegion } : nil
        let regional = usable.filter { preferred?.endpoints.contains($0) == true }
        let ordered = regional + usable.filter { !regional.contains($0) }
        return vpnOrder(ordered, vpn: NetworkWatcher.usesVPN)
    }

    private static var routingCandidates: [URL] {
        switch ServerPreference.current {
        case .automatic: all
        case .netherlands: netherlands + [edge]
        case .novosibirsk: novosibirskAll + netherlands + [edge]
        }
    }

    static func vpnOrder(_ urls: [URL], vpn: Bool) -> [URL] {
        guard urls.contains(edge) else { return urls }
        let direct = urls.filter { $0 != edge }
        return vpn ? [edge] + direct : direct + [edge]
    }

    /// Следующий рабочий адрес после сбоя текущего. nil — запасных не осталось.
    static func failover(from broken: URL) -> URL? {
        lock.lock()
        failures[broken.absoluteString] = Date()
        lock.unlock()

        guard let next = backups(for: broken).first(where: { $0 != edge || verifiedEdge != nil }) else {
            return nil
        }
        select(next)
        return next
    }

    /// Подготавливаем маршрут в фоне. Первый вход при необходимости ждёт той же проверки.
    static func prepareForLaunch(using session: URLSession = .shared) async {
        Task.detached(priority: .utility) { await ensureReachable(using: session) }
    }

    /// Замеряет отклик всех адресов и выбирает самый быстрый живой.
    /// При смене сети быстрое переключение учитывает регион из ответа /health.
    static func pickFastest(using session: URLSession = .shared, eager: Bool = false) async {
        // Адрес API задан окружением (локальный бэкенд, QA): боевые адреса не замеряем вовсе.
        guard AppConfig.apiOverride == nil else { return }
        let urls = all
        guard !urls.isEmpty else { return }
        let id = UUID()
        let generation = lock.withLock { measurementID = id; return networkGeneration }
        let results = await withTaskGroup(of: ProbeResult?.self) { group in
            for url in urls {
                group.addTask { await probe(url, session: session) }
            }
            var measured: [ProbeResult] = []
            for await result in group {
                guard let result else { continue }
                measured.append(result)
                if eager, ServerPreference.current == .automatic,
                   let region = result.region, region.endpoints.contains(result.url) {
                    let shouldSelect = lock.withLock {
                        guard measurementID == id, networkGeneration == generation, preferredRegion != region else { return false }
                        preferredRegion = region
                        confirmed[result.url.absoluteString] = Date()
                        failures[result.url.absoluteString] = nil
                        return true
                    }
                    if shouldSelect { select(result.url, generation: generation) }
                }
            }
            return measured
        }
        // Ретранслятор VPN может скрывать исходный IP. Принимаем регион только от известных точек входа.
        let region = (netherlands + novosibirskAll).lazy.compactMap { endpoint in
            results.first { $0.url == endpoint }?.region
        }.first
        let timings = results.map { (url: $0.url, time: $0.time) }
        let currentMeasurement = lock.withLock {
            guard measurementID == id, networkGeneration == generation else { return false }
            preferredRegion = region
            self.timings = Dictionary(uniqueKeysWithValues: timings.map { ($0.url.absoluteString, $0.time) })
            let now = Date()
            for url in urls {
                let key = url.absoluteString
                if self.timings[key] != nil {
                    failures[key] = nil
                    confirmed[key] = now
                } else if confirmed[key].map({ now.timeIntervalSince($0) > 15 }) ?? true {
                    failures[key] = now
                }
            }
            return true
        }
        guard currentMeasurement else { return }
        // Ручной выбор не трогаем, но замеры нужны и ему: по ним видно, жив ли выбранный сервер.
        guard ServerPreference.current == .automatic else { return }
        if let choice = choose(from: timings, current: automaticCurrent, order: urls, preferred: region) {
            select(choice, generation: generation)
        }
        rememberBestForNetwork()
    }

    /// Что показать в настройках: какой сервер работает сейчас и как быстро он ответил.
    struct Status: Equatable {
        let preference: ServerPreference
        let region: String
        let milliseconds: Int?
        /// Выбран Новосибирск, но он не отвечает — работаем через Нидерланды.
        let fellBack: Bool

        var text: String {
            let speed = milliseconds.map { " · \($0) мс" } ?? ""
            if fellBack { return "Новосибирск сейчас недоступен — работаем через Нидерланды\(speed)" }
            return "Сейчас: \(region)\(speed)"
        }
    }

    static var status: Status {
        let active = current
        let ms = lock.withLock { timings[active.absoluteString] }.map { max(1, Int(($0 * 1000).rounded())) }
        let preference = ServerPreference.current
        return Status(preference: preference, region: region(of: active), milliseconds: ms,
                      fellBack: preference == .novosibirsk && !novosibirskAll.contains(active))
    }

    /// Человеческое название сервера по адресу.
    static func region(of url: URL) -> String {
        let host = (url.host ?? "").lowercased()
        if host.hasPrefix("ru.") || host.hasPrefix("nsk.") { return "Новосибирск" }
        if host.hasPrefix("edge.") { return "Обход VPN" }
        if host.hasSuffix("mytimora.ru") || host.hasSuffix("timoraspace.dev") || host.hasSuffix("duckdns.org") { return "Нидерланды" }
        return host.isEmpty ? "Сервер" : host
    }

    /// Человек выбрал сервер в настройках: запоминаем и сразу переизмеряем, чтобы статус был честным.
    static func setPreference(_ preference: ServerPreference) async {
        UserDefaults.standard.set(preference.rawValue, forKey: ServerPreference.storageKey)
        lock.withLock { failures = [:] }
        await pickFastest()
    }

    private struct ProbeResult {
        let url: URL
        let time: TimeInterval
        let region: EntryRegion?
    }

    private struct Health: Decodable {
        let ok: Bool
        let service: String
        let preferredRegion: String?
    }

    private static func probe(_ url: URL, session: URLSession) async -> ProbeResult? {
        await probe(url, session: session, timeout: 4)
    }

    /// Какой адрес выбрать по замерам. Текущий меняем, только если другой быстрее заметно —
    /// больше чем на 20% и на 30 мс: иначе приложение прыгало бы между равными серверами.
    /// Если текущий не ответил — берём самый быстрый. При равенстве — тот, что раньше в списке.
    static func choose(from timings: [(url: URL, time: TimeInterval)], current: URL, order: [URL],
                       preferred: EntryRegion? = nil) -> URL? {
        let regional = timings.filter { preferred?.endpoints.contains($0.url) == true }
        let timings = regional.isEmpty ? timings : regional
        let rank = { (url: URL) in order.firstIndex(of: url) ?? order.count }
        guard let best = timings.min(by: { left, right in
            left.time == right.time ? rank(left.url) < rank(right.url) : left.time < right.time
        }) else { return nil }
        guard let currentTime = timings.first(where: { $0.url == current })?.time else { return best.url }
        let gain = currentTime - best.time
        return gain > 0.03 && gain > currentTime * 0.2 ? best.url : current
    }

    // MARK: Перед входом: отвечает ли сервер

    /// Одна проверка доступности на сеть: вход, выдача токена и фоновые запросы делят её.
    static func ensureReachable(using session: URLSession = .shared, failed: URL? = nil) async {
        guard AppConfig.apiOverride == nil, NetworkWatcher.isOnline else { return }
        if let failed {
            lock.withLock {
                failures[failed.baseEndpoint.absoluteString] = Date()
                confirmed[failed.baseEndpoint.absoluteString] = nil
            }
        } else if recentlyConfirmed(current, within: 15) {
            return
        }
        let flight = lock.withLock { () -> (id: UUID, task: Task<Void, Never>) in
            if let preflight { return preflight }
            let generation = networkGeneration
            let flight = (id: UUID(), task: Task { await findReachable(using: session, generation: generation, failed: failed) })
            preflight = flight
            return flight
        }
        await flight.task.value
        lock.withLock { if preflight?.id == flight.id { preflight = nil } }
    }

    private static func recentlyConfirmed(_ url: URL, within seconds: TimeInterval) -> Bool {
        lock.withLock { confirmed[url.absoluteString].map { Date().timeIntervalSince($0) < seconds } ?? false }
    }

    private static func findReachable(using session: URLSession, generation: UUID, failed: URL?) async {
        let active = current
        let candidates = [active] + backups(for: active)
        let available = candidates.filter { $0 != failed?.baseEndpoint && isUsable($0) }
        let urls = available.isEmpty
            ? vpnOrder(routingCandidates.filter { $0 != failed?.baseEndpoint }, vpn: NetworkWatcher.usesVPN)
            : available
        guard let winner = await firstAnswering(urls, session: session, generation: generation),
              requestGeneration == generation, !Task.isCancelled else { return }
        if ServerPreference.current == .automatic {
            select(winner, generation: generation)
            rememberBestForNetwork()
            if let region = lock.withLock({ preferredRegion }), !region.endpoints.contains(winner) {
                Task.detached(priority: .utility) { await pickFastest(using: session, eager: true) }
            }
        }
    }

    /// Порядок запасных адресов перед входом: сначала другой город (если путь до сервера режет провайдер, второй домен
    /// того же сервера не поможет), потом остальные. Упавший адрес в список не входит.
    static func preflightOrder(_ candidates: [URL], after active: URL) -> [URL] {
        let others = candidates.filter { $0.baseEndpoint != active.baseEndpoint }
        let activeRegion = region(of: active)
        return others.filter { region(of: $0) != activeRegion } + others.filter { region(of: $0) == activeRegion }
    }

    private static func probe(_ url: URL, session: URLSession, timeout: TimeInterval) async -> ProbeResult? {
        var request = URLRequest(url: url.appending(path: "health"))
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let started = Date()
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.baseEndpoint == url.baseEndpoint,
              let health = try? JSONDecoder().decode(Health.self, from: data),
              health.ok, health.service == "native-api" else { return nil }
        let region = (netherlands + novosibirskAll).contains(url)
            ? health.preferredRegion.flatMap(EntryRegion.init(rawValue:)) : nil
        return ProbeResult(url: url, time: Date().timeIntervalSince(started), region: region)
    }

    /// Соседний адрес запускается с небольшой задержкой. После ответа остальные проверки отменяются.
    private static func firstAnswering(_ urls: [URL], session: URLSession, generation: UUID) async -> URL? {
        await withTaskGroup(of: URL?.self) { group in
            for (index, url) in urls.enumerated() {
                group.addTask {
                    if index > 0 { try? await Task.sleep(for: .milliseconds(index * 250)) }
                    guard !Task.isCancelled else { return nil }
                    let result = await probe(url, session: session, timeout: 3)
                    guard !Task.isCancelled else { return nil }
                    return lock.withLock {
                        guard networkGeneration == generation else { return nil }
                        if let result {
                            confirmed[url.absoluteString] = Date()
                            failures[url.absoluteString] = nil
                            timings[url.absoluteString] = result.time
                            if let region = result.region { preferredRegion = region }
                            return url
                        }
                        if confirmed[url.absoluteString] == nil { failures[url.absoluteString] = Date() }
                        return nil
                    }
                }
            }
            for await result in group {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            return nil
        }
    }

    /// Переписывает адрес запроса на другой сервер, сохраняя путь и параметры.
    static func rewrite(_ request: URLRequest, to endpoint: URL) -> URLRequest? {
        guard let url = request.url,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let target = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = target.scheme
        components.host = target.host
        components.port = target.port
        guard let rebuilt = components.url else { return nil }
        var copy = request
        copy.url = rebuilt
        return copy
    }
}
