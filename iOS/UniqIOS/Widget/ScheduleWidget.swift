import WidgetKit
import SwiftUI

struct ScheduleEntry: TimelineEntry {
    let date: Date
    let schedule: WidgetSchedule?
}

struct ScheduleProvider: TimelineProvider {
    func placeholder(in context: Context) -> ScheduleEntry {
        let calendar = Calendar.current
        let now = Date()
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86_400)
        let todayLessons = [
            WidgetLesson(start: "09:00", end: "10:30", name: "Математика", room: "312", type: "Лекция"),
            WidgetLesson(start: "10:45", end: "12:15", name: "Информатика", room: "205", type: "Практика")
        ]
        let tomorrowLessons = [WidgetLesson(start: "09:00", end: "10:30", name: "Физика", room: "107", type: "Лекция")]
        let previewTime = WidgetPlan.at(550, of: today, calendar: calendar)
        let schedule = WidgetSchedule(group: "ИП-514", dayTitle: "Сегодня", lessons: todayLessons, updatedAt: previewTime,
                                      days: [WidgetDay(date: WidgetPlan.key(today, calendar: calendar), lessons: todayLessons),
                                             WidgetDay(date: WidgetPlan.key(tomorrow, calendar: calendar), lessons: tomorrowLessons)])
        return ScheduleEntry(date: previewTime, schedule: schedule)
    }

    func getSnapshot(in context: Context, completion: @escaping (ScheduleEntry) -> Void) {
        Tr.start()
        let schedule = WidgetStore.load()
        completion(context.isPreview && schedule == nil ? placeholder(in: context) : ScheduleEntry(date: Date(), schedule: schedule))
    }

    /// Записи на каждый момент, когда картинка меняется: начало и конец пар, переход на завтра
    /// и полночь. Приложение дополнительно перезагружает виджет, когда обновляет расписание.
    func getTimeline(in context: Context, completion: @escaping (Timeline<ScheduleEntry>) -> Void) {
        Tr.start()
        let now = Date()
        let schedule = WidgetStore.load()
        let moments = [now] + WidgetPlan.refreshMoments(schedule, now: now, delay: WidgetPlan.savedDelay).prefix(40)
        completion(Timeline(entries: moments.map { ScheduleEntry(date: $0, schedule: schedule) }, policy: .atEnd))
    }
}

enum WidgetText {
    /// Дни и месяцы — на языке интерфейса (его выбрали в приложении или он как на телефоне).
    static var full: DateFormatter { DateFormatter.timoraDisplay("EEEE, d MMMM", template: "EEEEdMMMM") }
    static var short: DateFormatter { DateFormatter.timoraDisplay("EE, d MMM", template: "EEdMMM") }

    static func lessonsCount(_ count: Int) -> String {
        let mod10 = count % 10, mod100 = count % 100
        let word = mod10 == 1 && mod100 != 11 ? "пара"
            : (2...4).contains(mod10) && !(12...14).contains(mod100) ? "пары" : "пар"
        return "\(count) \(word)"
    }
}

