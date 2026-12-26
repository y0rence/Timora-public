import Foundation

/// Демо-аккаунт для проверки App Store (Guideline 2.1): вход через ЭИОС с логином `login` и паролем `password`.
///
/// Он открывает все разделы на вымышленных данных — оценки, сессию, справки и кабинет старосты. Запросы к ЭИОС и
/// посещаемости отвечаются прямо на телефоне: вуз, настоящие справки и настоящие одногруппники не затрагиваются,
/// заказ справки никуда не уходит. Расписание — настоящее, с сервера. Профиль демо-аккаунта живёт только на этом
/// устройстве. Режим включается только этой парой логин + пароль и выключается выходом из аккаунта или
/// подключением настоящего ЭИОС. Это не секрет: данные открывают лишь демонстрацию.
enum ReviewDemo {
    static let login = "review@example.invalid"
    static let password = "timora-local-demo"
    private static let flagKey = "timora.reviewDemo"
    private static let lock = NSLock()
    private static var orders: [CertificateRequest] = []

    static var isActive: Bool { UserDefaults.standard.bool(forKey: flagKey) }

    static func isDemoLogin(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == login
    }

    static func matches(_ credentials: SibsutisCredentials) -> Bool {
        isDemoLogin(credentials.login) && credentials.password == password
    }

    /// Демо включено для этих данных: сразу после входа (пара совпала) или пока флаг стоит.
    static func covers(_ credentials: SibsutisCredentials) -> Bool {
        matches(credentials) || (isActive && isDemoLogin(credentials.login))
    }

