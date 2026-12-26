import SwiftUI
import UIKit

/// Друзья (27.10.2026): кто из друзей сейчас на паре и полное расписание друга.
///
/// Включаются в настройках (по умолчанию выключены) — тогда на главной вместо «Ближайшего дедлайна» видно избранных
/// друзей: «на паре: Физика до 11:25» или «сегодня пар нет — отдыхает».
///
/// Друг по ID Timora (короткий номер из профиля) — через запрос: только когда друг его примет, приходят его ФИО,
/// фото, вуз и группа (сервер: friends.py). Друг вручную — имя, вуз и группа, хранится только на этом устройстве.
/// Избранные — тоже только на устройстве.
struct Friend: Identifiable, Codable, Hashable, Sendable {
    /// «acc:1234» — друг по ID, «man:<uuid>» — добавлен вручную.
    let id: String
    var number: Int?
    var firstName: String
    var lastName: String
    var institutionID: String
    var group: String
    var avatarVersion: Int = 0

    var isManual: Bool { number == nil }
    var name: String { [firstName, lastName].filter { !$0.isEmpty }.joined(separator: " ") }
    var avatarKey: String? { number.flatMap { avatarVersion > 0 ? "\($0)-\(avatarVersion)" : nil } }

    func matches(_ query: String) -> Bool {
        let text = "\(name) \(group) \(number.map(String.init) ?? "")"
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { text.localizedStandardContains($0) }
    }
    var initials: String {
        let letters = [firstName, lastName].compactMap { $0.first }.map(String.init)
        return letters.isEmpty ? "?" : letters.joined().uppercased()
    }
}

/// Что делает друг прямо сейчас — по его расписанию на сегодня.
enum FriendStatus: Equatable {
    case loading
    case unknown
    case inLesson(Lesson)
    case next(Lesson)
    case finished
    case resting

    var text: String {
        switch self {
        case .loading: return "Смотрим расписание…"
        case .unknown: return "Расписание недоступно"
        case .inLesson(let lesson): return "На паре: \(lesson.name) · до \(lesson.end)"
        case .next(let lesson): return "Следующая в \(lesson.start): \(lesson.name)"
        case .finished: return "Пары закончились"
        case .resting: return "Сегодня пар нет — отдыхает"
        }
    }

    var isBusy: Bool { if case .inLesson = self { return true } else { return false } }

    static func of(_ lessons: [Lesson], at date: Date = .timoraNow) -> FriendStatus {
        guard !lessons.isEmpty else { return .resting }
        let now = TimoraClock.currentMinutes(date)
        let sorted = lessons.sorted { ($0.startMinutes ?? 0) < ($1.startMinutes ?? 0) }
        if let current = sorted.first(where: { ($0.startMinutes ?? .max) <= now && now < ($0.endMinutes ?? .min) }) {
            return .inLesson(current)
        }
        if let next = sorted.first(where: { ($0.startMinutes ?? .min) > now }) { return .next(next) }
        return .finished
    }
}

struct FriendRequest: Identifiable, Hashable, Sendable {
    let number: Int
    let firstName: String
    let lastName: String
    var id: Int { number }
    var name: String { [firstName, lastName].filter { !$0.isEmpty }.joined(separator: " ") }
}

@MainActor
@Observable
final class FriendsStore {
    static let shared = FriendsStore()

    static let enabledKey = "timora.friends.on"
    private static let manualKey = "timora.friends.manual"
    private static let favoritesKey = "timora.friends.favorites"
    private static let accountCacheKey = "timora.friends.accounts"

    private struct ScheduleSource: Hashable, Sendable {
        let institution: String
        let group: String
    }

