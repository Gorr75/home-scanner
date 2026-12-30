import AVFoundation
import Foundation
import RoomScanCore

enum AssistPhase: Equatable {
    case idle
    case needsConnection
    case listening
    case processing
    case reply
    case failed
}

/// Push-to-talk and wall-tablet wake word. Locate questions are answered on the device.
/// Other Assist questions still need Home Assistant, and a standalone launch sends nothing for those.
@MainActor
final class AssistSession: ObservableObject {
    @Published var phase: AssistPhase = .idle
    @Published var transcript = ""
    @Published var reply = ""
    @Published var highlight = AssistHighlight()
    @Published var holding = false

    let speech = AssistSpeech()
    /// Current home, used for local "where is" answers. Set by the view that owns the control.
    var home: Home?
    var onLocate: ((ItemSearchHit) -> Void)?
    private var conversationId: String?
    private var wakeArmed = false
    private var commandFromWake = false
    private let speaker = AVSpeechSynthesizer()

    var statusLine: String {
        switch phase {
        case .idle:
            return "Hold to talk to Assist, or ask where something is"
        case .needsConnection:
            return "Assist needs a Home Assistant connection."
        case .listening:
            return transcript.isEmpty ? "Listening…" : transcript
        case .processing:
            return transcript.isEmpty ? "Asking Assist…" : transcript
        case .reply, .failed:
            return reply
        }
    }

    func beginPushToTalk(configured: Bool, speechPath: AssistSpeechPath) async {
        holding = true
        stopWakeWord()
        // Locate questions stay on the device, so listening does not require Home Assistant.
        let onDevice = speechPath == .onDevice || !configured
        let allowed = await speech.requestPermissions(needsSpeech: onDevice || AssistPreference.wakeWordEnabled)
        guard holding else { return }
        guard allowed else {
            phase = .failed
            reply = speech.message ?? "Assist could not use the microphone."
            return
        }
        do {
            try speech.startListening(onDeviceRecognition: onDevice, capturePCM: !onDevice)
            guard holding else {
                _ = speech.stopListening()
                phase = .idle
                return
            }
            phase = .listening
            transcript = ""
            reply = ""
        } catch {
            phase = .failed
            reply = error.localizedDescription
        }
    }

    func endPushToTalk(
        configured: Bool,
        speechPath: AssistSpeechPath,
        client: HomeAssistantClient?,
        endpoint: HomeAssistantEndpoint?,
        pins: [DevicePin],
        refresh: @escaping () async -> Void
    ) async {
        holding = false
        guard phase == .listening else {
            _ = speech.stopListening()
            return
        }
        let captured = speech.stopListening()
        transcript = captured.text
        speech.transcript = captured.text
        phase = .processing
        await finishUtterance(
            text: captured.text,
            pcm: captured.pcm,
            speechPath: configured ? speechPath : .onDevice,
            client: configured ? client : nil,
            endpoint: configured ? endpoint : nil,
            pins: pins,
            refresh: refresh
        )
    }

    func startWakeWordIfNeeded(
        enabled: Bool,
        wallTabletOpen: Bool,
        configured: Bool,
        speechPath: AssistSpeechPath,
        client: HomeAssistantClient?,
        endpoint: HomeAssistantEndpoint?,
        pins: [DevicePin],
        refresh: @escaping () async -> Void
    ) async {
        guard enabled, wallTabletOpen else {
            stopWakeWord()
            return
        }
        guard !holding, phase != .listening, phase != .processing else { return }
        let allowed = await speech.requestPermissions(needsSpeech: true)
        guard allowed else { return }
        do {
            try speech.startWakeWord { [weak self] remainder in
                guard let self else { return }
                Task { await self.handleWakeWord(
                    remainder: remainder,
                    speechPath: speechPath,
                    client: client,
                    endpoint: endpoint,
                    pins: pins,
                    refresh: refresh
                ) }
            }
            wakeArmed = true
        } catch {
            reply = error.localizedDescription
        }
    }

    func stopWakeWord() {
        wakeArmed = false
        speech.stopWakeWord()
    }

    func clearHighlight() {
        highlight = AssistHighlight()
    }

