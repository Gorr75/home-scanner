import SwiftUI
import RoomScanCore

struct HomeDetailView: View {
    @Environment(HomeStore.self) private var store
    @Environment(PinBoard.self) private var pinBoard
    @Environment(HomeAssistantSettings.self) private var assistant
    @Environment(UndoCenter.self) private var undo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(ItemFocusBoard.self) private var itemFocus

    let homeID: UUID

    @State private var scanning: ScanLaunch?
    @State private var pendingLaunch: ScanLaunch?
    @State private var storageWarning: String?
    @State private var combining = false
    @State private var sending = false
    @State private var renaming = false
    @State private var renameDraft = ""
    @State private var pendingRoom: Room?
    @State private var editor: DevicePin?
    @State private var errorMessage: String?
    @State private var showSettings = false
    @State private var showUploaded = false
    @State private var uploadedMessage = ""
    @State private var pendingPlacements: [DevicePin] = []
    @State private var confirmAutoPlace = false
    @State private var showWallTablet = false
    @State private var showWalk = false
    @State private var showExteriorStudio = false
    @State private var showPhotogrammetryStudio = false
    @State private var outdoorScan: OutdoorScanLaunch?
    @State private var shelfScan: ShelfScanLaunch?
    @State private var pickingShelfRoom = false
    @State private var openModelForFocus = false

    private var home: Home? { store.home(id: homeID) }

    private var pinRefreshID: String {
        guard let pins = home?.pins else { return "" }
        return pins.map { pin in
            "\(pin.id.uuidString)|\(pin.entityId ?? "")"
        }.joined(separator: ",")
    }

