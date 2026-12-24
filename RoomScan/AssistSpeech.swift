import AVFoundation
import Foundation
import RoomScanCore
import Speech

/// On-device speech, microphone capture, and a simple wake-word spotter.
/// Audio stays in memory on this device unless Settings chooses Home Assistant speech-to-text.
@MainActor
final class AssistSpeech: ObservableObject {
    @Published var transcript = ""
    @Published var message: String?

    private let audioEngine = AVAudioEngine()
    private let tap = AssistAudioTap()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var wakeHandler: ((String) -> Void)?

    var capturedPCM: Data { tap.snapshotPCM() }

    func requestPermissions(needsSpeech: Bool) async -> Bool {
        let mic = await requestMicrophone()
        guard mic else {
            message = "The microphone is off. Assist cannot hear you."
            return false
        }
        if needsSpeech {
            let speech = await requestSpeech()
            guard speech else {
                message = "Speech recognition is off. On-device Assist needs it to turn speech into text."
                return false
            }
        }
        return true
    }

    func startListening(onDeviceRecognition: Bool, capturePCM: Bool) throws {
        stopEngine()
        transcript = ""
        message = nil
        tap.reset(capturePCM: capturePCM, request: nil)
        try activateSession()
        if onDeviceRecognition {
            try startRecognizer()
        }
        try startEngine()
    }

    func stopListening() -> (text: String, pcm: Data) {
        request?.endAudio()
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let audio = tap.snapshotPCM()
        stopEngine()
        return (text, audio)
    }

    func startWakeWord(handler: @escaping (String) -> Void) throws {
        stopEngine()
        wakeHandler = handler
        transcript = ""
        tap.reset(capturePCM: false, request: nil)
        try activateSession()
        try startRecognizer()
        try startEngine()
    }

    func stopWakeWord() {
        wakeHandler = nil
        request?.endAudio()
        stopEngine()
    }

    private func startRecognizer() throws {
        let localeID = AssistConversation.speechLocaleIdentifier(localeIdentifier: Locale.current.identifier)
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)), recognizer.isAvailable else {
            throw AssistSpeechError.languageUnavailable
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw AssistSpeechError.onDeviceUnavailable
        }
        self.recognizer = recognizer
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        self.request = request
        tap.attach(request: request)
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString ?? ""
            Task { @MainActor in
                guard let self else { return }
                if !text.isEmpty {
                    self.transcript = text
                    if let wakeHandler = self.wakeHandler {
                        let match = AssistWakeWord.match(
                            transcript: text,
                            localeIdentifier: Locale.current.identifier
                        )
                        if match.matched {
                            wakeHandler(match.remainder)
                        }
                    }
                } else if error != nil {
                    self.message = "Could not hear that on this device."
                }
            }
        }
    }

    private func startEngine() throws {
        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        let tap = self.tap
        input.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
            tap.consume(buffer)
        }
        audioEngine.prepare()
        try audioEngine.start()
    }

    private func stopEngine() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
        tap.attach(request: nil)
    }

    private func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .duckOthers])
        try session.setActive(true, options: .notifyOthersOnDeactivation)
    }

    private func requestMicrophone() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    private func requestSpeech() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }
}

enum AssistSpeechError: LocalizedError {
    case languageUnavailable
    case onDeviceUnavailable

    var errorDescription: String? {
        switch self {
        case .languageUnavailable:
            return "Swedish or English speech recognition is not available on this device."
        case .onDeviceUnavailable:
            let localeID = AssistConversation.speechLocaleIdentifier(localeIdentifier: Locale.current.identifier)
            let language = localeID == "sv-SE" ? "Swedish" : "English"
            return "Download the on-device \(language) speech model, then try again."
        }
    }
}

/// Audio-thread buffer. Recognition requests and PCM conversion stay off the main actor.
private final class AssistAudioTap: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var capturePCM = false
    private var pcm = Data()

    func reset(capturePCM: Bool, request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        self.capturePCM = capturePCM
        self.request = request
        pcm = Data()
        lock.unlock()
    }

    func attach(request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        self.request = request
        lock.unlock()
    }

    func consume(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let request = self.request
        let capturePCM = self.capturePCM
        lock.unlock()
        request?.append(buffer)
        guard capturePCM, let converted = AssistPCM.int16Mono(from: buffer) else { return }
        lock.lock()
        pcm.append(converted)
        lock.unlock()
    }

    func snapshotPCM() -> Data {
        lock.lock()
        let copy = pcm
        lock.unlock()
        return copy
    }
}

enum AssistPCM {
    static let sampleRate = 16_000.0

    static func int16Mono(from buffer: AVAudioPCMBuffer) -> Data? {
        if let input = buffer.floatChannelData?[0] {
            let ratio = buffer.format.sampleRate / sampleRate
            guard ratio > 0 else { return nil }
            let frames = Int(buffer.frameLength)
            guard frames > 0 else { return nil }
            let outCount = max(1, Int(Double(frames) / ratio))
            var samples = [Int16](repeating: 0, count: outCount)
            for index in 0..<outCount {
                let source = min(frames - 1, Int(Double(index) * ratio))
                let clipped = max(-1, min(1, input[source]))
                samples[index] = Int16(clipped * Float(Int16.max))
            }
            return samples.withUnsafeBufferPointer { Data(buffer: $0) }
        }
        guard let channel = buffer.int16ChannelData?[0] else { return nil }
        let frames = Int(buffer.frameLength)
        return Data(bytes: channel, count: frames * MemoryLayout<Int16>.size)
    }
}
