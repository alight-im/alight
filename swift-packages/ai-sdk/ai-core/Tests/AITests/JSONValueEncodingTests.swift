import AI
import Foundation
import Testing

/// Request bodies must be byte-stable: providers cache a prompt by its prefix.
@Suite("JSONValue encoding")
struct JSONValueEncodingTests {
  private static func schema() -> JSONValue {
    var properties: [String: JSONValue] = [:]
    for name in ["path", "content", "mode", "encoding", "offset", "limit", "recursive", "pattern"] {
      properties[name] = .object(["type": .string("string"), "description": .string(name)])
    }
    return .object([
      "type": .string("object"), "properties": .object(properties),
      "required": .array([.string("path")]), "additionalProperties": .bool(false),
    ])
  }

  @Test("equal values always encode to the same bytes, keys sorted")
  func stable() throws {
    let first = try Self.schema().encoded()
    for _ in 0..<100 { #expect(try Self.schema().encoded() == first) }
    let text = String(decoding: first, as: UTF8.self)
    #expect(text.hasPrefix(#"{"additionalProperties":false,"properties":{"content""#))
  }
}
