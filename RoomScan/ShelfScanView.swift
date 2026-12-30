import SwiftUI
import RoomScanCore

struct ShelfScanLaunch: Identifiable, Equatable {
    var id = UUID()
    var homeID: UUID
    var roomID: UUID
}

/// Full-screen shelf scan. Review happens before anything is written to the home.
struct ShelfScanView: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    let launch: ShelfScanLaunch
    var onSaved: () -> Void

    @StateObject private var session = ShelfScanSession()
    @State private var reviewing = false
    @State private var errorMessage: String?

    private var home: Home? { store.home(id: launch.homeID) }
    private var room: Room? { home?.room(id: launch.roomID) }

    var body: some View {
        ZStack {
            if ShelfScanSupport.canScan {
                ShelfScanRepresentable(session: session.session)
                    .ignoresSafeArea()
            } else {
                Theme.charcoal.ignoresSafeArea()
                Text(ShelfScanSupport.unavailableReason)
                    .foregroundStyle(Theme.mist)
                    .padding()
            }
            VStack {
                Text(session.instruction)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .padding(12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding()
                if case .failed(let message) = session.phase {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(Theme.warn)
                        .padding(.horizontal)
                }
                Spacer()
                Text(session.foundCount == 1 ? "1 item found" : "\(session.foundCount) items found")
                    .font(.footnote)
                    .foregroundStyle(.white)
                HStack {
                    Button("Cancel") {
                        session.pause()
                        dismiss()
                    }
                    Spacer()
                    Button("Review") { reviewing = true }
                        .disabled(session.foundCount == 0 || session.phase == .relocalizing)
                }
                .padding()
            }
        }
        .task {
            guard let home else { return }
            session.start(
                home: home,
                roomID: launch.roomID,
                worldMapData: store.worldMapData(homeId: launch.homeID)
            )
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                session.pause()
            }
        }
        .sheet(isPresented: $reviewing) {
            ShelfReviewSheet(
                homeID: launch.homeID,
                roomID: launch.roomID,
                roomName: room?.name ?? "Room",
                drafts: session.reviewedDrafts(),
                thumbnails: session.thumbnails,
                onSave: {
                    reviewing = false
                    session.pause()
                    onSaved()
                    dismiss()
                },
                onCancel: { reviewing = false }
            )
        }
        .alert("Couldn't scan the shelf", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }
}
