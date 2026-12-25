import Foundation

/// Photo ready to bake onto an exterior surface.
public struct AppliedExteriorTexture: Equatable, Sendable {
    public var surfaceId: UUID
    public var jpeg: Data
    public var corners: [ImagePoint]
    public var surfaceCorners: [Vec3]

    public init(surfaceId: UUID, jpeg: Data, corners: [ImagePoint], surfaceCorners: [Vec3]) {
        self.surfaceId = surfaceId
        self.jpeg = jpeg
        self.corners = corners
        self.surfaceCorners = surfaceCorners
    }
}

/// GLB and USDZ of the exterior mesh, with facade and roof photos inside the file.
public enum ExteriorExport {
    public static func glb(
        mesh: SiteMesh,
        transform: RigidYaw = .identity,
        textures: [AppliedExteriorTexture] = [],
        underlayJPEG: Data? = nil,
        underlay: AerialUnderlay? = nil
    ) -> Data {
        let classified = SiteMeshSurveyor.classified(mesh).transformed(by: transform)
        var primitives: [GLBPrimitive] = []
        for group in MeshClass.allCases {
            let part = subset(classified, classification: group)
            guard !part.isEmpty else { continue }
            primitives.append(GLBPrimitive(mesh: triangleMesh(part), color: color(for: group), roughness: 0.88))
        }
        if primitives.isEmpty, !classified.isEmpty {
            primitives.append(GLBPrimitive(mesh: triangleMesh(classified), color: [0.62, 0.64, 0.58, 1], roughness: 0.9))
        }
        var quads = textures.compactMap { texture -> TexturedQuad? in
            guard texture.corners.count == 4, texture.surfaceCorners.count == 4, !texture.jpeg.isEmpty else { return nil }
            let corners = texture.surfaceCorners.map { transform.applying($0) }
            return TexturedQuad(corners: corners, imageCorners: texture.corners, jpeg: texture.jpeg)
        }
        if let underlay, let underlayJPEG, !underlayJPEG.isEmpty {
            quads.append(TexturedQuad(
                corners: underlayCorners(underlay),
                imageCorners: TextureProjection.fullFrameCorners(),
                jpeg: underlayJPEG
            ))
        }
        return GLBEncoder.encode(primitives: primitives, textured: quads)
    }

    public static func usdz(
        mesh: SiteMesh,
        transform: RigidYaw = .identity,
        textures: [AppliedExteriorTexture] = []
    ) -> Data {
        let moved = SiteMeshSurveyor.classified(mesh).transformed(by: transform)
        var usda = """
        #usda 1.0
        (
            defaultPrim = "Root"
            metersPerUnit = 1
            upAxis = "Y"
        )
        def Xform "Root"
        {

        """
        usda += meshBlock(name: "Exterior", mesh: moved)
        var files: [(path: String, data: Data)] = []
        for texture in textures where texture.corners.count == 4 && texture.surfaceCorners.count == 4 && !texture.jpeg.isEmpty {
            let name = "Surface_\(texture.surfaceId.uuidString.replacingOccurrences(of: "-", with: "_"))"
            let imageName = "textures/\(texture.surfaceId.uuidString).jpg"
            let corners = texture.surfaceCorners.map { transform.applying($0) }
            usda += texturedBlock(name: name, imagePath: imageName, corners: corners, imageCorners: texture.corners)
            files.append((imageName, texture.jpeg))
        }
        usda += "}\n"
        var entries: [(path: String, data: Data)] = [("exterior.usda", Data(usda.utf8))]
        entries.append(contentsOf: files)
        return AlignedZip.archive(files: entries)
    }

    public static func underlayCorners(_ underlay: AerialUnderlay) -> [Vec3] {
        let hx = underlay.widthMeters / 2
        let hz = underlay.heightMeters / 2
        let local = [
            Vec3(x: -hx, y: -0.03, z: hz),
            Vec3(x: hx, y: -0.03, z: hz),
            Vec3(x: hx, y: -0.03, z: -hz),
            Vec3(x: -hx, y: -0.03, z: -hz)
        ]
        let rigid = RigidYaw(yaw: underlay.yaw, translation: underlay.center)
        return local.map { rigid.applying($0) }
    }

