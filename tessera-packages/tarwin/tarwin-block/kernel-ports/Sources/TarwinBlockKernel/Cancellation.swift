import Synchronization
import TarwinBlock
import TarwinIPC
import TarwinSync

/// One cancellation report carried from the port machine's arbitrary-lock
/// callback to the serialized owner of a block device. The report is copied
/// wholesale: the port operation token, not its attachment alone, remains
/// the authority the scheduler checks before changing storage state.
public struct BlockKernelCancellation: Equatable {
  /// KOID of the completion port whose reservation was cancelled.
  public let port: UInt64
  /// Source object the operation was reserved for. The machine uses this
  /// fact to route the report; the queue keeps it so settlement evidence is
  /// complete without asking the port again.
  public let source: UInt64
  /// The exact generation-checked port operation reported by the machine.
  public let operation: PortOperation

  public init(port: UInt64, source: UInt64, operation: PortOperation) {
    self.port = port
    self.source = source
    self.operation = operation
  }
}

/// One caller-pinned slot of a block cancellation queue. A slot whose
/// `operation` is nil is empty and linked through `next` on the free chain;
/// a live slot is linked through `next` in first-in first-out settlement
/// order. The queue never stores a copy of port or scheduler state beyond
/// the one machine report the slot exists to carry.
public struct BlockKernelCancellationSlot {
  var port: UInt64 = 0
  var source: UInt64 = 0
  var operation: PortOperation?
  var next: Int32 = -1

  public init() {}
}

/// Why a bounded cancellation settlement turn stopped. `idle` means no
/// machine report remained queued; `budget` means the caller's bound was
/// spent and the next turn resumes with the oldest unreported cancellation.
public enum BlockKernelCancellationStop: Equatable {
  case idle, budget
}

/// The tally of one bounded cancellation settlement turn. `count` is every
/// report consumed; `matched` is the subset whose whole token still named a
/// live block operation. A stale report is consumed rather than retried: the
/// operation may already have completed, and a later operation can never be
/// matched by the old generation-checked token.
public struct BlockKernelCancellationDrain: Equatable {
  public let count: UInt32
  public let matched: UInt32
  public let stop: BlockKernelCancellationStop

  public init(count: UInt32, matched: UInt32, stop: BlockKernelCancellationStop) {
    self.count = count
    self.matched = matched
    self.stop = stop
  }
}

/// Fixed-capacity cancellation ingress for one block device.
///
/// `KernelPortSpace.settle` reports owner and key cancellation through the
/// kernel machine while the cancelled port's lock is still held. The block
/// scheduler's serialization is outside that lock (submission already takes
/// scheduler serialization before reserving on the port), so the callback
/// must not enter `PortBlockQueue`. This queue is the boundary between those
/// two lock domains: ingestion only copies the exact report into a fixed
/// slot under a leaf spin lock, while the device owner later settles the
/// report and mutates the scheduler.
///
/// One queue belongs to one device attachment and is sized with at least one
/// slot per scheduler pending-operation slot. That shape is meaningful because
/// a port reservation can be reported for cancellation at most once while it
/// is pending. It is not permission to stop servicing the queue: reports for
/// operations that completed remain copied until settlement, so the device
/// owner amortizes settlement into admission and spends part of every request
/// publication budget on it. Overflow is therefore precise evidence of a
/// duplicate or misrouted machine report, an undersized table or an owner that
/// stopped settling; it is sticky rather than silent loss.
///
/// All methods are safe under arbitrary outer locks. They never allocate,
/// scan scheduler state, revisit the port, or walk more than one queue link.
/// Settlement order is FIFO because cancellation is a stream of independent
/// terminal facts; reordering it would serve no QoS or media-ordering rule.
@safe
public struct BlockKernelCancellationQueue: ~Copyable, @unchecked Sendable {
  private let slots: UnsafeMutableBufferPointer<BlockKernelCancellationSlot>
  private let gate = KernelSpinLock()
  // Under the gate; -1 ends a chain.
  private let freeHead = Atomic<Int>(-1)
  private let workHead = Atomic<Int>(-1)
  private let workTail = Atomic<Int>(-1)
  // Read without the gate.
  private let pending = Atomic<Int>(0)
  private let overflow = Atomic<Bool>(false)

  /// Initialize a queue over uninitialized caller-pinned slots. The storage
  /// remains pinned for the queue's lifetime and is never reallocated. Nil
  /// when the table is empty or too wide for the queue's 32-bit links.
  // Invariant: `slots` is exclusive pinned memory. Every index written here
  // and under the gate is inside the count just checked.
  @_semantics("tarwin.context.any")
  public init?(slots: UnsafeMutableBufferPointer<BlockKernelCancellationSlot>) {
    guard !slots.isEmpty, slots.count <= Int(Int32.max) else { return nil }
    unsafe self.slots = slots
    for index in slots.indices {
      unsafe slots.initializeElement(at: index, to: BlockKernelCancellationSlot())
      unsafe slots[index].next = index + 1 < slots.count ? Int32(index + 1) : -1
    }
    freeHead.store(0, ordering: .relaxed)
  }

