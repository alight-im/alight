import Synchronization

// Tarwin.md section 22.8 rules 3 to 7: the user-mode queue transport every
// KMetal hardware family shares. Geometry is negotiated at context setup and
// carried here as trusted driver state; it is never parsed from writable
// ring memory. The transport performs no kernel call, allocation or implicit
// notification: ringing the doorbell after a release-published submission
// position, and raising the bound interrupt after a release-published
// completion position, are the lane owner's work outside this type.

/// Which serialized endpoint owns one ring instance. The role is trusted
/// local composition state: it lets the endpoint distinguish its own
/// published position from the peer's, even though both positions occupy
/// memory shared with a potentially faulty peer.
public enum KMetalRingRole: Equatable {
  case producer
  case consumer
}

/// The answer of publishing one slot into a user-mode queue ring.
public enum KMetalRingWrite: Equatable {
  /// The complete slot was copied and the next producer position was
  /// release-published.
  case written
  /// The caller supplied the wrong endpoint role, the wrong byte count, or
  /// memory overlapping the ring.
  case malformed
  /// The valid ring currently has no free slot. Section 22.8 rule 7: a full
  /// valid submission ring is definite non-submission, distinct from
  /// corruption, so the client waits or drops rather than the lane owner
  /// quarantining legitimate backpressure.
  case full
  /// The shared positions violate the transport rules, or this endpoint
  /// already latched such a violation. The lane owner quarantines the queue
  /// and drains it; the ring is never retried in place.
  case violation
}

/// The answer of consuming the oldest published slot of a ring.
public enum KMetalRingRead: Equatable {
  /// The oldest complete slot was copied into caller memory and the next
  /// consumer position was release-published.
  case copied
  /// The caller supplied the wrong endpoint role, the wrong byte count, or
  /// memory overlapping the ring.
  case malformed
  /// The valid ring currently has no published slot.
  case empty
  /// The shared positions violate the transport rules, or this endpoint
  /// already latched such a violation.
  case violation
}

/// One single-producer/single-consumer fixed-slot ring endpoint of a KMetal
/// user-mode queue, in charged memory shared with exactly one peer (Tarwin.md
/// section 22.8 rules 3 and 4).
///
/// Layout, cache-line separated exactly as the section requires:
///
/// - byte 0: the `u64` monotonic producer position;
/// - byte 64: the `u64` monotonic consumer position;
/// - byte 128: `capacity` fixed-size slots.
///
/// Positions never wrap; the slot index is the position modulo the
/// power-of-two capacity. The producer copies the complete slot into ring
/// memory and then publishes the next producer position with release
/// ordering; the consumer reads the producer position with acquire ordering,
/// copies the slot into private memory — only that copy may be validated —
/// and publishes the next consumer position with release ordering. Valid
/// positions satisfy `consumer <= producer` and
/// `producer - consumer <= capacity`.
///
/// Each endpoint also keeps private high-water state. A peer position may
/// advance in batches but never backwards, and this endpoint's own position
/// must remain exactly the value it last published: both words are writable
/// shared memory, so the canonical ordering at one instant cannot detect a
/// regression or an external rewrite by itself. Any violation is transport
/// corruption (rule 4): it latches in the endpoint, because no later
/// shared-memory rewrite can restore the lost ordering evidence, and the
/// lane owner performs the queue quarantine and drain of rule 7.
///
/// The type never allocates, calls a kernel service or retains the bytes it
/// is handed. Memory lifetime, cache coherence, the doorbell grant and the
/// completion interrupt belong to the lane owner.
public struct KMetalUserRing: ~Copyable {
  /// Trusted geometry of one ring, negotiated at context setup. Capacity is
  /// a power of two from 64 through 65,536; the slot is exactly 64 or 128
  /// bytes, as the family profile negotiates (section 22.8 rule 3).
  public let capacity: Int
  public let slotBytes: Int
  private let role: KMetalRingRole
  private let head: UnsafeMutablePointer<Atomic<UInt64>>
  private let tail: UnsafeMutablePointer<Atomic<UInt64>>
  private let slots: UnsafeMutableRawBufferPointer
  /// The value this endpoint last release-published. Exactly one serialized
  /// endpoint owns that position, so even a forward external rewrite is
  /// corruption rather than a batch of legitimate peer publications.
  private var localPosition: UInt64
  /// Highest peer position this endpoint has observed. Batch progress is
  /// legal; regression is transport corruption.
  private var observedPeerPosition: UInt64
  /// Once corruption is observed there is no legitimate rewrite that can
  /// make this endpoint's lost ordering evidence trustworthy again.
  private var violated: Bool

