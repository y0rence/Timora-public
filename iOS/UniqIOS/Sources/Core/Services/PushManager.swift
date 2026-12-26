import Foundation
import UserNotifications
import UIKit

/// Пуш-уведомления: разрешение, регистрация в APNs и отправка device-token на бэкенд.
///
/// Токен уходит на сервер при каждом запуске, даже если студент ничего не включал: сервер
/// шлёт по нему объявления Timora (команда /uved в боте). Без явного разрешения iOS доставляет
/// такие уведомления «тихо» — в Центр уведомлений, без баннера и звука (provisional).
/// Переключатель «Изменения в расписании» подписывает ещё и на пуши о переносах своей группы.
@MainActor
final class PushManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = PushManager()
    @Published private(set) var deviceToken: String?

    private static let sentKey = "push.registered.signature"
    private static let unregisterKey = "push.pending-unregister"
    private var operation: Task<Void, Never>?
    private var registrationGeneration = UUID()
    /// Повторно отправляем тот же токен не чаще раза в 3 дня: сервер помнит его и так.
    private static let resendInterval: TimeInterval = 3 * 24 * 3600
    /// Инъекция для тестов (аудит 17.12): по умолчанию — общая сессия и стандартные настройки.
    private let session: URLSession
    private let defaults: UserDefaults

    init(session: URLSession = .shared, defaults: UserDefaults = .standard) {
        self.session = session
        self.defaults = defaults
    }

    func configure() {
        UNUserNotificationCenter.current().delegate = self
        Task {
            let center = UNUserNotificationCenter.current()
            if await center.notificationSettings().authorizationStatus == .notDetermined {
                // Тихое разрешение: iOS не показывает запрос, уведомления идут в Центр уведомлений.
                _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge, .provisional])
            }
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    /// Запросить разрешение и зарегистрироваться. → дано ли разрешение.
    func enable() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        if granted { UIApplication.shared.registerForRemoteNotifications() }
        await syncRegistration(force: true)
        return granted
    }

    /// Выключили «Изменения в расписании»: от объявлений не отписываемся, только от переносов.
    func disable() {
        Task { await syncRegistration(force: true) }
    }

    func didRegister(deviceToken data: Data) {
        deviceToken = data.map { String(format: "%02x", $0) }.joined()
        Task { await syncRegistration() }
    }

    /// Вуз, группа или подписка поменялись — сервер должен знать, чьи переносы присылать.
    func syncRegistration(force: Bool = false) async {
        while let operation { await operation.value }
        guard !Task.isCancelled else { return }
        operation = Task {
            defer { operation = nil }
            guard await flushUnregistration() else { return }
            await registerCurrentState(force: force)
        }
        await operation?.value
    }

    private func registrationState(token: String) -> (signature: String, body: [String: Any]) {
        let institution = defaults.string(forKey: "student.institution") ?? ""
        let group = defaults.string(forKey: "student.group") ?? ""
        let scheduleChanges = defaults.bool(forKey: "feature.push")
        let signature = [token, Self.environment, institution, group, scheduleChanges ? "1" : "0"].joined(separator: "|")
        return (signature, ["token": token, "platform": "ios", "env": Self.environment,
                            "institution": institution, "group": group, "scheduleChanges": scheduleChanges])
    }

    private func registerCurrentState(force: Bool) async {
        guard let token = deviceToken else { return }
        let state = registrationState(token: token)
        let revision = registrationGeneration
        let savedAt = defaults.double(forKey: Self.sentKey + ".at")
        if !force, defaults.string(forKey: Self.sentKey) == state.signature,
           Date().timeIntervalSince1970 - savedAt < Self.resendInterval { return }

        var request = URLRequest(url: AppConfig.nativeAPIBase.appending(path: "api/push/register"))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: state.body)
        guard let (_, response) = try? await session.timoraData(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, registrationGeneration == revision,
              let currentToken = deviceToken, registrationState(token: currentToken).signature == state.signature else { return }
        defaults.set(state.signature, forKey: Self.sentKey)
        defaults.set(Date().timeIntervalSince1970, forKey: Self.sentKey + ".at")
    }

    /// Сохраняет отложенную отписку при потере сети. Она выполняется перед следующей регистрацией.
    func unregister() async {
        registrationGeneration = UUID()
        let lastToken = defaults.string(forKey: Self.sentKey)?.split(separator: "|").first.map(String.init)
        if let token = deviceToken ?? lastToken { defaults.set(token, forKey: Self.unregisterKey) }
        defaults.removeObject(forKey: Self.sentKey)
        defaults.removeObject(forKey: Self.sentKey + ".at")
        while let operation { await operation.value }
        operation = Task {
            defer { operation = nil }
            _ = await flushUnregistration()
        }
        await operation?.value
    }

    private func flushUnregistration() async -> Bool {
        guard let token = defaults.string(forKey: Self.unregisterKey) else { return true }
        var request = URLRequest(url: AppConfig.nativeAPIBase.appending(path: "api/push/unregister"))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["token": token])
        guard let (_, response) = try? await session.timoraData(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return false }
        // Запрет на удаление прежнего токена не должен блокировать регистрацию нового токена APNs.
        let replacedToken = status == 403 && deviceToken.map { $0 != token } == true
        guard 200..<300 ~= status || replacedToken else { return false }
        if defaults.string(forKey: Self.unregisterKey) == token {
            defaults.removeObject(forKey: Self.unregisterKey)
        }
        return true
    }

    /// Сборка из Xcode получает токен песочницы APNs, TestFlight и App Store — боевой.
    private static var environment: String {
        #if DEBUG
        "development"
        #else
        "production"
        #endif
    }

    // показывать баннер, даже если приложение открыто
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .badge]
    }

    // Тап по пушу: категория (её ставит сервер) решает, какой экран открыть. Остальные пуши,
    // как и раньше, просто открывают приложение. Маршрут уходит через центр уведомлений —
    // его подхватывает RootView и передаёт TimoraRouter (тот же путь, что у ссылок timora://).
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard let url = Self.routeURL(forCategory: response.notification.request.content.categoryIdentifier) else { return }
        NotificationCenter.default.post(name: .timoraPushRoute, object: url)
    }

    /// Куда ведёт тап по пушу с такой категорией: «grades» → «Учёба» (оценки), nil — просто открыть приложение.
    nonisolated static func routeURL(forCategory category: String) -> URL? {
        guard category == gradeCategory else { return nil }
        return URL(string: "timora://grades")
    }
}

/// Категория пуша об оценках (сервер ставит её в aps.category, push.py GRADE_CATEGORY) —
/// по ней приложение узнаёт оценочный пуш без разбора текста.
private let gradeCategory = "grades"

extension Notification.Name {
    /// Тап по пушу привёл к маршруту: в object — URL для TimoraRouter (см. PushManager и RootView).
    static let timoraPushRoute = Notification.Name("timora.push.route")
}

/// AppDelegate только ради колбэка device-token из APNs.
final class PushAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        Task { @MainActor in PushManager.shared.didRegister(deviceToken: deviceToken) }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        // тихо игнорируем — уведомления просто не включатся
    }
}
