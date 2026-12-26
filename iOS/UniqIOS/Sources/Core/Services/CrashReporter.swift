import Foundation
import MetricKit

/// Падения и зависания приложения — на сервер Timora (аудит стабильности 14.11.2026).
///
/// MetricKit — системный механизм iOS, без сторонних SDK: раз в сутки (и при следующем запуске после падения)
/// система отдаёт приложению диагностику — тип исключения, сигнал, причину завершения, стек вызовов.
/// Сервер (`/api/diag/error`, client_errors.py) хранит отчёт без идентификатора человека и устройства
/// и показывает сводку в утреннем отчёте владельцу. Раньше о падениях узнавали только из отзывов.
final class CrashReporter: NSObject, MXMetricManagerSubscriber {
    static let shared = CrashReporter()

    private var api: AppAPI?
    private var started = false

    func start(api: AppAPI) {
        guard !started else { return }
        started = true
        self.api = api
        MXMetricManager.shared.add(self)
        // Отчёты, пришедшие, пока приложение было закрыто (iOS 14+ хранит их до первого подписчика).
        didReceive(MXMetricManager.shared.pastDiagnosticPayloads)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        guard let api, !payloads.isEmpty else { return }
        var reports: [(kind: String, version: String, message: String, stack: String)] = []
        for payload in payloads {
            for crash in payload.crashDiagnostics ?? [] {
                let parts = [
                    crash.exceptionType.map { "exception \($0)" },
                    crash.exceptionCode.map { "code \($0)" },
                    crash.signal.map { "signal \($0)" },
                    crash.terminationReason,
                    crash.virtualMemoryRegionInfo,
                ].compactMap { $0 }
                reports.append((
                    "crash", crash.metaData.applicationBuildVersion,
                    "Crash: " + (parts.isEmpty ? "unknown" : parts.joined(separator: ", ")),
                    Self.stack(crash.callStackTree)
                ))
            }
            for hang in payload.hangDiagnostics ?? [] {
                let seconds = hang.hangDuration.converted(to: .seconds).value
                reports.append((
                    "hang", hang.metaData.applicationBuildVersion,
                    String(format: "Hang %.1f s", seconds),
                    Self.stack(hang.callStackTree)
                ))
            }
        }
        guard !reports.isEmpty else { return }
        Task.detached(priority: .background) {
            for report in reports.prefix(10) {
                await api.clientError(kind: report.kind, version: report.version,
                                      message: report.message, stack: report.stack)
            }
        }
    }

    /// Стек — JSON MetricKit, обрезанный: на сервере место ограничено, а для подписи хватает верхних кадров.
    private static func stack(_ tree: MXCallStackTree) -> String {
        let data = tree.jsonRepresentation()
        guard data.count > 6000 else { return String(decoding: data, as: UTF8.self) }
        struct Preview: Encodable { let truncated = true; let preview: String }
        for length in [2800, 1400, 500] {
            let value = Preview(preview: String(String(decoding: data, as: UTF8.self).prefix(length)))
            if let encoded = try? JSONEncoder().encode(value), encoded.count <= 6000 {
                return String(decoding: encoded, as: UTF8.self)
            }
        }
        return #"{"truncated":true}"#
    }
}
