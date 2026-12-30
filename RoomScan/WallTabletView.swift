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
    @Environment(ItemFocusBoard.self) private var itemFocus
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
    @State private var overlay: KioskOverlayKind?
    @State private var enlargedCamera: RoomCameraLink?
    @State private var showConfig = false
    @State private var cameraFeed = WallTabletCameraFeed()
    @State private var weather: WeatherSample?
    @State private var pulsePosition: Vec3?
    @State private var pulseToken = 0
    @State private var itemCamera: CameraViewpoint?
    @State private var calendarEvents: [CalendarEventSample] = []
    @State private var zoomMemory = KioskEventZoomMemory.empty
    @State private var cameraLinks: [RoomCameraLink] = []
    @State private var triggerMaps: [KioskTriggerMapping] = []
    @AppStorage(KioskPreference.idleIntervalKey) private var idleInterval = KioskIdle.defaultInterval
    @AppStorage(DaylightPreference.enabledKey) private var daylightEnabled = true
    @AppStorage(KioskPhase2Preference.hudClockKey) private var hudClock = true
    @AppStorage(KioskPhase2Preference.hudWeatherKey) private var hudWeather = true
    @AppStorage(KioskPhase2Preference.hudCalendarKey) private var hudCalendar = true
    @AppStorage(KioskPhase2Preference.weatherEntityKey) private var weatherEntity = ""
    @AppStorage(KioskPhase2Preference.calendarEntityKey) private var calendarEntity = ""
    @AppStorage(KioskPhase2Preference.weatherSkyKey) private var weatherSkyOn = true
    @AppStorage(KioskPhase2Preference.eventZoomKey) private var eventZoomOn = true
    @AppStorage(KioskPhase2Preference.eventTimeoutKey) private var eventTimeout = KioskEventZoom.defaultTimeout
    @AppStorage(KioskPhase2Preference.eventCooldownKey) private var eventCooldown = KioskEventZoom.defaultCooldown
    @AppStorage(YardPreference.demoDetectionsKey) private var demoDetections = false
    @State private var detectionMemory = YardDetectionMemory.empty
    @State private var yardMarkers: [YardDetectionMarker] = []
    @State private var snowMemory = YardPreference.loadSnowMemory()
    @State private var confirmAllOff = false
    @State private var bookmarkName = ""
    @State private var showBookmarkNamer = false
    @State private var pendingBookmark: CameraViewpoint?
    @State private var shortcutName = ""
    @State private var shortcutEntity = ""
    @State private var showShortcutEditor = false

    private var home: Home? { store.home(id: homeID) }

    private var pinRefreshID: String {
        let pinPart = (home?.pins ?? []).map { pin in
            "\(pin.id.uuidString)|\(pin.entityId ?? "")"
        }.joined(separator: ",")
        let cameraPart = (home?.placedYardCameras ?? []).flatMap(\.watchedEntityIDs).joined(separator: ",")
        return pinPart + "|" + cameraPart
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
                .onChange(of: timeline.date) { _, now in
                    tickEventZoom(now: now)
                    tickYard(now: now)
                }
        }
        .background(Theme.charcoal.ignoresSafeArea())
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .task(id: pinRefreshID) {
            reloadLinks()
            pinBoard.watchExtra(watchIDs)
            await pinBoard.refresh(pins: home?.pins ?? [])
            await refreshAmbient()
        }
        .task(id: cameraTaskID) {
            cameraFeed.start(
                entityIds: cameraLinks.map(\.entityId),
                client: assistant.makeClient(),
                interval: 2.5,
                paused: idle.renderingPaused || (overlay != nil && overlay != .cameras)
            )
        }
        .task(id: assistant.generation) {
            pinBoard.watchExtra(watchIDs)
            while !Task.isCancelled {
                await refreshAmbient()
                do {
                    try await Task.sleep(nanoseconds: 60_000_000_000)
                } catch {
                    break
                }
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            reloadLinks()
            Task { await armWakeWord() }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            assist.stopWakeWord()
            cameraFeed.stop()
            pinBoard.watchExtra([])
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
        .alert("Name this view", isPresented: $showBookmarkNamer) {
            TextField("Kitchen", text: $bookmarkName)
            Button("Save") { saveBookmark() }
            Button("Cancel", role: .cancel) { pendingBookmark = nil }
        }
        .alert("Add scene or script", isPresented: $showShortcutEditor) {
            TextField("Movie", text: $shortcutName)
            TextField("scene.movie", text: $shortcutEntity)
            Button("Save") { saveShortcut() }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: pinBoard.snapshots) { _, _ in
            tickEventZoom(now: Date())
        }
        .sheet(isPresented: $showConfig) {
            if let home {
                WallTabletConfigSheet(home: home)
                    .onDisappear { reloadLinks() }
            }
        }
    }

    private var watchIDs: [String] {
        var ids = KioskEventZoom.watchedIDs(triggerMaps)
        if case .valid(let id) = EntityIDRules.check(weatherEntity) {
            ids.append(id)
        }
        return YardDetectionFeed.watchIDs(cameras: home?.placedYardCameras ?? [], extra: ids)
    }

    private var cameraTaskID: String {
        "\(cameraLinks.map(\.entityId).joined(separator: ","))|\(idle.renderingPaused)|\(assistant.generation)|\(overlay?.rawValue ?? "")"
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
            let look = kioskSeasonLook(now: now, paused: idle.renderingPaused)
            let tint = YardSeasonPaint.tint(
                DaylightScene.tint(
                    enabled: daylightEnabled,
                    previewHour: nil,
                    sun: pinBoard.sun,
                    now: now
                ),
                look: look
            )
            let phase = tint?.phase ?? DaylightMath.tint(at: now).phase
            let sky = WeatherSky.look(
                condition: weather?.condition,
                daylight: phase,
                connected: assistant.isConfigured,
                renderingPaused: idle.renderingPaused,
                enabled: weatherSkyOn
            )
            ZStack {
                WallTabletSceneView(
                    layers: layers,
                    poses: poses,
                    pins: home.pins,
                    looksByEntity: pinBoard.looksByEntity(for: home.pins),
                    focusedRoomID: focusedRoomID,
                    camera: itemCamera ?? camera(for: home, poses: poses),
                    cameraToken: cameraToken,
                    renderingPaused: idle.renderingPaused,
                    daylight: tint,
                    sky: sky,
                    onSelectRoom: { selectRoom($0) },
                    onTogglePin: { togglePin($0, in: home) },
                    onProjectPills: { pillPoints = $0 },
                    highlightedPinIDs: assist.highlight.pinIDs,
                    highlightedRoomIDs: assist.highlight.roomIDs,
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
                    pulsePosition: pulsePosition,
                    pulseToken: pulseToken,
                    reduceMotion: reduceMotion
                )
                .ignoresSafeArea()

                VStack {
                    ItemSearchBar(home: home, onCharcoal: true) { hit in
                        applyItemFocus(hit, in: home, poses: poses)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 56)
                    Spacer()
                }

                pillLayer(pills, focused: focusedRoomID != nil)

                chrome(home, now: now)

                LivingSuggestionStack(
                    cards: SuggestionEngine.suggestions(
                        pins: home.pins,
                        rooms: home.rooms,
                        snapshots: pinBoard.snapshots,
                        settings: SuggestionPreference.load()
                    ),
                    onAction: { runSuggestion($0, in: home) },
                    onHoldAction: { runSuggestion($0, in: home) }
                )
                .padding(.leading, 16)
                .padding(.top, 120)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                if confirmAllOff {
                    Color.black.opacity(0.35).ignoresSafeArea()
                    AllOffConfirmPanel(
                        onCancel: { confirmAllOff = false },
                        onConfirm: {
                            confirmAllOff = false
                            Task { await turnAllLightsOff(in: home) }
                        }
                    )
                }

                if let focusedRoomID, let room = home.room(id: focusedRoomID) {
                    roomPanel(room, in: home)
                }

                overlayLayer(home)

                if let enlargedCamera {
                    WallTabletCameraFullScreen(
                        title: enlargedCamera.name,
                        image: cameraFeed.image(for: enlargedCamera.entityId),
                        onClose: { self.enlargedCamera = nil }
                    )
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
                            .font(.caption.weight(.semibold).monospacedDigit())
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

    private func chrome(_ home: Home, now: Date) -> some View {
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
                Button {
                    showConfig = true
                    wake()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.chalk.opacity(0.7))
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel("Wall tablet links")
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
                VStack(alignment: .trailing, spacing: 8) {
                    connectionChip
                    hud(now: now)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            Spacer()
            HStack(alignment: .bottom) {
                AssistControl(
                    session: assist,
                    pins: home.pins,
                    home: home,
                    onLocate: { hit in
                        applyItemFocus(hit, in: home, poses: WallTabletLayout.poses(for: home))
                    },
                    refresh: { await pinBoard.refresh(pins: home.pins) }
                )
                if focusedRoomID != nil {
                    Button("Whole house") {
                        selectRoom(nil)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.chalk)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 8) {
                    LivingHomeBar(
                        bookmarks: home.placedCameraBookmarks,
                        shortcuts: home.placedSceneShortcuts,
                        canSaveBookmark: true,
                        onBookmark: { bookmark in
                            wake()
                            itemCamera = bookmark.viewpoint
                            cameraToken += 1
                        },
                        onSaveBookmark: {
                            wake()
                            pendingBookmark = itemCamera ?? camera(for: home, poses: WallTabletLayout.poses(for: home))
                            bookmarkName = ""
                            showBookmarkNamer = true
                        },
                        onShortcut: { shortcut in
                            wake()
                            Task { await pinBoard.callService(domain: shortcut.domain, service: "turn_on", entityIds: [shortcut.entityId]) }
                        },
                        onAllOff: {
                            wake()
                            confirmAllOff = true
                        }
                    )
                    Button("Add scene or script") {
                        wake()
                        showShortcutEditor = true
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.mist)
                    WallTabletOverlayBar(showsCameras: assistant.isConfigured || !cameraLinks.isEmpty) { kind in
                        wake()
                        overlay = kind
                        zoomMemory = KioskEventZoom.cancelReturn(zoomMemory)
                    }
                }
            }
            .padding(16)
        }
    }

    @ViewBuilder
    private func hud(now: Date) -> some View {
        let connected = assistant.isConfigured
        let weatherText = (connected && hudWeather) ? KioskHUD.weatherLine(weather) : nil
        let eventText = (connected && hudCalendar)
            ? KioskHUD.eventLine(KioskHUD.nextEvent(calendarEvents, now: now), now: now)
            : nil
        if hudClock || weatherText != nil || eventText != nil {
            WallTabletHUD(
                now: now,
                showClock: hudClock,
                weatherText: weatherText,
                eventText: eventText
            )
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
        let camera = CameraLink.camera(for: room.id, in: cameraLinks)
        VStack {
            Spacer()
            HStack {
                Spacer()
                WallTabletRoomPanel(
                    roomName: room.name,
                    items: items,
                    cameraTitle: camera?.name,
                    cameraEntityId: camera?.entityId,
                    cameraImage: camera.flatMap { cameraFeed.image(for: $0.entityId) },
                    cameraConnected: assistant.isConfigured,
                    cameraFailed: camera.map { cameraFeed.failed.contains($0.entityId) } ?? false,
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
                    onWholeHouse: { selectRoom(nil) },
                    onEnlargeCamera: {
                        if let camera { enlargedCamera = camera }
                    }
                )
                .padding(16)
            }
        }
        .transition(.opacity.combined(with: .move(edge: .trailing)))
    }

    @ViewBuilder
    private func overlayLayer(_ home: Home) -> some View {
        switch overlay {
        case .cameras:
            WallTabletCamerasOverlay(
                links: cameraLinks,
                rooms: home.rooms,
                images: cameraFeed.images,
                connected: assistant.isConfigured,
                failed: cameraFeed.failed,
                onSelect: { enlargedCamera = $0 },
                onClose: { overlay = nil }
            )
        case .lights:
            WallTabletLightsOverlay(
                items: lightItems(in: home),
                onToggle: { id in
                    if let pin = home.pins.first(where: { $0.id == id }) {
                        Task { await pinBoard.toggle(pin) }
                    }
                },
                onClose: { overlay = nil }
            )
        case .climate:
            WallTabletClimateOverlay(
                items: climateItems(in: home),
                onClose: { overlay = nil }
            )
        case nil:
            EmptyView()
        }
    }

    private func lightItems(in home: Home) -> [RoomPanelItem] {
        home.pins.compactMap { pin in
            let item = RoomPanelModel.item(pin: pin, snapshot: pinBoard.snapshot(for: pin))
            if item.kind == .light || item.domain == "light" { return item }
            return nil
        }
    }

    private func climateItems(in home: Home) -> [RoomPanelItem] {
        home.pins.compactMap { pin in
            let snapshot = pinBoard.snapshot(for: pin)
            let item = RoomPanelModel.item(pin: pin, snapshot: snapshot)
            if item.kind == .climate || item.domain == "climate" { return item }
            if let snapshot {
                let unit = (snapshot.unit ?? "").lowercased()
                if unit.contains("°") || unit == "c" || unit == "f" { return item }
                let haystack = "\(pin.name) \(pin.entityId ?? "") \(snapshot.friendlyName ?? "")".lowercased()
                if haystack.contains("temp") { return item }
            }
            if pin.kind == .sensor, (pin.entityId ?? "").localizedCaseInsensitiveContains("temp") { return item }
            return nil
        }
    }

    private func selectRoom(_ id: UUID?) {
        let wasDimmed = idle.dimmed
        wake()
        zoomMemory = KioskEventZoom.cancelReturn(zoomMemory)
        if wasDimmed { return }
        if let id, focusedRoomID == id {
            focusedRoomID = nil
        } else {
            focusedRoomID = id
        }
        itemCamera = nil
        cameraToken += 1
    }

    private func applyItemFocus(_ hit: ItemSearchHit, in home: Home, poses: [WallTabletRoomPose]) {
        wake()
        if let roomID = hit.roomID {
            focusedRoomID = roomID
        }
        guard let point = ItemFocusMath.displayPosition(of: hit, poses: poses) else { return }
        itemCamera = CameraViewpoint.framed(on: point)
        cameraToken += 1
        pulsePosition = point
        pulseToken += 1
        if home.pins.contains(where: { $0.id == hit.id }) {
            assist.highlight.pinIDs.insert(hit.id)
        }
        if let roomID = hit.roomID {
            assist.highlight.roomIDs.insert(roomID)
        }
    }

    private func saveBookmark() {
        guard let home, let viewpoint = pendingBookmark else { return }
        let name = bookmarkName.trimmingCharacters(in: .whitespacesAndNewlines)
        try? store.updateOptimistically(homeId: home.id) {
            $0.upsertBookmark(CameraBookmark(name: name.isEmpty ? "View" : name, viewpoint: viewpoint))
        }
        pendingBookmark = nil
    }

    private func saveShortcut() {
        guard let home else { return }
        let name = shortcutName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard case .valid(let id) = EntityIDRules.check(shortcutEntity) else { return }
        try? store.updateOptimistically(homeId: home.id) {
            $0.upsertShortcut(SceneShortcut(name: name.isEmpty ? id : name, entityId: id))
        }
        shortcutName = ""
        shortcutEntity = ""
    }

    private func turnAllLightsOff(in home: Home) async {
        let ids = home.pins.compactMap(\.entityId).filter { $0.hasPrefix("light.") }
        await pinBoard.turnOffLights(entityIds: ids)
    }

    private func runSuggestion(_ card: HomeSuggestion, in home: Home) {
        wake()
        Task {
            await pinBoard.callService(domain: card.serviceDomain, service: card.service, entityIds: [card.entityId])
        }
        if let pinID = card.pinID, let pin = home.pins.first(where: { $0.id == pinID }) {
            let poses = WallTabletLayout.poses(for: home)
            let point = WallTabletLayout.displayPosition(of: pin, poses: poses)
            itemCamera = CameraViewpoint.framed(on: point)
            cameraToken += 1
            pulsePosition = point
            pulseToken += 1
        }
    }

    private func togglePin(_ id: UUID, in home: Home) {
        wake()
        zoomMemory = KioskEventZoom.cancelReturn(zoomMemory)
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
        assist.home = home
        assist.onLocate = { hit in
            guard let home else { return }
            applyItemFocus(hit, in: home, poses: WallTabletLayout.poses(for: home))
        }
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

    private func reloadLinks() {
        guard let home else { return }
        cameraLinks = CameraLink.cameras(
            in: home,
            extra: KioskPhase2Preference.loadCameras(homeID: home.id)
        )
        for camera in home.placedYardCameras {
            guard let entityId = camera.cameraEntityId else { continue }
            if cameraLinks.contains(where: { $0.entityId == entityId }) { continue }
            let roomId = home.rooms.first?.id ?? camera.id
            cameraLinks.append(RoomCameraLink(roomId: roomId, entityId: entityId, name: camera.name))
        }
        triggerMaps = KioskPhase2Preference.loadTriggers(homeID: home.id)
        pinBoard.watchExtra(watchIDs)
    }

    private func tickEventZoom(now: Date) {
        let enabled = eventZoomOn && assistant.isConfigured
        let (next, action) = KioskEventZoom.observe(
            memory: zoomMemory,
            snapshots: pinBoard.snapshots,
            mappings: triggerMaps,
            cameras: cameraLinks,
            now: now,
            timeout: eventTimeout,
            cooldown: eventCooldown,
            enabled: enabled
        )
        zoomMemory = next
        switch action {
        case .none:
            break
        case .focus(let roomId, _):
            lastInteraction = now
            idle = .awake
            overlay = nil
            focusedRoomID = roomId
            cameraToken += 1
        case .returnToHouse:
            focusedRoomID = nil
            cameraToken += 1
        }
    }

    private func kioskSeasonLook(now: Date, paused: Bool) -> YardSeasonLook {
        var memory = snowMemory
        return YardSeasonPaint.look(
            now: now,
            weather: weather,
            connected: assistant.isConfigured,
            paused: paused,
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
            paused: idle.renderingPaused,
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
        if !idle.renderingPaused,
           eventZoomOn,
           YardDetection.zoomRoom(cameras: cameras, snapshots: snapshots, memory: detectionMemory, now: now) != nil {
            lastInteraction = now
            idle = .awake
        }
        let observed = YardDetection.observe(
            memory: detectionMemory,
            cameras: cameras,
            snapshots: snapshots,
            now: now,
            paused: idle.renderingPaused
        )
        detectionMemory = observed.0
        yardMarkers = idle.renderingPaused ? yardMarkers : observed.1
    }

    private func openYardMarker(_ marker: YardDetectionMarker, in home: Home) {
        wake()
        guard let camera = home.placedYardCameras.first(where: { $0.id == marker.cameraId }),
              let entityId = camera.cameraEntityId else { return }
        enlargedCamera = RoomCameraLink(
            roomId: home.rooms.first?.id ?? camera.id,
            entityId: entityId,
            name: camera.name
        )
    }

    private func refreshAmbient() async {
        guard assistant.isConfigured, let client = assistant.makeClient() else {
            weather = nil
            calendarEvents = []
            return
        }
        if hudWeather, case .valid(let id) = EntityIDRules.check(weatherEntity) {
            weather = try? await client.weather(entityId: id)
        } else {
            weather = nil
        }
        if hudCalendar, case .valid(let id) = EntityIDRules.check(calendarEntity) {
            let window = KioskHUD.calendarWindow(now: Date())
            calendarEvents = (try? await client.calendarEvents(entityId: id, start: window.start, end: window.end)) ?? []
        } else {
            calendarEvents = []
        }
    }
}
