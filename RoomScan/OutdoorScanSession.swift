import ARKit
import Foundation
import Metal
import RoomScanCore
import SceneKit
import simd
import SwiftUI

enum OutdoorScanSupport {
    static var canScan: Bool {
        ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification)
            || ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
    }

    static var unavailableReason: String {
        #if targetEnvironment(simulator)
        "The simulator has no LiDAR sensor. Outdoor meshes need a physical iPhone or iPad Pro. You can still import a blueprint and photos."
        #else
        "This device cannot build a LiDAR scene mesh. Outdoor scans need an iPhone or iPad Pro. The home still accepts a blueprint and photos."
        #endif
    }
}

/// Walks the facade, roof edge, and yard with ARKit world tracking and a classified scene mesh.
final class OutdoorScanSession: NSObject, ObservableObject, ARSessionDelegate {
    enum Phase: Equatable {
        case preparing
        case scanning
        case failed(String)
    }

    @Published private(set) var phase: Phase = .preparing
    @Published private(set) var instruction = "Walk the outside of the house. Keep the facade, roof edge, and ground in view."
    @Published private(set) var chunkCount = 0
    @Published private(set) var sharesHomeMap = false

    let session = ARSession()
    private(set) var checkpointID: UUID?
    private var checkpoint: OutdoorCheckpoint?
    private var store: OutdoorCheckpointStore?
    private var homeID: UUID?
    private let chunkLock = NSLock()
    private var chunks: [UUID: SiteMesh] = [:]
    private var lastCheckpoint = Date.distantPast
    private var pointCloud = PointCloudAccumulator(budget: .iphoneScan)
    private var started = false

    func start(homeID: UUID, store: OutdoorCheckpointStore, homeMap: Data?, resume: OutdoorCheckpoint?) {
        guard !started else { return }
        started = true
        self.homeID = homeID
        self.store = store
        session.delegate = self
        if let resume {
            checkpoint = resume
            checkpointID = resume.id
            sharesHomeMap = resume.sharesHomeMap
            for chunk in resume.chunks {
                if let data = try? store.data(resume.id, relative: chunk.mesh),
                   let mesh = try? SiteMesh.decode(data) {
                    chunks[chunk.id] = mesh
                }
            }
            chunkCount = chunks.count
        } else {
            let now = Date()
            let created = OutdoorCheckpoint(
                id: UUID(),
                homeId: homeID,
                phase: .scanning,
                startedAt: now,
                updatedAt: now,
                sharesHomeMap: homeMap != nil
            )
            checkpoint = created
            checkpointID = created.id
            sharesHomeMap = homeMap != nil
            try? store.save(created)
        }

        let configuration = ARWorldTrackingConfiguration()
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
            configuration.sceneReconstruction = .meshWithClassification
        } else if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            configuration.sceneReconstruction = .mesh
        }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            configuration.frameSemantics.insert(.sceneDepth)
        }
        configuration.environmentTexturing = .automatic
        var options: ARSession.RunOptions = [.resetTracking, .removeExistingAnchors]
        if let resume, let relative = resume.worldMap, let id = checkpointID,
           let data = try? store.data(id, relative: relative),
           let map = try? NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: data) {
            configuration.initialWorldMap = map
            options = []
            instruction = "Move slowly until the outdoor scan locks onto the saved map."
        } else if let homeMap, let map = try? NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: homeMap) {
            configuration.initialWorldMap = map
            options = []
            sharesHomeMap = true
            instruction = "Point at a doorway or wall from the indoor scan so the outside locks to the same map."
        }
        session.run(configuration, options: options)
        phase = .scanning
    }

    func snapshot() -> SiteMesh {
        chunkLock.lock()
        let current = Array(chunks.values)
        chunkLock.unlock()
        return current.reduce(SiteMesh.empty) { $0.appending($1) }
    }

    func pointCloudData() -> Data? {
        let cloud = pointCloud.cloud()
        guard !cloud.isEmpty else { return nil }
        return PointCloudPLY.encode(cloud)
    }

    func finish() -> (mesh: SiteMesh, sharesHomeMap: Bool, worldMap: Data?, ply: Data?) {
        persist(force: true)
        session.pause()
        if var checkpoint {
            checkpoint.phase = .saved
            checkpoint.updatedAt = Date()
            try? store?.save(checkpoint)
        }
        return (snapshot(), sharesHomeMap, nil, pointCloudData())
    }

    func cancel(keepCheckpoint: Bool) {
        session.pause()
        if keepCheckpoint {
            persist(force: true)
            if var checkpoint {
                checkpoint.phase = .interrupted
                checkpoint.updatedAt = Date()
                try? store?.save(checkpoint)
            }
        } else if let checkpointID {
            try? store?.discard(checkpointID)
        }
    }

    func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        storeAnchors(anchors)
    }

    func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        storeAnchors(anchors)
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let samples = ScanPointSampler.sample(frame: frame)
        if !samples.isEmpty {
            pointCloud.insert(samples)
        }
        persist(force: false)
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        phase = .failed(error.localizedDescription)
    }

    private func storeAnchors(_ anchors: [ARAnchor]) {
        chunkLock.lock()
        for anchor in anchors {
            guard let mesh = anchor as? ARMeshAnchor else { continue }
            chunks[mesh.identifier] = OutdoorMeshCapture.worldMesh(from: mesh)
        }
        let count = chunks.count
        chunkLock.unlock()
        DispatchQueue.main.async { [weak self] in
            self?.chunkCount = count
        }
        persist(force: false)
    }

    private func persist(force: Bool) {
        guard var checkpoint, let store else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastCheckpoint) > 2.5 else { return }
        lastCheckpoint = now
        var payloads: [String: Data] = [:]
        var records: [OutdoorCheckpointChunk] = []
        chunkLock.lock()
        let snapshotChunks = chunks
        chunkLock.unlock()
        for (id, mesh) in snapshotChunks {
            let relative = "chunks/\(id.uuidString).mesh.json"
            if let data = try? mesh.encode() {
                payloads[relative] = data
                records.append(OutdoorCheckpointChunk(id: id, mesh: relative))
            }
        }
        if let ply = pointCloudData() {
            payloads["cloud.ply"] = ply
            checkpoint.pointCloud = "cloud.ply"
        }
        checkpoint.chunks = records
        checkpoint.phase = .scanning
        checkpoint.updatedAt = now
        checkpoint.sharesHomeMap = sharesHomeMap
        try? store.save(checkpoint, payloads: payloads)
        self.checkpoint = checkpoint
    }
}

