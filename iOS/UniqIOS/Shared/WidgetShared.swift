import Foundation

/// Лёгкая модель пары для виджета (без зависимостей от основного приложения).
struct WidgetLesson: Codable, Identifiable, Equatable {
    var id: String { [start, end, name, room, type, teacher ?? ""].joined(separator: "\u{1F}") }
    let start: String
    let end: String
    let name: String
    let room: String
    let type: String
    /// Преподаватели через запятую — для виджета «Ближайшая пара». В старых снимках поля нет.
    var teacher: String? = nil
}

/// Пары одного дня. `date` — «yyyy-MM-dd» в часовом поясе телефона.
struct WidgetDay: Codable, Equatable {
    let date: String
    let lessons: [WidgetLesson]
}

/// Снимок расписания, который приложение кладёт в App Group для виджета.
///
/// `days` — сегодня и ближайшие дни с датами: по ним виджет сам решает, какой день показать, и не показывает
/// устаревший, если приложение давно не открывали. `dayTitle`/`lessons` — прежний формат (только сегодня),
/// его ещё понимает виджет, пока приложение не перезаписало снимок.
struct WidgetSchedule: Codable {
    let group: String
    let dayTitle: String
    let lessons: [WidgetLesson]
    let updatedAt: Date
    var days: [WidgetDay]? = nil
}

/// Часовой пояс вуза (16.11.2026). «Сегодня», «сейчас» и даты запросов считаются в одном поясе — поясе вуза.
/// Раньше «сейчас» и ключи дат были по Новосибирску, а дни (`Calendar.current`) — по поясу телефона: у студента
/// с телефоном не в новосибирском времени (поездка, Москва, Екатеринбург) вечером до полуночи приложение уже просило
/// у сервера завтрашний день как «сегодня» — показывало завтрашние пары или пустой день, а после полуночи «чинилось».
/// `NSTimeZone.default` подхватывают `Calendar.current` и все `DateFormatter` без явного пояса — так весь код
/// разом считает дни по вузу. Приложение сохраняет пояс в App Group, виджет применяет его при запуске.
enum TimoraZone {
    static let fallbackID = "Asia/Novosibirsk"
    private static let key = "timora.schedule.timeZone"

    static var storedID: String {
        UserDefaults(suiteName: WidgetStore.appGroup)?.string(forKey: key) ?? fallbackID
    }

    /// Применяет пояс вуза ко всему процессу и запоминает его для виджетов. Неизвестный id — Новосибирск.
    static func apply(_ identifier: String?) {
        let zone = identifier.flatMap(TimeZone.init(identifier:)) ?? TimeZone(identifier: fallbackID) ?? .current
        if NSTimeZone.default.identifier != zone.identifier { NSTimeZone.default = zone }
        if storedID != zone.identifier { UserDefaults(suiteName: WidgetStore.appGroup)?.set(zone.identifier, forKey: key) }
    }

    /// Виджет и ранний запуск приложения: последний сохранённый пояс вуза.
    static func applyStored() { apply(storedID) }

    /// Пояс по городу, если сервер его не прислал (старый кэш списка вузов).
    static func identifier(forCity city: String) -> String {
        switch city.lowercased() {
        case "екатеринбург": return "Asia/Yekaterinburg"
        case "омск": return "Asia/Omsk"
        case "красноярск": return "Asia/Krasnoyarsk"
        case "иркутск": return "Asia/Irkutsk"
        default: return fallbackID
        }
    }
}

/// Общий контейнер: приложение пишет, виджет читает (через общую группу App Group).
enum WidgetStore {
    static let appGroup = "group.ru.timora.ios"
    private static let key = "widget.schedule.v1"

    static func save(_ schedule: WidgetSchedule) {
        guard let defaults = UserDefaults(suiteName: appGroup),
              let data = try? JSONEncoder().encode(schedule) else { return }
        defaults.set(data, forKey: key)
    }

    static func load() -> WidgetSchedule? {
        guard let defaults = UserDefaults(suiteName: appGroup),
              let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(WidgetSchedule.self, from: data)
    }

    static func clear() {
        UserDefaults(suiteName: appGroup)?.removeObject(forKey: key)
    }

    // MARK: Справки

    private static let certificatesKey = "widget.certificates.v1"
    static let certificatesKind = "TimoraCertificatesWidget"

