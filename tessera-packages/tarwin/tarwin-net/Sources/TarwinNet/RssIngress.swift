import TarwinNetIPv6
/// One staged frame: where it arrived, the lane it was put on and what the
/// driver reported with it. `name` is the staging slot, which the owner
/// uses to find the frame's bytes; it is free again once dequeued.
public struct RssStagedFrame: Equatable, Sendable {
  public let name: Int
  /// Bytes in the staged frame. The byte memory itself belongs to the
  /// staging owner; this count is part of the lane record so taking the
  /// frame never scans or revalidates the packet to learn its extent.
  public let byteCount: Int
  /// Hardware queue that delivered the frame.
  public let arrivalQueue: Int
  /// Logical input lane selected for processing.
  public let steeringQueue: Int
  /// Driver receive-offload report, carried verbatim from the ring
  /// completion. Zero is an ordinary frame.
  public let offloads: UInt32
  public let segmentSize: UInt32
  /// Tunnel endpoint whose decapsulated write supplied the frame, nil for
  /// driver/loopback input.
  public let tunnel: UInt64?
}

public enum RssStaging: Equatable, Sendable {
  /// Staged under this name.
  case staged(Int)
  /// The driver reported a queue outside the registered interface shape.
  case unknownQueue
  /// Every staging slot is taken.
  case full
}

/// RSS-aware input staging (Tarwin §21.4): hardware rings report the queue
/// a frame arrived on, while composition reclassifies TCP/UDP frames by the
/// interface's Toeplitz key before feeding the serialized input chain. The
/// logical lane — not the arrival metadata alone — preserves flow affinity:
/// a missteered packet still joins the same lane as the rest of its flow.
///
/// Lanes drain round-robin. Frames whose transport tuple cannot be proven
/// (non-TCP/UDP traffic, fragments, malformed or checksum-invalid packets)
/// stay on their arrival lane; the input chain remains responsible for
/// reassembly and validation. Power-of-two queue counts use the hash's low
/// bits directly. Other counts require the driver-programmed indirection
/// table those low bits index, exactly as receive-side scaling hardware
/// maps hash slots onto physical queues.
///
/// Allocation-free (decisions NET-036, NET-042). The lanes hold frame
/// records, not bytes: the owner keeps each frame's bytes under the name
/// staging gave it. All state lives in words the owner supplies, sized by
/// `storageWords(capacity:queueCount:indirectionCount:)`; copies of this
/// value name the same storage. Staging and taking a frame cost the same
/// however many frames wait: each lane is a linked FIFO and a bitmap of
/// the lanes that hold frames finds the next one, a word per 64 queues.
///
/// Storage layout, in 64-bit words:
///   0 frames staged, 1 capacity, 2 queue count, 3 indirection entries
///   (0 none), 4 the lane the next take starts at, 5 first free slot
///   (index + 1, 0 none), 6...7 unused, then the indirection table (a
///   queue per word), the bitmap of lanes holding frames, two words per
///   lane (first and last slot, index + 1), and four words per slot: the
///   next slot of its lane or free chain (low 32 bits, index + 1), whether
///   a tunnel is named (bit 32) and the frame byte count (bits 33...63);
///   arrival queue and lane (high half); offloads and segment size (high
///   half); the tunnel.
public struct RssLanes {
  public let key: RssKey?
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 8
  private static let slotWords = 4
  private static let hasTunnel: UInt64 = 1 << 32
  private static let byteCountShift = 33

  /// The most slots, queues and indirection entries one staging area can
  /// be formatted with: each fits half a word.
  public static var bound: Int { 1 << 31 }

  private static func bitmapWords(_ queueCount: Int) -> Int { (queueCount + 63) / 64 }

  /// Words of storage for `capacity` staged frames across `queueCount`
  /// lanes; nil when a count is outside 1...bound or the indirection count
  /// is neither zero nor a power of two within the bound.
  public static func storageWords(capacity: Int, queueCount: Int, indirectionCount: Int = 0)
    -> Int?
  {
    guard capacity >= 1, capacity <= bound, queueCount >= 1, queueCount <= bound,
      indirectionCount >= 0, indirectionCount <= bound,
      indirectionCount & (indirectionCount - 1) == 0
    else { return nil }
    return header + indirectionCount + bitmapWords(queueCount) + 2 * queueCount
      + capacity * slotWords
  }

