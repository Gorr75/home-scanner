import Foundation

public enum OutdoorCheckpointPhase: String, Codable, Sendable, Equatable {
    case scanning
    case interrupted
    case saved
    case discarded
}

/// One mesh-anchor chunk written while the outdoor walk is still open.
public struct OutdoorCheckpointChunk: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    /// Path relative to the checkpoint folder, for example `chunks/<id>.mesh.json`.
    public var mesh: String

    public init(id: UUID, mesh: String) {
        self.id = id
        self.mesh = mesh
    }
}

/// Crash-safe outdoor scan. Mesh chunks and an optional world map sit beside this manifest.
public struct OutdoorCheckpoint: Codable, Equatable, Sendable, Identifiable {
    public static let formatIdentifier = "roomscan.outdoor.checkpoint"
    public static let currentVersion = 1
    public static let worldMapFilename = "worldmap.arworldmap"

    public var format: String
    public var version: Int
    public var id: UUID
    public var homeId: UUID
    public var phase: OutdoorCheckpointPhase
    public var startedAt: Date
    public var updatedAt: Date
    public var chunks: [OutdoorCheckpointChunk]
    public var worldMap: String?
    public var sharesHomeMap: Bool
    public var pointCloud: String?

    public init(
        id: UUID,
        homeId: UUID,
        phase: OutdoorCheckpointPhase,
        startedAt: Date,
        updatedAt: Date,
        chunks: [OutdoorCheckpointChunk] = [],
        worldMap: String? = nil,
        sharesHomeMap: Bool = false,
        pointCloud: String? = nil
    ) {
        format = Self.formatIdentifier
        version = Self.currentVersion
        self.id = id
        self.homeId = homeId
        self.phase = phase
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.chunks = chunks
        self.worldMap = worldMap
        self.sharesHomeMap = sharesHomeMap
        self.pointCloud = pointCloud
    }

    public var needsRecovery: Bool {
        switch phase {
        case .scanning, .interrupted:
            return !chunks.isEmpty || worldMap != nil
        case .saved, .discarded:
            return false
        }
    }

    public func encode() throws -> Data {
        try ScanJSON.encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> OutdoorCheckpoint {
        let checkpoint = try ScanJSON.decoder.decode(OutdoorCheckpoint.self, from: data)
        guard checkpoint.format == formatIdentifier else {
            throw ScanCheckpointError.unknownFormat(checkpoint.format)
        }
        guard checkpoint.version == currentVersion else {
            throw ScanCheckpointError.unsupportedVersion(checkpoint.version)
        }
        return checkpoint
    }
}

public struct OutdoorRecoveryOffer: Equatable, Sendable, Identifiable {
    public var checkpoint: OutdoorCheckpoint
    public var homeName: String?
    public var summary: String

    public var id: UUID { checkpoint.id }

    public init(checkpoint: OutdoorCheckpoint, homeName: String?, summary: String) {
        self.checkpoint = checkpoint
        self.homeName = homeName
        self.summary = summary
    }
}

/// On-device outdoor checkpoints, beside the indoor scan checkpoints.
public final class OutdoorCheckpointStore {
    public let root: URL
    public private(set) var warnings: [String] = []
    private let fileManager: FileManager

    public init(root: URL, fileManager: FileManager = .default) throws {
        self.root = root
        self.fileManager = fileManager
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
    }

    public func loadAll() -> [OutdoorCheckpoint] {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            warnings = []
            return []
        }
        var loaded: [OutdoorCheckpoint] = []
        var notes: [String] = []
        for entry in entries {
            let manifest = entry.appendingPathComponent("checkpoint.json")
            guard fileManager.fileExists(atPath: manifest.path) else { continue }
            do {
                loaded.append(try OutdoorCheckpoint.decode(try Data(contentsOf: manifest)))
            } catch {
                notes.append("Skipped outdoor scan \(entry.lastPathComponent): \(error.localizedDescription)")
            }
        }
        warnings = notes
        return loaded.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func recoveryOffer(homeName: (UUID) -> String?, ignoring activeID: UUID? = nil) -> OutdoorRecoveryOffer? {
        let candidates = loadAll()
            .filter { $0.id != activeID && $0.needsRecovery }
            .sorted { $0.updatedAt > $1.updatedAt }
        guard let latest = candidates.first else { return nil }
        let name = homeName(latest.homeId)
        let summary: String
        if let name {
            summary = "An outdoor scan of \(name) was still open. \(latest.chunks.count) mesh chunks are on this iPhone."
        } else {
            summary = "An outdoor scan was interrupted, and that home is no longer on this iPhone."
        }
        return OutdoorRecoveryOffer(checkpoint: latest, homeName: name, summary: summary)
    }

    @discardableResult
    public func save(_ checkpoint: OutdoorCheckpoint, payloads: [String: Data] = [:]) throws -> OutdoorCheckpoint {
        for (relative, data) in payloads {
            try writePayload(checkpoint.id, relative: relative, data: data)
        }
        let url = folderURL(checkpoint.id).appendingPathComponent("checkpoint.json")
        try AtomicFile.write(try checkpoint.encode(), to: url, fileManager: fileManager)
        return checkpoint
    }

    public func writePayload(_ id: UUID, relative: String, data: Data) throws {
        guard let url = fileURL(id, relative: relative) else {
            throw ScanCheckpointError.unsafePath(relative)
        }
        try AtomicFile.write(data, to: url, fileManager: fileManager)
    }

    public func data(_ id: UUID, relative: String) throws -> Data {
        guard let url = fileURL(id, relative: relative) else {
            throw ScanCheckpointError.unsafePath(relative)
        }
        return try Data(contentsOf: url)
    }

    public func assembledMesh(_ checkpoint: OutdoorCheckpoint) -> SiteMesh {
        var mesh = SiteMesh.empty
        for chunk in checkpoint.chunks {
            guard let data = try? data(checkpoint.id, relative: chunk.mesh),
                  let part = try? SiteMesh.decode(data) else { continue }
            mesh = mesh.appending(part)
        }
        return mesh
    }

    public func discard(_ id: UUID) throws {
        let folder = folderURL(id)
        if fileManager.fileExists(atPath: folder.path) {
            try fileManager.removeItem(at: folder)
        }
    }

    private func folderURL(_ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func fileURL(_ id: UUID, relative: String) -> URL? {
        RelativePath.resolve(homeDirectory: folderURL(id), relative: relative)
    }
}
