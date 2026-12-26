import Foundation

/// Шкала оценок. В СибГУТИ основная — трёхбалльная: 2 лучшая, 0 худшая.
/// Пятибалльная встречается в старых ведомостях и у части дисциплин, поэтому
/// шкалу определяем по набору оценок студента, а не по отдельному значению:
/// иначе «2» из СибГУТИ (отлично) прочиталось бы как «неуд» пятибалльной.
enum GradeScale: Equatable {
    /// 0 / 1 / 2, где 2 — высшая.
    case sibsutis
    /// 2…5, где 5 — высшая.
    case fivePoint

    var maximum: Double { self == .sibsutis ? 2 : 5 }

    /// Порог, ниже которого оценка считается неудовлетворительной.
    var failingThreshold: Double { self == .sibsutis ? 1 : 3 }

    /// Определяет шкалу по всем числовым оценкам: если хоть одна выше 2 — пятибалльная.
    static func detect(from grades: [Grade]) -> GradeScale {
        let numbers = grades.compactMap { Grade.rawNumber($0) }
        guard !numbers.isEmpty else { return .sibsutis }
        return numbers.contains(where: { $0 > 2 }) ? .fivePoint : .sibsutis
    }

    /// Человеческое название оценки.
    func title(for value: Double) -> String {
        switch self {
        case .sibsutis:
            switch Int(value.rounded()) {
            case 2: return "отлично"
            case 1: return "удовлетворительно"
            default: return "неудовлетворительно"
            }
        case .fivePoint:
            switch Int(value.rounded()) {
            case 5: return "отлично"
            case 4: return "хорошо"
            case 3: return "удовлетворительно"
            default: return "неудовлетворительно"
            }
        }
    }
}

/// Отметка, которая не является числом. Зачёт — положительная: в среднем даёт высший балл шкалы
/// (`Grade.numericValue`). Незачёт, пересдача, неявка — долги, в среднее не входят.
enum GradeMark: String, Equatable {
    case passed          // зачтено
    case failed          // не зачтено
    case retake          // пересдача
    case absent          // неявка
    case inProgress      // не выставлено

    var title: String {
        switch self {
        case .passed: return "Зачтено"
        case .failed: return "Не зачтено"
        case .retake: return "Пересдача"
        case .absent: return "Неявка"
        case .inProgress: return "Не выставлено"
        }
    }

    var shortTitle: String {
        switch self {
        case .passed: return "зач."
        case .failed: return "незач."
        case .retake: return "пересд."
        case .absent: return "н/я"
        case .inProgress: return "—"
        }
    }

    /// Хорошая ли это отметка — для цвета бейджа.
    var isPositive: Bool { self == .passed }
    var isNegative: Bool { self == .failed || self == .retake || self == .absent }

    /// Сначала провалы: «неявка на зачёт» или «пересдача зачёта» — не зачёт, хотя слово «зачёт» в них есть.
    /// Зачёт — отметка, которая начинается словом «зач» («зачёт», «зачтено», «зач.», «зачт.»): «зачтено (пересдача)» —
    /// сдано, а «пересдача зачёта» — нет. Та же проверка — в мини-аппе (`isPassMark`).
    static func detect(_ value: String) -> GradeMark? {
        let text = value.lowercased().replacingOccurrences(of: "ё", with: "е")
        if text.contains("не зач") || text.contains("незач") { return .failed }
        if text.contains("неявк") || text.contains("н/я") || text.contains("не явил") { return .absent }
        let notPassed = text.range(of: #"не\s*(сдал|сдан|принят|допущ)"#, options: .regularExpression) != nil
        if !notPassed, text.range(of: #"^[^а-яa-z]*зач"#, options: .regularExpression) != nil { return .passed }
        if text.contains("пересд") || notPassed { return .retake }
        if text.isEmpty || text == "-" || text == "—" { return .inProgress }
        return nil
    }
}
