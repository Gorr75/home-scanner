import Foundation

/// Detection class drawn as one marker inside a camera's view cone.
public enum YardDetectionClass: String, Codable, Sendable, Equatable, CaseIterable {
    case person
    case vehicle
    case animal

    public var label: String {
        switch self {
        case .person: return "Person"
        case .vehicle: return "Vehicle"
        case .animal: return "Animal"
        }
    }
}

/// Outdoor camera placed on the yard. Position is metres in the aligned home space.
/// Heading is radians: 0 looks toward +Z, positive turns toward +X.
public struct YardCameraPin: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var position: Vec3
    public var heading: Double
    /// Horizontal field of view in degrees.
    public var fieldOfView: Double
    /// How far the view cone reaches, in metres.
    public var range: Double
    public var cameraEntityId: String?
    public var personEntityId: String?
    public var vehicleEntityId: String?
    public var animalEntityId: String?
    public var motionEntityId: String?
    public var eventEntityId: String?

    public init(
        id: UUID = UUID(),
        name: String = "Camera",
        position: Vec3,
        heading: Double = 0,
        fieldOfView: Double = YardCameraCone.defaultFieldOfView,
        range: Double = YardCameraCone.defaultRange,
        cameraEntityId: String? = nil,
        personEntityId: String? = nil,
        vehicleEntityId: String? = nil,
        animalEntityId: String? = nil,
        motionEntityId: String? = nil,
        eventEntityId: String? = nil
    ) {
        self.id = id
        self.name = name
        self.position = position
        self.heading = heading
        self.fieldOfView = fieldOfView
        self.range = range
        self.cameraEntityId = cameraEntityId
        self.personEntityId = personEntityId
        self.vehicleEntityId = vehicleEntityId
        self.animalEntityId = animalEntityId
        self.motionEntityId = motionEntityId
        self.eventEntityId = eventEntityId
    }

    public static func placed(x: Double, z: Double, y: Double = 2.4) -> YardCameraPin {
        YardCameraPin(position: Vec3(x: x, y: y, z: z))
    }

    public func clamped() -> YardCameraPin {
        var copy = self
        copy.heading = YardCameraCone.normalizedHeading(heading)
        copy.fieldOfView = YardCameraCone.clampedFieldOfView(fieldOfView)
        copy.range = YardCameraCone.clampedRange(range)
        copy.cameraEntityId = CameraLink.canonicalCameraID(cameraEntityId)
        copy.personEntityId = YardCameraSuggest.canonicalDetectionID(personEntityId)
        copy.vehicleEntityId = YardCameraSuggest.canonicalDetectionID(vehicleEntityId)
        copy.animalEntityId = YardCameraSuggest.canonicalDetectionID(animalEntityId)
        copy.motionEntityId = YardCameraSuggest.canonicalDetectionID(motionEntityId)
        copy.eventEntityId = YardCameraSuggest.canonicalDetectionID(eventEntityId)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.name = trimmed.isEmpty ? "Camera" : trimmed
        return copy
    }

    public func entityID(for kind: YardDetectionClass) -> String? {
        switch kind {
        case .person: return personEntityId
        case .vehicle: return vehicleEntityId
        case .animal: return animalEntityId
        }
    }

    public var watchedEntityIDs: [String] {
        var ids: [String] = []
        for raw in [cameraEntityId, personEntityId, vehicleEntityId, animalEntityId, motionEntityId, eventEntityId] {
            guard let raw, case .valid(let id) = EntityIDRules.check(raw) else { continue }
            if !ids.contains(id) { ids.append(id) }
        }
        return ids
    }
}

/// Suggested Home Assistant links for one UniFi Protect (or similar) camera.
public struct YardCameraSuggestion: Equatable, Sendable {
    public var cameraEntityId: String?
    public var personEntityId: String?
    public var vehicleEntityId: String?
    public var animalEntityId: String?
    public var motionEntityId: String?
    public var eventEntityId: String?

    public init(
        cameraEntityId: String? = nil,
        personEntityId: String? = nil,
        vehicleEntityId: String? = nil,
        animalEntityId: String? = nil,
        motionEntityId: String? = nil,
        eventEntityId: String? = nil
    ) {
        self.cameraEntityId = cameraEntityId
        self.personEntityId = personEntityId
        self.vehicleEntityId = vehicleEntityId
        self.animalEntityId = animalEntityId
        self.motionEntityId = motionEntityId
        self.eventEntityId = eventEntityId
    }
}