    /// Друзья вместо «Ближайшего дедлайна» на главной. По умолчанию выключено.
    private(set) var isEnabled = UserDefaults.standard.bool(forKey: FriendsStore.enabledKey)
    private(set) var accountFriends: [Friend] = FriendsStore.loadList(FriendsStore.accountCacheKey)
    private(set) var manualFriends: [Friend] = FriendsStore.loadList(FriendsStore.manualKey)
    private(set) var favorites: Set<String> = Set(UserDefaults.standard.stringArray(forKey: FriendsStore.favoritesKey) ?? [])
    private(set) var incoming: [FriendRequest] = []
    private(set) var outgoing: [Int] = []
    private(set) var myNumber: Int?
    private(set) var isRefreshing = false
    private(set) var errorText: String?
    /// Расписание друзей на сегодня: id друга → пары (nil — ещё не загружено, сбой — `failed`).
    private(set) var today: [String: [Lesson]] = [:]
    private(set) var failed: Set<String> = []
    private(set) var avatars: [String: UIImage] = [:]

    @ObservationIgnored private let client: TimoraAppClient
    @ObservationIgnored private let api: NativeAPI
    @ObservationIgnored private var todayLoadedAt: [String: Date] = [:]
    @ObservationIgnored private var todayDay = ""
    @ObservationIgnored private var avatarRequests: Set<String> = []
    @ObservationIgnored private var scheduleRequests: Set<String> = []
    @ObservationIgnored private var pendingActions: Set<Int> = []

    /// Инъекция для тестов (аудит 17.12): подставляет заглушки сети. В приложении — общие клиенты.
    init(client: TimoraAppClient = .shared, api: NativeAPI = NativeAPI()) {
        self.client = client
        self.api = api
    }

    var all: [Friend] {
        (accountFriends + manualFriends).sorted { left, right in
            let a = favorites.contains(left.id), b = favorites.contains(right.id)
            return a == b ? left.name.localizedCompare(right.name) == .orderedAscending : a
        }
    }

    var favoriteFriends: [Friend] { all.filter { favorites.contains($0.id) } }

    func setEnabled(_ on: Bool) {
        isEnabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on { Task { await refresh() } }
    }

    func status(of friend: Friend) -> FriendStatus {
        if let lessons = today[friend.id] { return FriendStatus.of(lessons) }
        return failed.contains(friend.id) ? .unknown : .loading
    }

    func isFavorite(_ friend: Friend) -> Bool { favorites.contains(friend.id) }

    func toggleFavorite(_ friend: Friend) {
        if favorites.contains(friend.id) { favorites.remove(friend.id) } else { favorites.insert(friend.id) }
        UserDefaults.standard.set(Array(favorites), forKey: Self.favoritesKey)
    }

    // MARK: Сервер

    private struct ListResponse: Decodable {
        struct Card: Decodable {
            let number: Int
            let firstName: String
            let lastName: String
            let group: String?
            let institution: String?
            let avatarVersion: Int?
        }
        struct Pending: Decodable { let number: Int }
        let friends: [Card]
        let incoming: [Card]
        let outgoing: [Pending]
        let number: Int?
    }

    private struct StatusResponse: Decodable { let status: String? }
    private struct AvatarResponse: Decodable {
        struct Avatar: Decodable { let data: String }
        let avatar: Avatar?
    }

    /// Друзья по ID, входящие и свои запросы. Сеть недоступна — остаются сохранённые.
    @ObservationIgnored private var generation = UUID()

    func refresh() async {
        guard !isRefreshing else { return }
        let request = generation
        isRefreshing = true
        defer { if request == generation { isRefreshing = false } }
        do {
            let response: ListResponse = try await client.post("friends/list")
            guard request == generation, !Task.isCancelled else { return }
            errorText = nil
            myNumber = response.number
            accountFriends = response.friends.map {
                Friend(id: "acc:\($0.number)", number: $0.number, firstName: $0.firstName, lastName: $0.lastName,
                       institutionID: $0.institution ?? "", group: $0.group ?? "", avatarVersion: $0.avatarVersion ?? 0)
            }
            incoming = response.incoming.map { FriendRequest(number: $0.number, firstName: $0.firstName, lastName: $0.lastName) }
            outgoing = response.outgoing.map(\.number)
            Self.saveList(accountFriends, key: Self.accountCacheKey)
            // Удалённые с другой стороны больше не в избранном.
            let ids = Set(all.map(\.id))
            if !favorites.isSubset(of: ids) {
                favorites = favorites.intersection(ids)
                UserDefaults.standard.set(Array(favorites), forKey: Self.favoritesKey)
            }
        } catch {
            guard request == generation, !Task.isCancelled else { return }
            errorText = "Не удалось обновить друзей: \(TimoraErrorText.describe(error))"
        }
    }

