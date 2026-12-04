import Synchronization

/// Which serialized endpoint owns a ring instance. The role is trusted local
/// composition state: it lets the endpoint distinguish its own published
/// position from the peer's position even though both positions occupy memory
/// shared with a potentially faulty peer.
public enum TvGpuRingRole: Equatable {
  case producer
  case consumer
}

/// One single-producer/single-consumer fixed-slot ring endpoint in shared memory.
///
/// Layout, all cache-line separated and little-endian only in the bytes the
/// owner places in slots (the word accessors are native shared-memory atomics):
///
/// - byte 0: monotonic producer position;
/// - byte 64: monotonic consumer position;
/// - byte 128: `capacity` fixed-size slots.
///
/// Positions never wrap. The slot index is the position modulo the power-of-two
/// capacity. The producer publishes the slot with a release store after copying
/// it; the consumer acquires that position before copying the slot out, then
/// releases its consumed position. Initialization happens exactly once, before
/// either side opens the memory. The transport owns memory lifetime, cache
/// coherence and any doorbell or interrupt; this type never allocates, calls a
/// kernel service or retains the bytes passed to `write`.
///
/// Each endpoint also keeps private high-water state. A peer position may
/// advance in batches, but may never move backwards; this endpoint's own
/// position must remain exactly the value this endpoint last published. Those
/// checks are necessary because the positions are shared-memory bytes: the
/// canonical ordering relation at one instant is not enough to detect an
/// observed regression or an external rewrite of the endpoint's own position.
public enum TvGpuRingWrite: Equatable {
  /// The complete slot was copied and release-published.
  case written
  /// The caller supplied the wrong size, wrong endpoint role, or memory
  /// overlapping the ring.
  case malformed
  /// The valid ring currently has no free slot.
  case full
  /// Shared positions violate monotonicity, exact endpoint ownership or the
  /// capacity window, cannot advance without wrapping, or this endpoint has
  /// already latched such corruption.
  case violation
}

public enum TvGpuRingRead: Equatable {
  /// The oldest complete slot was copied into caller memory.
  case copied
  /// The caller supplied the wrong size, wrong endpoint role, or memory
  /// overlapping the ring.
  case malformed
  /// The valid ring currently has no published slot.
  case empty
  /// Shared positions violate monotonicity, exact endpoint ownership or the
  /// capacity window, or this endpoint has already latched such corruption.
  case violation
}

public struct TvGpuSpscRing: ~Copyable {
  public let capacity: Int
  public let slotBytes: Int
  private let role: TvGpuRingRole
  private let head: UnsafeMutablePointer<Atomic<UInt64>>
  private let tail: UnsafeMutablePointer<Atomic<UInt64>>
  private let slots: UnsafeMutableRawBufferPointer
  /// The value this endpoint last release-published. Because exactly one
  /// serialized endpoint owns that position, even a forward external rewrite
  /// is corruption rather than a batch of legitimate peer publications.
  private var localPosition: UInt64
  /// Highest peer position observed by this endpoint. Batch progress is
  /// legal, regression is transport corruption.
  private var observedPeerPosition: UInt64
  /// Once corruption is observed there is no legitimate rewrite that can make
  /// this endpoint's lost ordering evidence trustworthy again.
  private var violated: Bool

  /// Bytes one ring needs for this geometry, excluding the backing page's
  /// own alignment and coherence padding. Geometry is the trusted, negotiated
  /// KMetal user-mode-queue shape: 64…65,536 power-of-two slots of exactly 64
  /// or 128 bytes. It is never read from writable ring memory.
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

  /// First initialization of unused shared memory. The side that creates the
  /// pages performs this before publishing them to the peer. Initial control
  /// positions and every slot byte are zero so no prior-generation byte can
  /// become queue evidence after publication.
  public static func initialize(
    memory: UnsafeMutableRawBufferPointer, capacity: Int, slotBytes: Int,
    role: TvGpuRingRole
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

  /// Opens memory already initialized by `initialize(memory:capacity:slotBytes:role:)`.
  /// Both endpoint objects may exist at once, but only one thread may use each
  /// serialized role. The initial positions must already be canonically
  /// ordered; reopening a live or corrupted ring as a fresh epoch is transport
  /// composition outside this type and is forbidden by the queue contract.
  public init?(
    opening memory: UnsafeMutableRawBufferPointer, capacity: Int, slotBytes: Int,
    role: TvGpuRingRole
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
    role: TvGpuRingRole, localPosition: UInt64, observedPeerPosition: UInt64,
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

  /// Caller memory may never overlap the control words or any slot, including
  /// a live slot other than the one this operation would copy. Rejecting the
  /// whole ring prevents a peer-controlled alias from mutating or corrupting
  /// queue evidence while it is copied.
  private func overlapsRing(_ pointer: UnsafeRawPointer) -> Bool {
    guard let slotBase = slots.baseAddress else { return true }
    let ringBase = UInt(bitPattern: slotBase) - 128
    return overlaps(
      UInt(bitPattern: pointer), UInt(slotBytes), ringBase, UInt(slots.count) + 128)
  }

  /// Load and validate both positions as one transport state sample. The
  /// producer needs an acquire read of consumption before reusing a slot; the
  /// consumer needs an acquire read of production before copying a published
  /// slot. Exact local ownership and the peer high-water mark are part of the
  /// same sample. A violation is latched in this endpoint because no later
  /// shared-memory rewrite can restore the lost ordering evidence; the lane
  /// owner performs the corresponding queue quarantine and drain.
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

  /// Copy one exactly sized slot. A full valid ring is distinct from corrupt
  /// shared positions so the transport owner can quarantine rather than wait
  /// forever for progress that can never be legitimate.
  public mutating func write(_ bytes: UnsafeRawBufferPointer) -> TvGpuRingWrite {
    guard role == .producer, bytes.count == slotBytes, let source = bytes.baseAddress,
      !overlapsRing(source)
    else { return .malformed }
    guard let (produced, consumed) = validatedPositions() else { return .violation }
    guard produced != .max else {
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

  /// Copy out the oldest slot. Empty means a valid ring had no publication;
  /// corrupt positions are a transport violation instead. Consumers validate
  /// copied bytes only after the copy: a racing producer never mutates them.
  public mutating func read(into bytes: UnsafeMutableRawBufferPointer) -> TvGpuRingRead {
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
