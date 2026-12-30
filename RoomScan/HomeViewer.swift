import SwiftUI
import RoomScanCore

struct HomeViewer: View {
    @Environment(HomeStore.self) private var store
    @Environment(PinBoard.self) private var pinBoard
    @Environment(HomeAssistantSettings.self) private var assistant
    @Environment(UndoCenter.self) private var undo
    @Environment(ItemFocusBoard.self) private var itemFocus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    let homeID: UUID
    var showsPlan: Bool
    @StateObject private var assist = AssistSession()

    @State private var selectedPinID: UUID?
    @State private var placing = false
    @State private var placeKind: DeviceKind = .light
    @State private var editor: DevicePin?
    @State private var renderedUSDZ = false
    @State private var cameraToken = 0
    @State private var errorMessage: String?
    @State private var showHeat = false
    @State private var previewHour: Double?
    @State private var planEditor = PlanEditorSession()
    @State private var selectedFloor: Int?
    @State private var didPickFloor = false
    @State private var dollhouse = false
    @State private var placingFurniture = false
    @State private var catalogItemID: String?
    @State private var showCatalog = false
    @State private var selectedFurnitureID: UUID?
    @State private var captureToken = 0
    @State private var captureRoomID: UUID?
    @State private var markup = MarkupSession()
    @State private var editingNote: RoomAnnotation?
    @State private var editingNoteRoom: UUID?
    @State private var editingItem: InventoryRoute?
    @State private var showInventoryMarkers = false
    @AppStorage(DaylightPreference.enabledKey) private var daylightEnabled = true
    @AppStorage(YardPreference.demoDetectionsKey) private var demoDetections = false
    @AppStorage(KioskPhase2Preference.weatherEntityKey) private var weatherEntity = ""
    @State private var showExterior = true
    @AppStorage(PhotogrammetryPreference.layerVisibleKey) private var showPhotogrammetry = true
    @AppStorage(PhotogrammetryPreference.opacityKey) private var photogrammetryOpacity = 1.0
    @State private var placingYardCamera = false
    @State private var selectedYardCameraID: UUID?
    @State private var yardEditor: YardCameraPin?
    @State private var detectionMemory = YardDetectionMemory.empty
    @State private var yardMarkers: [YardDetectionMarker] = []
    @State private var snowMemory = YardPreference.loadSnowMemory()
    @State private var weather: WeatherSample?
    @State private var enlargedYardCamera: YardCameraPin?
    @State private var yardCameraFeed = WallTabletCameraFeed()
    @State private var focusViewpoint: CameraViewpoint?
    @State private var focusToken = 0
    @State private var pulsePosition: Vec3?
    @State private var livingCaptureToken = 0
    @State private var confirmAllOff = false
    @State private var bookmarkName = ""
    @State private var showBookmarkNamer = false
    @State private var pendingBookmark: CameraViewpoint?
    @State private var shortcutName = ""
    @State private var shortcutEntity = ""
    @State private var showShortcutEditor = false
    @State private var pulseToken = 0

    private var home: Home? { store.home(id: homeID) }

    private var pinRefreshID: String {
        let pinPart = (home?.pins ?? []).map { pin in
            "\(pin.id.uuidString)|\(pin.entityId ?? "")"
        }.joined(separator: ",")
        let cameraPart = (home?.placedYardCameras ?? []).flatMap(\.watchedEntityIDs).joined(separator: ",")
        return pinPart + "|" + cameraPart
    }

    private func deviceKindLabel(_ kind: DeviceKind) -> some View {
        Label(kind.label, systemImage: kind.symbolName).tag(kind)
    }

