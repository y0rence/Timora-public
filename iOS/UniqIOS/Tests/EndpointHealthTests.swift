import XCTest
@testable import UniqIOS

/// Устойчивость выбора сервера: задержка дублирования по статистике, признак «просел», память по сетям.
final class EndpointHealthTests: XCTestCase {
    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: ServerPreference.storageKey)
        UserDefaults.standard.removeObject(forKey: "timora.endpoint.byNetwork")
        UserDefaults.standard.removeObject(forKey: "timora.endpoint.selected.v2")
        TimoraEndpoints.resetCache()
        super.tearDown()
    }

    func testCountryTakesPriorityOverLatencyAndFallsBackToReachableRegion() {
        let nl = TimoraEndpoints.netherlands[0]
        let nsk = TimoraEndpoints.novosibirsk
        let order = [nl, nsk]
        let measured = [(url: nl, time: 0.01), (url: nsk, time: 0.5)]
        XCTAssertEqual(TimoraEndpoints.choose(from: measured, current: nl, order: order, preferred: .nsk), nsk)
        XCTAssertEqual(TimoraEndpoints.choose(from: measured.reversed(), current: nsk, order: order, preferred: .nl), nl)
        XCTAssertEqual(TimoraEndpoints.choose(from: [(nl, 0.2)], current: nsk, order: order, preferred: .nsk), nl)
        XCTAssertEqual(TimoraEndpoints.choose(from: [(nsk, 0.2)], current: nl, order: order, preferred: .nl), nsk)
    }

    func testHedgeDelayStartsAtOneSecondAndFollowsTheAnswerTime() {
        var stats = EndpointStats()
        XCTAssertEqual(stats.hedgeDelay, 1.0)
        stats.recordSuccess(0.1)
        XCTAssertEqual(stats.hedgeDelay, 1.0, "одного замера мало")
        stats.recordSuccess(0.1)
        XCTAssertEqual(stats.hedgeDelay, 0.4, accuracy: 0.001, "быстрый сервер — не раньше 0,4 с")
        for _ in 0..<10 { stats.recordSuccess(3) }
        XCTAssertEqual(stats.hedgeDelay, 1.5, accuracy: 0.001, "медленный — не позже 1,5 с")
    }

    func testTwoFailuresInARowMarkTheEndpointDegradedAndASuccessClearsIt() {
        var stats = EndpointStats()
        stats.recordFailure()
        XCTAssertFalse(stats.isDegraded)
        stats.recordFailure()
        XCTAssertTrue(stats.isDegraded)
        stats.recordSuccess(0.2)
        XCTAssertFalse(stats.isDegraded)
    }

    func testConsistentlySlowAnswersMarkDegraded() {
        var stats = EndpointStats()
        stats.recordSuccess(3); stats.recordSuccess(3)
        XCTAssertFalse(stats.isDegraded, "меньше трёх запросов — рано судить")
        stats.recordSuccess(3)
        XCTAssertTrue(stats.isDegraded)
    }

    func testNetworkKeyDistinguishesVPN() {
        XCTAssertEqual(NetworkKey.make(wifi: true, cellular: false, wired: false, vpn: false), "wifi")
        XCTAssertEqual(NetworkKey.make(wifi: true, cellular: false, wired: false, vpn: true), "wifi+vpn")
        XCTAssertEqual(NetworkKey.make(wifi: false, cellular: true, wired: false, vpn: false), "cellular")
        XCTAssertEqual(NetworkKey.make(wifi: false, cellular: false, wired: false, vpn: false), "other")
    }

    func testVPNPromotesTheIndependentBackup() {
        let edge = TimoraEndpoints.edge
        let direct = TimoraEndpoints.novosibirsk
        XCTAssertEqual(TimoraEndpoints.vpnOrder([direct, edge], vpn: true), [edge, direct])
        XCTAssertEqual(TimoraEndpoints.vpnOrder([edge, direct], vpn: false), [direct, edge])
    }

    func testOldNetworkCannotChangeCurrentSelectionOrHealth() {
        let old = TimoraEndpoints.requestGeneration
        let primary = TimoraEndpoints.netherlands[0]
        TimoraEndpoints.networkChanged(key: "wifi+vpn")
        TimoraEndpoints.record(primary, seconds: nil, generation: old)
        TimoraEndpoints.record(primary, seconds: nil, generation: old)
        TimoraEndpoints.select(TimoraEndpoints.novosibirsk, generation: old)
        XCTAssertTrue(TimoraEndpoints.isUsable(primary))
        XCTAssertEqual(TimoraEndpoints.current, primary)
    }

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: "timora.endpoint.selected.v2")
        TimoraEndpoints.resetCache()
    }

    func testRememberedServerForTheNetworkIsSelectedAtOnce() {
        let nsk = TimoraEndpoints.novosibirsk
        UserDefaults.standard.set(["wifi": nsk.absoluteString], forKey: "timora.endpoint.byNetwork")
        TimoraEndpoints.resetCache()
        TimoraEndpoints.networkChanged(key: "wifi")
        XCTAssertEqual(TimoraEndpoints.current, nsk)
    }

    func testRememberedServerIsIgnoredForManualChoiceAndUnknownNetwork() {
        let nsk = TimoraEndpoints.novosibirsk
        UserDefaults.standard.set(["wifi": nsk.absoluteString], forKey: "timora.endpoint.byNetwork")
        TimoraEndpoints.resetCache()
        TimoraEndpoints.networkChanged(key: "cellular")
        XCTAssertNotEqual(TimoraEndpoints.current, nsk, "для другой сети памяти нет")
        UserDefaults.standard.set(ServerPreference.netherlands.rawValue, forKey: ServerPreference.storageKey)
        TimoraEndpoints.networkChanged(key: "wifi")
        XCTAssertTrue(TimoraEndpoints.netherlands.contains(TimoraEndpoints.current), "ручной выбор главнее памяти")
    }
}
