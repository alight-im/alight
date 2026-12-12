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
  static var addressNone: UInt8 { 0 }
  static var addressMap: UInt8 { 1 }
  static var addressMemorySlot: UInt8 { 2 }

  var state: UInt8 = LifecycleProcessRecord.free
  var generation: UInt32 = 1
  var koid: UInt64 = 0
  var process: UInt = 0
  var map: UInt64 = 0
  var hasMap = false
  /// Which index `addressNodes[slot]` is attached to while the address space
  /// exists: the footprint-report index keyed by its generationed name, then
  /// the teardown-completion index keyed by its memory-manager slot.
  var addressIndexState: UInt8 = LifecycleProcessRecord.addressNone
  /// The memory manager has been asked to tear the address space down and
  /// its completion has not come back through `addressSpaceReleased`.
  var memoryReleaseQueued = false
  /// This exact retired generation is represented in the registry's
  /// constant-time pending-teardown count. The bit makes completion accounting
  /// exact even though teardown can finish before the retirement edge runs.
  var memoryTeardownPending = false
  /// A release edge that refused before entering the memory manager is
  /// level-state retry work: the process still owns the map, so exactly one
  /// intrusive chain entry asks the bounded worker to try the current edge
  /// again. The generation is queued evidence so recycling can never
  /// reattribute that work to the slot's next process.
  var memoryReleaseRetryQueued = false
  var memoryReleaseRetryGeneration: UInt32 = 0
  var nextMemoryReleaseRetry = -1
  /// Pressure retirement is the completion edge of lifecycle retirement. It
  /// is separate from `state` because memory teardown can finish while the
  /// pressure token is being retired on another processor.
  var pressureRetired = false
  var pressure: PressureProcessToken? = nil
  /// The last total footprint published to pressure and job accounting:
  /// tarwin-mm memory, this process registration's fixed kernel storage and
  /// the external non-memory terms, saturated at `UInt64.max`.
  var footprint: UInt64 = 0
  /// tarwin-mm's term of `footprint` (resident private plus compressed at
  /// compressed size). GPU and owner-provided kernel-memory terms together
  /// are the external term below; process-registration storage is a separate
  /// kernel-memory term added by this composition (Tarwin §13.13).
  var memoryFootprint: UInt64 = 0
  var externalFootprint: UInt64 = 0
  /// The exact preallocated thread-slot and handle-cell backing storage of
  /// this process. The job tree charges it at process attachment; lifecycle
  /// carries the same immutable term in every footprint publication so
  /// pressure victim selection and job accounting never diverge.
  var backingFootprint: UInt64 = 0
  /// Addresses of the process-owned `ProcessImageTables` value and its
  /// per-process exclusion while this live generation has them bound. Zero
  /// means no association. These are pinned backing addresses, not ownership
  /// copies: lifecycle retirement ends the association, while the backing
  /// owner's memory-teardown proof controls when the storage may be reused.
  var imageTables: UInt = 0
  var imageTableExclusion: UInt = 0
  /// Publication order of the composed footprint level state. The lifecycle
  /// gate owns every mutation. Footprint-violation enforcement uses it to
  /// recognize that its accounting edge raced another publication; a newer
  /// value is retried as current level state rather than letting the older
  /// refusal become a jetsam death claim.
  var footprintPublication: UInt64 = 0
  /// The memory-manager slot the first footprint report proved for this
  /// address space. Later reports from another slot are ignored as stale.
  var memorySlot = -1
  var standing: ProcessStanding? = nil
  /// Standing kicks are level state, not events: one queued bit per record
  /// collapses any number of kicks because the worker rereads the current
  /// standing when it runs. The intrusive FIFO needs no allocation, and
  /// newly arriving work cannot pass kicks already waiting in it.
  var standingQueued = false
  var nextStanding = -1
  /// A job-footprint refusal is also level-state work: one queued bit per
  /// record collapses repeated refusals, and the worker retries accounting for
  /// the current footprint before it terminates the process. The generation
  /// is part of the queued state so a stale entry can never condemn the next
  /// occupant of a recycled slot.
  var footprintViolationQueued = false
  var footprintViolationGeneration: UInt32 = 0
  var nextFootprintViolation = -1
  /// Termination cleanup is an exactly-once publication edge. The record is
  /// not recycled while this entry is queued, so the fixed slot itself is the
  /// death notice's ownership storage and no recycled process can inherit it.
  var terminationQueued = false
  var nextTermination = -1
  var nextFree = -1
  public var treeLink = IntrusiveTreeLink()
  public var treeKey: UInt64 { koid }

  public init() {}
}

/// One address-space index entry. The entry at a lifecycle record's slot keys
/// that record by the generationed name tarwin-mm uses in footprint reports;
/// lookup never scans unrelated processes.
public struct LifecycleAddressNode: IntrusiveTreeNode {
  var map: UInt64 = 0
  public var treeLink = IntrusiveTreeLink()
  public var treeKey: UInt64 { map }

  public init() {}
}

public struct LifecycleProcessToken: Equatable, Sendable {
  let slot: Int
  let generation: UInt32
}

public enum LifecycleAdmissionFailure: Error, Equatable, Sendable {
  case invalidArgument
  case duplicate
  case duplicateAddressSpace
  case tableFull
  case pressureFull
  case invalidAddressSpace
  case noStanding
  /// The job memory ceiling refused the footprint the process already had at
  /// the lifecycle admission edge.
  case jobMemoryLimit
}

public struct LifecycleStandingApplication: Equatable, Sendable {
  public let process: UInt64
  public let previous: ProcessStanding?
  public let current: ProcessStanding
  public let memoryMarkApplied: Bool
  public let pressureBandApplied: Bool

  public var schedulingOrIOChanged: Bool {
    previous?.ioRank != current.ioRank || previous?.cpuShare != current.cpuShare
      || previous?.realtimeLimitPpb != current.realtimeLimitPpb
      || previous?.maxQos != current.maxQos || previous?.gate != current.gate
  }
}

/// One footprint publication. `jobAccountingApplied` is false when the job
/// memory ceiling refuses the growth; pressure still receives the true charge
/// so victim selection remains accurate while the task layer terminates the
/// process whose accounting could not admit it.
public struct LifecycleFootprintApplication: Equatable, Sendable {
  public let process: UInt64
  public let memoryBytes: UInt64
  public let externalBytes: UInt64
  public let totalBytes: UInt64
  public let pressureApplied: Bool
  public let jobAccountingApplied: Bool
  public let memorySlotMatched: Bool
}

/// The bounded result of one standing-worker pass. Kicks are collapsed per
/// process, so `remaining` means capacity or the caller's bound was reached,
/// never that an event was dropped.
public struct LifecycleStandingDrain: Equatable, Sendable {
  public var popped: Int = 0
  public var applied: Int = 0
  public var missing: Int = 0
  /// Applications whose current job standing was terminal and whose
  /// job-killed termination was accepted by the task space.
  public var terminationRequested: Int = 0
  public var remaining = false

  public init() {}
}

/// The bounded result of one death-publication pass. Every popped entry is a
/// removal publication: removal from a policy projection cannot fail because
/// the projection is level state keyed by a never-reused process koid.
public struct LifecycleTerminationDrain: Equatable, Sendable {
  public var popped: Int = 0
  public var remaining = false

  public init() {}
}

/// The bounded result of one memory-release retry pass. `releaseQueued`
/// means the memory manager accepted new teardown work. `stillPending`
/// means the exact process generation still owns its address space without
/// queued teardown and remains queued for a later round; it never means
/// successful release, completion or even memory-manager queueing.
public struct LifecycleMemoryReleaseDrain: Equatable, Sendable {
  public var popped: Int = 0
  public var releaseQueued: Int = 0
  public var stillPending: Int = 0
  public var remaining = false

  public init() {}
}


private enum LifecycleFootprintAccountingKind {
  case accounted
  case superseded
  case missing
}

private struct LifecycleFootprintAccountingOutcome {
  var kind: LifecycleFootprintAccountingKind
  var accepted: Bool
}

/// The bounded result of one job-footprint enforcement pass. `resolved` means
/// current job accounting accepted the footprint when retried (another process
/// may have exited or the footprint may have shrunk); `terminationRequested`
/// means the process still could not be accounted and was terminated as a
/// footprint-limit jetsam.
public struct LifecycleFootprintViolationDrain: Equatable, Sendable {
  public var popped: Int = 0
  public var resolved: Int = 0
  public var terminationRequested: Int = 0
  public var missing: Int = 0
  /// Entries whose accounting edge raced a newer memory or external-footprint
  /// publication. They are requeued as the newest level state; neither an
  /// accepted stale charge nor a stale refusal may decide jetsam death.
  public var superseded: Int = 0
  public var remaining = false

  public init() {}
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
  let addressNodes: UnsafeMutableBufferPointer<LifecycleAddressNode>
  let memorySlotNodes: UnsafeMutableBufferPointer<LifecycleAddressNode>
  let gate = KernelSpinLock()
  private let backend: Lock
  private let memoryTurn: KCore.KernelMutex<Lock>
  /// Retirements and memory-teardown completions. Jetsam termination waits
  /// on this generation rather than scanning or spinning on process state.
  private let lifecycleChanges = KernelAtomicUInt64(0)
  var index: IntrusiveTree<LifecycleProcessRecord>
  var addressIndex: IntrusiveTree<LifecycleAddressNode>
  var memorySlotIndex: IntrusiveTree<LifecycleAddressNode>
  var freeHead = -1
  var standingHead = -1
  var standingTail = -1
  var footprintViolationHead = -1
  var footprintViolationTail = -1
  private var terminationHead = -1
  private var terminationTail = -1
  private var memoryReleaseRetryHead = -1
  private var memoryReleaseRetryTail = -1
  /// Retired generations whose address-space ownership has not yet completed.
  /// Gate-protected because retirement and memory completion serialize there;
  /// the worker's remaining-work predicate is then one constant-time read.
  private var retiredMemoryTeardowns = 0
  private let liveCount = Atomic<Int>(0)

