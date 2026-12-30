import Foundation

/// A candidate recognised during a shelf scan, before the person reviews it.
public struct ShelfDraftItem: Equatable, Identifiable, Sendable {
    public var id: UUID
    public var label: String
    public var category: String
    public var position: Vec3
    public var confidence: Double
    public var shelfLevel: Int?

    public init(
        id: UUID = UUID(),
        label: String,
        category: String,
        position: Vec3,
        confidence: Double = 1,
        shelfLevel: Int? = nil
    ) {
        self.id = id
        self.label = label
        self.category = category
        self.position = position
        self.confidence = confidence
        self.shelfLevel = shelfLevel
    }
}

/// Groups item heights into shelf levels. Level 0 is the lowest cluster.
public enum ShelfClustering {
    /// Typical gap between neighbouring shelves, in meters.
    public static let defaultGap = 0.18

    /// One level index per input height. Nearby heights share a level.
    public static func levels(for heights: [Double], gap: Double = defaultGap) -> [Int] {
        guard !heights.isEmpty else { return [] }
        let threshold = gap.isFinite && gap > 0 ? gap : defaultGap
        let order = heights.enumerated().sorted { lhs, rhs in
            if lhs.element == rhs.element { return lhs.offset < rhs.offset }
            return lhs.element < rhs.element
        }
        var clusterOfSorted = Array(repeating: 0, count: order.count)
        var cluster = 0
        if order.count > 1 {
            for index in 1..<order.count {
                if order[index].element - order[index - 1].element > threshold {
                    cluster += 1
                }
                clusterOfSorted[index] = cluster
            }
        }
        var assigned = Array(repeating: 0, count: heights.count)
        for (sortedIndex, pair) in order.enumerated() {
            assigned[pair.offset] = clusterOfSorted[sortedIndex]
        }
        return assigned
    }

    /// Writes `shelfLevel` from each draft's height.
    public static func assign(_ items: [ShelfDraftItem], gap: Double = defaultGap) -> [ShelfDraftItem] {
        let assigned = levels(for: items.map(\.position.y), gap: gap)
        return zip(items, assigned).map { item, level in
            var copy = item
            copy.shelfLevel = level
            return copy
        }
    }

    /// Recomputes shelf levels for inventory that already has a position.
    public static func assignInventory(_ items: [InventoryItem], gap: Double = defaultGap) -> [InventoryItem] {
        let heights = items.map { $0.position?.y ?? 0 }
        let assigned = levels(for: heights, gap: gap)
        return zip(items, assigned).map { item, level in
            var copy = item
            if item.position != nil {
                copy.shelfLevel = level
            }
            return copy
        }
    }
}

/// Folds repeated sightings of the same label into one draft.
public enum ShelfSightingMerge {
    public static let defaultRadius = 0.14

    public static func absorb(
        _ existing: [ShelfDraftItem],
        incoming: ShelfDraftItem,
        radius: Double = defaultRadius
    ) -> [ShelfDraftItem] {
        let needle = fold(incoming.label)
        guard !needle.isEmpty else { return existing }
        if let index = existing.firstIndex(where: { item in
            fold(item.label) == needle && (item.position - incoming.position).length <= radius
        }) {
            var items = existing
            var kept = items[index]
            let weight = max(kept.confidence, 0.05)
            let incomingWeight = max(incoming.confidence, 0.05)
            let total = weight + incomingWeight
            kept.position = Vec3(
                x: (kept.position.x * weight + incoming.position.x * incomingWeight) / total,
                y: (kept.position.y * weight + incoming.position.y * incomingWeight) / total,
                z: (kept.position.z * weight + incoming.position.z * incomingWeight) / total
            )
            if incoming.confidence > kept.confidence {
                kept.confidence = incoming.confidence
                if !incoming.category.isEmpty { kept.category = incoming.category }
                if incoming.label.count > kept.label.count { kept.label = incoming.label }
            }
            items[index] = kept
            return items
        }
        return existing + [incoming]
    }

