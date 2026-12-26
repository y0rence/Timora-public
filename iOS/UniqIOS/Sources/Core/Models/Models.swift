import Foundation
import UIKit

enum UserRole: String, CaseIterable, Codable, Identifiable {
    case student
    case applicant

    var id: String { rawValue }

    var title: String {
        switch self {
        case .student: return "Студент"
        case .applicant: return "Поступающий"
        }
    }

    var subtitle: String {
        switch self {
        case .student: return "Расписание, пересдачи, оценки, преподаватели"
        case .applicant: return "Рейтинги, конкурсные списки, баллы, направления"
        }
    }

    var systemImage: String {
        switch self {
        case .student: return "graduationcap"
        case .applicant: return "arrow.up.right"
        }
    }

    var isEnabled: Bool { self == .student }
}

struct AcademicInstitution: Identifiable, Codable, Equatable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let city: String
    let isEnabled: Bool

    var searchText: String {
        [title, subtitle, city].joined(separator: " ").lowercased()
    }

    /// Что умеет вуз. Приходит с сервера (`/api/institutions`), поэтому новый вуз
    /// и новые разделы включаются без обновления приложения. Пустой список означает
    /// «данные ещё не загружены» — тогда опираемся на вшитые ниже наборы.
    var features: [String] = []
    /// Путь к логотипу на нашем сервере («/app/logos/nstu.png»). Пустой — рисуем буквы.
    var logoPath: String = ""
    /// Часовой пояс вуза с сервера (`tz` в /api/institutions); nil — по городу (TimoraZone.identifier(forCity:)).
    var timeZoneID: String? = nil

    var scheduleTimeZoneID: String { timeZoneID ?? TimoraZone.identifier(forCity: city) }

    /// Полный адрес логотипа. Сервер отдаёт относительный путь, чтобы смена домена
    /// не требовала обновления приложения.
    var logoURL: URL? {
        guard !logoPath.isEmpty else { return nil }
        if let absolute = URL(string: logoPath), absolute.scheme != nil { return absolute }
        return URL(string: logoPath, relativeTo: AppConfig.productionNativeAPIBase)
    }

    /// Инициализатор задан явно: без него компилятор выводит типы для всего
    /// массива `all` разом и упирается в лимит времени проверки типов.
    init(id: String, title: String, subtitle: String, city: String, isEnabled: Bool,
         features: [String] = [], logoPath: String = "") {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.city = city
        self.isEnabled = isEnabled
        self.features = features
        self.logoPath = logoPath
    }

    private func has(_ feature: String, fallback: Set<String>) -> Bool {
        features.isEmpty ? fallback.contains(id) : features.contains(feature)
    }

    /// Полноценный ЭИОС (оценки + заказ справок) пока только у СибГУТИ. У остальных — «Скоро».
    var supportsEios: Bool { has("grades", fallback: [AcademicInstitution.sibsutisID]) }

    /// Вузы с уже подключённым источником расписания.
    var supportsSchedule: Bool { has("schedule", fallback: AcademicInstitution.scheduleReadyIDs) }

    /// Отдельное расписание преподавателей (у колледжей преподавателей в источнике нет → «Скоро»).
    var supportsTeachers: Bool { has("teachers", fallback: AcademicInstitution.teachersReadyIDs) }

    /// Заведения, где расписание уже парсится бэкендом. Остальные — «Скоро».
    static let sibsutisID = "sibsutis"
    static let scheduleReadyIDs: Set<String> = [sibsutisID, "nktt", "nstu", "nsuada", "kemsu", "kuzstu", "sgups", "nsuem", "ngmu"]
    static let teachersReadyIDs: Set<String> = [sibsutisID]

    /// Короткая подпись о том, чего в этом заведении пока нет.
    var comingSoonNote: String {
        supportsEios ? "" : "Учёба, оценки и справки будут доступны скоро"
    }

    static let all: [AcademicInstitution] = [
        AcademicInstitution(
            id: sibsutisID,
            title: "СибГУТИ",
            subtitle: "Сибирский государственный университет телекоммуникаций и информатики",
            city: "Новосибирск",
            isEnabled: true
        ),
        AcademicInstitution(id: "nstu", title: "НГТУ", subtitle: "Новосибирский государственный технический университет", city: "Новосибирск", isEnabled: true),
        AcademicInstitution(id: "nsuada", title: "НГУАДИ", subtitle: "Новосибирский государственный университет архитектуры, дизайна и искусств", city: "Новосибирск", isEnabled: true),
        AcademicInstitution(id: "sgups", title: "СГУПС", subtitle: "Сибирский государственный университет путей сообщения", city: "Новосибирск", isEnabled: true),
        AcademicInstitution(id: "nsuem", title: "НГУЭУ", subtitle: "Новосибирский государственный университет экономики и управления", city: "Новосибирск", isEnabled: true),
        AcademicInstitution(id: "ngau", title: "НГАУ", subtitle: "Новосибирский государственный аграрный университет", city: "Новосибирск", isEnabled: false),
        AcademicInstitution(id: "sibstrin", title: "НГАСУ (Сибстрин)", subtitle: "Новосибирский государственный архитектурно-строительный университет", city: "Новосибирск", isEnabled: false),
        AcademicInstitution(id: "ngmu", title: "НГМУ", subtitle: "Новосибирский государственный медицинский университет", city: "Новосибирск", isEnabled: true),
        AcademicInstitution(id: "novosibirsk-medical-college", title: "Новосибирский медицинский колледж", subtitle: "Среднее профессиональное образование", city: "Новосибирск", isEnabled: false),
        AcademicInstitution(id: "ntgt", title: "НТЖТ", subtitle: "Новосибирский техникум железнодорожного транспорта", city: "Новосибирск", isEnabled: false),
        AcademicInstitution(id: "nktt", title: "НКТТ", subtitle: "Новосибирский колледж транспортных технологий им. Н.А. Лунина", city: "Новосибирск", isEnabled: true),
        AcademicInstitution(id: "nkpiit", title: "НКПиИТ", subtitle: "Новосибирский колледж печати и информационных технологий", city: "Новосибирск", isEnabled: false),
        AcademicInstitution(id: "sibsutis-telecom-college", title: "Колледж телекоммуникаций и информатики СибГУТИ", subtitle: "Программы СПО", city: "Новосибирск", isEnabled: false),
        AcademicInstitution(id: "pokryshkin-technical-college", title: "Новосибирский технический колледж имени Покрышкина", subtitle: "Техническое образование", city: "Новосибирск", isEnabled: false),
        AcademicInstitution(id: "kemsu", title: "КемГУ", subtitle: "Кемеровский государственный университет", city: "Кемерово", isEnabled: true),
        AcademicInstitution(id: "kuzstu", title: "КузГТУ", subtitle: "Кузбасский государственный технический университет имени Т. Ф. Горбачёва", city: "Кемерово", isEnabled: true),
        AcademicInstitution(id: "kemgmu", title: "КемГМУ", subtitle: "Кемеровский государственный медицинский университет", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kuzbass-gau", title: "Кузбасский ГАУ", subtitle: "Кузбасский государственный аграрный университет", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kemgik", title: "КемГИК", subtitle: "Кемеровский государственный институт культуры", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kem-medical-college", title: "Кемеровский областной медицинский колледж", subtitle: "Среднее профессиональное образование", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kem-pedagogical-college", title: "Кемеровский педагогический колледж", subtitle: "Педагогическое образование", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kem-mining-technical-college", title: "Кемеровский горнотехнический техникум", subtitle: "Горнотехническое образование", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kem-technical-college", title: "Кемеровский технический техникум", subtitle: "Техническое образование", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kem-professional-technical-college", title: "Кемеровский профессионально-технический техникум", subtitle: "Профессиональная подготовка", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kem-utility-construction-college", title: "Кемеровский коммунально-строительный техникум", subtitle: "Строительство и ЖКХ", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kem-food-service-college", title: "Кемеровский колледж индустрии питания и сферы услуг", subtitle: "Питание и сервис", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kem-culture-arts-college", title: "Кемеровский областной колледж культуры и искусств", subtitle: "Культура и искусство", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kem-agrarian-college", title: "Кемеровский аграрный техникум", subtitle: "Аграрное образование", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kem-cooperative-college", title: "Кемеровский кооперативный техникум", subtitle: "Кооперация и экономика", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kem-building-operation-college", title: "Кемеровский техникум строительства и эксплуатации зданий и инженерных сооружений", subtitle: "Строительство и эксплуатация", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kem-industrial-tech-college", title: "Кемеровский техникум промышленных технологий", subtitle: "Промышленные технологии", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kem-it-college", title: "Кемеровский колледж технических и информационных технологий", subtitle: "Техника и ИТ", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kem-music-college", title: "Кемеровский музыкальный колледж", subtitle: "Музыкальное образование", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kem-art-college", title: "Кемеровский областной художественный колледж", subtitle: "Художественное образование", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kem-rgppu-branch-spo", title: "Кемеровский филиал РГППУ", subtitle: "Программы СПО", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kemgu-college", title: "Колледж при Кемеровском государственном университете", subtitle: "Программы СПО", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kuzgtu-college", title: "Колледж при Кузбасском государственном техническом университете", subtitle: "Программы СПО", city: "Кемерово", isEnabled: false),
        AcademicInstitution(id: "kemgmu-spo", title: "СПО Кемеровского государственного медицинского университета", subtitle: "Медицинское СПО", city: "Кемерово", isEnabled: false)
    ]

    static func institution(id: String) -> AcademicInstitution? {
        all.first { $0.id == id }
    }

    init(remote: RemoteInstitution) {
        self.init(
            id: remote.id,
            title: remote.short,
            subtitle: remote.name,
            city: remote.city ?? AcademicInstitution.institution(id: remote.id)?.city ?? "",
            isEnabled: !remote.features.isEmpty,
            features: remote.features,
            logoPath: remote.logo
        )
        timeZoneID = remote.tz
    }
}

