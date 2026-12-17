import Foundation

public enum HomeRepositoryError: Error, Equatable, Sendable {
    case missingHome(UUID)
    case missingRoom(UUID)
    case unsafePath(String)
    case unreadable(String)
}

/// One captured room ready to land in a home. `id` is reused from a checkpoint when it is free.
public struct CapturedRoomDraft: Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var floor: Int?
    public var floorPlan: FloorPlan
    public var capturedJSON: Data?
    public var usdz: Data?
    /// Coloured `pointcloud.ply` bytes. Nil when the scan did not capture a cloud.
    public var pointCloud: Data?
    public var createdAt: Date?

    public init(
        id: UUID,
        name: String,
        floor: Int?,
        floorPlan: FloorPlan,
        capturedJSON: Data?,
        usdz: Data?,
        pointCloud: Data? = nil,
        createdAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.floor = floor
        self.floorPlan = floorPlan
        self.capturedJSON = capturedJSON
        self.usdz = usdz
        self.pointCloud = pointCloud
        self.createdAt = createdAt
    }
}

extension HomeRepositoryError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .missingHome:
            return "That home is no longer on this device."
        case .missingRoom:
            return "That room is no longer on this device."
        case .unsafePath(let path):
            return "Refused to use the path \(path)."
        case .unreadable(let name):
            return "Could not read \(name)."
        }
    }
}

/// On-device homes. Each home is a folder of `home.json` plus USDZ and CapturedRoom sidecars.
public final class HomeRepository {
    public let root: URL
    public private(set) var homes: [Home] = []
    public private(set) var warnings: [String] = []

    private let fileManager: FileManager

    public init(root: URL, fileManager: FileManager = .default) throws {
        self.root = root
        self.fileManager = fileManager
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try reload()
    }

    public func reload() throws {
        let entries = try fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        var loaded: [Home] = []
        var notes: [String] = []
        for entry in entries {
            guard isDirectory(entry) else { continue }
            let manifest = entry.appendingPathComponent("home.json")
            guard fileManager.fileExists(atPath: manifest.path) else { continue }
            do {
                let data = try Data(contentsOf: manifest)
                let document = try HomeLayoutDocument.decode(data)
                loaded.append(document.home)
            } catch {
                notes.append("Skipped \(entry.lastPathComponent): \(error.localizedDescription)")
            }
        }
        homes = loaded.sorted { $0.updatedAt > $1.updatedAt }
        warnings = notes
    }

    @discardableResult
    public func createHome(named name: String, now: Date = Date()) throws -> Home {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let home = Home(
            id: UUID(),
            name: trimmed.isEmpty ? "Untitled home" : trimmed,
            createdAt: now,
            updatedAt: now,
            rooms: [],
            pins: [],
            structure: nil
        )
        return try save(home, touch: false)
    }

    @discardableResult
    public func save(_ home: Home, touch: Bool = true, now: Date = Date()) throws -> Home {
        var stored = home
        if touch {
            stored.updatedAt = now
        }
        let folder = folderURL(for: stored.id)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try HomeLayoutDocument(home: stored).encode()
        try AtomicFile.write(data, to: folder.appendingPathComponent("home.json"), fileManager: fileManager)
        if let index = homes.firstIndex(where: { $0.id == stored.id }) {
            homes[index] = stored
        } else {
            homes.append(stored)
        }
        homes.sort { $0.updatedAt > $1.updatedAt }
        return stored
    }

    public func deleteHome(id: UUID) throws {
        let folder = folderURL(for: id)
        if fileManager.fileExists(atPath: folder.path) {
            try fileManager.removeItem(at: folder)
        }
        homes.removeAll { $0.id == id }
    }

    public func fileURL(homeId: UUID, relative: String) throws -> URL {
        guard let url = RelativePath.resolve(homeDirectory: folderURL(for: homeId), relative: relative) else {
            throw HomeRepositoryError.unsafePath(relative)
        }
        return url
    }

