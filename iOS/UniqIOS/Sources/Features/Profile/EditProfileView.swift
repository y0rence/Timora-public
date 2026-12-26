import PhotosUI
import SwiftUI

/// Редактирование профиля: аватар, имя, фамилия, почта и способы входа.
/// Почта подтверждается кодом из письма (`EmailBindingView`), пока сервер не настроил отправку — обычное поле.
struct EditProfileView: View {
    @EnvironmentObject private var session: TimoraSession
    @Environment(AppStore.self) private var store
    @Environment(\.timoraServices) private var services
    @Environment(\.dismiss) private var dismiss

    @State private var firstName = ""
    @State private var lastName = ""
    @State private var email = ""
    @State private var pickerItem: PhotosPickerItem?
    @State private var avatar: UIImage?
    @State private var isSaving = false
    @State private var telegramState = TimoraLinkStateBox(state: .notLinked)
    @State private var vkState = TimoraLinkStateBox(state: .notLinked)
    @State private var unavailableProvider: AuthProvider?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                avatarSection
                    .padding(.top, Timora.Spacing.l)

                VStack(spacing: Timora.Spacing.l) {
                    TimoraTextField(
                        label: "Имя",
                        placeholder: "Иван",
                        text: $firstName,
                        icon: "person",
                        contentType: .givenName,
                        submitLabel: .next
                    )
                    TimoraTextField(
                        label: "Фамилия",
                        placeholder: "Иванов",
                        text: $lastName,
                        icon: "person.text.rectangle",
                        contentType: .familyName,
                        submitLabel: .next
                    )
                    emailField
                }
                .padding(.top, Timora.Spacing.xxl)

                NavigationLink { GroupSelectionView(mode: .change) } label: {
                    TimoraRow(
                        title: "Учебная группа",
                        subtitle: "Расписание и сессия загружаются для неё",
                        systemImage: "person.3",
                        trailingText: store.group.isEmpty ? "Не выбрана" : store.group,
                        showsChevron: true
                    )
                }
                .buttonStyle(.plain)
                .padding(.top, Timora.Spacing.l)

                servicesSection
                    .padding(.top, Timora.Spacing.l)

