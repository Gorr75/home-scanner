import XCTest
@testable import RoomScanCore

final class ItemIndexTests: XCTestCase {
    func testShelfClusteringGroupsNearbyHeights() {
        let heights = [0.42, 0.48, 1.10, 1.16, 1.80]
        XCTAssertEqual(ShelfClustering.levels(for: heights, gap: 0.18), [0, 0, 1, 1, 2])
        XCTAssertEqual(ShelfClustering.levels(for: [], gap: 0.18), [])
        XCTAssertEqual(ShelfClustering.levels(for: [1.0], gap: 0.18), [0])
    }

    func testShelfClusteringAssignsDraftLevelsFromLowest() {
        let items = [
            ShelfDraftItem(label: "Top", category: "book", position: Vec3(x: 0, y: 1.7, z: 0)),
            ShelfDraftItem(label: "Bottom", category: "book", position: Vec3(x: 0.1, y: 0.4, z: 0)),
            ShelfDraftItem(label: "Middle", category: "book", position: Vec3(x: 0.2, y: 1.05, z: 0))
        ]
        let assigned = ShelfClustering.assign(items, gap: 0.18)
        XCTAssertEqual(assigned.map(\.shelfLevel), [2, 0, 1])
    }

    func testSightingsMergeWhenLabelAndPositionAgree() {
        let first = ShelfDraftItem(
            id: SampleApartment.id(0x91),
            label: "Dune",
            category: "book",
            position: Vec3(x: 1, y: 1.2, z: 0.3),
            confidence: 0.6
        )
        let again = ShelfDraftItem(
            label: "Dune!",
            category: "book",
            position: Vec3(x: 1.04, y: 1.22, z: 0.31),
            confidence: 0.9
        )
        let far = ShelfDraftItem(
            label: "Dune",
            category: "book",
            position: Vec3(x: 2.4, y: 1.2, z: 0.3),
            confidence: 0.8
        )
        let merged = ShelfSightingMerge.absorb(ShelfSightingMerge.absorb([first], incoming: again), incoming: far)
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].id, first.id)
        XCTAssertEqual(merged[0].confidence, 0.9, accuracy: 1e-9)
        XCTAssertEqual(merged[0].position.x, (1 * 0.6 + 1.04 * 0.9) / 1.5, accuracy: 1e-9)
    }

    func testReviewMergeKeepsTheChosenItem() {
        let keep = ShelfDraftItem(id: SampleApartment.id(0x92), label: "Kindred", category: "book", position: Vec3(x: 0, y: 1, z: 0))
        let drop = ShelfDraftItem(id: SampleApartment.id(0x93), label: "Kindred hc", category: "book", position: Vec3(x: 0.2, y: 1.1, z: 0))
        let merged = ShelfSightingMerge.merge([keep, drop], keepID: keep.id, dropID: drop.id)
        XCTAssertEqual(merged.map(\.id), [keep.id])
        XCTAssertEqual(merged[0].position.x, 0.1, accuracy: 1e-9)
        XCTAssertEqual(merged[0].label, "Kindred")
    }

    func testSearchRanksExactNameAboveRoomAndNotes() {
        var home = SampleApartment.make()
        home.upsertInventory(
            InventoryItem(
                id: SampleApartment.id(0x94),
                name: "Dune",
                category: "book",
                position: Vec3(x: 0.4, y: 1.2, z: 0.2),
                source: .shelf,
                shelfLevel: 1
            ),
            in: SampleApartment.livingRoomID
        )
        home.upsertInventory(
            InventoryItem(
                id: SampleApartment.id(0x95),
                name: "Dune Messiah",
                category: "book",
                position: Vec3(x: 0.5, y: 1.2, z: 0.2),
                source: .shelf,
                shelfLevel: 1
            ),
            in: SampleApartment.livingRoomID
        )
        home.upsertAnnotation(
            RoomAnnotation.note(at: Vec3(x: 1, y: 1, z: 1), text: "Dune poster", id: SampleApartment.id(0x96)),
            in: SampleApartment.kitchenID
        )
        let hits = ItemSearch.rank("Dune", in: home)
        XCTAssertEqual(hits.first?.label, "Dune")
        XCTAssertEqual(hits.first?.kind, .inventory)
        XCTAssertGreaterThan(hits[0].score, hits[1].score)
        XCTAssertTrue(hits.contains { $0.label == "Dune Messiah" })
        XCTAssertEqual(ItemSearch.bestInventoryMatch("dune", in: home)?.id, SampleApartment.id(0x94))
    }

    func testWhereIsParserReadsEnglishAndSwedish() {
        XCTAssertEqual(
            WhereIsParser.parse("Where is the Dune?", localeIdentifier: "en-US"),
            WhereIsQuery(item: "dune", language: "en")
        )
        XCTAssertEqual(
            WhereIsParser.parse("where's my keys please", localeIdentifier: "en-GB")?.item,
            "my keys"
        )
        XCTAssertEqual(
            WhereIsParser.parse("Var är Dune?", localeIdentifier: "sv-SE"),
            WhereIsQuery(item: "dune", language: "sv")
        )
        XCTAssertEqual(
            WhereIsParser.parse("Hitta skruvmejseln tack", localeIdentifier: "sv")?.item,
            "skruvmejseln"
        )
        XCTAssertNil(WhereIsParser.parse("Turn on the kitchen light", localeIdentifier: "en-US"))
        XCTAssertNil(WhereIsParser.parse("Tänd lampan", localeIdentifier: "sv-SE"))
    }

    func testLocatorAnswersFromTheIndexWithoutHomeAssistant() {
        var home = SampleApartment.make()
        home.upsertInventory(
            InventoryItem(
                id: SampleApartment.id(0x97),
                name: "Dune",
                category: "book",
                position: Vec3(x: 0.4, y: 1.2, z: 0.2),
                source: .shelf,
                shelfLevel: 1
            ),
            in: SampleApartment.livingRoomID
        )
        let english = ItemLocator.answer(WhereIsQuery(item: "dune", language: "en"), in: home)
        XCTAssertEqual(english.hit?.roomName, "Living room")
        XCTAssertEqual(english.speech, "Dune is in Living room, shelf 2.")
        let swedish = ItemLocator.answer(WhereIsQuery(item: "dune", language: "sv"), in: home)
        XCTAssertEqual(swedish.speech, "Dune finns i Living room, hylla 2.")
        let missing = ItemLocator.answer(WhereIsQuery(item: "stapler", language: "en"), in: home)
        XCTAssertNil(missing.hit)
        XCTAssertTrue(missing.speech.contains("stapler"))
    }

    func testLayoutExportIncludesVersionedItemIndex() throws {
        var home = SampleApartment.make()
        let itemID = SampleApartment.id(0x98)
        home.upsertInventory(
            InventoryItem(
                id: itemID,
                name: "Dune",
                category: "book",
                photos: [MediaPaths.inventoryPhoto(itemID, index: 1)],
                position: Vec3(x: 0.42, y: 1.25, z: 0.18),
                source: .shelf,
                shelfLevel: 2
            ),
            in: SampleApartment.livingRoomID
        )
        let encoded = try HomeLayoutDocument(home: home).encode()
        let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertTrue(text.contains("\"item_index\""))
        XCTAssertTrue(text.contains("\"shelf_level\""))
        XCTAssertTrue(text.contains("\"room_id\""))
        XCTAssertTrue(text.contains("\"label\""))
        XCTAssertFalse(text.contains("itemIndex"))
        let decoded = try HomeLayoutDocument.decode(encoded)
        XCTAssertEqual(decoded.itemIndex?.version, 1)
        let entry = try XCTUnwrap(decoded.itemIndex?.items.first)
        XCTAssertEqual(entry.id, itemID)
        XCTAssertEqual(entry.roomId, SampleApartment.livingRoomID)
        XCTAssertEqual(entry.shelfLevel, 2)
        XCTAssertEqual(entry.label, "Dune")
        XCTAssertEqual(entry.position.y, 1.25, accuracy: 1e-4)
        XCTAssertEqual(decoded.home.inventoryItem(id: itemID)?.item.source, .shelf)
        XCTAssertEqual(decoded.home.inventoryItem(id: itemID)?.item.shelfLevel, 2)

        let bare = try XCTUnwrap(String(data: try HomeLayoutDocument(home: SampleApartment.make()).encode(), encoding: .utf8))
        XCTAssertFalse(bare.contains("item_index"))
    }

    func testRoomPointUsesWorldMapWhenRelocalized() {
        var home = SampleApartment.make()
        home.worldMap = ScanWorldMap(savedAt: Date(), roomIds: [SampleApartment.kitchenID], anchorRoomId: SampleApartment.kitchenID)
        home.structure = StructureLink(
            builtAt: Date(),
            roomIds: [SampleApartment.kitchenID, SampleApartment.livingRoomID],
            coordinatesAreUnified: false,
            placements: [
                RoomPlacement(roomId: SampleApartment.kitchenID, yaw: 0, translation: .zero, snapped: false),
                RoomPlacement(roomId: SampleApartment.livingRoomID, yaw: 0, translation: Vec3(x: 4, y: 0, z: 0), snapped: false)
            ]
        )
        let world = Vec3(x: 4.5, y: 1.2, z: 0.3)
        let kitchen = ItemScanCoordinates.roomPoint(
            world: world,
            roomID: SampleApartment.kitchenID,
            home: home,
            relocalized: true
        )
        XCTAssertEqual(kitchen.x, 4.5, accuracy: 1e-9)
        let living = ItemScanCoordinates.roomPoint(
            world: world,
            roomID: SampleApartment.livingRoomID,
            home: home,
            relocalized: true
        )
        XCTAssertEqual(living.x, 0.5, accuracy: 1e-9)
        let loose = ItemScanCoordinates.roomPoint(
            world: world,
            roomID: SampleApartment.livingRoomID,
            home: home,
            relocalized: false
        )
        XCTAssertEqual(loose.x, 4.5, accuracy: 1e-9)
    }

    func testDepthUnprojectMatchesTheTextureProjector() {
        let pose = ScanCameraPose(
            columns: [
                1, 0, 0, 0,
                0, 1, 0, 0,
                0, 0, 1, 0,
                0, 0, 0, 1
            ],
            fx: 100,
            fy: 100,
            cx: 50,
            cy: 50,
            imageWidth: 100,
            imageHeight: 100,
            matchesScan: true
        )
        let world = DepthUnproject.worldPoint(imageX: 50, imageY: 50, depth: 2, pose: pose)
        XCTAssertEqual(world?.x ?? 99, 0, accuracy: 1e-9)
        XCTAssertEqual(world?.y ?? 99, 0, accuracy: 1e-9)
        XCTAssertEqual(world?.z ?? 99, -2, accuracy: 1e-9)
        let projected = TextureProjection.project(world!, pose: pose)
        XCTAssertEqual(projected?.x ?? 0, 0.5, accuracy: 1e-6)
        XCTAssertEqual(projected?.y ?? 0, 0.5, accuracy: 1e-6)
        let pixel = DepthUnproject.imagePixel(visionMidX: 0.5, visionMidY: 0.5, imageWidth: 100, imageHeight: 100)
        XCTAssertEqual(pixel.x, 50, accuracy: 1e-9)
        XCTAssertEqual(pixel.y, 50, accuracy: 1e-9)
    }

    func testCameraFramesOnAnItem() {
        let point = Vec3(x: 1.2, y: 1.4, z: 0.3)
        let viewpoint = CameraViewpoint.framed(on: point)
        XCTAssertEqual(viewpoint.target, point)
        XCTAssertGreaterThan(viewpoint.position.z, point.z)
        XCTAssertEqual(viewpoint.fieldOfView, 42, accuracy: 1e-9)
    }

    func testShelfItemBecomesInventoryAndARoomPin() {
        var home = SampleApartment.make()
        let draft = ShelfDraftItem(
            id: SampleApartment.id(0x99),
            label: "Dune",
            category: "book",
            position: Vec3(x: 0.4, y: 1.2, z: 0.2),
            shelfLevel: 1
        )
        let item = InventoryItem.fromShelf(draft, photo: MediaPaths.inventoryPhoto(draft.id, index: 1))
        home.upsertInventory(item, in: SampleApartment.livingRoomID)
        home.upsertItemPin(for: item, in: SampleApartment.livingRoomID)
        XCTAssertEqual(home.inventoryItem(id: draft.id)?.item.source, .shelf)
        XCTAssertEqual(home.pins.first { $0.id == draft.id }?.kind, .other)
        XCTAssertEqual(home.pins.first { $0.id == draft.id }?.name, "Dune")
        home.deleteInventory(id: draft.id, in: SampleApartment.livingRoomID)
        home.deleteItemPin(id: draft.id)
        XCTAssertNil(home.inventoryItem(id: draft.id))
        XCTAssertFalse(home.pins.contains { $0.id == draft.id })
    }
}