/// Matches detection entities that share a camera's device or name prefix.
public enum YardCameraSuggest {
    public static func canonicalDetectionID(_ raw: String?) -> String? {
        guard let raw, case .valid(let id) = EntityIDRules.check(raw) else { return nil }
        let domain = domain(of: id)
        guard domain == "binary_sensor" || domain == "event" else { return nil }
        return id
    }

    /// `camera.front_door` → `front_door`. Also accepts a bare object id.
    public static func prefix(from raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if case .valid(let id) = EntityIDRules.check(value) {
            return objectID(of: id)
        }
        let slug = value
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "-", with: "_")
        guard !slug.isEmpty, slug.allSatisfy({ $0 == "_" || $0.isLetter || $0.isNumber }) else { return nil }
        return slug
    }

    public static func suggestions(
        cameraEntityId: String?,
        name: String,
        catalog: [HAEntityRecord]
    ) -> YardCameraSuggestion {
        let prefixes = uniquePrefixes(cameraEntityId: cameraEntityId, name: name, catalog: catalog)
        var suggestion = YardCameraSuggestion(cameraEntityId: CameraLink.canonicalCameraID(cameraEntityId))
        if suggestion.cameraEntityId == nil {
            suggestion.cameraEntityId = firstCamera(matching: prefixes, in: catalog)
        }
        suggestion.personEntityId = firstDetection(kind: .person, prefixes: prefixes, in: catalog)
        suggestion.vehicleEntityId = firstDetection(kind: .vehicle, prefixes: prefixes, in: catalog)
        suggestion.animalEntityId = firstDetection(kind: .animal, prefixes: prefixes, in: catalog)
        suggestion.motionEntityId = firstMotion(prefixes: prefixes, in: catalog)
        suggestion.eventEntityId = firstEvent(prefixes: prefixes, in: catalog)
        return suggestion
    }

    public static func apply(_ suggestion: YardCameraSuggestion, to pin: YardCameraPin) -> YardCameraPin {
        var copy = pin
        if copy.cameraEntityId == nil { copy.cameraEntityId = suggestion.cameraEntityId }
        if copy.personEntityId == nil { copy.personEntityId = suggestion.personEntityId }
        if copy.vehicleEntityId == nil { copy.vehicleEntityId = suggestion.vehicleEntityId }
        if copy.animalEntityId == nil { copy.animalEntityId = suggestion.animalEntityId }
        if copy.motionEntityId == nil { copy.motionEntityId = suggestion.motionEntityId }
        if copy.eventEntityId == nil { copy.eventEntityId = suggestion.eventEntityId }
        return copy.clamped()
    }

    private static func uniquePrefixes(
        cameraEntityId: String?,
        name: String,
        catalog: [HAEntityRecord]
    ) -> [String] {
        var prefixes: [String] = []
        if let cameraEntityId, let prefix = prefix(from: cameraEntityId) {
            prefixes.append(prefix)
        }
        if let prefix = prefix(from: name), !prefixes.contains(prefix) {
            prefixes.append(prefix)
        }
        if let camera = catalog.first(where: { CameraLink.canonicalCameraID($0.entityId) == CameraLink.canonicalCameraID(cameraEntityId) }),
           let friendly = camera.friendlyName,
           let prefix = prefix(from: friendly),
           !prefixes.contains(prefix) {
            prefixes.append(prefix)
        }
        return prefixes
    }

    private static func firstCamera(matching prefixes: [String], in catalog: [HAEntityRecord]) -> String? {
        for prefix in prefixes {
            if let match = catalog.first(where: {
                CameraLink.isCameraEntity($0.entityId) && objectID(of: $0.entityId) == prefix
            }) {
                return CameraLink.canonicalCameraID(match.entityId)
            }
        }
        return nil
    }

    private static func firstDetection(
        kind: YardDetectionClass,
        prefixes: [String],
        in catalog: [HAEntityRecord]
    ) -> String? {
        let needles: [String]
        switch kind {
        case .person: needles = ["person"]
        case .vehicle: needles = ["vehicle", "car"]
        case .animal: needles = ["animal", "pet"]
        }
        return firstMatch(prefixes: prefixes, domains: ["binary_sensor", "event"], needles: needles, in: catalog)
    }

    private static func firstMotion(prefixes: [String], in catalog: [HAEntityRecord]) -> String? {
        firstMatch(prefixes: prefixes, domains: ["binary_sensor"], needles: ["motion"], in: catalog)
    }

    private static func firstEvent(prefixes: [String], in catalog: [HAEntityRecord]) -> String? {
        firstMatch(
            prefixes: prefixes,
            domains: ["event"],
            needles: ["person", "vehicle", "animal", "smart"],
            in: catalog
        )
    }

    private static func firstMatch(
        prefixes: [String],
        domains: [String],
        needles: [String],
        in catalog: [HAEntityRecord]
    ) -> String? {
        for prefix in prefixes {
            for record in catalog {
                guard case .valid(let id) = EntityIDRules.check(record.entityId) else { continue }
                guard domains.contains(domain(of: id)) else { continue }
                let object = objectID(of: id)
                guard object == prefix || object.hasPrefix(prefix + "_") else { continue }
                let haystack = object + " " + (record.friendlyName ?? "").lowercased()
                if needles.contains(where: { haystack.contains($0) }) {
                    return id
                }
            }
        }
        return nil
    }

    private static func domain(of entityId: String) -> String {
        String(entityId.split(separator: ".").first ?? "")
    }

    private static func objectID(of entityId: String) -> String {
        let parts = entityId.split(separator: ".", maxSplits: 1)
        return parts.count == 2 ? String(parts[1]) : entityId
    }
}