  /// Format `storage` as empty staging for an interface of `queueCount`
  /// hardware queues. Without an indirection table the queue count must be
  /// a power of two (the masked hash is the queue); with one, its size
  /// must be a power of two and every entry a queue. More than one queue
  /// needs the key. Nil otherwise, or when the storage is shorter than
  /// `storageWords`.
  public init?(
    formatting storage: UnsafeMutableBufferPointer<UInt64>, key: RssKey?, queueCount: Int,
    indirection: UnsafeBufferPointer<Int>? = nil, capacity: Int
  ) {
    let entries = indirection?.count ?? 0
    guard
      let needed = Self.storageWords(
        capacity: capacity, queueCount: queueCount, indirectionCount: entries),
      storage.count >= needed
    else { return nil }
    if let indirection {
      guard entries > 0 else { return nil }
      for queue in indirection { guard queue >= 0, queue < queueCount else { return nil } }
    } else {
      guard queueCount & (queueCount - 1) == 0 else { return nil }
    }
    if queueCount > 1, key == nil { return nil }
    self.key = key
    words = storage
    // Invariant: `needed <= storage.count`, so every word written below is
    // inside the owner's storage.
    for i in 0..<needed { words[i] = 0 }
    words[1] = UInt64(capacity)
    words[2] = UInt64(queueCount)
    words[3] = UInt64(entries)
    if let indirection {
      for i in 0..<entries { words[Self.header + i] = UInt64(indirection[i]) }
    }
    chainFree(from: 0)
  }

