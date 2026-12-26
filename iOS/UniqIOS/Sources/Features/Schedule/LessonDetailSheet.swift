import SwiftUI

/// Подробности пары: открываются по нажатию на карточку в расписании (на телефоне и на доске «Неделя» iPad).
/// В списке остаётся только главное — время, предмет, тип и аудитория; всё остальное живёт здесь.
struct LessonDetailSheet: View {
    let day: Date
    let lesson: Lesson
    let isNow: Bool
    let isChanged: Bool

    @EnvironmentObject private var notes: NotesStore
    @EnvironmentObject private var router: TimoraRouter
    @Environment(\.dismiss) private var dismiss
    @State private var noteEditor: NoteEditorContext?

    private var dayKey: String { NSKDate.key(day) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Timora.Spacing.l) {
                    header

                    VStack(spacing: 0) {
                        infoRow(icon: "clock", title: "\(lesson.start) — \(lesson.end)", subtitle: durationText)
                        if !lesson.roomText.isEmpty, lesson.subgroupParts.isEmpty {
                            divider
                            infoRow(icon: "mappin.and.ellipse", title: "ауд. \(lesson.roomText)", subtitle: "Корпус и маршрут — на карте",
                                    actionTitle: "На карте") {
                                dismiss()
                                router.showsMap = true
                            }
                        }
                        if lesson.origin == .teaching, !lesson.groupsText.isEmpty {
                            divider
                            infoRow(icon: "person.3", title: "Группы", subtitle: lesson.groupsText)
                        } else if !lesson.teacherText.isEmpty, lesson.subgroupParts.isEmpty {
                            divider
                            infoRow(icon: "person", title: Tr.person(lesson.teacherText),
                                    subtitle: lesson.teachers.count > 1 ? "Преподаватели" : "Преподаватель")
                        }
                        ForEach(Array(lesson.subgroupParts.enumerated()), id: \.offset) { _, part in
                            divider
                            infoRow(icon: "person.2",
                                    title: part.subgroup.isEmpty ? "Подгруппа" : part.subgroup,
                                    subtitle: subgroupSubtitle(part))
                        }
                    }
                    .timoraCard(radius: Timora.Radius.medium)

                    LessonOriginNote(lesson: lesson,
                                     overlapsTeaching: false)
                    if let custom = lesson.custom {
                        Label(custom.signature, systemImage: "pencil.line")
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.inkSecondary)
                    }

                    LessonPracticeAccessory(day: dayKey, lesson: lesson)

                    if notes.showsNotes {
                        let lessonNotes = notes.notes(on: dayKey, lessons: [lesson]).byLesson[lesson.id] ?? []
                        LessonNotesAccessory(lesson: lesson, notes: lessonNotes) { note in
                            noteEditor = NoteEditorContext(day: dayKey, lesson: lesson, note: note)
                        }
                    }
                }
                .padding(.horizontal, Timora.Spacing.xl)
                .padding(.vertical, Timora.Spacing.l)
            }
            .timoraScreenBackground()
            .navigationTitle("Пара")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .sheet(item: $noteEditor) { editor in
            NoteEditorSheet(context: editor)
                .presentationDetents([.large])
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            Text(DateFormatter.timoraFullDay.string(from: day).capitalizedFirst)
                .font(Timora.Font.body)
                .foregroundStyle(Timora.Color.inkSecondary)
            HStack(spacing: Timora.Spacing.s) {
                LessonKindChip(kind: lesson.kind,
                               text: lesson.type.trimmingCharacters(in: .whitespaces).isEmpty ? nil : lesson.type)
                if isNow { TimoraBadge(text: "СЕЙЧАС", style: .ink) }
                if isChanged { TimoraBadge(text: "ЗАМЕНА", style: .warning) }
            }
            Text(Tr.subject(lesson.name))
                .font(Timora.Font.title)
                .foregroundStyle(Timora.Color.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var divider: some View {
        Rectangle().fill(Timora.Color.border).frame(height: 1).padding(.leading, 58)
    }

    private func infoRow(icon: String, title: String, subtitle: String? = nil,
                         actionTitle: String? = nil, action: (() -> Void)? = nil) -> some View {
        HStack(spacing: Timora.Spacing.m) {
            Image(systemName: icon)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Timora.Color.ink)
                .frame(width: 34, height: 34)
                .background(Timora.Color.surfaceMuted)
                .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Timora.Spacing.s)
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(Timora.Font.captionStrong)
                        .foregroundStyle(Timora.Color.onInk)
                        .padding(.horizontal, Timora.Spacing.m)
                        .frame(height: 28)
                        .background(Timora.Color.ink, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
        .accessibilityElement(children: .combine)
    }

    private func subgroupSubtitle(_ part: LessonPart) -> String {
        var pieces: [String] = []
        if !part.room.isEmpty { pieces.append("ауд. \(part.room)") }
        if !part.teacherText.isEmpty { pieces.append(Tr.person(part.teacherText)) }
        return pieces.joined(separator: " · ")
    }

    /// «1 ч 35 мин» — сколько длится пара.
    private var durationText: String? {
        guard let start = lesson.startMinutes, let end = lesson.endMinutes, end > start else { return nil }
        let minutes = end - start
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(rest) мин" }
        return rest == 0 ? "\(hours) ч" : "\(hours) ч \(rest) мин"
    }
}