    @discardableResult
    public func addRoom(
        homeId: UUID,
        name: String,
        floorPlan: FloorPlan,
        capturedJSON: Data?,
        usdz: Data?,
        floor: Int? = nil,
        now: Date = Date()
    ) throws -> Home {
        try addRooms(
            homeId: homeId,
            drafts: [
                CapturedRoomDraft(
                    id: UUID(),
                    name: name,
                    floor: floor,
                    floorPlan: floorPlan,
                    capturedJSON: capturedJSON,
                    usdz: usdz,
                    createdAt: now
                )
            ],
            now: now
        )
    }

    /// Adds every draft, then writes `home.json` once. A draft id is kept when the home
    /// does not already use it, so a resumed checkpoint can save the same room id.
    @discardableResult
    public func addRooms(
        homeId: UUID,
        drafts: [CapturedRoomDraft],
        now: Date = Date()
    ) throws -> Home {
        guard var home = homes.first(where: { $0.id == homeId }) else {
            throw HomeRepositoryError.missingHome(homeId)
        }
        for draft in drafts {
            // A retried save keeps the checkpoint id instead of writing a second copy.
            if home.rooms.contains(where: { $0.id == draft.id }) { continue }
            let roomId = draft.id
            var assets = RoomAssets()
            if let capturedJSON = draft.capturedJSON {
                let relative = "rooms/\(roomId.uuidString).captured.json"
                try write(capturedJSON, homeId: homeId, relative: relative)
                assets.capturedRoom = relative
            }
            if let usdz = draft.usdz {
                let relative = "rooms/\(roomId.uuidString).usdz"
                try write(usdz, homeId: homeId, relative: relative)
                assets.usdz = relative
            }
            if let pointCloud = draft.pointCloud, !pointCloud.isEmpty {
                let relative = "rooms/\(roomId.uuidString).ply"
                try write(pointCloud, homeId: homeId, relative: relative)
                assets.pointCloud = relative
            }
            let trimmed = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            home.rooms.append(Room(
                id: roomId,
                name: trimmed.isEmpty ? "Room" : trimmed,
                createdAt: draft.createdAt ?? now,
                floorPlan: draft.floorPlan,
                assets: assets,
                floor: draft.floor
            ))
        }
        return try save(home, now: now)
    }

    @discardableResult
    public func deleteRoom(homeId: UUID, roomId: UUID, now: Date = Date()) throws -> Home {
        guard var home = homes.first(where: { $0.id == homeId }) else {
            throw HomeRepositoryError.missingHome(homeId)
        }
        if let room = home.room(id: roomId) {
            for relative in room.mediaPaths {
                do {
                    try removeFile(homeId: homeId, relative: relative)
                } catch {
                    continue
                }
            }
            for relative in [room.assets.usdz, room.assets.capturedRoom, room.assets.pointCloud].compactMap({ $0 }) {
                do {
                    try removeFile(homeId: homeId, relative: relative)
                } catch {
                    continue
                }
            }
            removeTextures(homeId: homeId, surfaceIDs: surfaceIDs(in: room.floorPlan))
        }
        let structureIncludedRoom = home.structure?.roomIds.contains(roomId) == true
        home.deleteRoom(id: roomId)
        if structureIncludedRoom {
            clearStructureFiles(homeId: homeId)
            home.structure = nil
        }
        if var map = home.worldMap {
            map.roomIds.removeAll { $0 == roomId }
            if map.anchorRoomId == roomId {
                map.anchorRoomId = map.roomIds.first
            }
            if map.roomIds.isEmpty {
                try? removeFile(homeId: homeId, relative: map.file)
                home.worldMap = nil
            } else {
                home.worldMap = map
            }
        }
        return try save(home, now: now)
    }

