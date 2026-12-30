import ARKit
import CoreImage
import CoreVideo
import Foundation
import UIKit
import Vision
import VisionKit
import RoomScanCore

enum ShelfScanSupport {
    static var canScan: Bool {
        ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
    }

    static var unavailableReason: String {
        #if targetEnvironment(simulator)
        "The simulator has no LiDAR sensor. Shelf scanning needs a physical iPhone or iPad Pro. Saved homes still open."
        #else
        "This device cannot read LiDAR depth. Shelf scanning needs an iPhone or iPad Pro. The rest of the home still works."
        #endif
    }
}

/// Walks a shelf, cupboard, garage wall, or wine rack and pins recognised items in 3D.
final class ShelfScanSession: NSObject, ObservableObject, ARSessionDelegate {
    enum Phase: Equatable {
        case preparing
        case relocalizing
        case scanning
        case failed(String)
    }

    @Published private(set) var phase: Phase = .preparing
    @Published private(set) var instruction = "Point the camera at a shelf, cupboard, or rack."
    @Published private(set) var drafts: [ShelfDraftItem] = []
    @Published private(set) var thumbnails: [UUID: Data] = [:]
    @Published private(set) var relocalized = false
    @Published private(set) var foundCount = 0

    let session = ARSession()

    private var home: Home?
    private var roomID: UUID?
    private var wantsWorldMap = false
    private var normalSince: Date?
    private var lastProcess = Date.distantPast
    private var processing = false
    private let visionQueue = DispatchQueue(label: "se.jansson.homescan.shelf-scan")
    private var started = false

