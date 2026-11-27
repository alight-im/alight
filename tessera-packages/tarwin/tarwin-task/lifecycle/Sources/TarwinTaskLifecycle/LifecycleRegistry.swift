import KCore
import Synchronization
import TarwinCallKernel
import TarwinMemoryKernel
import TarwinMM
import TarwinObject
import TarwinSync

/// A process known to lifecycle composition. Records live in caller-pinned
/// fixed storage; the tree link indexes live and reserved records by koid.
public struct LifecycleProcessRecord: IntrusiveTreeNode {
  static var free: UInt8 { 0 }
  static var reserved: UInt8 { 1 }
  static var live: UInt8 { 2 }
  static var retired: UInt8 { 3 }

  var state: UInt8 = LifecycleProcessRecord.free
  var generation: UInt32 = 1
  var koid: UInt64 = 0
  var process: UInt = 0
  var map: UInt64 = 0
  var hasMap = false
  var memoryReleaseQueued = false
  var pressure: PressureProcessToken? = nil
  var footprint: UInt64 = 0
  var standing: ProcessStanding? = nil
  var nextFree = -1
  public var treeLink = IntrusiveTreeLink()
  public var treeKey: UInt64 { koid }

  public init() {}
}

public struct LifecycleProcessToken: Equatable, Sendable {
  let slot: Int
  let generation: UInt32
}

public enum LifecycleAdmissionFailure: Error, Equatable, Sendable {
  case invalidArgument
  case duplicate
  case tableFull
  case pressureFull
  case invalidAddressSpace
}

public struct LifecycleStandingApplication: Equatable, Sendable {
  public let process: UInt64
  public let previous: ProcessStanding?
  public let current: ProcessStanding
  public let memoryMarkApplied: Bool
  public let pressureBandApplied: Bool

  public var schedulingOrIOChanged: Bool {
    previous?.ioRank != current.ioRank || previous?.cpuShare != current.cpuShare
      || previous?.maxQos != current.maxQos || previous?.gate != current.gate
  }
}

/// Tarwin §11's process-lifecycle bridge. The job tree stays in tarwin-object
/// and cannot know memory management; this ledger is the composition point
/// that turns a process standing into the memory-pressure victim index and
/// the first-in-line reclamation mark, and turns termination into exactly-one
/// address-space release and pressure retirement. Lookup uses the AVL index,
/// never a scan of system capacity.
@safe
public struct TaskLifecycleRegistry<Lock: KernelSleepLockBackend>: ~Copyable, @unchecked Sendable {
  let memory: UnsafeMutablePointer<KernelMemorySpace<Lock>>
  let pressure: UnsafeMutablePointer<KernelMemoryPressure<Lock>>
  let records: UnsafeMutableBufferPointer<LifecycleProcessRecord>
  let gate = KernelSpinLock()
  private let memoryTurn: KCore.KernelMutex<Lock>
  var index: IntrusiveTree<LifecycleProcessRecord>
  private var freeHead = -1
  private let liveCount = Atomic<Int>(0)

