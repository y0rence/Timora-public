import SwiftUI

/// Карточка пары в списке: компактная, с цветным маркером типа занятия. Подробности — по нажатию (LessonDetailSheet).
/// accessory — то, что добавляется под сведениями о паре (в списке не используется, оставлено для совместимости).
struct LessonCard<Accessory: View>: View {
    let lesson: Lesson
    var isChanged = false
    var isNow = false
    /// К паре есть личные заметки — справа маленький значок (тексты — в подробностях).
    var hasNotes = false
    /// Пара добавлена старостой, а смотрит её староста или заместитель: в строке подписи — маленький карандаш.
    var onEditCustom: (() -> Void)? = nil
    /// Режим преподавателя: пара «как студент» совпала по времени с его собственной парой.
    var overlapsTeaching = false
    /// Закладка справа: nil — карточка без избранного (доска «Неделя», друзья и т. д.).
    var isFavorite: Bool? = nil
    var onToggleFavorite: (() -> Void)? = nil
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .top, spacing: Timora.Spacing.m) {
            VStack(alignment: .leading, spacing: 1) {
                Text(lesson.start)
                    .font(Timora.Font.custom(14, .bold))
                    .monospacedDigit()
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(1)
                Text(lesson.end)
                    .font(Timora.Font.custom(11.5))
                    .monospacedDigit()
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .lineLimit(1)
            }
            .fixedSize()
            .frame(width: 44, alignment: .leading)

            LessonKindMarker(kind: lesson.kind)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: Timora.Spacing.s) {
                    Text(Tr.subject(lesson.name))
                        .font(Timora.Font.custom(14.5, .semibold))
                        .foregroundStyle(Timora.Color.ink)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if isChanged { TimoraBadge(text: "ЗАМЕНА", style: .warning) }
                    if isNow { TimoraBadge(text: "СЕЙЧАС", style: .ink) }
                }
                if !lesson.detailText.isEmpty {
                    Text(lesson.detailText)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(1)
                }
                if lesson.origin == .teaching, !lesson.groupsText.isEmpty {
                    // Своя пара: себя преподаватель знает — важнее, у каких групп она идёт.
                    Label("Группы: \(lesson.groupsText)", systemImage: "person.3")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(1)
                } else if !lesson.subgroupParts.isEmpty {
                    LessonSubgroupsView(parts: lesson.subgroupParts, dense: true)
                        .padding(.top, 2)
                } else if !lesson.teacherText.isEmpty {
                    // Преподаватель — менее контрастным текстом, чем предмет и аудитория.
                    Text(Tr.person(lesson.teacherText))
                        .font(Timora.Font.custom(11.5))
                        .foregroundStyle(Timora.Color.inkTertiary)
                        .lineLimit(1)
                }
                LessonOriginNote(lesson: lesson, overlapsTeaching: overlapsTeaching)
                if let custom = lesson.custom {
                    Text(custom.signature)
                        .font(Timora.Font.custom(11.5))
                        .foregroundStyle(Timora.Color.inkTertiary)
                        .lineLimit(1)
                }
                accessory()
            }

            Spacer(minLength: 0)

            VStack(alignment: .trailing, spacing: Timora.Spacing.s) {
                if let isFavorite, let onToggleFavorite {
                    FavoriteBookmarkButton(isOn: isFavorite, size: 14, action: onToggleFavorite)
                        .padding(.top, -6)
                        .padding(.trailing, -6)
                }
                if hasNotes {
                    Image(systemName: "note.text")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Timora.Color.warning)
                        .accessibilityLabel("Есть заметки")
                }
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
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .timoraCard(radius: Timora.Radius.medium)
        .overlay {
            if isNow {
                RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                    .strokeBorder(lesson.kind.tint.opacity(0.55), lineWidth: 1.5)
            }
        }
        .lessonOriginFrame(lesson.origin, radius: Timora.Radius.medium)
        .contentShape(RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous))
        .accessibilityElement(children: Accessory.self == EmptyView.self ? .combine : .contain)
        .accessibilityHint("Открыть подробности пары")
    }
}

