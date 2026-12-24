import XCTest
@testable import RoomScanCore

final class WallTabletPhase2Tests: XCTestCase {
    func testCameraLinksPreferTheRoomMappingThenACameraPin() {
        var home = SampleApartment.make()
        let pin = DevicePin(
            id: SampleApartment.id(0x41),
            roomId: SampleApartment.kitchenID,
            name: "Kitchen camera",
            kind: .other,
            entityId: "camera.kitchen",
            position: Vec3(x: 1, y: 1.2, z: 1)
        )
        home.upsertPin(pin)
        let extra = RoomCameraLink(
            roomId: SampleApartment.livingRoomID,
            entityId: "Camera.Living",
            name: "Living room camera"
        )
        let links = CameraLink.cameras(in: home, extra: [extra])
        XCTAssertEqual(links.map(\.entityId), ["camera.living", "camera.kitchen"])
        XCTAssertEqual(CameraLink.camera(for: SampleApartment.livingRoomID, in: links)?.name, "Living room camera")
        XCTAssertEqual(CameraLink.camera(for: SampleApartment.kitchenID, in: links)?.entityId, "camera.kitchen")
        XCTAssertEqual(CameraLink.proxyPath(entityId: "camera.kitchen"), "/api/camera_proxy/camera.kitchen")
        XCTAssertNil(CameraLink.proxyPath(entityId: "light.kitchen"))
        XCTAssertTrue(CameraLink.isCameraEntity("camera.front_door"))
        XCTAssertFalse(CameraLink.isCameraEntity("binary_sensor.front_door"))
    }

    func testCameraLinkIgnoresUnknownRoomsAndInvalidIds() {
        let home = SampleApartment.make()
        let extra = [
            RoomCameraLink(roomId: UUID(), entityId: "camera.gone", name: "Gone"),
            RoomCameraLink(roomId: SampleApartment.kitchenID, entityId: "not-an-id", name: "Bad")
        ]
        XCTAssertTrue(CameraLink.cameras(in: home, extra: extra).isEmpty)
    }

    func testTriggerTurnsOnOnlyAfterAPreviousOffSample() {
        XCTAssertFalse(KioskEventZoom.isRisingEdge(previous: nil, current: "on", domain: "binary_sensor"))
        XCTAssertTrue(KioskEventZoom.isRisingEdge(previous: "off", current: "on", domain: "binary_sensor"))
        XCTAssertFalse(KioskEventZoom.isRisingEdge(previous: "on", current: "on", domain: "binary_sensor"))
        XCTAssertTrue(KioskEventZoom.isActive(state: "unlocked", domain: "lock"))
        XCTAssertFalse(KioskEventZoom.isActive(state: "locked", domain: "lock"))
        XCTAssertTrue(KioskEventZoom.isActive(state: "open", domain: "cover"))
        XCTAssertFalse(KioskEventZoom.isActive(state: "closed", domain: "cover"))
    }

