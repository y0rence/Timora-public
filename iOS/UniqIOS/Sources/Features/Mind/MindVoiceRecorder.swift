import AVFoundation
import Speech
import Observation
import SwiftUI

/// Распознаватель речи: настоящий SFSpeechRecognizer подходит как есть; тесты подставляют фейк,
/// потому что Speech в симуляторе результата не даёт (IOS-043/044).
protocol MindSpeechRecognizing: AnyObject {
    var isAvailable: Bool { get }
    var supportsOnDeviceRecognition: Bool { get }
    /// Слушает запрос и выдаёт (текст, финал) или сбой; возвращает задачу, чтобы её отменить.
    func recognitionTask(with request: SFSpeechAudioBufferRecognitionRequest,
                         onUpdate: @escaping @Sendable (_ text: String?, _ isFinal: Bool, _ failed: Bool) -> Void) -> MindSpeechTask
}

/// Задача распознавания — её только отменяют.
protocol MindSpeechTask: AnyObject {
    func cancel()
}

extension SFSpeechRecognitionTask: MindSpeechTask {}

extension SFSpeechRecognizer: MindSpeechRecognizing {
    func recognitionTask(with request: SFSpeechAudioBufferRecognitionRequest,
                         onUpdate: @escaping @Sendable (_ text: String?, _ isFinal: Bool, _ failed: Bool) -> Void) -> MindSpeechTask {
        recognitionTask(with: request, resultHandler: { result, error in
            onUpdate(result?.bestTranscription.formattedString, result?.isFinal == true, error != nil)
        })
    }
}

/// Запись звука для диктовки: аудио-сессия и микрофонные буферы. Настоящая реализация —
/// поверх AVAudioEngine; в тестах микрофона нет, подставляется фейк.
protocol MindAudioRecording: AnyObject {
    /// Включить категорию записи и активировать аудио-сессию; бросает, если системное аудио отказало.
    func activate() throws
    /// Начать приём буферов и стримить их в запрос распознавания. Бросает
    /// MindVoiceCaptureError.microphoneUnavailable, если у входа нулевой формат (микрофона нет).
    func startCapture(request: SFSpeechAudioBufferRecognitionRequest,
                      onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws
    /// Остановить приём; true — приём шёл и запрос надо закрыть (endAudio).
    func stopCapture() -> Bool
    /// Вернуть аудио-сессию системе.
    func deactivate()
}

/// Микрофон недоступен — у этой причины свой текст на экране.
enum MindVoiceCaptureError: Error {
    case microphoneUnavailable
}

/// Настоящее аудио поверх AVAudioEngine: логика прежнего рекордера один в один.
private final class SystemAudioRecording: MindAudioRecording {
    private let engine = AVAudioEngine()
    private var hasTap = false

    func activate() throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.record, mode: .measurement)
        try audio.setActive(true)
    }

    func startCapture(request: SFSpeechAudioBufferRecognitionRequest,
                      onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw MindVoiceCaptureError.microphoneUnavailable }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in onBuffer(buffer) }
        hasTap = true
        engine.prepare()
        try engine.start()
    }

    func stopCapture() -> Bool {
        if engine.isRunning { engine.stop() }
        guard hasTap else { return false }
        hasTap = false
        engine.inputNode.removeTap(onBus: 0)
        return true
    }

    func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Голосовой вопрос Mind: запись и распознавание речи через Apple Speech. Mind получает только текст.
/// Распознавание само ставит знаки препинания и заглавные буквы; уровень звука — для «волны» на экране.
@MainActor
@Observable
final class MindVoiceRecorder: NSObject {
    private(set) var isStarting = false
    private(set) var isRecording = false
    private(set) var isFinishing = false
    private(set) var transcript = ""
    private(set) var finishedTranscript: String?
    private(set) var levels: [CGFloat] = Array(repeating: 0.06, count: 20)
    private(set) var elapsed: TimeInterval = 0
    var error: String?
    private(set) var offersNetworkRetry = false
    /// Идентификатор текущей записи: поздние результаты прежних записей по нему отбрасываются.
    private(set) var recordingID: UUID?

