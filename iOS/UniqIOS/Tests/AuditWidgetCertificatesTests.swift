import XCTest
@testable import UniqIOS

/// Регрессии аудита 17.12: план виджета и заказ справки (IOS-085 … IOS-092).
final class AuditWidgetCertificatesTests: XCTestCase {
    // MARK: Помощники

    /// Заглушка AppAPI: замыкания на справки и расписание, всё прочее — пусто (сеть не трогаем).
    private final class AuditStubAPI: AppAPI {
        var validateResult = true
        var certificatesHandler: ((SibsutisCredentials, Bool) async throws -> [CertificateRequest])?
        var createHandler: ((String, Int, SibsutisCredentials) async throws -> [CertificateRequest])?
        var typesHandler: (() async throws -> [CertificateType])?
        var rangeHandler: (([Date]) -> [Date: [Lesson]]?)?
        var dayHandler: ((Date) throws -> [Lesson])?

        func institutions() async throws -> [AcademicInstitution] { AcademicInstitution.all }
        func groups() async throws -> [StudyGroup] { [] }
        func groups(institutionID: String) async throws -> [StudyGroup] { [] }
        func lessons(for day: Date, group: String) async throws -> [Lesson] { try dayHandler?(day) ?? [] }
        func lessons(for day: Date, group: String, institutionID: String) async throws -> [Lesson] {
            try dayHandler?(day) ?? []
        }
        func lessonsRange(for days: [Date], group: String, institutionID: String) async throws -> [Date: [Lesson]]? {
            rangeHandler?(days)
        }
        func teacherWeek(for teacherQuery: String, weekOf date: Date) async throws -> [ScheduleDay] { [] }
        func teachers() async throws -> [Teacher] { [] }
        func exams(group: String) async throws -> [Exam] { [] }
        func retakes(group: String) async throws -> [Retake] { [] }
        func serviceStatus() async -> ServiceStatus? { nil }
        func grades(credentials: SibsutisCredentials) async throws -> [Grade] { [] }
        func privateGrades(sheets: [PrivateGradeSheet]) async throws -> [Grade] { [] }
        func backendPrivateGrades(fullName: String, url: String) async -> [Grade] { [] }
        func certificates(credentials: SibsutisCredentials, force: Bool) async throws -> [CertificateRequest] {
            try await certificatesHandler?(credentials, force) ?? []
        }
        func certificateTypes() async throws -> [CertificateType] { try await typesHandler?() ?? [] }
        func validateCredentials(_ credentials: SibsutisCredentials) async throws -> Bool { validateResult }
        func createCertificate(type: String, amount: Int, credentials: SibsutisCredentials) async throws -> [CertificateRequest] {
            try await createHandler?(type, amount, credentials) ?? []
        }
        func reportError(text: String) async throws {}
    }

    /// Свидетель перезагрузок: какие виды виджетов просит перерисовать стор (IOS-090).
    private final class WidgetReloadSpy: WidgetReloading {
        private let lock = NSLock()
        private var recordedKinds: [String] = []
        private var recordedAll = 0
        var kinds: [String] { lock.withLock { recordedKinds } }
        var reloadAllCount: Int { lock.withLock { recordedAll } }
        func reloadTimelines(ofKind kind: String) { lock.withLock { recordedKinds.append(kind) } }
        func reloadAllTimelines() { lock.withLock { recordedAll += 1 } }
    }

    /// Счётчик вызовов заглушки (замыкания зовутся последовательно на await).
    private final class Counter {
        var value = 0
    }

    private func lesson(_ start: String, _ end: String, _ name: String) -> Lesson {
        Lesson(start: start, end: end, name: name, type: "лекция", teachers: [], room: "а.422")
    }

    /// Снимки в App Group тестовый хост видит: перед тестом гасим чужие, после — свои.
    private func resetWidgetSnapshots() {
        WidgetStore.clear()
        WidgetStore.saveCertificates(WidgetCertificates(items: [], connected: false, updatedAt: Date()))
    }

    /// Подключённый ЭИОС без сети и без демо: вуз берём текущий у стора, логин — синтетический.
    @MainActor
    private func connectEIOS(_ store: AppStore) {
        UserDefaults.standard.set(store.currentInstitution.id, forKey: "eios.credentials.institution")
        store.credentials = SibsutisCredentials(login: "st-audit-test", password: "пароль-тест")
        store.credentialsVerified = true
    }

