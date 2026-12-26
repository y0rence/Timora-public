import SwiftUI

/// Полная информация о событии сессии: название целиком, тип, дата, время, аудитория, преподаватель и сколько осталось.
/// В списке название ограничено двумя строками — здесь оно показано полностью.
struct DeadlineDetailSheet: View {
    let exam: Exam
    @Environment(\.dismiss) private var dismiss

    private var entry: DeadlineEntry { .exam(exam) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Timora.Spacing.l) {
                    HStack(spacing: Timora.Spacing.s) {
                        Circle().fill(entry.accent).frame(width: 8, height: 8)
                        Text(exam.kindTitle)
                            .font(Timora.Font.captionStrong)
                            .foregroundStyle(Timora.Color.inkSecondary)
                    }
                    Text(Tr.subject(exam.discipline))
                        .font(Timora.Font.title)
                        .foregroundStyle(Timora.Color.ink)
                        .fixedSize(horizontal: false, vertical: true)

                    if let change = exam.changeTitle {
                        TimoraBadge(text: change, style: .neutral)
                    } else if let text = exam.daysRemainingText {
                        Text(text.capitalizedFirst)
                            .font(Timora.Font.calloutStrong)
                            .foregroundStyle(entry.urgencyTint)
                            .padding(.horizontal, Timora.Spacing.m)
                            .frame(height: 30)
                            .background(entry.urgencyTint.opacity(0.14), in: Capsule())
                    }

                    VStack(spacing: 0) {
                        row("calendar", exam.date, "Дата")
                        if !exam.time.isEmpty {
                            divider
                            row("clock", exam.time, "Время начала")
                        }
                        if !exam.end.isEmpty {
                            divider
                            row("clock", exam.end, "Время окончания")
                        }
                        if !exam.room.isEmpty { divider; row("mappin.and.ellipse", "ауд. \(exam.room)", "Аудитория") }
                        if !exam.teacher.isEmpty { divider; row("person", Tr.person(exam.teacher), "Преподаватель") }
                    }
                    .timoraCard(radius: Timora.Radius.medium)
                }
                .padding(.horizontal, Timora.Spacing.xl)
                .padding(.vertical, Timora.Spacing.l)
            }
            .timoraScreenBackground()
            .navigationTitle("Событие сессии")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
            }
        }
    }

    private var divider: some View {
        Rectangle().fill(Timora.Color.border).frame(height: 1).padding(.leading, 58)
    }

    private func row(_ icon: String, _ title: String, _ subtitle: String) -> some View {
        HStack(spacing: Timora.Spacing.m) {
            Image(systemName: icon)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Timora.Color.ink)
                .frame(width: 34, height: 34)
                .background(Timora.Color.surfaceMuted, in: RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
        .accessibilityElement(children: .combine)
    }
}

/// Нажатие на карточку: лёгкое уменьшение до 98 % и мягкое возвращение.
struct TimoraPressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == TimoraPressableStyle {
    static var timoraPressable: TimoraPressableStyle { TimoraPressableStyle() }
}
