import Combine
import SwiftUI
import RoomScanCore

enum WalkPreference {
    static let eyeHeightKey = "se.jansson.homescan.walk.eyeHeight"
}

/// Full-screen first-person walk through the aligned house.
struct WalkModeView: View {
    @Environment(HomeStore.self) private var store
    @Environment(PinBoard.self) private var pinBoard
    @Environment(HomeAssistantSettings.self) private var assistant
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let homeID: UUID
    var startRoomID: UUID? = nil

    @State private var controls = WalkControls()
    @State private var pose: WalkPose?
    @State private var selectedPinID: UUID?
    @State private var recording = false
    @State private var replaying = false
    @State private var path: [WalkPathSample] = []
    @State private var replayStarted: Date?
    @State private var stick = CGSize.zero
    @AppStorage(WalkPreference.eyeHeightKey) private var eyeHeight = WalkCollision.defaultEyeHeight
    @AppStorage(DaylightPreference.enabledKey) private var daylightEnabled = true
    @AppStorage(YardPreference.demoDetectionsKey) private var demoDetections = false
    @AppStorage(KioskPhase2Preference.weatherEntityKey) private var weatherEntity = ""
    @State private var detectionMemory = YardDetectionMemory.empty
    @State private var yardMarkers: [YardDetectionMarker] = []
    @State private var snowMemory = YardPreference.loadSnowMemory()
    @State private var weather: WeatherSample?
    @State private var enlargedYardCamera: YardCameraPin?
    @State private var yardCameraFeed = WallTabletCameraFeed()

    private var home: Home? { store.home(id: homeID) }

    private var pinRefreshID: String {
        let pinPart = (home?.pins ?? []).map { pin in
            "\(pin.id.uuidString)|\(pin.entityId ?? "")"
        }.joined(separator: ",")
        let cameraPart = (home?.placedYardCameras ?? []).flatMap(\.watchedEntityIDs).joined(separator: ",")
        return pinPart + "|" + cameraPart
    }

    var body: some View {
        Group {
            if let home {
                content(home)
            } else {
                ContentUnavailableView("Home missing", systemImage: "house", description: Text("It may have been deleted."))
            }
        }
        .background(Theme.charcoal.ignoresSafeArea())
        .statusBarHidden(true)
        .task(id: pinRefreshID) {
            pinBoard.watchExtra(YardDetectionFeed.watchIDs(cameras: home?.placedYardCameras ?? []))
            await pinBoard.refresh(pins: home?.pins ?? [])
            await refreshYardWeather()
        }
        .task {
            while !Task.isCancelled {
                tickYard(now: Date())
                do {
                    try await Task.sleep(nanoseconds: 350_000_000)
                } catch {
                    break
                }
            }
        }
        .fullScreenCover(item: $enlargedYardCamera) { camera in
            WallTabletCameraFullScreen(
                title: camera.name,
                image: camera.cameraEntityId.flatMap { yardCameraFeed.image(for: $0) },
                onClose: { enlargedYardCamera = nil }
            )
        }
        .onAppear {
            controls.eyeHeight = WalkCollision.clampEyeHeight(eyeHeight)
        }
        .onChange(of: eyeHeight) { _, next in
            controls.eyeHeight = WalkCollision.clampEyeHeight(next)
        }
    }

    @ViewBuilder
    private func content(_ home: Home) -> some View {
        let world = WalkLayout.world(for: home)
        let layers = PlanLayers.kiosk(home)
        let start = pose ?? WalkLayout.startPose(in: home, roomID: startRoomID, eyeHeight: eyeHeight)
        TimelineView(.periodic(from: .now, by: 0.35)) { timeline in
            let look = walkSeasonLook(now: timeline.date)
            let tint = YardSeasonPaint.tint(
                DaylightScene.tint(
                    enabled: daylightEnabled,
                    previewHour: nil,
                    sun: pinBoard.sun,
                    now: timeline.date
                ),
                look: look
            )
            ZStack {
                WalkModeSceneView(
                    layers: layers,
                    world: world,
                    pins: home.pins,
                    looksByEntity: pinBoard.looksByEntity(for: home.pins),
                    start: start,
                    controls: controls,
                    daylight: tint,
                    onTogglePin: { togglePin($0, in: home) },
                    onPose: { pose = $0 },
                    exteriorHome: home,
                    exteriorMesh: store.exteriorMesh(in: home),
                    photogrammetryMesh: store.photogrammetryMesh(in: home),
                    photogrammetryTransform: store.photogrammetrySite(in: home)?.transform.similarity ?? .identity,
                    yardCameras: home.placedYardCameras,
                    yardMarkers: yardMarkers,
                    seasonLook: look,
                    onOpenYardMarker: { marker in
                        openYardMarker(marker, in: home)
                    },
                    reduceMotion: reduceMotion
                )
                .ignoresSafeArea()

                joystick
                chrome(home, world: world, start: start)

                if let pin = home.pins.first(where: { $0.id == selectedPinID }) {
                    VStack {
                        Spacer()
                        PinSelectionBar(
                            pin: pin,
                            snapshot: pinBoard.snapshot(for: pin),
                            onCharcoal: true,
                            onToggle: { Task { await pinBoard.toggle(pin) } },
                            onBrightness: { level in Task { await pinBoard.setBrightness(level, pin: pin) } },
                            onEdit: {}
                        )
                        .padding(.bottom, 12)
                    }
                }
            }
        }
        .onAppear {
            if pose == nil {
                pose = WalkLayout.startPose(in: home, roomID: startRoomID, eyeHeight: eyeHeight)
            }
        }
    }

