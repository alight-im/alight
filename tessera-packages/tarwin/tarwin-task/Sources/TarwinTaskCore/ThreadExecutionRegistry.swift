/// Exact identity of one execution-slot occupant. The object layer's thread
/// identifier is stable input, but slot reuse makes the identifier alone an
/// insufficient proof for deferred teardown or kill delivery. The generation
/// is incremented before a slot is reused; when it is exhausted the slot is
/// retired permanently rather than making an old token valid again.
public struct ThreadExecutionToken: Equatable, Sendable {
  public let id: UInt64
  public let generation: UInt32

  public init?(id: UInt64, generation: UInt32) {
    guard id != 0, generation != 0 else { return nil }
    self.id = id
    self.generation = generation
  }
}

/// Execution state owned by the thread registry. `suspended` means the thread
/// has never run, `running` means user execution or a kernel boundary may be
/// in flight, `stopping` means kill authority has been accepted but the safe
/// point has not completed, and `ended` means execution is terminal while the
/// slot still waits for machine-resource teardown and retirement.
public enum ThreadExecutionPhase: UInt8, Equatable, Sendable {
  case suspended
  case running
  case stopping
  case ended
}

/// The user-visible execution state of LibTessera `ThreadInfo`. Internal
/// stopping ownership is deliberately not a fifth state: until the safe point
/// ends execution the thread still reports the runnable or blocked state it
/// had when kill authority was accepted. Suspended means the created-not-yet
/// started state; there is no user-visible suspended-after-start state in the
/// thread API.
public enum ThreadExecutionVisibleState: UInt8, Equatable, Sendable {
  case created = 0
  case running = 1
  case blocked = 2
  case terminated = 3
}

/// First exact end claimant for an execution slot. A thread that is killed
/// while still suspended never runs; a launch rollback uses
/// `discardedBeforeStart` instead because no kill authority was exercised.
public enum ThreadExecutionEndCause: UInt8, Equatable, Sendable {
  case exited
  case killed
  case killedBeforeStart
  case processTerminationRequested
  case discardedBeforeStart
  /// An exception handler chose to terminate the faulting thread while that
  /// thread was already stopped at its synchronous trap boundary. This is not
  /// voluntary exit and not process death authority; if it removes the last
  /// live member, process termination still derives as `.lastThreadExited`.
  /// The case is appended so existing end-cause raw values remain stable.
  case exceptionTerminated
}

public enum ThreadAdmissionOutcome: Equatable, Sendable {
  case admitted(ThreadExecutionToken)
  case invalidThread
  case invalidQoS
  case inconsistentMachineState
  case duplicateIdentifier
  case capacityExhausted
}

public enum ThreadStartOutcome: Equatable, Sendable {
  case started(MachineContextRestoreContract)
  case invalidToken
  case badState
}

public enum ThreadStopRequestOutcome: Equatable, Sendable {
  /// Kill authority was accepted for a running thread. The architecture or
  /// scheduler now owes exactly one safe-point completion.
  case stopRequested
  /// The thread was still suspended, so kill authority ended it without any
  /// user instruction executing.
  case stoppedBeforeStart(processEmpty: Bool)
  /// The running thread was already committed to an architecture-approved
  /// user-return safe point, so kill authority could end it immediately.
  case stoppedAtSafePoint(processEmpty: Bool)
  case alreadyStopping
  case alreadyEnded
  case invalidToken
}

public enum ThreadEndOutcome: Equatable, Sendable {
  case ended(processEmpty: Bool)
  case invalidToken
  case badState
  case alreadyStopping
  case alreadyEnded
}

/// Thermal-pressure revocation of one generation's deadline reservation.
/// `noReservation` and `badState` are distinct because their callers differ:
/// the first means the thread is simply not a realtime thread, the second
/// means kill/end authority has already ended its future scheduling domain
/// and the execution-end edge owns the release.
public enum ThreadRealtimeRevocationOutcome: Equatable, Sendable {
  case revoked(reservationPpb: UInt64)
  case invalidToken
  case noReservation
  case badState
}

/// Result of replacing the architectural thread pointer for one exact live
/// generation. `unownedAddress` means the memory owner could not prove the
/// replacement control-block extent valid user data; `invalidAddress` means
/// the value is structurally impossible for this thread's geometry before
/// memory ownership is even consulted.
public enum ThreadPointerReplacementOutcome: Equatable, Sendable {
  case replaced
  case invalidToken
  case badState
  case invalidAddress
  case unownedAddress
}

/// Observable state of one exact token. This is a snapshot for diagnostics
/// and tests; the registry remains authoritative and the token plus generation
/// must be validated again by every mutation.
public struct ThreadExecutionSnapshot: Equatable, Sendable {
  public let token: ThreadExecutionToken
  public let phase: ThreadExecutionPhase
  public let endCause: ThreadExecutionEndCause?
  public let isa: TaskISA
  public let threadPointer: UInt64
  /// Terminal code recorded by the thread-end edge. Live threads read as
  /// zero, matching object information before termination; a voluntary exit
  /// stores its exact caller-supplied code, while kill, exception-directed
  /// termination and creation rollback store zero because no user exit ran.
  public let exitCode: Int64
  /// Exact execution truth for `ThreadInfo.state`. This is derived from the
  /// generationed registry state rather than a parallel user-info copy that
  /// could diverge at a kill, wake or retirement edge.
  public let visibleState: ThreadExecutionVisibleState
  /// The QoS class last requested for this thread. Values are LibTessera's
  /// zero-through-five classes; ceiling and realtime entitlement enforcement
  /// remain with the job and object owners.
  public let requestedQoS: UInt8
  /// CPU nanoseconds charged to this exact execution generation. Charging is
  /// cumulative, monotonic and fail-closed on overflow; the scheduler must
  /// charge an execution boundary before the generation ends.
  public let cpuTime: UInt64
  /// Relative priority and requested slice last accepted for this exact
  /// execution generation. They are ordinary thread scheduling policy rather
  /// than a deadline reservation: a deadline-class thread may carry them for
  /// the QoS domain it returns to after reservation withdrawal, but they do
  /// not alter deadline accounting. Scheduler virtual-time conversion still
  /// belongs to the scheduler; the embedded contract carries the exact
  /// section 12.2 weight and virtual-slice arithmetic both owners must agree
  /// on before a mutation commits.
  public let scheduling: ThreadSchedulingContract
  /// Deadline reservation currently owned by this exact execution generation,
  /// or nil when it is running only under QoS. Reservation accounting is
  /// released by the same execution-end edge that makes the thread unable to
  /// consume the budget; observing nil on an ended generation therefore means
  /// no live reservation remains, not that none ever existed.
  public let realtime: ThreadRealtimeContract?

