import SwiftUI

/// «Войти через Timora»: стороннее приложение (бот, сайт) показывает студенту код и ссылку timora://connect?code=…
/// Студент вошёл в Timora любым способом — ЭИОС, Apple, Google, Яндекс ID, Telegram, ВКонтакте — и здесь решает,
/// дать ли этому приложению доступ к разделам аккаунта. Пароли приложение не видит; доступ только на чтение.
struct ConnectInfo: Decodable, Equatable {
    let code: String
    let app: String
    let scopeTitles: [String]
}

struct ConnectedApp: Decodable, Identifiable, Equatable {
    let id: String
    let app: String
    let scopeTitles: [String]
    let connectedAt: Double
    var lastUsedAt: Double?
}

enum ConnectedApps {
    private struct Listing: Decodable { let items: [ConnectedApp] }

    static func info(code: String) async throws -> ConnectInfo {
        try await TimoraAppClient.shared.post("connect/info", ["code": code], prefix: "api/account/")
    }

    static func decide(code: String, allow: Bool) async throws -> ConnectInfo {
        try await TimoraAppClient.shared.post("connect/decide", ["code": code, "allow": allow], prefix: "api/account/")
    }

    static func list() async throws -> [ConnectedApp] {
        let listing: Listing = try await TimoraAppClient.shared.post("connections", prefix: "api/account/")
        return listing.items
    }

    static func revoke(_ id: String) async throws -> [ConnectedApp] {
        let listing: Listing = try await TimoraAppClient.shared.post("connections/revoke", ["id": id],
                                                                     prefix: "api/account/")
        return listing.items
    }
}

/// Экран согласия: какое приложение и к чему просит доступ.
struct ConnectConsentView: View {
    let code: String
    @Environment(\.dismiss) private var dismiss
    @State private var info: ConnectInfo?
    @State private var error: String?
    @State private var result: Bool?
    @State private var sending = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.l) {
                if let result, let info {
                    finished(allowed: result, app: info.app)
                } else if let info {
                    request(info)
                } else if let error {
                    TimoraEmptyState(icon: "exclamationmark.triangle", title: "Код не подошёл", message: error)
                } else {
                    TimoraSkeletonList(count: 2)
                }
            }
            .timoraScreenPadding()
            .padding(.vertical, Timora.Spacing.l)
        }
        .timoraScreenBackground()
        .navigationTitle("Войти через Timora")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Button("Закрыть") { dismiss() } }
        }
        .task { await load() }
    }

    private func request(_ info: ConnectInfo) -> some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.l) {
            Image(systemName: "lock.shield")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(Timora.Color.ink)
            Text("«\(info.app)» просит доступ к вашему аккаунту Timora")
                .font(Timora.Font.title)
                .foregroundStyle(Timora.Color.ink)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Timora.Spacing.s) {
                ForEach(info.scopeTitles, id: \.self) { title in
                    Label(title, systemImage: "checkmark.circle")
                        .font(Timora.Font.callout)
                        .foregroundStyle(Timora.Color.ink)
                }
            }
            .padding(Timora.Spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .timoraCard(radius: Timora.Radius.medium)
            Text("Только чтение. Пароли приложению не передаются. Подтверждайте, только если сами начали вход "
                 + "в этом приложении — код \(info.code). Отозвать доступ можно в любой момент: "
                 + "Профиль → Подключённые приложения.")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error {
                Text(error).font(Timora.Font.caption).foregroundStyle(Timora.Color.critical)
            }
            TimoraPrimaryButton(title: "Разрешить", isLoading: sending, isDisabled: sending) {
                Task { await decide(true) }
            }
            Button("Отклонить") { Task { await decide(false) } }
                .font(Timora.Font.calloutStrong)
                .foregroundStyle(Timora.Color.inkSecondary)
                .frame(maxWidth: .infinity)
                .disabled(sending)
        }
    }

    private func finished(allowed: Bool, app: String) -> some View {
        TimoraEmptyState(
            icon: allowed ? "checkmark.circle" : "xmark.circle",
            title: allowed ? "Доступ разрешён" : "Вход отклонён",
            message: allowed ? "Вернитесь в «\(app)» — вход завершится сам." : "«\(app)» не получит доступ к аккаунту.",
            actionTitle: "Готово",
            action: { dismiss() }
        )
    }

    private func load() async {
        do { info = try await ConnectedApps.info(code: code) }
        catch { self.error = TimoraAppError.describe(error) }
    }

    private func decide(_ allow: Bool) async {
        sending = true
        defer { sending = false }
        do {
            _ = try await ConnectedApps.decide(code: code, allow: allow)
            result = allow
            error = nil
        } catch {
            self.error = TimoraAppError.describe(error)
        }
    }
}

/// Профиль → «Подключённые приложения»: кому студент дал доступ, и кнопка отключить.
struct ConnectedAppsView: View {
    @State private var items: [ConnectedApp] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var pendingRevoke: ConnectedApp?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                Text("Сторонние проекты, которым вы разрешили читать данные аккаунта через «Войти через Timora». "
                     + "Отключите — и доступ пропадёт сразу.")
                    .font(Timora.Font.callout)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let error {
                    TimoraErrorState(message: error) { Task { await load() } }
                } else if !loaded {
                    TimoraSkeletonList(count: 2)
                } else if items.isEmpty {
                    TimoraEmptyState(icon: "app.connected.to.app.below.fill", title: "Подключённых приложений нет",
                                     message: "Когда вы войдёте через Timora в стороннем проекте, он появится здесь.")
                } else {
                    ForEach(items) { item in row(item) }
                }
            }
            .timoraScreenPadding()
            .padding(.vertical, Timora.Spacing.l)
        }
        .refreshable { await load() }
        .timoraScreenBackground()
        .navigationTitle("Подключённые приложения")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .confirmationDialog("Отключить «\(pendingRevoke?.app ?? "")»?", isPresented: Binding(
            get: { pendingRevoke != nil }, set: { if !$0 { pendingRevoke = nil } }), titleVisibility: .visible) {
            Button("Отключить", role: .destructive) {
                if let item = pendingRevoke { Task { await revoke(item) } }
            }
        } message: {
            Text("Приложение больше не сможет читать данные вашего аккаунта.")
        }
    }

    private func row(_ item: ConnectedApp) -> some View {
        HStack(alignment: .top, spacing: Timora.Spacing.m) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.app).font(Timora.Font.headline).foregroundStyle(Timora.Color.ink)
                Text(item.scopeTitles.joined(separator: ", "))
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                Text("Подключено \(DateFormatter.timoraLocalDate.string(from: Date(timeIntervalSince1970: item.connectedAt)))")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
            }
            Spacer(minLength: Timora.Spacing.s)
            Button("Отключить") { pendingRevoke = item }
                .font(Timora.Font.captionStrong)
                .foregroundStyle(Timora.Color.critical)
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.medium)
    }

    private func load() async {
        do {
            items = try await ConnectedApps.list()
            error = nil
        } catch {
            self.error = TimoraAppError.describe(error)
        }
        loaded = true
    }

    private func revoke(_ item: ConnectedApp) async {
        do { items = try await ConnectedApps.revoke(item.id) }
        catch { self.error = TimoraAppError.describe(error) }
        pendingRevoke = nil
    }
}
