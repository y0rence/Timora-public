import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct TextbooksLink: View {
    var body: some View {
        NavigationLink { TextbooksView() } label: {
            UsefulRow(title: "Мои учебники", systemImage: "books.vertical")
        }
        .buttonStyle(.timoraPressable)
    }
}

struct Textbook: Identifiable, Codable {
    let id: String
    let title: String
}

struct GroupLibrary: Codable {
    var items: [Textbook] = []
    var canPublish = false
}

private struct OpenTextbook: Identifiable {
    let id: String
    let title: String
    let document: PDFDocument
    let shared: Bool
}

actor TextbookPDFCache {
    static let shared = TextbookPDFCache()
    static let retention: TimeInterval = 30 * 24 * 60 * 60
    private let root: URL
    private var downloads: [URL: Task<URL, Error>] = [:]
    private var erasing = Set<String>()
    private static let maxGroupPDF = 24 * 1024 * 1024
    // Швы для регрессионных тестов: сеть, устройство и часы подставляются, продакшен живёт на значениях по умолчанию.
    private let isUnmetered: @Sendable () -> Bool
    private let deviceID: @Sendable () -> String
    private let clock: @Sendable () -> Date

    init(root: URL = .cachesDirectory.appending(path: "GroupTextbooks"),
         isUnmetered: @escaping @Sendable () -> Bool = { NetworkWatcher.isUnmetered },
         deviceID: @escaping @Sendable () -> String = { TimoraDeviceID.current },
         clock: @escaping @Sendable () -> Date = { Date() }) {
        self.root = root
        self.isUnmetered = isUnmetered
        self.deviceID = deviceID
        self.clock = clock
    }

    func file(owner: String, id: String, touch: Bool = true,
              download: @escaping @Sendable () async throws -> Data) async throws -> URL {
        guard !erasing.contains(owner) else { throw CancellationError() }
        let idBytes = id.utf8
        guard idBytes.count == 32, idBytes.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw URLError(.badURL)
        }
        let url = root.appending(path: owner).appending(path: id + ".pdf")
        let manager = FileManager.default
        if manager.fileExists(atPath: url.path) {
            if touch { try? manager.setAttributes([.modificationDate: clock()], ofItemAtPath: url.path) }
            return url
        }
        if let pending = downloads[url] {
            let downloaded = try await pending.value
            try Task.checkCancellation()
            guard !erasing.contains(owner) else { throw CancellationError() }
            if touch { try? manager.setAttributes([.modificationDate: clock()], ofItemAtPath: downloaded.path) }
            return downloaded
        }
        let task = Task {
            let data = try await download()
            try Task.checkCancellation()
            guard data.starts(with: Data("%PDF-".utf8)), data.count <= Self.maxGroupPDF else {
                throw URLError(.cannotDecodeContentData)
            }
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return url
        }
        downloads[url] = task
        defer { downloads[url] = nil }
        return try await task.value
    }

    func remove(owner: String, id: String) {
        let url = root.appending(path: owner).appending(path: id + ".pdf")
        downloads[url]?.cancel()
        try? FileManager.default.removeItem(at: url)
    }

    /// Открытие общей книги: нечитаемая локальная копия стирается и один раз перекачивается (IOS-029),
    /// при повторной неудаче копия удаляется и вызывающий получает ошибку.
    func openDocument(owner: String, id: String,
                      download: @escaping @Sendable () async throws -> Data) async throws -> PDFDocument {
        let local = try await file(owner: owner, id: id, download: download)
        var document = await Self.readDocument(local)
        if document == nil {
            remove(owner: owner, id: id)
            let refreshed = try await file(owner: owner, id: id, download: download)
            document = await Self.readDocument(refreshed)
            if document == nil { remove(owner: owner, id: id) }
        }
        guard let document else { throw TimoraAppError(status: 400, message: "Не удалось открыть PDF.") }
        return document
    }

    /// Разбор PDF вне главного потока: nil — файл не читается как PDF без пароля.
    nonisolated static func readDocument(_ url: URL) async -> PDFDocument? {
        await Task.detached(priority: .userInitiated) {
            guard let document = PDFDocument(url: url), !document.isLocked, document.pageCount > 0 else { return nil }
            return document
        }.value
    }

    func eraseLibrary(owner: String) async -> Bool {
        guard erasing.insert(owner).inserted else { return false }
        defer { erasing.remove(owner) }
        let cachedFolder = root.appending(path: owner)
        let pending = downloads.filter { $0.key.deletingLastPathComponent() == cachedFolder }.values
        for task in pending { task.cancel() }
        for task in pending { _ = try? await task.value }
        let personalFolder = URL.applicationSupportDirectory.appending(path: "Textbooks").appending(path: owner)
        let manager = FileManager.default
        var removed = true
        for folder in [personalFolder, cachedFolder] where manager.fileExists(atPath: folder.path) {
            do { try manager.removeItem(at: folder) } catch { removed = false }
        }
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys {
            let scopedPrefixes = ["textbook.title.", "textbook.page.", "textbook.catalogue.", "textbook.prefetched."]
            if scopedPrefixes.contains(where: { key.hasPrefix($0 + owner + ".") }) {
                defaults.removeObject(forKey: key)
            }
        }
        return removed
    }

    func pruneAll() {
        let owners = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for owner in owners { prune(owner: owner) }
    }

    func prune(owner: String, now: Date = Date()) {
        let folder = root.appending(path: owner)
        let manager = FileManager.default
        let urls = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: .skipsHiddenFiles)) ?? []
        for url in urls where url.pathExtension == "pdf" && downloads[url] == nil {
            guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(date) > Self.retention else { continue }
            try? manager.removeItem(at: url)
        }
    }

    /// Фоновая автозагрузка: не больше двух новых книг за проход; уже скачанные (или скачивающиеся)
    /// считаются по факту на диске, поэтому после очистки книга снова становится кандидатом (IOS-023, IOS-024).
    func prefetch(_ books: [Textbook], owner: String,
                  fetch: @escaping @Sendable (String) async throws -> Data = { try await TextbookPDFCache.fetch(id: $0) }) async {
        var fetched = 0
        for book in books {
            guard fetched < 2, isUnmetered(), !Task.isCancelled,
                  deviceID() == owner, !erasing.contains(owner) else { return }
            let url = root.appending(path: owner).appending(path: book.id + ".pdf")
            guard !FileManager.default.fileExists(atPath: url.path), downloads[url] == nil else { continue }
            fetched += 1
            _ = try? await file(owner: owner, id: book.id, touch: false) { try await fetch(book.id) }
        }
    }

    nonisolated static func fetch(id: String, session: URLSession = .shared) async throws -> Data {
        _ = await SessionToken.ensure(using: session)
        if NetworkWatcher.usesVPN { await TimoraEndpoints.ensureReachable(using: session) }
        var request = URLRequest(url: AppConfig.nativeAPIBase.appending(path: "api/app/textbooks/\(id)"))
        request.timeoutInterval = 60
        request.authorizeTimora()
        var retriedRoute = false
        var renewedSession = false
        while true {
            let file: URL
            let response: URLResponse
            let limit = TextbookDownloadLimit(bytes: maxGroupPDF)
            do {
                (file, response) = try await session.download(for: request, delegate: limit)
            } catch where limit.exceeded {
                throw TimoraAppError(status: 413, message: "PDF превышает 24 МБ.")
            } catch let error as URLError where !retriedRoute && URLSession.isReachabilityFailure(error) {
                guard let failed = request.url?.baseEndpoint else { throw error }
                retriedRoute = true
                await TimoraEndpoints.ensureReachable(using: session, failed: failed)
                let preferred = TimoraEndpoints.current
                let target = preferred.baseEndpoint == failed ? TimoraEndpoints.failover(from: failed) : preferred
                try Task.checkCancellation()
                guard let target, let retry = TimoraEndpoints.rewrite(request, to: target) else { throw error }
                request = retry
                request.authorizeTimora()
                continue
            }
            defer { try? FileManager.default.removeItem(at: file) }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401, !renewedSession {
                renewedSession = true
                let rejected = request.value(forHTTPHeaderField: "Authorization").map { String($0.dropFirst(7)) }
                if await SessionToken.renew(after: rejected, using: session) != nil {
                    try Task.checkCancellation()
                    request.authorizeTimora()
                    continue
                }
            }
            guard status == 200 else {
                throw TimoraAppError(status: status, message: TimoraAppClient.message(from: Data(), status: status))
            }
            guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxGroupPDF else {
                throw TimoraAppError(status: 413, message: "PDF превышает 24 МБ.")
            }
            return try Data(contentsOf: file, options: .mappedIfSafe)
        }
    }
}

