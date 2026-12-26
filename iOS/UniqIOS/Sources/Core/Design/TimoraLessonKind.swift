import SwiftUI

/// Тип занятия по тексту вуза («Лекция», «Практические занятия», «Лабораторная»…): по нему пара
/// получает цветной маркер. Тот же смысл, что у `kind` на сервере (schedule_normalize.py).
enum LessonKind: String, CaseIterable {
    case lecture, practice, lab, exam, other

    init(type: String) {
        let text = type.lowercased().replacingOccurrences(of: "ё", with: "е")
        if ["экзам", "зачет", "консультац", "пересдач"].contains(where: text.contains) {
            self = .exam
        } else if text.contains("лаб") {
            self = .lab
        } else if text.contains("лекц") || text == "л" || text == "лек" {
            self = .lecture
        } else if ["практ", "семинар", "пр.", "упражн"].contains(where: text.contains) || text == "пр" {
            self = .practice
        } else {
            self = .other
        }
    }

    var tint: Color {
        switch self {
        case .lecture: return Timora.Color.lessonLecture
        case .practice: return Timora.Color.lessonPractice
        case .lab: return Timora.Color.lessonLab
        case .exam: return Timora.Color.lessonExam
        case .other: return Timora.Color.lessonOther
        }
    }

    var title: String {
        switch self {
        case .lecture: return "Лекция"
        case .practice: return "Практика"
        case .lab: return "Лабораторная"
        case .exam: return "Контроль"
        case .other: return "Занятие"
        }
    }
}

extension Lesson {
    var kind: LessonKind { LessonKind(type: type) }
}

/// Цветная вертикальная черта типа занятия — слева у карточки пары.
struct LessonKindMarker: View {
    let kind: LessonKind
    var width: CGFloat = 3.5

    var body: some View {
        Capsule()
            .fill(kind.tint)
            .frame(width: width)
            .accessibilityHidden(true)
    }
}

/// Подпись «Лекция» с цветной точкой — для сводки типов и подробностей пары.
struct LessonKindChip: View {
    let kind: LessonKind
    var text: String?

    var body: some View {
        HStack(spacing: Timora.Spacing.xs + 1) {
            Circle().fill(kind.tint).frame(width: 7, height: 7)
            Text(text ?? kind.title)
                .font(Timora.Font.captionStrong)
                .foregroundStyle(Timora.Color.ink)
        }
        .padding(.horizontal, Timora.Spacing.m - 1)
        .frame(height: 24)
        .background(kind.tint.opacity(0.12))
        .clipShape(Capsule())
    }
}
