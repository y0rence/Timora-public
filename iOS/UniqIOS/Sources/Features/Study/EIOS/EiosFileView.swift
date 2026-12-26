import SwiftUI
import PDFKit
import AVKit
import QuickLook
import CryptoKit

// MARK: - Кэш файлов

/// Скачанные файлы курсов — в кэше приложения (не в резервной копии). Ссылка на файл подписана
/// на 12–24 часа, поэтому копия живёт не дольше: потом файл открывается заново через сервер.
enum EiosFileCache {
    private static let lifetime: TimeInterval = 12 * 3600
    private static let limit = 250 * 1024 * 1024
    private static let queue = DispatchQueue(label: "ru.timora.eios-files", qos: .utility)

    private static var directory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("EiosFiles", isDirectory: true)
    }

    private static func url(_ link: String) -> URL {
        directory.appendingPathComponent(key(link), isDirectory: false)
    }

    /// Путь копии по ссылке — тестам нужно увидеть, что истёвшая копия стирается с диска.
    static func cachedFileURL(_ link: String) -> URL {
        url(link)
    }

    /// Стабильное имя копии по подписанной ссылке (один файл в одном окне — одна ссылка).
    static func key(_ link: String) -> String {
        SHA256.hash(data: Data(link.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Копия, пока ссылка жива.
    static func data(_ link: String) -> Data? {
        let file = url(link)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              let modified = attributes[.modificationDate] as? Date else { return nil }
        guard Date().timeIntervalSince(modified) < lifetime else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        return try? Data(contentsOf: file, options: .mappedIfSafe)
    }

    static func enqueue(_ data: Data, link: String) {
        queue.async { store(data, link: link) }
    }

    static func store(_ data: Data, link: String) {
        let file = url(link)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            return
        }
        trim()
    }

    /// Кэш не растёт без предела: сначала уходят самые старые копии. Лимит — параметр: тестам
    /// нужно проверить решение на реальных файлах, не скачивая четверть гигабайта.
    static func trim(limit: Int = Self.limit) {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
        ) else { return }
        let dated = files.compactMap { file -> (URL, Date, Int)? in
            guard file.lastPathComponent.count == 64, file.lastPathComponent.allSatisfy(\.isHexDigit) else { return nil }
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return (file, values?.contentModificationDate ?? .distantPast, values?.fileSize ?? 0)
        }
        evict(dated.map { (url: $0.0, modified: $0.1, size: $0.2) }, limit: limit) {
            try manager.removeItem(at: $0)
        }
    }

    /// Высвобождает квоту: сначала уходят самые старые копии. Копия, которую стереть не удалось,
    /// остаётся учтённой — иначе после отказа удаления квота считалась бы соблюдённой (IOS-057).
    static func evict(_ entries: [(url: URL, modified: Date, size: Int)], limit: Int,
                      remove: (URL) throws -> Void) {
        var total = entries.reduce(0) { $0 + $1.size }
        for entry in entries.sorted(by: { $0.modified < $1.modified }) where total > limit {
            do {
                try remove(entry.url)
                total -= entry.size
            } catch { continue }
        }
    }

    static func removeAll() {
        queue.sync { try? FileManager.default.removeItem(at: directory) }
    }
}

// MARK: - Файл курса

/// Файл курса в приложении: PDF с запоминанием страницы, картинка, видео и звук, документы —
/// быстрый просмотр. Всё идёт через прокси Timora — сайт вуза не нужен.
struct EiosFileView: View {
    let file: EiosFile
    /// В модальном окне — кнопка закрытия.
    var onClose: (() -> Void)? = nil

    private enum Phase: Equatable {
        case loading(Double)
        case ready
        case failed(String)
        /// Открывается только в другом приложении (архив, программа) — предлагаем «Поделиться».
        case unsupported
    }
    private struct Sharing: Identifiable {
        let id = UUID()
        let url: URL
    }

    @State private var phase: Phase = .loading(0)
    @State private var data: Data?
    @State private var document: PDFDocument?
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var preview: URL?
    @State private var sharing: Sharing?
    @State private var task: Task<Void, Never>?
    private let eios = EiosStore.shared

    private var ext: String { (file.name as NSString).pathExtension.lowercased() }

    /// Видео и звук играют потоком по подписанной ссылке — качать целиком не нужно.
    private var isMedia: Bool {
        file.mime.hasPrefix("video/") || file.mime.hasPrefix("audio/")
            || ["mp4", "m4v", "mov", "mp3", "m4a", "wav", "aac", "m4b"].contains(ext)
    }

    private var isAudio: Bool {
        file.mime.hasPrefix("audio/") || ["mp3", "m4a", "wav", "aac", "m4b"].contains(ext)
    }

    /// Быстрый просмотр системы умеет документы Office, iWork, тексты и таблицы.
    private var isPreviewable: Bool {
        ["doc", "docx", "rtf", "odt", "txt", "xls", "xlsx", "csv", "ods", "ppt", "pptx", "odp",
         "pages", "numbers", "key", "ics", "html", "htm"].contains(ext)
    }