/// Ответ `/api/institutions` — источник правды о доступных вузах.
struct RemoteInstitution: Decodable, Equatable {
    let id: String
    let name: String
    let short: String
    let features: [String]
    var logo: String = ""
    /// Город приходит с сервера: вуз из другого города не требует обновления приложения.
    var city: String? = nil
    /// Часовой пояс вуза («Asia/Yekaterinburg»).
    var tz: String? = nil
}

enum SchedulePreloadRange: String, CaseIterable, Identifiable, Codable {
    case day
    case week
    case month

    var id: String { rawValue }

    var title: String {
        switch self {
        case .day: return "На день"
        case .week: return "На неделю"
        case .month: return "2 месяца"
        }
    }

    var subtitle: String {
        switch self {
        case .day: return "Минимум трафика, данные догружаются при листании."
        case .week: return "Загружает текущую, прошлую и следующую неделю."
        case .month: return "Загружает расписание на 2 месяца назад и вперёд."
        }
    }

    var backwardDays: Int {
        switch self {
        case .day: return 0
        case .week: return 7
        case .month: return 62
        }
    }

    var forwardDays: Int {
        switch self {
        case .day: return 0
        case .week: return 7
        case .month: return 62
        }
    }

    var dayCount: Int {
        backwardDays + forwardDays + 1
    }
}

