import KCore
import Synchronization
import TarwinSync

/// One projected process policy. Records live in caller-pinned fixed storage
/// and are indexed by process koid; lookup never scans unrelated processes.
public struct LifecyclePolicyProjectionRecord: IntrusiveTreeNode {
  var occupied = false
  var koid: UInt64 = 0
  var policy: LifecycleProcessPolicy? = nil
  var nextFree = -1
  public var treeLink = IntrusiveTreeLink()
  public var treeKey: UInt64 { koid }

  public init() {}
}

/// The scheduler/I/O projection of process standings (Tarwin §11.1). The
/// lifecycle worker publishes into this fixed-capacity table; scheduler and
/// I/O queues read the current projection by process koid in logarithmic
/// time. The table is allocation-free, uses one intrusive AVL node per
/// process record and keeps no history: a process's latest policy replaces
/// the older one, and termination removes the entry exactly once.
///
/// The record count is a boot-time capacity contract. It must be at least
/// the lifecycle registry's process capacity, so a full projection means the
/// kernel composition was built inconsistently. That failure is reported by
/// `didOverflow` rather than silently displacing another process's policy.
/// Because that contract reserves one record of capacity for every process
/// admission, the record's storage is part of lifecycle's per-process memory
/// charge even before the first standing publication uses a slot.
@safe
public struct LifecyclePolicyProjection: ~Copyable, @unchecked Sendable {
  let records: UnsafeMutableBufferPointer<LifecyclePolicyProjectionRecord>
  var tree: IntrusiveTree<LifecyclePolicyProjectionRecord>
  let gate = KernelSpinLock()
  private var freeHead = -1
  private let liveCount = Atomic<Int>(0)
  private let overflow = Atomic<UInt8>(0)

  /// `records` is initialized empty, pinned for the kernel's life and used
  /// by nothing else. Nil when it is empty or its tree links are already in
  /// use.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init?(records: UnsafeMutableBufferPointer<LifecyclePolicyProjectionRecord>) {
    guard !records.isEmpty, let tree = unsafe IntrusiveTree(nodes: records) else { return nil }
    unsafe self.records = records
    self.tree = tree
    for index in records.indices {
      unsafe records[index].nextFree = index + 1 == records.count ? -1 : index + 1
    }
    freeHead = 0
  }

  /// Processes with a projection. This is fixed-table occupancy, never a
  /// scan.
  public var processCount: Int { liveCount.load(ordering: .acquiring) }

  /// Whether composition ever exceeded the capacity contract. A true value
  /// is a boot-configuration failure: the projection did not displace or
  /// corrupt another process, but the overflowing process is absent.
  public var didOverflow: Bool { overflow.load(ordering: .acquiring) != 0 }

  /// The latest policy published for `process`, or nil when the process is
  /// unknown or has terminated. The copy is made under the table spin lock;
  /// no caller observes a half-updated projection.
  @_semantics("tarwin.context.any")
  public func policy(forProcess process: UInt64) -> LifecycleProcessPolicy? {
    guard process != 0 else { return nil }
    gate.lock()
    defer { gate.unlock() }
    guard let slot = tree.find(process) else { return nil }
    return unsafe records[slot].policy
  }

  /// Whether this process currently has a projection, without copying it.
  @_semantics("tarwin.context.any")
  public func contains(process: UInt64) -> Bool {
    guard process != 0 else { return false }
    gate.lock()
    defer { gate.unlock() }
    return tree.find(process) != nil
  }
}

extension LifecyclePolicyProjection: LifecyclePolicyConsumer {
  /// Publish the newest policy of a live process. Reapplication replaces the
  /// old entry in place; there is no event ordering to replay because the
  /// projection is level state.
  @_semantics("tarwin.context.any")
  public mutating func apply(_ policy: LifecycleProcessPolicy, process: UInt64) {
    guard process != 0 else { return }
    gate.lock()
    if let slot = tree.find(process) {
      unsafe records[slot].policy = policy
      gate.unlock()
      return
    }
    let slot = freeHead
    guard slot != -1 else {
      gate.unlock()
      overflow.store(1, ordering: .releasing)
      return
    }
    freeHead = unsafe records[slot].nextFree
    unsafe records[slot].nextFree = -1
    unsafe records[slot].occupied = true
    unsafe records[slot].koid = process
    unsafe records[slot].policy = policy
    guard tree.insert(slot) else {
      unsafe records[slot].occupied = false
      unsafe records[slot].koid = 0
      unsafe records[slot].policy = nil
      unsafe records[slot].nextFree = freeHead
      freeHead = slot
      gate.unlock()
      overflow.store(1, ordering: .releasing)
      return
    }
    gate.unlock()
    liveCount.wrappingAdd(1, ordering: .releasing)
  }

  /// Remove a terminating process. A repeated termination or a process that
  /// never reached publication is a no-op; removal cannot touch another koid
  /// because the tree key is exact.
  @_semantics("tarwin.context.any")
  public mutating func remove(process: UInt64) {
    guard process != 0 else { return }
    gate.lock()
    guard let slot = tree.find(process) else {
      gate.unlock()
      return
    }
    _ = tree.remove(slot)
    unsafe records[slot].occupied = false
    unsafe records[slot].koid = 0
    unsafe records[slot].policy = nil
    unsafe records[slot].nextFree = freeHead
    freeHead = slot
    gate.unlock()
    liveCount.wrappingSubtract(1, ordering: .releasing)
  }
}
