import Foundation

/// Сводка по предмету для экрана «Оценки».
struct SubjectSummary: Identifiable, Hashable {
    var id: String { name }
    let name: String
    /// nil — по предмету нечего считать: только незачёт, пересдача или неявка
    /// (зачёт считается высшим баллом шкалы, поэтому даёт число).
    let average: Double?
    let count: Int
    let grades: [Grade]

    var averageText: String {
        guard let average else {
            // Если числа нет, показываем отметку долга: «незач.», «пересд.», «н/я».
            return grades.compactMap(\.mark).first?.shortTitle ?? "—"
        }
        return String(format: "%.1f", average)
    }

    /// Есть ли по предмету долг — незачёт или пересдача.
    var hasDebt: Bool { grades.contains(where: \.needsRetake) }
}

extension Grade {
    /// Сырое число из оценки, без привязки к шкале.
    /// Нужно, чтобы определить шкалу по всему набору: в СибГУТИ «2» — отлично,
    /// а в пятибалльной — неуд, по одному значению их не различить.
    static func rawNumber(_ grade: Grade) -> Double? {
        let raw = grade.value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard !raw.isEmpty, let number = Double(raw) else { return nil }
        // Стобалльные баллы в среднее не идут — это отдельная метрика.
        return (0...5).contains(number) ? number : nil
    }

    /// Числовое значение для среднего балла в заданной шкале.
    static func numericValue(_ grade: Grade, scale: GradeScale) -> Double? {
        switch GradeMark.detect(grade.value) {
        // Зачёт — положительная оценка: в среднем это высший балл шкалы (5 из 5, в СибГУТИ — 2 из 2),
        // поэтому зачёты поднимают средний балл, а не выпадают из него. Зачёт с оценкой сюда не попадает:
        // у него значение — число или слово («4», «хорошо»), и оно распознаётся ниже.
        case .passed: return scale.maximum
        // Незачёт, пересдача, неявка и «не выставлено» — не балл: в среднее не входят.
        case .failed, .retake, .absent, .inProgress: return nil
        case nil: break
        }
        if let number = rawNumber(grade) {
            return number <= scale.maximum ? number : nil
        }
        // Словесные оценки приводим к текущей шкале.
        let raw = grade.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch scale {
        case .sibsutis:
            if raw.hasPrefix("отл") { return 2 }
            if raw.hasPrefix("хор") || raw.hasPrefix("удов") { return 1 }
            if raw.hasPrefix("неуд") { return 0 }
        case .fivePoint:
            if raw.hasPrefix("отл") { return 5 }
            if raw.hasPrefix("хор") { return 4 }
            if raw.hasPrefix("удов") { return 3 }
            if raw.hasPrefix("неуд") { return 2 }
        }
        return nil
    }

    /// Отметка «зачтено»/«не зачтено»/«пересдача», если это не число.
    var mark: GradeMark? { GradeMark.detect(value) }

