import Foundation

protocol AppAPI {
    func institutions() async throws -> [AcademicInstitution]
    func groups() async throws -> [StudyGroup]
    func groups(institutionID: String) async throws -> [StudyGroup]
    func lessons(for day: Date, group: String) async throws -> [Lesson]
    func lessons(for day: Date, group: String, institutionID: String) async throws -> [Lesson]
    func lessonsRange(for days: [Date], group: String, institutionID: String) async throws -> [Date: [Lesson]]?
    func teacherWeek(for teacherQuery: String, weekOf date: Date) async throws -> [ScheduleDay]
    func teachers() async throws -> [Teacher]
    func exams(group: String) async throws -> [Exam]
    func retakes(group: String) async throws -> [Retake]
    func serviceStatus() async -> ServiceStatus?
    /// Реклама: баннеры и выбор «показывать рекламу» (общий с мини-аппами профиль).
    func ads() async -> AdsState?
    func setAdsOff(_ off: Bool) async throws -> AdsState
    func adEvent(id: String, kind: String) async
    func adEvent(id: String, kind: String, visible: Bool) async
    func screen(_ code: String) async
    func clientError(kind: String, version: String, message: String, stack: String) async
    func grades(credentials: SibsutisCredentials) async throws -> [Grade]
    func privateGrades(sheets: [PrivateGradeSheet]) async throws -> [Grade]
    func backendPrivateGrades(fullName: String, url: String) async -> [Grade]
    func certificates(credentials: SibsutisCredentials, force: Bool) async throws -> [CertificateRequest]
    /// Несданные задания и тесты из всех курсов ЭИОС (eios.sibsutis.ru).
    func courseTasks(credentials: SibsutisCredentials, force: Bool) async throws -> [CourseTask]
    func certificateTypes() async throws -> [CertificateType]
    func validateCredentials(_ credentials: SibsutisCredentials) async throws -> Bool
    func createCertificate(type: String, amount: Int, credentials: SibsutisCredentials) async throws -> [CertificateRequest]
    func reportError(text: String) async throws
}

extension AppAPI {
    func ads() async -> AdsState? { nil }
    func setAdsOff(_ off: Bool) async throws -> AdsState { throw URLError(.unsupportedURL) }
    func adEvent(id: String, kind: String) async {}
    func adEvent(id: String, kind: String, visible: Bool) async { await adEvent(id: id, kind: kind) }
    /// Какой экран открыт (код без содержимого) — статистика экранов в админ-боте.
    func screen(_ code: String) async {}
    func clientError(kind: String, version: String, message: String, stack: String) async {}
    func courseTasks(credentials: SibsutisCredentials, force: Bool) async throws -> [CourseTask] { [] }
    func groups(institutionID: String) async throws -> [StudyGroup] { try await groups() }
    /// Пакетная загрузка дней. nil — источник её не умеет, дни грузятся по одному.
    func lessonsRange(for days: [Date], group: String, institutionID: String) async throws -> [Date: [Lesson]]? { nil }
    func lessons(for day: Date, group: String, institutionID: String) async throws -> [Lesson] {
        try await lessons(for: day, group: group)
    }
}

