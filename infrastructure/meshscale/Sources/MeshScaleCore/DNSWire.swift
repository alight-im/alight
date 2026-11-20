import Foundation

/// The DNS wire codec Magic DNS needs: header and question parsing on the
/// query path (to decide mesh vs. upstream), and message encoding for the
/// answers it synthesizes. Names in answers are written uncompressed —
/// resolvers don't require compression.
///
/// Same minimal-surface approach as `tcsdnsd`'s codec: this is a resolver
/// building block, not a general-purpose DNS library.
public struct DNSWire {

  public enum QType: UInt16, Sendable {
    case a = 1, ns = 2, cname = 5, soa = 6, ptr = 12, mx = 15, txt = 16, aaaa = 28, srv = 33, any = 255
  }

  public struct Question: Sendable, Equatable {
    public var name: String
    public var type: UInt16
    public var qclass: UInt16

    public init(name: String, type: UInt16, qclass: UInt16) {
      self.name = name
      self.type = type
      self.qclass = qclass
    }
  }

  public struct Answer: Sendable, Equatable {
    public var name: String
    public var type: UInt16
    public var ttl: UInt32
    public var rdata: Data

    public init(name: String, type: UInt16, ttl: UInt32, rdata: Data) {
      self.name = name
      self.type = type
      self.ttl = ttl
      self.rdata = rdata
    }
  }

  public struct Message: Sendable {
    public var id: UInt16 = 0
    public var isResponse = false
    /// 0 = NOERROR, 2 = SERVFAIL, 3 = NXDOMAIN, 5 = REFUSED.
    public var rcode: UInt8 = 0
    public var authoritative = false
    /// Echoed from the query — resolvers care.
    public var recursionDesired = false
    public var questions: [Question] = []
    public var answers: [Answer] = []
    /// Authority section — SOA lives here for NXDOMAIN/NODATA.
    public var authority: [Answer] = []

    public init(id: UInt16 = 0, isResponse: Bool = false) {
      self.id = id
      self.isResponse = isResponse
    }
  }

  public enum WireError: Error, Sendable {
    case truncated, badName, badQuestion
  }

  // MARK: - Decode

  /// Decodes the header and question section — all Magic DNS needs to see
  /// of an inbound query before deciding how to answer.
  public static func decodeQuery(_ data: Data) throws -> Message {
    guard data.count >= 12 else { throw WireError.truncated }
    var message = Message(
      id: read16(data, 0),
      isResponse: data[2] & 0x80 != 0)
    message.rcode = data[3] & 0x0F
    message.authoritative = data[2] & 0x04 != 0
    message.recursionDesired = data[2] & 0x01 != 0
    let qdcount = Int(read16(data, 4))
    var offset = 12
    for _ in 0..<qdcount {
      let (name, after) = try decodeName(data, offset)
      offset = after
      guard data.count >= offset + 4 else { throw WireError.badQuestion }
      message.questions.append(
        Question(name: name, type: read16(data, offset), qclass: read16(data, offset + 2)))
      offset += 4
    }
    return message
  }

  /// Reads a possibly-compressed name starting at `offset`. Returns the
  /// name and the offset just past it — compression pointers are followed
  /// but never consume input past the pointer itself.
  private static func decodeName(_ data: Data, _ offset: Int) throws -> (String, Int) {
    var labels: [String] = []
    var cursor = offset
    var consumed = offset
    var jumped = false
    for _ in 0..<128 {
      guard cursor < data.count else { throw WireError.truncated }
      let length = Int(data[cursor])
      if length & 0xC0 == 0xC0 {
        guard cursor + 1 < data.count else { throw WireError.truncated }
        let pointer = ((length & 0x3F) << 8) | Int(data[cursor + 1])
        if !jumped { consumed = cursor + 2 }
        jumped = true
        cursor = pointer
        continue
      }
      if length == 0 {
        if !jumped { consumed = cursor + 1 }
        return (labels.joined(separator: "."), consumed)
      }
      guard length & 0xC0 == 0, cursor + 1 + length <= data.count else {
        throw WireError.badName
      }
      let label = data[(cursor + 1)..<(cursor + 1 + length)]
      guard let text = String(data: label, encoding: .utf8) else { throw WireError.badName }
      labels.append(text)
      cursor += 1 + length
      if !jumped { consumed = cursor }
    }
    throw WireError.badName
  }

  // MARK: - Encode

  public static func encode(_ message: Message) -> Data {
    var data = Data(capacity: 32 + message.answers.count * 16)
    append16(&data, message.id)
    var flags1: UInt8 = message.isResponse ? 0x80 : 0
    if message.authoritative { flags1 |= 0x04 }
    if message.recursionDesired { flags1 |= 0x01 }
    data.append(flags1)
    data.append(message.rcode & 0x0F)
    append16(&data, UInt16(message.questions.count))
    append16(&data, UInt16(message.answers.count))
    append16(&data, UInt16(message.authority.count))
    append16(&data, 0)
    for question in message.questions {
      encodeName(&data, question.name)
      append16(&data, question.type)
      append16(&data, question.qclass)
    }
    for answer in message.answers + message.authority {
      encodeName(&data, answer.name)
      append16(&data, answer.type)
      append16(&data, 1)  // IN
      append32(&data, answer.ttl)
      append16(&data, UInt16(answer.rdata.count))
      data.append(answer.rdata)
    }
    return data
  }

  private static func encodeName(_ data: inout Data, _ name: String) {
    for label in name.split(separator: ".", omittingEmptySubsequences: true) {
      let utf8 = Array(label.utf8.prefix(63))
      data.append(UInt8(utf8.count))
      data.append(contentsOf: utf8)
    }
    data.append(0)
  }

  // MARK: - Helpers

  /// The sixteen-byte AAAA-record rdata for an overlay address.
  public static func aaaaRecord(_ address: MeshAddress) -> Data {
    Data(address.bytes)
  }

  private static func read16(_ data: Data, _ offset: Int) -> UInt16 {
    UInt16(data[offset]) << 8 | UInt16(data[offset + 1])
  }

  private static func append16(_ data: inout Data, _ value: UInt16) {
    data.append(UInt8(value >> 8))
    data.append(UInt8(value & 0xFF))
  }

  private static func append32(_ data: inout Data, _ value: UInt32) {
    data.append(UInt8(value >> 24))
    data.append(UInt8(value >> 16 & 0xFF))
    data.append(UInt8(value >> 8 & 0xFF))
    data.append(UInt8(value & 0xFF))
  }
}