    var displayValue: String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let mark { return mark.shortTitle }
        return trimmed.isEmpty ? "—" : trimmed
    }

    /// Требуется ли пересдача по этой отметке: незачёт, пересдача, неявка, «0» или «неудовлетворительно».
    /// Раньше долгом считались только слова — числовые нули и «неуд» пропадали из списка долгов.
    var needsRetake: Bool {
        if let mark { return mark.isNegative }
        return isFailing(scale: .sibsutis)
    }

    /// Оценка ниже проходной по шкале: СибГУТИ — «0», пятибалльная — «2», слово «неуд…».
    func isFailing(scale: GradeScale) -> Bool {
        if let mark { return mark.isNegative }
        if let number = Grade.rawNumber(self) { return number < scale.failingThreshold }
        return value.lowercased().trimmingCharacters(in: .whitespaces).hasPrefix("неуд")
    }

    /// Проходная отметка: зачёт или оценка не ниже порога (пустое значение — ещё не выставлено).
    func isPassing(scale: GradeScale) -> Bool {
        !value.trimmingCharacters(in: .whitespaces).isEmpty && !isFailing(scale: scale) && mark != .inProgress
    }

    /// «Контрольная точка» — промежуточный балл в течение семестра. ЭИОС заменяет
    /// его итоговой оценкой (экзамен/зачёт) по мере выставления, но пока обе строки
    /// есть в зачётке одновременно — если итоговая оценка уже есть, точки в средний
    /// балл входить не должны.
    ///
    /// «Контрольный срок N» (КС) — то же самое: ноль за него не долг, а «пока не сдано». Так же — рубежный и текущий
    /// контроль. Та же проверка — в Android (`GradeRules.isCheckpointType`) и мини-аппе (`isCheckpointGrade`).
    var isCheckpoint: Bool { Grade.isCheckpointType(controlType) }

    static func isCheckpointType(_ controlType: String) -> Bool {
        let text = controlType.lowercased().replacingOccurrences(of: "ё", with: "е").trimmingCharacters(in: .whitespaces)
        if text.contains("контрольн") && (text.contains("точ") || text.contains("срок")) { return true }
        if text.contains("рубежн") || text.contains("текущ") { return true }
        return text.range(of: #"^(кт|кс)\s*\d*$|(^|\s)(кт|кс)\s*\d+"#, options: .regularExpression) != nil
    }
}

/// Разобранные даты сессии. Разбор строки через DateFormatter идёт через ICU и стоит
/// десятки микросекунд, а главная и «Учёба» сортируют экзамены при каждой перерисовке —
/// профилировщик показал на этом почти половину времени главного потока. Разных дат
/// в сессии немного, поэтому каждую строку разбираем один раз.
private enum ExamDateCache {
    private static let lock = NSLock()
    private static var storage: [String: Date?] = [:]

    static func date(for raw: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        if let hit = storage[raw] { return hit }
        let parsed = DateFormatter.timoraExamDate.date(from: raw.trimmingCharacters(in: .whitespacesAndNewlines))
        if storage.count > 4000 { storage.removeAll(keepingCapacity: true) }
        storage[raw] = parsed
        return parsed
    }
}

extension Exam {
    /// Дата события сессии (бэкенд отдаёт «dd.MM.yyyy»).
    var parsedDate: Date? {
        ExamDateCache.date(for: date)
    }

    /// Сколько дней осталось до события (nil, если дата не распозналась).
    var daysRemaining: Int? {
        guard let parsedDate else { return nil }
        let calendar = Calendar.current
        return calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: .timoraNow),
            to: calendar.startOfDay(for: parsedDate)
        ).day
    }

    var daysRemainingText: String? {
        guard let days = daysRemaining else { return nil }
        if days < 0 { return "прошло" }
        if days == 0 { return "сегодня" }
        if days == 1 { return "завтра" }
        return "через \(days) \(TimoraPlural.days(days))"
    }

    /// Тип работы человеческим языком.
    var kindTitle: String {
        if !type.isEmpty { return type }
        switch kind.lowercased() {
        case "preexam": return "Предэкзаменационная консультация"
        case "credit": return "Зачёт"
        case "lab": return "Лабораторная"
        case "retake": return "Пересдача"
        default: return "Экзамен"
        }
    }

    var changeTitle: String? {
        switch changeStatus {
        case "canceled": return "Отменено"
        case "moved": return "Перенесено"
        case "replaced": return "Замена"
        default: return nil
        }
    }
}

extension CourseTask {
    var dueDate: Date? { due > 0 ? Date(timeIntervalSince1970: TimeInterval(due)) : nil }
    /// Когда откроется (только если ещё не открылось).
    var opensDate: Date? { opens > 0 ? Date(timeIntervalSince1970: TimeInterval(opens)) : nil }
    var isQuiz: Bool { kind == "quiz" }
    var kindTitle: String { isQuiz ? "Тест" : "Задание" }
    var isOverdue: Bool { dueDate.map { $0 < .timoraNow } ?? false }

