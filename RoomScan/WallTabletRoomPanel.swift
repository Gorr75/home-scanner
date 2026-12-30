import SwiftUI
import RoomScanCore
import UIKit

struct WallTabletRoomPanel: View {
    var roomName: String
    var items: [RoomPanelItem]
    var cameraTitle: String? = nil
    var cameraEntityId: String? = nil
    var cameraImage: UIImage? = nil
    var cameraConnected: Bool = false
    var cameraFailed: Bool = false
    var onToggle: (UUID) -> Void
    var onBrightness: (UUID, Double) -> Void
    var onWholeHouse: () -> Void
    var onEnlargeCamera: () -> Void = {}

    @State private var draftBrightness: [UUID: Double] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(roomName)
                    .font(.headline)
                    .foregroundStyle(Theme.chalk)
                Spacer()
                Button("Whole house", action: onWholeHouse)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accentOnCharcoal)
            }
            if cameraEntityId != nil {
                WallTabletCameraThumb(
                    title: cameraTitle ?? "Camera",
                    entityId: cameraEntityId,
                    image: cameraImage,
                    connected: cameraConnected,
                    failed: cameraFailed,
                    onEnlarge: onEnlargeCamera
                )
            }
            if items.isEmpty {
                Text("No devices in this room.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.mist)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(items) { item in
                            row(item)
                        }
                    }
                }
            }
        }
        .padding(Theme.nestedPadding)
        .frame(maxWidth: 320, maxHeight: 540, alignment: .topLeading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.nestedOuterRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.nestedOuterRadius, style: .continuous)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func row(_ item: RoomPanelItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Circle()
                    .fill(swatch(item))
                    .frame(width: 10, height: 10)
                Image(systemName: item.kind.symbolName)
                    .foregroundStyle(Theme.accentOnCharcoal)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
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
            if item.showsBrightness {
                Slider(
                    value: Binding(
                        get: { draftBrightness[item.pinId] ?? shownBrightness(item) },
                        set: { draftBrightness[item.pinId] = $0 }
                    ),
                    in: 0...1,
                    onEditingChanged: { editing in
                        if !editing, let level = draftBrightness[item.pinId] {
                            onBrightness(item.pinId, level)
                            draftBrightness[item.pinId] = nil
                        }
                    }
                )
                .tint(swatch(item))
                .accessibilityLabel("Brightness for \(item.name)")
            }
        }
    }

    private func shownBrightness(_ item: RoomPanelItem) -> Double {
        if let brightness = item.brightness { return min(1, max(0, brightness)) }
        return item.isOn ? 1 : 0
    }

    private func swatch(_ item: RoomPanelItem) -> Color {
        if item.domain == "light" || item.kind == .light {
            if !item.isOn { return Color(red: 0.45, green: 0.42, blue: 0.38) }
            let brightness = min(1, max(0, item.brightness ?? 1))
            let gain = 0.22 + 0.78 * brightness
            return Color(
                red: (item.red ?? 1) * gain,
                green: (item.green ?? 0.78) * gain,
                blue: (item.blue ?? 0.45) * gain
            )
        }
        if item.isOn { return Color(red: 0.18, green: 0.55, blue: 0.32) }
        return Theme.mist
    }
}