  /// Whether this endpoint latched transport corruption. The lane owner
  /// quarantines the queue and drains its exact outstanding resources
  /// (section 22.8 rule 7); the ring itself never recovers in place.
  public var isViolated: Bool { violated }

  /// The bytes one ring needs for this geometry, or nil when the geometry is
  /// outside the negotiated envelope. Never read from writable ring memory.
  public static func byteCount(capacity: Int, slotBytes: Int) -> Int? {
    guard MemoryLayout<Atomic<UInt64>>.size <= 64, MemoryLayout<Atomic<UInt64>>.stride <= 64,
      MemoryLayout<Atomic<UInt64>>.alignment <= 64,
      capacity >= 64, capacity <= 65_536, capacity.nonzeroBitCount == 1,
      slotBytes == 64 || slotBytes == 128,
      capacity <= (Int.max - 128) / slotBytes
    else { return nil }
    return 128 + capacity * slotBytes
  }

  private static func parts(
    _ memory: UnsafeMutableRawBufferPointer, _ capacity: Int, _ slotBytes: Int
  ) -> (UnsafeMutableRawPointer, UnsafeMutableRawBufferPointer)? {
    guard let base = memory.baseAddress, UInt(bitPattern: base) % 64 == 0,
      let bytes = byteCount(capacity: capacity, slotBytes: slotBytes), memory.count >= bytes
    else { return nil }
    return (base, UnsafeMutableRawBufferPointer(
      start: base.advanced(by: 128), count: bytes - 128))
  }

  private func positionsCanonical(_ produced: UInt64, _ consumed: UInt64) -> Bool {
    produced >= consumed && produced - consumed <= UInt64(capacity)
  }

  /// First initialization of unused shared memory (section 22.8 rule 4:
  /// initial ring memory is zeroed before either endpoint is published).
  /// The side that creates the pages performs this before publishing them
  /// to the peer; control positions and every slot byte are zero so no
  /// prior-generation byte can become queue evidence after publication.
  public static func initialize(
    memory: UnsafeMutableRawBufferPointer, capacity: Int, slotBytes: Int,
    role: KMetalRingRole
  ) -> Self? {
    guard let (base, slots) = parts(memory, capacity, slotBytes),
      let slotBase = slots.baseAddress
    else { return nil }
    let head = base.initializeMemory(as: Atomic<UInt64>.self, to: Atomic(0))
    let tail = base.advanced(by: 64).initializeMemory(as: Atomic<UInt64>.self, to: Atomic(0))
    slotBase.initializeMemory(as: UInt8.self, repeating: 0, count: slots.count)
    return Self(
      head: head, tail: tail, slots: slots, capacity: capacity, slotBytes: slotBytes,
      role: role, localPosition: 0, observedPeerPosition: 0, violated: false)
  }

  /// Open memory already initialized by
  /// `initialize(memory:capacity:slotBytes:role:)`. Both endpoint objects may
  /// exist at once, but only one thread may use each serialized role
  /// (rule 1: user-mode submission is serial per queue unless the family
  /// contract explicitly documents concurrent lanes). The initial positions
  /// must already be canonically ordered; reopening a live or corrupted ring
  /// as a fresh epoch is transport composition outside this type and is
  /// forbidden by the queue contract.
  public init?(
    opening memory: UnsafeMutableRawBufferPointer, capacity: Int, slotBytes: Int,
    role: KMetalRingRole
  ) {
    guard let (base, slots) = Self.parts(memory, capacity, slotBytes) else { return nil }
    let head = base.assumingMemoryBound(to: Atomic<UInt64>.self)
    let tail = base.advanced(by: 64).assumingMemoryBound(to: Atomic<UInt64>.self)
    let produced = head.pointee.load(ordering: .acquiring)
    let consumed = tail.pointee.load(ordering: .acquiring)
    guard produced >= consumed, produced - consumed <= UInt64(capacity) else { return nil }
    self.init(
      head: head, tail: tail, slots: slots, capacity: capacity, slotBytes: slotBytes,
      role: role,
      localPosition: role == .producer ? produced : consumed,
      observedPeerPosition: role == .producer ? consumed : produced,
      violated: false)
  }

  private init(
    head: UnsafeMutablePointer<Atomic<UInt64>>, tail: UnsafeMutablePointer<Atomic<UInt64>>,
    slots: UnsafeMutableRawBufferPointer, capacity: Int, slotBytes: Int,
    role: KMetalRingRole, localPosition: UInt64, observedPeerPosition: UInt64,
    violated: Bool
  ) {
    self.head = head
    self.tail = tail
    self.slots = slots
    self.capacity = capacity
    self.slotBytes = slotBytes
    self.role = role
    self.localPosition = localPosition
    self.observedPeerPosition = observedPeerPosition
    self.violated = violated
  }