  public init(
    token: ThreadExecutionToken, phase: ThreadExecutionPhase,
    endCause: ThreadExecutionEndCause?, isa: TaskISA, threadPointer: UInt64,
    exitCode: Int64, visibleState: ThreadExecutionVisibleState,
    requestedQoS: UInt8, cpuTime: UInt64,
    scheduling: ThreadSchedulingContract = .default,
    realtime: ThreadRealtimeContract? = nil
  ) {
    self.token = token
    self.phase = phase
    self.endCause = endCause
    self.isa = isa
    self.threadPointer = threadPointer
    self.exitCode = exitCode
    self.visibleState = visibleState
    self.requestedQoS = requestedQoS
    self.cpuTime = cpuTime
    self.scheduling = scheduling
    self.realtime = realtime
  }
}

/// Result of requesting termination of every resident thread of the process.
/// The sweep visits each active thread exactly once. Its cost is proportional
/// to the threads it must condemn, never to retired capacity or unrelated
/// processes; process teardown cannot be cheaper than the per-thread stop
/// edges it is required to perform.
public struct ThreadStopSweep: Equatable, Sendable {
  public var visited = 0
  public var stopRequests = 0
  public var stoppedBeforeStart = 0
  /// Running members that were already at an architecture-approved user-return
  /// safe point when the process was condemned. They end in the same sweep
  /// rather than owing a second trip through the scheduler.
  public var stoppedAtSafePoint = 0
  public var alreadyStopping = 0
  public var processEmpty = false

  public init() {}
}

/// Bounded retirement pass over ended threads. `attempted` counts distinct
/// ended slots presented to the teardown closure in this pass. A refusal is
/// rotated behind the other ended slots rather than dropped or allowed to
/// starve them permanently.
public struct ThreadRetirementDrain: Equatable, Sendable {
  public var attempted = 0
  public var retired = 0
  public var refusals = 0
  public var remaining = false

  public init() {}
}

/// What the end cause permits the owner of the user stack and TLS mapping to
/// do before the execution slot retires. Kernel stacks, user shadow stacks,
/// machine contexts and scheduler registrations are always per-thread kernel
/// execution resources and are released at thread end. The user address-space
/// resources obey LibTessera's different rule: a voluntary exit can hand its
/// stack and TLS back to the runtime, while a thread killed without unwinding
/// leaves that memory in place until process teardown destroys the whole
/// address space. Creation rollback is neither case because the thread never
/// became user-visible.
public enum ThreadUserResourceReclaimDisposition: Equatable, Sendable {
  /// Cooperative thread death: runtime-owned stack/TLS teardown may commit
  /// before the execution slot is retired.
  case runtimeReclaimable
  /// Creation rollback after the kernel made resources but before the thread
  /// could be observed. Those resources may be reclaimed immediately because
  /// no user thread ever owned them.
  case creationRollbackReclaimable
  /// Noncooperative death. Individual user-stack/TLS release is deliberately
  /// not attempted; process address-space teardown is the only owner that may
  /// destroy the mapping.
  case retainedUntilProcessTeardown

  public init(endCause: ThreadExecutionEndCause) {
    switch endCause {
    case .exited:
      self = .runtimeReclaimable
    case .discardedBeforeStart:
      self = .creationRollbackReclaimable
    case .killed, .killedBeforeStart, .exceptionTerminated, .processTerminationRequested:
      self = .retainedUntilProcessTeardown
    }
  }

  /// Whether per-thread user-address-space teardown is required before
  /// retirement. Retained memory is not a leak in the kernel ledger: the
  /// process memory-release edge destroys it with the rest of the address
  /// space, exactly as LibTessera specifies for a killed thread.
  public var requiresPerThreadUserRelease: Bool {
    self != .retainedUntilProcessTeardown
  }
}

/// Bounded exact-progress drain over ended threads with resource classes
/// separated. The counts are observable evidence for tests and workers; they
/// are not inputs to the state machine. `retainedUserResources` counts
/// generations whose noncooperative death deliberately skipped per-thread
/// user-memory release before retirement.
public struct ThreadResourceTeardownDrain: Equatable, Sendable {
  public var attempted = 0
  public var retired = 0
  public var refusals = 0
  public var kernelResourceCommits = 0
  public var userResourceCommits = 0
  public var retainedUserResources = 0
  public var remaining = false

  public init() {}
}

public struct ThreadExecutionSlot {
  fileprivate var id: UInt64 = 0
  fileprivate var generation: UInt32 = 1
  fileprivate var live = false
  fileprivate var phase: ThreadExecutionPhase = .ended
  fileprivate var endCause: ThreadExecutionEndCause?
  fileprivate var exitCode: Int64 = 0
  fileprivate var blocked = false
  fileprivate var requestedQoS: UInt8 = 2
  fileprivate var cpuTime: UInt64 = 0
  /// Ordinary section 12.2 scheduling parameters owned by this generation.
  /// Unlike a realtime reservation they carry no job accounting; their exact
  /// mutation still needs generationed execution truth because the scheduler
  /// closes consumed service under the old weight in the same cross-owner
  /// edge.
  fileprivate var scheduling: ThreadSchedulingContract = .default
  /// Deadline reservation owned by this generation. This is execution
  /// lifetime state rather than scheduler placement: the end edge moves its
  /// exact charge into the registry's pending-release total before the slot
  /// can retire or be reused.
  fileprivate var realtime: ThreadRealtimeContract?
  fileprivate var contract: ThreadCreateContract?
  fileprivate var runtime: ThreadRuntimeState?
  /// Channel object identifier of this thread's first synchronous-exception
  /// lane, or zero when no lane is bound. Rights and endpoint lifetime are
  /// validated by the object system; execution ownership erases the lane in
  /// the same edge that ends the thread so a later route can never treat an
  /// ended generation as its fault-handling identity.
  fileprivate var exceptionChannel: UInt64 = 0
  /// Exact resource-teardown progress for this generation. These bits are
  /// meaningful only in the ended state and are reset at admission. They let
  /// a bounded retry skip a class that already committed instead of either
  /// repeating it or hiding a partial teardown by retiring early.
  fileprivate var kernelResourcesReleased = false
  fileprivate var userResourcesReleased = false
  fileprivate var activePrevious = -1
  fileprivate var activeNext = -1
  fileprivate var endedPrevious = -1
  fileprivate var endedNext = -1
  fileprivate var indexLeft = -1
  fileprivate var indexRight = -1
  fileprivate var indexParent = -1
  fileprivate var indexPriority: UInt64 = 0
  fileprivate var nextFree = -1

  public init() {}
}

