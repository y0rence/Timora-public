import XCTest
@testable import UniqIOS

/// Mind: вопрос теста для наставника, ссылки, вкладка в панели и демо-режим без сети.
@MainActor
final class MindTests: XCTestCase {
    // Разметка как в ЭИОС: текст вопроса — в .m-qtext, варианты — подписи полей в .m-answer.
    private let choice = """
    <div class="m-que m-multichoice"><div class="m-qtext"><p>Чему равен предел sin&nbsp;x / x при x → 0?</p></div>\
    <div class="m-ablock"><div class="m-prompt">Выберите один ответ.</div><div class="m-answer">\
    <div class="m-r0"><input type="radio" id="q1:1_choice0" name="q1:1_answer" value="0">\
    <label for="q1:1_choice0">0</label></div>\
    <div class="m-r1"><input type="radio" name="q1:1_answer" value="1"><label for="q1:1_choice1">1</label></div>\
    <div class="m-r2"><input type="radio" name="q1:1_answer" value="2"><label for="q1:1_choice2"><b>∞</b></label></div>\
    <input type="hidden" name="q1:1_:sequencecheck" value="1"></div></div></div>
    """
    private let typed = """
    <div class="m-que m-shortanswer"><div class="m-qtext"><p>Запишите предел (1 + 1/n)<sup>n</sup> при n → ∞.</p></div>\
    <div class="m-ablock"><div class="m-answer"><input type="text" name="q3:1_answer" value="">\
    <input type="hidden" name="q3:1_:sequencecheck" value="1"></div></div></div>
    """
    private let gap = """
    <div class="m-que m-gapselect"><div class="m-qtext"><p>Функция непрерывна в точке, если предел \
    <select name="q4:1_p1"><option value="">…</option><option value="1">слева</option>\
    <option value="2">справа</option></select> равен значению функции в этой точке.</p></div>\
    <input type="hidden" name="q4:1_:sequencecheck" value="1"></div>
    """

    // MARK: Вопрос для наставника

    func testChoiceQuestionGivesTextWithInstructionAndOptionLabels() {
        let request = MindTutorQuestion.make(from: choice)
        XCTAssertEqual(request.question, "Чему равен предел sin x / x при x → 0?\nВыберите один ответ.")
        XCTAssertEqual(request.options, ["0", "1", "∞"])
    }

    func testFreeAnswerQuestionHasNoOptions() {
        let request = MindTutorQuestion.make(from: typed)
        XCTAssertEqual(request.question, "Запишите предел (1 + 1/n)n при n → ∞.")
        XCTAssertEqual(request.options, [])
    }

    func testDropdownLeavesTheQuestionAndBecomesOptions() {
        let request = MindTutorQuestion.make(from: gap)
        XCTAssertEqual(request.question, "Функция непрерывна в точке, если предел […] равен значению функции в этой точке.")
        XCTAssertEqual(request.options, ["слева", "справа"])           // пустой «…» — приглашение, а не вариант
    }

    func testQuestionTextSurvivesNestedBlocksAndUnknownMarkup() {
        let nested = "<div class=\"m-qtext\"><div class=\"table\"><p>Дано:<b>x</b> &gt; 0</p></div><p>Найдите x.</p></div>"
            + "<div class=\"m-ablock\">не часть вопроса</div>"
        XCTAssertEqual(MindTutorQuestion.make(from: nested).question, "Дано:x > 0\nНайдите x.")
        // Разметки Moodle нет (другой вуз, свой движок) — наставнику уходит весь вопрос.
        let plain = MindTutorQuestion.make(from: "<p>Что такое <b>интеграл</b>?</p>")
        XCTAssertEqual(plain.question, "Что такое интеграл?")
        XCTAssertEqual(plain.options, [])
    }

    func testLongQuestionIsCutToTheServerLimit() {
        let request = MindTutorQuestion.make(from: "<div class=\"m-qtext\"><p>" + String(repeating: "а", count: 5_000) + "</p></div>")
        XCTAssertEqual(request.question.count, 4_000)
        let manyOptions = (1...60).map { "<label for=\"c\($0)\">вариант \($0)</label>" }.joined()
        XCTAssertEqual(MindTutorQuestion.make(from: "<p>вопрос</p>" + manyOptions).options.count, 40)
    }

    // MARK: Ссылки и вкладка

