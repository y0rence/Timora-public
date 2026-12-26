import SwiftUI

/// Помещение на плане этажа.
struct PlanRoom: Identifiable, Hashable {
    enum Kind { case classroom, service, hall }
    let id: Int
    let label: String
    let rect: CGRect

    var isStairs: Bool { label == "Лестница" }

    var kind: Kind {
        if label.isEmpty { return .service }
        if label.first?.isNumber == true { return .classroom }
        let hall = ["Фойе", "Холл", "Вестибюль", "Переход", "Балкон", "2-ой свет"]
        return hall.contains(label) ? .hall : .service
    }
}

/// План одного этажа: комнаты, коридоры и лестницы в условных единицах.
struct FloorPlan: Identifiable {
    let building: Int
    let floor: Int
    let size: CGSize
    let corridors: [[CGPoint]]
    let rooms: [PlanRoom]
    let stairs: [CGPoint]
    var id: String { "\(building)-\(floor)" }
}

/// Где аудитория: этаж плана и сама комната (если подпись нашлась).
struct RoomLocation {
    let plan: FloorPlan
    let room: PlanRoom?
}

enum CampusPlans {
    /// Планы разобраны из `CampusPlansData` один раз.
    static let all: [FloorPlan] = parse(CampusPlansData.raw)

    static func buildings() -> [Int] { Array(Set(all.map(\.building))).sorted() }

    static func floors(of building: Int) -> [FloorPlan] {
        all.filter { $0.building == building }.sorted { $0.floor < $1.floor }
    }

    static func plan(building: Int, floor: Int) -> FloorPlan? {
        all.first { $0.building == building && $0.floor == floor }
    }

    /// «а.422 (К.5)» → аудитория «422» и корпус 5. Корпус может отсутствовать.
    static func parse(room text: String) -> (room: String, building: Int?)? {
        let lower = text.lowercased()
        var building: Int?
        if let match = lower.range(of: #"к\.?\s*(\d+)"#, options: .regularExpression) {
            let digits = lower[match].filter(\.isNumber)
            building = Int(digits)
        }
        var cleaned = lower
        if let paren = cleaned.range(of: #"\(.*?\)"#, options: .regularExpression) {
            cleaned.removeSubrange(paren)
        }
        guard let match = cleaned.range(of: #"\d+[а-яa]?"#, options: .regularExpression) else { return nil }
        let room = normalize(String(cleaned[match]))
        return room.isEmpty ? nil : (room, building)
    }

    static func normalize(_ label: String) -> String {
        label.lowercased().replacingOccurrences(of: "a", with: "а").trimmingCharacters(in: .whitespaces)
    }

    /// Этаж по номеру аудитории: в К.1 нумерация со сдвигом (2хх на первом этаже), в К.3 и К.5 первая цифра = этаж.
    static func guessedFloor(room: String, building: Int) -> Int? {
        guard let number = Int(room.prefix { $0.isNumber }), number >= 100 else { return nil }
        let hundreds = number / 100
        return building == 1 ? hundreds - 1 : hundreds
    }

    /// Находит аудиторию на планах. Если подпись не размечена, возвращает хотя бы этаж по номеру.
    static func locate(_ text: String) -> RoomLocation? {
        guard let (room, building) = parse(room: text) else { return nil }
        let pool = all.filter { building == nil || $0.building == building }
        var hits: [(FloorPlan, PlanRoom)] = []
        for plan in pool {
            for candidate in plan.rooms where normalize(candidate.label) == room { hits.append((plan, candidate)) }
        }
        if hits.count > 1, let building, let floor = guessedFloor(room: room, building: building),
           let preferred = hits.first(where: { $0.0.floor == floor }) {
            return RoomLocation(plan: preferred.0, room: preferred.1)
        }
        if let first = hits.first { return RoomLocation(plan: first.0, room: first.1) }
        if let building, let floor = guessedFloor(room: room, building: building),
           let plan = plan(building: building, floor: floor) {
            return RoomLocation(plan: plan, room: nil)
        }
        return nil
    }

    /// Есть ли у аудитории план (хотя бы корпус из тех, что размечены).
    static func hasPlan(for text: String) -> Bool { locate(text) != nil }

    // MARK: разбор

    private static func parse(_ raw: String) -> [FloorPlan] {
        var plans: [FloorPlan] = []
        var header: (b: Int, f: Int, w: Double, h: Double)?
        var corridors: [[CGPoint]] = []
        var rooms: [PlanRoom] = []
        var stairs: [CGPoint] = []

        func flush() {
            if let header {
                plans.append(FloorPlan(building: header.b, floor: header.f,
                                       size: CGSize(width: header.w, height: header.h),
                                       corridors: corridors, rooms: rooms, stairs: stairs))
            }
            corridors = []; rooms = []; stairs = []
        }

        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            switch parts.first {
            case "F" where parts.count >= 5:
                flush()
                header = (Int(parts[1]) ?? 0, Int(parts[2]) ?? 0, Double(parts[3]) ?? 1, Double(parts[4]) ?? 1)
            case "C" where parts.count >= 2:
                let points = parts[1].split(separator: " ").compactMap { pair -> CGPoint? in
                    let xy = pair.split(separator: ",")
                    guard xy.count == 2, let x = Double(xy[0]), let y = Double(xy[1]) else { return nil }
                    return CGPoint(x: x, y: y)
                }
                if points.count >= 3 { corridors.append(points) }
            case "R" where parts.count >= 6:
                // Лифтов в корпусах нет: помещения «Лифты» из распознанных планов пропускаем.
                if let x = Double(parts[2]), let y = Double(parts[3]), let w = Double(parts[4]), let h = Double(parts[5]) {
                    if parts[1] == "Лифты" { break }
                    let label = parts[1]
                    rooms.append(PlanRoom(id: rooms.count, label: label, rect: CGRect(x: x, y: y, width: w, height: h)))
                }
            case "S" where parts.count >= 3:
                if let x = Double(parts[1]), let y = Double(parts[2]) { stairs.append(CGPoint(x: x, y: y)) }
            default: break
            }
        }
        flush()
        return plans
    }
}
