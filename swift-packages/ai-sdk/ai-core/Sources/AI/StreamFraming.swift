import Foundation

/// How a service frames the body of a streamed response.
public enum StreamFraming: Sendable, Equatable {
  /// `text/event-stream`: lines of `event:`, `data:` and `id:` fields.
  case serverSentEvents
  /// Envelopes of one flags byte, a 4-byte big-endian length and that many
  /// payload bytes, as Connect's streaming RPCs send them.
  case lengthPrefixedEnvelopes
}

/// One length-prefixed envelope of a stream.
public struct StreamEnvelope: Sendable, Equatable {
  /// The flags byte: for Connect, bit 0 is gzip-compressed and bit 1 the
  /// end-of-stream envelope.
  public var flags: UInt8
  public var payload: Data

  public init(flags: UInt8, payload: Data) {
    self.flags = flags
    self.payload = payload
  }

  /// Whether the payload is compressed (Connect flag 0x01).
  public var isCompressed: Bool { flags & 0x01 != 0 }
  /// Whether this is the stream's end envelope (Connect flag 0x02).
  public var isEndOfStream: Bool { flags & 0x02 != 0 }

  /// Frames `payload` as one envelope with `flags`.
  public static func frame(_ payload: Data, flags: UInt8 = 0) -> Data {
    var data = Data([flags])
    var length = UInt32(payload.count).bigEndian
    withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
    data.append(payload)
    return data
  }
}

/// Splits a byte stream into envelopes as chunks arrive.
struct StreamEnvelopeSplitter {
  private var buffer = Data()
  /// The largest envelope accepted, so a corrupt length cannot exhaust memory.
  static let maximumPayload = 64 << 20

  mutating func feed(_ chunk: Data) throws(AIError) -> [StreamEnvelope] {
    buffer.append(chunk)
    var envelopes: [StreamEnvelope] = []
    while buffer.count >= 5 {
      let start = buffer.startIndex
      let length = buffer[start + 1 ..< start + 5].reduce(0) { $0 << 8 | Int($1) }
      guard length <= Self.maximumPayload else { throw .malformed("A stream envelope claims \(length) bytes.") }
      guard buffer.count >= 5 + length else { break }
      envelopes.append(StreamEnvelope(flags: buffer[start], payload: Data(buffer[start + 5 ..< start + 5 + length])))
      buffer.removeSubrange(start ..< start + 5 + length)
    }
    return envelopes
  }

  /// Bytes left over that do not make a whole envelope.
  var remainder: Int { buffer.count }
}
