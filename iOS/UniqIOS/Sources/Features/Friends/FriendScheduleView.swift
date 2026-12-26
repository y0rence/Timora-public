import SwiftUI

/// Полное расписание друга: неделя с днями, пары выбранного дня. Расписание его группы — те же данные, что у всех.
struct FriendScheduleView: View {
    let friend: Friend
    @State private var day = Calendar.current.startOfDay(for: .timoraNow)
    @State private var loader = FriendScheduleLoader()
    private var friends: FriendsStore { .shared }

    private var key: String { NSKDate.key(day) }
    private var lessons: [Lesson]? { loader.loaded[key] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.l) {
                header
                weekStrip
                if loader.failedDays.contains(key), lessons != nil {
                    Text("Сохранённое расписание · обновить не удалось")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                content
            }
            .timoraScreenPadding()
            .padding(.vertical, Timora.Spacing.l)
        }
        .refreshable { await load(force: true) }
        .timoraScreenBackground()
        .navigationTitle(friend.firstName.isEmpty ? "Расписание друга" : friend.firstName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { friends.toggleFavorite(friend) } label: {
                    Image(systemName: friends.isFavorite(friend) ? "star.fill" : "star")
                }
                .accessibilityLabel(friends.isFavorite(friend) ? "Убрать с главной" : "Показывать на главной")
            }
        }
        .task(id: key) { await load() }
    }

    private var header: some View {
        HStack(spacing: Timora.Spacing.m) {
            FriendAvatar(friend: friend, size: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(friend.name.isEmpty ? "Без имени" : friend.name)
                    .font(Timora.Font.cardTitle)
                    .foregroundStyle(Timora.Color.ink)
                Text([friend.group, AcademicInstitution.title(for: friend.institutionID)].filter { !$0.isEmpty }
                    .joined(separator: " · "))
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                let status = friends.status(of: friend)
                Text(status.text)
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(status.isBusy ? Timora.Color.positive : Timora.Color.inkSecondary)
            }
            Spacer(minLength: 0)
        }
    }

    private var monday: Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        return calendar.dateInterval(of: .weekOfYear, for: day)?.start ?? day
    }

    private var weekStrip: some View {
        let days = (0..<6).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: monday) }
        return VStack(spacing: Timora.Spacing.s) {
            HStack(spacing: Timora.Spacing.xs) {
                ForEach(days, id: \.self) { date in
                    let selected = Calendar.current.isDate(date, inSameDayAs: day)
                    Button { day = date } label: {
                        VStack(spacing: 2) {
                            Text(DateFormatter.friendWeekday.string(from: date).uppercased())
                                .font(Timora.Font.overline)
                            Text("\(Calendar.current.component(.day, from: date))")
                                .font(Timora.Font.calloutStrong)
                        }
                        .foregroundStyle(selected ? Timora.Color.onInk : Timora.Color.ink)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                            .fill(selected ? Timora.Color.ink : Timora.Color.surface))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(DateFormatter.timoraFullDay.string(from: date))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            HStack {
                Button { shiftWeek(-1) } label: { Label("Прошлая", systemImage: "chevron.left") }
                Spacer()
                Button("Сегодня") { day = Calendar.current.startOfDay(for: .timoraNow) }
                Spacer()
                Button { shiftWeek(1) } label: { Label("Следующая", systemImage: "chevron.right").labelStyle(TrailingIconLabelStyle()) }
            }
            .font(Timora.Font.captionStrong)
            .foregroundStyle(Timora.Color.inkSecondary)
        }
    }

    @ViewBuilder
    private var content: some View {
        if let lessons {
            if lessons.isEmpty {
                TimoraEmptyState(icon: "cup.and.saucer", title: "Пар нет",
                                 message: "В этот день у \(friend.firstName.isEmpty ? "друга" : friend.firstName) свободно.")
            } else {
                VStack(spacing: Timora.Spacing.m) {
                    ForEach(lessons) { lesson in
                        LessonCard(lesson: lesson, isNow: isNow(lesson))
                    }
                }
            }
        } else if loader.failedDays.contains(key) {
            TimoraEmptyState(icon: "wifi.exclamationmark", title: "Не удалось загрузить",
                             message: "Потяните вниз, чтобы попробовать ещё раз.")
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(.top, Timora.Spacing.xl)
        }
    }

    private func isNow(_ lesson: Lesson) -> Bool {
        guard Calendar.current.isDate(day, inSameDayAs: .timoraNow) else { return false }
        if case .inLesson(let current) = FriendStatus.of(lessons ?? []) { return current.id == lesson.id }
        return false
    }

    private func shiftWeek(_ weeks: Int) {
        day = Calendar.current.date(byAdding: .day, value: 7 * weeks, to: monday) ?? day
    }

    private func load(force: Bool = false) async {
        await loader.load(day: day, group: friend.group, institutionID: friend.institutionID, force: force)
    }
}

/// Загрузка полного расписания друга (аудит 17.12, IOS-097): вынесена из View, чтобы покрывать тестами.
/// TTL 300 с на день — возвращение на дату обновляет данные, но не чаще раза в 5 минут;
/// сбой принудительной загрузки помечает день ошибкой, сохраняя уже показанный снимок.
@MainActor
@Observable
final class FriendScheduleLoader {
    /// Пару дней тесты предзаполняют напрямую (аудит 17.12), поэтому var без private(set).
    var loaded: [String: [Lesson]] = [:]
    private(set) var failedDays: Set<String> = []
    /// Момент последней загрузки дня; тесты отматывают его, проверяя TTL.
    var loadedAt: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored private let api: NativeAPI

    init(api: NativeAPI = NativeAPI()) { self.api = api }

    func load(day: Date, group: String, institutionID: String, force: Bool = false) async {
        let wanted = NSKDate.key(day)
        guard !group.isEmpty else { return }
        if !force, let savedAt = loadedAt[wanted], savedAt.duration(to: .now) < .seconds(300) { return }
        do {
            let lessons = try await api.lessons(for: day, group: group, institutionID: institutionID)
            guard !Task.isCancelled else { return }
            loaded[wanted] = lessons
            loadedAt[wanted] = .now
            failedDays.remove(wanted)
        } catch {
            if !Task.isCancelled { failedDays.insert(wanted) }
        }
    }
}

private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.title; configuration.icon }
    }
}

private extension DateFormatter {
    static let friendWeekday: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateFormat = "EEEEEE"
        return formatter
    }()
}