  /// Kernel memory held by the task-space registration every created process
  /// occupies before lifecycle admission: the process object header, its
  /// process slot and call-state record, and the member-directory entry that
  /// resolves its job-tree membership back to that state. The task space's
  /// slabs are caller-pinned, but those occupied entries are still fixed
  /// kernel memory held on the process's behalf (Tarwin §13.13). The separate
  /// job-member registry slot is already charged by `JobTree.attach`; the
  /// caller-pinned thread and handle backing arrays are sized per image and
  /// are not part of this fixed task-space term. Process creation carries this
  /// term in `ProcessKey.fixedFootprint`, so lifecycle admission accounts it
  /// exactly once through that backing value rather than charging it again.
  public static var occupiedTaskProcessMemory: UInt64 {
    @_semantics("tarwin.context.any")
    get {
      UInt64(
        MemoryLayout<ObjectHeader>.stride + MemoryLayout<ProcessSlot>.stride
          + MemoryLayout<ProcessCallState>.stride + MemoryLayout<Int>.stride)
    }
  }

  /// Kernel memory held by one occupied lifecycle process registration: its
  /// fixed record, the footprint-report and teardown-completion index nodes
  /// reserved for the same process, the memory-pressure record and victim
  /// membership capacity admission reserves for it, and the policy-projection
  /// capacity reserved for its scheduler/I/O publication. The fixed task-space
  /// object registration is deliberately outside this term: process creation
  /// already carries it in the backing footprint lifecycle receives. The slabs
  /// are caller-pinned, but an occupied registration is still kernel memory held
  /// on that process's behalf and therefore consumes its job memory ceiling
  /// (Tarwin §13.13). Victim capacity belongs to the registration even before
  /// the process is jetsam-eligible: its band can narrow later, and the index
  /// is constructed with one slot for every pressure record precisely so that
  /// transition cannot exhaust membership storage. Policy-projection capacity
  /// is the same sort of reservation: the projection contract requires one
  /// record of capacity for every lifecycle record, so admission reserves the
  /// slot from which its first standing publication is made.
  public static var occupiedProcessMemory: UInt64 {
    @_semantics("tarwin.context.any")
    get {
      UInt64(
        MemoryLayout<LifecycleProcessRecord>.stride
          + 2 * MemoryLayout<LifecycleAddressNode>.stride
          + MemoryLayout<PressureProcessRecord>.stride
          + MemoryLayout<PressureVictimSlot>.stride
          + MemoryLayout<LifecyclePolicyProjectionRecord>.stride)
    }
  }

  /// Occupied lifecycle registration memory plus the exact backing footprint
  /// process creation supplied for one image. Saturation mirrors the footprint
  /// total: memory at the representable ceiling remains there rather than
  /// wrapping small again.
  @_semantics("tarwin.context.any")
  private static func kernelMemory(backingFootprint: UInt64) -> UInt64 {
    let total = occupiedProcessMemory.addingReportingOverflow(backingFootprint)
    return total.overflow ? .max : total.partialValue
  }