  /// Number of reports the queue can hold before settlement.
  public var capacity: Int {
    @_semantics("tarwin.context.any") get { unsafe slots.count }
  }

  /// Reports copied but not yet consumed by the device owner.
  public var pendingCount: Int {
    @_semantics("tarwin.context.any") get { pending.load(ordering: .acquiring) }
  }

  /// Sticky evidence that machine reports once exceeded fixed storage. The
  /// individual failed ingestion is already refused; this bit keeps the
  /// undersized or misrouted composition visible after slots are reused.
  public var didOverflow: Bool {
    @_semantics("tarwin.context.any") get { overflow.load(ordering: .acquiring) }
  }

  /// Copy one cancellation report into fixed storage. This is the only
  /// method the kernel machine may call from `PortCallMachine.cancelOperation`
  /// or an equivalent arbitrary-lock path. False means the report is not
  /// shaped like block completion work (including a zero identity or
  /// attachment or a source different from its token's) or the queue is full;
  /// no scheduler state is touched either
  /// way. The caller remains responsible for routing only reports that belong
  /// to this device: the operation-completion kind is a consistency check,
  /// not cross-subsystem routing authority.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func ingest(port: UInt64, source: UInt64, operation: PortOperation) -> Bool {
    guard port != 0, source != 0, operation.attachment != 0,
      operation.source == source, operation.kind == blockPortCompletionKind
    else { return false }
    gate.lock()
    let index = freeHead.load(ordering: .relaxed)
    guard index >= 0 else {
      overflow.store(true, ordering: .releasing)
      gate.unlock()
      return false
    }
    freeHead.store(Int(unsafe slots[index].next), ordering: .relaxed)
    unsafe slots[index].port = port
    unsafe slots[index].source = source
    unsafe slots[index].operation = operation
    let tail = workTail.load(ordering: .relaxed)
    unsafe slots[index].next = -1
    if tail >= 0 {
      unsafe slots[tail].next = Int32(index)
    } else {
      workHead.store(index, ordering: .relaxed)
    }
    workTail.store(index, ordering: .relaxed)
    pending.wrappingAdd(1, ordering: .relaxed)
    gate.unlock()
    return true
  }

  /// Remove the oldest queued report, copying it out before its slot returns
  /// to the free chain. The device owner calls this only after it has entered
  /// the serialization in which `PortBlockQueue.cancel` is legal; the copy
  /// means a concurrent later ingestion can never rewrite the report being
  /// settled.
  @_semantics("tarwin.context.any")
  public borrowing func take() -> BlockKernelCancellation? {
    gate.lock()
    let index = workHead.load(ordering: .relaxed)
    guard index >= 0, let operation = unsafe slots[index].operation else {
      gate.unlock()
      return nil
    }
    let next = Int(unsafe slots[index].next)
    workHead.store(next, ordering: .relaxed)
    if next == -1 { workTail.store(-1, ordering: .relaxed) }
    let report = BlockKernelCancellation(
      port: unsafe slots[index].port, source: unsafe slots[index].source,
      operation: operation)
    unsafe slots[index].port = 0
    unsafe slots[index].source = 0
    unsafe slots[index].operation = nil
    unsafe slots[index].next = Int32(freeHead.load(ordering: .relaxed))
    freeHead.store(index, ordering: .relaxed)
    pending.wrappingSubtract(1, ordering: .relaxed)
    gate.unlock()
    return report
  }

  /// Settle at most `budget` copied reports against `device`. Every report
  /// is consumed exactly once. A whole-token match calls the scheduler's
  /// cancellation transition and counts as matched; a report whose operation
  /// completed meanwhile is stale evidence and is dropped without becoming
  /// media or completion truth. A zero budget consumes nothing and reports
  /// `.budget`, matching the bounded-turn convention of the ring fanout.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func settle(
    device: inout BlockKernelPortDevice, budget: UInt32
  ) -> BlockKernelCancellationDrain {
    var count: UInt32 = 0
    var matched: UInt32 = 0
    while count < budget, let report = take() {
      count += 1
      if device.cancel(port: report.port, operation: report.operation) != nil {
        matched += 1
      }
    }
    return BlockKernelCancellationDrain(
      count: count, matched: matched,
      stop: count >= budget ? .budget : .idle)
  }
}

