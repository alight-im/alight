import FuzzCore

// The packets of the NAT harness, written and read by the harness itself
// (RFC 791, 792, 768, 9293, 826, 2131): nothing here asks tvmm what a frame
// means.

/// Sequence numbers compare around the circle (RFC 9293 section 3.4).
@inline(__always) func natDistance(_ a: UInt32, from b: UInt32) -> Int {
  Int(Int32(truncatingIfNeeded: a &- b))
}

func natBig16(_ bytes: [UInt8], _ at: Int) -> UInt16 {
  UInt16(bytes[at]) << 8 | UInt16(bytes[at + 1])
}
func natBig32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
  UInt32(natBig16(bytes, at)) << 16 | UInt32(natBig16(bytes, at + 2))
}
extension Array where Element == UInt8 {
  mutating func big16(_ value: UInt16) {
    append(UInt8(value >> 8))
    append(UInt8(truncatingIfNeeded: value))
  }
  mutating func big32(_ value: UInt32) {
    big16(UInt16(value >> 16))
    big16(UInt16(truncatingIfNeeded: value))
  }
}

/// The internet checksum of `bytes` after `initial` (RFC 1071): zero when
/// the bytes carry their own correct checksum.
func natChecksum(_ bytes: ArraySlice<UInt8>, _ initial: UInt64 = 0) -> UInt16 {
  var sum = initial
  var index = bytes.startIndex
  while index + 1 < bytes.endIndex {
    sum += UInt64(bytes[index]) << 8 | UInt64(bytes[index + 1])
    index += 2
  }
  if index < bytes.endIndex { sum += UInt64(bytes[index]) << 8 }
  while sum > 0xffff { sum = (sum & 0xffff) + (sum >> 16) }
  return ~UInt16(sum)
}

func natPseudo(_ proto: UInt8, _ source: UInt32, _ destination: UInt32, _ length: Int) -> UInt64 {
  UInt64(source >> 16) + UInt64(source & 0xffff) + UInt64(destination >> 16)
    + UInt64(destination & 0xffff) + UInt64(proto) + UInt64(length)
}

/// One connection as the guest names it.
struct NatKey: Hashable {
  var guestPort: UInt16
  var remote: UInt32
  var remotePort: UInt16
  /// What tells one connection's bytes from another's.
  var salt: Int { Int(guestPort) &* 7 &+ Int(remotePort) &* 13 &+ Int(remote & 0xffff) }
}

/// The byte the guest sends at `offset` of a connection, and the byte the
/// host sends at `offset` of a socket: a stream is judged by position alone.
func natGuestByte(_ salt: Int, _ offset: Int) -> UInt8 {
  UInt8(truncatingIfNeeded: offset &* 167 &+ salt) ^ UInt8(truncatingIfNeeded: offset >> 8)
}
func natHostByte(_ socket: UInt64, _ offset: Int) -> UInt8 {
  UInt8(truncatingIfNeeded: offset &* 131 &+ Int(socket) &* 17 &+ 7)
    ^ UInt8(truncatingIfNeeded: offset >> 7)
}

struct NatSegment {
  var sourcePort: UInt16
  var destinationPort: UInt16
  var sequence: UInt32
  var acknowledgment: UInt32
  var flags: UInt8
  var window: UInt16
  var options: ArraySlice<UInt8>
  var payload: ArraySlice<UInt8>
  /// RFC 9293 section 3.1: a header of at least five words inside the
  /// message.
  init?(_ message: ArraySlice<UInt8>) {
    guard message.count >= 20 else { return nil }
    let base = message.startIndex
    let header = Int(message[base + 12] >> 4) * 4
    guard header >= 20, header <= message.count else { return nil }
    let bytes = Array(message[base..<(base + 20)])
    sourcePort = natBig16(bytes, 0)
    destinationPort = natBig16(bytes, 2)
    sequence = natBig32(bytes, 4)
    acknowledgment = natBig32(bytes, 8)
    flags = bytes[13]
    window = natBig16(bytes, 14)
    options = message[(base + 20)..<(base + header)]
    payload = message[(base + header)...]
  }

  var fin: Bool { flags & 1 != 0 }
  var syn: Bool { flags & 2 != 0 }
  var rst: Bool { flags & 4 != 0 }
  var ack: Bool { flags & 16 != 0 }
  /// Sequence numbers the segment takes.
  var length: Int { payload.count + (syn ? 1 : 0) + (fin ? 1 : 0) }

