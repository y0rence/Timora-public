import Foundation
import CryptoKit
import UIKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - Модели

/// Модель Mind: сервер присылает id («claude-haiku-5-5»), человек видит короткое имя.
struct MindModel: Identifiable, Hashable {
    let id: String
    var cost: Int

    var title: String {
        let name = id.lowercased()
        if name.contains("haiku") { return "Haiku 5.5" }
        if name.contains("flash") { return "Gemini Flash" }
        if name.contains("qwen") { return "Qwen" }
        return id
    }

    /// Один вопрос может стоить не один зачёт (у части моделей двойной расход).
    var costTitle: String? { cost > 1 ? "2 вопроса" : nil }
}

/// Сообщение чата: свой вопрос или ответ Mind.
struct MindMessage: Codable, Identifiable, Hashable {
    var id: UUID
    enum Role: String, Codable { case user, mind }
    var role: Role
    var text: String
    var date = Date()
    var isVoice = false
    var model = ""
    var failed = false
    var attachments: [MindAttachment] = []

    init(id: UUID = UUID(), role: Role, text: String, date: Date = Date(), isVoice: Bool = false,
         model: String = "", failed: Bool = false, attachments: [MindAttachment] = []) {
        self.id = id
        self.role = role
        self.text = text
        self.date = date
        self.isVoice = isVoice
        self.model = model
        self.failed = failed
        self.attachments = attachments
    }

    private enum CodingKeys: String, CodingKey { case id, role, text, date, isVoice, model, failed, attachments }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        role = (try? c.decodeIfPresent(Role.self, forKey: .role)) ?? .mind
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? ""
        date = (try? c.decodeIfPresent(Date.self, forKey: .date)) ?? Date()
        isVoice = (try? c.decodeIfPresent(Bool.self, forKey: .isVoice)) ?? false
        model = (try? c.decodeIfPresent(String.self, forKey: .model)) ?? ""
        failed = (try? c.decodeIfPresent(Bool.self, forKey: .failed)) ?? false
        attachments = (try? c.decodeIfPresent([MindAttachment].self, forKey: .attachments)) ?? []
    }
}

/// Вложение в сообщении: в черновике — данные, в истории — только подпись.
struct MindAttachment: Codable, Hashable, Identifiable {
    var id: UUID
    var name: String
    var isImage: Bool
    var thumbnail: Data?

    init(id: UUID = UUID(), name: String, isImage: Bool, thumbnail: Data? = nil) {
        self.id = id
        self.name = name
        self.isImage = isImage
        self.thumbnail = thumbnail
    }
}

/// Черновик вложения, которое ещё только прикладывают к вопросу.
struct MindDraft: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let mime: String
    let isImage: Bool
    /// base64 картинки или файла — уходит на сервер.
    let data: String
    var thumbnail: UIImage?
}

/// Остаток вопросов: сервер ведёт счётчик на аккаунт (пять в день у всех).
struct MindLimits: Codable, Hashable {
    var used = 0
    var limit = 5
    var remaining = 5
    var resetInSeconds = 0
    var bonus = 0

    static let full = MindLimits()

    /// «Осталось 2», «последний», «счётчик обновится через 3 ч».
    var shortTitle: String {
        if remaining > 1 { return "осталось \(remaining)" }
        if remaining == 1 { return "последний вопрос" }
        guard resetInSeconds > 0 else { return "дневной лимит исчерпан" }
        let hours = max(1, (resetInSeconds + 3599) / 3600)
        return "обновится через \(hours) \(TimoraPlural.pick(hours, "час", "часа", "часов"))"
    }
}

// MARK: - Хранилище

/// Mind: чат с моделью через свой сервер (ключи — только там), история на устройстве,
/// лимит вопросов, выбор модели и подсказки в тестах ЭИОС.
@Observable
@MainActor
final class MindStore {
    static let shared = MindStore()
    static let historyLimit = 40
    /// Длиннее — ответ показываем свёрнутым («Показать полностью»).
    static let maxQuestionLength = 24_000
    private static let maxResponseBytes = 192 * 1024