  /// Use `storage` staging was formatted in, with the key it was formatted
  /// with. Nil when its header does not describe staging that fits.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>, key: RssKey?) {
    guard storage.count >= Self.header, storage[1] <= UInt64(Self.bound),
      storage[2] <= UInt64(Self.bound), storage[3] <= UInt64(Self.bound),
      let needed = Self.storageWords(
        capacity: Int(storage[1]), queueCount: Int(storage[2]), indirectionCount: Int(storage[3])),
      storage.count >= needed, storage[0] <= storage[1], storage[4] < storage[2],
      storage[5] <= storage[1], storage[2] == 1 || key != nil
    else { return nil }
    self.key = key
    words = storage
  }

  /// Frames staged and not yet taken.
  public var pending: Int { Int(words[0]) }
  public var capacity: Int { Int(words[1]) }
  public var queueCount: Int { Int(words[2]) }
  private var indirectionCount: Int { Int(words[3]) }

  // Invariant for the accessors below: lanes are below `queueCount`, slots
  // below `capacity` and indirection entries below `indirectionCount`;
  // both initializers proved the storage holds that many of each.
  private var bitmap: Int { Self.header + indirectionCount }
  private func lane(_ lane: Int) -> Int { bitmap + Self.bitmapWords(queueCount) + 2 * lane }
  private func slot(_ slot: Int) -> Int {
    bitmap + Self.bitmapWords(queueCount) + 2 * queueCount + slot * Self.slotWords
  }

  /// Chain the slots from `first` to the end as the free list, in order.
  private func chainFree(from first: Int) {
    for index in first..<capacity {
      words[slot(index)] = index + 1 < capacity ? UInt64(index + 2) : 0
    }
    words[5] = first < capacity ? UInt64(first + 1) : 0
  }

  private func transportTuple(_ packet: PacketBytes)
    -> (source: NetAddress, destination: NetAddress, sourcePort: UInt16, destinationPort: UInt16)?
  {
    guard !packet.isEmpty else { return nil }
    let version = packet[0] >> 4
    let family: IpFamily
    let addresses: Int
    if version == 4 {
      guard packet.count >= 20 else { return nil }
      guard packet[9] == 6 || packet[9] == 17 else { return nil }
      if packet[9] == 6 {
        guard let segment = parseTcpSegment(packet) else { return nil }
        return (segment.source, segment.destination, segment.sourcePort, segment.destinationPort)
      }
      family = .v4
      addresses = 12
    } else {
      guard version == 6, packet.count >= 40 else { return nil }
      if packet[6] == 6, let segment = parseTcpSegment(packet) {
        return (segment.source, segment.destination, segment.sourcePort, segment.destinationPort)
      }
      family = .v6
      addresses = 8
    }
    // UDP, behind the extension headers the decoder accepts.
    guard case .accepted(let datagram) = decodeUdp(packet),
      let source = NetAddress(packet, at: addresses, family: family),
      let destination = NetAddress(packet, at: addresses + source.count, family: family)
    else { return nil }
    return (source, destination, datagram.sourcePort, datagram.destinationPort)
  }

  /// The lane a packet must join. TCP/UDP tuples consume the RSS hash;
  /// everything else remains on the hardware arrival lane because there is
  /// no transport tuple the Toeplitz input defined for this mechanism can
  /// classify. Nil when the reported hardware queue is outside the interface.
  public func steeringQueue(for packet: PacketBytes, arrivalQueue: Int) -> Int? {
    guard arrivalQueue >= 0, arrivalQueue < queueCount else { return nil }
    guard let key, let tuple = transportTuple(packet),
      let hash = key.hash(
        source: tuple.source, destination: tuple.destination,
        sourcePort: tuple.sourcePort, destinationPort: tuple.destinationPort)
    else { return arrivalQueue }
    if indirectionCount != 0 {
      return Int(words[Self.header + Int(hash & UInt32(indirectionCount - 1))])
    }
    // Formatting proved the queue count a power of two.
    return Int(hash & UInt32(queueCount - 1))
  }

  /// Stage one frame at the end of its lane and name its slot. A refusal
  /// changes nothing; ownership of the frame remains with the caller
  /// rather than silently entering the wrong lane.
  public func enqueue(
    _ packet: PacketBytes, arrivalQueue: Int, offloads: UInt32 = 0, segmentSize: UInt32 = 0,
    tunnel: UInt64? = nil
  ) -> RssStaging {
    guard let steering = steeringQueue(for: packet, arrivalQueue: arrivalQueue) else {
      return .unknownQueue
    }
    // Bits 33...63 are the byte count. The IP profile this staging feeds is
    // far below that bound; the precondition states the encoding invariant
    // rather than admitting a frame whose extent would be truncated.
    precondition(packet.count < 1 << 31)
    guard words[5] != 0 else { return .full }
    let name = Int(words[5]) - 1
    let s = slot(name)
    words[5] = words[s] & 0xffff_ffff
    words[s] = UInt64(packet.count) << Self.byteCountShift
      | (tunnel == nil ? 0 : Self.hasTunnel)
    words[s + 1] = UInt64(arrivalQueue) | UInt64(steering) << 32
    words[s + 2] = UInt64(offloads) | UInt64(segmentSize) << 32
    words[s + 3] = tunnel ?? 0
    let l = lane(steering)
    if words[l] == 0 {
      words[l] = UInt64(name + 1)
      words[bitmap + steering / 64] |= 1 << UInt64(steering % 64)
    } else {
      let last = slot(Int(words[l + 1]) - 1)
      words[last] = words[last] & 0xffff_ffff_0000_0000 | UInt64(name + 1)
    }
    words[l + 1] = UInt64(name + 1)
    words[0] += 1
    return .staged(name)
  }

  /// The first lane holding frames at or after `start`, wrapping round.
  private func activeLane(from start: Int) -> Int? {
    let count = Self.bitmapWords(queueCount)
    var index = start / 64
    // The first word is looked at twice: above `start` first, the rest of
    // it last.
    var mask = ~UInt64(0) << UInt64(start % 64)
    for _ in 0...count {
      let bits = words[bitmap + index] & mask
      if bits != 0 { return index * 64 + bits.trailingZeroBitCount }
      mask = ~0
      index = index + 1 == count ? 0 : index + 1
    }
    return nil
  }

  /// The frame persistent round-robin order would take next, without
  /// freeing its slot. Per-lane order is FIFO, so one flow keeps input
  /// order even when its frames arrive on different hardware queues;
  /// independent lanes make progress without a single-stream head-of-line
  /// block. Byte-owning composition uses this before input so nested
  /// staging cannot reuse the slot whose bytes input is still reading.
  public func peek() -> RssStagedFrame? {
    guard words[0] != 0, let steering = activeLane(from: Int(words[4])) else { return nil }
    let l = lane(steering)
    let name = Int(words[l]) - 1
    let s = slot(name)
    return RssStagedFrame(
      name: name, byteCount: Int(words[s] >> Self.byteCountShift),
      arrivalQueue: Int(words[s + 1] & 0xffff_ffff),
      steeringQueue: Int(words[s + 1] >> 32),
      offloads: UInt32(truncatingIfNeeded: words[s + 2]),
      segmentSize: UInt32(truncatingIfNeeded: words[s + 2] >> 32),
      tunnel: words[s] & Self.hasTunnel != 0 ? words[s + 3] : nil)
  }

  /// Free the frame `peek` names. Staging more frames between the two
  /// calls is exactly why this pair exists: those frames append behind or
  /// beside the held one and cannot disturb its lane head. Composition
  /// never invokes another take between them.
  public func removeFirst() {
    guard words[0] != 0, let steering = activeLane(from: Int(words[4])) else { return }
    let l = lane(steering)
    let name = Int(words[l]) - 1
    let s = slot(name)
    let next = words[s] & 0xffff_ffff
    words[l] = next
    if next == 0 {
      words[l + 1] = 0
      words[bitmap + steering / 64] &= ~(1 << UInt64(steering % 64))
    }
    words[s] = words[5]
    words[5] = UInt64(name + 1)
    words[0] -= 1
    words[4] = UInt64(steering + 1 == queueCount ? 0 : steering + 1)
  }

  /// Take one frame in the order `peek` reports. The frame's slot is free
  /// when this returns, so byte-owning composition that still needs the
  /// bytes uses `peek`/`removeFirst` around synchronous input instead.
  public func dequeue() -> RssStagedFrame? {
    guard let frame = peek() else { return nil }
    removeFirst()
    return frame
  }

  /// Move every staged frame into `other`, freshly formatted for the same
  /// queues and indirection table with at least this capacity. Every frame
  /// keeps its name, its place in its lane and the round-robin position.
  /// False, changing nothing, otherwise. This staging is empty afterwards.
  public func move(into other: RssLanes) -> Bool {
    guard other.pending == 0, other.capacity >= capacity, other.queueCount == queueCount,
      other.indirectionCount == indirectionCount, other.words.baseAddress != words.baseAddress
    else { return false }
    for i in 0..<indirectionCount {
      guard other.words[Self.header + i] == words[Self.header + i] else { return false }
    }
    // Everything before the slots has the same layout in both; the slots
    // follow in the same order, and the larger area's extra slots join the
    // free chain behind this one's.
    let shared = slot(0) + capacity * Self.slotWords
    for i in Self.header..<shared { other.words[i] = words[i] }
    other.words[0] = words[0]
    other.words[4] = words[4]
    other.words[5] = words[5]
    if other.capacity > capacity {
      let rest = words[5]
      other.chainFree(from: capacity)
      let added = other.words[5]
      if rest == 0 { other.words[5] = added } else {
        var last = Int(rest) - 1
        while other.words[other.slot(last)] != 0 { last = Int(other.words[other.slot(last)]) - 1 }
        other.words[other.slot(last)] = added
        other.words[5] = rest
      }
    }
    for i in bitmap..<slot(0) { words[i] = 0 }
    words[0] = 0
    words[4] = 0
    chainFree(from: 0)
    return true
  }
}