/// View-cone geometry on the ground plane.
public enum YardCameraCone {
    public static let defaultFieldOfView = 80.0
    public static let defaultRange = 12.0
    public static let minFieldOfView = 20.0
    public static let maxFieldOfView = 160.0
    public static let minRange = 2.0
    public static let maxRange = 40.0

    public static func clampedFieldOfView(_ value: Double) -> Double {
        min(maxFieldOfView, max(minFieldOfView, value.isFinite ? value : defaultFieldOfView))
    }

    public static func clampedRange(_ value: Double) -> Double {
        min(maxRange, max(minRange, value.isFinite ? value : defaultRange))
    }

    public static func normalizedHeading(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        var heading = value.truncatingRemainder(dividingBy: .pi * 2)
        if heading > .pi { heading -= .pi * 2 }
        if heading < -.pi { heading += .pi * 2 }
        return heading
    }

    public static func forward(heading: Double) -> Vec3 {
        Vec3(x: sin(heading), y: 0, z: cos(heading))
    }

    public static func right(heading: Double) -> Vec3 {
        Vec3(x: cos(heading), y: 0, z: -sin(heading))
    }

    public static func contains(_ point: Vec3, camera: YardCameraPin) -> Bool {
        let pin = camera.clamped()
        let dx = point.x - pin.position.x
        let dz = point.z - pin.position.z
        let distance = (dx * dx + dz * dz).squareRoot()
        guard distance <= pin.range + 1e-6 else { return false }
        if distance < 1e-6 { return true }
        let heading = atan2(dx, dz)
        let delta = abs(normalizedHeading(heading - pin.heading))
        return delta <= (pin.fieldOfView * .pi / 180) / 2 + 1e-6
    }

    /// Ground polygon: camera origin, then the far arc.
    public static func polygon(camera: YardCameraPin, segments: Int = 16) -> [Vec3] {
        let pin = camera.clamped()
        let count = max(4, segments)
        let half = (pin.fieldOfView * .pi / 180) / 2
        var points = [Vec3(x: pin.position.x, y: 0.04, z: pin.position.z)]
        for index in 0...count {
            let t = Double(index) / Double(count)
            let angle = pin.heading - half + t * (half * 2)
            let reach = forward(heading: angle).scaled(pin.range)
            points.append(Vec3(
                x: pin.position.x + reach.x,
                y: 0.04,
                z: pin.position.z + reach.z
            ))
        }
        return points
    }

    public static func headingHandle(camera: YardCameraPin) -> Vec3 {
        handle(camera: camera, distanceFactor: 0.55, headingOffset: 0)
    }