/// Fixed-capacity execution registry for the simultaneous threads of one
/// process. The caller owns and pins the backing storage, normally as part of
/// the exact per-image backing whose memory is charged before the process can
/// be published. No operation allocates, scans unrelated processes or copies a
/// machine frame through user memory.
///
/// The registry is the exact state machine joining the package's previously
/// separate contracts: admission stores the validated creation geometry and
/// lazy vector state, start composes them with the process launch contract
/// into machine-context restore evidence before the first runnable edge, kill
/// is a first-claimant safe-point state rather than an instant register edit,
/// exit is terminal, and retirement is generationed so stale deferred work
/// cannot mutate a recycled execution slot. Object-handle lifetime remains in
/// tarwin-object; this registry ends when kernel execution resources are
/// torn down, which is the lifetime scheduler and machine code must see.
public struct ProcessThreadRegistry: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<ThreadExecutionSlot>
  private var freeHead = -1
  private var indexRoot = -1
  private var activeHead = -1
  private var activeTail = -1
  private var endedHead = -1
  private var endedTail = -1
  public private(set) var activeCount = 0
  public private(set) var occupiedCount = 0
  public private(set) var endedCount = 0
  /// Aggregate reservation still owned by live or stopping generations plus
  /// aggregate reservation whose generations ended but whose job-side debit
  /// has not yet been composed. Their sum is the registry's exact realtime
  /// liability; keeping both fixed totals lets end edges release without
  /// scanning slots and makes arithmetic overflow impossible to introduce
  /// after admission validation.
  private var outstandingRealtimePpb: UInt64 = 0
  private var pendingRealtimeReleasePpb: UInt64 = 0

  @unsafe public init(storage: UnsafeMutableBufferPointer<ThreadExecutionSlot>) {
    slots = storage
    for index in slots.indices {
      slots[index] = ThreadExecutionSlot()
      slots[index].nextFree = index + 1 == slots.count ? -1 : index + 1
    }
    freeHead = slots.isEmpty ? -1 : 0
  }

  public var capacity: Int { slots.count }

  private static func indexPriority(_ id: UInt64) -> UInt64 {
    var mixed = id &* 0x9E37_79B9_7F4A_7C15
    mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
    mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
    return mixed ^ (mixed >> 31)
  }

  private func index(of id: UInt64) -> Int? {
    guard id != 0 else { return nil }
    var current = indexRoot
    while current != -1 {
      if slots[current].id == id { return current }
      current = id < slots[current].id ? slots[current].indexLeft : slots[current].indexRight
    }
    return nil
  }

  private mutating func rotateUp(_ slot: Int) {
    let parent = slots[slot].indexParent
    guard parent != -1 else {
      indexRoot = slot
      return
    }
    let grandparent = slots[parent].indexParent
    if slots[parent].indexLeft == slot {
      let middle = slots[slot].indexRight
      slots[slot].indexRight = parent
      slots[parent].indexLeft = middle
      if middle != -1 { slots[middle].indexParent = parent }
    } else {
      let middle = slots[slot].indexLeft
      slots[slot].indexLeft = parent
      slots[parent].indexRight = middle
      if middle != -1 { slots[middle].indexParent = parent }
    }
    slots[parent].indexParent = slot
    slots[slot].indexParent = grandparent
    if grandparent == -1 {
      indexRoot = slot
    } else if slots[grandparent].indexLeft == parent {
      slots[grandparent].indexLeft = slot
    } else {
      slots[grandparent].indexRight = slot
    }
  }

  private mutating func insertIndex(_ slot: Int, id: UInt64) {
    slots[slot].indexPriority = Self.indexPriority(id)
    var parent = -1
    var current = indexRoot
    while current != -1 {
      parent = current
      current = id < slots[current].id ? slots[current].indexLeft : slots[current].indexRight
    }
    slots[slot].indexParent = parent
    if parent == -1 {
      indexRoot = slot
    } else if id < slots[parent].id {
      slots[parent].indexLeft = slot
    } else {
      slots[parent].indexRight = slot
    }
    while slots[slot].indexParent != -1,
      slots[slot].indexPriority > slots[slots[slot].indexParent].indexPriority
    {
      rotateUp(slot)
    }
  }

  private mutating func removeIndex(_ slot: Int) {
    while slots[slot].indexLeft != -1 || slots[slot].indexRight != -1 {
      let left = slots[slot].indexLeft
      let right = slots[slot].indexRight
      let child: Int
      if left == -1 {
        child = right
      } else if right == -1 || slots[left].indexPriority >= slots[right].indexPriority {
        child = left
      } else {
        child = right
      }
      rotateUp(child)
    }
    let parent = slots[slot].indexParent
    if parent == -1 {
      if indexRoot == slot { indexRoot = -1 }
    } else if slots[parent].indexLeft == slot {
      slots[parent].indexLeft = -1
    } else {
      slots[parent].indexRight = -1
    }
    slots[slot].indexLeft = -1
    slots[slot].indexRight = -1
    slots[slot].indexParent = -1
    slots[slot].indexPriority = 0
  }

  private mutating func takeFreeSlot() -> Int? {
    let slot = freeHead
    guard slot != -1 else { return nil }
    freeHead = slots[slot].nextFree
    slots[slot].nextFree = -1
    return slot
  }

  private func exactIndex(of token: ThreadExecutionToken) -> Int? {
    guard token.generation != 0, let slot = index(of: token.id), slots[slot].live,
      slots[slot].generation == token.generation
    else { return nil }
    return slot
  }

  private mutating func linkActive(_ slot: Int) {
    slots[slot].activePrevious = activeTail
    slots[slot].activeNext = -1
    if activeTail == -1 {
      activeHead = slot
    } else {
      slots[activeTail].activeNext = slot
    }
    activeTail = slot
  }

  private mutating func unlinkActive(_ slot: Int) {
    let previous = slots[slot].activePrevious
    let next = slots[slot].activeNext
    if previous == -1 {
      if activeHead == slot { activeHead = next }
    } else {
      slots[previous].activeNext = next
    }
    if next == -1 {
      if activeTail == slot { activeTail = previous }
    } else {
      slots[next].activePrevious = previous
    }
    slots[slot].activePrevious = -1
    slots[slot].activeNext = -1
  }

  private mutating func linkEnded(_ slot: Int) {
    slots[slot].endedPrevious = endedTail
    slots[slot].endedNext = -1
    if endedTail == -1 {
      endedHead = slot
    } else {
      slots[endedTail].endedNext = slot
    }
    endedTail = slot
  }

  private mutating func unlinkEnded(_ slot: Int) {
    let previous = slots[slot].endedPrevious
    let next = slots[slot].endedNext
    if previous == -1 {
      if endedHead == slot { endedHead = next }
    } else {
      slots[previous].endedNext = next
    }
    if next == -1 {
      if endedTail == slot { endedTail = previous }
    } else {
      slots[next].endedPrevious = previous
    }
    slots[slot].endedPrevious = -1
    slots[slot].endedNext = -1
  }

  private mutating func rotateEndedHead() {
    let head = endedHead
    guard head != -1, head != endedTail else { return }
    let next = slots[head].endedNext
    endedHead = next
    slots[next].endedPrevious = -1
    slots[head].endedPrevious = endedTail
    slots[endedTail].endedNext = head
    slots[head].endedNext = -1
    endedTail = head
  }

  /// Admit a suspended thread with its machine-state contracts already
  /// validated by their own types. Admission additionally proves that the two
  /// contracts describe the same ISA and thread pointer; otherwise a thread
  /// could enter the registry with lazy-vector state that its creation frame
  /// can never restore. `qos` is the class selected at creation; callers use
  /// the default LibTessera class when the create options inherit one. Job
  /// ceiling and realtime entitlement decisions happen before this edge in
  /// their owning layers, while the registry owns exact later observation.
  /// `scheduling` is the section 12.2 rule 2 creation-time relative priority
  /// and requested slice. Its type is validated by construction, so out-of
  /// range scalar input is refused before this edge rather than inside it;
  /// callers whose creation input does not name either value pass the default
  /// of priority zero with a 3 ms request.
  public mutating func admit(
    id: UInt64, contract: ThreadCreateContract, runtime: ThreadRuntimeState,
    qos: UInt8 = 2, scheduling: ThreadSchedulingContract = .default
  ) -> ThreadAdmissionOutcome {
    guard id != 0 else { return .invalidThread }
    guard qos <= 5 else { return .invalidQoS }
    guard contract.isa == runtime.isa, contract.tcb == runtime.threadPointerValue() else {
      return .inconsistentMachineState
    }
    guard index(of: id) == nil else { return .duplicateIdentifier }
    guard let slot = takeFreeSlot() else { return .capacityExhausted }
    slots[slot].id = id
    slots[slot].live = true
    slots[slot].phase = .suspended
    slots[slot].endCause = nil
    slots[slot].exitCode = 0
    slots[slot].blocked = false
    slots[slot].requestedQoS = qos
    slots[slot].cpuTime = 0
    slots[slot].scheduling = scheduling
    slots[slot].realtime = nil
    // Admission is the birth edge of a new execution generation. Even though
    // normal retirement zeroes the slot, lane identity must be initialized
    // here rather than inherited as an accidental consequence of teardown.
    slots[slot].exceptionChannel = 0
    slots[slot].kernelResourcesReleased = false
    slots[slot].userResourcesReleased = false
    slots[slot].contract = contract
    slots[slot].runtime = runtime
    insertIndex(slot, id: id)
    linkActive(slot)
    activeCount += 1
    occupiedCount += 1
    guard let token = ThreadExecutionToken(id: id, generation: slots[slot].generation) else {
      // A nonzero generation is an initialization invariant. Failing closed
      // here cannot occur on a well-formed registry, but must not manufacture
      // identity if the invariant is broken.
      return .invalidThread
    }
    return .admitted(token)
  }

  /// Make a suspended thread runnable only after proving that the process
  /// launch contract, creation geometry and current runtime state compose
  /// into one valid machine-context restore. ISA or thread-pointer mismatch
  /// therefore leaves the thread suspended instead of becoming an execution
  /// problem discovered after dispatch.
  public mutating func start(
    _ token: ThreadExecutionToken, process: ProcessLaunchContract,
    cpuIsaFeatures: UInt64 = 0
  ) -> ThreadStartOutcome {
    guard let slot = exactIndex(of: token) else { return .invalidToken }
    guard slots[slot].phase == .suspended,
      var contract = slots[slot].contract,
      let runtime = slots[slot].runtime,
      let restore = MachineContextRestoreContract(
        process: process, thread: contract, runtime: runtime,
        cpuIsaFeatures: cpuIsaFeatures),
      contract.start()
    else { return .badState }
    slots[slot].contract = contract
    slots[slot].phase = .running
    return .started(restore)
  }

  /// Resolve the exact resident generation occupying one stable thread-object
  /// identifier. The object owner supplies the identifier only after it has
  /// pinned the corresponding object, so the answer is the generation that
  /// object evidence names at this instant; it is never a capability minted
  /// from a bare user scalar. Lookup uses the registry's intrusive mixed-id
  /// treap and therefore does not scan unrelated resident threads. Nil means
  /// the identifier has no resident execution generation in this process:
  /// either it was never admitted or its ended generation has already been
  /// retired after machine-resource teardown.
  public func token(forObjectID id: UInt64) -> ThreadExecutionToken? {
    guard let slot = index(of: id), slots[slot].live else { return nil }
    return ThreadExecutionToken(id: slots[slot].id, generation: slots[slot].generation)
  }

  public func snapshot(of token: ThreadExecutionToken) -> ThreadExecutionSnapshot? {
    guard let slot = exactIndex(of: token), let contract = slots[slot].contract else { return nil }
    let visibleState: ThreadExecutionVisibleState
    switch slots[slot].phase {
    case .suspended:
      visibleState = .created
    case .running, .stopping:
      visibleState = slots[slot].blocked ? .blocked : .running
    case .ended:
      visibleState = .terminated
    }
    return ThreadExecutionSnapshot(
      token: token, phase: slots[slot].phase, endCause: slots[slot].endCause,
      isa: contract.isa,
      threadPointer: slots[slot].runtime?.threadPointerValue() ?? contract.tcb,
      exitCode: slots[slot].exitCode,
      visibleState: visibleState, requestedQoS: slots[slot].requestedQoS,
      cpuTime: slots[slot].cpuTime, scheduling: slots[slot].scheduling,
      realtime: slots[slot].realtime)
  }

  /// Whether `mappingBase` is the base of this exact generation's immutable
  /// user-stack mapping. The memory owner reports only the guarded mapping's
  /// base for a guard fault; comparing it here, rather than inferring stack
  /// overflow from any nearby guard page, is what distinguishes §11.4 stack
  /// overflow from an ordinary unmapped access in another object's guard.
  /// Nil means the token does not name this exact resident generation.
  public func isUserStackMappingBase(of token: ThreadExecutionToken, mappingBase: UInt64) -> Bool? {
    guard let slot = exactIndex(of: token), let contract = slots[slot].contract else { return nil }
    return contract.userStackBase == mappingBase
  }

  /// Mark the exact generation blocked or runnable at a scheduler wait/wake
  /// boundary. A thread can make that transition only while it is running or
  /// stopping: a created thread has never become runnable, and an ended one
  /// cannot wake. Repeating the current state is refused because it is not a
  /// transition evidence edge.
  @discardableResult
  public mutating func setBlocked(_ blocked: Bool, of token: ThreadExecutionToken) -> Bool {
    guard let slot = exactIndex(of: token),
      slots[slot].phase == .running || slots[slot].phase == .stopping,
      slots[slot].blocked != blocked
    else { return false }
    slots[slot].blocked = blocked
    return true
  }

  /// Replace the requested QoS class while the generation can still execute.
  /// The job ceiling, realtime entitlement and thermal lowering decision are
  /// validated by their policy owners; this registry refuses only structurally
  /// invalid classes and threads whose kill/end edge already makes a new
  /// execution policy meaningless.
  @discardableResult
  public mutating func setRequestedQoS(_ qos: UInt8, of token: ThreadExecutionToken) -> Bool {
    guard qos <= 5, let slot = exactIndex(of: token),
      slots[slot].phase == .suspended || slots[slot].phase == .running
    else { return false }
    slots[slot].requestedQoS = qos
    return true
  }

  /// Reverse a just-installed QoS replacement when the scheduler half of the
  /// cross-owner transaction declines commit. This is exact compensation,
  /// not another semantic policy admission: the generation must still hold
  /// the staged replacement, and the prior value returns bit-for-bit even
  /// when monotonic job-ceiling tightening would refuse that old value as a
  /// new user request.
  @discardableResult
  mutating func rollbackRequestedQoS(
    _ installed: UInt8,
    restoring old: UInt8,
    of token: ThreadExecutionToken
  ) -> Bool {
    guard installed <= 5, old <= 5, let slot = exactIndex(of: token),
      slots[slot].phase == .suspended || slots[slot].phase == .running,
      slots[slot].requestedQoS == installed
    else { return false }
    slots[slot].requestedQoS = old
    return true
  }

  /// Whether this exact generation can accept replacement section 12.2
  /// scheduling parameters. Suspended and running threads both have a future
  /// scheduling domain: suspension is the created-not-started state, not a
  /// stopped-after-start state. Stopping and ended generations are refused
  /// because kill/end authority has already ended every future user-dispatch
  /// edge that could consume the replacement.
  func canInstallScheduling(
    _ contract: ThreadSchedulingContract, of token: ThreadExecutionToken
  ) -> Bool {
    guard let slot = exactIndex(of: token),
      slots[slot].phase == .suspended || slots[slot].phase == .running
    else { return false }
    return true
  }

  /// Install replacement priority/slice execution state after the lifecycle
  /// has validated the exact generation. No job ledger is involved, but the
  /// wider scheduler transaction still owns whether the replacement commits:
  /// the scheduler must close already-consumed virtual service under the old
  /// weight before this execution truth may remain visible.
  @discardableResult
  mutating func installScheduling(
    _ contract: ThreadSchedulingContract, of token: ThreadExecutionToken
  ) -> Bool {
    guard canInstallScheduling(contract, of: token), let slot = exactIndex(of: token)
    else { return false }
    slots[slot].scheduling = contract
    return true
  }

  /// Reverse a just-installed priority/slice replacement when the scheduler
  /// half of the cross-owner transaction declines commit. This is exact
  /// compensation, not a second semantic policy mutation: the generation must
  /// still hold the installed value, and the prior contract returns
  /// bit-for-bit so a refused mutation cannot erase fractional-service
  /// evidence the scheduler closed under the old parameters.
  @discardableResult
  mutating func rollbackSchedulingInstall(
    _ installed: ThreadSchedulingContract,
    restoring old: ThreadSchedulingContract,
    of token: ThreadExecutionToken
  ) -> Bool {
    guard let slot = exactIndex(of: token),
      slots[slot].phase == .suspended || slots[slot].phase == .running,
      slots[slot].scheduling == installed
    else { return false }
    slots[slot].scheduling = old
    return true
  }

  /// Whether this exact generation can accept `contract` as its realtime
  /// execution state. A suspended or running thread can receive a reservation;
  /// stopping and ended generations cannot because kill/end authority has
  /// already ended their future scheduling domain. The arithmetic check uses
  /// the registry's total liability after excluding any reservation being
  /// replaced, so the later install cannot produce unsigned overflow even for
  /// adversarially large caller-pinned backing.
  func canInstallRealtime(_ contract: ThreadRealtimeContract, of token: ThreadExecutionToken) -> Bool {
    guard let slot = exactIndex(of: token),
      slots[slot].phase == .suspended || slots[slot].phase == .running
    else { return false }
    let replacing = slots[slot].realtime?.reservationPpb ?? 0
    guard outstandingRealtimePpb >= replacing else { return false }
    let outstandingWithoutReplacement = outstandingRealtimePpb - replacing
    guard pendingRealtimeReleasePpb <= UInt64.max - outstandingWithoutReplacement
    else { return false }
    let liabilityWithoutReplacement = pendingRealtimeReleasePpb + outstandingWithoutReplacement
    return contract.reservationPpb <= UInt64.max - liabilityWithoutReplacement
  }

  /// Install or replace realtime execution state after the job-side admission
  /// ledger has accepted the corresponding charge. This method deliberately
  /// performs no job accounting itself: the lifecycle composition serializes
  /// the two owners and is the only public installation path. Successful
  /// installation also puts the thread in LibTessera's deadline QoS class in
  /// the same edge, so object information cannot report ordinary QoS for a
  /// thread whose scheduler admission is deadline-class state.
  @discardableResult
  mutating func installRealtime(_ contract: ThreadRealtimeContract, of token: ThreadExecutionToken) -> Bool {
    guard canInstallRealtime(contract, of: token), let slot = exactIndex(of: token)
    else { return false }
    if let old = slots[slot].realtime {
      outstandingRealtimePpb -= old.reservationPpb
    }
    outstandingRealtimePpb += contract.reservationPpb
    slots[slot].realtime = contract
    slots[slot].requestedQoS = 5
    return true
  }

  /// Reverse a just-installed realtime contract after the wider cross-owner
  /// transaction refused before commit. This is compensation, not a semantic
  /// realtime-clearing operation: it requires the exact generation still to
  /// hold `installed`, restores the prior contract bit-for-bit and restores
  /// the QoS word captured before installation. The lifecycle composition is
  /// serialized, so a correct refusal path can always compensate; failure is
  /// registry-integrity evidence rather than user input.
  @discardableResult
  mutating func rollbackRealtimeInstall(
    _ installed: ThreadRealtimeContract,
    restoring old: ThreadRealtimeContract?,
    requestedQoS: UInt8,
    of token: ThreadExecutionToken
  ) -> Bool {
    guard requestedQoS <= 5, let slot = exactIndex(of: token),
      slots[slot].phase == .suspended || slots[slot].phase == .running,
      slots[slot].realtime == installed,
      outstandingRealtimePpb >= installed.reservationPpb
    else { return false }
    var restoredOutstandingPpb = outstandingRealtimePpb - installed.reservationPpb
    if let old {
      guard old.reservationPpb <= UInt64.max - restoredOutstandingPpb else { return false }
      restoredOutstandingPpb += old.reservationPpb
    }
    guard pendingRealtimeReleasePpb <= UInt64.max - restoredOutstandingPpb
    else { return false }
    outstandingRealtimePpb = restoredOutstandingPpb
    slots[slot].realtime = old
    slots[slot].requestedQoS = requestedQoS
    return true
  }

  /// Restore a just-revoked contract after the wider thermal transaction
  /// declined before commit. Like installation rollback this is compensation
  /// rather than a user-visible realtime operation: the exact generation must
  /// still be live, must currently have no reservation, and receives back the
  /// bit-for-bit contract and QoS word captured before revocation.
  @discardableResult
  mutating func restoreRevokedRealtime(
    _ contract: ThreadRealtimeContract,
    requestedQoS: UInt8,
    of token: ThreadExecutionToken
  ) -> Bool {
    guard requestedQoS <= 5, let slot = exactIndex(of: token),
      slots[slot].phase == .suspended || slots[slot].phase == .running,
      slots[slot].realtime == nil,
      pendingRealtimeReleasePpb <= UInt64.max - outstandingRealtimePpb
    else { return false }
    let restoredLiabilityPpb = pendingRealtimeReleasePpb + outstandingRealtimePpb
    guard contract.reservationPpb <= UInt64.max - restoredLiabilityPpb else { return false }
    outstandingRealtimePpb += contract.reservationPpb
    slots[slot].realtime = contract
    slots[slot].requestedQoS = requestedQoS
    return true
  }

  /// Revoke this exact generation's deadline reservation under thermal
  /// pressure. Revocation is not an execution-end edge: the thread keeps its
  /// generation, its machine state and its right to run, but LibTessera
  /// requires that it drop to `UserInteractive` and that object information
  /// report exactly that drop. Removal, the QoS transition and the return of
  /// the exact charge are therefore one serialized edge. The registry
  /// performs no job accounting itself; it subtracts the charge from its
  /// fixed outstanding aggregate and returns it so the lifecycle composition
  /// can debit the job ancestry in the same edge. A stopping or ended
  /// generation is refused because kill/end authority has already ended its
  /// scheduling domain and the end edge owns the release there; a generation
  /// without a reservation has nothing to revoke, which callers must
  /// distinguish from a stale token.
  mutating func revokeRealtime(of token: ThreadExecutionToken) -> ThreadRealtimeRevocationOutcome {
    guard let slot = exactIndex(of: token) else { return .invalidToken }
    guard slots[slot].phase == .suspended || slots[slot].phase == .running
    else { return .badState }
    guard let contract = slots[slot].realtime else { return .noReservation }
    outstandingRealtimePpb -= contract.reservationPpb
    slots[slot].realtime = nil
    // LibTessera's thermal revocation drops the thread to UserInteractive,
    // the highest class that carries no reserved bandwidth. Leaving the
    // deadline class in place would let object information report realtime
    // scheduling that the job and scheduler ledgers no longer admit.
    slots[slot].requestedQoS = 4
    return .revoked(reservationPpb: contract.reservationPpb)
  }

  /// Take the aggregate reservation whose owning generations have ended since
  /// the previous drain. The lifecycle must debit exactly this total from the
  /// process's job in the same serialized end or termination composition.
  mutating func takePendingRealtimeReleasePpb() -> UInt64 {
    let amount = pendingRealtimeReleasePpb
    pendingRealtimeReleasePpb = 0
    return amount
  }

  /// Whether one exact generation can accept a scheduler CPU accounting edge
  /// without changing its counter. Compositions use this as the first half of
  /// a wider all-or-nothing admission: job, process and thread overflow and
  /// state validation all complete before any one of the three is mutated.
  public func canChargeCPU(_ nanoseconds: UInt64, to token: ThreadExecutionToken) -> Bool {
    guard nanoseconds != 0, let slot = exactIndex(of: token),
      slots[slot].phase == .running || slots[slot].phase == .stopping,
      !slots[slot].blocked
    else { return false }
    return nanoseconds <= UInt64.max - slots[slot].cpuTime
  }

  /// Charge CPU nanoseconds to this exact execution generation. Charging is
  /// atomic and monotonic: zero is not an execution boundary, overflow refuses
  /// the whole charge, and ended generations cannot accrue new time. Running
  /// and stopping generations both accept charges because a kill safe point
  /// can itself consume CPU before execution ends. A generation currently
  /// marked blocked cannot simultaneously be consuming CPU; the scheduler
  /// must charge the running boundary before publishing the block edge or
  /// after wake evidence makes it runnable again.
  @discardableResult
  public mutating func chargeCPU(_ nanoseconds: UInt64, to token: ThreadExecutionToken) -> Bool {
    guard nanoseconds != 0, let slot = exactIndex(of: token),
      slots[slot].phase == .running || slots[slot].phase == .stopping,
      !slots[slot].blocked,
      nanoseconds <= UInt64.max - slots[slot].cpuTime
    else { return false }
    slots[slot].cpuTime += nanoseconds
    return true
  }

  /// Install or clear the first exception lane owned by this exact thread
  /// generation. A nonzero channel is only an object identifier here: rights,
  /// endpoint capacity and handler lifetime belong to the object and IPC
  /// owners. Zero clears the lane. The lane may be changed while the thread is
  /// suspended, running or stopping because those states all remain the same
  /// execution generation; once the thread ends this registry erases the lane
  /// itself and later installation is refused.
  @discardableResult
  public mutating func setExceptionChannel(of token: ThreadExecutionToken, to channel: UInt64) -> Bool {
    guard let slot = exactIndex(of: token), slots[slot].phase != .ended else { return false }
    slots[slot].exceptionChannel = channel
    return true
  }

  /// The thread-owned first exception lane for this exact generation, zero
  /// when none is bound. nil means the token is stale or names an ended slot,
  /// which exception routing must distinguish from a live thread that simply
  /// has no lane.
  public func exceptionChannel(of token: ThreadExecutionToken) -> UInt64? {
    guard let slot = exactIndex(of: token), slots[slot].phase != .ended else { return nil }
    return slots[slot].exceptionChannel
  }

  /// Machine-restore evidence for a dispatch of this exact live thread. A
  /// suspended thread has no dispatch evidence because start is the edge that
  /// makes it runnable, a blocked thread is not dispatchable until scheduler
  /// wake evidence clears that state, and an ended thread must never be
  /// restored again.
  public func restoreContract(
    for token: ThreadExecutionToken, process: ProcessLaunchContract,
    cpuIsaFeatures: UInt64 = 0
  ) -> MachineContextRestoreContract? {
    guard let slot = exactIndex(of: token),
      slots[slot].phase == .running || slots[slot].phase == .stopping,
      !slots[slot].blocked,
      let contract = slots[slot].contract,
      let runtime = slots[slot].runtime
    else { return nil }
    return MachineContextRestoreContract(
      process: process, thread: contract, runtime: runtime,
      cpuIsaFeatures: cpuIsaFeatures)
  }

  /// Replace the current architectural thread pointer of one exact running
  /// generation, implementing the execution half of LibTessera
  /// `Thread.setTlsBase`. The caller supplies the memory-owner proof for the
  /// whole replacement control-block extent because this registry owns
  /// geometry and execution lifetime, not mappings. Mutation is atomic:
  /// malformed geometry, missing ownership evidence, blocking, stopping,
  /// suspension, death or a stale token leaves the prior pointer intact.
  /// Replacing with the current pointer is exact success but not a new edge.
  @discardableResult
  public mutating func replaceThreadPointer(
    of token: ThreadExecutionToken, to newValue: UInt64,
    memoryOwnsWritableControlBlock: (UInt64) -> Bool
  ) -> ThreadPointerReplacementOutcome {
    guard let slot = exactIndex(of: token) else { return .invalidToken }
    guard slots[slot].phase == .running, !slots[slot].blocked,
      let contract = slots[slot].contract
    else { return .badState }
    guard contract.validReplacementThreadControlBlock(newValue) else {
      return .invalidAddress
    }
    guard memoryOwnsWritableControlBlock(newValue) else { return .unownedAddress }
    guard var runtime = slots[slot].runtime else { return .badState }
    runtime.installReplacedThreadPointer(newValue)
    slots[slot].runtime = runtime
    return .replaced
  }

  /// Record lazy extended-unit first use only while the thread remains
  /// runnable. First use is a trap-owned transition; an ended thread cannot
  /// acquire new machine state after death.
  public mutating func firstUse(
    _ unit: ExtendedVectorUnit, of token: ThreadExecutionToken
  ) -> ExtendedFirstUse? {
    guard let slot = exactIndex(of: token), slots[slot].phase == .running,
      !slots[slot].blocked,
      var runtime = slots[slot].runtime
    else { return nil }
    let result = runtime.firstUse(unit)
    slots[slot].runtime = runtime
    return result
  }

  /// Whether the exact generation's runtime ownership already contains
  /// `unit`, without changing that ownership. Nil means stale execution
  /// identity; suspension and end do not erase the historical truth because
  /// teardown and trap composition may still need to compare it with
  /// scheduler-owned migration state.
  public func usesExtendedVector(
    _ unit: ExtendedVectorUnit, of token: ThreadExecutionToken
  ) -> Bool? {
    guard let slot = exactIndex(of: token), let runtime = slots[slot].runtime
    else { return nil }
    return runtime.uses(unit)
  }

  private mutating func end(
    _ slot: Int, cause: ThreadExecutionEndCause, exitCode: Int64 = 0
  ) -> Bool {
    guard slots[slot].live, slots[slot].phase != .ended else { return false }
    slots[slot].phase = .ended
    slots[slot].endCause = cause
    slots[slot].exitCode = exitCode
    // Exception-lane ownership follows execution lifetime exactly. The same
    // edge that ends the generation withdraws it as a fault-handling lane;
    // retaining the object identifier until slot retirement would let a route
    // started after death treat the thread as a valid handler owner.
    slots[slot].exceptionChannel = 0
    if let realtime = slots[slot].realtime {
      // Shift this generation's exact charge from outstanding to pending
      // release. Their sum is invariant, so this cannot overflow; the job
      // debit itself is composed by ProcessExecutionLifecycle before the
      // ended slot can retire or its generation be reused.
      outstandingRealtimePpb -= realtime.reservationPpb
      pendingRealtimeReleasePpb += realtime.reservationPpb
      slots[slot].realtime = nil
    }
    unlinkActive(slot)
    linkEnded(slot)
    activeCount -= 1
    endedCount += 1
    return activeCount == 0
  }

  /// The running thread's voluntary terminal exit with its exact caller
  /// supplied code. If kill authority already won the race, the thread
  /// remains in `stopping` and owes the safe-point completion instead;
  /// neither death nor its code is attributed twice or rewritten.
  public mutating func threadExited(_ token: ThreadExecutionToken, code: Int64) -> ThreadEndOutcome {
    guard let slot = exactIndex(of: token) else { return .invalidToken }
    switch slots[slot].phase {
    case .running where !slots[slot].blocked:
      return .ended(processEmpty: end(slot, cause: .exited, exitCode: code))
    case .running:
      return .badState
    case .suspended:
      return .badState
    case .stopping:
      return .alreadyStopping
    case .ended:
      return .alreadyEnded
    }
  }

  /// End the running thread at its synchronous exception boundary after a
  /// handler chose `terminateThread`. Unlike `requestStop`, no future safe
  /// point is owed: the thread is already stopped in the kernel trap path and
  /// cannot execute another user instruction before this mutation. A suspended
  /// thread cannot have produced such a fault, and a thread already stopping
  /// keeps its first kill claimant rather than having the exception rewrite
  /// the end cause.
  public mutating func endAtException(_ token: ThreadExecutionToken) -> ThreadEndOutcome {
    guard let slot = exactIndex(of: token) else { return .invalidToken }
    switch slots[slot].phase {
    case .running where !slots[slot].blocked:
      return .ended(processEmpty: end(slot, cause: .exceptionTerminated))
    case .running:
      return .badState
    case .suspended:
      return .badState
    case .stopping:
      return .alreadyStopping
    case .ended:
      return .alreadyEnded
    }
  }

  /// Accept kill authority for one thread. Running threads finish at their
  /// next safe point unless the architecture or freeze owner proves they are
  /// already committed to one; a still-suspended thread can end immediately
  /// because no user instruction or kernel boundary is in flight.
  public mutating func requestStop(
    _ token: ThreadExecutionToken,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool
  ) -> ThreadStopRequestOutcome {
    guard let slot = exactIndex(of: token) else { return .invalidToken }
    switch slots[slot].phase {
    case .suspended:
      return .stoppedBeforeStart(processEmpty: end(slot, cause: .killedBeforeStart))
    case .running:
      if alreadyAtSafePoint(token) {
        return .stoppedAtSafePoint(processEmpty: end(slot, cause: .killed))
      }
      slots[slot].phase = .stopping
      return .stopRequested
    case .stopping:
      return .alreadyStopping
    case .ended:
      return .alreadyEnded
    }
  }

  /// Accept kill authority with no additional safe-point evidence.
  public mutating func requestStop(_ token: ThreadExecutionToken) -> ThreadStopRequestOutcome {
    requestStop(token, alreadyAtSafePoint: { _ in false })
  }

  /// Complete the architecture/scheduler safe point owed by `requestStop`.
  /// This is the only edge that turns a stopping thread into an ended thread;
  /// the kill request alone never mutates machine context as if execution had
  /// already stopped.
  public mutating func completeStop(_ token: ThreadExecutionToken) -> ThreadEndOutcome {
    guard let slot = exactIndex(of: token) else { return .invalidToken }
    guard slots[slot].phase == .stopping else {
      return slots[slot].phase == .ended ? .alreadyEnded : .badState
    }
    return .ended(processEmpty: end(slot, cause: .killed))
  }

  /// End a never-started thread whose creation is being rolled back. This is
  /// distinct from kill authority and is refused once the thread has run.
  public mutating func discardBeforeStart(_ token: ThreadExecutionToken) -> ThreadEndOutcome {
    guard let slot = exactIndex(of: token) else { return .invalidToken }
    guard slots[slot].phase == .suspended else {
      return slots[slot].phase == .ended ? .alreadyEnded : .badState
    }
    return .ended(processEmpty: end(slot, cause: .discardedBeforeStart))
  }

  /// Condemn every active thread of the process. Suspended members end
  /// immediately, running members enter stopping unless the architecture or
  /// freeze owner proves they are already at a user-return safe point, and
  /// members already stopping keep their first claimant. A thread ended by
  /// the safe-point predicate still uses the process-termination end cause:
  /// the predicate proves location, never a new death claimant.
  public mutating func requestStopAll(
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool
  ) -> ThreadStopSweep {
    var result = ThreadStopSweep()
    var current = activeHead
    while current != -1 {
      let next = slots[current].activeNext
      result.visited += 1
      switch slots[current].phase {
      case .suspended:
        if end(current, cause: .processTerminationRequested) { result.processEmpty = true }
        result.stoppedBeforeStart += 1
      case .running:
        let token = ThreadExecutionToken(id: slots[current].id, generation: slots[current].generation)
        if let token, alreadyAtSafePoint(token) {
          if end(current, cause: .processTerminationRequested) { result.processEmpty = true }
          result.stoppedAtSafePoint += 1
        } else {
          slots[current].phase = .stopping
          result.stopRequests += 1
        }
      case .stopping:
        result.alreadyStopping += 1
      case .ended:
        break
      }
      current = next
    }
    if activeCount == 0 { result.processEmpty = true }
    return result
  }

  /// Condemn every active thread with no additional safe-point evidence.
  public mutating func requestStopAll() -> ThreadStopSweep {
    requestStopAll(alreadyAtSafePoint: { _ in false })
  }

  /// Visit active threads in admission order. The chain is intrusive and
  /// exact, so process freeze/kill work costs the live membership rather
  /// than the registry capacity. Mutating the registry from the closure is
  /// not part of the contract.
  public func forEachActive(_ body: (ThreadExecutionToken) -> Void) {
    var current = activeHead
    while current != -1 {
      if let token = ThreadExecutionToken(id: slots[current].id, generation: slots[current].generation) {
        body(token)
      }
      current = slots[current].activeNext
    }
  }

  /// The oldest ended slot awaiting machine-resource teardown. Returning a
  /// generationed token rather than a slot pointer keeps teardown proof exact
  /// even if the caller interleaves unrelated registry mutations.
  public func nextEndedForTeardown() -> ThreadExecutionToken? {
    guard endedHead != -1 else { return nil }
    return ThreadExecutionToken(id: slots[endedHead].id, generation: slots[endedHead].generation)
  }

  /// Retire one ended slot after its kernel stack, shadow stack, machine
  /// context and scheduler registrations have been torn down. Retirement
  /// removes the identifier index and increments the generation before reuse.
  /// A slot whose token generation is exhausted is never reinserted into the
  /// free chain, matching the fixed-storage fail-closed rule used by lifecycle
  /// process generations.
  @discardableResult
  public mutating func retire(_ token: ThreadExecutionToken) -> Bool {
    guard let slot = exactIndex(of: token), slots[slot].phase == .ended else { return false }
    unlinkEnded(slot)
    removeIndex(slot)
    let generation = slots[slot].generation
    slots[slot] = ThreadExecutionSlot()
    occupiedCount -= 1
    endedCount -= 1
    if generation == .max {
      slots[slot].generation = .max
      slots[slot].nextFree = -1
    } else {
      slots[slot].generation = generation + 1
      slots[slot].nextFree = freeHead
      freeHead = slot
    }
    return true
  }

  /// Drain ended generations with per-resource-class exact progress.
  /// `releaseKernelResources` commits the kernel stack, user shadow stack,
  /// machine context and scheduler registration owned by this generation.
  /// `releaseUserResources` commits only the user stack/TLS resources whose
  /// owner participates in per-thread reclamation. Both closures are atomic
  /// commit edges: false means nothing committed and the operation may be
  /// retried; true means the whole class committed. The registry records each
  /// successful class before moving to the next, so a later refusal never
  /// repeats an already committed release.
  ///
  /// Voluntary exit and never-published creation rollback require the user
  /// resource edge before retirement. Every noncooperative end — kill,
  /// kill-before-start, exception-directed termination and process
  /// termination — deliberately skips that edge. This implements LibTessera's
  /// rule that a killed thread's stack remains until process exit rather than
  /// being reclaimed under a runtime that never unwound it. Process memory
  /// teardown remains the wholesale owner of that retained memory.
  ///
  /// As in `drainEnded`, a slot that cannot complete is rotated behind the
  /// FIFO, at most one attempt is made per resident slot in one serialized
  /// pass, and the closures must not mutate this registry.
  @discardableResult
  public mutating func drainEndedResources(
    maximum: Int,
    releaseKernelResources: (ThreadExecutionToken) -> Bool,
    releaseUserResources: (ThreadExecutionToken) -> Bool
  ) -> ThreadResourceTeardownDrain {
    var result = ThreadResourceTeardownDrain()
    let bound = min(maximum, endedCount)
    while result.attempted < bound, let token = nextEndedForTeardown() {
      result.attempted += 1
      guard let slot = exactIndex(of: token), slots[slot].phase == .ended,
        let endCause = slots[slot].endCause
      else {
        result.refusals += 1
        rotateEndedHead()
        continue
      }

      if !slots[slot].kernelResourcesReleased {
        if releaseKernelResources(token) {
          slots[slot].kernelResourcesReleased = true
          result.kernelResourceCommits += 1
        }
      }

      let disposition = ThreadUserResourceReclaimDisposition(endCause: endCause)
      if slots[slot].kernelResourcesReleased,
        disposition.requiresPerThreadUserRelease,
        !slots[slot].userResourcesReleased
      {
        if releaseUserResources(token) {
          slots[slot].userResourcesReleased = true
          result.userResourceCommits += 1
        }
      }

      let userComplete = !disposition.requiresPerThreadUserRelease || slots[slot].userResourcesReleased
      if slots[slot].kernelResourcesReleased, userComplete {
        if !disposition.requiresPerThreadUserRelease {
          result.retainedUserResources += 1
        }
        if retire(token) {
          result.retired += 1
        } else {
          // Retirement of an exact ended token is normally infallible. Treat
          // divergence as retryable corruption evidence rather than erasing
          // the already exact resource-progress bits.
          result.refusals += 1
          rotateEndedHead()
        }
      } else {
        result.refusals += 1
        rotateEndedHead()
      }
    }
    result.remaining = endedHead != -1
    return result
  }

  /// Drain at most `maximum` distinct ended slots. The closure performs the
  /// caller-owned resource teardown and returns whether it committed. A
  /// refused slot is rotated behind the rest of the FIFO so one unready
  /// resource cannot starve independent teardown; because the registry lock
  /// serializes the pass, at most one attempt per resident ended slot is made
  /// in a pass even when every attempt refuses.
  @discardableResult
  public mutating func drainEnded(
    maximum: Int, teardown: (ThreadExecutionToken) -> Bool
  ) -> ThreadRetirementDrain {
    var result = ThreadRetirementDrain()
    let bound = min(maximum, endedCount)
    while result.attempted < bound, let token = nextEndedForTeardown() {
      result.attempted += 1
      if teardown(token), retire(token) {
        result.retired += 1
      } else {
        result.refusals += 1
        rotateEndedHead()
      }
    }
    result.remaining = endedHead != -1
    return result
  }
}
