import SwiftUI
import XCTest
@testable import UniqIOS

final class AuditCertificatesTests: XCTestCase {
    @MainActor
    func testFirstTapStartsOneOrderAndBlocksSecondTap() async {
        var busy = false
        var orders = 0
        let flag = Binding(get: { busy }, set: { busy = $0 })
        let first = CertificatesView.startOrder(sending: flag) {
            XCTAssertTrue(busy)
            orders += 1
            await Task.yield()
            XCTAssertTrue(busy)
        }
        XCTAssertTrue(busy)
        XCTAssertNil(CertificatesView.startOrder(sending: flag) { orders += 1 })
        await first?.value
        XCTAssertEqual(orders, 1)
        XCTAssertFalse(busy)
    }

    @MainActor
    func testEarlyReturnUnlocksNextAttempt() async {
        var busy = false
        let flag = Binding(get: { busy }, set: { busy = $0 })
        await CertificatesView.startOrder(sending: flag) { return }?.value
        XCTAssertFalse(busy)
        let next = CertificatesView.startOrder(sending: flag) {}
        XCTAssertNotNil(next)
        await next?.value
        XCTAssertFalse(busy)
    }

    @MainActor
    func testConfirmedOrderMustMatchCopiesAndNotBeRejected() {
        let kind = "По месту требования"
        let old = CertificateRequest(id: "old", text: kind, status: "Готова", created: "", amount: "2")
        let other = CertificateRequest(id: "other", text: kind, status: "Новая", created: "", amount: "1")
        let bad = CertificateRequest(id: "bad", text: kind, status: "Отклонена", created: "", amount: "2")
        let good = CertificateRequest(id: "good", text: kind, status: "Новая", created: "", amount: "2")
        XCTAssertEqual(AppStore.newCertificate(in: [old, other, bad, good], previousIDs: ["old"],
                                               type: kind, amount: 2)?.id, "good")
    }
}
