import SwiftUI
import RoomScanCore
import UIKit

struct WallTabletOverlayBar: View {
    var showsCameras: Bool
    var onOpen: (KioskOverlayKind) -> Void

    var body: some View {
        HStack(spacing: 18) {
            if showsCameras {
                barButton(.cameras)
            }
            barButton(.lights)
            barButton(.climate)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private func barButton(_ kind: KioskOverlayKind) -> some View {
        Button {
            onOpen(kind)
        } label: {
            Image(systemName: kind.symbolName)
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.chalk)
                .frame(width: 36, height: 36)
        }
        .accessibilityLabel(kind.title)
    }
}

struct WallTabletFullOverlay<Content: View>: View {
    var title: String
    var onClose: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(title)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Theme.chalk)
                    Spacer()
                    Button("Close", action: onClose)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.accentOnCharcoal)
                }
                content()
                Spacer(minLength: 0)
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.ultraThinMaterial)
        }
    }
}

struct WallTabletCamerasOverlay: View {
    var links: [RoomCameraLink]
    var rooms: [Room]
    var images: [String: UIImage]
    var connected: Bool
    var failed: Set<String>
    var onSelect: (RoomCameraLink) -> Void
    var onClose: () -> Void

    var body: some View {
        WallTabletFullOverlay(title: "Cameras", onClose: onClose) {
            if links.isEmpty {
                Text(connected
                    ? "Link a camera.* entity to a room or a pin, then it appears here."
                    : "Cameras need a Home Assistant connection.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.mist)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 12)], spacing: 12) {
                        ForEach(links) { link in
                            VStack(alignment: .leading, spacing: 6) {
                                WallTabletCameraThumb(
                                    title: link.name,
                                    entityId: link.entityId,
                                    image: images[link.entityId],
                                    connected: connected,
                                    failed: failed.contains(link.entityId),
                                    onEnlarge: { onSelect(link) }
                                )
                                Text(roomName(link.roomId))
                                    .font(.caption)
                                    .foregroundStyle(Theme.mist)
                            }
                        }
                    }
                }
            }
        }
    }

    private func roomName(_ id: UUID) -> String {
        rooms.first { $0.id == id }?.name ?? "Room"
    }
}

struct WallTabletLightsOverlay: View {
    var items: [RoomPanelItem]
    var onToggle: (UUID) -> Void
    var onClose: () -> Void

    var body: some View {
        WallTabletFullOverlay(title: "Lights", onClose: onClose) {
            if items.isEmpty {
                Text("No light pins in this home.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.mist)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(items) { item in
                            HStack {
                                Circle()
                                    .fill(item.isOn ? Theme.accentOnCharcoal : Theme.mist)
                                    .frame(width: 10, height: 10)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Theme.chalk)
                                    Text(item.stateText)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(Theme.mist)
                                }
                                Spacer()
                                if item.isToggleable {
                                    Button(item.isOn ? "On" : "Off") {
                                        onToggle(item.pinId)
                                    }
                                    .font(.caption.weight(.semibold))
                                    .buttonStyle(.bordered)
                                    .tint(item.isOn ? Theme.accentOnCharcoal : Theme.mist)
                                }
                            }
                            .padding(10)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
            }
        }
    }
}

struct WallTabletClimateOverlay: View {
    var items: [RoomPanelItem]
    var onClose: () -> Void

    var body: some View {
        WallTabletFullOverlay(title: "Climate", onClose: onClose) {
            if items.isEmpty {
                Text("No climate or temperature pins in this home.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.mist)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(items) { item in
                            HStack {
                                Image(systemName: "thermometer.medium")
                                    .foregroundStyle(Theme.accentOnCharcoal)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Theme.chalk)
                                    Text(item.stateText)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(Theme.mist)
                                }
                                Spacer()
                            }
                            .padding(10)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
            }
        }
    }
}