    private var joystick: some View {
        VStack {
            Spacer()
            HStack {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.12))
                        .frame(width: 118, height: 118)
                    Circle()
                        .fill(Theme.chalk.opacity(0.85))
                        .frame(width: 48, height: 48)
                        .offset(stick)
                }
                .frame(width: 132, height: 132)
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let limit: CGFloat = 40
                            var dx = value.translation.width
                            var dy = value.translation.height
                            let length = (dx * dx + dy * dy).squareRoot()
                            if length > limit, length > 0 {
                                dx = dx / length * limit
                                dy = dy / length * limit
                            }
                            stick = CGSize(width: dx, height: dy)
                            controls.moveX = Double(dx / limit)
                            controls.moveY = Double(-dy / limit)
                        }
                        .onEnded { _ in
                            stick = .zero
                            controls.moveX = 0
                            controls.moveY = 0
                        }
                )
                .padding(.leading, 18)
                .padding(.bottom, 22)
                .accessibilityLabel("Move")
                Spacer()
            }
        }
        .allowsHitTesting(!replaying)
    }

    private func chrome(_ home: Home, world: WalkWorld, start: WalkPose) -> some View {
        VStack {
            HStack(alignment: .top) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.chalk.opacity(0.85))
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel("Leave walk through")
                Spacer()
                VStack(alignment: .trailing, spacing: 8) {
                    Text(roomCaption(home, world: world, start: start))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.chalk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                    if world.storeys.count > 1 {
                        floorSwitcher(world)
                    }
                    recordControls
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            Spacer()
        }
    }

    private func floorSwitcher(_ world: WalkWorld) -> some View {
        HStack(spacing: 6) {
            ForEach(world.storeys, id: \.self) { storey in
                Button(FloorGrouping.label(for: storey)) {
                    controls.floorRequest = storey
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle((pose?.storey ?? 0) == storey ? Theme.charcoal : Theme.chalk)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    (pose?.storey ?? 0) == storey ? Theme.chalk : Color.white.opacity(0.12),
                    in: Capsule()
                )
            }
        }
    }

    private var recordControls: some View {
        HStack(spacing: 6) {
            Button(recording ? "Stop" : "Record") {
                if recording {
                    recording = false
                    controls.recording = false
                    path = controls.path
                } else {
                    replaying = false
                    controls.replaying = false
                    recording = true
                    controls.recording = true
                    controls.recordStarted = nil
                    path = []
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.chalk)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .disabled(replaying)

            Button(replaying ? "Stop replay" : "Replay") {
                if replaying {
                    replaying = false
                    controls.replaying = false
                    replayStarted = nil
                } else if !path.isEmpty {
                    recording = false
                    controls.recording = false
                    replaying = true
                    controls.replaying = true
                    replayStarted = Date()
                    controls.path = path
                    controls.replayTime = 0
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.chalk)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .disabled(path.isEmpty && !replaying)
        }
        .onReceive(Timer.publish(every: 1.0 / 30.0, on: .main, in: .common).autoconnect()) { now in
            guard replaying, let replayStarted else { return }
            let elapsed = now.timeIntervalSince(replayStarted)
            controls.replayTime = elapsed
            if elapsed >= WalkPathMath.duration(of: path) {
                replaying = false
                controls.replaying = false
                self.replayStarted = nil
            }
        }
    }

    private func roomCaption(_ home: Home, world: WalkWorld, start: WalkPose) -> String {
        let current = pose ?? start
        if let room = WalkLayout.room(containing: current, in: world) {
            return room.name
        }
        return home.name
    }

    private func togglePin(_ id: UUID, in home: Home) {
        selectedPinID = id
        guard let pin = home.pins.first(where: { $0.id == id }) else { return }
        guard pinBoard.snapshot(for: pin)?.isToggleable == true else { return }
        Task { await pinBoard.toggle(pin) }
    }

    private func walkSeasonLook(now: Date) -> YardSeasonLook {
        var memory = snowMemory
        return YardSeasonPaint.look(
            now: now,
            weather: weather,
            connected: assistant.isConfigured,
            paused: false,
            memory: &memory
        )
    }

    private func tickYard(now: Date) {
        guard let home else { return }
        var memory = snowMemory
        _ = YardSeasonPaint.look(
            now: now,
            weather: weather,
            connected: assistant.isConfigured,
            paused: false,
            memory: &memory
        )
        snowMemory = memory
        YardPreference.saveSnowMemory(memory)
        let cameras = YardDetectionFeed.cameras(in: home, demo: demoDetections)
        let snapshots = YardDetectionFeed.snapshots(
            live: pinBoard.snapshots,
            cameras: cameras,
            demo: demoDetections,
            now: now
        )
        let observed = YardDetection.observe(
            memory: detectionMemory,
            cameras: cameras,
            snapshots: snapshots,
            now: now,
            paused: false
        )
        detectionMemory = observed.0
        yardMarkers = observed.1
    }

    private func openYardMarker(_ marker: YardDetectionMarker, in home: Home) {
        guard let camera = home.placedYardCameras.first(where: { $0.id == marker.cameraId }) else { return }
        enlargedYardCamera = camera
        if let entityId = camera.cameraEntityId {
            yardCameraFeed.start(
                entityIds: [entityId],
                client: assistant.makeClient(),
                interval: 2.5,
                paused: false
            )
        }
    }

    private func refreshYardWeather() async {
        guard assistant.isConfigured, let client = assistant.makeClient() else {
            weather = nil
            return
        }
        if case .valid(let id) = EntityIDRules.check(weatherEntity) {
            weather = try? await client.weather(entityId: id)
        } else {
            weather = nil
        }
    }
}
