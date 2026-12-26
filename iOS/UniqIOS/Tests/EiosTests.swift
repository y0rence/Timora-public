import XCTest
import PDFKit
import WebKit
import SwiftUI
import UIKit
@testable import UniqIOS

/// Раздел «Задания и тесты ЭИОС» в приложении: разбор ответов сервера, переходы внутри раздела,
/// кэш файлов и весь путь студента — от списка работ до разбора попытки — на вымышленных данных, без сети.
final class EiosTests: XCTestCase {
    private func offlineSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EiosNoNetwork.self]
        return URLSession(configuration: configuration)
    }

    // MARK: Ответы сервера

    func testWorkListDecodesLeniently() throws {
        let json = """
        {"items":[
          {"id":"assign:10","kind":"assign","title":"Лабораторная 1","course":"ООП","courseId":2,"cmid":110,
           "due":1762000000,"opens":0,"status":"new","statusText":"Не отправлено","overdue":false,"actionable":true,
           "url":"https://eios.sibsutis.ru/mod/assign/view.php?id=110"},
          {"id":"quiz:3","kind":"quiz","title":"Контрольная","course":"Математика","courseId":3,"cmid":103,
           "due":0,"opens":0,"status":"inprogress","statusText":"Попытка не завершена","overdue":false,
           "actionable":true,"url":"https://eios.sibsutis.ru/mod/quiz/view.php?id=103",
           "attempts":1,"allowed":3,"best":7.5,"grade":10},
          {"id":"assign:4"}
        ],
         "courses":[{"id":2,"name":"ООП","short":"ООП","summary":"","image":"/api/mini/eios/file/abc/cover.png",
                     "progress":null,"favourite":true,"lastAccess":0,"past":false},
                    {"id":9,"name":"Курс без обложки","progress":40}],
         "updated":1762000000,"partial":true}
        """
        let work = try JSONDecoder().decode(EiosWorkResponse.self, from: Data(json.utf8))
        XCTAssertEqual(work.items.count, 3)
        XCTAssertTrue(work.partial)
        XCTAssertEqual(work.items[0].task.link?.absoluteString, "https://eios.sibsutis.ru/mod/assign/view.php?id=110")
        XCTAssertEqual(work.items[1].best, 7.5)
        XCTAssertEqual(work.items[1].allowed, 3)
        XCTAssertEqual(work.items[2].title, "")                    // урезанный элемент не роняет список
        XCTAssertFalse(work.items[2].actionable)
        XCTAssertEqual(work.courses[0].image, "/api/mini/eios/file/abc/cover.png")
        XCTAssertNil(work.courses[0].progress)
        XCTAssertEqual(work.courses[1].progress, 40)
    }

    func testAttemptPageDecodesMixedNumbers() throws {
        let json = """
        {"attempt":{"id":77,"state":"inprogress","page":1,"nextPage":-1,"pages":2},
         "questions":[
           {"slot":1,"number":1,"type":"multichoice","html":"<p>а</p>","status":"Not yet answered","state":"todo","maxMark":"1.00000"},
           {"slot":2,"number":"2","type":"essay","html":"","maxMark":null,"blocked":true},
           {"slot":3,"number":null,"type":"ordering","html":"<p>в</p>","maxMark":2,"supported":false}
         ],
         "nav":[{"slot":1,"number":1,"page":0,"answered":true,"status":"Answered"},
                {"slot":2,"number":"2","page":1,"answered":false},
                {"slot":3,"number":null,"page":1,"answered":true}],
         "endTime":1762000900,"now":1762000000,"messages":["Время идёт"]}
        """
        let page = try JSONDecoder().decode(EiosAttemptPage.self, from: Data(json.utf8))
        XCTAssertEqual(page.attempt.nextPage, -1)
        XCTAssertEqual(page.questions[0].number, "1")
        XCTAssertEqual(page.questions[0].maxMark, 1)
        XCTAssertEqual(page.questions[1].number, "2")
        XCTAssertNil(page.questions[1].maxMark)
        XCTAssertTrue(page.questions[1].blocked)
        XCTAssertNil(page.questions[2].number)
        XCTAssertFalse(page.questions[2].supported)
        XCTAssertEqual(page.nav.count, 3)
        XCTAssertEqual(page.nav[1].status, "")
        XCTAssertNil(page.nav[2].number)
        XCTAssertEqual(page.endTime - page.now, 900)
    }

    func testNestedObjectsFallBackInsteadOfFailing() throws {
        let quiz = try JSONDecoder().decode(EiosQuizInfo.self, from: Data(#"{"quiz":null,"attempts":"oops"}"#.utf8))
        XCTAssertEqual(quiz.quiz.id, 0)
        XCTAssertTrue(quiz.attempts.isEmpty)
        XCTAssertTrue(quiz.canAttempt)
        let saved = try JSONDecoder().decode(EiosSaveResponse.self, from: Data(#"{"state":"finished"}"#.utf8))
        XCTAssertEqual(saved.state, "finished")
        XCTAssertNil(saved.review)
        XCTAssertNil(saved.page)
    }

    func testBadgesFollowStatus() {
        let now = Date.timoraNow
        let tomorrow = Int(Calendar.current.date(byAdding: .day, value: 1, to: now)!.timeIntervalSince1970)
        func work(_ status: String, _ text: String = "", due: Int = 0, actionable: Bool = true) -> EiosWork {
            EiosWork(id: "x", kind: "assign", title: "t", due: due, status: status, statusText: text,
                     overdue: due > 0 && due < Int(now.timeIntervalSince1970), actionable: actionable)
        }
        XCTAssertEqual(work("new", "Не отправлено", due: tomorrow).badge.text, "завтра")
        XCTAssertEqual(work("new", "Не отправлено", due: tomorrow).badge.style, .ink)
        XCTAssertEqual(work("new", "Не отправлено").badge.style, .neutral)          // без срока — нейтрально
        XCTAssertEqual(work("draft", "Черновик — не отправлен").badge.text, "черновик")
        XCTAssertEqual(work("reopened", "Нужна повторная сдача").badge.text, "на доработку")
        XCTAssertEqual(work("inprogress", "Попытка не завершена").badge.text, "не завершён")
        XCTAssertEqual(work("new", "Не отправлено", due: 1).badge.text, "просрочено")
        XCTAssertEqual(work("new", "Не отправлено", due: 1).badge.style, .critical)
        XCTAssertEqual(work("graded", "Оценено", actionable: false).badge.style, .positive)
        XCTAssertEqual(work("quizclosed", "Закрыт", actionable: false).badge.style, .neutral)
    }

    // MARK: Переходы

    @MainActor
    func testRouterKeepsLinksInsideTheSection() {
        let router = EiosRouter()
        router.open(.file(href: "/api/mini/eios/file/ref/%D0%9C%D0%B5%D1%82%D0%BE%D0%B4%D0%B8%D1%87%D0%BA%D0%B0.pdf", name: ""),
                    course: 5)
        XCTAssertEqual(router.sheet?.id, "file:/api/mini/eios/file/ref/%D0%9C%D0%B5%D1%82%D0%BE%D0%B4%D0%B8%D1%87%D0%BA%D0%B0.pdf")
        guard case .file(let file) = router.sheet else { return XCTFail("файл должен открыться окном") }
        XCTAssertEqual(file.name, "Методичка.pdf")
        router.sheet = nil

        router.open(.module(cm: 12, mod: "page"), course: 5)
        XCTAssertEqual(router.path, [.module(course: 5, cmid: 12, known: nil)])
        router.open(.course(id: 9), course: 5)
        XCTAssertEqual(router.path.last, .course(9))
        XCTAssertTrue(router.sheet == nil)

        router.open(.external(href: "https://example.com/lecture"), course: 5)
        XCTAssertEqual(router.sheet?.id, "safari:https://example.com/lecture")
        router.sheet = nil
        router.open(.external(href: "javascript:alert(1)"), course: 5)             // не http(s) — не открываем
        router.open(.external(href: "mailto:a@b.ru"), course: 5)
        XCTAssertNil(router.sheet)

        router.open(.submit(name: "q1:1_-tryfirst"), course: 5)                    // обрабатывает экран попытки
        XCTAssertEqual(router.path.count, 2)

        let single = EiosModule(id: 31, type: "resource", name: "Lecture.pdf", files: [EiosFile(name: "Lecture.pdf", url: "/api/mini/eios/file/a/Lecture.pdf")])
        router.open(single, course: 5)
        XCTAssertEqual(router.sheet?.id, "file:/api/mini/eios/file/a/Lecture.pdf")  // одиночный файл — сразу окном
        router.sheet = nil
        let folder = EiosModule(id: 32, type: "folder", name: "Код", files: single.files)
        router.open(folder, course: 5)
        XCTAssertEqual(router.path.last, .module(course: 5, cmid: 32, known: folder))
    }

    @MainActor
    func testSectionOnlyOpensForSibsutisWithLogin() {
        let store = EiosStore(session: offlineSession())
        XCTAssertFalse(store.configure(.init(credentials: SibsutisCredentials(login: "", password: "x"), institution: "sibsutis")))
        XCTAssertFalse(store.configure(.init(credentials: SibsutisCredentials(login: "student", password: "x"), institution: "ngmu")))
        XCTAssertTrue(store.configure(.init(credentials: SibsutisCredentials(login: "student", password: ""), institution: "sibsutis")))
        XCTAssertFalse(store.isDemo)
        store.forget()
    }

    // MARK: Оформление и подписи

    func testWebDocumentAlwaysReportsHeightAndStaysTransparentInline() {
        let inline = EiosWebStyle.document("<p>Текст</p>", inline: true, interactive: false)
        XCTAssertTrue(inline.contains("background:transparent"))
        XCTAssertTrue(inline.contains("ResizeObserver"))            // высоту сообщаем и без взаимодействия
        XCTAssertFalse(inline.contains("padding:14px 18px"))
        let full = EiosWebStyle.document("<p>Текст</p>", inline: false, interactive: true)
        XCTAssertTrue(full.contains("prefers-color-scheme:dark"))
        XCTAssertTrue(full.contains("var(--bg)"))
    }

    func testFormatHelpers() {
        XCTAssertEqual(EiosFormat.grade(4.5), "4,5")
        XCTAssertEqual(EiosFormat.grade(5), "5")
        XCTAssertEqual(EiosFormat.grade(nil), "")
        XCTAssertEqual(EiosFormat.duration(2700), "45 минут")
        XCTAssertEqual(EiosFormat.duration(5400), "1 час 30 минут")
        XCTAssertEqual(EiosFormat.duration(0), "")
        XCTAssertEqual(EiosFormat.points(1), "1 балл")
        XCTAssertEqual(EiosFormat.points(2), "2 балла")
        XCTAssertEqual(EiosFormat.points(1.5), "1,5 балла")
        XCTAssertEqual(EiosFormat.points(5), "5 баллов")
        XCTAssertEqual(EiosFormat.points(nil), "")
        XCTAssertEqual(EiosFormat.clock(2700), "45:00")
        XCTAssertEqual(EiosFormat.clock(5405), "1:30:05")
        XCTAssertEqual(EiosFormat.clock(-5), "00:00")
        XCTAssertEqual(EiosFormat.attempts(0), "без ограничения")
        XCTAssertEqual(EiosFormat.attempts(3), "3 попытки")
        XCTAssertEqual(EiosFormat.plain("<p>А &amp; <b>Б</b></p><script>x()</script>  В&nbsp;Г  "), "А & Б В Г")
        XCTAssertEqual(EiosFormat.site(mod: "quiz", cmid: 34), "https://eios.sibsutis.ru/mod/quiz/view.php?id=34")
        XCTAssertEqual(EiosQuizView.names(["ddmarker", "ordering", "unknown"]), "метки на рисунке, расстановка по порядку")
        XCTAssertEqual(EiosQuizView.otherRules(["Попыток: 2", "Ограничение по времени: 45 минут", "Откроется: 5 дек",
                                                 "Закрывается: 10 дек", "Для входа нужен пароль"]), ["Для входа нужен пароль"])
        XCTAssertTrue(EiosWebStyle.css(inline: true).contains("font:13.5px/1.58 -apple-system"))
        XCTAssertTrue(EiosWebStyle.css(inline: false).contains("font:15.0px/1.58 -apple-system"))
    }

    func testFileHelpers() {
        let pdf = EiosFile(name: "a/Методичка.PDF", url: "/api/mini/eios/file/x/a.pdf", size: 1_468_006)
        XCTAssertTrue(pdf.isPDF)
        XCTAssertEqual(pdf.sizeText, "1.4 МБ")
        XCTAssertEqual(pdf.symbol, "doc.richtext")
        let image = EiosFile(name: "diagram.png", url: "u", size: 2048, mime: "")
        XCTAssertTrue(image.isImage)
        XCTAssertEqual(image.sizeText, "2.0 КБ")
        XCTAssertEqual(image.symbol, "photo")
        XCTAssertNil(EiosFile(name: "x.txt", url: "u").sizeText)
        XCTAssertEqual(EiosFile(name: "plan.xlsx", url: "u").symbol, "tablecells")
        XCTAssertEqual(EiosFile(name: "pack.zip", url: "u").symbol, "doc.zipper")
    }

    // MARK: Весь путь на вымышленных данных

    @MainActor
    func testDemoWalksFromWorkListToAttemptReviewWithoutNetwork() async throws {
        let store = EiosStore(session: offlineSession())
        store.useDemo()
        XCTAssertTrue(store.isDemo)
        await store.loadWork()
        let work = try XCTUnwrap(store.work)
        XCTAssertEqual(work.items.count, 8)
        XCTAssertEqual(work.items.first?.id, "demo:assign:5")        // просроченное — первым
        XCTAssertEqual(work.courses.count, 5)
        // Те же id, что у «Дедлайнов ЭИОС» демо-аккаунта: строка дедлайна открывает работу в разделе.
        for task in ReviewDemo.courseTasks() {
            XCTAssertTrue(work.items.contains { $0.id == task.id }, task.id)
        }

        let content = try await store.content(course: EiosDemo.oop)
        XCTAssertEqual(content.sections.count, 2)
        XCTAssertEqual(content.sections[0].modules.count, 8)
        let page = try await store.page(course: EiosDemo.oop, cmid: 1014)
        XCTAssertTrue(page.html.contains("Наследование"))
        let book = try await store.page(course: EiosDemo.web, cmid: 1033)
        XCTAssertEqual(book.chapters.count, 2)
        let lab = try await store.assignment(course: EiosDemo.oop, cmid: 1013)
        XCTAssertEqual(lab.status, "new")
        XCTAssertFalse(lab.intro.isEmpty)

        let info = try await store.quiz(course: EiosDemo.math, cmid: 1021)
        XCTAssertTrue(info.canAttempt)
        XCTAssertEqual(info.quiz.attemptsAllowed, 2)
        let attempt = try await store.startAttempt(quiz: 1021, password: "")
        XCTAssertEqual(attempt, 1)
        let first = try await store.attemptPage(quiz: 1021, attempt: 1, page: 0, password: "")
        XCTAssertEqual(first.questions.count, 2)
        XCTAssertEqual(first.nav.count, 4)
        XCTAssertEqual(first.attempt.nextPage, 1)
        XCTAssertEqual(first.attempt.pages, 2)

        let saved = try await store.save(quiz: 1021, attempt: 1, data: [
            ["name": "q1:1_answer", "value": "1"], ["name": "q2:1_answer", "value": "0"],
            ["name": "q2:1_answer", "value": "1"], ["name": "q1:1_:sequencecheck", "value": "1"],
        ], finish: false, timeup: false, goto: 1, password: "")
        XCTAssertEqual(saved.state, "inprogress")
        XCTAssertEqual(saved.page?.attempt.page, 1)                 // «Далее»: следующая страница в том же ответе
        let back = try await store.attemptPage(quiz: 1021, attempt: 1, page: 0, password: "")
        XCTAssertTrue(back.questions[0].html.contains("checked"))   // ответы предыдущей страницы не потерялись
        XCTAssertTrue(back.questions[1].html.components(separatedBy: "checked").count == 3)

        let done = try await store.save(quiz: 1021, attempt: 1, data: [
            ["name": "q3:1_answer", "value": "e"], ["name": "q4:1_p1", "value": "1"],
        ], finish: true, timeup: false, goto: -1, password: "")
        XCTAssertEqual(done.state, "finished")
        XCTAssertEqual(done.review?.grade, "10 (10,00)")             // первая страница учтена при завершении
        XCTAssertEqual(done.review?.questions.count, 4)

        let closed = try await store.quiz(course: EiosDemo.math, cmid: 1022)
        XCTAssertEqual(closed.best, 8.5)
        let closedReview = try await store.review(quiz: 1022, attempt: 2)
        XCTAssertEqual(closedReview.grade, "8,50 (10,00)")

        // Чего в демо нет — магазин идёт в сеть: без связи это явная ошибка, а не пустой экран.
        do {
            _ = try await store.assignment(course: EiosDemo.math, cmid: 9999)
            XCTFail("задание, которого нет в демо, должно дать ошибку сети")
        } catch {
            XCTAssertEqual(EiosAPIError.describe(error), "Нет соединения с интернетом.")
        }
        store.forget()
        XCTAssertFalse(store.isDemo)
        XCTAssertNil(store.work)
    }

    @MainActor
    func testDemoFilesDecodeAndPageCarriesItsImage() throws {
        let pdf = try XCTUnwrap(EiosDemo.file("demo:pdf:method"))
        XCTAssertGreaterThan(try XCTUnwrap(PDFDocument(data: pdf)).pageCount, 0)
        let image = try XCTUnwrap(EiosDemo.file("demo:img:diagram"))
        XCTAssertGreaterThan(try XCTUnwrap(UIImage(data: image)).size.width, 0)
        XCTAssertEqual(EiosDemo.file("demo:txt:readme"), EiosDemo.file("/api/mini/eios/file/demo/readme.txt"))
        XCTAssertNil(EiosDemo.file("demo:unknown"))
        let html = try XCTUnwrap(EiosDemo.page(course: EiosDemo.oop, cmid: 1014)?.html)
        XCTAssertTrue(html.contains("src=\"data:image/png;base64,"))
        XCTAssertGreaterThan(html.count, 2000)
        XCTAssertTrue(html.contains("data-cm=\"1023\""))
    }

    /// Текст страницы в WebView: картинка из данных расшифровывается, поля вопроса — нативные контролы.
    @MainActor
    func testInlinePageRendersImageAndAnswerFieldsInWebView() async throws {
        let html = try XCTUnwrap(EiosDemo.page(course: EiosDemo.oop, cmid: 1014)?.html)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 2000))
        let loaded = expectation(description: "page loaded")
        let delegate = EiosLoadDelegate(onFinish: { loaded.fulfill() })
        web.navigationDelegate = delegate
        web.loadHTMLString(EiosWebStyle.document(html, inline: true, interactive: true), baseURL: AppConfig.nativeAPIBase)
        await fulfillment(of: [loaded], timeout: 15)
        try await Task.sleep(for: .milliseconds(500))
        let width = try await web.evaluateJavaScript("document.images.length > 0 ? document.images[0].naturalWidth : 0")
        XCTAssertEqual(width as? Int ?? 0, 840, "картинка должна расшифроваться")
        let height = try await web.evaluateJavaScript("document.documentElement.scrollHeight")
        XCTAssertGreaterThan(height as? Int ?? 0, 200)
    }

    func testFileCacheKeepsCopyWhileLinkLives() {
        let link = "/api/mini/eios/file/" + UUID().uuidString + "/a.pdf"
        XCTAssertNil(EiosFileCache.data(link))
        EiosFileCache.store(Data("pdf".utf8), link: link)
        XCTAssertEqual(EiosFileCache.data(link), Data("pdf".utf8))
        XCTAssertNotEqual(EiosFileCache.key(link), EiosFileCache.key(link + "2"))
        EiosFileCache.removeAll()
        XCTAssertNil(EiosFileCache.data(link))
    }
}

private final class EiosNoNetwork: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

private final class EiosLoadDelegate: NSObject, WKNavigationDelegate {
    let onFinish: () -> Void
    init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onFinish() }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { onFinish() }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        onFinish()
    }
}