struct StudyGroup: Identifiable, Codable, Equatable, Hashable {
    let id: String
    let name: String
    let institute: String?
    let course: Int?
    let speciality: String?

    init(id: String? = nil, name: String, institute: String? = nil, course: Int? = nil, speciality: String? = nil) {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.name = normalizedName
        self.id = id?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? id! : normalizedName
        self.institute = institute?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        // Курс с сервера точнее: у КемГУ первая цифра номера — год набора, а не курс.
        self.course = course ?? StudyGroup.derivedCourse(from: normalizedName)
        self.speciality = speciality?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    static func derivedCourse(from name: String) -> Int? {
        guard let digit = name.first(where: { $0.isNumber }),
              let marker = Int(String(digit)),
              (1...5).contains(marker) else {
            return nil
        }
        return 6 - marker
    }

    var subtitle: String {
        [institute, course.map { "\($0) курс" }, speciality]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

enum AppThemeMode: String, CaseIterable, Identifiable, Codable {
    case system
    case dark
    case light
    case pink
    case sky
    case blue
    case gray

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "Системная"
        case .dark: return "Тёмная"
        case .light: return "Светлая"
        case .pink: return "Розовая"
        case .sky: return "Голубая"
        case .blue: return "Синяя"
        case .gray: return "Серая"
        }
    }

    var subtitle: String {
        switch self {
        case .system: return "Как на устройстве"
        case .dark: return "Всегда тёмный интерфейс"
        case .light: return "Всегда светлый интерфейс"
        case .pink: return "Тёплый светлый интерфейс с розовыми акцентами"
        case .sky: return "Воздушная голубая палитра для дневного режима"
        case .blue: return "Насыщенная синяя тема с холодными акцентами"
        case .gray: return "Нейтральная серая тема без ярких цветов"
        }
    }
}

enum TabBarStyleMode: String, CaseIterable, Identifiable, Codable {
    case classic
    case liquidGlass
    case dynamicLiquidGlass

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: return "Обычное"
        case .liquidGlass: return "Liquid Glass"
        case .dynamicLiquidGlass: return "Dynamic Liquid Glass"
        }
    }

    var subtitle: String {
        switch self {
        case .classic: return "Плотная нижняя панель"
        case .liquidGlass: return "Стеклянная плавающая панель"
        case .dynamicLiquidGlass: return "Живое стекло с динамической подсветкой"
        }
    }

    var reservedHeight: CGFloat {
        switch self {
        case .classic: return 86
        case .liquidGlass: return 105
        case .dynamicLiquidGlass: return 114.5
        }
    }
}

