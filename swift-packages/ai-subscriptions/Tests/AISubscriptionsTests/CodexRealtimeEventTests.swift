import Foundation
import Testing

@testable import AISubscriptions

@Suite("Codex realtime events")
struct CodexRealtimeEventTests {
  @Test("only client delegations are handed to the agent")
  func delegation() throws {
    let client = Data(#"{"type":"delegation.created","item":{"type":"delegation","target":"client","id":"d1","content":[{"type":"input_text","text":"find "},{"type":"input_text","text":"this"}]}}"#.utf8)
    let server = Data(#"{"type":"delegation.created","item":{"type":"delegation","target":"server","id":"d2","content":[]}}"#.utf8)
    #expect(try CodexRealtimeEvent.decode(client) == .delegation(id: "d1", text: "find this"))
    #expect(try CodexRealtimeEvent.decode(server) == .other)
  }

  @Test("agent results preserve all text and the delegation ID")
  func result() throws {
    let text = String(repeating: "test 🐟", count: 100)
    let messages = try CodexRealtimeHandoff.result(id: "d1", text: text)
    let objects = try messages.map { try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
    let contents = try objects.map { try #require(($0["content"] as? [[String: String]])?.first?["text"]) }
    #expect(contents.joined() == text)
    #expect(contents.allSatisfy { $0.utf8.count <= 500 })
    #expect(objects.allSatisfy { $0["delegation_item_id"] as? String == "d1" })
  }

  @Test("socket audio retains PCM bytes in both directions")
  func audio() throws {
    let pcm = Data([0, 1, 254, 255])
    let input = try CodexRealtimeAudio.input(pcm)
    let object = try #require(JSONSerialization.jsonObject(with: input) as? [String: String])
    #expect(object["type"] == "input_audio.append")
    #expect(object["audio"] == pcm.base64EncodedString())
    let output = Data(#"{"type":"output_audio.delta","audio":"AAH+/w=="}"#.utf8)
    #expect(try CodexRealtimeEvent.decode(output) == .audio(pcm))
    #expect(throws: CodexRealtimeAudio.Failure.invalidPCM) { try CodexRealtimeAudio.input(Data([1])) }
    let malformed = Data(#"{"type":"output_audio.delta","audio":"bad!"}"#.utf8)
    #expect(throws: CodexRealtimeEvent.Failure.invalidAudio) { try CodexRealtimeEvent.decode(malformed) }
  }
}