    private func handleWakeWord(
        remainder: String,
        speechPath: AssistSpeechPath,
        client: HomeAssistantClient?,
        endpoint: HomeAssistantEndpoint?,
        pins: [DevicePin],
        refresh: @escaping () async -> Void
    ) async {
        guard wakeArmed, !commandFromWake else { return }
        commandFromWake = true
        speech.stopWakeWord()
        phase = .listening
        transcript = remainder
        if speechPath == .onDevice, !remainder.isEmpty {
            phase = .processing
            await finishUtterance(
                text: remainder,
                pcm: Data(),
                speechPath: .onDevice,
                client: client,
                endpoint: endpoint,
                pins: pins,
                refresh: refresh
            )
        } else {
            do {
                try speech.startListening(
                    onDeviceRecognition: speechPath == .onDevice,
                    capturePCM: speechPath == .homeAssistant
                )
                try await Task.sleep(nanoseconds: 4_000_000_000)
                let captured = speech.stopListening()
                transcript = captured.text.isEmpty ? remainder : captured.text
                phase = .processing
                await finishUtterance(
                    text: transcript,
                    pcm: captured.pcm,
                    speechPath: speechPath,
                    client: client,
                    endpoint: endpoint,
                    pins: pins,
                    refresh: refresh
                )
            } catch {
                phase = .failed
                reply = error.localizedDescription
            }
        }
        commandFromWake = false
        if wakeArmed {
            await startWakeWordIfNeeded(
                enabled: true,
                wallTabletOpen: true,
                configured: client != nil,
                speechPath: speechPath,
                client: client,
                endpoint: endpoint,
                pins: pins,
                refresh: refresh
            )
        }
    }

    private func finishUtterance(
        text: String,
        pcm: Data,
        speechPath: AssistSpeechPath,
        client: HomeAssistantClient?,
        endpoint: HomeAssistantEndpoint?,
        pins: [DevicePin],
        refresh: @escaping () async -> Void
    ) async {
        let spoken = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if speechPath == .onDevice, spoken.isEmpty {
            phase = .failed
            reply = "I did not catch that."
            highlight = AssistHighlight()
            return
        }
        if speechPath == .onDevice {
            transcript = spoken
            if answerLocally(spoken) { return }
        }
        guard let client, let endpoint else {
            phase = .needsConnection
            reply = "Assist needs a Home Assistant connection."
            highlight = AssistHighlight()
            return
        }
        do {
            let result: AssistConversationResult
            switch speechPath {
            case .onDevice:
                result = try await client.processConversation(
                    text: spoken,
                    language: AssistConversation.languageCode(localeIdentifier: Locale.current.identifier),
                    conversationId: conversationId
                )
            case .homeAssistant:
                guard !pcm.isEmpty else {
                    phase = .failed
                    reply = "I did not catch that."
                    highlight = AssistHighlight()
                    return
                }
                let pipeline = HomeAssistantAssistPipeline(endpoint: endpoint)
                result = try await pipeline.run(pcm: pcm)
                if !result.speech.isEmpty, transcript.isEmpty {
                    transcript = speech.transcript
                }
            }
            conversationId = result.conversationId ?? conversationId
            reply = result.speech.isEmpty ? "Assist answered." : result.speech
            highlight = AssistConversation.highlight(result: result, pins: pins)
            phase = .reply
            await refresh()
        } catch {
            phase = .failed
            reply = error.localizedDescription
            highlight = AssistHighlight()
        }
    }

    /// Answers "where is X" / "var är X" from the on-device index. Returns true when it handled the utterance.
    @discardableResult
    private func answerLocally(_ spoken: String) -> Bool {
        guard let home else { return false }
        guard let query = WhereIsParser.parse(spoken, localeIdentifier: Locale.current.identifier) else {
            return false
        }
        let result = ItemLocator.answer(query, in: home)
        reply = result.speech
        if let hit = result.hit {
            var pins: Set<UUID> = []
            var rooms: Set<UUID> = []
            if home.pins.contains(where: { $0.id == hit.id }) {
                pins.insert(hit.id)
            }
            if let roomID = hit.roomID {
                rooms.insert(roomID)
            }
            highlight = AssistHighlight(pinIDs: pins, roomIDs: rooms)
            onLocate?(hit)
        } else {
            highlight = AssistHighlight()
        }
        phase = .reply
        speak(result.speech, language: query.language)
        return true
    }

    private func speak(_ text: String, language: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: language == "sv" ? "sv-SE" : "en-US")
        speaker.speak(utterance)
    }
}