    var body: some View {
        PaperScreen {
            if let home {
                List {
                    if !LiDARSupport.canScan {
                        Section {
                            LiDARNotice()
                                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                                .listRowBackground(Color.clear)
                        }
                    }
                    Section {
                        ItemSearchBar(home: home) { hit in
                            itemFocus.focus(hit)
                            openModelForFocus = true
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                        .listRowBackground(Color.clear)
                        FloorPlanCanvas(
                            layers: previewLayers(home),
                            pins: home.pins,
                            showPins: PlanLayers.showsDevicePins(home),
                            selectedPinID: nil,
                            placing: false,
                            interactive: false,
                            markup: .preview
                        )
                        .frame(height: 180)
                        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        NavigationLink(value: AppRoute.model(home.id)) {
                            Label("3D model", systemImage: "cube")
                        }
                        NavigationLink(value: AppRoute.plan(home.id)) {
                            Label("Floor plan", systemImage: "square.split.bottomrightquarter")
                        }
                        Button {
                            showWallTablet = true
                        } label: {
                            Label("Wall tablet", systemImage: "rectangle.on.rectangle")
                        }
                        .buttonStyle(.plain)
                        Button {
                            showWalk = true
                        } label: {
                            Label("Walk through", systemImage: "figure.walk")
                        }
                        .buttonStyle(.plain)
                        .disabled(home.rooms.isEmpty && home.exterior == nil)
                        Button {
                            showExteriorStudio = true
                        } label: {
                            Label("Exterior, photos, and blueprint", systemImage: "house.lodge")
                        }
                        .buttonStyle(.plain)
                        Button {
                            showPhotogrammetryStudio = true
                        } label: {
                            Label("Drone photogrammetry", systemImage: "airplane")
                        }
                        .buttonStyle(.plain)
                        NavigationLink(value: AppRoute.inventory(home: home.id, room: nil)) {
                            Label("Inventory", systemImage: "shippingbox")
                        }
                        Button {
                            startShelfScan(in: home)
                        } label: {
                            Label("Scan a shelf", systemImage: "books.vertical")
                        }
                        .buttonStyle(.plain)
                        .disabled(home.rooms.isEmpty)
                    } footer: {
                        Text(layoutCaption(home))
                    }
                    if !RoomAlignment.applied(to: home).overlaps.isEmpty {
                        overlapSection(home)
                    }
                    HomeRoomSections(
                        home: home,
                        onScanRoom: { requestScan(.room, floor: $0) },
                        onScanFloor: { requestScan(.wholeFloor, floor: $0) },
                        onDelete: { pendingRoom = $0 },
                        caption: { roomCaption($0, in: home) }
                    )
                    Section {
                        if home.rooms.isEmpty {
                            Text("Scan a room, then stack another floor on top of it.")
                                .foregroundStyle(Theme.secondary)
                        } else {
                            Button {
                                mutate { _ = $0.addCopiedFloor() }
                            } label: {
                                Label("New floor from the one below", systemImage: "square.on.square")
                            }
                            Button {
                                mutate { _ = $0.addFootprintFloor() }
                            } label: {
                                Label("New floor as one room", systemImage: "square.dashed")
                            }
                        }
                    } header: {
                        Text("Another floor")
                    } footer: {
                        Text("Uses the same floor number the card reads. A copied floor keeps the walls so the next storey lines up. One room uses that floor’s footprint. Open the 3D model and choose Dollhouse to see them stacked.")
                    }
                    Section {
                        if capturedCount(home) >= 2 {
                            Button {
                                combine(home)
                            } label: {
                                if combining {
                                    HStack {
                                        ProgressView()
                                        Text("Aligning rooms")
                                    }
                                } else {
                                    Label(
                                        home.structure == nil ? "Combine into one floor" : "Rebuild the floor",
                                        systemImage: "square.stack.3d.up"
                                    )
                                }
                            }
                            .disabled(combining)
                        } else if home.coordinatesAreUnified && home.rooms.count > 1 {
                            Label("Rooms already share one floor", systemImage: "checkmark.circle")
                                .foregroundStyle(Theme.accent)
                        } else {
                            Text("Scan at least two rooms that share a doorway, then RoomPlan can align them.")
                                .font(.subheadline)
                                .foregroundStyle(Theme.secondary)
                        }
                    } header: {
                        Text("One floor")
                    }
                    Section("Devices") {
                        if home.pins.isEmpty {
                            Text("Open a room and place lights, switches, or sensors.")
                                .foregroundStyle(Theme.secondary)
                        }
                        ForEach(home.pins) { pin in
                            Button {
                                editor = pin
                            } label: {
                                pinRow(pin)
                            }
                            .buttonStyle(.plain)
                        }
                        Button("Place devices from Home Assistant") { proposeAutoPlace() }
                        Text(pinBoard.banner)
                            .font(.footnote)
                            .foregroundStyle(Theme.secondary)
                    }
                }
                .scrollContentBackground(.hidden)
            } else {
                ContentUnavailableView("Home missing", systemImage: "house", description: Text("It may have been deleted."))
            }
        }
        .overlay {
            if sending {
                ProgressView("Sending to Home Assistant")
                    .padding(20)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .navigationTitle(home?.name ?? "Home")
        .navigationBarTitleDisplayMode(.large)
        .toolbar { toolbar }
        .fullScreenCover(item: $scanning) { launch in
            ScanRoomView(launch: launch) { scanning = nil }
        }
        .fullScreenCover(isPresented: $showWallTablet) {
            WallTabletView(homeID: homeID)
        }
        .fullScreenCover(isPresented: $showWalk) {
            WalkModeView(homeID: homeID)
        }
        .sheet(isPresented: $showExteriorStudio) {
            ExteriorStudioView(homeID: homeID)
        }
        .sheet(isPresented: $showPhotogrammetryStudio) {
            PhotogrammetryStudioView(homeID: homeID)
        }
        .fullScreenCover(item: $outdoorScan) { launch in
            OutdoorScanView(launch: launch) { outdoorScan = nil }
        }
        .fullScreenCover(item: $shelfScan) { launch in
            ShelfScanView(launch: launch) { shelfScan = nil }
        }
        .navigationDestination(isPresented: $openModelForFocus) {
            HomeViewer(homeID: homeID, showsPlan: false)
        }
        .confirmationDialog("Scan a shelf in which room?", isPresented: $pickingShelfRoom, titleVisibility: .visible) {
            if let home {
                ForEach(home.rooms) { room in
                    Button(room.name) {
                        shelfScan = ShelfScanLaunch(homeID: home.id, roomID: room.id)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Low storage", isPresented: storageAlertPresented) {
            Button("Scan anyway") {
                scanning = pendingLaunch
                pendingLaunch = nil
            }
            Button("Cancel", role: .cancel) { pendingLaunch = nil }
        } message: {
            Text(storageWarning ?? ScanGuardAdvice.storageMessage)
        }
        .task(id: pinRefreshID) {
            await pinBoard.refresh(pins: home?.pins ?? [])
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
        .alert("Rename home", isPresented: $renaming) {
            TextField("Name", text: $renameDraft)
            Button("Save") { rename() }
            Button("Cancel", role: .cancel) {}
        }
        .overlay {
            if let pendingRoom {
                ZStack(alignment: .bottom) {
                    Color.black.opacity(0.28).ignoresSafeArea()
                        .onTapGesture { self.pendingRoom = nil }
                    HoldToDeletePanel(
                        title: "Delete \(pendingRoom.name)?",
                        detail: "Hold to delete. Devices in this room go with it. A combined model is cleared so it doesn't keep the old room.",
                        actionTitle: "Hold to delete room",
                        onCancel: { self.pendingRoom = nil },
                        onDelete: { deleteRoom(pendingRoom) }
                    )
                    .padding(.bottom, 24)
                }
            }
        }
        .animation(PolishMotion.animation(reduceMotion: reduceMotion), value: pendingRoom?.id)
        .alert("Couldn't update the home", isPresented: errorPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .confirmationDialog(
            pendingPlacements.count == 1
                ? "Add 1 device from Home Assistant?"
                : "Add \(pendingPlacements.count) devices from Home Assistant?",
            isPresented: $confirmAutoPlace,
            titleVisibility: .visible
        ) {
            Button("Add devices") { commitAutoPlace() }
            Button("Cancel", role: .cancel) { pendingPlacements = [] }
        } message: {
            Text(DeviceAutoPlace.confirmDetail)
        }
        .alert("Sent to Home Assistant", isPresented: $showUploaded) {
            Button("Open Home Assistant") { openCompanion() }
            Button("OK", role: .cancel) {}
        } message: {
            Text(uploadedMessage)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .paperChrome()
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("Rename") {
                    renameDraft = home?.name ?? ""
                    renaming = true
                }
                Button("Place devices from Home Assistant") { proposeAutoPlace() }
                Button("Home Assistant settings") { showSettings = true }
                Button("Send to Home Assistant") { sendToHomeAssistant() }
                    .disabled(sending)
                Button("Share a .zip") { shareZip() }
                Button("Floor plan PDF") { sharePDF() }
                Button("Open in Home Assistant") { openCompanion() }
                Button("Export layout JSON") { shareJSON() }
                Button("Share GLB") { shareGLB() }
                Button("Share USDZ") { shareModel() }
                    .disabled(home.flatMap { store.structureModelURL(in: $0) } == nil)
                Button("Share point clouds") { sharePointClouds() }
            } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .accessibilityLabel("Share")
        }
    }

    private var errorPresented: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private func startShelfScan(in home: Home) {
        if home.rooms.count == 1, let room = home.rooms.first {
            shelfScan = ShelfScanLaunch(homeID: home.id, roomID: room.id)
        } else {
            pickingShelfRoom = true
        }
    }

    private func previewLayers(_ home: Home) -> [PlanLayer] {
        if FloorStack.hasStackedFloors(home) {
            let level = FloorGrouping.groups(in: home.rooms).first?.level
            let rooms = home.rooms.filter { $0.floor == level }
            let applied = RoomAlignment.applied(to: home)
            if applied.changesDisplay {
                return PlanLayers.aligned(rooms, applied: applied)
            }
            return PlanLayers.rooms(rooms, unified: home.coordinatesAreUnified)
        }
        return PlanLayers.forHome(home)
    }

    @ViewBuilder
    private func overlapSection(_ home: Home) -> some View {
        Section {
            ForEach(RoomAlignment.applied(to: home).overlaps) { overlap in
                ForEach(overlap.choices(in: home)) { choice in
                    Button(choice.title) { keep(choice.id, in: overlap) }
                }
            }
        } header: {
            Text("Overlapping scans")
        } footer: {
            Text("The scan you don't keep is deleted, and the combined shell is cleared. Combine the floor again afterwards.")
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

    private func layoutCaption(_ home: Home) -> String {
        let applied = RoomAlignment.applied(to: home)
        if applied.changesDisplay {
            if !applied.overlaps.isEmpty {
                return "One scan is hidden because it sits on top of another. Pins moved with each room."
            }
            return "Rooms share one floor. Pins moved with each room."
        }
        if let _ = home.structure?.overviewFloorPlan, !home.coordinatesAreUnified {
            return "The thumbnail is the aligned shell. Device pins stay in each room's own scan."
        }
        if FloorStack.hasStackedFloors(home) {
            let count = Set(home.rooms.compactMap(\.floor)).count
            return "\(count) floors. The thumbnail is the lowest one. The 3D model can show the dollhouse."
        }
        if home.coordinatesAreUnified {
            return "Drag to orbit the 3D model. The floor plan is the same measurement, seen from above."
        }
        return "Each scan still has its own origin. Combine them after two LiDAR passes through a shared door."
    }

    private var storageAlertPresented: Binding<Bool> {
        Binding(get: { pendingLaunch != nil }, set: { if !$0 { pendingLaunch = nil } })
    }

    private func requestScan(_ kind: ScanLaunch.Kind, floor: Int?) {
        let launch = ScanLaunch(homeID: homeID, kind: kind, floor: floor)
        let advice = ScanGuardAdvice.evaluate(ScanConditions(
            thermal: .nominal,
            batteryFraction: nil,
            isCharging: true,
            freeBytes: ScanDevice.freeBytes()
        ))
        if let warning = advice.storageWarning {
            storageWarning = warning
            pendingLaunch = launch
        } else {
            scanning = launch
        }
    }

    private func roomCaption(_ room: Room, in home: Home) -> String {
        let devices = home.pins(in: room.id).count
        let deviceText = devices == 1 ? "1 device" : "\(devices) devices"
        let source = room.assets.capturedRoom == nil ? "Drawn plan" : "LiDAR scan"
        let floor = room.floor.map { "\(FloorGrouping.label(for: $0)) · " } ?? ""
        let finish = room.flooring.map { " · \($0.title)" } ?? ""
        let pieces = room.placedFurniture.count
        let furniture = pieces == 0 ? "" : (pieces == 1 ? " · 1 piece" : " · \(pieces) pieces")
        let items = room.inventoryItems.count
        let inventory = items == 0 ? "" : (items == 1 ? " · 1 item" : " · \(items) items")
        let notes = room.roomAnnotations.count
        let noteText = notes == 0 ? "" : (notes == 1 ? " · 1 note" : " · \(notes) notes")
        return "\(floor)\(source) · \(deviceText)\(finish)\(furniture)\(inventory)\(noteText)"
    }

    private func capturedCount(_ home: Home) -> Int {
        home.rooms.filter { $0.assets.capturedRoom != nil }.count
    }

    private func pinRow(_ pin: DevicePin) -> some View {
        HStack(spacing: 12) {
            Image(systemName: pin.kind.symbolName)
                .foregroundStyle(Theme.accent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(pin.name)
                    .foregroundStyle(Theme.ink)
                Text(pin.entityId ?? "No entity id")
                    .font(.caption)
                    .foregroundStyle(Theme.secondary)
            }
            Spacer()
            if let snapshot = pinBoard.snapshot(for: pin) {
                Text(snapshot.displayState)
                    .font(.subheadline.monospacedDigit())
                    .monospacedDigit()
                    .foregroundStyle(Theme.ink)
            }
        }
    }

    private func combine(_ home: Home) {
        combining = true
        Task {
            defer { combining = false }
            do {
                let payloads = try store.capturedPayloads(in: home)
                guard payloads.count >= 2 else {
                    errorMessage = "Scan at least two rooms before combining them."
                    return
                }
                let captured = try payloads.map { try ScanArchive.decodeRoom($0.data) }
                let structure = try await ScanArchive.buildStructure(from: captured)
                let overview = FloorPlanExtractor.floorPlan(from: structure)
                let json = try ScanArchive.encodeStructure(structure)
                let usdz = try ScanArchive.usdzData(for: structure)
                let rooms = payloads.map(\.room)
                let alignment = RoomAlignment.align(rooms: rooms, shell: overview)
                try store.attachStructure(
                    homeId: home.id,
                    capturedJSON: json,
                    usdz: usdz,
                    overview: overview,
                    roomIds: rooms.map(\.id),
                    alignment: alignment
                )
            } catch {
                errorMessage = "RoomPlan could not align these scans. Include the shared doorway in each room, then try again. \(error.localizedDescription)"
            }
        }
    }

    private func proposeAutoPlace() {
        guard let home else { return }
        guard assistant.isConfigured, let client = assistant.makeClient() else {
            errorMessage = "Add the Home Assistant URL and a long-lived token in Settings, then place devices again."
            showSettings = true
            return
        }
        Task {
            do {
                let pins = try await DeviceAutoPlace.propose(home: home, roomID: nil, client: client)
                if pins.isEmpty {
                    errorMessage = "No unmatched devices lined up with a room. Match a Home Assistant area or the device name to a room, or link a pin by hand. Pins you already linked stay put."
                } else {
                    pendingPlacements = pins
                    confirmAutoPlace = true
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func commitAutoPlace() {
        let pins = pendingPlacements
        pendingPlacements = []
        mutate { home in
            for pin in pins {
                home.upsertPin(pin)
            }
        }
    }

    private func sendToHomeAssistant() {
        guard let home else { return }
        guard assistant.isConfigured, let client = assistant.makeClient() else {
            errorMessage = "Add the Home Assistant URL and a long-lived token in Settings, then send the floor again."
            showSettings = true
            return
        }
        sending = true
        Task {
            defer { sending = false }
            do {
                let receipts = try await HomeExportActions.send(home, store: store, client: client)
                let paths = receipts.map(\.localPath).joined(separator: "\n")
                uploadedMessage = "Uploaded \(receipts.count) folders. The card reads layout.json and model.glb from:\n\(paths)"
                showUploaded = true
            } catch let error as HomeAssistantClientError {
                if case .httpStatus(404, _) = error {
                    errorMessage = "Home Assistant did not find /api/home_scanner/upload. Install the home_scanner integration, or share a zip and copy it into config/www."
                } else {
                    errorMessage = error.localizedDescription
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func sharePDF() {
        guard let home else { return }
        do {
            SharePresenter.present(url: try FloorPlanPDF.fileURL(for: home))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func shareZip() {
        guard let home else { return }
        do {
            SharePresenter.present(url: try HomeExportActions.zipURL(for: home, store: store))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func openCompanion() {
        guard let url = HomeAssistantLinks.companionDashboard else { return }
        SharePresenter.open(url) { accepted in
            guard !accepted else { return }
            Task { @MainActor in
                self.errorMessage = "The Home Assistant app did not open. Install the companion app, then try Open in Home Assistant again."
            }
        }
    }

    private func shareJSON() {
        guard let home else { return }
        do {
            SharePresenter.present(url: try store.exportLayout(for: home))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func shareGLB() {
        guard let home else { return }
        do {
            SharePresenter.present(url: try HomeExportActions.glbURL(for: home, store: store, roomID: nil))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func sharePointClouds() {
        guard let home else { return }
        do {
            guard let url = try HomeExportActions.pointCloudURL(for: home, store: store, roomID: nil) else {
                errorMessage = "No point clouds in this home yet. A LiDAR scan saves pointcloud.ply beside the room model. Older rooms still open and still share GLB and USDZ."
                return
            }
            SharePresenter.present(url: url)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func shareModel() {
        guard let home, let url = store.structureModelURL(in: home) else {
            errorMessage = "Combine the rooms to share one USDZ model."
            return
        }
        SharePresenter.present(url: url)
    }

    private func rename() {
        mutate { $0.name = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? $0.name : renameDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private func deleteRoom(_ room: Room) {
        guard let home else { return }
        let pins = home.pins(in: room.id)
        let structure = home.structure
        let worldMap = home.worldMap
        do {
            try store.hideRoom(homeId: homeID, roomId: room.id)
            undo.offer(message: "\(room.name) deleted") {
                do {
                    try store.restoreHiddenRoom(
                        homeId: homeID,
                        room: room,
                        pins: pins,
                        structure: structure,
                        worldMap: worldMap
                    )
                } catch {
                    errorMessage = error.localizedDescription
                }
            } commit: {
                try? store.deleteRoom(homeId: homeID, roomId: room.id)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        pendingRoom = nil
    }

    private func save(_ pin: DevicePin) {
        mutate { $0.upsertPin(pin) }
    }

    private func deletePin(_ id: UUID) {
        guard let pin = home?.pins.first(where: { $0.id == id }) else { return }
        mutate { $0.deletePin(id: id) }
        undo.offer(message: "\(pin.name) deleted") {
            mutate { $0.upsertPin(pin) }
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

private struct HomeRoomSections: View {
    let home: Home
    var onScanRoom: (Int?) -> Void
    var onScanFloor: (Int?) -> Void
    var onDelete: (Room) -> Void
    var caption: (Room) -> String

    var body: some View {
        if home.rooms.isEmpty {
            HomeEmptyRoomsSection(onScanRoom: onScanRoom, onScanFloor: onScanFloor)
        } else {
            HomeFilledRoomsSections(
                home: home,
                onScanRoom: onScanRoom,
                onScanFloor: onScanFloor,
                onDelete: onDelete,
                caption: caption
            )
        }
    }
}

private struct HomeEmptyRoomsSection: View {
    var onScanRoom: (Int?) -> Void
    var onScanFloor: (Int?) -> Void

    var body: some View {
        Section {
            Text("Scan the kitchen, then the rooms that open off it.")
                .foregroundStyle(Theme.secondary)
            HomeRoomScanButtons(floor: nil, onScanRoom: onScanRoom, onScanFloor: onScanFloor)
        } header: {
            Text("Rooms")
        } footer: {
            Text(HomeRoomSectionsCopy.scanHint)
        }
    }
}

private struct HomeFilledRoomsSections: View {
    let home: Home
    var onScanRoom: (Int?) -> Void
    var onScanFloor: (Int?) -> Void
    var onDelete: (Room) -> Void
    var caption: (Room) -> String

    var body: some View {
        let groups = FloorGrouping.groups(in: home.rooms)
        let plain = groups.count == 1 && groups[0].level == nil
        ForEach(groups) { group in
            HomeFloorRoomsSection(
                homeID: home.id,
                group: group,
                title: plain ? "Rooms" : FloorGrouping.label(for: group.level),
                showFooter: group.id == groups.last?.id,
                onScanRoom: onScanRoom,
                onScanFloor: onScanFloor,
                onDelete: onDelete,
                caption: caption
            )
        }
    }
}

private struct HomeFloorRoomsSection: View {
    let homeID: UUID
    let group: FloorGroup
    let title: String
    let showFooter: Bool
    var onScanRoom: (Int?) -> Void
    var onScanFloor: (Int?) -> Void
    var onDelete: (Room) -> Void
    var caption: (Room) -> String

    var body: some View {
        Section {
            ForEach(group.rooms) { room in
                HomeRoomRow(
                    homeID: homeID,
                    room: room,
                    caption: caption(room),
                    onDelete: onDelete
                )
            }
            HomeRoomScanButtons(floor: group.level, onScanRoom: onScanRoom, onScanFloor: onScanFloor)
        } header: {
            Text(title)
        } footer: {
            if showFooter {
                Text(HomeRoomSectionsCopy.scanHint)
            }
        }
    }
}

private struct HomeRoomRow: View {
    let homeID: UUID
    let room: Room
    let caption: String
    var onDelete: (Room) -> Void

    var body: some View {
        NavigationLink(value: AppRoute.room(home: homeID, room: room.id)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(room.name)
                Text(caption)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.secondary)
            }
        }
        .swipeActions {
            Button(role: .destructive) {
                onDelete(room)
            } label: {
                Text("Delete")
            }
        }
    }
}

private struct HomeRoomScanButtons: View {
    let floor: Int?
    var onScanRoom: (Int?) -> Void
    var onScanFloor: (Int?) -> Void

    var body: some View {
        if LiDARSupport.canScan {
            Button {
                onScanRoom(floor)
            } label: {
                Label("Scan a room", systemImage: "viewfinder")
            }
            Button {
                onScanFloor(floor)
            } label: {
                Label("Scan the whole floor", systemImage: "square.split.2x2")
            }
        }
    }
}

private enum HomeRoomSectionsCopy {
    static let scanHint = "Scan a room locks onto the saved map of this home when one exists, so the new room lands in the same place. Whole floor keeps one camera running through each doorway."
}
