/// Numeric ceilings used internally where the specification names an order but
/// not an encoding. A lower band is reclaimed first; a lower I/O number is a
/// lower priority. Ancestor policies are always enforced as additional
/// ceilings, so a child cannot widen any limit it is offered.
public struct JobPolicy: Equatable, Sendable {
  /// LibTessera JobPolicy denial bit 0: no new process may attach beneath a
  /// job carrying this denial. The bit is inherited downward and can only be
  /// added by policy replacement, never removed.
  public static let denyLaunch: UInt32 = 1 << 0
  /// LibTessera JobPolicy denial bit 1. Mapping the network endpoint
  /// entitlement bits out of this value is the object/entitlement owner's
  /// responsibility; the job table owns exact inheritance and monotonicity.
  public static let denyNetwork: UInt32 = 1 << 1
  /// LibTessera JobPolicy denial bit 2, denying dynamic executable-code
  /// authority through the same inherited-ceiling mechanism.
  public static let denyJIT: UInt32 = 1 << 2
  /// Every denial bit defined by version-one LibTessera job policy. Bits
  /// outside this mask are malformed input rather than ignored future flags.
  public static let validDenialsMask: UInt32 = denyLaunch | denyNetwork | denyJIT

  public let memoryLimit: UInt64
  public let jetsamBand: UInt32
  public let qosCeiling: UInt8
  /// Relative CPU scheduling weight inherited as a job ceiling. Lower is
  /// stricter, zero cannot occur in normalized policy because the public wire
  /// uses zero to inherit the parent's weight.
  public let cpuShare: UInt32
  public let cpuLimitPpb: UInt64
  public let cpuWindowNS: UInt64
  public let ioCeiling: UInt8
  /// Most processes in the whole job subtree. Zero is a valid normalized
  /// ceiling that admits no process; it is not the inherit/default marker
  /// used by some other width fields on the public wire.
  public let maximumProcesses: UInt32
  /// Resolved nonzero per-process thread width. Public zero means default
  /// width and must be normalized by the decoder before this value is built.
  public let maximumThreadsPerProcess: UInt32
  /// Resolved nonzero per-process handle-table width, normalized by the same
  /// rule as thread width.
  public let maximumHandlesPerProcess: UInt32
  public let entitlementCeiling: UInt64
  public let killOnClose: Bool
  /// Denial bits in the LibTessera JobPolicy encoding. Unlike ordinary
  /// numeric ceilings, tightening is additive: once an ancestor denies an
  /// operation, descendants and later replacements must keep that denial.
  public let denials: UInt32
  /// Cap on the total deadline-class reservation, in the same parts per
  /// billion of one core as reservationPpb, that processes in this job may
  /// hold at once. Section 12.3 permits the cap but does not require one;
  /// a large value is simply a loose ceiling, not a distinct unlimited mode.
  public let realtimeLimitPpb: UInt64

  public init?(
    memoryLimit: UInt64,
    jetsamBand: UInt32,
    qosCeiling: UInt8,
    cpuShare: UInt32 = .max,
    cpuLimitPpb: UInt64,
    cpuWindowNS: UInt64,
    ioCeiling: UInt8,
    maximumProcesses: UInt32,
    maximumThreadsPerProcess: UInt32,
    maximumHandlesPerProcess: UInt32,
    entitlementCeiling: UInt64,
    killOnClose: Bool,
    denials: UInt32 = 0,
    realtimeLimitPpb: UInt64 = .max
  ) {
    guard cpuLimitPpb <= 1_000_000_000,
      cpuLimitPpb == 1_000_000_000 || cpuWindowNS != 0,
      jetsamBand <= 6, qosCeiling <= 5, cpuShare != 0,
      maximumProcesses <= 1_048_576,
      maximumThreadsPerProcess != 0, maximumThreadsPerProcess <= 65_536,
      maximumHandlesPerProcess != 0, maximumHandlesPerProcess <= 1_048_576,
      denials & ~Self.validDenialsMask == 0
    else { return nil }
    self.memoryLimit = memoryLimit
    self.jetsamBand = jetsamBand
    self.qosCeiling = qosCeiling
    self.cpuShare = cpuShare
    self.cpuLimitPpb = cpuLimitPpb
    self.cpuWindowNS = cpuWindowNS
    self.ioCeiling = ioCeiling
    self.maximumProcesses = maximumProcesses
    self.maximumThreadsPerProcess = maximumThreadsPerProcess
    self.maximumHandlesPerProcess = maximumHandlesPerProcess
    self.entitlementCeiling = entitlementCeiling
    self.killOnClose = killOnClose
    self.denials = denials
    self.realtimeLimitPpb = realtimeLimitPpb
  }

  /// Whether this policy can live beneath `ceiling`. A child may narrow any
  /// ceiling but may never widen one. Lower jetsam and I/O numbers mean less
  /// protected bands and lower priority; higher QoS numbers mean more urgent
  /// work. CPU windows themselves are measurement intervals, not additional
  /// shares, so they are not ordered against each other. Denials are the
  /// inverse-shaped axis: every denial already present in the ceiling must
  /// remain set, while the child may add bits of its own.
  public func isWithinCeiling(_ ceiling: JobPolicy) -> Bool {
    memoryLimit <= ceiling.memoryLimit
      && jetsamBand <= ceiling.jetsamBand
      && qosCeiling <= ceiling.qosCeiling
      && cpuShare <= ceiling.cpuShare
      && cpuLimitPpb <= ceiling.cpuLimitPpb
      && ioCeiling <= ceiling.ioCeiling
      && maximumProcesses <= ceiling.maximumProcesses
      && maximumThreadsPerProcess <= ceiling.maximumThreadsPerProcess
      && maximumHandlesPerProcess <= ceiling.maximumHandlesPerProcess
      && entitlementCeiling & ~ceiling.entitlementCeiling == 0
      && (!ceiling.killOnClose || killOnClose)
      && ceiling.denials & ~denials == 0
      && realtimeLimitPpb <= ceiling.realtimeLimitPpb
  }
}

/// The job inputs of one deadline-reservation admission. `usedPpb` excludes
/// the reservation being replaced and is zero in the form consumed by the
/// scheduler ledger; `limitPpb` is the tightest room remaining under this
/// job's cap and every ancestor cap. Keeping room rather than a bare ceiling
/// in the admission terms prevents a caller from recomputing subtraction with
/// a stale or differently ordered ancestry walk.
public struct TaskJobRealtimeTerms: Equatable, Sendable {
  public let usedPpb: UInt64
  public let limitPpb: UInt64

  public init(usedPpb: UInt64, limitPpb: UInt64) {
    self.usedPpb = usedPpb
    self.limitPpb = limitPpb
  }
}

/// The job state exposed by LibTessera `JobInfo`. The numeric ordering is
/// the version-one public wire ordering, but this type is the kernel-owned
/// semantic value rather than a serialized object record.
public enum JobInformationState: UInt32, Equatable, Sendable {
  case active = 0
  case killing = 1
  case dead = 2
}

/// One consistent job-information snapshot. `processCount` and
/// `childJobCount` are direct membership counts, matching LibTessera's
/// object-information contract; `residentBytes` and `cpuTime` remain exact
/// subtree accounting because those resources are owned recursively by the
/// job. The counts are maintained on the admission/removal edges themselves
/// so producing this snapshot never scans child or process membership.
public struct JobInformation: Equatable, Sendable {
  public let jobId: UInt64
  public let parentJobId: UInt64
  public let processCount: UInt32
  public let childJobCount: UInt32
  public let state: JobInformationState
  public let residentBytes: UInt64
  public let cpuTime: UInt64