    private(set) var messages: [MindMessage] = []
    private(set) var models: [MindModel] = []
    private(set) var selectedModel = ""
    private(set) var limits = MindLimits.full
    private(set) var isStreaming = false
    /// Живая часть ответа: экран показывает её в пузыре Mind.
    private(set) var draft = ""
    /// Разовая плашка (файл не прочитался и т. п.).
    var failure = ""
    /// Сервер сказал «вопросы кончились» — до конца окна новые не отправляем.
    private(set) var outOfQuestions = false
    private(set) var serviceEnabled = true

    @ObservationIgnored private var activeReply: UUID?
    @ObservationIgnored private var accountGeneration = UUID()
    @ObservationIgnored private var limitGeneration = UUID()
    private var streamTask: Task<Void, Never>?

    @ObservationIgnored private let streamSession: URLSession
    @ObservationIgnored private let client: TimoraAppClient
    @ObservationIgnored private let storesHistory: Bool
    /// Владелец истории — сам аккаунт; пространство ключей собирает historyNamespace(for:) (IOS-039).
    @ObservationIgnored private var storageOwner: String?
    @ObservationIgnored private var limitResetsAt: ContinuousClock.Instant?
    private var namespace: String? { Self.historyNamespace(for: storageOwner) }
    private(set) var capabilityError = ""

