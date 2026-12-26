import Foundation

/// Состояние одного адреса по настоящим запросам приложения (не по замеру /health): как быстро он отвечает и не подводит ли.
/// По нему подбирается задержка, после которой чтение дублируется на запасной сервер, и решается, что адрес
/// «просел» и пора переизмерить серверы, не дожидаясь жалобы пользователя.
struct EndpointStats: Equatable {
    private(set) var samples = 0
    /// Скользящее среднее успешных ответов, секунды.
    private(set) var average: TimeInterval = 0
    private(set) var consecutiveFailures = 0

    mutating func recordSuccess(_ seconds: TimeInterval) {
        consecutiveFailures = 0
        average = samples == 0 ? seconds : average * 0.7 + seconds * 0.3
        samples += 1
    }

    mutating func recordFailure() { consecutiveFailures += 1 }

    /// Через сколько дублировать запрос на запасной сервер: 1,5 обычного ответа, но не раньше 0,4 с и не позже 1,5 с.
    /// Данных ещё нет — секунда (раньше всегда ждали 2 с).
    var hedgeDelay: TimeInterval {
        guard samples >= 2 else { return 1.0 }
        return min(1.5, max(0.4, average * 1.5))
    }

    /// Два сбоя подряд или обычный ответ дольше 2,5 с (после трёх запросов): адрес стоит переизмерить.
    var isDegraded: Bool {
        consecutiveFailures >= 2 || (samples >= 3 && average > 2.5)
    }
}

/// Ключ сети: Wi-Fi, сотовая или кабель, с VPN или без. Для каждой сети запоминается свой лучший сервер,
/// и при переключении (VPN включили или выключили) приложение сразу берёт тот, что в такой сети был быстрее.
enum NetworkKey {
    static func make(wifi: Bool, cellular: Bool, wired: Bool, vpn: Bool) -> String {
        let base = wifi ? "wifi" : cellular ? "cellular" : wired ? "wired" : "other"
        return vpn ? "\(base)+vpn" : base
    }
}