    /// Keeps `keepID`, drops `dropID`, and averages their positions.
    public static func merge(_ items: [ShelfDraftItem], keepID: UUID, dropID: UUID) -> [ShelfDraftItem] {
        guard keepID != dropID,
              let keep = items.first(where: { $0.id == keepID }),
              let drop = items.first(where: { $0.id == dropID }) else {
            return items
        }
        var merged = keep
        merged.position = Vec3(
            x: (keep.position.x + drop.position.x) / 2,
            y: (keep.position.y + drop.position.y) / 2,
            z: (keep.position.z + drop.position.z) / 2
        )
        if merged.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged.label = drop.label
        }
        if merged.category.isEmpty { merged.category = drop.category }
        merged.confidence = max(keep.confidence, drop.confidence)
        return items.compactMap { item in
            if item.id == dropID { return nil }
            if item.id == keepID { return merged }
            return item
        }
    }

    public static func fold(_ raw: String) -> String {
        raw.lowercased()
            .replacingOccurrences(of: "[^a-zåäö0-9 ]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: " +", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// One row the global search field can fly to.
public struct ItemSearchHit: Equatable, Identifiable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case inventory
        case pin
        case note
    }

    public var id: UUID
    public var kind: Kind
    public var roomID: UUID?
    public var roomName: String
    public var label: String
    public var shelfLevel: Int?
    public var position: Vec3?
    public var score: Double

    public init(
        id: UUID,
        kind: Kind,
        roomID: UUID?,
        roomName: String,
        label: String,
        shelfLevel: Int? = nil,
        position: Vec3?,
        score: Double
    ) {
        self.id = id
        self.kind = kind
        self.roomID = roomID
        self.roomName = roomName
        self.label = label
        self.shelfLevel = shelfLevel
        self.position = position
        self.score = score
    }
}

/// Ranks inventory, device pins, and notes for a typed or spoken query.
public enum ItemSearch {
    public static func rank(_ query: String, in home: Home, limit: Int = 20) -> [ItemSearchHit] {
        let needle = ShelfSightingMerge.fold(query)
        var hits: [ItemSearchHit] = []
        for room in home.rooms {
            for item in room.inventoryItems {
                let score = needle.isEmpty ? 1 : score(
                    needle: needle,
                    primary: item.name,
                    extras: [item.category, item.brand ?? "", item.model ?? "", item.serial ?? "", item.notes ?? "", room.name]
                )
                guard score > 0 else { continue }
                hits.append(ItemSearchHit(
                    id: item.id,
                    kind: .inventory,
                    roomID: room.id,
                    roomName: room.name,
                    label: item.name.isEmpty ? "Untitled" : item.name,
                    shelfLevel: item.shelfLevel,
                    position: item.position,
                    score: score
                ))
            }
            for note in room.roomAnnotations {
                let score = needle.isEmpty ? 0.4 : score(
                    needle: needle,
                    primary: note.text,
                    extras: [note.transcript ?? "", room.name]
                )
                guard score > 0 else { continue }
                hits.append(ItemSearchHit(
                    id: note.id,
                    kind: .note,
                    roomID: room.id,
                    roomName: room.name,
                    label: note.text.isEmpty ? "Note" : note.text,
                    position: note.position,
                    score: score * 0.85
                ))
            }
        }
        for pin in home.pins {
            let room = pin.roomId.flatMap { home.room(id: $0) }
            let score = needle.isEmpty ? 0.5 : score(
                needle: needle,
                primary: pin.name,
                extras: [pin.kind.label, pin.entityId ?? "", room?.name ?? ""]
            )
            guard score > 0 else { continue }
            hits.append(ItemSearchHit(
                id: pin.id,
                kind: .pin,
                roomID: pin.roomId,
                roomName: room?.name ?? "",
                label: pin.name,
                position: pin.position,
                score: score * 0.9
            ))
        }
        hits.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.label != rhs.label { return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        if limit > 0, hits.count > limit {
            return Array(hits.prefix(limit))
        }
        return hits
    }

    public static func bestInventoryMatch(_ query: String, in home: Home) -> ItemSearchHit? {
        rank(query, in: home, limit: 40).first { $0.kind == .inventory && $0.score >= 40 }
    }

    static func score(needle: String, primary: String, extras: [String]) -> Double {
        let name = ShelfSightingMerge.fold(primary)
        if name == needle { return 100 }
        if name.hasPrefix(needle) { return 86 }
        if name.split(separator: " ").contains(where: { $0.hasPrefix(needle) }) { return 74 }
        if name.contains(needle) { return 62 }
        if needle.split(separator: " ").allSatisfy({ token in name.contains(token) }) && needle.contains(" ") {
            return 58
        }
        for extra in extras {
            let folded = ShelfSightingMerge.fold(extra)
            if folded == needle { return 48 }
            if folded.contains(needle) { return 36 }
        }
        let distance = levenshtein(name, needle)
        if !name.isEmpty, needle.count >= 3, distance <= max(1, needle.count / 4) {
            return 42 - Double(distance)
        }
        return 0
    }

    private static func levenshtein(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs)
        let b = Array(rhs)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }
}