enum AppConfig {
    /// Поддержка Timora в Telegram (@timora_support). Одна ссылка на всё приложение — адрес с сервера
    /// не используем, чтобы поддержка не зависела от настроек бэкенда.
    static let supportURL = URL(string: "https://t.me/timora_support")!
    /// Общий ключ бэкенда — только для отладки (переменная схемы SIBUTKI_API_KEY).
    ///
    /// 15.11.2026: в сборку ключ больше не вшивается. Ключ из бинарника достают за минуту, а эта версия ходит
    /// в API только с токеном устройства: /api/session/start открыт без ключа, на 401 токен обновляется и запрос
    /// повторяется (`URLSession.timoraData`). Когда старая сборка из App Store уйдёт, владелец меняет
    /// `IOS_BACKEND_API_KEY` на сервере и включает `REQUIRE_SESSION_TOKEN` — этой версии это не помешает.
    static let apiKey = ProcessInfo.processInfo.environment["SIBUTKI_API_KEY"]
        ?? (Bundle.main.object(forInfoDictionaryKey: "SIBUTKI_API_KEY") as? String)
        ?? ""
    static let apiKeyHeader = ProcessInfo.processInfo.environment["SIBUTKI_API_KEY_HEADER"] ?? "X-API-Key"
    /// «ios/202610140100» — платформа и CFBundleVersion для заголовка X-Timora-Client.
    static let clientHeader = "ios/" + ((Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "0")
    static let productionMiniAPIBase = URL(string: "https://sibutki.duckdns.org:8443")!
    /// Боевой бэкенд Timora (Caddy + Let's Encrypt на 443 → uvicorn 127.0.0.1:8090).
    /// Запасной адрес того же сервера (timoratable.duckdns.org) — в TimoraEndpoints.
    static let productionNativeAPIBase = URL(string: "https://mytimora.ru")!

    /// Таймаут для ЭИОС-операций (вход/оценки/справки): идут через резидентский прокси к sibsutis.ru
    /// и при холодном старте или работе через VPN легко превышают лимит быстрых запросов.
    static let eiosTimeout: TimeInterval = 90
    /// Было 45 с: если VPN молча режет соединение, человек почти минуту смотрел на загрузку, прежде чем увидеть
    /// сохранённое расписание. Расписание отдаётся из снимков за доли секунды; 25 с хватает с запасом и на живую
    /// загрузку с сайта вуза (её предел на сервере — 30 с, а запрос дублируется на второй сервер).
    static let scheduleTimeout: TimeInterval = 25

    static var defaultNativeAPIBase: URL {
        // Прод по умолчанию — даже в Debug/симуляторе, чтобы приложение работало сразу,
        // без локального бэкенда. Для локальной разработки задай в схеме переменную
        // SIBUTKI_NATIVE_API_BASE=http://127.0.0.1:8090 (она переопределит этот дефолт).
        return productionNativeAPIBase
    }

    /// Базовый URL нативного API. Адрес выбирает TimoraEndpoints: при недоступности
    /// основного сервера запросы автоматически уходят на резервный.
    static var nativeAPIBase: URL {
        // Явное переопределение через окружение (отладка) важнее автоподбора.
        apiOverride ?? TimoraEndpoints.current
    }

    /// Адрес API, заданный окружением (SIBUTKI_NATIVE_API_BASE), или nil. Пока он задан, приложение не ходит на
    /// боевые адреса само: не замеряет их, не страхует запросы запасным сервером и не берёт картинки с зеркала
    /// (Kimi QA 28.10, TQA-004/005) — QA- и Debug-сборку можно изолировать от продакшена.
    static var apiOverride: URL? {
        let overridden = configuredURL(environmentKey: "SIBUTKI_NATIVE_API_BASE", fallback: defaultNativeAPIBase)
        return overridden == defaultNativeAPIBase ? nil : overridden
    }

    static func configuredURL(environmentKey: String, fallback: URL) -> URL {
        let candidate = URL(string: ProcessInfo.processInfo.environment[environmentKey] ?? "")
            .flatMap { $0.absoluteString.isEmpty ? nil : $0 }
        #if DEBUG
        return candidate ?? fallback
        #else
        guard let candidate,
              candidate.scheme == "https",
              candidate.host != "127.0.0.1",
              candidate.host != "localhost" else {
            return fallback
        }
        return candidate
        #endif
    }
}

final class NativeAPI: AppAPI {
    private let session: URLSession

    init(session: URLSession? = nil) {
        self.session = session ?? Self.makeSession()
        NetworkWatcher.flushOnChange(self.session)
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 8        // быстрые эндпоинты (расписание/группы) — отказ быстрый
        configuration.timeoutIntervalForResource = AppConfig.eiosTimeout + 15
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }

    private let baseURL = AppConfig.configuredURL(
        environmentKey: "SIBUTKI_API_BASE",
        fallback: AppConfig.productionMiniAPIBase
    )
    /// Вычисляемый: сервер может смениться прямо во время работы приложения.
    private var nativeBaseURL: URL { AppConfig.nativeAPIBase }

    func groups() async throws -> [StudyGroup] {
        try await groups(institutionID: institutionID)
    }

    func groups(institutionID: String) async throws -> [StudyGroup] {
        #if DEBUG
        if DemoScreenshots.isOn { return DemoScreenshots.groups }
        #endif
        let endpoints = groupEndpoints(institutionID: institutionID)
        for endpoint in endpoints {
            do {
                let groups = try await getStudyGroups(endpoint)
                if !groups.isEmpty {
                    return groups
                }
            } catch let error as URLError where error.code == .cancelled {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                continue
            }
        }
        throw URLError(.cannotLoadFromNetwork)
    }

    private func groupEndpoints(institutionID: String) -> [URL] {
        // Нативный бэкенд (:8090) обслуживает все данные, включая группы — пробуем его первым.
        // baseURL (мини-апп :8443) оставлен запасным; на старте больше нет 6-сек детура на чужой порт.
        let q = [URLQueryItem(name: "institution", value: institutionID)]
        var endpoints = [nativeBaseURL.appending(path: "api/groups").appending(queryItems: q)]
        // Старый адрес мини-аппа (sibutki.duckdns.org:8443) не отвечает с осени 2026: запасным он давал только лишний
        // таймаут при сбое связи (16.11.2026). Берём его, лишь если он явно задан окружением (отладка).
        if ProcessInfo.processInfo.environment["SIBUTKI_API_BASE"] != nil,
           baseURL.host != nativeBaseURL.host || baseURL.port != nativeBaseURL.port {
            endpoints.append(baseURL.appending(path: "api/groups").appending(queryItems: q))
        }
        return endpoints
    }

