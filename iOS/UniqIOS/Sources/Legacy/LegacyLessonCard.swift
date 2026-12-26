// Прежний дизайн (6.5, ветка ios-6.5-baseline): копия экрана для переключателя «Дизайн» в профиле.
// Сгенерирована из коммита feeb30d — не править вручную; новый дизайн живёт в одноимённых файлах без суффикса Legacy.
import SwiftUI

/// Карточка пары: время, предмет, тип занятия, аудитория, преподаватель.
/// accessory — то, что добавляется под сведениями о паре (личные заметки).
struct LessonCardLegacy<Accessory: View>: View {
    let lesson: Lesson
    var isChanged = false
    var isNow = false
    /// Пара добавлена старостой, а смотрит её староста или заместитель: в строке подписи — маленький карандаш.
    var onEditCustom: (() -> Void)? = nil
    /// Режим преподавателя: пара «как студент» совпала по времени с его собственной парой.
    var overlapsTeaching = false
    var onOpen: (() -> Void)? = nil
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .top, spacing: Timora.Spacing.l) {
            VStack(alignment: .leading, spacing: Timora.Spacing.xs) {
                Text(lesson.start)
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                Text(lesson.end)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
            }
            .frame(width: 46, alignment: .leading)

            VStack(alignment: .leading, spacing: Timora.Spacing.s) {
                HStack(spacing: Timora.Spacing.s) {
                    if let onOpen {
                        Button(action: onOpen) { subjectTitle }
                            .buttonStyle(.plain)
                    } else {
                        subjectTitle
                    }
                    if isChanged {
                        TimoraBadge(text: "ЗАМЕНА", style: .warning)
                    }
                    if isNow {
                        TimoraBadge(text: "СЕЙЧАС", style: .ink)
                    }
                }
                if !lesson.detailText.isEmpty {
                    Text(lesson.detailText)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                }
                if lesson.origin == .teaching, !lesson.groupsText.isEmpty {
                    // Своя пара: себя преподаватель знает — важнее, у каких групп она идёт.
                    Label("Группы: \(lesson.groupsText)", systemImage: "person.3")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(2)
                } else if !lesson.subgroupParts.isEmpty {
                    LessonSubgroupsViewLegacy(parts: lesson.subgroupParts)
                } else if !lesson.teacherText.isEmpty {
                    Text(Tr.person(lesson.teacherText))
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkTertiary)
                        .lineLimit(2)
                }
                LessonOriginNoteLegacy(lesson: lesson, overlapsTeaching: overlapsTeaching)
                if let custom = lesson.custom {
                    HStack(spacing: Timora.Spacing.s) {
                        Text(custom.signature)
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.inkTertiary)
                        Spacer(minLength: 0)
                        if let onEditCustom {
                            Button(action: onEditCustom) {
                                Image(systemName: "pencil")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Timora.Color.inkSecondary)
                                    .frame(width: 26, height: 26)
                                    .background(Timora.Color.surfaceMuted)
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Изменить или убрать пару")
                        }
                    }
                }
                accessory()
            }
            Spacer(minLength: 0)
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .timoraCard(radius: Timora.Radius.large, shadow: true)
        .lessonOriginFrame(lesson.origin, radius: Timora.Radius.large)
        // Без заметок карточка читается одной фразой; с ними — кнопки остаются отдельными.
        .accessibilityElement(children: Accessory.self == EmptyView.self ? .combine : .contain)
    }
    private var subjectTitle: some View {
        Text(Tr.subject(lesson.name))
            .font(Timora.Font.headline)
            .foregroundStyle(Timora.Color.ink)
            .fixedSize(horizontal: false, vertical: true)
    }

}

/// Режим преподавателя: подпись «Вы студент» у пары его группы и предупреждение о совпадении с его парой.
struct LessonOriginNoteLegacy: View {
    let lesson: Lesson
    var overlapsTeaching = false

    var body: some View {
        if lesson.origin == .studying {
            VStack(alignment: .leading, spacing: 2) {
                Label(lesson.groupsText.isEmpty ? "Вы студент" : "Вы студент · \(lesson.groupsText)",
                      systemImage: "graduationcap")
                    .foregroundStyle(Timora.Color.critical)
                if overlapsTeaching {
                    Label("В это время у вас своя пара", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Timora.Color.warning)
                }
            }
            .font(Timora.Font.captionStrong)
        }
    }
}


extension LessonCardLegacy where Accessory == EmptyView {
    init(lesson: Lesson, isChanged: Bool = false, isNow: Bool = false) {
        self.init(lesson: lesson, isChanged: isChanged, isNow: isNow) { EmptyView() }
    }
}

/// Подгруппы пары: у каждой свой кабинет и преподаватель, слева — тонкая черта.
/// compact — для строки «Сегодня» на главной: только подгруппа и кабинет.
struct LessonSubgroupsViewLegacy: View {
    let parts: [LessonPart]
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 2 : Timora.Spacing.s) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                VStack(alignment: .leading, spacing: 2) {
                    partTitle(part)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(compact ? 1 : 2)
                    if !compact, !part.teacherText.isEmpty {
                        Text(Tr.person(part.teacherText))
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.inkTertiary)
                            .lineLimit(2)
                    }
                }
                .padding(.leading, Timora.Spacing.s + 2)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Timora.Color.border)
                        .frame(width: 2)
                }
            }
        }
    }

    private func partTitle(_ part: LessonPart) -> Text {
        let name = Text(part.subgroup).fontWeight(.semibold).foregroundStyle(Timora.Color.ink)
        guard !part.room.isEmpty else { return name }
        return part.subgroup.isEmpty ? Text("ауд. \(part.room)") : name + Text(" · ауд. \(part.room)")
    }
}

/// Компактная строка пары для списка «Сегодня» на главной.
struct LessonCompactRowLegacy: View {
    let lesson: Lesson
    var isNow = false

    var body: some View {
        HStack(spacing: Timora.Spacing.l) {
            Text(lesson.start)
                .font(Timora.Font.captionStrong)
                .foregroundStyle(isNow ? Timora.Color.ink : Timora.Color.inkSecondary)
                .frame(width: 41, alignment: .leading)

            VStack(alignment: .leading, spacing: 2.5) {
                Text(Tr.subject(lesson.name))
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(1)
                if !lesson.detailText.isEmpty {
                    Text(lesson.detailText)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(1)
                }
                if !lesson.subgroupParts.isEmpty {
                    LessonSubgroupsViewLegacy(parts: lesson.subgroupParts, compact: true)
                        .padding(.top, 2)
                }
                if lesson.origin == .teaching, !lesson.groupsText.isEmpty {
                    Text(lesson.groupsText)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkTertiary)
                        .lineLimit(1)
                } else if lesson.origin == .studying {
                    Text("Вы студент")
                        .font(Timora.Font.captionStrong)
                        .foregroundStyle(Timora.Color.critical)
                }
            }

            Spacer(minLength: Timora.Spacing.s)

            if isNow {
                TimoraBadge(text: "СЕЙЧАС", style: .ink)
            }
        }
        .padding(.horizontal, Timora.Spacing.l)
        // Строка с подгруппами выше обычной — растёт, но не меньше прежних 68.
        .padding(.vertical, lesson.subgroupParts.isEmpty ? 0 : Timora.Spacing.m)
        .frame(minHeight: 61)
        .timoraCard(radius: Timora.Radius.medium)
        .lessonOriginFrame(lesson.origin, radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
    }
}