    func testMindLinkOpensTheTabWhileOldAiLinkStaysOnHome() {
        let router = TimoraRouter()
        router.handle(URL(string: "timora://mind")!)
        XCTAssertEqual(router.tab, .mind)
        router.handle(URL(string: "timora://tab/mind")!)
        XCTAssertEqual(router.tab, .mind)
        router.handle(URL(string: "timora://ai")!)
        XCTAssertEqual(router.tab, .home)                    // раздела Timora AI больше нет
    }

    func testMindSitsBeforeProfileOnlyWhenEnabled() {
        let defaults = UserDefaults.standard
        let persistent = Bundle.main.bundleIdentifier.flatMap { defaults.persistentDomain(forName: $0) } ?? [:]
        let flags = ["feature.mind", "feature.mindTutor"]
        defer {
            for key in flags { defaults.set(persistent[key], forKey: key) }
        }
        let store = AppStore(api: StubAPI())
        store.setMindEnabled(false)
        XCTAssertEqual(store.visibleTabs, [.home, .schedule, .study, .profile])
        store.setMindEnabled(true)
        XCTAssertEqual(store.visibleTabs, [.home, .schedule, .study, .mind, .profile])
        store.setMindTutorEnabled(true)
        XCTAssertTrue(store.mindTutorEnabled)
        store.setMindEnabled(false)
        XCTAssertFalse(store.mindTutorEnabled)                // без вкладки Mind подсказок в тестах нет
        XCTAssertFalse(store.visibleTabs.contains(.mind))
        store.setMindTutorEnabled(true)
        XCTAssertFalse(store.mindTutorEnabled)                // подсказки не включаются раньше самой Mind
    }

    // MARK: Демо без сети

