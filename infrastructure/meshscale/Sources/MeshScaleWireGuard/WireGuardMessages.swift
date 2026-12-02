import Foundation

/// WireGuard wire-format messages. Layout follows the whitepaper exactly —
/// little-endian u32 type, little-endian u32 indices, u64 LE counters.
enum WireGuardMessage {
  static let initiationLength = 148
  /// 4 + 4 + 4 + 32 (ephemeral) + 16 (empty) + 16 (mac1) + 16 (mac2).
  static let responseLength = 92
  static let cookieReplyLength = 64
  static let transportHeaderLength = 16
  /// The byte offset `mac1` covers in handshake messages.
  static let mac1Coverage = 116

  enum Kind: UInt32 {
    case initiation = 1, response = 2, cookieReply = 3, transport = 4
  }
}

/// `type || sender || ephemeral || static_enc || timestamp_enc || mac1 || mac2`
struct HandshakeInitiation: Equatable {
  var sender: UInt32
  var ephemeral: Data      // 32
  var encryptedStatic: Data   // 48
  var encryptedTimestamp: Data   // 28
  var mac1: Data           // 16
  var mac2: Data           // 16

  func serialize() -> Data {
    var data = Data(capacity: WireGuardMessage.initiationLength)
    data.appendLE32(WireGuardMessage.Kind.initiation.rawValue)
    data.appendLE32(sender)
    data.append(ephemeral)
    data.append(encryptedStatic)
    data.append(encryptedTimestamp)
    data.append(mac1)
    data.append(mac2)
    return data
  }

  init(sender: UInt32, ephemeral: Data, encryptedStatic: Data, encryptedTimestamp: Data, mac1: Data, mac2: Data) {
    self.sender = sender
    self.ephemeral = ephemeral
    self.encryptedStatic = encryptedStatic
    self.encryptedTimestamp = encryptedTimestamp
    self.mac1 = mac1
    self.mac2 = mac2
  }

  init?(parsing data: Data) {
    guard data.count == WireGuardMessage.initiationLength,
      data.loadLE32(0) == WireGuardMessage.Kind.initiation.rawValue
    else { return nil }
    sender = data.loadLE32(4)
    ephemeral = Data(data[8..<40])
    encryptedStatic = Data(data[40..<88])
    encryptedTimestamp = Data(data[88..<116])
    mac1 = Data(data[116..<132])
    mac2 = Data(data[132..<148])
  }
}

/// `type || sender || receiver || ephemeral || empty_enc || mac1 || mac2`
struct HandshakeResponse: Equatable {
  var sender: UInt32
  var receiver: UInt32
  var ephemeral: Data      // 32
  var encryptedEmpty: Data    // 16
  var mac1: Data
  var mac2: Data

  init(sender: UInt32, receiver: UInt32, ephemeral: Data, encryptedEmpty: Data, mac1: Data, mac2: Data) {
    self.sender = sender
    self.receiver = receiver
    self.ephemeral = ephemeral
    self.encryptedEmpty = encryptedEmpty
    self.mac1 = mac1
    self.mac2 = mac2
  }

  func serialize() -> Data {
    var data = Data(capacity: WireGuardMessage.responseLength)
    data.appendLE32(WireGuardMessage.Kind.response.rawValue)
    data.appendLE32(sender)
    data.appendLE32(receiver)
    data.append(ephemeral)
    data.append(encryptedEmpty)
    data.append(mac1)
    data.append(mac2)
    return data
  }

  init?(parsing data: Data) {
    guard data.count == WireGuardMessage.responseLength,
      data.loadLE32(0) == WireGuardMessage.Kind.response.rawValue
    else { return nil }
    sender = data.loadLE32(4)
    receiver = data.loadLE32(8)
    ephemeral = Data(data[12..<44])
    encryptedEmpty = Data(data[44..<60])
    mac1 = Data(data[60..<76])
    mac2 = Data(data[76..<92])
  }
}

/// `type || receiver || nonce || cookie_enc` — sent by a responder under
/// load; the initiator answers subsequent messages with `mac2` keyed by it.
struct CookieReply {
  var receiver: UInt32
  var nonce: Data          // 24
  var encryptedCookie: Data   // 32

  init(receiver: UInt32, nonce: Data, encryptedCookie: Data) {
    self.receiver = receiver
    self.nonce = nonce
    self.encryptedCookie = encryptedCookie
  }

  init?(parsing data: Data) {
    guard data.count == WireGuardMessage.cookieReplyLength,
      data.loadLE32(0) == WireGuardMessage.Kind.cookieReply.rawValue
    else { return nil }
    receiver = data.loadLE32(4)
    nonce = Data(data[8..<32])
    encryptedCookie = Data(data[32..<64])
  }

  func serialize() -> Data {
    var data = Data(capacity: WireGuardMessage.cookieReplyLength)
    data.appendLE32(WireGuardMessage.Kind.cookieReply.rawValue)
    data.appendLE32(receiver)
    data.append(nonce)
    data.append(encryptedCookie)
    return data
  }
}

/// `type || receiver || counter || ciphertext` — transport data.
struct TransportDatagram {
  var receiver: UInt32
  var counter: UInt64
  var ciphertext: Data

  init(receiver: UInt32, counter: UInt64, ciphertext: Data) {
    self.receiver = receiver
    self.counter = counter
    self.ciphertext = ciphertext
  }

  init?(parsing data: Data) {
    guard data.count >= WireGuardMessage.transportHeaderLength,
      data.loadLE32(0) == WireGuardMessage.Kind.transport.rawValue
    else { return nil }
    receiver = data.loadLE32(4)
    counter = data.loadLE64(8)
    self.ciphertext = Data(data[16...])
  }

  func serialize() -> Data {
    var data = Data(capacity: WireGuardMessage.transportHeaderLength + ciphertext.count)
    data.appendLE32(WireGuardMessage.Kind.transport.rawValue)
    data.appendLE32(receiver)
    data.appendLE64(counter)
    data.append(ciphertext)
    return data
  }
}

/// The Tai64N timestamp WireGuard encrypts into handshake initiations.
enum Tai64N {
  private static let taiOffset: UInt64 = 0x4000_0000_0000_000A

  /// The current instant as 12 bytes: big-endian `seconds || nanoseconds`.
  static func now() -> Data {
    var spec = timespec()
    clock_gettime(CLOCK_REALTIME, &spec)
    var data = Data(capacity: 12)
    var seconds = (UInt64(spec.tv_sec) + taiOffset).bigEndian
    var nanos = UInt32(spec.tv_nsec).bigEndian
    data.append(Data(bytes: &seconds, count: 8))
    data.append(Data(bytes: &nanos, count: 4))
    return data
  }
}

extension Data {
  mutating func appendLE32(_ value: UInt32) {
    var le = value.littleEndian
    append(Data(bytes: &le, count: 4))
  }

  mutating func appendLE64(_ value: UInt64) {
    var le = value.littleEndian
    append(Data(bytes: &le, count: 8))
  }

  func loadLE32(_ offset: Int) -> UInt32 {
    UInt32(self[offset])
      | UInt32(self[offset + 1]) << 8
      | UInt32(self[offset + 2]) << 16
      | UInt32(self[offset + 3]) << 24
  }

  func loadLE64(_ offset: Int) -> UInt64 {
    UInt64(loadLE32(offset)) | UInt64(loadLE32(offset + 4)) << 32
  }
}
