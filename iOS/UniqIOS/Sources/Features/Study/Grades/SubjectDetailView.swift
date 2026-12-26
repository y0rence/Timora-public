import SwiftUI

/// Страница предмета: средний балл, число оценок, виды работ и история с датами.
struct SubjectDetailView: View {
    let subject: SubjectSummary

    /// Виды работ и сколько оценок по каждому («Экзамен · 1», «Контрольная точка · 3»).
    private var workTypes: [(title: String, count: Int)] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for grade in subject.grades {
            let title = grade.controlType.trimmingCharacters(in: .whitespaces).isEmpty ? "Контроль" : grade.controlType
            if counts[title] == nil { order.append(title) }
            counts[title, default: 0] += 1
        }
        return order.map { ($0, counts[$0] ?? 0) }
    }

    private var lastDate: String? { subject.grades.map(\.date).first { !$0.isEmpty } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.top, Timora.Spacing.s)

                if workTypes.count > 1 {
                    TimoraSectionTitle(title: "Виды работ")
                        .padding(.top, Timora.Spacing.xl)
                        .padding(.bottom, Timora.Spacing.m)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: Timora.Spacing.s) {
                            ForEach(workTypes, id: \.title) { item in
                                Text("\(item.title) · \(item.count)")
                                    .font(Timora.Font.captionStrong)
                                    .foregroundStyle(Timora.Color.ink)
                                    .padding(.horizontal, Timora.Spacing.l)
                                    .frame(height: 30)
                                    .background(Timora.Color.surface, in: Capsule())
                                    .overlay(Capsule().strokeBorder(Timora.Color.border, lineWidth: 1))
                            }
                        }
                        .padding(.horizontal, Timora.Spacing.screen)
                    }
                    .padding(.horizontal, -Timora.Spacing.screen)
                }

                TimoraSectionTitle(title: "История оценок", trailing: "\(subject.count)")
                    .padding(.top, Timora.Spacing.xl)
                    .padding(.bottom, Timora.Spacing.m)

                if subject.grades.isEmpty {
                    TimoraEmptyState(
                        icon: "doc.text",
                        title: "Записей нет",
                        message: "По этому предмету пока нет выставленных оценок."
                    )
                } else {
                    VStack(spacing: Timora.Spacing.s + 1) {
                        ForEach(subject.grades) { grade in
                            GradeRow(grade: grade)
                        }
                    }
                }
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .timoraScreenBackground()
        .navigationTitle(Tr.subject(subject.name))
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Предмет, средний балл крупно и две цифры рядом: сколько оценок и когда была последняя.
    private var header: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            Text(Tr.subject(subject.name))
                .font(Timora.Font.cardTitle)
                .foregroundStyle(Timora.Color.onInk)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .lastTextBaseline, spacing: Timora.Spacing.xl) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Средний балл")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.onInk.opacity(0.7))
                    Text(subject.averageText)
                        .font(Timora.Font.metricLarge)
                        .foregroundStyle(Timora.Color.onInk)
                }
                metric(value: "\(subject.count)", title: TimoraPlural.grades(subject.count))
                if let lastDate { metric(value: lastDate, title: "последняя") }
                Spacer(minLength: 0)
            }
        }
        .padding(Timora.Spacing.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraInkCard()
        .accessibilityElement(children: .combine)
    }

    private func metric(value: String, title: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.onInk.opacity(0.7))
            Text(value)
                .font(Timora.Font.custom(18, .bold))
                .monospacedDigit()
                .foregroundStyle(Timora.Color.onInk)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

struct GradeRow: View {
    let grade: Grade

    var body: some View {
        HStack(spacing: Timora.Spacing.l) {
            VStack(alignment: .leading, spacing: 3.5) {
                Text(grade.controlType.isEmpty ? "Контроль" : grade.controlType)
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(2)
                HStack(spacing: Timora.Spacing.s) {
                    if !grade.date.isEmpty {
                        Text(grade.date)
                    }
                    if !grade.teacher.isEmpty {
                        Text(Tr.person(grade.teacher)).lineLimit(1)
                    }
                }
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkSecondary)
            }

            Spacer(minLength: Timora.Spacing.s)

            if grade.isPrivate {
                TimoraBadge(text: "ТАБЛИЦА", style: .neutral)
            }

            // Зачёт, незачёт и пересдача — отметки, а не числа: показываем бейджем.
            if let mark = grade.mark {
                TimoraBadge(text: mark.title.uppercased(), style: grade.markBadgeStyle)
            } else {
                Text(grade.displayValue)
                    .font(Timora.Font.custom(18.5, .bold))
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(minWidth: 30.5, alignment: .trailing)
            }
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
        .frame(minHeight: 59)
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
    }
}

extension Grade {
    /// Стиль бейджа отметки в истории оценок: зачёт — положительный результат, зелёный, как отличная оценка;
    /// незачёт, пересдача и неявка — красные долги; «не выставлено» — нейтрально.
    /// Отдельное свойство, а не выражение внутри View: так цвет проверяется тестом без отрисовки интерфейса.
    var markBadgeStyle: TimoraBadge.Style {
        guard let mark else { return .neutral }
        return mark.isPositive ? .positive : mark.isNegative ? .critical : .neutral
    }
}