    /// Запрос в друзья по ID. Возвращает текст для человека.
    func request(number: Int) async -> String {
        do {
            let response: StatusResponse = try await client.post("friends/request", ["number": number])
            await refresh()
            switch response.status {
            case "accepted": return "Готово — вы друзья"
            case "already": return "Вы уже друзья"
            default: return "Запрос отправлен. Как только друг подтвердит, появятся его ФИО, фото и расписание"
            }
        } catch {
            return TimoraErrorText.describe(error)
        }
    }

    func answer(_ request: FriendRequest, accept: Bool) async {
        guard pendingActions.insert(request.number).inserted else { return }
        defer { pendingActions.remove(request.number) }
        do {
            try await client.send("friends/answer", ["number": request.number, "accept": accept])
            incoming.removeAll { $0.number == request.number }
            await refresh()
        } catch { errorText = TimoraAppError.describe(error) }
    }

    func cancelRequest(_ number: Int) async {
        guard pendingActions.insert(number).inserted else { return }
        defer { pendingActions.remove(number) }
        do {
            try await client.send("friends/remove", ["number": number])
            outgoing.removeAll { $0 == number }
            errorText = nil
        } catch { errorText = TimoraAppError.describe(error) }
    }

    func remove(_ friend: Friend) async {
        if let number = friend.number {
            guard pendingActions.insert(number).inserted else { return }
            defer { pendingActions.remove(number) }
            do { try await client.send("friends/remove", ["number": number]) }
            catch { errorText = TimoraAppError.describe(error); return }
        }
        favorites.remove(friend.id)
        UserDefaults.standard.set(Array(favorites), forKey: Self.favoritesKey)
        if friend.isManual {
            manualFriends.removeAll { $0.id == friend.id }
            Self.saveList(manualFriends, key: Self.manualKey)
        } else {
            accountFriends.removeAll { $0.id == friend.id }
            Self.saveList(accountFriends, key: Self.accountCacheKey)
        }
        // Фото удалённого друга на этом устройстве больше не нужно (аудит 17.12, IOS-099: чистили только reset).
        if let key = friend.avatarKey {
            let url = Self.avatarURL(key)
            Self.avatarQueue.async { try? FileManager.default.removeItem(at: url) }
        }
        errorText = nil
    }

    func addManual(name: String, institutionID: String, group: String) {
        let parts = name.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", maxSplits: 1).map(String.init)
        let friend = Friend(id: "man:\(UUID().uuidString)", number: nil, firstName: parts.first ?? "",
                            lastName: parts.count > 1 ? parts[1] : "", institutionID: institutionID, group: group)
        manualFriends.append(friend)
        Self.saveList(manualFriends, key: Self.manualKey)
        Task { await loadToday(for: [friend]) }
    }

    // MARK: Расписание и фото

    /// Пары друзей на сегодня — не чаще раза в 10 минут на друга, по четыре запроса одновременно.
    func loadToday(for friends: [Friend], force: Bool = false) async {
        let day = NSKDate.key(.timoraNow)
        if day != todayDay {
            todayDay = day
            today = [:]
            todayLoadedAt = [:]
            failed = []
        }
        let due = friends.filter { friend in
            guard !friend.group.isEmpty, !scheduleRequests.contains("\(day)|\(friend.id)") else { return false }
            guard !force, let at = todayLoadedAt[friend.id] else { return true }
            return Date().timeIntervalSince(at) > 600
        }
        guard !due.isEmpty else { return }
        let keys = due.map { "\(day)|\($0.id)" }
        let request = generation
        scheduleRequests.formUnion(keys)
        defer { if request == generation { scheduleRequests.subtract(keys) } }
        let targets = Dictionary(grouping: due) { ScheduleSource(institution: $0.institutionID, group: $0.group) }
        let sources = Array(targets.keys)
        let api = api
        let now = Date.timoraNow
        for start in stride(from: 0, to: sources.count, by: 4) {
            let batch = sources[start..<min(start + 4, sources.count)]
            let results = await withTaskGroup(of: (ScheduleSource, [Lesson]?).self) { group in
                for source in batch {
                    group.addTask {
                        let lessons = try? await api.lessons(for: now, group: source.group, institutionID: source.institution)
                        return (source, lessons)
                    }
                }
                var collected: [(ScheduleSource, [Lesson]?)] = []
                for await result in group { collected.append(result) }
                return collected
            }
            guard request == generation, todayDay == day, !Task.isCancelled else { return }
            for (source, lessons) in results {
                for friend in targets[source] ?? [] {
                    todayLoadedAt[friend.id] = Date()
                    if let lessons {
                        today[friend.id] = lessons
                        failed.remove(friend.id)
                    } else if today[friend.id] == nil {
                        failed.insert(friend.id)
                    }
                }
            }
        }
    }

