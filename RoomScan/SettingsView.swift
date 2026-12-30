import SwiftUI
import RoomScanCore

struct SettingsView: View {
    @Environment(HomeAssistantSettings.self) private var assistant
    @Environment(\.dismiss) private var dismiss

    @State private var urlDraft = ""
    @State private var tokenDraft = ""
    @State private var status: String?
    @State private var testing = false
    @State private var errorMessage: String?
    @AppStorage(DaylightPreference.enabledKey) private var daylightOn = true
    @AppStorage(KioskPreference.idleIntervalKey) private var kioskIdleInterval = KioskIdle.defaultInterval
    @AppStorage(WalkPreference.eyeHeightKey) private var walkEyeHeight = WalkCollision.defaultEyeHeight
    @AppStorage(AssistPreference.speechPathKey) private var assistSpeechPath = AssistSpeechPath.onDevice.rawValue
    @AppStorage(AssistPreference.wakeWordKey) private var assistWakeWord = false
    @AppStorage(KioskPhase2Preference.hudClockKey) private var hudClock = true
    @AppStorage(KioskPhase2Preference.hudWeatherKey) private var hudWeather = true
    @AppStorage(KioskPhase2Preference.hudCalendarKey) private var hudCalendar = true
    @AppStorage(KioskPhase2Preference.weatherEntityKey) private var weatherEntity = ""
    @AppStorage(KioskPhase2Preference.calendarEntityKey) private var calendarEntity = ""
    @AppStorage(KioskPhase2Preference.weatherSkyKey) private var weatherSkyOn = true
    @AppStorage(KioskPhase2Preference.eventZoomKey) private var eventZoomOn = true
    @AppStorage(KioskPhase2Preference.eventTimeoutKey) private var eventTimeout = KioskEventZoom.defaultTimeout
    @AppStorage(KioskPhase2Preference.eventCooldownKey) private var eventCooldown = KioskEventZoom.defaultCooldown
    @AppStorage(YardPreference.seasonChoiceKey) private var seasonChoice = YardSeasonChoice.automatic.rawValue
    @AppStorage(YardPreference.latitudeKey) private var yardLatitude = SeasonMath.fallbackLatitude
    @AppStorage(YardPreference.latitudeSetKey) private var latitudeSet = false
    @AppStorage(YardPreference.snowLingerKey) private var snowLinger = SeasonMath.defaultLinger
    @AppStorage(YardPreference.demoDetectionsKey) private var demoDetections = false
    @AppStorage(SuggestionPreference.climateKey) private var suggestClimate = true
    @AppStorage(SuggestionPreference.gateKey) private var suggestGate = true
    @AppStorage(SuggestionPreference.gateMinutesKey) private var suggestGateMinutes = 10.0
    @AppStorage(SuggestionPreference.emptyLightsKey) private var suggestEmptyLights = true
    @AppStorage(SuggestionPreference.emptyMinutesKey) private var suggestEmptyMinutes = 15.0
    @AppStorage(PhotogrammetryPreference.includeInHAGLBKey) private var includePhotogrammetryInHA = false
    @State private var latitudeReader = YardLatitudeReader()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("http://homeassistant.local:8123", text: $urlDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    SecureField(assistant.hasToken ? "Token saved in the Keychain" : "Long-lived access token", text: $tokenDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Home Assistant")
                } footer: {
                    Text("Create a long-lived access token in your Home Assistant profile. It stays in the Keychain on this iPhone and is sent only to this server. It is not written into the home file.")
                }
                Section {
                    Button {
                        Task { await self.test() }
                    } label: {
                        if testing {
                            HStack {
                                ProgressView()
                                Text("Testing connection")
                            }
                        } else {
                            Text("Test connection")
                        }
                    }
                    .disabled(testing)
                    Button("Remove connection", role: .destructive) {
                        remove()
                    }
                    .disabled(!assistant.hasToken && urlDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } footer: {
                    Text(status ?? assistant.serverLabel)
                }
                Section {
                    Toggle("Daylight by time of day", isOn: $daylightOn)
                } footer: {
                    Text("The 3D view warms at sunrise and sunset, stays neutral at midday, and dims to blue at night. Home Assistant's sun is used when you are connected. Otherwise the phone clock is used, with sunrise at 06:00 and sunset at 18:00. A slider on the model previews another time. Lights that are on keep their own colour.")
                }
                Section {
                    Slider(
                        value: $walkEyeHeight,
                        in: WalkCollision.minEyeHeight...WalkCollision.maxEyeHeight,
                        step: 0.05
                    )
                    Text("Eye height \(String(format: "%.2f", walkEyeHeight)) m")
                        .monospacedDigit()
                        .foregroundStyle(Theme.secondary)
                } header: {
                    Text("Walk through")
                } footer: {
                    Text("First-person walk uses this camera height. The default is 1.6 m.")
                }
                Section {
                    Picker("Speech", selection: $assistSpeechPath) {
                        Text(AssistSpeechPath.onDevice.title).tag(AssistSpeechPath.onDevice.rawValue)
                        Text(AssistSpeechPath.homeAssistant.title).tag(AssistSpeechPath.homeAssistant.rawValue)
                    }
                    Toggle("Wake word in wall-tablet mode", isOn: $assistWakeWord)
                } header: {
                    Text("Assist")
                } footer: {
                    Text(assistFooter)
                }
                Section {
                    Picker("Idle dimming", selection: $kioskIdleInterval) {
                        Text("30 seconds").tag(TimeInterval(30))
                        Text("1 minute").tag(TimeInterval(60))
                        Text("2 minutes").tag(TimeInterval(120))
                        Text("5 minutes").tag(TimeInterval(300))
                    }
                } header: {
                    Text("Wall tablet")
                } footer: {
                    Text("After this quiet interval the wall-tablet picture dims, pauses new frames, and shifts a few points so labels do not sit on the same pixels. A tap restores brightness and position.")
                }
                Section {
                    Toggle("Clock", isOn: $hudClock)
                    Toggle("Weather", isOn: $hudWeather)
                    TextField("weather.home", text: $weatherEntity)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                    Toggle("Next calendar event", isOn: $hudCalendar)
                    TextField("calendar.family", text: $calendarEntity)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                    Toggle("Weather sky", isOn: $weatherSkyOn)
                    Toggle("Event zoom", isOn: $eventZoomOn)
                    Picker("Return after", selection: $eventTimeout) {
                        Text("20 seconds").tag(TimeInterval(20))
                        Text("45 seconds").tag(TimeInterval(45))
                        Text("90 seconds").tag(TimeInterval(90))
                        Text("3 minutes").tag(TimeInterval(180))
                    }
                    Picker("Trigger cooldown", selection: $eventCooldown) {
                        Text("10 seconds").tag(TimeInterval(10))
                        Text("20 seconds").tag(TimeInterval(20))
                        Text("45 seconds").tag(TimeInterval(45))
                        Text("90 seconds").tag(TimeInterval(90))
                    }
                } header: {
                    Text("Wall tablet HUD and sky")
                } footer: {
                    Text("The clock stays on the kiosk with no Home Assistant connection. Weather, calendar, live cameras, event zoom, and rain or snow need a connection. Link cameras and triggers from the sliders button on the wall-tablet screen. The sky still follows the clock or sun.sun when weather is missing.")
                }
                Section {
                    Picker("Season", selection: $seasonChoice) {
                        ForEach(YardSeasonChoice.allCases, id: \.self) { choice in
                            Text(choice.label).tag(choice.rawValue)
                        }
                    }
                    HStack {
                        Text("Latitude")
                        Spacer()
                        TextField("59.3", value: $yardLatitude, format: .number.precision(.fractionLength(2)))
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                            .onChange(of: yardLatitude) { _, value in
                                YardPreference.storeLatitude(value)
                                latitudeSet = true
                            }
                    }
                    Button("Use this device's location") {
                        latitudeReader.request { value in
                            yardLatitude = value
                            latitudeSet = true
                        }
                    }
                    Picker("Snow stays", selection: $snowLinger) {
                        Text("30 minutes").tag(TimeInterval(30 * 60))
                        Text("1 hour").tag(TimeInterval(60 * 60))
                        Text("2 hours").tag(TimeInterval(2 * 60 * 60))
                        Text("6 hours").tag(TimeInterval(6 * 60 * 60))
                        Text("12 hours").tag(TimeInterval(12 * 60 * 60))
                    }
                    Toggle("Play sample detections", isOn: $demoDetections)
                } header: {
                    Text("Yard, seasons, and cameras")
                } footer: {
                    Text("The outdoor lawn and plants follow the season from the date and this latitude. South of the equator the seasons reverse. Snow covers the ground and roof when the weather entity reports snow and the temperature is below about 1°C, then stays for the linger time. Sample detections place a person, a vehicle, and an animal in each camera cone so you can preview the markers with no Home Assistant connection. Place cameras from the 3D model or the floor plan.")
                }
                Section {
                    Toggle("Window open while heating", isOn: $suggestClimate)
                    Toggle("Gate or garage left open", isOn: $suggestGate)
                    Stepper(value: $suggestGateMinutes, in: 1...120, step: 1) {
                        Text("Gate open \(Int(suggestGateMinutes.rounded())) min")
                            .monospacedDigit()
                    }
                    Toggle("Lights on in an empty room", isOn: $suggestEmptyLights)
                    Stepper(value: $suggestEmptyMinutes, in: 1...180, step: 1) {
                        Text("No motion \(Int(suggestEmptyMinutes.rounded())) min")
                            .monospacedDigit()
                    }
                } header: {
                    Text("Suggestion cards")
                } footer: {
                    Text("These cards sit on the 3D home and the wall tablet. A tap calls Home Assistant when you are connected, and the sample states when you are not. Closing a gate needs a hold.")
                }
                Section {
                    Toggle("Use photogrammetry in the Home Assistant GLB", isOn: $includePhotogrammetryInHA)
                } header: {
                    Text("Photogrammetry")
                } footer: {
                    Text("Off by default. The drone mesh shows the home in detail, so it stays in this app's folder. Share zip, layout JSON, and the Home Assistant upload leave it out. Turn this on only when you want that mesh baked into model.glb. Exporting the mesh itself is a separate action in the photogrammetry studio.")
                }
                Section {
                    Text("Turn on Guided Access in iOS Settings, then start it from the wall-tablet screen. Hide the status bar, and set Auto-Lock to Never so the iPad stays on the house. Single App Mode on a supervised iPad does the same job.")
                    Text("On Home Assistant, make a panel dashboard (`panel: true`) whose only card is `custom:home-scanner-card`. The card uses the dashboard session. The long-lived token stays in the Keychain on this device.")
                } header: {
                    Text("Wall-tablet / Kiosk setup")
                } footer: {
                    Text("Guided Access and Auto-Lock stay iOS settings. Wall-tablet mode hides the status bar while it is open. With no Home Assistant URL or token, the kiosk still shows the house and the sample pin states.")
                }
            }
            .scrollContentBackground(.hidden)
            .paperChrome()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                }
            }
            .alert("Couldn't save the connection", isPresented: errorPresented) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .tint(Theme.accent)
        .onAppear {
            if urlDraft.isEmpty {
                urlDraft = assistant.baseURLText
            }
            if !latitudeSet {
                latitudeReader.request { value in
                    yardLatitude = value
                    latitudeSet = true
                }
            }
        }
    }

    private var errorPresented: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private var assistFooter: String {
        let speech: String
        if assistSpeechPath == AssistSpeechPath.homeAssistant.rawValue {
            speech = "Home Assistant speech-to-text uploads audio to the Assist pipeline. Choose On this device to keep the recording here and send only the text."
        } else {
            speech = "On this device is the default. Speech becomes text on this iPhone or iPad, and only that text goes to Home Assistant. The recording stays here."
        }
        let wake = "Wake word stays off until you turn it on, and it listens only while wall-tablet mode is open. Say Hey Home or Hej hem."
        return "\(speech) \(wake)"
    }

    private func save() {
        do {
            try assistant.save(baseURL: urlDraft, token: tokenDraft.isEmpty ? nil : tokenDraft)
            tokenDraft = ""
            status = assistant.isConfigured ? "Saved. \(assistant.serverLabel)" : "Saved the address. Add a token to connect."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func test() async {
        testing = true
        defer { testing = false }
        do {
            try assistant.save(baseURL: urlDraft, token: tokenDraft.isEmpty ? nil : tokenDraft)
            tokenDraft = ""
            let probe = try await assistant.probe()
            let place = probe.locationName ?? assistant.serverLabel
            let version = probe.version.map { " Home Assistant \($0)." } ?? ""
            if probe.uploadEndpointInstalled {
                status = "Connected to \(place).\(version) The home_scanner upload endpoint is installed."
            } else {
                status = "Connected to \(place).\(version) The token works. Install the home_scanner integration before sending a floor plan. Sharing a zip still works."
            }
        } catch {
            status = error.localizedDescription
        }
    }

    private func remove() {
        do {
            try assistant.clearConnection()
            urlDraft = ""
            tokenDraft = ""
            status = "Removed the Home Assistant address and token."
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