/// Делегат потокового скачивания: отменяет передачу, как только размер превысил квоту (IOS-026),
/// а не после того, как весь ответ окажется в памяти.
final class TextbookDownloadLimit: NSObject, URLSessionDownloadDelegate {
    private let bytes: Int64
    private let lock = NSLock()
    private var stopped = false
    var exceeded: Bool { lock.withLock { stopped } }

    init(bytes: Int) { self.bytes = Int64(bytes) }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > bytes || totalBytesExpectedToWrite > bytes {
            lock.withLock { stopped = true }
            downloadTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

/// Тяжёлая часть импорта личного/группового учебника — выделена из View, чтобы работать вне главного потока
/// и покрываться тестами. Личный PDF копируется на диск без чтения в память (IOS-027), групповой —
/// проверяется по размеру до чтения и уходит на сервер base64.
enum TextbookImport {
    /// nil — личная копия сохранена в destination; String — base64 для групповой загрузки.
    static func run(from source: URL, to destination: URL, forGroup: Bool) throws -> String? {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        if forGroup, (try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 24 * 1024 * 1024 {
            throw TimoraAppError(status: 413, message: "Для группы выберите PDF размером до 24 МБ.")
        }
        guard let document = PDFDocument(url: source), !document.isLocked, document.pageCount > 0 else {
            throw TimoraAppError(status: 400, message: "Выберите читаемый PDF без пароля.")
        }
        if forGroup {
            let data = try Data(contentsOf: source, options: .mappedIfSafe)
            guard data.count <= 24 * 1024 * 1024 else {
                throw TimoraAppError(status: 413, message: "Для группы выберите PDF размером до 24 МБ.")
            }
            return data.base64EncodedString() as String?
        }
        do { try FileManager.default.copyItem(at: source, to: destination) }
        catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return nil
    }
}

/// Жизненный цикл импорта (IOS-028): выбранный файл — черновик, который не теряется при неудаче.
/// «Повторить» использует тот же файл без повторного выбора; сброс — только успех, явная отмена
/// или «Закрыть» в алерте ошибки.
@MainActor
@Observable
final class TextbookImportModel {
    var pending: URL?
    var title = ""
    private(set) var busy = false
    private(set) var canRetryImport = false
    var error: String?

    func confirm(forGroup: Bool,
                 publish: (URL, String, Bool) async throws -> Void,
                 scopeIsCurrent: @escaping () -> Bool) async {
        guard let url = pending else { return }
        busy = true
        canRetryImport = false
        defer { busy = false }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await publish(url, name, forGroup)
            pending = nil
        } catch {
            canRetryImport = !Task.isCancelled && scopeIsCurrent()
            if canRetryImport { self.error = TimoraAppError.describe(error) }
        }
    }

    /// «Повторить» в алерте: ошибка закрыта, черновик остаётся, диалог имени открывается снова.
    func retry() {
        error = nil
    }

    /// «Закрыть» в алерте ошибки: черновик сбрасывается целиком.
    func discardDraft() {
        error = nil
        pending = nil
        canRetryImport = false
    }
}

/// Состояние списка учебников (личные + группа) — выделено из View (IOS-031), чтобы обновление
/// pull-to-refresh покрывалось тестом: пересканирование личной папки и перечитывание группы вместе.
@MainActor
@Observable
final class TextbooksListModel {
    private(set) var personal: [Textbook] = []
    private(set) var group = GroupLibrary()
    private(set) var groupLoaded = false
    private(set) var loadedScope = ""
    private(set) var groupError: String?
    /// Ошибка пересканирования личной папки — тот же общий алерт, что и у импорта.
    var error: String?
    private var groupRequest = UUID()
    private var prefetchTask: Task<Void, Never>?

    let owner: String
    let folder: URL
    private let cache: TextbookPDFCache
    private let loadGroupList: () async throws -> GroupLibrary

    init(owner: String = TimoraDeviceID.current,
         folder: URL? = nil,
         cache: TextbookPDFCache = .shared,
         loadGroupList: @escaping () async throws -> GroupLibrary = { try await TimoraAppClient.shared.post("textbooks/list") }) {
        self.owner = owner
        self.folder = folder ?? URL.applicationSupportDirectory.appending(path: "Textbooks").appending(path: owner)
        self.cache = cache
        self.loadGroupList = loadGroupList
    }

    func titleKey(_ id: String) -> String { "textbook.title.\(owner).\(id)" }
    private func catalogueKey(_ scope: String) -> String { "textbook.catalogue.\(owner).\(scope)" }

    func loadPersonal() {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            personal = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "pdf" }
                .map { url in
                    let id = url.deletingPathExtension().lastPathComponent
                    return Textbook(id: id, title: UserDefaults.standard.string(forKey: titleKey(id)) ?? "Учебник")
                }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        } catch { self.error = error.localizedDescription }
    }