    func testEventZoomFocusesTheMappedRoomThenReturnsAfterTheTimeout() {
        let mapping = KioskTriggerMapping(entityId: "binary_sensor.doorbell", roomId: SampleApartment.kitchenID)
        let camera = RoomCameraLink(roomId: SampleApartment.kitchenID, entityId: "camera.porch", name: "Porch")
        var memory = KioskEventZoomMemory.empty
        let start = Date(timeIntervalSince1970: 5_000)
        let off = EntitySnapshot(entityId: "binary_sensor.doorbell", state: "off", domain: "binary_sensor")
        let on = EntitySnapshot(entityId: "binary_sensor.doorbell", state: "on", domain: "binary_sensor")

        var action: KioskEventZoomAction
        (memory, action) = KioskEventZoom.observe(
            memory: memory,
            snapshots: [off.entityId: off],
            mappings: [mapping],
            cameras: [camera],
            now: start,
            timeout: 45,
            cooldown: 20,
            enabled: true
        )
        XCTAssertEqual(action, .none)

        (memory, action) = KioskEventZoom.observe(
            memory: memory,
            snapshots: [on.entityId: on],
            mappings: [mapping],
            cameras: [camera],
            now: start.addingTimeInterval(2),
            timeout: 45,
            cooldown: 20,
            enabled: true
        )
        XCTAssertEqual(action, .focus(roomId: SampleApartment.kitchenID, cameraEntityId: "camera.porch"))
        XCTAssertEqual(memory.activeRoomId, SampleApartment.kitchenID)

        (memory, action) = KioskEventZoom.observe(
            memory: memory,
            snapshots: [on.entityId: on],
            mappings: [mapping],
            cameras: [camera],
            now: start.addingTimeInterval(10),
            timeout: 45,
            cooldown: 20,
            enabled: true
        )
        XCTAssertEqual(action, .none)

        (memory, action) = KioskEventZoom.observe(
            memory: memory,
            snapshots: [on.entityId: on],
            mappings: [mapping],
            cameras: [camera],
            now: start.addingTimeInterval(48),
            timeout: 45,
            cooldown: 20,
            enabled: true
        )
        XCTAssertEqual(action, .returnToHouse)
        XCTAssertNil(memory.activeRoomId)
        XCTAssertNil(memory.returnAt)
    }

    func testCooldownIgnoresASecondPulseAndCancelReturnClearsTheTimer() {
        let mapping = KioskTriggerMapping(entityId: "binary_sensor.motion", roomId: SampleApartment.livingRoomID)
        var memory = KioskEventZoomMemory.empty
        let start = Date(timeIntervalSince1970: 8_000)
        func snap(_ state: String) -> [String: EntitySnapshot] {
            let item = EntitySnapshot(entityId: "binary_sensor.motion", state: state, domain: "binary_sensor")
            return [item.entityId: item]
        }

        var action: KioskEventZoomAction
        (memory, action) = KioskEventZoom.observe(
            memory: memory, snapshots: snap("off"), mappings: [mapping], cameras: [],
            now: start, enabled: true
        )
        (memory, action) = KioskEventZoom.observe(
            memory: memory, snapshots: snap("on"), mappings: [mapping], cameras: [],
            now: start.addingTimeInterval(1), cooldown: 20, enabled: true
        )
        XCTAssertEqual(action, .focus(roomId: SampleApartment.livingRoomID, cameraEntityId: nil))

        (memory, action) = KioskEventZoom.observe(
            memory: memory, snapshots: snap("off"), mappings: [mapping], cameras: [],
            now: start.addingTimeInterval(3), cooldown: 20, enabled: true
        )
        (memory, action) = KioskEventZoom.observe(
            memory: memory, snapshots: snap("on"), mappings: [mapping], cameras: [],
            now: start.addingTimeInterval(5), cooldown: 20, enabled: true
        )
        XCTAssertEqual(action, .none)

        memory = KioskEventZoom.cancelReturn(memory)
        XCTAssertNil(memory.returnAt)
        (memory, action) = KioskEventZoom.observe(
            memory: memory, snapshots: snap("on"), mappings: [mapping], cameras: [],
            now: start.addingTimeInterval(80), timeout: 45, enabled: true
        )
        XCTAssertEqual(action, .none)
    }

    func testDisabledEventZoomNeverFocuses() {
        let mapping = KioskTriggerMapping(entityId: "lock.front", roomId: SampleApartment.kitchenID)
        var memory = KioskEventZoomMemory.empty
        let locked = EntitySnapshot(entityId: "lock.front", state: "locked", domain: "lock")
        let unlocked = EntitySnapshot(entityId: "lock.front", state: "unlocked", domain: "lock")
        var action: KioskEventZoomAction
        (memory, action) = KioskEventZoom.observe(
            memory: memory, snapshots: [locked.entityId: locked], mappings: [mapping], cameras: [],
            now: Date(), enabled: false
        )
        (memory, action) = KioskEventZoom.observe(
            memory: memory, snapshots: [unlocked.entityId: unlocked], mappings: [mapping], cameras: [],
            now: Date(), enabled: false
        )
        XCTAssertEqual(action, .none)
        XCTAssertEqual(KioskEventZoom.watchedIDs([mapping, mapping]), ["lock.front"])
        XCTAssertEqual(KioskEventZoom.clampedTimeout(2), 10)
        XCTAssertEqual(KioskEventZoom.clampedCooldown(900), 300)
    }

