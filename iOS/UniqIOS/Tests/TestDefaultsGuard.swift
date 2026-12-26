import Foundation
import XCTest
@testable import UniqIOS

/// Тесты идут внутри приложения на симуляторе и пишут в его UserDefaults: группы из заглушек («SIBSUTIS-GROUP»),
/// вуз, флаги. Без этого приложение на симуляторе потом открывалось с выдуманной группой вместо настоящих.
/// Снимаем настройки приложения перед тестами и возвращаем их после всех тестов.
@objc(TestDefaultsGuard)
final class TestDefaultsGuard: NSObject, XCTestObservation {
    private var snapshot: [String: Any]?
    private var languageSnapshot: String?
    private let domain = Bundle.main.bundleIdentifier ?? "ru.timora.ios"

    override init() {
        super.init()
        XCTestObservationCenter.shared.addTestObserver(self)
    }

    func testBundleWillStart(_ testBundle: Bundle) {
        snapshot = UserDefaults.standard.persistentDomain(forName: domain)
        ReviewDemo.setActive(false)
        // Тексты в тестах — русские, что бы ни выбрали на симуляторе: язык хранится в общей группе приложения.
        languageSnapshot = UserDefaults(suiteName: Tr.appGroup)?.string(forKey: Tr.choiceKey)
        UserDefaults(suiteName: Tr.appGroup)?.removeObject(forKey: Tr.choiceKey)
        Tr.use(.ru, dictionary: .russian)
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        if let languageSnapshot { UserDefaults(suiteName: Tr.appGroup)?.set(languageSnapshot, forKey: Tr.choiceKey) }
        if let snapshot {
            UserDefaults.standard.setPersistentDomain(snapshot, forName: domain)
        } else {
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }
    }
}
