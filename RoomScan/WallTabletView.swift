import SwiftUI
import RoomScanCore
import UIKit

enum KioskPreference {
    static let idleIntervalKey = "se.jansson.homescan.kiosk.idleInterval"
}

struct WallTabletView: View {
    @Environment(HomeStore.self) private var store
    @Environment(PinBoard.self) private var pinBoard
    @Environment(HomeAssistantSettings.self) private var assistant
    @Environment(\.dismiss) private var dismiss
    @StateObject private var assist = AssistSession()
    @AppStorage(AssistPreference.wakeWordKey) private var wakeWordOn = false
    @AppStorage(AssistPreference.speechPathKey) private var speechPathRaw = AssistSpeechPath.onDevice.rawValue

    let homeID: UUID

    @State private var focusedRoomID: UUID?
    @State private var cameraToken = 0
    @State private var pillPoints: [UUID: CGPoint] = [:]
    @State private var lastInteraction = Date()
    @State private var idle = KioskIdleSnapshot.awake
    @State private var showWalk = false
    @AppStorage(KioskPreference.idleIntervalKey) private var idleInterval = KioskIdle.defaultInterval
    @AppStorage(DaylightPreference.enabledKey) private var daylightEnabled = true

    private var home: Home? { store.home(id: homeID) }