    public static func rangeHandle(camera: YardCameraPin) -> Vec3 {
        handle(camera: camera, distanceFactor: 1, headingOffset: 0)
    }

    public static func fieldOfViewHandle(camera: YardCameraPin, side: Double) -> Vec3 {
        let pin = camera.clamped()
        let half = (pin.fieldOfView * .pi / 180) / 2
        return handle(camera: pin, distanceFactor: 0.82, headingOffset: side >= 0 ? half : -half)
    }

    /// Point inside the cone, nudged toward the centre. Class offsets keep markers apart.
    public static func markerAnchor(camera: YardCameraPin, kind: YardDetectionClass) -> Vec3 {
        let pin = camera.clamped()
        let lateral: Double
        switch kind {
        case .person: lateral = 0
        case .vehicle: lateral = 0.16
        case .animal: lateral = -0.16
        }
        let half = (pin.fieldOfView * .pi / 180) / 2
        let offset = max(-half * 0.45, min(half * 0.45, lateral))
        let reach = pin.range * 0.58
        let direction = forward(heading: pin.heading + offset)
        return Vec3(
            x: pin.position.x + direction.x * reach,
            y: 0.02,
            z: pin.position.z + direction.z * reach
        )
    }

    /// Gentle drift that stays inside the cone. Deterministic from time and ids.
    public static func driftedPosition(
        camera: YardCameraPin,
        kind: YardDetectionClass,
        at time: TimeInterval
    ) -> Vec3 {
        let pin = camera.clamped()
        let anchor = markerAnchor(camera: pin, kind: kind)
        let seed = Double(pin.id.uuidString.utf8.reduce(0) { $0 &+ Int($1) } + kind.rawValue.utf8.count)
        let wobble = sin(time * 0.55 + seed) * 0.35
        let sway = cos(time * 0.41 + seed * 0.3) * 0.22
        let along = forward(heading: pin.heading).scaled(wobble)
        let across = right(heading: pin.heading).scaled(sway)
        var point = Vec3(x: anchor.x + along.x + across.x, y: 0.02, z: anchor.z + along.z + across.z)
        if !contains(point, camera: pin) {
            point = anchor
        }
        return point
    }

    public static func heading(from camera: YardCameraPin, toward point: Vec3) -> Double {
        normalizedHeading(atan2(point.x - camera.position.x, point.z - camera.position.z))
    }

    public static func range(from camera: YardCameraPin, to point: Vec3) -> Double {
        let dx = point.x - camera.position.x
        let dz = point.z - camera.position.z
        return clampedRange((dx * dx + dz * dz).squareRoot())
    }

    public static func fieldOfView(from camera: YardCameraPin, to point: Vec3) -> Double {
        let heading = heading(from: camera, toward: point)
        let delta = abs(normalizedHeading(heading - camera.heading))
        return clampedFieldOfView(delta * 2 * 180 / .pi)
    }

    private static func handle(camera: YardCameraPin, distanceFactor: Double, headingOffset: Double) -> Vec3 {
        let pin = camera.clamped()
        let reach = forward(heading: pin.heading + headingOffset).scaled(pin.range * distanceFactor)
        return Vec3(x: pin.position.x + reach.x, y: 0.08, z: pin.position.z + reach.z)
    }
}

/// One visible marker. Opacity falls after the detection clears.
public struct YardDetectionMarker: Equatable, Sendable, Identifiable {
    public var cameraId: UUID
    public var kind: YardDetectionClass
    public var position: Vec3
    public var opacity: Double
    public var cameraEntityId: String?
    public var cameraName: String

    public var id: String { "\(cameraId.uuidString)|\(kind.rawValue)" }

    public init(
        cameraId: UUID,
        kind: YardDetectionClass,
        position: Vec3,
        opacity: Double,
        cameraEntityId: String?,
        cameraName: String
    ) {
        self.cameraId = cameraId
        self.kind = kind
        self.position = position
        self.opacity = opacity
        self.cameraEntityId = cameraEntityId
        self.cameraName = cameraName
    }
}

public struct YardDetectionMemory: Equatable, Sendable {
    public var active: [String: Bool]
    public var clearedAt: [String: Date]
    public var previousEventState: [String: String]

