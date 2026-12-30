import Foundation

/// Local-only drone photogrammetry stored beside the home, never in `layout.json`.
public struct PhotogrammetrySite: Codable, Equatable, Sendable {
    public static let sidecarName = "photogrammetry.json"
    public static let folderName = "photogrammetry"

    public var importedAt: Date
    public var sourceName: String
    public var format: PhotogrammetryFormat
    public var transform: SimilarityYawRecord
    public var method: PhotogrammetryAlignMethod
    public var errorMeters: Double
    public var georeference: PhotogrammetryGeoreference?
    public var displayMesh: String
    public var originalFolder: String
    public var orthophoto: String?
    public var vertexCount: Int
    public var triangleCount: Int
    public var splatCloudOnly: Bool
    public var summary: String

    public init(
        importedAt: Date = Date(),
        sourceName: String,
        format: PhotogrammetryFormat,
        transform: SimilarityYawRecord = .identity,
        method: PhotogrammetryAlignMethod = .manual,
        errorMeters: Double = 0,
        georeference: PhotogrammetryGeoreference? = nil,
        displayMesh: String = "photogrammetry/display.json",
        originalFolder: String = "photogrammetry/original",
        orthophoto: String? = nil,
        vertexCount: Int = 0,
        triangleCount: Int = 0,
        splatCloudOnly: Bool = false,
        summary: String = ""
    ) {
        self.importedAt = importedAt
        self.sourceName = sourceName
        self.format = format
        self.transform = transform
        self.method = method
        self.errorMeters = errorMeters
        self.georeference = georeference
        self.displayMesh = displayMesh
        self.originalFolder = originalFolder
        self.orthophoto = orthophoto
        self.vertexCount = vertexCount
        self.triangleCount = triangleCount
        self.splatCloudOnly = splatCloudOnly
        self.summary = summary
    }

    public var errorCentimeters: Double { errorMeters * 100 }

    public func encode() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> PhotogrammetrySite {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(PhotogrammetrySite.self, from: data)
    }
}

/// Paths that must stay inside the home folder and out of every share or upload.
public enum PhotogrammetryPrivacy {
    public static func isPrivatePath(_ path: String) -> Bool {
        let lowered = path.lowercased()
        return lowered == PhotogrammetrySite.sidecarName
            || lowered.hasPrefix(PhotogrammetrySite.folderName + "/")
            || lowered.contains("/\(PhotogrammetrySite.folderName)/")
            || lowered.hasSuffix(".photogrammetry.glb")
    }

    /// Home Assistant and the share zip keep the measured rooms. The drone mesh stays on the phone
    /// unless Settings turns on "Use photogrammetry in the Home Assistant GLB".
    public static func strippedHome(_ home: Home) -> Home {
        home
    }
}