    private var pinRefreshID: String {
        guard let pins = home?.pins else { return "" }
        return pins.map { pin in
            "\(pin.id.uuidString)|\(pin.entityId ?? "")"
        }.joined(separator: ",")
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: idle.renderingPaused ? 3 : 1)) { timeline in
            let snapshot = KioskIdle.snapshot(
                now: timeline.date,
                lastInteraction: lastInteraction,
                idleInterval: idleInterval
            )
            content(now: timeline.date, idle: snapshot)
                .onChange(of: snapshot) { _, next in
                    idle = next
                }
                .onAppear {
                    idle = snapshot
                }
        }
        .background(Theme.charcoal.ignoresSafeArea())
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .task(id: pinRefreshID) {
            await pinBoard.refresh(pins: home?.pins ?? [])
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            Task { await armWakeWord() }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            assist.stopWakeWord()
        }
        .onChange(of: wakeWordOn) { _, _ in
            Task { await armWakeWord() }
        }
        .onChange(of: assist.phase) { _, phase in
            if phase == .reply || phase == .failed || phase == .needsConnection || phase == .idle {
                Task { await armWakeWord() }
            }
        }
        .fullScreenCover(isPresented: $showWalk) {
            WalkModeView(homeID: homeID, startRoomID: focusedRoomID)
        }
    }

    @ViewBuilder
    private func content(now: Date, idle: KioskIdleSnapshot) -> some View {
        if let home {
            let poses = WallTabletLayout.poses(for: home)
            let layers = PlanLayers.kiosk(home)
            let pills = RoomStatusSummary.pills(
                rooms: home.rooms.filter { room in poses.contains { $0.roomId == room.id } },
                pins: home.pins,
                snapshots: pinBoard.snapshots
            )
            let tint = DaylightScene.tint(
                enabled: daylightEnabled,
                previewHour: nil,
                sun: pinBoard.sun,
                now: now
            )
            ZStack {
                WallTabletSceneView(
                    layers: layers,
                    poses: poses,
                    pins: home.pins,
                    looksByEntity: pinBoard.looksByEntity(for: home.pins),
                    focusedRoomID: focusedRoomID,
                    camera: camera(for: home, poses: poses),
                    cameraToken: cameraToken,
                    renderingPaused: idle.renderingPaused,
                    daylight: tint,
                    onSelectRoom: { selectRoom($0) },
                    onTogglePin: { togglePin($0, in: home) },
                    onProjectPills: { pillPoints = $0 },
                    highlightedPinIDs: assist.highlight.pinIDs,
                    highlightedRoomIDs: assist.highlight.roomIDs
                )
                .ignoresSafeArea()

                pillLayer(pills, focused: focusedRoomID != nil)

                chrome(home)

                VStack {
                    Spacer()
                    HStack {
                        AssistControl(
                            session: assist,
                            pins: home.pins,
                            refresh: { await pinBoard.refresh(pins: home.pins) }
                        )
                        Spacer()
                    }
                    .padding(16)
                }

                if let focusedRoomID, let room = home.room(id: focusedRoomID) {
                    roomPanel(room, in: home)
                }

                if idle.dimmed {
                    Color.black.opacity(idle.overlayOpacity)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
            }
            .ignoresSafeArea()
            .offset(x: idle.shift.x, y: idle.shift.y)
            .contentShape(Rectangle())
            .simultaneousGesture(
                TapGesture().onEnded { wake() }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 2).onChanged { _ in wake() }
            )
        } else {
            ContentUnavailableView("Home missing", systemImage: "house", description: Text("It may have been deleted."))
        }
    }

    private func camera(for home: Home, poses: [WallTabletRoomPose]) -> CameraViewpoint {
        if let focusedRoomID, let pose = poses.first(where: { $0.roomId == focusedRoomID }) {
            return WallTabletLayout.focusViewpoint(for: pose)
        }
        return WallTabletLayout.wholeHouseViewpoint(for: home)
    }

    @ViewBuilder
    private func pillLayer(_ pills: [RoomStatusPill], focused: Bool) -> some View {
        if !focused {
            ForEach(pills) { pill in
                if let point = pillPoints[pill.roomId] {
                    Button {
                        selectRoom(pill.roomId)
                    } label: {
                        Text(pill.text)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.chalk)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .position(x: point.x, y: point.y - 18)
                    .accessibilityLabel("\(pill.roomName), \(pill.text)")
                }
            }
        }
    }

    private func chrome(_ home: Home) -> some View {
        VStack {
            HStack(alignment: .top) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.chalk.opacity(0.7))
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel("Leave wall tablet")
                Spacer()
                Button {
                    wake()
                    showWalk = true
                } label: {
                    Image(systemName: "figure.walk")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.chalk.opacity(0.85))
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel("Walk through")
                connectionChip
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            Spacer()
            if focusedRoomID != nil {
                HStack {
                    Button("Whole house") {
                        selectRoom(nil)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.chalk)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    Spacer()
                }
                .padding(16)
            }
        }
    }

    private var connectionChip: some View {
        let status = pinBoard.connectionStatus
        return HStack(spacing: 6) {
            Circle()
                .fill(chipColor(status))
                .frame(width: 7, height: 7)
            Text(status.label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Theme.mist)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
        .accessibilityLabel("Connection \(status.label)")
    }

    private func chipColor(_ status: KioskConnectionStatus) -> Color {
        switch status {
        case .live: return Color(red: 0.18, green: 0.55, blue: 0.32)
        case .mock: return Theme.accentOnCharcoal
        case .connecting, .polling: return Theme.mist
        case .reconnecting: return Theme.warn
        }
    }

    @ViewBuilder
    private func roomPanel(_ room: Room, in home: Home) -> some View {
        let items = RoomPanelModel.items(
            pins: home.pins(in: room.id),
            snapshots: pinBoard.snapshots
        )
        VStack {
            Spacer()
            HStack {
                Spacer()
                WallTabletRoomPanel(
                    roomName: room.name,
                    items: items,
                    onToggle: { id in
                        if let pin = home.pins.first(where: { $0.id == id }) {
                            Task { await pinBoard.toggle(pin) }
                        }
                    },
                    onBrightness: { id, level in
                        if let pin = home.pins.first(where: { $0.id == id }) {
                            Task { await pinBoard.setBrightness(level, pin: pin) }
                        }
                    },
                    onWholeHouse: { selectRoom(nil) }
                )
                .padding(16)
            }
        }
        .transition(.opacity.combined(with: .move(edge: .trailing)))
    }

    private func selectRoom(_ id: UUID?) {
        let wasDimmed = idle.dimmed
        wake()
        if wasDimmed { return }
        if let id, focusedRoomID == id {
            focusedRoomID = nil
        } else {
            focusedRoomID = id
        }
        cameraToken += 1
    }

    private func togglePin(_ id: UUID, in home: Home) {
        wake()
        guard let pin = home.pins.first(where: { $0.id == id }) else { return }
        guard pinBoard.snapshot(for: pin)?.isToggleable == true else { return }
        Task { await pinBoard.toggle(pin) }
    }

    private func wake() {
        lastInteraction = Date()
        idle = .awake
    }

    private func armWakeWord() async {
        let path = AssistSpeechPath(rawValue: speechPathRaw) ?? .onDevice
        await assist.startWakeWordIfNeeded(
            enabled: wakeWordOn,
            wallTabletOpen: true,
            configured: assistant.isConfigured,
            speechPath: path,
            client: assistant.makeClient(),
            endpoint: assistant.endpoint,
            pins: home?.pins ?? [],
            refresh: { await pinBoard.refresh(pins: home?.pins ?? []) }
        )
    }
}