    static func saveCertificates(_ snapshot: WidgetCertificates) {
        guard let defaults = UserDefaults(suiteName: appGroup),
              let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: certificatesKey)
    }

    static func loadCertificates() -> WidgetCertificates? {
        guard let defaults = UserDefaults(suiteName: appGroup),
              let data = defaults.data(forKey: certificatesKey) else { return nil }
        return try? JSONDecoder().decode(WidgetCertificates.self, from: data)
    }

    private static let delayKey = "widget.tomorrowDelayMinutes"

    /// Через сколько минут после последней пары виджет показывает завтрашний день (Настройки → Виджет).
    /// nil — только на следующий день, после полуночи. По умолчанию — через 3 часа.
    static var tomorrowDelayMinutes: Int? {
        get {
            guard let defaults = UserDefaults(suiteName: appGroup), defaults.object(forKey: delayKey) != nil else { return 180 }
            let value = defaults.integer(forKey: delayKey)
            return value < 0 ? nil : value
        }
        set { UserDefaults(suiteName: appGroup)?.set(newValue ?? -1, forKey: delayKey) }
    }

    /// Варианты в настройках — в порядке, в каком их показываем.
    static let tomorrowDelayOptions: [(minutes: Int?, title: String)] = [
        (0, "Сразу после пар"), (30, "Через 30 минут"), (60, "Через час"),
        (120, "Через 2 часа"), (180, "Через 3 часа"), (nil, "На следующий день"),
    ]

    static func tomorrowDelayTitle(_ minutes: Int?) -> String {
        tomorrowDelayOptions.first { $0.minutes == minutes }?.title ?? "Через 3 часа"
    }
}

/// Справка для виджета: название, этап и дата заявки.
struct WidgetCertificate: Codable, Equatable, Identifiable {
    let id: String
    let title: String
    /// submitted, processing, ready, issued, rejected — как на сервере.
    let stage: String
    let created: String

    /// Статус словами (просьба владельца 29.09): подана → принята в обработку → готова.
    var stageTitle: String {
        switch stage {
        case "processing": return "Принята в обработку"
        case "ready": return "Готова"
        case "issued": return "Выдана"
        case "rejected": return "Отклонена"
        default: return "Подана"
        }
    }

    /// Номер шага на шкале из трёх делений (выданная — все три).
    var step: Int {
        switch stage {
        case "processing": return 1
        case "ready", "issued": return 2
        default: return 0
        }
    }
}

/// Снимок «Мои справки» для виджета. `connected == false` — ЭИОС не подключён, справок не видно.
struct WidgetCertificates: Codable, Equatable {
    let items: [WidgetCertificate]
    let connected: Bool
    let updatedAt: Date
}

extension WidgetLesson {
    /// Время начала в минутах от полуночи ("HH:mm" → 9*60+30); nil если формат иной.
    var startMinutes: Int? {
        let parts = start.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
        return h * 60 + m
    }

    var endMinutes: Int? {
        let parts = end.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
        return h * 60 + m
    }
}

/// Какой день показывает виджет. Днём — сегодняшние пары; через выбранное в настройках время после конца
/// последней пары — завтрашние, с явной подписью «Завтра». Если сегодня пар нет — сразу завтра.
/// `tomorrowDelay == nil` («На следующий день»): завтра виджет покажет только после полуночи.
enum WidgetPlan {
    /// По умолчанию: через 3 часа после последней пары.
    static let defaultDelay: TimeInterval? = 3 * 3600

    /// Выбор студента из настроек (App Group).
    static var savedDelay: TimeInterval? { WidgetStore.tomorrowDelayMinutes.map { TimeInterval($0 * 60) } }

    enum Kind: Equatable { case today, tomorrow }

    struct Display: Equatable {
        let kind: Kind
        /// Полночь показанного дня.
        let day: Date
        let lessons: [WidgetLesson]
        /// Есть ли у виджета расписание на этот день (нет — приложение давно не открывали).
        let known: Bool
        /// Показываем завтра, потому что сегодня пар нет.
        let todayFree: Bool
        /// Сегодня все пары уже прошли (до переключения на завтра).
        let todayFinished: Bool
    }

    static func key(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Пары на день из снимка; nil — на этот день данных нет.
    static func lessons(on date: Date, in schedule: WidgetSchedule?, calendar: Calendar = .current) -> [WidgetLesson]? {
        guard let schedule else { return nil }
        if let days = schedule.days {
            return days.first { $0.date == key(date, calendar: calendar) }?.lessons
        }
        // Старый снимок без дат — это «сегодня» только в день сохранения.
        return calendar.isDate(schedule.updatedAt, inSameDayAs: date) ? schedule.lessons : nil
    }

    static func at(_ minutes: Int, of day: Date, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .minute, value: minutes, to: calendar.startOfDay(for: day)) ?? day
    }

    /// Когда сегодняшний день уступает место завтрашнему: конец последней пары + задержка. nil — не раньше полуночи.
    static func switchMoment(_ lessons: [WidgetLesson], day: Date, delay: TimeInterval? = defaultDelay,
                             calendar: Calendar = .current) -> Date? {
        guard let delay, let end = lessons.compactMap(\.endMinutes).max() else { return nil }
        return at(end, of: day, calendar: calendar).addingTimeInterval(delay)
    }

