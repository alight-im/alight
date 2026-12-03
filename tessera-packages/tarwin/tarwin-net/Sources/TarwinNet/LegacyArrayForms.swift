/// Array forms of the kernel-profile operations (decision NET-036), for the
/// parts of this package that still hold packets and addresses in Swift
/// arrays, and for hosted tests. Each one only views the array's bytes and
/// calls the allocation-free form; none has behavior of its own. This file
/// is not part of the kernel-profile set (`check-kernel-profile.sh`) and
/// goes away when its last caller is converted.

extension Array where Element == UInt8 {
  /// Run `body` over a checked view of the array's bytes.
  func withPacketBytes<R>(_ body: (PacketBytes) -> R) -> R {
    withUnsafeBytes { body(PacketBytes($0)) }
  }
}

func word(_ bytes: [UInt8], _ at: Int) -> UInt32 {
  return (UInt32(bytes[at]) << 8) | UInt32(bytes[at + 1])
}

func sumBytes(_ bytes: [UInt8], _ start: Int, _ length: Int, _ initial: UInt32) -> UInt32 {
  precondition(start >= 0 && length >= 0 && start + length <= bytes.count)
  return bytes.withPacketBytes { sumBytes($0, start, length, initial) }
}

extension NetAddress {
  /// The address a 4- or 16-byte array spells; nil for any other length.
  public init?(_ bytes: [UInt8]) {
    guard let address = bytes.withPacketBytes({ NetAddress($0) }) else { return nil }
    self = address
  }

  public var bytes: [UInt8] { (0..<count).map { self[$0] } }
}

extension Sha256Digest {
  public var bytes: [UInt8] { (0..<32).map { self[$0] } }
}

public func sha256(_ input: [UInt8]) -> [UInt8] {
  input.withPacketBytes { sha256($0) }.bytes
}

public func hmacSha256(key: [UInt8], message: [UInt8]) -> [UInt8] {
  key.withPacketBytes { key in message.withPacketBytes { hmacSha256(key: key, message: $0) } }.bytes
}

func parseIpv4Packet(_ packet: [UInt8]) -> Ipv4Packet { packet.withPacketBytes { parseIpv4Packet($0) } }

func parseIpv6Chain(_ packet: [UInt8]) -> Ipv6Chain { packet.withPacketBytes { parseIpv6Chain($0) } }

public func decodeUdp(_ bytes: [UInt8], checksumValidated: Bool = false) -> UdpDecode {
  bytes.withPacketBytes { decodeUdp($0, checksumValidated: checksumValidated) }
}

extension RssKey {
  public init?(_ bytes: [UInt8]) {
    guard let key = bytes.withPacketBytes({ RssKey($0) }) else { return nil }
    self = key
  }

  public var bytes: [UInt8] { (0..<40).map { self[$0] } }

  /// Nil when an address is malformed or the families differ.
  public func hash(
    source: [UInt8], destination: [UInt8], sourcePort: UInt16, destinationPort: UInt16
  ) -> UInt32? {
    guard let source = NetAddress(source), let destination = NetAddress(destination) else {
      return nil
    }
    return hash(
      source: source, destination: destination, sourcePort: sourcePort,
      destinationPort: destinationPort)
  }

  public func queue(
    of count: Int, source: [UInt8], destination: [UInt8], sourcePort: UInt16,
    destinationPort: UInt16
  ) -> Int? {
    guard let source = NetAddress(source), let destination = NetAddress(destination) else {
      return nil
    }
    return queue(
      of: count, source: source, destination: destination, sourcePort: sourcePort,
      destinationPort: destinationPort)
  }
}

public func nextFlow(_ heads: [FlowHead], _ now: UInt64, _ congested: Bool) -> Int {
  heads.withUnsafeBufferPointer { nextFlow($0, now, congested) }
}

/// A malformed address contributes its bytes as they are: the key degrades
/// fairness between flows, never correctness.
public func flowKey(
  family: IpFamily, source: [UInt8], destination: [UInt8], sourcePort: UInt16,
  destinationPort: UInt16, transportProtocol: UInt8
) -> UInt64 {
  var key = FlowKeyMixer(family: family)
  for b in source { key.absorb(b) }
  for b in destination { key.absorb(b) }
  return key.finish(
    sourcePort: sourcePort, destinationPort: destinationPort, transportProtocol: transportProtocol)
}

public func ipEcn(_ packet: [UInt8]) -> IpEcn? { packet.withPacketBytes { ipEcn($0) } }

func accEcnOptionBytes(order: UInt8, e0b: UInt32, ceb: UInt32, e1b: UInt32) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: accEcnOptionLength)
  bytes.withUnsafeMutableBytes {
    var writer = PacketWriter($0)
    _ = writeAccEcnOption(order: order, e0b: e0b, ceb: ceb, e1b: e1b, to: &writer)
  }
  return bytes
}

func decodeAccEcnOption(kind: UInt8, body: ArraySlice<UInt8>) -> AccEcnOption? {
  body.withUnsafeBytes { decodeAccEcnOption(kind: kind, body: PacketBytes($0)) }
}

extension AccEcnByteReceiver {
  func option(force: Bool) -> [UInt8]? {
    var bytes = [UInt8](repeating: 0, count: accEcnOptionLength)
    let written = bytes.withUnsafeMutableBytes {
      var writer = PacketWriter($0)
      return writeOption(force: force, to: &writer)
    }
    return written ? bytes : nil
  }
}

/// A deadline registry that owns and grows its storage, for the pump while
/// it still allocates. Every operation is `TimerHeap`'s.
public struct TimerQueue: Sendable {
  private var words: [UInt64]

  public init() {
    words = [UInt64](repeating: 0, count: TimerHeap.storageWords(capacity: 16)!)
    words.withUnsafeMutableBufferPointer { _ = TimerHeap(formatting: $0, capacity: 16)! }
  }

  private mutating func withHeap<R>(_ body: (TimerHeap) -> R) -> R {
    words.withUnsafeMutableBufferPointer { body(TimerHeap(attaching: $0)!) }
  }

  public var count: Int { Int(words[0]) }

  public mutating func arm(_ id: UInt64, at deadline: UInt64) {
    if withHeap({ $0.arm(id, at: deadline) }) { return }
    let capacity = Int(words[2]) * 2
    var larger = [UInt64](repeating: 0, count: TimerHeap.storageWords(capacity: capacity)!)
    larger.withUnsafeMutableBufferPointer { storage in
      let heap = TimerHeap(formatting: storage, capacity: capacity)!
      let moved = withHeap { $0.move(into: heap) }
      let armed = heap.arm(id, at: deadline)
      precondition(moved && armed, "a doubled registry holds every arming plus one")
    }
    words = larger
  }

  public mutating func disarm(_ id: UInt64) { withHeap { $0.disarm(id) } }

  public mutating func nextDeadline() -> UInt64? { withHeap { $0.nextDeadline() } }

  /// Every id due at `now`, in deadline order, disarmed as returned.
  public mutating func expire(now: UInt64) -> [UInt64] {
    withHeap { heap in
      var out: [UInt64] = []
      while let id = heap.popDue(now: now) { out.append(id) }
      return out
    }
  }
}