  public init(
    jobId: UInt64, parentJobId: UInt64, processCount: UInt32, childJobCount: UInt32,
    state: JobInformationState, residentBytes: UInt64, cpuTime: UInt64
  ) {
    self.jobId = jobId
    self.parentJobId = parentJobId
    self.processCount = processCount
    self.childJobCount = childJobCount
    self.state = state
    self.residentBytes = residentBytes
    self.cpuTime = cpuTime
  }
}

public struct JobSlot {
  fileprivate var id: UInt64 = 0
  fileprivate var parent: UInt64 = 0
  fileprivate var policy: JobPolicy?
  /// Processes in this job's whole subtree. This aggregate enforces the
  /// inherited population ceiling and decides when terminal death is vacant.
  fileprivate var processes: UInt32 = 0
  /// Direct process membership only. Object information exposes this value;
  /// it must not be confused with the recursive accounting total above.
  fileprivate var directProcesses: UInt32 = 0
  /// Direct live child-job objects, maintained at link/unlink time so job
  /// information never walks the sibling chain to count them.
  fileprivate var childJobs: UInt32 = 0
  /// Recursive memory bytes charged to this subtree. This total deliberately
  /// combines process footprint and kernel-object memory because both consume
  /// the same LibTessera job memory ceiling and the same resident-byte fact.
  fileprivate var memory: UInt64 = 0
  /// Recursive bytes within `memory` owned by kernel objects rather than by a
  /// process teardown edge. Keeping the kind bit exact prevents an object
  /// release from debiting process footprint merely because the combined
  /// total is large enough.
  fileprivate var kernelMemory: UInt64 = 0
  fileprivate var handles: UInt32 = 0
  fileprivate var frozen = false
  fileprivate var cpuWindowActive = false
  fileprivate var cpuWindowStart: UInt64 = 0
  fileprivate var cpuUsedInWindow: UInt64 = 0
  /// CPU reserved by in-flight scheduler admissions in the same accounting
  /// window. Reservations are not consumption: they enforce the ceiling before
  /// execution and are replaced by exact consumed time (or released) only at
  /// the admission's settlement edge.
  fileprivate var cpuReservedInWindow: UInt64 = 0
  /// Monotonic CPU nanoseconds accepted beneath this job, including all
  /// descendants. Unlike the windowed throttle accumulator this total never
  /// rolls over; it is the execution-accounting value object information and
  /// termination diagnostics consume.
  fileprivate var cpuTime: UInt64 = 0
  fileprivate var realtimeUsedPpb: UInt64 = 0
  fileprivate var exceptionChannel: UInt64 = 0
  fileprivate var killed = false
  fileprivate var deadPending = false
  fileprivate var deadPublished = false
  // Intrusive job-index, child and allocation links. Job ids are kernel-issued
  // and unique for the boot; mixed values are treap heap priorities. Keeping
  // every link in the fixed slot avoids allocation and makes lookup, admission
  // and subtree walks proportional to the live ancestry/subtree rather than
  // the table's capacity or the unrelated job population.
  fileprivate var parentSlot = -1
  fileprivate var firstChild = -1
  fileprivate var nextSibling = -1
  fileprivate var previousSibling = -1
  fileprivate var indexLeft = -1
  fileprivate var indexRight = -1
  fileprivate var indexParent = -1
  fileprivate var indexPriority: UInt64 = 0
  fileprivate var nextFree = -1
  fileprivate var nextDead = -1

  public init() {}
}

public enum JobCloseResult: Equatable, Sendable {
  case open
  case closedWithoutKill
  case killProcesses
}

/// Outcome of a monotonic job-policy replacement. `unchanged` is distinct
/// from `tightened` because only a real narrowing can require scheduler,
/// memory and I/O standing republication for the job's member processes.
public enum JobPolicyTightening: Equatable, Sendable {
  case tightened
  case unchanged
  case missing
  case loosened
}

/// Transition caused by `Job.kill`. `changed` is the only outcome whose
/// subtree can newly observe terminal standing; `latent` records the job's own
/// kill bit beneath an ancestor that had already condemned the whole subtree,
/// while `unchanged` repeats a kill already present on the job itself.
public enum JobKillTransition: Equatable, Sendable {
  case changed
  case latent
  case unchanged
  case missing
}

/// Bounded exact-once publication pass for jobs whose terminal state can no
/// longer gain a process and whose subtree population has reached zero. The
/// death transition remains queued until this drain publishes it, so a fixed
/// job slot cannot be recycled beneath an in-flight object-signal edge.
public struct JobDeathPublicationDrain: Equatable, Sendable {
  public var published = 0
  public var remaining = false

  public init() {}
}

/// One exactly owned CPU-budget reservation beneath a job. The reservation is
/// noncopyable because it is accounting ownership: every admission must either
/// be settled with the exact amount the thread consumed or be cancelled before
/// its execution domain ends. `validUntil` is the closest saturated end of an
/// ancestor accounting window. The scheduler must split execution at that
/// instant and admit the remainder as a new budget rather than treating one
/// reservation as authority across a window boundary.
public struct JobCPUAdmission: ~Copyable, Sendable {
  public let job: UInt64
  public let reservedNanoseconds: UInt64
  public let validUntil: UInt64

  init(job: UInt64, reservedNanoseconds: UInt64, validUntil: UInt64) {
    self.job = job
    self.reservedNanoseconds = reservedNanoseconds
    self.validUntil = validUntil
  }
}

/// Result of reserving CPU budget before a thread may consume it. Refusals
/// mutate no window, reservation, throttle or cumulative counter. `windowBusy`
/// means an ancestor's nominal window end has passed while earlier in-flight
/// reservations are still unsettled; the window remains open only so that
/// consumption already admitted inside it can be accounted exactly, and new
/// execution must wait for a later admission attempt rather than stretching
/// the wall-clock window indefinitely.
public enum JobCPUAdmissionOutcome: ~Copyable, Sendable {
  case admitted(JobCPUAdmission)
  case invalidRuntime
  case missingJob
  case windowBusy
  case limitExceeded
  case accountingOverflow
}

/// Result of committing or releasing a CPU reservation. Settlement is the
/// exact execution-boundary edge: only consumed nanoseconds enter windowed and
/// cumulative CPU accounting, while the unused reserved remainder disappears.
public enum JobCPUSettlementOutcome: Equatable, Sendable {
  case settled
  case cancelled
  case invalidRuntime
  case missingJob
  case inconsistentReservation
  case accountingOverflow
}

