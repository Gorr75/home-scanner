import Foundation

public enum PhotogrammetryImportError: Error, Equatable, Sendable {
    case empty
    case unsupported(String)
    case malformed(String)
}

extension PhotogrammetryImportError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .empty:
            return "That file has no mesh or point cloud."
        case .unsupported(let name):
            return "Home Scanner cannot read \(name)."
        case .malformed(let reason):
            return reason
        }
    }
}

/// Files picker payload: one model, an optional zip of companions, and an optional orthophoto.
public struct PhotogrammetryImportRequest: Sendable {
    public var modelName: String
    public var modelData: Data
    public var companions: [String: Data]
    public var orthophotoName: String?
    public var orthophotoData: Data?

    public init(
        modelName: String,
        modelData: Data,
        companions: [String: Data] = [:],
        orthophotoName: String? = nil,
        orthophotoData: Data? = nil
    ) {
        self.modelName = modelName
        self.modelData = modelData
        self.companions = companions
        self.orthophotoName = orthophotoName
        self.orthophotoData = orthophotoData
    }
}

public struct PhotogrammetryImportResult: Sendable {
    public var mesh: PhotogrammetryMesh
    public var georeference: PhotogrammetryGeoreference?
    public var orthophoto: PhotogrammetryOrthophoto?
    public var originalFiles: [(path: String, data: Data)]

    public init(
        mesh: PhotogrammetryMesh,
        georeference: PhotogrammetryGeoreference?,
        orthophoto: PhotogrammetryOrthophoto?,
        originalFiles: [(path: String, data: Data)]
    ) {
        self.mesh = mesh
        self.georeference = georeference
        self.orthophoto = orthophoto
        self.originalFiles = originalFiles
    }
}

public struct PhotogrammetryGeoreference: Codable, Equatable, Sendable {
    public var epsg: Int?
    public var origin: Georeference?
    /// True when vertices are already projected meters (WebODM `_geo` OBJ / PLY).
    public var projectedVertices: Bool
    public var summary: String

    public init(epsg: Int?, origin: Georeference?, projectedVertices: Bool, summary: String) {
        self.epsg = epsg
        self.origin = origin
        self.projectedVertices = projectedVertices
        self.summary = summary
    }
}

public struct PhotogrammetryOrthophoto: Equatable, Sendable {
    public var image: Data
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var placement: RasterPlacement?

    public init(image: Data, pixelWidth: Int, pixelHeight: Int, placement: RasterPlacement?) {
        self.image = image
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.placement = placement
    }
}

public enum PhotogrammetryImport {
    public static func load(_ request: PhotogrammetryImportRequest) throws -> PhotogrammetryImportResult {
        var files = request.companions
        files[request.modelName] = request.modelData
        if ZipReader.looksLikeZip(request.modelData) {
            for item in try ZipReader.files(in: request.modelData) {
                files[item.path] = item.data
                let leaf = (item.path as NSString).lastPathComponent
                if files[leaf] == nil {
                    files[leaf] = item.data
                }
            }
        }
        if let ortho = request.orthophotoData, let name = request.orthophotoName {
            files[name] = ortho
        }

        let model = try pickModel(named: request.modelName, data: request.modelData, files: files)
        var mesh = try parse(name: model.name, data: model.data, files: files)
        if mesh.isEmpty { throw PhotogrammetryImportError.empty }

        let ortho = orthophoto(from: files, preferred: request.orthophotoName, data: request.orthophotoData)
        var georef = detectGeoreference(mesh: mesh, files: files, orthophoto: ortho, sourceName: model.name)
        mesh = normalizeCoordinates(mesh, georeference: &georef)
        let originals = files
            .filter { !$0.key.contains("/") || $0.key == model.name }
            .map { (path: $0.key, data: $0.value) }
        return PhotogrammetryImportResult(
            mesh: mesh,
            georeference: georef,
            orthophoto: ortho,
            originalFiles: originals.isEmpty ? [(model.name, model.data)] : originals
        )
    }

    private static func pickModel(named name: String, data: Data, files: [String: Data]) throws -> (name: String, data: Data) {
        let lowered = name.lowercased()
        if lowered.hasSuffix(".zip") {
            let ranked = files.keys.sorted { rank($0) < rank($1) }
            if let match = ranked.first(where: { rank($0) < 50 }), let payload = files[match] {
                return (match, payload)
            }
            throw PhotogrammetryImportError.unsupported(name)
        }
        return (name, data)
    }