    var body: some View {
        CharcoalScreen {
            if let home {
                VStack(spacing: 0) {
                    ItemSearchBar(home: home, onCharcoal: true) { hit in
                        applyItemFocus(hit, in: home)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    if FloorGrouping.groups(in: home.rooms).count > 1 {
                        FloorTabBar(
                            groups: FloorGrouping.groups(in: home.rooms),
                            selection: activeGroup(home)?.level,
                            choosesUnassigned: activeGroup(home)?.level == nil,
                            onSelect: { picked in
                                selectedFloor = picked
                                didPickFloor = true
                                dollhouse = false
                            }
                        )
                    }
                    viewer(home)
                    furnitureAdjustBar(in: home)
                    if showsPins(home), let pin = home.pins.first(where: { $0.id == selectedPinID }) {
                        selectionBar(pin)
                    }
                }
            } else {
                ContentUnavailableView("Home missing", systemImage: "house", description: Text("It may have been deleted."))
            }
        }
        .navigationTitle(showsPlan ? "Floor plan" : "3D model")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let home {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if PlanLayers.showsDevicePins(home) {
                            Picker("Device type", selection: $placeKind) {
                                ForEach(DeviceKind.allCases, id: \.self) { kind in
                                    deviceKindLabel(kind)
                                }
                            }
                            Button(placing ? "Stop placing" : "Place a device") {
                                placing.toggle()
                                if placing {
                                    placingFurniture = false
                                    placingYardCamera = false
                                    markup.tool = .off
                                }
                            }
                        }
                        if home.exterior != nil {
                            Button(placingYardCamera ? "Stop placing a camera" : "Place a camera") {
                                placingYardCamera.toggle()
                                if placingYardCamera {
                                    placing = false
                                    placingFurniture = false
                                    markup.tool = .off
                                }
                            }
                        }
                        Button(markup.tool == .measure ? "Stop measuring" : "Measure") {
                            markup.toggleMeasure()
                            if markup.tool == .measure {
                                placing = false
                                placingFurniture = false
                            }
                        }
                        Button(markup.tool == .annotate ? "Stop adding notes" : "Add a note") {
                            markup.toggleAnnotate()
                            if markup.tool == .annotate {
                                placing = false
                                placingFurniture = false
                            }
                        }
                        Button(showInventoryMarkers ? "Hide inventory pins" : "Show inventory pins") {
                            showInventoryMarkers.toggle()
                        }
                        Button(placingFurniture ? "Stop placing furniture" : "Add furniture") {
                            if placingFurniture {
                                placingFurniture = false
                            } else {
                                markup.tool = .off
                                showCatalog = true
                            }
                        }
                        if !showsPlan {
                            Button(dollhouse ? "Show this floor" : "Dollhouse") {
                                dollhouse.toggle()
                            }
                        }
                        if home.exterior != nil {
                            Button(showExterior ? "Hide exterior" : "Show exterior") {
                                showExterior.toggle()
                            }
                        }
                        if store.photogrammetrySite(in: home) != nil {
                            Button(showPhotogrammetry ? "Hide photogrammetry" : "Show photogrammetry") {
                                showPhotogrammetry.toggle()
                            }
                        }
                        if !home.rooms.isEmpty {
                            Button("New floor from the one below") { addCopiedFloor() }
                            Button("New floor as one room") { addFootprintFloor() }
                        }
                        if showsPlan, PlanLayers.showsDevicePins(home) {
                            Button(showHeat ? "Hide sensor heatmap" : "Show sensor heatmap") {
                                showHeat.toggle()
                            }
                        }
                        Button("Reset camera") { cameraToken += 1 }
                            .disabled(showsPlan)
                    } label: {
                        Image(systemName: placing || placingFurniture ? "plus.circle.fill" : "plus")
                    }
                    .accessibilityLabel("Place or add a floor")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let home {
                VStack(spacing: 0) {
                    MarkupBar(
                        tool: markup.tool,
                        hint: markup.hint,
                        canSave: markup.distanceLabel != nil,
                        onSave: { saveMeasurement(in: home) },
                        onClear: { markup.clearDraft() }
                    )
                    if showsPlan {
                        PlanEditorBar(
                            canUndo: planEditor.canUndo,
                            canRedo: planEditor.canRedo,
                            canSplit: planEditor.canSplit(home),
                            canCopy: planEditor.canCopy,
                            onUndo: undoPlan,
                            onRedo: redoPlan,
                            onSplit: splitRoom,
                            onCopy: copyOpening
                        )
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        overlapChoices(home)
                        Text(caption(home))
                            .font(.footnote)
                            .foregroundStyle(Theme.mist)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Theme.charcoal)
                }
            }
        }
        .task(id: pinRefreshID) {
            pinBoard.watchExtra(YardDetectionFeed.watchIDs(cameras: home?.placedYardCameras ?? []))
            await pinBoard.refresh(pins: home?.pins ?? [])
            await refreshYardWeather()
        }
        .onAppear { consumePendingFocus() }
        .onChange(of: itemFocus.pulseToken) { _, _ in
            consumePendingFocus()
        }
        .task(id: yardTick) {
            while !Task.isCancelled {
                tickYard(now: Date())
                do {
                    try await Task.sleep(nanoseconds: UInt64(max(0.25, yardTick) * 1_000_000_000))
                } catch {
                    break
                }
            }
        }
        .sheet(item: $yardEditor) { camera in
            YardCameraEditorSheet(
                camera: camera,
                onSave: { saveYardCamera($0) },
                onDelete: { deleteYardCamera(camera.id) }
            )
        }
        .fullScreenCover(item: $enlargedYardCamera) { camera in
            WallTabletCameraFullScreen(
                title: camera.name,
                image: camera.cameraEntityId.flatMap { yardCameraFeed.image(for: $0) },
                onClose: { enlargedYardCamera = nil }
            )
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
        .sheet(item: $editor) { pin in
            PinEditorSheet(
                pin: pin,
                snapshot: pinBoard.snapshot(for: pin),
                onToggle: { Task { await pinBoard.toggle(pin) } },
                onSave: { save($0) },
                onDelete: { deletePin(pin.id) }
            )
        }
        .alert("Couldn't update the home", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .sheet(item: $editingNote) { note in
            AnnotationEditorSheet(
                homeID: homeID,
                roomName: home?.room(id: editingNoteRoom ?? note.id)?.name ?? "Room",
                note: note,
                onSave: { saved in
                    guard let room = editingNoteRoom else { return }
                    mutate { $0.upsertAnnotation(saved, in: room) }
                },
                onDelete: { deleted in
                    guard let room = editingNoteRoom else { return }
                    for relative in [deleted.photo, deleted.audio].compactMap({ $0 }) {
                        store.removeMedia(homeId: homeID, relative: relative)
                    }
                    mutate { $0.deleteAnnotation(id: deleted.id, in: room) }
                    if markup.selectedID == deleted.id { markup.selectedID = nil }
                }
            )
        }
        .sheet(item: $editingItem) { route in
            InventoryEditorSheet(
                homeID: homeID,
                roomID: route.roomID,
                item: route.item,
                onSave: { item in
                    mutate {
                        $0.upsertInventory(item, in: route.roomID)
                        $0.upsertItemPin(for: item, in: route.roomID)
                    }
                },
                onDelete: { item in
                    mutate {
                        $0.deleteInventory(id: item.id, in: route.roomID)
                        $0.deleteItemPin(id: item.id)
                    }
                    undo.offer(message: "\(item.name.isEmpty ? "Item" : item.name) deleted") {
                        mutate {
                            $0.upsertInventory(item, in: route.roomID)
                            $0.upsertItemPin(for: item, in: route.roomID)
                        }
                    } commit: {
                        for relative in item.photos + [item.receipt].compactMap({ $0 }) {
                            store.removeMedia(homeId: homeID, relative: relative)
                        }
                    }
                }
            )
        }
        .sheet(isPresented: $showCatalog) {
            FurnitureCatalogSheet(suggestedID: nil) { item in
                catalogItemID = item.id
                placingFurniture = true
                placing = false
            }
        }
        .charcoalChrome()
    }

    @ViewBuilder
    private func viewer(_ home: Home) -> some View {
        if showsPlan {
            FloorPlanCanvas(
                layers: layers(home),
                pins: home.pins,
                showPins: showsPins(home),
                selectedPinID: selectedPinID,
                placing: placing && showsPins(home),
                pinCaptions: pinBoard.captions(for: home.pins),
                pinLooks: pinBoard.looksByPin(for: home.pins),
                heatSamples: showHeat ? heatSamples(for: home) : [],
                onCharcoal: true,
                ghostLayers: ghostLayers(home),
                selectedFurnitureID: selectedFurnitureID,
                placingFurniture: placingFurniture,
                onSelectPin: { id in
                    selectedPinID = id
                    if id != nil { selectedFurnitureID = nil }
                },
                onMovePin: { id, x, z in move(id, x: x, z: z) },
                onCreate: { x, z in create(in: home, x: x, z: z, y: placeKind.defaultHeight) },
                planEditing: !placing && !placingFurniture && !placingYardCamera && markup.tool == .off,
                selectedRoomID: planEditor.selectedRoomID,
                selectedOpeningID: planEditor.selectedOpeningID,
                onSelectRoom: { id in
                    planEditor.selectedRoomID = id
                    if id != nil { selectedFurnitureID = nil }
                },
                onSelectOpening: { planEditor.selectedOpeningID = $0 },
                onCommitPlan: { commitPlan(roomID: $0, plan: $1) },
                onSelectFurniture: { id in
                    selectedFurnitureID = id
                    if id != nil {
                        selectedPinID = nil
                        planEditor.selectedRoomID = nil
                        planEditor.selectedOpeningID = nil
                    }
                },
                onMoveFurniture: { id, x, z in
                    mutate { $0.moveFurniture(id: id, x: x, z: z) }
                },
                onCreateFurniture: { x, z in
                    placeFurniture(x: x, y: 0, z: z, in: home)
                },
                markupPins: markup.pins(home: home, layers: layers(home), includeInventory: showInventoryMarkers),
                markupSegments: markup.segments(home: home, layers: layers(home)),
                draftStart: markup.draftStart,
                draftEnd: markup.draftEnd,
                selectedMarkupID: markup.selectedID,
                measureEnabled: markup.tool == .measure,
                annotateEnabled: markup.tool == .annotate,
                onMeasurePoint: { point in
                    markup.measureTap(point, layers: layers(home))
                },
                onAnnotatePoint: { point in
                    placeNote(at: point, in: home)
                },
                onSelectMarkup: { selectMarkup($0, in: home) },
                yardCameras: home.placedYardCameras,
                selectedYardCameraID: selectedYardCameraID,
                placingYardCamera: placingYardCamera,
                yardMarkers: yardMarkers,
                onSelectYardCamera: { id in
                    selectedYardCameraID = id
                    if let id, let camera = home.placedYardCameras.first(where: { $0.id == id }) {
                        yardEditor = camera
                    }
                },
                onCreateYardCamera: { x, z in placeYardCamera(x: x, z: z) },
                onAdjustYardCamera: { saveYardCamera($0) }
            )
        } else {
            TimelineView(.periodic(from: .now, by: yardTick)) { timeline in
                let look = yardLook(now: timeline.date, paused: false)
                let tint = YardSeasonPaint.tint(
                    DaylightScene.tint(
                        enabled: daylightEnabled,
                        previewHour: previewHour,
                        sun: pinBoard.sun,
                        now: timeline.date
                    ),
                    look: look
                )
                RoomModelView(
                    layers: layers(home),
                    usdzURL: shellURL(home),
                    pins: home.pins,
                    showPins: showsPins(home),
                    looksByEntity: pinBoard.looksByEntity(for: home.pins),
                    captionByPin: pinBoard.captions(for: home.pins),
                    selectedPinID: selectedPinID,
                    placementEnabled: placing && showsPins(home),
                    cameraToken: cameraToken,
                    onSelectPin: { selectedPinID = $0 },
                    onTogglePin: { togglePin($0, in: home) },
                    onPlace: { point in
                        let height = point.y < 0.25 ? placeKind.defaultHeight : point.y
                        create(in: home, x: point.x, z: point.z, y: height)
                    },
                    onRenderedUSDZ: { renderedUSDZ = $0 },
                    surfacePaints: TexturePaints.forHome(home, store: store),
                    daylight: tint,
                    dollhouse: dollhouse,
                    selectedFurnitureID: selectedFurnitureID,
                    placingFurniture: placingFurniture,
                    onSelectFurniture: { id in
                        selectedFurnitureID = id
                        if id != nil { selectedPinID = nil }
                    },
                    onMoveFurniture: { id, point in
                        let layer = layers(home).first { $0.furniture.contains { $0.id == id } }
                        let stored = layer.map {
                            PlanLayers.storedPoint(Vec3(x: point.x, y: 0, z: point.z), in: $0)
                        } ?? Vec3(x: point.x, y: 0, z: point.z)
                        mutate { $0.moveFurniture(id: id, x: stored.x, z: stored.z) }
                    },
                    onPlaceFurniture: { point in
                        placeFurniture(x: point.x, y: point.y, z: point.z, in: home)
                    },
                    captureToken: captureToken,
                    onCaptureViewpoint: { saveViewpoint($0) },
                    markupPins: markup.pins(home: home, layers: layers(home), includeInventory: showInventoryMarkers),
                    markupSegments: markup.segments(home: home, layers: layers(home)),
                    draftStart: markup.draftStart,
                    draftEnd: markup.draftEnd,
                    selectedMarkupID: markup.selectedID,
                    measureEnabled: markup.tool == .measure,
                    annotateEnabled: markup.tool == .annotate,
                    onMeasurePoint: { point in
                        markup.measureTap(point, layers: layers(home))
                    },
                    onAnnotatePoint: { point in
                        placeNote(at: point, in: home)
                    },
                    onSelectMarkup: { selectMarkup($0, in: home) },
                    highlightedPinIDs: assist.highlight.pinIDs,
                    highlightedRoomIDs: assist.highlight.roomIDs,
                    exteriorHome: home,
                    exteriorMesh: store.exteriorMesh(in: home),
                    showExterior: showExterior,
                    photogrammetryMesh: store.photogrammetryMesh(in: home),
                    photogrammetryTransform: store.photogrammetrySite(in: home)?.transform.similarity ?? .identity,
                    showPhotogrammetry: showPhotogrammetry,
                    photogrammetryOpacity: photogrammetryOpacity,
                    yardCameras: home.placedYardCameras,
                    yardMarkers: yardMarkers,
                    selectedYardCameraID: selectedYardCameraID,
                    editingYardCamera: placingYardCamera || selectedYardCameraID != nil,
                    placingYardCamera: placingYardCamera,
                    seasonLook: look,
                    onSelectYardCamera: { id in
                        selectedYardCameraID = id
                    },
                    onPlaceYardCamera: { point in
                        placeYardCamera(x: point.x, z: point.z)
                    },
                    onAdjustYardCamera: { saveYardCamera($0) },
                    onOpenYardMarker: { marker in
                        openYardMarker(marker, in: home)
                    },
                    focusViewpoint: focusViewpoint,
                    focusToken: focusToken,
                    pulsePosition: pulsePosition,
                    pulseToken: pulseToken,
                    reduceMotion: reduceMotion,
                    livingCaptureToken: livingCaptureToken,
                    onCaptureLivingViewpoint: { viewpoint in
                        pendingBookmark = viewpoint
                        bookmarkName = ""
                        showBookmarkNamer = true
                    }
                )
                .overlay(alignment: .bottomTrailing) {
                    if store.photogrammetrySite(in: home) != nil, showPhotogrammetry {
                        VStack(alignment: .trailing, spacing: 4) {
                            Text("Photogrammetry")
                                .font(.caption2)
                            Slider(value: $photogrammetryOpacity, in: 0.05...1)
                                .frame(width: 140)
                        }
                        .padding(10)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(16)
                    }
                }
                .overlay(alignment: .topLeading) {
                    LivingSuggestionStack(
                        cards: livingSuggestions(home),
                        onAction: { runSuggestion($0, in: home) },
                        onHoldAction: { runSuggestion($0, in: home) }
                    )
                    .padding(16)
                    .padding(.top, 44)
                }
                .overlay(alignment: .bottom) {
                    if showsLivingBar {
                        VStack(spacing: 8) {
                            LivingHomeBar(
                                bookmarks: home.placedCameraBookmarks,
                                shortcuts: home.placedSceneShortcuts,
                                canSaveBookmark: true,
                                onBookmark: { fly(to: $0) },
                                onSaveBookmark: { livingCaptureToken += 1 },
                                onShortcut: { runShortcut($0) },
                                onAllOff: { confirmAllOff = true }
                            )
                            Button("Add scene or script") { showShortcutEditor = true }
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Theme.mist)
                        }
                        .padding(.bottom, 72)
                    }
                }
                .overlay {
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
                }
                .overlay(alignment: .bottomLeading) {
                    AssistControl(
                        session: assist,
                        pins: home.pins,
                        home: home,
                        onLocate: { hit in applyItemFocus(hit, in: home) },
                        refresh: { await pinBoard.refresh(pins: home.pins) }
                    )
                    .padding(16)
                }
                .overlay(alignment: .top) {
                    if let tint {
                        DaylightScrubber(previewHour: $previewHour, now: timeline.date, tint: tint)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 8)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    saveViewpointControl(home)
                }
            }
        }
    }

    private func activeGroup(_ home: Home) -> FloorGroup? {
        let groups = FloorGrouping.groups(in: home.rooms)
        if didPickFloor, let match = groups.first(where: { $0.level == selectedFloor }) {
            return match
        }
        return groups.first
    }

    private func editingRooms(_ home: Home) -> [Room] {
        if dollhouse && !showsPlan {
            let numbered = home.rooms.filter { $0.floor != nil }
            return numbered.isEmpty ? home.rooms : numbered
        }
        guard FloorGrouping.groups(in: home.rooms).count > 1 else { return home.rooms }
        return activeGroup(home)?.rooms ?? home.rooms
    }

    private func layers(_ home: Home) -> [PlanLayer] {
        let rooms = editingRooms(home)
        let hidden = Set(RoomAlignment.applied(to: home).suppressedRoomIds)
        let visible = rooms.filter { !hidden.contains($0.id) }
        if showsPlan {
            // The plan editor writes scan-space walls. The align move is applied with the furniture and camera.
            return PlanLayers.rooms(visible, unified: home.coordinatesAreUnified)
        }
        let applied = RoomAlignment.applied(to: home)
        if applied.changesDisplay {
            return PlanLayers.aligned(visible, applied: applied, stacked: dollhouse)
        }
        if dollhouse {
            return PlanLayers.rooms(rooms, unified: home.coordinatesAreUnified, stacked: true)
        }
        if FloorStack.hasStackedFloors(home) || home.rooms.contains(where: { !$0.placedFurniture.isEmpty || $0.flooring != nil }) {
            return PlanLayers.rooms(rooms, unified: home.coordinatesAreUnified)
        }
        if let overview = home.structure?.overviewFloorPlan, !home.coordinatesAreUnified {
            return PlanLayers.overview(overview, name: home.name)
        }
        return PlanLayers.rooms(rooms, unified: home.coordinatesAreUnified)
    }

    private func ghostLayers(_ home: Home) -> [PlanLayer] {
        guard showsPlan, let level = activeGroup(home)?.level else { return [] }
        let hidden = Set(RoomAlignment.applied(to: home).suppressedRoomIds)
        let rooms = home.rooms.filter { $0.floor == level - 1 && !hidden.contains($0.id) }
        guard !rooms.isEmpty else { return [] }
        return PlanLayers.ghost(rooms, unified: home.coordinatesAreUnified)
    }

    private func proceduralModel(_ home: Home) -> Bool {
        dollhouse || editingRooms(home).contains { $0.flooring != nil } || home.rooms.contains { !$0.placedFurniture.isEmpty }
    }

    private func showsPins(_ home: Home) -> Bool {
        if FloorStack.hasStackedFloors(home) || dollhouse { return true }
        return PlanLayers.showsDevicePins(home)
    }

    private func shellURL(_ home: Home) -> URL? {
        if proceduralModel(home) { return nil }
        let applied = RoomAlignment.applied(to: home)
        if applied.changesDisplay && applied.hidesMergedModel { return nil }
        return store.structureModelURL(in: home)
    }

    private func caption(_ home: Home) -> String {
        let applied = RoomAlignment.applied(to: home)
        if showsPlan {
            if showHeat {
                return "Heatmap blends numeric sensor readings, such as temperature or signal level, across the pins."
            }
            if placingFurniture {
                return "Tap the plan to place the furniture."
            }
            if placing {
                return "Tap the plan to place a \(placeKind.label.lowercased()). Drag a dot to move it."
            }
            if placingYardCamera {
                return "Tap the yard to place a camera. Drag the gold handles to set heading, field of view, and range."
            }
            if applied.changesDisplay && !applied.overlaps.isEmpty {
                return overlapCaption(applied, in: home)
            }
            if let group = activeGroup(home), FloorGrouping.groups(in: home.rooms).count > 1 {
                return "\(FloorGrouping.label(for: group.level)). Tap a room, then drag a handle. The floor below is a faint ghost when that storey exists."
            }
            if !home.coordinatesAreUnified && home.rooms.count > 1 {
                return "Rooms sit side by side while each scan has its own origin. Tap a room, then drag a handle to resize it."
            }
            return "Tap a room, then drag a handle to resize it. Drag a door or window along its wall."
        }
        if applied.changesDisplay {
            if !applied.overlaps.isEmpty {
                return overlapCaption(applied, in: home)
            }
            if applied.hidesMergedModel {
                return "Rooms were moved onto their shared walls. Pins, furniture, and the saved camera moved with each room."
            }
            return "Pins, furniture, and the saved camera moved with each room into the aligned floor."
        }
        if dollhouse {
            return "Dollhouse. Walls fade as you move closer. Drag a catalog item to move it."
        }
        if let _ = home.structure?.overviewFloorPlan, !home.coordinatesAreUnified {
            return "Aligned shell from RoomPlan. Pins stay in each room because the align step does not move them yet."
        }
        if !home.coordinatesAreUnified && home.rooms.count > 1 {
            return "Rooms are side by side because each scan has its own origin. Combine them after scanning through a shared door."
        }
        if renderedUSDZ {
            return "USDZ model. Tap a light, switch, or fan to toggle it. Drag to orbit, pinch to zoom."
        }
        return "Built from the floor plan. Tap a light to toggle it. Drag to orbit, pinch to zoom."
    }

    @ViewBuilder
    private func saveViewpointControl(_ home: Home) -> some View {
        if home.rooms.count == 1, let room = home.rooms.first {
            Button("Save viewpoint") {
                captureRoomID = room.id
                captureToken += 1
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.chalk)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Theme.navy, in: Capsule())
            .padding(12)
        } else if !home.rooms.isEmpty {
            Menu("Save viewpoint") {
                ForEach(home.rooms) { room in
                    Button(room.name) {
                        captureRoomID = room.id
                        captureToken += 1
                    }
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.chalk)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Theme.navy, in: Capsule())
            .padding(12)
        }
    }