    /// Пространство кеша истории по аккаунту: у каждого владельца свои файлы (IOS-039),
    /// без аккаунта кеша нет вовсе. Прежний общий ключ «mind» подчищает forget().
    static func historyNamespace(for accountID: String?) -> String? {
        guard let accountID else { return nil }
        return "mind-" + SHA256.hash(data: Data(accountID.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static let streamingSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForResource = 180
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        NetworkWatcher.flushOnChange(session)
        return session
    }()

    init(client: TimoraAppClient = .shared, storesHistory: Bool = true) {
        self.client = client
        self.storesHistory = storesHistory
        streamSession = client === TimoraAppClient.shared ? Self.streamingSession : client.session
    }

    private func cached<T: Codable>(_ key: String) -> T? {
        guard let namespace else { return nil }
        return ProtectedFileCache.read(T.self, namespace: namespace, key: key)?.value
    }

    func configureHistory(accountID: String?) {
        guard storesHistory else { return }
        guard accountID != storageOwner else { return }
        resetChatState()
        storageOwner = accountID
        messages = cached("messages") ?? []
        selectedModel = cached("model") ?? ""
    }

    private func persist() {
        guard let namespace, !isDemo else { return }
        let history = messages.filter { !$0.text.isEmpty || !$0.attachments.isEmpty }
        let trimmed = Array(history.suffix(Self.historyLimit))
        ProtectedFileCache.writeInBackground(CacheRecord(value: trimmed, savedAt: Date(), expiresAt: nil),
                                             namespace: namespace, key: "messages")
    }

    private func cancelReply() {
        activeReply = nil
        streamTask?.cancel()
        streamTask = nil
        isStreaming = false
        draft = ""
    }

    private func resetChatState() {
        cancelReply()
        accountGeneration = UUID()
        messages = []
        models = []
        selectedModel = ""
        limits = .full
        failure = ""
        outOfQuestions = false
        limitResetsAt = nil
        serviceEnabled = true
        capabilityError = ""
        forcedDemo = false
    }

    func forget() {
        resetChatState()
        if let namespace {
            ProtectedFileCache.removeInBackground(namespace: namespace, key: "messages")
            ProtectedFileCache.removeInBackground(namespace: namespace, key: "model")
        }
        if storesHistory {
            ProtectedFileCache.removeInBackground(namespace: "mind", key: "messages")
            ProtectedFileCache.removeInBackground(namespace: "mind", key: "model")
        }
    }

    /// Отладочный экран timora://debug/mind: вымышленный диалог без сети и без настоящей модели.
    private var forcedDemo = false

    /// Демо-аккаунт для App Store и отладочный экран: настоящая модель не спрашивается.
    var isDemo: Bool { ReviewDemo.isActive || forcedDemo }

    /// Отладочный экран timora://debug/mind (вызывает только Debug-сборка): три модели, остаток вопросов
    /// и вымышленный диалог — тот, с которого начинается первый экран.
    func useDemo(history: Bool = true) {
        cancelReply()
        accountGeneration = UUID()
        forcedDemo = true
        models = ["claude-haiku-5-5", "gemini-3.8-flash", "qwen3.8-max"].map { MindModel(id: $0, cost: 1) }
        if !models.contains(where: { $0.id == selectedModel }) { selectedModel = models[0].id }
        serviceEnabled = true
        outOfQuestions = false
        limits = MindLimits(used: 2, limit: 5, remaining: 3, resetInSeconds: 11 * 3600)
        messages = history ? Self.demoDialog : []
    }

    /// Отладочный экран закрылся. Демо-диалог не сохранялся — возвращаем настоящую историю с устройства.
    func forgetDemo() {
        guard forcedDemo else { return }
        cancelReply()
        accountGeneration = UUID()
        forcedDemo = false
        failure = ""
        outOfQuestions = false
        limits = .full
        serviceEnabled = true
        models = []
        messages = storesHistory ? cached("messages") ?? [] : []
        selectedModel = storesHistory ? cached("model") ?? "" : ""
    }

    // MARK: Возможности

    /// Модели и лимит — по факту, что настроил сервер.
    func loadCapabilities() async {
        guard !isDemo else { return }
        let generation = accountGeneration
        async let usage: Void = refreshLimit()
        do {
            let caps = try await loadModels()
            guard generation == accountGeneration, !Task.isCancelled else { return }
            capabilityError = ""
            serviceEnabled = caps.enabled
            models = caps.models.map { MindModel(id: $0, cost: caps.modelCosts[$0] ?? 1) }
            if !models.contains(where: { $0.id == selectedModel }), let first = models.first {
                choose(first.id)
            }
        } catch {
            if generation == accountGeneration, !Task.isCancelled, models.isEmpty {
                capabilityError = "Не удалось загрузить список моделей"
            }
        }
        await usage
    }

    private func loadModels() async throws -> MindCapabilities {
        let request = URLRequest(url: AppConfig.nativeAPIBase.appending(path: "api/ai/capabilities"))
        let (data, response) = try await client.session.timoraData(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(MindCapabilities.self, from: data)
    }

    func refreshLimit() async {
        guard !isDemo else { return }
        let account = accountGeneration
        let request = UUID()
        limitGeneration = request
        do {
            let status: MindLimits = try await client.post("ai/limits", [:], prefix: "api/")
            guard accountGeneration == account, limitGeneration == request, !Task.isCancelled else { return }
            limits = status
            outOfQuestions = status.remaining <= 0
            limitResetsAt = .now.advanced(by: .seconds(max(0, status.resetInSeconds)))
        } catch {
            guard accountGeneration == account, limitGeneration == request, !Task.isCancelled else { return }
            clearExpiredLimit()
        }
    }

    /// Запрет, оставшийся от прежнего окна, снимаем, когда окно истекло (IOS-036): и при сбое
    /// обновления, и на входе в отправку — успешный ответ сервера для этого не требуется.
    func clearExpiredLimit(now: ContinuousClock.Instant = .now) {
        if let limitResetsAt, limitResetsAt <= now {
            limits = .full
            outOfQuestions = false
            self.limitResetsAt = nil
        }
    }

    func choose(_ id: String) {
        selectedModel = id
        // Выбор модели на отладочном экране не меняет тот, что сохранён для настоящего чата.
        guard let namespace, !isDemo else { return }
        ProtectedFileCache.writeInBackground(CacheRecord(value: id, savedAt: Date(), expiresAt: nil),
                                             namespace: namespace, key: "model")
    }

    /// Модель для запроса: выбранная, иначе первая из списка, иначе пусто — сервер решит сам.
    var modelForRequest: String {
        if models.contains(where: { $0.id == selectedModel }) { return selectedModel }
        return models.first?.id ?? ""
    }

    var canAffordSelectedModel: Bool {
        guard let model = models.first(where: { $0.id == modelForRequest }) else { return true }
        return model.cost <= limits.remaining
    }

    // MARK: Чат

    @discardableResult
    func send(_ text: String, attachments: [MindDraft] = [], isVoice: Bool = false, detailed: Bool = false,
              context: [String: Any] = [:]) -> Bool {
        clearExpiredLimit()
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isStreaming else { return false }
        guard serviceEnabled, !outOfQuestions else {
            failure = serviceEnabled ? "Дневной лимит исчерпан." : "Mind сейчас недоступна. Попробуйте позже."
            return false
        }
        guard canAffordSelectedModel else { return false }
        guard question.utf8.count <= Self.maxQuestionLength else {
            failure = "Вопрос слишком длинный. Приложите большой текст файлом."
            return false
        }
        guard question.unicodeScalars.count >= 2 || !attachments.isEmpty else {
            if !question.isEmpty { failure = "Введите хотя бы два символа." }
            return false
        }
        guard MindAttachments.accepts(attachments) else {
            failure = "Слишком много вложений — " + MindAttachments.sizeTitle + "."
            return false
        }
        let sent = attachments.map { MindAttachment(name: $0.name, isImage: $0.isImage) }
        let reply = MindMessage(role: .mind, text: "")
        let history = recentHistory()
        let model = modelForRequest
        messages = Array(messages.suffix(Self.historyLimit - 2))
        messages.append(MindMessage(role: .user, text: question, isVoice: isVoice, attachments: sent))
        messages.append(reply)
        activeReply = reply.id
        isStreaming = true
        draft = ""
        failure = ""
        persist()
        if isDemo {
            streamTask = Task { [weak self] in await self?.playDemo(reply: reply.id, model: model) }
            return true
        }
        var body = context
        body["question"] = question.isEmpty ? "Разбери вложение и помоги с ним." : question
        body["history"] = history
        body["attachments"] = attachments.map {
            ["kind": $0.isImage ? "image" : "file", "name": $0.name, "data": $0.data, "mime": $0.mime]
        }
        body["model"] = model
        body["detailed"] = detailed
        streamTask = Task { [weak self] in await self?.stream(body, reply: reply.id) }
        return true
    }

    func stop() {
        guard let reply = activeReply else { return }
        streamTask?.cancel()
        finish(reply, message: "Ответ остановлен.", stopped: true)
    }

    func clearChat() {
        stop()
        messages = []
        failure = ""
        persist()
    }

    func recentHistory() -> [[String: String]] {
        Array(messages.lazy.filter { !$0.failed && !$0.text.isEmpty }.suffix(6)).map { message in
            let text = message.text
            let excerpt = text.count <= 2_000 ? text : String(text.prefix(980)) + "\n…\n" + String(text.suffix(1_010))
            return ["role": message.role == .user ? "user" : "assistant", "text": excerpt]
        }
    }

    private func stream(_ body: [String: Any], reply: UUID) async {
        do {
            var request = URLRequest(url: AppConfig.nativeAPIBase.appending(path: "api/ai/stream"))
            request.httpMethod = "POST"
            request.timeoutInterval = 100
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (bytes, response) = try await openStream(request)
            defer { bytes.task.cancel() }
            guard response.statusCode == 200 else { throw MindError(status: response.statusCode) }
            guard response.mimeType == "text/event-stream" else { throw URLError(.cannotDecodeContentData) }
            var completed = false
            var line = MindStreamLine(limit: Self.maxResponseBytes * 6)
            var buffer = MindStreamBuffer()
            var pendingFlush: Task<Void, Never>?
            var receivedBytes = 0

            func flush() {
                pendingFlush?.cancel()
                pendingFlush = nil
                append(buffer.finish() ?? "", reply: reply)
            }
            defer { pendingFlush?.cancel() }
            do {
                for try await byte in bytes {
                    guard let text = try line.consume(byte) else { continue }
                    try Task.checkCancellation()
                    guard let event = MindStreamEvent(line: text) else { continue }
                    switch event {
                    case .done: completed = true
                    case .delta(let delta):
                        receivedBytes += delta.utf8.count
                        guard receivedBytes <= Self.maxResponseBytes else { throw MindError(status: 413, responseTooLarge: true) }
                        // Первая дельта — сразу на экран; дальше текст копится в буфере и сбрасывается
                        // отложенной задачей не позже чем через 100 мс (IOS-035): тишина модели
                        // не задерживает показ до очередного события.
                        if let text = buffer.receive(delta, now: .now) {
                            append(text, reply: reply)
                        } else if !buffer.isEmpty, pendingFlush == nil {
                            pendingFlush = Task {
                                do { try await Task.sleep(for: MindStreamBuffer.flushInterval) }
                                catch { return }
                                pendingFlush = nil
                                if let text = buffer.flushIfDue(now: .now) { append(text, reply: reply) }
                            }
                        }
                    case .failure(let status): throw MindError(status: status)
                    }
                    if completed { break }
                }
            } catch {
                flush()
                throw error
            }
            flush()
            try Task.checkCancellation()
            guard completed else { throw URLError(.networkConnectionLost) }
            finish(reply, message: draft.isEmpty ? "Модель не ответила. Попробуйте ещё раз." : nil)
        } catch {
            guard activeReply == reply else { return }
            let mindError = error as? MindError
            let message: String
            if mindError?.status == 429, limits.remaining > 0 {
                message = "Не хватает доступных вопросов для этого запроса. Проверьте лимит или выберите другую модель."
            } else {
                message = mindError?.errorDescription ?? TimoraAppError.describe(error)
            }
            finish(reply, message: message.isEmpty ? "Ответ остановлен." : message)
        }
    }

    private func openStream(_ original: URLRequest) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        _ = await SessionToken.ensure(using: client.session)
        if NetworkWatcher.usesVPN { await TimoraEndpoints.ensureReachable(using: client.session) }
        try Task.checkCancellation()
        var request = TimoraEndpoints.rewrite(original, to: AppConfig.nativeAPIBase) ?? original
        var attemptedFailover = false
        var renewedSession = false
        while true {
            try Task.checkCancellation()
            request.authorizeTimora()
            let bytes: URLSession.AsyncBytes
            let response: URLResponse
            do {
                (bytes, response) = try await streamSession.bytes(for: request)
            } catch let error as URLError where !attemptedFailover && URLSession.isBeforeHTTP(error) {
                guard let failed = request.url?.baseEndpoint else { throw error }
                await TimoraEndpoints.ensureReachable(using: client.session, failed: failed)
                let current = AppConfig.nativeAPIBase
                let target = current.baseEndpoint == failed ? TimoraEndpoints.failover(from: failed) : current
                guard let target, let retry = TimoraEndpoints.rewrite(original, to: target) else { throw error }
                attemptedFailover = true
                request = retry
                continue
            }
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode == 401, !renewedSession {
                let rejected = request.value(forHTTPHeaderField: "Authorization").map { String($0.dropFirst(7)) }
                bytes.task.cancel()
                guard await SessionToken.renew(after: rejected, using: client.session) != nil else {
                    throw MindError(status: 401)
                }
                renewedSession = true
                request = TimoraEndpoints.rewrite(original, to: AppConfig.nativeAPIBase) ?? original
                continue
            }
            return (bytes, http)
        }
    }

    private func append(_ delta: String, reply: UUID) {
        guard !delta.isEmpty, activeReply == reply,
              let index = messages.firstIndex(where: { $0.id == reply }) else { return }
        draft += delta
        messages[index].text = draft
    }

    private func finish(_ reply: UUID, message: String?, stopped: Bool = false) {
        guard activeReply == reply, let index = messages.firstIndex(where: { $0.id == reply }) else { return }
        if let message {
            if messages[index].text.isEmpty {
                messages[index].text = message
                messages[index].failed = true
            } else {
                if !stopped { failure = "Ответ прервался. " + message }
                messages[index].failed = true
            }
        }
        activeReply = nil
        streamTask = nil
        isStreaming = false
        draft = ""
        persist()
        if !isDemo { Task { await refreshLimit() } }
    }

    /// Отладочная имитация ответа со стримингом.
    private func playDemo(reply: UUID, model: String) async {
        if let index = messages.firstIndex(where: { $0.id == reply }) { messages[index].model = model }
        do {
            try await Task.sleep(for: .seconds(1.1))
            for word in Self.demoAnswer.split(separator: " ") {
                try await Task.sleep(for: .milliseconds(70))
                append((draft.isEmpty ? "" : " ") + word, reply: reply)
            }
            finish(reply, message: nil)
        } catch { }
    }

    /// Диалог отладочного экрана: вопросы — из подсказок первого экрана («Разобраться в теме», «Составить план»).
    private static let demoDialog: [MindMessage] = [
        MindMessage(role: .user, text: "Объясни простыми словами тему «замечательные пределы»"),
        MindMessage(role: .mind, text: """
            Замечательные пределы — это несколько равенств, которые стоит знать наизусть: через них сводятся более сложные примеры.

            Рядом с нулём график синуса почти совпадает с прямой y = x, поэтому их отношение стремится к единице.

            $$\\lim_{x\\to 0} \\frac{\\sin x}{x} = 1$$

            Второй: (1 + 1/n)ⁿ → e при n → ∞. Так определяют число e — оно появляется везде, где что-то растёт непрерывно.

            Как узнавать их в задании: дробь с синусом и нулём — ищите первый предел, степень с 1/n — второй.
            """, model: "claude-haiku-5-5"),
        MindMessage(role: .user, text: "Составь план подготовки к экзамену по математическому анализу, у меня пять дней",
                    isVoice: true),
        MindMessage(role: .mind, text: """
            **План на пять дней** · по 2–3 часа в день.

            - **День 1** — пределы и непрерывность: 40 минут теории, затем 10 задач.
            - **День 2** — производные и их применение: правила дифференцирования, 12 задач.
            - **День 3** — неопределённый интеграл: основные табличные, замена переменной, 12 задач.
            - **День 4** — определённый интеграл и его приложения: площади, 10 задач.
            - **День 5** — повторение: вернуться к задачам, которые не получились, и разобрать ошибки.

            **В конце каждого дня** — 15 минут на конспект: выпишите формулы, которые забывали.
            """, model: "gemini-3.8-flash"),
    ]

    /// Ответ на новый вопрос в демо.
    private static let demoAnswer = "Это демо: настоящая модель не спрашивается. В полной версии Mind разберёт ваш вопрос — объяснит тему, поможет с планом или прочтёт вложенное фото и файл. Подключите свой аккаунт, чтобы попробовать."

    // MARK: Подсказка в тесте ЭИОС

    /// Mind-наставник: объясняет вопрос и подсказывает, как думать, но правильный вариант не называет.
    func tutor(question: String, options: [String], about: String) async throws -> String {
        if isDemo {
            return "Это демо: Mind объяснила бы материал вопроса и предложила бы, на что обратить внимание. "
                + "Настоящая подсказка появится, когда вы включите Mind в настройках и подключите ЭИОС."
        }
        let payload: [String: Any] = ["question": question, "options": options, "about": String(about.prefix(300)),
                                      "model": modelForRequest]
        defer { Task { await refreshLimit() } }
        let result: MindTutorResponse = try await client.post("mind/tutor", payload, timeout: 60, prefix: "api/")
        return result.answer
    }
}

/// Вопрос теста ЭИОС для наставника: текст и варианты вынимаются из разметки Moodle —
/// текст лежит в `.m-qtext`, варианты — в подписях к полям `.m-answer`.
enum MindTutorQuestion {
    struct Request: Equatable {
        var question: String
        var options: [String]
    }

    /// Пределы те же, что на сервере: вопрос — 4 000 знаков, до 40 вариантов по 300.
    static func make(from html: String) -> Request {
        var source = inner(html, ofClass: "m-qtext") ?? html
        // Выпадающий список («вставить пропущенное») — это варианты, а не часть текста вопроса.
        var options = dropdownOptions(in: source)
        source = source.replacingOccurrences(of: "(?is)<select\\b[^>]*>.*?</select>", with: " […] ",
                                             options: .regularExpression)
        var question = EiosFormat.plainKeepingLines(source)
        if let prompt = inner(html, ofClass: "m-prompt"), !EiosFormat.plain(prompt).isEmpty {
            question += "\n" + EiosFormat.plain(prompt)
        }
        // Радиокнопки и флажки: вариант — подпись поля.
        if options.isEmpty {
            options = labels(in: html).map(EiosFormat.plain).filter { !$0.isEmpty }
        }
        return Request(question: String(question.prefix(4_000)), options: options.prefix(40).map { String($0.prefix(300)) })
    }

    /// Содержимое элемента с таким классом. Вложенные div считаем по глубине: внутри бывают абзацы и таблицы.
    private static func inner(_ html: String, ofClass name: String) -> String? {
        guard let mark = html.range(of: "(?<![\\w-])\(name)(?![\\w-])", options: .regularExpression),
              let tagEnd = html[mark.upperBound...].firstIndex(of: ">") else { return nil }
        let content = html.index(after: tagEnd)
        var cursor = content
        var depth = 1
        while cursor < html.endIndex {
            guard let start = html[cursor...].firstIndex(of: "<"),
                  let end = html[start...].firstIndex(of: ">") else { return nil }
            let tag = html[html.index(after: start)..<end].lowercased()
            if tag.hasPrefix("/div") {
                depth -= 1
                if depth == 0 { return String(html[content..<start]) }
            } else if tag.hasPrefix("div") {
                depth += 1
            }
            cursor = html.index(after: end)
        }
        return nil
    }

    private static func matches(_ pattern: String, in html: String, group: Int) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let source = html as NSString
        return regex.matches(in: html, range: NSRange(location: 0, length: source.length))
            .map { source.substring(with: $0.range(at: group)) }
    }

    private static func labels(in html: String) -> [String] {
        matches("(?is)<label\\b[^>]*>(.*?)</label>", in: html, group: 1)
    }

    /// Пункты списка с непустым значением: пустой «…» — это приглашение выбрать, а не вариант.
    private static func dropdownOptions(in html: String) -> [String] {
        matches("(?is)<option\\b[^>]*value=\"[^\"]+\"[^>]*>(.*?)</option>", in: html, group: 1).map(EiosFormat.plain)
    }
}

/// Ответ /api/mind/tutor.
struct MindTutorResponse: Codable {
    let answer: String
    var model = ""
}

/// Возможности Mind — из /api/ai/capabilities.
struct MindCapabilities: Decodable {
    struct Limit: Decodable { var requests = 0; var windowSeconds = 0 }