struct Lesson: Identifiable, Codable, Hashable {
    let id: UUID
    let start: String
    let end: String
    let name: String
    let type: String
    let teachers: [String]
    let room: String
    /// Пара по подгруппам: один предмет в одно время, но у каждой подгруппы свой
    /// преподаватель и кабинет. nil — пара общая. `room` в этом случае — все кабинеты
    /// через « / » (для старых версий и виджета).
    let subgroups: [LessonPart]?
    /// Пара, которую добавил староста (сервер: group_lessons.py); у пар вуза nil. В расписании подписана «добавил староста».
    let custom: LessonCustom?
    /// Только в расписании преподавателя: у каких групп эта пара.
    var groups: [String]? = nil
    /// Режим «Расписание преподавателя» (TeacherSchedule.swift): пара, которую он ведёт, или пара его группы,
    /// где он сам студент (обведена красным). У обычного расписания nil.
    var origin: LessonOrigin? = nil

    init(id: UUID = UUID(), start: String, end: String, name: String, type: String, teachers: [String], room: String,
         subgroups: [LessonPart]? = nil, custom: LessonCustom? = nil) {
        self.id = id
        self.start = start
        self.end = end
        self.name = name
        self.type = type
        self.teachers = teachers
        self.room = room
        self.subgroups = subgroups
        self.custom = custom
    }
}

/// Чья это пара в режиме «Расписание преподавателя».
enum LessonOrigin: String, Codable, Hashable, Sendable {
    /// Ведёт он сам.
    case teaching
    /// Пара его группы, где он студент.
    case studying
}

/// Пара, добавленная старостой или заместителем: кто добавил и как часто она бывает.
struct LessonCustom: Codable, Hashable {
    let id: Int
    let by: String
    let repeatRule: String

    var signature: String { "✏️ Добавил староста" }       // и от старосты, и от заместителя — подпись одна

    private enum CodingKeys: String, CodingKey { case id, by, repeatRule = "repeat" }

    init(id: Int, by: String, repeatRule: String = "once") {
        self.id = id
        self.by = by
        self.repeatRule = repeatRule
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(Int.self, forKey: .id) ?? 0
        by = try container.decodeIfPresent(String.self, forKey: .by) ?? "starosta"
        repeatRule = try container.decodeIfPresent(String.self, forKey: .repeatRule) ?? "once"
    }
}

