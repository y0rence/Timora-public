import SwiftUI

/// iPad: вся неделя столбцами — пн–сб рядом, как в бумажном расписании. Нажатие на день выбирает его,
/// нажатие на пару открывает её целиком (с заметками). Данные — `AppStore.weekBoardDays`.
struct WeekBoardView: View {
    let days: [Date]
    let selectedDate: Date
    let lessonsByDay: [String: [Lesson]]
    let pending: Set<String>
    let hasNotes: (String) -> Bool
    let isChanged: (Lesson) -> Bool
    let isNow: (Date, Lesson) -> Bool
    let onSelectDay: (Date) -> Void
    let onOpenLesson: (Date, Lesson) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Timora.Spacing.s) {
            ForEach(days, id: \.timeIntervalSince1970) { day in
                column(day)
                    .frame(maxWidth: .infinity, alignment: .top)
            }
        }
    }

    private func column(_ day: Date) -> some View {
        let key = NSKDate.key(day)
        let isSelected = Calendar.current.isDate(day, inSameDayAs: selectedDate)
        return VStack(spacing: Timora.Spacing.s) {
            Button { onSelectDay(day) } label: {
                BoardDayHeader(date: day, isSelected: isSelected,
                               isToday: Calendar.current.isDateInToday(day), hasNotes: hasNotes(key))
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)

            if let lessons = lessonsByDay[key] {
                if lessons.isEmpty {
                    Text("Пар нет")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkTertiary)
                        .frame(maxWidth: .infinity, minHeight: 64)
                        .background {
                            RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                                .strokeBorder(Timora.Color.border, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        }
                } else {
                    ForEach(lessons) { lesson in
                        Button { onOpenLesson(day, lesson) } label: {
                            BoardLessonCard(lesson: lesson, isNow: isNow(day, lesson), isChanged: isChanged(lesson))
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.lift)
                    }
                }
            } else if pending.contains(key) {
                ForEach(0..<2, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                        .fill(Timora.Color.surfaceMuted)
                        .frame(height: 92)
                }
                .redacted(reason: .placeholder)
            }
        }
    }
}

/// Заголовок столбца: день недели и число. Выбранный день — тёмная плашка, сегодня — обводка.
private struct BoardDayHeader: View {
    let date: Date
    let isSelected: Bool
    let isToday: Bool
    let hasNotes: Bool

    var body: some View {
        HStack(spacing: Timora.Spacing.s) {
            Text(DateFormatter.timoraWeekdayShort.string(from: date).uppercased())
                .font(Timora.Font.custom(11, .semibold))
                .foregroundStyle(isSelected ? Timora.Color.onInk.opacity(0.75) : Timora.Color.inkSecondary)
            Text("\(Calendar.current.component(.day, from: date))")
                .font(Timora.Font.custom(17, .bold))
                .foregroundStyle(isSelected ? Timora.Color.onInk : Timora.Color.ink)
            if hasNotes {
                Circle().fill(Timora.Color.warning).frame(width: 5, height: 5)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .background(isSelected ? Timora.Color.ink : Timora.Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                .strokeBorder(isSelected ? Color.clear : (isToday ? Timora.Color.ink.opacity(0.35) : Timora.Color.border),
                              lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(DateFormatter.timoraFullDay.string(from: date))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Пара на доске: время, предмет, тип и аудитория. Подробности — по нажатию.
private struct BoardLessonCard: View {
    let lesson: Lesson
    let isNow: Bool
    let isChanged: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.xs) {
            HStack(spacing: Timora.Spacing.xs) {
                Text("\(lesson.start)–\(lesson.end)")
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(isNow ? Timora.Color.ink : Timora.Color.inkSecondary)
                    .monospacedDigit()
                Spacer(minLength: 0)
                if isChanged {
                    Circle().fill(Timora.Color.warning).frame(width: 6, height: 6)
                        .accessibilityLabel("Замена")
                }
                if lesson.custom != nil {
                    Image(systemName: "pencil")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Timora.Color.inkTertiary)
                        .accessibilityLabel("Добавил староста")
                }
            }
            // Колонка узкая: длинные слова переносятся по слогам, с дефисом, а не посреди слога.
            Text(TimoraHyphenation.hyphenate(lesson.name))
                .font(Timora.Font.calloutStrong)
                .foregroundStyle(Timora.Color.ink)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
            if !lesson.detailText.isEmpty {
                Text(lesson.detailText)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !lesson.subgroupParts.isEmpty {
                Text(TimoraPlural.pick(lesson.subgroupParts.count, "подгруппа", "подгруппы", "подгрупп")
                    .prefixedCount(lesson.subgroupParts.count))
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
            }
            if lesson.origin == .teaching, !lesson.groupsText.isEmpty {
                Text(lesson.groupsText)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .lineLimit(2)
            } else if lesson.origin == .studying {
                Text("Вы студент")
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(Timora.Color.critical)
            }
        }
        .padding(Timora.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .timoraCard(radius: Timora.Radius.medium)
        .lessonOriginFrame(lesson.origin, radius: Timora.Radius.medium)
        .overlay {
            if isNow {
                RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                    .strokeBorder(Timora.Color.ink, lineWidth: 1.5)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Открыть пару")
    }
}

private extension String {
    /// «подгруппы» → «2 подгруппы».
    func prefixedCount(_ count: Int) -> String { "\(count) \(self)" }
}

/// Пара целиком поверх доски: те же сведения, что в режиме «День», и личные заметки к ней.
struct BoardLessonContext: Identifiable {
    let day: Date
    let lesson: Lesson
    var id: String { "\(NSKDate.key(day))|\(lesson.id)" }
}

struct BoardLessonSheet: View {
    let context: BoardLessonContext
    let isNow: Bool
    let isChanged: Bool

    var body: some View {
        LessonDetailSheet(day: context.day, lesson: context.lesson, isNow: isNow, isChanged: isChanged)
    }
}