    public init(
        active: [String: Bool] = [:],
        clearedAt: [String: Date] = [:],
        previousEventState: [String: String] = [:]
    ) {
        self.active = active
        self.clearedAt = clearedAt
        self.previousEventState = previousEventState
    }

    public static let empty = YardDetectionMemory()
}

/// Pure detection-state and marker lifecycle. One marker per camera per class.
public enum YardDetection {
    public static let fadeDuration: TimeInterval = 4
    public static let eventHold: TimeInterval = 20

    public static func key(cameraId: UUID, kind: YardDetectionClass) -> String {
        "\(cameraId.uuidString)|\(kind.rawValue)"
    }

    public static func isDetected(_ snapshot: EntitySnapshot?, now: Date) -> Bool {
        guard let snapshot else { return false }
        let state = snapshot.state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if snapshot.domain == "binary_sensor" || snapshot.domain == "switch" {
            return state == "on"
        }
        if snapshot.domain == "event" {
            if state == "unknown" || state == "unavailable" || state.isEmpty { return false }
            if let stamp = parseEventDate(snapshot.state) {
                return now.timeIntervalSince(stamp) <= eventHold && now.timeIntervalSince(stamp) >= -2
            }
            return state == "on"
        }
        return state == "on"
    }

    public static func observe(
        memory: YardDetectionMemory,
        cameras: [YardCameraPin],
        snapshots: [String: EntitySnapshot],
        now: Date,
        paused: Bool
    ) -> (YardDetectionMemory, [YardDetectionMarker]) {
        var next = memory
        var markers: [YardDetectionMarker] = []
        let time = now.timeIntervalSince1970

        for camera in cameras {
            let pin = camera.clamped()
            for kind in YardDetectionClass.allCases {
                let slot = key(cameraId: pin.id, kind: kind)
                let detected = isClassDetected(pin, kind: kind, snapshots: snapshots, memory: next, now: now)
                if detected {
                    next.active[slot] = true
                    next.clearedAt[slot] = nil
                } else if next.active[slot] == true {
                    next.active[slot] = false
                    next.clearedAt[slot] = now
                }

                let opacity: Double
                if next.active[slot] == true {
                    opacity = 1
                } else if let cleared = next.clearedAt[slot] {
                    let elapsed = now.timeIntervalSince(cleared)
                    if elapsed >= fadeDuration {
                        next.clearedAt[slot] = nil
                        continue
                    }
                    opacity = max(0, 1 - elapsed / fadeDuration)
                } else {
                    continue
                }

                let position = paused
                    ? YardCameraCone.markerAnchor(camera: pin, kind: kind)
                    : YardCameraCone.driftedPosition(camera: pin, kind: kind, at: time)
                markers.append(YardDetectionMarker(
                    cameraId: pin.id,
                    kind: kind,
                    position: position,
                    opacity: opacity,
                    cameraEntityId: pin.cameraEntityId,
                    cameraName: pin.name
                ))
            }
            rememberEvents(pin, snapshots: snapshots, memory: &next)
        }
        return (next, markers)
    }

    /// Rising smart-detection that can drive the existing kiosk event zoom.
    public static func zoomRoom(
        cameras: [YardCameraPin],
        snapshots: [String: EntitySnapshot],
        memory: YardDetectionMemory,
        now: Date
    ) -> UUID? {
        for camera in cameras {
            for kind in YardDetectionClass.allCases {
                let slot = key(cameraId: camera.id, kind: kind)
                let detected = isClassDetected(camera, kind: kind, snapshots: snapshots, memory: memory, now: now)
                if detected && memory.active[slot] != true {
                    return camera.id
                }
            }
        }
        return nil
    }

    public static func demoSnapshots(
        cameras: [YardCameraPin],
        now: Date
    ) -> [String: EntitySnapshot] {
        var map: [String: EntitySnapshot] = [:]
        let cycle = now.timeIntervalSince1970.truncatingRemainder(dividingBy: 30)
        for (index, camera) in cameras.enumerated() {
            let pin = camera.clamped()
            let phase = (cycle + Double(index) * 7).truncatingRemainder(dividingBy: 30)
            let personOn = phase < 8
            let vehicleOn = phase >= 8 && phase < 16
            let animalOn = phase >= 16 && phase < 22
            writeDemo(&map, id: pin.personEntityId ?? demoID(pin, kind: .person), on: personOn, name: "\(pin.name) person")
            writeDemo(&map, id: pin.vehicleEntityId ?? demoID(pin, kind: .vehicle), on: vehicleOn, name: "\(pin.name) vehicle")
            writeDemo(&map, id: pin.animalEntityId ?? demoID(pin, kind: .animal), on: animalOn, name: "\(pin.name) animal")
        }
        return map
    }

