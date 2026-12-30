import SwiftUI
import UIKit
import RoomScanCore

/// Rename, merge, and delete recognised items before they join the room inventory.
struct ShelfReviewSheet: View {
    @Environment(HomeStore.self) private var store

    let homeID: UUID
    let roomID: UUID
    let roomName: String
    @State var drafts: [ShelfDraftItem]
    var thumbnails: [UUID: Data]
    var onSave: () -> Void
    var onCancel: () -> Void

    @State private var mergeSource: UUID?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Check the names, merge duplicates, and delete anything that is not an item. Saving writes each one into \(roomName) inventory and pins it in the room.")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondary)
                }
                ForEach($drafts) { $draft in
                    HStack(alignment: .top, spacing: 12) {
                        thumbnail(for: draft.id)
                        VStack(alignment: .leading, spacing: 6) {
                            TextField("Name", text: $draft.label)
                            TextField("Category", text: $draft.category)
                                .font(.subheadline)
                                .foregroundStyle(Theme.secondary)
                            if let shelf = draft.shelfLevel {
                                Text("Shelf \(shelf + 1)")
                                    .font(.caption)
                                    .foregroundStyle(Theme.secondary)
                            }
                            HStack {
                                Button(mergeSource == draft.id ? "Pick the item to keep" : "Merge") {
                                    if let source = mergeSource, source != draft.id {
                                        drafts = ShelfSightingMerge.merge(drafts, keepID: draft.id, dropID: source)
                                        drafts = ShelfClustering.assign(drafts)
                                        mergeSource = nil
                                    } else {
                                        mergeSource = draft.id
                                    }
                                }
                                .font(.caption.weight(.semibold))
                                Spacer()
                                Button("Delete", role: .destructive) {
                                    drafts.removeAll { $0.id == draft.id }
                                    if mergeSource == draft.id { mergeSource = nil }
                                }
                                .font(.caption.weight(.semibold))
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("Review items")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(drafts.isEmpty)
                }
            }
            .alert("Couldn't save the items", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .onAppear {
            drafts = ShelfClustering.assign(drafts)
        }
    }

    @ViewBuilder
    private func thumbnail(for id: UUID) -> some View {
        if let data = thumbnails[id], let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 56, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Theme.line)
                .frame(width: 56, height: 72)
                .overlay {
                    Image(systemName: "shippingbox")
                        .foregroundStyle(Theme.secondary)
                }
        }
    }

    private func save() {
        let cleaned = ShelfClustering.assign(drafts.compactMap { draft in
            var copy = draft
            copy.label = draft.label.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.category = draft.category.trimmingCharacters(in: .whitespacesAndNewlines)
            return copy.label.isEmpty ? nil : copy
        })
        guard !cleaned.isEmpty else {
            errorMessage = "Give each item a name before saving."
            return
        }
        do {
            var photos: [UUID: String] = [:]
            for draft in cleaned {
                guard let data = thumbnails[draft.id] else { continue }
                let relative = MediaPaths.inventoryPhoto(draft.id, index: 1)
                try store.writeMedia(homeId: homeID, relative: relative, data: data)
                photos[draft.id] = relative
            }
            try store.update(homeId: homeID) { home in
                for draft in cleaned {
                    let item = InventoryItem.fromShelf(draft, photo: photos[draft.id])
                    home.upsertInventory(item, in: roomID)
                    home.upsertItemPin(for: item, in: roomID)
                }
                reclusterShelfLevels(in: &home)
            }
            onSave()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Shelf numbers stay consistent with items already saved in this room.
    private func reclusterShelfLevels(in home: inout Home) {
        guard var room = home.room(id: roomID) else { return }
        let shelfItems = room.inventoryItems.filter { $0.source == .shelf && $0.position != nil }
        let assigned = ShelfClustering.assignInventory(shelfItems)
        var items = room.inventoryItems
        for item in assigned {
            if let index = items.firstIndex(where: { $0.id == item.id }) {
                items[index].shelfLevel = item.shelfLevel
            }
        }
        room.inventoryItems = items
        if let index = home.rooms.firstIndex(where: { $0.id == roomID }) {
            home.rooms[index] = room
        }
    }
}