    func loadGroup(scope: String) async {
        let requestedScope = scope
        if loadedScope != requestedScope {
            loadedScope = requestedScope
            prefetchTask?.cancel()
            groupLoaded = false
            groupError = nil
            if let data = UserDefaults.standard.data(forKey: catalogueKey(requestedScope)),
               let cached = try? JSONDecoder().decode(GroupLibrary.self, from: data) {
                group = GroupLibrary(items: cached.items)
            } else {
                group = GroupLibrary()
            }
        }
        let request = UUID()
        groupRequest = request
        do {
            let result = try await loadGroupList()
            try Task.checkCancellation()
            guard groupRequest == request, requestedScope == scope, TimoraDeviceID.current == owner else { return }
            group = result
            groupLoaded = true
            groupError = nil
            saveCatalogue(scope: scope)
            prefetchTask?.cancel()
            prefetchTask = Task(priority: .utility) {
                await self.cache.prefetch(result.items, owner: owner)
            }
        } catch {
            if !Task.isCancelled, groupRequest == request, requestedScope == scope {
                groupError = TimoraAppError.describe(error)
            }
        }
    }

    /// Обновление экрана: pull-to-refresh и появление экрана пересканируют личные книги и вместе с тем
    /// перечитывают список группы — раньше обновление трогало только учебники группы (IOS-031).
    func refresh(scope: String, groupOnly: Bool) async {
        if !groupOnly { loadPersonal() }
        await loadGroup(scope: scope)
    }

