import CoreLocation
import Foundation

/// Источник координат для CheckinLocation (IOS-095/096): обёртка над CLLocationManager.
/// Протокол нужен, чтобы тесты подставляли синтетические замеры — Core Location
/// в симуляторе не управляется.
protocol LocationProviding: AnyObject {
    var delegate: CLLocationManagerDelegate? { get set }
    var authorizationStatus: CLAuthorizationStatus { get }
    var accuracyAuthorization: CLAccuracyAuthorization { get }
    func requestWhenInUseAuthorization()
    func requestTemporaryFullAccuracyAuthorization(withPurposeKey purposeKey: String) async
    func startUpdatingLocation()
    func stopUpdatingLocation()
}

/// Настоящий CLLocationManager.
private final class SystemLocationProvider: NSObject, LocationProviding {
    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    var delegate: CLLocationManagerDelegate? {
        get { manager.delegate }
        set { manager.delegate = newValue }
    }
    var authorizationStatus: CLAuthorizationStatus { manager.authorizationStatus }
    var accuracyAuthorization: CLAccuracyAuthorization { manager.accuracyAuthorization }
    func requestWhenInUseAuthorization() { manager.requestWhenInUseAuthorization() }
    func requestTemporaryFullAccuracyAuthorization(withPurposeKey purposeKey: String) async {
        try? await manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: purposeKey)
    }
    func startUpdatingLocation() { manager.startUpdatingLocation() }
    func stopUpdatingLocation() { manager.stopUpdatingLocation() }
}

/// Местоположение для отметки на паре: один раз, по запросу студента.
///
/// Координаты уходят на сервер только в запросе отметки — сервер считает расстояние до корпуса
/// и сами координаты не хранит. Ждём до 8 секунд точного сигнала (≤ 25 м): первая точка
/// в помещении часто грубая, а сервер прощает погрешность только до 25 м.
@MainActor
final class CheckinLocation: NSObject, CLLocationManagerDelegate {
    struct Fix: Equatable {
        let latitude: Double
        let longitude: Double
        let accuracy: Double
    }

    enum Failure: LocalizedError, Equatable {
        case denied, unavailable, simulated, timeout

        var errorDescription: String? {
            switch self {
            case .denied: return "Нет доступа к геолокации. Разрешите его в Настройках → Timora → Геопозиция."
            case .unavailable: return "Не получилось определить местоположение. Включите геолокацию и попробуйте ещё раз."
            case .simulated: return "Местоположение подменено программой — так отметиться нельзя."
            case .timeout: return "GPS долго не отвечает. Подойдите ближе к окну и попробуйте ещё раз."
            }
        }

        var opensSettings: Bool { self == .denied }
    }

    private let provider: any LocationProviding
    private var continuation: CheckedContinuation<Fix, Error>?
    private var authorization: CheckedContinuation<CLAuthorizationStatus, Never>?
    private var best: CLLocation?
    private var requestStarted: Date?
    private var isRequesting = false
    private var deadline: Task<Void, Never>?

    static let goodAccuracy: CLLocationAccuracy = 25
    static let waitSeconds: UInt64 = 8

    init(provider: any LocationProviding = SystemLocationProvider()) {
        self.provider = provider
        super.init()
        provider.delegate = self
    }

    func current() async throws -> Fix {
        // Второй запрос до завершения первого отклоняется (IOS-095): иначе он перезаписал бы
        // ожидание первого — тот потерял бы continuation и висел вечно.
        guard !isRequesting else { throw Failure.unavailable }
        isRequesting = true
        defer { isRequesting = false; requestStarted = nil }
        var status = provider.authorizationStatus
        if status == .notDetermined {
            status = await withCheckedContinuation { authorization = $0; provider.requestWhenInUseAuthorization() }
        }
        guard status == .authorizedWhenInUse || status == .authorizedAlways else { throw Failure.denied }
        if provider.accuracyAuthorization == .reducedAccuracy {
            // «Приблизительная геопозиция» ошибается на километры — просим точную на этот раз.
            await provider.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "Checkin")
        }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            best = nil
            requestStarted = Date()
            provider.startUpdatingLocation()
            deadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(Self.waitSeconds)) }
                catch { return }
                self?.finish()
            }
        }
    }

    private func finish(error: Error? = nil) {
        provider.stopUpdatingLocation()
        deadline?.cancel()
        deadline = nil
        guard let continuation else { return }
        self.continuation = nil
        if let best {
            continuation.resume(returning: Fix(latitude: best.coordinate.latitude, longitude: best.coordinate.longitude,
                                               accuracy: max(0, best.horizontalAccuracy)))
        } else {
            continuation.resume(throwing: error ?? Failure.timeout)
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            guard status != .notDetermined, let waiting = self.authorization else { return }
            self.authorization = nil
            waiting.resume(returning: status)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            self.handleUpdates(locations)
        }
    }

    /// Принять замеры (делегат CoreLocation; внутренняя точка входа — и для тестов IOS-095/096).
    func handleUpdates(_ locations: [CLLocation]) {
        guard let started = requestStarted, continuation != nil else { return }
        for location in locations where location.horizontalAccuracy >= 0
            && location.timestamp >= started.addingTimeInterval(-5)
            && location.timestamp <= Date().addingTimeInterval(1) {
            #if !targetEnvironment(simulator)
            if location.sourceInformation?.isSimulatedBySoftware == true {
                self.best = nil
                self.finish(error: Failure.simulated)
                return
            }
            #endif
            if self.best == nil || location.horizontalAccuracy < self.best!.horizontalAccuracy {
                self.best = location
            }
        }
        if let best = self.best, best.horizontalAccuracy <= Self.goodAccuracy { self.finish() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let denied = (error as? CLError)?.code == .denied
        Task { @MainActor in
            if denied {
                self.best = nil
                self.finish(error: Failure.denied)
            } else if (error as? CLError)?.code != .locationUnknown {
                self.finish(error: Failure.unavailable)
            }
        }
    }
}
