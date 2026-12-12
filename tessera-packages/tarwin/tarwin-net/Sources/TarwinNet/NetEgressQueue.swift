import TarwinNetIPv6

/// Everything one driver-bound egress publication says besides the bytes
/// the kernel copied into queue storage. The facts are inline scalar
/// memory: pacing and fairness identity, QoS, segmentation and checksum
/// offload evidence, packet-filter metadata and the pinned payload range
/// that follows the copied prefix.
public struct NetEgressFacts: Equatable, Sendable {
  public let connection: UInt64
  public let notBefore: UInt64
  /// Five-tuple flow identity for the fair queue. The mixer never emits
  /// zero; a zero fact is invalid publication shape, not an anonymous flow.
  public let flow: UInt64
  /// QoS background marking. Traffic so marked yields on congested links.
  public let background: Bool
  /// Payload bytes in each hardware-emitted segment when the copied bytes
  /// are a segmentation superframe; zero for an ordinary packet.
  public let tcpSegmentSize: UInt32
  /// Opaque kernel packet metadata produced by a packet-filter mark verdict.
  public let packetMark: UInt64
  /// The pinned source range that follows the copied bytes as payload.
  public let payloadReference: TcpReference?
  /// The TCP checksum field is the folded, not complemented sum of the
  /// pseudo header and TCP header; the referenced payload sum is still owed.
  public let referenceChecksumPartial: Bool
  /// The UDP checksum field is only the pseudo-header seed owed to checksum
  /// hardware.
  public let udpChecksumPartial: Bool

  public init(
    connection: UInt64, notBefore: UInt64, flow: UInt64, background: Bool,
    tcpSegmentSize: UInt32 = 0, packetMark: UInt64 = 0,
    payloadReference: TcpReference? = nil, referenceChecksumPartial: Bool = false,
    udpChecksumPartial: Bool = false
  ) {
    self.connection = connection
    self.notBefore = notBefore
    self.flow = flow
    self.background = background
    self.tcpSegmentSize = tcpSegmentSize
    self.packetMark = packetMark
    self.payloadReference = payloadReference
    self.referenceChecksumPartial = referenceChecksumPartial
    self.udpChecksumPartial = udpChecksumPartial
  }
}

/// The oldest driver-bound frame held in fixed queue storage. Its bytes are
/// in one piece, or two when the frame crosses the end of the byte ring.
/// The views stand until that frame is removed; removal is explicit so a
/// synchronous driver publication can finish reading first.
public struct NetEgressFrame {
  public let facts: NetEgressFacts
  public let first: PacketBytes
  public let second: PacketBytes

  public var length: Int { first.count + second.count }
  /// Bytes this packet occupies on the wire before any segmentation.
  public var frameBytes: Int { length + (facts.payloadReference?.count ?? 0) }

  /// Copy the whole copied prefix into `writer`. False, writing nothing,
  /// when the destination is smaller than the prefix.
  public func write(to writer: inout PacketWriter) -> Bool {
    guard length <= writer.remaining else { return false }
    return writer.append(first) && writer.append(second)
  }
}

/// Fixed first-in-first-out storage of driver-bound egress frames
/// (decision NET-173, fixed byte ownership completed as NET-178). Each
/// queued publication occupies one metadata slot plus its copied prefix in
/// the byte ring. A referenced payload remains caller-pinned memory named
/// by the facts; what cannot grow here is either queue metadata or the
/// kernel-owned packet prefix. Full packet or byte memory is honest
/// transmit backpressure.
///
/// Copies of this value name the same storage. Every operation is
/// serialized by the worker that owns the queue.
public struct NetEgressQueue {
  private let objects: UnsafeMutableRawBufferPointer
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let ring: MessageRing

  private static let header = 4
  private static let mark: UInt64 = 0x4e65_7445_6772_5175