    private static func rank(_ path: String) -> Int {
        let name = path.lowercased()
        if name.hasSuffix(".glb") { return 0 }
        if name.hasSuffix(".gltf") { return 1 }
        if name.contains("textured_model_geo") && name.hasSuffix(".obj") { return 2 }
        if name.hasSuffix(".obj") { return 3 }
        if name.hasSuffix(".ply") { return 4 }
        if name.hasSuffix(".splat") { return 5 }
        return 50
    }

    private static func parse(name: String, data: Data, files: [String: Data]) throws -> PhotogrammetryMesh {
        let lowered = name.lowercased()
        if lowered.hasSuffix(".glb") || data.starts(with: Data("glTF".utf8)) {
            return try parseGLB(data, name: name)
        }
        if lowered.hasSuffix(".gltf") {
            return try parseGLTF(data, name: name, files: files)
        }
        if lowered.hasSuffix(".obj") {
            return try parseOBJ(data, name: name, files: files)
        }
        if lowered.hasSuffix(".ply") || lowered.hasSuffix(".splat") {
            return try parsePLY(data, name: name)
        }
        throw PhotogrammetryImportError.unsupported(name)
    }

    // MARK: - GLB / glTF

    private static func parseGLB(_ data: Data, name: String) throws -> PhotogrammetryMesh {
        guard data.count >= 20 else { throw PhotogrammetryImportError.malformed("The GLB file is truncated.") }
        let jsonLength = Int(readU32(data, 12))
        let jsonStart = 20
        guard jsonStart + jsonLength <= data.count else {
            throw PhotogrammetryImportError.malformed("The GLB JSON chunk is truncated.")
        }
        let json = data.subdata(in: jsonStart..<(jsonStart + jsonLength))
        var bin = Data()
        let binHeader = jsonStart + jsonLength
        if binHeader + 8 <= data.count {
            let binLength = Int(readU32(data, binHeader))
            let binStart = binHeader + 8
            if binStart + binLength <= data.count {
                bin = data.subdata(in: binStart..<(binStart + binLength))
            }
        }
        return try assembleGLTF(json: json, buffers: [bin], files: [:], name: name, format: .glb)
    }