    private func saveViewpoint(_ viewpoint: CameraViewpoint) {
        guard let roomID = captureRoomID, let home else { return }
        let layer = layers(home).first { $0.id == roomID }
        let offset = layer?.offset ?? .zero
        let placement = layer?.placement ?? .identity
        let shifted = CameraViewpoint(
            position: viewpoint.position - offset,
            target: viewpoint.target - offset,
            fieldOfView: viewpoint.fieldOfView
        )
        let stored = shifted.transformed(by: placement.inverse())
        mutate { home in
            guard let index = home.rooms.firstIndex(where: { $0.id == roomID }) else { return }
            home.rooms[index].viewpoint = stored
        }
    }

    @ViewBuilder
    private func furnitureAdjustBar(in home: Home) -> some View {
        if let furnitureID = selectedFurnitureID, let placed = home.furnitureItem(id: furnitureID) {
            let furniture = placed.item
            FurnitureAdjustBar(
                title: FurnitureCatalog.item(id: furniture.catalogId)?.name ?? "Furniture",
                onCharcoal: true,
                onRotate: { delta in mutate { $0.rotateFurniture(id: furniture.id, by: delta) } },
                onScale: { factor in mutate { $0.scaleFurniture(id: furniture.id, by: factor) } },
                onDelete: {
                    mutate { $0.removeFurniture(id: furniture.id) }
                    selectedFurnitureID = nil
                }
            )
        }
    }