/// Режим преподавателя: подпись «Вы студент» у пары его группы и предупреждение о совпадении с его парой.
struct LessonOriginNote: View {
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

extension View {
    /// Режим преподавателя: пара, где он студент, — в красной рамке; его пара — тонкая зелёная черта слева.
    @ViewBuilder
    func lessonOriginFrame(_ origin: LessonOrigin?, radius: CGFloat) -> some View {
        switch origin {
        case .studying:
            overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Timora.Color.critical, lineWidth: 1.6)
            }
        case .teaching:
            overlay(alignment: .leading) {
                Capsule()
                    .fill(Timora.Color.positive)
                    .frame(width: 3)
                    .padding(.vertical, 12)
                    .padding(.leading, 4)
            }
        case nil:
            self
        }
    }
}

extension LessonCard where Accessory == EmptyView {
    init(lesson: Lesson, isChanged: Bool = false, isNow: Bool = false, hasNotes: Bool = false,
         onEditCustom: (() -> Void)? = nil, overlapsTeaching: Bool = false,
         isFavorite: Bool? = nil, onToggleFavorite: (() -> Void)? = nil) {
        self.init(lesson: lesson, isChanged: isChanged, isNow: isNow, hasNotes: hasNotes,
                  onEditCustom: onEditCustom, overlapsTeaching: overlapsTeaching,
                  isFavorite: isFavorite, onToggleFavorite: onToggleFavorite) { EmptyView() }
    }
}

/// Подгруппы пары: у каждой свой кабинет и преподаватель, слева — тонкая черта.
/// compact — для строки «Сегодня» на главной: только подгруппа и кабинет.
/// dense — для списка расписания: одна строка на подгруппу (подгруппа · кабинет · преподаватель).
struct LessonSubgroupsView: View {
    let parts: [LessonPart]
    var compact = false
    var dense = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact || dense ? 2 : Timora.Spacing.s) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                VStack(alignment: .leading, spacing: 2) {
                    if dense {
                        denseTitle(part)
                            .font(Timora.Font.custom(11.5))
                            .lineLimit(2)
                    } else {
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
                }
                .padding(.leading, Timora.Spacing.s + 1)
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

    /// «Подгруппа 1 · ауд. 422 · Сорокина Д. А.» — предмет контрастнее, преподаватель тише.
    private func denseTitle(_ part: LessonPart) -> Text {
        var text = Text(part.subgroup).fontWeight(.semibold).foregroundStyle(Timora.Color.ink)
        if !part.room.isEmpty {
            let room = Text((part.subgroup.isEmpty ? "" : " · ") + "ауд. \(part.room)").foregroundStyle(Timora.Color.inkSecondary)
            text = text + room
        }
        if !part.teacherText.isEmpty {
            text = text + Text(" · " + Tr.person(part.teacherText)).foregroundStyle(Timora.Color.inkTertiary)
        }
        return text
    }
}

/// Компактная строка пары для списка «Сегодня» на главной.
struct LessonCompactRow: View {
    let lesson: Lesson
    var isNow = false
    /// Идущая пара уже подробно показана в карточке сверху: в списке — одна строка без повторов.
    var condensed = false

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            Text(lesson.start)
                .font(Timora.Font.captionStrong)
                .monospacedDigit()
                .foregroundStyle(isNow ? Timora.Color.ink : Timora.Color.inkSecondary)
                .frame(width: 38, alignment: .leading)

            LessonKindMarker(kind: lesson.kind)
                .padding(.vertical, Timora.Spacing.m)

            VStack(alignment: .leading, spacing: 2) {
                Text(Tr.subject(lesson.name))
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(1)
                if !condensed, !lesson.detailText.isEmpty {
                    Text(lesson.detailText)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(1)
                }
                if !condensed, !lesson.subgroupParts.isEmpty {
                    LessonSubgroupsView(parts: lesson.subgroupParts, compact: true)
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
        .padding(.vertical, lesson.subgroupParts.isEmpty || condensed ? 0 : Timora.Spacing.m)
        .frame(minHeight: condensed ? 44 : 56)
        .timoraCard(radius: Timora.Radius.medium)
        .lessonOriginFrame(lesson.origin, radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
    }
}
