import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPResponse: Equatable, Sendable {
    public var statusCode: Int
    public var data: Data

    public init(statusCode: Int, data: Data) {
        self.statusCode = statusCode
        self.data = data
    }
}

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResponse
}

public final class URLSessionHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> HTTPResponse {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw HomeAssistantClientError.transport("The server did not return an HTTP response.")
            }
            return HTTPResponse(statusCode: http.statusCode, data: data)
        } catch let error as HomeAssistantClientError {
            throw error
        } catch {
            throw HomeAssistantClientError.transport(error.localizedDescription)
        }
    }
}

/// REST client for Home Assistant. The long-lived token is supplied by the caller
/// (the app keeps it in the Keychain) and is never written into a home file.
public actor HomeAssistantClient: HomeStateProvider {
    public let endpoint: HomeAssistantEndpoint
    private let transport: any HTTPTransport

    public init(endpoint: HomeAssistantEndpoint, transport: any HTTPTransport = URLSessionHTTPTransport()) {
        self.endpoint = endpoint
        self.transport = transport
    }

    public func probe() async throws -> HomeAssistantProbe {
        let api = try await send(path: HomeAssistantAPI.root)
        var configData: Data?
        if let configResponse = try? await send(path: HomeAssistantAPI.config) {
            configData = configResponse.data
        }
        let health = try? await send(path: HomeAssistantAPI.integrationHealth)
        let installed = health?.statusCode == 200
        return try HomeAssistantDecoding.probe(
            apiData: api.data,
            configData: configData,
            uploadInstalled: installed
        )
    }

    public func listEntities() async throws -> [HAEntityRecord] {
        let response = try await send(path: HomeAssistantAPI.states)
        return try HomeAssistantDecoding.records(from: response.data)
    }

    public func snapshot(for entityId: String) async throws -> EntitySnapshot {
        let id = try requireID(entityId)
        let response = try await send(path: HomeAssistantAPI.state(id))
        let records = try HomeAssistantDecoding.records(from: response.data)
        guard let record = records.first(where: { $0.entityId == id }) ?? records.first else {
            throw HomeAssistantClientError.malformedResponse
        }
        return record.snapshot
    }

    public func snapshots(for entityIds: [String]) async throws -> [EntitySnapshot] {
        let wanted = try entityIds.map(requireID)
        let records = try await listEntities()
        var byID: [String: EntitySnapshot] = [:]
        for record in records {
            byID[record.entityId] = record.snapshot
        }
        return wanted.map { id in
            if let found = byID[id] { return found }
            let domain = id.split(separator: ".").first.map(String.init) ?? "unknown"
            return EntitySnapshot(entityId: id, state: "unavailable", domain: domain)
        }
    }

    public func upload(slug: String, files: [HomeScannerFile]) async throws -> HomeScannerUploadReceipt {
        guard let slug = HomeScannerSlug.accept(slug) else {
            throw HomeAssistantClientError.httpStatus(400, "That folder name cannot be used on the server.")
        }
        guard files.contains(where: { $0.filename == "layout.json" }) else {
            throw HomeAssistantClientError.malformedResponse
        }
        let boundary = "HomeScanner\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let body = MultipartForm.body(files: files, boundary: boundary)
        let response = try await send(
            path: "/api/home_scanner/upload/\(slug)",
            method: "POST",
            body: body,
            contentType: "multipart/form-data; boundary=\(boundary)"
        )
        return try HomeAssistantDecoding.uploadReceipt(from: response.data, fallbackSlug: slug)
    }

    public func perform(_ action: EntityAction, entityId: String) async throws -> EntitySnapshot {
        let id = try requireID(entityId)
        let current = try await snapshot(for: id)
        guard current.isToggleable else {
            throw HomeStateError.notToggleable(current.entityId)
        }
        let body = try JSONSerialization.data(withJSONObject: ["entity_id": id])
        let response = try await send(
            path: HomeAssistantAPI.service(domain: current.domain, action: action.rawValue),
            method: "POST",
            body: body,
            contentType: "application/json"
        )
        if let records = try? HomeAssistantDecoding.records(from: response.data),
           let match = records.first(where: { $0.entityId == id }) {
            return match.snapshot
        }
        return try await snapshot(for: id)
    }

    /// Area names from the template API (`area_name`). Keys are canonical entity ids.
    /// Entities with no area are omitted. A JSON error body is rejected.
    public func areaNamesByEntity() async throws -> [String: String] {
        let body = try JSONSerialization.data(withJSONObject: ["template": HomeAssistantAPI.areaNameTemplate])
        let response = try await send(
            path: HomeAssistantAPI.template,
            method: "POST",
            body: body,
            contentType: "application/json"
        )
        return try HomeAssistantDecoding.areaNames(from: response.data)
    }

    /// Sends recognized text to Assist. The body is JSON text; audio is not included.
    public func processConversation(
        text: String,
        language: String? = nil,
        conversationId: String? = nil
    ) async throws -> AssistConversationResult {
        let spoken = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else {
            throw HomeAssistantClientError.httpStatus(400, "Assist needs a sentence.")
        }
        var payload: [String: Any] = ["text": spoken]
        if let language, !language.isEmpty {
            payload["language"] = language
        }
        if let conversationId, !conversationId.isEmpty {
            payload["conversation_id"] = conversationId
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        let response = try await send(
            path: HomeAssistantAPI.conversationProcess,
            method: "POST",
            body: body,
            contentType: "application/json"
        )
        return try AssistConversation.parse(response.data)
    }

    /// JPEG (or PNG) bytes from `/api/camera_proxy/<entity_id>`.
    public func cameraImage(entityId: String) async throws -> Data {
        let id = try requireID(entityId)
        guard CameraLink.canonicalCameraID(id) != nil else {
            throw HomeStateError.invalidEntityId(entityId)
        }
        let token = endpoint.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw HomeAssistantClientError.emptyToken }
        guard var request = endpoint.request(
            path: HomeAssistantAPI.cameraProxy(id),
            queryItems: [],
            accept: "image/jpeg,image/*;q=0.8,*/*;q=0.5"
        ) else {
            throw HomeAssistantClientError.invalidBaseURL
        }
        request.httpMethod = "GET"
        let response: HTTPResponse
        do {
            response = try await transport.send(request)
        } catch let error as HomeAssistantClientError {
            throw error
        } catch {
            throw HomeAssistantClientError.transport(error.localizedDescription)
        }
        if response.statusCode == 401 {
            throw HomeAssistantClientError.unauthorized
        }
        guard (200..<300).contains(response.statusCode) else {
            throw HomeAssistantClientError.httpStatus(
                response.statusCode,
                HomeAssistantDecoding.detail(from: response.data)
            )
        }
        guard !response.data.isEmpty else {
            throw HomeAssistantClientError.malformedResponse
        }
        return response.data
    }

    /// `weather.*` state plus `temperature` / `temperature_unit` attributes.
    public func weather(entityId: String) async throws -> WeatherSample {
        let id = try requireID(entityId)
        let response = try await send(path: HomeAssistantAPI.state(id))
        return try KioskHUD.parseWeather(from: response.data)
    }

    /// Events from `GET /api/calendars/<entity_id>?start=&end=`.
    public func calendarEvents(entityId: String, start: Date, end: Date) async throws -> [CalendarEventSample] {
        let id = try requireID(entityId)
        guard let request = endpoint.request(
            path: HomeAssistantAPI.calendarEvents(id),
            queryItems: [
                URLQueryItem(name: "start", value: KioskHUD.iso8601String(from: start)),
                URLQueryItem(name: "end", value: KioskHUD.iso8601String(from: end))
            ]
        ) else {
            throw HomeAssistantClientError.invalidBaseURL
        }
        let token = endpoint.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw HomeAssistantClientError.emptyToken }
        let response: HTTPResponse
        do {
            response = try await transport.send(request)
        } catch let error as HomeAssistantClientError {
            throw error
        } catch {
            throw HomeAssistantClientError.transport(error.localizedDescription)
        }
        if response.statusCode == 401 {
            throw HomeAssistantClientError.unauthorized
        }
        guard (200..<300).contains(response.statusCode) else {
            throw HomeAssistantClientError.httpStatus(
                response.statusCode,
                HomeAssistantDecoding.detail(from: response.data)
            )
        }
        return try KioskHUD.parseCalendarEvents(from: response.data)
    }

    /// `level` is 0...1. Zero turns the light off. Home Assistant receives `brightness` as 1...255.
    public func setBrightness(_ level: Double, entityId: String) async throws -> EntitySnapshot {
        let id = try requireID(entityId)
        let current = try await snapshot(for: id)
        guard current.domain == "light" else {
            throw HomeStateError.notToggleable(current.entityId)
        }
        let clamped = min(1, max(0, level))
        if clamped <= 0.004 {
            return try await perform(.turnOff, entityId: id)
        }
        let haBrightness = max(1, min(255, Int((clamped * 255).rounded())))
        let body = try JSONSerialization.data(withJSONObject: [
            "entity_id": id,
            "brightness": haBrightness
        ])
        let response = try await send(
            path: HomeAssistantAPI.service(domain: "light", action: EntityAction.turnOn.rawValue),
            method: "POST",
            body: body,
            contentType: "application/json"
        )
        if let records = try? HomeAssistantDecoding.records(from: response.data),
           let match = records.first(where: { $0.entityId == id }) {
            return match.snapshot
        }
        return try await snapshot(for: id)
    }

    public func callService(
        domain: String,
        service: String,
        entityIds: [String],
        data: [String: String]
    ) async throws {
        let ids = try entityIds.map(requireID)
        var payload: [String: Any] = data
        if ids.count == 1 {
            payload["entity_id"] = ids[0]
        } else if !ids.isEmpty {
            payload["entity_id"] = ids
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        _ = try await send(
            path: HomeAssistantAPI.service(domain: domain, action: service),
            method: "POST",
            body: body,
            contentType: "application/json"
        )
    }

    @discardableResult
    func send(
        path: String,
        method: String = "GET",
        body: Data? = nil,
        contentType: String? = nil
    ) async throws -> HTTPResponse {
        let token = endpoint.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw HomeAssistantClientError.emptyToken }
        guard let request = endpoint.request(path: path, method: method, body: body, contentType: contentType) else {
            throw HomeAssistantClientError.invalidBaseURL
        }
        let response: HTTPResponse
        do {
            response = try await transport.send(request)
        } catch let error as HomeAssistantClientError {
            throw error
        } catch {
            throw HomeAssistantClientError.transport(error.localizedDescription)
        }
        if response.statusCode == 401 {
            throw HomeAssistantClientError.unauthorized
        }
        guard (200..<300).contains(response.statusCode) else {
            throw HomeAssistantClientError.httpStatus(
                response.statusCode,
                HomeAssistantDecoding.detail(from: response.data)
            )
        }
        return response
    }

    private func requireID(_ raw: String) throws -> String {
        switch EntityIDRules.check(raw) {
        case .valid(let id):
            return id
        case .unset, .invalid:
            throw HomeStateError.invalidEntityId(raw)
        }
    }
}