    private func selectionBar(_ pin: DevicePin) -> some View {
        PinSelectionBar(
            pin: pin,
            snapshot: pinBoard.snapshot(for: pin),
            onCharcoal: true,
            onToggle: { Task { await pinBoard.toggle(pin) } },
            onBrightness: { level in Task { await pinBoard.setBrightness(level, pin: pin) } },
            onEdit: { editor = pin }
        )
    }

    private func togglePin(_ id: UUID, in home: Home) {
        guard let pin = home.pins.first(where: { $0.id == id }) else { return }
        guard pinBoard.snapshot(for: pin)?.isToggleable == true else { return }
        Task { await pinBoard.toggle(pin) }
    }

    private func heatSamples(for home: Home) -> [HeatSample] {
        let layers = layers(home)
        return home.pins.compactMap { pin in
            guard let state = pinBoard.snapshot(for: pin)?.state, let value = Double(state) else { return nil }
            let world = PlanLayers.displayPosition(of: pin, in: layers)
            return HeatSample(x: world.x, z: world.z, value: value)
        }
    }

    private func placeFurniture(x: Double, y: Double, z: Double, in home: Home) {
        guard let catalogItemID else { return }
        let current = layers(home)
        let matches = current.filter { layer in
            let box = FloorPlanGeometry.bounds(of: layer.plan)
            let localX = x - layer.offset.x
            let localZ = z - layer.offset.z
            return localX >= box.min.x - 0.4 && localX <= box.max.x + 0.4
                && localZ >= box.min.z - 0.4 && localZ <= box.max.z + 0.4
        }
        let match = matches.min { lhs, rhs in
            abs(lhs.offset.y - y) < abs(rhs.offset.y - y)
        } ?? current.first
        guard let match else { return }
        let stored = PlanLayers.storedPoint(Vec3(x: x, y: 0, z: z), in: match)
        let item = PlacedFurniture.placed(catalogId: catalogItemID, x: stored.x, z: stored.z)
        mutate { _ = $0.upsertFurniture(item, in: match.id) }
        selectedFurnitureID = item.id
        placingFurniture = false
    }

