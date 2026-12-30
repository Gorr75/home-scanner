import SwiftUI
import RoomScanCore

struct OutdoorScanLaunch: Identifiable, Equatable {
    var id = UUID()
    var homeID: UUID
    var resumeID: UUID?
}

struct OutdoorScanView: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    let launch: OutdoorScanLaunch
    var onSaved: () -> Void

    @StateObject private var session = OutdoorScanSession()
    @State private var saving = false
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            if OutdoorScanSupport.canScan {
                OutdoorScanRepresentable(session: session.session)
                    .ignoresSafeArea()
            } else {
                Theme.charcoal.ignoresSafeArea()
                Text(OutdoorScanSupport.unavailableReason)
                    .foregroundStyle(Theme.mist)
                    .padding()
            }
            VStack {
                Text(session.instruction)
                    .font(.subheadline)
                    .padding(12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding()
                Spacer()
                Text(session.chunkCount == 1 ? "1 mesh chunk saved" : "\(session.chunkCount) mesh chunks saved")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.white)
                HStack {
                    Button("Cancel") {
                        session.cancel(keepCheckpoint: launch.resumeID != nil)
                        store.activeOutdoorCheckpointID = nil
                        dismiss()
                    }
                    Spacer()
                    Button("Save exterior") { save() }
                        .disabled(session.chunkCount == 0 || saving)
                }
                .padding()
            }
            if saving {
                ProgressView("Saving the exterior")
                    .padding(20)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .task {
            let resume = launch.resumeID.flatMap { id in
                store.outdoorCheckpoints.loadAll().first { $0.id == id }
            }
            session.start(
                homeID: launch.homeID,
                store: store.outdoorCheckpoints,
                homeMap: store.worldMapData(homeId: launch.homeID),
                resume: resume
            )
            store.activeOutdoorCheckpointID = session.checkpointID
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                session.cancel(keepCheckpoint: true)
            }
        }
        .alert("Couldn't save the exterior", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func save() {
        saving = true
        let result = session.finish()
        do {
            try store.saveOutdoorMesh(
                homeId: launch.homeID,
                mesh: result.mesh,
                sharesWorldMap: result.sharesHomeMap,
                pointCloud: result.ply
            )
            if let id = session.checkpointID {
                try? store.outdoorCheckpoints.discard(id)
            }
            store.activeOutdoorCheckpointID = nil
            onSaved()
            dismiss()
        } catch {
            saving = false
            errorMessage = error.localizedDescription
        }
    }
}