    var enabled = true
    var models: [String] = []
    var modelCosts: [String: Int] = [:]
    var limit: Limit?

    private enum CodingKeys: String, CodingKey { case enabled, models, modelCosts, limit }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        models = (try? c.decodeIfPresent([String].self, forKey: .models)) ?? []
        modelCosts = (try? c.decodeIfPresent([String: Int].self, forKey: .modelCosts)) ?? [:]
        limit = try? c.decodeIfPresent(Limit.self, forKey: .limit)
    }
}

struct MindStreamLine {
    let limit: Int
    private var bytes: [UInt8] = []

    mutating func consume(_ byte: UInt8) throws -> String? {
        if byte == 10 {
            if bytes.last == 13 { bytes.removeLast() }
            let text = String(decoding: bytes, as: UTF8.self)
            bytes.removeAll(keepingCapacity: true)
            return text
        }
        guard bytes.count < limit else { throw MindError(status: 413, responseTooLarge: true) }
        bytes.append(byte)
        return nil
    }
}

/// Троттлинг живых дельт стрима (IOS-035): первая дельта показывается сразу, следующие копятся
/// и сбрасываются отложенной задачей не позже чем через 100 мс — даже когда модель замолчала:
/// сброс больше не привязан к очередному событию. Чистая логика без URLSession — её гоняют тесты.
struct MindStreamBuffer {
    /// Окно накопления перед отложенным сбросом.
    static let flushInterval: Duration = .milliseconds(100)

