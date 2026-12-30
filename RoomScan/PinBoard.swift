import Foundation
import Observation
import RoomScanCore

@MainActor
@Observable
final class PinBoard {
    private var provider: any HomeStateProvider
    @ObservationIgnored private var endpoint: HomeAssistantEndpoint?
    @ObservationIgnored private var watched: [DevicePin] = []
    /// Extra entity ids the kiosk watches (triggers, weather). Not written into the home.
    @ObservationIgnored private var extraWatchIDs: [String] = []
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var socketTask: Task<Void, Never>?

    private(set) var snapshots: [String: EntitySnapshot] = [:]
    /// Latest `sun.sun` sample when Home Assistant is connected. Nil on the mock provider.
    private(set) var sun: SunSample?
    private(set) var banner = "States are sample data on this iPhone. Home Assistant is not connected."
    private(set) var lastError: String?
    private(set) var isLive = false
    private(set) var socketConnected = false
    private(set) var reconnecting = false
    @ObservationIgnored private var reconnect = SocketReconnectMachine()

    init(provider: any HomeStateProvider = MockHomeStateProvider()) {
        self.provider = provider
    }

    func use(provider: any HomeStateProvider, live: Bool, endpoint: HomeAssistantEndpoint?) {
        pollTask?.cancel()
        socketTask?.cancel()
        pollTask = nil
        socketTask = nil
        self.provider = provider
        self.endpoint = endpoint
        isLive = live
        socketConnected = false
        reconnecting = false
        reconnect = SocketReconnectMachine()
        snapshots = [:]
        sun = nil
        extraWatchIDs = []
        lastError = nil
        banner = live
            ? "Connecting to Home Assistant."
            : "States are sample data on this iPhone. Home Assistant is not connected."
        guard live, let endpoint else { return }
        let watchedPins = watched
        socketTask = Task { [weak self] in
            await self?.runSocket(endpoint)
        }
        pollTask = Task { [weak self] in
            await self?.runPoll(initialPins: watchedPins)
        }
    }

    func watchExtra(_ ids: [String]) {
        extraWatchIDs = ids.compactMap { raw in
            if case .valid(let id) = EntityIDRules.check(raw) { return id }
            return nil
        }
    }

    func refresh(pins: [DevicePin]) async {
        watched = pins
        if !isLive {
            sun = nil
        }
        let linked = linkedIDs(in: pins)
        var ids = linked
        if isLive && !ids.contains(DaylightMath.sunEntityID) {
            ids.append(DaylightMath.sunEntityID)
        }
        if isLive {
            for extra in extraWatchIDs where !ids.contains(extra) {
                ids.append(extra)
            }
        }
        guard !ids.isEmpty else {
            snapshots = [:]
            banner = extraWatchIDs.isEmpty
                ? "No linked devices yet. Add an entity id such as light.kitchen."
                : banner
            lastError = nil
            return
        }
        do {
            let loaded = try await provider.snapshots(for: ids)
            var map: [String: EntitySnapshot] = [:]
            for item in loaded {
                map[item.entityId] = item
            }
            if let sunSnapshot = map[DaylightMath.sunEntityID] {
                sun = SunSample(sunSnapshot)
            }
            if !linked.contains(DaylightMath.sunEntityID) {
                map.removeValue(forKey: DaylightMath.sunEntityID)
            }
            snapshots = map
            lastError = nil
            updateBanner(hasLinks: !linked.isEmpty)
        } catch {
            lastError = error.localizedDescription
            updateBanner(hasLinks: !linked.isEmpty)
        }
    }