    /// «03.10.2026» и «23:59» — по часам телефона.
    var dateText: String { dueDate.map { DateFormatter.timoraLocalDate.string(from: $0) } ?? "" }
    var timeText: String { dueDate.map { DateFormatter.timoraTime.string(from: $0) } ?? "" }

    var daysRemainingText: String? {
        guard let dueDate else { return nil }
        if dueDate < .timoraNow { return "просрочено" }
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: .timoraNow),
                                           to: calendar.startOfDay(for: dueDate)).day ?? 0
        if days == 0 { return "сегодня" }
        if days == 1 { return "завтра" }
        return "через \(days) \(TimoraPlural.days(days))"
    }

    /// «Не отправлено · откроется 5 окт» — состояние работы в ЭИОС.
    var statusLine: String {
        var parts = [statusText.isEmpty ? "Не сдано" : statusText]
        if let opensDate, opensDate > .timoraNow {
            parts.append("откроется \(DateFormatter.timoraShortDay.string(from: opensDate))")
        }
        return parts.joined(separator: " · ")
    }

    /// Страница работы на eios.sibsutis.ru. Другие адреса не открываем.
    var link: URL? {
        guard let url = URL(string: url), url.scheme == "https", url.host == "eios.sibsutis.ru" else { return nil }
        return url
    }
}

/// Строка «Ближайших дедлайнов»: событие сессии или несданная работа из курсов ЭИОС.
enum DeadlineEntry: Identifiable, Hashable {
    case exam(Exam)
    case task(CourseTask)

    var id: String {
        switch self {
        case .exam(let exam): return "exam-\(exam.id.uuidString)"
        case .task(let task): return "task-\(task.id)"
        }
    }

    /// Момент для сортировки: у события сессии — день и время начала, у работы — срок сдачи.
    var moment: Date? {
        switch self {
        case .exam(let exam):
            guard let day = exam.parsedDate else { return nil }
            guard let minutes = TimoraClock.minutes(from: exam.time) else { return day }
            return day.addingTimeInterval(TimeInterval(minutes * 60))
        case .task(let task):
            return task.dueDate
        }
    }

    var title: String {
        switch self {
        case .exam(let exam): return exam.discipline
        case .task(let task): return task.title
        }
    }

    /// Вторая строка карточки на главной.
    var detail: String {
        switch self {
        case .exam(let exam):
            return "\(exam.kindTitle) · \(exam.date)\(exam.time.isEmpty ? "" : " в \(exam.time)")"
        case .task(let task):
            var parts = [task.kindTitle]
            if task.dueDate != nil { parts.append("до \(task.dateText) \(task.timeText)") }
            if !task.course.isEmpty { parts.append(task.course) }
            return parts.joined(separator: " · ")
        }
    }