    /// Выбранный вуз (из UserDefaults, пишется AppStore). Передаётся бэкенду для маршрутизации.
    private var institutionID: String {
        let id = UserDefaults.standard.string(forKey: "student.institution") ?? "sibsutis"
        return id.isEmpty ? "sibsutis" : id
    }

    /// Список вузов приходит с сервера: новый вуз появляется в приложении
    /// без обновления в App Store — достаточно записи в institutions.py.
    func institutions() async throws -> [AcademicInstitution] {
        #if DEBUG
        if DemoScreenshots.isOn { return [DemoScreenshots.institution] }
        #endif
        let response: InstitutionsResponse = try await get(nativeBaseURL.appending(path: "api/institutions"))
        return response.items.map(AcademicInstitution.init(remote:))
    }

    func lessons(for day: Date, group: String) async throws -> [Lesson] {
        try await lessons(for: day, group: group, institutionID: institutionID)
    }

    func lessons(for day: Date, group: String, institutionID: String) async throws -> [Lesson] {
        #if DEBUG
        if DemoScreenshots.isOn { return DemoScreenshots.lessons(on: day) }
        #endif
        let response: ScheduleResponse = try await post(nativeBaseURL.appending(path: "api/schedule"), body: [
            "group": group,
            "date": DateFormatter.apiDate.string(from: day),
            "institution": institutionID
        ], timeout: AppConfig.scheduleTimeout)
        return Lesson.mergingDuplicates(response.lessons)
    }

    func lessonsRange(for days: [Date], group: String, institutionID: String) async throws -> [Date: [Lesson]]? {
        #if DEBUG
        if DemoScreenshots.isOn { return Dictionary(uniqueKeysWithValues: days.map { ($0, DemoScreenshots.lessons(on: $0)) }) }
        #endif
        guard let first = days.min(), let last = days.max() else { return [:] }
        let response: ScheduleRangeResponse
        do {
            response = try await post(nativeBaseURL.appending(path: "api/schedule/range"), body: [
                "group": group,
                "from": DateFormatter.apiDate.string(from: first),
                "to": DateFormatter.apiDate.string(from: last),
                "institution": institutionID
            ], timeout: AppConfig.scheduleTimeout)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil   // старый сервер или вуз без пакетной загрузки — грузим по дням
        }
        var result: [Date: [Lesson]] = [:]
        for day in days {
            if let lessons = response.days[DateFormatter.apiDate.string(from: day)] {
                result[day] = Lesson.mergingDuplicates(lessons)
            }
        }
        return result
    }

    func teacherWeek(for teacherQuery: String, weekOf date: Date) async throws -> [ScheduleDay] {
        let response: TeacherWeekResponse = try await post(nativeBaseURL.appending(path: "api/teacher-schedule"), body: [
            "teacher": teacherQuery,
            "date": DateFormatter.apiDate.string(from: date),
            "institution": institutionID
        ], timeout: AppConfig.scheduleTimeout)
        return response.days
    }

    func teachers() async throws -> [Teacher] {
        #if DEBUG
        if DemoScreenshots.isOn { return DemoScreenshots.teachers }
        #endif
        let url = nativeBaseURL.appending(path: "api/teachers")
            .appending(queryItems: [URLQueryItem(name: "institution", value: institutionID)])
        let response: TeachersResponse = try await get(url, timeout: AppConfig.scheduleTimeout)
        return response.teachers
    }

    func exams(group: String) async throws -> [Exam] {
        #if DEBUG
        if DemoScreenshots.isOn { return DemoScreenshots.exams }
        #endif
        if ReviewDemo.isActive { return ReviewDemo.exams }
        let response: ExamsResponse = try await post(nativeBaseURL.appending(path: "api/exams"), body: [
            "group": group,
            "institution": institutionID
        ])
        return response.exams
    }

    /// Состояние сервиса. Молчаливый провал намеренный: баннер — не повод для ошибки.
    func serviceStatus() async -> ServiceStatus? {
        var request = URLRequest(url: nativeBaseURL.appending(path: "api/status"))
        request.timeoutInterval = 12
        request.authorizeTimora()
        guard let (data, response) = try? await session.timoraData(for: request),
              let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode,
              let decoded = try? JSONDecoder().decode(ServiceStatus.self, from: data) else { return nil }
        // Сервер знает, какие ещё адреса живы, — запоминаем их для автоподбора.
        TimoraEndpoints.remember(list: decoded.endpoints)
        return decoded
    }

    /// Баннеры и выбор студента. Молча nil при сбое: без рекламы главная просто короче.
    /// «institution=*» — все баннеры с полем institutions: приложение само показывает рекламу выбранного вуза.
    /// Без него сервер отбирает баннеры сам по вузу из профиля (так работают старые версии приложения).
    private var adsQuery: [URLQueryItem] { [URLQueryItem(name: "institution", value: "*")] }

