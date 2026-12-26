import XCTest
@testable import UniqIOS

/// Карточки и подготовка к тесту: расписание повторений, вопросы режимов, проверка печатного
/// ответа, разбор ответов сервера и весь путь студента на вымышленных данных, без сети.
final class PracticeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    private var deck: [PracticeCard] {
        [PracticeCard(word: "Наследование", translation: "Класс-наследник получает поля и методы базового класса."),
         PracticeCard(word: "Инкапсуляция", translation: "Скрытие внутренних полей за методами доступа."),
         PracticeCard(word: "Полиморфизм", translation: "Один интерфейс — разное поведение у разных типов."),
         PracticeCard(word: "to derive", translation: "выводить, происходить"),
         PracticeCard(word: "Ёжик", translation: "колючий зверь")]
    }

    // MARK: Повторение

    func testRightAnswersPushTheCardFurtherAway() {
        var progress = DeckProgress()
        let card = deck[0]
        ReviewPlan.record(true, card, &progress, now: now)
        XCTAssertEqual(ReviewPlan.state(card, progress).box, 1)
        XCTAssertEqual(ReviewPlan.state(card, progress).due, now.addingTimeInterval(day))
        ReviewPlan.record(true, card, &progress, now: now)
        XCTAssertEqual(ReviewPlan.state(card, progress).due, now.addingTimeInterval(3 * day))
        ReviewPlan.record(true, card, &progress, now: now)
        XCTAssertEqual(ReviewPlan.state(card, progress).due, now.addingTimeInterval(7 * day))
        XCTAssertEqual(ReviewPlan.mastery([card], progress), 100)
    }

    func testWrongAnswerReturnsTheCardToToday() {
        var progress = DeckProgress()
        for _ in 0..<3 { ReviewPlan.record(true, deck[0], &progress, now: now) }
        ReviewPlan.record(false, deck[0], &progress, now: now)
        let state = ReviewPlan.state(deck[0], progress)
        XCTAssertEqual(state.box, 0)
        XCTAssertEqual(state.due, now)
        XCTAssertEqual(state.lapses, 1)
        XCTAssertEqual(ReviewPlan.mastery([deck[0]], progress), 0)
        XCTAssertEqual(ReviewPlan.isDue(deck[0], progress, now: now), true)
    }

    func testDueCardsComeFirstAndRoundKeepsItsSize() {
        var progress = DeckProgress()
        ReviewPlan.record(true, deck[0], &progress, now: now)       // выучена сегодня — не пора
        let order = ReviewPlan.dueFirst(deck, progress: progress, now: now, shuffled: false)
        XCTAssertEqual(order.last, deck[0])
        XCTAssertEqual(Set(order).count, deck.count)
        XCTAssertEqual(ReviewPlan.dueCount(deck, progress, now: now), deck.count - 1)
    }

    func testDeckProgressDecodesDataWrittenBeforeStarredAndBestTime() throws {
        let json = #"{"cards":{"Ёжик":{"box":2,"streak":2,"lapses":0,"reviews":2,"due":790000000}},"sessions":4,"known":9,"seen":11}"#
        let progress = try JSONDecoder().decode(DeckProgress.self, from: Data(json.utf8))
        XCTAssertEqual(progress.sessions, 4)
        XCTAssertEqual(progress.starred, [])
        XCTAssertNil(progress.bestMatch)
        XCTAssertEqual(ReviewPlan.state(deck[4], progress).box, 2)
        let roundTrip = try JSONDecoder().decode(DeckProgress.self, from: JSONEncoder().encode(progress))
        XCTAssertEqual(roundTrip, progress)
    }

    // MARK: Вопросы режимов

    func testChoiceQuestionKeepsTheRightAnswerAmongUniqueOptions() throws {
        for asksTerm in [true, false] {
            for card in deck {
                let question = try XCTUnwrap(StudyEngine.choice(for: card, in: deck, asksTerm: asksTerm))
                XCTAssertEqual(question.options.count, 4)
                XCTAssertEqual(Set(question.options).count, 4)
                XCTAssertTrue((0..<4).contains(question.correct))
                XCTAssertEqual(question.options[question.correct], asksTerm ? card.translation : card.word)
                XCTAssertEqual(question.prompt, asksTerm ? card.word : card.translation)
            }
        }
    }

    func testSmallDeckGetsFewerOptionsAndSingleCardGetsNone() throws {
        let pair = Array(deck.prefix(2))
        let question = try XCTUnwrap(StudyEngine.choice(for: pair[0], in: pair, asksTerm: false))
        XCTAssertEqual(question.options.count, 2)
        XCTAssertNil(StudyEngine.choice(for: deck[0], in: [deck[0]], asksTerm: true))
    }

    func testTrueOrFalseStatements() throws {
        let truth = try XCTUnwrap(StudyEngine.trueFalse(for: deck[0], in: deck, truth: true))
        XCTAssertEqual(truth.correct, 0)
        XCTAssertTrue(truth.prompt.hasPrefix("Наследование — Класс-наследник"))
        let lie = try XCTUnwrap(StudyEngine.trueFalse(for: deck[0], in: deck, truth: false))
        XCTAssertEqual(lie.correct, 1)
        XCTAssertTrue(lie.prompt.hasPrefix("Наследование — "))
        XCTAssertFalse(lie.prompt.contains(deck[0].translation))
    }

    func testGeneratedTestCountsEveryQuestionKind() {
        var options = StudyOptions()
        options.choice = 6
        options.typed = 4
        options.trueFalse = 5
        let items = StudyEngine.test(from: deck, options: options)
        XCTAssertEqual(items.count, 15)
        XCTAssertEqual(items.filter { if case .typed = $0 { return true }; return false }.count, 4)
        let choices = items.compactMap { item -> PracticeQuestion? in
            if case .choice(let question, _) = item { return question }
            return nil
        }
        XCTAssertEqual(choices.count, 11)
        XCTAssertEqual(choices.filter { $0.options.count == 2 }.count, 5)
        // Каждый вопрос привязан к настоящей карточке, верный вариант существует и варианты не повторяются.
        for case .choice(let question, let term) in items {
            XCTAssertTrue(deck.contains { $0.word == term })
            XCTAssertTrue((0..<question.options.count).contains(question.correct))
            XCTAssertEqual(Set(question.options).count, question.options.count)
        }
        for case .typed(_, let answer, let term) in items {
            XCTAssertEqual(deck.first { $0.word == term }?.translation, answer)
        }
    }

    func testMatchIsSplitIntoRoundsOfFivePairs() {
        let cards = (0..<12).map { PracticeCard(word: "Т\($0)", translation: "О\($0)") }
        XCTAssertEqual(StudyEngine.matchRounds(cards).map(\.count), [5, 5, 2])
        XCTAssertEqual(StudyEngine.matchRounds(Array(cards.prefix(5))).map(\.count), [5])
        XCTAssertEqual(StudyEngine.matchRounds([]), [])
    }

    func testLearnNeedsTwoRightAnswersInARow() {
        var board = LearnBoard()
        board.answered(deck[0], known: true)
        XCTAssertFalse(board.isDone(deck[0]))
        board.answered(deck[0], known: false)
        XCTAssertEqual(board.points(of: deck[0]), 0)
        board.answered(deck[0], known: true)
        board.answered(deck[0], known: true)
        XCTAssertTrue(board.isDone(deck[0]))
        XCTAssertEqual(board.filled([deck[0]]), 2)
    }

    // MARK: Печатный ответ и список пар

    func testTypedAnswerIgnoresCasePunctuationAndExtraSpaces() {
        XCTAssertTrue(StudyEngine.isAccepted("  наследование ", "Наследование"))
        XCTAssertTrue(StudyEngine.isAccepted("ЁЖИК!", "ежик"))
        XCTAssertTrue(StudyEngine.isAccepted("выводить", "выводить, происходить"))
        XCTAssertTrue(StudyEngine.isAccepted("выводить, происходить", "выводить"))
        XCTAssertFalse(StudyEngine.isAccepted("полиморфизм", "Наследование"))
        XCTAssertFalse(StudyEngine.isAccepted("", "Наследование"))
    }

    func testLongAnswerForgivesASmallTypoButNotAnotherSentence() {
        let expected = "Класс-наследник получает поля и методы базового класса"
        XCTAssertTrue(StudyEngine.isAccepted("Класс-наследник получает поля и методы базовога класса", expected))
        XCTAssertFalse(StudyEngine.isAccepted("Класс-наследник получает поля", expected))
        XCTAssertFalse(StudyEngine.isAccepted("Совершенно другой текст про инкапсуляцию и методы доступа", expected))
    }

    func testPairsAreParsedFromDashesTabsAndArrows() {
        let text = "Наследование — получение полей\nИнкапсуляция – скрытие полей\nПолиморфизм - разное поведение\n"
            + "to derive → выводить\nслово без перевода\n\n: только двоеточие"
        let result = StudyEngine.parsePairs(text)
        XCTAssertEqual(result.cards.map(\.word), ["Наследование", "Инкапсуляция", "Полиморфизм", "to derive"])
        XCTAssertEqual(result.cards[3].translation, "выводить")
        XCTAssertEqual(result.bad, 2)
        XCTAssertEqual(StudyEngine.parsePairs("а\tб").cards.first, PracticeCard(word: "а", translation: "б"))
        XCTAssertNil(StudyEngine.parsePair("слово — " + String(repeating: "д", count: 501)))
    }

    // MARK: Настройки занятия

    func testStarredOnlyAndAlphabeticalOrder() {
        var progress = DeckProgress()
        progress.starred = [deck[2].word, deck[0].word]
        var options = StudyOptions()
        options.starredOnly = true
        XCTAssertEqual(Set(StudyEngine.cards(deck, options: options, progress: progress).map(\.word)), [deck[2].word, deck[0].word])
        options.starredOnly = false
        options.sort = .alphabetical
        let sorted = StudyEngine.cards(deck, options: options, progress: progress)
        XCTAssertEqual(Set(sorted), Set(deck))
        XCTAssertEqual(sorted.map(\.word), deck.sorted { $0.word.localizedCaseInsensitiveCompare($1.word) == .orderedAscending }.map(\.word))
        XCTAssertNotEqual(sorted.map(\.word), deck.map(\.word))
        options.sort = .original
        XCTAssertEqual(StudyEngine.cards(deck, options: options, progress: progress), deck)
    }

    func testDirectionDecidesWhichSideIsAsked() {
        XCTAssertTrue(StudyDirection.forward.showsTerm { false })
        XCTAssertFalse(StudyDirection.backward.showsTerm { true })
        XCTAssertTrue(StudyDirection.both.showsTerm { true })
        XCTAssertFalse(StudyDirection.both.showsTerm { false })
    }

    // MARK: Ответы сервера

    func testDeckAndQuestionDecodeLeniently() throws {
        let feed = """
        {"items":[{"id":"a","title":"Термины","count":12,"personal":true,"mine":true,"canDelete":true,"updated":1700000000},
                  {"id":"b"},{"id":"c","cards":[{"word":"Ёжик","translation":"зверь"}]}]}
        """
        let result = try JSONDecoder().decode(PracticeDecks.self, from: Data(feed.utf8))
        XCTAssertEqual(result.items.count, 3)
        XCTAssertEqual(result.items[0].size, 12)
        XCTAssertTrue(result.items[0].personal)
        XCTAssertEqual(result.items[1].name, "")
        XCTAssertEqual(result.items[2].size, 1)

        let quiz = try JSONDecoder().decode(PracticeQuizResponse.self, from: Data(#"{"questions":[{"prompt":"2+2?","options":["4","3","2","1"],"correct":0},{"prompt":"битый","options":["а"],"correct":7}]}"#.utf8))
        XCTAssertTrue(quiz.questions[0].isValid)
        XCTAssertFalse(quiz.questions[1].isValid)
        let again = quiz.questions[0].permuted()
        XCTAssertEqual(again.options[again.correct], "4")
        XCTAssertEqual(Set(again.options), Set(quiz.questions[0].options))
    }

    func testScopeSendsPersonalFlagOrTheGroupItExpects() {
        let own = PracticeScope.own(owner: "acc-1")
        XCTAssertTrue(own.personal)
        XCTAssertEqual(own.request["lesson"] as? String, "personal")
        XCTAssertEqual(own.request["personal"] as? Bool, true)
        XCTAssertNil(own.request["expectedGroup"])

        let lesson = PracticeScope.lesson("29-11|08:00|Алгебра", owner: "acc-1", institution: "sibsutis", group: "1|2")
        XCTAssertEqual(lesson.request["expectedInstitution"] as? String, "sibsutis")
        XCTAssertEqual(lesson.request["expectedGroup"] as? String, "1|2")
        XCTAssertNil(lesson.request["personal"])
        XCTAssertEqual(lesson.lessonTitle, "Алгебра")
        // Прежнее имя и прежний инициализатор — расписание и заметки продолжают работать.
        XCTAssertEqual(StudyPracticeScope(owner: "a", institution: "u", group: "g", lesson: "k").draftKey, "v2:1:a1:u1:g1:k")
        XCTAssertEqual(StudyPracticeScope(owner: "a", institution: "u", group: "g", lesson: "k"), PracticeScope.lesson("k", owner: "a", institution: "u", group: "g"))
        XCTAssertNotEqual(own.draftKey, lesson.draftKey)
    }

    func testMaterialTextKeepsParagraphsAndQuizScoreIsRounded() {
        let text = PracticeMaterial.plainText("<p>Первый <b>абзац</b>.</p><ul><li>пункт&nbsp;1</li><li>пункт 2</li></ul>")
        XCTAssertEqual(text, "Первый абзац.\nпункт 1\nпункт 2")
        XCTAssertEqual(PracticeMaterial.title(for: "\n\nТема:  Пределы функции\nостальной текст"), "Пределы функции")
        XCTAssertEqual(QuizRecord(id: "1", date: .timoraNow, total: 7, correct: 5, seconds: 3).score, 71)
    }

    // MARK: Путь студента на демо-данных

    @MainActor
    func testDemoWalkFromFeedToPublishAndQuizHistory() async throws {
        let store = PracticeStore.shared
        store.useDemo()
        defer { store.forget() }
        await store.loadFeed(force: false)
        XCTAssertEqual(store.feed.count, 3)
        XCTAssertEqual(store.feed.filter(\.personal).count, 2)
        XCTAssertTrue(store.feed.filter(\.personal).allSatisfy(\.mine))

        let terms = try await store.deck("demo-deck-2", scope: .own(owner: "demo"))
        XCTAssertEqual(terms.cards?.count, 6)
        do {
            _ = try await store.deck("nope", scope: .own(owner: "demo"))
            XCTFail("несуществующий набор должен дать ошибку")
        } catch {
            XCTAssertTrue(error is PracticeError)
        }

        try await store.publish(id: "0123456789abcdef0123456789abcdef", title: "Мой набор",
                                cards: deck, scope: .own(owner: "demo"))
        XCTAssertEqual(store.feed.count, 4)
        XCTAssertTrue(store.feed.contains { $0.id == "0123456789abcdef0123456789abcdef" && $0.mine && $0.personal })
        try await store.remove("0123456789abcdef0123456789abcdef", scope: .own(owner: "demo"))
        XCTAssertEqual(store.feed.count, 3)

        let lesson = try await store.decks(in: .lesson("2026-12-04|10:00|English", owner: "demo", institution: "d", group: "d"))
        XCTAssertEqual(lesson.map(\.id), ["demo-deck-1"])
        let own = try await store.decks(in: .own(owner: "demo"))
        XCTAssertEqual(own.count, 2)
        XCTAssertTrue(own.allSatisfy(\.personal))

        let questions = try await store.generateQuiz(text: "конспект", count: 5)
        XCTAssertEqual(questions.count, 5)
        XCTAssertTrue(questions.allSatisfy(\.isValid))
        let cards = try await store.generateCards(text: "конспект", count: 12, topic: "")
        XCTAssertEqual(cards.count, 12)

        store.recordQuiz(total: 10, correct: 8, seconds: 95, title: "Пределы")
        XCTAssertEqual(store.quizHistory.first?.score, 80)
        for index in 0..<60 { store.recordQuiz(total: 5, correct: index % 5, seconds: 10, title: "") }
        XCTAssertEqual(store.quizHistory.count, PracticeStore.historyLimit)
        store.clearQuizHistory()
        XCTAssertTrue(store.quizHistory.isEmpty)
    }

    @MainActor
    func testChangeKeepsRepetitionScheduleAndStarredTerms() {
        let store = PracticeStore.shared
        defer { store.forget() }
        store.change("deck-x") { progress in
            ReviewPlan.record(true, PracticeCard(word: "а", translation: "б"), &progress, now: .timoraNow)
            progress.starred = ["а"]
        }
        XCTAssertEqual(ReviewPlan.state(PracticeCard(word: "а", translation: "б"), store.progress(for: "deck-x")).box, 1)
        XCTAssertTrue(store.progress(for: "deck-x").starred.contains("а"))
    }
}

extension PracticeTests {
    func testDifferentMeaningsKeepSeparateProgressAndStars() {
        let vegetable = PracticeCard(word: "лук", translation: "овощ")
        let weapon = PracticeCard(word: "лук", translation: "оружие")
        var board = LearnBoard()
        board.answered(vegetable, known: true)
        board.answered(vegetable, known: true)
        XCTAssertTrue(board.isDone(vegetable))
        XCTAssertFalse(board.isDone(weapon))
        var progress = DeckProgress()
        progress.starred.insert(weapon.studyKey)
        ReviewPlan.record(true, vegetable, &progress, now: now)
        XCTAssertEqual(ReviewPlan.state(weapon, progress).box, 0)
        var options = StudyOptions()
        options.starredOnly = true
        XCTAssertEqual(StudyEngine.cards([vegetable, weapon], options: options, progress: progress), [weapon])
    }

    func testFalsePromptDoesNotUseASecondValidMeaning() throws {
        let vegetable = PracticeCard(word: "лук", translation: "овощ")
        let weapon = PracticeCard(word: "лук", translation: "оружие")
        let crossbow = PracticeCard(word: "арбалет", translation: "оружие")
        let fruit = PracticeCard(word: "яблоко", translation: "фрукт")
        let result = try XCTUnwrap(StudyEngine.trueFalse(for: vegetable, in: [vegetable, weapon, crossbow, fruit], truth: false))
        XCTAssertEqual(result.prompt, "лук — фрукт")
    }

    func testTypedMathRetainsMeaningOfOperatorsAndFractions() {
        XCTAssertFalse(StudyEngine.isAccepted("3", "−3"))
        XCTAssertFalse(StudyEngine.isAccepted("3", "3/8"))
        XCTAssertFalse(StudyEngine.isAccepted("x-1", "x+1"))
        XCTAssertFalse(StudyEngine.isAccepted("a", "a/b"))
        XCTAssertFalse(StudyEngine.isAccepted("x", "−x"))
        XCTAssertTrue(StudyEngine.isAccepted("a / b", "a/b"))
        XCTAssertTrue(StudyEngine.isAccepted("− 3", "-3"))
        XCTAssertTrue(StudyEngine.isAccepted("3 / 8", "3/8"))
    }

    func testFactQuestionCountIsPreservedWithOneCard() {
        var options = StudyOptions()
        options.choice = 0
        options.typed = 0
        options.trueFalse = 4
        XCTAssertEqual(StudyEngine.test(from: Array(deck.prefix(1)), options: options).count, 4)
    }
}

// MARK: — Аудит 17.12

extension PracticeTests {
    /// IOS-065: повтор ошибок — не полный тест, в историю он не пишется, даже если по числу
    /// вопросов совпал с исходным проходом; полный тест пишется с верным счётом.
    func testQuizErrorRepeatIsNotWrittenToHistory() {
        let round = (0..<10).map { PracticeQuestion(prompt: "Вопрос \($0)", options: ["а", "б", "в", "г"], correct: 0) }
        // Повтор ошибок: все ответы неверны — длина совпадает с исходным тестом, записи быть не должно.
        XCTAssertNil(QuizPracticeView.quizRecord(correct: 0, round: round, recordsResult: false, seconds: 40, title: "Тема"))
        // Пустой проход историю тоже не пополняет.
        XCTAssertNil(QuizPracticeView.quizRecord(correct: 0, round: [], recordsResult: true, seconds: 1, title: "Тема"))
        let full = QuizPracticeView.quizRecord(correct: 8, round: round, recordsResult: true, seconds: 95, title: "Пределы")
        XCTAssertEqual(full?.total, 10)
        XCTAssertEqual(full?.correct, 8)
        XCTAssertEqual(full?.score, 80)
        XCTAssertEqual(full?.seconds, 95)
        XCTAssertEqual(full?.title, "Пределы")
    }

    /// IOS-066: секунды теста считаются по монотонным ContinuousClock (а не по Date) и не бывают отрицательными.
    func testQuizSecondsCountedByMonotonicClock() {
        let start = ContinuousClock.now
        XCTAssertEqual(QuizPracticeView.elapsedSeconds(since: start, now: start), 0)
        XCTAssertEqual(QuizPracticeView.elapsedSeconds(since: start, now: start.advanced(by: .seconds(95))), 95)
        // Даже перепутанный порядок моментов не выдаёт отрицательных секунд.
        XCTAssertEqual(QuizPracticeView.elapsedSeconds(since: start.advanced(by: .seconds(95)), now: start), 0)
    }

    /// IOS-067: правка карточки применяется к точной строке списка — у двух одинаковых карточек
    /// меняется та, из строки которой открыли редактор, а не первая похожая.
    func testEditorAppliesTheEditToTheExactRow() {
        let cards = [PracticeCard(word: "лук", translation: "овощ"), PracticeCard(word: "лук", translation: "овощ")]
        let result = DeckEditorView.applying(CardEditTarget(card: cards[1], index: 1),
                                             updated: PracticeCard(word: "лук", translation: "луковица"), to: cards)
        XCTAssertEqual(result[0].translation, "овощ")
        XCTAssertEqual(result[1].translation, "луковица")
        // Индекс вне списка ничего не меняет.
        XCTAssertEqual(DeckEditorView.applying(CardEditTarget(card: cards[0], index: 9),
                                               updated: PracticeCard(word: "х", translation: "х"), to: cards), cards)
    }
}
