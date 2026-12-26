import CryptoKit
import UIKit

/// Картинки рекламы. Имя файла баннера уникально и содержимое по нему не меняется,
/// поэтому храним их в памяти и на диске и качаем заранее, как только пришёл список.
///
/// Ключ — путь картинки, а не полный адрес: приложение переключается между mytimora.ru
/// и timoratable.duckdns.org (это один сервер), и раньше каждая смена адреса считалась
/// новой картинкой — баннер качался заново, а старый файл удалялся. Отсюда
/// «реклама плохо подгружается».
@MainActor
final class PromoImageCache {
    static let shared = PromoImageCache()

    /// Сервер в Новосибирске отдаёт те же картинки (/api/mini/media/banners/…) и держит тёплое
    /// соединение с основным: из России это быстрее и надёжнее, чем идти через границу самому.
    nonisolated static let mirror = URL(string: "https://vk.mytimora.ru")!

    private let memory = NSCache<NSString, UIImage>()
    private let diskCleanup = DispatchQueue(label: "Timora.PromoCacheCleanup", qos: .utility)
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("promo", isDirectory: true)

    /// Готовая картинка из памяти — без диска и сети, можно звать из init вью.
    func memoryImage(_ url: URL) -> UIImage? {
        memory.object(forKey: Self.key(url) as NSString)
    }

    func image(for url: URL) async -> UIImage? {
        let key = Self.key(url)
        if let image = memory.object(forKey: key as NSString) { return image }
        if let task = inFlight[key] { return await task.value }
        let file = file(for: key)
        let directory = directory
        let task = Task.detached(priority: .utility) { () -> UIImage? in
            // Диск и декодирование — не на главном потоке.
            if let data = try? Data(contentsOf: file), let image = UIImage(data: data) {
                return image.preparingForDisplay() ?? image
            }
            for source in Self.sources(for: url) {
                let request = URLRequest(url: source, timeoutInterval: source.host == url.host ? 25 : 10)
                guard let (data, response) = try? await URLSession.shared.data(for: request),
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      let image = UIImage(data: data) else { continue }
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
                return image.preparingForDisplay() ?? image
            }
            return nil
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image { memory.setObject(image, forKey: key as NSString) }
        return image
    }

    /// Качает текущие варианты и оставляет на диске варианты всех действующих баннеров.
    func prefetch(_ urls: [URL], retaining variants: Set<URL>) {
        let keep = Set(variants.union(urls).map { file(for: Self.key($0)).lastPathComponent })
        let directory = directory
        diskCleanup.async {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            for name in files where !keep.contains(name) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
        for url in urls where memoryImage(url) == nil {
            Task { _ = await image(for: url) }
        }
    }

    /// Сначала зеркало в России, потом адрес как есть. Картинки с чужих серверов — только напрямую.
    /// Свой адрес API в окружении (локальный бэкенд, QA) — только он, без зеркала; выбраны Нидерланды —
    /// сначала прямой адрес, зеркало запасным (Kimi QA 28.10, TQA-005).
    nonisolated static func sources(for url: URL) -> [URL] {
        guard AppConfig.apiOverride == nil,
              url.path.hasPrefix("/api/mini/media/banners/"),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return [url] }
        parts.scheme = mirror.scheme
        parts.host = mirror.host
        parts.port = nil
        guard let mirrored = parts.url, mirrored != url else { return [url] }
        return ServerPreference.current == .netherlands ? [url, mirrored] : [mirrored, url]
    }

    nonisolated static func key(_ url: URL) -> String {
        url.path.hasPrefix("/api/mini/media/banners/") ? url.path : url.absoluteString
    }

    /// Имя файла — хэш ключа: из адреса с сервера не берём ничего, что могло бы
    /// указать за пределы папки кэша («..», слеши).
    private func file(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(String(digest.prefix(32)) + ".img")
    }
}