    private var buffer = ""
    private var deadline: ContinuousClock.Instant?
    private var showedFirst = false

    /// Есть накопленный текст, который ещё не показали.
    var isEmpty: Bool { buffer.isEmpty }

    /// Новая дельта в момент `now`; возвращает текст, который надо показать немедленно.
    mutating func receive(_ delta: String, now: ContinuousClock.Instant) -> String? {
        guard !delta.isEmpty else { return nil }
        buffer += delta
        if !showedFirst {
            showedFirst = true
            return take()                                     // первая дельта — мгновенно
        }
        if let deadline, now >= deadline {
            return take()                                     // окно истекло — сбрасываем этим же событием
        }
        if deadline == nil {
            deadline = now.advanced(by: Self.flushInterval)   // открываем окно отложенного сброса
        }
        return nil
    }

    /// Проснулась отложенная задача: пора ли сбрасывать накопленное без нового события.
    mutating func flushIfDue(now: ContinuousClock.Instant) -> String? {
        guard let deadline, now >= deadline else { return nil }
        return take()
    }

    /// Ошибка или конец стрима: буфер не теряем.
    mutating func finish() -> String? {
        guard !buffer.isEmpty else { return nil }
        return take()
    }

    private mutating func take() -> String {
        let text = buffer
        buffer = ""
        deadline = nil
        return text
    }
}

