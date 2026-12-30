import SwiftUI
import UIKit
import RoomScanCore

enum PolishMotion {
    static let fast: Double = 0.18
    static let standard: Double = 0.22

    static func animation(reduceMotion: Bool, duration: Double = standard) -> Animation? {
        reduceMotion ? nil : .easeInOut(duration: duration)
    }
}

/// Press and hold to confirm a destructive action. The fill takes about 1.5 s and drains quickly on release.
struct HoldToDeleteButton: View {
    var title: String
    var fill: Color = Theme.warn
    var onDelete: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: Double = 0
    @State private var holdStarted: Date?
    @State private var drainStarted: Date?
    @State private var drainFrom: Double = 0
    @State private var holding = false
    @State private var finished = false

    var body: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 1.0 / 20.0 : 1.0 / 60.0, paused: !holding && drainStarted == nil)) { timeline in
            let shown = displayedProgress(at: timeline.date)
            label(progress: shown)
                .onChange(of: timeline.date) { _, now in
                    tick(now)
                }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityHint("Press and hold to delete")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            complete()
        }
    }

    private func label(progress: Double) -> some View {
        Text(title)
            .font(.body.weight(.semibold))
            .foregroundStyle(progress > 0.45 ? Color.white : fill)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            .background {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(fill.opacity(0.12))
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(fill)
                            .frame(width: max(0, geo.size.width * progress))
                    }
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(fill.opacity(0.45), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .gesture(holdGesture)
    }

    private var holdGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard !holding, !finished else { return }
                holding = true
                drainStarted = nil
                holdStarted = Date()
            }
            .onEnded { _ in
                holding = false
                if progress >= 1 || (holdStarted.map { HoldToConfirm.isComplete(elapsed: Date().timeIntervalSince($0)) } ?? false) {
                    complete()
                    return
                }
                drainFrom = displayedProgress(at: Date())
                drainStarted = Date()
                holdStarted = nil
            }
    }

    private func displayedProgress(at now: Date) -> Double {
        if let holdStarted {
            return HoldToConfirm.fillProgress(elapsed: now.timeIntervalSince(holdStarted))
        }
        if let drainStarted {
            return HoldToConfirm.drainProgress(from: drainFrom, elapsed: now.timeIntervalSince(drainStarted))
        }
        return progress
    }

    private func tick(_ now: Date) {
        let next = displayedProgress(at: now)
        progress = next
        if holding, next >= 1 {
            complete()
        }
        if drainStarted != nil, next <= 0 {
            drainStarted = nil
            progress = 0
        }
    }

    private func complete() {
        guard !finished else { return }
        finished = true
        holding = false
        holdStarted = nil
        drainStarted = nil
        progress = 0
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onDelete()
    }
}

struct HoldToDeletePanel: View {
    var title: String
    var detail: String?
    var actionTitle: String
    var onCancel: () -> Void
    var onDelete: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HoldToDeleteButton(title: actionTitle, onDelete: onDelete)
            Button("Cancel", action: onCancel)
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.nestedOuterRadius, style: .continuous))
        .padding(.horizontal, 20)
        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
    }
}
