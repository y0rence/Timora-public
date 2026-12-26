import SwiftUI
import UIKit

/// Раздел ЭИОС: работы студента по всем курсам, материалы и тесты.
/// Держит данные одного студента (логин и вуз) — смена аккаунта или вуза всё сбрасывает.
@Observable
@MainActor
final class EiosStore {
    static let shared = EiosStore()

    init(session: URLSession = EiosAPI.makeSession()) {
        self.session = session
    }

    /// Чьи данные показываем. Ключ сохранённой копии — логин и вуз, без пароля:
    /// он не должен меняться от запуска к запуску.
    struct Scope: Hashable {
        var credentials: SibsutisCredentials
        var institution: String
        var storageKey: String { "\(institution)|\(credentials.login.lowercased())" }
    }

    /// Список работ живёт на сервере 15 минут — столько же не переспрашиваем.
    static let workTTL: TimeInterval = 15 * 60

    private(set) var work: EiosWorkResponse?
    private(set) var workState: TimoraLoadState = .idle
    private(set) var workError: String?
    private(set) var workAccessRestricted = false
    /// Когда сервер собрал список (показываем под сводкой, чтобы было видно, насколько он свежий).
    private(set) var workUpdatedAt: Date?

    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private var scope: Scope?
    @ObservationIgnored private var generation = UUID()
    /// Демо-аккаунт или отладочный экран: всё отвечает EiosDemo, в сеть не ходим.
    @ObservationIgnored private var demo = false
    @ObservationIgnored private var forcedDemo = false
    var isDemo: Bool { demo }
    /// Отладочная ссылка /attempt/…: тест сразу открывает попытку.
    var debugAttempt = false
    /// Отладочная ссылка /attempt/…/tutor: у вопросов видна кнопка Mind, подсказка первого открывается сама.
    var debugTutor = false
    @ObservationIgnored private var api: EiosAPI?
    @ObservationIgnored private var workLoadedAt: Date?
    @ObservationIgnored private var workTask: Task<Void, Never>?
    @ObservationIgnored private var contents: [Int: EiosCourseContent] = [:]
    @ObservationIgnored private var pages: [String: EiosPage] = [:]
    @ObservationIgnored private var assignments: [String: EiosAssignment] = [:]
    @ObservationIgnored private var quizzes: [String: EiosQuizInfo] = [:]
    @ObservationIgnored private let images = NSCache<NSString, UIImage>()
    @ObservationIgnored private var imageTasks: [String: Task<UIImage, Error>] = [:]

    /// Подключает студента. False — курсы ЭИОС ему недоступны (другой вуз или ЭИОС не подключён).
    @discardableResult
    func configure(_ requested: Scope) -> Bool {
        // Демо-аккаунт открывает раздел на вымышленных данных — как оценки и справки.
        let demo = forcedDemo || ReviewDemo.covers(requested.credentials)
        guard demo || (!requested.credentials.login.isEmpty && requested.institution == AcademicInstitution.sibsutisID) else {
            return false
        }
        let next = demo
            ? Scope(credentials: SibsutisCredentials(login: ReviewDemo.login, password: ""), institution: AcademicInstitution.sibsutisID)
            : requested
        if scope != next {
            generation = UUID()
            imageTasks.values.forEach { $0.cancel() }
            imageTasks.removeAll()
            workTask?.cancel()
            scope = next
            self.demo = demo
            api = EiosAPI(credentials: next.credentials, institution: next.institution, session: session)
            work = nil
            workState = .idle
            workError = nil
            workAccessRestricted = false
            workLoadedAt = nil
            workUpdatedAt = nil
            contents.removeAll()
            pages.removeAll()
            assignments.removeAll()
            quizzes.removeAll()
            images.removeAllObjects()
            EiosFileCache.removeAll()
            homeNeedsRefresh = false
        }
        return true
    }

    /// Отладочный экран timora://debug/eios: вымышленные данные без входа (только Debug-сборка вызывает).
    func useDemo() {
        forcedDemo = true
        configure(Scope(credentials: SibsutisCredentials(login: "", password: ""), institution: AcademicInstitution.sibsutisID))
    }

    func forget() {
        generation = UUID()
        imageTasks.values.forEach { $0.cancel() }
        imageTasks.removeAll()
        workTask?.cancel()
        scope = nil
        api = nil
        demo = false
        forcedDemo = false
        work = nil
        workState = .idle
        workError = nil
        workAccessRestricted = false
        workLoadedAt = nil
        workUpdatedAt = nil
        debugAttempt = false
        debugTutor = false
        contents.removeAll()
        pages.removeAll()
        assignments.removeAll()
        quizzes.removeAll()
        images.removeAllObjects()
        EiosFileCache.removeAll()
        homeNeedsRefresh = false
    }

    // MARK: Работы и курсы

