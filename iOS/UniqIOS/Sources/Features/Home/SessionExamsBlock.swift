import SwiftUI

/// Зимняя сессия на главной: с 22 декабря по 30 января включительно.
enum SessionWindow {
    /// Сессия ли сейчас — по местному календарю.
    static func isSession(_ date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.month, .day], from: date)
        switch (parts.month, parts.day) {
        case (12, let day?): return day >= 22
        case (1, let day?): return day <= 30
        default: return false
        }
    }

    /// «сегодня», «завтра», «через 3 дня» — сколько осталось до экзамена.
    static func countdown(_ days: Int) -> String {
        if days <= 0 { return "сегодня" }
        if days == 1 { return "завтра" }
        if days == 2 { return "послезавтра" }
        return "через \(days) \(TimoraPlural.days(days))"
    }

    /// «вт, 23 дек» — день недели и число.
    static func dayTitle(_ date: Date) -> String {
        DateFormatter.timoraDisplay("EEE, d MMM", template: "EEEdMMM").string(from: date)
    }
}

/// Предстоящие экзамены на главной — только в сессию. Когда экзамены ещё далеко, хватает счётчика
/// в статистике; в сессию нужно сразу видеть, что, где и во сколько.
struct SessionExamsBlock: View {
    @Environment(AppStore.self) private var store
    @State private var selected: Exam?
    private let limit = 3

    private var exams: [Exam] { store.timoraUpcomingExams }

    var body: some View {
        if SessionWindow.isSession(.timoraNow), !exams.isEmpty {
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                TimoraSectionTitle(title: "Предстоящие экзамены", trailing: "\(exams.count)")
                ForEach(exams.prefix(limit)) { exam in
                    Button { selected = exam } label: { SessionExamRow(exam: exam) }
                        .buttonStyle(.timoraPressable)
                }
                if exams.count > limit {
                    NavigationLink { RetakesView() } label: {
                        UsefulRow(title: "Все экзамены и пересдачи", systemImage: "calendar", trailing: "\(exams.count)")
                    }
                    .buttonStyle(.timoraPressable)
                }
            }
            .sheet(item: $selected) { exam in
                DeadlineDetailSheet(exam: exam)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
    }
}

/// Строка экзамена на главной: день недели и число, время, предмет, аудитория и сколько осталось.
struct SessionExamRow: View {
    let exam: Exam

    private var entry: DeadlineEntry { .exam(exam) }

    private var caption: String {
        exam.parsedDate.map(SessionWindow.dayTitle) ?? exam.date
    }

    private var detail: String {
        [exam.kindTitle, exam.room.isEmpty ? nil : "ауд. \(exam.room)"].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            Capsule().fill(entry.accent).frame(width: 3)
                .padding(.vertical, Timora.Spacing.m)

            VStack(alignment: .leading, spacing: 2) {
                Text(caption)
                    .font(Timora.Font.captionStrong)
                    .monospacedDigit()
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(1)
                    .fixedSize()
                if !exam.time.isEmpty {
                    Text("в \(exam.time)")
                        .font(Timora.Font.custom(11.5))
                        .monospacedDigit()
                        .foregroundStyle(Timora.Color.inkTertiary)
                    .lineLimit(1)
                }
            }
            .frame(minWidth: 78, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                Text(exam.discipline)
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 5) {
                    Circle().fill(entry.accent).frame(width: 6, height: 6)
                    Text(detail)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: Timora.Spacing.xs)

            if let days = exam.daysRemaining {
                Text(SessionWindow.countdown(days))
                    .font(Timora.Font.captionStrong)
                    .monospacedDigit()
                    .foregroundStyle(entry.urgencyTint)
                    .padding(.horizontal, Timora.Spacing.s + 1)
                    .frame(height: 24)
                    .background(entry.urgencyTint.opacity(0.14), in: Capsule())
                    .fixedSize()
            }
        }
        .padding(.leading, Timora.Spacing.m)
        .padding(.trailing, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.xs)
        .frame(minHeight: 62)
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
    }
}