    // MARK: IOS-088 — неизвестное воскресенье не подменяется свободным днём

    /// Вуз ответил неделей без воскресенья (день не публиковался): в снимке для виджета воскресенья
    /// быть не должно, а «Ближайшая пара» обязана считать неделю неизвестной, а не свободной.
    @MainActor
    func testWidgetSnapshotLeavesAnUnloadedSundayUnknown() async throws {
        // Режим преподавателя выключаем: иначе пары пошли бы другим источником, а не в заглушку.
        let teacherKeys = [TeacherScheduleSettings.enabledKey, TeacherScheduleSettings.nameKey, TeacherScheduleSettings.groupKey]
        let savedTeacherValues = teacherKeys.map { UserDefaults.standard.object(forKey: $0) }
        for key in teacherKeys { UserDefaults.standard.removeObject(forKey: key) }
        UserDefaults.standard.removeObject(forKey: "feature.widget")
        resetWidgetSnapshots()
        defer {
            for (key, value) in zip(teacherKeys, savedTeacherValues) {
                if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            }
            resetWidgetSnapshots()
        }

        let group = "Виджет-Тест-\(UUID().uuidString.prefix(6))"
        let stub = AuditStubAPI()
        let store = AppStore(api: stub)
        store.setWidgetEnabled(true)
        store.schedulePreloadRange = .week
        store.group = group

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .timoraNow)
        let window = (0...7).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        let sunday = try XCTUnwrap(window.first { calendar.component(.weekday, from: $0) == 1 },
                                   "в окне виджета всегда есть одно воскресенье")
        let sundayKey = WidgetPlan.key(sunday, calendar: calendar)

        stub.rangeHandler = { days in
            // Неделя опубликована, но воскресенья в ответе нет: день неизвестен, а не свободен.
            Dictionary(uniqueKeysWithValues: days.filter { !calendar.isDate($0, inSameDayAs: sunday) }.map { ($0, []) })
        }
        stub.dayHandler = { day in
            if calendar.isDate(day, inSameDayAs: sunday) { throw URLError(.notConnectedToInternet) }
            return []
        }

        await store.prefetchScheduleRange(startingAt: today)
        store.timoraPublishWidget(force: true)

        let schedule = WidgetStore.load()
        let days = schedule?.days ?? []
        XCTAssertNil(days.first { $0.date == sundayKey },
                     "Дня, которого нет в памяти, в снимке быть не должно — тем более как «свободного»")
        // Контроль: известный свободный день (сегодня ответен пустым) в снимке остаётся.
        let todayEntry = try XCTUnwrap(days.first { $0.date == WidgetPlan.key(today, calendar: calendar) })
        XCTAssertTrue(todayEntry.lessons.isEmpty)
        // Реальный вход плана «Ближайшая пара»: неизвестные дни нельзя объявлять свободной неделей.
        guard case .unknown = NextLessonPlan.state(schedule, now: .timoraNow, calendar: calendar) else {
            return XCTFail("Незнакомое воскресенье нельзя показывать как свободную неделю")
        }

