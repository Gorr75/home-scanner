import XCTest
@testable import RoomScanCore

final class AssistConversationTests: XCTestCase {
    func testParsesTargetsAndSuccessEntityIds() throws {
        let json = """
        {
          "response": {
            "response_type": "action_done",
            "language": "en",
            "speech": {"plain": {"speech": "Turned on the kitchen light"}},
            "data": {
              "targets": [
                {"name": "Kitchen", "type": "area", "id": "kitchen"},
                {"name": "Kitchen spots", "type": "entity", "id": "light.kitchen"}
              ],
              "success": [
                {"name": "Kitchen spots", "type": "entity", "id": "Light.Kitchen"},
                {"name": "Hood", "type": "entity", "id": "switch.kitchen_hood"}
              ],
              "failed": []
            }
          },
          "conversation_id": "abc",
          "continue_conversation": false
        }
        """
        let result = try AssistConversation.parse(Data(json.utf8))
        XCTAssertEqual(result.speech, "Turned on the kitchen light")
        XCTAssertEqual(result.conversationId, "abc")
        XCTAssertEqual(result.entityIds, ["light.kitchen", "switch.kitchen_hood"])
        XCTAssertEqual(result.responseType, "action_done")
    }

    func testParsesPipelineIntentOutput() {
        let event = """
        {
          "id": 2,
          "type": "event",
          "event": {
            "type": "intent-end",
            "data": {
              "intent_output": {
                "response": {
                  "speech": {"plain": {"speech": "The kitchen light is on"}},
                  "data": {
                    "success": [{"type": "entity", "id": "light.kitchen", "name": "Kitchen"}]
                  }
                },
                "conversation_id": "pipe-1"
              }
            }
          }
        }
        """
        guard case .intentEnd(let result) = HomeAssistantSocketCodec.decodeAssistEvent(event) else {
            return XCTFail("Expected an intent-end event")
        }
        XCTAssertEqual(result.speech, "The kitchen light is on")
        XCTAssertEqual(result.entityIds, ["light.kitchen"])
        XCTAssertEqual(result.conversationId, "pipe-1")
    }

    func testHighlightMatchesPlacedPinsAndTheirRooms() {
        let kitchen = UUID()
        let living = UUID()
        let kitchenPin = DevicePin(
            id: UUID(),
            roomId: kitchen,
            name: "Kitchen",
            kind: .light,
            entityId: "light.kitchen",
            position: .zero
        )
        let livingPin = DevicePin(
            id: UUID(),
            roomId: living,
            name: "Living",
            kind: .light,
            entityId: "light.living_room",
            position: .zero
        )
        let unlinked = DevicePin(
            id: UUID(),
            roomId: kitchen,
            name: "Spare",
            kind: .other,
            entityId: nil,
            position: .zero
        )
        let highlight = AssistConversation.highlight(
            entityIds: ["light.kitchen", "light.missing"],
            pins: [kitchenPin, livingPin, unlinked]
        )
        XCTAssertEqual(highlight.pinIDs, [kitchenPin.id])
        XCTAssertEqual(highlight.roomIDs, [kitchen])
        XCTAssertEqual(highlight.entityIds, ["light.kitchen"])
    }

    func testUnmatchedEntitiesLeaveTheHighlightEmpty() {
        let pin = DevicePin(
            id: UUID(),
            roomId: UUID(),
            name: "Kitchen",
            kind: .light,
            entityId: "light.kitchen",
            position: .zero
        )
        let highlight = AssistConversation.highlight(entityIds: ["light.garage", "scene.movie"], pins: [pin])
        XCTAssertTrue(highlight.isEmpty)
        XCTAssertTrue(highlight.pinIDs.isEmpty)
        XCTAssertTrue(highlight.roomIDs.isEmpty)
    }

    func testLanguageFollowsSwedishOrEnglish() {
        XCTAssertEqual(AssistConversation.languageCode(localeIdentifier: "sv-SE"), "sv")
        XCTAssertEqual(AssistConversation.speechLocaleIdentifier(localeIdentifier: "sv"), "sv-SE")
        XCTAssertEqual(AssistConversation.languageCode(localeIdentifier: "en-GB"), "en")
        XCTAssertEqual(AssistConversation.speechLocaleIdentifier(localeIdentifier: "de-DE"), "en-US")
    }

    func testWakeWordRemainderAndDefaultPhrases() {
        let hit = AssistWakeWord.match(transcript: "Hey Home, turn on the kitchen", localeIdentifier: "en-US")
        XCTAssertTrue(hit.matched)
        XCTAssertEqual(hit.remainder, "turn on the kitchen")
        let swedish = AssistWakeWord.match(transcript: "Hej hem tänd lampan", localeIdentifier: "sv-SE")
        XCTAssertTrue(swedish.matched)
        XCTAssertEqual(swedish.remainder, "tänd lampan")
        XCTAssertFalse(AssistWakeWord.match(transcript: "turn on the light", localeIdentifier: "en-US").matched)
    }

    func testConversationProcessPostsTextOnly() async throws {
        let transport = ScriptedTransport { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/conversation/process")
            let body = try XCTUnwrap(request.httpBody)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["text"] as? String, "turn on the kitchen light")
            XCTAssertEqual(json["language"] as? String, "en")
            XCTAssertNil(json["audio"])
            XCTAssertEqual(Set(json.keys), ["text", "language"])
            return HTTPResponse(
                statusCode: 200,
                data: Data(#"""
                {"response":{"speech":{"plain":{"speech":"Turned on the kitchen light"}},"data":{"success":[{"type":"entity","id":"light.kitchen"}]}},"conversation_id":"c1"}
                """#.utf8)
            )
        }
        let client = HomeAssistantClient(
            endpoint: HomeAssistantEndpoint(
                baseURL: URL(string: "http://homeassistant.local:8123")!,
                token: "test-token"
            ),
            transport: transport
        )
        let result = try await client.processConversation(text: "turn on the kitchen light", language: "en")
        XCTAssertEqual(result.entityIds, ["light.kitchen"])
        XCTAssertEqual(result.speech, "Turned on the kitchen light")
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testPipelineRunMessageAndAudioFrames() throws {
        let message = HomeAssistantSocketCodec.assistPipelineRun(id: 2, sampleRate: 16_000)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any])
        XCTAssertEqual(json["type"] as? String, "assist_pipeline/run")
        XCTAssertEqual(json["start_stage"] as? String, "stt")
        XCTAssertEqual(json["end_stage"] as? String, "intent")
        let input = try XCTUnwrap(json["input"] as? [String: Any])
        XCTAssertEqual(input["sample_rate"] as? Int, 16_000)

        let frame = HomeAssistantSocketCodec.assistAudioFrame(handlerId: 1, pcm: Data([0xA1, 0xB2, 0xC3]))
        XCTAssertEqual(Array(frame), [1, 0xA1, 0xB2, 0xC3])
        XCTAssertEqual(Array(HomeAssistantSocketCodec.assistAudioEnd(handlerId: 1)), [1])

        let start = """
        {"id":2,"type":"event","event":{"type":"run-start","data":{"language":"en","runner_data":{"stt_binary_handler_id":1,"timeout":300}}}}
        """
        XCTAssertEqual(
            HomeAssistantSocketCodec.decodeAssistEvent(start),
            .runStart(handlerId: 1, language: "en")
        )
    }
}