struct ScheduleWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ScheduleEntry
    private let plan: WidgetPlan.Display
    private let focus: (lesson: WidgetLesson, isNow: Bool)?
    private let delay: TimeInterval?

    init(entry: ScheduleEntry) {
        self.entry = entry
        delay = WidgetPlan.savedDelay
        plan = WidgetPlan.display(entry.schedule, now: entry.date, delay: delay)
        focus = plan.kind == .today ? WidgetPlan.focus(plan.lessons, now: entry.date) : nil
    }
    private var isTomorrow: Bool { plan.kind == .tomorrow }
    private var title: String { isTomorrow ? "Завтра" : "Сегодня" }

    /// Сегодня — с идущей или ближайшей пары (прошедшие не нужны); завтра — весь день.
    private var visibleLessons: [WidgetLesson] {
        guard !plan.todayFinished, let focus,
              let index = plan.lessons.firstIndex(of: focus.lesson) else { return plan.lessons }
        return Array(plan.lessons[index...])
    }

    private func isNow(_ lesson: WidgetLesson) -> Bool {
        focus?.isNow == true && focus?.lesson == lesson
    }

    var body: some View {
        switch family {
        case .accessoryRectangular: lockScreenBody
        case .systemSmall: smallBody
        case .systemExtraLarge: extraLargeBody(portrait: false)
        case _ where TimoraWidgetSize.isPortrait(family): extraLargeBody(portrait: true)
        default: listBody(limit: family == .systemLarge ? 7 : 3)
        }
    }

    // MARK: Заголовок и пустые состояния

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title.uppercased())
                .font(.caption2).bold()
                .foregroundStyle(isTomorrow ? Color.primary : Color.secondary)
            Text(WidgetText.full.string(from: plan.day))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if let group = entry.schedule?.group, !group.isEmpty, family != .systemSmall {
                Text(group).font(.caption2.weight(.semibold)).lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if !plan.known {
            Text("Откройте Timora, чтобы обновить расписание")
                .font(.footnote).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(isTomorrow ? "Завтра пар нет" : "Сегодня пар нет")
                    .font(.subheadline).bold()
                if plan.todayFree && isTomorrow {
                    Text("Сегодня тоже свободно").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Маленький

    private var smallBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(title.uppercased()).font(.caption2).bold()
                    .foregroundStyle(isTomorrow ? Color.primary : Color.secondary)
                Text(WidgetText.short.string(from: plan.day)).font(.caption2).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            Spacer(minLength: 0)
            if let lesson = visibleLessons.first, !plan.todayFinished {
                Text(isNow(lesson) ? "Сейчас · до \(lesson.end)" : "\(lesson.start)–\(lesson.end)")
                    .font(.caption).bold()
                    .foregroundStyle(isNow(lesson) ? Color.primary : Color.secondary)
                Text(lesson.name).font(.subheadline).bold().lineLimit(3)
                if !lesson.room.isEmpty {
                    Label(lesson.room, systemImage: "mappin").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                let rest = visibleLessons.count - 1
                if rest > 0 {
                    Text("ещё \(WidgetText.lessonsCount(rest))").font(.caption2).foregroundStyle(.tertiary)
                }
            } else if plan.todayFinished {
                Text("Пары закончились").font(.subheadline).bold()
                Text(delay == nil ? "Завтра — после полуночи" : "Скоро покажу завтра")
                    .font(.caption2).foregroundStyle(.secondary)
            } else {
                emptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Средний и большой

    private func listBody(limit: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if plan.todayFinished {
                Text("Пары на сегодня закончились").font(.subheadline).bold()
                Text(delay == nil ? "Расписание на завтра появится после полуночи"
                     : "Скоро здесь появится расписание на завтра")
                    .font(.caption).foregroundStyle(.secondary)
            } else if visibleLessons.isEmpty {
                Spacer(minLength: 0)
                emptyState
            } else {
                ForEach(visibleLessons.prefix(limit)) { lesson in
                    row(lesson)
                }
                let rest = visibleLessons.count - limit
                if rest > 0 {
                    Text("и ещё \(WidgetText.lessonsCount(rest))").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func extraLargeBody(portrait: Bool) -> some View {
        let layout = portrait ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                              : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
        return layout {
            listBody(limit: portrait ? 4 : 6)
            Divider()
            nextDayBody(limit: portrait ? 4 : 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func nextDayBody(limit: Int) -> some View {
        let next = Calendar.current.date(byAdding: .day, value: 1, to: plan.day) ?? plan.day.addingTimeInterval(86_400)
        let lessons = WidgetPlan.lessons(on: next, in: entry.schedule)
        return VStack(alignment: .leading, spacing: 6) {
            Text(WidgetText.full.string(from: next).capitalized).font(.caption.bold()).foregroundStyle(.secondary)
            if let lessons, !lessons.isEmpty {
                ForEach(lessons.prefix(limit)) { row($0, highlightsCurrent: false) }
                if lessons.count > limit {
                    Text("и ещё \(WidgetText.lessonsCount(lessons.count - limit))").font(.caption2).foregroundStyle(.tertiary)
                }
            } else {
                Text(lessons == nil ? "Расписание пока недоступно" : "Пар нет")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func row(_ lesson: WidgetLesson, highlightsCurrent: Bool = true) -> some View {
        let current = highlightsCurrent && isNow(lesson)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(lesson.start).font(.caption.weight(.bold))
                Text(lesson.end).font(.caption2).foregroundStyle(.secondary)
            }
                .monospacedDigit()
                .foregroundStyle(current ? Color.primary : Color.secondary)
                .frame(width: 38, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(lesson.name).font(.footnote).bold().lineLimit(1)
                let showsTeacher = family == .systemLarge || family == .systemExtraLarge || TimoraWidgetSize.isPortrait(family)
                let details = [lesson.room, lesson.type, showsTeacher ? lesson.teacher ?? "" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
                if !details.isEmpty {
                    Text(details).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if current {
                Text("сейчас")
                    .font(.caption2).bold()
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.primary.opacity(0.12), in: Capsule())
            }
        }
    }

    // MARK: Экран блокировки

    private var lockScreenBody: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let lesson = visibleLessons.first, !plan.todayFinished {
                Text(isTomorrow ? "Завтра · \(lesson.start)" : isNow(lesson) ? "Сейчас · до \(lesson.end)" : "Сегодня · \(lesson.start)")
                    .font(.caption).bold().lineLimit(1)
                Text(lesson.name).font(.headline).lineLimit(1)
                Text(lesson.room.isEmpty ? lesson.type : "Ауд. \(lesson.room)").font(.caption).lineLimit(1)
            } else if plan.todayFinished {
                Text("Сегодня").font(.caption).bold()
                Text("Пары закончились").font(.headline)
            } else {
                Text(title).font(.caption).bold()
                Text(plan.known ? "Пар нет" : "Откройте Timora").font(.headline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ScheduleWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TimoraScheduleWidget", provider: ScheduleProvider()) { entry in
            ScheduleWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "timora://schedule"))
        }
        .configurationDisplayName("Расписание на сегодня")
        .description("Пары на сегодня и завтра. В увеличенном формате видны два дня.")
        .supportedFamilies(TimoraWidgetSize.includingExtraLarge([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular]))
    }
}
