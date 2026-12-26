import SwiftUI

/// «Задания и тесты ЭИОС» — все работы по курсам и «Мои курсы». Работы открываются в приложении
/// (EiosHubView): сервер читает ЭИОС через прокси Timora, сайт вуза не нужен.
struct CourseTasksView: View {
    var body: some View { EiosHubView() }
}

/// Работа из ЭИОС: название, курс, состояние и срок.
struct CourseTaskRow: View {
    let task: CourseTask

    var body: some View {
        HStack(alignment: .top, spacing: Timora.Spacing.l) {
            Image(systemName: task.isQuiz ? "checklist" : "doc.text")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(task.isOverdue ? Timora.Color.critical : Timora.Color.inkSecondary)
                .frame(width: 22)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                Text(task.title)
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !task.course.isEmpty {
                    Text(task.course)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(1)
                }
                Text(task.dueDate == nil ? task.statusLine : "\(task.statusLine) · до \(task.dateText) \(task.timeText)")
                    .font(Timora.Font.caption)
                    .foregroundStyle(task.isOverdue ? Timora.Color.critical : Timora.Color.inkTertiary)
                    .lineLimit(2)
            }

            Spacer(minLength: Timora.Spacing.s)

            if let days = task.daysRemainingText {
                TimoraBadge(text: days.uppercased(), style: task.isOverdue ? .critical : .neutral)
            }
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
    }
}

/// Ссылка «Все задания ЭИОС» под ближайшими дедлайнами.
struct CourseTasksLinkRow: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            Image(systemName: "graduationcap")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Timora.Color.inkSecondary)
            Text(title)
                .font(Timora.Font.calloutStrong)
                .foregroundStyle(Timora.Color.ink)
                .lineLimit(1)
            Spacer(minLength: Timora.Spacing.s)
            if store.courseTasksState == .loading {
                ProgressView().controlSize(.small)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Timora.Color.inkTertiary)
        }
        .padding(.horizontal, Timora.Spacing.l)
        .frame(height: 44.5)
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        let count = store.courseTasks.count
        guard count > 0 else { return "Задания и тесты ЭИОС" }
        return "Несданные в ЭИОС: \(count) \(TimoraPlural.pick(count, "работа", "работы", "работ"))"
    }
}
