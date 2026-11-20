import Synchronization

/// One single-producer/single-consumer fixed-slot ring in shared memory.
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
public enum TvGpuRingWrite: Equatable {
  /// The complete slot was copied and release-published.
  case written
  /// The caller supplied the wrong size or memory overlapping the ring.
  case malformed
  /// The valid ring currently has no free slot.
  case full
  /// Shared positions violate the monotonic capacity window or cannot advance.
  case violation
}

public enum TvGpuRingRead: Equatable {
  /// The oldest complete slot was copied into caller memory.
  case copied
  /// The caller supplied the wrong size or memory overlapping the ring.
  case malformed
  /// The valid ring currently has no published slot.
  case empty
  /// Shared positions violate the monotonic capacity window.
  case violation
}

public struct TvGpuSpscRing: ~Copyable {
  public let capacity: Int
  public let slotBytes: Int
  private let head: UnsafeMutablePointer<Atomic<UInt64>>
  private let tail: UnsafeMutablePointer<Atomic<UInt64>>
  private let slots: UnsafeMutableRawBufferPointer

  /// Bytes one ring needs for this geometry, excluding the backing page's
  /// own alignment and coherence padding. Geometry is the trusted, negotiated
  /// Ember user-mode-queue shape: 64…65,536 power-of-two slots of exactly 64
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

  /// First initialization of unused shared memory. The side that creates the
  /// pages performs this before publishing them to the peer. Initial control
  /// positions and every slot byte are zero so no prior-generation byte can
  /// become queue evidence after publication.
  public static func initialize(
    memory: UnsafeMutableRawBufferPointer, capacity: Int, slotBytes: Int
  ) -> Self? {
    guard let (base, slots) = parts(memory, capacity, slotBytes),
      let slotBase = slots.baseAddress
    else { return nil }
    let head = base.initializeMemory(as: Atomic<UInt64>.self, to: Atomic(0))
    let tail = base.advanced(by: 64).initializeMemory(as: Atomic<UInt64>.self, to: Atomic(0))
    slotBase.initializeMemory(as: UInt8.self, repeating: 0, count: slots.count)
    return Self(
      head: head, tail: tail, slots: slots, capacity: capacity, slotBytes: slotBytes)
  }

  /// Opens memory already initialized by `initialize(memory:capacity:slotBytes:)`.
  /// Both endpoints may exist at once, but only one thread may produce and only
  /// one may consume.
  public init?(
    opening memory: UnsafeMutableRawBufferPointer, capacity: Int, slotBytes: Int
  ) {
    guard let (base, slots) = Self.parts(memory, capacity, slotBytes) else { return nil }
    self.init(
      head: base.assumingMemoryBound(to: Atomic<UInt64>.self),
      tail: base.advanced(by: 64).assumingMemoryBound(to: Atomic<UInt64>.self),
      slots: slots, capacity: capacity, slotBytes: slotBytes)
  }

  private init(
    head: UnsafeMutablePointer<Atomic<UInt64>>, tail: UnsafeMutablePointer<Atomic<UInt64>>,
    slots: UnsafeMutableRawBufferPointer, capacity: Int, slotBytes: Int
  ) {
    self.head = head
    self.tail = tail
    self.slots = slots
    self.capacity = capacity
    self.slotBytes = slotBytes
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

  /// Copy one exactly sized slot. A full valid ring is distinct from corrupt
  /// shared positions so the transport owner can quarantine rather than wait
  /// forever for progress that can never be legitimate.
  public func write(_ bytes: UnsafeRawBufferPointer) -> TvGpuRingWrite {
    guard bytes.count == slotBytes, let source = bytes.baseAddress, !overlapsRing(source)
    else { return .malformed }
    let produced = head.pointee.load(ordering: .relaxed)
    let consumed = tail.pointee.load(ordering: .acquiring)
    guard produced != .max, produced >= consumed else { return .violation }
    let used = produced - consumed
    guard used <= UInt64(capacity) else { return .violation }
    guard used < UInt64(capacity), let target = slot(produced) else { return .full }
    target.copyMemory(from: source, byteCount: slotBytes)
    head.pointee.store(produced + 1, ordering: .releasing)
    return .written
  }

  /// Copy out the oldest slot. Empty means a valid ring had no publication;
  /// corrupt positions are a transport violation instead. Consumers validate
  /// copied bytes only after the copy: a racing producer never mutates them.
  public func read(into bytes: UnsafeMutableRawBufferPointer) -> TvGpuRingRead {
    guard bytes.count == slotBytes, let target = bytes.baseAddress, !overlapsRing(target)
    else { return .malformed }
    let consumed = tail.pointee.load(ordering: .relaxed)
    let produced = head.pointee.load(ordering: .acquiring)
    guard produced != .max, produced >= consumed else { return .violation }
    let available = produced - consumed
    guard available <= UInt64(capacity) else { return .violation }
    guard available != 0, let source = slot(consumed) else { return .empty }
    target.copyMemory(from: source, byteCount: slotBytes)
    tail.pointee.store(consumed + 1, ordering: .releasing)
    return .copied
  }

  /// Diagnostic occupancy for the calling side's serialization point. A peer
  /// can make this stale immediately; it is never admission evidence.
  public var occupancy: UInt64 {
    head.pointee.load(ordering: .acquiring) &- tail.pointee.load(ordering: .acquiring)
  }
}
