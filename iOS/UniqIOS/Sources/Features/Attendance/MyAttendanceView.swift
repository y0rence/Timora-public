import SwiftUI

/// «Моя посещаемость»: процент и отметки по каждому предмету. Даты — по нажатию на предмет.
struct MyAttendanceView: View {
    @EnvironmentObject private var attendance: AttendanceStore
    @State private var expanded: Set<Int> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                TimoraScreenTitle(title: "Моя посещаемость",
                                  subtitle: attendance.stats?.group.isEmpty == false ? "Группа \(attendance.stats!.group)" : nil)
                    .padding(.bottom, Timora.Spacing.s)
                content
            }
            .timoraScreenPadding()
            .padding(.vertical, Timora.Spacing.l)
        }
        .timoraScreenBackground()
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await attendance.loadStats() }
        .task { await attendance.loadStats() }
    }

    @ViewBuilder
    private var content: some View {
        if let error = attendance.statsError, attendance.stats == nil {
            TimoraErrorState(message: error) { Task { await attendance.loadStats() } }
        } else if let stats = attendance.stats {
            if stats.state != "ok" {
                let text = AttText.states[stats.state] ?? ("exclamationmark.triangle", "Недоступно", "")
                TimoraEmptyState(icon: text.icon, title: text.title, message: text.text)
            } else if stats.subjects.isEmpty {
                TimoraEmptyState(icon: "calendar", title: "Журналов пока нет", message: "Староста ещё не выбрал предметы.")
            } else {
                let scheme = JournalScheme(rawValue: stats.scheme) ?? .plusMinus
                ForEach(stats.subjects) { subject in
                    SubjectAttendanceCard(subject: subject, scheme: scheme, isExpanded: expanded.contains(subject.id))
                        .onTapGesture {
                            UISelectionFeedbackGenerator().selectionChanged()
                            withAnimation(.easeInOut(duration: 0.2)) {
                                if expanded.contains(subject.id) { expanded.remove(subject.id) } else { expanded.insert(subject.id) }
                            }
                        }
                }
            }
        } else {
            TimoraSkeletonList(count: 3)
        }
    }
}

private struct SubjectAttendanceCard: View {
    let subject: MySubjectStats
    let scheme: JournalScheme
    let isExpanded: Bool

    private var isLow: Bool { (subject.percent ?? 100) < 70 }

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(Tr.subject(subject.discipline))
                        .font(Timora.Font.headline)
                        .foregroundStyle(Timora.Color.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subject.label)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                }
                Spacer(minLength: Timora.Spacing.s)
                Text(subject.percent.map { "\($0)%" } ?? "—")
                    .font(Timora.Font.custom(20.5, .bold))
                    .foregroundStyle(isLow ? Timora.Color.critical : Timora.Color.ink)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Timora.Color.surfaceMuted)
                    Capsule().fill(isLow ? Timora.Color.critical : Timora.Color.ink)
                        .frame(width: proxy.size.width * CGFloat(subject.percent ?? 0) / 100)
                }
            }
            .frame(height: 5)
            Text(counts)
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkTertiary)
            if isExpanded {
                if subject.classes.isEmpty {
                    Text("Пар ещё не было")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 5)], alignment: .leading, spacing: 5) {
                        ForEach(Array(subject.classes.enumerated()), id: \.offset) { _, mark in
                            Text("\(AttText.shortDate(mark.date)) \(symbol(mark.status))")
                                .font(Timora.Font.captionStrong)
                                .foregroundStyle(tint(mark.status))
                                .padding(.horizontal, 7.5)
                                .frame(height: 23)
                                .background(tint(mark.status).opacity(0.1))
                                .clipShape(Capsule())
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.large)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(isExpanded ? "Скрыть даты" : "Показать даты")
    }

    private var counts: String {
        var parts = ["был \(subject.present)", "не был \(subject.absent)"]
        if subject.excused > 0 { parts.append("уважительная \(subject.excused)") }
        return parts.joined(separator: " · ") + " · прошло \(subject.held) из \(subject.total)"
    }

    private func symbol(_ status: String) -> String {
        let value = scheme.symbol(status)
        if !value.isEmpty { return value }
        return status.isEmpty ? "·" : (MarkStatus(rawValue: status)?.word ?? status)
    }

    private func tint(_ status: String) -> Color {
        switch status {
        case "present": return Timora.Color.positive
        case "absent": return Timora.Color.critical
        case "excused": return Timora.Color.warning
        default: return Timora.Color.inkSecondary
        }
    }
}
