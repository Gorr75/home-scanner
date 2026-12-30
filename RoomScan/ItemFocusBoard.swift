import Foundation
import Observation
import RoomScanCore

/// Pending fly-to from search, inventory, or a locate question.
@MainActor
@Observable
final class ItemFocusBoard {
    var pending: ItemSearchHit?
    var pulseToken = 0

    func focus(_ hit: ItemSearchHit) {
        pending = hit
        pulseToken += 1
    }

    func consume(roomID: UUID? = nil) -> ItemSearchHit? {
        guard let pending else { return nil }
        if let roomID, pending.roomID != roomID { return nil }
        self.pending = nil
        return pending
    }
}