  /// The largest segment and window scale options, when well formed.
  var negotiation: (segment: UInt16?, scale: UInt8?) {
    var segment: UInt16?
    var scale: UInt8?
    var at = options.startIndex
    while at < options.endIndex, options[at] != 0 {
      if options[at] == 1 {
        at += 1
        continue
      }
      guard at + 1 < options.endIndex, options[at + 1] >= 2,
        at + Int(options[at + 1]) <= options.endIndex
      else { break }
      if options[at] == 2, options[at + 1] == 4 {
        segment = UInt16(options[at + 2]) << 8 | UInt16(options[at + 3])
      } else if options[at] == 3, options[at + 1] == 3 {
        scale = options[at + 2]
      }
      at += Int(options[at + 1])
    }
    return (segment, scale)
  }
}

/// An IPv4 packet that is whole: not a fragment, and as long as it says.
struct NatPacket {
  var source: UInt32
  var destination: UInt32
  var proto: UInt8
  var identification: UInt16
  var fragment: UInt16
  var message: ArraySlice<UInt8>

  /// RFC 791: version 4, a header of at least five words inside the stated
  /// length, and the stated length inside the frame. A segmented frame is
  /// as long as its frame (Virtio 1.3 section 5.1.6.2).
  init?(frame: [UInt8], segmented: Bool = false) {
    guard frame.count >= 34, natBig16(frame, 12) == 0x0800, frame[14] >> 4 == 4 else { return nil }
    let header = Int(frame[14] & 15) * 4
    let total = segmented ? frame.count - 14 : Int(natBig16(frame, 16))
    guard header >= 20, total >= header, 14 + total <= frame.count else { return nil }
    source = natBig32(frame, 26)
    destination = natBig32(frame, 30)
    proto = frame[23]
    identification = natBig16(frame, 18)
    fragment = natBig16(frame, 20)
    message = frame[(14 + header)..<(14 + total)]
  }

  var whole: Bool { fragment & 0x3fff == 0 }

  var segment: NatSegment? { proto == 6 ? NatSegment(message) : nil }

  /// RFC 768: a length of at least the header, inside the packet.
  var datagram: (sourcePort: UInt16, destinationPort: UInt16, payload: ArraySlice<UInt8>)? {
    guard proto == 17, message.count >= 8 else { return nil }
    let bytes = Array(message.prefix(8))
    let length = Int(natBig16(bytes, 4))
    guard length >= 8, length <= message.count else { return nil }
    return (
      natBig16(bytes, 0), natBig16(bytes, 2),
      message[(message.startIndex + 8)..<(message.startIndex + length)]
    )
  }

  /// An echo request (RFC 792): its identifier.
  var echoRequest: UInt16? {
    guard proto == 1, message.count >= 8, message[message.startIndex] == 8,
      message[message.startIndex + 1] == 0
    else { return nil }
    return UInt16(message[message.startIndex + 4]) << 8 | UInt16(message[message.startIndex + 5])
  }
}

/// What a DHCP message asks (RFC 2131, options of RFC 2132).
struct NatLeaseRequest {
  var transaction: UInt32
  var hardware: [UInt8]
  /// Message type; nil when the message leaves doubt about what it asks.
  var kind: UInt8?
  var wanted: UInt32
  var server: UInt32?

  init?(_ payload: ArraySlice<UInt8>) {
    let bytes = Array(payload)
    guard bytes.count >= 240, bytes[0] == 1 else { return nil }
    transaction = natBig32(bytes, 4)
    hardware = Array(bytes[28..<44])
    let client = natBig32(bytes, 12)
    wanted = client
    var clear = bytes[1] == 1 && bytes[2] == 6 && natBig32(bytes, 236) == 0x6382_5363
    var seen: Set<UInt8> = []
    var at = 240
    var requested: UInt32?
    var type: UInt8?
    var ended = false
    while at < bytes.count {
      let code = bytes[at]
      if code == 255 {
        ended = true
        break
      }
      if code == 0 {
        at += 1
        continue
      }
      guard at + 1 < bytes.count, at + 2 + Int(bytes[at + 1]) <= bytes.count else {
        clear = false
        break
      }
      let length = Int(bytes[at + 1])
      if [50, 53, 54, 52].contains(code) {
        // Said twice, said with another length, or overloaded into the
        // header: the text allows more than one reading.
        if !seen.insert(code).inserted || code == 52 { clear = false }
        switch (code, length) {
        case (53, 1): type = bytes[at + 2]
        case (50, 4): requested = natBig32(bytes, at + 2)
        case (54, 4): server = natBig32(bytes, at + 2)
        default: clear = false
        }
      }
      at += 2 + length
    }
    if !ended || type == nil { clear = false }
    kind = clear ? type : nil
    wanted = requested ?? client
  }
}