/// Подгруппа на паре: «Подгруппа 1 · ауд. а.422 (К.5) · Сороковых Д. А.».
struct LessonPart: Codable, Hashable {
    let subgroup: String
    let teachers: [String]
    let room: String

    init(subgroup: String, teachers: [String], room: String) {
        self.subgroup = subgroup
        self.teachers = teachers
        self.room = room
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        subgroup = try container.decodeIfPresent(String.self, forKey: .subgroup) ?? ""
        teachers = try container.decodeIfPresent([String].self, forKey: .teachers) ?? []
        room = try container.decodeIfPresent(String.self, forKey: .room) ?? ""
    }
}

extension Lesson {
    /// Стабильная подпись по содержимому (UUID у пары меняется при каждом фетче) — для diff замен/отмен.
    var signature: String {
        "\(start)|\(end)|\(name)|\(room)|\(teachers.sorted().joined(separator: ","))"
    }
}

struct ScheduleDay: Identifiable, Codable, Hashable {
    let id: UUID
    let title: String
    let date: String
    let lessons: [Lesson]

    init(id: UUID = UUID(), title: String, date: String, lessons: [Lesson]) {
        self.id = id
        self.title = title
        self.date = date
        self.lessons = lessons
    }
}

struct Teacher: Identifiable, Codable, Hashable {
    let id: UUID
    let name: String
    let subjects: [String]
    let email: String

    init(id: UUID = UUID(), name: String, subjects: [String], email: String) {
        self.id = id
        self.name = name
        self.subjects = subjects
        self.email = email
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decode(String.self, forKey: .name)
        subjects = try container.decodeIfPresent([String].self, forKey: .subjects) ?? []
        email = try container.decodeIfPresent(String.self, forKey: .email) ?? ""
    }
}

struct Exam: Identifiable, Codable, Hashable {
    let id: UUID
    let discipline: String
    let date: String
    let time: String
    let teacher: String
    let room: String
    let status: String
    let kind: String
    let type: String
    let end: String
    let changeStatus: String

    init(id: UUID = UUID(), discipline: String, date: String, time: String, teacher: String, room: String, status: String = "upcoming", kind: String = "exam",
         type: String = "", end: String = "", changeStatus: String = "") {
        self.id = id
        self.discipline = discipline
        self.date = date
        self.time = time
        self.teacher = teacher
        self.room = room
        self.status = status
        self.kind = kind
        self.type = type
        self.end = end
        self.changeStatus = changeStatus
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        discipline = try container.decode(String.self, forKey: .discipline)
        date = try container.decode(String.self, forKey: .date)
        time = try container.decodeIfPresent(String.self, forKey: .time) ?? ""
        teacher = try container.decodeIfPresent(String.self, forKey: .teacher) ?? ""
        room = try container.decodeIfPresent(String.self, forKey: .room) ?? ""
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "upcoming"
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "exam"
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? ""
        end = try container.decodeIfPresent(String.self, forKey: .end) ?? ""
        changeStatus = try container.decodeIfPresent(String.self, forKey: .changeStatus) ?? ""
    }
}

/// Несданное задание или тест из курсов ЭИОС (eios.sibsutis.ru, Moodle): задание без отправленного ответа
/// и оценки, тест без завершённой попытки. Сервер обходит все курсы студента (`/api/eios/deadlines`).
/// `due` — срок в unix-секундах (у теста — когда закроется), 0 — срока нет.
struct CourseTask: Identifiable, Codable, Hashable {
    let id: String
    let kind: String
    let title: String
    var course = ""
    var due = 0
    var opens = 0
    var status = ""
    var statusText = ""
    var url = ""

    enum CodingKeys: String, CodingKey { case id, kind, title, course, due, opens, status, statusText, url }