    private static func parseGLTF(_ data: Data, name: String, files: [String: Data]) throws -> PhotogrammetryMesh {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PhotogrammetryImportError.malformed("The glTF JSON could not be read.")
        }
        var buffers: [Data] = []
        for buffer in object["buffers"] as? [[String: Any]] ?? [] {
            if let uri = buffer["uri"] as? String {
                buffers.append(try uriData(uri, files: files))
            } else {
                buffers.append(Data())
            }
        }
        return try assembleGLTF(json: data, buffers: buffers, files: files, name: name, format: .gltf)
    }

    private static func assembleGLTF(
        json: Data,
        buffers: [Data],
        files: [String: Data],
        name: String,
        format: PhotogrammetryFormat
    ) throws -> PhotogrammetryMesh {
        guard let object = try JSONSerialization.jsonObject(with: json) as? [String: Any] else {
            throw PhotogrammetryImportError.malformed("The glTF JSON could not be read.")
        }
        let bufferViews = object["bufferViews"] as? [[String: Any]] ?? []
        let accessors = object["accessors"] as? [[String: Any]] ?? []
        let meshes = object["meshes"] as? [[String: Any]] ?? []
        let materials = object["materials"] as? [[String: Any]] ?? []
        let textures = object["textures"] as? [[String: Any]] ?? []
        let images = object["images"] as? [[String: Any]] ?? []
        let nodes = object["nodes"] as? [[String: Any]] ?? []

        var submeshes: [PhotogrammetrySubmesh] = []
        let meshNodes = nodes.enumerated().compactMap { index, node -> (Int, Transform)? in
            guard node["mesh"] is Int else { return nil }
            return (index, nodeTransform(node))
        }
        let draws: [(mesh: Int, transform: Transform)]
        if meshNodes.isEmpty {
            draws = meshes.indices.map { ($0, .identity) }
        } else {
            draws = meshNodes.compactMap { item in
                guard let meshIndex = nodes[item.0]["mesh"] as? Int else { return nil }
                return (meshIndex, item.1)
            }
        }

        for draw in draws where meshes.indices.contains(draw.mesh) {
            let primitives = meshes[draw.mesh]["primitives"] as? [[String: Any]] ?? []
            for primitive in primitives {
                guard let attributes = primitive["attributes"] as? [String: Any],
                      let positionIndex = attributes["POSITION"] as? Int else { continue }
                let positions = try accessorVec3(positionIndex, accessors: accessors, views: bufferViews, buffers: buffers)
                var uvs: [ImagePoint] = []
                if let uvIndex = attributes["TEXCOORD_0"] as? Int {
                    uvs = try accessorVec2(uvIndex, accessors: accessors, views: bufferViews, buffers: buffers)
                }
                let indices: [UInt32]
                if let indexAccessor = primitive["indices"] as? Int {
                    indices = try accessorIndices(indexAccessor, accessors: accessors, views: bufferViews, buffers: buffers)
                } else {
                    indices = (0..<UInt32(positions.count)).map { $0 }
                }
                var texture: Data?
                var textureName: String?
                if let materialIndex = primitive["material"] as? Int, materials.indices.contains(materialIndex) {
                    let pbr = materials[materialIndex]["pbrMetallicRoughness"] as? [String: Any]
                    if let textureInfo = pbr?["baseColorTexture"] as? [String: Any],
                       let textureIndex = textureInfo["index"] as? Int,
                       textures.indices.contains(textureIndex),
                       let imageIndex = textures[textureIndex]["source"] as? Int,
                       images.indices.contains(imageIndex) {
                        texture = try imageData(images[imageIndex], views: bufferViews, buffers: buffers, files: files)
                        textureName = images[imageIndex]["name"] as? String ?? images[imageIndex]["uri"] as? String
                    }
                }
                let transformed = positions.map { draw.transform.applying($0) }
                submeshes.append(PhotogrammetrySubmesh(
                    vertices: transformed,
                    uvs: uvs,
                    indices: indices,
                    texture: texture,
                    textureName: textureName
                ))
            }
        }
        return PhotogrammetryMesh(format: format, axis: .yUp, submeshes: submeshes, sourceName: name)
    }

    private static func nodeTransform(_ node: [String: Any]) -> Transform {
        if let matrix = node["matrix"] as? [Double], matrix.count == 16 {
            return Transform(
                axisX: Vec3(x: matrix[0], y: matrix[1], z: matrix[2]),
                axisY: Vec3(x: matrix[4], y: matrix[5], z: matrix[6]),
                axisZ: Vec3(x: matrix[8], y: matrix[9], z: matrix[10]),
                translation: Vec3(x: matrix[12], y: matrix[13], z: matrix[14])
            )
        }
        var transform = Transform.identity
        if let translation = node["translation"] as? [Double], translation.count == 3 {
            transform.translation = Vec3(x: translation[0], y: translation[1], z: translation[2])
        }
        if let scale = node["scale"] as? [Double], scale.count == 3 {
            transform.axisX = Vec3(x: scale[0], y: 0, z: 0)
            transform.axisY = Vec3(x: 0, y: scale[1], z: 0)
            transform.axisZ = Vec3(x: 0, y: 0, z: scale[2])
        }
        if let rotation = node["rotation"] as? [Double], rotation.count == 4 {
            transform = quaternionTransform(rotation, scale: transform, translation: transform.translation)
        }
        return transform
    }

    private static func quaternionTransform(_ q: [Double], scale: Transform, translation: Vec3) -> Transform {
        let x = q[0], y = q[1], z = q[2], w = q[3]
        let xx = x * x, yy = y * y, zz = z * z
        let xy = x * y, xz = x * z, yz = y * z
        let wx = w * x, wy = w * y, wz = w * z
        let sx = scale.axisX.x
        let sy = scale.axisY.y
        let sz = scale.axisZ.z
        return Transform(
            axisX: Vec3(x: (1 - 2 * (yy + zz)) * sx, y: (2 * (xy + wz)) * sx, z: (2 * (xz - wy)) * sx),
            axisY: Vec3(x: (2 * (xy - wz)) * sy, y: (1 - 2 * (xx + zz)) * sy, z: (2 * (yz + wx)) * sy),
            axisZ: Vec3(x: (2 * (xz + wy)) * sz, y: (2 * (yz - wx)) * sz, z: (1 - 2 * (xx + yy)) * sz),
            translation: translation
        )
    }

    // MARK: - OBJ

    private static func parseOBJ(_ data: Data, name: String, files: [String: Data]) throws -> PhotogrammetryMesh {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
            throw PhotogrammetryImportError.malformed("The OBJ file is not text.")
        }
        var positions: [Vec3] = []
        var texcoords: [ImagePoint] = []
        var groups: [String: (vertices: [Vec3], uvs: [ImagePoint], indices: [UInt32], map: [String: UInt32])] = [:]
        var current = "default"
        var materialLibrary: String?
        groups[current] = ([], [], [], [:])

        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("mtllib ") {
                materialLibrary = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("usemtl ") {
                current = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                if groups[current] == nil { groups[current] = ([], [], [], [:]) }
            } else if line.hasPrefix("v ") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                guard parts.count >= 4, let x = Double(parts[1]), let y = Double(parts[2]), let z = Double(parts[3]) else { continue }
                positions.append(Vec3(x: x, y: y, z: z))
            } else if line.hasPrefix("vt ") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                guard parts.count >= 3, let u = Double(parts[1]), let v = Double(parts[2]) else { continue }
                texcoords.append(ImagePoint(x: u, y: v))
            } else if line.hasPrefix("f ") {
                let parts = line.split(whereSeparator: \.isWhitespace).dropFirst().map(String.init)
                guard parts.count >= 3 else { continue }
                var face: [UInt32] = []
                for part in parts {
                    let bits = part.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                    guard let vi = Int(bits[0]) else { continue }
                    let vertexIndex = vi < 0 ? positions.count + vi : vi - 1
                    guard positions.indices.contains(vertexIndex) else { continue }
                    var uv = ImagePoint(x: 0, y: 0)
                    if bits.count >= 2, let ti = Int(bits[1]) {
                        let uvIndex = ti < 0 ? texcoords.count + ti : ti - 1
                        if texcoords.indices.contains(uvIndex) { uv = texcoords[uvIndex] }
                    }
                    let key = "\(vertexIndex)/\(uv.x)/\(uv.y)"
                    var group = groups[current] ?? ([], [], [], [:])
                    if let existing = group.map[key] {
                        face.append(existing)
                    } else {
                        let next = UInt32(group.vertices.count)
                        group.vertices.append(positions[vertexIndex])
                        group.uvs.append(uv)
                        group.map[key] = next
                        face.append(next)
                    }
                    groups[current] = group
                }
                if face.count >= 3 {
                    var group = groups[current] ?? ([], [], [], [:])
                    for index in 1..<(face.count - 1) {
                        group.indices.append(contentsOf: [face[0], face[index], face[index + 1]])
                    }
                    groups[current] = group
                }
            }
        }

        let textures = materialTextures(library: materialLibrary, files: files)
        var submeshes: [PhotogrammetrySubmesh] = []
        for (material, group) in groups where !group.indices.isEmpty {
            submeshes.append(PhotogrammetrySubmesh(
                vertices: group.vertices,
                uvs: group.uvs,
                indices: group.indices,
                texture: textures[material] ?? textures["default"],
                textureName: material
            ))
        }
        let axis: PhotogrammetryAxis = looksProjected(positions) || name.lowercased().contains("_geo") ? .zUp : .yUp
        return PhotogrammetryMesh(format: .obj, axis: axis, submeshes: submeshes, sourceName: name)
    }

    private static func materialTextures(library: String?, files: [String: Data]) -> [String: Data] {
        var map: [String: Data] = [:]
        let mtlName = library ?? files.keys.first { $0.lowercased().hasSuffix(".mtl") }
        guard let mtlName, let data = lookup(mtlName, files: files),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
            if let first = files.first(where: { isImage($0.key) }) {
                map["default"] = first.value
            }
            return map
        }
        var current = "default"
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("newmtl ") {
                current = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            } else if line.lowercased().hasPrefix("map_kd ") {
                let file = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                if let image = lookup(file, files: files) {
                    map[current] = image
                }
            }
        }
        return map
    }

    // MARK: - PLY

    private static func parsePLY(_ data: Data, name: String) throws -> PhotogrammetryMesh {
        guard let headerEnd = data.range(of: Data("end_header".utf8)) else {
            throw PhotogrammetryImportError.malformed("The PLY header is missing.")
        }
        let headerText = String(decoding: data.prefix(headerEnd.lowerBound), as: UTF8.self)
        let lines = headerText.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        var format = "ascii"
        var vertexCount = 0
        var faceCount = 0
        var vertexProps: [(String, String)] = []
        var inVertex = false
        var inFace = false
        var splat = false
        for line in lines {
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard let keyword = parts.first?.lowercased() else { continue }
            if keyword == "format", parts.count >= 2 {
                format = parts[1].lowercased()
            } else if keyword == "element", parts.count >= 3 {
                inVertex = parts[1] == "vertex"
                inFace = parts[1] == "face"
                if inVertex { vertexCount = Int(parts[2]) ?? 0; vertexProps = [] }
                if inFace { faceCount = Int(parts[2]) ?? 0 }
            } else if keyword == "property", inVertex, parts.count >= 3 {
                vertexProps.append((parts[parts.count - 2].lowercased(), parts[parts.count - 1].lowercased()))
                if ["scale_0", "f_dc_0", "rot_0"].contains(parts[parts.count - 1].lowercased()) {
                    splat = true
                }
            }
        }
        var bodyStart = headerEnd.upperBound
        if bodyStart < data.count, data[bodyStart] == 13 { bodyStart += 1 }
        if bodyStart < data.count, data[bodyStart] == 10 { bodyStart += 1 }
        let body = data.dropFirst(bodyStart)

        var points: [ColoredPoint] = []
        var faces: [UInt32] = []
        if format == "ascii" {
            let rows = String(decoding: body, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
            guard rows.count >= vertexCount else { throw PhotogrammetryImportError.malformed("The PLY vertex list is truncated.") }
            for row in rows.prefix(vertexCount) {
                points.append(plyPoint(columns: row.split(whereSeparator: \.isWhitespace).map(String.init), properties: vertexProps, splat: splat))
            }
            if faceCount > 0 {
                for row in rows.dropFirst(vertexCount).prefix(faceCount) {
                    let columns = row.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
                    guard columns.count >= 4 else { continue }
                    let count = columns[0]
                    guard count >= 3, columns.count >= count + 1 else { continue }
                    let ids = columns[1...count].map { UInt32($0) }
                    for index in 1..<(ids.count - 1) {
                        faces.append(contentsOf: [ids[0], ids[index], ids[index + 1]])
                    }
                }
            }
        } else if format == "binary_little_endian" {
            let decoded = try decodeBinaryPLY(Data(body), vertexCount: vertexCount, faceCount: faceCount, properties: vertexProps, splat: splat)
            points = decoded.points
            faces = decoded.faces
        } else {
            throw PhotogrammetryImportError.unsupported("PLY \(format)")
        }

        let positions = points.map(\.position)
        let axis: PhotogrammetryAxis = looksProjected(positions) || name.lowercased().contains("georeferenced") ? .zUp : .yUp
        if faces.isEmpty {
            return PhotogrammetryMesh(
                format: splat ? .splat : .ply,
                axis: axis,
                points: points,
                sourceName: name,
                splatCloudOnly: splat
            )
        }
        let submesh = PhotogrammetrySubmesh(
            vertices: positions,
            indices: faces
        )
        return PhotogrammetryMesh(format: .ply, axis: axis, submeshes: [submesh], points: [], sourceName: name)
    }

    private static func plyPoint(columns: [String], properties: [(String, String)], splat: Bool) -> ColoredPoint {
        var x = 0.0, y = 0.0, z = 0.0
        var red: UInt8 = 180, green: UInt8 = 180, blue: UInt8 = 180
        var dc: [Double] = []
        for (index, property) in properties.enumerated() where index < columns.count {
            let value = Double(columns[index]) ?? 0
            switch property.1 {
            case "x": x = value
            case "y": y = value
            case "z": z = value
            case "red", "r": red = byte(value)
            case "green", "g": green = byte(value)
            case "blue", "b": blue = byte(value)
            case "f_dc_0": dc.append(value)
            case "f_dc_1": dc.append(value)
            case "f_dc_2": dc.append(value)
            default: break
            }
        }
        if splat, dc.count == 3 {
            red = byte((0.5 + 0.28209479177387814 * dc[0]) * 255)
            green = byte((0.5 + 0.28209479177387814 * dc[1]) * 255)
            blue = byte((0.5 + 0.28209479177387814 * dc[2]) * 255)
        }
        return ColoredPoint(position: Vec3(x: x, y: y, z: z), color: PointColor(red: red, green: green, blue: blue))
    }

    private static func decodeBinaryPLY(
        _ data: Data,
        vertexCount: Int,
        faceCount: Int,
        properties: [(String, String)],
        splat: Bool
    ) throws -> (points: [ColoredPoint], faces: [UInt32]) {
        var cursor = 0
        var points: [ColoredPoint] = []
        points.reserveCapacity(vertexCount)
        for _ in 0..<vertexCount {
            var columns: [String] = []
            for property in properties {
                let size = scalarSize(property.0)
                guard cursor + size <= data.count else { throw PhotogrammetryImportError.malformed("The PLY body is truncated.") }
                columns.append(String(readScalar(data, cursor, property.0)))
                cursor += size
            }
            points.append(plyPoint(columns: columns, properties: properties, splat: splat))
        }
        var faces: [UInt32] = []
        for _ in 0..<faceCount {
            guard cursor < data.count else { throw PhotogrammetryImportError.malformed("The PLY faces are truncated.") }
            let count = Int(data[cursor])
            cursor += 1
            var ids: [UInt32] = []
            for _ in 0..<count {
                guard cursor + 4 <= data.count else { throw PhotogrammetryImportError.malformed("The PLY faces are truncated.") }
                ids.append(readU32(data, cursor))
                cursor += 4
            }
            if ids.count >= 3 {
                for index in 1..<(ids.count - 1) {
                    faces.append(contentsOf: [ids[0], ids[index], ids[index + 1]])
                }
            }
        }
        return (points, faces)
    }

    // MARK: - Georeference

    private static func detectGeoreference(
        mesh: PhotogrammetryMesh,
        files: [String: Data],
        orthophoto: PhotogrammetryOrthophoto?,
        sourceName: String
    ) -> PhotogrammetryGeoreference? {
        let projected = looksProjected(mesh.allPoints()) || sourceName.lowercased().contains("_geo")
        var epsg = orthophoto?.placement?.epsg
        if epsg == nil, let text = sidecarText(files) {
            epsg = parseEPSG(text)
        }
        var origin = orthophoto?.placement?.georeference
        if origin == nil, let epsg, let box = mesh.bounds, projected {
            let center = box.center
            let east = mesh.axis == .zUp ? center.x : center.x
            let north = mesh.axis == .zUp ? center.y : center.z
            if let geographic = ProjectedCRS.toGeographic(epsg: epsg, easting: east, northing: north) {
                origin = Georeference(latitude: geographic.latitude, longitude: geographic.longitude, headingDegrees: 0)
            }
        }
        guard projected || origin != nil || epsg != nil else { return nil }
        var summary = projected ? "Vertices look georeferenced." : "The model is in local coordinates."
        if let epsg { summary += " EPSG:\(epsg)." }
        if origin != nil { summary += " GPS origin is available." }
        return PhotogrammetryGeoreference(epsg: epsg, origin: origin, projectedVertices: projected, summary: summary)
    }

    private static func normalizeCoordinates(
        _ mesh: PhotogrammetryMesh,
        georeference: inout PhotogrammetryGeoreference?
    ) -> PhotogrammetryMesh {
        var next = mesh.yUp()
        guard var georef = georeference, georef.projectedVertices, let box = next.bounds else {
            return next
        }
        let originHeight = box.min.y
        if let origin = georef.origin, let epsg = georef.epsg {
            next.submeshes = next.submeshes.map { submesh in
                var copy = submesh
                copy.vertices = submesh.vertices.map { vertex in
                    projectedToLocal(vertex, origin: origin, epsg: epsg, heightOrigin: originHeight)
                }
                return copy
            }
            next.points = next.points.map { point in
                ColoredPoint(
                    position: projectedToLocal(point.position, origin: origin, epsg: epsg, heightOrigin: originHeight),
                    color: point.color
                )
            }
            georef.summary += " Converted projected meters into local east/north around the GPS origin."
        } else {
            let shift = Vec3(x: box.center.x, y: originHeight, z: box.center.z)
            next.submeshes = next.submeshes.map { submesh in
                var copy = submesh
                copy.vertices = submesh.vertices.map { $0 - shift }
                return copy
            }
            next.points = next.points.map { ColoredPoint(position: $0.position - shift, color: $0.color) }
            georef.summary += " Shifted large coordinates to the model origin. Add the orthophoto GeoTIFF for GPS."
        }
        georeference = georef
        return next
    }

    private static func projectedToLocal(_ vertex: Vec3, origin: Georeference, epsg: Int, heightOrigin: Double) -> Vec3 {
        guard let geographic = ProjectedCRS.toGeographic(epsg: epsg, easting: vertex.x, northing: vertex.z) else {
            return Vec3(x: vertex.x, y: vertex.y - heightOrigin, z: vertex.z)
        }
        return SiteGeodesy.localPoint(
            from: origin,
            latitude: geographic.latitude,
            longitude: geographic.longitude,
            height: vertex.y - heightOrigin
        )
    }

    private static func looksProjected(_ points: [Vec3]) -> Bool {
        guard let first = points.first else { return false }
        var maxAbs = max(abs(first.x), abs(first.y), abs(first.z))
        for point in points.prefix(200) {
            maxAbs = max(maxAbs, abs(point.x), abs(point.y), abs(point.z))
        }
        return maxAbs > 10_000
    }

    private static func orthophoto(from files: [String: Data], preferred: String?, data: Data?) -> PhotogrammetryOrthophoto? {
        let payload: Data?
        if let data { payload = data }
        else {
            let name = preferred ?? files.keys.first { $0.lowercased().hasSuffix(".tif") || $0.lowercased().hasSuffix(".tiff") }
            payload = name.flatMap { lookup($0, files: files) }
        }
        guard let payload else { return nil }
        let raster = UncompressedTIFF.decode(payload)
        let width = raster?.width ?? 1
        let height = raster?.height ?? 1
        let placement = RasterGeoreference.geotiff(data: payload, pixelWidth: width, pixelHeight: height)
        return PhotogrammetryOrthophoto(
            image: payload,
            pixelWidth: width,
            pixelHeight: height,
            placement: placement
        )
    }

    private static func sidecarText(_ files: [String: Data]) -> String? {
        for (name, data) in files {
            let lowered = name.lowercased()
            if lowered.hasSuffix(".prj") || lowered.contains("coords") || lowered.hasSuffix(".txt") {
                if let text = String(data: data, encoding: .utf8), parseEPSG(text) != nil || text.contains("UTM") {
                    return text
                }
            }
        }
        return nil
    }

    private static func parseEPSG(_ text: String) -> Int? {
        if let range = text.range(of: "EPSG:", options: .caseInsensitive) {
            let rest = text[range.upperBound...]
            let digits = rest.prefix { $0.isNumber }
            return Int(digits)
        }
        if text.uppercased().contains("SWEREF") { return 3006 }
        return nil
    }

    // MARK: - Accessors

    private static func accessorVec3(
        _ index: Int,
        accessors: [[String: Any]],
        views: [[String: Any]],
        buffers: [Data]
    ) throws -> [Vec3] {
        let values = try accessorFloats(index, accessors: accessors, views: views, buffers: buffers, components: 3)
        var points: [Vec3] = []
        var cursor = 0
        while cursor + 2 < values.count {
            points.append(Vec3(x: Double(values[cursor]), y: Double(values[cursor + 1]), z: Double(values[cursor + 2])))
            cursor += 3
        }
        return points
    }

    private static func accessorVec2(
        _ index: Int,
        accessors: [[String: Any]],
        views: [[String: Any]],
        buffers: [Data]
    ) throws -> [ImagePoint] {
        let values = try accessorFloats(index, accessors: accessors, views: views, buffers: buffers, components: 2)
        var points: [ImagePoint] = []
        var cursor = 0
        while cursor + 1 < values.count {
            points.append(ImagePoint(x: Double(values[cursor]), y: Double(values[cursor + 1])))
            cursor += 2
        }
        return points
    }

    private static func accessorIndices(
        _ index: Int,
        accessors: [[String: Any]],
        views: [[String: Any]],
        buffers: [Data]
    ) throws -> [UInt32] {
        guard accessors.indices.contains(index) else { throw PhotogrammetryImportError.malformed("A glTF accessor is missing.") }
        let accessor = accessors[index]
        let count = accessor["count"] as? Int ?? 0
        let component = accessor["componentType"] as? Int ?? 5123
        let bytes = try accessorBytes(accessor, views: views, buffers: buffers)
        var indices: [UInt32] = []
        indices.reserveCapacity(count)
        switch component {
        case 5121:
            for i in 0..<count where i < bytes.count { indices.append(UInt32(bytes[i])) }
        case 5123:
            for i in 0..<count where i * 2 + 1 < bytes.count {
                indices.append(UInt32(bytes[i * 2]) | UInt32(bytes[i * 2 + 1]) << 8)
            }
        case 5125:
            for i in 0..<count where i * 4 + 3 < bytes.count {
                indices.append(readU32(bytes, i * 4))
            }
        default:
            throw PhotogrammetryImportError.malformed("Unsupported glTF index type.")
        }
        return indices
    }

    private static func accessorFloats(
        _ index: Int,
        accessors: [[String: Any]],
        views: [[String: Any]],
        buffers: [Data],
        components: Int
    ) throws -> [Float] {
        guard accessors.indices.contains(index) else { throw PhotogrammetryImportError.malformed("A glTF accessor is missing.") }
        let accessor = accessors[index]
        let count = accessor["count"] as? Int ?? 0
        let bytes = try accessorBytes(accessor, views: views, buffers: buffers)
        var values: [Float] = []
        values.reserveCapacity(count * components)
        for i in 0..<(count * components) where i * 4 + 3 < bytes.count {
            values.append(Float(bitPattern: readU32(bytes, i * 4)))
        }
        return values
    }

    private static func accessorBytes(_ accessor: [String: Any], views: [[String: Any]], buffers: [Data]) throws -> Data {
        guard let viewIndex = accessor["bufferView"] as? Int, views.indices.contains(viewIndex) else {
            throw PhotogrammetryImportError.malformed("A glTF buffer view is missing.")
        }
        let view = views[viewIndex]
        let bufferIndex = view["buffer"] as? Int ?? 0
        guard buffers.indices.contains(bufferIndex) else {
            throw PhotogrammetryImportError.malformed("A glTF buffer is missing.")
        }
        let buffer = buffers[bufferIndex]
        let viewOffset = view["byteOffset"] as? Int ?? 0
        let accessorOffset = accessor["byteOffset"] as? Int ?? 0
        let start = viewOffset + accessorOffset
        let length = view["byteLength"] as? Int ?? (buffer.count - start)
        guard start >= 0, start + length <= buffer.count else {
            throw PhotogrammetryImportError.malformed("A glTF buffer view is truncated.")
        }
        return buffer.subdata(in: start..<(start + length))
    }

    private static func imageData(
        _ image: [String: Any],
        views: [[String: Any]],
        buffers: [Data],
        files: [String: Data]
    ) throws -> Data? {
        if let uri = image["uri"] as? String {
            return try uriData(uri, files: files)
        }
        if let viewIndex = image["bufferView"] as? Int, views.indices.contains(viewIndex) {
            return try accessorBytes(["bufferView": viewIndex], views: views, buffers: buffers)
        }
        return nil
    }

    private static func uriData(_ uri: String, files: [String: Data]) throws -> Data {
        if uri.hasPrefix("data:") {
            guard let comma = uri.firstIndex(of: ",") else { throw PhotogrammetryImportError.malformed("A data URI is truncated.") }
            let encoded = String(uri[uri.index(after: comma)...])
            guard let data = Data(base64Encoded: encoded) else {
                throw PhotogrammetryImportError.malformed("A data URI could not be decoded.")
            }
            return data
        }
        if let data = lookup(uri, files: files) { return data }
        throw PhotogrammetryImportError.malformed("Missing companion file \(uri).")
    }

    private static func lookup(_ name: String, files: [String: Data]) -> Data? {
        if let data = files[name] { return data }
        let leaf = (name as NSString).lastPathComponent
        if let data = files[leaf] { return data }
        return files.first { $0.key.lowercased().hasSuffix(leaf.lowercased()) }?.value
    }

    private static func isImage(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return lowered.hasSuffix(".jpg") || lowered.hasSuffix(".jpeg") || lowered.hasSuffix(".png")
    }

    private static func scalarSize(_ kind: String) -> Int {
        switch kind {
        case "char", "uchar", "int8", "uint8": return 1
        case "short", "ushort", "int16", "uint16": return 2
        case "double", "float64": return 8
        default: return 4
        }
    }

    private static func readScalar(_ data: Data, _ offset: Int, _ kind: String) -> Double {
        switch kind {
        case "char", "int8":
            return Double(Int8(bitPattern: data[offset]))
        case "uchar", "uint8":
            return Double(data[offset])
        case "short", "int16":
            let bits = UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
            return Double(Int16(bitPattern: bits))
        case "ushort", "uint16":
            return Double(UInt16(data[offset]) | UInt16(data[offset + 1]) << 8)
        case "double", "float64":
            var bits: UInt64 = 0
            for index in 0..<8 { bits |= UInt64(data[offset + index]) << (8 * index) }
            return Double(bitPattern: bits)
        case "int", "int32":
            return Double(Int32(bitPattern: readU32(data, offset)))
        case "uint", "uint32":
            return Double(readU32(data, offset))
        default:
            return Double(Float(bitPattern: readU32(data, offset)))
        }
    }

    private static func readU32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | UInt32(data[offset + 1]) << 8
            | UInt32(data[offset + 2]) << 16
            | UInt32(data[offset + 3]) << 24
    }

    private static func byte(_ value: Double) -> UInt8 {
        let rounded = value.rounded()
        if rounded <= 0 { return 0 }
        if rounded >= 255 { return 255 }
        return UInt8(rounded)
    }
}