    func start(home: Home, roomID: UUID, worldMapData: Data?) {
        guard !started else { return }
        started = true
        self.home = home
        self.roomID = roomID
        session.delegate = self
        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.horizontal, .vertical]
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            configuration.frameSemantics.insert(.sceneDepth)
        }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
            configuration.frameSemantics.insert(.smoothedSceneDepth)
        }
        var options: ARSession.RunOptions = [.resetTracking, .removeExistingAnchors]
        if let worldMapData,
           let map = try? NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: worldMapData) {
            configuration.initialWorldMap = map
            options = []
            wantsWorldMap = true
            phase = .relocalizing
            instruction = "Move slowly until this room locks onto the saved scan."
        } else {
            phase = .scanning
            instruction = "Point at spines and labels. Items pin where LiDAR sees them."
        }
        session.run(configuration, options: options)
    }

    func pause() {
        session.pause()
    }

    func reviewedDrafts() -> [ShelfDraftItem] {
        ShelfClustering.assign(drafts)
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        if wantsWorldMap, !relocalized {
            updateRelocalization(frame.camera.trackingState)
            return
        }
        guard phase == .scanning else { return }
        guard !processing else { return }
        guard Date().timeIntervalSince(lastProcess) >= 0.65 else { return }
        guard let capture = ShelfFrameCapture(frame: frame) else { return }
        processing = true
        lastProcess = Date()
        visionQueue.async { [weak self] in
            guard let self else { return }
            let found = self.recognise(capture)
            DispatchQueue.main.async {
                self.absorb(found)
                self.processing = false
            }
        }
    }

    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        guard wantsWorldMap, !relocalized else { return }
        updateRelocalization(camera.trackingState)
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        DispatchQueue.main.async {
            self.phase = .failed(error.localizedDescription)
        }
    }

    private func updateRelocalization(_ state: ARCamera.TrackingState) {
        DispatchQueue.main.async {
            switch state {
            case .normal:
                if self.normalSince == nil { self.normalSince = Date() }
                if let since = self.normalSince, Date().timeIntervalSince(since) >= 0.8 {
                    self.relocalized = true
                    self.phase = .scanning
                    self.instruction = "Locked to the saved scan. Point at spines and labels."
                }
            default:
                self.normalSince = nil
                self.instruction = "Move slowly until this room locks onto the saved scan."
            }
        }
    }

    private func absorb(_ found: [(ShelfDraftItem, Data?)]) {
        var next = drafts
        var thumbs = thumbnails
        for (item, jpeg) in found {
            let before = next
            next = ShelfSightingMerge.absorb(next, incoming: item)
            if let kept = next.first(where: { ShelfSightingMerge.fold($0.label) == ShelfSightingMerge.fold(item.label) && ($0.position - item.position).length <= ShelfSightingMerge.defaultRadius }) {
                if thumbs[kept.id] == nil || item.confidence >= (before.first(where: { $0.id == kept.id })?.confidence ?? 0) {
                    if let jpeg { thumbs[kept.id] = jpeg }
                }
            } else if let jpeg {
                thumbs[item.id] = jpeg
            }
        }
        drafts = next
        thumbnails = thumbs
        foundCount = next.count
        if next.isEmpty {
            instruction = relocalized
                ? "Locked to the saved scan. Point at spines and labels."
                : "Point at spines and labels. Items pin where LiDAR sees them."
        } else {
            instruction = next.count == 1 ? "1 item found. Keep scanning, then review." : "\(next.count) items found. Keep scanning, then review."
        }
    }

    private func recognise(_ capture: ShelfFrameCapture) -> [(ShelfDraftItem, Data?)] {
        let cgImage = capture.image
        var boxes: [ShelfSighting] = []
        boxes.append(contentsOf: textSightings(in: cgImage, capture: capture))
        boxes.append(contentsOf: rectangleSightings(in: cgImage, capture: capture, existing: boxes))
        var results: [(ShelfDraftItem, Data?)] = []
        for sighting in boxes {
            guard let item = pin(sighting, capture: capture) else { continue }
            results.append((item, sighting.jpeg))
        }
        return results
    }

    private func textSightings(in image: CGImage, capture: ShelfFrameCapture) -> [ShelfSighting] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["en-US", "sv-SE"]
        request.minimumTextHeight = 0.012
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        try? handler.perform([request])
        let observations = request.results ?? []
        return observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let label = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard label.count >= 2, observation.confidence >= 0.35 else { return nil }
            let box = observation.boundingBox
            guard box.width * box.height >= 0.0008 else { return nil }
            return makeSighting(
                label: label,
                category: "",
                confidence: Double(observation.confidence),
                box: box,
                image: image,
                capture: capture
            )
        }
    }

    private func rectangleSightings(
        in image: CGImage,
        capture: ShelfFrameCapture,
        existing: [ShelfSighting]
    ) -> [ShelfSighting] {
        let request = VNDetectRectanglesRequest()
        request.minimumAspectRatio = 0.15
        request.maximumAspectRatio = 1.0
        request.minimumSize = 0.04
        request.maximumObservations = 12
        request.quadratureTolerance = 25
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        try? handler.perform([request])
        var found: [ShelfSighting] = []
        for rectangle in request.results ?? [] {
            let box = rectangle.boundingBox
            if existing.contains(where: { $0.box.intersects(box) && overlap($0.box, box) > 0.35 }) {
                continue
            }
            guard let crop = crop(image, box: box) else { continue }
            let text = recogniseText(in: crop)
            let classified = classify(crop)
            let lookUp = visualLookUp(crop)
            let label = text?.label ?? lookUp ?? classified?.label
            guard let label, label.count >= 2 else { continue }
            let confidence = text?.confidence ?? classified?.confidence ?? 0.4
            guard confidence >= 0.3 else { continue }
            found.append(ShelfSighting(
                label: label,
                category: classified?.label ?? lookUp ?? "item",
                confidence: confidence,
                box: box,
                jpeg: jpeg(from: crop)
            ))
        }
        return found
    }

    private func makeSighting(
        label: String,
        category: String,
        confidence: Double,
        box: CGRect,
        image: CGImage,
        capture: ShelfFrameCapture
    ) -> ShelfSighting? {
        let cropImage = crop(image, box: box)
        let classified = cropImage.flatMap(classify)
        return ShelfSighting(
            label: label,
            category: classified?.label ?? category,
            confidence: confidence,
            box: box,
            jpeg: cropImage.flatMap(jpeg(from:))
        )
    }

    private func pin(_ sighting: ShelfSighting, capture: ShelfFrameCapture) -> ShelfDraftItem? {
        guard let home, let roomID else { return nil }
        let pixel = DepthUnproject.imagePixel(
            visionMidX: sighting.box.midX,
            visionMidY: sighting.box.midY,
            imageWidth: capture.imageWidth,
            imageHeight: capture.imageHeight
        )
        guard let depth = capture.depth(atImageX: pixel.x, imageY: pixel.y) else { return nil }
        guard let world = DepthUnproject.worldPoint(
            imageX: pixel.x,
            imageY: pixel.y,
            depth: depth,
            pose: capture.pose
        ) else { return nil }
        let room = ItemScanCoordinates.roomPoint(
            world: world,
            roomID: roomID,
            home: home,
            relocalized: relocalized
        )
        return ShelfDraftItem(
            label: sighting.label,
            category: sighting.category.isEmpty ? "shelf" : sighting.category,
            position: room,
            confidence: sighting.confidence
        )
    }

    private func recogniseText(in image: CGImage) -> (label: String, confidence: Double)? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["en-US", "sv-SE"]
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        try? handler.perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first }
        guard let best = lines.max(by: { $0.confidence < $1.confidence }) else { return nil }
        let label = best.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard label.count >= 2 else { return nil }
        return (label, Double(best.confidence))
    }

    private func classify(_ image: CGImage) -> (label: String, confidence: Double)? {
        let request = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        try? handler.perform([request])
        guard let best = request.results?.first, best.confidence >= 0.18 else { return nil }
        let label = best.identifier.replacingOccurrences(of: "_", with: " ")
        return (label, Double(best.confidence))
    }

    private func visualLookUp(_ image: CGImage) -> String? {
        guard ImageAnalyzer.isSupported else { return nil }
        let analyzer = ImageAnalyzer()
        let configuration = ImageAnalyzer.Configuration([.visualLookUp, .text])
        let semaphore = DispatchSemaphore(value: 0)
        var label: String?
        Task {
            defer { semaphore.signal() }
            guard let analysis = try? await analyzer.analyze(image, orientation: .up, configuration: configuration) else { return }
            let transcript = analysis.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if transcript.count >= 2 {
                label = transcript.split(separator: "\n").first.map(String.init)
            }
        }
        _ = semaphore.wait(timeout: .now() + 0.8)
        return label
    }

    private func crop(_ image: CGImage, box: CGRect) -> CGImage? {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let rect = CGRect(
            x: box.minX * width,
            y: (1 - box.maxY) * height,
            width: box.width * width,
            height: box.height * height
        ).integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard rect.width >= 8, rect.height >= 8 else { return nil }
        return image.cropping(to: rect)
    }

    private func jpeg(from image: CGImage) -> Data? {
        ScanFrameImage.jpeg(from: UIImage(cgImage: image), maxEdge: 480, quality: 0.78)
    }

    private func overlap(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull else { return 0 }
        let union = lhs.width * lhs.height + rhs.width * rhs.height - intersection.width * intersection.height
        guard union > 0 else { return 0 }
        return (intersection.width * intersection.height) / union
    }
}