    static func display(_ schedule: WidgetSchedule?, now: Date, delay: TimeInterval? = defaultDelay,
                        calendar: Calendar = .current) -> Display {
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86_400)
        func showTomorrow(todayFree: Bool) -> Display {
            let lessons = lessons(on: tomorrow, in: schedule, calendar: calendar)
            return Display(kind: .tomorrow, day: tomorrow, lessons: lessons ?? [], known: lessons != nil,
                           todayFree: todayFree, todayFinished: false)
        }
        guard let todayLessons = lessons(on: today, in: schedule, calendar: calendar) else {
            return Display(kind: .today, day: today, lessons: [], known: false, todayFree: false, todayFinished: false)
        }
        if todayLessons.isEmpty {
            // «На следующий день» — честно показываем свободный сегодняшний день.
            return delay == nil ? Display(kind: .today, day: today, lessons: [], known: true, todayFree: true, todayFinished: false)
                : showTomorrow(todayFree: true)
        }
        if let switchAt = switchMoment(todayLessons, day: today, delay: delay, calendar: calendar), now >= switchAt {
            return showTomorrow(todayFree: false)
        }
        let lastEnd = todayLessons.compactMap(\.endMinutes).max() ?? 0
        let finished = now >= at(lastEnd, of: today, calendar: calendar)
        return Display(kind: .today, day: today, lessons: todayLessons, known: true, todayFree: false, todayFinished: finished)
    }

    /// Идущая сейчас или ближайшая пара сегодняшнего дня; nil — пары закончились.
    static func focus(_ lessons: [WidgetLesson], now: Date, calendar: Calendar = .current) -> (lesson: WidgetLesson, isNow: Bool)? {
        let c = calendar.dateComponents([.hour, .minute], from: now)
        let minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        guard let lesson = lessons.first(where: { ($0.endMinutes ?? 0) > minutes }) else { return nil }
        return (lesson, (lesson.startMinutes ?? 0) <= minutes)
    }

    /// Моменты, когда виджет должен перерисоваться: начало и конец каждой пары сегодня, переключение
    /// на завтра и полночь (новый день становится «сегодня»).
    static func refreshMoments(_ schedule: WidgetSchedule?, now: Date, delay: TimeInterval? = defaultDelay,
                               calendar: Calendar = .current) -> [Date] {
        let today = calendar.startOfDay(for: now)
        var moments: [Date] = []
        if let lessons = lessons(on: today, in: schedule, calendar: calendar) {
            for lesson in lessons {
                if let start = lesson.startMinutes { moments.append(at(start, of: today, calendar: calendar)) }
                if let end = lesson.endMinutes { moments.append(at(end, of: today, calendar: calendar)) }
            }
            if let switchAt = switchMoment(lessons, day: today, delay: delay, calendar: calendar) { moments.append(switchAt) }
        }
        if let midnight = calendar.date(byAdding: .day, value: 1, to: today) {
            moments.append(midnight)
        }
        return Array(Set(moments.filter { $0 > now })).sorted()
    }
}

/// Что показывает виджет «Ближайшая пара»: идущую сейчас пару, следующую сегодня, а когда сегодня пар
/// больше нет — первую пару ближайшего учебного дня из снимка (завтра или после выходных).
enum NextLessonPlan {
    struct Item: Equatable {
        let lesson: WidgetLesson
        /// Полночь дня пары.
        let day: Date
        let start: Date
        let end: Date
        /// Пара идёт прямо сейчас.
        let isNow: Bool
        /// Пара не сегодня (завтра или позже).
        let isLater: Bool
        /// Следующая пара того же дня — «Потом: 11:40 Физика».
        let following: WidgetLesson?
    }

    enum State: Equatable {
        case lesson(Item)
        /// Сегодня пар больше нет, а в снимке на неделю вперёд их тоже нет.
        case free
        /// На сегодня данных нет — приложение давно не открывали.
        case unknown
    }

    static func state(_ schedule: WidgetSchedule?, now: Date, calendar: Calendar = .current) -> State {
        let today = calendar.startOfDay(for: now)
        let todayLessons = WidgetPlan.lessons(on: today, in: schedule, calendar: calendar)
        var missingDay = todayLessons == nil
        let minutes = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        if let todayLessons, let index = todayLessons.firstIndex(where: { ($0.endMinutes ?? 0) > minutes }) {
            let lesson = todayLessons[index]
            return .lesson(item(lesson, day: today, isNow: (lesson.startMinutes ?? 0) <= minutes, isLater: false,
                                following: todayLessons.dropFirst(index + 1).first, calendar: calendar))
        }
        for offset in 1...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  let lessons = WidgetPlan.lessons(on: day, in: schedule, calendar: calendar) else {
                missingDay = true
                continue
            }
            guard let first = lessons.first else { continue }
            return .lesson(item(first, day: day, isNow: false, isLater: true, following: lessons.dropFirst().first,
                                calendar: calendar))
        }
        return missingDay ? .unknown : .free
    }

    private static func item(_ lesson: WidgetLesson, day: Date, isNow: Bool, isLater: Bool, following: WidgetLesson?,
                             calendar: Calendar) -> Item {
        Item(lesson: lesson, day: day,
             start: WidgetPlan.at(lesson.startMinutes ?? 0, of: day, calendar: calendar),
             end: WidgetPlan.at(lesson.endMinutes ?? 0, of: day, calendar: calendar),
             isNow: isNow, isLater: isLater, following: following)
    }
}