/// One staged frame and its bytes in fixed input memory. The byte views
/// are synchronous with `RssInputLanes.withOldest`: the oldest slot is
/// removed only after the consumer returns, so input may stage more frames
/// reentrantly without those frames overwriting the packet being read.
public struct RssInputFrame {
  public let bytes: PacketBytes
  /// The same bytes in writable form. Receive-coalescing restatement is
  /// deliberately in place; no other input stage mutates the packet.
  let mutableBytes: UnsafeMutableRawBufferPointer
  /// Hardware queue that delivered the frame.
  public let arrivalQueue: Int
  /// Logical input lane selected for processing.
  public let steeringQueue: Int
  /// Driver receive-offload report, carried verbatim from the ring
  /// completion. Zero is an ordinary frame.
  public let offloads: UInt32
  public let segmentSize: UInt32
  /// Tunnel endpoint whose decapsulated write supplied the frame, nil for
  /// driver/loopback input.
  public let tunnel: UInt64?
}

public enum RssInputStaging: Equatable, Sendable {
  /// Staged under this slot name.
  case staged(Int)
  /// The driver reported a queue outside the registered interface shape.
  case unknownQueue
  /// Every staging slot is taken.
  case full
  /// The frame exceeds the fixed per-slot byte extent.
  case frameTooLarge
}

