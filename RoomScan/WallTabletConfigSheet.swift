import SwiftUI
import RoomScanCore

/// Per-home camera links and event-zoom triggers. Saved in UserDefaults.
struct WallTabletConfigSheet: View {
    @Environment(\.dismiss) private var dismiss

    let home: Home
    @State private var cameras: [RoomCameraLink]
    @State private var triggers: [KioskTriggerMapping]
    @State private var cameraRoomID: UUID
    @State private var cameraEntity = ""
    @State private var cameraName = ""
    @State private var triggerRoomID: UUID
    @State private var triggerEntity = ""

    init(home: Home) {
        self.home = home
        let firstRoom = home.rooms.first?.id ?? UUID()
        _cameras = State(initialValue: KioskPhase2Preference.loadCameras(homeID: home.id))
        _triggers = State(initialValue: KioskPhase2Preference.loadTriggers(homeID: home.id))
        _cameraRoomID = State(initialValue: firstRoom)
        _triggerRoomID = State(initialValue: firstRoom)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Room", selection: $cameraRoomID) {
                        ForEach(home.rooms) { room in
                            Text(room.name).tag(room.id)
                        }
                    }
                    TextField("camera.porch", text: $cameraEntity)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                    TextField("Name", text: $cameraName)
                    Button("Add camera") { addCamera() }
                        .disabled(CameraLink.canonicalCameraID(cameraEntity) == nil)
                } header: {
                    Text("Room cameras")
                } footer: {
                    Text("A pin whose entity id is camera.* also appears. Stills come from /api/camera_proxy and use the Keychain token.")
                }
                if !cameras.isEmpty {
                    Section("Linked cameras") {
                        ForEach(cameras) { link in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(link.name)
                                Text("\(roomName(link.roomId)) · \(link.entityId)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(Theme.secondary)
                            }
                        }
                        .onDelete { cameras.remove(atOffsets: $0) }
                    }
                }
                Section {
                    Picker("Room", selection: $triggerRoomID) {
                        ForEach(home.rooms) { room in
                            Text(room.name).tag(room.id)
                        }
                    }
                    TextField("binary_sensor.doorbell", text: $triggerEntity)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                    Button("Add trigger") { addTrigger() }
                        .disabled(!EntityIDRules.isValid(triggerEntity))
                } header: {
                    Text("Event zoom")
                } footer: {
                    Text("When a doorbell, motion, lock, or gate turns on, the kiosk flies to that room. The same trigger waits for the cooldown before it can fire again.")
                }
                if !triggers.isEmpty {
                    Section("Triggers") {
                        ForEach(triggers) { mapping in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mapping.entityId)
                                    .font(.body.monospaced())
                                Text(roomName(mapping.roomId))
                                    .font(.caption)
                                    .foregroundStyle(Theme.secondary)
                            }
                        }
                        .onDelete { triggers.remove(atOffsets: $0) }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .paperChrome()
            .navigationTitle("Wall tablet links")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                }
            }
        }
        .tint(Theme.accent)
    }

    private func roomName(_ id: UUID) -> String {
        home.room(id: id)?.name ?? "Room"
    }

    private func addCamera() {
        guard let entityId = CameraLink.canonicalCameraID(cameraEntity) else { return }
        let name = cameraName.trimmingCharacters(in: .whitespacesAndNewlines)
        cameras.removeAll { $0.roomId == cameraRoomID && $0.entityId == entityId }
        cameras.append(RoomCameraLink(
            roomId: cameraRoomID,
            entityId: entityId,
            name: name.isEmpty ? entityId : name
        ))
        cameraEntity = ""
        cameraName = ""
    }

    private func addTrigger() {
        guard case .valid(let entityId) = EntityIDRules.check(triggerEntity) else { return }
        triggers.removeAll { $0.entityId == entityId }
        triggers.append(KioskTriggerMapping(entityId: entityId, roomId: triggerRoomID))
        triggerEntity = ""
    }

    private func save() {
        KioskPhase2Preference.saveCameras(cameras, homeID: home.id)
        KioskPhase2Preference.saveTriggers(triggers, homeID: home.id)
        dismiss()
    }
}