/// The copyable routing handle a kernel machine keeps for one pinned
/// cancellation queue. Copying the handle copies only the pointer; the queue
/// itself remains the single noncopyable owner of its slots and FIFO links.
@safe
public struct BlockKernelCancellationHandle: @unchecked Sendable {
  private let queue: UnsafePointer<BlockKernelCancellationQueue>

  /// The pointed-to queue is pinned kernel storage and outlives every use
  /// of the handle. This is the same ownership rule as the pinned port space
  /// and object-space pointers of the surrounding kernel composition.
  // Invariant: the caller's pinning promise above.
  @_semantics("tarwin.context.any")
  public init(_ queue: UnsafePointer<BlockKernelCancellationQueue>) {
    unsafe self.queue = queue
  }

  /// Ingest through the pinned queue. Safe under the port lock because the
  /// queue never calls back into port or scheduler state.
  @discardableResult
  @_semantics("tarwin.context.any")
  public func ingest(port: UInt64, source: UInt64, operation: PortOperation) -> Bool {
    unsafe queue.pointee.ingest(port: port, source: source, operation: operation)
  }

  /// Whether cancellation work is waiting for the device owner.
  public var pendingCount: Int {
    @_semantics("tarwin.context.any") get { unsafe queue.pointee.pendingCount }
  }
}

/// The exact routing answer for one machine cancellation report. `routed`
/// means the report was copied into the destination device's fixed ingress.
/// `unrouted` means no block source route exists, so the rest of the kernel
/// machine must still consider its timer, observer, channel or other owner.
/// `refused` means the report names a live block route but failed the block
/// consistency or fixed-capacity ingress check; falling through to another
/// backend would misattribute block work, so the refusal is terminal
/// fail-closed evidence rather than an unrouted operation.
public enum BlockKernelCancellationRouting: Equatable {
  /// The exact report was copied into the destination device's ingress FIFO.
  case routed
  /// No live block route owns the source object; other backends may resolve it.
  case unrouted
  /// A live block route owns the source but ingress rejected malformed,
  /// inconsistent or fixed-capacity-overflowing evidence.
  case refused
}

/// One caller-pinned route-table slot. A slot with `source == 0` is empty;
/// a live slot names the object KOID whose block completion operations are
/// routed to `queue`. Several source objects may legitimately route to the
/// same device queue when the composition exposes more than one client
/// object identity for that device.
public struct BlockKernelCancellationRouteSlot {
  var source: UInt64 = 0
  var queue: BlockKernelCancellationHandle?
  var next: Int32 = -1
  var previous: Int32 = -1

  public init() {}
}

/// Fixed routing from the source object named by a port cancellation report
/// to the cancellation queue of the block device serving that object.
///
/// The generic port machine cannot know which kernel subsystem owns an
/// asynchronous operation, and the completion kind is deliberately not a
/// subsystem-wide unique routing key. This directory is the block side of
/// that boundary: the composition registers every block source object whose
/// operations may carry cancellation, and `cancelOperation` resolves exactly
/// that source through fixed hash storage. Registration and removal normally
/// run in device-owner serialization; cancellation ingestion may run beneath
/// a port lock. The router's leaf gate is therefore always the outer lock and
/// the destination queue's leaf gate the inner one. Neither direction scans
/// devices or allocates.
///
/// Unknown sources fail closed. That is how observer, timer and other
/// asynchronous operations sharing the same completion kind are kept out of
/// block storage even when the generic machine asks this router about them.
@safe
public struct BlockKernelCancellationRouter: ~Copyable, @unchecked Sendable {
  private let slots: UnsafeMutableBufferPointer<BlockKernelCancellationRouteSlot>
  private let buckets: UnsafeMutableBufferPointer<Int32>
  private let gate = KernelSpinLock()
  private let freeHead = Atomic<Int>(-1)
  private let overflow = Atomic<Bool>(false)

  /// Initialize a router over uninitialized caller-pinned storage. Buckets
  /// must be at least as numerous as slots so a full table retains indexed
  /// chain shape rather than degenerating into a device scan. The storage
  /// remains pinned for the kernel lifetime.
  // Invariant: `slots` and `buckets` are exclusive pinned memory; every link
  // written here or beneath the gate is inside the count just checked.
  @_semantics("tarwin.context.any")
  public init?(
    slots: UnsafeMutableBufferPointer<BlockKernelCancellationRouteSlot>,
    buckets: UnsafeMutableBufferPointer<Int32>
  ) {
    guard !slots.isEmpty, buckets.count >= slots.count,
      slots.count <= Int(Int32.max), buckets.count <= Int(Int32.max)
    else { return nil }
    unsafe self.slots = slots
    unsafe self.buckets = buckets
    for index in buckets.indices { unsafe buckets.initializeElement(at: index, to: -1) }
    for index in slots.indices {
      unsafe slots.initializeElement(at: index, to: BlockKernelCancellationRouteSlot())
      unsafe slots[index].next = index + 1 < slots.count ? Int32(index + 1) : -1
    }
    freeHead.store(0, ordering: .relaxed)
  }