    /// Все задания и тесты из всех курсов + список курсов. Пока идёт загрузка, второй вызов ждёт её же.
    func loadWork(force: Bool = false) async {
        guard let api, let scope else { return }
        let requestedGeneration = generation
        // Другая загрузка идёт (в том числе отменённая — после смены аккаунта): ждём её и решаем заново.
        while let running = workTask { await running.value }
        guard requestedGeneration == generation, !Task.isCancelled else { return }
        if demo {
            work = EiosDemo.work()
            workState = .loaded
            workLoadedAt = .timoraNow
            workUpdatedAt = .timoraNow
            return
        }
        if !force, work != nil, let loaded = workLoadedAt,
           Date.timoraNow.timeIntervalSince(loaded) < Self.workTTL { return }
        // Без сети показываем последнюю копию — студент видит свои работы, а не ошибку.
        if work == nil, let saved = ProtectedFileCache.read(
            EiosWorkResponse.self, namespace: ProtectedFileCache.Namespace.eiosWork.rawValue, key: scope.storageKey
        ), !saved.isExpired {
            work = saved.value
            workUpdatedAt = saved.savedAt
            workState = .offline(cached: true)
        } else if work == nil {
            workState = .loading
        }
        let request = api
        workTask = Task { [weak self] in
            guard let self else { return }
            defer { self.workTask = nil }
            do {
                let fresh: EiosWorkResponse = try await request.post("work", ["force": force])
                guard !Task.isCancelled, self.generation == requestedGeneration else { return }
                self.work = fresh
                self.workError = nil
                self.workAccessRestricted = false
                self.workState = fresh.items.isEmpty ? .empty : .loaded
                self.workLoadedAt = .timoraNow
                self.workUpdatedAt = Date(timeIntervalSince1970: TimeInterval(fresh.updated))
                let record = CacheRecord(value: fresh, savedAt: .timoraNow,
                                         expiresAt: .timoraNow.addingTimeInterval(86_400))
                ProtectedFileCache.writeInBackground(record, namespace: ProtectedFileCache.Namespace.eiosWork.rawValue,
                                                      key: scope.storageKey)
            } catch {
                guard !Task.isCancelled, self.generation == requestedGeneration else { return }
                let message = EiosAPIError.describe(error)
                self.workError = message.isEmpty ? nil : message
                self.workAccessRestricted = (error as? EiosAPIError)?.mobileAccessRestricted == true
                if self.work != nil { self.workState = .offline(cached: true) }
                else { self.workState = .failed(message.isEmpty ? "Не удалось загрузить работы." : message) }
            }
        }
        await workTask?.value
    }

    /// «Ближайшие дедлайны» на главной берутся из другого списка — после действия в курсе его обновляем.
    private(set) var homeNeedsRefresh = false

    /// Кэш списка работ устарел сразу после действия студента (сдал, завершил попытку).
    func workChanged() async {
        homeNeedsRefresh = true
        workLoadedAt = nil
        await loadWork(force: true)
    }

    func homeRefreshed() { homeNeedsRefresh = false }

    // MARK: Файлы

    /// Файл курса через прокси: сначала копия в кэше приложения (ссылка подписана на 12–24 часа), потом сеть.
    func file(_ link: String, progress: @escaping (Double) -> Void) async throws -> Data {
        if demo {
            guard let data = EiosDemo.file(link) else { throw EiosStore.staleLink }
            progress(1)
            return data
        }
        guard let api, let scope else { throw EiosStore.notConnected }
        let requestedGeneration = generation
        let key = scope.storageKey + "\u{1F}" + link
        if let cached = EiosFileCache.data(key) {
            progress(1)
            return cached
        }
        let data = try await api.download(link, progress: progress)
        try verify(requestedGeneration)
        EiosFileCache.enqueue(data, link: key)
        return data
    }

    // MARK: Материалы

    func content(course: Int, force: Bool = false) async throws -> EiosCourseContent {
        if demo { return EiosDemo.content(course: course) ?? (contents[course] ?? EiosCourseContent(id: course)) }
        guard let api else { throw EiosStore.notConnected }
        if !force, let cached = contents[course] { return cached }
        let requestedGeneration = generation
        let value: EiosCourseContent = try await api.post("course", ["course": course])
        try verify(requestedGeneration)
        contents[course] = value
        return value
    }

    func module(course: Int, cmid: Int) async throws -> EiosModule {
        if demo { return EiosDemo.module(course: course, cmid: cmid) ?? EiosModule(id: cmid) }
        guard let api else { throw EiosStore.notConnected }
        let requestedGeneration = generation
        let value: EiosModule = try await api.post("module", ["course": course, "cmid": cmid])
        try verify(requestedGeneration)
        return value
    }

