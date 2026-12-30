import SwiftUI
import RoomScanCore

struct LivingHomeBar: View {
    var bookmarks: [CameraBookmark]
    var shortcuts: [SceneShortcut]
    var canSaveBookmark: Bool
    var onBookmark: (CameraBookmark) -> Void
    var onSaveBookmark: () -> Void
    var onShortcut: (SceneShortcut) -> Void
    var onAllOff: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(bookmarks) { bookmark in
                    Button(bookmark.name) { onBookmark(bookmark) }
                        .buttonStyle(LivingChipStyle())
                }
                if canSaveBookmark {
                    Button("Save view", action: onSaveBookmark)
                        .buttonStyle(LivingChipStyle())
                }
                ForEach(shortcuts) { shortcut in
                    Button(shortcut.name) { onShortcut(shortcut) }
                        .buttonStyle(LivingChipStyle())
                }
                Button("All off", action: onAllOff)
                    .buttonStyle(LivingChipStyle(warn: true))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(.ultraThinMaterial, in: Capsule())
    }
}

private struct LivingChipStyle: ButtonStyle {
    var warn: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption.weight(.semibold))
            .foregroundStyle(warn ? Theme.warn : Theme.chalk)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.navy.opacity(configuration.isPressed ? 0.9 : 0.72), in: Capsule())
    }
}

struct LivingSuggestionStack: View {
    var cards: [HomeSuggestion]
    var onAction: (HomeSuggestion) -> Void
    var onHoldAction: (HomeSuggestion) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(cards) { card in
                VStack(alignment: .leading, spacing: 8) {
                    Text(card.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.chalk)
                    Text(card.detail)
                        .font(.caption)
                        .foregroundStyle(Theme.mist)
                        .monospacedDigit()
                    if card.requiresHold {
                        HoldToDeleteButton(title: "Hold to \(card.actionTitle.lowercased())", fill: Theme.accentOnCharcoal) {
                            onHoldAction(card)
                        }
                    } else {
                        Button(card.actionTitle) { onAction(card) }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.chalk)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Theme.accentOnCharcoal, in: Capsule())
                    }
                }
                .padding(12)
                .frame(maxWidth: 280, alignment: .leading)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.nestedOuterRadius, style: .continuous))
            }
        }
    }
}

struct AllOffConfirmPanel: View {
    var onCancel: () -> Void
    var onConfirm: () -> Void

    var body: some View {
        HoldToDeletePanel(
            title: "Turn off every light?",
            detail: "Hold until the fill completes. Release early to cancel.",
            actionTitle: "Hold to turn all lights off",
            onCancel: onCancel,
            onDelete: onConfirm
        )
    }
}