    /// Фото друга по ID — один раз на версию (файл в кэше), у добавленных вручную фото нет.
    func avatar(for friend: Friend) -> UIImage? {
        friend.avatarKey.flatMap { avatars[$0] }
    }

    func loadAvatar(for friend: Friend) async {
        guard let number = friend.number, let key = friend.avatarKey, avatars[key] == nil,
              avatarRequests.insert(key).inserted else { return }
        let request = generation
        defer { if request == generation { avatarRequests.remove(key) } }
        let url = Self.avatarURL(key)
        let cached = await Task.detached(priority: .utility) {
            guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  Date().timeIntervalSince(date) < 7 * 86_400 else { return nil as Data? }
            return try? Data(contentsOf: url, options: .mappedIfSafe)
        }.value
        guard request == generation, !Task.isCancelled else { return }
        if let cached, let image = UIImage(data: cached) {
            avatars[key] = image
            return
        }
        guard !Task.isCancelled,
              let response: AvatarResponse = try? await client.post("friends/avatar", ["number": number]),
              let base64 = response.avatar?.data, let data = Data(base64Encoded: base64),
              let image = UIImage(data: data), request == generation, !Task.isCancelled else { return }
        avatars[key] = image
        Self.avatarQueue.async {
            let folder = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            let items = (try? FileManager.default.contentsOfDirectory(at: folder,
                                                                      includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            let order = items.map { file in
                (file, (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
            }.sorted { $0.1 > $1.1 }
            for (index, entry) in order.enumerated() where index >= 64 || Date().timeIntervalSince(entry.1) >= 7 * 86_400 {
                try? FileManager.default.removeItem(at: entry.0)
            }
        }
    }

    /// Внутренняя и для тестов (аудит 17.12): serial-очередь, барьером по ней тесты проверяют записанные файлы.
    static let avatarQueue = DispatchQueue(label: "ru.timora.friends-avatars", qos: .utility)

    /// Папка кэша аватаров для тестов (аудит 17.12): nil — настоящая caches/friend-avatars.
    static var avatarFolderOverride: URL?

    private static func avatarURL(_ key: String) -> URL {
        let folder = avatarFolderOverride ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "friend-avatars")
        return folder.appending(path: "\(key).jpg")
    }

    // MARK: Хранение

    private static func loadList(_ key: String) -> [Friend] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Friend].self, from: data)) ?? []
    }

    private static func saveList(_ list: [Friend], key: String) {
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: key) }
    }

    /// Выход из аккаунта: друзья принадлежат аккаунту и этому устройству.
    func reset() {
        generation = UUID()
        isRefreshing = false
        myNumber = nil
        errorText = nil
        avatars.removeAll()
        avatarRequests.removeAll()
        scheduleRequests.removeAll()
        todayLoadedAt.removeAll()
        failed.removeAll()
        let folder = Self.avatarURL("").deletingLastPathComponent()
        Self.avatarQueue.async { try? FileManager.default.removeItem(at: folder) }
        accountFriends = []
        manualFriends = []
        favorites = []
        incoming = []
        outgoing = []
        today = [:]
        for key in [Self.manualKey, Self.favoritesKey, Self.accountCacheKey] { UserDefaults.standard.removeObject(forKey: key) }
    }
}