  /// `memory`, `pressure` and `records` are pinned for the kernel's life;
  /// `records` is initialized to empty records and used by nothing else.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init?(
    memory: UnsafeMutablePointer<KernelMemorySpace<Lock>>,
    pressure: UnsafeMutablePointer<KernelMemoryPressure<Lock>>,
    records: UnsafeMutableBufferPointer<LifecycleProcessRecord>, backend: Lock
  ) {
    guard !records.isEmpty, let tree = unsafe IntrusiveTree(nodes: records) else { return nil }
    unsafe self.memory = memory
    unsafe self.pressure = pressure
    unsafe self.records = records
    memoryTurn = KCore.KernelMutex(backend: backend)
    index = tree
    for i in unsafe records.indices {
      unsafe records[i].nextFree = i + 1 == records.count ? -1 : i + 1
    }
    freeHead = 0
  }

  public var processCount: Int { liveCount.load(ordering: .acquiring) }

  // Invariant: The token range-checks before the pinned pool is read.
  @_semantics("tarwin.context.any")
  func isLive(_ token: LifecycleProcessToken) -> Bool {
    let count = unsafe records.count
    guard token.slot >= 0, token.slot < count else { return false }
    let state = unsafe records[token.slot].state
    let generation = unsafe records[token.slot].generation
    return state == LifecycleProcessRecord.live && generation == token.generation
  }

  /// Under `gate`; remove the record from the AVL index and recycle its slot.
  @_semantics("tarwin.context.any")
  private mutating func recycleLocked(_ slot: Int) {
    _ = index.remove(slot)
    unsafe records[slot].state = LifecycleProcessRecord.free
    unsafe records[slot].koid = 0
    unsafe records[slot].process = 0
    unsafe records[slot].map = 0
    unsafe records[slot].hasMap = false
    unsafe records[slot].memoryReleaseQueued = false
    unsafe records[slot].pressure = nil
    unsafe records[slot].footprint = 0
    unsafe records[slot].standing = nil
    let generation = unsafe records[slot].generation
    unsafe records[slot].generation = generation == .max ? 1 : generation + 1
    unsafe records[slot].nextFree = freeHead
    freeHead = slot
  }

  /// Admit a process created by the task space (Tarwin §11.2). Pressure
  /// admission happens before the record becomes live; failure rolls the
  /// partial reservation back without changing any caller-visible state. A
  /// process created into a frozen job has its existing image pages marked
  /// first in line for reclamation before admission completes.
  // Invariant: `process` is the task space's pinned state for `koid` until
  // `retire` has run.
  @_semantics("tarwin.context.sleepable")
  public mutating func admit(
    koid: UInt64, process: UnsafeMutablePointer<ProcessCallState>, map: UInt64?,
    standing: ProcessStanding, footprint: UInt64
  ) -> Result<LifecycleProcessToken, LifecycleAdmissionFailure> {
    guard koid != 0 else { return .failure(.invalidArgument) }
    gate.lock()
    guard index.find(koid) == nil else { gate.unlock(); return .failure(.duplicate) }
    let slot = freeHead
    guard slot != -1 else { gate.unlock(); return .failure(.tableFull) }
    freeHead = unsafe records[slot].nextFree
    unsafe records[slot].nextFree = -1
    unsafe records[slot].state = LifecycleProcessRecord.reserved
    unsafe records[slot].koid = koid
    unsafe records[slot].process = UInt(bitPattern: process)
    unsafe records[slot].map = map ?? 0
    unsafe records[slot].hasMap = map != nil
    unsafe records[slot].footprint = footprint
    unsafe records[slot].standing = standing
    guard index.insert(slot) else {
      recycleLocked(slot)
      gate.unlock()
      return .failure(.duplicate)
    }
    gate.unlock()

    guard let pressureToken = unsafe pressure.pointee.admit(koid: koid, band: standing.jetsamBand, bytes: footprint)
    else {
      gate.lock(); recycleLocked(slot); gate.unlock()
      return .failure(.pressureFull)
    }
    if standing.gate == .frozen, let map, !applyFrozenMark(slot: slot, generation: unsafe records[slot].generation, map: map) {
      _ = unsafe pressure.pointee.retire(pressureToken)
      gate.lock(); recycleLocked(slot); gate.unlock()
      return .failure(.invalidAddressSpace)
    }

    let generation = unsafe records[slot].generation
    gate.lock()
    unsafe records[slot].pressure = pressureToken
    unsafe records[slot].state = LifecycleProcessRecord.live
    gate.unlock()
    liveCount.wrappingAdd(1, ordering: .releasing)
    return .success(LifecycleProcessToken(slot: slot, generation: generation))
  }

  /// Serialize freeze/thaw publication. The newest desired state is reread
  /// after the sleeping mutex is acquired, so two racing applications cannot
  /// finish in the wrong order; a later one may redundantly apply the same
  /// state, but may not leave the older one behind.
  @_semantics("tarwin.context.sleepable")
  private mutating func applyFrozenMark(slot: Int, generation: UInt32, map: UInt64) -> Bool {
    guard memoryTurn.lock() else { return false }
    defer { memoryTurn.unlock() }
    gate.lock()
    let wanted = unsafe records[slot].standing?.gate == .frozen
    let sameGeneration = unsafe records[slot].generation == generation
    let active = unsafe records[slot].state != LifecycleProcessRecord.free
    gate.unlock()
    guard sameGeneration, active else { return false }
    return unsafe memory.pointee.setFrozen(wanted, ofAddressSpace: map) != nil
  }

  /// Apply a standing read after a task-space kick. Memory and pressure are
  /// updated here; the returned value is the exact projection scheduler and
  /// I/O queues consume.
  @_semantics("tarwin.context.sleepable")
  public mutating func applyStanding(
    _ standing: ProcessStanding, of token: LifecycleProcessToken
  ) -> LifecycleStandingApplication? {
    gate.lock()
    guard isLive(token) else { gate.unlock(); return nil }
    let slot = token.slot
    let previous = unsafe records[slot].standing
    unsafe records[slot].standing = standing
    let koid = unsafe records[slot].koid
    let pressureToken = unsafe records[slot].pressure
    let hasMap = unsafe records[slot].hasMap
    let map = unsafe records[slot].map
    gate.unlock()

    var bandApplied = true
    if previous?.jetsamBand != standing.jetsamBand, let pressureToken {
      bandApplied = unsafe pressure.pointee.setBand(pressureToken, to: standing.jetsamBand)
    }
    var memoryApplied = true
    if hasMap, previous?.gate != standing.gate, previous?.gate == .frozen || standing.gate == .frozen {
      memoryApplied = applyFrozenMark(slot: slot, generation: token.generation, map: map)
    }
    return LifecycleStandingApplication(
      process: koid, previous: previous, current: standing,
      memoryMarkApplied: memoryApplied, pressureBandApplied: bandApplied)
  }

  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func setFootprint(of token: LifecycleProcessToken, to bytes: UInt64) -> Bool {
    gate.lock()
    guard isLive(token) else { gate.unlock(); return false }
    unsafe records[token.slot].footprint = bytes
    let pressureToken = unsafe records[token.slot].pressure
    gate.unlock()
    guard let pressureToken else { return false }
    return unsafe pressure.pointee.setFootprint(pressureToken, to: bytes)
  }

  /// Queue exactly one address-space teardown for this generation. Repeated
  /// termination callbacks and stale tokens cannot release a later process's
  /// address space.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func releaseMemory(of token: LifecycleProcessToken) -> Bool {
    gate.lock()
    guard isLive(token), unsafe records[token.slot].hasMap,
      !(unsafe records[token.slot].memoryReleaseQueued)
    else { gate.unlock(); return false }
    unsafe records[token.slot].memoryReleaseQueued = true
    let map = unsafe records[token.slot].map
    gate.unlock()
    return unsafe memory.pointee.releaseAddressSpace(map)
  }

  /// Jetsam bridge: prove the koid names a live process in this generation,
  /// then terminate the pinned task-space object as `outOfMemory` (Tarwin
  /// §11.5). False when the process is already exiting or retired.
  // Invariant: `tasks` is the kernel's pinned task space.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func terminateForMemory<M: CallMachine>(
    _ koid: UInt64, reason: JetsamReason, tasks: UnsafeMutablePointer<KernelTaskSpace>, machine: M
  ) -> Bool {
    gate.lock()
    guard let slot = index.find(koid), unsafe records[slot].state == LifecycleProcessRecord.live
    else { gate.unlock(); return false }
    let address = unsafe records[slot].process
    gate.unlock()
    guard address != 0, let process = unsafe UnsafeMutablePointer<ProcessCallState>(bitPattern: address)
    else { return false }
    return unsafe tasks.pointee.terminate(
      process, cause: TaskExit(.outOfMemory, code: Int64(reason.rawValue)), machine: machine)
  }

  /// Retire pressure membership and recycle the record exactly once. This is
  /// called after the task layer's §11.5 handle/observer/job ordering; memory
  /// release is separately queued by `releaseMemory` or `terminated`.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func retire(_ token: LifecycleProcessToken) -> Bool {
    gate.lock()
    guard isLive(token) else { gate.unlock(); return false }
    let slot = token.slot
    unsafe records[slot].state = LifecycleProcessRecord.retired
    let pressureToken = unsafe records[slot].pressure
    gate.unlock()
    if let pressureToken { _ = unsafe pressure.pointee.retire(pressureToken) }
    gate.lock()
    guard unsafe records[slot].generation == token.generation else { gate.unlock(); return true }
    recycleLocked(slot)
    gate.unlock()
    liveCount.wrappingSubtract(1, ordering: .releasing)
    return true
  }

  /// Machine-owned final termination step: queue memory teardown once and
  /// retire lifecycle membership once.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func terminated(_ token: LifecycleProcessToken) -> Bool {
    gate.lock()
    let live = isLive(token)
    let hasMap = live ? unsafe records[token.slot].hasMap : false
    gate.unlock()
    guard live else { return false }
    if hasMap { _ = releaseMemory(of: token) }
    return retire(token)
  }
}
