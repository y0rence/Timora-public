#if DEBUG
import Foundation

/// Режим съёмки скриншотов и видео для App Store. Только в Debug-сборке:
/// `xcrun simctl launch <устройство> ru.timora.ios -timora.screenshots YES -timora.fakeNow "2026-09-30 10:32"`.
/// Оценки, сессия и справки — вымышленные (те же, что у демо-аккаунта `ReviewDemo`) и не уходят на сервер,
/// реклама скрыта, ЭИОС «подключён» без настоящего пароля. С 20.10.2026 и вуз, группа, расписание и преподаватели —
/// вымышленные («Демо-университет», «ИТ-101»): на скриншотах нет настоящих вузов, студентов и преподавателей.
/// Язык кадров — `-timora.language en|kk|be|hi|zh` (подписи и интерфейс на одном языке).
enum DemoScreenshots {
    static var isOn: Bool { UserDefaults.standard.bool(forKey: "timora.screenshots") }

    static let credentials = SibsutisCredentials(login: "student@sibsutis.ru", password: "screenshots")

    static var grades: [Grade] { ReviewDemo.grades }
    static var exams: [Exam] { ReviewDemo.exams }
    static var certificates: [CertificateRequest] { ReviewDemo.certificates }

    // MARK: Вымышленные места на карте (координаты — рядом с центром города, названия и адреса выдуманы)

    static let places: [CampusPlace] = [
        CampusPlace(id: "demo-1", name: "Главный корпус", shortName: "Корпус 1", type: .building,
                    address: "Учебная улица, 1", latitude: 55.0302, longitude: 82.9204, workingHours: "08:00–20:00"),
        CampusPlace(id: "demo-2", name: "Корпус «Север»", shortName: "Корпус 2", type: .building,
                    address: "Учебная улица, 14", latitude: 55.0341, longitude: 82.9262, workingHours: "08:00–20:00"),
        CampusPlace(id: "demo-3", name: "Корпус «Юг»", shortName: "Корпус 3", type: .building,
                    address: "Студенческий проспект, 5", latitude: 55.0259, longitude: 82.9151, workingHours: "08:00–20:00"),
        CampusPlace(id: "demo-4", name: "Общежитие №1", shortName: "Общежитие 1", type: .dormitory,
                    address: "Студенческая улица, 3", latitude: 55.0328, longitude: 82.9120),
        CampusPlace(id: "demo-5", name: "Общежитие №2", shortName: "Общежитие 2", type: .dormitory,
                    address: "Студенческая улица, 9", latitude: 55.0273, longitude: 82.9279),
        CampusPlace(id: "demo-6", name: "Научная библиотека", shortName: "Библиотека", type: .library,
                    address: "Учебная улица, 7", latitude: 55.0318, longitude: 82.9238, workingHours: "09:00–19:00"),
        CampusPlace(id: "demo-7", name: "Студенческая столовая", shortName: "Столовая", type: .food,
                    address: "Учебная улица, 3", latitude: 55.0291, longitude: 82.9226, workingHours: "09:00–17:00"),
        CampusPlace(id: "demo-8", name: "Медицинский пункт", shortName: "Медпункт", type: .medicalCenter,
                    address: "Учебная улица, 2", latitude: 55.0309, longitude: 82.9187, workingHours: "09:00–16:00"),
    ]

    // MARK: Вымышленный вуз, группа и расписание

    static let institutionID = "demo"
    static let groupName = "ИТ-101"

    static let institution = AcademicInstitution(
        id: institutionID, title: "Демо-университет", subtitle: "Вымышленные данные для демонстрации", city: "Демо-город",
        isEnabled: true, features: ["schedule", "exams", "teachers", "groups", "grades", "certificates"], logoPath: "")

