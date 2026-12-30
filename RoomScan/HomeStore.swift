import Foundation
import Observation
import RoomScanCore

@MainActor
@Observable
final class HomeStore {
    private let repository: HomeRepository
    let checkpoints: ScanCheckpointStore
    let outdoorCheckpoints: OutdoorCheckpointStore
    private(set) var homes: [Home]
    private(set) var warnings: [String]
    var loadError: String?
    /// The scan that is open right now. Recovery ignores it until the screen closes.
    var activeCheckpointID: UUID? {
        didSet { refreshRecovery() }
    }
    var activeOutdoorCheckpointID: UUID? {
        didSet { refreshRecovery() }
    }
    private(set) var recovery: ScanRecoveryOffer?
    private(set) var outdoorRecovery: OutdoorRecoveryOffer?
    /// Set when an optimistic save fails and the in-memory home is rolled back.
    var persistError: String?
    private var persistTail: Task<Void, Never>?
    private var hiddenHomeIDs: Set<UUID> = []
    private var hiddenRooms: [UUID: Set<UUID>] = [:]

    init(repository: HomeRepository, checkpoints: ScanCheckpointStore? = nil, outdoorCheckpoints: OutdoorCheckpointStore? = nil) {
        self.repository = repository
        if let checkpoints {
            self.checkpoints = checkpoints
        } else {
            let sibling = repository.root
                .deletingLastPathComponent()
                .appendingPathComponent("ScanCheckpoints", isDirectory: true)
            if let store = try? ScanCheckpointStore(root: sibling) {
                self.checkpoints = store
            } else {
                let emergency = FileManager.default.temporaryDirectory
                    .appendingPathComponent("HomeScannerCheckpoints", isDirectory: true)
                guard let store = try? ScanCheckpointStore(root: emergency) else {
                    fatalError("Home Scanner could not create a folder for scan checkpoints.")
                }
                self.checkpoints = store
            }
        }
        if let outdoorCheckpoints {
            self.outdoorCheckpoints = outdoorCheckpoints
        } else {
            let sibling = repository.root
                .deletingLastPathComponent()
                .appendingPathComponent("OutdoorCheckpoints", isDirectory: true)
            if let store = try? OutdoorCheckpointStore(root: sibling) {
                self.outdoorCheckpoints = store
            } else {
                let emergency = FileManager.default.temporaryDirectory
                    .appendingPathComponent("HomeScannerOutdoorCheckpoints", isDirectory: true)
                guard let store = try? OutdoorCheckpointStore(root: emergency) else {
                    fatalError("Home Scanner could not create a folder for outdoor scan checkpoints.")
                }
                self.outdoorCheckpoints = store
            }
        }
        homes = repository.homes
        warnings = repository.warnings
        refreshRecovery()
    }

