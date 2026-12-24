import Foundation

/// Parsed Home Assistant conversation reply. Entity ids come from
/// `response.data.targets`, `response.data.success`, or a pipeline `intent_output`.
public struct AssistConversationResult: Equatable, Sendable {
    public var speech: String
    public var conversationId: String?
    public var language: String?
    public var responseType: String?
    public var entityIds: [String]
    public var continueConversation: Bool

    public init(
        speech: String,
        conversationId: String? = nil,
        language: String? = nil,
        responseType: String? = nil,
        entityIds: [String] = [],
        continueConversation: Bool = false
    ) {
        self.speech = speech
        self.conversationId = conversationId
        self.language = language
        self.responseType = responseType
        self.entityIds = entityIds
        self.continueConversation = continueConversation
    }
}

/// Pins and rooms an Assist reply named. Empty when no placed pin matches.
public struct AssistHighlight: Equatable, Sendable {
    public var pinIDs: Set<UUID>
    public var roomIDs: Set<UUID>
    public var entityIds: [String]

    public init(pinIDs: Set<UUID> = [], roomIDs: Set<UUID> = [], entityIds: [String] = []) {
        self.pinIDs = pinIDs
        self.roomIDs = roomIDs
        self.entityIds = entityIds
    }

    public var isEmpty: Bool { pinIDs.isEmpty && roomIDs.isEmpty }
}

public enum AssistConversation {
    /// Home Assistant language tag. Swedish devices use `sv`; everything else uses `en`.
    public static func languageCode(localeIdentifier: String) -> String {
        let lowered = localeIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowered == "sv" || lowered.hasPrefix("sv-") || lowered.hasPrefix("sv_") {
            return "sv"
        }
        return "en"
    }

    /// Speech locale for `SFSpeechRecognizer`. Swedish or English, following the device.
    public static func speechLocaleIdentifier(localeIdentifier: String) -> String {
        languageCode(localeIdentifier: localeIdentifier) == "sv" ? "sv-SE" : "en-US"
    }

