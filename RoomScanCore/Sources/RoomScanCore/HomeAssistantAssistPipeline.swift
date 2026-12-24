import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Events from `assist_pipeline/run` on `/api/websocket`.
public enum AssistPipelineEvent: Equatable, Sendable {
    case runStart(handlerId: Int, language: String?)
    case sttEnd(String)
    case intentEnd(AssistConversationResult)
    case error(String)
    case runEnd
    case ignored
}

extension HomeAssistantSocketCodec {
    /// Starts a pipeline at speech-to-text. Audio is 16-bit PCM at `sampleRate`.
    public static func assistPipelineRun(
        id: Int,
        sampleRate: Int = 16_000,
        pipeline: String? = nil,
        conversationId: String? = nil
    ) -> String {
        var object: [String: Any] = [
            "id": id,
            "type": "assist_pipeline/run",
            "start_stage": "stt",
            "end_stage": "intent",
            "input": ["sample_rate": sampleRate],
            "timeout": 30
        ]
        if let pipeline, !pipeline.isEmpty {
            object["pipeline"] = pipeline
        }
        if let conversationId, !conversationId.isEmpty {
            object["conversation_id"] = conversationId
        }
        return assistStringify(object) ?? #"{"id":2,"type":"assist_pipeline/run","start_stage":"stt","end_stage":"intent","input":{"sample_rate":16000}}"#
    }

    /// Binary frame: one handler-id byte, then PCM. An empty payload ends the stream.
    public static func assistAudioFrame(handlerId: Int, pcm: Data) -> Data {
        var data = Data([UInt8(clamping: handlerId)])
        data.append(pcm)
        return data
    }

    public static func assistAudioEnd(handlerId: Int) -> Data {
        Data([UInt8(clamping: handlerId)])
    }

    public static func decodeAssistEvent(_ text: String) -> AssistPipelineEvent {
        decodeAssistEvent(Data(text.utf8))
    }

    public static func decodeAssistEvent(_ data: Data) -> AssistPipelineEvent {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .ignored
        }
        if (object["type"] as? String) == "result", (object["success"] as? Bool) == false {
            let error = object["error"] as? [String: Any]
            let message = (error?["message"] as? String) ?? "Home Assistant rejected the Assist pipeline."
            return .error(message)
        }
        guard (object["type"] as? String) == "event" else { return .ignored }
        guard let event = object["event"] as? [String: Any] else { return .ignored }
        let kind = event["type"] as? String ?? ""
        let payload = event["data"] as? [String: Any] ?? [:]
        switch kind {
        case "run-start":
            let runner = payload["runner_data"] as? [String: Any]
            let handler = intValue(runner?["stt_binary_handler_id"]) ?? 1
            let language = payload["language"] as? String
            return .runStart(handlerId: handler, language: language)
        case "stt-end":
            let text = payload["stt_output"] as? [String: Any]
            let spoken = (text?["text"] as? String) ?? (payload["text"] as? String) ?? ""
            return .sttEnd(spoken)
        case "intent-end":
            let output = payload["intent_output"] ?? payload
            return .intentEnd(AssistConversation.parse(output))
        case "error":
            let message = (payload["message"] as? String) ?? "Assist could not finish that request."
            return .error(message)
        case "run-end":
            return .runEnd
        default:
            return .ignored
        }
    }

    static func assistStringify(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let number = value as? NSNumber { return number.intValue }
        return nil
    }
}

/// One Assist pipeline run over `/api/websocket`. Audio is uploaded; text stays unused.
public final class HomeAssistantAssistPipeline: @unchecked Sendable {
    private let endpoint: HomeAssistantEndpoint
    private let session: URLSession

    public init(endpoint: HomeAssistantEndpoint, session: URLSession = .shared) {
        self.endpoint = endpoint
        self.session = session
    }

    /// Streams 16-bit mono PCM to the preferred Assist pipeline and returns the intent reply.
    public func run(pcm: Data, sampleRate: Int = 16_000) async throws -> AssistConversationResult {
        guard let url = endpoint.webSocketURL else {
            throw HomeAssistantClientError.invalidBaseURL
        }
        let token = endpoint.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw HomeAssistantClientError.emptyToken }
        let task = session.webSocketTask(with: url)
        task.resume()
        defer { task.cancel(with: .goingAway, reason: nil) }

        return try await withTaskCancellationHandler {
            try await self.converse(task, token: token, pcm: pcm, sampleRate: sampleRate)
        } onCancel: {
            task.cancel(with: .goingAway, reason: nil)
        }
    }

    private func converse(
        _ task: URLSessionWebSocketTask,
        token: String,
        pcm: Data,
        sampleRate: Int
    ) async throws -> AssistConversationResult {
        let hello = try await receiveRaw(task)
        guard case .authRequired = HomeAssistantSocketCodec.decode(hello) else {
            throw HomeAssistantClientError.malformedResponse
        }
        try await task.send(.string(HomeAssistantSocketCodec.authMessage(token: token)))
        let auth = try await receiveRaw(task)
        switch HomeAssistantSocketCodec.decode(auth) {
        case .authOk:
            break
        case .authInvalid:
            throw HomeAssistantClientError.unauthorized
        default:
            throw HomeAssistantClientError.malformedResponse
        }

        try await task.send(.string(HomeAssistantSocketCodec.assistPipelineRun(id: 2, sampleRate: sampleRate)))

        var handlerId: Int?
        var speech = ""
        var result: AssistConversationResult?
        var sentAudio = false

        while !Task.isCancelled {
            let message = try await receiveRaw(task)
            switch HomeAssistantSocketCodec.decodeAssistEvent(message) {
            case .runStart(let id, _):
                handlerId = id
                if !sentAudio {
                    try await sendAudio(pcm, handlerId: id, on: task)
                    sentAudio = true
                }
            case .sttEnd(let text):
                if !text.isEmpty { speech = text }
            case .intentEnd(let parsed):
                result = parsed
            case .error(let message):
                throw HomeAssistantClientError.transport(message)
            case .runEnd:
                if var finished = result {
                    if finished.speech.isEmpty { finished.speech = speech }
                    return finished
                }
                if !speech.isEmpty {
                    return AssistConversationResult(speech: speech)
                }
                throw HomeAssistantClientError.malformedResponse
            case .ignored:
                if case .result(_, let success) = HomeAssistantSocketCodec.decode(message), !success, handlerId == nil {
                    throw HomeAssistantClientError.malformedResponse
                }
            }
        }
        throw CancellationError()
    }

    private func sendAudio(_ pcm: Data, handlerId: Int, on task: URLSessionWebSocketTask) async throws {
        let chunk = 3_200
        var offset = 0
        while offset < pcm.count {
            let end = min(offset + chunk, pcm.count)
            let slice = pcm.subdata(in: offset..<end)
            try await task.send(.data(HomeAssistantSocketCodec.assistAudioFrame(handlerId: handlerId, pcm: slice)))
            offset = end
        }
        try await task.send(.data(HomeAssistantSocketCodec.assistAudioEnd(handlerId: handlerId)))
    }

    private func receiveRaw(_ task: URLSessionWebSocketTask) async throws -> Data {
        let message = try await task.receive()
        switch message {
        case .string(let text):
            return Data(text.utf8)
        case .data(let data):
            return data
        @unknown default:
            return Data()
        }
    }
}