    /// Сколько ждать финальную расшифровку после остановки записи (тесты сокращают окно; IOS-044).
    @ObservationIgnored var finalizationTimeout: Duration = .seconds(5)
    /// Монотонное время устройства: systemUptime не зависит от перевода системных часов (IOS-045).
    @ObservationIgnored var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Швы тестов: подменяют разрешения, распознаватель и аудио; nil — настоящие (IOS-043/044).
    @ObservationIgnored var permissionProbe: ((UUID) async -> String?)?
    @ObservationIgnored var recognizerFactory: ((Locale) -> MindSpeechRecognizing?)?
    @ObservationIgnored var audioProvider: (() -> MindAudioRecording)?

    @ObservationIgnored private let systemAudio: MindAudioRecording = SystemAudioRecording()
    @ObservationIgnored private var recognizer: MindSpeechRecognizing?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: MindSpeechTask?
    private var timer: Timer?
    private var finalization: Task<Void, Never>?
    private var startedAt = ProcessInfo.processInfo.systemUptime
    @ObservationIgnored private var audio: MindAudioRecording?
    private var activatedAudioSession = false

    /// Локаль распознавания по коду языка интерфейса: белорусский — be-BY (IOS-042),
    /// незнакомые языки — русский fallback.
    static func recognitionLocale(for language: String) -> Locale {
        switch language {
        case "en": return Locale(identifier: "en-US")
        case "kk": return Locale(identifier: "kk-KZ")
        case "be": return Locale(identifier: "be-BY")
        case "hi": return Locale(identifier: "hi-IN")
        case "zh": return Locale(identifier: "zh-CN")
        default: return Locale(identifier: "ru-RU")
        }
    }

    /// Режим распознавания: по умолчанию — только на устройстве (приватность); сетевой сервис Apple
    /// включается явным повтором после сбоя (IOS-043). На устройстве без локальной модели не форсим.
    static func requiresOnDevice(supportsOnDevice: Bool, allowNetwork: Bool) -> Bool {
        supportsOnDevice && !allowNetwork
    }

    /// Подсказка после сбоя: прервался локальный режим — предлагаем явный повтор через сервис Apple (IOS-043).
    static func networkRetryHint(localOnly: Bool, failed: Bool) -> String? {
        guard failed, localOnly else { return nil }
        return "Распознавание на устройстве прервалось. Можно повторить через сервис Apple."
    }

    private static func locale() -> Locale {
        recognitionLocale(for: Tr.language.rawValue)
    }