/// Fixed-capacity job tree. All stored process and memory totals are
/// aggregate totals for the job's whole subtree; every admission and charge
/// also walks every ancestor, which is what makes inherited ceilings enforceable
/// even when two windows or resource kinds are otherwise incomparable.
public struct JobTable: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<JobSlot>
  private var root: UInt64 = 0
  private var rootSlot = -1
  private var freeHead = -1
  private var indexRoot = -1
  private var deadHead = -1
  private var deadTail = -1
  /// Number of terminal vacancies whose exactly-once death transition has not
  /// yet been consumed by `drainDeadJobPublications`. This is constant-time
  /// worker evidence, not a scan of job capacity.
  public private(set) var pendingDeadJobCount = 0

  @unsafe public init(storage: UnsafeMutableBufferPointer<JobSlot>) {
    slots = storage
    for i in slots.indices {
      slots[i] = JobSlot()
      slots[i].nextFree = i + 1 == slots.count ? -1 : i + 1
    }
    freeHead = slots.isEmpty ? -1 : 0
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

  private static func indexPriority(_ id: UInt64) -> UInt64 {
    var h = id &* 0x9E37_79B9_7F4A_7C15
    h = (h ^ (h >> 30)) &* 0xBF58_476D_1CE4_E5B9
    h = (h ^ (h >> 27)) &* 0x94D0_49BB_1331_11EB
    return h ^ (h >> 31)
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
      } else if right == -1
        || slots[left].indexPriority >= slots[right].indexPriority
      {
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

  private mutating func retireSlot(_ slot: Int) {
    slots[slot] = JobSlot()
    slots[slot].nextFree = freeHead
    freeHead = slot
  }

  private mutating func linkChild(_ slot: Int, parent parentSlot: Int) {
    slots[slot].parentSlot = parentSlot
    let sibling = slots[parentSlot].firstChild
    slots[slot].previousSibling = -1
    slots[slot].nextSibling = sibling
    if sibling != -1 { slots[sibling].previousSibling = slot }
    slots[parentSlot].firstChild = slot
    slots[parentSlot].childJobs += 1
  }

  private mutating func unlinkChild(_ slot: Int) {
    let parent = slots[slot].parentSlot
    guard parent != -1 else { return }
    let previous = slots[slot].previousSibling
    let next = slots[slot].nextSibling
    if previous == -1 {
      slots[parent].firstChild = next
    } else {
      slots[previous].nextSibling = next
    }
    if next != -1 { slots[next].previousSibling = previous }
    slots[parent].childJobs -= 1
    slots[slot].parentSlot = -1
    slots[slot].previousSibling = -1
    slots[slot].nextSibling = -1
  }

  private func live(_ i: Int) -> Bool { slots[i].policy != nil }

  /// Whether this slot is terminal through its own kill bit or any ancestor's.
  /// Terminal standing is inherited and irreversible: no operation clears a
  /// kill bit, so a descendant remains condemned even when its own bit was
  /// never set. The walk is bounded by live ancestry and never scans siblings.
  private func terminalAt(_ start: Int) -> Bool {
    var current = start
    var steps = 0
    while live(current), steps <= slots.count {
      if slots[current].killed { return true }
      if current == rootSlot { return false }
      current = slots[current].parentSlot
      guard current != -1 else { return false }
      steps += 1
    }
    return false
  }

  /// Link one newly vacant terminal job into the exact-once death FIFO. The
  /// pending bit, rather than the zero population alone, is the publication
  /// ownership edge: repeated removals and repeated kills cannot enqueue a
  /// second transition for the same fixed slot.
  private mutating func queueDeadIfVacant(_ slot: Int, terminalKnown: Bool) {
    guard live(slot), slots[slot].processes == 0,
      !slots[slot].deadPending, !slots[slot].deadPublished,
      terminalKnown || terminalAt(slot)
    else { return }
    slots[slot].deadPending = true
    slots[slot].nextDead = -1
    if deadTail == -1 {
      deadHead = slot
    } else {
      slots[deadTail].nextDead = slot
    }
    deadTail = slot
    pendingDeadJobCount += 1
  }

  /// Queue every terminal ancestor whose subtree population became zero. A
  /// process detachment can only change the population of jobs on its own
  /// ancestry. Terminal standing flows downward, so the first pass finds the
  /// highest killed ancestor on that chain and the second queues exactly the
  /// chain beneath it; this stays linear in live ancestry rather than applying
  /// an ancestry scan per candidate. Terminal descendants outside that chain
  /// were already vacant when the kill swept them or will be reached by a
  /// detachment from their own subtree.
  private mutating func queueDeadAncestors(of job: UInt64) {
    guard let start = index(of: job), live(start) else { return }
    var current = start
    var depth = 0
    var terminalDepth = -1
    var steps = 0
    while live(current), steps <= slots.count {
      if slots[current].killed { terminalDepth = depth }
      if current == rootSlot { break }
      current = slots[current].parentSlot
      guard current != -1 else { return }
      depth += 1
      steps += 1
    }
    guard terminalDepth != -1 else { return }
    current = start
    depth = 0
    steps = 0
    while live(current), depth <= terminalDepth, steps <= slots.count {
      queueDeadIfVacant(current, terminalKnown: true)
      if current == rootSlot { break }
      current = slots[current].parentSlot
      guard current != -1 else { return }
      depth += 1
      steps += 1
    }
  }

  private func ancestors(of id: UInt64, body: (Int) -> Bool) -> Bool {
    guard var current = index(of: id) else { return false }
    var steps = 0
    while live(current), steps <= slots.count {
      if !body(current) { return false }
      if current == rootSlot { return true }
      current = slots[current].parentSlot
      guard current != -1 else { return false }
      steps += 1
    }
    return false
  }

  public func contains(_ id: UInt64) -> Bool {
    guard let i = index(of: id) else { return false }
    return live(i)
  }

  /// Whether the job is terminally condemned through its own kill bit or any
  /// ancestor's. Terminal standing is inherited, irreversible and independent
  /// of whether every member process has already reached its safe point.
  public func isTerminal(_ job: UInt64) -> Bool {
    guard let slot = index(of: job), live(slot) else { return false }
    return terminalAt(slot)
  }

  /// Nearest killed job on this job's own ancestry, including the job itself.
  /// The identity is exact kill-bit evidence for diagnostics; absence means
  /// the job is still runnable as far as job-kill standing is concerned.
  /// Freeze state is reported separately.
  public func terminalAncestor(of job: UInt64) -> UInt64? {
    guard var current = index(of: job), live(current) else { return nil }
    var steps = 0
    while live(current), steps <= slots.count {
      if slots[current].killed { return slots[current].id }
      if current == rootSlot { return nil }
      current = slots[current].parentSlot
      guard current != -1 else { return nil }
      steps += 1
    }
    return nil
  }

  /// Validate a proposed stored policy against every ceiling currently
  /// offered by the ancestry, not merely the parent's stored record. Once an
  /// ancestor has been tightened, a descendant's older stored record may be
  /// wider than the ceiling it now offers; creation beneath that descendant
  /// must still use the whole live ancestry as the effective ceiling.
  private func policyWithinAncestry(_ policy: JobPolicy, parent: UInt64) -> Bool {
    ancestors(of: parent) { i in
      guard let ceiling = slots[i].policy else { return false }
      return policy.isWithinCeiling(ceiling)
    }
  }

  @discardableResult
  public mutating func createRoot(id: UInt64, policy: JobPolicy) -> Bool {
    guard id != 0, root == 0, index(of: id) == nil, let slot = takeFreeSlot() else { return false }
    slots[slot].id = id
    slots[slot].parent = 0
    slots[slot].parentSlot = -1
    slots[slot].policy = policy
    slots[slot].handles = 1
    insertIndex(slot, id: id)
    root = id
    rootSlot = slot
    return true
  }

  @discardableResult
  public mutating func createJob(parent: UInt64, id: UInt64, policy: JobPolicy) -> Bool {
    guard id != 0, parent != 0, id != parent, contains(parent), index(of: id) == nil,
      let parentIndex = index(of: parent)
    else { return false }
    guard !terminalAt(parentIndex), policyWithinAncestry(policy, parent: parent),
      let slot = takeFreeSlot()
    else { return false }
    slots[slot].id = id
    slots[slot].parent = parent
    slots[slot].policy = policy
    slots[slot].handles = 1
    insertIndex(slot, id: id)
    linkChild(slot, parent: parentIndex)
    return true
  }

  /// Destroy the table record for one empty leaf job after object lifetime
  /// has already reached its last close. Children, processes, outstanding
  /// handles and realtime charges are live ownership, so any one of them
  /// keeps the record resident; clearing any of that state here would orphan
  /// authority rather than destroy it.
  @discardableResult
  public mutating func removeJob(_ job: UInt64) -> Bool {
    guard job != root, let slot = index(of: job), live(slot),
      slots[slot].firstChild == -1, slots[slot].processes == 0,
      slots[slot].memory == 0, slots[slot].handles == 0,
      slots[slot].realtimeUsedPpb == 0, !slots[slot].deadPending
    else { return false }
    unlinkChild(slot)
    removeIndex(slot)
    retireSlot(slot)
    return true
  }

  public func policy(of id: UInt64) -> JobPolicy? {
    guard let i = index(of: id) else { return nil }
    return slots[i].policy
  }

  /// Union of denial bits offered by the whole live ancestry. Denials are
  /// additive rather than minimum-shaped ceilings: the stored bit on any
  /// ancestor is part of every descendant's effective policy. The walk is the
  /// same bounded ancestry walk used by admission and never scans the tree.
  public func inheritedDenials(in job: UInt64) -> UInt32? {
    var result: UInt32 = 0
    guard ancestors(of: job, body: { i in
      guard let policy = slots[i].policy else { return false }
      result |= policy.denials
      return true
    }) else { return nil }
    return result
  }

  /// Whether a new process may attach beneath this job under the inherited
  /// LibTessera launch denial. Terminal standing is reported separately by
  /// `isTerminal`; this predicate names only the policy bit so callers can
  /// compose the two refusal causes without scanning ancestry themselves.
  public func allowsProcessLaunch(in job: UInt64) -> Bool {
    guard let denials = inheritedDenials(in: job) else { return false }
    return denials & JobPolicy.denyLaunch == 0
  }

  /// Produce the complete execution/accounting snapshot behind version-one
  /// LibTessera `JobInfo`. Direct process and child counts are fixed slot
  /// facts maintained exactly on the membership edges. Resident bytes and CPU
  /// time are the table's exact recursive accounting values. State is derived
  /// rather than copied: a job is active while no ancestor terminal bit
  /// condemns it, killing while terminal standing still has process population
  /// beneath it, and dead as soon as that recursive population reaches zero —
  /// even while empty child-job objects or the death-publication queue are
  /// still being retired.
  public func jobInformation(of job: UInt64) -> JobInformation? {
    guard let slot = index(of: job), live(slot) else { return nil }
    let terminal = terminalAt(slot)
    let state: JobInformationState = !terminal
      ? .active
      : (slots[slot].processes == 0 ? .dead : .killing)
    return JobInformation(
      jobId: slots[slot].id,
      parentJobId: slots[slot].parent,
      processCount: slots[slot].directProcesses,
      childJobCount: slots[slot].childJobs,
      state: state,
      residentBytes: slots[slot].memory,
      cpuTime: slots[slot].cpuTime)
  }

  /// Replace a job policy only when every observable axis is within the
  /// ceiling the job is currently offered. The comparison walks the whole
  /// live ancestry because an ancestor tightening can make that effective
  /// offer narrower than the job's older stored record. A refusal leaves the
  /// policy bit-for-bit unchanged; there is no partial axis mutation for a
  /// concurrent accounting or admission path to observe.
  ///
  /// The replacement is stored even when existing usage is already above the
  /// new ceiling. Tightening is enforcement state, not retroactive proof that
  /// the past fit inside it: later admissions, footprint growth, realtime
  /// acquisition and handle creation are refused while current usage remains
  /// outside the narrowed ceiling, and callers that maintain scheduler or I/O
  /// standing republish those member-process consequences when `.tightened`
  /// is returned.
  @discardableResult
  public mutating func tightenPolicy(of id: UInt64, to replacement: JobPolicy) -> JobPolicyTightening {
    guard let slot = index(of: id), live(slot), let current = slots[slot].policy else {
      return .missing
    }
    guard policyWithinAncestry(replacement, parent: id) else { return .loosened }
    guard replacement != current else { return .unchanged }
    slots[slot].policy = replacement
    return .tightened
  }

  public func isDescendant(_ candidate: UInt64, of job: UInt64) -> Bool {
    guard var current = index(of: candidate), let target = index(of: job),
      live(current), live(target)
    else { return false }
    var steps = 0
    while steps <= slots.count {
      if current == target { return true }
      if current == rootSlot { return false }
      current = slots[current].parentSlot
      guard current != -1 else { return false }
      steps += 1
    }
    return false
  }

  /// Visit the job and every descendant once through the intrusive child
  /// links. Iteration is iterative preorder and costs exactly the live
  /// subtree, never the whole job-table capacity.
  public func forEachJobInSubtree(_ job: UInt64, body: (UInt64) -> Void) -> Bool {
    guard let start = index(of: job), live(start) else { return false }
    var current = start
    while true {
      body(slots[current].id)
      if slots[current].firstChild != -1 {
        current = slots[current].firstChild
        continue
      }
      while current != start && slots[current].nextSibling == -1 {
        current = slots[current].parentSlot
      }
      if current == start { break }
      current = slots[current].nextSibling
    }
    return true
  }

  /// Kill a job and every descendant as one terminal-standing transition.
  /// Setting the job's own irreversible bit is sufficient for the whole
  /// subtree because terminal standing is inherited; descendant bits are needed
  /// only for explicit kills of those descendants. When this transition newly
  /// condemns the subtree, `condemnProcessesInJob` is invoked once for each
  /// live job in it, in the same serialized mutation, so the caller can kick
  /// or terminate exactly the processes it owns beneath each job. The closure
  /// must not mutate this table; process detachment publishes dead jobs when
  /// it later reaches the tree's normal accounting edge.
  ///
  /// Empty terminal jobs enter the death-publication FIFO in the same sweep.
  /// Populated jobs enter it only when their final member process is removed.
  /// A `.latent` or `.unchanged` kill performs no second condemnation sweep:
  /// every process that could be affected was already condemned by the first
  /// effective terminal transition, and terminal jobs admit no new processes.
  @discardableResult
  public mutating func kill(
    _ job: UInt64, condemnProcessesInJob: (UInt64) -> Void
  ) -> JobKillTransition {
    guard let start = index(of: job), live(start) else { return .missing }
    guard !slots[start].killed else { return .unchanged }
    let alreadyTerminal = terminalAt(start)
    slots[start].killed = true
    guard !alreadyTerminal else { return .latent }

    var current = start
    while true {
      condemnProcessesInJob(slots[current].id)
      queueDeadIfVacant(current, terminalKnown: true)
      if slots[current].firstChild != -1 {
        current = slots[current].firstChild
        continue
      }
      while current != start && slots[current].nextSibling == -1 {
        current = slots[current].parentSlot
      }
      if current == start { break }
      current = slots[current].nextSibling
    }
    return .changed
  }

  /// Kill a job when the caller tracks process membership by job rather than
  /// needing the tree's per-job condemnation callback. The terminal transition
  /// and death-publication queue are identical to the closure-taking form.
  @discardableResult
  public mutating func kill(_ job: UInt64) -> JobKillTransition {
    kill(job, condemnProcessesInJob: { _ in })
  }

  /// Publish at most `maximum` exact-once job death transitions in FIFO order.
  /// The transition is marked published before the closure runs, so even a
  /// composition mistake in the closure cannot make the same fixed slot emit a
  /// duplicate death edge. The closure must not mutate this table. A positive
  /// `remaining` is worker-level evidence that another bounded pass is needed.
  @discardableResult
  public mutating func drainDeadJobPublications(
    maximum: Int, publish: (UInt64) -> Void
  ) -> JobDeathPublicationDrain {
    var result = JobDeathPublicationDrain()
    while result.published < maximum, deadHead != -1 {
      let slot = deadHead
      let id = slots[slot].id
      deadHead = slots[slot].nextDead
      if deadHead == -1 { deadTail = -1 }
      slots[slot].nextDead = -1
      slots[slot].deadPending = false
      slots[slot].deadPublished = true
      pendingDeadJobCount -= 1
      publish(id)
      result.published += 1
    }
    result.remaining = deadHead != -1
    return result
  }

  private func admissionChainAllows(
    _ job: UInt64, memoryDelta: UInt64, processDelta: UInt32
  ) -> Bool {
    ancestors(of: job) { i in
      guard let policy = slots[i].policy else { return false }
      if memoryDelta != 0 {
        if slots[i].memory > policy.memoryLimit || memoryDelta > policy.memoryLimit - slots[i].memory {
          return false
        }
      }
      if processDelta != 0 {
        if slots[i].processes > policy.maximumProcesses
          || processDelta > policy.maximumProcesses - slots[i].processes { return false }
      }
      return true
    }
  }

  private func updateChainAllows(
    _ job: UInt64, memoryDelta: UInt64, processDelta: UInt32, remove: Bool
  ) -> Bool {
    ancestors(of: job) { i in
      if remove {
        return slots[i].memory >= memoryDelta && slots[i].processes >= processDelta
      }
      return memoryDelta <= .max - slots[i].memory
        && processDelta <= UInt32.max - slots[i].processes
    }
  }

  private mutating func applyChain(
    _ job: UInt64, memoryDelta: UInt64, processDelta: UInt32, remove: Bool
  ) {
    _ = ancestors(of: job) { i in
      if remove {
        slots[i].memory -= memoryDelta
        slots[i].processes -= processDelta
      } else {
        slots[i].memory += memoryDelta
        slots[i].processes += processDelta
      }
      return true
    }
  }

  /// Validate the whole ancestor chain before changing any counter. The job
  /// table lock serializes validation and application, so admission failure
  /// never leaves a partially charged tree.
  private mutating func updateChain(
    _ job: UInt64, memoryDelta: UInt64, processDelta: UInt32, remove: Bool
  ) -> Bool {
    guard updateChainAllows(job, memoryDelta: memoryDelta, processDelta: processDelta, remove: remove)
    else { return false }
    applyChain(job, memoryDelta: memoryDelta, processDelta: processDelta, remove: remove)
    return true
  }

  /// Admit one process and its initial footprint. On failure no counter
  /// changes. A terminal job admits nothing: this is the hard edge that makes
  /// a killed empty job unable ever to become populated again. Inherited
  /// `denyLaunch` is part of the same admission edge rather than a separate
  /// launcher habit, so no composition can accidentally attach a child after
  /// validating only population and footprint ceilings.
  public mutating func addProcess(to job: UInt64, initialFootprint: UInt64) -> Bool {
    guard let slot = index(of: job), live(slot), !terminalAt(slot),
      allowsProcessLaunch(in: job),
      admissionChainAllows(job, memoryDelta: initialFootprint, processDelta: 1)
    else { return false }
    guard updateChain(job, memoryDelta: initialFootprint, processDelta: 1, remove: false) else {
      return false
    }
    slots[slot].directProcesses += 1
    return true
  }

  private func processFootprintChainAllows(_ job: UInt64, bytes: UInt64) -> Bool {
    ancestors(of: job) { i in
      // Process footprint is the combined resident total minus the recursive
      // kernel-object kind. Validating that derived kind prevents teardown or
      // a shrink edge from debiting bytes owned by object lifetime merely
      // because the job's combined total is large enough.
      slots[i].memory >= slots[i].kernelMemory
        && bytes <= slots[i].memory - slots[i].kernelMemory
    }
  }

  /// Remove one process and its final footprint after the process owner's
  /// termination evidence has been committed. If this is the final process in
  /// a terminal subtree, the affected jobs join the exact-once death FIFO in
  /// nearest-first ancestry order; the job closest to the process necessarily
  /// becomes vacant no later than any ancestor whose count includes it.
  public mutating func removeProcess(from job: UInt64, finalFootprint: UInt64) -> Bool {
    guard let slot = index(of: job), live(slot), slots[slot].directProcesses != 0,
      processFootprintChainAllows(job, bytes: finalFootprint)
    else { return false }
    guard updateChain(job, memoryDelta: finalFootprint, processDelta: 1, remove: true) else {
      return false
    }
    slots[slot].directProcesses -= 1
    queueDeadAncestors(of: job)
    return true
  }

  /// Grow process footprint beneath this job after validation against every
  /// ancestor memory ceiling. The edge changes no counter when any ancestor
  /// lacks headroom. Kernel-object memory is deliberately not chargeable here;
  /// it has its own exact charge owner.
  public mutating func growFootprint(of job: UInt64, by delta: UInt64) -> Bool {
    guard delta != 0, admissionChainAllows(job, memoryDelta: delta, processDelta: 0)
    else { return false }
    return updateChain(job, memoryDelta: delta, processDelta: 0, remove: false)
  }

  /// Shrink only the process-footprint kind beneath this job. Validation
  /// proves each recursive combined total minus its kernel-object memory can
  /// pay the debit, so object lifetime bytes cannot be consumed by a process
  /// memory edge even accidentally.
  public mutating func shrinkFootprint(of job: UInt64, by delta: UInt64) -> Bool {
    guard delta != 0, contains(job), processFootprintChainAllows(job, bytes: delta)
    else { return false }
    return updateChain(job, memoryDelta: delta, processDelta: 0, remove: true)
  }

  private func kernelMemoryChainAllows(_ job: UInt64, bytes: UInt64, remove: Bool) -> Bool {
    ancestors(of: job) { i in
      guard let policy = slots[i].policy else { return false }
      if remove { return slots[i].kernelMemory >= bytes }
      // Overflow-free form of memory + bytes <= memoryLimit. A tightened
      // policy can leave existing usage above its ceiling, but every new
      // kernel-object charge must still fit in whatever headroom remains.
      guard slots[i].memory <= policy.memoryLimit else { return false }
      return bytes <= policy.memoryLimit - slots[i].memory
    }
  }

  /// Charge kernel memory owned by an object beneath this job to the whole
  /// ancestry. Object lifetime belongs to the object registry, not process
  /// teardown, so these bytes remain resident after the creating process exits
  /// and are released only by the object's exact destruction edge. They share
  /// the process memory ceiling and the `JobInfo.residentBytes` account. A
  /// terminal job cannot gain a new object charge; teardown releases remain
  /// valid through `unchargeKernelMemory`.
  @discardableResult
  public mutating func chargeKernelMemory(in job: UInt64, bytes: UInt64) -> Bool {
    guard bytes != 0, contains(job), !isTerminal(job),
      kernelMemoryChainAllows(job, bytes: bytes, remove: false)
    else { return false }
    _ = ancestors(of: job) { i in
      slots[i].memory += bytes
      slots[i].kernelMemory += bytes
      return true
    }
    return true
  }

  /// Release exactly one prior kernel-object charge along the whole ancestry.
  /// Validation first proves every recursive kernel-memory counter can pay the
  /// debit; unlike the combined resident total, that kind-specific counter
  /// cannot be satisfied by unrelated process footprint. On failure no ancestor
  /// is partially debited. Terminal standing does not block destruction.
  @discardableResult
  public mutating func unchargeKernelMemory(in job: UInt64, bytes: UInt64) -> Bool {
    guard bytes != 0, kernelMemoryChainAllows(job, bytes: bytes, remove: true)
    else { return false }
    _ = ancestors(of: job) { i in
      slots[i].memory -= bytes
      slots[i].kernelMemory -= bytes
      return true
    }
    return true
  }

  public func canCreateThread(in job: UInt64, existingThreadsInProcess: UInt32) -> Bool {
    !isTerminal(job) && ancestors(of: job) { i in
      guard let policy = slots[i].policy else { return false }
      return existingThreadsInProcess < policy.maximumThreadsPerProcess
    }
  }

  public func canInstallHandle(in job: UInt64, existingHandlesInProcess: UInt32) -> Bool {
    !isTerminal(job) && ancestors(of: job) { i in
      guard let policy = slots[i].policy else { return false }
      return existingHandlesInProcess < policy.maximumHandlesPerProcess
    }
  }

  public func allowsEntitlements(in job: UInt64, entitlements: UInt64) -> Bool {
    ancestors(of: job) { i in
      guard let policy = slots[i].policy else { return false }
      return entitlements & ~policy.entitlementCeiling == 0
    }
  }

  /// Filter an already ceiling-admissible entitlement request through the
  /// inherited network and JIT denial bits. The entitlement bit layout is
  /// deliberately an input: tarwin-object owns the kernel entitlement
  /// encoding, while this package owns the job-policy inheritance edge. Nil
  /// means the request already violates a stored entitlement ceiling; a
  /// non-nil result is the exact effective authority after additive denials.
  public func denialFilteredEntitlements(
    in job: UInt64, requesting entitlements: UInt64,
    networkMask: UInt64, dynamicCodeBit: UInt64
  ) -> UInt64? {
    guard allowsEntitlements(in: job, entitlements: entitlements),
      let denials = inheritedDenials(in: job)
    else { return nil }
    var effective = entitlements
    if denials & JobPolicy.denyNetwork != 0 { effective &= ~networkMask }
    if denials & JobPolicy.denyJIT != 0 { effective &= ~dynamicCodeBit }
    return effective
  }

  public func allowsQoS(in job: UInt64, qos: UInt8) -> Bool {
    ancestors(of: job) { i in
      guard let policy = slots[i].policy else { return false }
      return qos <= policy.qosCeiling
    }
  }

  /// Tightest realtime reservation cap on the ancestry. This is policy
  /// evidence for standing publication, not admission room: scheduler
  /// admission uses `realtimeAdmissionTerms`, whose limit subtracts the exact
  /// aggregate already charged beneath every row of the same ancestry.
  public func realtimeLimitPpb(for job: UInt64) -> UInt64? {
    var result: UInt64 = .max
    guard ancestors(of: job, body: { i in
      guard let policy = slots[i].policy else { return false }
      result = min(result, policy.realtimeLimitPpb)
      return true
    }) else { return nil }
    return result
  }

  /// Aggregate realtime reservation beneath this job, including all descendant
  /// jobs. The scheduler's cluster ledger owns cluster utilization; this is
  /// the matching job-side total whose inherited ceilings it cannot see.
  public func realtimeUsedPpb(for job: UInt64) -> UInt64? {
    guard let i = index(of: job), live(i) else { return nil }
    return slots[i].realtimeUsedPpb
  }

  /// Remaining deadline-reservation room after excluding the reservation
  /// being replaced. The walk validates `old` against every ancestor row
  /// before deriving room, so impossible replacement evidence is nil rather
  /// than a partially meaningful capacity figure. Existing usage can exceed a
  /// cap after monotonic tightening; that state has zero room but is not
  /// retroactively corrupted or rewritten.
  private func realtimeHeadroomPpb(in job: UInt64, replacing old: UInt64) -> UInt64? {
    guard old <= 1_000_000_000, contains(job) else { return nil }
    var room = UInt64.max
    guard ancestors(of: job, body: { i in
      guard let policy = slots[i].policy, slots[i].realtimeUsedPpb >= old else { return false }
      let afterReplacement = slots[i].realtimeUsedPpb - old
      let limit = policy.realtimeLimitPpb
      if afterReplacement >= limit {
        room = 0
      } else {
        room = min(room, limit - afterReplacement)
      }
      return true
    }) else { return nil }
    return room
  }

  /// Admission terms for a reservation replacing `old` (zero for a new
  /// reservation). The scheduler ledger receives no already-used amount in
  /// this pair because the replacement being exchanged is excluded and all
  /// other job usage is folded into the remaining room. Nil means the job is
  /// absent or the old-reservation evidence cannot be exact.
  public func realtimeAdmissionTerms(
    in job: UInt64, replacing old: UInt64 = 0
  ) -> TaskJobRealtimeTerms? {
    guard let room = realtimeHeadroomPpb(in: job, replacing: old) else { return nil }
    return TaskJobRealtimeTerms(usedPpb: 0, limitPpb: room)
  }

  /// Whether replacing `old` with `request` would fit every cap on the job's
  /// ancestor path. Zero old is admission and zero request is release. One
  /// thread's reservation cannot exceed one core, so either side above one
  /// billion parts per billion is impossible evidence. Terminal standing
  /// refuses acquisition and enlargement as new realtime admission. Exact
  /// shrinkage or release of bandwidth acquired before the job was condemned
  /// can still be validated, but a positive replacement remains subject to
  /// every current cap.
  public func canReplaceRealtimeReservation(
    in job: UInt64, old: UInt64, with request: UInt64
  ) -> Bool {
    guard old <= 1_000_000_000, request <= 1_000_000_000, contains(job),
      request <= old || !isTerminal(job),
      let room = realtimeHeadroomPpb(in: job, replacing: old)
    else { return false }
    return request <= room
  }

  /// Commit a replacement already validated under the caller's realtime
  /// accounting serialization. This private half is shared by direct and
  /// transactional replacement so neither can invent different accounting.
  private mutating func commitRealtimeReplacement(
    in job: UInt64, old: UInt64, with request: UInt64
  ) {
    _ = ancestors(of: job) { i in
      slots[i].realtimeUsedPpb = slots[i].realtimeUsedPpb - old + request
      return true
    }
  }

  /// Validate one realtime replacement, invoke the foreign scheduler mutation
  /// exactly once, and commit job totals only when that mutation reports a
  /// committed scheduler state change. Nil means the job side refused before
  /// invoking `mutation`; a returned result whose commit bit was false leaves
  /// every job counter unchanged. The caller must supply the serialization
  /// that keeps validation true across mutation and commit — in scheduler
  /// composition the scheduler lock is the outer edge and this job ledger is
  /// its leaf — and the closure must not re-enter this table.
  public mutating func transactRealtimeReservation<Result>(
    in job: UInt64, old: UInt64, with request: UInt64,
    mutation: () -> (result: Result, commit: Bool)
  ) -> Result? {
    guard canReplaceRealtimeReservation(in: job, old: old, with: request) else { return nil }
    let produced = mutation()
    if produced.commit { commitRealtimeReplacement(in: job, old: old, with: request) }
    return produced.result
  }

  /// Exchange one exact reservation in the job total and every ancestor.
  /// Admission is zero old, release is zero request, and exact zero-to-zero
  /// evidence is a valid no-op. Use this direct form only when the object
  /// mutation and job accounting cannot fail independently; cross-owner
  /// scheduler admission uses `transactRealtimeReservation`.
  @discardableResult
  public mutating func replaceRealtimeReservation(
    in job: UInt64, old: UInt64, with request: UInt64
  ) -> Bool {
    guard canReplaceRealtimeReservation(in: job, old: old, with: request) else { return false }
    commitRealtimeReplacement(in: job, old: old, with: request)
    return true
  }

  /// Atomically charge one deadline reservation to the owning job and every
  /// ancestor. Failure changes no counter.
  @discardableResult
  public mutating func reserveRealtime(in job: UInt64, request: UInt64) -> Bool {
    guard request != 0 else { return false }
    return replaceRealtimeReservation(in: job, old: 0, with: request)
  }

  /// Release exactly the chain charged by one or more reservation owners in
  /// this job. Unlike transaction replacement, whose old/new evidence names a
  /// single thread reservation and is therefore bounded by one core, this is
  /// the aggregate teardown debit used when several ended generations are
  /// released in one serialized lifecycle edge. Validation still covers every
  /// ancestor before any subtraction, so an impossible aggregate debit fails
  /// closed without a partial counter update.
  @discardableResult
  public mutating func releaseRealtime(in job: UInt64, request: UInt64) -> Bool {
    guard request != 0, contains(job),
      ancestors(of: job, body: { i in slots[i].realtimeUsedPpb >= request })
    else { return false }
    _ = ancestors(of: job) { i in
      slots[i].realtimeUsedPpb -= request
      return true
    }
    return true
  }

  /// Atomically replace one reservation along the owning job and every
  /// ancestor. Validation happens before any counter changes, so a failed
  /// replacement leaves the old charge exact rather than half-debited. A
  /// terminal job may shrink an existing charge when the positive replacement
  /// still fits the current caps because that is teardown of already-acquired
  /// bandwidth, but it may never enlarge one: enlargement is new realtime
  /// acquisition and terminal standing must refuse it.
  @discardableResult
  public mutating func replaceRealtime(
    in job: UInt64, old: UInt64, with request: UInt64
  ) -> Bool {
    guard old != 0, request != 0 else { return false }
    return replaceRealtimeReservation(in: job, old: old, with: request)
  }

  /// Install or clear the channel that receives otherwise-unhandled exceptions
  /// for this job. Rights validation belongs to the syscall surface.
  @discardableResult
  public mutating func setExceptionChannel(of job: UInt64, to channel: UInt64) -> Bool {
    guard let i = index(of: job), live(i) else { return false }
    slots[i].exceptionChannel = channel
    return true
  }

  /// Visit nonzero job exception lanes nearest-first without requiring routing
  /// scratch storage. The visitor returns false to stop early, normally because
  /// a lane handled the exception. The result is true only when the whole live
  /// ancestry was visited; false means either the job is absent or the visitor
  /// stopped the walk. Exception delivery validates job existence separately,
  /// so the routing hot path does not need to copy a variable-length ancestry
  /// into caller-pinned storage before offering the first job lane.
  public func forEachExceptionChannel(of job: UInt64, body: (UInt64) -> Bool) -> Bool {
    ancestors(of: job) { i in
      let channel = slots[i].exceptionChannel
      return channel == 0 || body(channel)
    }
  }

  /// Visit nonzero job exception lanes nearest-first with the exact job koid
  /// of each lane's subject beside its channel. A public `TarwinException/offer`
  /// names the job it was offered through, so lane-typed routing cannot use
  /// the channel-only walk: the channel is the handler object, never the job.
  /// The visitor contract and result meaning are those of
  /// `forEachExceptionChannel`.
  public func forEachExceptionLane(of job: UInt64, body: (UInt64, UInt64) -> Bool) -> Bool {
    ancestors(of: job) { i in
      let channel = slots[i].exceptionChannel
      return channel == 0 || body(slots[i].id, channel)
    }
  }

  /// Collect nonzero job exception channels nearest-first, starting with the
  /// process's owning job. `output` must have room for the whole chain; failure
  /// writes no partial prefix that routing could mistake for complete fallback.
  /// New routing composition should prefer `forEachExceptionChannel`, which
  /// streams the same order without a depth-sized scratch buffer.
  public func exceptionChannelChain(
    of job: UInt64, into output: UnsafeMutableBufferPointer<UInt64>
  ) -> Int? {
    guard contains(job) else { return nil }
    var depth = 0
    guard ancestors(of: job, body: { _ in
      depth += 1
      return true
    }), depth <= output.count else { return nil }
    var count = 0
    guard ancestors(of: job, body: { i in
      if slots[i].exceptionChannel != 0 {
        output[count] = slots[i].exceptionChannel
        count += 1
      }
      return true
    }) else { return nil }
    return count
  }

  public func allowsIOPriority(in job: UInt64, priority: UInt8) -> Bool {
    ancestors(of: job) { i in
      guard let policy = slots[i].policy else { return false }
      return priority <= policy.ioCeiling
    }
  }

  private func cpuWindowExpired(_ i: Int, now: UInt64) -> Bool {
    guard let policy = slots[i].policy, policy.cpuWindowNS != 0,
      slots[i].cpuWindowActive
    else { return false }
    return now < slots[i].cpuWindowStart
      || now - slots[i].cpuWindowStart >= policy.cpuWindowNS
  }

  private func rolledCPUUse(_ i: Int, now: UInt64) -> UInt64 {
    if cpuWindowExpired(i, now: now), slots[i].cpuReservedInWindow == 0 { return 0 }
    return slots[i].cpuUsedInWindow
  }

  private func rolledCPUReservation(_ i: Int, now: UInt64) -> UInt64 {
    if cpuWindowExpired(i, now: now), slots[i].cpuReservedInWindow == 0 { return 0 }
    return slots[i].cpuReservedInWindow
  }

  private func cpuWindowEnd(start: UInt64, length: UInt64) -> UInt64 {
    start <= UInt64.max - length ? start + length : UInt64.max
  }

  private enum JobCPUAdmissionFailure {
    case windowBusy
    case limitExceeded
    case accountingOverflow
  }

  /// Validate every ancestor without changing a window. The job-table lock
  /// serializes this validation with the application below, so success is
  /// atomic and failure changes no counter. Reservations count against the
  /// ceiling before execution, which is what keeps simultaneous CPUs from
  /// independently admitting the same remaining budget.
  private func cpuAdmissionChainFailure(
    _ job: UInt64, runtime: UInt64, now: UInt64, validUntil: inout UInt64
  ) -> JobCPUAdmissionFailure? {
    var failure: JobCPUAdmissionFailure?
    _ = ancestors(of: job) { i in
      guard let policy = slots[i].policy else {
        failure = .accountingOverflow
        return false
      }
      let expired = cpuWindowExpired(i, now: now)
      if expired, slots[i].cpuReservedInWindow != 0 {
        failure = .windowBusy
        return false
      }
      let used = rolledCPUUse(i, now: now)
      let reserved = rolledCPUReservation(i, now: now)
      guard used <= UInt64.max - reserved else {
        failure = .accountingOverflow
        return false
      }
      let occupied = used + reserved
      guard runtime <= UInt64.max - occupied, runtime <= UInt64.max - slots[i].cpuTime,
        runtime <= UInt64.max - reserved
      else {
        failure = .accountingOverflow
        return false
      }
      if policy.cpuWindowNS != 0 {
        let start = expired || !slots[i].cpuWindowActive ? now : slots[i].cpuWindowStart
        validUntil = min(validUntil, cpuWindowEnd(start: start, length: policy.cpuWindowNS))
      }
      if policy.cpuLimitPpb != 1_000_000_000 {
        // Exact floor(window * ppb / 1e9). The wide product can overflow a
        // single word for valid policy windows, but the quotient cannot: ppb
        // is itself bounded by the divisor.
        let product = policy.cpuWindowNS.multipliedFullWidth(by: policy.cpuLimitPpb)
        let permitted = UInt64(1_000_000_000).dividingFullWidth(product).quotient
        if occupied > permitted || runtime > permitted - occupied {
          failure = .limitExceeded
          return false
        }
      }
      return true
    }
    return failure
  }

  /// Reserve CPU budget beneath this job before execution. The reservation is
  /// written into every ancestor only after the whole ancestry validates, so
  /// a refusal is non-mutating. When an accounting window has expired with no
  /// in-flight reservation it rolls at this admission edge; when it has
  /// expired with reservations still outstanding, admission is refused as
  /// `windowBusy` rather than indefinitely extending its wall-clock interval.
  public mutating func admitCPU(
    in job: UInt64, runtime: UInt64, now: UInt64
  ) -> JobCPUAdmissionOutcome {
    guard runtime != 0 else { return .invalidRuntime }
    guard contains(job) else { return .missingJob }
    var validUntil = UInt64.max
    if let failure = cpuAdmissionChainFailure(job, runtime: runtime, now: now, validUntil: &validUntil) {
      switch failure {
      case .windowBusy: return .windowBusy
      case .limitExceeded: return .limitExceeded
      case .accountingOverflow: return .accountingOverflow
      }
    }
    _ = ancestors(of: job) { i in
      if cpuWindowExpired(i, now: now), slots[i].cpuReservedInWindow == 0 {
        slots[i].cpuWindowActive = true
        slots[i].cpuWindowStart = now
        slots[i].cpuUsedInWindow = 0
      } else if let policy = slots[i].policy, policy.cpuWindowNS != 0,
        !slots[i].cpuWindowActive
      {
        slots[i].cpuWindowActive = true
        slots[i].cpuWindowStart = now
        slots[i].cpuUsedInWindow = 0
      }
      slots[i].cpuReservedInWindow += runtime
      return true
    }
    return .admitted(JobCPUAdmission(job: job, reservedNanoseconds: runtime, validUntil: validUntil))
  }

  private func cpuSettlementFailure(
    _ admission: borrowing JobCPUAdmission, consumed: UInt64, cancelling: Bool
  ) -> JobCPUSettlementOutcome? {
    guard contains(admission.job) else { return .missingJob }
    var failure: JobCPUSettlementOutcome?
    _ = ancestors(of: admission.job) { i in
      guard slots[i].cpuReservedInWindow >= admission.reservedNanoseconds else {
        failure = .inconsistentReservation
        return false
      }
      if !cancelling {
        guard consumed <= UInt64.max - slots[i].cpuUsedInWindow,
          consumed <= UInt64.max - slots[i].cpuTime
        else {
          failure = .accountingOverflow
          return false
        }
      }
      return true
    }
    return failure
  }

  private mutating func releaseInvalidCPUAdmission(_ admission: borrowing JobCPUAdmission) {
    guard contains(admission.job) else { return }
    var releasable = true
    _ = ancestors(of: admission.job) { i in
      guard slots[i].cpuReservedInWindow >= admission.reservedNanoseconds else {
        releasable = false
        return false
      }
      return true
    }
    guard releasable else { return }
    _ = ancestors(of: admission.job) { i in
      slots[i].cpuReservedInWindow -= admission.reservedNanoseconds
      return true
    }
  }

  /// Commit the exact consumed part of one admission at its execution
  /// boundary. Validation across the whole ancestry precedes every mutation;
  /// then the full reservation leaves the reservation counter, only consumed
  /// nanoseconds become CPU use, and the unused remainder cannot inflate
  /// either JobInfo.cpuTime or the throttle window. A zero consumed time is
  /// exact for an admitted thread descheduled before it ran. Reporting more
  /// CPU than was reserved is a caller-contract violation: the impossible
  /// charge is refused and the reservation is released rather than leaked
  /// forever as scheduler capacity.
  public mutating func settleCPU(
    _ admission: consuming JobCPUAdmission, consumed: UInt64
  ) -> JobCPUSettlementOutcome {
    if consumed > admission.reservedNanoseconds {
      releaseInvalidCPUAdmission(admission)
      return .invalidRuntime
    }
    if let failure = cpuSettlementFailure(admission, consumed: consumed, cancelling: false) {
      return failure
    }
    _ = ancestors(of: admission.job) { i in
      slots[i].cpuReservedInWindow -= admission.reservedNanoseconds
      slots[i].cpuUsedInWindow += consumed
      slots[i].cpuTime += consumed
      return true
    }
    return .settled
  }

  /// Release one admission whose execution never began. Cancellation is not
  /// CPU consumption and touches neither the throttle-use nor cumulative
  /// accounting counters.
  public mutating func cancelCPUAdmission(
    _ admission: consuming JobCPUAdmission
  ) -> JobCPUSettlementOutcome {
    if let failure = cpuSettlementFailure(admission, consumed: 0, cancelling: true) {
      return failure
    }
    _ = ancestors(of: admission.job) { i in
      slots[i].cpuReservedInWindow -= admission.reservedNanoseconds
      return true
    }
    return .cancelled
  }

  /// Compatibility composition for callers whose admission and execution
  /// boundary are the same serialized edge. New scheduler composition uses
  /// `admitCPU` before dispatch and `settleCPU` at the exact boundary so an
  /// early-running thread does not pay for budget it never consumed.
  public mutating func consumeCPU(in job: UInt64, runtime: UInt64, now: UInt64) -> Bool {
    switch admitCPU(in: job, runtime: runtime, now: now) {
    case .admitted(let admission):
      return settleCPU(admission, consumed: runtime) == .settled
    default:
      return false
    }
  }

  public func cpuUsedInCurrentWindow(of job: UInt64, now: UInt64) -> UInt64? {
    guard let i = index(of: job), live(i), let policy = slots[i].policy else { return nil }
    if policy.cpuWindowNS == 0 { return slots[i].cpuUsedInWindow }
    if !slots[i].cpuWindowActive || now < slots[i].cpuWindowStart
      || (now - slots[i].cpuWindowStart >= policy.cpuWindowNS
        && slots[i].cpuReservedInWindow == 0)
    { return 0 }
    return slots[i].cpuUsedInWindow
  }

  /// Monotonic CPU nanoseconds charged to this job and every descendant.
  /// This is cumulative execution accounting, not the throttle window: window
  /// rollover never decreases it, terminal standing does not erase CPU already
  /// consumed while condemned threads reach their safe points, and overflow
  /// refuses the whole new charge rather than publishing a wrapped total.
  public func cpuTime(of job: UInt64) -> UInt64? {
    guard let i = index(of: job), live(i) else { return nil }
    return slots[i].cpuTime
  }

  @discardableResult
  public mutating func freeze(_ job: UInt64) -> Bool {
    guard let i = index(of: job), live(i), !terminalAt(i) else { return false }
    slots[i].frozen = true
    return true
  }

  @discardableResult
  public mutating func thaw(_ job: UInt64) -> Bool {
    guard let i = index(of: job), live(i), !terminalAt(i) else { return false }
    slots[i].frozen = false
    return true
  }

  public func isFrozen(_ job: UInt64) -> Bool {
    guard var current = index(of: job), live(current) else { return false }
    var steps = 0
    while steps <= slots.count {
      if slots[current].frozen { return true }
      if current == rootSlot { return false }
      current = slots[current].parentSlot
      guard current != -1 else { return false }
      steps += 1
    }
    return false
  }

  /// Frozen subtrees sort before ordinary memory-reclamation candidates.
  public func reclamationRank(of job: UInt64) -> UInt8? {
    guard contains(job) else { return nil }
    return isFrozen(job) ? 0 : 1
  }

  /// Duplicate one live job handle. Terminal standing refuses this admission
  /// even though closing existing handles remains valid: a condemned job must
  /// never gain new object authority while its death publication is pending.
  @discardableResult
  public mutating func duplicateHandle(to job: UInt64) -> Bool {
    guard let i = index(of: job), live(i), !terminalAt(i), slots[i].handles != 0,
      slots[i].handles != .max
    else { return false }
    slots[i].handles += 1
    return true
  }

  /// Close one job handle. When this is the last handle of a kill-on-close
  /// job, terminal standing is installed in the same serialized mutation rather
  /// than left as a separate advisory step: no admission, user return or handle
  /// operation can observe the job as merely closed but not yet condemned. The
  /// process-owner callback receives each newly condemned job exactly as it
  /// does for an explicit `Job.kill`, because this table deliberately does not
  /// own process object identities.
  public mutating func closeHandle(
    to job: UInt64, condemnProcessesInJob: (UInt64) -> Void
  ) -> JobCloseResult? {
    guard let i = index(of: job), live(i), slots[i].handles != 0 else { return nil }
    slots[i].handles -= 1
    if slots[i].handles != 0 { return .open }
    guard slots[i].policy?.killOnClose == true else { return .closedWithoutKill }
    _ = kill(job, condemnProcessesInJob: condemnProcessesInJob)
    return .killProcesses
  }

  /// Close one job handle when the composing process owner tracks membership
  /// globally rather than needing the tree's per-job condemnation callback.
  /// Kill-on-close terminal standing is still installed in this same edge.
  public mutating func closeHandle(to job: UInt64) -> JobCloseResult? {
    closeHandle(to: job, condemnProcessesInJob: { _ in })
  }
}
