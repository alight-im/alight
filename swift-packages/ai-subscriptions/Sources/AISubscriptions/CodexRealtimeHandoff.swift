import Foundation

/// Encodes a Harmony agent's result for its originating live voice delegation.
public enum CodexRealtimeHandoff {
  /// Builds ordered data-channel messages, each containing at most 500 UTF-8
  /// bytes of text, without splitting a Unicode scalar.
  public static func result(id: String, text: String) throws -> [Data] {
    guard !id.isEmpty else { throw Failure.missingID }
    var chunks: [String] = []
    var chunk = ""
    var length = 0
    for scalar in text.unicodeScalars {
      let size = scalar.utf8.count
      if length + size > 500 {
        chunks.append(chunk)
        chunk = ""
        length = 0
      }
      chunk.unicodeScalars.append(scalar)
      length += size
    }
    if !chunk.isEmpty || chunks.isEmpty { chunks.append(chunk) }
    return try chunks.map {
      try JSONEncoder().encode(Message(
        type: "delegation.context.append", delegationItemID: id,
        channel: "speakable", content: [Content(type: "input_text", text: $0)]))
    }
  }

  public enum Failure: Error, Sendable, Equatable {
    case missingID
  }

  private struct Message: Encodable {
    let type: String
    let delegationItemID: String
    let channel: String
    let content: [Content]

    enum CodingKeys: String, CodingKey {
      case type, channel, content
      case delegationItemID = "delegation_item_id"
    }
  }

  private struct Content: Encodable {
    let type: String
    let text: String
  }
}
