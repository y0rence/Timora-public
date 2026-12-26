import XCTest
@testable import UniqIOS

/// Kimi QA 28.10 (TQA-004/005): при своём адресе API приложение само не ходит на боевые серверы.
final class LocalAPIIsolationTests: XCTestCase {
    private let key = "SIBUTKI_NATIVE_API_BASE"

    override func tearDown() {
        unsetenv(key)
        UserDefaults.standard.removeObject(forKey: ServerPreference.storageKey)
        TimoraEndpoints.resetCache()
        CountingProtocol.count = 0
        super.tearDown()
    }

    func testOverrideMakesNoProductionRequests() async {
        setenv(key, "http://127.0.0.1:18091", 1)
        XCTAssertEqual(AppConfig.apiOverride?.absoluteString, "http://127.0.0.1:18091")
        XCTAssertEqual(AppConfig.nativeAPIBase.absoluteString, "http://127.0.0.1:18091")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CountingProtocol.self]
        await TimoraEndpoints.pickFastest(using: URLSession(configuration: config))
        XCTAssertEqual(CountingProtocol.count, 0, "замер боевых адресов при своём API")
        XCTAssertTrue(TimoraEndpoints.backups(for: TimoraEndpoints.netherlands[0]).isEmpty)
        let banner = URL(string: "http://127.0.0.1:18091/api/mini/media/banners/a.png")!
        XCTAssertEqual(PromoImageCache.sources(for: banner), [banner])
    }

    func testBannerOrderFollowsTheChosenServer() {
        unsetenv(key)
        XCTAssertNil(AppConfig.apiOverride)
        let banner = URL(string: "https://mytimora.ru/api/mini/media/banners/a.png")!
        XCTAssertEqual(PromoImageCache.sources(for: banner).first?.host, PromoImageCache.mirror.host)
        UserDefaults.standard.set(ServerPreference.netherlands.rawValue, forKey: ServerPreference.storageKey)
        XCTAssertEqual(PromoImageCache.sources(for: banner).first, banner)
    }
}

/// Считает запросы и сразу отвечает ошибкой — наружу ничего не уходит.
private final class CountingProtocol: URLProtocol {
    nonisolated(unsafe) static var count = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.count += 1
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}