    /// Подпись под названием в списке: тип события или «Задание · курс».
    var subtitle: String {
        switch self {
        case .exam(let exam): return exam.kindTitle
        case .task(let task): return [task.kindTitle, task.course].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    var dateText: String {
        switch self {
        case .exam(let exam): return exam.date
        case .task(let task): return task.dateText
        }
    }

    var timeText: String {
        switch self {
        case .exam(let exam): return exam.time
        case .task(let task): return task.timeText
        }
    }

    var daysText: String? {
        switch self {
        case .exam(let exam): return exam.daysRemainingText
        case .task(let task): return task.daysRemainingText
        }
    }

    var isOverdue: Bool {
        if case .task(let task) = self { return task.isOverdue }
        return false
    }
}

extension Lesson {
    /// Время начала в минутах от полуночи; nil, если формат не «HH:mm».
    var startMinutes: Int? { TimoraClock.minutes(from: start) }
    var endMinutes: Int? { TimoraClock.minutes(from: end) }

    var teacherText: String {
        teachers.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var roomText: String {
        room.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// «Лекция · ауд. 402» — вторая строка карточки пары. У пары по подгруппам
    /// кабинеты свои у каждой подгруппы — они в строках подгрупп, а не здесь.
    var detailText: String {
        var parts: [String] = []
        let type = self.type.trimmingCharacters(in: .whitespacesAndNewlines)
        if !type.isEmpty { parts.append(type) }
        if !roomText.isEmpty, subgroupParts.isEmpty { parts.append("ауд. \(roomText)") }
        return parts.joined(separator: " · ")
    }

    /// Подгруппы пары (пусто — пара общая).
    var subgroupParts: [LessonPart] {
        (subgroups ?? []).filter { !$0.subgroup.isEmpty || !$0.room.isEmpty || !$0.teachers.isEmpty }
    }

    /// Одна и та же пара в одно время — одна карточка. Если несколько пар совпадают по времени, названию
    /// и аудитории и различаются только преподавателями, они сводятся в одну: преподаватели через запятую,
    /// аудитория один раз. Так же подгруппы в одной аудитории становятся общей парой — повторять кабинет
    /// после каждого преподавателя не нужно. Пары в разных аудиториях остаются раздельными.
    static func mergingDuplicates(_ lessons: [Lesson]) -> [Lesson] {
        var result: [Lesson] = []
        for lesson in lessons.map({ $0.collapsingSameRoomSubgroups() }) {
            guard let index = result.firstIndex(where: { $0.isSamePair(as: lesson) }) else {
                result.append(lesson)
                continue
            }
            let base = result[index]
            let teachers = base.teachers + lesson.teachers.filter { !$0.isEmpty && !base.teachers.contains($0) }
            var types: [String] = []
            for type in [base.type, lesson.type] {
                let clean = type.trimmingCharacters(in: .whitespaces)
                if !clean.isEmpty, !types.contains(clean) { types.append(clean) }
            }
            // Подпись «добавил староста» не должна теряться, если вуз уже внёс такую же пару.
            result[index] = Lesson(id: base.id, start: base.start, end: base.end, name: base.name,
                                   type: types.joined(separator: " / "), teachers: teachers, room: base.room,
                                   custom: base.custom ?? lesson.custom)
        }
        return result
    }

    /// Подгруппы в одном кабинете — общая пара со всеми преподавателями.
    func collapsingSameRoomSubgroups() -> Lesson {
        let parts = subgroupParts
        guard parts.count > 1 else { return self }
        let rooms = Set(parts.map { $0.room.trimmingCharacters(in: .whitespacesAndNewlines) })
        guard rooms.count == 1, let room = rooms.first else { return self }
        var names: [String] = []
        for teacher in parts.flatMap(\.teachers) + teachers where !teacher.isEmpty && !names.contains(teacher) {
            names.append(teacher)
        }
        return Lesson(id: id, start: start, end: end, name: name, type: type, teachers: names,
                      room: room.isEmpty ? self.room : room)
    }

    private func isSamePair(as other: Lesson) -> Bool {
        func clean(_ value: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        return subgroups == nil && other.subgroups == nil && start == other.start && end == other.end
            && clean(name) == clean(other.name) && clean(room) == clean(other.room)
    }
}

extension Date {
    /// «Сейчас» для расписания и главной. В релизе — ровно `Date()`.
    /// В Debug-сборке для съёмки скриншотов время можно подвинуть (время Новосибирска):
    /// `xcrun simctl launch <устройство> ru.timora.ios -timora.fakeNow "2026-09-30 10:32"`.
    static var timoraNow: Date {
        #if DEBUG
        return Date().addingTimeInterval(TimoraClock.debugShift)
        #else
        return Date()
        #endif
    }
}

enum TimoraClock {
    #if DEBUG
    /// Сдвиг «сейчас» из `-timora.fakeNow`; считается один раз при запуске.
    static let debugShift: TimeInterval = {
        guard let raw = UserDefaults.standard.string(forKey: "timora.fakeNow") else { return 0 }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        guard let target = formatter.date(from: raw) else { return 0 }
        return target.timeIntervalSinceNow
    }()
    #endif

    static func minutes(from time: String) -> Int? {
        let parts = time.split(separator: ":")
        guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        return hour * 60 + minute
    }

    /// Часовой пояс расписания. Пары составлены по Новосибирску, поэтому «сейчас»
    /// считаем в нём: иначе у студента в поездке подсветка текущей пары врёт.
    /// Пояс вуза (TimoraZone.apply): тот же, что у `Calendar.current` и форматтеров дат.
    static var scheduleTimeZone: TimeZone { NSTimeZone.default }

    static func currentMinutes(_ date: Date = .timoraNow) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = scheduleTimeZone
        let components = calendar.dateComponents([.hour, .minute], from: date)
        return (components.hour ?? 0) * 60 + (components.minute ?? 0)
    }

    /// «через 1 ч 20 мин» / «через 25 мин» до начала пары.
    static func countdownText(to time: String, from date: Date = .timoraNow) -> String? {
        guard let target = minutes(from: time) else { return nil }
        let diff = target - currentMinutes(date)
        guard diff > 0 else { return nil }
        if diff < 60 { return "через \(diff) мин" }
        let hours = diff / 60
        let minutes = diff % 60
        return minutes == 0 ? "через \(hours) ч" : "через \(hours) ч \(minutes) мин"
    }
}

enum TimoraPlural {
    static func pick(_ count: Int, _ one: String, _ few: String, _ many: String) -> String {
        let mod100 = abs(count) % 100
        if (11...14).contains(mod100) { return many }
        switch abs(count) % 10 {
        case 1: return one
        case 2...4: return few
        default: return many
        }
    }

    static func days(_ count: Int) -> String { pick(count, "день", "дня", "дней") }
    static func lessons(_ count: Int) -> String { pick(count, "пара", "пары", "пар") }
    static func grades(_ count: Int) -> String { pick(count, "оценка", "оценки", "оценок") }
    static func retakes(_ count: Int) -> String { pick(count, "пересдача", "пересдачи", "пересдач") }
    static func sessionEvents(_ count: Int) -> String { pick(count, "событие сессии", "события сессии", "событий сессии") }
}

/// Человеческие тексты ошибок для состояний экранов.
enum TimoraErrorText {
    static func isOffline(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
             .cannotFindHost, .dataNotAllowed, .internationalRoamingOff, .timedOut:
            return true
        default:
            return false
        }
    }

    static func describe(_ error: Error) -> String {
        if let status = error as? BackendStatusError {
            switch status.statusCode {
            case 401: return "Сервер не принял учётные данные. Проверьте логин и пароль ЭИОС."
            case 429: return "Слишком много запросов — попробуйте через минуту."
            case 500...599: return "Сервер временно недоступен. Попробуйте позже."
            default: return "Сервер вернул ошибку \(status.statusCode)."
            }
        }
        if isOffline(error) {
            return "Нет соединения с интернетом."
        }
        return "Не удалось получить данные. Попробуйте ещё раз."
    }
}

extension DateFormatter {
    static let timoraExamDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "dd.MM.yyyy"
        return formatter
    }()

    /// «понедельник, 8 сентября»
    static var timoraFullDay: DateFormatter { timoraDisplay("EEEE, d MMMM", template: "EEEEdMMMM") }

    /// «8 сен»
    static var timoraShortDay: DateFormatter { timoraDisplay("d MMM", template: "dMMM") }

    /// «ПН» для полосы дней недели.
    static var timoraWeekdayShort: DateFormatter { timoraDisplay("EEEEEE", template: "EEEEEE") }

    /// «сентябрь»
    /// «21 сентября» — день и месяц в родительном падеже (для заголовка недели).
    static var timoraDayMonth: DateFormatter { timoraDisplay("d MMMM", template: "dMMMM") }

    /// «03.10.2026» по часовому поясу телефона (сроки заданий ЭИОС приходят моментом времени).
    static let timoraLocalDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "dd.MM.yyyy"
        return formatter
    }()

    static var timoraTime: DateFormatter { timoraDisplay("HH:mm", template: "Hmm") }
}

extension LessonPart {
    /// «Подгруппа 1 · ауд. а.422 (К.5)».
    var title: String {
        [subgroup, room.isEmpty ? "" : "ауд. \(room)"].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var teacherText: String {
        teachers.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