    init(id: String, kind: String, title: String, course: String = "", due: Int = 0, opens: Int = 0,
         status: String = "new", statusText: String = "", url: String = "") {
        self.id = id
        self.kind = kind
        self.title = title
        self.course = course
        self.due = due
        self.opens = opens
        self.status = status
        self.statusText = statusText
        self.url = url
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "assign"
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        course = try container.decodeIfPresent(String.self, forKey: .course) ?? ""
        due = try container.decodeIfPresent(Int.self, forKey: .due) ?? 0
        opens = try container.decodeIfPresent(Int.self, forKey: .opens) ?? 0
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? ""
        statusText = try container.decodeIfPresent(String.self, forKey: .statusText) ?? ""
        url = try container.decodeIfPresent(String.self, forKey: .url) ?? ""
    }
}

/// Заявка на справку из ЭИОС (sibsutis.ru/students/certificate). id — номер заявки в ЭИОС,
/// а если его нет — стабильный хэш с сервера; раньше id читался как UUID, и числовой номер
/// ЭИОС ронял разбор всего списка — история выглядела пустой.
struct CertificateRequest: Identifiable, Codable, Hashable {
    let id: String
    let text: String
    let status: String
    let created: String
    var amount = ""
    var updated = ""
    /// Этап с сервера: submitted, processing, ready, issued, rejected.
    var stageCode = ""

    enum CodingKeys: String, CodingKey { case id, text, status, created, amount, updated, stageCode = "stage" }

    init(id: String = UUID().uuidString, text: String, status: String, created: String,
         amount: String = "", updated: String = "", stage: String = "") {
        self.id = id
        self.text = text
        self.status = status
        self.created = created
        self.amount = amount
        self.updated = updated
        self.stageCode = stage
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let text = try? c.decode(String.self, forKey: .id) {
            id = text
        } else if let number = try? c.decode(Int.self, forKey: .id) {
            id = String(number)
        } else {
            id = UUID().uuidString
        }
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        status = (try? c.decode(String.self, forKey: .status)) ?? ""
        created = (try? c.decode(String.self, forKey: .created)) ?? ""
        amount = (try? c.decode(String.self, forKey: .amount)) ?? ""
        updated = (try? c.decode(String.self, forKey: .updated)) ?? ""
        stageCode = (try? c.decode(String.self, forKey: .stageCode)) ?? ""
    }
}

struct CertificateType: Identifiable, Codable, Hashable {
    let id: String
    let title: String
    /// Стоимость, если справка платная («150 ₽»); у бесплатных nil — на экране ничего не показывается.
    var price: String? = nil
}

struct Grade: Identifiable, Codable, Hashable {
    let id: UUID
    let discipline: String
    let controlType: String
    let value: String
    let points: String
    let date: String
    let teacher: String
    let status: String
    let sourceTitle: String
    let isPrivate: Bool

    init(id: UUID = UUID(), discipline: String, controlType: String, value: String, points: String, date: String, teacher: String, status: String = "posted", sourceTitle: String = "", isPrivate: Bool = false) {
        self.id = id
        self.discipline = discipline
        self.controlType = controlType
        self.value = value
        self.points = points
        self.date = date
        self.teacher = teacher
        self.status = status
        self.sourceTitle = sourceTitle
        self.isPrivate = isPrivate
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        discipline = try container.decode(String.self, forKey: .discipline)
        controlType = try container.decodeIfPresent(String.self, forKey: .controlType) ?? "Контроль"
        value = try container.decodeIfPresent(String.self, forKey: .value) ?? ""
        points = try container.decodeIfPresent(String.self, forKey: .points) ?? ""
        date = try container.decodeIfPresent(String.self, forKey: .date) ?? ""
        teacher = try container.decodeIfPresent(String.self, forKey: .teacher) ?? ""
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "posted"
        sourceTitle = try container.decodeIfPresent(String.self, forKey: .sourceTitle) ?? ""
        isPrivate = try container.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
    }
}

struct PrivateGradeSheet: Identifiable, Codable, Hashable {
    let id: UUID
    var fullName: String
    var url: String
    var spreadsheetId: String
    var gid: String?
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var lastSyncAt: Date?
    var status: PrivateGradeSheetStatus
    var errorMessage: String
    var headerRow: [String]
    var studentRow: [String]
    var matchedRowIndex: Int?
    var headerRowIndex: Int?

