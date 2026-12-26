import SwiftUI
import UIKit

/// Синхронизация приложения с аккаунтом Timora: общие настройки и фото профиля.
///
/// Те же данные видят мини-аппы Telegram и ВК. У каждой настройки своё время изменения —
/// побеждает последнее изменение, с какого бы устройства оно ни пришло. Фото, выбранное в
/// приложении, главнее фото из мессенджеров; удалённое здесь фото не вернётся из Telegram.
@MainActor
enum ProfileSync {
    static let avatarChanged = Notification.Name("timora.avatarChanged")

    /// Общая настройка ↔ её ключ в UserDefaults приложения (есть значение — человек выбирал сам).
    static let localKeys: [String: String] = [
        "windows": "feature.windows",
        "highlightChanges": "feature.highlightChanges",
        "lessonCountdown": "timora.lessonCountdown",
        "notes": NotesStore.enabledKey,
        "groupNotes": NotesStore.groupEnabledKey,
        "teacherMode": "timora.teacherMode",
    ]

    private static let avatarVersionKey = "timora.avatar.version"
    /// Сеть подменяется в тестах.
    static var client = TimoraAppClient.shared

    private static func stamp(_ key: String) -> Double {
        UserDefaults.standard.double(forKey: "timora.sync.at.\(key)")
    }

    /// ЭИОС подключён на устройстве, а профиль на сервере его не знает — логин нужно отправить ещё раз.
    /// Так бывает, если первая отправка не успела (сервер принимает логин только 15 минут после проверки
    /// пароля вузом) или ЭИОС подключали в старой сборке. Без логина в профиле мини-аппы просят пароль заново.
    static func needsEiosLink(remoteLogin: String, localLogin: String, connected: Bool) -> Bool {
        connected && !localLogin.isEmpty && remoteLogin.isEmpty
    }

    private static func remember(_ key: String, at: Double) {
        UserDefaults.standard.set(at, forKey: "timora.sync.at.\(key)")
    }

    /// Человек поменял настройку в приложении — отправляем её со временем изменения.
    static func push(_ key: String, _ value: Bool) {
        let at = Date().timeIntervalSince1970
        remember(key, at: at)
        Task {
            let _: SettingsResponse? = try? await client.post("sync/settings", ["changes": [key: value], "at": at])
        }
    }

    /// Настройки из аккаунта: новее местных — применяем; в аккаунте нет, а здесь выбрана своя — отправляем.
    static func apply(_ remote: [String: SyncedSetting]?, store: AppStore, notes: NotesStore) {
        let remote = remote ?? [:]
        for (key, localKey) in localKeys {
            if let entry = remote[key] {
                if entry.at > stamp(key) {
                    remember(key, at: entry.at)
                    set(key, entry.value, store: store, notes: notes)
                } else if entry.at < stamp(key), entry.value != current(key, store: store, notes: notes) {
                    // Здесь поменяли позже, чем в аккаунте, — отправляем своё, иначе другие устройства
                    // так и видели бы устаревшее значение.
                    push(key, current(key, store: store, notes: notes))
                }
            } else if UserDefaults.standard.object(forKey: localKey) != nil {
                push(key, current(key, store: store, notes: notes))
            }
        }
    }

    private static func current(_ key: String, store: AppStore, notes: NotesStore) -> Bool {
        switch key {
        case "windows": return store.windowsEnabled
        case "highlightChanges": return store.highlightChangesEnabled
        case "lessonCountdown": return store.showsLessonCountdown
        case "groupNotes": return notes.isGroupEnabled
        case "teacherMode": return store.teacherModeEnabled
        default: return notes.isEnabled
        }
    }

    private static func set(_ key: String, _ value: Bool, store: AppStore, notes: NotesStore) {
        guard current(key, store: store, notes: notes) != value else { return }
        switch key {
        case "windows": store.setWindowsEnabled(value)
        case "highlightChanges": store.setHighlightChangesEnabled(value)
        case "lessonCountdown": store.showsLessonCountdown = value
        case "groupNotes": notes.setGroupEnabled(value, institution: store.currentInstitution.id, group: store.group)
        case "teacherMode": store.setTeacherModeEnabled(value)
        default: notes.setEnabled(value, institution: store.currentInstitution.id, group: store.group)
        }
    }

    // MARK: Язык интерфейса

    private static let languageStampKey = "timora.sync.at.language"

    /// Человек выбрал язык: применяем сразу и отправляем в аккаунт (мини-аппы и боты заговорят так же).
    /// Пустая строка — «как на телефоне».
    static func chooseLanguage(_ code: String) {
        Tr.choose(code)
        let at = Date().timeIntervalSince1970
        UserDefaults.standard.set(at, forKey: languageStampKey)
        pushLanguage(code, at: at)
    }

    private static func pushLanguage(_ code: String, at: Double) {
        let system = AppLanguage.fromSystem().rawValue
        Task {
            let _: LanguageResponse? = try? await client.post("sync/language", ["lang": code, "system": system, "at": at])
        }
    }

    /// Язык из аккаунта: новее местного — применяем; в аккаунте выбора нет, а здесь выбран свой — отправляем.
    static func applyLanguage(_ remote: SyncedLanguage?) {
        let local = UserDefaults.standard.double(forKey: languageStampKey)
        let current = Tr.savedChoice
        guard let remote, remote.at > 0 else {
            if !current.isEmpty { pushLanguage(current, at: local > 0 ? local : Date().timeIntervalSince1970) }
            return
        }
        if remote.at > local {
            UserDefaults.standard.set(remote.at, forKey: languageStampKey)
            if remote.value != current { Tr.choose(remote.value) }
        } else if remote.at < local, remote.value != current {
            pushLanguage(current, at: local)
        }
    }

    // MARK: Фото профиля

    /// Фото выбрали в приложении — отправляем в аккаунт (мини-аппы покажут его же).
    static func uploadAvatar(_ jpeg: Data) {
        Task {
            guard let response: AvatarUploadResponse = try? await client.post(
                "sync/avatar/upload", ["image": jpeg.base64EncodedString()], timeout: 40) else { return }
            UserDefaults.standard.set(response.version, forKey: avatarVersionKey)
        }
    }

    static func deleteAvatar() {
        Task {
            try? await client.send("sync/avatar/delete")
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: avatarVersionKey)
        }
    }

    /// Фото в аккаунте новее местного — скачиваем; удалено в другом месте — убираем и здесь.
    static func applyAvatar(_ info: RemoteAvatarInfo?) async {
        guard let info, info.version > UserDefaults.standard.double(forKey: avatarVersionKey) else { return }
        if info.source == "removed" {
            ProfileAvatar.clear(syncing: false)
        } else {
            guard let response: AvatarResponse = try? await client.post("sync/avatar"),
                  let avatar = response.avatar, let data = Data(base64Encoded: avatar.data),
                  let image = UIImage(data: data) else { return }
            ProfileAvatar.save(image, syncing: false)
        }
        UserDefaults.standard.set(info.version, forKey: avatarVersionKey)
        NotificationCenter.default.post(name: avatarChanged, object: nil)
    }

    static func reset() {
        UserDefaults.standard.removeObject(forKey: avatarVersionKey)
        for key in localKeys.keys { UserDefaults.standard.removeObject(forKey: "timora.sync.at.\(key)") }
    }
}

private struct SettingsResponse: Decodable {}
private struct LanguageResponse: Decodable {}
private struct AvatarUploadResponse: Decodable { let version: Double }
private struct AvatarResponse: Decodable {
    struct Avatar: Decodable { let data: String; let mime: String }
    let avatar: Avatar?
}
