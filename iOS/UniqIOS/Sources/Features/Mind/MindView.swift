import CoreTransferable
import AVFoundation
import PhotosUI
import SwiftUI
import SwiftMath
import UniformTypeIdentifiers

private struct MindPhotoFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let destination = URL.temporaryDirectory.appending(path: "timora-photo-\(UUID().uuidString)")
            try FileManager.default.copyItem(at: received.file, to: destination)
            return MindPhotoFile(url: destination)
        }
    }
}

private struct MindPalette {
    let scheme: ColorScheme
    private var dark: Bool { scheme == .dark }
    var canvas: Color { Color(white: dark ? 0.045 : 1) }
    var surface: Color { Color(white: dark ? 0.095 : 0.967) }
    var pressed: Color { Color(white: dark ? 0.155 : 0.925) }
    var line: Color { Color(white: dark ? 0.23 : 0.86) }
    var ink: Color { Color(white: dark ? 0.96 : 0.08) }
    var dim: Color { Color(white: dark ? 0.68 : 0.36) }
    var onInk: Color { Color(white: dark ? 0.06 : 1) }
}

/// Чат Timora Mind с отдельным редактором сообщения и выбором модели.
struct MindView: View {
    /// Крестик слева в шапке — только у отладочного экрана: вкладка закрывается переходом на другую.
    var onClose: (() -> Void)? = nil
    var isActive = true
    var onEditingChanged: (Bool) -> Void = { _ in }
    var store = MindStore.shared
    @State private var voice = MindVoiceRecorder()
    @State private var typed = ""
    @State private var detailed = false
    @State private var drafts: [MindDraft] = []
    @FocusState private var inputFocused: Bool
    @State private var showsPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showsFiles = false
    @State private var showsAttach = false
    @State private var attachmentTask: Task<Void, Never>?
    @State private var importing = false
    @State private var voiceDraft = false
    @State private var confirmNewChat = false
    @State private var followsLatest = true
    @State private var draggingTranscript = false
    @State private var isNearLatest = true
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private let transcriptWidth: CGFloat = 680
    private let transcriptSpace = "mindTranscript"
    private let latestMessage = "mindLatestMessage"
    private var palette: MindPalette { MindPalette(scheme: colorScheme) }
    private var movement: Animation? { reduceMotion ? nil : .snappy(duration: 0.26) }

    var body: some View {
        chat
        .background { palette.canvas.ignoresSafeArea() }
        .tint(palette.ink)
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: inputFocused) { _, active in onEditingChanged(isActive && active) }
        .confirmationDialog("Начать новый диалог?", isPresented: $confirmNewChat, titleVisibility: .visible) {
            Button("Начать новый диалог", role: .destructive, action: resetChat)
            Button("Отмена", role: .cancel) {}
        } message: { Text("Текущий диалог и черновик будут удалены.") }
        .task(id: isActive && scenePhase == .active) {
            guard isActive, scenePhase == .active else { return }
            await store.loadCapabilities()
        }
        .task(id: isActive && store.outOfQuestions) {
            guard isActive, store.outOfQuestions else { return }
            while !Task.isCancelled, store.outOfQuestions {
                do { try await Task.sleep(for: .seconds(60)) }
                catch { return }
                await store.refreshLimit()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { finishVoiceIfNeeded() }
        }
        .onChange(of: isActive) { _, active in
            if !active {
                inputFocused = false
                onEditingChanged(false)
                finishVoiceIfNeeded()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { event in
            if event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                finishVoiceIfNeeded()
            }
        }
        .onDisappear {
            attachmentTask?.cancel()
            attachmentTask = nil
            importing = false
            onEditingChanged(false)
            finishVoiceIfNeeded()
        }
        .onChange(of: voice.finishedTranscript) { _, text in
            guard let text, !text.isEmpty else { return }
            let prefix = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            typed = prefix.isEmpty ? text : prefix + " " + text
            voiceDraft = true
        }
        .photosPicker(isPresented: $showsPhotos, selection: $photoItems,
                      maxSelectionCount: max(1, MindAttachments.maxCount - drafts.count), matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            startImport {
                for item in items {
                    guard !Task.isCancelled else { return }
                    // Фото выбранное в PhotosPicker сюда приходит в исходном формате.
                    guard let photo = try? await item.loadTransferable(type: MindPhotoFile.self) else {
                        store.failure = "Не удалось прочитать фото."
                        continue
                    }
                    defer { try? FileManager.default.removeItem(at: photo.url) }
                    await addAttachment { try MindAttachments.image(from: photo.url) }
                }
                photoItems = []
            }
        }
        .fileImporter(isPresented: $showsFiles,
                      allowedContentTypes: [.pdf, .image, .plainText, UTType(filenameExtension: "docx") ?? .data],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                startImport {
                    for url in urls.prefix(MindAttachments.maxCount) {
                        guard !Task.isCancelled else { return }
                        await addAttachment { try MindAttachments.file(url) }
                    }
                    if urls.count > MindAttachments.maxCount {
                        store.failure = "Можно приложить до четырёх файлов."
                    }
                }
            case .failure(let error):
                let failure = error as NSError
                if failure.domain != NSCocoaErrorDomain || failure.code != NSUserCancelledError {
                    store.failure = "Не удалось открыть выбранные файлы."
                }
            }
        }
        .confirmationDialog("Приложить", isPresented: $showsAttach, titleVisibility: .visible) {
            Button("Фото из галереи", systemImage: "photo") { showsPhotos = true }
            Button("Файл", systemImage: "doc") { showsFiles = true }
        }
        .alert("Mind", isPresented: Binding(get: { voice.error != nil }, set: { if !$0 { voice.error = nil } })) {
            if voice.offersNetworkRetry {
                Button("Повторить через Apple") { Task { await voice.start(allowNetwork: true) } }
            }
            Button("ОК", role: .cancel) {}
        } message: { Text(voice.error ?? "") }
    }