    func page(course: Int, cmid: Int) async throws -> EiosPage {
        if demo, let page = EiosDemo.page(course: course, cmid: cmid) { return page }
        guard let api else { throw EiosStore.notConnected }
        let key = "\(course):\(cmid)"
        if let cached = pages[key] { return cached }
        let requestedGeneration = generation
        let value: EiosPage = try await api.post("page", ["course": course, "cmid": cmid])
        try verify(requestedGeneration)
        pages[key] = value
        return value
    }

    func assignment(course: Int, cmid: Int, force: Bool = false) async throws -> EiosAssignment {
        if demo, let info = EiosDemo.assignment(cmid: cmid) { return info }
        guard let api else { throw EiosStore.notConnected }
        let key = "\(course):\(cmid)"
        if !force, let cached = assignments[key] { return cached }
        let requestedGeneration = generation
        let value: EiosAssignment = try await api.post("assign", ["course": course, "cmid": cmid])
        try verify(requestedGeneration)
        assignments[key] = value
        return value
    }

    func quiz(course: Int, cmid: Int, force: Bool = false) async throws -> EiosQuizInfo {
        if demo, let info = EiosDemo.quiz(cmid: cmid) { return info }
        guard let api else { throw EiosStore.notConnected }
        let key = "\(course):\(cmid)"
        if !force, let cached = quizzes[key] { return cached }
        let requestedGeneration = generation
        let value: EiosQuizInfo = try await api.post("quiz", ["course": course, "cmid": cmid])
        try verify(requestedGeneration)
        quizzes[key] = value
        return value
    }

    /// Состояние теста изменилось (попытка начата или завершена) — перечитываем без кэша.
    func quizChanged(course: Int, cmid: Int) {
        quizzes["\(course):\(cmid)"] = nil
    }

    // MARK: Попытка теста

    func startAttempt(quiz id: Int, password: String) async throws -> Int {
        if demo { return EiosDemo.startAttempt() }
        guard let api else { throw EiosStore.notConnected }
        struct Started: Decodable { let attemptId: Int }
        let started: Started = try await api.post("quiz/start", ["quiz": id, "password": password])
        return started.attemptId
    }

    func attemptPage(quiz id: Int, attempt: Int, page: Int, password: String) async throws -> EiosAttemptPage {
        if demo, let value = EiosDemo.attemptPage(quiz: id, attempt: attempt, page: page) { return value }
        guard let api else { throw EiosStore.notConnected }
        return try await api.post("quiz/page", ["quiz": id, "attempt": attempt, "page": page, "password": password])
    }

    func save(quiz id: Int, attempt: Int, data: [[String: String]], finish: Bool, timeup: Bool,
              goto: Int, password: String) async throws -> EiosSaveResponse {
        if demo, let value = EiosDemo.save(quiz: id, attempt: attempt, data: data, finish: finish, goto: goto) { return value }
        guard let api else { throw EiosStore.notConnected }
        return try await api.post("quiz/save", ["quiz": id, "attempt": attempt, "data": data, "finish": finish,
                                                "timeup": timeup, "goto": goto, "password": password])
    }

    func review(quiz id: Int, attempt: Int) async throws -> EiosReview {
        if demo, let review = EiosDemo.review(quiz: id, attempt: attempt) { return review }
        guard let api else { throw EiosStore.notConnected }
        return try await api.post("quiz/review", ["quiz": id, "attempt": attempt])
    }

    // MARK: Картинки

    /// Обложка курса или картинка из материалов: через прокси, с кэшем в памяти.
    func image(_ link: String) async -> UIImage? {
        if demo { return EiosDemo.image(link) }
        if let cached = images.object(forKey: link as NSString) { return cached }
        guard let api, !link.isEmpty else { return nil }
        if let running = imageTasks[link] { return try? await running.value }
        let request = api
        let requestedGeneration = generation
        let task = Task<UIImage, Error> {
            let data = try await request.download(link)
            guard let image = UIImage(data: data) else { throw EiosStore.notConnected }
            // Обложки показываем небольшими — уменьшаем сразу, чтобы не держать оригинал в памяти.
            let side = max(image.size.width, image.size.height)
            guard side > 720 else { return image }
            let ratio = 720 / side
            let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
        }
        imageTasks[link] = task
        defer { if generation == requestedGeneration { imageTasks[link] = nil } }
        guard let image = try? await task.value, generation == requestedGeneration, !Task.isCancelled else { return nil }
        images.setObject(image, forKey: link as NSString)
        return image
    }

    private func verify(_ expected: UUID) throws {
        try Task.checkCancellation()
        guard generation == expected else { throw CancellationError() }
    }

    static let notConnected = EiosAPIError(status: 0, code: "scope", message: "ЭИОС не подключён.")
    static let staleLink = EiosAPIError(status: 404, code: "file",
                                        message: "Ссылка на файл устарела — откройте материал заново.")
}