    func toggle(_ pin: DevicePin) async {
        guard let raw = pin.entityId, case .valid(let id) = EntityIDRules.check(raw) else { return }
        do {
            let updated = try await provider.perform(.toggle, entityId: id)
            snapshots[updated.entityId] = updated
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func callService(domain: String, service: String, entityIds: [String], data: [String: String] = [:]) async {
        do {
            try await provider.callService(domain: domain, service: service, entityIds: entityIds, data: data)
            lastError = nil
            await refresh(pins: watched)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func turnOffLights(entityIds: [String]) async {
        let ids = entityIds.compactMap { raw -> String? in
            if case .valid(let id) = EntityIDRules.check(raw) { return id }
            return nil
        }.filter { $0.hasPrefix("light.") }
        guard !ids.isEmpty else { return }
        await callService(domain: "light", service: "turn_off", entityIds: ids)
    }

    func setBrightness(_ level: Double, pin: DevicePin) async {
        guard let raw = pin.entityId, case .valid(let id) = EntityIDRules.check(raw) else { return }
        do {
            let updated = try await provider.setBrightness(level, entityId: id)
            snapshots[updated.entityId] = updated
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func apply(_ snapshot: EntitySnapshot) {
        if snapshot.entityId == DaylightMath.sunEntityID {
            sun = SunSample(snapshot)
        }
        snapshots[snapshot.entityId] = snapshot
        lastError = nil
        socketConnected = true
        reconnecting = false
        reconnect.markConnected()
        updateBanner(hasLinks: true)
    }

    /// Tiny kiosk label. Sample data when Home Assistant is not configured.
    var connectionStatus: KioskConnectionStatus {
        if !isLive { return .mock }
        if socketConnected { return .live }
        if reconnecting { return .reconnecting }
        if lastError != nil { return .polling }
        return .connecting
    }

    func captions(for pins: [DevicePin]) -> [UUID: String] {
        var map: [UUID: String] = [:]
        for pin in pins {
            guard let snapshot = snapshot(for: pin) else { continue }
            map[pin.id] = snapshot.displayState
        }
        return map
    }

    func looksByPin(for pins: [DevicePin]) -> [UUID: PinLook] {
        var map: [UUID: PinLook] = [:]
        for pin in pins {
            guard let snapshot = snapshot(for: pin) else { continue }
            map[pin.id] = PinLook(snapshot)
        }
        return map
    }

    func looksByEntity(for pins: [DevicePin]) -> [String: PinLook] {
        var map: [String: PinLook] = [:]
        for pin in pins {
            guard let snapshot = snapshot(for: pin) else { continue }
            let look = PinLook(snapshot)
            map[snapshot.entityId] = look
            if let raw = pin.entityId {
                map[raw] = look
            }
        }
        return map
    }

    func snapshot(for pin: DevicePin) -> EntitySnapshot? {
        guard let raw = pin.entityId else { return nil }
        if let exact = snapshots[raw] { return exact }
        if case .valid(let id) = EntityIDRules.check(raw) {
            return snapshots[id]
        }
        return nil
    }

    private func runPoll(initialPins: [DevicePin]) async {
        if !initialPins.isEmpty {
            await refresh(pins: initialPins)
        }
        while !Task.isCancelled {
            do {
                try await Task.sleep(nanoseconds: 8_000_000_000)
            } catch {
                break
            }
            if Task.isCancelled { break }
            let pins = watched
            if !pins.isEmpty || !extraWatchIDs.isEmpty {
                await refresh(pins: pins)
            }
        }
    }

    private func runSocket(_ endpoint: HomeAssistantEndpoint) async {
        reconnect = SocketReconnectMachine()
        reconnect.start()
        while !Task.isCancelled {
            let stream = HomeAssistantEventStream(endpoint: endpoint)
            do {
                for try await update in stream.updates() {
                    switch update {
                    case .ready:
                        self.socketConnected = true
                        self.reconnecting = false
                        self.reconnect.markConnected()
                        self.updateBanner(hasLinks: true)
                    case .dropped:
                        self.socketConnected = false
                        self.reconnecting = true
                        _ = self.reconnect.markDropped()
                        self.updateBanner(hasLinks: !linkedIDs(in: watched).isEmpty)
                    case .state(let snapshot):
                        self.apply(snapshot)
                    }
                }
                if Task.isCancelled { return }
                // The stream finished without an auth failure. Start it again after backoff.
                socketConnected = false
                reconnecting = true
                let delay = reconnect.markDropped()
                updateBanner(hasLinks: !linkedIDs(in: watched).isEmpty)
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                reconnect.markRetryDue()
            } catch is CancellationError {
                reconnect.cancel()
                return
            } catch let error as HomeAssistantClientError where error == .unauthorized {
                reconnect.markUnauthorized()
                socketConnected = false
                reconnecting = false
                lastError = error.localizedDescription
                updateBanner(hasLinks: !linkedIDs(in: watched).isEmpty)
                return
            } catch {
                if Task.isCancelled {
                    reconnect.cancel()
                    return
                }
                socketConnected = false
                reconnecting = true
                lastError = error.localizedDescription
                let delay = reconnect.markDropped()
                updateBanner(hasLinks: !linkedIDs(in: watched).isEmpty)
                do {
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                } catch {
                    return
                }
                reconnect.markRetryDue()
            }
        }
        reconnect.cancel()
    }

    private func updateBanner(hasLinks: Bool) {
        guard hasLinks else {
            banner = "No linked devices yet. Add an entity id such as light.kitchen."
            return
        }
        if !isLive {
            banner = "States are sample data on this iPhone. Home Assistant is not connected."
            return
        }
        if socketConnected {
            banner = "Live from Home Assistant."
            return
        }
        if reconnecting {
            banner = "Home Assistant disconnected. Trying the live socket again. States still refresh every few seconds."
            return
        }
        banner = "Home Assistant states refresh every few seconds."
    }

    private func linkedIDs(in pins: [DevicePin]) -> [String] {
        Array(Set(pins.compactMap { pin -> String? in
            guard let raw = pin.entityId else { return nil }
            if case .valid(let id) = EntityIDRules.check(raw) { return id }
            return nil
        }))
    }
}