    func testHUDFormatsClockWeatherAndTheNextCalendarEvent() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        let noon = date("2026-12-24T12:05:00Z")
        XCTAssertEqual(KioskHUD.clockText(now: noon, calendar: calendar), "12:05")

        let weather = WeatherSample(
            entityId: "weather.home",
            condition: "partlycloudy",
            temperature: 4.4,
            temperatureUnit: "°C"
        )
        XCTAssertEqual(weather.hudText, "Partly cloudy · 4°C")
        XCTAssertEqual(KioskHUD.weatherLine(weather), "Partly cloudy · 4°C")
        XCTAssertNil(KioskHUD.weatherLine(nil))

        let past = CalendarEventSample(summary: "Breakfast", start: date("2026-12-24T08:00:00Z"), end: date("2026-12-24T09:00:00Z"))
        let next = CalendarEventSample(summary: "Call", start: date("2026-12-24T15:30:00Z"), end: date("2026-12-24T16:00:00Z"))
        let later = CalendarEventSample(summary: "Dinner", start: date("2026-12-24T19:00:00Z"))
        let chosen = KioskHUD.nextEvent([later, past, next], now: noon, calendar: calendar)
        XCTAssertEqual(chosen?.summary, "Call")
        XCTAssertEqual(KioskHUD.eventLine(chosen, now: noon, calendar: calendar), "15:30 Call")