    static let groups = [StudyGroup(name: groupName, institute: "ИТ", course: 3, speciality: nil),
                         StudyGroup(name: "ИТ-102", institute: "ИТ", course: 3, speciality: nil),
                         StudyGroup(name: "ЭК-201", institute: "ЭК", course: 2, speciality: nil)]

    private static let teachersList = ["Соколов А. В.", "Лебедева О. Н.", "Морозов Д. С.", "Васильева Е. И.", "Орлов П. К.", "Кравец Т. Ю."]

    static var teachers: [Teacher] {
        [Teacher(name: "Соколов А. В.", subjects: ["Объектно-ориентированное программирование"], email: ""),
         Teacher(name: "Лебедева О. Н.", subjects: ["Математика"], email: ""),
         Teacher(name: "Морозов Д. С.", subjects: ["Математическая логика и теория алгоритмов"], email: ""),
         Teacher(name: "Орлов П. К.", subjects: ["Физика"], email: "")]
    }

    private static func lesson(_ start: String, _ end: String, _ name: String, _ type: String, _ teacher: String, _ room: String,
                               parts: [LessonPart]? = nil) -> Lesson {
        Lesson(start: start, end: end, name: name, type: type, teachers: parts == nil ? [teacher] : [], room: room, subgroups: parts)
    }

    /// Расписание одной недели: понедельник … суббота. Есть подгруппы и «окно» между парами — как в настоящем.
    static func lessons(on day: Date) -> [Lesson] {
        let lecture = "Лекционные занятия", practice = "Практические занятия", lab = "Лабораторные работы"
        switch (Calendar.current.component(.weekday, from: day) + 5) % 7 {      // 0 — понедельник
        case 0: return [lesson("09:50", "11:25", "Математика", lecture, "Лебедева О. Н.", "а.201 (К.1)"),
                        lesson("11:40", "13:15", "Физика", practice, "Орлов П. К.", "а.114 (К.2)"),
                        lesson("13:45", "15:20", "Иностранный язык", practice, "Кравец Т. Ю.", "а.305 (К.1)")]
        case 1: return [lesson("11:40", "13:15", "История России", lecture, "Васильева Е. И.", "а.101 (К.1)"),
                        lesson("13:45", "15:20", "Базы данных", lab, "Морозов Д. С.", "а.410 (К.3)")]
        case 2: return [lesson("09:50", "11:25", "Объектно-ориентированное программирование", practice, "",
                               "а.422 (К.5) / а.419 (К.1)",
                               parts: [LessonPart(subgroup: "Подгруппа 1", teachers: ["Соколов А. В."], room: "а.422 (К.5)"),
                                       LessonPart(subgroup: "Подгруппа 2", teachers: ["Морозов Д. С."], room: "а.419 (К.1)")]),
                        lesson("13:45", "15:20", "Математика", lecture, "Лебедева О. Н.", "а.218 (К.1)"),
                        lesson("15:35", "17:10", "Математическая логика и теория алгоритмов", lecture, "Морозов Д. С.", "а.210 (К.1)"),
                        lesson("17:25", "19:00", "Объектно-ориентированное программирование", lecture, "Соколов А. В.", "а.210 (К.1)")]
        case 3: return [lesson("09:50", "11:25", "Физика", lecture, "Орлов П. К.", "а.114 (К.2)"),
                        lesson("11:40", "13:15", "Базы данных", lecture, "Морозов Д. С.", "а.201 (К.1)"),
                        lesson("13:45", "15:20", "Иностранный язык", practice, "Кравец Т. Ю.", "а.305 (К.1)")]
        case 4: return [lesson("11:40", "13:15", "Математика", practice, "Лебедева О. Н.", "а.218 (К.1)"),
                        lesson("13:45", "15:20", "Объектно-ориентированное программирование", lab, "Соколов А. В.", "а.422 (К.5)")]
        case 5: return [lesson("09:50", "11:25", "Физика", lab, "Орлов П. К.", "а.108 (К.2)")]
        default: return []
        }
    }
}
#endif