    var body: some View {
        ZStack {
            Timora.Color.background.ignoresSafeArea()
            switch phase {
            case .ready:
                content
            case .loading(let progress):
                progressView(progress)
            case .failed(let message):
                ScrollView {
                    VStack(spacing: Timora.Spacing.l) {
                        TimoraErrorState(message: message) { open() }
                        if let onClose {
                            TimoraSecondaryButton(title: "Закрыть", icon: "xmark", action: onClose)
                        }
                    }
                    .timoraScreenPadding()
                    .padding(.top, Timora.Spacing.xxl)
                }
            case .unsupported:
                ScrollView {
                    VStack(spacing: Timora.Spacing.l) {
                        TimoraEmptyState(
                            icon: "doc.zipper",
                            title: "В приложении этот файл не открыть",
                            message: "Архивы и программы можно сохранить или открыть в другом приложении.",
                            actionTitle: "Сохранить или открыть в другом приложении",
                            action: share
                        )
                    }
                    .timoraScreenPadding()
                    .padding(.top, Timora.Spacing.xxl)
                }
            }
        }
        .navigationTitle(file.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let onClose {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onClose) { Image(systemName: "xmark") }
                        .accessibilityLabel("Закрыть")
                }
            }
            if phase == .ready || phase == .unsupported {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: share) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("Сохранить или открыть в другом приложении")
                }
            }
        }
        .task { open() }
        .onDisappear {
            task?.cancel()
            player?.pause()
        }
        .sheet(isPresented: Binding(get: { preview != nil }, set: { if !$0 { preview = nil } })) {
            if let preview {
                EiosQuickLookScreen(url: preview) { self.preview = nil }
            }
        }
        .sheet(item: $sharing) { EiosShareSheet(items: [$0.url]) }
    }

    @ViewBuilder
    private var content: some View {
        if let document {
            EiosPDFReader(document: document, key: "eios.pdf." + EiosFileCache.key(file.url))
        } else if let image {
            EiosImageViewer(image: image)
        } else if let player {
            if isAudio { EiosAudioPlayer(player: player, name: file.name) }
            else { VideoPlayer(player: player).ignoresSafeArea(edges: .bottom) }
        }
    }

    private func progressView(_ progress: Double) -> some View {
        VStack(spacing: Timora.Spacing.l) {
            TimoraSkeletonBlock(height: 180, radius: Timora.Radius.large)
            VStack(spacing: Timora.Spacing.s) {
                ProgressView(value: min(max(progress, 0.02), 1))
                    .tint(Timora.Color.ink)
                Text([file.sizeText, progress < 0.01 ? nil : "\(Int(progress * 100))%"].compactMap { $0 }.joined(separator: " · "))
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .monospacedDigit()
            }
            .padding(.top, Timora.Spacing.l)
        }
        .padding(Timora.Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Загружаем \(file.name)")
    }

    private func open() {
        task?.cancel()
        task = Task {
            do {
                if isMedia {
                    guard let url = EiosAPI.resolve(file.url) else { throw EiosStore.staleLink }
                    let stream = AVPlayer(url: url)
                    guard !Task.isCancelled else { return }
                    player = stream
                    phase = .ready
                    return
                }
                let downloaded = try await eios.file(file.url) { progress in
                    Task { @MainActor in phase = .loading(progress) }
                }
                guard !Task.isCancelled else { return }
                try await show(downloaded)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(EiosAPIError.describe(error))
            }
        }
    }

    @MainActor
    private func show(_ downloaded: Data) async throws {
        data = downloaded
        if file.isPDF {
            let parsed = await Task.detached(priority: .userInitiated) { () -> PDFDocument? in
                guard let parsed = PDFDocument(data: downloaded), !parsed.isLocked, parsed.pageCount > 0 else { return nil }
                return parsed
            }.value
            if let parsed {
                document = parsed
                phase = .ready
                return
            }
        } else if file.isImage {
            // Большую обложку уменьшаем до 2400 px по большей стороне — иначе она съест память.
            let decoded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let image = UIImage(data: downloaded) else { return nil }
                let side = max(image.size.width, image.size.height)
                guard side > 2400 else { return image }
                let ratio = 2400 / side
                let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                return UIGraphicsImageRenderer(size: size, format: format).image { _ in
                    image.draw(in: CGRect(origin: .zero, size: size))
                }
            }.value
            if let decoded {
                image = decoded
                phase = .ready
                return
            }
        }
        guard isPreviewable else {
            phase = .unsupported
            return
        }
        preview = try await temporaryFile()
        phase = .ready
    }

    /// Копия во временной папке — для быстрого просмотра и «Поделиться».
    private func temporaryFile() async throws -> URL {
        let copy = data ?? Data()
        let name = file.name.isEmpty ? "file" : file.name.replacingOccurrences(of: "/", with: "_")
        return try await Task.detached(priority: .userInitiated) {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(name)
            try copy.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return url
        }.value
    }

    private func share() {
        guard phase == .ready || phase == .unsupported, sharing == nil else { return }
        Task {
            do {
                sharing = Sharing(url: try await temporaryFile())
            } catch {
                phase = .failed(EiosAPIError.describe(error))
            }
        }
    }
}