    static func setActive(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: flagKey)
        if !on { lock.withLock { orders = [] } }
    }

    // MARK: Вымышленные данные

    private static let current = "2026/2027 уч. год, 1 семестр"
    private static let spring = "2025/2026 уч. год, 2 семестр"
    private static let autumn = "2025/2026 уч. год, 1 семестр"

    static let grades: [Grade] = [
        // Текущий семестр: пока только контрольные точки.
        Grade(discipline: "Объектно-ориентированное программирование", controlType: "Контрольная точка 1", value: "2", points: "", date: "26.09.2026", teacher: "Соколов А. В.", sourceTitle: current),
        Grade(discipline: "Математика", controlType: "Контрольная точка 1", value: "2", points: "", date: "25.09.2026", teacher: "Лебедева О. Н.", sourceTitle: current),
        Grade(discipline: "Математическая логика и теория алгоритмов", controlType: "Контрольная точка 1", value: "1", points: "", date: "24.09.2026", teacher: "Морозов Д. С.", sourceTitle: current),
        Grade(discipline: "Структуры и алгоритмы обработки данных", controlType: "Контрольная точка 1", value: "2", points: "", date: "23.09.2026", teacher: "Васильева Е. И.", sourceTitle: current),
        Grade(discipline: "Интернет-технологии", controlType: "Контрольная точка 1", value: "2", points: "", date: "22.09.2026", teacher: "Никитина М. А.", sourceTitle: current),
        // Прошлый учебный год: итоговые оценки.
        Grade(discipline: "Математический анализ", controlType: "Экзамен", value: "2", points: "", date: "19.06.2026", teacher: "Лебедева О. Н.", sourceTitle: spring),
        Grade(discipline: "Программирование", controlType: "Экзамен", value: "2", points: "", date: "13.06.2026", teacher: "Соколов А. В.", sourceTitle: spring),
        Grade(discipline: "Физика", controlType: "Экзамен", value: "1", points: "", date: "08.06.2026", teacher: "Орлов П. К.", sourceTitle: spring),
        Grade(discipline: "Дискретная математика", controlType: "Дифференцированный зачёт", value: "2", points: "", date: "30.05.2026", teacher: "Морозов Д. С.", sourceTitle: spring),
        Grade(discipline: "Иностранный язык", controlType: "Зачёт", value: "зачтено", points: "", date: "27.05.2026", teacher: "Кравец Т. Ю.", sourceTitle: spring),
        Grade(discipline: "Алгебра и геометрия", controlType: "Экзамен", value: "1", points: "", date: "16.01.2026", teacher: "Лебедева О. Н.", sourceTitle: autumn),
        Grade(discipline: "Основы программирования", controlType: "Экзамен", value: "2", points: "", date: "12.01.2026", teacher: "Соколов А. В.", sourceTitle: autumn),
        Grade(discipline: "История России", controlType: "Зачёт", value: "зачтено", points: "", date: "25.12.2025", teacher: "Белова И. Г.", sourceTitle: autumn),
    ]

    static let exams: [Exam] = [
        Exam(discipline: "Управление проектами", date: "24.12.2026", time: "10:00", teacher: "Никитина М. А.", room: "а.402 (К.1)", kind: "credit"),
        Exam(discipline: "Математика", date: "11.01.2027", time: "13:00", teacher: "Лебедева О. Н.", room: "а.301 (К.1)", kind: "preexam"),
        Exam(discipline: "Математика", date: "12.01.2027", time: "09:00", teacher: "Лебедева О. Н.", room: "а.301 (К.1)"),
        Exam(discipline: "Объектно-ориентированное программирование", date: "16.01.2027", time: "10:00", teacher: "Соколов А. В.", room: "а.214 (К.5)"),
    ]

    private static let history: [CertificateRequest] = [
        CertificateRequest(id: "demo-3", text: "По месту требования", status: "Готова к выдаче", created: "28.09.2026",
                           amount: "2", updated: "29.09.2026", stage: "ready"),
        CertificateRequest(id: "demo-2", text: "Справка об успеваемости за сессию", status: "В работе", created: "29.09.2026",
                           amount: "1", updated: "29.09.2026", stage: "processing"),
        CertificateRequest(id: "demo-1", text: "В пенсионный фонд", status: "Выдана", created: "02.09.2026",
                           amount: "1", updated: "05.09.2026", stage: "issued"),
    ]

    /// История справок: заказанные в демо (сверху) и вымышленные прошлые.
    static var certificates: [CertificateRequest] { lock.withLock { orders } + history }

    /// Несданные работы в курсах ЭИОС — сроки считаются от сегодняшнего дня, чтобы демо не устаревало.
    static func courseTasks(now: Date = .timoraNow) -> [CourseTask] {
        let calendar = Calendar.current
        func due(_ days: Int, _ hour: Int = 23, _ minute: Int = 59) -> Int {
            let day = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now)) ?? now
            let moment = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
            return Int(moment.timeIntervalSince1970)
        }
        return [
            CourseTask(id: "demo:assign:1", kind: "assign", title: "Лабораторная работа 3. Наследование",
                       course: "Объектно-ориентированное программирование", due: due(2), statusText: "Не отправлено"),
            CourseTask(id: "demo:quiz:1", kind: "quiz", title: "Тест по теме «Пределы»", course: "Математика",
                       due: due(5, 18, 0), status: "notstarted", statusText: "Тест не пройден"),
            CourseTask(id: "demo:assign:2", kind: "assign", title: "Отчёт по практике: HTTP и REST",
                       course: "Интернет-технологии", due: due(9), status: "draft", statusText: "Черновик — не отправлен"),
            CourseTask(id: "demo:assign:3", kind: "assign", title: "Эссе о применении хеш-таблиц",
                       course: "Структуры и алгоритмы обработки данных", statusText: "Не отправлено"),
        ]
    }

    /// «Заказ» справки в демо: заявка появляется в истории как принятая, в вуз ничего не уходит.
    static func order(type: String, amount: Int, now: Date = .timoraNow) -> [CertificateRequest] {
        let today = DateFormatter.timoraExamDate.string(from: now)
        lock.withLock {
            orders.insert(CertificateRequest(id: "demo-order-\(orders.count + 1)", text: type, status: "Заявка принята",
                                             created: today, amount: String(amount), updated: today, stage: "submitted"), at: 0)
        }
        return certificates
    }
}
