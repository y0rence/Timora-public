import SwiftUI

/// Избранное: пары и преподаватели, отмеченные закладкой. Свайп влево открывает «Убрать» —
/// закладку всегда можно вернуть, поэтому это безопасное действие.
struct FavoritesView: View {
    @Environment(AppStore.self) private var store
    @State private var swipeOpenID: String?

    private var favoriteTeachers: [Teacher] {
        store.favoriteTeacherNames.map { name in
            store.teachers.first { $0.name == name } ?? Teacher(name: name, subjects: [], email: "")
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if store.favoriteLessons.isEmpty, store.favoriteTeacherNames.isEmpty {
                    TimoraEmptyState(
                        icon: "bookmark",
                        title: "Пока пусто",
                        message: "Нажмите закладку на паре или преподавателе, либо смахните карточку вправо — она появится здесь."
                    )
                } else {
                    if !store.favoriteLessons.isEmpty {
                        TimoraSectionTitle(title: "Пары", trailing: "\(store.favoriteLessons.count)")
                            .padding(.bottom, Timora.Spacing.m)
                        VStack(spacing: Timora.Spacing.m) {
                            ForEach(store.favoriteLessons) { item in
                                TimoraSwipeCard(
                                    id: "lesson|" + item.id,
                                    openID: $swipeOpenID,
                                    trailing: [SwipeAction(title: "Убрать", icon: "bookmark.slash", tint: Timora.Color.critical) {
                                        withAnimation(.easeInOut(duration: 0.25)) { store.removeFavoriteLesson(item) }
                                    }]
                                ) {
                                    FavoriteLessonRow(item: item) {
                                        withAnimation(.easeInOut(duration: 0.25)) { store.removeFavoriteLesson(item) }
                                    }
                                }
                            }
                        }
                    }
                    if !store.favoriteTeacherNames.isEmpty {
                        TimoraSectionTitle(title: "Преподаватели", trailing: "\(store.favoriteTeacherNames.count)")
                            .padding(.top, store.favoriteLessons.isEmpty ? 0 : Timora.Spacing.xxl)
                            .padding(.bottom, Timora.Spacing.m)
                        VStack(spacing: Timora.Spacing.m) {
                            ForEach(favoriteTeachers, id: \.name) { teacher in
                                TimoraSwipeCard(
                                    id: "teacher|" + teacher.name,
                                    openID: $swipeOpenID,
                                    trailing: [SwipeAction(title: "Убрать", icon: "bookmark.slash", tint: Timora.Color.critical) {
                                        withAnimation(.easeInOut(duration: 0.25)) { store.toggleFavorite(teacher) }
                                    }]
                                ) {
                                    NavigationLink { TeacherScheduleView(teacher: teacher) } label: {
                                        FavoriteTeacherRow(teacher: teacher) {
                                            withAnimation(.easeInOut(duration: 0.25)) { store.toggleFavorite(teacher) }
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
            .timoraScreenPadding()
            .padding(.top, Timora.Spacing.s)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .timoraScreenBackground()
        .navigationTitle("Избранное")
        .navigationBarTitleDisplayMode(.inline)
        .task { if store.teachers.isEmpty { await store.timoraLoadTeachers() } }
    }
}

private struct FavoriteLessonRow: View {
    let item: FavoriteLesson
    let remove: () -> Void

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            VStack(alignment: .leading, spacing: 3) {
                Text(Tr.subject(item.name))
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                    .multilineTextAlignment(.leading)
                let detail = [item.type, item.teacher].filter { !$0.isEmpty }.joined(separator: " · ")
                if !detail.isEmpty {
                    Text(Tr.person(detail))
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: Timora.Spacing.s)
            FavoriteBookmarkButton(isOn: true, action: remove)
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
        .frame(maxWidth: .infinity, minHeight: Timora.Size.row, alignment: .leading)
        .timoraCard(radius: Timora.Radius.medium)
    }
}

private struct FavoriteTeacherRow: View {
    let teacher: Teacher
    let remove: () -> Void

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            VStack(alignment: .leading, spacing: 3) {
                Text(teacher.name)
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                    .multilineTextAlignment(.leading)
                if !teacher.subjects.isEmpty {
                    Text(teacher.subjects.prefix(2).joined(separator: " · "))
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: Timora.Spacing.s)
            FavoriteBookmarkButton(isOn: true, action: remove)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Timora.Color.inkTertiary)
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
        .frame(maxWidth: .infinity, minHeight: Timora.Size.row, alignment: .leading)
        .timoraCard(radius: Timora.Radius.medium)
    }
}
