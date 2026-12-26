import Foundation
import SwiftUI

/// Режим преподавателя в профиле: вход через ЭИОС (почта @sibsutis.ru), приглашения старост, журналы предметов.
/// Пароль ЭИОС уходит только на проверку и нигде не хранится — ни на телефоне, ни на сервере.
@MainActor
final class TeacherStore: ObservableObject {
    @Published private(set) var state = TeacherState()
    @Published private(set) var loaded = false
    @Published private(set) var busy = false
    @Published private(set) var journals: TeacherJournals?
    @Published private(set) var journalsError: String?

    private let client: TimoraAppClient

    init(client: TimoraAppClient = .shared) {
        self.client = client
    }

    func load() async {
        if let fresh: TeacherState = try? await client.post("teacher") {
            if fresh != state { state = fresh }
        }
        loaded = true
    }

    /// nil — проверено: ЭИОС пустил почту @sibsutis.ru, ФИО нашлось в списке сотрудников. Иначе — текст ошибки.
    func verify(login: String, password: String, fio: String) async -> String? {
        let login = login.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let fio = fio.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !login.isEmpty, !password.isEmpty, !fio.isEmpty else { return "Укажите почту, пароль ЭИОС и ФИО" }
        guard login.hasSuffix("@sibsutis.ru") else { return "Нужна почта @sibsutis.ru — та, которой вы входите в ЭИОС" }
        busy = true
        defer { busy = false }
        do {
            state = try await client.post("teacher/verify", ["login": login, "password": password, "fio": fio], timeout: 90)
            return nil
        } catch {
            let message = TimoraAppError.describe(error)
            return message.isEmpty ? "Не удалось проверить. Попробуйте ещё раз." : message
        }
    }

    func answer(_ invite: TeacherInvite, accept: Bool) async -> String? {
        busy = true
        defer { busy = false }
        do {
            state = try await client.post("teacher/answer", ["id": invite.id, "accept": accept])
            return nil
        } catch {
            let message = TimoraAppError.describe(error)
            return message.isEmpty ? "Не получилось ответить" : message
        }
    }

    func loadJournals() async {
        journalsError = nil
        do {
            let fresh: TeacherJournals = try await client.post("att/teacher", timeout: 40)
            if fresh != journals { journals = fresh }
        } catch {
            let message = TimoraAppError.describe(error)
            if !message.isEmpty { journalsError = message }
        }
    }
}
