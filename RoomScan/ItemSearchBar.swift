import SwiftUI
import RoomScanCore

/// Global find field. Picking a row asks the 3D viewer to fly there.
struct ItemSearchBar: View {
    let home: Home
    var onCharcoal: Bool = false
    var onPick: (ItemSearchHit) -> Void

    @State private var query = ""
    @FocusState private var focused: Bool

    private var hits: [ItemSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return ItemSearch.rank(trimmed, in: home, limit: 12)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(onCharcoal ? Theme.mist : Theme.secondary)
                TextField("Find anything", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .foregroundStyle(onCharcoal ? Theme.chalk : Theme.ink)
                    .submitLabel(.search)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(onCharcoal ? Theme.mist : Theme.secondary)
                    }
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(onCharcoal ? Color.white.opacity(0.1) : Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if !hits.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(hits) { hit in
                        Button {
                            onPick(hit)
                            query = ""
                            focused = false
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(hit.label)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(onCharcoal ? Theme.chalk : Theme.ink)
                                Text(caption(hit))
                                    .font(.caption)
                                    .foregroundStyle(onCharcoal ? Theme.mist : Theme.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(onCharcoal ? Theme.navy.opacity(0.94) : Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("No matches in this home.")
                    .font(.caption)
                    .foregroundStyle(onCharcoal ? Theme.mist : Theme.secondary)
                    .padding(.horizontal, 4)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func caption(_ hit: ItemSearchHit) -> String {
        var parts: [String] = []
        if !hit.roomName.isEmpty { parts.append(hit.roomName) }
        if let shelf = hit.shelfLevel { parts.append("Shelf \(shelf + 1)") }
        switch hit.kind {
        case .inventory: parts.append("Inventory")
        case .pin: parts.append("Pin")
        case .note: parts.append("Note")
        }
        return parts.joined(separator: " · ")
    }
}

enum ItemFocusMath {
    /// Room-local item point moved into the viewer's display space.
    static func displayPosition(of hit: ItemSearchHit, layers: [PlanLayer]) -> Vec3? {
        guard let position = hit.position else { return nil }
        guard let roomID = hit.roomID, let layer = layers.first(where: { $0.id == roomID }) else {
            return position
        }
        return MarkupGeometry.display(position, on: layer)
    }

    static func displayPosition(of hit: ItemSearchHit, poses: [WallTabletRoomPose]) -> Vec3? {
        guard let position = hit.position else { return nil }
        guard let roomID = hit.roomID, let pose = poses.first(where: { $0.roomId == roomID }) else {
            return position
        }
        return pose.placement.applying(position) + pose.offset
    }
}