// MARK: - Просмотр

/// PDF с запоминанием страницы и переходом к странице — тот же читатель, что у учебников.
private struct EiosPDFReader: UIViewRepresentable {
    let document: PDFDocument
    let key: String

    func makeUIView(context: Context) -> ReadingPDFView {
        ReadingPDFView(document: document, progressKey: key)
    }

    func updateUIView(_ view: ReadingPDFView, context: Context) {}

    static func dismantleUIView(_ view: ReadingPDFView, coordinator: ()) { view.savePosition() }
}

/// Картинка: щипок и двойное касание — увеличение, возврат к 1× центрирует.
private struct EiosImageViewer: View {
    let image: UIImage
    @State private var scale: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        GeometryReader { geometry in
            let factor = min(5, max(1, scale * pinch))
            ScrollView([.horizontal, .vertical]) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geometry.size.width * factor, height: geometry.size.height * factor)
            }
            .defaultScrollAnchor(.center)
            // Возвращение к 1× — новый ScrollView, картинка снова по центру.
            .id(scale == 1 ? "fit" : "zoom")
        }
        .onTapGesture(count: 2) {
            withAnimation(.snappy) { scale = scale > 1 ? 1 : 2.5 }
        }
        .simultaneousGesture(
            MagnifyGesture()
                .updating($pinch) { value, state, _ in state = value.magnification }
                .onEnded { value in
                    withAnimation(.snappy) { scale = min(5, max(1, scale * value.magnification)) }
                }
        )
    }
}

/// Звук: обложка-пластина и одна строка управления.
private struct EiosAudioPlayer: View {
    let player: AVPlayer
    let name: String
    @State private var playing = false
    @State private var time: Double = 0
    @State private var duration: Double = 0
    @State private var observer: Any?
    private static let empty = "—"

    var body: some View {
        VStack(spacing: Timora.Spacing.xl) {
            ZStack {
                RoundedRectangle(cornerRadius: Timora.Radius.hero, style: .continuous)
                    .fill(Timora.Color.ink)
                Image(systemName: "waveform")
                    .font(.system(size: 46, weight: .medium))
                    .foregroundStyle(Timora.Color.onInk)
            }
            .frame(width: 172, height: 172)
            .padding(.top, Timora.Spacing.xxl)

            VStack(spacing: Timora.Spacing.s) {
                Text(name)
                    .font(Timora.Font.cardTitle)
                    .foregroundStyle(Timora.Color.ink)
                    .multilineTextAlignment(.center)
                Text("\(clock(time)) / \(duration > 0 ? clock(duration) : Self.empty)")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .monospacedDigit()
            }
            Slider(value: $time, in: 0...max(duration, 1)) { editing in
                guard !editing else { return }
                player.seek(to: CMTime(seconds: time, preferredTimescale: 600))
            }
            .tint(Timora.Color.ink)
            .disabled(duration <= 0)

            Button(action: toggle) {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(Timora.Color.onInk)
                    .frame(width: 64, height: 64)
                    .background(Timora.Color.ink, in: Circle())
            }
            .buttonStyle(.timoraPressable)
            .accessibilityLabel(playing ? "Пауза" : "Слушать")
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Timora.Spacing.xl)
        .onAppear(perform: watch)
        .onDisappear {
            if let observer { player.removeTimeObserver(observer) }
            player.pause()
        }
    }

    private func watch() {
        guard observer == nil else { return }
        observer = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [self] moment in
            let seconds = moment.seconds
            if seconds.isFinite { time = max(0, seconds) }
            let total = player.currentItem?.duration.seconds ?? 0
            if total.isFinite, total > 0 { duration = total }
            playing = player.timeControlStatus == .playing
        }
    }

    private func toggle() {
        if playing {
            player.pause()
            playing = false
        } else {
            player.play()
            playing = true
        }
    }

    private func clock(_ seconds: Double) -> String {
        guard seconds.isFinite else { return Self.empty }
        return String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }
}

// MARK: - Системные окна

/// Быстрый просмотр документа (Word, Excel, PowerPoint) системным средством.
private struct EiosQuickLookScreen: View {
    let url: URL
    let onClose: () -> Void

    var body: some View {
        EiosQuickLook(url: url)
            .ignoresSafeArea()
            .overlay(alignment: .topLeading) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(Timora.Color.ink)
                        .frame(width: Timora.Size.icon, height: Timora.Size.icon)
                        .background(Timora.Color.surface, in: Circle())
                        .overlay(Circle().strokeBorder(Timora.Color.border, lineWidth: 1))
                }
                .accessibilityLabel("Закрыть")
                .padding(.leading, Timora.Spacing.l)
                .padding(.top, Timora.Spacing.s)
            }
    }
}

private struct EiosQuickLook: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        private let url: URL

        init(url: URL) { self.url = url }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}

/// «Сохранить или открыть в другом приложении».
private struct EiosShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