    private func addCopiedFloor() {
        mutate { home in
            let copies = home.addCopiedFloor()
            selectedFloor = copies.first?.floor
            didPickFloor = selectedFloor != nil
        }
    }

    private func addFootprintFloor() {
        mutate { home in
            if let room = home.addFootprintFloor() {
                selectedFloor = room.floor
                didPickFloor = true
            }
        }
    }

    private func overlapCaption(_ applied: RoomAlignmentResult, in home: Home) -> String {
        guard let overlap = applied.overlaps.first else {
            return "Two scans cover the same floor. Choose which one to keep. Pins moved with each room."
        }
        if overlap.roomIds.count == 2,
           let name = home.room(id: overlap.roomIds[0])?.name,
           home.room(id: overlap.roomIds[1])?.name == name {
            return "\(name) was scanned twice, so the later copy is hidden. Choose which scan to keep. Pins moved with each room."
        }
        return "Two scans cover the same floor. The extra copy is hidden. Choose which scan to keep. Pins moved with each room."
    }

    @ViewBuilder
    private func overlapChoices(_ home: Home) -> some View {
        let overlaps = RoomAlignment.applied(to: home).overlaps
        if !overlaps.isEmpty {
            ForEach(overlaps) { overlap in
                ForEach(overlap.choices(in: home)) { choice in
                    Button(choice.title) { keep(choice.id, in: overlap) }
                        .buttonStyle(.bordered)
                        .tint(Theme.accentOnCharcoal)
                }
            }
        }
    }