  /// Sticky evidence that fixed routing storage once refused registration.
  public var didOverflow: Bool {
    @_semantics("tarwin.context.any") get { overflow.load(ordering: .acquiring) }
  }

  @_semantics("tarwin.context.any")
  private func bucketIndex(of source: UInt64) -> Int {
    fixedBucket(source, slots: unsafe buckets.count)
  }

  /// Register or replace the exact cancellation queue of one source object.
  /// False means zero identity, no attached queue or fixed-table overflow.
  /// Re-registration is intentional: restart of the object-facing identity
  /// can re-point its source at the replacement device's pinned queue, while
  /// a duplicate update never allocates another slot. The queue itself must
  /// outlive every use of the route.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func register(
    source: UInt64, queue: BlockKernelCancellationHandle?
  ) -> Bool {
    guard source != 0, let queue else { return false }
    let bucket = bucketIndex(of: source)
    gate.lock()
    var at = Int(unsafe buckets[bucket])
    while at >= 0 {
      if unsafe slots[at].source == source {
        unsafe slots[at].queue = queue
        gate.unlock()
        return true
      }
      at = Int(unsafe slots[at].next)
    }
    let index = freeHead.load(ordering: .relaxed)
    guard index >= 0 else {
      overflow.store(true, ordering: .releasing)
      gate.unlock()
      return false
    }
    freeHead.store(Int(unsafe slots[index].next), ordering: .relaxed)
    unsafe slots[index].source = source
    unsafe slots[index].queue = queue
    unsafe slots[index].previous = -1
    unsafe slots[index].next = Int32(unsafe buckets[bucket])
    if unsafe buckets[bucket] >= 0 {
      unsafe slots[Int(unsafe buckets[bucket])].previous = Int32(index)
    }
    unsafe buckets[bucket] = Int32(index)
    gate.unlock()
    return true
  }

  /// Remove one source object's route, normally after device removal has
  /// made every operation terminal. False means the route was absent. New
  /// machine reports after removal fail closed; a report already being
  /// ingested completes first because removal and ingestion share the gate.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func unregister(source: UInt64) -> Bool {
    guard source != 0 else { return false }
    let bucket = bucketIndex(of: source)
    gate.lock()
    var at = Int(unsafe buckets[bucket])
    while at >= 0 {
      if unsafe slots[at].source == source {
        let next = Int(unsafe slots[at].next)
        let previous = Int(unsafe slots[at].previous)
        if previous >= 0 {
          unsafe slots[previous].next = Int32(next)
        } else {
          unsafe buckets[bucket] = Int32(next)
        }
        if next >= 0 { unsafe slots[next].previous = Int32(previous) }
        unsafe slots[at].source = 0
        unsafe slots[at].queue = nil
        unsafe slots[at].previous = -1
        unsafe slots[at].next = Int32(freeHead.load(ordering: .relaxed))
        freeHead.store(at, ordering: .relaxed)
        gate.unlock()
        return true
      }
      at = Int(unsafe slots[at].next)
    }
    gate.unlock()
    return false
  }

  /// Route one machine cancellation report and preserve the exact reason it
  /// did or did not enter block ingress. This is the block branch of a
  /// production `PortCallMachine.cancelOperation` implementation and is safe
  /// beneath the port lock: resolution is one fixed-bucket chain walk and
  /// ingestion is one fixed-slot copy. `.unrouted` is the only answer for
  /// which the caller may fall through to the kernel's other cancellation
  /// owners; `.refused` is block-owned evidence whose misdelivery must not be
  /// hidden by sending it to an unrelated backend.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func routeOperation(
    port: UInt64, source: UInt64, operation: PortOperation
  ) -> BlockKernelCancellationRouting {
    guard source != 0 else { return .unrouted }
    let bucket = bucketIndex(of: source)
    gate.lock()
    var at = Int(unsafe buckets[bucket])
    while at >= 0 {
      if unsafe slots[at].source == source, let queue = unsafe slots[at].queue {
        let accepted = queue.ingest(port: port, source: source, operation: operation)
        gate.unlock()
        return accepted ? .routed : .refused
      }
      at = Int(unsafe slots[at].next)
    }
    gate.unlock()
    return .unrouted
  }

  /// The Boolean compatibility form of `routeOperation` for existing
  /// composition code. New production machines should consume the tri-state
  /// result so an owned-but-refused block report is never mistaken for work
  /// belonging to another asynchronous backend.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func cancelOperation(
    port: UInt64, source: UInt64, operation: PortOperation
  ) -> Bool {
    routeOperation(port: port, source: source, operation: operation) == .routed
  }
}
