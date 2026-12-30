import Foundation
import RoomScanCore

@MainActor
enum HomeExportActions {
    static func packages(for home: Home, store: HomeStore) throws -> [ScanPackage] {
        try HomeExport.packages(
            for: home,
            usdzFiles: store.usdzFiles(in: home),
            textures: store.appliedTextures(in: home),
            media: store.mediaFiles(in: home),
            exteriorMesh: store.exteriorMesh(in: home),
            exteriorTextures: store.appliedExteriorTextures(in: home),
            underlayJPEG: store.underlayJPEG(in: home),
            photogrammetry: store.photogrammetryMesh(in: home),
            photogrammetryTransform: store.photogrammetrySite(in: home)?.transform.similarity ?? .identity,
            includePhotogrammetryInGLB: PhotogrammetryPreference.includeInHAGLB()
        ).map { package in
            package.withPlates(plates(for: package))
        }
    }

    /// Plates belong to a room folder. A whole-home package stays layout and model only.
    private static func plates(for package: ScanPackage) -> [HomeScannerFile] {
        guard let document = try? HomeLayoutDocument.decode(package.layoutJSON),
              document.home.rooms.count == 1,
              let room = document.home.rooms.first else {
            return []
        }
        let images = PlateRenderer.render(room: room, pins: document.home.pins)
        return (try? PlateCatalog.files(for: room, pins: document.home.pins, images: images)) ?? []
    }

    static func zipURL(for home: Home, store: HomeStore) throws -> URL {
        let data = try HomeExport.zip(
            for: home,
            usdzFiles: store.usdzFiles(in: home),
            textures: store.appliedTextures(in: home),
            media: store.mediaFiles(in: home),
            plyFiles: store.plyFiles(in: home),
            exteriorMesh: store.exteriorMesh(in: home),
            exteriorTextures: store.appliedExteriorTextures(in: home),
            underlayJPEG: store.underlayJPEG(in: home),
            photogrammetry: store.photogrammetryMesh(in: home),
            photogrammetryTransform: store.photogrammetrySite(in: home)?.transform.similarity ?? .identity,
            includePhotogrammetryInGLB: PhotogrammetryPreference.includeInHAGLB()
        )
        var name = home.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = "Home" }
        name = name.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).roomscan.zip")
        try data.write(to: url, options: .atomic)
        return url
    }

    static func send(_ home: Home, store: HomeStore, client: HomeAssistantClient) async throws -> [HomeScannerUploadReceipt] {
        let packages = try packages(for: home, store: store)
        var receipts: [HomeScannerUploadReceipt] = []
        for package in packages {
            let receipt = try await client.upload(slug: package.slug, files: package.files)
            receipts.append(receipt)
        }
        return receipts
    }

    static func glbURL(for home: Home, store: HomeStore, roomID: UUID?) throws -> URL {
        let packages = try HomeExport.packages(
            for: home,
            usdzFiles: store.usdzFiles(in: home),
            textures: store.appliedTextures(in: home),
            media: store.mediaFiles(in: home),
            exteriorMesh: store.exteriorMesh(in: home),
            exteriorTextures: store.appliedExteriorTextures(in: home),
            underlayJPEG: store.underlayJPEG(in: home),
            photogrammetry: store.photogrammetryMesh(in: home),
            photogrammetryTransform: store.photogrammetrySite(in: home)?.transform.similarity ?? .identity,
            includePhotogrammetryInGLB: PhotogrammetryPreference.includeInHAGLB()
        )
        let package: ScanPackage
        if let roomID {
            guard let match = packages.first(where: { $0.slug == roomID.uuidString }) else {
                throw HomeRepositoryError.missingRoom(roomID)
            }
            package = match
        } else {
            guard let first = packages.first else {
                throw HomeRepositoryError.missingHome(home.id)
            }
            package = first
        }
        return try writeTemporary(package.modelGLB, name: fileName(package.title, ext: "glb"))
    }

    /// One room shares `pointcloud.ply`. Several rooms share a zip of named clouds.
    static func pointCloudURL(for home: Home, store: HomeStore, roomID: UUID?) throws -> URL? {
        let rooms: [Room]
        if let roomID {
            guard let room = home.room(id: roomID) else { return nil }
            rooms = [room]
        } else {
            rooms = home.rooms
        }
        var entries: [(path: String, data: Data)] = []
        for room in rooms {
            guard let relative = room.assets.pointCloud,
                  let url = store.existingFile(homeId: home.id, relative: relative),
                  let data = try? Data(contentsOf: url),
                  !data.isEmpty else { continue }
            entries.append((fileName(room.name, ext: "ply"), data))
        }
        if entries.isEmpty { return nil }
        if entries.count == 1 {
            return try writeTemporary(entries[0].data, name: "pointcloud.ply")
        }
        return try writeTemporary(StoredZip.archive(files: entries), name: "pointclouds.zip")
    }

    private static func writeTemporary(_ data: Data, name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return url
    }

    private static func fileName(_ title: String, ext: String) -> String {
        var name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = "Room" }
        name = name.replacingOccurrences(of: "/", with: "-")
        return "\(name).\(ext)"
    }
}