    func saveCatalogue(scope: String) {
        guard loadedScope == scope, let data = try? JSONEncoder().encode(group) else { return }
        UserDefaults.standard.set(data, forKey: catalogueKey(scope))
    }

    /// Свежезагруженный групповой учебник встаёт первым в списке.
    func insertedGroupBook(_ book: Textbook) {
        group.items.removeAll { $0.id == book.id }
        group.items.insert(book, at: 0)
    }

    /// Удалённая групповая книга уходит из списка (сами список и каталог пересохраняет вызывающий).
    func removedGroupBook(_ id: String) {
        groupRequest = UUID()
        group.items.removeAll { $0.id == id }
    }

    func removedPersonalBook(_ id: String) {
        personal.removeAll { $0.id == id }
    }

    func cancelPrefetch() {
        prefetchTask?.cancel()
    }
}

struct TextbooksView: View {
    var groupOnly = false
    @Environment(AppStore.self) private var store
    @State private var model = TextbooksListModel()
    @State private var importModel = TextbookImportModel()
    @State private var importing = false
    @State private var publishing = false
    @State private var publicationScope: String?
    @State private var naming = false
    @State private var busy = false
    @State private var opened: OpenTextbook?

    private struct Removal {
        let book: Textbook
        let shared: Bool
        let scope: String
    }
    @State private var removal: Removal?

    @Environment(\.colorScheme) private var colorScheme

    @State private var openBookRow: String?

