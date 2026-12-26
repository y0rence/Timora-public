import Foundation

/// «Окно» — свободный промежуток между парами в один и тот же день.
///
/// Перерыв до 50 минут — просто большая перемена; окно появляется, когда
/// в сетке пропущена целая пара и до следующей остаётся больше 50 минут.
struct ScheduleWindow: Identifiable, Hashable {
    let id: UUID
    let start: String
    let end: String
    let minutes: Int
    let precedingLessonID: UUID?

    init(id: UUID = UUID(), start: String, end: String, minutes: Int, precedingLessonID: UUID? = nil) {
        self.id = id
        self.start = start
        self.end = end
        self.minutes = minutes
        self.precedingLessonID = precedingLessonID
    }

    /// «1 ч 40 мин», «45 мин» — для показа в карточке.
    var durationTitle: String {
        let hours = minutes / 60
        let rest = minutes % 60
        if hours > 0 && rest > 0 { return "\(hours) ч \(rest) мин" }
        if hours > 0 { return "\(hours) ч" }
        return "\(rest) мин"
    }
}

enum ScheduleWindows {
    /// Перерыв до 50 минут включительно — это большая перемена, а не окно.
    /// Окном считается только промежуток длиннее: так выглядит пропущенная пара.
    static let minimumMinutes = 50

    /// Минуты от начала суток для строки вида «09:50». nil — если формат неожиданный.
    static func minutes(from time: String) -> Int? {
        let parts = time.split(separator: ":")
        guard parts.count == 2,
              let hours = Int(parts[0]), let mins = Int(parts[1]),
              (0...23).contains(hours), (0...59).contains(mins) else { return nil }
        return hours * 60 + mins
    }

    /// Окна между парами. Пары сортируются по времени начала, поэтому порядок
    /// в исходном массиве не важен.
    static func between(_ lessons: [Lesson]) -> [ScheduleWindow] {
        let ordered = lessons
            .compactMap { lesson -> (Lesson, Int, Int)? in
                guard let from = minutes(from: lesson.start),
                      let to = minutes(from: lesson.end), to > from else { return nil }
                return (lesson, from, to)
            }
            .sorted { $0.1 < $1.1 }

        guard var occupied = ordered.first else { return [] }
        var result: [ScheduleWindow] = []
        for next in ordered.dropFirst() {
            let gap = next.1 - occupied.2
            if gap > minimumMinutes {
                result.append(ScheduleWindow(start: occupied.0.end, end: next.0.start,
                                             minutes: gap, precedingLessonID: occupied.0.id))
            }
            if next.2 >= occupied.2 { occupied = next }
        }
        return result
    }

    /// Окно, которое идёт сразу после указанной пары (для вставки в список).
    static func window(after lesson: Lesson, in lessons: [Lesson]) -> ScheduleWindow? {
        between(lessons).first { $0.precedingLessonID == lesson.id }
    }

    /// Суммарно свободного времени за день — для сводки на главной.
    static func totalMinutes(_ lessons: [Lesson]) -> Int {
        between(lessons).reduce(0) { $0 + $1.minutes }
    }
}