    private func keep(_ id: UUID, in overlap: RoomOverlap) {
        do {
            for roomId in overlap.roomIds where roomId != id {
                try store.deleteRoom(homeId: homeID, roomId: roomId)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func create(in home: Home, x: Double, z: Double, y: Double) {
        let drawn = layers(home)
        let insideRoom = drawn.contains { layer in
            let box = FloorPlanGeometry.bounds(of: layer.plan).translated(by: layer.offset)
            return x >= box.min.x - 0.35 && x <= box.max.x + 0.35 && z >= box.min.z - 0.35 && z <= box.max.z + 0.35
        }
        if !insideRoom, home.exterior != nil {
            let pin = DevicePin(
                id: UUID(),
                roomId: nil,
                name: placeKind.label,
                kind: placeKind,
                entityId: nil,
                position: Vec3(x: x, y: y, z: z)
            )
            save(pin)
            selectedPinID = pin.id
            editor = pin
            placing = false
            return
        }
        guard let roomId = PlanLayers.roomID(containingX: x, z: z, in: drawn) else { return }
        var pin = DevicePin.placed(in: roomId, kind: placeKind, x: x, z: z)
        pin.position.y = y
        let stored = PlanLayers.storedXZ(displayX: x, displayZ: z, of: pin, in: drawn)
        pin.position.x = stored.x
        pin.position.z = stored.z
        save(pin)
        selectedPinID = pin.id
        editor = pin
        placing = false
    }

    private func move(_ id: UUID, x: Double, z: Double) {
        mutate { home in
            guard let pin = home.pins.first(where: { $0.id == id }) else { return }
            home.upsertPin(pin.moved(x: x, z: z))
        }
    }

    private func save(_ pin: DevicePin) {
        mutate { $0.upsertPin(pin) }
    }

    private func deletePin(_ id: UUID) {
        guard let pin = home?.pins.first(where: { $0.id == id }) else { return }
        mutate { $0.deletePin(id: id) }
        if selectedPinID == id { selectedPinID = nil }
        undo.offer(message: "\(pin.name) deleted") {
            mutate { $0.upsertPin(pin) }
        }
    }

    private func commitPlan(roomID: UUID, plan: FloorPlan) {
        guard let home else { return }
        let placement = layers(home).first { $0.id == roomID }?.placement ?? .identity
        let stored = plan.transformed(by: placement.inverse())
        guard let edited = planEditor.commit(roomID: roomID, plan: stored, in: home) else { return }
        applyPlanEdit(edited)
    }

    private func splitRoom() {
        guard let home, let parentID = planEditor.selectedRoomID, let edited = planEditor.split(home) else { return }
        let previous = Set(home.rooms.map(\.id))
        let created = edited.rooms.map(\.id).filter { !previous.contains($0) }
        mutate { home in
            if let newID = created.first,
               var placements = home.structure?.placements,
               let parent = placements.first(where: { $0.roomId == parentID }) {
                placements.append(RoomPlacement(
                    roomId: newID,
                    yaw: parent.yaw,
                    translation: parent.translation,
                    snapped: parent.snapped
                ))
                home.structure?.placements = placements
                if home.structure?.roomIds.contains(newID) == false {
                    home.structure?.roomIds.append(newID)
                }
            }
            home.rooms = edited.rooms
            home.pins = edited.pins
        }
    }

    private func copyOpening() {
        guard let home, let edited = planEditor.copyOpening(in: home) else { return }
        applyPlanEdit(edited)
    }

    private func undoPlan() {
        guard let home, let edited = planEditor.undo(home) else { return }
        applyPlanEdit(edited)
    }

    private func redoPlan() {
        guard let home, let edited = planEditor.redo(home) else { return }
        applyPlanEdit(edited)
    }

    private func applyPlanEdit(_ edited: Home) {
        mutate { home in
            home.rooms = edited.rooms
            home.pins = edited.pins
        }
    }

    private func placeNote(at point: Vec3, in home: Home) {
        guard let created = markup.newNote(at: point, layers: layers(home)) else { return }
        editingNoteRoom = created.roomID
        editingNote = created.note
    }

    private func saveMeasurement(in home: Home) {
        guard let saved = markup.savedMeasurement(layers: layers(home)) else { return }
        mutate { $0.upsertAnnotation(saved.note, in: saved.roomID) }
        markup.clearDraft()
        editingNoteRoom = saved.roomID
        editingNote = saved.note
    }

    private func selectMarkup(_ id: UUID, in home: Home) {
        markup.selectedID = id
        selectedPinID = nil
        selectedFurnitureID = nil
        if let found = home.annotation(id: id) {
            editingNoteRoom = found.roomID
            editingNote = found.note
        } else if let found = home.inventoryItem(id: id) {
            editingItem = InventoryRoute(roomID: found.roomID, item: found.item)
        }
    }

    private var yardTick: TimeInterval {
        (home?.placedYardCameras.isEmpty == false || demoDetections) ? 0.35 : 30
    }

    private func yardLook(now: Date, paused: Bool) -> YardSeasonLook {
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

    private func placeYardCamera(x: Double, z: Double) {
        let camera = YardCameraPin.placed(x: x, z: z)
        saveYardCamera(camera)
        selectedYardCameraID = camera.id
        yardEditor = camera
        placingYardCamera = false
    }

    private func saveYardCamera(_ camera: YardCameraPin) {
        mutate { $0.upsertYardCamera(camera) }
        selectedYardCameraID = camera.id
    }

    private func deleteYardCamera(_ id: UUID) {
        mutate { $0.deleteYardCamera(id: id) }
        if selectedYardCameraID == id { selectedYardCameraID = nil }
    }

    private func consumePendingFocus() {
        guard let home, let hit = itemFocus.consume() else { return }
        applyItemFocus(hit, in: home)
    }

    private func applyItemFocus(_ hit: ItemSearchHit, in home: Home) {
        if hit.kind == .pin {
            selectedPinID = hit.id
        }
        if hit.kind == .inventory {
            showInventoryMarkers = true
            markup.selectedID = hit.id
        }
        if hit.kind == .note {
            markup.selectedID = hit.id
        }
        guard !showsPlan, let point = ItemFocusMath.displayPosition(of: hit, layers: layers(home)) else { return }
        focusViewpoint = CameraViewpoint.framed(on: point)
        focusToken += 1
        pulsePosition = point
        pulseToken += 1
        if let roomID = hit.roomID {
            assist.highlight.roomIDs.insert(roomID)
        }
        if home.pins.contains(where: { $0.id == hit.id }) {
            assist.highlight.pinIDs.insert(hit.id)
        }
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

    private var showsLivingBar: Bool {
        !showsPlan && sizeClass == .regular
    }

    private func livingSuggestions(_ home: Home) -> [HomeSuggestion] {
        SuggestionEngine.suggestions(
            pins: home.pins,
            rooms: home.rooms,
            snapshots: pinBoard.snapshots,
            settings: SuggestionPreference.load()
        )
    }

    private func fly(to bookmark: CameraBookmark) {
        focusViewpoint = bookmark.viewpoint
        focusToken += 1
    }

    private func saveBookmark() {
        guard let viewpoint = pendingBookmark else { return }
        let name = bookmarkName.trimmingCharacters(in: .whitespacesAndNewlines)
        mutate { $0.upsertBookmark(CameraBookmark(name: name.isEmpty ? "View" : name, viewpoint: viewpoint)) }
        pendingBookmark = nil
    }

    private func saveShortcut() {
        let name = shortcutName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard case .valid(let id) = EntityIDRules.check(shortcutEntity) else { return }
        mutate { $0.upsertShortcut(SceneShortcut(name: name.isEmpty ? id : name, entityId: id)) }
        shortcutName = ""
        shortcutEntity = ""
    }

    private func runShortcut(_ shortcut: SceneShortcut) {
        Task {
            await pinBoard.callService(domain: shortcut.domain, service: "turn_on", entityIds: [shortcut.entityId])
        }
    }

    private func turnAllLightsOff(in home: Home) async {
        let ids = home.pins.compactMap(\.entityId).filter { $0.hasPrefix("light.") }
        await pinBoard.turnOffLights(entityIds: ids)
    }

    private func runSuggestion(_ card: HomeSuggestion, in home: Home) {
        Task {
            await pinBoard.callService(domain: card.serviceDomain, service: card.service, entityIds: [card.entityId])
        }
        if let pinID = card.pinID, let pin = home.pins.first(where: { $0.id == pinID }) {
            let point = PlanLayers.displayPosition(of: pin, in: layers(home))
            focusViewpoint = CameraViewpoint.framed(on: point)
            focusToken += 1
            pulsePosition = point
            pulseToken += 1
        }
    }

    private func mutate(_ body: (inout Home) -> Void) {
        do {
            try store.updateOptimistically(homeId: homeID, body)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
