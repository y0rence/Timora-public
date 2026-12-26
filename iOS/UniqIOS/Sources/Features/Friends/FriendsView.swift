import SwiftUI

/// «Друзья»: ваш ID, входящие запросы, друзья с текущей парой (звёздочка — на главную), свои неотвеченные запросы.
struct FriendsView: View {
    @Environment(AppStore.self) private var store
    @State private var adding = false
    @State private var removing: Friend?
    @State private var query = ""
    private var friends: FriendsStore { .shared }

    var body: some View {
        let all = friends.all
        let visible = all.filter { $0.matches(query) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Timora.Spacing.xl) {
                if let number = friends.myNumber {
                    myIDCard(number)
                }
                SettingsToggleRow(title: "Друзья на главной", subtitle: "Показывать избранных и их ближайшие пары",
                                  systemImage: "person.2", isOn: Binding(get: { friends.isEnabled }, set: { friends.setEnabled($0) }))
                    .timoraCard(radius: Timora.Radius.large)
                if !friends.incoming.isEmpty {
                    section("Хотят добавить вас") {
                        ForEach(friends.incoming) { request in
                            IncomingRequestRow(request: request)
                        }
                    }
                }
                if let error = friends.errorText {
                    TimoraOfflineNotice(message: error)
                }
                section(all.isEmpty ? "Друзья" : "Друзья · \(visible.count)") {
                    if all.isEmpty && friends.isRefreshing {
                        ProgressView("Загружаем друзей…")
                            .frame(maxWidth: .infinity, minHeight: 80)
                    } else if all.isEmpty {
                        TimoraEmptyState(icon: "person.2", title: "Пока никого",
                                         message: "Добавьте друга по его ID из профиля Timora — после подтверждения подтянутся ФИО, фото и расписание. Или вручную: имя, вуз и группа.")
                    } else if visible.isEmpty {
                        TimoraEmptyState(icon: "magnifyingglass", title: "Никого не нашли",
                                         message: "Проверьте имя, номер группы или ID.")
                    } else {
                        ForEach(visible) { friend in
                            FriendRow(friend: friend, status: friends.status(of: friend))
                            .contextMenu {
                                Button(friends.isFavorite(friend) ? "Убрать с главной" : "На главную",
                                       systemImage: friends.isFavorite(friend) ? "star.slash" : "star") {
                                    friends.toggleFavorite(friend)
                                }
                                Button("Удалить из друзей", systemImage: "person.badge.minus", role: .destructive) {
                                    removing = friend
                                }
                            }
                        }
                    }
                }
                if !friends.outgoing.isEmpty {
                    section("Ждут подтверждения") {
                        ForEach(friends.outgoing, id: \.self) { number in
                            HStack {
                                Label("ID \(number)", systemImage: "hourglass")
                                    .font(Timora.Font.calloutStrong)
                                    .foregroundStyle(Timora.Color.ink)
                                Spacer()
                                Button("Отменить") { Task { await friends.cancelRequest(number) } }
                                    .font(Timora.Font.captionStrong)
                                    .foregroundStyle(Timora.Color.inkSecondary)
                            }
                            .padding(Timora.Spacing.l)
                            .timoraCard(radius: Timora.Radius.large)
                        }
                    }
                }
            }
            .timoraScreenPadding()
            .padding(.vertical, Timora.Spacing.l)
        }
        .refreshable {
            await friends.refresh()
            await friends.loadToday(for: friends.all, force: true)
        }
        .timoraScreenBackground()
        .navigationTitle("Друзья")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: Tr.t("Имя, группа или ID"))
        .safeAreaInset(edge: .bottom) {
            TimoraPrimaryButton(title: "Добавить друга") { adding = true }
                .timoraScreenPadding()
                .padding(.bottom, Timora.Spacing.s)
        }
        .sheet(isPresented: $adding) {
            AddFriendSheet()
                .presentationDetents([.large])
        }
        .confirmationDialog("Удалить \(removing?.name ?? "друга") из друзей?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                if let friend = removing { Task { await friends.remove(friend) } }
                removing = nil
            }
        }
        .task {
            await friends.refresh()
            await friends.loadToday(for: friends.all)
        }
    }

    private func myIDCard(_ number: Int) -> some View {
        HStack(spacing: Timora.Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Ваш ID: \(number)")
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                Text("Сообщите его другу — он добавит вас, а вы подтвердите запрос здесь")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            ShareLink(item: "Добавь меня в друзья в Timora: мой ID \(number)") {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Timora.Color.ink)
                    .frame(width: 36, height: 36)
                    .background(Timora.Color.surfaceMuted)
                    .clipShape(Circle())
            }
            .accessibilityLabel("Поделиться ID")
        }
        .padding(Timora.Spacing.l)
        .timoraCard(radius: Timora.Radius.large)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        LazyVStack(alignment: .leading, spacing: Timora.Spacing.s) {
            Text(title)
                .font(Timora.Font.headline)
                .foregroundStyle(Timora.Color.inkSecondary)
                .padding(.leading, Timora.Spacing.xs)
            content()
        }
    }
}