    @discardableResult
    public func attachStructure(
        homeId: UUID,
        capturedJSON: Data,
        usdz: Data,
        overview: FloorPlan,
        roomIds: [UUID],
        coordinatesAreUnified: Bool = false,
        placements: [RoomPlacement]? = nil,
        overlaps: [RoomOverlap]? = nil,
        shellWasRebuilt: Bool = false,
        now: Date = Date()
    ) throws -> Home {
        guard var home = homes.first(where: { $0.id == homeId }) else {
            throw HomeRepositoryError.missingHome(homeId)
        }
        let jsonRelative = "structure.captured.json"
        try write(capturedJSON, homeId: homeId, relative: jsonRelative)
        let usdzRelative = "structure.usdz"
        if shellWasRebuilt {
            try? removeFile(homeId: homeId, relative: usdzRelative)
        } else {
            try write(usdz, homeId: homeId, relative: usdzRelative)
        }
        home.structure = StructureLink(
            builtAt: now,
            roomIds: roomIds,
            coordinatesAreUnified: coordinatesAreUnified,
            usdz: shellWasRebuilt ? nil : usdzRelative,
            capturedStructure: jsonRelative,
            overviewFloorPlan: overview,
            placements: placements,
            overlaps: overlaps,
            shellWasRebuilt: shellWasRebuilt ? true : nil
        )
        return try save(home, now: now)
    }

    /// Writes the archived ARWorldMap and records which rooms share its coordinate space.
    /// Floor, furniture, viewpoints, plates, and pins are left as they are.
    @discardableResult
    public func writeWorldMap(
        homeId: UUID,
        data: Data,
        roomIds: [UUID],
        anchorRoomId: UUID?,
        now: Date = Date()
    ) throws -> Home {
        guard var home = homes.first(where: { $0.id == homeId }) else {
            throw HomeRepositoryError.missingHome(homeId)
        }
        let relative = home.worldMap?.file ?? ScanWorldMap.relativePath
        try write(data, homeId: homeId, relative: relative)
        let anchor = anchorRoomId ?? roomIds.first
        home.worldMap = ScanWorldMap(file: relative, savedAt: now, roomIds: roomIds, anchorRoomId: anchor)
        return try save(home, now: now)
    }

    public func worldMapData(in home: Home) -> Data? {
        guard let relative = home.worldMap?.file else { return nil }
        return textureData(homeId: home.id, relative: relative)
    }

    /// Drops a room from the saved map after a rescan that did not lock onto it.
    /// The map file stays while any listed room remains.
    @discardableResult
    public func updateWorldMapMembership(
        homeId: UUID,
        roomIds: [UUID],
        anchorRoomId: UUID?,
        now: Date = Date()
    ) throws -> Home {
        guard var home = homes.first(where: { $0.id == homeId }) else {
            throw HomeRepositoryError.missingHome(homeId)
        }
        guard var map = home.worldMap else { return home }
        map.roomIds = roomIds
        map.anchorRoomId = anchorRoomId ?? roomIds.first
        map.savedAt = now
        if roomIds.isEmpty {
            try? removeFile(homeId: homeId, relative: map.file)
            home.worldMap = nil
        } else {
            home.worldMap = map
        }
        return try save(home, now: now)
    }

    /// Rewrites placements after a manual nudge or a doorway fallback.
    /// Room floors, furniture, viewpoints, plates, and pins stay in scan space.
    @discardableResult
    public func updateAlignment(
        homeId: UUID,
        placements: [RoomPlacement],
        overlaps: [RoomOverlap],
        coordinatesAreUnified: Bool,
        shellWasRebuilt: Bool,
        overview: FloorPlan?,
        roomIds: [UUID],
        now: Date = Date()
    ) throws -> Home {
        guard var home = homes.first(where: { $0.id == homeId }) else {
            throw HomeRepositoryError.missingHome(homeId)
        }
        if shellWasRebuilt {
            clearStructureFiles(homeId: homeId)
        }
        let previous = home.structure
        home.structure = StructureLink(
            builtAt: now,
            roomIds: roomIds,
            coordinatesAreUnified: coordinatesAreUnified,
            usdz: shellWasRebuilt ? nil : previous?.usdz,
            capturedStructure: shellWasRebuilt ? nil : previous?.capturedStructure,
            overviewFloorPlan: overview ?? previous?.overviewFloorPlan,
            placements: placements.isEmpty ? nil : placements,
            overlaps: overlaps.isEmpty ? nil : overlaps,
            shellWasRebuilt: shellWasRebuilt ? true : nil
        )
        return try save(home, now: now)
    }