    // MARK: Чат

    private var chat: some View {
        VStack(spacing: 0) {
            header
                .frame(maxWidth: transcriptWidth)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .bottom) { Rectangle().fill(palette.line).frame(height: 1) }
            chatTranscript
            composer
                .frame(maxWidth: transcriptWidth)
                .frame(maxWidth: .infinity)
        }
    }

    private var chatTranscript: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if store.messages.isEmpty { emptyState }
                        ForEach(store.messages) { message in
                            let live = store.isStreaming && message.id == store.messages.last?.id && message.role == .mind
                            messageRow(message, isLive: live)
                        }
                        Color.clear.frame(height: 1)
                            .background {
                                GeometryReader { marker in
                                    Color.clear.preference(
                                        key: MindTranscriptEnd.self,
                                        value: marker.frame(in: .named(transcriptSpace)).maxY
                                    )
                                }
                            }
                            .id(latestMessage)
                    }
                    .padding(.horizontal, Timora.Spacing.screen)
                    .padding(.vertical, Timora.Spacing.l)
                    .frame(maxWidth: transcriptWidth)
                    .frame(maxWidth: .infinity)
                }
                .coordinateSpace(name: transcriptSpace)
                .defaultScrollAnchor(store.messages.isEmpty ? .top : .bottom)
                .scrollDismissesKeyboard(.interactively)
                .onPreferenceChange(MindTranscriptEnd.self) { end in
                    isNearLatest = end.map { $0 <= viewport.size.height + 48 } ?? false
                    if isNearLatest, !draggingTranscript { followsLatest = true }
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            guard abs(value.translation.height) > abs(value.translation.width) else { return }
                            draggingTranscript = true
                            followsLatest = false
                        }
                        .onEnded { _ in
                            if draggingTranscript {
                                draggingTranscript = false
                                if isNearLatest { followsLatest = true }
                            }
                        }
                )
                .onChange(of: viewport.size.height) { _, _ in
                    guard followsLatest, !store.messages.isEmpty else { return }
                    scrollToLatest(proxy, animated: false)
                }
                .onChange(of: store.messages.last?.id) { _, _ in
                    guard followsLatest else { return }
                    scrollToLatest(proxy, animated: true)
                }
                .onChange(of: store.draft) { _, _ in
                    guard followsLatest, !draggingTranscript, store.isStreaming else { return }
                    scrollToLatest(proxy, animated: false)
                }
                .onChange(of: store.isStreaming) { wasStreaming, active in
                    guard wasStreaming, !active, followsLatest, !draggingTranscript else { return }
                    scrollToLatest(proxy, animated: false)
                }
                .overlay(alignment: .bottom) {
                    if !followsLatest, !isNearLatest, !store.messages.isEmpty {
                        Button {
                            followsLatest = true
                            scrollToLatest(proxy, animated: true)
                        } label: {
                            Label("К последнему сообщению", systemImage: "arrow.down")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(palette.ink)
                                .padding(.horizontal, Timora.Spacing.l)
                                .frame(minHeight: 44)
                                .background(palette.surface, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.line))
                        }
                        .buttonStyle(.timoraPressable)
                        .padding(.bottom, Timora.Spacing.s)
                        .transition(.opacity)
                    }
                }
            }
        }
    }

    private func scrollToLatest(_ proxy: ScrollViewProxy, animated: Bool) {
        withAnimation(animated ? movement : nil) { proxy.scrollTo(latestMessage, anchor: .bottom) }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: inputFocused ? 10 : 24) {
            if !inputFocused {
                MindAvatar(size: 52)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("С чего начнём?")
                    .font(inputFocused ? .headline : .title2.weight(.semibold))
                    .foregroundStyle(palette.ink)
                if !inputFocused {
                    Text("Задайте вопрос по учёбе или начните с одной из подсказок.")
                        .font(.subheadline)
                        .foregroundStyle(palette.dim)
                }
            }
            if !inputFocused {
                VStack(spacing: 0) {
                    suggestion("Найти идею", icon: "lightbulb", phrase: "Помоги придумать идею для проекта по ")
                    Divider().overlay(palette.line)
                    suggestion("Составить план", icon: "list.bullet.rectangle", phrase: "Составь план подготовки к экзамену по ")
                    Divider().overlay(palette.line)
                    suggestion("Разобраться в теме", icon: "book.closed", phrase: "Объясни простыми словами тему ")
                }
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.line))
            }
        }
        .frame(maxWidth: 450, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(.top, inputFocused ? 8 : 32)
        .padding(.bottom, 12)
    }

    private func suggestion(_ title: String, icon: String, phrase: String) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            if typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                typed = phrase
                voiceDraft = false
            }
            inputFocused = true
        } label: {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 24)
                Text(title)
                    .font(.subheadline.weight(.medium))
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.left")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.dim)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 15)
            .frame(minHeight: 49)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(voice.isRecording || voice.isFinishing || voice.isStarting)
    }

    // MARK: Сообщения

    @ViewBuilder
    private func messageRow(_ message: MindMessage, isLive: Bool) -> some View {
        if message.role == .user {
            MindUserMessage(message: message)
        } else {
            MindReplyCard(message: message, isLive: isLive,
                          animates: isActive && scenePhase == .active)
        }
    }

    // MARK: Шапка

    private var newChatButton: some View {
        circleButton(inputFocused ? "keyboard.chevron.compact.down" : "square.and.pencil",
                     label: inputFocused ? "Скрыть клавиатуру" : "Новый диалог") {
            if inputFocused {
                inputFocused = false
            } else if !store.messages.isEmpty || !typed.isEmpty || !drafts.isEmpty || voice.isRecording || voice.isFinishing {
                confirmNewChat = true
            } else {
                resetChat()
            }
        }
    }

    private func resetChat() {
        attachmentTask?.cancel()
        attachmentTask = nil
        importing = false
        photoItems = []
        voice.cancel()
        voiceDraft = false
        followsLatest = true
        store.clearChat()
        typed = ""
        drafts = []
        inputFocused = false
    }

    private func finishVoiceIfNeeded() {
        if voice.isRecording { voice.finish() }
        else if voice.isStarting { voice.cancel() }
    }

    private func circleButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(palette.ink)
                .frame(width: Timora.Size.icon, height: Timora.Size.icon)
                .background(palette.ink.opacity(0.1), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var header: some View {
        HStack(spacing: Timora.Spacing.m) {
            if let onClose { circleButton("xmark", label: "Закрыть", action: onClose) }
            HStack(spacing: Timora.Spacing.s) {
                MindAvatar(size: 32)
                Text("Timora Mind")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            modelMenu
            newChatButton
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, 4)
    }

    private var modelMenu: some View {
        Menu {
            ForEach(store.models) { model in
                Button {
                    store.choose(model.id)
                } label: {
                    if model.id == store.modelForRequest {
                        Label(model.costTitle.map { model.title + " · " + $0 } ?? model.title, systemImage: "checkmark")
                    } else {
                        Text(model.costTitle.map { model.title + " · " + $0 } ?? model.title)
                    }
                }
            }
            if store.models.isEmpty {
                Text(store.serviceEnabled ? "Модель выбирает сервер" : "Mind недоступна")
            }
            Divider()
            Button {
                detailed.toggle()
            } label: {
                Label("Подробный ответ", systemImage: detailed ? "checkmark.circle.fill" : "text.alignleft")
            }
            Text(store.limits.shortTitle)
        } label: {
            HStack(spacing: Timora.Spacing.s) {
                Text(store.modelForRequest.isEmpty ? "Модель" : MindModel(id: store.modelForRequest, cost: 1).title)
                    .font(Timora.Font.captionStrong)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.ink.opacity(0.6))
            }
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(palette.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.line))
        }
        .accessibilityLabel("Модель Mind: \(MindModel(id: store.modelForRequest, cost: 1).title). \(store.limits.shortTitle)")
    }

    // MARK: Поле ввода

    private var composer: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !drafts.isEmpty { draftChips }
            if !store.capabilityError.isEmpty {
                HStack {
                    Text(store.capabilityError)
                    Spacer()
                    Button("Повторить") { Task { await store.loadCapabilities() } }
                }
                .font(.footnote)
                .foregroundStyle(palette.dim)
                .padding(.horizontal, 17)
            }
            if store.outOfQuestions || !store.serviceEnabled {
                Label(store.serviceEnabled ? store.limits.shortTitle : "Mind временно недоступна",
                      systemImage: store.serviceEnabled ? "hourglass" : "exclamationmark.circle")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(palette.dim)
                    .padding(.horizontal, 17)
            }
            if store.serviceEnabled, !store.outOfQuestions, !store.canAffordSelectedModel {
                Label("Для этой модели не хватает вопросов. Выберите другую вверху.", systemImage: "hourglass")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(palette.dim)
                    .padding(.horizontal, 17)
            }
            if !store.failure.isEmpty {
                Text(store.failure)
                    .font(.footnote)
                    .foregroundStyle(palette.ink)
                    .padding(.horizontal, 17)
            }
            VStack(alignment: .leading, spacing: 0) {
                if voice.isRecording || voice.isFinishing { recordingPanel }
                inputField
                HStack(spacing: 8) {
                    if !(voice.isRecording || voice.isFinishing) {
                        attachMenu
                        if detailed {
                            Label("Подробно", systemImage: "text.alignleft")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(palette.dim)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if !typed.isEmpty && !store.isStreaming && !importing && !voice.isStarting {
                            dictateButton
                        }
                        sendButton
                    }
                }
                .padding(.horizontal, 5)
                .padding(.bottom, 4)
            }
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 19))
            .overlay {
                RoundedRectangle(cornerRadius: 19)
                    .strokeBorder(inputFocused ? palette.dim : palette.line)
                    .allowsHitTesting(false)
            }
            .padding(.horizontal, 14)
            if !inputFocused && !voice.isRecording && !voice.isFinishing {
                HStack {
                    Text("Mind может ошибаться")
                    Spacer()
                    if store.limits.remaining < store.limits.limit { Text(store.limits.shortTitle) }
                }
                .font(.caption2)
                .foregroundStyle(palette.dim)
                .padding(.horizontal, 17)
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 5)
        .background(palette.canvas)
    }

    private var draftChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Timora.Spacing.s) {
                ForEach(drafts) { draft in
                    HStack(spacing: Timora.Spacing.s) {
                        Image(systemName: draft.isImage ? "photo" : "doc")
                            .font(.system(size: 12))
                        Text(draft.name).font(Timora.Font.caption).lineLimit(1)
                        Button { drafts.removeAll { $0.id == draft.id } } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(palette.ink.opacity(0.6))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Убрать \(draft.name)")
                    }
                    .foregroundStyle(palette.ink)
                    .padding(.horizontal, Timora.Spacing.m)
                    .frame(height: 32)
                    .background(palette.ink.opacity(0.1), in: Capsule())
                }
            }
            .padding(.horizontal, Timora.Spacing.l)
        }
    }

    private var attachMenu: some View {
        Button { showsAttach = true } label: {
            Image(systemName: "plus")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(palette.ink)
                .frame(width: 44, height: 44)
                .background(palette.pressed, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(importing || voice.isRecording || voice.isFinishing || voice.isStarting || drafts.count >= MindAttachments.maxCount)
        .accessibilityLabel("Приложить фото или файл")
    }

    @ViewBuilder
    private var inputField: some View {
        if voice.isRecording || voice.isFinishing {
            Text(voice.transcript.isEmpty ? (voice.isFinishing ? "Завершаю распознавание…" : "Слушаю…") : voice.transcript)
                .font(.subheadline)
                .foregroundStyle(palette.ink)
                .lineLimit(3)
                .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                .padding(.horizontal, 13)
        } else {
            TextField("Сообщение для Mind", text: $typed,
                      prompt: Text("Задайте вопрос").foregroundStyle(palette.dim), axis: .vertical)
                .font(.subheadline)
                .foregroundStyle(palette.ink)
                .tint(palette.ink)
                .lineLimit(1...4)
                .padding(.horizontal, 13)
                .padding(.top, 8)
                .frame(minHeight: 42)
                .focused($inputFocused)
                .accessibilityIdentifier("mind.input")
        }
    }

    @ViewBuilder
    private var sendButton: some View {
        if voice.isRecording {
            composerButton("stop.fill", label: "Закончить запись", prominent: true, action: voice.finish)
        } else if store.isStreaming {
            composerButton("stop.fill", label: "Остановить ответ", prominent: true) { store.stop() }
        } else if importing || voice.isFinishing || voice.isStarting {
            ProgressView().tint(palette.ink)
                .frame(width: 44, height: 44)
                .accessibilityLabel(voice.isFinishing ? "Завершается распознавание" : "Подождите")
        } else if typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && drafts.isEmpty {
            dictateButton
        } else {
            composerButton("arrow.up", label: "Отправить", prominent: true, action: send)
                .disabled(store.outOfQuestions || !store.serviceEnabled || !store.canAffordSelectedModel)
                .keyboardShortcut(.return, modifiers: .command)
        }
    }

    private func composerButton(_ symbol: String, label: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(prominent ? palette.onInk : palette.ink)
                .frame(width: 34, height: 34)
                .background(prominent ? palette.ink : palette.pressed, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var dictateButton: some View {
        composerButton("mic", label: "Продиктовать вопрос", prominent: false) {
            inputFocused = false
            Task {
                guard isActive, scenePhase == .active else { return }
                await voice.start()
            }
        }
    }

    private var recordingPanel: some View {
        HStack(spacing: 5) {
            composerButton("xmark", label: "Отменить запись", prominent: false, action: voice.cancel)
            MindRecordingMeter(voice: voice, tint: palette.ink, dim: palette.dim, reduceMotion: reduceMotion)
            if voice.isFinishing {
                ProgressView().tint(palette.ink).frame(width: 44, height: 44)
                    .accessibilityLabel("Завершается распознавание")
            } else {
                composerButton("checkmark", label: "Вставить расшифровку", prominent: true, action: voice.finish)
            }
        }
        .padding(.horizontal, 5)
    }

    // MARK: Действия

    private func send() {
        guard !importing, !voice.isRecording, !voice.isFinishing, !voice.isStarting,
              store.send(typed, attachments: drafts, isVoice: voiceDraft, detailed: detailed) else { return }
        typed = ""
        drafts = []
        voiceDraft = false
        followsLatest = true
        inputFocused = false
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func startImport(_ action: @escaping @MainActor () async -> Void) {
        attachmentTask?.cancel()
        importing = true
        store.failure = ""
        attachmentTask = Task {
            await action()
            guard !Task.isCancelled else { return }
            importing = false
            attachmentTask = nil
        }
    }

    private func addAttachment(_ load: @escaping @Sendable () throws -> MindDraft) async {
        guard drafts.count < MindAttachments.maxCount else {
            store.failure = "Можно приложить до четырёх файлов."
            return
        }
        do {
            let draft = try await Task.detached(priority: .userInitiated, operation: load).value
            guard !Task.isCancelled else { return }
            guard MindAttachments.accepts(drafts + [draft]) else { throw MindAttachments.ImportError.tooLarge }
            drafts.append(draft)
        } catch MindAttachments.ImportError.tooLarge {
            if !Task.isCancelled { store.failure = "Один файл может занимать до 6 МБ. Уменьшите размер или число вложений." }
        } catch {
            if !Task.isCancelled { store.failure = "Не удалось прочитать вложение." }
        }
    }
}

// MARK: - Сообщения

private struct MindTranscriptEnd: PreferenceKey {
    static let defaultValue: CGFloat? = nil

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = nextValue() ?? value
    }
}

private struct MindRecordingMeter: View {
    let voice: MindVoiceRecorder
    let tint: Color
    let dim: Color
    let reduceMotion: Bool

    var body: some View {
        HStack(spacing: 8) {
            MindWaveform(levels: voice.levels, tint: tint, reduceMotion: reduceMotion)
                .frame(height: 23)
                .accessibilityHidden(true)
            Text(Duration.seconds(Int(voice.elapsed)).formatted(.time(pattern: .minuteSecond)))
                .font(.caption.monospacedDigit())
                .foregroundStyle(dim)
        }
    }
}

private struct MindWaveform: View {
    let levels: [CGFloat]
    let tint: Color
    let reduceMotion: Bool

    var body: some View {
        Canvas { context, size in
            guard !levels.isEmpty else { return }
            let spacing = size.width / CGFloat(levels.count)
            let width = min(3, spacing * 0.65)
            for (index, level) in levels.enumerated() {
                let height = max(3, size.height * (reduceMotion ? 0.22 : level))
                let x = spacing * (CGFloat(index) + 0.5) - width / 2
                let rect = CGRect(x: x, y: (size.height - height) / 2, width: width, height: height)
                let shape = Path(roundedRect: rect, cornerRadius: width / 2)
                context.fill(shape, with: .color(tint))
            }
        }
    }
}

private struct MindAvatar: View {
    let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    private var palette: MindPalette { MindPalette(scheme: colorScheme) }

    var body: some View {
        MindLogoView(size: size * 0.58, tint: palette.ink, animated: false)
            .frame(width: size, height: size)
            .background(palette.pressed, in: RoundedRectangle(cornerRadius: size * 0.28))
            .accessibilityHidden(true)
    }
}

private struct MindUserMessage: View {
    let message: MindMessage
    @Environment(\.colorScheme) private var colorScheme
    private var palette: MindPalette { MindPalette(scheme: colorScheme) }

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(message.attachments) { attachment in
                    Label(attachment.name, systemImage: attachment.isImage ? "photo" : "doc")
                        .font(.caption)
                        .lineLimit(1)
                }
                if !message.text.isEmpty {
                    Text(verbatim: message.text)
                        .font(.subheadline)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                }
            }
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(palette.surface, in: UnevenRoundedRectangle(topLeadingRadius: 17, bottomLeadingRadius: 17,
                                                                      bottomTrailingRadius: 6, topTrailingRadius: 17))
            .contextMenu {
                if !message.text.isEmpty {
                    Button("Скопировать", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
                }
            }
            if message.isVoice {
                Label("Диктовка", systemImage: "waveform")
                    .font(.caption2)
                    .foregroundStyle(palette.dim)
            }
        }
        .frame(maxWidth: 465, alignment: .trailing)
        .padding(.leading, 32)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct MindReplyCard: View {
    let message: MindMessage
    let isLive: Bool
    let animates: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var copied = false
    private var palette: MindPalette { MindPalette(scheme: colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                MindAvatar(size: 26)
                Text(message.failed ? "Ответ прервался" : "Timora Mind")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.dim)
                Spacer(minLength: 0)
            }
            if !message.text.isEmpty {
                MindFormattedText(text: message.text, isLive: isLive && animates).equatable()
            }
            if isLive {
                MindReplyProgress(hasText: !message.text.isEmpty, animates: animates)
            } else if !message.text.isEmpty && !message.failed {
                Button {
                    UIPasteboard.general.string = message.text
                    copied = true
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.dim)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copied ? "Ответ скопирован" : "Скопировать ответ")
            }
        }
        .foregroundStyle(palette.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 3)
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else { return .discarded }
            return .systemAction
        })
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
    }
}

