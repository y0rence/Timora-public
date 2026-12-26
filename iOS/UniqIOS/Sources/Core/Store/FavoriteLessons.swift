import Foundation

/// Пара в избранном. Ключ — предмет и тип, поэтому закладка относится ко всему повторяющемуся занятию,
/// а не к одной дате: сегодняшняя лекция остаётся в избранном и на следующей неделе.
struct FavoriteLesson: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let type: String
    var teacher: String
    var room: String
    var start: String

    static let defaultsKey = "lessons.favorites"

    static func key(for lesson: Lesson) -> String {
        let name = lesson.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let type = lesson.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(name)|\(type)"
    }

    init(_ lesson: Lesson) {
        id = FavoriteLesson.key(for: lesson)
        name = lesson.name
        type = lesson.type
        teacher = lesson.teacherText
        room = lesson.roomText
        start = lesson.start
    }

    static func scopeKey(institution: String, group: String) -> String {
        "\(defaultsKey).\(institution.utf8.count):\(institution)\(group)"
    }

    static func load(institution: String, group: String) -> [FavoriteLesson] {
        guard !group.isEmpty else { return [] }
        let defaults = UserDefaults.standard
        let scope = scopeKey(institution: institution, group: group)
        if let data = defaults.data(forKey: scope) {
            return (try? JSONDecoder().decode([FavoriteLesson].self, from: data)) ?? []
        }
        guard let legacy = defaults.data(forKey: defaultsKey),
              let items = try? JSONDecoder().decode([FavoriteLesson].self, from: legacy) else { return [] }
        defaults.set(legacy, forKey: scope)
        defaults.removeObject(forKey: defaultsKey)
        return items
    }

    static func save(_ items: [FavoriteLesson], institution: String, group: String) {
        guard !group.isEmpty, let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: scopeKey(institution: institution, group: group))
    }

    static func clear() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key == defaultsKey || key.hasPrefix(defaultsKey + ".") {
            defaults.removeObject(forKey: key)
        }
    }
}

extension AppStore {
    func isFavorite(_ lesson: Lesson) -> Bool {
        let key = FavoriteLesson.key(for: lesson)
        return favoriteLessons.contains { $0.id == key }
    }

    func toggleFavorite(_ lesson: Lesson) {
        let key = FavoriteLesson.key(for: lesson)
        if let index = favoriteLessons.firstIndex(where: { $0.id == key }) {
            favoriteLessons.remove(at: index)
        } else {
            favoriteLessons.insert(FavoriteLesson(lesson), at: 0)
        }
        FavoriteLesson.save(favoriteLessons, institution: currentInstitution.id, group: group)
    }

    func removeFavoriteLesson(_ item: FavoriteLesson) {
        favoriteLessons.removeAll { $0.id == item.id }
        FavoriteLesson.save(favoriteLessons, institution: currentInstitution.id, group: group)
    }
}