private struct ShelfSighting {
    var label: String
    var category: String
    var confidence: Double
    var box: CGRect
    var jpeg: Data?
}

private struct ShelfFrameCapture {
    var image: CGImage
    var pose: ScanCameraPose
    var imageWidth: Double
    var imageHeight: Double
    var depthValues: [Float]
    var depthWidth: Int
    var depthHeight: Int
    var confidence: [UInt8]?

    init?(frame: ARFrame) {
        guard let depth = frame.smoothedSceneDepth ?? frame.sceneDepth else { return nil }
        let source = CIImage(cvPixelBuffer: frame.capturedImage)
        let context = CIContext(options: nil)
        guard let cgImage = context.createCGImage(source, from: source.extent) else { return nil }
        image = cgImage
        pose = ScanFrameImage.pose(from: frame)
        imageWidth = pose.imageWidth
        imageHeight = pose.imageHeight
        guard let copied = Self.copyDepth(depth.depthMap) else { return nil }
        depthValues = copied.values
        depthWidth = copied.width
        depthHeight = copied.height
        confidence = depth.confidenceMap.flatMap(Self.copyConfidence)
    }

    func depth(atImageX imageX: Double, imageY: Double) -> Double? {
        guard imageWidth > 1, imageHeight > 1, depthWidth > 0, depthHeight > 0 else { return nil }
        let dx = Int((imageX / imageWidth) * Double(depthWidth))
        let dy = Int((imageY / imageHeight) * Double(depthHeight))
        var samples: [Float] = []
        for y in (dy - 1)...(dy + 1) {
            for x in (dx - 1)...(dx + 1) {
                guard x >= 0, y >= 0, x < depthWidth, y < depthHeight else { continue }
                if let confidence, confidence[y * depthWidth + x] < 1 { continue }
                let value = depthValues[y * depthWidth + x]
                if value.isFinite, value > 0.05, value < 8 { samples.append(value) }
            }
        }
        guard !samples.isEmpty else { return nil }
        samples.sort()
        return Double(samples[samples.count / 2])
    }

    private static func copyDepth(_ buffer: CVPixelBuffer) -> (width: Int, height: Int, values: [Float])? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_DepthFloat32,
              let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        var values = Array(repeating: Float(0), count: width * height)
        for y in 0..<height {
            let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: Float.self)
            for x in 0..<width {
                values[y * width + x] = row[x]
            }
        }
        return (width, height, values)
    }

    private static func copyConfidence(_ buffer: CVPixelBuffer) -> [UInt8]? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        var values = Array(repeating: UInt8(0), count: width * height)
        for y in 0..<height {
            let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                values[y * width + x] = row[x]
            }
        }
        return values
    }
}

struct ShelfScanRepresentable: UIViewRepresentable {
    let session: ARSession

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView()
        view.session = session
        view.automaticallyUpdatesLighting = true
        return view
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {
        uiView.session = session
    }
}
