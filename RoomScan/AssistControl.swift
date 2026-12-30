import Combine
import SwiftUI
import RoomScanCore

/// Hold, speak, release. Shows listening, the transcript, and the Assist reply.
struct AssistControl: View {
    @ObservedObject var session: AssistSession
    @Environment(HomeAssistantSettings.self) private var assistant
    @AppStorage(AssistPreference.speechPathKey) private var speechPathRaw = AssistSpeechPath.onDevice.rawValue

    var pins: [DevicePin]
    var home: Home
    var onLocate: (ItemSearchHit) -> Void = { _ in }
    var refresh: () async -> Void

    private var speechPath: AssistSpeechPath {
        AssistSpeechPath(rawValue: speechPathRaw) ?? .onDevice
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsPanel {
                panel
            }
            talkButton
        }
        .onReceive(session.speech.$transcript) { text in
            if session.phase == .listening, !text.isEmpty {
                session.transcript = text
            }
        }
    }

    private var showsPanel: Bool {
        session.phase != .idle || !session.reply.isEmpty || session.holding
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(phaseLabel)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.accentOnCharcoal)
            if !session.transcript.isEmpty {
                Text(session.transcript)
                    .font(.subheadline)
                    .foregroundStyle(Theme.chalk)
            }
            if !session.reply.isEmpty, session.phase != .listening {
                Text(session.reply)
                    .font(.footnote)
                    .foregroundStyle(Theme.mist)
            }
        }
        .padding(12)
        .frame(maxWidth: 280, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilitySummary)
    }

    private var talkButton: some View {
        Image(systemName: session.phase == .listening ? "mic.fill" : "mic")
            .font(.title3.weight(.semibold))
            .foregroundStyle(session.phase == .listening ? Theme.charcoal : Theme.chalk)
            .frame(width: 52, height: 52)
            .background(session.phase == .listening ? Theme.accentOnCharcoal : Color.white.opacity(0.12), in: Circle())
            .overlay {
                Circle().stroke(Theme.chalk.opacity(0.25), lineWidth: 1)
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !session.holding else { return }
                        Task {
                            session.home = home
                            session.onLocate = onLocate
                            await session.beginPushToTalk(
                                configured: assistant.isConfigured,
                                speechPath: speechPath
                            )
                        }
                    }
                    .onEnded { _ in
                        Task {
                            session.home = home
                            session.onLocate = onLocate
                            await session.endPushToTalk(
                                configured: assistant.isConfigured,
                                speechPath: speechPath,
                                client: assistant.makeClient(),
                                endpoint: assistant.endpoint,
                                pins: pins,
                                refresh: refresh
                            )
                        }
                    }
            )
            .accessibilityLabel("Hold to talk to Assist")
            .accessibilityHint("Hold, speak, then release. Ask where an item is to find it on this device.")
            .accessibilityAddTraits(.isButton)
    }

    private var phaseLabel: String {
        switch session.phase {
        case .idle: return "Assist"
        case .needsConnection: return "Assist needs a connection"
        case .listening: return "Listening"
        case .processing: return "Asking Assist"
        case .reply: return "Assist"
        case .failed: return "Assist"
        }
    }

    private var accessibilitySummary: String {
        [phaseLabel, session.transcript, session.reply]
            .filter { !$0.isEmpty }
            .joined(separator: ". ")
    }
}