/// A parsed "where is X" / "var är X" question.
public struct WhereIsQuery: Equatable, Sendable {
    public var item: String
    public var language: String

    public init(item: String, language: String) {
        self.item = item
        self.language = language
    }
}

public enum WhereIsParser {
    private static let englishPrefixes = [
        "where is the ", "where is ", "where's the ", "where's ", "where are the ", "where are ",
        "find the ", "find ", "locate the ", "locate ", "look for the ", "look for ",
        "search for the ", "search for "
    ]
    private static let swedishPrefixes = [
        "var är den ", "var är det ", "var är ", "var finns ", "var ligger ",
        "hitta ", "leta efter ", "leta reda på ", "sök efter "
    ]

    /// Pulls the item name out of an English or Swedish locate question.
    public static func parse(_ utterance: String, localeIdentifier: String) -> WhereIsQuery? {
        let folded = ShelfSightingMerge.fold(utterance)
        guard !folded.isEmpty else { return nil }
        let language = AssistConversation.languageCode(localeIdentifier: localeIdentifier)
        let prefixes = language == "sv" ? swedishPrefixes + englishPrefixes : englishPrefixes + swedishPrefixes
        for prefix in prefixes {
            let needle = ShelfSightingMerge.fold(prefix)
            if folded.hasPrefix(needle) {
                let item = String(folded.dropFirst(needle.count)).trimmingCharacters(in: .whitespaces)
                let cleaned = stripFillers(item)
                guard !cleaned.isEmpty else { return nil }
                let detected = swedishPrefixes.contains(where: { ShelfSightingMerge.fold($0) == needle }) ? "sv" : "en"
                return WhereIsQuery(item: cleaned, language: detected)
            }
        }
        return nil
    }