    convenience init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let root = documents.appendingPathComponent("Homes", isDirectory: true)
        if let repository = try? HomeRepository(root: root) {
            self.init(repository: repository)
            return
        }
        let emergency = FileManager.default.temporaryDirectory
            .appendingPathComponent("HomeScannerHomes", isDirectory: true)
        guard let repository = try? HomeRepository(root: emergency) else {
            fatalError("Home Scanner could not create a folder for saved homes.")
        }
        self.init(repository: repository)
        loadError = "Homes could not be stored in Documents, so this session is using a temporary folder."
    }

    func home(id: UUID) -> Home? {
        homes.first { $0.id == id }
    }

    func clearPersistError() {
        persistError = nil
    }

    @discardableResult
    func createHome(named name: String) throws -> Home {
        let home = try repository.createHome(named: name)
        refresh()
        return home
    }

    @discardableResult
    func save(_ home: Home) throws -> Home {
        let stored = try repository.save(home)
        refresh()
        return stored
    }

    func update(homeId: UUID, _ body: (inout Home) -> Void) throws {
        guard var home = home(id: homeId) else {
            throw HomeRepositoryError.missingHome(homeId)
        }
        body(&home)
        try save(home)
    }

    /// Shows the edit immediately, then writes `home.json` in the background.
    /// A failed write restores the last saved home and sets `persistError`.
    func updateOptimistically(homeId: UUID, _ body: (inout Home) -> Void) throws {
        guard var home = repository.homes.first(where: { $0.id == homeId }) ?? home(id: homeId) else {
            throw HomeRepositoryError.missingHome(homeId)
        }
        if let visible = self.home(id: homeId) {
            home = visible
        }
        body(&home)
        replaceVisibleHome(home)
        let snapshot = home
        persistTail = Task { @MainActor [persistTail] in
            await persistTail?.value
            do {
                let stored = try self.repository.save(snapshot)
                if self.home(id: snapshot.id) == snapshot {
                    self.refresh()
                } else if let index = self.homes.firstIndex(where: { $0.id == stored.id }) {
                    self.homes[index].updatedAt = stored.updatedAt
                }
            } catch {
                self.persistError = OptimisticHomeEdit.failureMessage(error)
                self.refresh()
            }
        }
    }

    func deleteHome(id: UUID) throws {
        try repository.deleteHome(id: id)
        hiddenHomeIDs.remove(id)
        hiddenRooms[id] = nil
        checkpoints.discardAll(homeId: id)
        refresh()
        refreshRecovery()
    }

    func hideHome(id: UUID) {
        hiddenHomeIDs.insert(id)
        homes.removeAll { $0.id == id }
    }

    func unhideHome(id: UUID) {
        hiddenHomeIDs.remove(id)
        refresh()
    }

    func deleteRoom(homeId: UUID, roomId: UUID) throws {
        try repository.deleteRoom(homeId: homeId, roomId: roomId)
        hiddenRooms[homeId]?.remove(roomId)
        refresh()
    }

    /// Hides the room until undo expires. Scan files stay until `deleteRoom`.
    func hideRoom(homeId: UUID, roomId: UUID) throws {
        guard home(id: homeId) != nil || repository.homes.contains(where: { $0.id == homeId }) else {
            throw HomeRepositoryError.missingHome(homeId)
        }
        var hidden = hiddenRooms[homeId] ?? []
        hidden.insert(roomId)
        hiddenRooms[homeId] = hidden
        if let index = homes.firstIndex(where: { $0.id == homeId }) {
            homes[index].deleteRoom(id: roomId)
            if homes[index].structure?.roomIds.contains(roomId) == true {
                homes[index].structure = nil
            }
        }
    }

    func restoreHiddenRoom(homeId: UUID, room: Room, pins: [DevicePin], structure: StructureLink?, worldMap: ScanWorldMap?) throws {
        guard var stored = repository.homes.first(where: { $0.id == homeId }) else {
            throw HomeRepositoryError.missingHome(homeId)
        }
        if stored.room(id: room.id) == nil {
            stored.rooms.append(room)
        }
        for pin in pins where !stored.pins.contains(where: { $0.id == pin.id }) {
            stored.pins.append(pin)
        }
        stored.structure = structure
        stored.worldMap = worldMap
        _ = try repository.save(stored)
        hiddenRooms[homeId]?.remove(room.id)
        refresh()
    }

    @discardableResult
    func addCapturedRoom(
        homeId: UUID,
        name: String,
        floorPlan: FloorPlan,
        capturedJSON: Data,
        usdz: Data,
        floor: Int? = nil
    ) throws -> Home {
        let home = try repository.addRoom(
            homeId: homeId,
            name: name,
            floorPlan: floorPlan,
            capturedJSON: capturedJSON,
            usdz: usdz,
            floor: floor
        )
        refresh()
        return home
    }

    @discardableResult
    func addCapturedRooms(homeId: UUID, drafts: [CapturedRoomDraft]) throws -> Home {
        let home = try repository.addRooms(homeId: homeId, drafts: drafts)
        refresh()
        return home
    }

    @discardableResult
    func replaceCapturedRoom(
        homeId: UUID,
        roomId: UUID,
        floorPlan: FloorPlan,
        capturedJSON: Data,
        usdz: Data?,
        pointCloud: Data? = nil
    ) throws -> Home {
        let home = try repository.replaceRoom(
            homeId: homeId,
            roomId: roomId,
            floorPlan: floorPlan,
            capturedJSON: capturedJSON,
            usdz: usdz,
            pointCloud: pointCloud
        )
        refresh()
        return home
    }

    @discardableResult
    func attachStructure(
        homeId: UUID,
        capturedJSON: Data,
        usdz: Data,
        overview: FloorPlan,
        roomIds: [UUID],
        coordinatesAreUnified: Bool = false,
        alignment: RoomAlignmentResult = .none
    ) throws -> Home {
        let home = try repository.attachStructure(
            homeId: homeId,
            capturedJSON: capturedJSON,
            usdz: usdz,
            overview: overview,
            roomIds: roomIds,
            coordinatesAreUnified: coordinatesAreUnified,
            placements: alignment.placements.isEmpty ? nil : alignment.placements,
            overlaps: alignment.overlaps.isEmpty ? nil : alignment.overlaps,
            shellWasRebuilt: alignment.hidesMergedModel
        )
        refresh()
        return home
    }

    @discardableResult
    func updateAlignment(
        homeId: UUID,
        placements: [RoomPlacement],
        overlaps: [RoomOverlap],
        coordinatesAreUnified: Bool,
        shellWasRebuilt: Bool,
        overview: FloorPlan?,
        roomIds: [UUID]
    ) throws -> Home {
        let home = try repository.updateAlignment(
            homeId: homeId,
            placements: placements,
            overlaps: overlaps,
            coordinatesAreUnified: coordinatesAreUnified,
            shellWasRebuilt: shellWasRebuilt,
            overview: overview,
            roomIds: roomIds
        )
        refresh()
        return home
    }

    @discardableResult
    func writeWorldMap(homeId: UUID, data: Data, roomIds: [UUID], anchorRoomId: UUID?) throws -> Home {
        let home = try repository.writeWorldMap(
            homeId: homeId,
            data: data,
            roomIds: roomIds,
            anchorRoomId: anchorRoomId
        )
        refresh()
        return home
    }

    func worldMapData(homeId: UUID) -> Data? {
        guard let home = home(id: homeId) else { return nil }
        return repository.worldMapData(in: home)
    }

    @discardableResult
    func updateWorldMapMembership(homeId: UUID, roomIds: [UUID], anchorRoomId: UUID?) throws -> Home {
        let home = try repository.updateWorldMapMembership(
            homeId: homeId,
            roomIds: roomIds,
            anchorRoomId: anchorRoomId
        )
        refresh()
        return home
    }

    func refreshRecovery() {
        recovery = checkpoints.recoveryOffer(
            homeName: { [repository] id in repository.homes.first { $0.id == id }?.name },
            ignoring: activeCheckpointID
        )
        outdoorRecovery = outdoorCheckpoints.recoveryOffer(
            homeName: { [repository] id in repository.homes.first { $0.id == id }?.name },
            ignoring: activeOutdoorCheckpointID
        )
        warnings = repository.warnings + checkpoints.warnings + outdoorCheckpoints.warnings
    }

    func discardCheckpoint(id: UUID) throws {
        try checkpoints.discard(id)
        refreshRecovery()
    }

    func discardOutdoorCheckpoint(id: UUID) throws {
        try outdoorCheckpoints.discard(id)
        refreshRecovery()
    }

    func exteriorMesh(in home: Home) -> SiteMesh? {
        guard let relative = home.exterior?.mesh,
              let data = repository.readMedia(homeId: home.id, relative: relative) else {
            return nil
        }
        return try? SiteMesh.decode(data)
    }

    func appliedExteriorTextures(in home: Home) -> [AppliedExteriorTexture] {
        guard let exterior = home.exterior else { return [] }
        return exterior.textures.compactMap { texture in
            guard texture.corners.count == 4,
                  let surface = exterior.surfaces.first(where: { $0.id == texture.surfaceId }),
                  surface.corners.count == 4,
                  let jpeg = repository.textureData(homeId: home.id, relative: texture.imagePath) else {
                return nil
            }
            return AppliedExteriorTexture(
                surfaceId: texture.surfaceId,
                jpeg: jpeg,
                corners: texture.corners,
                surfaceCorners: surface.corners
            )
        }
    }

    func underlayJPEG(in home: Home) -> Data? {
        guard let relative = home.exterior?.underlay?.imagePath else { return nil }
        return repository.readMedia(homeId: home.id, relative: relative)
    }

    func saveOutdoorMesh(homeId: UUID, mesh: SiteMesh, sharesWorldMap: Bool, pointCloud: Data?) throws {
        let classified = SiteMeshSurveyor.classified(mesh)
        let survey = SiteMeshSurveyor.analyze(classified)
        try repository.writeMedia(homeId: homeId, relative: "exterior/mesh.json", data: try classified.encode())
        if let pointCloud, !pointCloud.isEmpty {
            try repository.writeMedia(homeId: homeId, relative: "exterior.ply", data: pointCloud)
        }
        try update(homeId: homeId) { home in
            var exterior = home.exterior ?? ExteriorSite(source: .lidar)
            exterior.source = .lidar
            exterior.capturedAt = Date()
            exterior.mesh = "exterior/mesh.json"
            exterior.glb = "exterior.glb"
            exterior.usdz = "exterior.usdz"
            exterior.pointCloud = pointCloud == nil ? exterior.pointCloud : "exterior.ply"
            exterior.walls = survey.walls
            exterior.footprint = survey.buildingFootprint
            exterior.surfaces = ExteriorSite.surfaces(walls: survey.walls, roof: survey.roof, footprint: survey.buildingFootprint)
            exterior.sharesWorldMap = sharesWorldMap
            let guess = ExteriorAlign.guess(
                exteriorFootprint: survey.buildingFootprint,
                indoorFootprint: ExteriorAlign.indoorFootprint(for: home),
                sharesWorldMap: sharesWorldMap
            )
            exterior.transform = RigidYawRecord(guess.transform)
            home.exterior = exterior
        }
        try writeExteriorModels(homeId: homeId)
    }

    func saveBlueprintShell(
        homeId: UUID,
        mesh: SiteMesh,
        walls: [WallSegment],
        footprint: [Vec3],
        surfaces: [ExteriorSurface],
        blueprint: BlueprintShell
    ) throws {
        try repository.writeMedia(homeId: homeId, relative: "exterior/mesh.json", data: try mesh.encode())
        try update(homeId: homeId) { home in
            var exterior = home.exterior ?? ExteriorSite(source: .blueprint)
            exterior.source = .blueprint
            exterior.capturedAt = Date()
            exterior.mesh = "exterior/mesh.json"
            exterior.glb = "exterior.glb"
            exterior.usdz = "exterior.usdz"
            exterior.walls = walls
            exterior.footprint = footprint
            exterior.surfaces = surfaces
            exterior.blueprint = blueprint
            exterior.sharesWorldMap = false
            let guess = ExteriorAlign.guess(
                exteriorFootprint: footprint,
                indoorFootprint: ExteriorAlign.indoorFootprint(for: home),
                sharesWorldMap: false
            )
            exterior.transform = RigidYawRecord(guess.transform)
            home.exterior = exterior
        }
        try writeExteriorModels(homeId: homeId)
    }

    func writeExteriorModels(homeId: UUID) throws {
        guard let home = home(id: homeId), let exterior = home.exterior, let mesh = exteriorMesh(in: home) else { return }
        let textures = appliedExteriorTextures(in: home)
        let underlay = underlayJPEG(in: home)
        let glb = ExteriorExport.glb(
            mesh: mesh,
            transform: exterior.rigid,
            textures: textures,
            underlayJPEG: underlay,
            underlay: exterior.underlay
        )
        let usdz = ExteriorExport.usdz(mesh: mesh, transform: exterior.rigid, textures: textures)
        try repository.writeMedia(homeId: homeId, relative: "exterior.glb", data: glb)
        try repository.writeMedia(homeId: homeId, relative: "exterior.usdz", data: usdz)
        try repository.writeMedia(
            homeId: homeId,
            relative: "exterior.ply",
            data: PointCloudPLY.encode(mesh.transformed(by: exterior.rigid).pointCloud())
        )
    }

    @discardableResult
    func installSample(usdz: Data?) throws -> Home {
        let home = try repository.installSampleApartment(usdz: usdz)
        refresh()
        return home
    }

    func fileURL(homeId: UUID, relative: String) throws -> URL {
        try repository.fileURL(homeId: homeId, relative: relative)
    }

    func capturedPayloads(in home: Home) throws -> [(room: Room, data: Data)] {
        try repository.capturedPayloads(in: home)
    }

    func exportLayout(for home: Home) throws -> URL {
        try repository.exportLayoutFile(for: home)
    }

    func existingFile(homeId: UUID, relative: String?) -> URL? {
        guard let relative, let url = try? fileURL(homeId: homeId, relative: relative) else { return nil }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func textureLibrary(homeId: UUID) -> TextureLibrary {
        repository.textures(homeId: homeId)
    }

    func saveTextures(_ library: TextureLibrary, homeId: UUID) throws {
        try repository.saveTextures(library, homeId: homeId)
    }

    func writeTextureImage(homeId: UUID, relative: String, data: Data) throws {
        try repository.writeTextureImage(homeId: homeId, relative: relative, data: data)
    }

    func removeTextureFile(homeId: UUID, relative: String) {
        repository.removeTextureFile(homeId: homeId, relative: relative)
    }

    func installScanFrames(
        _ frames: [(id: UUID, jpeg: Data, pose: ScanCameraPose)],
        plan: FloorPlan,
        homeId: UUID
    ) throws {
        let assigned = TextureProjection.assign(photos: frames.map { ($0.id, $0.pose) }, plan: plan)
        guard !assigned.isEmpty else { return }
        var library = repository.textures(homeId: homeId)
        for frame in frames {
            guard let surfaceId = assigned[frame.id],
                  let wall = plan.walls.first(where: { $0.id == surfaceId }),
                  let corners = TextureProjection.suggestCorners(wall: wall, pose: frame.pose) else {
                continue
            }
            let relative = "textures/\(frame.id.uuidString).jpg"
            try writeTextureImage(homeId: homeId, relative: relative, data: frame.jpeg)
            library.photos.removeAll { $0.surfaceId == surfaceId }
            library.photos.append(
                SurfaceTexture(
                    id: frame.id,
                    surfaceId: surfaceId,
                    kind: .wall,
                    imagePath: relative,
                    corners: corners,
                    pose: frame.pose
                )
            )
        }
        try saveTextures(library, homeId: homeId)
    }

    func textureData(homeId: UUID, relative: String) -> Data? {
        repository.textureData(homeId: homeId, relative: relative)
    }

    func writeMedia(homeId: UUID, relative: String, data: Data) throws {
        try repository.writeMedia(homeId: homeId, relative: relative, data: data)
    }

    func mediaData(homeId: UUID, relative: String) -> Data? {
        repository.readMedia(homeId: homeId, relative: relative)
    }

    func removeMedia(homeId: UUID, relative: String) {
        repository.removeMedia(homeId: homeId, relative: relative)
    }

    func mediaFiles(in home: Home) -> [String: Data] {
        var files: [String: Data] = [:]
        for relative in home.rooms.flatMap(\.mediaPaths) where RelativePath.isSafe(relative) {
            if let data = repository.readMedia(homeId: home.id, relative: relative) {
                files[relative] = data
            }
        }
        return files
    }

    func installScanNotes(
        _ notes: [(id: UUID, text: String, columns: [Double], jpeg: Data?)],
        plan: FloorPlan,
        homeId: UUID,
        roomId: UUID
    ) throws {
        guard !notes.isEmpty else { return }
        var annotations: [RoomAnnotation] = []
        for note in notes {
            guard let position = ScanNotePlacement.position(columns: note.columns, plan: plan) else { continue }
            var annotation = RoomAnnotation.note(at: position, text: note.text, id: note.id)
            if let jpeg = note.jpeg {
                let relative = MediaPaths.annotationPhoto(note.id)
                try writeMedia(homeId: homeId, relative: relative, data: jpeg)
                annotation.photo = relative
            }
            annotations.append(annotation)
        }
        guard !annotations.isEmpty else { return }
        try update(homeId: homeId) { home in
            for annotation in annotations {
                home.upsertAnnotation(annotation, in: roomId)
            }
        }
    }

    func appliedTextures(in home: Home) -> [AppliedTexture] {
        repository.textures(homeId: home.id).photos.compactMap { photo in
            guard photo.corners.count == 4, let jpeg = repository.textureData(homeId: home.id, relative: photo.imagePath) else {
                return nil
            }
            return AppliedTexture(surfaceId: photo.surfaceId, jpeg: jpeg, corners: photo.corners)
        }
    }

    func plyFiles(in home: Home) -> [String: Data] {
        var files: [String: Data] = [:]
        for room in home.rooms {
            guard let relative = room.assets.pointCloud,
                  let url = existingFile(homeId: home.id, relative: relative),
                  let data = try? Data(contentsOf: url),
                  !data.isEmpty else { continue }
            files[relative] = data
        }
        return files
    }

    func usdzFiles(in home: Home) -> [String: Data] {
        var files: [String: Data] = [:]
        let paths = home.rooms.compactMap(\.assets.usdz) + [home.structure?.usdz].compactMap { $0 }
        for relative in paths {
            guard let url = existingFile(homeId: home.id, relative: relative) else { continue }
            do {
                files[relative] = try Data(contentsOf: url)
            } catch {
                continue
            }
        }
        return files
    }

    func photogrammetrySite(in home: Home) -> PhotogrammetrySite? {
        guard let data = repository.readMedia(homeId: home.id, relative: PhotogrammetrySite.sidecarName) else {
            return nil
        }
        return try? PhotogrammetrySite.decode(data)
    }

    func photogrammetryMesh(in home: Home) -> PhotogrammetryMesh? {
        guard let site = photogrammetrySite(in: home),
              let data = repository.readMedia(homeId: home.id, relative: site.displayMesh) else {
            return nil
        }
        return try? PhotogrammetryMesh.decodeDisplay(data)
    }

    func importPhotogrammetry(homeId: UUID, request: PhotogrammetryImportRequest) throws -> PhotogrammetrySite {
        let loaded = try PhotogrammetryImport.load(request)
        let display = loaded.mesh.display()
        try repository.writeMedia(homeId: homeId, relative: "photogrammetry/display.json", data: try display.encodeDisplay())
        for file in loaded.originalFiles {
            let leaf = (file.path as NSString).lastPathComponent
            guard RelativePath.isSafe("photogrammetry/original/\(leaf)") else { continue }
            try repository.writeMedia(homeId: homeId, relative: "photogrammetry/original/\(leaf)", data: file.data)
        }
        if let ortho = loaded.orthophoto {
            try repository.writeMedia(homeId: homeId, relative: "photogrammetry/orthophoto.tif", data: ortho.image)
        }
        guard let home = home(id: homeId) else { throw HomeRepositoryError.missingHome(homeId) }
        let origin = homeOrigin(home)
        let alignedMesh = loaded.mesh
        let exterior = exteriorMesh(in: home).map { mesh in
            home.exterior.map { mesh.transformed(by: $0.rigid) } ?? mesh
        }
        let guess = PhotogrammetryAlign.auto(
            mesh: alignedMesh,
            exterior: exterior,
            indoorFootprint: ExteriorAlign.indoorFootprint(for: home),
            georeference: loaded.georeference,
            homeOrigin: origin
        )
        var site = PhotogrammetrySite(
            sourceName: loaded.mesh.sourceName,
            format: loaded.mesh.format,
            transform: SimilarityYawRecord(guess.transform),
            method: guess.method,
            errorMeters: guess.errorMeters,
            georeference: loaded.georeference,
            orthophoto: loaded.orthophoto == nil ? nil : "photogrammetry/orthophoto.tif",
            vertexCount: loaded.mesh.vertexCount,
            triangleCount: loaded.mesh.triangleCount,
            splatCloudOnly: loaded.mesh.splatCloudOnly,
            summary: [loaded.georeference?.summary, guess.summary].compactMap { $0 }.joined(separator: " ")
        )
        if loaded.mesh.splatCloudOnly {
            site.summary += " Gaussian splat files are drawn as a coloured point cloud. Full splat rendering is not in this version."
        }
        try repository.writeMedia(homeId: homeId, relative: PhotogrammetrySite.sidecarName, data: try site.encode())
        try update(homeId: homeId) { _ in }
        return site
    }

    func savePhotogrammetry(_ site: PhotogrammetrySite, homeId: UUID) throws {
        try repository.writeMedia(homeId: homeId, relative: PhotogrammetrySite.sidecarName, data: try site.encode())
        try update(homeId: homeId) { _ in }
    }

    func removePhotogrammetry(homeId: UUID) {
        repository.removeMedia(homeId: homeId, relative: PhotogrammetrySite.sidecarName)
        repository.removeMedia(homeId: homeId, relative: "photogrammetry/display.json")
        repository.removeMedia(homeId: homeId, relative: "photogrammetry/orthophoto.tif")
        try? update(homeId: homeId) { _ in }
    }

    func homeOrigin(_ home: Home) -> Georeference? {
        let samples = (home.exterior?.textures ?? []).compactMap(\.metadata).filter { record in
            record.latitude != nil && record.longitude != nil
        }
        guard !samples.isEmpty else { return nil }
        let latitude = samples.compactMap(\.latitude).reduce(0, +) / Double(samples.count)
        let longitude = samples.compactMap(\.longitude).reduce(0, +) / Double(samples.count)
        return Georeference(latitude: latitude, longitude: longitude, headingDegrees: 0)
    }

    func structureModelURL(in home: Home) -> URL? {
        existingFile(homeId: home.id, relative: home.structure?.usdz)
    }

    func roomModelURL(in home: Home, room: Room) -> URL? {
        existingFile(homeId: home.id, relative: room.assets.usdz)
    }

    private func replaceVisibleHome(_ home: Home) {
        if let index = homes.firstIndex(where: { $0.id == home.id }) {
            homes[index] = home
        } else {
            homes.append(home)
        }
    }

    private func refresh() {
        homes = repository.homes.compactMap { home in
            guard !hiddenHomeIDs.contains(home.id) else { return nil }
            guard let hidden = hiddenRooms[home.id], !hidden.isEmpty else { return home }
            var visible = home
            for roomId in hidden {
                visible.deleteRoom(id: roomId)
                if visible.structure?.roomIds.contains(roomId) == true {
                    visible.structure = nil
                }
            }
            return visible
        }
        warnings = repository.warnings + checkpoints.warnings
    }
}

enum SampleBundle {
    static func usdzData() -> Data? {
        let bundle = Bundle.main
        let urls = [
            bundle.url(forResource: "SampleApartment", withExtension: "usdz", subdirectory: "Resources"),
            bundle.url(forResource: "SampleApartment", withExtension: "usdz")
        ]
        for url in urls.compactMap({ $0 }) {
            if let data = try? Data(contentsOf: url) {
                return data
            }
        }
        return nil
    }
}
