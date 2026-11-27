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
  /// The last total footprint published to pressure and job accounting:
  /// memory plus the non-memory terms, saturated at `UInt64.max`.
  var footprint: UInt64 = 0
  /// tarwin-mm's term of `footprint` (resident private plus compressed at
  /// compressed size). GPU and kernel-memory terms together are the external
  /// term below (Tarwin §13.13).
  var memoryFootprint: UInt64 = 0
  var externalFootprint: UInt64 = 0
  /// The memory-manager slot the first footprint report proved for this
  /// address space. Later reports from another slot are ignored as stale.
  var memorySlot = -1
  var standing: ProcessStanding? = nil
  /// Standing kicks are level state, not events: one queued bit per record
  /// collapses any number of kicks because the worker rereads the current
  /// standing when it runs. The intrusive chain needs no allocation.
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
  public var remaining = false

  public init() {}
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
  let gate = KernelSpinLock()
  private let memoryTurn: KCore.KernelMutex<Lock>
  var index: IntrusiveTree<LifecycleProcessRecord>
  var addressIndex: IntrusiveTree<LifecycleAddressNode>
  private var freeHead = -1
  var standingHead = -1
  var footprintViolationHead = -1
  private let liveCount = Atomic<Int>(0)

  /// `memory`, `pressure`, `records` and `addressNodes` are pinned for the
  /// kernel's life; the node buffers are initialized empty, have equal counts
  /// and are used by nothing else.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init?(
    memory: UnsafeMutablePointer<KernelMemorySpace<Lock>>,
    pressure: UnsafeMutablePointer<KernelMemoryPressure<Lock>>,
    records: UnsafeMutableBufferPointer<LifecycleProcessRecord>,
    addressNodes: UnsafeMutableBufferPointer<LifecycleAddressNode>, backend: Lock
  ) {
    guard !records.isEmpty, records.count == addressNodes.count,
      let tree = unsafe IntrusiveTree(nodes: records),
      let addresses = unsafe IntrusiveTree(nodes: addressNodes)
    else { return nil }
    unsafe self.memory = memory
    unsafe self.pressure = pressure
    unsafe self.records = records
    unsafe self.addressNodes = addressNodes
    memoryTurn = KCore.KernelMutex(backend: backend)
    index = tree
    addressIndex = addresses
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

  /// Under `gate`; remove the record from the AVL index and recycle its slot.
  @_semantics("tarwin.context.any")
  mutating func recycleLocked(_ slot: Int) {
    _ = index.remove(slot)
    if unsafe records[slot].hasMap {
      _ = addressIndex.remove(slot)
      unsafe addressNodes[slot].map = 0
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
    unsafe records[slot].state = LifecycleProcessRecord.free
    unsafe records[slot].koid = 0
    unsafe records[slot].process = 0
    unsafe records[slot].map = 0
    unsafe records[slot].hasMap = false
    unsafe records[slot].memoryReleaseQueued = false
    unsafe records[slot].pressure = nil
    unsafe records[slot].footprint = 0
    unsafe records[slot].memoryFootprint = 0
    unsafe records[slot].externalFootprint = 0
    unsafe records[slot].memorySlot = -1
    unsafe records[slot].standing = nil
    unsafe records[slot].standingQueued = standingQueued
    unsafe records[slot].nextStanding = nextStanding
    unsafe records[slot].footprintViolationQueued = footprintViolationQueued
    unsafe records[slot].footprintViolationGeneration = footprintViolationGeneration
    unsafe records[slot].nextFootprintViolation = nextFootprintViolation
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
    unsafe records[slot].footprint = footprint
    unsafe records[slot].memoryFootprint = footprint
    unsafe records[slot].externalFootprint = 0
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
    }
    let generation = unsafe records[slot].generation
    gate.unlock()

    guard let pressureToken = unsafe pressure.pointee.admit(koid: koid, band: standing.jetsamBand, bytes: footprint)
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

  /// The total footprint cannot wrap: a process at the representable ceiling
  /// remains there rather than becoming small again.
  @_semantics("tarwin.context.any")
  private static func footprintTotal(memory: UInt64, external: UInt64) -> UInt64 {
    let added = memory.addingReportingOverflow(external)
    return added.overflow ? .max : added.partialValue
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
    return unsafe admit(
      koid: process.pointee.koid, process: process, map: map,
      standing: standing, footprint: memoryFootprint)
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

  /// Read the current standing after a task-space kick and apply it to this
  /// generation. The kick itself may collapse or arrive late: the standing is
  /// level state, so rereading it is exact.
  // Invariant: `process` and `tasks` are the pinned objects of the task space.
  @_semantics("tarwin.context.sleepable")
  public mutating func synchronizeStanding(
    of process: UnsafeMutablePointer<ProcessCallState>,
    tasks: UnsafeMutablePointer<KernelTaskSpace>
  ) -> LifecycleStandingApplication? {
    guard let token = unsafe token(ofProcess: process),
      let standing = unsafe tasks.pointee.standing(of: process)
    else { return nil }
    return applyStanding(standing, of: token)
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
      unsafe records[slot].standingQueued = true
      unsafe records[slot].nextStanding = standingHead
      standingHead = slot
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
      unsafe records[slot].nextFootprintViolation = footprintViolationHead
      footprintViolationHead = slot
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
  /// never under the registry lock.
  // Invariant: `tasks` is the kernel's pinned task space.
  @_semantics("tarwin.context.any")
  public mutating func memoryFootprintChanged(
    slot memorySlot: Int, addressSpace: UInt64, bytes: UInt64,
    tasks: UnsafeMutablePointer<KernelTaskSpace>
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
    if slotMatched { unsafe records[slot].memoryFootprint = bytes }
    let memoryBytes = unsafe records[slot].memoryFootprint
    let externalBytes = unsafe records[slot].externalFootprint
    let total = Self.footprintTotal(memory: memoryBytes, external: externalBytes)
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
      if processAddress != 0,
        let process = unsafe UnsafeMutablePointer<ProcessCallState>(bitPattern: processAddress)
      {
        jobAccountingApplied = unsafe tasks.pointee.setFootprint(of: process, to: total)
      }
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
  /// publications.
  // Invariant: `tasks` is the kernel's pinned task space.
  @_semantics("tarwin.context.any")
  public mutating func setExternalFootprint(
    of token: LifecycleProcessToken, to bytes: UInt64,
    tasks: UnsafeMutablePointer<KernelTaskSpace>
  ) -> LifecycleFootprintApplication? {
    gate.lock()
    guard isLive(token) else { gate.unlock(); return nil }
    let slot = token.slot
    unsafe records[slot].externalFootprint = bytes
    let memoryBytes = unsafe records[slot].memoryFootprint
    let total = Self.footprintTotal(memory: memoryBytes, external: bytes)
    unsafe records[slot].footprint = total
    let koid = unsafe records[slot].koid
    let pressureToken = unsafe records[slot].pressure
    let processAddress = unsafe records[slot].process
    gate.unlock()

    var pressureApplied = false
    if let pressureToken {
      pressureApplied = unsafe pressure.pointee.setFootprint(pressureToken, to: total)
    }
    var jobAccountingApplied = false
    if processAddress != 0,
      let process = unsafe UnsafeMutablePointer<ProcessCallState>(bitPattern: processAddress)
    {
      jobAccountingApplied = unsafe tasks.pointee.setFootprint(of: process, to: total)
    }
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
  public mutating func externalFootprintChanged(
    of process: UnsafeMutablePointer<ProcessCallState>, to bytes: UInt64,
    tasks: UnsafeMutablePointer<KernelTaskSpace>
  ) -> LifecycleFootprintApplication? {
    guard let token = unsafe token(ofProcess: process) else { return nil }
    return unsafe setExternalFootprint(of: token, to: bytes, tasks: tasks)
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

  /// Drain at most `maximum` queued standing synchronizations. The bound is
  /// explicit because the worker often runs beneath a memory or scheduler
  /// deadline; every unpopped process remains queued and no kick is lost.
  /// Dead entries cost one constant-time pop each and are not counted in the
  /// caller's live-work bound.
  // Invariant: `tasks` is the kernel's pinned task space.
  @_semantics("tarwin.context.sleepable")
  @discardableResult
  public mutating func drainStandingKicks(
    tasks: UnsafeMutablePointer<KernelTaskSpace>, maximum: Int
  ) -> LifecycleStandingDrain {
    var result = LifecycleStandingDrain()
    while result.popped < maximum {
      guard let kick = unsafe takeStandingKick() else { break }
      result.popped += 1
      guard let standing = unsafe tasks.pointee.standing(of: kick.process) else {
        result.missing += 1
        continue
      }
      if unsafe applyStanding(standing, of: kick.token) != nil {
        result.applied += 1
      } else {
        result.missing += 1
      }
    }
    result.remaining = hasStandingKicks()
    return result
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
    var result = LifecycleFootprintViolationDrain()
    while result.popped < maximum {
      guard let violation = unsafe takeFootprintViolation() else { break }
      result.popped += 1
      gate.lock()
      let live = unsafe isLive(violation.token)
      let currentFootprint = live ? unsafe records[violation.token.slot].footprint : 0
      gate.unlock()
      guard live else {
        result.missing += 1
        continue
      }
      if unsafe tasks.pointee.setFootprint(of: violation.process, to: currentFootprint) {
        result.resolved += 1
      } else if unsafe terminateForMemory(
        violation.koid, reason: .footprintLimit, tasks: tasks, machine: machine)
      {
        result.terminationRequested += 1
      } else {
        result.missing += 1
      }
    }
    result.remaining = hasFootprintViolations()
    return result
  }
}