                if let error = session.errorMessage {
                    Text(error)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.critical)
                        .padding(.top, Timora.Spacing.m)
                }

                TimoraPrimaryButton(
                    title: "Сохранить",
                    isLoading: isSaving,
                    isDisabled: firstName.trimmingCharacters(in: .whitespaces).count < 2
                ) {
                    save()
                }
                .padding(.top, Timora.Spacing.xxl)

                Text("Данные профиля хранятся на этом устройстве. Способ входа (\(session.provider?.title ?? "—")) изменить нельзя — для смены выйдите из аккаунта.")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .padding(.top, Timora.Spacing.l)
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .scrollDismissesKeyboard(.interactively)
        .timoraScreenBackground()
        .navigationTitle("Профиль")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            firstName = session.account?.firstName ?? ""
            lastName = session.account?.lastName ?? ""
            email = session.account?.email ?? ""
            avatar = ProfileAvatar.load()
            Task { await session.loadEmailStatus() }
            Task { await loadLinkStates() }
        }
        .sheet(item: $unavailableProvider) { provider in
            ConnectionUnavailableSheet(provider: provider)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    avatar = ProfileAvatar.save(image)
                }
            }
        }
    }

    private var avatarSection: some View {
        HStack(spacing: Timora.Spacing.l) {
            ZStack {
                if let avatar {
                    Image(uiImage: avatar)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 75, height: 75)
                        .clipShape(Circle())
                } else {
                    Text(session.initials)
                        .font(Timora.Font.custom(28, .semibold))
                        .foregroundStyle(Timora.Color.onInk)
                        .frame(width: 75, height: 75)
                        .background(Timora.Color.ink)
                        .clipShape(Circle())
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "camera.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Timora.Color.ink)
                    .frame(width: 25, height: 25)
                    .background(Timora.Color.surface)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(Timora.Color.border, lineWidth: 1))
            }

            VStack(alignment: .leading, spacing: Timora.Spacing.s) {
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Text(avatar == nil ? "Загрузить фото" : "Заменить фото")
                        .font(Timora.Font.calloutStrong)
                        .foregroundStyle(Timora.Color.ink)
                }
                if avatar != nil {
                    Button("Удалить фото") {
                        ProfileAvatar.clear()
                        avatar = nil
                    }
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.critical)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.card, shadow: true)
    }

    /// Почта. Когда сервер умеет привязку кодом из письма, адрес меняется только через неё — вписанный
    /// руками, он уехал бы на сервер при сохранении профиля и снял бы подтверждение.
    @ViewBuilder private var emailField: some View {
        if session.account != nil, session.emailStatus == nil {
            // Уточняем на сервере: пока неизвестно, поле не показываем.
            TimoraRow(title: "Email", subtitle: "Уточняем на сервере…", systemImage: "envelope")
        } else if session.emailStatus?.binding == true {
            NavigationLink { EmailBindingView() } label: { emailRow }
                .buttonStyle(.plain)
        } else {
            TimoraTextField(
                label: "Email",
                placeholder: "student@example.com",
                text: $email,
                icon: "envelope",
                keyboard: .emailAddress,
                contentType: .emailAddress,
                submitLabel: .done
            )
        }
    }

    private var emailRow: some View {
        let address = session.account?.email ?? ""
        let verified = session.emailStatus?.verified == true
        return TimoraRow(
            title: "Email",
            subtitle: address.isEmpty ? "Не привязана" : address,
            systemImage: verified ? "checkmark.seal.fill" : "envelope",
            trailingText: address.isEmpty ? "Привязать" : (verified ? "Подтверждена" : "Подтвердить"),
            trailingTint: verified ? Timora.Color.positive : Timora.Color.ink,
            showsChevron: true
        )
    }

    // MARK: Способы входа

    /// Вход и сервисы: кто уже привязан к этому аккаунту и кого можно добавить. Привязанный вход открывает
    /// тот же аккаунт на любом устройстве, Telegram и ВКонтакте добавляют уведомления и мини-приложения.
    private var servicesSection: some View {
        SettingsGroup(title: "Вход и сервисы",
                      footer: "Привязанный вход открывает этот же аккаунт Timora на любом устройстве. Telegram и ВКонтакте добавляют к нему уведомления и мини-приложения.") {
            if AppleSignIn.isAvailable {
                NavigationLink { AppleConnectionView() } label: {
                    SettingsRow(title: "Apple ID", subtitle: "Вход через Apple",
                                systemImage: "apple.logo",
                                status: ConnectionStatus(isConnected: session.isAppleLinked),
                                chevron: true, brand: .apple)
                }
                .buttonStyle(.plain)
                SettingsDivider()
            }
            socialRow(.google)
            if session.isLinked(.yandex) || session.socialProviders.contains(.yandex) {
                SettingsDivider()
                socialRow(.yandex)
            }
            SettingsDivider()
            NavigationLink { TelegramConnectionView() } label: {
                SettingsRow(title: "Telegram", subtitle: "Уведомления и мини-приложение",
                            systemImage: "paperplane", status: ConnectionStatus(telegramState.state),
                            chevron: true, brand: .telegram)
            }
            .buttonStyle(.plain)
            SettingsDivider()
            NavigationLink { SocialConnectionView(network: .vk) } label: {
                SettingsRow(title: "ВКонтакте", subtitle: "Уведомления и мини-приложение",
                            systemImage: "person.2.wave.2", status: ConnectionStatus(vkState.state),
                            chevron: true, brand: .vk)
            }
            .buttonStyle(.plain)
        }
    }

    /// Google или Яндекс ID: подключить можно, когда сервер умеет этот вход; иначе — пояснение, что ждать.
    @ViewBuilder
    private func socialRow(_ provider: AuthProvider) -> some View {
        let linked = session.isLinked(provider)
        if linked || session.socialProviders.contains(provider) {
            NavigationLink { SocialProviderConnectionView(provider: provider) } label: {
                SettingsRow(title: provider.title, subtitle: "Вход через \(provider.title)",
                            systemImage: provider.systemImage,
                            status: linked ? ConnectionStatus.connected() : .connect,
                            chevron: true,
                            brand: provider == .google ? .google : .yandex)
            }
            .buttonStyle(.plain)
        } else {
            Button { unavailableProvider = provider } label: {
                SettingsRow(title: provider.title, subtitle: "Вход через \(provider.title)",
                            systemImage: provider.systemImage,
                            status: .unavailable, chevron: true,
                            brand: provider == .google ? .google : .yandex)
            }
            .buttonStyle(.plain)
        }
    }

    private func loadLinkStates() async {
        async let telegram = services.telegram.currentState()
        async let vk = services.vk.currentState()
        let states = await (telegram, vk)
        guard !Task.isCancelled else { return }
        telegramState = .init(state: states.0)
        vkState = .init(state: states.1)
    }

    private func save() {
        isSaving = true
        defer { isSaving = false }
        let bound = session.emailStatus?.binding == true
        if session.saveProfile(firstName: firstName, lastName: lastName, email: bound ? nil : email) {
            store.toast = "Профиль обновлён"
            dismiss()
        }
    }
}

/// Аватар пользователя: на устройстве — в защищённом кэше вне резервных копий, а копия — в
/// аккаунте Timora, чтобы то же фото было в мини-аппах Telegram и ВК (см. ProfileSync).
@MainActor
enum ProfileAvatar {
    nonisolated private static let namespace = "profile"
    nonisolated private static let key = "avatar"

    /// syncing: false — фото пришло из аккаунта, отправлять его обратно не нужно.
    @discardableResult
    static func save(_ image: UIImage, syncing: Bool = true) -> UIImage? {
        // Уменьшаем до 512 px — больше для аватара не нужно.
        let side: CGFloat = 512
        let scale = min(side / max(image.size.width, image.size.height), 1)
        let target = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        // Масштаб 1: иначе рендерер умножит на плотность экрана и выйдет 1536 px.
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        guard let data = resized.jpegData(compressionQuality: 0.85) else { return nil }
        ProtectedFileCache.write(data, namespace: namespace, key: key)
        if syncing { ProfileSync.uploadAvatar(data) }
        return resized
    }

    nonisolated static func load() -> UIImage? {
        guard let data = ProtectedFileCache.read(Data.self, namespace: namespace, key: key)?.value else { return nil }
        return UIImage(data: data)
    }

    static func clear(syncing: Bool = true) {
        ProtectedFileCache.remove(namespace: namespace, key: key)
        if syncing { ProfileSync.deleteAvatar() }
    }
}