    private func bookRow(_ book: Textbook, shared: Bool, canDelete: Bool, open: @escaping () -> Void) -> some View {
        let delete: () -> Void = { removal = Removal(book: book, shared: shared, scope: scope) }
        let red = colorScheme == .dark ? Color(red: 0.72, green: 0.18, blue: 0.23)
                                      : Color(red: 0.64, green: 0.10, blue: 0.16)
        let action = SwipeAction(title: "Удалить", icon: "trash", tint: red, foreground: .white, perform: delete)
        return TimoraSwipeCard(id: (shared ? "group:" : "personal:") + book.id, openID: $openBookRow,
                               trailing: canDelete ? [action] : [], onTap: open) {
            HStack {
                Button(book.title, action: open).buttonStyle(.borderless)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if canDelete {
                    Menu {
                        Button("Удалить", systemImage: "trash", role: .destructive, action: delete)
                    } label: {
                        Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Действия с учебником")
                }
            }
            .padding(.leading, 4)
            .frame(minHeight: 44)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
        }
        .clipped()
    }

    private let owner = TimoraDeviceID.current
    private var scope: String { "\(store.currentInstitution.id)/\(store.group)" }
    private func titleKey(_ id: String) -> String { model.titleKey(id) }

    var body: some View {
        List {
            if !groupOnly {
                Section("Личные") {
                    ForEach(model.personal) { book in
                        bookRow(book, shared: false, canDelete: true) {
                            Task { await open(book, shared: false) }
                        }
                    }
                    Button { choose(shared: false) } label: { Label("Добавить PDF", systemImage: "plus") }
                }
            }
            Section(groupOnly ? "Общие PDF" : "От старосты") {
                ForEach(model.loadedScope == scope ? model.group.items : []) { book in
                    bookRow(book, shared: true, canDelete: model.group.canPublish) { Task { await open(book, shared: true) } }
                }
                if let groupError = model.groupError {
                    Text(groupError).foregroundStyle(.secondary)
                    Button("Повторить") { Task { await model.loadGroup(scope: scope) } }
                } else if !model.groupLoaded {
                    ProgressView()
                } else if model.group.items.isEmpty {
                    Text("Учебников группы пока нет").foregroundStyle(.secondary)
                }
                if groupOnly && model.groupLoaded && !model.group.canPublish {
                    Text("Добавлять PDF может подтверждённый староста группы.")
                        .foregroundStyle(.secondary)
                }
                if model.loadedScope == scope && model.group.canPublish {
                    Button { choose(shared: true) } label: {
                        Label("Добавить PDF для группы", systemImage: "person.3")
                    }
                }
            }
        }
        .confirmationDialog("Удалить учебник?", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
                            titleVisibility: .visible, presenting: removal) { target in
            Button("Удалить", role: .destructive) { Task { await remove(target) } }
            Button("Отмена", role: .cancel) {}
        } message: { target in
            Text(target.shared ? "«\(target.book.title)» будет удалён у всей группы." : "Удалить «\(target.book.title)» с этого устройства?")
        }
        .disabled(busy || importModel.busy)
        .overlay { if busy || importModel.busy { ProgressView().padding().background(.regularMaterial, in: Capsule()) } }
        .navigationTitle(groupOnly ? "Учебники группы" : "Мои учебники")
        .task(id: scope) {
            if !groupOnly { model.loadPersonal() }
            await TextbookPDFCache.shared.prune(owner: owner)
            await model.loadGroup(scope: scope)
        }
        .refreshable {
            // Обновление всегда пересканирует и личные книги, и список группы (IOS-031).
            await model.refresh(scope: scope, groupOnly: groupOnly)
        }
        .onChange(of: scope) {
            if opened?.shared == true { opened = nil }
            if removal?.shared == true { removal = nil }
            if publishing {
                importModel.pending = nil
                naming = false
                importing = false
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf]) { result in
            do {
                let url = try result.get()
                guard !publishing || (publicationScope == scope && model.loadedScope == scope && model.group.canPublish) else { return }
                importModel.pending = url
                importModel.title = String(url.deletingPathExtension().lastPathComponent.prefix(120))
                naming = true
            } catch {
                if (error as NSError).code != NSUserCancelledError { importModel.error = error.localizedDescription }
            }
        }
        .alert(publishing ? "Учебник для группы" : "Личный учебник", isPresented: $naming) {
            TextField("Название", text: Binding(get: { importModel.title }, set: { importModel.title = $0 }))
            Button("Отмена", role: .cancel) { importModel.pending = nil }
            Button("Добавить") { Task { await save() } }
                .disabled(importModel.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || importModel.title.count > 120)
        }
        .alert("Мои учебники", isPresented: Binding(get: { importModel.error != nil || model.error != nil },
                                                    set: { if !$0 { importModel.error = nil; model.error = nil } })) {
            if importModel.canRetryImport {
                Button("Повторить") { importModel.retry(); naming = true }
            }
            Button("Закрыть") { importModel.discardDraft(); model.error = nil }
        } message: { Text(importModel.error ?? model.error ?? "") }
        .sheet(item: $opened) { book in
            NavigationStack {
                TextbookReadingScreen(document: book.document, progressKey: "textbook.page.\(owner).\(book.id)")
                    .navigationTitle(book.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Готово") { opened = nil } }
            }
        }
    }

    private func remove(_ target: Removal) async {
        guard !target.shared || (target.scope == scope && model.group.canPublish) else { return }
        busy = true
        defer { busy = false }
        let id = target.book.id
        let requestedScope = scope
        do {
            if target.shared {
                try await TimoraAppClient.shared.send("textbooks/remove", ["id": id])
                if scope == requestedScope, model.loadedScope == requestedScope {
                    model.removedGroupBook(id)
                    model.saveCatalogue(scope: scope)
                }
                await TextbookPDFCache.shared.remove(owner: owner, id: id)
            } else {
                try FileManager.default.removeItem(at: model.folder.appending(path: id + ".pdf"))
                model.removedPersonalBook(id)
                UserDefaults.standard.removeObject(forKey: titleKey(id))
            }
            let key = "textbook.page.\(owner).\(id)"
            UserDefaults.standard.removeObject(forKey: key)
            UserDefaults.standard.removeObject(forKey: key + ".position")
        } catch { importModel.error = error.localizedDescription }
    }

    private func choose(shared: Bool) {
        publishing = shared
        publicationScope = shared ? scope : nil
        importing = true
    }

    private func save() async {
        guard importModel.pending != nil, !publishing || publicationScope == scope else { return }
        let requestedScope = scope
        let id = UUID().uuidString
        let destination = model.folder.appending(path: id + ".pdf")
        await importModel.confirm(forGroup: publishing,
                                  publish: { url, name, forGroup in
            let encoded = try await Task.detached(priority: .userInitiated) {
                try TextbookImport.run(from: url, to: destination, forGroup: forGroup)
            }.value
            if let encoded {
                guard !Task.isCancelled, TimoraDeviceID.current == owner, scope == requestedScope,
                      model.loadedScope == requestedScope, model.group.canPublish else { return }
                let book: Textbook = try await TimoraAppClient.shared.post(
                    "textbooks/upload", ["title": name, "pdf": encoded], timeout: 90)
                if scope == requestedScope, model.loadedScope == requestedScope {
                    model.removedGroupBook(book.id)
                    model.insertedGroupBook(book)
                    model.saveCatalogue(scope: scope)
                }
            } else {
                UserDefaults.standard.set(name, forKey: titleKey(id))
                model.loadPersonal()
            }
        },
                                  scopeIsCurrent: {
                                      TimoraDeviceID.current == owner && (!publishing || publicationScope == scope)
                                  })
    }

    private func open(_ book: Textbook, shared: Bool) async {
        guard !busy, !shared || model.loadedScope == scope else { return }
        let requestedScope = scope
        busy = true
        defer { busy = false }
        do {
            let document: PDFDocument
            if shared {
                document = try await TextbookPDFCache.shared.openDocument(owner: owner, id: book.id) {
                    try await TextbookPDFCache.fetch(id: book.id)
                }
            } else {
                guard let personal = await TextbookPDFCache.readDocument(model.folder.appending(path: book.id + ".pdf")) else {
                    throw TimoraAppError(status: 400, message: "Не удалось открыть PDF.")
                }
                document = personal
            }
            try Task.checkCancellation()
            guard TimoraDeviceID.current == owner, !shared || requestedScope == scope else { return }
            opened = OpenTextbook(id: book.id, title: book.title, document: document, shared: shared)
        } catch is CancellationError {
            return
        } catch {
            if !shared || requestedScope == scope { importModel.error = TimoraAppError.describe(error) }
        }
    }
}

private struct TextbookReadingScreen: View {
    let document: PDFDocument
    let progressKey: String
    @State private var page = 1
    @State private var jump: TextbookPageJump?
    @State private var jumping = false
    @State private var number = ""

    var body: some View {
        let target = Int(number.trimmingCharacters(in: .whitespaces))
        TextbookReader(document: document, key: progressKey, jump: jump) { page = $0 }
            .toolbar {
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        number = String(page)
                        jumping = true
                    } label: {
                        Label("\(page) / \(document.pageCount)", systemImage: "doc.text")
                    }
                    .accessibilityLabel("Страница \(page) из \(document.pageCount). Перейти к странице")
                }
            }
            .alert("Перейти к странице", isPresented: $jumping) {
                TextField("Номер страницы", text: $number).keyboardType(.numberPad)
                Button("Отмена", role: .cancel) {}
                Button("Открыть") {
                    if let target { jump = TextbookPageJump(number: target) }
                }
                .disabled(target.map { (1...max(1, document.pageCount)).contains($0) } != true)
            }
    }
}