    func ads() async -> AdsState? {
        try? await postJSONObject(nativeBaseURL.appending(path: "api/ads").appending(queryItems: adsQuery),
                                  body: [:], timeout: 12)
    }

    /// Включить или выключить рекламу. Выбор хранится на сервере — в профиле
    /// (общем с мини-аппами), а без аккаунта — за устройством.
    func setAdsOff(_ off: Bool) async throws -> AdsState {
        try await postJSONObject(nativeBaseURL.appending(path: "api/ads/settings").appending(queryItems: adsQuery),
                                 body: ["off": off], timeout: 12)
    }

    /// Показ или переход — для статистики рекламодателя. Сбой не важнее интерфейса.
    func screen(_ code: String) async {
        let _: [String: Bool]? = try? await postJSONObject(
            nativeBaseURL.appending(path: "api/screen"),
            body: ["screen": code, "platform": "ios"],
            timeout: 10
        )
    }

    /// Отчёт о падении или зависании (CrashReporter, MetricKit) — на сервер, в утренний отчёт владельцу.
    func clientError(kind: String, version: String, message: String, stack: String) async {
        let _: [String: Bool]? = try? await postJSONObject(
            nativeBaseURL.appending(path: "api/diag/error"),
            body: ["platform": "ios", "kind": kind, "version": version,
                   "message": String(message.prefix(1500)), "stack": String(stack.prefix(6000))],
            timeout: 15
        )
    }

    func adEvent(id: String, kind: String) async {
        await adEvent(id: id, kind: kind, visible: false)
    }

    func adEvent(id: String, kind: String, visible: Bool) async {
        let _: [String: Bool]? = try? await postJSONObject(
            nativeBaseURL.appending(path: "api/ads/event"),
            body: ["id": id, "kind": kind, "visible": visible],
            timeout: 10
        )
    }

    /// Пересдачи из общей таблицы вуза (Google Sheets на стороне бэкенда).
    func retakes(group: String) async throws -> [Retake] {
        // history: ещё и недавно прошедшие (с пометкой past) — пересдача не исчезает молча на следующий день.
        let response: RetakesResponse = try await post(nativeBaseURL.appending(path: "api/retakes"), body: [
            "group": group,
            "institution": institutionID,
            "history": "true"
        ])
        return response.retakes
    }

    func grades(credentials: SibsutisCredentials) async throws -> [Grade] {
        #if DEBUG
        if DemoScreenshots.isOn { return DemoScreenshots.grades }
        #endif
        if ReviewDemo.covers(credentials) { return ReviewDemo.grades }
        let response: GradesResponse = try await post(nativeBaseURL.appending(path: "api/grades"), body: [
            "login": credentials.login,
            "password": credentials.password,
            "institution": institutionID
        ], timeout: AppConfig.eiosTimeout)
        return response.grades
    }

    func privateGrades(sheets: [PrivateGradeSheet]) async throws -> [Grade] {
        guard !sheets.isEmpty else { return [] }
        // Сначала пробуем загрузить таблицу прямо на устройстве (приватность: с устройства
        // забираем только строку по введённому ФИО).
        let directGrades = await directPrivateGrades(sheets: sheets)
        if !directGrades.isEmpty {
            return directGrades
        }
        // Фолбэк: устройство не достучалось до docs.google.com (частая ситуация в РФ без VPN) —
        // тянем через бэкенд, у него доступ к Google идёт через резидентский прокси.
        var viaBackend: [Grade] = []
        for sheet in sheets {
            viaBackend.append(contentsOf: await backendPrivateGrades(fullName: sheet.fullName, url: sheet.url))
        }
        if viaBackend.isEmpty {
            throw URLError(.cannotLoadFromNetwork)
        }
        return viaBackend
    }

    func backendPrivateGrades(fullName: String, url: String) async -> [Grade] {
        let name = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        let link = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !link.isEmpty else { return [] }
        do {
            let response: GradesResponse = try await postJSONObject(
                nativeBaseURL.appending(path: "api/private-grades"),
                body: ["sources": [["fullName": name, "url": link]]],
                timeout: AppConfig.eiosTimeout
            )
            return response.grades
        } catch {
            return []
        }
    }

    /// История заявок. Ошибку не прячем за пустым списком: иначе сбой ЭИОС стирал бы
    /// уже показанные справки. Пароль — из Keychain; пустой — сервер возьмёт сохранённый.
    func certificates(credentials: SibsutisCredentials, force: Bool) async throws -> [CertificateRequest] {
        #if DEBUG
        if DemoScreenshots.isOn { return DemoScreenshots.certificates }
        #endif
        if ReviewDemo.covers(credentials) { return ReviewDemo.certificates }
        var url = nativeBaseURL.appending(path: "api/certificates/list")
        if force { url = url.appending(queryItems: [URLQueryItem(name: "force", value: "true")]) }
        let response: CertificatesResponse = try await post(url, body: [
            "login": credentials.login,
            "password": credentials.password,
            "institution": institutionID,
        ], timeout: AppConfig.eiosTimeout)
        return response.items
    }