    func start(allowNetwork: Bool = false) async {
        guard recordingID == nil else { return }
        let id = UUID()
        recordingID = id
        isStarting = true
        transcript = ""
        finishedTranscript = nil
        error = nil
        offersNetworkRetry = false
        elapsed = 0
        // Имя отличается от функции permissionError(for:): одноимённая переменная затеняла бы её.
        let permissionFailure: String?
        if let permissionProbe {
            permissionFailure = await permissionProbe(id)
        } else {
            permissionFailure = await permissionError(for: id)
        }
        guard recordingID == id else { return }
        isStarting = false
        if let permissionFailure {
            recordingID = nil
            error = permissionFailure
            return
        }
        let locale = Self.locale()
        let recognizer = recognizerFactory?(locale) ?? SFSpeechRecognizer(locale: locale)
        if recognizer == nil {
            recordingID = nil
            error = "Выбранный язык диктовки недоступен на этом устройстве."
            return
        }
        guard let recognizer, recognizer.isAvailable else {
            recordingID = nil
            error = "Распознавание речи сейчас недоступно"
            return
        }
        self.recognizer = recognizer
        let audio = audioProvider?() ?? systemAudio
        self.audio = audio
        do {
            try audio.activate()
            activatedAudioSession = true
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            let localOnly = Self.requiresOnDevice(supportsOnDevice: recognizer.supportsOnDeviceRecognition,
                                                  allowNetwork: allowNetwork)
            request.requiresOnDeviceRecognition = localOnly
            request.addsPunctuation = true
            self.request = request
            task = recognizer.recognitionTask(with: request) { [weak self] text, isFinal, failed in
                Task { @MainActor in
                    guard let self, self.recordingID == id else { return }
                    self.accept(text: text, isFinal: isFinal, failed: failed, localOnly: localOnly, id: id)
                }
            }
            // Гейт стоит в аудиоколбэке на фоновом потоке: расчёт RMS и задача на MainActor —
            // только для каждого ~75-го миллисекундного интервала, а не для каждого буфера (IOS-046).
            let meter = MindVoiceMeterGate()
            try audio.startCapture(request: request) { [weak self, request] buffer in
                request.append(buffer)
                guard meter.shouldSample(at: ProcessInfo.processInfo.systemUptime) else { return }
                let level = Self.level(of: buffer)
                Task { @MainActor in
                    guard let self, self.recordingID == id, self.isRecording else { return }
                    self.levels = Array(self.levels.dropFirst()) + [level]
                }
            }
            startedAt = uptime()
            isRecording = true
            timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.recordingID == id, self.isRecording else { return }
                    self.updateElapsed(id: id)
                }
            }
        } catch MindVoiceCaptureError.microphoneUnavailable {
            error = "Микрофон сейчас недоступен"
            teardown()
        } catch {
            self.error = "Не удалось включить микрофон"
            teardown()
        }
    }

    /// После остановки ждём финальную расшифровку (IOS-044): recordingID живёт всё окно ожидания,
    /// поэтому поздний финал от Speech принимается. При таймауте сохраняем уже распознанный текст.
    func finish() {
        guard isRecording, let id = recordingID else { return }
        isFinishing = true
        stopCapture()
        let timeout = finalizationTimeout
        finalization = Task { [weak self] in
            do { try await Task.sleep(for: timeout) }
            catch { return }
            self?.complete(id: id)
            if self?.finishedTranscript?.isEmpty == false {
                self?.error = "Не удалось дождаться полной расшифровки. Проверьте текст перед отправкой."
            }
        }
    }

    /// Тик таймера записи: длительность — строго от монотонного источника времени (IOS-045),
    /// 120 секунд — предел, дальше запись заканчивается сама.
    func updateElapsed(id: UUID) {
        guard recordingID == id, isRecording else { return }
        elapsed = uptime() - startedAt
        if elapsed >= 120 { finish() }
    }

    /// Результат распознавания: текст — в живую расшифровку, финал или сбой закрывают запись;
    /// после сбоя локального режима предлагаем явный повтор через сервис Apple (IOS-043).
    private func accept(text: String?, isFinal: Bool, failed: Bool, localOnly: Bool, id: UUID) {
        guard recordingID == id else { return }
        if let text { transcript = text }
        if isFinal || failed {
            complete(id: id)
            if failed, let hint = Self.networkRetryHint(localOnly: localOnly, failed: true) {
                offersNetworkRetry = true
                error = hint
            }
        }
    }

    private func complete(id: UUID) {
        guard recordingID == id else { return }
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        teardown()
        finishedTranscript = text
        if text.isEmpty { error = "Речь не распознана. Попробуйте ещё раз." }
    }

    func cancel() {
        guard recordingID != nil else { return }
        transcript = ""
        teardown()
    }

    private func stopCapture() {
        if audio?.stopCapture() == true { request?.endAudio() }
        timer?.invalidate()
        timer = nil
        isRecording = false
    }

    private func teardown() {
        recordingID = nil
        isStarting = false
        finalization?.cancel()
        finalization = nil
        stopCapture()
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
        isFinishing = false
        levels = Array(repeating: 0.06, count: levels.count)
        if activatedAudioSession {
            activatedAudioSession = false
            audio?.deactivate()
        }
    }

    nonisolated private static func level(of buffer: AVAudioPCMBuffer) -> CGFloat {
        guard let channel = buffer.floatChannelData?[0] else { return 0.06 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0.06 }
        var sum: Float = 0
        for index in 0..<count { sum += channel[index] * channel[index] }
        let rms = sqrt(sum / Float(count))
        return CGFloat(min(1, max(0.06, rms * 9)))
    }

    private func permissionError(for id: UUID) async -> String? {
        let speech = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
        guard recordingID == id else { return nil }
        guard speech else { return "Разрешите распознавание речи в настройках устройства" }
        let microphone = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
        }
        return microphone ? nil : "Разрешите доступ к микрофону в настройках устройства"
    }
}

/// Гейт «волны»: не чаще одного сэмпла за 75 мс (IOS-046) — расчёт RMS и задача на MainActor
/// ставятся только изредка, а не на каждый аудиобуфер. Сам гейт чистый и потокобезопасный.
final class MindVoiceMeterGate: @unchecked Sendable {
    private let lock = NSLock()
    // Первый сэмпл проходит всегда, при любом значении часов (в том числе нулевом).
    private var lastSample: TimeInterval = -.infinity

    func shouldSample(at time: TimeInterval) -> Bool {
        lock.withLock {
            guard time - lastSample >= 0.075 else { return false }
            lastSample = time
            return true
        }
    }
}
