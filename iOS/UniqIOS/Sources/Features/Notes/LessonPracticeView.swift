import SwiftUI

/// «Карточки и тест» у пары: наборы карточек этой пары и подготовка к тесту.
///
/// Число наборов берём из общей ленты (`PracticeStore.feed`), а не спрашиваем сервер для каждой
/// строки расписания — раньше на каждую пару уходил отдельный запрос.
struct LessonPracticeAccessory: View {
    let day: String
    let lesson: Lesson
    var compact = false
    var onHero = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var session: TimoraSession
    private var practice = PracticeStore.shared
    @State private var screen: Screen?

    private enum Screen: String, Identifiable {
        case cards, quiz
        var id: String { rawValue }
    }

    private var scope: PracticeScope {
        .lesson("\(day)|\(lesson.start)|\(String(lesson.name.prefix(350)))",
                owner: session.account?.id ?? TimoraDeviceID.current,
                institution: store.currentInstitution.id, group: store.group)
    }

    /// Наборы этой пары, о которых уже знает лента.
    private var deckCount: Int {
        practice.feed.filter { !$0.personal && $0.lesson == scope.lesson }.count
    }

    var body: some View {
        HStack(spacing: 0) {
            Menu {
                Button("Карточки пары", systemImage: "rectangle.on.rectangle") { screen = .cards }
                Button("Подготовка к тесту", systemImage: "list.clipboard") { screen = .quiz }
            } label: {
                if compact {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 44, height: 44)
                } else {
                    Label("Карточки и тест", systemImage: "plus.circle.fill")
                        .font(Timora.Font.captionStrong)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .background(Timora.Color.surfaceMuted, in: Capsule())
                }
            }
            .accessibilityLabel("Карточки и подготовка к тесту")

            if deckCount > 0 {
                Button { screen = .cards } label: {
                    Image(systemName: "rectangle.on.rectangle")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .overlay(alignment: .topTrailing) {
                            Text("\(min(deckCount, 99))")
                                .font(.system(size: 10, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(onHero ? Timora.Color.ink : Timora.Color.onInk)
                                .padding(.horizontal, 4.5)
                                .frame(minHeight: 15)
                                .background(onHero ? Timora.Color.onInk : Timora.Color.ink, in: Capsule())
                                .offset(x: -5, y: 7)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Карточки пары: \(deckCount)")
            }
        }
        .foregroundStyle(onHero ? Timora.Color.onInk : Timora.Color.ink)
        .task(id: scope) {
            if practice.feedState == .idle { await practice.loadFeed(force: false) }
        }
        .fullScreenCover(item: $screen) { destination in
            Group {
                if destination == .cards { LessonFlashcardsView(scope: scope) }
                else { QuizPracticeView(isModal: true) }
            }
            .preferredColorScheme(colorScheme)
        }
    }
}