    /// Сервер входит в курсы ЭИОС данными студента и обходит все курсы — это медленно, поэтому таймаут как у ЭИОС.
    /// Пустой пароль — сервер возьмёт сохранённый.
    func courseTasks(credentials: SibsutisCredentials, force: Bool) async throws -> [CourseTask] {
        #if DEBUG
        if DemoScreenshots.isOn { return ReviewDemo.courseTasks() }
        #endif
        if ReviewDemo.covers(credentials) { return ReviewDemo.courseTasks() }
        var url = nativeBaseURL.appending(path: "api/eios/deadlines")
        if force { url = url.appending(queryItems: [URLQueryItem(name: "force", value: "true")]) }
        let response: CourseTasksResponse = try await post(url, body: [
            "login": credentials.login,
            "password": credentials.password,
        ], timeout: AppConfig.eiosTimeout)
        return response.items
    }

    func certificateTypes() async throws -> [CertificateType] {
        let institution = institutionID
        let url = nativeBaseURL.appending(path: "api/certificate-types")
            .appending(queryItems: [URLQueryItem(name: "institution", value: institution)])
        do {
            let response: CertificateTypesResponse = try await get(url)
            return response.items
        } catch {
            guard institution == AcademicInstitution.sibsutisID else { throw error }
            return CertificateType.defaults
        }
    }

    func validateCredentials(_ credentials: SibsutisCredentials) async throws -> Bool {
        // Демо-аккаунт для проверки App Store: ЭИОС вуза не спрашиваем.
        if ReviewDemo.matches(credentials) { return true }
        guard await SessionToken.ensure(using: session) != nil else { throw URLError(.cannotConnectToHost) }
        await TimoraEndpoints.ensureReachable(using: session)
        let response: BasicResponse = try await post(nativeBaseURL.appending(path: "api/auth/check"), body: [
            "login": credentials.login,
            "password": credentials.password,
            "institution": institutionID
        ], timeout: AppConfig.eiosTimeout)
        return response.ok
    }

    /// Заказ справки; ответ — свежая история из ЭИОС, где новая заявка уже есть.
    func createCertificate(type: String, amount: Int, credentials: SibsutisCredentials) async throws -> [CertificateRequest] {
        // В демо заявка остаётся на телефоне — в вуз ничего не уходит.
        if ReviewDemo.covers(credentials) { return ReviewDemo.order(type: type, amount: amount) }
        let response: CertificateOrderResponse = try await post(nativeBaseURL.appending(path: "api/certificates"), body: [
            "text": type,
            "amount": String(amount),
            "login": credentials.login,
            "password": credentials.password,
            "institution": institutionID
        ], timeout: 110)
        guard response.ok else { throw URLError(.cannotParseResponse) }
        return response.items ?? []
    }

    func reportError(text: String) async throws {
        let _: BasicResponse = try await post(nativeBaseURL.appending(path: "api/report"), body: ["text": text])
    }

    private func getStudyGroups(_ url: URL) async throws -> [StudyGroup] {
        var request = URLRequest(url: url)
        authorizeBackendRequest(&request)
        let (data, response) = try await session.timoraData(for: request)
        try validate(response)
        return try parseStudyGroups(data)
    }