  private static var objectStride: Int {
    let stride = MemoryLayout<NetEgressFacts>.stride
    let alignment = MemoryLayout<NetEgressFacts>.alignment
    return (stride + alignment - 1) / alignment * alignment
  }

  /// Bytes of metadata object storage for `capacity` simultaneous frames.
  public static func objectBytes(capacity: Int) -> Int? {
    guard capacity > 0, capacity <= MessageRing.packetLimit,
      capacity <= Int.max / objectStride
    else { return nil }
    return capacity * objectStride
  }

  /// Words of queue and byte-ring storage for `capacity` frames.
  public static func storageWords(capacity: Int) -> Int? {
    guard capacity > 0, capacity <= MessageRing.packetLimit,
      let ringWords = MessageRing.storageWords(packets: capacity)
    else { return nil }
    return header + ringWords
  }

  private static func ringStorage(
    _ words: UnsafeMutableBufferPointer<UInt64>, capacity: Int
  ) -> UnsafeMutableBufferPointer<UInt64>? {
    guard let count = MessageRing.storageWords(packets: capacity),
      let base = words.baseAddress, words.count >= header + count
    else { return nil }
    return UnsafeMutableBufferPointer(start: base.advanced(by: header), count: count)
  }

  /// Format owner storage as an empty queue of `capacity` frames whose
  /// copied prefixes share `bytes`. Nil when any part of the geometry is
  /// impossible or misaligned.
  public init?(
    formatting objects: UnsafeMutableRawBufferPointer,
    words: UnsafeMutableBufferPointer<UInt64>,
    bytes: UnsafeMutableRawBufferPointer,
    capacity: Int
  ) {
    guard let objectBytes = Self.objectBytes(capacity: capacity),
      let wordCount = Self.storageWords(capacity: capacity),
      objects.count >= objectBytes, words.count >= wordCount,
      bytes.count > 0,
      let objectBase = objects.baseAddress,
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<NetEgressFacts>.alignment) == 0,
      let ringWords = Self.ringStorage(words, capacity: capacity),
      let ring = MessageRing(formatting: ringWords, bytes: bytes, packets: capacity)
    else { return nil }
    self.objects = objects
    self.words = words
    self.ring = ring
    words[0] = UInt64(capacity)
    words[1] = 0
    words[2] = Self.mark
    words[3] = 0
  }

  /// Attach storage already formatted as a queue. Nil when the header,
  /// object storage or byte-ring state does not describe one geometry.
  public init?(
    attaching objects: UnsafeMutableRawBufferPointer,
    words: UnsafeMutableBufferPointer<UInt64>,
    bytes: UnsafeMutableRawBufferPointer
  ) {
    guard words.count >= Self.header, words[2] == Self.mark,
      words[0] >= 1, words[0] <= UInt64(MessageRing.packetLimit),
      words[1] < words[0]
    else { return nil }
    let capacity = Int(words[0])
    guard let objectBytes = Self.objectBytes(capacity: capacity),
      let wordCount = Self.storageWords(capacity: capacity),
      objects.count >= objectBytes, words.count >= wordCount,
      let objectBase = objects.baseAddress,
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<NetEgressFacts>.alignment) == 0,
      let ringWords = Self.ringStorage(words, capacity: capacity),
      let ring = MessageRing(attaching: ringWords, bytes: bytes),
      ring.packets == capacity, ring.count <= capacity
    else { return nil }
    self.objects = objects
    self.words = words
    self.ring = ring
  }

  public var capacity: Int { Int(words[0]) }
  private var head: Int { Int(words[1]) }
  public var count: Int { ring.count }
  public var isEmpty: Bool { count == 0 }
  /// Copied prefix bytes currently held.
  public var bytesQueued: Int { ring.bytesQueued }
  /// Total copied-prefix byte memory.
  public var byteCapacity: Int { ring.byteCapacity }

  private func object(_ slot: Int) -> UnsafeMutablePointer<NetEgressFacts> {
    precondition(slot >= 0 && slot < capacity)
    return objects.baseAddress.unsafelyUnwrapped.advanced(by: slot * Self.objectStride)
      .assumingMemoryBound(to: NetEgressFacts.self)
  }

  private static func factsValid(_ facts: NetEgressFacts, prefixBytes: Int) -> Bool {
    guard facts.flow != 0 else { return false }
    if let reference = facts.payloadReference {
      guard reference.source != 0, reference.offset >= 0, reference.count > 0,
        reference.offset <= Int.max - reference.count,
        reference.count <= Int.max - prefixBytes
      else { return false }
    } else if facts.referenceChecksumPartial {
      return false
    }
    return true
  }

  /// Copy `bytes` into the ring and hold `facts` beside them as the newest
  /// publication. False, changing nothing, when the shape is invalid, every
  /// packet slot is occupied or the copied prefix does not fit the byte
  /// memory left. On false the caller retains every pin exactly as on
  /// publication refusal.
  @discardableResult
  public func enqueue(_ bytes: PacketBytes, facts: NetEgressFacts) -> Bool {
    guard bytes.count > 0, Self.factsValid(facts, prefixBytes: bytes.count),
      count < capacity, bytes.count <= byteCapacity - bytesQueued
    else { return false }
    let slot = (head + count) % capacity
    let zero = NetAddress(v4: 0)
    // The exact precheck above is the whole refusal domain of the byte ring:
    // one packet slot and the bytes left are independent fixed resources.
    guard ring.append(bytes, origin: MessageOrigin(source: zero, sourcePort: 0, receivedAt: 0))
    else { preconditionFailure() }
    object(slot).initialize(to: facts)
    return true
  }

  private func slot(_ offset: Int) -> Int {
    precondition(offset >= 0 && offset < count)
    return (head + offset) % capacity
  }

  private func frame(at offset: Int) -> NetEgressFrame {
    let held = ring.message(at: offset)
    return NetEgressFrame(
      facts: object(slot(offset)).pointee, first: held.first, second: held.second)
  }

  /// The oldest publication, or nil when the queue is empty. Its byte views
  /// borrow queue storage until `removeFirst` or `removeAll` mutates it.
  public func first() -> NetEgressFrame? {
    count == 0 ? nil : frame(at: 0)
  }

  /// The publication `offset` places after the oldest. Its views have the
  /// same lifetime rule as `first`.
  public func frame(atOffset offset: Int) -> NetEgressFrame? {
    guard offset >= 0, offset < count else { return nil }
    return frame(at: offset)
  }

  /// Retire the oldest publication after its synchronous consumer has
  /// finished with the borrowed byte views.
  public func removeFirst() {
    precondition(count > 0)
    _ = object(slot(0)).move()
    ring.removeFirst()
    words[1] = count == 0 ? 0 : UInt64((head + 1) % capacity)
  }

  /// Move every publication out, leaving the storage empty before its
  /// memory is released.
  public func removeAll() {
    let held = count
    var offset = 0
    while offset < held {
      _ = object(slot(offset)).move()
      offset += 1
    }
    ring.removeAll()
    words[1] = 0
  }

  /// Move every publication into `other`, which must be empty and have at
  /// least this queue's packet and queued-byte capacity. False, changing
  /// nothing, otherwise. Order and every metadata word are preserved.
  public func move(into other: NetEgressQueue) -> Bool {
    guard other.count == 0, other.capacity >= count,
      other.byteCapacity >= bytesQueued,
      other.objects.baseAddress != objects.baseAddress,
      other.words.baseAddress != words.baseAddress
    else { return false }
    let held = count
    guard ring.move(into: other.ring) else { return false }
    var offset = 0
    while offset < held {
      let facts = object((head + offset) % capacity).move()
      other.object(offset).initialize(to: facts)
      offset += 1
    }
    words[1] = 0
    other.words[1] = 0
    return true
  }
}
