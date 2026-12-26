import SwiftUI
import WidgetKit

/// «Ближайшая пара»: идущая сейчас (сколько осталось и полоска прогресса) или следующая (через сколько начнётся),
/// а вечером — первая пара ближайшего учебного дня. Маленький и средний, плюс экран блокировки.
/// Данные те же, что у расписания (App Group), записи — на начало и конец каждой пары.
struct NextLessonWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TimoraNextLessonWidget", provider: ScheduleProvider()) { entry in
            NextLessonView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "timora://schedule"))
        }
        .configurationDisplayName("Ближайшая пара")
        .description("Текущая пара — сколько осталось, или следующая — когда начнётся и где.")
        .supportedFamilies(TimoraWidgetSize.includingExtraLarge([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryInline]))
    }
}

struct NextLessonView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ScheduleEntry

    private var state: NextLessonPlan.State { NextLessonPlan.state(entry.schedule, now: entry.date) }

    var body: some View {
        switch state {
        case .lesson(let item):
            switch family {
            case .systemMedium: medium(item)
            case .systemExtraLarge: expanded(item, wide: true)
            case .systemLarge: expanded(item, wide: false)
            case _ where TimoraWidgetSize.isPortrait(family): expanded(item, wide: false)
            case .accessoryRectangular: lockScreen(item)
            case .accessoryInline: inline(item)
            default: small(item)
            }
        case .free:
            empty(title: "Пар нет", detail: "На неделю вперёд пар не нашлось")
        case .unknown:
            empty(title: "Timora", detail: "Откройте приложение, чтобы обновить расписание")
        }
    }

    // MARK: Подписи

    private func badge(_ item: NextLessonPlan.Item) -> String {
        if item.isNow { return "Сейчас" }
        if !item.isLater { return "Далее" }
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: entry.date))
        return item.day == tomorrow ? "Завтра" : WidgetText.short.string(from: item.day).capitalized
    }

    private func badgeColor(_ item: NextLessonPlan.Item) -> Color {
        item.isNow ? .green : item.isLater ? .secondary : .accentColor
    }

    /// «ещё 32 мин» для идущей пары, «через 15 мин» для ближайшей сегодня. Для другого дня отсчёта нет:
    /// время начала и так видно крупно, а день — в метке «Завтра» / «Ср, 1 окт».
    @ViewBuilder
    private func countdown(_ item: NextLessonPlan.Item) -> some View {
        if item.isNow {
            (Text("ещё ") + Text(item.end, style: .relative)).monospacedDigit()
        } else if !item.isLater {
            (Text("через ") + Text(item.start, style: .relative)).monospacedDigit()
        }
    }

    private func place(_ lesson: WidgetLesson) -> String {
        [lesson.room.isEmpty ? "" : "ауд. \(lesson.room)", lesson.type].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // MARK: Маленький

    private func small(_ item: NextLessonPlan.Item) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                if item.isNow { Circle().fill(.green).frame(width: 6, height: 6) }
                Text(badge(item).uppercased()).font(.caption2).bold().foregroundStyle(badgeColor(item))
                Spacer(minLength: 0)
            }
            countdown(item).font(.caption).bold().lineLimit(1)
            Text(item.lesson.name).font(.subheadline).bold().lineLimit(3).minimumScaleFactor(0.85)
            Spacer(minLength: 0)
            Text("\(item.lesson.start)–\(item.lesson.end)").font(.caption2).monospacedDigit().foregroundStyle(.secondary)
            if !item.lesson.room.isEmpty {
                Label(item.lesson.room, systemImage: "mappin").font(.caption.weight(.semibold)).lineLimit(1)
            }
            if item.isNow {
                ProgressView(timerInterval: item.start...item.end, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                    .tint(.green)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Средний

    private func medium(_ item: NextLessonPlan.Item, showsFollowing: Bool = true) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    if item.isNow { Circle().fill(.green).frame(width: 6, height: 6) }
                    Text(badge(item).uppercased()).font(.caption2).bold().foregroundStyle(badgeColor(item))
                }
                Text(item.isNow ? item.lesson.end : item.lesson.start)
                    .font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                Text(item.isNow ? "конец пары" : "начало").font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                countdown(item).font(.caption).bold().lineLimit(1)
            }
            .frame(width: 92, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.lesson.name).font(.headline).lineLimit(2).minimumScaleFactor(0.85)
                let where_ = place(item.lesson)
                if !where_.isEmpty {
                    Text(where_).font(.caption).bold().lineLimit(1)
                }
                if let teacher = item.lesson.teacher, !teacher.isEmpty {
                    Text(teacher).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if showsFollowing, let next = item.following {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.turn.down.right").accessibilityHidden(true)
                        Text([next.start, next.name, next.room].filter { !$0.isEmpty }.joined(separator: " · "))
                            .lineLimit(1)
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(Text("Потом: \(next.start) \(next.name) \(next.room)"))
                }
                if item.isNow {
                    ProgressView(timerInterval: item.start...item.end, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                        .tint(.green)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func expanded(_ item: NextLessonPlan.Item, wide: Bool) -> some View {
        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                          : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        return layout {
            medium(item, showsFollowing: false)
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                Label("После этой пары", systemImage: "arrow.turn.down.right")
                    .font(.caption.bold()).foregroundStyle(.secondary)
                if let next = item.following {
                    Text(next.name).font(.headline).lineLimit(2)
                    Text("\(next.start)–\(next.end)").font(.subheadline.monospacedDigit())
                    let location = place(next)
                    if !location.isEmpty { Text(location).font(.caption).foregroundStyle(.secondary) }
                } else {
                    Text("На этот день других пар нет").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Экран блокировки

    private func lockScreen(_ item: NextLessonPlan.Item) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 3) {
                Text(badge(item)).bold()
                if !item.isLater {
                    Text("·")
                    countdown(item)
                }
            }
            .font(.caption).lineLimit(1)
            Text(item.lesson.name).font(.headline).lineLimit(1)
            Text(item.lesson.room.isEmpty ? "\(item.lesson.start)–\(item.lesson.end)" : "\(item.lesson.start) · ауд. \(item.lesson.room)")
                .font(.caption).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inline(_ item: NextLessonPlan.Item) -> some View {
        Text("\(item.isNow ? "до \(item.lesson.end)" : item.lesson.start) \(item.lesson.name)")
    }

    private func empty(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(family == .accessoryInline ? .caption : .subheadline).bold()
            if family != .accessoryInline {
                Text(detail).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
