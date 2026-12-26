import XCTest
@testable import UniqIOS

/// iPad: пороги раскладки и мягкие переносы для недели столбцами.
final class IPadLayoutTests: XCTestCase {
    func testHyphenationKeepsTextAndBreaksOnlyLongWords() {
        let source = "Моделирование телекоммуникационных систем"
        let hyphenated = TimoraHyphenation.hyphenate(source)
        XCTAssertEqual(hyphenated.replacingOccurrences(of: "\u{00AD}", with: ""), source)
        XCTAssertTrue(hyphenated.contains("\u{00AD}"))
        // Короткие слова не трогаем, латиницу и цифры — тоже.
        XCTAssertEqual(TimoraHyphenation.hyphenate("Физика ИП-514 а.218 (К.1)"), "Физика ИП-514 а.218 (К.1)")
    }

    func testHyphenationFollowsRussianSyllables() {
        let parts = TimoraHyphenation.hyphenate("телекоммуникационных").split(separator: "\u{00AD}").map(String.init)
        XCTAssertEqual(parts.first, "те")
        XCTAssertTrue(parts.contains("ком"))
        // Ни одна часть не начинается с ь, ъ, й и не короче двух букв по краям.
        XCTAssertFalse(parts.dropFirst().contains { "ьъй".contains($0.first!) })
        XCTAssertGreaterThanOrEqual(parts.first!.count, 2)
        XCTAssertGreaterThanOrEqual(parts.last!.count, 2)
        let cluster = TimoraHyphenation.hyphenate("здравствуйте").split(separator: "\u{00AD}").map(String.init)
        XCTAssertEqual(cluster.first, "здрав")
    }

    func testLayoutThresholds() {
        // iPad Pro 13" в портрете: две колонки на главной и неделя столбцами.
        XCTAssertEqual(TimoraLayout.columns(contentWidth: 1032), 2)
        XCTAssertTrue(TimoraLayout.fitsWeekBoard(TimoraLayout.usableWidth(1032, .wide)))
        // Альбомная ориентация (13" и 11"): три колонки.
        XCTAssertEqual(TimoraLayout.columns(contentWidth: 1376), 3)
        XCTAssertEqual(TimoraLayout.columns(contentWidth: 1194), 3)
        // iPad mini в портрете: две колонки, неделя — по дню.
        XCTAssertEqual(TimoraLayout.columns(contentWidth: 744), 2)
        XCTAssertFalse(TimoraLayout.fitsWeekBoard(TimoraLayout.usableWidth(744, .wide)))
        XCTAssertEqual(TimoraLayout.columns(contentWidth: 650), 2)
        XCTAssertFalse(TimoraLayout.fitsWeekBoard(TimoraLayout.usableWidth(650, .wide)))
        XCTAssertEqual(TimoraLayout.columns(contentWidth: 540), 1)
        // iPhone и узкое окно iPad (Split View): ширина не задана — одна колонка.
        XCTAssertEqual(TimoraLayout.columns(contentWidth: nil), 1)
        XCTAssertFalse(TimoraLayout.isTwoColumn(contentWidth: nil))
        // Колонка не шире своего максимума.
        XCTAssertEqual(TimoraLayout.usableWidth(3000, .readable), TimoraLayout.Column.readable.maxWidth)
    }
}

/// Реклама на iPad: своя картинка, если администратор её добавил, иначе телефонная.
final class IPadPromoTests: XCTestCase {
    func testPadImageIsUsedOnlyWhenPresent() throws {
        let json = #"[{"id":"a","image":"/m/a.jpg","imageDark":"/m/ad.jpg","link":"https://x.ru","place":"main","slot":1,"imageIpad":"/m/ap.jpg","imageIpadDark":"/m/apd.jpg"},{"id":"b","image":"/m/b.jpg","imageDark":"/m/bd.jpg","link":"https://y.ru","place":"main","slot":2}]"#
        let banners = try JSONDecoder().decode([PromoBanner].self, from: Data(json.utf8))
        XCTAssertTrue(banners[0].hasPadImage)
        XCTAssertFalse(banners[1].hasPadImage)
        XCTAssertEqual(banners[0].imageURL(dark: false, pad: true)?.path, "/m/ap.jpg")
        XCTAssertEqual(banners[0].imageURL(dark: true, pad: true)?.path, "/m/apd.jpg")
        XCTAssertEqual(banners[0].imageURL(dark: true, pad: false)?.path, "/m/ad.jpg")
        XCTAssertEqual(banners[1].imageURL(dark: true, pad: true)?.path, "/m/bd.jpg")   // старый баннер — телефонная
        XCTAssertEqual(PromoBanner.aspect(top: false, pad: true), 3)
        XCTAssertEqual(PromoBanner.aspect(top: true, pad: true), 10)
        XCTAssertEqual(PromoBanner.aspect(top: false, pad: false), 2)
    }
}
