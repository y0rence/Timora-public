import UIKit

/// Вымышленные курсы ЭИОС для демо-аккаунта (ReviewDemo) и отладочной ссылки timora://debug/eios.
/// Те же четыре несданные работы, что в «Дедлайнах ЭИОС», плюс материалы, задание и тест,
/// который можно пройти в приложении. Всё отвечает сам телефон — в вуз ничего не уходит.
enum EiosDemo {
    static let oop = 101, math = 102, web = 103, algo = 104, past = 105

    private static let lock = NSLock()
    /// Ответы демо-попытки: имя поля → значение (у флажков имя повторяется).
    private static var picked: [[String: String]] = []
    private static var attemptFinished = false

    static func reset() { lock.withLock { picked = []; attemptFinished = false } }

    private static func day(_ offset: Int, _ hour: Int = 23, _ minute: Int = 59) -> Int {
        let calendar = Calendar.current
        let base = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: .timoraNow)) ?? .timoraNow
        let moment = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: base) ?? base
        return Int(moment.timeIntervalSince1970)
    }

    // MARK: Курсы и работы

    static let courses: [EiosCourse] = [
        EiosCourse(id: oop, name: "Объектно-ориентированное программирование", short: "ООП-2026",
                   summary: "Курс знакомит с принципами объектно-ориентированного подхода: классами, наследованием, полиморфизмом и шаблонами проектирования.",
                   image: "demo:cover:oop", progress: 64, favourite: true, lastAccess: day(-1)),
        EiosCourse(id: math, name: "Математика", short: "МАТ-2026",
                   summary: "Пределы, производные и интегралы.", image: "demo:cover:math", progress: 31, lastAccess: day(-2)),
        EiosCourse(id: web, name: "Интернет-технологии", short: "ИТ-2026", image: "demo:cover:web", progress: 48,
                   lastAccess: day(-3)),
        EiosCourse(id: algo, name: "Структуры и алгоритмы обработки данных", short: "САДОД-2026",
                   image: "demo:cover:algo", progress: 22, lastAccess: day(-5)),
        EiosCourse(id: past, name: "Программирование", short: "ПРОГ-2025", image: "demo:cover:past",
                   lastAccess: day(-160), past: true),
    ]

    /// Работы всех курсов — в порядке сервера: просроченные, со сроком, без срока, сделанные.
    static func work() -> EiosWorkResponse {
        var items = tasks + finishedTasks
        items.sort { a, b in
            let key = { (work: EiosWork) -> (Int, Int) in
                if !work.actionable { return (3, -work.due) }
                if work.overdue { return (0, 0) }
                return work.due > 0 ? (1, work.due) : (2, 0)
            }
            return key(a) < key(b)
        }
        return EiosWorkResponse(items: items, courses: courses, updated: Int(Date.timoraNow.timeIntervalSince1970))
    }

    /// Несданные работы — те же, что в «Дедлайнах ЭИОС» демо-аккаунта (по id).
    private static var tasks: [EiosWork] {
        var overdue = EiosWork(id: "demo:assign:5", kind: "assign", title: "Контрольная работа 1",
                               course: "Структуры и алгоритмы обработки данных", courseId: algo, cmid: 1041, due: day(-1, 18),
                               status: "reopened", statusText: "Нужна повторная сдача", overdue: true, actionable: true)
        overdue.opens = day(-30)
        var first = EiosWork(id: "demo:assign:1", kind: "assign", title: "Лабораторная работа 3. Наследование",
                             course: "Объектно-ориентированное программирование", courseId: oop, cmid: 1013, due: day(2),
                             status: "new", statusText: "Не отправлено", actionable: true)
        first.opens = day(-14)
        var quiz = EiosWork(id: "demo:quiz:1", kind: "quiz", title: "Тест по теме «Пределы»", course: "Математика",
                            courseId: math, cmid: 1021, due: day(5, 18, 0), status: "notstarted", statusText: "Не начат",
                            actionable: true)
        quiz.attempts = 0
        quiz.allowed = 2
        quiz.grade = 10
        var draft = EiosWork(id: "demo:assign:2", kind: "assign", title: "Отчёт по практике: HTTP и REST",
                             course: "Интернет-технологии", courseId: web, cmid: 1032, due: day(9), status: "draft",
                             statusText: "Черновик — не отправлен", actionable: true)
        draft.opens = day(-7)
        return [overdue, first, quiz, draft,
                EiosWork(id: "demo:assign:3", kind: "assign", title: "Эссе о применении хеш-таблиц",
                         course: "Структуры и алгоритмы обработки данных", courseId: algo, cmid: 1042,
                         status: "new", statusText: "Не отправлено", actionable: true)]
    }

    private static var finishedTasks: [EiosWork] {
        var lab = EiosWork(id: "demo:assign:4", kind: "assign", title: "Лабораторная работа 2. Инкапсуляция",
                           course: "Объектно-ориентированное программирование", courseId: oop, cmid: 1012, due: day(-6),
                           status: "graded", statusText: "Оценено")
        lab.opens = day(-21)
        var test = EiosWork(id: "demo:quiz:2", kind: "quiz", title: "Контрольная точка 1", course: "Математика",
                            courseId: math, cmid: 1022, due: day(-20), status: "finished", statusText: "Пройден")
        test.attempts = 1
        test.best = 8.5
        test.grade = 10
        var selfcheck = EiosWork(id: "demo:quiz:3", kind: "quiz", title: "Самопроверка: наследование",
                                 course: "Объектно-ориентированное программирование", courseId: oop, cmid: 1017,
                                 status: "finished", statusText: "Пройден")
        selfcheck.attempts = 2
        selfcheck.best = 9
        selfcheck.grade = 10
        return [lab, test, selfcheck]
    }

    // MARK: Материалы

    private static let methodPDF = EiosFile(name: "Методические указания к лабораторным работам.pdf",
                                            url: "demo:pdf:method", size: 1_468_006, mime: "application/pdf", modified: day(-12))
    private static let diagram = EiosFile(name: "diagram.png", url: "demo:img:diagram", size: 184_320, mime: "image/png",
                                          modified: day(-9))
    private static let readme = EiosFile(name: "readme.txt", url: "demo:txt:readme", size: 612, mime: "text/plain",
                                         modified: day(-9))

    /// Элемент по номеру — ищем во всех курсах: ссылки из текста могут вести в другой курс.
    static func module(course: Int, cmid: Int) -> EiosModule? {
        (modules(course: course) + sections(course).flatMap(\.modules) + courses.flatMap { modules(course: $0.id) })
            .first { $0.id == cmid }
    }

    /// Разделы курса; nil — курса в демо нет (тогда магазин пойдёт в сеть).
    static func content(course: Int) -> EiosCourseContent? {
        guard courses.contains(where: { $0.id == course }) else { return nil }
        return EiosCourseContent(id: course, sections: sections(course))
    }

    private static func sections(_ course: Int) -> [EiosSection] {
        switch course {
        case oop:
            return [
                EiosSection(id: 1, name: "Тема 5. Наследование и полиморфизм", summary: summaryHTML,
                            modules: modules(course: oop)),
                EiosSection(id: 2, name: "Тема 6. Абстрактные классы", restriction: "",
                            modules: [restricted(1019, "Лабораторная работа 4. Абстрактные классы", "Доступно с 15 декабря")]),
            ]
        case math:
            return [EiosSection(id: 1, name: "Пределы и непрерывность", modules: modules(course: math))]
        case web:
            return [EiosSection(id: 1, name: "Протокол HTTP", modules: modules(course: web))]
        case algo:
            return [EiosSection(id: 1, name: "Хеш-таблицы", modules: modules(course: algo))]
        default:
            return [EiosSection(id: 1, name: "Введение", modules: modules(course: past))]
        }
    }

    private static func restricted(_ id: Int, _ name: String, _ text: String) -> EiosModule {
        var module = EiosModule(id: id, type: "assign", name: name, typeName: "Задание", available: false, restriction: text)
        module.native = true
        module.site = EiosFormat.site(mod: "assign", cmid: id)
        return module
    }

    private static var summaryHTML: String {
        """
        <p>В этой теме мы разберём, как класс-наследник получает поля и методы базового класса, \
        что такое виртуальные функции и чем абстрактный класс отличается от интерфейса.</p>\
        <ul><li>Конспект и методичка — в материалах ниже.</li><li>Лабораторная сдаётся до воскресенья.</li></ul>
        """
    }

    private static func modules(course: Int) -> [EiosModule] {
        switch course {
        case oop:
            var lab = native("assign", 1013, "Лабораторная работа 3. Наследование", "Задание")
            lab.dates = [EiosDate(label: "Сдать до", time: day(2))]
            var selfcheck = native("quiz", 1017, "Самопроверка: наследование", "Тест")
            selfcheck.completed = true
            var forum = EiosModule(id: 1020, type: "forum", name: "Вопросы к лекции", typeName: "Форум",
                                   description: "<p>Задавайте вопросы по теме — преподаватель отвечает в течение дня.</p>")
            forum.site = EiosFormat.site(mod: "forum", cmid: 1020)
            return [
                EiosModule(id: 1011, type: "resource", name: "Методические указания к лабораторным работам",
                           typeName: "Файл", files: [methodPDF], available: true),
                native("page", 1014, "Конспект: наследование в C++", "Страница"),
                EiosModule(id: 1015, type: "url", name: "Видеолекция: полиморфизм", typeName: "Ссылка",
                           link: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"),
                EiosModule(id: 1016, type: "label", name: "", typeName: "Пояснение",
                           description: "<p><b>Напоминаем:</b> лабораторные сдаются до воскресенья. Вопросы — на форуме курса.</p>"),
                lab,
                selfcheck,
                EiosModule(id: 1018, type: "folder", name: "Примеры кода", typeName: "Папка",
                           files: [diagram, readme]),
                forum,
            ]
        case math:
            return [native("page", 1023, "Конспект: пределы", "Страница"),
                    native("quiz", 1021, "Тест по теме «Пределы»", "Тест"),
                    native("quiz", 1022, "Контрольная точка 1", "Тест")]
        case web:
            var book = native("book", 1033, "Учебник: основы веба", "Книга")
            book.description = "<p>Короткий учебник в двух главах.</p>"
            return [EiosModule(id: 1031, type: "resource", name: "Методичка HTTP.pdf", typeName: "Файл",
                               files: [EiosFile(name: "Методичка HTTP.pdf", url: "demo:pdf:http", size: 734_003,
                                                mime: "application/pdf", modified: day(-4))]),
                    native("assign", 1032, "Отчёт по практике: HTTP и REST", "Задание"), book]
        case algo:
            return [native("assign", 1041, "Контрольная работа 1", "Задание"),
                    native("assign", 1042, "Эссе о применении хеш-таблиц", "Задание")]
        default:
            return [native("page", 1051, "Введение в программирование", "Страница")]
        }
    }

    private static func native(_ type: String, _ id: Int, _ name: String, _ title: String) -> EiosModule {
        var module = EiosModule(id: id, type: type, name: name, typeName: title)
        module.native = true
        module.site = EiosFormat.site(mod: type, cmid: id)
        return module
    }

    // MARK: Страницы

    static func page(course: Int, cmid: Int) -> EiosPage? {
        switch cmid {
        case 1033: return book(cmid: cmid)
        case 1014:
            return EiosPage(name: "Конспект: наследование в C++", html: notesHTML)
        case 1023:
            return EiosPage(name: "Конспект: пределы", html: """
            <h2>Предел функции</h2>\
            <p>Число <math><mi>A</mi></math> называется пределом функции <math><mi>f</mi><mo>(</mo><mi>x</mi><mo>)</mo></math> \
            при <math><mi>x</mi><mo>→</mo><mi>a</mi></math>, если для любой окрестности <math><mi>A</mi></math> найдётся \
            проколотая окрестность <math><mi>a</mi></math>, образ которой лежит в окрестности <math><mi>A</mi></math>.</p>\
            <p><b>Табличные пределы:</b></p>\
            <table><tr><th>Выражение</th><th>Предел</th></tr><tr><td>sin x / x, x → 0</td><td>1</td></tr>\
            <tr><td>(1 + 1/n)<sup>n</sup>, n → ∞</td><td>e</td></tr></table>\
            <blockquote>Проверьте себя тестом «Пределы» — ссылка в разделе курса.</blockquote>
            """)
        case 1051:
            return EiosPage(name: "Введение в программирование", html: "<p>Алгоритмы, переменные, циклы. Курс завершён.</p>")
        default:
            return nil
        }
    }

    private static func book(cmid: Int) -> EiosPage {
        EiosPage(name: "Учебник: основы веба", intro: "<p>Учебник в двух главах.</p>", chapters: [
            EiosChapter(title: "Как устроен интернет", html: """
            <h2>Глава 1</h2><p>Браузер отправляет запрос серверу и получает ответ. Адрес страницы — это URL, \
            протокол — чаще всего HTTPS.</p>
            """),
            EiosChapter(title: "Методы HTTP", html: """
            <h2>Глава 2</h2><ul><li><b>GET</b> — получить данные;</li><li><b>POST</b> — отправить данные;</li>\
            <li><b>PUT</b>, <b>DELETE</b> — изменить и удалить.</li></ul>
            """),
        ])
    }

    /// Текст со ссылкой на другой элемент курса, файлом и картинкой — как после очистки на сервере.
    private static var notesHTML: String {
        """
        <h2>Наследование</h2>\
        <p>Наследование позволяет классу <code>Student</code> получить всё, что есть у класса <code>Person</code>, \
        и добавить своё. В C++ базовый класс указывается в строке объявления:</p>\
        <pre>class Person {…};\
        class Student : public Person {\
        public:\
            void learn();\
        };</pre>\
        <p>Метод <code>learn</code> — новый, а поля <code>name</code> и <code>age</code> достались от базового класса. \
        Подробности — в <a href="https://eios.sibsutis.ru/mod/page/view.php?id=1014" data-cm="1023" \
        data-mod="page">конспекте о пределах</a> и в методичке:</p>\
        <p><img alt="Схема наследования" src="data:image/png;base64,\(diagramBase64)"></p>\
        <p><a href="/api/mini/eios/file/demo/readme.txt" data-file="readme.txt">Файл с заданием</a></p>\
        <h3>Виртуальные функции</h3>\
        <p>Вызов виртуального метода через указатель на базовый класс выполняет метод наследника — это и есть \
        <b>полиморфизм</b>.</p>
        """
    }

    private static var diagramBase64: String {
        diagramImage.pngData()?.base64EncodedString() ?? ""
    }

    // MARK: Задания

    static func assignment(cmid: Int) -> EiosAssignment? {
        switch cmid {
        case 1013:
            return EiosAssignment(name: "Лабораторная работа 3. Наследование",
                                  intro: "<p>Спроектируйте иерархию из трёх классов с наследованием: базовый <code>Shape</code> и наследники <code>Circle</code>, <code>Rectangle</code>. Продемонстрируйте виртуальный метод <code>area()</code>.</p><p>Оформите отчёт по методичке и приложите исходный код архивом.</p>",
                                  files: [methodPDF], due: day(2), cutoff: day(9), opens: day(-14), status: "new",
                                  grading: "notgraded")
        case 1032:
            return EiosAssignment(name: "Отчёт по практике: HTTP и REST",
                                  intro: "<p>Опишите, что происходит между вводом адреса в браузере и появлением страницы: DNS, TCP, TLS, запрос и ответ HTTP.</p>",
                                  due: day(9), cutoff: 0, opens: day(-7), status: "draft", grading: "notgraded")
        case 1042:
            return EiosAssignment(name: "Эссе о применении хеш-таблиц",
                                  intro: "<p>Небольшое эссе (2–3 страницы): где хеш-таблицы выигрывают у деревьев поиска, а где проигрывают.</p>",
                                  status: "new", grading: "notgraded")
        case 1041:
            return EiosAssignment(name: "Контрольная работа 1",
                                  intro: "<p>Контрольная по темам «Массивы и списки». Решите четыре задачи, оформите одним файлом.</p>",
                                  due: day(-1, 18), cutoff: day(4), opens: day(-30), status: "reopened", grading: "notgraded",
                                  feedback: "<p>Задача 3 решена неверно: не учтён пустой список. Исправьте и сдайте заново.</p>")
        case 1012:
            return EiosAssignment(name: "Лабораторная работа 2. Инкапсуляция",
                                  intro: "<p>Скройте поля класса за методами доступа, добавьте проверку входных данных.</p>",
                                  due: day(-6), opens: day(-21), status: "submitted", grading: "graded", grade: "2 (хорошо)",
                                  feedback: "<p>Всё верно. Единственное замечание: проверка возраста должна быть в конструкторе.</p>")
        default:
            return nil
        }
    }

    // MARK: Тесты

    static func quiz(cmid: Int) -> EiosQuizInfo? {
        switch cmid {
        case 1021:
            return EiosQuizInfo(
                quiz: EiosQuiz(id: 1021, cmid: cmid, name: "Тест по теме «Пределы»",
                               intro: "<p>Четыре вопроса, 45 минут, две попытки. В зачёт идёт высшая оценка.</p>",
                               opens: day(-3), closes: day(5, 18), timeLimit: 2700, attemptsAllowed: 2,
                               gradeMethod: "Высшая оценка", maxGrade: 10),
                attempts: [], best: nil, canAttempt: true, canReview: true,
                rules: ["Попыток: 2", "Ограничение по времени: 45 минут"],
                inProgress: nil, inProgressPage: 0)
        case 1022:
            return EiosQuizInfo(
                quiz: EiosQuiz(id: 1022, cmid: cmid, name: "Контрольная точка 1", opens: day(-40), closes: day(-20),
                               timeLimit: 3600, attemptsAllowed: 1, gradeMethod: "Высшая оценка", maxGrade: 10),
                attempts: [EiosAttempt(id: 2, number: 1, state: "finished", stateName: "Завершена", start: day(-21, 10, 0),
                                       finish: day(-21, 10, 40), grade: 8.5)],
                best: 8.5, canAttempt: false, canReview: true, reasons: ["Тест закрыт"], inProgress: nil, inProgressPage: 0)
        case 1017:
            return EiosQuizInfo(
                quiz: EiosQuiz(id: 1017, cmid: cmid, name: "Самопроверка: наследование", maxGrade: 10),
                attempts: [EiosAttempt(id: 3, number: 1, state: "finished", stateName: "Завершена", start: day(-9),
                                       finish: day(-9, 12), grade: 7),
                           EiosAttempt(id: 4, number: 2, state: "finished", stateName: "Завершена", start: day(-8),
                                       finish: day(-8, 12), grade: 9)],
                best: 9, canAttempt: false, canReview: true, reasons: ["Попытки закончились"],
                inProgress: nil, inProgressPage: 0)
        default:
            return nil
        }
    }

    static func startAttempt() -> Int {
        reset()
        return 1
    }

    static func attemptPage(quiz: Int, attempt: Int, page: Int) -> EiosAttemptPage? {
        guard quiz == 1021, attempt == 1, page >= 0, page <= 1 else { return nil }
        let saved = lock.withLock { picked }
        func value(_ name: String) -> [String] { saved.filter { $0["name"] == name }.compactMap { $0["value"] } }
        func checked(_ name: String, _ choice: String) -> String {
            value(name).contains(choice) ? " checked" : ""
        }
        let now = Int(Date.timoraNow.timeIntervalSince1970)
        if page == 0 {
            return EiosAttemptPage(
                attempt: EiosAttemptState(id: 1, state: "inprogress", page: 0, nextPage: 1, pages: 2),
                questions: [
                    EiosQuestion(slot: 1, number: "1", type: "multichoice", html: """
                    <div class="m-que m-multichoice"><div class="m-qtext"><p>Чему равен предел sin x / x при x → 0?</p></div>\
                    <div class="m-ablock"><div class="m-prompt">Выберите один ответ.</div><div class="m-answer">\
                    <div class="m-r0"><input type="radio" id="m-q1:1_choice0" name="q1:1_answer" value="0"\
                    \(value("q1:1_answer") == ["0"] ? " checked" : "")><label for="m-q1:1_choice0">0</label></div>\
                    <div class="m-r1"><input type="radio" id="m-q1:1_choice1" name="q1:1_answer" value="1"\
                    \(value("q1:1_answer") == ["1"] ? " checked" : "")><label for="m-q1:1_choice1">1</label></div>\
                    <div class="m-r2"><input type="radio" id="m-q1:1_choice2" name="q1:1_answer" value="2"\
                    \(value("q1:1_answer") == ["2"] ? " checked" : "")><label for="m-q1:1_choice2">∞</label></div>\
                    <input type="hidden" name="q1:1_:sequencecheck" value="1"></div></div></div>
                    """, status: "Not yet answered", state: "todo", maxMark: 1),
                    EiosQuestion(slot: 2, number: "2", type: "multichoice", html: """
                    <div class="m-que m-multichoice"><div class="m-qtext"><p>Какие из величин — бесконечно малые при x → 0?</p></div>\
                    <div class="m-ablock"><div class="m-prompt">Выберите все верные ответы.</div><div class="m-answer">\
                    <div class="m-r0"><input type="checkbox" id="m-q2:1_choice0" name="q2:1_answer" value="0"\
                    \(checked("q2:1_answer", "0"))><label for="m-q2:1_choice0">x²</label></div>\
                    <div class="m-r1"><input type="checkbox" id="m-q2:1_choice1" name="q2:1_answer" value="1"\
                    \(checked("q2:1_answer", "1"))><label for="m-q2:1_choice1">sin x</label></div>\
                    <div class="m-r2"><input type="checkbox" id="m-q2:1_choice2" name="q2:1_answer" value="2"\
                    \(checked("q2:1_answer", "2"))><label for="m-q2:1_choice2">1 / x</label></div>\
                    <input type="hidden" name="q2:1_:sequencecheck" value="1"></div></div></div>
                    """, status: "Not yet answered", state: "todo", maxMark: 2),
                ],
                nav: nav, endTime: now + 2700, now: now)
        }
        let text = value("q3:1_answer").first ?? ""
        return EiosAttemptPage(
            attempt: EiosAttemptState(id: 1, state: "inprogress", page: 1, nextPage: -1, pages: 2),
            questions: [
                EiosQuestion(slot: 3, number: "3", type: "shortanswer", html: """
                <div class="m-que m-shortanswer"><div class="m-qtext"><p>Запишите предел (1 + 1/n)<sup>n</sup> при n → ∞.</p></div>\
                <div class="m-ablock"><div class="m-answer"><input type="text" name="q3:1_answer" value="\(text)">\
                <input type="hidden" name="q3:1_:sequencecheck" value="1"></div></div></div>
                """, maxMark: 2),
                EiosQuestion(slot: 4, number: "4", type: "gapselect", html: """
                <div class="m-que m-gapselect"><div class="m-qtext"><p>Функция непрерывна в точке, если предел \
                <select name="q4:1_p1" class="m-ddwtos-select"><option value="">…</option>\
                <option value="1"\(value("q4:1_p1") == ["1"] ? " selected" : "")>слева</option>\
                <option value="2"\(value("q4:1_p1") == ["2"] ? " selected" : "")>справа</option></select> \
                равен значению функции в этой точке.</p></div>\
                <input type="hidden" name="q4:1_:sequencecheck" value="1"></div>
                """, maxMark: 2),
            ],
            nav: nav, endTime: now + 2700, now: now)
    }

    private static var nav: [EiosNav] {
        [EiosNav(slot: 1, number: "1", page: 0), EiosNav(slot: 2, number: "2", page: 0),
         EiosNav(slot: 3, number: "3", page: 1), EiosNav(slot: 4, number: "4", page: 1)]
    }

    /// Сохранение демо-попытки: запоминаем ответы, считаем баллы при завершении.
    static func save(quiz: Int, attempt: Int, data: [[String: String]], finish: Bool, goto: Int) -> EiosSaveResponse? {
        guard quiz == 1021, attempt == 1 else { return nil }
        lock.withLock {
            // Как на сервере: остаются ответы всех страниц, а поля этой страницы заменяются новыми.
            picked = picked.filter { old in !data.contains { $0["name"] == old["name"] } } + data
        }
        if finish { lock.withLock { attemptFinished = true } }
        if finish || lock.withLock({ attemptFinished }) {
            return EiosSaveResponse(state: "finished", page: nil, review: review(quiz: quiz, attempt: attempt))
        }
        guard goto >= 0, let page = attemptPage(quiz: quiz, attempt: attempt, page: goto) else {
            return EiosSaveResponse(state: "inprogress", page: nil, review: nil)
        }
        return EiosSaveResponse(state: "inprogress", page: page, review: nil)
    }

    /// Разбор демо-попытки: верные ответы отмечены цветом.
    static func review(quiz: Int, attempt: Int) -> EiosReview? {
        let now = Int(Date.timoraNow.timeIntervalSince1970)
        guard quiz == 1021, attempt == 1 else {
            return EiosReview(grade: "8,50 (10,00)", state: "finished", start: day(-21, 10, 0), finish: day(-21, 10, 40),
                              feedback: [EiosFeedback(title: "Общий комментарий", html: "<p>Хорошо. Повторите замечательные пределы.</p>")],
                              questions: [
                                EiosReviewQuestion(slot: 1, number: "1", html: outcome(true, "Чему равен предел sin x / x при x → 0?",
                                                                                        "1"), mark: 1, maxMark: 1),
                                EiosReviewQuestion(slot: 2, number: "2", html: outcome(false, "Какие из величин — бесконечно малые при x → 0?",
                                                                                         "x² и sin x"), mark: 1, maxMark: 2),
                              ])
        }
        let saved = lock.withLock { picked }
        let values = { (name: String) in saved.filter { $0["name"] == name }.compactMap { $0["value"] } }
        let first = values("q1:1_answer") == ["1"]
        let second = Set(values("q2:1_answer")) == ["0", "1"]
        let third = (values("q3:1_answer").first ?? "").lowercased().contains("e")
        let fourth = values("q4:1_p1") == ["1"]
        let total = [first, second, third, fourth].filter { $0 }.count
        let grade = Double(total) * 2.5
        return EiosReview(grade: "\(EiosFormat.grade(grade)) (10,00)", state: "finished", start: now - 600, finish: now,
                          feedback: [EiosFeedback(title: "Общий комментарий",
                                                  html: total == 4 ? "<p>Отлично! Все ответы верные.</p>"
                                                                   : "<p>Верных ответов: \(total) из 4. Посмотрите конспект и попробуйте ещё раз.</p>")],
                          questions: [
                            EiosReviewQuestion(slot: 1, number: "1", html: outcome(first, "Чему равен предел sin x / x при x → 0?", "1"),
                                               mark: first ? 1 : 0, maxMark: 1),
                            EiosReviewQuestion(slot: 2, number: "2", html: outcome(second, "Какие из величин — бесконечно малые при x → 0?",
                                                                                     "x² и sin x"), mark: second ? 2 : 0, maxMark: 2),
                            EiosReviewQuestion(slot: 3, number: "3", html: outcome(third, "Запишите предел (1 + 1/n)<sup>n</sup> при n → ∞.", "e"),
                                               mark: third ? 2 : 0, maxMark: 2),
                            EiosReviewQuestion(slot: 4, number: "4", html: outcome(fourth, "В каком случае говорят о непрерывности функции в точке?",
                                                                                   "предел слева равен пределу справа и значению функции"),
                                               mark: fourth ? 2 : 0, maxMark: 2),
                          ])
    }

    /// Вопрос в разборе — в той же разметке, что отдаёт Moodle после очистки.
    private static func outcome(_ right: Bool, _ question: String, _ answer: String) -> String {
        let mark = right ? "correct" : "incorrect"
        let word = right ? "Верно" : "Неверно"
        return """
        <div class="m-que"><div class="m-qtext"><p>\(question)</p></div>\
        <div class="m-outcome m-\(mark)">\(word)</div>\
        <div class="m-rightanswer">Правильный ответ: \(answer)</div></div>
        """
    }

    // MARK: Файлы

    static func file(_ link: String) -> Data? {
        switch link {
        case "demo:pdf:method": return pdf(title: "Методические указания к лабораторным работам",
                                           lines: ["Объектно-ориентированное программирование · 2026/2027 уч. год",
                                                   "Лабораторная работа 3. Наследование",
                                                   "Цель: научиться строить иерархии классов и использовать виртуальные функции.",
                                                   "Задание: спроектируйте базовый класс Shape и наследников Circle и Rectangle. "
                                                   + "Метод area() должен быть виртуальным.",
                                                   "Отчёт должен содержать диаграмму классов, листинги и выводы."])
        case "demo:pdf:http": return pdf(title: "Методичка HTTP",
                                         lines: ["Интернет-технологии · 2026/2027 уч. год",
                                                 "Протокол HTTP: запрос, ответ, методы и коды состояния.",
                                                 "GET возвращает данные, POST отправляет. 200 — успех, 404 — не найдено."])
        case "demo:txt:readme", "/api/mini/eios/file/demo/readme.txt": return Data("Примеры кода к теме «Наследование».\nФайлы: diagram.png — схема классов.\n".utf8)
        case "demo:img:diagram": return diagramImage.pngData()
        case "demo:cover:oop", "demo:cover:math", "demo:cover:web", "demo:cover:algo", "demo:cover:past":
            return cover(link).pngData()
        default: return nil
        }
    }

    static func image(_ link: String) -> UIImage? {
        cover(link)
    }

    private static func cover(_ link: String) -> UIImage {
        let palettes: [String: [UIColor]] = [
            "demo:cover:oop": [UIColor(red: 0.16, green: 0.33, blue: 0.62, alpha: 1), UIColor(red: 0.29, green: 0.56, blue: 0.89, alpha: 1)],
            "demo:cover:math": [UIColor(red: 0.20, green: 0.47, blue: 0.36, alpha: 1), UIColor(red: 0.37, green: 0.69, blue: 0.53, alpha: 1)],
            "demo:cover:web": [UIColor(red: 0.66, green: 0.40, blue: 0.13, alpha: 1), UIColor(red: 0.91, green: 0.62, blue: 0.24, alpha: 1)],
            "demo:cover:algo": [UIColor(red: 0.43, green: 0.25, blue: 0.61, alpha: 1), UIColor(red: 0.66, green: 0.46, blue: 0.87, alpha: 1)],
        ]
        let colors = palettes[link] ?? [UIColor(white: 0.35, alpha: 1), UIColor(white: 0.6, alpha: 1)]
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 480, height: 240), format: format).image { context in
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                      colors: colors.map(\.cgColor) as CFArray, locations: [0, 1])!
            context.cgContext.drawLinearGradient(gradient, start: .zero,
                                                 end: CGPoint(x: 480, y: 240), options: [])
        }
    }

    private static let diagramImage: UIImage = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(size: CGSize(width: 420, height: 200), format: format).image { context in
            let box = CGRect(x: 150, y: 16, width: 120, height: 48)
            let left = CGRect(x: 24, y: 132, width: 120, height: 48)
            let right = CGRect(x: 276, y: 132, width: 120, height: 48)
            let stroke = UIColor(red: 0.5, green: 0.5, blue: 0.55, alpha: 1)
            let fill = UIColor(red: 0.93, green: 0.93, blue: 0.95, alpha: 1)
            let path = UIBezierPath()
            path.move(to: CGPoint(x: box.midX, y: box.maxY))
            path.addLine(to: CGPoint(x: box.midX, y: 98))
            path.addLine(to: CGPoint(x: left.midX, y: 98))
            path.addLine(to: CGPoint(x: left.midX, y: left.minY))
            path.move(to: CGPoint(x: box.midX, y: 98))
            path.addLine(to: CGPoint(x: right.midX, y: 98))
            path.addLine(to: CGPoint(x: right.midX, y: right.minY))
            stroke.setStroke()
            path.lineWidth = 2
            path.stroke()
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: UIColor.black,
            ]
            for (rect, title) in [(box, "Person"), (left, "Student"), (right, "Teacher")] {
                fill.setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: 10).fill()
                stroke.setStroke()
                UIBezierPath(roundedRect: rect, cornerRadius: 10).stroke()
                let textSize = (title as NSString).size(withAttributes: attributes)
                (title as NSString).draw(at: CGPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2),
                                         withAttributes: attributes)
            }
        }
    }()

    /// Двухстраничная методичка — рисуем на телефоне, чтобы демо не зависело от сети.
    private static func pdf(title: String, lines: [String]) -> Data {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        let margin: CGFloat = 56
        let width = page.width - margin * 2
        let body: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13), .foregroundColor: UIColor.black,
        ]
        let heading: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 22, weight: .bold), .foregroundColor: UIColor.black,
        ]
        return UIGraphicsPDFRenderer(bounds: page).pdfData { context in
            context.beginPage()
            (title as NSString).draw(in: CGRect(x: margin, y: margin + 40, width: width, height: 90), withAttributes: heading)
            var cursor = margin + 150
            for (index, line) in lines.enumerated() {
                let text = NSAttributedString(string: index == 0 ? line : (index == 1 ? "\n" + line : "\n\n" + line),
                                              attributes: index == 1 ? heading : body)
                let height = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                               options: [.usesLineFragmentOrigin], context: nil).height
                if cursor + height > page.height - margin {
                    context.beginPage()
                    cursor = margin
                }
                text.draw(with: CGRect(x: margin, y: cursor, width: width, height: ceil(height)),
                          options: [.usesLineFragmentOrigin], context: nil)
                cursor += height
            }
        }
    }
}
