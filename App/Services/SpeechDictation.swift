import Foundation
import Speech
import AVFoundation

/// Передаёт звук с микрофона текущему запросу распознавания. Вызывается из аудиопотока.
private final class AudioRouter: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    func set(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        self.request = request
        lock.unlock()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let current = request
        lock.unlock()
        current?.append(buffer)
    }
}

/// Диктовка на русском: микрофон → текст. Распознавание идёт на устройстве, если iPhone это умеет.
/// Длинная диктовка склеивается из фрагментов: распознаватель завершает фрагмент на паузе,
/// запись при этом продолжается.
@MainActor
final class SpeechDictation: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var text = ""
    @Published var errorMessage: String?

    private var committed = ""
    private var partial = ""
    private var generation = 0
    private var quickFailures = 0
    private var lastBegin = Date()
    private var useOnDevice = true

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ru-RU"))
    private let engine = AVAudioEngine()
    private let router = AudioRouter()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    func toggle() {
        if isRecording {
            stop()
        } else {
            Task { await start() }
        }
    }

    func start() async {
        guard !isRecording else { return }
        errorMessage = nil
        guard await Self.requestSpeechAccess() else {
            errorMessage = "Нет доступа к распознаванию речи. Разрешите его: Настройки iPhone → Pulse Life."
            return
        }
        guard await Self.requestMicrophoneAccess() else {
            errorMessage = "Нет доступа к микрофону. Разрешите его: Настройки iPhone → Pulse Life."
            return
        }
        guard let recognizer, recognizer.isAvailable else {
            errorMessage = "Распознавание русской речи сейчас недоступно."
            return
        }
        guard !isRecording else { return }
        committed = ""
        partial = ""
        text = ""
        quickFailures = 0
        useOnDevice = recognizer.supportsOnDeviceRecognition
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let input = engine.inputNode
            guard input.outputFormat(forBus: 0).sampleRate > 0 else {
                errorMessage = "Микрофон недоступен."
                return
            }
            input.removeTap(onBus: 0)
            Self.installTap(on: input, router: router)
            engine.prepare()
            try engine.start()
            isRecording = true
            beginRecognition(recognizer)
        } catch {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            errorMessage = "Не удалось включить микрофон."
        }
    }

    func stop() {
        guard isRecording else { return }
        isRecording = false
        generation += 1          // поздние ответы распознавателя больше не учитываются
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        router.set(nil)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        commitPartial()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Очищает накопленный текст (после того как он использован).
    func reset() {
        committed = ""
        partial = ""
        text = ""
    }

    // MARK: - Распознавание

    private func beginRecognition(_ recognizer: SFSpeechRecognizer) {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if useOnDevice { request.requiresOnDeviceRecognition = true }
        self.request = request
        router.set(request)
        generation += 1
        lastBegin = Date()
        let current = generation
        task = Self.makeTask(recognizer: recognizer, request: request) { [weak self] newText, isFinal, failed in
            Task { @MainActor in
                self?.handle(newText: newText, isFinal: isFinal, failed: failed, generation: current)
            }
        }
    }

    private func handle(newText: String, isFinal: Bool, failed: Bool, generation current: Int) {
        guard current == generation else { return }
        if !newText.isEmpty {
            partial = newText
            publish()
        }
        guard isFinal || failed else { return }
        commitPartial()
        guard isRecording, let recognizer, recognizer.isAvailable else { return }
        if failed, Date().timeIntervalSince(lastBegin) < 1.5 {
            quickFailures += 1
            useOnDevice = false   // модель на устройстве не готова — пробуем через сервер Apple
        } else {
            quickFailures = 0
        }
        if quickFailures >= 3 {
            stop()
            errorMessage = "Не получается распознать речь. Проверьте интернет и попробуйте ещё раз."
            return
        }
        beginRecognition(recognizer)
    }

    private func commitPartial() {
        if !partial.isEmpty {
            committed = committed.isEmpty ? partial : committed + " " + partial
            partial = ""
        }
        publish()
    }

    private func publish() {
        if committed.isEmpty {
            text = partial
        } else if partial.isEmpty {
            text = committed
        } else {
            text = committed + " " + partial
        }
    }

    // MARK: - Вне главного потока

    nonisolated private static func installTap(on node: AVAudioInputNode, router: AudioRouter) {
        let format = node.outputFormat(forBus: 0)
        node.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            router.append(buffer)
        }
    }

    nonisolated private static func makeTask(recognizer: SFSpeechRecognizer,
                                             request: SFSpeechAudioBufferRecognitionRequest,
                                             onUpdate: @escaping @Sendable (String, Bool, Bool) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let text = result?.bestTranscription.formattedString ?? ""
            let isFinal = result?.isFinal ?? false
            onUpdate(text, isFinal, error != nil)
        }
    }

    nonisolated private static func requestSpeechAccess() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    nonisolated private static func requestMicrophoneAccess() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }
}