private struct TextbookPageJump {
    let id = UUID()
    let number: Int
}

private struct TextbookReader: UIViewRepresentable {
    let document: PDFDocument
    let key: String
    let jump: TextbookPageJump?
    let pageChanged: (Int) -> Void

    final class Coordinator {
        var lastJump: UUID?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ReadingPDFView {
        let reader = ReadingPDFView(document: document, progressKey: key)
        reader.pageChanged = pageChanged
        return reader
    }

    func updateUIView(_ view: ReadingPDFView, context: Context) {
        view.pageChanged = pageChanged
        if let jump, jump.id != context.coordinator.lastJump {
            context.coordinator.lastJump = jump.id
            view.openPage(jump.number)
        }
    }

    static func dismantleUIView(_ view: ReadingPDFView, coordinator: ()) { view.savePosition() }
}

final class ReadingPDFView: PDFView {
    var pageChanged: ((Int) -> Void)?
    private let progressKey: String
    private var hasRestored = false
    private var scrolling: NSKeyValueObservation?
    private weak var observedScrollView: UIScrollView?
    private var pendingSave: DispatchWorkItem?

    init(document: PDFDocument, progressKey: String) {
        self.progressKey = progressKey
        super.init(frame: .zero)
        displayMode = .singlePageContinuous
        displayDirection = .vertical
        autoScales = true
        self.document = document
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        observeScrollViewIfNeeded()
        guard !hasRestored, !bounds.isEmpty, let document, document.pageCount > 0 else { return }
        hasRestored = true
        let defaults = UserDefaults.standard
        let index = min(max(0, defaults.integer(forKey: progressKey)), document.pageCount - 1)
        if let page = document.page(at: index) {
            if let position = defaults.dictionary(forKey: progressKey + ".position"),
               position["page"] as? Int == index,
               let x = position["x"] as? Double, let y = position["y"] as? Double,
               x.isFinite, y.isFinite {
                if let scale = position["scale"] as? Double, scale.isFinite, scale > 0 {
                    autoScales = false
                    scaleFactor = min(max(CGFloat(scale), minScaleFactor), maxScaleFactor)
                }
                go(to: PDFDestination(page: page, at: CGPoint(x: x, y: y)))
            } else {
                go(to: page)
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(rememberPage),
                                               name: .PDFViewPageChanged, object: self)
        NotificationCenter.default.addObserver(self, selector: #selector(savePosition),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
        rememberPage()
    }

    private func observeScrollViewIfNeeded() {
        guard let scrollView = Self.findEnabledScrollView(in: self) else { return }
        guard scrollView !== observedScrollView else { return }
        observedScrollView = scrollView
        scrolling = scrollView.observe(\.contentOffset) { [weak self] _, _ in self?.scheduleSave() }
    }

    /// Поиск рабочего скролла PDFKit: идём в глубину по всем вложенным subviews — положение внутри
    /// страницы не должно зависеть от того, на каком уровне иерархии PDFKit держит скролл (IOS-033).
    static func findEnabledScrollView(in root: UIView) -> UIScrollView? {
        var children = root.subviews
        while !children.isEmpty {
            let view = children.removeLast()
            if let scrollView = view as? UIScrollView, scrollView.isScrollEnabled { return scrollView }
            children.append(contentsOf: view.subviews)
        }
        return nil
    }

    private func scheduleSave() {
        guard pendingSave == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.savePosition() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    @objc func savePosition() {
        pendingSave?.cancel()
        pendingSave = nil
        guard hasRestored else { return }
        rememberPage()
        guard let location = currentDestination, let page = location.page,
              page == currentPage, let document else { return }
        let point = location.point
        guard point.x.isFinite, point.y.isFinite else { return }
        UserDefaults.standard.set(["page": document.index(for: page), "x": Double(point.x), "y": Double(point.y), "scale": Double(scaleFactor)],
                                  forKey: progressKey + ".position")
    }

    @objc private func rememberPage() {
        guard let page = currentPage, let document else { return }
        let index = document.index(for: page)
        guard index < document.pageCount else { return }
        UserDefaults.standard.set(index, forKey: progressKey)
        DispatchQueue.main.async { [weak self] in self?.pageChanged?(index + 1) }
    }

    func openPage(_ number: Int) {
        guard number > 0, let document, number <= document.pageCount,
              let page = document.page(at: number - 1) else { return }
        go(to: page)
        rememberPage()
    }
}