    public static func parse(_ data: Data) throws -> AssistConversationResult {
        guard !data.isEmpty else { throw HomeAssistantClientError.malformedResponse }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw HomeAssistantClientError.malformedResponse
        }
        return parse(object)
    }

    public static func parse(_ object: Any) -> AssistConversationResult {
        let root = asDictionary(object) ?? [:]
        let conversation = conversationObject(in: root)
        let response = asDictionary(conversation["response"]) ?? conversation
        let data = asDictionary(response["data"]) ?? [:]
        let speech = speechText(in: response)
        let conversationId = string(conversation["conversation_id"]) ?? string(root["conversation_id"])
        let language = string(response["language"]) ?? string(conversation["language"])
        let responseType = string(response["response_type"])
        let continueConversation = (conversation["continue_conversation"] as? Bool)
            ?? (root["continue_conversation"] as? Bool)
            ?? false
        var ids: [String] = []
        collectEntityIds(from: data["targets"], into: &ids)
        collectEntityIds(from: data["success"], into: &ids)
        collectEntityIds(from: data["failed"], into: &ids)
        collectEntityIds(from: conversation["intent_output"], into: &ids)
        collectLooseEntityIds(from: data, into: &ids)
        return AssistConversationResult(
            speech: speech,
            conversationId: conversationId,
            language: language,
            responseType: responseType,
            entityIds: unique(ids),
            continueConversation: continueConversation
        )
    }

    /// Entity ids named by a pipeline event (`intent-end` / `intent_output`) or a raw conversation body.
    public static func entityIds(fromPipelineEvent object: Any) -> [String] {
        parse(object).entityIds
    }

    /// Match reply entity ids to pins that are already placed. Unmatched ids leave the model alone.
    public static func highlight(entityIds: [String], pins: [DevicePin]) -> AssistHighlight {
        var wanted: Set<String> = []
        for raw in entityIds {
            if case .valid(let id) = EntityIDRules.check(raw) {
                wanted.insert(id)
            }
        }
        guard !wanted.isEmpty else { return AssistHighlight() }
        var pinIDs: Set<UUID> = []
        var roomIDs: Set<UUID> = []
        var matched: [String] = []
        for pin in pins {
            guard let raw = pin.entityId, case .valid(let id) = EntityIDRules.check(raw), wanted.contains(id) else {
                continue
            }
            pinIDs.insert(pin.id)
            if let roomId = pin.roomId {
                roomIDs.insert(roomId)
            }
            if !matched.contains(id) {
                matched.append(id)
            }
        }
        return AssistHighlight(pinIDs: pinIDs, roomIDs: roomIDs, entityIds: matched)
    }

    public static func highlight(result: AssistConversationResult, pins: [DevicePin]) -> AssistHighlight {
        highlight(entityIds: result.entityIds, pins: pins)
    }

    private static func conversationObject(in root: [String: Any]) -> [String: Any] {
        if let output = asDictionary(root["intent_output"]) {
            return output
        }
        if let event = asDictionary(root["event"]) {
            if let data = asDictionary(event["data"]), let output = asDictionary(data["intent_output"]) {
                return output
            }
            if let output = asDictionary(event["intent_output"]) {
                return output
            }
        }
        if let data = asDictionary(root["data"]), let output = asDictionary(data["intent_output"]) {
            return output
        }
        return root
    }

    private static func speechText(in response: [String: Any]) -> String {
        if let speech = asDictionary(response["speech"]) {
            if let plain = asDictionary(speech["plain"]), let text = string(plain["speech"]), !text.isEmpty {
                return text
            }
            if let ssml = asDictionary(speech["ssml"]), let text = string(ssml["speech"]), !text.isEmpty {
                return stripSSML(text)
            }
            if let text = string(speech["speech"]), !text.isEmpty {
                return text
            }
        }
        if let text = string(response["speech"]), !text.isEmpty {
            return text
        }
        return ""
    }

    private static func collectEntityIds(from value: Any?, into ids: inout [String]) {
        guard let value else { return }
        if let list = value as? [Any] {
            for item in list {
                collectEntityIds(from: item, into: &ids)
            }
            return
        }
        if let text = value as? String {
            appendIfEntity(text, into: &ids)
            return
        }
        guard let dictionary = asDictionary(value) else { return }
        if let type = string(dictionary["type"])?.lowercased(), type == "entity" {
            if let id = string(dictionary["id"]) {
                appendIfEntity(id, into: &ids)
            }
        }
        if let id = string(dictionary["entity_id"]) {
            appendIfEntity(id, into: &ids)
        }
        if let id = string(dictionary["id"]), string(dictionary["type"]) == nil {
            appendIfEntity(id, into: &ids)
        }
        if let nested = dictionary["intent_output"] {
            collectEntityIds(from: nested, into: &ids)
        }
        if let data = asDictionary(dictionary["data"]) {
            collectEntityIds(from: data["targets"], into: &ids)
            collectEntityIds(from: data["success"], into: &ids)
        }
        if let response = dictionary["response"] {
            collectEntityIds(from: response, into: &ids)
        }
    }

    private static func collectLooseEntityIds(from data: [String: Any], into ids: inout [String]) {
        for (key, value) in data {
            if key == "targets" || key == "success" || key == "failed" { continue }
            collectEntityIds(from: value, into: &ids)
        }
    }

    private static func appendIfEntity(_ raw: String, into ids: inout [String]) {
        if case .valid(let id) = EntityIDRules.check(raw) {
            ids.append(id)
        }
    }

    private static func unique(_ ids: [String]) -> [String] {
        var seen: Set<String> = []
        var ordered: [String] = []
        for id in ids where seen.insert(id).inserted {
            ordered.append(id)
        }
        return ordered
    }

    private static func asDictionary(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    private static func string(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func stripSSML(_ raw: String) -> String {
        raw.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Wake-word phrases for the on-device keyword spotter. Off until Settings turns it on.
public enum AssistWakeWord {
    public static func phrases(localeIdentifier: String) -> [String] {
        if AssistConversation.languageCode(localeIdentifier: localeIdentifier) == "sv" {
            return ["hej hem", "okej hem", "hey home", "ok home"]
        }
        return ["hey home", "ok home", "okay home", "hej hem"]
    }

    /// True when `transcript` contains a wake phrase. The remainder is the command after the phrase.
    public static func match(transcript: String, localeIdentifier: String) -> (matched: Bool, remainder: String) {
        let folded = fold(transcript)
        guard !folded.isEmpty else { return (false, "") }
        for phrase in phrases(localeIdentifier: localeIdentifier) {
            let needle = fold(phrase)
            if folded == needle {
                return (true, "")
            }
            if folded.hasPrefix(needle + " ") {
                let remainder = String(folded.dropFirst(needle.count)).trimmingCharacters(in: .whitespaces)
                return (true, remainder)
            }
            if let range = folded.range(of: " " + needle + " ") {
                let remainder = String(folded[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                return (true, remainder)
            }
            if folded.hasSuffix(" " + needle) {
                return (true, "")
            }
        }
        return (false, "")
    }

    private static func fold(_ raw: String) -> String {
        raw.lowercased()
            .replacingOccurrences(of: "[^a-zåäö0-9 ]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: " +", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