    public static func camerasForDemo(_ cameras: [YardCameraPin]) -> [YardCameraPin] {
        cameras.map { camera in
            var pin = camera.clamped()
            if pin.personEntityId == nil { pin.personEntityId = demoID(pin, kind: .person) }
            if pin.vehicleEntityId == nil { pin.vehicleEntityId = demoID(pin, kind: .vehicle) }
            if pin.animalEntityId == nil { pin.animalEntityId = demoID(pin, kind: .animal) }
            return pin
        }
    }

    public static func demoID(_ camera: YardCameraPin, kind: YardDetectionClass) -> String {
        let slug = camera.id.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        return "binary_sensor.demo_\(slug)_\(kind.rawValue)_detected"
    }

    private static func isClassDetected(
        _ camera: YardCameraPin,
        kind: YardDetectionClass,
        snapshots: [String: EntitySnapshot],
        memory: YardDetectionMemory,
        now: Date
    ) -> Bool {
        if isDetected(snapshot(for: camera.entityID(for: kind), in: snapshots), now: now) {
            return true
        }
        if let event = snapshot(for: camera.eventEntityId, in: snapshots), event.domain == "event" {
            let haystack = (event.entityId + " " + (event.friendlyName ?? "")).lowercased()
            let matches: Bool
            switch kind {
            case .person: matches = haystack.contains("person")
            case .vehicle: matches = haystack.contains("vehicle") || haystack.contains("car")
            case .animal: matches = haystack.contains("animal") || haystack.contains("pet")
            }
            if matches, isDetected(event, now: now) { return true }
            if matches, let previous = memory.previousEventState[event.entityId], previous != event.state,
               event.state.lowercased() != "unknown", event.state.lowercased() != "unavailable" {
                return true
            }
        }
        return false
    }

    private static func rememberEvents(
        _ camera: YardCameraPin,
        snapshots: [String: EntitySnapshot],
        memory: inout YardDetectionMemory
    ) {
        guard let id = camera.eventEntityId, let snapshot = snapshot(for: id, in: snapshots) else { return }
        memory.previousEventState[snapshot.entityId] = snapshot.state
    }

    private static func snapshot(for raw: String?, in snapshots: [String: EntitySnapshot]) -> EntitySnapshot? {
        guard let raw, case .valid(let id) = EntityIDRules.check(raw) else { return nil }
        if let exact = snapshots[id] { return exact }
        return snapshots.first { key, value in
            if case .valid(let other) = EntityIDRules.check(key) { return other == id }
            return value.entityId == id
        }?.value
    }

    private static func writeDemo(
        _ map: inout [String: EntitySnapshot],
        id: String,
        on: Bool,
        name: String
    ) {
        guard case .valid(let entityId) = EntityIDRules.check(id) else { return }
        map[entityId] = EntitySnapshot(
            entityId: entityId,
            state: on ? "on" : "off",
            domain: "binary_sensor",
            friendlyName: name
        )
    }

    private static func parseEventDate(_ raw: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: raw) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: raw)
    }
}

extension Home {
    public var placedYardCameras: [YardCameraPin] {
        (yardCameras ?? []).map { $0.clamped() }
    }

    public mutating func upsertYardCamera(_ camera: YardCameraPin) {
        var cameras = yardCameras ?? []
        let pin = camera.clamped()
        if let index = cameras.firstIndex(where: { $0.id == pin.id }) {
            cameras[index] = pin
        } else {
            cameras.append(pin)
        }
        yardCameras = cameras
    }

    public mutating func deleteYardCamera(id: UUID) {
        yardCameras?.removeAll { $0.id == id }
        if yardCameras?.isEmpty == true {
            yardCameras = nil
        }
    }
}