/// Сохраняет абзацы и код, чтобы Markdown не превращал длинный ответ в один блок.
struct MindAnswerBlock: Equatable {
    enum Kind { case paragraph, heading, code, formula }
    let text: String
    let kind: Kind
    var language: String? = nil

    static func split(_ answer: String) -> [Self] {
        var blocks: [Self] = []
        var lines: [String] = []
        var fence = ""
        var language: String?
        var formulaEnd: String?

        func flush(_ kind: Kind, language: String? = nil) {
            guard !lines.isEmpty else { return }
            blocks.append(Self(text: lines.joined(separator: "\n"), kind: kind, language: language))
            lines.removeAll(keepingCapacity: true)
        }

        for line in answer.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !fence.isEmpty {
                if trimmed.count >= fence.count && trimmed.allSatisfy({ $0 == fence.first }) {
                    flush(.code, language: language)
                    fence = ""
                    language = nil
                } else {
                    lines.append(line)
                }
                continue
            }

            if let end = formulaEnd {
                if trimmed.hasSuffix(end) {
                    let tail = trimmed.dropLast(end.count)
                    if !tail.isEmpty { lines.append(String(tail)) }
                    flush(.formula)
                    formulaEnd = nil
                } else {
                    lines.append(line)
                }
                continue
            }

            let ticks = trimmed.prefix { $0 == "`" }
            if ticks.count >= 3 {
                flush(.paragraph)
                fence = String(ticks)
                let tag = trimmed.dropFirst(ticks.count).trimmingCharacters(in: .whitespaces)
                if tag.range(of: #"^[a-zA-Z0-9.+#_-]{1,24}$"#, options: .regularExpression) != nil {
                    language = tag
                }
            } else if let delimiters = [("$$", "$$"), (#"\["#, #"\]"#)]
                .first(where: { trimmed.hasPrefix($0.0) }) {
                flush(.paragraph)
                let rest = trimmed.dropFirst(delimiters.0.count)
                if rest.hasSuffix(delimiters.1) {
                    let equation = rest.dropLast(delimiters.1.count).trimmingCharacters(in: .whitespaces)
                    if !equation.isEmpty { blocks.append(.init(text: equation, kind: .formula)) }
                } else {
                    if !rest.isEmpty { lines.append(String(rest)) }
                    formulaEnd = delimiters.1
                }
            } else if let delimiters = [(#"\("#, #"\)"#), ("$", "$")].first(where: {
                trimmed.count > $0.0.count + $0.1.count && trimmed.hasPrefix($0.0) && trimmed.hasSuffix($0.1)
            }) {
                flush(.paragraph)
                blocks.append(.init(text: String(trimmed.dropFirst(delimiters.0.count).dropLast(delimiters.1.count)), kind: .formula))
            } else if trimmed.isEmpty {
                flush(.paragraph)
            } else if let marker = line.range(of: #"^#{1,6} "#, options: .regularExpression) {
                let title = line[marker.upperBound...].trimmingCharacters(in: .whitespaces)
                if !title.isEmpty {
                    flush(.paragraph)
                    blocks.append(Self(text: title, kind: .heading))
                }
            } else {
                lines.append(line)
            }
        }
        flush(fence.isEmpty ? .paragraph : .code, language: language)
        return blocks
    }

    /// Bounded input for the native parser. Unsupported or incomplete input stays readable as text.
    static func canRenderFormula(_ text: String) -> Bool {
        guard !text.isEmpty, text.utf8.count <= 1_600 else { return false }
        var depth = 0
        var controls = 0
        var escaped = false
        for value in text.unicodeScalars {
            if escaped {
                escaped = false
                continue
            }
            switch value {
            case "\\":
                controls += 1
                escaped = true
            case "{": depth += 1
            case "}": depth -= 1
            default: break
            }
            guard (0...18).contains(depth), controls <= 96 else { return false }
        }
        return depth == 0 && !escaped
    }
}

private struct MindFormattedText: View, Equatable {
    let text: String
    var isLive = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func == (left: Self, right: Self) -> Bool {
        left.text == right.text && left.isLive == right.isLive
    }

