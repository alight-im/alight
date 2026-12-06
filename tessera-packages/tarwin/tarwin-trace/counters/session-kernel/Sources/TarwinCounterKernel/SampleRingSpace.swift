import Synchronization
import TarwinObject
import TarwinTrace

/// Bit 8 of a `PerformanceSession.create` scope word asks the kernel to
/// create the session's OB-136 performance-sample transport with the object.
/// The low bits remain the scope itself, so existing one-word callers keep
/// their meaning; every other high bit remains invalid input.
public enum PerformanceSessionCreateFlags {
  public static let sampleRing: UInt64 = 1 << 8
  public static let validMask: UInt64 = 0x3 | sampleRing
}

/// One kernel-backed TPSR ring and the Memory object header whose kernel
/// reference keeps that backing alive. The memory composition creates both
/// sides because only it can prove which physical or anonymous backing the
/// object represents. It transfers exactly one object reference with this
/// value; `KernelCounterSpace` drops that reference when the owning session
/// is destroyed, after sampling has stopped.
@safe
public struct CounterSampleRingAllocation {
  public let header: UnsafePointer<ObjectHeader>
  public let region: UnsafeMutableRawBufferPointer
  public let capacity: UInt64

  /// Nil unless `header` is a Memory object able to grant the owner-visible
  /// read-only mapping rights and `region` can hold the canonical ring of
  /// `capacity` bytes. Validation here is structural; canonical ring
  /// initialization happens once in the counter space.
  // Invariant: `header` is pinned by the reference the memory composition
  // transfers with the allocation.
  @_semantics("tarwin.context.any")
  public init?(
    header: UnsafePointer<ObjectHeader>, region: UnsafeMutableRawBufferPointer,
    capacity: UInt64
  ) {
    guard unsafe header.pointee.kind == TarwinKind.memory,
      unsafe header.pointee.maximumRights & KernelCounterSpace.sampleRingRights
        == KernelCounterSpace.sampleRingRights,
      let bytes = PerformanceSampleRingLayout.regionBytes(capacity: capacity),
      let base = region.baseAddress,
      UInt64(region.count) >= bytes,
      UInt(bitPattern: base) & UInt(PerformanceSampleRingLayout.pageBytes - 1) == 0
    else { return nil }
    unsafe self.header = header
    unsafe self.region = region
    self.capacity = capacity
  }
}

/// The memory composition's creation entry point. `context` is the pinned
/// memory-object composition, `ownerJob` the owning job and `capacity` the
/// requested circular byte capacity. A plain function pointer and context
/// are used instead of a capturing closure because session creation is part
/// of the no-allocation kernel image.
public typealias CounterSampleRingCreate =
  (UnsafeRawPointer?, UInt64, UInt64) -> CounterSampleRingAllocation?

@safe
public struct CounterSampleRingProvider: @unchecked Sendable {
  public let context: UnsafeRawPointer?
  public let create: CounterSampleRingCreate

  @_semantics("tarwin.context.any")
  public init(context: UnsafeRawPointer?, create: @escaping CounterSampleRingCreate) {
    unsafe self.context = context
    unsafe self.create = create
  }

  // Invariant: `context` is the pinned composition the function was built
  // for; the returned allocation follows the contract above.
  @_semantics("tarwin.context.any")
  public func ring(ownerJob: UInt64, capacity: UInt64) -> CounterSampleRingAllocation? {
    unsafe create(context, ownerJob, capacity)
  }
}

/// One direct-mapped association between a live counter-session token and
/// the PerformanceSession object slot that owns its sample ring. The token's
/// low 17 bits are the counter table index plus one (the layout owned by
/// `CounterSessions`); lookup is therefore bounded arithmetic in the counter
/// interrupt, never a scan of session objects.
@safe
public struct KernelCounterSampleIndexEntry: ~Copyable {
  fileprivate let token = Atomic<UInt64>(0)
  fileprivate let session = Atomic<Int>(-1)

  @_semantics("tarwin.context.any")
  public init() {}
}

@safe
public struct KernelCounterSampleIndex: ~Copyable, @unchecked Sendable {
  private let entries: CounterSlab<KernelCounterSampleIndexEntry>

  /// `storage` is pinned uninitialized storage with one entry for every
  /// counter-session table slot. The counter and session capacities are a
  /// fixed boot pair; this value owns indexing semantics, not the storage.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init?(entries storage: UnsafeMutableBufferPointer<KernelCounterSampleIndexEntry>) {
    guard let entries = unsafe CounterSlab(storage) else { return nil }
    self.entries = entries
    var slot = entries.count - 1
    while slot >= 0 {
      entries.initialize(slot, to: KernelCounterSampleIndexEntry())
      slot -= 1
    }
  }

  public var capacity: Int { entries.count }

  // Invariant: arithmetic only; the result is bounds checked before use.
  @inline(__always)
  private func index(of token: UInt64) -> Int? {
    let number = token & 0x1ffff
    guard number != 0, number <= UInt64(entries.count) else { return nil }
    return Int(number - 1)
  }

  /// Publish `token` as belonging to session-object slot `sessionSlot`
  /// before the counter session can be adopted by another CPU. False when
  /// the token is malformed for this table or its counter slot is still
  /// associated; either is a lifecycle error and the caller must not start
  /// sampling on it.
  // Invariant: `sessionSlot` names a live record of the owning counter
  // space; entries are indexed only after `index(of:)` bounds the token.
  @_semantics("tarwin.context.any")
  func publish(token: UInt64, sessionSlot: Int) -> Bool {
    guard sessionSlot >= 0, let index = index(of: token) else { return false }
    entries[index].session.store(sessionSlot, ordering: .relaxed)
    return entries[index].token.compareExchange(
      expected: 0, desired: token, ordering: .acquiringAndReleasing
    ).exchanged
  }

  /// Remove the association of `token`. False means it was not published;
  /// withdrawal never clears a different generation that reused the same
  /// counter-table slot.
  @_semantics("tarwin.context.any")
  @discardableResult
  func withdraw(token: UInt64) -> Bool {
    guard let index = index(of: token),
      entries[index].token.compareExchange(
        expected: token, desired: 0, ordering: .acquiringAndReleasing
      ).exchanged
    else { return false }
    entries[index].session.store(-1, ordering: .releasing)
    return true
  }

  /// The session-object slot currently associated with `token`, or nil.
  /// The counter interrupt calls this only while the token is still counted
  /// active by the PMU exclusion discipline; the second token load prevents
  /// accepting a slot after a withdrawal and reuse boundary has crossed the
  /// lookup.
  @_semantics("tarwin.context.any")
  func sessionSlot(for token: UInt64) -> Int? {
    guard let index = index(of: token),
      entries[index].token.load(ordering: .acquiring) == token
    else { return nil }
    let slot = entries[index].session.load(ordering: .acquiring)
    guard slot >= 0, entries[index].token.load(ordering: .acquiring) == token else {
      return nil
    }
    return slot
  }
}