    private static func stripFillers(_ raw: String) -> String {
        var text = raw
        for suffix in [" please", " tack", " nu"] {
            if text.hasSuffix(suffix) {
                text = String(text.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        return text
    }
}

public struct ItemLocateResult: Equatable, Sendable {
    public var speech: String
    public var hit: ItemSearchHit?
    public var hits: [ItemSearchHit]

    public init(speech: String, hit: ItemSearchHit? = nil, hits: [ItemSearchHit] = []) {
        self.speech = speech
        self.hit = hit
        self.hits = hits
    }
}

/// Answers a locate question from the on-device index. Home Assistant is not required.
public enum ItemLocator {
    public static func answer(_ query: WhereIsQuery, in home: Home) -> ItemLocateResult {
        let hits = ItemSearch.rank(query.item, in: home, limit: 8).filter { $0.score >= 36 }
        guard let best = hits.first else {
            let speech = query.language == "sv"
                ? "Jag hittade inte \(query.item) i det här hemmet."
                : "I could not find \(query.item) in this home."
            return ItemLocateResult(speech: speech)
        }
        return ItemLocateResult(speech: spoken(best, language: query.language, extra: hits.count - 1), hit: best, hits: hits)
    }

    public static func spoken(_ hit: ItemSearchHit, language: String, extra: Int = 0) -> String {
        let place: String
        if language == "sv" {
            if let shelf = hit.shelfLevel {
                place = hit.roomName.isEmpty
                    ? "hylla \(shelf + 1)"
                    : "\(hit.roomName), hylla \(shelf + 1)"
            } else {
                place = hit.roomName.isEmpty ? "hemmet" : hit.roomName
            }
            var text = "\(hit.label) finns i \(place)."
            if extra > 0 {
                text += extra == 1 ? " Det finns en till träff." : " Det finns \(extra) träffar till."
            }
            return text
        }
        if let shelf = hit.shelfLevel {
            place = hit.roomName.isEmpty
                ? "shelf \(shelf + 1)"
                : "\(hit.roomName), shelf \(shelf + 1)"
        } else {
            place = hit.roomName.isEmpty ? "this home" : hit.roomName
        }
        var text = "\(hit.label) is in \(place)."
        if extra > 0 {
            text += extra == 1 ? " There is one more match." : " There are \(extra) more matches."
        }
        return text
    }
}

/// Versioned item list written into `layout.json` so Home Assistant can read it later.
public struct ItemIndexDocument: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var items: [ItemIndexEntry]

    public init(version: Int = ItemIndexDocument.currentVersion, items: [ItemIndexEntry]) {
        self.version = version
        self.items = items
    }

    public static func make(from home: Home) -> ItemIndexDocument {
        var items: [ItemIndexEntry] = []
        for room in home.rooms {
            for item in room.inventoryItems {
                guard let position = item.position else { continue }
                items.append(ItemIndexEntry(
                    id: item.id,
                    roomId: room.id,
                    shelfLevel: item.shelfLevel,
                    position: position,
                    label: item.name
                ))
            }
        }
        return ItemIndexDocument(items: items)
    }
}

public struct ItemIndexEntry: Codable, Equatable, Sendable {
    public var id: UUID
    public var roomId: UUID
    public var shelfLevel: Int?
    public var position: Vec3
    public var label: String

    public init(id: UUID, roomId: UUID, shelfLevel: Int?, position: Vec3, label: String) {
        self.id = id
        self.roomId = roomId
        self.shelfLevel = shelfLevel
        self.position = position
        self.label = label
    }
}

/// Maps an ARKit world point into a room's stored scan space.
public enum ItemScanCoordinates {
    /// When the session has relocalised into the home world map, rooms that share
    /// that map keep the world point. A room outside the map is moved back through
    /// its stored placement. Without relocalisation the current session origin is
    /// treated as the room frame.
    public static func roomPoint(world: Vec3, roomID: UUID, home: Home, relocalized: Bool) -> Vec3 {
        guard relocalized else { return world }
        if home.worldMap?.roomIds.contains(roomID) == true {
            return world
        }
        let placement = home.structure?.placements?.first { $0.roomId == roomID }?.transform ?? .identity
        return placement.inverse().applying(world)
    }
}

/// Unprojects a camera pixel with a LiDAR depth sample into ARKit world space.
public enum DepthUnproject {
    /// `imageX` and `imageY` are pixels, origin top-left, matching `ScanCameraPose`.
    public static func worldPoint(
        imageX: Double,
        imageY: Double,
        depth: Double,
        pose: ScanCameraPose
    ) -> Vec3? {
        guard depth.isFinite, depth > 0.05, pose.columns.count == 16 else { return nil }
        guard pose.fx > 1, pose.fy > 1 else { return nil }
        let camera = Vec3(
            x: (imageX - pose.cx) * depth / pose.fx,
            y: (pose.cy - imageY) * depth / pose.fy,
            z: -depth
        )
        return Mat4(m: pose.columns).multiplyPoint(camera)
    }

    /// Vision boxes use a lower-left origin. Convert the box centre to top-left pixels.
    public static func imagePixel(
        visionMidX: Double,
        visionMidY: Double,
        imageWidth: Double,
        imageHeight: Double
    ) -> (x: Double, y: Double) {
        (visionMidX * imageWidth, (1 - visionMidY) * imageHeight)
    }
}

extension InventoryItem {
    /// Builds an inventory row from a reviewed shelf draft.
    public static func fromShelf(_ draft: ShelfDraftItem, photo: String?) -> InventoryItem {
        InventoryItem(
            id: draft.id,
            name: draft.label,
            category: draft.category.isEmpty ? "shelf" : draft.category,
            photos: photo.map { [$0] } ?? [],
            position: draft.position,
            source: .shelf,
            shelfLevel: draft.shelfLevel
        )
    }
}

extension Home {
    /// Device pin that mirrors a placed inventory item, so the room pin list can show it.
    public mutating func upsertItemPin(for item: InventoryItem, in roomID: UUID) {
        guard let position = item.position else { return }
        let pin = DevicePin(
            id: item.id,
            roomId: roomID,
            name: item.name.isEmpty ? "Item" : item.name,
            kind: .other,
            entityId: nil,
            position: position
        )
        upsertPin(pin)
    }

    public mutating func deleteItemPin(id: UUID) {
        if let pin = pins.first(where: { $0.id == id }), pin.kind == .other, pin.entityId == nil {
            deletePin(id: id)
        }
    }
}