enum MindStreamEvent: Equatable {
    case delta(String)
    case failure(Int)
    case done

    init?(line: String) {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { self = .done; return }
        guard let object = try? JSONDecoder().decode(Payload.self, from: Data(payload.utf8)) else { return nil }
        if let error = object.error { self = .failure(error == "limit" ? 429 : error == "length" ? 206 : 502) }
        else if let delta = object.delta { self = .delta(delta) }
        else { return nil }
    }

    private struct Payload: Decodable {
        let error: String?
        let delta: String?
    }
}

struct MindError: LocalizedError, Equatable {
    let status: Int
    /// Сколько осталось до обновления счётчика (для 429).
    var resetInSeconds = 0
    var responseTooLarge = false

    var errorDescription: String? {
        switch status {
        case 429:
            guard resetInSeconds > 0 else { return "Вопросы на сегодня закончились." }
            let hours = max(1, (resetInSeconds + 3599) / 3600)
            return "Вопросы на сегодня закончились. Счётчик обновится через \(hours) \(TimoraPlural.pick(hours, "час", "часа", "часов"))."
        case 206: return "Модель дошла до предела длины. Попросите продолжить с последнего шага."
        case 400: return "Проверьте текст вопроса и вложения."
        case 401: return "Сессия устарела. Откройте приложение заново."
        case 413: return responseTooLarge ? "Достигнут предел размера ответа." : "Вопрос или вложения слишком большие."
        case 502: return "Модель не ответила. Попробуйте ещё раз или выберите другую модель."
        case 503: return "Mind сейчас недоступна. Попробуйте позже."
        default: return "Не получилось получить ответ. Попробуйте ещё раз."
        }
    }
}