    /// Replaces one room's measured plan and sidecars. The room id, name, and pins stay.
    /// A merged floor that included the room is cleared, because the shell no longer matches.
    @discardableResult
    public func replaceRoom(
        homeId: UUID,
        roomId: UUID,
        floorPlan: FloorPlan,
        capturedJSON: Data?,
        usdz: Data?,
        pointCloud: Data? = nil,
        now: Date = Date()
    ) throws -> Home {
        guard var home = homes.first(where: { $0.id == homeId }) else {
            throw HomeRepositoryError.missingHome(homeId)
        }
        guard let index = home.rooms.firstIndex(where: { $0.id == roomId }) else {
            throw HomeRepositoryError.missingRoom(roomId)
        }
        var room = home.rooms[index]
        var assets = room.assets
        if let capturedJSON {
            let relative = assets.capturedRoom ?? "rooms/\(roomId.uuidString).captured.json"
            try write(capturedJSON, homeId: homeId, relative: relative)
            assets.capturedRoom = relative
        }
        if let usdz {
            let relative = assets.usdz ?? "rooms/\(roomId.uuidString).usdz"
            try write(usdz, homeId: homeId, relative: relative)
            assets.usdz = relative
        }
        if let pointCloud, !pointCloud.isEmpty {
            let relative = assets.pointCloud ?? "rooms/\(roomId.uuidString).ply"
            try write(pointCloud, homeId: homeId, relative: relative)
            assets.pointCloud = relative
        } else if let existing = assets.pointCloud {
            try? removeFile(homeId: homeId, relative: existing)
            assets.pointCloud = nil
        }
        room.floorPlan = floorPlan
        room.assets = assets
        let objectIDs = Set(floorPlan.objects.map(\.id))
        room.placedFurniture = room.placedFurniture.filter { item in
            guard let replaced = item.replacesObjectId else { return true }
            return objectIDs.contains(replaced)
        }
        home.rooms[index] = room
        if home.structure?.roomIds.contains(roomId) == true {
            clearStructureFiles(homeId: homeId)
            home.structure = nil
        }
        return try save(home, now: now)
    }

    public func textures(homeId: UUID) -> TextureLibrary {
        let relative = "textures.json"
        guard let url = try? fileURL(homeId: homeId, relative: relative),
              fileManager.fileExists(atPath: url.path) else {
            return .empty
        }
        do {
            let data = try Data(contentsOf: url)
            return try TextureLibrary.decode(data)
        } catch {
            return .empty
        }
    }

    public func saveTextures(_ library: TextureLibrary, homeId: UUID) throws {
        let data = try library.encode()
        try write(data, homeId: homeId, relative: "textures.json")
    }

    public func writeTextureImage(homeId: UUID, relative: String, data: Data) throws {
        try write(data, homeId: homeId, relative: relative)
    }

    public func writeMedia(homeId: UUID, relative: String, data: Data) throws {
        try write(data, homeId: homeId, relative: relative)
    }

    public func readMedia(homeId: UUID, relative: String) -> Data? {
        guard let url = try? fileURL(homeId: homeId, relative: relative),
              fileManager.fileExists(atPath: url.path) else {
            return nil
        }
        return try? Data(contentsOf: url)
    }

    public func removeMedia(homeId: UUID, relative: String) {
        do {
            try removeFile(homeId: homeId, relative: relative)
        } catch {
            return
        }
    }