// MARK: What the guest sends

enum NatFrame {
  static func ethernet(_ type: UInt16, from: [UInt8], to: [UInt8]) -> [UInt8] {
    var frame = to + from
    frame.big16(type)
    return frame
  }

  /// An IPv4 frame. `length` overrides the stated total length.
  static func internet(
    from mac: [UInt8], to: [UInt8], proto: UInt8, source: UInt32, destination: UInt32,
    message: [UInt8], fragment: UInt16 = 0, length: Int? = nil
  ) -> [UInt8] {
    var frame = ethernet(0x0800, from: mac, to: to)
    frame += [0x45, 0]
    frame.big16(UInt16(truncatingIfNeeded: min(length ?? 20 + message.count, 0xffff)))
    frame += [0x12, 0x34]
    frame.big16(fragment)
    frame += [64, proto, 0, 0]
    frame.big32(source)
    frame.big32(destination)
    let sum = natChecksum(frame[14..<34])
    frame[24] = UInt8(sum >> 8)
    frame[25] = UInt8(truncatingIfNeeded: sum)
    frame += message
    return frame
  }

  static func segment(
    source: UInt32, destination: UInt32, sourcePort: UInt16, destinationPort: UInt16,
    sequence: UInt32, acknowledgment: UInt32, flags: UInt8, window: UInt16, options: [UInt8],
    payload: [UInt8]
  ) -> [UInt8] {
    var message: [UInt8] = []
    message.reserveCapacity(20 + options.count + payload.count)
    message.big16(sourcePort)
    message.big16(destinationPort)
    message.big32(sequence)
    message.big32(acknowledgment)
    message.append(UInt8((20 + options.count) / 4) << 4)
    message.append(flags)
    message.big16(window)
    message += [0, 0, 0, 0]
    message += options
    message += payload
    let sum = natChecksum(message[...], natPseudo(6, source, destination, message.count))
    message[16] = UInt8(sum >> 8)
    message[17] = UInt8(truncatingIfNeeded: sum)
    return message
  }

  /// A UDP message whose length field is `stated` when given.
  static func datagram(
    source: UInt32, destination: UInt32, sourcePort: UInt16, destinationPort: UInt16,
    payload: [UInt8], stated: Int? = nil
  ) -> [UInt8] {
    var message: [UInt8] = []
    message.big16(sourcePort)
    message.big16(destinationPort)
    message.big16(UInt16(truncatingIfNeeded: stated ?? 8 + payload.count))
    message += [0, 0]
    message += payload
    let sum = natChecksum(message[...], natPseudo(17, source, destination, message.count))
    message[6] = UInt8(sum >> 8)
    message[7] = UInt8(truncatingIfNeeded: sum)
    return message
  }

  static func echo(type: UInt8, code: UInt8, identifier: UInt16, payload: [UInt8]) -> [UInt8] {
    var message: [UInt8] = [type, code, 0, 0]
    message.big16(identifier)
    message.big16(1)
    message += payload
    let sum = natChecksum(message[...])
    message[2] = UInt8(sum >> 8)
    message[3] = UInt8(truncatingIfNeeded: sum)
    return message
  }

  static func resolution(
    from mac: [UInt8], operation: UInt16, sender: UInt32, target: UInt32
  ) -> [UInt8] {
    var frame = ethernet(0x0806, from: mac, to: [UInt8](repeating: 0xff, count: 6))
    frame += [0, 1, 8, 0, 6, 4]
    frame.big16(operation)
    frame += mac
    frame.big32(sender)
    frame += [0, 0, 0, 0, 0, 0]
    frame.big32(target)
    return frame
  }

  /// A DHCP message of `kind`; `options` follow the message type.
  static func lease(
    mac: [UInt8], transaction: UInt32, client: UInt32, kind: UInt8?, options: [UInt8],
    terminated: Bool = true
  ) -> [UInt8] {
    var message: [UInt8] = [1, 1, 6, 0]
    message.big32(transaction)
    message += [0, 0, 0x80, 0]
    message.big32(client)
    message += [UInt8](repeating: 0, count: 12)
    message += mac + [UInt8](repeating: 0, count: 10)
    message += [UInt8](repeating: 0, count: 192)
    message.big32(0x6382_5363)
    if let kind { message += [53, 1, kind] }
    message += options
    if terminated { message.append(255) }
    return message
  }
}