    static func triangleMesh(_ mesh: SiteMesh) -> TriangleMesh {
        var built = TriangleMesh()
        for face in mesh.faces {
            guard mesh.vertices.indices.contains(face.a),
                  mesh.vertices.indices.contains(face.b),
                  mesh.vertices.indices.contains(face.c) else { continue }
            let a = mesh.vertices[face.a]
            let b = mesh.vertices[face.b]
            let c = mesh.vertices[face.c]
            let normal = SiteMeshSurveyor.normal(of: face, in: mesh) ?? Vec3(x: 0, y: 1, z: 0)
            built.addFace(a, b, c, normal: normal)
        }
        return built
    }

    private static func subset(_ mesh: SiteMesh, classification: MeshClass) -> SiteMesh {
        let faces = mesh.faces.filter { $0.classification == classification }
        guard !faces.isEmpty else { return .empty }
        var remap = Array(repeating: -1, count: mesh.vertices.count)
        var vertices: [Vec3] = []
        var kept: [SiteMeshFace] = []
        for face in faces {
            let corners = [face.a, face.b, face.c].map { index -> Int in
                if remap[index] == -1 {
                    remap[index] = vertices.count
                    vertices.append(mesh.vertices[index])
                }
                return remap[index]
            }
            kept.append(SiteMeshFace(a: corners[0], b: corners[1], c: corners[2], classification: face.classification))
        }
        return SiteMesh(vertices: vertices, faces: kept)
    }

    private static func color(for classification: MeshClass) -> [Double] {
        switch classification {
        case .wall, .window, .door: return [0.86, 0.82, 0.74, 1]
        case .floor: return [0.45, 0.52, 0.38, 1]
        case .ceiling: return [0.55, 0.42, 0.36, 1]
        case .vegetation: return [0.32, 0.48, 0.28, 1]
        case .table, .seat: return [0.55, 0.46, 0.36, 1]
        case .none: return [0.62, 0.64, 0.58, 1]
        }
    }

    private static func meshBlock(name: String, mesh: SiteMesh) -> String {
        let points = mesh.vertices.map { point in
            "(\(format(point.x)), \(format(point.y)), \(format(point.z)))"
        }.joined(separator: ", ")
        let counts = Array(repeating: "3", count: mesh.faces.count).joined(separator: ", ")
        let indices = mesh.faces.flatMap { [$0.a, $0.b, $0.c] }.map(String.init).joined(separator: ", ")
        return """
            def Mesh "\(name)"
            {
                int[] faceVertexCounts = [\(counts)]
                int[] faceVertexIndices = [\(indices)]
                point3f[] points = [\(points)]
                uniform token subdivisionScheme = "none"
            }

        """
    }

    private static func texturedBlock(name: String, imagePath: String, corners: [Vec3], imageCorners: [ImagePoint]) -> String {
        let pointText = corners.map { "(\(format($0.x)), \(format($0.y)), \(format($0.z)))" }.joined(separator: ", ")
        let sts = imageCorners.map { "(\(format($0.x)), \(format(1 - $0.y)))" }.joined(separator: ", ")
        return """
            def Mesh "\(name)" (
                prepend apiSchemas = ["MaterialBindingAPI"]
            )
            {
                int[] faceVertexCounts = [3, 3]
                int[] faceVertexIndices = [0, 1, 2, 0, 2, 3]
                point3f[] points = [\(pointText)]
                texCoord2f[] primvars:st = [\(sts)] (
                    interpolation = "vertex"
                )
                uniform token subdivisionScheme = "none"
                rel material:binding = </Root/\(name)Mat>
            }
            def Material "\(name)Mat"
            {
                token outputs:surface.connect = </Root/\(name)Mat/Preview.outputs:surface>
                def Shader "Preview"
                {
                    uniform token info:id = "UsdPreviewSurface"
                    color3f inputs:diffuseColor.connect = </Root/\(name)Mat/Texture.outputs:rgb>
                    float inputs:roughness = 1
                    token outputs:surface
                }
                def Shader "Texture"
                {
                    uniform token info:id = "UsdUVTexture"
                    asset inputs:file = @\(imagePath)@
                    float2 inputs:st.connect = </Root/\(name)Mat/UV.outputs:result>
                    token inputs:wrapS = "clamp"
                    token inputs:wrapT = "clamp"
                    token outputs:rgb
                }
                def Shader "UV"
                {
                    uniform token info:id = "UsdPrimvarReader_float2"
                    token info:implementationSource = "id"
                    string inputs:varname = "st"
                    float2 outputs:result
                }
            }

        """
    }

    private static func format(_ value: Double) -> String {
        String(format: "%.5f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}
