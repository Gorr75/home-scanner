import SwiftUI
import RoomScanCore
import UIKit

/// Loads Home Assistant camera stills with the Keychain token. Standalone shows a placeholder.
@MainActor
@Observable
final class WallTabletCameraFeed {
    private(set) var images: [String: UIImage] = [:]
    private(set) var failed: Set<String> = []
    private var task: Task<Void, Never>?

    func image(for entityId: String) -> UIImage? {
        images[entityId]
    }

    func start(entityIds: [String], client: HomeAssistantClient?, interval: TimeInterval, paused: Bool) {
        task?.cancel()
        task = nil
        let ids = entityIds.compactMap { CameraLink.canonicalCameraID($0) }
        guard !paused, let client, !ids.isEmpty else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh(ids: ids, client: client)
                do {
                    try await Task.sleep(nanoseconds: UInt64(max(1, interval) * 1_000_000_000))
                } catch {
                    break
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func refresh(ids: [String], client: HomeAssistantClient) async {
        for id in ids {
            if Task.isCancelled { return }
            do {
                let data = try await client.cameraImage(entityId: id)
                if let image = UIImage(data: data) {
                    images[id] = image
                    failed.remove(id)
                } else {
                    failed.insert(id)
                }
            } catch {
                failed.insert(id)
            }
        }
    }
}

struct WallTabletCameraThumb: View {
    var title: String
    var entityId: String?
    var image: UIImage?
    var connected: Bool
    var failed: Bool
    var onEnlarge: () -> Void

    var body: some View {
        Button(action: onEnlarge) {
            ZStack {
                RoundedRectangle(cornerRadius: Theme.nestedInnerRadius, style: .continuous)
                    .fill(Color.black.opacity(0.35))
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    placeholder
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 120)
            .clipShape(RoundedRectangle(cornerRadius: Theme.nestedInnerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.nestedInnerRadius, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(entityId == nil)
        .accessibilityLabel(title)
    }

    private var placeholder: some View {
        VStack(spacing: 6) {
            Image(systemName: "video")
                .font(.title3)
                .foregroundStyle(Theme.mist)
            Text(placeholderText)
                .font(.caption)
                .foregroundStyle(Theme.mist)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)
        }
    }

    private var placeholderText: String {
        if !connected { return "Camera needs Home Assistant" }
        if entityId == nil { return "No camera linked" }
        if failed { return "Camera unavailable" }
        return "Loading camera"
    }
}

struct WallTabletCameraFullScreen: View {
    var title: String
    var image: UIImage?
    var onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.82).ignoresSafeArea()
            VStack(spacing: 16) {
                HStack {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(Theme.chalk)
                    Spacer()
                    Button("Close", action: onClose)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.accentOnCharcoal)
                }
                .padding(.horizontal, 20)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .padding(.horizontal, 16)
                } else {
                    Text("Camera needs Home Assistant")
                        .foregroundStyle(Theme.mist)
                }
                Spacer()
            }
            .padding(.top, 24)
        }
        .onTapGesture(perform: onClose)
    }
}
