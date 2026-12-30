import XCTest
@testable import RoomScanCore

final class UIPolishTests: XCTestCase {
    func testConcentricOuterIsInnerPlusPadding() {
        XCTAssertEqual(ConcentricCorner.outer(inner: 12, padding: 16), 28)
        XCTAssertEqual(ConcentricCorner.inner(outer: 28, padding: 16), 12)
        XCTAssertEqual(ConcentricCorner.inner(outer: 10, padding: 16), 0)
        XCTAssertEqual(ConcentricCorner.outer(inner: -4, padding: -2), 0)
    }

    func testHoldFillAndDrain() {
        XCTAssertEqual(HoldToConfirm.fillProgress(elapsed: 0), 0)
        XCTAssertEqual(HoldToConfirm.fillProgress(elapsed: 0.75), 0.5, accuracy: 0.0001)
        XCTAssertEqual(HoldToConfirm.fillProgress(elapsed: 1.5), 1)
        XCTAssertEqual(HoldToConfirm.fillProgress(elapsed: 3), 1)
        XCTAssertTrue(HoldToConfirm.isComplete(elapsed: 1.5))
        XCTAssertFalse(HoldToConfirm.isComplete(elapsed: 1.49))

        XCTAssertEqual(HoldToConfirm.drainProgress(from: 0.8, elapsed: 0), 0.8, accuracy: 0.0001)
        XCTAssertEqual(HoldToConfirm.drainProgress(from: 0.8, elapsed: 0.09), 0.4, accuracy: 0.0001)
        XCTAssertEqual(HoldToConfirm.drainProgress(from: 0.8, elapsed: 0.18), 0)
        XCTAssertEqual(HoldToConfirm.drainProgress(from: 0.8, elapsed: 1), 0)
    }

    func testOptimisticRenameRollsBack() {
        let home = SampleApartment.make()
        var edit = OptimisticEdit(home)
        let renamed = OptimisticHomeEdit.applying(home) { $0.name = "Attic" }
        edit.apply(renamed)
        XCTAssertEqual(edit.displayed.name, "Attic")
        XCTAssertTrue(edit.isDirty)
        edit.rollback()
        XCTAssertEqual(edit.displayed.name, home.name)
        XCTAssertFalse(edit.isDirty)

        edit.apply(renamed)
        edit.commitSucceeded()
        XCTAssertEqual(edit.committed.name, "Attic")
        XCTAssertFalse(edit.isDirty)
    }

    func testOptimisticPinEditAndFailureCopy() {
        var home = SampleApartment.make()
        let pin = home.pins[0]
        home = OptimisticHomeEdit.applying(home) { draft in
            var moved = pin
            moved.name = "Island"
            draft.upsertPin(moved)
        }
        XCTAssertEqual(home.pins[0].name, "Island")
        let message = OptimisticHomeEdit.failureMessage(NSError(domain: "test", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "disk full"
        ]))
        XCTAssertTrue(message.contains("last saved version is back"))
        XCTAssertTrue(message.contains("disk full"))
    }
}