        // Уборка: синтетические дни не должны остаться в файловом кэше расписания.
        let institution = store.currentInstitution.id
        for offset in -7...7 {
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            let key = "\(institution)|\(group.uppercased())|\(WidgetPlan.key(date))"
            ProtectedFileCache.remove(namespace: ProtectedFileCache.Namespace.lessons.rawValue, key: key)
        }
    }

    // MARK: IOS-090 — смена расписания перезагружает только виджеты расписания

    @MainActor
    func testScheduleChangeReloadsOnlyTheScheduleWidgets() {
        resetWidgetSnapshots()
        defer { resetWidgetSnapshots() }
        UserDefaults.standard.removeObject(forKey: "feature.widget")
        defer { UserDefaults.standard.removeObject(forKey: "feature.widget") }
        let store = AppStore(api: AuditStubAPI())
        store.setWidgetEnabled(true)
        let spy = WidgetReloadSpy()
        store.widgetReloader = spy

        store.todayLessons = [lesson("09:00", "10:30", "Физика")]
        store.timoraPublishWidget(force: true)
        XCTAssertEqual(spy.kinds, ["TimoraScheduleWidget", "TimoraNextLessonWidget"])
        XCTAssertEqual(spy.reloadAllCount, 0, "Обновление расписания не должно перезагружать все виджеты разом")

        // То же расписание повторно не публикуем (дедуп по снимку).
        store.timoraPublishWidget()
        XCTAssertEqual(spy.kinds, ["TimoraScheduleWidget", "TimoraNextLessonWidget"])

        // Расписание изменилось — перезагружаются только виджеты расписания, виджет справок не трогается.
        store.todayLessons = [lesson("09:00", "10:30", "Физика"), lesson("10:40", "12:10", "Математика")]
        store.timoraPublishWidget()
        XCTAssertEqual(spy.kinds, ["TimoraScheduleWidget", "TimoraNextLessonWidget",
                                   "TimoraScheduleWidget", "TimoraNextLessonWidget"])
        XCTAssertFalse(spy.kinds.contains(WidgetStore.certificatesKind),
                       "Смена расписания не должна перезагружать виджет справок")
        XCTAssertEqual(spy.reloadAllCount, 0)
    }

    /// Обновление истории справок перезагружает ровно виджет справок — и снимок реально сохраняется.
    @MainActor
    func testCertificatesWidgetUpdatesItsOwnKindOnly() {
        resetWidgetSnapshots()
        defer { resetWidgetSnapshots() }
        let store = AppStore(api: AuditStubAPI())
        let spy = WidgetReloadSpy()
        store.widgetReloader = spy

        let request = CertificateRequest(id: "st-widget-\(UUID().uuidString.prefix(6))", text: "Справка для военкомата",
                                         status: "", created: "", stage: "processing")
        store.certificates = [request]

        XCTAssertEqual(spy.kinds, [WidgetStore.certificatesKind],
                       "Справочный виджет перезагружается адресно, расписочные — не трогаются")
        XCTAssertEqual(spy.reloadAllCount, 0)
        XCTAssertEqual(WidgetStore.loadCertificates()?.items.map(\.id), [request.id],
                       "Снимок справок для виджета должен обновиться вместе с экраном")
    }

    // MARK: IOS-092 — пустой ответ заказа и сбой загрузки не стирают историю на экране

    /// Заказ не вернул новую заявку, повторная загрузка истории упала: список на экране остаётся,
    /// успех не указывает на старую заявку, ошибка честно показывается.
    @MainActor
    func testEmptyOrderAnswerDoesNotWipeTheShownHistory() async {
        let stub = AuditStubAPI()
        let store = AppStore(api: stub)
        connectEIOS(store)
        defer { UserDefaults.standard.removeObject(forKey: "eios.credentials.institution") }
        let old = CertificateRequest(id: "st-old-\(UUID().uuidString.prefix(6))", text: "По месту требования",
                                     status: "", created: "19.12.2026", stage: "submitted")
        store.certificates = [old]

        let calls = Counter()
        stub.certificatesHandler = { _, _ in
            calls.value += 1
            if calls.value == 1 { return [old] }        // базовая история перед заказом
            throw URLError(.notConnectedToInternet)     // повторная загрузка после заказа падает
        }
        stub.createHandler = { _, _, _ in [] }          // ЭИОС не вернул заявку с новым id

        let created = await store.createCertificate(type: "По месту требования", amount: 1)

        XCTAssertNil(created, "Успех не может указывать на старую заявку, когда новой не было")
        XCTAssertEqual(store.certificates, [old], "Пустой ответ заказа не вправе затирать историю на экране")
        XCTAssertNotNil(store.certificatesError, "Ошибка подтверждения должна быть видна на экране")
        XCTAssertNotNil(store.toast)
    }

    /// Сбой загрузки истории не стирает уже показанные заявки — только сообщает об ошибке.
    @MainActor
    func testFailedHistoryLoadKeepsTheShownCertificates() async {
        let stub = AuditStubAPI()
        let store = AppStore(api: stub)
        connectEIOS(store)
        defer { UserDefaults.standard.removeObject(forKey: "eios.credentials.institution") }
        let old = CertificateRequest(id: "st-keep-\(UUID().uuidString.prefix(6))", text: "Справка для военкомата",
                                     status: "", created: "19.12.2026", stage: "processing")
        store.certificates = [old]
        stub.certificatesHandler = { _, _ in throw URLError(.notConnectedToInternet) }

        await store.timoraLoadCertificates(force: true)

        XCTAssertEqual(store.certificates, [old], "Сбой ЭИОС не стирает уже показанную историю")
        XCTAssertNotNil(store.certificatesError)
        if case .loaded = store.certificatesState {} else {
            XCTFail("Экран должен выйти из состояния загрузки, даже когда история не обновилась")
        }
    }
}
