import XCTest
@testable import UniqIOS

/// Язык интерфейса: словарь, шаблоны, предложения, ФИО и выбор языка по телефону.
final class TranslationTests: XCTestCase {
    private func dictionary(exact: [String: String] = [:], templates: [(String, String)] = []) -> TrDictionary {
        TrDictionary(lang: "en", exact: exact, templates: templates.compactMap { TrDictionary.compile($0.0, $0.1) }
            .sorted { $0.weight > $1.weight }, translit: Translit(lang: "en", tables: .empty))
    }

    override func tearDown() {
        Tr.use(.ru, dictionary: .russian)
        super.tearDown()
    }

    func testRussianIsLeftAsIs() {
        Tr.use(.ru, dictionary: .russian)
        XCTAssertEqual(Tr.t("Отмена"), "Отмена")
    }

    func testExactAndTemplateMatches() {
        Tr.use(.en, dictionary: dictionary(exact: ["Отмена": "Cancel"], templates: [("через {} мин", "in {1} min")]))
        XCTAssertEqual(Tr.t("Отмена"), "Cancel")
        XCTAssertEqual(Tr.t("через 15 мин"), "in 15 min")
        XCTAssertEqual(Tr.t("  Отмена "), "  Cancel ")                 // пробелы по краям сохраняются
        XCTAssertEqual(Tr.t("Group ИП-514 is ok"), "Group ИП-514 is ok")   // без кириллицы-слов не трогаем
    }

    func testUnknownTextStaysRussian() {
        Tr.use(.en, dictionary: dictionary(exact: ["Отмена": "Cancel"]))
        XCTAssertEqual(Tr.t("Что-то совсем новое"), "Что-то совсем новое")
    }

    func testGreedyTemplateDoesNotSwallowWholeSentences() {
        // «{}.{} в {}» (дата и время) раньше принимало за дату любое предложение с точкой и словом «в».
        Tr.use(.en, dictionary: dictionary(exact: ["Первое предложение.": "First sentence.", "Второе в тексте.": "Second in the text."],
                                           templates: [("{}.{} в {}", "{1}.{2} at {3}")]))
        XCTAssertEqual(Tr.t("Первое предложение. Второе в тексте."), "First sentence. Second in the text.")
        XCTAssertEqual(Tr.t("23.10 в 10:40"), "23.10 at 10:40")        // настоящая дата проходит
    }

    func testGreedyTemplateDoesNotTakeSeveralPiecesJoinedByDot() {
        // «ИБ · 4 курс»: шаблон «{} курс» не должен считать «ИБ · 4» одной вставкой.
        Tr.use(.en, dictionary: dictionary(exact: ["ИБ": "IB", "4 курс": "Year 4"], templates: [("{} курс", "Year {1}")]))
        XCTAssertEqual(Tr.t("ИБ · 4 курс"), "IB · Year 4")
        XCTAssertEqual(Tr.t("3 курс"), "Year 3")
    }

    func testSentencesAreTranslatedSeparatelyAndRejoined() {
        Tr.use(.en, dictionary: dictionary(exact: ["Нет сети": "No network", "показано сохранённое расписание": "showing the saved schedule"]))
        XCTAssertEqual(Tr.t("Нет сети · показано сохранённое расписание"), "No network · showing the saved schedule")
    }

    func testCountedWordsAndShoutedBadges() {
        Tr.use(.en, dictionary: dictionary(exact: ["пары": "classes", "Через 3 дня": "In 3 days"]))
        XCTAssertEqual(Tr.t("3 пары"), "3 classes")
        XCTAssertEqual(Tr.t("ЧЕРЕЗ 3 ДНЯ"), "IN 3 DAYS")           // бейдж пишется заглавными: ищем обычное написание
        Tr.use(.en, dictionary: dictionary(exact: ["пары": "classes"]))
        XCTAssertEqual(Tr.t("ЧЕРЕЗ 3 ДНЯ"), "ЧЕРЕЗ 3 ДНЯ")           // перевода нет — как есть
    }

    func testInsertionsAreTranslatedToo() {
        Tr.use(.en, dictionary: dictionary(exact: ["телефона": "phone"], templates: [("Как в настройках {}", "Same as {1} settings")]))
        XCTAssertEqual(Tr.t("Как в настройках телефона"), "Same as phone settings")
    }

    func testSystemLanguageChoice() {
        XCTAssertEqual(AppLanguage.fromSystem(["kk-KZ", "en-US"]), .kk)
        XCTAssertEqual(AppLanguage.fromSystem(["zh-Hans-CN"]), .zh)
        XCTAssertEqual(AppLanguage.fromSystem(["be_BY"]), .be)
        XCTAssertEqual(AppLanguage.fromSystem(["de-DE", "hi-IN"]), .hi)
        XCTAssertEqual(AppLanguage.fromSystem(["de-DE", "fr-FR"]), .ru)        // нашего языка нет — русский
        XCTAssertEqual(AppLanguage.fromSystem([]), .ru)
    }

    // MARK: Настоящие словари из пакета

    func testBundledDictionariesLoadAndTranslateCommonWords() {
        for language in AppLanguage.allCases where language != .ru {
            Tr.choose(language.rawValue)
            XCTAssertEqual(Tr.language, language, "словарь \(language) не загрузился")
            XCTAssertNotEqual(Tr.t("Отмена"), "Отмена", "\(language): «Отмена» осталась русской")
            XCTAssertNotEqual(Tr.t("Расписание"), "Расписание", "\(language): «Расписание» осталось русским")
            XCTAssertNotEqual(Tr.t("Не удалось сохранить пару."), "Не удалось сохранить пару.", "\(language): строка iOS без перевода")
        }
        Tr.choose("")                                   // выбор языка не должен остаться в настройках после теста
        Tr.use(.ru, dictionary: .russian)
        XCTAssertEqual(Tr.language, .ru)
    }

    func testBundledDictionaryDoesNotMangleAConsentSentence() {
        Tr.choose("en")
        let text = Tr.t("Вуз, группа и данные устройства — для расписания и напоминаний. Основной сервер находится в Нидерландах (подробнее в политике).")
        XCTAssertFalse(text.contains(" at "), text)
        XCTAssertFalse(text.range(of: "[А-Яа-я]{4,}", options: .regularExpression) != nil && text.contains("Нидерландах"), text)
    }

    func testPersonNamesAreWrittenInTheLetters() {
        Tr.choose("en")
        XCTAssertEqual(Tr.person("Иванов И. И."), "Ivanov I. I.")
        XCTAssertEqual(Tr.person("доц. Иванов И. И."), "Assoc. Prof. Ivanov I. I.")
        XCTAssertEqual(Tr.t("Петрова А. С."), "Petrova A. S.")
        Tr.choose("zh")
        XCTAssertFalse(Tr.person("Иванов Иван Иванович").contains("Иван"))
        Tr.choose("kk")
        XCTAssertEqual(Tr.person("Иванов И. И."), "Иванов И. И.")             // казахский — кириллица как есть
    }

    func testRoomsBecomeLatinWhereCyrillicIsNotRead() {
        Tr.choose("en")
        XCTAssertEqual(Tr.room("а.422 (К.5)"), "a.422 (K.5)")
        Tr.choose("kk")
        XCTAssertEqual(Tr.room("а.422 (К.5)"), "а.422 (К.5)")
    }

    func testChoiceIsRemembered() {
        Tr.choose("be")
        XCTAssertEqual(Tr.savedChoice, "be")
        Tr.choose("")
        XCTAssertEqual(Tr.savedChoice, "")
    }
}