    func testDebugScreenAnswersWithoutNetwork() async throws {
        let store = MindStore(storesHistory: false)
        store.useDemo()
        defer { store.forgetDemo() }
        XCTAssertTrue(store.isDemo)
        XCTAssertEqual(store.models.map(\.title), ["Haiku 5.5", "Gemini Flash", "Qwen"])
        XCTAssertEqual(store.messages.count, 4)               // диалог первого экрана
        XCTAssertEqual(store.limits.shortTitle, "осталось 3")
        store.choose("qwen3.8-max")

        store.send("  Сколько будет 2 × 2?  ")
        XCTAssertEqual(store.messages.count, 6)
        XCTAssertEqual(store.messages[4].text, "Сколько будет 2 × 2?")
        // Ответ идёт по словам, как настоящий стрим: ждём, пока начнётся и закончится.
        for _ in 0..<50 where !store.isStreaming { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(store.isStreaming)
        for _ in 0..<200 where store.isStreaming { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(store.isStreaming)
        XCTAssertEqual(store.messages.last?.model, "qwen3.8-max")
        XCTAssertTrue(store.messages.last?.text.hasPrefix("Это демо") == true)
        let hint = try await store.tutor(question: "Чему равен предел?", options: ["0", "1"], about: "Математика")
        XCTAssertTrue(hint.contains("демо"))
    }

    func testDebugScreenEndsWhereTheRealChatWas() {
        let store = MindStore(storesHistory: false)
        store.useDemo(history: false)
        XCTAssertTrue(store.messages.isEmpty)                 // `/welcome` — первый экран без диалога
        XCTAssertTrue(store.isDemo)
        store.forgetDemo()
        XCTAssertFalse(store.isDemo)
        XCTAssertTrue(store.models.isEmpty)
        XCTAssertEqual(store.limits, .full)
    }

    func testModelTitlesAndLimitCaptions() {
        XCTAssertEqual(MindModel(id: "china-haiku-4-5", cost: 1).title, "Haiku 5.5")
        XCTAssertEqual(MindModel(id: "gemini-3.8-flash", cost: 2).title, "Gemini Flash")
        XCTAssertEqual(MindModel(id: "qwen3.8-max", cost: 1).title, "Qwen")
        XCTAssertEqual(MindModel(id: "some-model", cost: 1).title, "some-model")
        XCTAssertEqual(MindModel(id: "qwen3.8-max", cost: 2).costTitle, "2 вопроса")
        XCTAssertNil(MindModel(id: "qwen3.8-max", cost: 1).costTitle)
        XCTAssertEqual(MindLimits(used: 3, limit: 5, remaining: 2).shortTitle, "осталось 2")
        XCTAssertEqual(MindLimits(used: 4, limit: 5, remaining: 1).shortTitle, "последний вопрос")
        XCTAssertEqual(MindLimits(used: 5, limit: 5, remaining: 0, resetInSeconds: 3 * 3600 + 100).shortTitle,
                       "обновится через 4 часа")
        XCTAssertEqual(MindLimits(used: 5, limit: 5, remaining: 0, resetInSeconds: 21 * 3600).shortTitle,
                       "обновится через 21 час")
    }

    func testSendReservesReplyAndClearCancelsItBeforeAnotherSend() async throws {
        let store = MindStore(storesHistory: false)
        store.useDemo(history: false)
        XCTAssertTrue(store.send("Первый вопрос"))
        XCTAssertTrue(store.isStreaming)
        XCTAssertFalse(store.send("Лишний вопрос"))
        XCTAssertEqual(store.messages.count, 2)
        store.clearChat()
        XCTAssertTrue(store.send("Второй вопрос"))
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(store.messages.first?.text, "Второй вопрос")
        XCTAssertTrue(store.isStreaming)
        store.stop()
        XCTAssertFalse(store.isStreaming)
        XCTAssertEqual(store.messages.last?.text, "Ответ остановлен.")
    }

    func testHistoryMatchesServerAndExcludesFailureBubbles() {
        let store = MindStore(storesHistory: false)
        store.useDemo()
        let previous = store.messages.last?.text
        XCTAssertTrue(store.send("Ещё один вопрос", isVoice: true))
        store.stop()
        let history = store.recentHistory()
        XCTAssertEqual(history.last, ["role": "user", "text": "Ещё один вопрос"])
        XCTAssertTrue(store.messages[4].isVoice)
        XCTAssertTrue(history.contains { $0["role"] == "assistant" && $0["text"] == previous })
        XCTAssertFalse(history.contains { $0["text"] == "Ответ остановлен." })
    }

    func testAnswerFormattingPreservesMarkdownParagraphsAndCodeIndentation() {
        let fence = String(repeating: "\u{0060}", count: 3)
        let answer = "# Интегралы\nРазберите **пример**.\n\n" + fence + "swift\n"
            + "let x = 1\n    print(x)\n" + fence + "\n\nПроверьте ответ."
        XCTAssertEqual(MindAnswerBlock.split(answer), [
            .init(text: "Интегралы", kind: .heading),
            .init(text: "Разберите **пример**.", kind: .paragraph),
            .init(text: "let x = 1\n    print(x)", kind: .code, language: "swift"),
            .init(text: "Проверьте ответ.", kind: .paragraph),
        ])
    }

    func testFormulaBlocksStaySeparateFromCodeAndRejectDeepNesting() {
        let fence = String(repeating: "\u{0060}", count: 3)
        let answer = #"Формула"# + "\n$$\\frac{1}{x}$$\n"
            + fence + "python\nprint('$$x$$')\n" + fence
        XCTAssertEqual(MindAnswerBlock.split(answer), [
            .init(text: "Формула", kind: .paragraph),
            .init(text: #"\frac{1}{x}"#, kind: .formula),
            .init(text: "print('$$x$$')", kind: .code, language: "python")
        ])
        XCTAssertTrue(MindAnswerBlock.canRenderFormula(#"\sqrt{2}+\alpha"#))
        XCTAssertFalse(MindAnswerBlock.canRenderFormula(String(repeating: "{", count: 20)))
        XCTAssertFalse(MindAnswerBlock.canRenderFormula(String(repeating: "x", count: 2_000)))
    }

    func testStreamEventsAndErrors() {
        XCTAssertEqual(MindStreamEvent(line: #"data: {"delta":"Привет"}"#), .delta("Привет"))
        XCTAssertEqual(MindStreamEvent(line: #"data: {"error":"limit"}"#), .failure(429))
        XCTAssertEqual(MindStreamEvent(line: #"data: {"error":"upstream"}"#), .failure(502))
        XCTAssertEqual(MindStreamEvent(line: #"data: {"error":"length"}"#), .failure(206))
        XCTAssertEqual(MindStreamEvent(line: "data: [DONE]"), .done)
        XCTAssertNil(MindStreamEvent(line: ": heartbeat"))
    }

    func testOversizedFileIsRejectedBeforeEncoding() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(MindAttachments.maxFileBytes + 1))
        try file.close()
        XCTAssertThrowsError(try MindAttachments.file(url)) { error in
            guard case MindAttachments.ImportError.tooLarge = error else {
                return XCTFail("Expected size error: \(error)")
            }
        }
    }

    /// Ключи уже терялись при переформатировании plist: без них iOS закрывает приложение у микрофона.
    func testVoicePermissionsAreExplainedToTheUser() {
        XCTAssertNotNil(Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription"))
        XCTAssertNotNil(Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription"))
    }
}

extension MindTests {
    func testSSELineLimitRejectsBeforeReceivingNewline() throws {
        var line = MindStreamLine(limit: 4)
        for byte in "test".utf8 { XCTAssertNil(try line.consume(byte)) }
        XCTAssertThrowsError(try line.consume(97))
        XCTAssertEqual(try line.consume(10), "test")
        for byte in "ok\r".utf8 { XCTAssertNil(try line.consume(byte)) }
        XCTAssertEqual(try line.consume(10), "ok")
    }
}

extension MindTests {
    func testPhotoFromFilesIsReencodedAsAnImage() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 16)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 24, height: 16))
        }
        try XCTUnwrap(image.pngData()).write(to: url)
        let draft = try MindAttachments.file(url)
        XCTAssertTrue(draft.isImage)
        XCTAssertEqual(draft.mime, "image/jpeg")
        XCTAssertTrue(draft.data.hasPrefix("data:image/jpeg;base64,"))
    }
}

// MARK: — Аудит 17.12

import AVFoundation
import Speech

/// Результат распознавания в тестах считается не по реальным долям секунды, а по счётчику вызовов.
private final class MindAuditCounter: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var value = 0
    func bump() { lock.withLock { value += 1 } }
}

/// Фейк распознавателя: результаты диктовки тест выдаёт сам — ни микрофона, ни Speech не нужно.
private final class MindStubRecognizer: MindSpeechRecognizing {
    var isAvailable = true
    var supportsOnDeviceRecognition = true
    private(set) var requests: [SFSpeechAudioBufferRecognitionRequest] = []
    private var update: ((String?, Bool, Bool) -> Void)?

    func recognitionTask(with request: SFSpeechAudioBufferRecognitionRequest,
                         onUpdate: @escaping @Sendable (String?, Bool, Bool) -> Void) -> MindSpeechTask {
        requests.append(request)
        update = { text, isFinal, failed in onUpdate(text, isFinal, failed) }
        return MindStubTask()
    }

    /// Результат распознавания — как будто пришёл колбэк от Speech.
    func deliver(_ text: String?, isFinal: Bool = false, failed: Bool = false) {
        update?(text, isFinal, failed)
    }
}

private final class MindStubTask: MindSpeechTask {
    func cancel() {}
}

/// Фейковое аудио: сессия и движок не трогаются, буферы не идут.
private final class MindStubAudio: MindAudioRecording {
    private(set) var captureStarted = false
    func activate() throws {}
    func startCapture(request: SFSpeechAudioBufferRecognitionRequest,
                      onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws { captureStarted = true }
    func stopCapture() -> Bool { defer { captureStarted = false }; return captureStarted }
    func deactivate() {}
}

/// Локальный сетевой стаб (как MockURLProtocol в TimoraRegressionTests, но свой для этого файла).
private final class MindStubURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw URLError(.badServerResponse) }
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}

extension MindTests {
    /// MindStore с перехваченной сетью: всё, что уходит на сервер, отвечает стаб.
    private func stubbedStore(_ handler: @escaping (URLRequest) throws -> (Int, Data)) -> MindStore {
        MindStubURLProtocol.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MindStubURLProtocol.self]
        let client = TimoraAppClient(session: URLSession(configuration: configuration))
        return MindStore(client: client, storesHistory: false)
    }

    private func stopStubbing() {
        MindStubURLProtocol.handler = nil
        SessionToken.clear()
    }

    /// Рекордер с фейковыми Speech и аудио: разрешение выдано, микрофон не нужен.
    private func stubRecorder() -> (MindVoiceRecorder, MindStubRecognizer, MindStubAudio) {
        let recorder = MindVoiceRecorder()
        let recognizer = MindStubRecognizer()
        let audio = MindStubAudio()
        recorder.permissionProbe = { _ in nil }
        recorder.recognizerFactory = { _ in recognizer }
        recorder.audioProvider = { audio }
        return (recorder, recognizer, audio)
    }

    private func wait(_ condition: @autoclosure () -> Bool, timeout: TimeInterval = 3) async throws {
        for _ in 0..<Int(timeout * 100) where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: IOS-035 — буфер стрима

    /// IOS-035: если модель замолчала, отложенная задача сбрасывает буфер без нового события,
    /// а хвост при ошибке или завершении не теряется.
    func testStreamBufferFlushesAccumulatedTextWhileTheModelIsSilent() {
        let t0 = ContinuousClock().now
        var buffer = MindStreamBuffer()
        XCTAssertEqual(buffer.receive("Первая", now: t0), "Первая")            // первая дельта — сразу на экран
        XCTAssertEqual(buffer.receive("вторая", now: t0.advanced(by: .milliseconds(10))), nil)   // копим в окне
        XCTAssertEqual(buffer.receive("третья", now: t0.advanced(by: .milliseconds(20))), nil)
        XCTAssertEqual(buffer.flushIfDue(now: t0.advanced(by: .milliseconds(109))), nil)         // окно ещё открыто
        // Тишина: сброс по расписанию, без очередного события.
        XCTAssertEqual(buffer.flushIfDue(now: t0.advanced(by: .milliseconds(110))), "втораятретья")
        XCTAssertEqual(buffer.receive("четвёртая", now: t0.advanced(by: .milliseconds(115))), nil) // новое окно
        XCTAssertEqual(buffer.finish(), "четвёртая")                            // хвост при завершении не теряем
        XCTAssertEqual(buffer.finish(), nil)
        XCTAssertEqual(buffer.receive("", now: t0), nil)                        // пустая дельта ничего не меняет
    }

    /// IOS-035: дельта, пришедшая после истечения окна, сбрасывает накопленное этим же событием.
    func testStreamBufferDropsAccumulationWhenAnEventArrivesAfterTheWindow() {
        let now = ContinuousClock().now
        var buffer = MindStreamBuffer()
        XCTAssertEqual(buffer.receive("раз", now: now), "раз")
        XCTAssertEqual(buffer.receive("два", now: now.advanced(by: .milliseconds(150))), nil)
        XCTAssertEqual(buffer.flushIfDue(now: now.advanced(by: .milliseconds(200))), nil)
        XCTAssertEqual(buffer.receive("три", now: now.advanced(by: .milliseconds(260))), "дватри")
    }

    // MARK: IOS-036 — устаревший запрет лимита

    /// IOS-036: после истечения окна запрет лимита снимается без успешного обновления —
    /// и явным «прошедшим временем», а пока окно живо, сбой обновления запрет не трогает.
    func testExpiredLimitWindowClearsTheStaleBlockWithoutASuccessfulRefresh() async throws {
        var limitsFailing = false
        let store = stubbedStore { request in
            if request.url?.path == "/api/ai/limits" {
                if limitsFailing { return (500, Data("{\"detail\":\"down\"}".utf8)) }
                return (200, Data("{\"used\":5,\"limit\":5,\"remaining\":0,\"resetInSeconds\":3600,\"bonus\":0}".utf8))
            }
            if request.url?.path == "/health" { return (200, Data("{\"ok\":true}".utf8)) }
            return (200, Data("{\"token\":\"mind-stub-session\"}".utf8))
        }
        defer { stopStubbing() }
        await store.refreshLimit()
        XCTAssertTrue(store.outOfQuestions, "сервер сказал: вопросы кончились")
        XCTAssertEqual(store.limits.remaining, 0)
        // Окно ещё не истекло: сбой обновления запрет не снимает.
        limitsFailing = true
        await store.refreshLimit()
        XCTAssertTrue(store.outOfQuestions)
        // Окно истекло («прошли» два часа): устаревший запрет снят, счётчик вернулся к полному.
        store.clearExpiredLimit(now: ContinuousClock().now.advanced(by: .seconds(2 * 3600)))
        XCTAssertFalse(store.outOfQuestions, "истекшее окно снимает запрет")
        XCTAssertEqual(store.limits, .full)
    }

    // MARK: IOS-037 — ошибка загрузки моделей объясняется

    /// IOS-037: неудача первого списка моделей объясняется на экране плашкой и снимается
    /// успешной загрузкой при повторе.
    func testCapabilitiesFailureIsExplainedAndClearedByARetry() async throws {
        var capabilitiesHealthy = false
        let store = stubbedStore { request in
            if request.url?.path == "/api/ai/capabilities" {
                if capabilitiesHealthy {
                    return (200, Data("{\"enabled\":true,\"models\":[\"claude-haiku-5-5\"],\"modelCosts\":{\"claude-haiku-5-5\":1}}".utf8))
                }
                return (500, Data("{\"detail\":\"down\"}".utf8))
            }
            if request.url?.path == "/api/ai/limits" {
                return (200, Data("{\"used\":1,\"limit\":5,\"remaining\":4,\"resetInSeconds\":3600,\"bonus\":0}".utf8))
            }
            if request.url?.path == "/health" { return (200, Data("{\"ok\":true}".utf8)) }
            return (200, Data("{\"token\":\"mind-stub-session\"}".utf8))
        }
        defer { stopStubbing() }
        await store.loadCapabilities()
        XCTAssertEqual(store.capabilityError, "Не удалось загрузить список моделей")
        XCTAssertTrue(store.models.isEmpty)
        XCTAssertTrue(store.serviceEnabled)
        // «Повторить»: модели загрузились — плашка уходит, выбор выставлен.
        capabilitiesHealthy = true
        await store.loadCapabilities()
        XCTAssertEqual(store.capabilityError, "")
        XCTAssertEqual(store.models.map(\.id), ["claude-haiku-5-5"])
        XCTAssertEqual(store.selectedModel, "claude-haiku-5-5")
    }

    // MARK: IOS-038 — хвост длинного ответа в истории

    /// IOS-038: в историю уточнений длинный текст попадает началом и концом — итог
    /// (например, код в конце ответа) не теряется, а объём остаётся ограниченным.
    func testHistoryExcerptOfALongTextKeepsBothHeadAndTail() throws {
        let store = MindStore(storesHistory: false)
        store.useDemo(history: false)
        defer { store.forgetDemo() }
        XCTAssertTrue(store.send(String(repeating: "x", count: 3_000) + "ХВОСТ"))
        store.stop()
        let history = store.recentHistory()
        let excerpt = try XCTUnwrap(history.last?["text"], "вопрос должен попасть в историю")
        XCTAssertTrue(excerpt.hasPrefix("xxx"))
        XCTAssertTrue(excerpt.contains("\n…\n"), "граница усечения видна модели")
        XCTAssertTrue(excerpt.contains("ХВОСТ"), "конец длинного текста доходит до модели")
        XCTAssertLessThanOrEqual(excerpt.count, 2_000)
    }

    // MARK: IOS-039 — история по владельцу аккаунта

    /// IOS-039: кеш истории живёт в пространстве владельца — у каждого аккаунта свой ключ,
    /// без аккаунта кеша нет, а смена владельца начинается с пустого чата.
    func testHistoryNamespaceIsOwnedByTheAccountAndSwitchingOwnersResetsTheChat() {
        XCTAssertNil(MindStore.historyNamespace(for: nil), "без аккаунта кеша нет")
        XCTAssertNotEqual(MindStore.historyNamespace(for: "acc-1"), MindStore.historyNamespace(for: "acc-2"))
        XCTAssertTrue(MindStore.historyNamespace(for: "acc-1")?.hasPrefix("mind-") == true)

        let store = MindStore()
        defer { store.forget() }
        store.configureHistory(accountID: "acc-1")
        store.useDemo()
        XCTAssertEqual(store.messages.count, 4)
        // Другой владелец: чужой диалог не виден.
        store.configureHistory(accountID: "acc-2")
        XCTAssertTrue(store.messages.isEmpty, "другой владелец начинает с пустого чата")
    }

    // MARK: IOS-040 — фото не материализуется в полном размере

    /// IOS-040: фото из галереи декодируется сразу урезанным — до модели и в память
    /// доходит не больше 1600 пикселей по большей стороне.
    func testPhotoFromGalleryIsDownsampledBeforeMaterialisation() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 3200, height: 2000), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 3200, height: 2000))
        }
        try XCTUnwrap(image.pngData()).write(to: url)
        let draft = try MindAttachments.image(from: url)
        XCTAssertEqual(draft.mime, "image/jpeg")
        XCTAssertTrue(draft.data.hasPrefix("data:image/jpeg;base64,"))
        let encoded = try XCTUnwrap(Data(base64Encoded: String(draft.data.dropFirst("data:image/jpeg;base64,".count))))
        let decoded = try XCTUnwrap(UIImage(data: encoded))
        let longest = max(decoded.size.width * decoded.scale, decoded.size.height * decoded.scale)
        XCTAssertLessThanOrEqual(longest, 1600, "фото не материализуется в полном размере")
        // Честная оговорка: пик памяти — свойство процесса, юнит-тестом фиксируется только выходная граница;
        // сам путь PhotosPicker (loadTransferable) проверяется UI-тестом на устройстве.
    }

    // MARK: IOS-042 — белорусская локаль диктовки

    /// IOS-042: белорусский интерфейс запрашивает распознавание в be-BY, остальные — прежние локали.
    func testRecognitionLocaleMatchesInterfaceLanguage() {
        XCTAssertEqual(MindVoiceRecorder.recognitionLocale(for: "be"), Locale(identifier: "be-BY"))
        XCTAssertEqual(MindVoiceRecorder.recognitionLocale(for: "en"), Locale(identifier: "en-US"))
        XCTAssertEqual(MindVoiceRecorder.recognitionLocale(for: "kk"), Locale(identifier: "kk-KZ"))
        XCTAssertEqual(MindVoiceRecorder.recognitionLocale(for: "hi"), Locale(identifier: "hi-IN"))
        XCTAssertEqual(MindVoiceRecorder.recognitionLocale(for: "zh"), Locale(identifier: "zh-CN"))
        XCTAssertEqual(MindVoiceRecorder.recognitionLocale(for: "ru"), Locale(identifier: "ru-RU"))
        XCTAssertEqual(MindVoiceRecorder.recognitionLocale(for: "de"), Locale(identifier: "ru-RU"))  // незнакомый — fallback
    }

    // MARK: IOS-043 — повтор через сервис Apple

    /// IOS-043: по умолчанию распознавание только на устройстве; после сбоя локального режима —
    /// понятная ошибка и явный повтор через сервис Apple, который снимает требование локального режима.
    /// Сам результат сетевого распознавания Apple проверяется только на устройстве — симулятор его не даёт.
    func testLocalSpeechFailureOffersExplicitAppleServiceRetry() async throws {
        let (recorder, recognizer, _) = stubRecorder()
        await recorder.start()
        XCTAssertTrue(recorder.isRecording)
        let request = try XCTUnwrap(recognizer.requests.last)
        XCTAssertTrue(request.requiresOnDeviceRecognition, "по умолчанию — локальный режим")
        // Локальное распознавание прервалось — пользователю объясняют и предлагают повтор.
        recognizer.deliver(nil, failed: true)
        try await wait(recorder.offersNetworkRetry)
        XCTAssertTrue(recorder.offersNetworkRetry)
        XCTAssertTrue(recorder.error?.contains("сервис Apple") == true)
        XCTAssertFalse(recorder.isRecording)
        // Явный повтор через сетевой сервис: требование локального режима снято.
        await recorder.start(allowNetwork: true)
        let retry = try XCTUnwrap(recognizer.requests.last)
        XCTAssertFalse(retry.requiresOnDeviceRecognition)
        XCTAssertFalse(recorder.offersNetworkRetry, "при новом старте подсказка сбрасывается")
        // Чистое решение того же выбора режима.
        XCTAssertTrue(MindVoiceRecorder.requiresOnDevice(supportsOnDevice: true, allowNetwork: false))
        XCTAssertFalse(MindVoiceRecorder.requiresOnDevice(supportsOnDevice: true, allowNetwork: true))
        XCTAssertFalse(MindVoiceRecorder.requiresOnDevice(supportsOnDevice: false, allowNetwork: false))
        XCTAssertNil(MindVoiceRecorder.networkRetryHint(localOnly: false, failed: true))
        XCTAssertNil(MindVoiceRecorder.networkRetryHint(localOnly: true, failed: false))
        recorder.cancel()
    }

    // MARK: IOS-044 — поздняя финальная расшифровка

    /// IOS-044: финал, пришедший уже после остановки записи, попадает в текст,
    /// и окно ожидания не оставляет ложного предупреждения.
    func testFinalTranscriptArrivingAfterFinishIsAccepted() async throws {
        let (recorder, recognizer, _) = stubRecorder()
        recorder.finalizationTimeout = .milliseconds(300)
        await recorder.start()
        recognizer.deliver("частичный")
        try await wait(recorder.transcript == "частичный")
        recorder.finish()
        XCTAssertTrue(recorder.isFinishing)
        XCTAssertFalse(recorder.isRecording)
        // Финал пришёл после остановки: recordingID ещё жив — текст принимается.
        recognizer.deliver("полный текст", isFinal: true)
        try await wait(recorder.finishedTranscript == "полный текст")
        XCTAssertEqual(recorder.finishedTranscript, "полный текст")
        // Окно ожидания отменено финалом — предупреждения нет.
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertNil(recorder.error)
    }

    /// IOS-044: если финал не пришёл за окно ожидания, частичный текст сохраняется
    /// с предупреждением, а пустая расшифровка объясняется «Речь не распознана».
    func testFinalizationTimeoutKeepsPartialTranscriptAndExplainsItself() async throws {
        let (recorder, recognizer, _) = stubRecorder()
        recorder.finalizationTimeout = .milliseconds(300)
        await recorder.start()
        recognizer.deliver("частичный")
        try await wait(recorder.transcript == "частичный")
        recorder.finish()
        try await Task.sleep(for: .milliseconds(600))       // окно (300 мс) истекло без финала
        XCTAssertEqual(recorder.finishedTranscript, "частичный")
        XCTAssertTrue(recorder.error?.contains("Не удалось дождаться") == true)
        XCTAssertFalse(recorder.isFinishing)

        // Пустая расшифровка за окно ожидания — своё понятное сообщение.
        let (empty, _, _) = stubRecorder()
        empty.finalizationTimeout = .milliseconds(300)
        await empty.start()
        empty.finish()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(empty.finishedTranscript, "")
        XCTAssertEqual(empty.error, "Речь не распознана. Попробуйте ещё раз.")
    }

    // MARK: IOS-045 — таймер на монотонных часах

    /// IOS-045: длительность диктовки считается строго от монотонного источника (systemUptime),
    /// «назад во времени» она стать не может; 120 секунд — предел, запись заканчивается сама.
    func testDictationElapsedUsesTheInjectedMonotonicClock() async throws {
        let (recorder, _, _) = stubRecorder()
        var moment: TimeInterval = 1000
        recorder.uptime = { moment }
        await recorder.start()
        let id = try XCTUnwrap(recorder.recordingID)
        XCTAssertEqual(recorder.elapsed, 0)
        moment = 1005
        recorder.updateElapsed(id: id)
        XCTAssertEqual(recorder.elapsed, 5)
        moment = 1002
        recorder.updateElapsed(id: id)
        XCTAssertEqual(recorder.elapsed, 2)
        moment = 1125
        recorder.updateElapsed(id: id)
        XCTAssertEqual(recorder.elapsed, 125)
        XCTAssertFalse(recorder.isRecording, "120 секунд — предел: запись закончилась сама")
        XCTAssertTrue(recorder.isFinishing)
        recorder.cancel()
    }

    // MARK: IOS-046 — порог индикатора до задачи

    /// IOS-046: гейт индикатора пропускает не больше одного сэмпла за 75 мс — расчёт RMS
    /// и задача на MainActor создаются изредка, а не на каждый аудиобуфер.
    func testVoiceMeterGatePassesAtMostOneSamplePer75Milliseconds() {
        let gate = MindVoiceMeterGate()
        XCTAssertTrue(gate.shouldSample(at: 0))
        XCTAssertFalse(gate.shouldSample(at: 0.05))
        XCTAssertFalse(gate.shouldSample(at: 0.0749))
        XCTAssertTrue(gate.shouldSample(at: 0.075))
        XCTAssertFalse(gate.shouldSample(at: 0.08))
        // Из аудиоколбэков разных потоков задачу создаёт только первый, остальные молча пропускаются.
        let concurrent = MindVoiceMeterGate()
        let counter = MindAuditCounter()
        DispatchQueue.concurrentPerform(iterations: 16) { _ in
            if concurrent.shouldSample(at: 3.0) { counter.bump() }
        }
        XCTAssertEqual(counter.value, 1)
    }
}