  private func slot(_ position: UInt64) -> UnsafeMutableRawPointer? {
    guard let base = slots.baseAddress else { return nil }
    return base.advanced(by: Int(position & UInt64(capacity - 1)) * slotBytes)
  }

  private func overlaps(_ firstBase: UInt, _ firstBytes: UInt, _ secondBase: UInt,
    _ secondBytes: UInt
  ) -> Bool {
    if firstBase <= secondBase { return secondBase - firstBase < firstBytes }
    return firstBase - secondBase < secondBytes
  }

  /// Caller memory may never overlap the control words or any slot,
  /// including a live slot other than the one this operation would copy.
  /// Rejecting the whole ring prevents a peer-controlled alias from mutating
  /// or corrupting queue evidence while it is copied.
  private func overlapsRing(_ pointer: UnsafeRawPointer) -> Bool {
    guard let slotBase = slots.baseAddress else { return true }
    let ringBase = UInt(bitPattern: slotBase) - 128
    return overlaps(
      UInt(bitPattern: pointer), UInt(slotBytes), ringBase, UInt(slots.count) + 128)
  }

  /// Load and validate both positions as one transport state sample. The
  /// producer needs an acquire read of consumption before reusing a slot;
  /// the consumer needs an acquire read of production before copying a
  /// published slot. Exact local ownership and the peer high-water mark are
  /// part of the same sample.
  private mutating func validatedPositions() -> (produced: UInt64, consumed: UInt64)? {
    guard !violated else { return nil }
    let produced: UInt64
    let consumed: UInt64
    if role == .producer {
      produced = head.pointee.load(ordering: .relaxed)
      consumed = tail.pointee.load(ordering: .acquiring)
    } else {
      produced = head.pointee.load(ordering: .acquiring)
      consumed = tail.pointee.load(ordering: .relaxed)
    }
    guard positionsCanonical(produced, consumed) else {
      violated = true
      return nil
    }
    let local = role == .producer ? produced : consumed
    let peer = role == .producer ? consumed : produced
    guard local == localPosition, peer >= observedPeerPosition else {
      violated = true
      return nil
    }
    observedPeerPosition = peer
    return (produced, consumed)
  }

  /// Copy one exactly sized slot into the ring and release-publish the next
  /// producer position (section 22.8 rule 4). The doorbell write a client
  /// may make after this publication is the lane owner's granted byte range,
  /// outside the ring bytes (rule 6) and outside this type.
  public mutating func write(_ bytes: UnsafeRawBufferPointer) -> KMetalRingWrite {
    guard role == .producer, bytes.count == slotBytes, let source = bytes.baseAddress,
      !overlapsRing(source)
    else { return .malformed }
    guard let (produced, consumed) = validatedPositions() else { return .violation }
    guard produced != .max else {
      // Positions never wrap: a producer position that cannot advance is
      // corruption of the lane's continuation, never a silent wrap to zero.
      violated = true
      return .violation
    }
    let used = produced - consumed
    guard used < UInt64(capacity), let target = slot(produced) else { return .full }
    target.copyMemory(from: source, byteCount: slotBytes)
    let next = produced + 1
    head.pointee.store(next, ordering: .releasing)
    localPosition = next
    return .written
  }

  /// Copy out the oldest published slot and release-publish the next
  /// consumer position. The consumer validates only the private copy: a
  /// racing producer never mutates it (section 22.8 rule 4). The interrupt
  /// the device or driver raises after publishing completion positions is
  /// the lane owner's bound interrupt, outside this type.
  public mutating func read(into bytes: UnsafeMutableRawBufferPointer) -> KMetalRingRead {
    guard role == .consumer, bytes.count == slotBytes, let target = bytes.baseAddress,
      !overlapsRing(target)
    else { return .malformed }
    guard let (produced, consumed) = validatedPositions() else { return .violation }
    let available = produced - consumed
    guard available != 0, let source = slot(consumed) else { return .empty }
    target.copyMemory(from: source, byteCount: slotBytes)
    let next = consumed + 1
    tail.pointee.store(next, ordering: .releasing)
    localPosition = next
    return .copied
  }

  /// Diagnostic occupancy for the calling side's serialization point. A peer
  /// can make this stale immediately; it is never admission evidence.
  public var occupancy: UInt64 {
    head.pointee.load(ordering: .acquiring) &- tail.pointee.load(ordering: .acquiring)
  }
}