// MARK: - Утилиты

enum MindAttachments {
    static let maxCount = 4
    static let maxTotalBase64 = 12 * 1024 * 1024
    static let maxFileBytes = 6 * 1024 * 1024
    enum ImportError: Error { case tooLarge, unreadable }

    static var sizeTitle: String { "до 4 файлов и 12 МБ за раз" }

    /// Время в имени фото: у общего DateFormatter нет доступного извне формата «ЧЧ:ММ».
    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    static func image(_ image: UIImage) throws -> MindDraft {
        let small = image.timoraDownscaled(maxSide: 1600)
        guard let data = small.jpegData(compressionQuality: 0.8), !data.isEmpty else { throw ImportError.unreadable }
        return MindDraft(name: "Фото \(clock.string(from: .timoraNow)).jpg",
                         mime: "image/jpeg", isImage: true,
                         data: "data:image/jpeg;base64," + data.base64EncodedString(),
                         thumbnail: small.timoraDownscaled(maxSide: 300))
    }

    static func file(_ url: URL) throws -> MindDraft {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: maxFileBytes + 1), !data.isEmpty else { throw ImportError.unreadable }
        guard data.count <= maxFileBytes else { throw ImportError.tooLarge }
        let ext = url.pathExtension.lowercased()
        if UTType(filenameExtension: ext)?.conforms(to: .image) == true {
            return try image(from: url, name: url.deletingPathExtension().lastPathComponent + ".jpg")
        }
        let mime = ["pdf": "application/pdf", "txt": "text/plain", "md": "text/plain",
                    "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg",
                    "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document"][ext] ?? "application/octet-stream"
        let isImage = mime.hasPrefix("image/")
        let thumbnail = isImage ? UIImage(data: data)?.timoraDownscaled(maxSide: 300) : nil
        return MindDraft(name: url.lastPathComponent, mime: mime, isImage: isImage,
                         data: data.base64EncodedString(), thumbnail: thumbnail)
    }

    static func image(from url: URL, name: String = "Фото.jpg") throws -> MindDraft {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600
              ] as CFDictionary) else { throw ImportError.unreadable }
        let small = UIImage(cgImage: bitmap)
        guard let data = small.jpegData(compressionQuality: 0.8), !data.isEmpty else { throw ImportError.unreadable }
        return MindDraft(name: name, mime: "image/jpeg", isImage: true,
                         data: "data:image/jpeg;base64," + data.base64EncodedString(),
                         thumbnail: small.timoraDownscaled(maxSide: 300))
    }

    static func accepts(_ drafts: [MindDraft]) -> Bool {
        drafts.count <= maxCount && drafts.reduce(0) { $0 + $1.data.utf8.count } <= maxTotalBase64
    }
}

extension UIImage {
    /// Фото с камеры бывают по 12 Мп — для модели хватает 1600 пикселей по большей стороне.
    func timoraDownscaled(maxSide: CGFloat) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > maxSide else { return self }
        let scale = maxSide / longest
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