/// Друг: фото или инициалы, имя, вуз и группа, что делает сейчас; звёздочка — показывать на главной.
struct FriendRow: View {
    let friend: Friend
    let status: FriendStatus
    var compact = false
    private var friends: FriendsStore { .shared }

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            if compact {
                summary
            } else {
                NavigationLink { FriendScheduleView(friend: friend) } label: { summary }
                    .buttonStyle(.plain)
                Button { friends.toggleFavorite(friend) } label: {
                    Image(systemName: friends.isFavorite(friend) ? "star.fill" : "star")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(friends.isFavorite(friend) ? Timora.Color.warning : Timora.Color.inkTertiary)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(friends.isFavorite(friend) ? "Убрать с главной" : "Показывать на главной")
            }
        }
        .padding(compact ? 0 : Timora.Spacing.l)
        .modifier(FriendCardModifier(enabled: !compact))
    }

    private var summary: some View {
        HStack(spacing: Timora.Spacing.m) {
            FriendAvatar(friend: friend, size: compact ? 34 : 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(friend.name.isEmpty ? "Без имени" : friend.name)
                    .font(compact ? Timora.Font.calloutStrong : Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(1)
                if !compact {
                    Text([friend.group, AcademicInstitution.title(for: friend.institutionID)].filter { !$0.isEmpty }
                        .joined(separator: " · "))
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkTertiary)
                        .lineLimit(1)
                }
                Text(status.text)
                    .font(Timora.Font.caption)
                    .foregroundStyle(status.isBusy ? Timora.Color.positive : Timora.Color.inkSecondary)
                    .lineLimit(compact ? 1 : 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct FriendCardModifier: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.timoraCard(radius: Timora.Radius.large) } else { content }
    }
}

struct FriendAvatar: View {
    let friend: Friend
    let size: CGFloat

    var body: some View {
        Group {
            if let image = FriendsStore.shared.avatar(for: friend) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Text(friend.initials)
                    .font(.system(size: size * 0.38, weight: .bold))
                    .foregroundStyle(Timora.Color.onInk)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(friend.isManual ? Timora.Color.inkTertiary : Timora.Color.ink)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
        .task(id: friend.avatarKey) { await FriendsStore.shared.loadAvatar(for: friend) }
    }
}

private struct IncomingRequestRow: View {
    let request: FriendRequest
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(request.name.isEmpty ? "ID \(request.number)" : request.name)
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                Text("ID \(request.number) · хочет видеть ваши пары, вы — его")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            HStack(spacing: Timora.Spacing.s) {
                Button("Принять") { answer(true) }
                    .buttonStyle(.borderedProminent)
                    .tint(Timora.Color.ink)
                Button("Отклонить") { answer(false) }
                    .buttonStyle(.bordered)
                    .tint(Timora.Color.inkSecondary)
            }
            .font(Timora.Font.calloutStrong)
            .disabled(busy)
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.large)
    }

    private func answer(_ accept: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            await FriendsStore.shared.answer(request, accept: accept)
        }
    }
}

extension AcademicInstitution {
    /// Короткое название вуза по id (для подписи у друга).
    static func title(for id: String) -> String {
        guard !id.isEmpty else { return "" }
        return all.first { $0.id == id }?.title ?? id.uppercased()
    }
}
