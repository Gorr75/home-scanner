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

/// Push-to-talk and wall-tablet wake word. Standalone launches never record or send.
@MainActor
final class AssistSession: ObservableObject {
    @Published var phase: AssistPhase = .idle
    @Published var transcript = ""
    @Published var reply = ""
    @Published var highlight = AssistHighlight()
    @Published var holding = false

    let speech = AssistSpeech()
    private var conversationId: String?
    private var wakeArmed = false
    private var commandFromWake = false

    var statusLine: String {
        switch phase {
        case .idle:
            return "Hold to talk to Assist"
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
        guard configured else {
            phase = .needsConnection
            reply = "Assist needs a Home Assistant connection."
            transcript = ""
            highlight = AssistHighlight()
            return
        }
        let onDevice = speechPath == .onDevice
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
        guard configured else {
            speech.stopWakeWord()
            _ = speech.stopListening()
            phase = .needsConnection
            reply = "Assist needs a Home Assistant connection."
            return
        }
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
            speechPath: speechPath,
            client: client,
            endpoint: endpoint,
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
        guard configured else { return }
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
                let spoken = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !spoken.isEmpty else {
                    phase = .failed
                    reply = "I did not catch that."
                    highlight = AssistHighlight()
                    return
                }
                transcript = spoken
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
}