    var body: some View {
        let blocks = MindAnswerBlock.split(text)
        LazyVStack(alignment: .leading, spacing: Timora.Spacing.m) {
            ForEach(blocks.indices, id: \.self) { index in
                MindAnswerBlockView(block: blocks[index], partial: isLive && index == blocks.count - 1)
                    .equatable()
                    .transition(.opacity)
            }
        }
        .animation(isLive && !reduceMotion ? .easeOut(duration: 0.18) : nil, value: blocks.count)
        .textSelection(.enabled)
    }
}

private struct MindAnswerBlockView: View, Equatable {
    let block: MindAnswerBlock
    let partial: Bool
    @State private var copied = false
    @Environment(\.colorScheme) private var colorScheme
    private var palette: MindPalette { MindPalette(scheme: colorScheme) }

    static func == (left: Self, right: Self) -> Bool {
        left.block == right.block && left.partial == right.partial
    }

    var body: some View {
        switch block.kind {
        case .code:
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(verbatim: block.language ?? "Код")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.dim)
                    Spacer()
                    if !partial {
                        Button {
                            UIPasteboard.general.string = block.text
                            copied = true
                        } label: {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .font(.caption)
                                .frame(width: 44, height: 38)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(copied ? "Код скопирован" : "Скопировать код")
                    }
                }
                .padding(.leading, 12)
                .frame(minHeight: 38)
                Divider()
                ScrollView(.horizontal) {
                    Text(verbatim: block.text)
                        .font(.footnote.monospaced())
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(12)
                }
            }
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .task(id: copied) {
                guard copied else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                copied = false
            }
        case .formula:
            ScrollView(.horizontal) {
                if !partial, MindAnswerBlock.canRenderFormula(block.text) {
                    MindFormulaLabel(latex: block.text, dark: colorScheme == .dark)
                        .fixedSize()
                        .accessibilityLabel(Text(verbatim: block.text))
                        .accessibilityIdentifier("mind.formula")
                } else {
                    Text(verbatim: block.text).font(.footnote.monospaced())
                }
            }
            .padding(12)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 12))
        case .paragraph, .heading:
            let display = block.text.replacingOccurrences(
                of: #"(?m)^\s*[-*] "#, with: "• ", options: .regularExpression
            )
            Text((try? AttributedString(markdown: display,
                                        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                 ?? AttributedString(display))
                .font(block.kind == .heading ? .callout.weight(.semibold) : .subheadline)
                .lineSpacing(4)
        }
    }
}