    init(
        id: UUID = UUID(),
        fullName: String,
        url: String,
        spreadsheetId: String = "",
        gid: String? = nil,
        title: String = "Частная таблица успеваемости",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        lastSyncAt: Date? = nil,
        status: PrivateGradeSheetStatus = .idle,
        errorMessage: String = "",
        headerRow: [String] = [],
        studentRow: [String] = [],
        matchedRowIndex: Int? = nil,
        headerRowIndex: Int? = nil
    ) {
        self.id = id
        self.fullName = fullName
        self.url = url
        self.spreadsheetId = spreadsheetId
        self.gid = gid
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastSyncAt = lastSyncAt
        self.status = status
        self.errorMessage = errorMessage
        self.headerRow = headerRow
        self.studentRow = studentRow
        self.matchedRowIndex = matchedRowIndex
        self.headerRowIndex = headerRowIndex
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        fullName = try container.decode(String.self, forKey: .fullName)
        url = try container.decode(String.self, forKey: .url)
        spreadsheetId = try container.decodeIfPresent(String.self, forKey: .spreadsheetId) ?? ""
        gid = try container.decodeIfPresent(String.self, forKey: .gid)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? "Частная таблица успеваемости"
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        lastSyncAt = try container.decodeIfPresent(Date.self, forKey: .lastSyncAt)
        status = try container.decodeIfPresent(PrivateGradeSheetStatus.self, forKey: .status) ?? .idle
        errorMessage = try container.decodeIfPresent(String.self, forKey: .errorMessage) ?? ""
        headerRow = try container.decodeIfPresent([String].self, forKey: .headerRow) ?? []
        studentRow = try container.decodeIfPresent([String].self, forKey: .studentRow) ?? []
        matchedRowIndex = try container.decodeIfPresent(Int.self, forKey: .matchedRowIndex)
        headerRowIndex = try container.decodeIfPresent(Int.self, forKey: .headerRowIndex)
    }
}

struct GradeMatchedRows: Codable, Equatable {
    var headerRow: [String]
    var studentRow: [String]
    var studentRowIndex: Int
    var headerRowIndex: Int?
}

extension PrivateGradeSheet {
    var resolvedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Частная таблица успеваемости" : title
    }
}

enum PrivateGradeSheetStatus: String, Codable, Hashable {
    case idle
    case loading
    case loaded
    case failed

    var title: String {
        switch self {
        case .idle: return "Google таблица подключена"
        case .loading: return "Загружаем данные..."
        case .loaded: return "Google таблица подключена"
        case .failed: return "Не удалось загрузить таблицу"
        }
    }

    var systemImage: String {
        switch self {
        case .idle: return "tablecells"
        case .loading: return "arrow.triangle.2.circlepath"
        case .loaded: return "checkmark.circle"
        case .failed: return "exclamationmark.triangle"
        }
    }
}

/// Строка из общей таблицы пересдач вуза. Дата и аудитория часто ещё не назначены —
/// тогда показываем предмет и кафедру, чтобы студент знал, к кому идти.
struct Retake: Identifiable, Decodable, Equatable {
    var id: String { [discipline, control ?? "", teacher, date, department, semester].joined(separator: "|") }
    let discipline: String
    let teacher: String
    let date: String
    let room: String
    let department: String
    let semester: String
    /// Вид контроля («Зачет», «Экзамен») и пометка кафедры («С КОМИССИЕЙ») — из новых листов таблицы.
    var control: String? = nil
    var note: String? = nil
    /// Сессия по листу таблицы («Летняя сессия 2025/2026»), ключ для напоминания, день (ISO) и время, прошла ли.
    var session: String? = nil
    var sessionKind: String? = nil
    var key: String? = nil
    var day: String? = nil
    var time: String? = nil
    var past: Bool? = nil

