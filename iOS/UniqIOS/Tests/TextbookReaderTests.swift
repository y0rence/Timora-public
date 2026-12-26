import PDFKit
import XCTest
@testable import UniqIOS

final class TextbookReaderTests: XCTestCase {
    @MainActor func testReopeningRestoresLastPage() throws {
        let key = "test.textbook." + UUID().uuidString
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 480)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            for _ in 0..<5 { context.beginPage() }
        }
        let doc = try XCTUnwrap(PDFDocument(data: data))
        let reader = ReadingPDFView(document: doc, progressKey: key)
        reader.frame = bounds
        reader.layoutIfNeeded()
        reader.openPage(3)
        reader.openPage(0)
        reader.openPage(6)
        XCTAssertEqual(UserDefaults.standard.integer(forKey: key), 2)

        let copy = try XCTUnwrap(PDFDocument(data: data))
        let reopened = ReadingPDFView(document: copy, progressKey: key)
        reopened.frame = bounds
        reopened.layoutIfNeeded()
        XCTAssertEqual(reopened.currentPage, copy.page(at: 2))
    }

    func testExpiredGroupFileIsPrunedAndCanBeDownloadedAgain() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = TextbookPDFCache(root: root)
        let owner = "test-device"
        let id = String(repeating: "a", count: 32)
        let pdf = Data("%PDF-cache test".utf8)
        let first = try await cache.file(owner: owner, id: id) { pdf }
        let reopened = try await cache.file(owner: owner, id: id) { throw URLError(.notConnectedToInternet) }
        XCTAssertEqual(first, reopened)
        await cache.prune(owner: owner, now: Date().addingTimeInterval(TextbookPDFCache.retention + 2))
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        let downloaded = try await cache.file(owner: owner, id: id) { pdf }
        XCTAssertEqual(try Data(contentsOf: downloaded), pdf)
    }
}

extension TextbookReaderTests {
    @MainActor func testReaderRestoresSavedZoomWithPageDestination() throws {
        let key = "test.textbook.zoom." + UUID().uuidString
        let defaults = UserDefaults.standard
        defer {
            defaults.removeObject(forKey: key)
            defaults.removeObject(forKey: key + ".position")
        }
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 480)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            for _ in 0..<3 { context.beginPage() }
        }
        let document = try XCTUnwrap(PDFDocument(data: data))
        defaults.set(1, forKey: key)
        defaults.set(["page": 1, "x": 12.0, "y": 320.0, "scale": 1.3], forKey: key + ".position")
        let reader = ReadingPDFView(document: document, progressKey: key)
        reader.frame = bounds
        reader.layoutIfNeeded()
        XCTAssertEqual(reader.currentPage, document.page(at: 1))
        XCTAssertEqual(reader.scaleFactor, 1.3, accuracy: 0.01)
    }
}