/// RSS input staging with frame bytes beside the lane records (decision
/// NET-187). One fixed byte extent belongs to every lane slot, so a staged
/// frame never allocates, the byte cost of the interface is explicit at
/// formatting time, and fullness is input backpressure rather than growth.
/// Copies of this value name the same storage.
public struct RssInputLanes {
  private let lanes: RssLanes
  private let bytes: UnsafeMutableRawBufferPointer
  /// Bytes available to each staged frame.
  public let frameBytes: Int

  /// Bytes of frame storage for `capacity` slots of `frameBytes` each.
  /// Nil when either dimension is impossible or their product overflows.
  public static func byteStorageCount(capacity: Int, frameBytes: Int) -> Int? {
    guard capacity >= 1, capacity <= RssLanes.bound,
      frameBytes >= 1, frameBytes < 1 << 31
    else { return nil }
    let (count, overflow) = capacity.multipliedReportingOverflow(by: frameBytes)
    return overflow ? nil : count
  }

  /// Format input staging in owner-supplied lane words and frame bytes.
  /// `bytes` must contain exactly the extents `byteStorageCount` measures;
  /// extra trailing bytes are composition memory, never staging capacity.
  public init?(
    formatting words: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer,
    key: RssKey?, queueCount: Int, indirection: UnsafeBufferPointer<Int>? = nil,
    capacity: Int, frameBytes: Int
  ) {
    guard let byteCount = Self.byteStorageCount(capacity: capacity, frameBytes: frameBytes),
      bytes.count >= byteCount,
      let lanes = RssLanes(
        formatting: words, key: key, queueCount: queueCount, indirection: indirection,
        capacity: capacity)
    else { return nil }
    self.lanes = lanes
    self.bytes = bytes
    self.frameBytes = frameBytes
  }

  public var key: RssKey? { lanes.key }
  public var pending: Int { lanes.pending }
  public var capacity: Int { lanes.capacity }
  public var queueCount: Int { lanes.queueCount }

  /// The lane a packet must join, exactly as in the byteless lane core.
  public func steeringQueue(for packet: PacketBytes, arrivalQueue: Int) -> Int? {
    lanes.steeringQueue(for: packet, arrivalQueue: arrivalQueue)
  }

  private func slot(_ name: Int, count: Int) -> UnsafeMutableRawBufferPointer {
    let start = name * frameBytes
    // Invariant: `name < capacity` because lane formatting made exactly one
    // slot per name, and `count <= frameBytes` because admission enforced it.
    return UnsafeMutableRawBufferPointer(rebasing: bytes[start..<start + count])
  }

  /// Copy and stage one frame. The lane slot is committed before the copy;
  /// because the owning input task is serialized, no consumer can observe
  /// that slot until admission returns. A refusal copies nothing and leaves
  /// ownership of the frame with the caller.
  public func enqueue(
    _ packet: PacketBytes, arrivalQueue: Int, offloads: UInt32 = 0, segmentSize: UInt32 = 0,
    tunnel: UInt64? = nil
  ) -> RssInputStaging {
    guard packet.count <= frameBytes else { return .frameTooLarge }
    switch lanes.enqueue(
      packet, arrivalQueue: arrivalQueue, offloads: offloads, segmentSize: segmentSize,
      tunnel: tunnel)
    {
    case .staged(let name):
      var writer = PacketWriter(slot(name, count: frameBytes))
      // The extent check above is exactly the writer's capacity check.
      guard writer.append(packet) else { preconditionFailure() }
      return .staged(name)
    case .unknownQueue: return .unknownQueue
    case .full: return .full
    }
  }

  /// Run `body` for the oldest frame in persistent round-robin lane order,
  /// then free its slot. The synchronous byte view stays valid through
  /// reentrant `enqueue` calls made by input because removal — the only
  /// operation that can reuse the slot — happens after `body` returns.
  @discardableResult
  public func withOldest<R>(_ body: (RssInputFrame) -> R) -> R? {
    guard let staged = lanes.peek() else { return nil }
    let extent = slot(staged.name, count: staged.byteCount)
    let frame = RssInputFrame(
      bytes: PacketBytes(UnsafeRawBufferPointer(extent)), mutableBytes: extent,
      arrivalQueue: staged.arrivalQueue, steeringQueue: staged.steeringQueue,
      offloads: staged.offloads, segmentSize: staged.segmentSize, tunnel: staged.tunnel)
    let result = body(frame)
    lanes.removeFirst()
    return result
  }
}