private struct MindFormulaLabel: UIViewRepresentable {
    let latex: String
    let dark: Bool
    @ScaledMetric(relativeTo: .body) private var fontSize: CGFloat = 19

    func makeUIView(context: Context) -> MTMathUILabel {
        let label = MTMathUILabel()
        label.textAlignment = .left
        return label
    }

    func updateUIView(_ label: MTMathUILabel, context: Context) {
        let size = min(fontSize, 38)
        if label.fontSize != size { label.fontSize = size }
        label.textColor = dark ? .white : .black
        if label.latex != latex { label.latex = latex }
        if label.error != nil {
            label.errorLabel?.text = latex
            label.errorLabel?.textColor = label.textColor
            label.errorLabel?.font = .monospacedSystemFont(ofSize: min(size, 17), weight: .regular)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MTMathUILabel, context: Context) -> CGSize? {
        if uiView.error != nil {
            return uiView.errorLabel?.sizeThatFits(CGSize(width: 8_000, height: 2_000))
        }
        return uiView.intrinsicContentSize
    }
}

private struct MindReplyProgress: View {
    let hasText: Bool
    let animates: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    private var palette: MindPalette { MindPalette(scheme: colorScheme) }

    var body: some View {
        HStack(spacing: Timora.Spacing.s) {
            TimelineView(.animation(minimumInterval: 0.08, paused: !animates || reduceMotion)) { clock in
                HStack(spacing: 4) {
                    ForEach(0..<3) { index in
                        let time = clock.date.timeIntervalSinceReferenceDate * 5 - Double(index) * 0.9
                        Circle()
                            .fill(palette.dim)
                            .frame(width: 5, height: 5)
                            .opacity(!animates || reduceMotion ? 0.72 : 0.62 + 0.33 * sin(time))
                    }
                }
            }
            .accessibilityHidden(true)
            Text(hasText ? "Пишу ответ…" : "Готовлю ответ…")
                .font(.caption)
                .foregroundStyle(palette.dim)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Подсказка в тесте ЭИОС

/// Mind у вопроса теста: объясняет тему и подсказывает, как думать. Правильный вариант не называет —
/// отвечать студенту; это подсказка, а не автосдача.
struct MindTutorSheet: View {
    let question: String
    let options: [String]
    var about = ""
    @Environment(\.dismiss) private var dismiss
    var store = MindStore.shared
    @State private var state: TimoraLoadState = .idle
    @State private var answer = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                    switch state {
                    case .idle, .loading:
                        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
                            EiosNotice(text: "Mind объясняет вопрос и подсказывает, как думать. Правильный ответ за вас она не называет.",
                                       style: .neutral, icon: "graduationcap")
                            TimoraSkeletonList(count: 2)
                        }
                    case .failed(let message):
                        EiosNotice(text: message, style: .critical)
                        TimoraSecondaryButton(title: "Повторить", icon: "arrow.counterclockwise") { Task { await load() } }
                    default:
                        EiosNotice(text: "Подсказка Mind. Отвечать — вам.", style: .neutral, icon: "graduationcap")
                        Text(answer)
                            .font(Timora.Font.callout)
                            .foregroundStyle(Timora.Color.ink)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                    }
                }
                .timoraScreenPadding()
                .padding(.top, Timora.Spacing.l)
                .padding(.bottom, Timora.Spacing.xxl)
            }
            .timoraScreenBackground()
            .navigationTitle("Подсказка Mind")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Закрыть", systemImage: "xmark") { dismiss() } }
            }
            .task { if state == .idle { await load() } }
        }
        .presentationDetents([.medium, .large])
    }

    private func load() async {
        state = .loading
        do {
            answer = try await store.tutor(question: String(question.prefix(4_000)), options: options, about: about)
            state = answer.isEmpty ? .failed("Mind не ответила. Попробуйте ещё раз.") : .loaded
        } catch {
            state = .failed(TimoraAppError.describe(error))
        }
    }
}