        let parsed = try KioskHUD.parseWeather(from: Data(#"""
        {"entity_id":"weather.home","state":"rainy","attributes":{"temperature":3.2,"temperature_unit":"°C","friendly_name":"Home"}}
        """#.utf8))
        XCTAssertEqual(parsed.condition, "rainy")
        XCTAssertEqual(parsed.temperature ?? -1, 3.2, accuracy: 0.001)
        XCTAssertEqual(parsed.hudText, "Rain · 3°C")

        let events = try KioskHUD.parseCalendarEvents(from: Data(#"""
        [
          {"summary":"Standup","start":{"dateTime":"2026-12-24T09:00:00Z"},"end":{"dateTime":"2026-12-24T09:15:00Z"}},
          {"summary":"Holiday","start":{"date":"2026-12-25"},"end":{"date":"2026-12-26"}}
        ]
        """#.utf8))
        XCTAssertEqual(events.map(\.summary), ["Standup", "Holiday"])
        XCTAssertFalse(events[0].allDay)
        XCTAssertTrue(events[1].allDay)
        XCTAssertEqual(events[0].start, date("2026-12-24T09:00:00Z"))
    }

    func testWeatherSkyMapsConditionsAndPausesParticlesWhenIdle() {
        XCTAssertEqual(WeatherSky.kind(condition: "sunny", daylight: .day, connected: true), .day)
        XCTAssertEqual(WeatherSky.kind(condition: "rainy", daylight: .day, connected: true), .rain)
        XCTAssertEqual(WeatherSky.kind(condition: "snowy", daylight: .night, connected: true), .snow)
        XCTAssertEqual(WeatherSky.kind(condition: "pouring", daylight: .sunset, connected: true), .rain)
        XCTAssertEqual(WeatherSky.kind(condition: "cloudy", daylight: .sunset, connected: true), .dusk)
        XCTAssertEqual(WeatherSky.kind(condition: "clear-night", daylight: .night, connected: true), .night)
        XCTAssertEqual(WeatherSky.kind(condition: "rainy", daylight: .day, connected: false), .day)
        XCTAssertEqual(WeatherSky.kind(condition: nil, daylight: .sunrise, connected: false), .dusk)

        let rain = WeatherSky.look(condition: "rainy", daylight: .day, connected: true, renderingPaused: false)
        XCTAssertTrue(rain.showsRain)
        XCTAssertTrue(rain.particlesActive)
        XCTAssertFalse(rain.showsStars)

        let paused = WeatherSky.look(condition: "snowy", daylight: .night, connected: true, renderingPaused: true)
        XCTAssertTrue(paused.showsSnow)
        XCTAssertFalse(paused.particlesActive)

        let night = WeatherSky.look(condition: "sunny", daylight: .night, connected: true, renderingPaused: false)
        XCTAssertEqual(night.kind, .night)
        XCTAssertTrue(night.showsStars)
        XCTAssertFalse(night.particlesActive)

        let dusk = WeatherSky.look(condition: nil, daylight: .sunset, connected: false, renderingPaused: false)
        XCTAssertTrue(dusk.duskGradient)
        XCTAssertEqual(dusk.kind, .dusk)

        let off = WeatherSky.look(condition: "rainy", daylight: .day, connected: true, renderingPaused: false, enabled: false)
        XCTAssertFalse(off.showsRain)
        XCTAssertFalse(off.particlesActive)
    }

    func testCameraProxyAndCalendarRequestsKeepTheBearerToken() async throws {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let transport = ScriptedTransport { request in
            let path = request.url?.path ?? ""
            if path == "/api/camera_proxy/camera.porch" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
                XCTAssertTrue((request.value(forHTTPHeaderField: "Accept") ?? "").contains("image/"))
                return HTTPResponse(statusCode: 200, data: jpeg)
            }
            if path == "/api/states/weather.home" {
                return HTTPResponse(
                    statusCode: 200,
                    data: Data(#"{"entity_id":"weather.home","state":"snowy","attributes":{"temperature":-2,"temperature_unit":"°C"}}"#.utf8)
                )
            }
            if path == "/api/calendars/calendar.family" {
                let query = request.url?.query ?? ""
                XCTAssertTrue(query.contains("start="))
                XCTAssertTrue(query.contains("end="))
                return HTTPResponse(
                    statusCode: 200,
                    data: Data(#"[{"summary":"Lunch","start":{"dateTime":"2026-12-24T12:00:00Z"}}]"#.utf8)
                )
            }
            return HTTPResponse(statusCode: 404, data: Data())
        }
        let client = HomeAssistantClient(
            endpoint: HomeAssistantEndpoint(
                baseURL: URL(string: "http://homeassistant.local:8123")!,
                token: "test-token"
            ),
            transport: transport
        )
        let image = try await client.cameraImage(entityId: "camera.porch")
        XCTAssertEqual(image, jpeg)
        let weather = try await client.weather(entityId: "weather.home")
        XCTAssertEqual(weather.condition, "snowy")
        XCTAssertEqual(weather.temperature ?? 0, -2, accuracy: 0.001)
        let events = try await client.calendarEvents(
            entityId: "calendar.family",
            start: date("2026-12-24T00:00:00Z"),
            end: date("2026-12-25T12:00:00Z")
        )
        XCTAssertEqual(events.map(\.summary), ["Lunch"])

        do {
            _ = try await client.cameraImage(entityId: "light.kitchen")
            XCTFail("Expected a non-camera id to be rejected")
        } catch HomeStateError.invalidEntityId {
            // expected
        }
    }

    func testCalendarURLKeepsQueryItems() throws {
        let endpoint = HomeAssistantEndpoint(
            baseURL: try XCTUnwrap(URL(string: "http://homeassistant.local:8123")),
            token: "token"
        )
        let url = try XCTUnwrap(endpoint.url(
            path: HomeAssistantAPI.calendarEvents("calendar.family"),
            queryItems: [
                URLQueryItem(name: "start", value: "2026-12-24T00:00:00Z"),
                URLQueryItem(name: "end", value: "2026-12-25T00:00:00Z")
            ]
        ))
        XCTAssertEqual(url.path, "/api/calendars/calendar.family")
        XCTAssertTrue(url.absoluteString.contains("start="))
        XCTAssertEqual(HomeAssistantAPI.cameraProxy("camera.porch"), "/api/camera_proxy/camera.porch")
    }

    private func date(_ text: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)!
    }
}