    private func get<T: Decodable>(_ url: URL, timeout: TimeInterval? = nil) async throws -> T {
        var request = URLRequest(url: url)
        if let timeout { request.timeoutInterval = timeout }
        authorizeBackendRequest(&request)
        let (data, response) = try await session.timoraData(for: request)
        try validate(response, data: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func post<T: Decodable>(_ url: URL, body: [String: String], timeout: TimeInterval? = nil) async throws -> T {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        if let timeout { request.timeoutInterval = timeout }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        authorizeBackendRequest(&request)
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.timoraData(for: request)
        try validate(response, data: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func postJSONObject<T: Decodable>(_ url: URL, body: [String: Any], timeout: TimeInterval? = nil) async throws -> T {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        if let timeout { request.timeoutInterval = timeout }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        authorizeBackendRequest(&request)
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.timoraData(for: request)
        try validate(response, data: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func authorizeBackendRequest(_ request: inout URLRequest) {
        // Токен устройства (timoraData получает его до запроса и обновляет на 401).
        request.authorizeTimora()
    }

    private func validate(_ response: URLResponse, data: Data? = nil) throws {
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard 200..<300 ~= http.statusCode else {
            // Несём код статуса наверх, чтобы показать пользователю точную причину
            // (401 — логин/пароль или доступ, 502/503 — ЭИОС/сервер недоступен и т.п.),
            // вместе с машинным кодом и текстом из тела (EIOS-BE: {"detail": …, "code": …}).
            throw BackendStatusError(statusCode: http.statusCode, data: data)
        }
    }

    private func parseStudyGroups(_ data: Data) throws -> [StudyGroup] {
        let object = try JSONSerialization.jsonObject(with: data)
        if let array = object as? [Any] {
            return studyGroups(from: array)
        }
        if let dictionary = object as? [String: Any] {
            for key in ["groups", "items", "data", "studyGroups"] {
                if let array = dictionary[key] as? [Any] {
                    return studyGroups(from: array)
                }
            }
            if let schedule = dictionary["schedule"] as? [[String: Any]] {
                return groupsFromScheduleItems(schedule)
            }
        }
        return []
    }

    private func studyGroups(from array: [Any]) -> [StudyGroup] {
        if let strings = array as? [String] {
            return strings.map { StudyGroup(name: $0) }
        }
        return array.compactMap { item in
            guard let dictionary = item as? [String: Any] else { return nil }
            let name = stringValue(dictionary, keys: ["name", "title", "group", "GROUP", "number"])
            guard !name.isEmpty else { return nil }
            return StudyGroup(
                id: optionalStringValue(dictionary, keys: ["id", "uuid", "code"]),
                name: name,
                institute: stringValue(dictionary, keys: ["institute", "faculty", "department", "INSTITUTE"]),
                course: intValue(dictionary, keys: ["course", "COURSE"]),
                speciality: stringValue(dictionary, keys: ["speciality", "specialty", "direction", "SPECIALITY"])
            )
        }
    }

    private func groupsFromScheduleItems(_ items: [[String: Any]]) -> [StudyGroup] {
        var groups: [StudyGroup] = []
        var seen: Set<String> = []
        for item in items {
            let name = stringValue(item, keys: ["GROUP", "group", "name"])
            guard !name.isEmpty else { continue }
            let key = name.uppercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            groups.append(
                StudyGroup(
                    name: name,
                    institute: stringValue(item, keys: ["INSTITUTE", "institute", "faculty"]),
                    course: intValue(item, keys: ["COURSE", "course"]),
                    speciality: stringValue(item, keys: ["SPECIALITY", "speciality", "direction"])
                )
            )
        }
        return groups
    }

    private func stringValue(_ dictionary: [String: Any], keys: [String]) -> String {
        for key in keys {
            if let value = dictionary[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
            if let value = dictionary[key] as? NSNumber {
                return value.stringValue
            }
        }
        return ""
    }

    private func optionalStringValue(_ dictionary: [String: Any], keys: [String]) -> String? {
        let value = stringValue(dictionary, keys: keys)
        return value.isEmpty ? nil : value
    }

    private func intValue(_ dictionary: [String: Any], keys: [String]) -> Int? {
        for key in keys {
            if let value = dictionary[key] as? Int {
                return value
            }
            if let value = dictionary[key] as? String, let intValue = Int(value.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return intValue
            }
        }
        return nil
    }

    private func directPrivateGrades(sheets: [PrivateGradeSheet]) async -> [Grade] {
        var result: [Grade] = []
        for sheet in sheets {
            result.append(contentsOf: await directPrivateGrades(sheet: sheet))
        }
        return result
    }

    private func directPrivateGrades(sheet: PrivateGradeSheet) async -> [Grade] {
        guard !sheet.fullName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }
        var rows: [[String]] = []
        for url in googleCSVExportURLs(from: sheet.url) {
            do {
                let (data, response) = try await session.data(from: url)
                try validate(response)
                guard let text = String(data: data, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    continue
                }
                rows = parseCSV(text)
                if !rows.isEmpty {
                    break
                }
            } catch {
                continue
            }
        }
        guard !rows.isEmpty,
              let match = matchedPersonRange(rows: rows, fullName: sheet.fullName) else {
            return []
        }
        let title = await googleSheetTitle(from: sheet.url) ?? sheet.resolvedTitle
        let headerIndex = headerRowIndex(rows: rows, matchIndex: match.startRow)
        var grades: [Grade] = []
        for rowIndex in match.startRow..<match.endRow {
            guard rowIndex < rows.count else { continue }
            let row = rows[rowIndex]
            let rowLabel = rangeRowLabel(row: row, personColumnIndex: match.personColumnIndex)
            for (columnIndex, rawValue) in row.enumerated() {
                let value = normalizedText(rawValue)
                guard !value.isEmpty else { continue }
                let isPersonCell = rowIndex == match.startRow && columnIndex == match.personColumnIndex
                let isEmptyStructuralColumn = columnIndex < match.personColumnIndex && rowLabel.isEmpty
                guard !isEmptyStructuralColumn else { continue }
                grades.append(
                    Grade(
                        discipline: header(
                            for: columnIndex,
                            rows: rows,
                            headerIndex: headerIndex,
                            rowLabel: isPersonCell ? "" : rowLabel
                        ),
                        controlType: "Частная таблица",
                        value: value,
                        points: "",
                        date: "",
                        teacher: title,
                        status: sheet.id.uuidString,
                        sourceTitle: title,
                        isPrivate: true
                    )
                )
            }
        }
        return grades
    }

    private func googleCSVExportURLs(from value: String) -> [URL] {
        guard let sheetID = value.range(of: #"/spreadsheets/d/([A-Za-z0-9_-]+)"#, options: .regularExpression)
            .map({ String(value[$0]).replacingOccurrences(of: "/spreadsheets/d/", with: "") }) else {
            return []
        }
        let gid = value.range(of: #"[?#&]gid=([0-9]+)"#, options: .regularExpression)
            .map { String(value[$0]).components(separatedBy: "=").last ?? "0" } ?? "0"
        return [
            URL(string: "https://docs.google.com/spreadsheets/d/\(sheetID)/export?format=csv&gid=\(gid)"),
            URL(string: "https://docs.google.com/spreadsheets/d/\(sheetID)/gviz/tq?tqx=out:csv&gid=\(gid)"),
            URL(string: "https://docs.google.com/spreadsheets/d/\(sheetID)/gviz/tq?tqx=out:csv")
        ].compactMap { $0 }
    }

    private func googleSheetTitle(from value: String) async -> String? {
        guard let sheetID = value.range(of: #"/spreadsheets/d/([A-Za-z0-9_-]+)"#, options: .regularExpression)
            .map({ String(value[$0]).replacingOccurrences(of: "/spreadsheets/d/", with: "") }),
              let url = URL(string: "https://docs.google.com/spreadsheets/d/\(sheetID)/edit") else {
            return nil
        }
        do {
            let (data, response) = try await session.data(from: url)
            try validate(response)
            guard let text = String(data: data, encoding: .utf8) else { return nil }
            if let ogRange = text.range(of: #"<meta property="og:title" content="([^"]+)""#, options: .regularExpression) {
                return cleanGoogleTitle(String(text[ogRange]))
            }
            if let titleRange = text.range(of: #"<title>[\s\S]*?</title>"#, options: .regularExpression) {
                return cleanGoogleTitle(String(text[titleRange]))
            }
        } catch {
            return nil
        }
        return nil
    }

    private func cleanGoogleTitle(_ value: String) -> String {
        var text = value
            .replacingOccurrences(of: #"<meta property="og:title" content=""#, with: "")
            .replacingOccurrences(of: #"""#, with: "")
            .replacingOccurrences(of: "<title>", with: "")
            .replacingOccurrences(of: "</title>", with: "")
        text = text.replacingOccurrences(of: " - Google Таблицы", with: "")
            .replacingOccurrences(of: " - Google Sheets", with: "")
        return normalizedText(text).isEmpty ? "Google таблица" : normalizedText(text)
    }

    private func parseCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var isQuoted = false
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let nextIndex = text.index(after: index)
            if character == "\"" {
                if isQuoted, nextIndex < text.endIndex, text[nextIndex] == "\"" {
                    field.append("\"")
                    index = text.index(after: nextIndex)
                    continue
                }
                isQuoted.toggle()
            } else if character == "," && !isQuoted {
                row.append(field)
                field = ""
            } else if character.isNewline && !isQuoted {
                // «\r\n» в Swift — один символ, сравнение с "\n" его не находило.
                row.append(field)
                rows.append(row)
                row = []
                field = ""
            } else {
                field.append(character)
            }
            index = nextIndex
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows.filter { row in
            row.contains { !normalizedText($0).isEmpty }
        }
    }

    private func matchedPersonRange(rows: [[String]], fullName: String) -> (startRow: Int, endRow: Int, personColumnIndex: Int)? {
        let normalizedName = normalizedPerson(fullName)
        let nameTokens = normalizedText(fullName)
            .split(separator: " ")
            .map { normalizedPerson(String($0)) }
            .filter { !$0.isEmpty }
        guard !normalizedName.isEmpty, nameTokens.count >= 2 else { return nil }

        var matchRow: Int?
        var matchColumn: Int?
        for (rowIndex, row) in rows.enumerated() {
            for (columnIndex, cell) in row.enumerated() {
                let normalizedCell = normalizedPerson(cell)
                guard !normalizedCell.isEmpty, !isPersonHeader(cell) else { continue }
                let joinedRow = normalizedPerson(row.joined(separator: " "))
                if normalizedCell.contains(normalizedName) || joinedRow.contains(normalizedName) {
                    matchRow = rowIndex
                    matchColumn = columnIndex
                    break
                }
            }
            if matchRow != nil { break }
        }

        guard let startRow = matchRow, let personColumnIndex = matchColumn else {
            return nil
        }

        var endRow = rows.count
        for rowIndex in (startRow + 1)..<rows.count {
            if looksLikePersonRow(rows[rowIndex], startingAt: personColumnIndex) {
                endRow = rowIndex
                break
            }
        }
        return (startRow, endRow, personColumnIndex)
    }

    private func headerRowIndex(rows: [[String]], matchIndex: Int) -> Int {
        guard matchIndex >= 0 else { return 0 }
        for index in stride(from: matchIndex, through: 0, by: -1) {
            let rowText = rows[index].map(normalizedPerson).joined(separator: " ")
            if rowText.contains("фио") || rowText.contains("фио") || rowText.contains("фамилия") {
                return index
            }
        }
        return 0
    }

    private func header(for columnIndex: Int, rows: [[String]], headerIndex: Int, rowLabel: String = "") -> String {
        var parts: [String] = []
        for index in stride(from: headerIndex, through: 0, by: -1) {
            guard columnIndex < rows[index].count else { continue }
            let value = normalizedText(rows[index][columnIndex])
            if !value.isEmpty && !parts.contains(value) {
                parts.insert(value, at: 0)
            }
            if parts.count >= 2 {
                break
            }
        }
        if !rowLabel.isEmpty {
            parts.append(rowLabel)
        }
        return parts.isEmpty ? "Столбец \(columnIndex + 1)" : parts.joined(separator: " / ")
    }

    private func rangeRowLabel(row: [String], personColumnIndex: Int) -> String {
        guard personColumnIndex > 0 else { return "" }
        return row.prefix(personColumnIndex)
            .map(normalizedText)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private func isPersonHeader(_ value: String) -> Bool {
        let normalized = normalizedPerson(value)
        return normalized == "фио" || normalized.contains("фамилия") || normalized.contains("студент")
    }

    private func looksLikePersonName(_ value: String) -> Bool {
        let normalized = normalizedText(value)
        guard !normalized.isEmpty, !isPersonHeader(normalized) else { return false }
        let words = normalized.split(separator: " ").map(String.init)
        guard words.count >= 2 else { return false }
        let cyrillicWords = words.filter { word in
            word.range(of: #"[А-Яа-яЁё]{2,}"#, options: .regularExpression) != nil
        }
        return cyrillicWords.count >= 2
    }

    private func looksLikePersonRow(_ row: [String], startingAt index: Int) -> Bool {
        guard index < row.count else { return false }
        let combined = row[index..<min(row.count, index + 4)].joined(separator: " ")
        return looksLikePersonName(combined)
    }

    private func normalizedPerson(_ value: String) -> String {
        value.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
    }

    private func normalizedText(_ value: String) -> String {
        value.replacingOccurrences(of: "\u{00a0}", with: " ")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

/// Ошибка с HTTP-кодом не-2xx ответа бэкенда — чтобы UI показал точную причину.
struct BackendStatusError: Error {
    let statusCode: Int
    /// Машинный код причины из тела ответа («eios_auth», «eios_throttled», «eios_unavailable»,
    /// «eios_mobile_api_closed» — EIOS-BE кладёт его рядом с detail). Пустая строка — кода не было.
    var code: String
    /// Готовое сообщение сервера для человека (тот же «detail»).
    var detail: String

    init(statusCode: Int, code: String = "", detail: String = "") {
        self.statusCode = statusCode
        self.code = code
        self.detail = detail
    }

    /// Тело не-2xx ответа: {"detail": "…", "code": "…"} (EIOS-BE). Клиент различает причины
    /// ЭИОС по коду — неверный пароль, «слишком много попыток», «ЭИОС не отвечает» —
    /// вместо догадки по номеру статуса.
    init(statusCode: Int, data: Data?) {
        self.init(statusCode: statusCode)
        guard let data,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        if let code = object["code"] as? String { self.code = code }
        if let detail = object["detail"] as? String { self.detail = detail }
    }
}

private struct BasicResponse: Decodable { let ok: Bool }
private struct ScheduleResponse: Decodable { let lessons: [Lesson] }
private struct ScheduleRangeResponse: Decodable { let days: [String: [Lesson]] }
private struct TeacherWeekResponse: Decodable { let days: [ScheduleDay] }
private struct InstitutionsResponse: Decodable { let items: [RemoteInstitution] }
private struct TeachersResponse: Decodable { let teachers: [Teacher] }
private struct ExamsResponse: Decodable { let exams: [Exam] }
private struct RetakesResponse: Decodable { let retakes: [Retake] }
private struct GradesResponse: Decodable { let grades: [Grade] }
private struct CertificatesResponse: Decodable { let items: [CertificateRequest] }
private struct CourseTasksResponse: Decodable { let items: [CourseTask] }
private struct CertificateOrderResponse: Decodable {
    let ok: Bool
    var items: [CertificateRequest]?
}
private struct CertificateTypesResponse: Decodable { let items: [CertificateType] }

private extension DateFormatter {
    static let apiDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd.MM.yyyy"
        return formatter
    }()

    static let apiDayMonth: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd.MM"
        return formatter
    }()

    static let examDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd.MM.yyyy"
        return formatter
    }()
}

private extension CertificateType {
    /// Ровно те виды, что принимает форма ЭИОС: другие названия она отклоняет.
    static let defaults = ["По месту требования", "Результаты сессии", "В Пенсионный фонд", "В органы соцзащиты",
                           "История приказов"].map { CertificateType(id: $0, title: $0) }
}
