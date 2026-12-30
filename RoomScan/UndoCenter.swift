import SwiftUI
import RoomScanCore

@MainActor
@Observable
final class UndoCenter {
    private(set) var message: String?
    private var undoHandler: (() -> Void)?
    private var commitHandler: (() -> Void)?
    private var expiry: Task<Void, Never>?

    func offer(message: String, undo: @escaping () -> Void, commit: @escaping () -> Void = {}) {
        finishPending(commit: true)
        self.message = message
        undoHandler = undo
        commitHandler = commit
        expiry = Task { [weak self] in
            let nanos = UInt64(HoldToConfirm.undoWindow * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            self?.finishPending(commit: true)
        }
    }

    func undo() {
        finishPending(commit: false)
    }

    func dismiss() {
        finishPending(commit: true)
    }

    private func finishPending(commit: Bool) {
        expiry?.cancel()
        expiry = nil
        let undoHandler = self.undoHandler
        let commitHandler = self.commitHandler
        self.undoHandler = nil
        self.commitHandler = nil
        message = nil
        if commit {
            commitHandler?()
        } else {
            undoHandler?()
        }
    }
}

struct UndoToastBanner: View {
    @Environment(UndoCenter.self) private var undo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let message = undo.message {
            HStack(spacing: 12) {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(Theme.chalk)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Undo") { undo.undo() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.accentOnCharcoal)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Theme.navy, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            .animation(PolishMotion.animation(reduceMotion: reduceMotion), value: undo.message)
        }
    }
}
