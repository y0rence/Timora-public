import XCTest
@testable import UniqIOS

/// «Нет сети» только когда сети действительно нет (аудит VPN 14.11.2026).
final class ConnectionIssueTests: XCTestCase {
    func testTimeoutWithVPNIsVPNBlocking() {
        let issue = ConnectionIssue.classify(URLError(.timedOut), online: true, vpn: true)
        XCTAssertEqual(issue, .vpnBlocks)
        XCTAssertTrue(issue.notice(cached: true, what: "расписание").hasPrefix("VPN не пускает"))
    }

    func testTimeoutWithoutVPNIsServer() {
        XCTAssertEqual(ConnectionIssue.classify(URLError(.cannotConnectToHost), online: true, vpn: false), .serverUnreachable)
    }

    func testNoPathIsNoInternet() {
        XCTAssertEqual(ConnectionIssue.classify(URLError(.timedOut), online: false, vpn: true), .noInternet)
        XCTAssertEqual(ConnectionIssue.classify(URLError(.notConnectedToInternet), online: true, vpn: false), .noInternet)
        XCTAssertEqual(ConnectionIssue.noInternet.notice(cached: true, what: "расписание"),
                       "Нет сети — показано сохранённое расписание")
    }

    func testServerStatusIsNotCalledNoNetwork() {
        let issue = ConnectionIssue.classify(BackendStatusError(statusCode: 429), online: true, vpn: false)
        guard case .server(let text) = issue else { return XCTFail("ожидалась ошибка сервера") }
        XCTAssertFalse(text.contains("Нет сети"))
    }

    func testEdgeEndpointIsLastAndHasItsRegion() {
        XCTAssertEqual(TimoraEndpoints.builtIn.last?.host, "edge.timoraspace.dev")
        XCTAssertEqual(TimoraEndpoints.builtIn.first?.host, "mytimora.ru")
        XCTAssertEqual(TimoraEndpoints.region(of: TimoraEndpoints.edge), "Обход VPN")
    }
}