  /// `memory`, `pressure`, `records` and the node buffers are pinned for
  /// the kernel's life; the buffers are initialized empty, have equal counts
  /// and are used by nothing else. `addressNodes` keys a live address space
  /// by the memory manager's generationed name; `memorySlotNodes` keys one
  /// queued teardown by the memory-manager slot whose completion lifecycle
  /// must wait for.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init?(
    memory: UnsafeMutablePointer<KernelMemorySpace<Lock>>,
    pressure: UnsafeMutablePointer<KernelMemoryPressure<Lock>>,
    records: UnsafeMutableBufferPointer<LifecycleProcessRecord>,
    addressNodes: UnsafeMutableBufferPointer<LifecycleAddressNode>,
    memorySlotNodes: UnsafeMutableBufferPointer<LifecycleAddressNode>, backend: Lock
  ) {
    guard !records.isEmpty, records.count == addressNodes.count,
      records.count == memorySlotNodes.count,
      let tree = unsafe IntrusiveTree(nodes: records),
      let addresses = unsafe IntrusiveTree(nodes: addressNodes),
      let memorySlots = unsafe IntrusiveTree(nodes: memorySlotNodes)
    else { return nil }
    unsafe self.memory = memory
    unsafe self.pressure = pressure
    unsafe self.records = records
    unsafe self.addressNodes = addressNodes
    unsafe self.memorySlotNodes = memorySlotNodes
    self.backend = backend
    memoryTurn = KCore.KernelMutex(backend: backend)
    index = tree
    addressIndex = addresses
    memorySlotIndex = memorySlots
    for i in records.indices {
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

  /// Whether the token still names its exact process record, live or retired.
  /// Memory-release retry after retirement uses this weaker gate: retirement
  /// must never recycle or reattribute a record whose address-space teardown
  /// could not even be queued.
  // Invariant: The token range-checks before the pinned pool is read.
  @_semantics("tarwin.context.any")
  func isRegistered(_ token: LifecycleProcessToken) -> Bool {
    let count = unsafe records.count
    guard token.slot >= 0, token.slot < count else { return false }
    let state = unsafe records[token.slot].state
    let generation = unsafe records[token.slot].generation
    return (state == LifecycleProcessRecord.live || state == LifecycleProcessRecord.retired)
      && generation == token.generation
  }

  /// Under `gate`; remove the record from the AVL index and recycle its slot.
  @_semantics("tarwin.context.any")
  mutating func recycleLocked(_ slot: Int) {
    _ = index.remove(slot)
    switch unsafe records[slot].addressIndexState {
    case LifecycleProcessRecord.addressMap:
      _ = addressIndex.remove(slot)
      unsafe addressNodes[slot].map = 0
    case LifecycleProcessRecord.addressMemorySlot:
      _ = memorySlotIndex.remove(slot)
      unsafe memorySlotNodes[slot].map = 0
    default:
      break
    }
    // A standing-chain entry is slot state, not process state. If one is
    // still queued it stays queued through recycling; draining it rereads the
    // current generation's standing or discovers that the slot is free. That
    // keeps the chain free of duplicates without a removal scan.
    let standingQueued = unsafe records[slot].standingQueued
    let nextStanding = unsafe records[slot].nextStanding
    let footprintViolationQueued = unsafe records[slot].footprintViolationQueued
    let footprintViolationGeneration = unsafe records[slot].footprintViolationGeneration
    let nextFootprintViolation = unsafe records[slot].nextFootprintViolation
    let memoryReleaseRetryQueued = unsafe records[slot].memoryReleaseRetryQueued
    let memoryReleaseRetryGeneration = unsafe records[slot].memoryReleaseRetryGeneration
    let nextMemoryReleaseRetry = unsafe records[slot].nextMemoryReleaseRetry
    // Unlike standing or footprint level state, an exact death notice owns
    // the record itself: recycling is blocked until publication pops it, so
    // no queued termination chain entry can reach this recycling path.
    unsafe records[slot].state = LifecycleProcessRecord.free
    unsafe records[slot].koid = 0
    unsafe records[slot].process = 0
    unsafe records[slot].map = 0
    unsafe records[slot].hasMap = false
    unsafe records[slot].addressIndexState = LifecycleProcessRecord.addressNone
    unsafe records[slot].memoryReleaseQueued = false
    unsafe records[slot].memoryTeardownPending = false
    unsafe records[slot].pressureRetired = false
    unsafe records[slot].pressure = nil
    unsafe records[slot].footprint = 0
    unsafe records[slot].memoryFootprint = 0
    unsafe records[slot].externalFootprint = 0
    unsafe records[slot].backingFootprint = 0
    unsafe records[slot].footprintPublication = 0
    unsafe records[slot].memorySlot = -1
    unsafe records[slot].standing = nil
    unsafe records[slot].standingQueued = standingQueued
    unsafe records[slot].nextStanding = nextStanding
    unsafe records[slot].footprintViolationQueued = footprintViolationQueued
    unsafe records[slot].footprintViolationGeneration = footprintViolationGeneration
    unsafe records[slot].nextFootprintViolation = nextFootprintViolation
    // A genuinely pending retry pins this record through `hasMap`, so one
    // still queued at recycling is necessarily an already-satisfied edge.
    // Preserve the intrusive chain and let its constant-time pop discard it
    // rather than scanning the chain here.
    unsafe records[slot].memoryReleaseRetryQueued = memoryReleaseRetryQueued
    unsafe records[slot].memoryReleaseRetryGeneration = memoryReleaseRetryGeneration
    unsafe records[slot].nextMemoryReleaseRetry = nextMemoryReleaseRetry
    let generation = unsafe records[slot].generation
    if generation == .max {
      // A lifecycle token is exact object identity for a process generation.
      // Wrapping it would eventually validate a stale token against a later
      // occupant of this fixed slot, so the slot is retired instead of reused.
      unsafe records[slot].nextFree = -1
    } else {
      unsafe records[slot].generation = generation + 1
      unsafe records[slot].nextFree = freeHead
      freeHead = slot
    }
  }

  /// Admit a process created by the task space (Tarwin §11.2). Pressure
  /// admission happens before the record becomes live; failure rolls the
  /// partial reservation back without changing any caller-visible state. A
  /// process created into a frozen job has its existing image pages marked
  /// first in line for reclamation before admission completes.
  /// `backingFootprint` is the immutable process-key fixed footprint admitted
  /// at creation: the fixed task-space registration plus the image's exact
  /// thread/handle backing arrays. Lifecycle adds only its own occupied
  /// registration storage to that value, so the task-owned term is charged
  /// exactly once.
  // Invariant: `process` is the task space's pinned state for `koid` until
  // `retire` has run.
  @_semantics("tarwin.context.sleepable")
  public mutating func admit(
    koid: UInt64, process: UnsafeMutablePointer<ProcessCallState>, map: UInt64?,
    standing: ProcessStanding, memoryFootprint: UInt64, backingFootprint: UInt64
  ) -> Result<LifecycleProcessToken, LifecycleAdmissionFailure> {
    guard koid != 0 else { return .failure(.invalidArgument) }
    gate.lock()
    guard index.find(koid) == nil else { gate.unlock(); return .failure(.duplicate) }
    if let map {
      guard map != 0 else { gate.unlock(); return .failure(.invalidAddressSpace) }
      guard addressIndex.find(map) == nil else {
        gate.unlock()
        return .failure(.duplicateAddressSpace)
      }
    }
    let slot = freeHead
    guard slot != -1 else { gate.unlock(); return .failure(.tableFull) }
    freeHead = unsafe records[slot].nextFree
    unsafe records[slot].nextFree = -1
    unsafe records[slot].state = LifecycleProcessRecord.reserved
    unsafe records[slot].koid = koid
    unsafe records[slot].process = UInt(bitPattern: process)
    unsafe records[slot].map = map ?? 0
    unsafe records[slot].hasMap = map != nil
    unsafe records[slot].addressIndexState = LifecycleProcessRecord.addressNone
    unsafe records[slot].memoryReleaseQueued = false
    unsafe records[slot].memoryTeardownPending = false
    unsafe records[slot].pressureRetired = false
    let initialFootprint = Self.footprintTotal(
      memory: memoryFootprint, external: 0,
      kernel: Self.kernelMemory(backingFootprint: backingFootprint))
    unsafe records[slot].footprint = initialFootprint
    unsafe records[slot].memoryFootprint = memoryFootprint
    unsafe records[slot].externalFootprint = 0
    unsafe records[slot].backingFootprint = backingFootprint
    unsafe records[slot].imageTables = 0
    unsafe records[slot].imageTableExclusion = 0
    unsafe records[slot].footprintPublication = 1
    unsafe records[slot].memorySlot = -1
    unsafe records[slot].standing = standing
    guard index.insert(slot) else {
      recycleLocked(slot)
      gate.unlock()
      return .failure(.duplicate)
    }
    if let map {
      unsafe addressNodes[slot].map = map
      guard addressIndex.insert(slot) else {
        recycleLocked(slot)
        gate.unlock()
        return .failure(.duplicateAddressSpace)
      }
      unsafe records[slot].addressIndexState = LifecycleProcessRecord.addressMap
    }
    let generation = unsafe records[slot].generation
    gate.unlock()

    guard let pressureToken = unsafe pressure.pointee.admit(
      koid: koid, band: standing.jetsamBand, bytes: initialFootprint)
    else {
      gate.lock(); recycleLocked(slot); gate.unlock()
      return .failure(.pressureFull)
    }
    if standing.gate == .frozen, let map,
      !applyFrozenMark(slot: slot, generation: generation, map: map)
    {
      _ = unsafe pressure.pointee.retire(pressureToken)
      gate.lock(); recycleLocked(slot); gate.unlock()
      return .failure(.invalidAddressSpace)
    }

    gate.lock()
    unsafe records[slot].pressure = pressureToken
    unsafe records[slot].state = LifecycleProcessRecord.live
    // Creation is itself a standing edge: scheduler and I/O consumers must
    // receive the admitted process's initial projection even if its job
    // never changes again. Reuse the collapsed kick chain rather than a
    // separate creation event; draining it rereads the current standing,
    // so a freeze or policy change that races admission is the state that
    // is published.
    if !(unsafe records[slot].standingQueued) {
      queueStandingLocked(slot: slot)
    }
    gate.unlock()
    liveCount.wrappingAdd(1, ordering: .releasing)
    return .success(LifecycleProcessToken(slot: slot, generation: generation))
  }

  /// Publish the frozen-memory half while `memoryTurn` is already held.
  /// The newest desired state is reread here, never the value the caller
  /// happened to snapshot before another standing application ran.
  // Invariant: `memoryTurn` is held by the caller.
  @_semantics("tarwin.context.sleepable")
  private mutating func applyFrozenMarkUnderTurn(slot: Int, generation: UInt32, map: UInt64) -> Bool {
    gate.lock()
    let wanted = unsafe records[slot].standing?.gate == .frozen
    let sameGeneration = unsafe records[slot].generation == generation
    let active = unsafe records[slot].state != LifecycleProcessRecord.free
    gate.unlock()
    guard sameGeneration, active else { return false }
    return unsafe memory.pointee.setFrozen(wanted, ofAddressSpace: map) != nil
  }

  /// Serialize freeze/thaw publication for admission, when no standing
  /// application is already holding the publication turn.
  @_semantics("tarwin.context.sleepable")
  private mutating func applyFrozenMark(slot: Int, generation: UInt32, map: UInt64) -> Bool {
    guard memoryTurn.lock() else { return false }
    defer { memoryTurn.unlock() }
    return applyFrozenMarkUnderTurn(slot: slot, generation: generation, map: map)
  }

  /// Apply a standing while the publication turn is held. Memory pressure
  /// and frozen-memory state are downstream of the same level-state edge;
  /// serializing both together prevents two processors from publishing the
  /// band and the reclamation mark in opposite orders.
  // Invariant: `memoryTurn` is held by the caller.
  @_semantics("tarwin.context.sleepable")
  private mutating func applyStandingUnderTurn(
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
      memoryApplied = applyFrozenMarkUnderTurn(slot: slot, generation: token.generation, map: map)
    }
    return LifecycleStandingApplication(
      process: koid, previous: previous, current: standing,
      memoryMarkApplied: memoryApplied, pressureBandApplied: bandApplied)
  }

  /// Apply a standing supplied by a caller that has already read it. New
  /// composition code uses `applyCurrentStanding`, which rereads the level
  /// state inside the publication turn; this entry point remains for hosts
  /// whose task-space edge deliberately hands a standing through.
  @_semantics("tarwin.context.sleepable")
  public mutating func applyStanding(
    _ standing: ProcessStanding, of token: LifecycleProcessToken
  ) -> LifecycleStandingApplication? {
    guard memoryTurn.lock() else { return nil }
    defer { memoryTurn.unlock() }
    return applyStandingUnderTurn(standing, of: token)
  }

  /// Access the exact live process generation `token` names while the object
  /// space's read epoch prevents its fixed process slot from being recycled.
  /// The lifecycle gate proves both the generation and the process address
  /// inside that epoch; a queued worker entry may have been live when it was
  /// popped yet still lose a concurrent termination race before this access.
  /// Nil means the entry no longer names that exact live process. The body
  /// runs inside the epoch and must not sleep, so reclamation is delayed only
  /// by the constant task-space access it protects.
  // Invariant: `tasks` is the kernel's pinned task space, `machine.cpuSlot` is
  // the current CPU's epoch-reader slot and the process storage is pinned.
  @_semantics("tarwin.context.any")
  mutating func withLiveProcessInEpoch<R, M: CallMachine>(
    token: LifecycleProcessToken,
    process expectedProcess: UnsafeMutablePointer<ProcessCallState>,
    tasks: UnsafeMutablePointer<KernelTaskSpace>, machine: M,
    _ body: (UnsafeMutablePointer<ProcessCallState>) -> R
  ) -> R? {
    let space = unsafe tasks.pointee.space
    return unsafe space.pointee.reclaimer.domain.withRead(slot: machine.cpuSlot) { () -> R? in
      gate.lock()
      guard isLive(token),
        unsafe records[token.slot].process == UInt(bitPattern: expectedProcess)
      else {
        gate.unlock()
        return nil
      }
      gate.unlock()
      return unsafe body(expectedProcess)
    }
  }

  /// Reread the current standing inside the publication turn and apply that
  /// state. This is the exact level-state edge: a worker whose kick was
  /// ordered before a job mutation either publishes first, or rereads the
  /// mutated standing after it; it can never publish its older snapshot
  /// behind the newer one. The caller proves the process object is live, as
  /// the task space does when it invokes a kick synchronously.
  // Invariant: `process` and `tasks` are the pinned objects of the task space.
  @_semantics("tarwin.context.sleepable")
  mutating func applyCurrentStanding(
    of token: LifecycleProcessToken, process: UnsafeMutablePointer<ProcessCallState>,
    tasks: UnsafeMutablePointer<KernelTaskSpace>
  ) -> LifecycleStandingApplication? {
    guard memoryTurn.lock() else { return nil }
    defer { memoryTurn.unlock() }
    guard let standing = unsafe tasks.pointee.standing(of: process) else { return nil }
    return applyStandingUnderTurn(standing, of: token)
  }

  /// The deferred-worker form of `applyCurrentStanding`. Its process pointer
  /// came out of an intrusive queue rather than a synchronous task-space edge,
  /// so the exact live-generation proof and the standing lookup run in one
  /// object-space read epoch. The publication turn still orders the reread
  /// against job mutations, while the epoch keeps the fixed task-space slot
  /// from being recycled between queue pop and lookup (TA-021).
  // Invariant: `tasks` is the kernel's pinned task space and `machine.cpuSlot`
  // is the current CPU's epoch-reader slot.
  @_semantics("tarwin.context.sleepable")
  mutating func applyCurrentStandingInEpoch<M: CallMachine>(
    of token: LifecycleProcessToken, process: UnsafeMutablePointer<ProcessCallState>,
    tasks: UnsafeMutablePointer<KernelTaskSpace>, machine: M
  ) -> LifecycleStandingApplication? {
    guard memoryTurn.lock() else { return nil }
    defer { memoryTurn.unlock() }
    let read: ProcessStanding?? = unsafe withLiveProcessInEpoch(
      token: token, process: process, tasks: tasks, machine: machine
    ) { process in
      unsafe tasks.pointee.standing(of: process)
    }
    guard let standing = read.flatMap({ $0 }) else { return nil }
    return applyStandingUnderTurn(standing, of: token)
  }

  /// The total footprint cannot wrap: a process at the representable ceiling
  /// remains there rather than becoming small again.
  @_semantics("tarwin.context.any")
  private static func footprintTotal(memory: UInt64, external: UInt64, kernel: UInt64) -> UInt64 {
    let memoryAndExternal = memory.addingReportingOverflow(external)
    guard !memoryAndExternal.overflow else { return .max }
    let total = memoryAndExternal.partialValue.addingReportingOverflow(kernel)
    return total.overflow ? .max : total.partialValue
  }

  /// Apply one exact footprint publication to the process's job accounting.
  /// The lifecycle gate's earlier proof ends when it is released, so the raw
  /// process address cannot be used outside the object space's read epoch:
  /// termination may otherwise finish cleanup and recycle the fixed process
  /// slot before the accounting lock is taken. Revalidating generation and
  /// address inside the epoch makes the accounting edge either hit the exact
  /// live process or miss it; it can never charge the slot's next occupant.
  // Invariant: `tasks` is the kernel's pinned task space and `machine.cpuSlot`
  // is the current CPU's epoch-reader slot.
  @_semantics("tarwin.context.any")
  mutating func setJobFootprintInEpoch<M: CallMachine>(
    token: LifecycleProcessToken, processAddress: UInt, total: UInt64,
    tasks: UnsafeMutablePointer<KernelTaskSpace>, machine: M,
    observingAccounting: (() -> Void)?
  ) -> Bool {
    guard processAddress != 0,
      let process = unsafe UnsafeMutablePointer<ProcessCallState>(bitPattern: processAddress)
    else { return false }
    return unsafe withLiveProcessInEpoch(
      token: token, process: process, tasks: tasks, machine: machine
    ) { process in
      let accepted = unsafe tasks.pointee.setFootprint(of: process, to: total)
      observingAccounting?()
      return accepted
    } ?? false
  }

  /// The lifecycle token of a process the task space has just created. This
  /// is the composition edge after `KernelTaskSpace.createProcess` succeeds
  /// and before the process handle or first thread can escape: admission is
  /// atomic, and failure means the caller ends the never-published process.
  // Invariant: `process` is the task space's pinned state and `tasks` its
  // pinned task space.
  @_semantics("tarwin.context.sleepable")
  public mutating func admitCreated(
    process: UnsafeMutablePointer<ProcessCallState>,
    tasks: UnsafeMutablePointer<KernelTaskSpace>, initialMemoryFootprint: UInt64 = 0
  ) -> Result<LifecycleProcessToken, LifecycleAdmissionFailure> {
    guard let standing = unsafe tasks.pointee.standing(of: process) else {
      return .failure(.noStanding)
    }
    let map = unsafe process.pointee.initialMap
    var memoryFootprint = initialMemoryFootprint
    if let map {
      // Image loading happened before the process existed, so no footprint
      // report could yet name a lifecycle record. Read the memory term under
      // the memory lock at the creation edge; later reports then arrive as
      // deltas of a live record rather than being reconstructed indirectly.
      guard
        let current = unsafe memory.pointee.serialized({
          unsafe memory.pointee.footprintBytes(ofAddressSpace: map)
        }),
        let bytes = current
      else { return .failure(.invalidAddressSpace) }
      memoryFootprint = bytes
    }
    // A repeated admission must not resize the live process's charge before
    // the duplicate edge reports that it owns the record. Admission is a
    // pre-escape creation edge, so this exact koid index check is the duplicate
    // the caller can legally observe; `admit` remains the serialization point
    // for any internal race.
    gate.lock()
    let alreadyAdmitted = index.find(unsafe process.pointee.koid) != nil
    gate.unlock()
    if alreadyAdmitted { return .failure(.duplicate) }

    // The image's memory, the fixed lifecycle registration that will track
    // it and the process-key backing admitted at creation all have a cost
    // before admission. That backing term is immutable object membership
    // state carried by the process key: the fixed task-space registration
    // plus the image's exact thread/handle arrays. This edge therefore needs
    // no side table or scan of task-space storage to recover either width.
    let backingFootprint = unsafe process.pointee.member.fixedFootprint
    let initialTotal = Self.footprintTotal(
      memory: memoryFootprint, external: 0,
      kernel: Self.kernelMemory(backingFootprint: backingFootprint))
    if initialTotal != 0 {
      let charged = unsafe tasks.pointee.setFootprint(of: process, to: initialTotal)
      guard charged else { return .failure(.jobMemoryLimit) }
    }
    let admission = unsafe admit(
      koid: process.pointee.koid, process: process, map: map,
      standing: standing, memoryFootprint: memoryFootprint,
      backingFootprint: backingFootprint)
    if case .failure(let failure) = admission, failure != .duplicate, initialTotal != 0 {
      // Admission failure rolls back only the image and lifecycle-registration
      // terms. The backing registration and arrays still exist while the
      // never-published process awaits its required teardown, so the member
      // cannot shrink below the immutable charge the tree admitted; teardown's
      // detach reverses that term exactly once. A duplicate race owns the
      // whole idempotent charge and must keep it.
      _ = unsafe tasks.pointee.setFootprint(of: process, to: backingFootprint)
    }
    return admission
  }

  /// Resolve the live generation `koid` names. The result is a token, so a
  /// later operation cannot act on a recycled slot merely because the koid
  /// lookup happened first.
  @_semantics("tarwin.context.any")
  public mutating func token(forKoid koid: UInt64) -> LifecycleProcessToken? {
    gate.lock()
    defer { gate.unlock() }
    guard let slot = index.find(koid) else { return nil }
    let token = unsafe LifecycleProcessToken(
      slot: slot, generation: records[slot].generation)
    guard isLive(token) else { return nil }
    return token
  }

  // Invariant: `process` is one of the task space's pinned process states.
  @_semantics("tarwin.context.any")
  public mutating func token(
    ofProcess process: UnsafeMutablePointer<ProcessCallState>
  ) -> LifecycleProcessToken? {
    unsafe token(forKoid: process.pointee.koid)
  }

  /// Apply the current standing after a task-space kick to this generation.
  /// The kick itself may collapse or arrive late: the standing is level
  /// state, so it is reread inside the publication turn rather than copied
  /// through the caller's possibly older snapshot.
  // Invariant: `process` and `tasks` are the pinned objects of the task space.
  @_semantics("tarwin.context.sleepable")
  public mutating func synchronizeStanding(
    of process: UnsafeMutablePointer<ProcessCallState>,
    tasks: UnsafeMutablePointer<KernelTaskSpace>
  ) -> LifecycleStandingApplication? {
    guard let token = unsafe token(ofProcess: process) else { return nil }
    return unsafe applyCurrentStanding(of: token, process: process, tasks: tasks)
  }

  /// Append one standing synchronization under `gate`. The chain is FIFO so
  /// a kick rearmed by the work the worker is currently applying cannot pass
  /// processes that were already waiting when the bounded pass began.
  // Invariant: `slot` is a live record and `gate` is held.
  @_semantics("tarwin.context.any")
  mutating func queueStandingLocked(slot: Int) {
    unsafe records[slot].standingQueued = true
    unsafe records[slot].nextStanding = -1
    if standingTail == -1 {
      standingHead = slot
    } else {
      unsafe records[standingTail].nextStanding = slot
    }
    standingTail = slot
  }

  /// Queue one standing synchronization for `process`. Callable from the
  /// task space's any-context kick path: it takes only the registry spin
  /// lock, costs a koid-index lookup, allocates nothing and collapses repeated
  /// kicks for one process. The worker must later call a bounded drain.
  // Invariant: `process` is one of the task space's pinned process states.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func queueStandingSync(
    for process: UnsafeMutablePointer<ProcessCallState>
  ) -> Bool {
    let koid = unsafe process.pointee.koid
    gate.lock()
    defer { gate.unlock() }
    guard let slot = index.find(koid), unsafe records[slot].state == LifecycleProcessRecord.live
    else { return false }
    if !(unsafe records[slot].standingQueued) {
      queueStandingLocked(slot: slot)
    }
    return true
  }

  /// Pop one queued standing synchronization. The chain is slot-owned: a
  /// stale entry left by teardown either names no live process or harmlessly
  /// rereads the next occupant's current standing, so no removal scan is ever
  /// needed when a process dies.
  @_semantics("tarwin.context.any")
  mutating func takeStandingKick()
    -> (token: LifecycleProcessToken, process: UnsafeMutablePointer<ProcessCallState>, koid: UInt64)?
  {
    gate.lock()
    while standingHead != -1 {
      let slot = standingHead
      standingHead = unsafe records[slot].nextStanding
      if standingHead == -1 { standingTail = -1 }
      let live = unsafe records[slot].state == LifecycleProcessRecord.live
      unsafe records[slot].standingQueued = false
      unsafe records[slot].nextStanding = -1
      guard live else { continue }
      let generation = unsafe records[slot].generation
      let koid = unsafe records[slot].koid
      let address = unsafe records[slot].process
      gate.unlock()
      guard address != 0,
        let process = unsafe UnsafeMutablePointer<ProcessCallState>(bitPattern: address)
      else { return nil }
      return unsafe (LifecycleProcessToken(slot: slot, generation: generation), process, koid)
    }
    gate.unlock()
    return nil
  }

  /// Queue a job-footprint refusal for the exact generation whose accounting
  /// failed. The worker retries current accounting before terminating, so
  /// collapsing repeated refusals cannot drop enforcement.
  @_semantics("tarwin.context.any")
  mutating func queueFootprintViolation(slot: Int, generation: UInt32) {
    gate.lock()
    defer { gate.unlock() }
    guard unsafe records[slot].state == LifecycleProcessRecord.live,
      unsafe records[slot].generation == generation
    else { return }
    // A preserved chain entry may still carry the prior occupant's generation.
    // Reusing that entry for the live generation is exact: the dead occupant
    // no longer needs enforcement, and either ordering with the pop retains
    // precisely one queued current-generation violation.
    if !(unsafe records[slot].footprintViolationQueued) {
      unsafe records[slot].footprintViolationQueued = true
      unsafe records[slot].nextFootprintViolation = -1
      if footprintViolationTail == -1 {
        footprintViolationHead = slot
      } else {
        unsafe records[footprintViolationTail].nextFootprintViolation = slot
      }
      footprintViolationTail = slot
    }
    unsafe records[slot].footprintViolationGeneration = generation
  }

  /// Pop one queued job-footprint refusal. A stale entry whose generation no
  /// longer matches is discarded in constant time; it can never terminate the
  /// next occupant of the recycled slot.
  @_semantics("tarwin.context.any")
  mutating func takeFootprintViolation()
    -> (token: LifecycleProcessToken, process: UnsafeMutablePointer<ProcessCallState>, koid: UInt64, footprint: UInt64)?
  {
    gate.lock()
    while footprintViolationHead != -1 {
      let slot = footprintViolationHead
      footprintViolationHead = unsafe records[slot].nextFootprintViolation
      if footprintViolationHead == -1 { footprintViolationTail = -1 }
      let expected = unsafe records[slot].footprintViolationGeneration
      unsafe records[slot].footprintViolationQueued = false
      unsafe records[slot].footprintViolationGeneration = 0
      unsafe records[slot].nextFootprintViolation = -1
      let live = unsafe records[slot].state == LifecycleProcessRecord.live
      let generation = unsafe records[slot].generation
      let address = unsafe records[slot].process
      guard live, generation == expected, address != 0 else { continue }
      let koid = unsafe records[slot].koid
      let footprint = unsafe records[slot].footprint
      gate.unlock()
      guard let process = unsafe UnsafeMutablePointer<ProcessCallState>(bitPattern: address)
      else { return nil }
      return unsafe (LifecycleProcessToken(slot: slot, generation: generation), process, koid, footprint)
    }
    gate.unlock()
    return nil
  }

  /// Queue address-space release retry work for the exact generation that
  /// still owns an unqueued map. True means that ownership state still exists;
  /// false means completion, successful queueing, recycling or staleness has
  /// made retry work unnecessary. The chain is FIFO so one repeatedly refused
  /// process cannot jump ahead of another process's pending teardown.
  @_semantics("tarwin.context.any")
  @discardableResult
  mutating func queueMemoryReleaseRetry(slot: Int, generation: UInt32) -> Bool {
    gate.lock()
    defer { gate.unlock() }
    let state = unsafe records[slot].state
    guard (state == LifecycleProcessRecord.live || state == LifecycleProcessRecord.retired),
      unsafe records[slot].generation == generation,
      unsafe records[slot].hasMap,
      !(unsafe records[slot].memoryReleaseQueued)
    else { return false }
    // A preserved chain entry may still carry a prior occupant's generation.
    // Reusing it for the live generation is exact: the prior occupant's edge
    // is already satisfied or impossible, while this generation still owns
    // the map and must not lose its only retry evidence.
    if !(unsafe records[slot].memoryReleaseRetryQueued) {
      unsafe records[slot].memoryReleaseRetryQueued = true
      unsafe records[slot].nextMemoryReleaseRetry = -1
      if memoryReleaseRetryTail == -1 {
        memoryReleaseRetryHead = slot
      } else {
        unsafe records[memoryReleaseRetryTail].nextMemoryReleaseRetry = slot
      }
      memoryReleaseRetryTail = slot
    }
    unsafe records[slot].memoryReleaseRetryGeneration = generation
    return true
  }

  /// Pop one entry of the detached retry batch. Stale entries are discarded
  /// in constant time; a live or retired entry is valid only for the exact
  /// generation whose map still has no queued memory-manager teardown.
  @_semantics("tarwin.context.any")
  mutating func takeMemoryReleaseRetry(batchHead: inout Int) -> LifecycleProcessToken? {
    gate.lock()
    while batchHead != -1 {
      let slot = batchHead
      batchHead = unsafe records[slot].nextMemoryReleaseRetry
      let expected = unsafe records[slot].memoryReleaseRetryGeneration
      unsafe records[slot].memoryReleaseRetryQueued = false
      unsafe records[slot].memoryReleaseRetryGeneration = 0
      unsafe records[slot].nextMemoryReleaseRetry = -1
      let state = unsafe records[slot].state
      let generation = unsafe records[slot].generation
      let hasMap = unsafe records[slot].hasMap
      let teardownQueued = unsafe records[slot].memoryReleaseQueued
      let pending = (state == LifecycleProcessRecord.live || state == LifecycleProcessRecord.retired)
        && generation == expected
        && hasMap
        && !teardownQueued
      guard pending else { continue }
      gate.unlock()
      return LifecycleProcessToken(slot: slot, generation: generation)
    }
    gate.unlock()
    return nil
  }

  /// Drain at most `maximum` memory-release retries. The present chain is
  /// detached before any retry runs, so a refused edge requeued for a later
  /// round cannot be retried again inside the same bounded pass or starve
  /// another process already queued behind it. Entries beyond the caller's
  /// bound are put back ahead of newly queued work in constant time.
  @_semantics("tarwin.context.any")
  @discardableResult
  mutating func drainMemoryReleaseRetries(
    maximum: Int,
    injectingRetry retry: ((LifecycleProcessToken) -> Bool)? = nil
  ) -> LifecycleMemoryReleaseDrain {
    var result = LifecycleMemoryReleaseDrain()
    gate.lock()
    var batchHead = memoryReleaseRetryHead
    let batchTail = memoryReleaseRetryTail
    memoryReleaseRetryHead = -1
    memoryReleaseRetryTail = -1
    gate.unlock()

    while result.popped < maximum {
      guard let token = takeMemoryReleaseRetry(batchHead: &batchHead) else { break }
      result.popped += 1
      let accepted: Bool
      if let retry {
        accepted = retry(token)
      } else {
        accepted = releaseMemory(of: token, queueRetryOnFailure: false)
      }
      if accepted {
        result.releaseQueued += 1
      } else if queueMemoryReleaseRetry(slot: token.slot, generation: token.generation) {
        result.stillPending += 1
      }
    }

    if batchHead != -1 {
      gate.lock()
      unsafe records[batchTail].nextMemoryReleaseRetry = memoryReleaseRetryHead
      memoryReleaseRetryHead = batchHead
      if memoryReleaseRetryTail == -1 { memoryReleaseRetryTail = batchTail }
      gate.unlock()
    }
    result.remaining = hasMemoryReleaseRetries()
    return result
  }

  /// The production retry edge. A refusal inside this drain does not queue
  /// itself recursively: the drain owns requeueing after it knows whether the
  /// exact generation still has unqueued map ownership.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func drainMemoryReleaseRetries(maximum: Int) -> LifecycleMemoryReleaseDrain {
    drainMemoryReleaseRetries(maximum: maximum, injectingRetry: nil)
  }

  @_semantics("tarwin.context.any")
  func hasMemoryReleaseRetries() -> Bool {
    gate.lock()
    defer { gate.unlock() }
    return memoryReleaseRetryHead != -1
  }

  /// Whether any retired process generation still owns address-space memory.
  /// This is separate from the retry chain: a successfully queued teardown is
  /// exact pending lifecycle work until the memory manager's completion edge.
  @_semantics("tarwin.context.any")
  func hasMemoryTeardowns() -> Bool {
    gate.lock()
    defer { gate.unlock() }
    return retiredMemoryTeardowns != 0
  }

  /// Pop one termination-publication entry. The slot cannot have been
  /// recycled while queued, so its koid is still the exact dead process's
  /// identity. Publication is infallible level-state removal, but the fixed
  /// record remains owned by the dead generation until the consumer has
  /// returned from that removal.
  @_semantics("tarwin.context.any")
  mutating func takeTermination() -> (koid: UInt64, token: LifecycleProcessToken)? {
    gate.lock()
    while terminationHead != -1 {
      let slot = terminationHead
      terminationHead = unsafe records[slot].nextTermination
      if terminationHead == -1 { terminationTail = -1 }
      guard unsafe records[slot].terminationQueued else { continue }
      let koid = unsafe records[slot].koid
      let generation = unsafe records[slot].generation
      // Keep the publication bit set until `finishTerminationPublication`:
      // it is the fixed record's ownership proof while the consumer runs, so
      // a concurrent memory completion cannot recycle the slot underneath the
      // death notice. Only the chain link is finished here.
      unsafe records[slot].nextTermination = -1
      gate.unlock()
      return (koid, LifecycleProcessToken(slot: slot, generation: generation))
    }
    gate.unlock()
    return nil
  }

  @_semantics("tarwin.context.any")
  func hasTerminations() -> Bool {
    gate.lock()
    defer { gate.unlock() }
    return terminationHead != -1
  }

  /// Finish the fixed record after its death removal has been published.
  /// Recycling is deliberately separate from `takeTermination`: the slot must
  /// remain owned by the dead generation across the consumer call, or another
  /// processor could admit a new process into it before policy removal became
  /// visible.
  @_semantics("tarwin.context.any")
  mutating func finishTerminationPublication(_ token: LifecycleProcessToken) {
    gate.lock()
    guard unsafe records[token.slot].generation == token.generation,
      unsafe records[token.slot].state == LifecycleProcessRecord.retired,
      unsafe records[token.slot].terminationQueued
    else {
      gate.unlock()
      return
    }
    unsafe records[token.slot].terminationQueued = false
    let pressureDone = unsafe records[token.slot].pressureRetired
    let hasMemoryMap = unsafe records[token.slot].hasMap
    if pressureDone && !hasMemoryMap { recycleLocked(token.slot) }
    gate.unlock()
  }

  /// Queue exactly one death-publication notice while `gate` is held. This is
  /// not level state like a standing kick: it is the single terminal fact of
  /// the process generation, so it cannot be collapsed or replaced.
  // Invariant: `slot` is a live record whose accepted retirement is unique.
  @_semantics("tarwin.context.any")
  private mutating func queueTerminationLocked(slot: Int) {
    guard !(unsafe records[slot].terminationQueued) else { return }
    unsafe records[slot].terminationQueued = true
    unsafe records[slot].nextTermination = -1
    if terminationTail == -1 {
      terminationHead = slot
    } else {
      unsafe records[terminationTail].nextTermination = slot
    }
    terminationTail = slot
  }

  @_semantics("tarwin.context.any")
  func hasFootprintViolations() -> Bool {
    gate.lock()
    defer { gate.unlock() }
    return footprintViolationHead != -1
  }

  @_semantics("tarwin.context.any")
  func hasStandingKicks() -> Bool {
    gate.lock()
    defer { gate.unlock() }
    return standingHead != -1
  }

  /// Publish tarwin-mm's footprint term for the address space it names. The
  /// generationed address-space name resolves through the AVL index, never a
  /// scan. tarwin-mm calls this with its memory lock held, so this method only
  /// stores the number and answers the publication its caller performs next;
  /// job accounting itself is updated here through the task space's own lock,
  /// never under the registry lock. The accounting half runs inside the object
  /// space's read epoch so termination cannot recycle the process slot beneath
  /// it.
  // Invariant: `tasks` is the kernel's pinned task space.
  @_semantics("tarwin.context.any")
  public mutating func memoryFootprintChanged<M: CallMachine>(
    slot memorySlot: Int, addressSpace: UInt64, bytes: UInt64,
    tasks: UnsafeMutablePointer<KernelTaskSpace>, machine: M
  ) -> LifecycleFootprintApplication? {
    unsafe memoryFootprintChanged(
      slot: memorySlot, addressSpace: addressSpace, bytes: bytes, tasks: tasks,
      machine: machine, observingAccounting: nil)
  }

  // Invariant: `tasks` is the kernel's pinned task space and `machine.cpuSlot`
  // is the current CPU's epoch-reader slot.
  @_semantics("tarwin.context.any")
  mutating func memoryFootprintChanged<M: CallMachine>(
    slot memorySlot: Int, addressSpace: UInt64, bytes: UInt64,
    tasks: UnsafeMutablePointer<KernelTaskSpace>, machine: M,
    observingAccounting: (() -> Void)?
  ) -> LifecycleFootprintApplication? {
    gate.lock()
    guard let slot = addressIndex.find(addressSpace),
      unsafe records[slot].state == LifecycleProcessRecord.live,
      unsafe records[slot].map == addressSpace
    else {
      gate.unlock()
      return nil
    }
    let firstSlot = unsafe records[slot].memorySlot
    let slotMatched = firstSlot == -1 || firstSlot == memorySlot
    if firstSlot == -1 { unsafe records[slot].memorySlot = memorySlot }
    if slotMatched {
      unsafe records[slot].memoryFootprint = bytes
      unsafe records[slot].footprintPublication &+= 1
    }
    let memoryBytes = unsafe records[slot].memoryFootprint
    let externalBytes = unsafe records[slot].externalFootprint
    let backingBytes = unsafe records[slot].backingFootprint
    let total = Self.footprintTotal(
      memory: memoryBytes, external: externalBytes,
      kernel: Self.kernelMemory(backingFootprint: backingBytes))
    unsafe records[slot].footprint = total
    let koid = unsafe records[slot].koid
    let pressureToken = unsafe records[slot].pressure
    let processAddress = unsafe records[slot].process
    let generation = unsafe records[slot].generation
    gate.unlock()

    var pressureApplied = false
    var jobAccountingApplied = false
    if slotMatched {
      if let pressureToken {
        pressureApplied = unsafe pressure.pointee.setFootprint(pressureToken, to: total)
      }
      jobAccountingApplied = unsafe setJobFootprintInEpoch(
        token: LifecycleProcessToken(slot: slot, generation: generation),
        processAddress: processAddress, total: total, tasks: tasks, machine: machine,
        observingAccounting: observingAccounting)
      if !jobAccountingApplied { queueFootprintViolation(slot: slot, generation: generation) }
    }
    return LifecycleFootprintApplication(
      process: koid, memoryBytes: memoryBytes, externalBytes: externalBytes,
      totalBytes: total, pressureApplied: pressureApplied,
      jobAccountingApplied: jobAccountingApplied, memorySlotMatched: slotMatched)
  }

  /// Publish the aggregate of the footprint terms tarwin-mm does not own:
  /// GPU memory and kernel memory charged to the process (Tarwin §13.13).
  /// The external owners keep their own per-kind totals and hand their sum
  /// here; lifecycle composition owns the addition and both downstream
  /// publications. Job accounting runs inside the same object-space read-epoch
  /// identity barrier as a memory report.
  // Invariant: `tasks` is the kernel's pinned task space.
  @_semantics("tarwin.context.any")
  public mutating func setExternalFootprint<M: CallMachine>(
    of token: LifecycleProcessToken, to bytes: UInt64,
    tasks: UnsafeMutablePointer<KernelTaskSpace>, machine: M
  ) -> LifecycleFootprintApplication? {
    unsafe setExternalFootprint(
      of: token, to: bytes, tasks: tasks, machine: machine, observingAccounting: nil)
  }

  // Invariant: `tasks` is the kernel's pinned task space and `machine.cpuSlot`
  // is the current CPU's epoch-reader slot.
  @_semantics("tarwin.context.any")
  mutating func setExternalFootprint<M: CallMachine>(
    of token: LifecycleProcessToken, to bytes: UInt64,
    tasks: UnsafeMutablePointer<KernelTaskSpace>, machine: M,
    observingAccounting: (() -> Void)?
  ) -> LifecycleFootprintApplication? {
    gate.lock()
    guard isLive(token) else { gate.unlock(); return nil }
    let slot = token.slot
    unsafe records[slot].externalFootprint = bytes
    unsafe records[slot].footprintPublication &+= 1
    let memoryBytes = unsafe records[slot].memoryFootprint
    let backingBytes = unsafe records[slot].backingFootprint
    let total = Self.footprintTotal(
      memory: memoryBytes, external: bytes,
      kernel: Self.kernelMemory(backingFootprint: backingBytes))
    unsafe records[slot].footprint = total
    let koid = unsafe records[slot].koid
    let pressureToken = unsafe records[slot].pressure
    let processAddress = unsafe records[slot].process
    gate.unlock()

    var pressureApplied = false
    if let pressureToken {
      pressureApplied = unsafe pressure.pointee.setFootprint(pressureToken, to: total)
    }
    let jobAccountingApplied = unsafe setJobFootprintInEpoch(
      token: token, processAddress: processAddress, total: total, tasks: tasks,
      machine: machine, observingAccounting: observingAccounting)
    if !jobAccountingApplied {
      queueFootprintViolation(slot: slot, generation: token.generation)
    }
    return LifecycleFootprintApplication(
      process: koid, memoryBytes: memoryBytes, externalBytes: bytes, totalBytes: total,
      pressureApplied: pressureApplied, jobAccountingApplied: jobAccountingApplied,
      memorySlotMatched: true)
  }

  // Invariant: `process` and `tasks` are the pinned objects of the task space.
  @_semantics("tarwin.context.any")
  public mutating func externalFootprintChanged<M: CallMachine>(
    of process: UnsafeMutablePointer<ProcessCallState>, to bytes: UInt64,
    tasks: UnsafeMutablePointer<KernelTaskSpace>, machine: M
  ) -> LifecycleFootprintApplication? {
    guard let token = unsafe token(ofProcess: process) else { return nil }
    return unsafe setExternalFootprint(of: token, to: bytes, tasks: tasks, machine: machine)
  }

  @_semantics("tarwin.context.any")
  private func noteLifecycleChange() {
    _ = lifecycleChanges.wrappingAddSeqCst(1)
    _ = unsafe backend.wake(wordAddress: lifecycleChanges.waitQueueAddress, count: UInt32.max)
  }

  /// Move the record's address node out of the footprint-report index and
  /// into the teardown-completion index. Under `gate`; false leaves every
  /// index as it was, except that a retired record does not re-enter the
  /// live footprint-report index.
  // Invariant: The record has `map` and is not already queued.
  @_semantics("tarwin.context.any")
  private mutating func moveAddressNodeToTeardownLocked(
    slot: Int, map: UInt64, memorySlot: Int
  ) -> Bool {
    guard unsafe records[slot].addressIndexState == LifecycleProcessRecord.addressMap
    else { return false }
    _ = addressIndex.remove(slot)
    unsafe addressNodes[slot].map = 0
    unsafe memorySlotNodes[slot].map = UInt64(memorySlot)
    guard memorySlotIndex.insert(slot) else {
      unsafe memorySlotNodes[slot].map = 0
      if unsafe records[slot].state == LifecycleProcessRecord.live {
        unsafe addressNodes[slot].map = map
        _ = addressIndex.insert(slot)
      } else {
        unsafe records[slot].addressIndexState = LifecycleProcessRecord.addressNone
      }
      return false
    }
    unsafe records[slot].addressIndexState = LifecycleProcessRecord.addressMemorySlot
    return true
  }

  /// Queue exactly one address-space teardown for this generation. The live
  /// memory-manager slot is proved before the release is queued, and the
  /// record keeps that slot in a second AVL index until the memory manager's
  /// completion comes back. Repeated termination callbacks and stale tokens
  /// cannot release a later process's address space. A retired generation may
  /// retry this edge after a refusal; retirement pins the record rather than
  /// reattributing or recycling its still-owned address space. When
  /// `queueRetryOnFailure` is true, a refusal after ownership was proved joins
  /// the bounded retry chain instead of becoming unaccounted pending work.
  @_semantics("tarwin.context.any")
  @discardableResult
  mutating func releaseMemory(
    of token: LifecycleProcessToken, queueRetryOnFailure: Bool
  ) -> Bool {
    gate.lock()
    guard isRegistered(token), unsafe records[token.slot].hasMap,
      !(unsafe records[token.slot].memoryReleaseQueued)
    else { gate.unlock(); return false }
    let map = unsafe records[token.slot].map
    gate.unlock()

    guard let memorySlot = unsafe memory.pointee.slot(ofAddressSpace: map) else {
      if queueRetryOnFailure {
        queueMemoryReleaseRetry(slot: token.slot, generation: token.generation)
      }
      return false
    }
    gate.lock()
    guard isRegistered(token), unsafe records[token.slot].hasMap,
      !(unsafe records[token.slot].memoryReleaseQueued),
      unsafe records[token.slot].map == map
    else {
      gate.unlock()
      if queueRetryOnFailure {
        queueMemoryReleaseRetry(slot: token.slot, generation: token.generation)
      }
      return false
    }
    var indexed = false
    switch unsafe records[token.slot].addressIndexState {
    case LifecycleProcessRecord.addressMap:
      indexed = moveAddressNodeToTeardownLocked(slot: token.slot, map: map, memorySlot: memorySlot)
    case LifecycleProcessRecord.addressNone:
      // Retirement after a refused release has already removed the live-map
      // index. A retry still owns the same map in the record, so it inserts
      // only the teardown-completion half.
      unsafe memorySlotNodes[token.slot].map = UInt64(memorySlot)
      indexed = memorySlotIndex.insert(token.slot)
      if indexed {
        unsafe records[token.slot].addressIndexState = LifecycleProcessRecord.addressMemorySlot
      } else {
        unsafe memorySlotNodes[token.slot].map = 0
      }
    default:
      break
    }
    guard indexed
    else {
      gate.unlock()
      if queueRetryOnFailure {
        queueMemoryReleaseRetry(slot: token.slot, generation: token.generation)
      }
      return false
    }
    unsafe records[token.slot].memorySlot = memorySlot
    unsafe records[token.slot].memoryReleaseQueued = true
    gate.unlock()

    if unsafe memory.pointee.releaseAddressSpace(map) { return true }

    // The slot was proved live immediately above, so a refusal is an
    // inconsistent memory-manager edge rather than a successful release.
    // Back the index transition out; a concurrent retirement may already be
    // waiting on the bit, so it must be cleared even when the process is no
    // longer live. If recycling beat this rollback there is nothing to repair.
    gate.lock()
    if unsafe records[token.slot].generation == token.generation,
      unsafe records[token.slot].memoryReleaseQueued,
      unsafe records[token.slot].addressIndexState == LifecycleProcessRecord.addressMemorySlot
    {
      _ = memorySlotIndex.remove(token.slot)
      unsafe memorySlotNodes[token.slot].map = 0
      unsafe records[token.slot].memoryReleaseQueued = false
      if unsafe records[token.slot].state == LifecycleProcessRecord.live {
        unsafe addressNodes[token.slot].map = map
        _ = addressIndex.insert(token.slot)
        unsafe records[token.slot].addressIndexState = LifecycleProcessRecord.addressMap
      } else {
        unsafe records[token.slot].addressIndexState = LifecycleProcessRecord.addressNone
      }
    }
    gate.unlock()
    if queueRetryOnFailure {
      queueMemoryReleaseRetry(slot: token.slot, generation: token.generation)
    }
    return false
  }

  /// Queue exactly one address-space teardown and, if that edge refuses before
  /// entering the memory manager, leave exact retry work for the lifecycle
  /// worker. Successful queueing never joins the retry chain: completion then
  /// arrives through `addressSpaceReleased` instead.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func releaseMemory(of token: LifecycleProcessToken) -> Bool {
    releaseMemory(of: token, queueRetryOnFailure: true)
  }

  /// The live generation and task-space process `koid` names. This proof is
  /// meaningful only inside the object space's read epoch: the epoch keeps
  /// the fixed process slot from being recycled if termination finishes
  /// concurrently, while the lifecycle gate proves that recycling has not
  /// already happened. `terminateForMemory` composes exactly those two edges;
  /// no caller may use the bare process address after leaving the epoch.
  @_semantics("tarwin.context.any")
  private func terminationTarget(
    forKoid koid: UInt64
  ) -> (token: LifecycleProcessToken, process: UnsafeMutablePointer<ProcessCallState>)? {
    gate.lock()
    guard let slot = index.find(koid), unsafe records[slot].state == LifecycleProcessRecord.live
    else { gate.unlock(); return nil }
    let generation = unsafe records[slot].generation
    let address = unsafe records[slot].process
    gate.unlock()
    guard address != 0, let process = unsafe UnsafeMutablePointer<ProcessCallState>(bitPattern: address)
    else { return nil }
    return unsafe (LifecycleProcessToken(slot: slot, generation: generation), process)
  }

  /// Jetsam attribution plus the exact generation token the host waits on.
  /// Lookup and the task-space termination attempt run in one object-space
  /// read epoch. If the process exits first, its fixed slot can be retired but
  /// cannot be recycled beneath this attempt; `terminate` then loses the
  /// first-claimant race instead of hitting a later occupant (Tarwin §11.5).
  // Invariant: `tasks` is the kernel's pinned task space and `machine.cpuSlot`
  // is the current CPU's epoch-reader slot.
  @_semantics("tarwin.context.any")
  func terminateForMemoryWithToken<M: CallMachine>(
    _ koid: UInt64, reason: JetsamReason, tasks: UnsafeMutablePointer<KernelTaskSpace>, machine: M
  ) -> (accepted: Bool, token: LifecycleProcessToken)? {
    let space = unsafe tasks.pointee.space
    return unsafe space.pointee.reclaimer.domain.withRead(slot: machine.cpuSlot) { () -> (accepted: Bool, token: LifecycleProcessToken)? in
      guard let target = unsafe terminationTarget(forKoid: koid) else { return nil }
      let accepted = unsafe tasks.pointee.terminate(
        target.process, cause: TaskExit(.outOfMemory, code: Int64(reason.rawValue)), machine: machine)
      return (accepted: accepted, token: unsafe target.token)
    }
  }

  /// Jetsam bridge: prove the koid names a live process in this generation,
  /// then terminate exactly that process generation as `outOfMemory` (Tarwin
  /// §11.5). False when the process is already exiting or retired.
  // Invariant: `tasks` is the kernel's pinned task space.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func terminateForMemory<M: CallMachine>(
    _ koid: UInt64, reason: JetsamReason, tasks: UnsafeMutablePointer<KernelTaskSpace>, machine: M
  ) -> Bool {
    guard let outcome = unsafe terminateForMemoryWithToken(
      koid, reason: reason, tasks: tasks, machine: machine)
    else { return false }
    return outcome.accepted
  }

  /// Whether pressure retirement has completed for this exact generation.
  /// A generation mismatch is complete: the slot has already been recycled.
  // Invariant: The token range-checks before the pinned pool is read.
  @_semantics("tarwin.context.any")
  func retirementCompleteLocked(_ token: LifecycleProcessToken) -> Bool {
    let count = unsafe records.count
    guard token.slot >= 0, token.slot < count else { return true }
    guard unsafe records[token.slot].generation == token.generation else { return true }
    return unsafe records[token.slot].pressureRetired
  }

  /// Whether the exact generation's pressure retirement and queued memory
  /// teardown have both completed.
  // Invariant: The token range-checks before the pinned pool is read.
  @_semantics("tarwin.context.any")
  func memoryTeardownCompleteLocked(_ token: LifecycleProcessToken) -> Bool {
    let count = unsafe records.count
    guard token.slot >= 0, token.slot < count else { return true }
    guard unsafe records[token.slot].generation == token.generation else { return true }
    // Owning a map means teardown is incomplete until the memory manager's
    // completion clears that ownership. In particular, a release that could
    // not even be queued (`memoryReleaseQueued == false`) is still pending
    // work, never a completed teardown.
    return unsafe records[token.slot].pressureRetired && !(unsafe records[token.slot].hasMap)
  }

  @_semantics("tarwin.context.any")
  public mutating func memoryTeardownComplete(of token: LifecycleProcessToken) -> Bool {
    gate.lock()
    defer { gate.unlock() }
    return memoryTeardownCompleteLocked(token)
  }

  /// Sleep until the process whose termination was accepted has finished
  /// lifecycle retirement. The generation word is read before the condition,
  /// so a completion between the two makes the wait word stale and cannot be
  /// slept through.
  @_semantics("tarwin.context.sleepable")
  public mutating func waitForRetirement(of token: LifecycleProcessToken) {
    while true {
      let seen = lifecycleChanges.loadSeqCst()
      gate.lock()
      let complete = retirementCompleteLocked(token)
      gate.unlock()
      if complete { return }
      _ = unsafe backend.wait64(wordAddress: lifecycleChanges.waitQueueAddress, expected: seen)
    }
  }

  /// Sleep until both retirement and the exact address-space teardown of this
  /// generation have completed. Callers that own the memory-settle edge run
  /// that settle before waiting here.
  @_semantics("tarwin.context.sleepable")
  public mutating func waitForMemoryTeardown(of token: LifecycleProcessToken) {
    while true {
      let seen = lifecycleChanges.loadSeqCst()
      gate.lock()
      let complete = memoryTeardownCompleteLocked(token)
      gate.unlock()
      if complete { return }
      _ = unsafe backend.wait64(wordAddress: lifecycleChanges.waitQueueAddress, expected: seen)
    }
  }

  /// The memory manager completed the teardown of its address-space slot.
  /// The completion index resolves the lifecycle record in O(log processes);
  /// no process scan is ever needed. True when the completion belonged to a
  /// lifecycle record. A completion for a still-live record only clears the
  /// memory half; retirement finishes the record. One for a retired record
  /// whose pressure edge is done recycles the fixed slot here.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func addressSpaceReleased(slot memorySlot: Int) -> Bool {
    guard memorySlot >= 0 else { return false }
    gate.lock()
    guard let slot = memorySlotIndex.find(UInt64(memorySlot)) else {
      gate.unlock()
      return false
    }
    _ = memorySlotIndex.remove(slot)
    unsafe memorySlotNodes[slot].map = 0
    unsafe records[slot].addressIndexState = LifecycleProcessRecord.addressNone
    unsafe records[slot].memoryReleaseQueued = false
    if unsafe records[slot].memoryTeardownPending {
      unsafe records[slot].memoryTeardownPending = false
      retiredMemoryTeardowns -= 1
    }
    unsafe records[slot].hasMap = false
    unsafe records[slot].map = 0
    let retiredState = unsafe records[slot].state == LifecycleProcessRecord.retired
    let pressureDone = unsafe records[slot].pressureRetired
    let terminationDone = !(unsafe records[slot].terminationQueued)
    let recycle = retiredState && pressureDone && terminationDone
    if recycle { recycleLocked(slot) }
    gate.unlock()
    noteLifecycleChange()
    return true
  }

  /// Retire pressure membership exactly once, then recycle the record when
  /// the memory-teardown half is also done. This is called after the task
  /// layer's §11.5 handle/observer/job ordering; memory release is separately
  /// queued by `releaseMemory` or `terminated`. The record stays in retired
  /// state while a queued address-space teardown is outstanding, so a jetsam
  /// host can prove the memory is gone rather than merely queued.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func retire(_ token: LifecycleProcessToken) -> Bool {
    gate.lock()
    guard isLive(token) else { gate.unlock(); return false }
    let slot = token.slot
    unsafe records[slot].state = LifecycleProcessRecord.retired
    // Death ends the process association of its image tables. Their pinned
    // backing remains owned by the image/memory composition until teardown,
    // but no trap, unwind or dynamic-registration lookup may use process
    // identity after the first death claimant has won.
    unsafe records[slot].imageTables = 0
    unsafe records[slot].imageTableExclusion = 0
    if unsafe records[slot].hasMap {
      // Count the dead process's memory ownership before the retired state
      // can become visible to a completion on another processor. Completion
      // before retirement carries no count; retirement then observes hasMap
      // already false and remains balanced exactly.
      unsafe records[slot].memoryTeardownPending = true
      retiredMemoryTeardowns += 1
    }
    queueTerminationLocked(slot: slot)
    let pressureToken = unsafe records[slot].pressure
    gate.unlock()
    if let pressureToken { _ = unsafe pressure.pointee.retire(pressureToken) }
    gate.lock()
    guard unsafe records[slot].generation == token.generation else { gate.unlock(); return true }
    unsafe records[slot].pressureRetired = true
    let hasMemoryMap = unsafe records[slot].hasMap
    let terminationQueued = unsafe records[slot].terminationQueued
    if !hasMemoryMap && !terminationQueued { recycleLocked(slot) }
    gate.unlock()
    liveCount.wrappingSubtract(1, ordering: .releasing)
    noteLifecycleChange()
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
    if live {
      // Termination is the first death-claimant edge. End image-table
      // composition before memory teardown starts so a concurrent dynamic
      // registration cannot enter a process whose death has already been
      // accepted; the backing owner can still withdraw exact registrations
      // directly while teardown completes.
      unsafe records[token.slot].imageTables = 0
      unsafe records[token.slot].imageTableExclusion = 0
    }
    gate.unlock()
    guard live else { return false }
    if hasMap { _ = releaseMemory(of: token) }
    return retire(token)
  }

  /// The `CallMachine.terminated(process:)` edge for a composed kernel. The
  /// task layer calls it only after handles are closed, observers have been
  /// notified and job accounting has been updated; this method then performs
  /// the two lifecycle-owned exactly-once edges, memory release and pressure
  /// retirement. False means the process was never admitted (or a duplicate
  /// termination already performed them); a composition must not fall back to
  /// a second unconditional address-space release for an admitted process.
  // Invariant: `process` is one of the task space's pinned process states.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func terminated(
    process: UnsafeMutablePointer<ProcessCallState>
  ) -> Bool {
    guard let token = unsafe token(ofProcess: process) else { return false }
    return terminated(token)
  }

  /// Drain at most `maximum` exact death publications. This is the one edge
  /// that removes scheduler/I/O policy for a dead process: termination only
  /// queues the fixed record's notice, while the single lifecycle worker
  /// publishes removal after every standing application it had already begun.
  /// That ordering closes the recycle race without scanning or retaining a
  /// tombstone for a koid that can never be reused.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func drainTerminations<Consumer: LifecyclePolicyConsumer & ~Copyable>(
    maximum: Int, consumer: inout Consumer
  ) -> LifecycleTerminationDrain {
    var result = LifecycleTerminationDrain()
    while result.popped < maximum {
      guard let termination = takeTermination() else { break }
      result.popped += 1
      consumer.remove(process: termination.koid)
      finishTerminationPublication(termination.token)
    }
    result.remaining = hasTerminations()
    return result
  }

  /// Turn a terminal job standing into the first claimant's death
  /// attribution. `Job.kill` itself only changes the tree and kicks members;
  /// the lifecycle worker is the bounded composition edge that accepts the
  /// process termination as `.jobKilled`. If exit, a direct kill, a crash or
  /// jetsam won first, the task space refuses this claimant and its existing
  /// attribution remains authoritative.
  // Invariant: `tasks` is the kernel's pinned task space and `machine.cpuSlot`
  // is the current CPU's epoch-reader slot.
  @_semantics("tarwin.context.any")
  @discardableResult
  mutating func terminateForTerminalStanding<M: CallMachine>(
    _ application: LifecycleStandingApplication, token: LifecycleProcessToken,
    tasks: UnsafeMutablePointer<KernelTaskSpace>, machine: M
  ) -> Bool {
    guard application.current.gate == .terminate else { return false }
    // The generation proof under `gate` ends when the gate is released, so
    // the attribution attempt runs inside one object-space read epoch exactly
    // like the jetsam edge: a concurrent exit can retire the fixed slot but
    // cannot recycle it beneath this attempt, and `terminate` then loses the
    // first-claimant race on the still-unrecycled slot rather than killing a
    // later occupant (TA-020).
    let space = unsafe tasks.pointee.space
    return unsafe space.pointee.reclaimer.domain.withRead(slot: machine.cpuSlot) { () -> Bool in
      gate.lock()
      guard isLive(token) else { gate.unlock(); return false }
      let address = unsafe records[token.slot].process
      gate.unlock()
      guard address != 0,
        let process = unsafe UnsafeMutablePointer<ProcessCallState>(bitPattern: address)
      else { return false }
      return unsafe tasks.pointee.terminate(
        process, cause: TaskExit(.jobKilled, code: 0), machine: machine)
    }
  }

  /// Drain standing synchronizations, invoking `publish` for each application
  /// before terminal attribution is accepted. The publication therefore never
  /// uses a process pointer after termination can release its object
  /// reference.
  // Invariant: `tasks` is the kernel's pinned task space.
  @_semantics("tarwin.context.sleepable")
  @discardableResult
  mutating func drainStandingKicks<M: CallMachine>(
    tasks: UnsafeMutablePointer<KernelTaskSpace>, maximum: Int, machine: M,
    publish: (LifecycleStandingApplication) -> Void
  ) -> LifecycleStandingDrain {
    var result = LifecycleStandingDrain()
    while result.popped < maximum {
      guard let kick = unsafe takeStandingKick() else { break }
      result.popped += 1
      guard let application = unsafe applyCurrentStandingInEpoch(
        of: kick.token, process: kick.process, tasks: tasks, machine: machine)
      else {
        result.missing += 1
        continue
      }
      result.applied += 1
      publish(application)
      if unsafe terminateForTerminalStanding(
        application, token: kick.token, tasks: tasks, machine: machine)
      {
        result.terminationRequested += 1
      }
    }
    result.remaining = hasStandingKicks()
    return result
  }

  /// Drain at most `maximum` queued standing synchronizations without a
  /// policy listener. The bound is explicit because the worker often runs
  /// beneath a memory or scheduler deadline; every unpopped process remains
  /// queued and no kick is lost. Dead entries cost one constant-time pop each
  /// and are not counted in the caller's live-work bound.
  // Invariant: `tasks` is the kernel's pinned task space.
  @_semantics("tarwin.context.sleepable")
  @discardableResult
  public mutating func drainStandingKicks<M: CallMachine>(
    tasks: UnsafeMutablePointer<KernelTaskSpace>, maximum: Int, machine: M
  ) -> LifecycleStandingDrain {
    unsafe drainStandingKicks(tasks: tasks, maximum: maximum, machine: machine) { _ in }
  }

  /// Drain at most `maximum` queued job-footprint refusals. The worker first
  /// retries accounting for the process's current footprint: the refusal may
  /// have been resolved by the footprint shrinking or by another process
  /// leaving the job. If the exact current footprint still cannot enter job
  /// accounting, the process is terminated as a footprint-limit jetsam (Tarwin
  /// §§11.1, 13.10). A stale generation is only discarded; it can never kill a
  /// recycled slot's next process.
  // Invariant: `tasks` is the kernel's pinned task space.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func drainFootprintViolations<M: CallMachine>(
    tasks: UnsafeMutablePointer<KernelTaskSpace>, maximum: Int, machine: M
  ) -> LifecycleFootprintViolationDrain {
    unsafe drainFootprintViolations(
      tasks: tasks, maximum: maximum, machine: machine, observingAccounting: nil)
  }

  // Invariant: `tasks` is the kernel's pinned task space and `machine.cpuSlot`
  // is the current CPU's epoch-reader slot. The accounting observer is test
  // instrumentation for the exact instant before the post-accounting currency
  // check; production passes nil through the public entry point.
  @_semantics("tarwin.context.any")
  mutating func drainFootprintViolations<M: CallMachine>(
    tasks: UnsafeMutablePointer<KernelTaskSpace>, maximum: Int, machine: M,
    observingAccounting: (() -> Void)?
  ) -> LifecycleFootprintViolationDrain {
    var result = LifecycleFootprintViolationDrain()
    while result.popped < maximum {
      guard let violation = unsafe takeFootprintViolation() else { break }
      let violationToken = unsafe violation.token
      let violationProcess = unsafe violation.process
      let violationKoid = unsafe violation.koid
      result.popped += 1
      let space = unsafe tasks.pointee.space
      let accounting: LifecycleFootprintAccountingOutcome? = unsafe space.pointee.reclaimer.domain
        .withRead(slot: machine.cpuSlot) { () -> LifecycleFootprintAccountingOutcome? in
          gate.lock()
          guard isLive(violationToken),
            unsafe records[violationToken.slot].process == UInt(bitPattern: violationProcess)
          else {
            gate.unlock()
            return nil
          }
          let total = unsafe records[violationToken.slot].footprint
          let publication = unsafe records[violationToken.slot].footprintPublication
          gate.unlock()
          let accepted = unsafe tasks.pointee.setFootprint(of: violationProcess, to: total)
          observingAccounting?()
          gate.lock()
          let stillLive = isLive(violationToken)
          let current = unsafe records[violationToken.slot].footprintPublication == publication
          gate.unlock()
          guard stillLive else {
            return LifecycleFootprintAccountingOutcome(kind: .missing, accepted: accepted)
          }
          guard current else {
            return LifecycleFootprintAccountingOutcome(kind: .superseded, accepted: accepted)
          }
          return LifecycleFootprintAccountingOutcome(kind: .accounted, accepted: accepted)
        }
      guard let accounting else {
        result.missing += 1
        continue
      }
      switch accounting.kind {
      case .accounted where accounting.accepted:
        result.resolved += 1
      case .accounted:
        if unsafe terminateForMemory(
          violationKoid, reason: .footprintLimit, tasks: tasks, machine: machine)
        {
          result.terminationRequested += 1
        } else {
          result.missing += 1
        }
      case .superseded:
        // A footprint report is level state. When another publication passed
        // this retry while its job-accounting edge was in flight, the popped
        // entry no longer represents the process's current footprint. Requeue
        // one enforcement edge for the newest composition rather than letting
        // either acceptance or refusal of the older level decide death.
        queueFootprintViolation(slot: violationToken.slot, generation: violationToken.generation)
        result.superseded += 1
      case .missing:
        result.missing += 1
      }
    }
    result.remaining = hasFootprintViolations()
    return result
  }
}