    public func removeTextureFile(homeId: UUID, relative: String) {
        do {
            try removeFile(homeId: homeId, relative: relative)
        } catch {
            return
        }
    }

    public func textureData(homeId: UUID, relative: String) -> Data? {
        guard let url = try? fileURL(homeId: homeId, relative: relative),
              fileManager.fileExists(atPath: url.path) else {
            return nil
        }
        return try? Data(contentsOf: url)
    }

    public func capturedPayloads(in home: Home) throws -> [(room: Room, data: Data)] {
        var payloads: [(Room, Data)] = []
        for room in home.rooms {
            guard let relative = room.assets.capturedRoom else { continue }
            let url = try fileURL(homeId: home.id, relative: relative)
            guard fileManager.fileExists(atPath: url.path) else {
                throw HomeRepositoryError.unreadable(room.name)
            }
            payloads.append((room, try Data(contentsOf: url)))
        }
        return payloads
    }

    /// Installs the bundled sample once. A second call returns the copy already on disk.
    @discardableResult
    public func installSampleApartment(usdz: Data?) throws -> Home {
        if let existing = homes.first(where: { $0.id == SampleApartment.homeID }) {
            if let usdz, let relative = existing.structure?.usdz {
                let url = try fileURL(homeId: existing.id, relative: relative)
                if !fileManager.fileExists(atPath: url.path) {
                    try write(usdz, homeId: existing.id, relative: relative)
                }
            }
            return existing
        }
        var home = SampleApartment.make()
        if usdz == nil {
            home.structure?.usdz = nil
        }
        let stored = try save(home, touch: false)
        if let usdz, let relative = stored.structure?.usdz {
            try write(usdz, homeId: stored.id, relative: relative)
        }
        return homes.first(where: { $0.id == stored.id }) ?? stored
    }

    public func exportLayoutFile(for home: Home) throws -> URL {
        let data = try HomeLayoutDocument(home: home).encode()
        var name = home.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = "Home" }
        name = name.replacingOccurrences(of: "/", with: "-")
        let url = fileManager.temporaryDirectory.appendingPathComponent("\(name).roomscan.json")
        try AtomicFile.write(data, to: url, fileManager: fileManager)
        return url
    }

    private func isDirectory(_ url: URL) -> Bool {
        if let value = try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory {
            return value
        }
        var isDirectory = ObjCBool(false)
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private func folderURL(for homeId: UUID) -> URL {
        root.appendingPathComponent(homeId.uuidString, isDirectory: true)
    }

    private func write(_ data: Data, homeId: UUID, relative: String) throws {
        let url = try fileURL(homeId: homeId, relative: relative)
        try AtomicFile.write(data, to: url, fileManager: fileManager)
    }

    private func surfaceIDs(in plan: FloorPlan) -> Set<UUID> {
        Set(plan.walls.map(\.id) + plan.floors.map(\.id))
    }

    private func removeTextures(homeId: UUID, surfaceIDs: Set<UUID>) {
        guard !surfaceIDs.isEmpty else { return }
        let library = textures(homeId: homeId)
        let removed = library.photos.filter { surfaceIDs.contains($0.surfaceId) }
        guard !removed.isEmpty else { return }
        for photo in removed {
            do {
                try removeFile(homeId: homeId, relative: photo.imagePath)
            } catch {
                continue
            }
        }
        let kept = TextureLibrary(photos: library.photos.filter { !surfaceIDs.contains($0.surfaceId) })
        do {
            try saveTextures(kept, homeId: homeId)
        } catch {
            return
        }
    }

    private func clearStructureFiles(homeId: UUID) {
        for relative in ["structure.usdz", "structure.captured.json"] {
            do {
                try removeFile(homeId: homeId, relative: relative)
            } catch {
                continue
            }
        }
    }

    private func removeFile(homeId: UUID, relative: String) throws {
        let url = try fileURL(homeId: homeId, relative: relative)
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }
}
