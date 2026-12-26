// Прежний дизайн (6.5, ветка ios-6.5-baseline): копия экрана для переключателя «Дизайн» в профиле.
// Сгенерирована из коммита feeb30d — не править вручную; новый дизайн живёт в одноимённых файлах без суффикса Legacy.
import SwiftUI

/// История оценок по конкретному предмету.
struct SubjectDetailViewLegacy: View {
    let subject: SubjectSummary

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.top, Timora.Spacing.s)

                TimoraSectionTitle(title: "История оценок", trailing: "\(subject.count)")
                    .padding(.top, Timora.Spacing.xxl)
                    .padding(.bottom, Timora.Spacing.m)

                if subject.grades.isEmpty {
                    TimoraEmptyState(
                        icon: "doc.text",
                        title: "Записей нет",
                        message: "По этому предмету пока нет выставленных оценок."
                    )
                } else {
                    VStack(spacing: Timora.Spacing.m) {
                        ForEach(subject.grades) { grade in
                            GradeRowLegacy(grade: grade)
                        }
                    }
                }
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .timoraScreenBackground()
        .navigationTitle(subject.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            TimoraOverline(text: "Средний балл по предмету")
            HStack(alignment: .firstTextBaseline, spacing: Timora.Spacing.m) {
                Text(subject.averageText)
                    .font(Timora.Font.metric)
                    .foregroundStyle(Timora.Color.ink)
                Text("\(subject.count) \(TimoraPlural.grades(subject.count))")
                    .font(Timora.Font.callout)
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            Text(Tr.subject(subject.name))
                .font(Timora.Font.callout)
                .foregroundStyle(Timora.Color.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Timora.Spacing.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.hero, shadow: true)
    }
}

struct GradeRowLegacy: View {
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
                TimoraBadge(
                    text: mark.title.uppercased(),
                    style: mark.isPositive ? .positive : mark.isNegative ? .critical : .neutral
                )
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