enum OutdoorMeshCapture {
    static func worldMesh(from anchor: ARMeshAnchor) -> SiteMesh {
        let local = localMesh(from: anchor)
        let pose = pose(from: anchor.transform)
        return SiteMesh(
            vertices: local.vertices.map { pose.applying($0) },
            faces: local.faces
        )
    }

    static func localMesh(from anchor: ARMeshAnchor) -> SiteMesh {
        let geometry = anchor.geometry
        let source = geometry.vertices
        guard source.format == .float3, source.componentsPerVector >= 3, source.stride >= MemoryLayout<Float>.size * 3 else {
            return .empty
        }
        let base = source.buffer.contents()
        var vertices: [Vec3] = []
        vertices.reserveCapacity(source.count)
        for index in 0..<source.count {
            let pointer = base.advanced(by: source.offset + index * source.stride).assumingMemoryBound(to: Float.self)
            vertices.append(Vec3(x: Double(pointer[0]), y: Double(pointer[1]), z: Double(pointer[2])))
        }
        let faces = geometry.faces
        let faceBase = faces.buffer.contents()
        let primitive = faces.indexCountPerPrimitive
        guard primitive >= 3,
              faces.bytesPerIndex == MemoryLayout<UInt16>.size || faces.bytesPerIndex == MemoryLayout<UInt32>.size
        else { return SiteMesh(vertices: vertices, faces: []) }
        var meshFaces: [SiteMeshFace] = []
        meshFaces.reserveCapacity(faces.count)
        let classification = geometry.classification
        for faceIndex in 0..<faces.count {
            var indices: [Int] = []
            for corner in 0..<primitive {
                let offset = (faceIndex * primitive + corner) * faces.bytesPerIndex
                let value: Int
                if faces.bytesPerIndex == MemoryLayout<UInt32>.size {
                    value = Int(faceBase.advanced(by: offset).assumingMemoryBound(to: UInt32.self).pointee)
                } else {
                    value = Int(faceBase.advanced(by: offset).assumingMemoryBound(to: UInt16.self).pointee)
                }
                indices.append(value)
            }
            var kind = MeshClass.none
            if let classification, classification.count > faceIndex {
                let pointer = classification.buffer.contents()
                    .advanced(by: classification.offset + faceIndex * classification.stride)
                    .assumingMemoryBound(to: UInt8.self)
                kind = MeshClass.fromARKit(Int(pointer.pointee))
            }
            meshFaces.append(SiteMeshFace(a: indices[0], b: indices[1], c: indices[2], classification: kind))
        }
        return SiteMesh(vertices: vertices, faces: meshFaces)
    }

    private static func pose(from matrix: simd_float4x4) -> Transform {
        Transform(
            axisX: Vec3(x: Double(matrix.columns.0.x), y: Double(matrix.columns.0.y), z: Double(matrix.columns.0.z)),
            axisY: Vec3(x: Double(matrix.columns.1.x), y: Double(matrix.columns.1.y), z: Double(matrix.columns.1.z)),
            axisZ: Vec3(x: Double(matrix.columns.2.x), y: Double(matrix.columns.2.y), z: Double(matrix.columns.2.z)),
            translation: Vec3(x: Double(matrix.columns.3.x), y: Double(matrix.columns.3.y), z: Double(matrix.columns.3.z))
        )
    }
}

struct OutdoorScanRepresentable: UIViewRepresentable {
    let session: ARSession

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView()
        view.session = session
        view.automaticallyUpdatesLighting = true
        view.debugOptions = [.showSceneUnderstanding]
        return view
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {
        uiView.session = session
    }
}
