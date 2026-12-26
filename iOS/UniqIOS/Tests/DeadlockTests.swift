import XCTest
@testable import UniqIOS

/// Зависание при запуске (отчёты с iPhone владельца 25–29.09, «stuck (deadlock)», 0x8BADF00D):
/// выбор сервера писал в UserDefaults под своим замком; запись будила SwiftUI (@AppStorage), SwiftUI ждал
/// главный поток, а главный поток, рисуя карусель рекламы, ждал этот замок ради `AppConfig.nativeAPIBase`.
final class DeadlockTests: XCTestCase {
    override func tearDown() {
        TimoraEndpoints.resetCache()
        super.tearDown()
    }

    /// Пока UserDefaults рассылает уведомление о записи, другой поток должен свободно прочитать текущий адрес.
    func testChoosingServerDoesNotHoldTheLockWhileUserDefaultsNotifies() {
        let original = TimoraEndpoints.current
        let other = TimoraEndpoints.builtIn.first { $0 != original } ?? TimoraEndpoints.builtIn[0]
        var watching = true
        var blocked = false
        let observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: nil
        ) { _ in
            guard watching else { return }
            let done = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                _ = TimoraEndpoints.current      // так читает главный поток при отрисовке
                done.signal()
            }
            if done.wait(timeout: .now() + 2) == .timedOut { blocked = true }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        TimoraEndpoints.select(other)
        TimoraEndpoints.remember(list: ["https://mytimora.ru", "https://reserve.example.org"])
        watching = false
        XCTAssertFalse(blocked, "адрес сервера читается, пока идёт запись в UserDefaults")
        XCTAssertEqual(TimoraEndpoints.current, other)

        TimoraEndpoints.select(original)
        TimoraEndpoints.remember(list: TimoraEndpoints.builtIn.map(\.absoluteString))
    }

    /// Тот же выбор повторно в UserDefaults не пишется — лишние уведомления будят SwiftUI зря.
    func testSameServerIsNotRewritten() {
        let current = TimoraEndpoints.current
        TimoraEndpoints.select(current)
        var writes = 0
        let observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: nil
        ) { _ in writes += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        TimoraEndpoints.select(current)
        XCTAssertEqual(writes, 0)
    }
}
