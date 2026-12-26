import SwiftUI

/// Версия дизайна: «новый» (редизайн ноября 2026) или «прежний» (6.5). Переключается в профиле и в настройках,
/// действует сразу. Экран входа и регистрации всегда новый. Прежние экраны — копии из ветки ios-6.5-baseline (папка Legacy).
enum TimoraDesign: String, CaseIterable, Identifiable {
    case classic
    case new

    var id: String { rawValue }
    static let storageKey = "design.version"

    var title: String {
        switch self {
        case .classic: return "Прежний"
        case .new: return "Новый"
        }
    }

    static var current: TimoraDesign {
        TimoraDesign(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .new
    }

    /// Новый дизайн включён у всех по умолчанию (решение владельца 11.11). Кто уже выбрал дизайн вручную, остаётся при своём выборе.
    static func registerDefault(defaults: UserDefaults = .standard) {
        guard defaults.string(forKey: storageKey) == nil else { return }
        defaults.set(TimoraDesign.new.rawValue, forKey: storageKey)
    }
}

/// Переключатель «Дизайн: Новый / Прежний» — одной строкой с подписью (профиль и настройки).
struct DesignVersionRow: View {
    @AppStorage(TimoraDesign.storageKey) private var design = TimoraDesign.new.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            HStack(spacing: Timora.Spacing.m) {
                SettingsIcon(systemImage: "rectangle.3.group", tint: Timora.Color.ink)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Дизайн").font(Timora.Font.headline).foregroundStyle(Timora.Color.ink)
                    Text("Новый или прежний вид экранов — переключается сразу")
                        .font(Timora.Font.caption).foregroundStyle(Timora.Color.inkSecondary)
                }
            }
            Picker("Дизайн", selection: $design) {
                ForEach(TimoraDesign.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, Timora.Spacing.l - 2)
        .padding(.vertical, Timora.Spacing.m)
    }
}

// MARK: - Экраны, которые зависят от версии дизайна

struct DesignedHomeView: View {
    var openTab: (TimoraTab) -> Void
    @AppStorage(TimoraDesign.storageKey) private var design = TimoraDesign.new.rawValue

    var body: some View {
        if design == TimoraDesign.classic.rawValue { HomeViewLegacy(openTab: openTab) } else { HomeView(openTab: openTab) }
    }
}

struct DesignedScheduleView: View {
    @AppStorage(TimoraDesign.storageKey) private var design = TimoraDesign.new.rawValue

    var body: some View {
        if design == TimoraDesign.classic.rawValue { ScheduleViewLegacy() } else { ScheduleView() }
    }
}

struct DesignedStudyView: View {
    @AppStorage(TimoraDesign.storageKey) private var design = TimoraDesign.new.rawValue

    var body: some View {
        if design == TimoraDesign.classic.rawValue { StudyViewLegacy() } else { StudyView() }
    }
}

struct DesignedProfileView: View {
    var body: some View {
        ProfileView()
    }
}

struct DesignedCertificatesView: View {
    @AppStorage(TimoraDesign.storageKey) private var design = TimoraDesign.new.rawValue

    var body: some View {
        if design == TimoraDesign.classic.rawValue { CertificatesViewLegacy() } else { CertificatesView() }
    }
}
