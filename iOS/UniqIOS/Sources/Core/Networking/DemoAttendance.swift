import Foundation

/// Демо-ответы посещаемости (как dev.js у мини-аппа): в Debug по флагу
/// `xcrun simctl launch <устройство> ru.timora.ios -timora.demoAttendance YES`, в релизе — только у демо-аккаунта
/// для проверки App Store (`ReviewDemo`).
/// Настоящий сервер при этом не трогаем — заявки и отметки не уходят реальным людям.
enum DemoAttendance {
    static var isOn: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "timora.demoAttendance") { return true }
        #endif
        return ReviewDemo.isActive
    }

    private static var marks: [String: String] = [:]
    private static var checkedIn: Set<Int> = []
    private static var mode = "tap"
    private static var scheme = "plus_minus"
    private static var radius = 75
    private static var tracked: [Int: Bool] = [:]
    private static var subjectModes: [Int: String] = [:]
    private static var decided: Set<String> = []

    private static let roster: [[String: Any]] = [
        ["id": 1, "fullName": "Иванов Иван Иванович", "subgroup": "Подгруппа 1", "linked": true, "badge": "gold"],
        ["id": 2, "fullName": "Петров Пётр Петрович", "subgroup": "Подгруппа 1", "linked": true, "badge": "blue"],
        ["id": 3, "fullName": "Сидорова Анна Сергеевна", "subgroup": "Подгруппа 2", "linked": false, "badge": "none"],
        ["id": 4, "fullName": "Кузнецов Олег Ильич", "subgroup": "Подгруппа 2", "linked": false, "badge": "none"],
        ["id": 5, "fullName": "Орлова Мария Андреевна", "subgroup": "", "linked": true, "badge": "blue"],
    ]

    private static let subjects: [(id: Int, name: String, type: String, subgroup: String, held: Int, total: Int)] = [
        (11, "Программирование на Python", "Лабораторные работы", "Подгруппа 1", 4, 16),
        (12, "Программирование на Python", "Лабораторные работы", "Подгруппа 2", 4, 16),
        (13, "Управление проектами", "Лекционные занятия", "", 5, 17),
    ]

    static func answer(_ path: String, _ body: [String: Any]) -> Data? {
        let today = NSKDate.key(.timoraNow)
        let object: Any?
        switch path {
        case "roles", "roles/settings", "roles/apply":
            object = ["available": true, "number": 1042, "enabled": true, "consent": true, "badge": "gold",
                      "verified": true, "role": "starosta", "request": "", "lastName": "Иванов", "firstName": "Иван",
                      "middleName": "Иванович", "group": "ИП-514", "approvers": 1, "supportUrl": "https://t.me/timora_support"]
        case "roles/group", "roles/decide":
            if path == "roles/decide", let user = body["userId"] as? String { decided.insert(user) }
            let requests = [["userId": "u-2", "number": 1043, "fullName": "Смирнов Алексей Павлович", "role": "student",
                             "badge": "none", "request": "student", "inRoster": false],
                            ["userId": "u-3", "number": 1044, "fullName": "Сидорова Анна Сергеевна", "role": "student",
                             "badge": "none", "request": "student", "inRoster": true, "duplicate": true]]
                .filter { !decided.contains($0["userId"] as? String ?? "") }
            object = ["group": "ИП-514", "role": "starosta", "requests": requests, "members": [
                ["userId": "u-1", "number": 1042, "fullName": "Иванов Иван Иванович", "role": "starosta", "badge": "gold", "self": true],
                ["userId": "u-5", "number": 1047, "fullName": "Орлова Мария Андреевна", "role": "deputy", "badge": "gold"],
                ["userId": "u-4", "number": 1045, "fullName": "Петров Пётр Петрович", "role": "student", "badge": "blue"],
            ]]
        case "att/overview", "att/settings", "att/deputy", "att/roster/save", "att/roster/student":
            if let value = body["mode"] as? String { mode = value }
            if let value = body["scheme"] as? String { scheme = value }
            if let value = body["radius"] as? Int { radius = value }
            if let id = body["subjectId"] as? Int, let value = body["tracked"] as? Bool { tracked[id] = value }
            if let id = body["subjectId"] as? Int, let value = body["subjectMode"] as? String { subjectModes[id] = value }
            object = overview(today: today, counts: path == "att/roster/save" ? ["added": 2, "updated": 3, "removed": 0] : [:])
        case "att/roster/preview":
            object = ["rows": [["fullName": "Новиков Никита Олегович", "subgroup": "Подгруппа 1"],
                               ["fullName": "Смирнова Ольга Игоревна", "subgroup": "Подгруппа 2"]],
                      "skipped": ["Список группы ИП-514"], "subgroups": ["Подгруппа 1": 1, "Подгруппа 2": 1]]
        case "att/journal", "att/mark", "att/column":
            let id = body["subjectId"] as? Int ?? 11
            if path == "att/mark", let date = body["date"] as? String, let student = body["studentId"] as? Int {
                marks["\(id)|\(date)|\(student)"] = body["status"] as? String ?? ""
                object = ["status": body["status"] as? String ?? "", "percent": 75]
            } else {
                if path == "att/column", let date = body["date"] as? String {
                    for person in roster {
                        let key = "\(id)|\(date)|\(person["id"] as? Int ?? 0)"
                        if marks[key] == nil { marks[key] = "present" }
                    }
                }
                object = journal(id)
            }
        case "att/me":
            let status = checkedIn.contains(13) ? "present" : ""
            object = ["state": "ok", "group": "ИП-514", "classes": [
                ["subjectId": 13, "name": "Управление проектами", "type": "Лекционные занятия", "subgroup": "", "date": today,
                 "start": "13:45", "end": "15:20", "mode": "geo", "room": "а.609 (К.1)", "place": "корпусов на Кирова, 86",
                 "radius": radius, "opens": "\(today)T00:00", "closes": "\(today)T23:59", "status": status],
            ]]
        case "att/checkin":
            checkedIn.insert(body["subjectId"] as? Int ?? 0)
            object = ["status": "present"]
        case "att/my":
            object = ["state": "ok", "group": "ИП-514", "scheme": scheme, "subjects": [
                ["subjectId": 11, "discipline": "Программирование на Python", "type": "Лабораторные работы", "subgroup": "Подгруппа 1",
                 "held": 4, "total": 16, "present": 3, "absent": 1, "excused": 0, "percent": 75,
                 "classes": [["date": "2026-09-02", "status": "present"], ["date": "2026-09-09", "status": "absent"],
                             ["date": "2026-09-16", "status": "present"], ["date": "2026-09-23", "status": "present"]]],
                ["subjectId": 13, "discipline": "Управление проектами", "type": "Лекционные занятия", "subgroup": "",
                 "held": 5, "total": 17, "present": 3, "absent": 2, "excused": 0, "percent": 60, "classes": []],
            ]]
        case "att/code":
            let now = Int(Date().timeIntervalSince1970)
            object = ["code": String(format: "%04d", (now / 30 * 7919) % 10000), "secondsLeft": 30 - now % 30, "period": 30,
                      "present": 7, "total": 21, "open": true, "closes": "\(today)T14:05"]
        default:
            object = nil
        }
        return object.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
    }

    private static func overview(today: String, counts: [String: Int]) -> [String: Any] {
        [
            "group": "ИП-514", "role": "starosta", "isStarosta": true, "scheme": scheme, "mode": mode, "radius": radius,
            "radii": [50, 75, 100], "counts": counts,
            "schemes": ["plus_minus": "+ был, − не был", "n": "«н» у отсутствующих", "check": "✓ у присутствующих"],
            "modes": ["tap": "Просто отметиться", "code": "Код в аудитории", "geo": "По геолокации",
                      "geo_code": "Геолокация и код", "starosta": "Отмечает только староста"],
            "today": [["subjectId": 13, "discipline": "Управление проектами", "type": "Лекционные занятия", "subgroup": "",
                       "date": today, "start": "13:45", "end": "15:20", "mode": subjectModes[13].flatMap { $0.isEmpty ? nil : $0 } ?? "code",
                       "open": true, "opens": "\(today)T13:35", "closes": "\(today)T14:05", "present": 7, "total": 21]],
            "subjects": subjects.map { subject in
                ["id": subject.id, "discipline": subject.name, "type": subject.type, "subgroup": subject.subgroup,
                 "tracked": tracked[subject.id] ?? true, "mode": subjectModes[subject.id] ?? "", "held": subject.held,
                 "total": subject.total] as [String: Any]
            },
            "roster": roster, "members": [], "subgroups": ["Подгруппа 1", "Подгруппа 2"],
        ]
    }

    private static func journal(_ id: Int) -> [String: Any] {
        let subject = subjects.first { $0.id == id } ?? subjects[0]
        let dates = ["2026-09-02", "2026-09-09", "2026-09-16", "2026-09-23"].prefix(subject.held)
        let students = roster.filter { subject.subgroup.isEmpty || ($0["subgroup"] as? String ?? "").isEmpty
            || $0["subgroup"] as? String == subject.subgroup }
        return [
            "subject": ["id": subject.id, "discipline": subject.name, "type": subject.type, "subgroup": subject.subgroup,
                        "tracked": true, "mode": subjectModes[id] ?? ""],
            "scheme": scheme, "upcoming": subject.total - subject.held,
            "columns": dates.map { ["date": $0, "start": subject.type.hasPrefix("Лек") ? "13:45" : "10:15"] },
            "students": students.map { person -> [String: Any] in
                let pid = person["id"] as? Int ?? 0
                let row = dates.enumerated().map { index, date in
                    marks["\(id)|\(date)|\(pid)"] ?? ((pid + index) % 4 == 0 ? "absent" : "present")
                }
                let via = row.enumerated().map { index, mark in mark == "present" && (pid + index) % 3 == 0 ? "geo:\(20 + pid * 7)" : "" }
                let present = row.filter { $0 == "present" }.count, absent = row.filter { $0 == "absent" }.count
                return ["id": pid, "fullName": person["fullName"] ?? "", "subgroup": person["subgroup"] ?? "", "marks": row,
                        "via": via, "percent": present + absent > 0 ? present * 100 / (present + absent) : NSNull()]
            },
        ]
    }
}
