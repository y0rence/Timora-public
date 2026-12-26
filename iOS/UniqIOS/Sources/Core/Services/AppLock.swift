import LocalAuthentication
import SwiftUI

/// Блокировка приложения: Face ID, Touch ID или код телефона при открытии. Своего пароля у приложения нет — забыть
/// его нельзя, снять защиту может только владелец телефона. Правила — как в Android (`AppLockPolicy`):
/// переключиться в мессенджер и вернуться меньше чем через минуту — не повод вводить код.
@MainActor
@Observable
final class AppLock {
    static let shared = AppLock()
    static let storageKey = "timora.appLock"
    static let grace: TimeInterval = 60

    private(set) var isLocked: Bool
    private(set) var isUnlocking = false
    var enabled: Bool { UserDefaults.standard.bool(forKey: Self.storageKey) }
    @ObservationIgnored private var backgroundedAt: Date?

    private init() {
        // Холодный запуск при включённой блокировке — сразу заперто.
        isLocked = UserDefaults.standard.bool(forKey: Self.storageKey) && AppLock.deviceSecure
    }

    /// На телефоне есть код или биометрия: иначе блокировка заперла бы человека снаружи его же данных.
    static var deviceSecure: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    static var biometryTitle: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "код \(TimoraDevice.genitive)"
        }
    }

    func didEnterBackground() { backgroundedAt = Date() }

    func didBecomeActive() {
        guard enabled else { isLocked = false; return }
        guard Self.deviceSecure else {
            // Код с телефона убрали — блокировку выключаем, иначе в приложение не попасть.
            UserDefaults.standard.set(false, forKey: Self.storageKey)
            isLocked = false
            return
        }
        if let backgroundedAt, Date().timeIntervalSince(backgroundedAt) >= Self.grace { isLocked = true }
        self.backgroundedAt = nil
        if isLocked { Task { await unlock() } }
    }

    func unlock() async {
        guard isLocked, !isUnlocking else { return }
        isUnlocking = true
        defer { isUnlocking = false }
        if await Self.authenticate(reason: "Разблокируйте Timora") { isLocked = false }
    }

    /// Включение требует подтверждения — так человек проверит, что разблокировка у него работает.
    func setEnabled(_ on: Bool) async -> Bool {
        if on {
            guard Self.deviceSecure else { return false }
            guard await Self.authenticate(reason: "Включить блокировку Timora") else { return false }
        }
        UserDefaults.standard.set(on, forKey: Self.storageKey)
        if !on { isLocked = false }
        return true
    }

    private static func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        context.localizedCancelTitle = "Отмена"
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}

/// Экран блокировки поверх приложения: логотип и кнопка разблокировки.
struct AppLockView: View {
    let lock: AppLock

    var body: some View {
        ZStack {
            Timora.Color.background.ignoresSafeArea()
            VStack(spacing: Timora.Spacing.l) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(Timora.Color.ink)
                Text("Timora заблокирована")
                    .font(Timora.Font.custom(22, .bold))
                    .foregroundStyle(Timora.Color.ink)
                Text("Оценки, журнал и заметки откроются после \(AppLock.biometryTitle)")
                    .font(Timora.Font.callout)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .multilineTextAlignment(.center)
                TimoraPrimaryButton(title: "Разблокировать", icon: "faceid", isLoading: lock.isUnlocking) {
                    Task { await lock.unlock() }
                }
                .frame(maxWidth: 280)
                .padding(.top, Timora.Spacing.s)
            }
            .timoraScreenPadding(.form, margin: Timora.Spacing.screenWide)
        }
    }
}