    var isScheduled: Bool { !date.isEmpty }
    var isPast: Bool { past == true }
    var placeText: String {
        [room, department].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Сообщение о технических работах. Показывается баннером сверху и исчезает само,
/// как только сервер снова получает данные от вуза.
/// Ответ `/api/status`: сообщение о работах и список серверов.
struct ServiceStatus: Decodable {
    var maintenance: MaintenanceNotice?
    var endpoints: [String] = []
    var planAgeHours: Int?
}

/// Рекламный баннер — тот же, что в мини-аппах Telegram и ВК (добавляется в боте
/// командами /high и /down). Верхняя полоска 1200×200 (place = top) или карточка
/// 1200×600 посреди главной (place = main).
struct PromoBanner: Codable, Identifiable, Equatable {
    let id: String
    let image: String
    /// Картинка для тёмной темы (с 29.09 реклама создаётся в двух версиях). У старых баннеров её нет.
    var imageDark: String? = nil
    let link: String
    let place: String
    /// Номер слота центрального баннера (#1, #2…); у верхнего — 0.
    var slot: Int?
    /// Для каких вузов реклама (id, как в списке вузов). Пусто или нет поля — для всех.
    var institutions: [String]? = nil
    /// Версии для iPad (с 14.10.2026): центральный 2400×800 (3:1), верхний 2400×240 (10:1). У старых баннеров нет.
    var imageIpad: String? = nil
    var imageIpadDark: String? = nil

    var isTop: Bool { place == "top" }
    var hasPadImage: Bool { !(imageIpad ?? "").isEmpty }

    /// Пропорции картинки: телефон — 6:1 и 2:1, iPad — 10:1 и 3:1.
    static func aspect(top: Bool, pad: Bool) -> CGFloat {
        top ? (pad ? 10 : 6) : (pad ? 3 : 2)
    }

    /// Показывать ли баннер студенту этого вуза: администратор выбирает вузы при добавлении рекламы.
    func isShown(for institution: String) -> Bool {
        let chosen = institutions ?? []
        return chosen.isEmpty || chosen.contains(institution)
    }

    /// Картинка лежит на нашем сервере (/api/mini/media/banners/…), адрес приходит относительный.
    var imageURL: URL? {
        URL(string: image, relativeTo: AppConfig.nativeAPIBase)?.absoluteURL
    }

    /// Картинка под тему: в тёмной — тёмная версия, если она есть, иначе светлая.
    func imageURL(dark: Bool) -> URL? {
        guard dark, let imageDark, !imageDark.isEmpty else { return imageURL }
        return URL(string: imageDark, relativeTo: AppConfig.nativeAPIBase)?.absoluteURL ?? imageURL
    }

    /// Картинка под тему и экран: на iPad — его версия, если администратор её добавил, иначе телефонная.
    func imageURL(dark: Bool, pad: Bool) -> URL? {
        guard pad, let imageIpad, !imageIpad.isEmpty else { return imageURL(dark: dark) }
        let path = dark ? (imageIpadDark.flatMap { $0.isEmpty ? nil : $0 } ?? imageIpad) : imageIpad
        return URL(string: path, relativeTo: AppConfig.nativeAPIBase)?.absoluteURL ?? imageURL(dark: dark)
    }

    var imageVariants: Set<URL> {
        Set([imageURL(dark: false, pad: false), imageURL(dark: true, pad: false),
             imageURL(dark: false, pad: true), imageURL(dark: true, pad: true)].compactMap { $0 })
    }

    /// Тёмная ли сейчас тема приложения: выбор в настройках или тема телефона.
    @MainActor
    static var prefersDark: Bool {
        switch AppearanceMode.current {
        case .dark: return true
        case .light: return false
        case .system: return UITraitCollection.current.userInterfaceStyle == .dark
        }
    }

    /// Открываем только обычные веб-ссылки.
    var linkURL: URL? {
        guard let url = URL(string: link),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url
    }
}

/// Ответ /api/ads и /api/ads/settings: выбор студента и баннеры (пусто, если реклама выключена).
struct AdsState: Decodable, Equatable {
    var adsOff: Bool
    var banners: [PromoBanner]
    /// Через сколько секунд центральный баннер переключается на следующий слот (/timerslot).
    var rotateSeconds: Int?
}

struct MaintenanceNotice: Decodable, Equatable {
    let title: String
    let message: String
    var scheduleWorks = true
}

struct SibsutisCredentials: Codable, Hashable {
    var login: String
    var password: String

    var isComplete: Bool {
        !login.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