extension EiosTests {
    @MainActor func testMalformedWebResultCannotBeSavedAsBlankAnswers() throws {
        XCTAssertThrowsError(try EiosWebController.decodeAnswers(nil))
        XCTAssertThrowsError(try EiosWebController.decodeAnswers("bad json"))
        XCTAssertTrue(try EiosWebController.decodeAnswers("[]").isEmpty)
        XCTAssertEqual(try EiosWebController.decodeAnswers(#"[{"name":"answer","value":"yes"}]"#).first?["value"], "yes")
    }
}

// MARK: — EIOS-CLIENT: как приложение объясняет неудачи ЭИОС
//
// Сервер (EIOS-BE) отвечает на каждую ошибку ЭИОС машинным кодом рядом с detail:
// 401 eios_auth — неверный логин или пароль; 429 eios_throttled — слишком много попыток;
// 502 eios_unavailable — ЭИОС не отвечает; 403 eios_mobile_api_closed — вуз закрыл мобильный API.
// Клиент различает причины по коду, а не угадывает по номеру статуса.

/// Заглушка API: настоящая обработка ошибок в AppStore, сети нет.
private final class EiosFailureAPI: AppAPI {
    var authError: Error?               // validateCredentials (вход в ЭИОС)
    var gradesError: Error?             // grades(credentials:)
    var courseTasksError: Error?        // courseTasks(credentials:force:)

    func validateCredentials(_ credentials: SibsutisCredentials) async throws -> Bool {
        if let authError { throw authError }
        return true
    }
    func grades(credentials: SibsutisCredentials) async throws -> [Grade] {
        if let gradesError { throw gradesError }
        return []
    }
    func courseTasks(credentials: SibsutisCredentials, force: Bool) async throws -> [CourseTask] {
        if let courseTasksError { throw courseTasksError }
        return []
    }
    func institutions() async throws -> [AcademicInstitution] { AcademicInstitution.all }
    func groups() async throws -> [StudyGroup] { [] }
    func lessons(for day: Date, group: String) async throws -> [Lesson] { [] }
    func teacherWeek(for teacherQuery: String, weekOf date: Date) async throws -> [ScheduleDay] { [] }
    func teachers() async throws -> [Teacher] { [] }
    func exams(group: String) async throws -> [Exam] { [] }
    func retakes(group: String) async throws -> [Retake] { [] }
    func serviceStatus() async -> ServiceStatus? { nil }
    func privateGrades(sheets: [PrivateGradeSheet]) async throws -> [Grade] { [] }
    func backendPrivateGrades(fullName: String, url: String) async -> [Grade] { [] }
    func certificates(credentials: SibsutisCredentials, force: Bool) async throws -> [CertificateRequest] { [] }
    func certificateTypes() async throws -> [CertificateType] { [] }
    func createCertificate(type: String, amount: Int, credentials: SibsutisCredentials) async throws -> [CertificateRequest] { [] }
    func reportError(text: String) async throws {}
}

final class EiosClientErrorsTests: XCTestCase {
    /// Ответ сервера в формате EIOS-BE: статус и тело {"detail", "code"} — как их приносит NativeAPI.
    private func failure(_ statusCode: Int, _ code: String, _ detail: String) -> BackendStatusError {
        let body = try! JSONSerialization.data(withJSONObject: ["detail": detail, "code": code])
        return BackendStatusError(statusCode: statusCode, data: body)
    }

    /// Тело ошибки разбирается: код и готовый текст едут рядом со статусом.
    func testErrorBodyDecodesCodeAndDetailNextToTheStatus() {
        let body = Data(#"{"detail":"ЭИОС не ответил","code":"eios_unavailable"}"#.utf8)
        let error = BackendStatusError(statusCode: 502, data: body)
        XCTAssertEqual(error.statusCode, 502)
        XCTAssertEqual(error.code, "eios_unavailable")
        XCTAssertEqual(error.detail, "ЭИОС не ответил")
        XCTAssertEqual(BackendStatusError(statusCode: 503, data: nil).code, "")   // тела нет — кода нет
    }

    func testClosedMobileAccessIsDifferentFromAuthenticationError() {
        for code in ["eios_mobile_api_closed", "eios_no_access"] {
            let body = Data("{\"code\":\"\(code)\"}".utf8)
            let error = EiosAPI.error(from: body, status: 403)
            XCTAssertTrue(error.mobileAccessRestricted)
            XCTAssertFalse(error.needsLogin)
        }
        let login = EiosAPI.error(from: Data(#"{"code":"login"}"#.utf8), status: 401)
        XCTAssertTrue(login.needsLogin)
        XCTAssertFalse(login.mobileAccessRestricted)
    }

    /// ЭИОС не отвечает — это не «неверный пароль»: подключение не ломается, предлагают попробовать позже.
    @MainActor
    func testEiosUnavailableDuringSignInIsNotAnAuthFailure() async {
        let api = EiosFailureAPI()
        api.authError = failure(502, "eios_unavailable", "ЭИОС временно недоступен")
        let store = AppStore(api: api)
        let saved = await store.saveCredentials(login: "student", password: "пароль-синтетический")
        XCTAssertFalse(saved)
        XCTAssertEqual(store.toast, "ЭИОС сейчас не отвечает. Попробуйте позже")
        XCTAssertFalse(store.credentialsVerified)
    }

    /// Неверный пароль — разговор про пароль, без «сервер недоступен».
    @MainActor
    func testWrongEiosPasswordNamesThePassword() async {
        let api = EiosFailureAPI()
        api.authError = failure(401, "eios_auth", "Неверный логин или пароль ЭИОС")
        let store = AppStore(api: api)
        let saved = await store.saveCredentials(login: "student", password: "чужой-пароль")
        XCTAssertFalse(saved)
        XCTAssertEqual(store.toast, "Неверный логин или пароль ЭИОС")
    }

    /// Слишком много попыток — показываем объяснение сервера, а не своё.
    @MainActor
    func testThrottledSignInShowsTheServerExplanation() async {
        let api = EiosFailureAPI()
        api.authError = failure(429, "eios_throttled",
                                "Слишком много неверных попыток входа в ЭИОС. Подождите 15 минут и проверьте пароль.")
        let store = AppStore(api: api)
        let saved = await store.saveCredentials(login: "student", password: "пароль")
        XCTAssertFalse(saved)
        XCTAssertEqual(store.toast,
                       "Слишком много неверных попыток входа в ЭИОС. Подождите 15 минут и проверьте пароль.")
    }

    /// Сбой ЭИОС на экране оценок: спокойный текст и сохранённые оценки, подключение живо.
    @MainActor
    func testGradesExplainEiosOutageAndKeepSavedGrades() async {
        let api = EiosFailureAPI()
        api.gradesError = failure(502, "eios_unavailable", "ЭИОС не ответил")
        let store = AppStore(api: api)
        store.credentials = SibsutisCredentials(login: "student", password: "пароль")
        store.credentialsVerified = true
        store.grades = [Grade(discipline: "Математика", controlType: "Экзамен", value: "5",
                              points: "", date: "", teacher: "", sourceTitle: "Семестр 1")]
        await store.refreshGrades()
        XCTAssertEqual(store.gradesLoadingMessage,
                       "ЭИОС сейчас не отвечает. Попробуйте позже. Показаны сохранённые оценки.")
        XCTAssertEqual(store.grades.count, 1)
        XCTAssertTrue(store.isEIOSConnected)
    }

    /// Неверный сохранённый пароль в оценках: сообщение про пароль, ЭИОС не «отключается».
    @MainActor
    func testGradesWithWrongSavedPasswordSaySoWithoutKillingTheConnection() async {
        let api = EiosFailureAPI()
        api.gradesError = failure(401, "eios_auth", "Неверный логин или пароль ЭИОС")
        let store = AppStore(api: api)
        store.credentials = SibsutisCredentials(login: "student", password: "пароль")
        store.credentialsVerified = true
        store.grades = [Grade(discipline: "Физика", controlType: "Зачёт", value: "зачёт",
                              points: "", date: "", teacher: "", sourceTitle: "Семестр 1")]
        await store.refreshGrades()
        XCTAssertEqual(store.gradesLoadingMessage,
                       "Неверный логин или пароль ЭИОС. Показаны сохранённые оценки.")
        XCTAssertTrue(store.isEIOSConnected)
    }

    /// Вуз закрыл мобильный API: дедлайны уходят спокойно, без ошибки и без «войдите заново».
    @MainActor
    func testMobileApiClosedKeepsDeadlinesCalm() async {
        let api = EiosFailureAPI()
        api.courseTasksError = failure(403, "eios_mobile_api_closed",
                                       "ЭИОС не разрешает этой учётной записи вход из приложений…")
        let store = AppStore(api: api)
        store.credentials = SibsutisCredentials(login: "student", password: "пароль")
        store.credentialsVerified = true
        await store.refreshCourseTasks(force: true)
        XCTAssertNil(store.courseTasksError)
        XCTAssertEqual(store.courseTasksState, .empty)
        XCTAssertTrue(store.isEIOSConnected)
        XCTAssertEqual(store.credentials.login, "student")
    }
}
