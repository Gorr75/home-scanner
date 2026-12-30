import SwiftUI
import RoomScanCore

struct YardCameraEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(HomeAssistantSettings.self) private var assistant
    @State private var draft: YardCameraPin
    @State private var cameraField: String
    @State private var personField: String
    @State private var vehicleField: String
    @State private var animalField: String
    @State private var motionField: String
    @State private var eventField: String
    @State private var confirmingDelete = false

    var onSave: (YardCameraPin) -> Void
    var onDelete: () -> Void

    init(camera: YardCameraPin, onSave: @escaping (YardCameraPin) -> Void, onDelete: @escaping () -> Void) {
        _draft = State(initialValue: camera)
        _cameraField = State(initialValue: camera.cameraEntityId ?? "")
        _personField = State(initialValue: camera.personEntityId ?? "")
        _vehicleField = State(initialValue: camera.vehicleEntityId ?? "")
        _animalField = State(initialValue: camera.animalEntityId ?? "")
        _motionField = State(initialValue: camera.motionEntityId ?? "")
        _eventField = State(initialValue: camera.eventEntityId ?? "")
        self.onSave = onSave
        self.onDelete = onDelete
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Camera") {
                    TextField("Name", text: $draft.name)
                    VStack(alignment: .leading) {
                        Text("Heading \(Int((draft.heading * 180 / .pi).rounded()))°")
                        Slider(value: $draft.heading, in: -.pi...(.pi), step: 0.02)
                    }
                    VStack(alignment: .leading) {
                        Text("Field of view \(Int(draft.fieldOfView.rounded()))°")
                            .monospacedDigit()
                        Slider(
                            value: $draft.fieldOfView,
                            in: YardCameraCone.minFieldOfView...YardCameraCone.maxFieldOfView,
                            step: 1
                        )
                    }
                    VStack(alignment: .leading) {
                        Text("Range \(String(format: "%.1f", draft.range)) m")
                            .monospacedDigit()
                        Slider(
                            value: $draft.range,
                            in: YardCameraCone.minRange...YardCameraCone.maxRange,
                            step: 0.5
                        )
                    }
                }
                Section {
                    entityField("camera.front_door", text: $cameraField)
                    entityField("binary_sensor.front_door_person_detected", text: $personField)
                    entityField("binary_sensor.front_door_vehicle_detected", text: $vehicleField)
                    entityField("binary_sensor.front_door_animal_detected", text: $animalField)
                    entityField("binary_sensor.front_door_motion", text: $motionField)
                    entityField("event.front_door_person", text: $eventField)
                    Button("Suggest from the camera name") {
                        Task { await suggest() }
                    }
                } header: {
                    Text("Home Assistant")
                } footer: {
                    Text("UniFi Protect cameras usually share a name prefix, such as camera.front_door and binary_sensor.front_door_person_detected. Suggestions fill empty fields only.")
                }
                Section {
                    Button("Delete camera", role: .destructive) {
                        confirmingDelete = true
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .paperChrome()
            .navigationTitle("Yard camera")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(resolved())
                        dismiss()
                    }
                }
            }
            .confirmationDialog("Delete this camera?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    onDelete()
                    dismiss()
                }
            }
            .task {
                if cameraField.isEmpty || personField.isEmpty {
                    await suggest()
                }
            }
        }
        .tint(Theme.accent)
    }

    private func entityField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .font(.body.monospaced())
    }

    private func resolved() -> YardCameraPin {
        var pin = draft
        pin.cameraEntityId = cameraField
        pin.personEntityId = personField
        pin.vehicleEntityId = vehicleField
        pin.animalEntityId = animalField
        pin.motionEntityId = motionField
        pin.eventEntityId = eventField
        return pin.clamped()
    }

    private func suggest() async {
        let catalog = assistant.isConfigured ? await assistant.allEntities() : []
        let suggestion = YardCameraSuggest.suggestions(
            cameraEntityId: cameraField.isEmpty ? nil : cameraField,
            name: draft.name,
            catalog: catalog
        )
        if cameraField.isEmpty, let value = suggestion.cameraEntityId { cameraField = value }
        if personField.isEmpty, let value = suggestion.personEntityId { personField = value }
        if vehicleField.isEmpty, let value = suggestion.vehicleEntityId { vehicleField = value }
        if animalField.isEmpty, let value = suggestion.animalEntityId { animalField = value }
        if motionField.isEmpty, let value = suggestion.motionEntityId { motionField = value }
        if eventField.isEmpty, let value = suggestion.eventEntityId { eventField = value }
    }
}
