import SwiftUI

/// Пересдачи и другие события сессии: дата, предмет, тип работы, время и сколько осталось.
struct RetakesView: View {
    @Environment(AppStore.self) private var store
    /// Выбранная сессия таблицы пересдач («Летняя сессия 2025/2026»); пусто — первая.
    @State private var session = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(store.timoraUpcomingExams.count) \(TimoraPlural.pick(store.timoraUpcomingExams.count, "предстоящее событие", "предстоящих события", "предстоящих событий"))")
                    .font(Timora.Font.callout)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .padding(.top, Timora.Spacing.s)

                content
                    .padding(.top, Timora.Spacing.l)

                if !store.retakes.isEmpty {
                    TimoraSectionTitle(title: "Пересдачи по вашей группе", trailing: "\(store.retakes.filter { !$0.isPast }.count)")
                        .padding(.top, Timora.Spacing.xxxl)
                        .padding(.bottom, Timora.Spacing.m)

                    Text("Из общей таблицы вуза — все сессии. Колокольчик — напомним накануне вечером и за пару часов.")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .padding(.bottom, Timora.Spacing.m)

                    if sessions.count > 1 {
                        // В таблице вуза у каждой сессии свой лист — переключаемся между ними.
                        Picker("Сессия", selection: Binding(get: { currentSession }, set: { session = $0 })) {
                            ForEach(sessions, id: \.self) { title in
                                Text(title.replacingOccurrences(of: " сессия", with: "")).tag(title)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.bottom, Timora.Spacing.m)
                    }

                    VStack(spacing: Timora.Spacing.m) {
                        ForEach(visibleRetakes) { retake in
                            RetakeRow(retake: retake, group: store.group)
                        }
                    }
                }

                if !pastExams.isEmpty {
                    TimoraSectionTitle(title: "Прошедшие")
                        .padding(.top, Timora.Spacing.xxxl)
                        .padding(.bottom, Timora.Spacing.m)

                    VStack(spacing: Timora.Spacing.m) {
                        ForEach(pastExams.prefix(10)) { exam in
                            DeadlineRow(exam: exam)
                                .opacity(0.6)
                        }
                    }
                }
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .refreshable {
            await store.timoraLoadStudy(force: true)
            await store.timoraLoadRetakes(force: true)
        }
        .timoraScreenBackground()
        .navigationTitle("Пересдачи и экзамены")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if store.exams.isEmpty { await store.timoraLoadStudy() }
            await store.timoraLoadRetakes()
            await RetakeReminders.shared.load(group: store.group)
        }
    }

    /// Сессии в порядке таблицы ответа (свежая — первой).
    private var sessions: [String] {
        var seen: [String] = []
        for retake in store.retakes {
            let title = retake.session ?? ""
            if !title.isEmpty, !seen.contains(title) { seen.append(title) }
        }
        return seen
    }

    private var currentSession: String { sessions.contains(session) ? session : (sessions.first ?? "") }

    private var visibleRetakes: [Retake] {
        let wanted = currentSession
        return wanted.isEmpty ? store.retakes : store.retakes.filter { ($0.session ?? "") == wanted }
    }

    @ViewBuilder
    private var content: some View {
        switch store.studyState {
        case .loading where store.exams.isEmpty:
            TimoraSkeletonList(count: 3)
        case .failed(let message):
            TimoraErrorState(message: message) {
                Task { await store.timoraLoadStudy(force: true) }
            }
        default:
            if store.timoraUpcomingExams.isEmpty {
                TimoraEmptyState(
                    icon: "checkmark.circle",
                    title: "Предстоящих экзаменов пока нет",
                    message: "Экзамены, зачёты и пересдачи появятся здесь из расписания сессии."
                )
            } else {
                VStack(spacing: Timora.Spacing.l) {
                    ForEach(store.timoraUpcomingExams) { exam in
                        RetakeCard(exam: exam)
                    }
                }
            }
        }
    }

    private var pastExams: [Exam] {
        let today = Calendar.current.startOfDay(for: Date())
        return store.exams
            .filter { exam in
                guard let date = exam.parsedDate else { return exam.status == "past" }
                return date < today
            }
            .sorted { left, right in
                (left.parsedDate ?? .distantPast) > (right.parsedDate ?? .distantPast)
            }
    }
}

struct RetakeCard: View {
    let exam: Exam

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                TimoraOverline(text: exam.kindTitle)
                Spacer()
                if let change = exam.changeTitle {
                    TimoraBadge(text: change, style: .neutral)
                } else if let days = exam.daysRemainingText {
                    TimoraBadge(text: days.uppercased(), style: .ink)
                }
            }

            Text(Tr.subject(exam.discipline))
                .font(Timora.Font.cardTitle)
                .foregroundStyle(Timora.Color.ink)
                .padding(.top, Timora.Spacing.m)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: Timora.Spacing.l) {
                Label(exam.date, systemImage: "calendar")
                if !exam.time.isEmpty {
                    Label(exam.time, systemImage: "clock")
                }
                if !exam.room.isEmpty {
                    Label("ауд. \(exam.room)", systemImage: "mappin.and.ellipse")
                }
            }
            .font(Timora.Font.caption)
            .foregroundStyle(Timora.Color.inkSecondary)
            .padding(.top, Timora.Spacing.m)

            if !exam.teacher.isEmpty {
                Label(Tr.person(exam.teacher), systemImage: "person")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .padding(.top, Timora.Spacing.s)
            }
        }
        .padding(Timora.Spacing.l + 2)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .timoraCard(radius: Timora.Radius.card, shadow: true)
        .accessibilityElement(children: .combine)
    }
}


/// Строка пересдачи из таблицы вуза.
private struct RetakeRow: View {
    @Environment(AppStore.self) private var store
    let retake: Retake
    let group: String
    private var reminders: RetakeReminders { .shared }

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            VStack(alignment: .leading, spacing: 2.5) {
                Text(retake.discipline)
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(subtitle)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: Timora.Spacing.s)
            VStack(alignment: .trailing, spacing: Timora.Spacing.xs) {
                TimoraBadge(
                    text: retake.isPast ? "ПРОШЛА" : (retake.isScheduled ? retake.date : "Дата позже"),
                    style: retake.isPast ? .neutral : (retake.isScheduled ? .ink : .neutral)
                )
                if !retake.isPast, retake.key != nil {
                    Button {
                        Task { store.toast = await reminders.toggle(retake, group: group) }
                    } label: {
                        Image(systemName: reminders.isOn(retake) ? "bell.fill" : "bell")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(reminders.isOn(retake) ? Timora.Color.positive : Timora.Color.inkSecondary)
                            .frame(width: 34, height: 34)
                            .background(Timora.Color.surfaceMuted)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(reminders.isOn(retake) ? "Выключить напоминание" : "Напомнить о пересдаче")
                }
            }
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
        .frame(minHeight: Timora.Size.row)
        .timoraCard(radius: Timora.Radius.medium)
        .opacity(retake.isPast ? 0.6 : 1)
    }

    private var subtitle: String {
        let kind = [retake.control ?? "", retake.semester].filter { !$0.isEmpty }.joined(separator: " · ")
        let parts = [kind, retake.teacher, retake.placeText, retake.note ?? ""].filter { !$0.isEmpty }
        return parts.isEmpty ? "Кафедра назначит время" : parts.joined(separator: " · ")
    }
}
