/// Numeric ceilings used internally where the specification names an order but
/// not an encoding. A lower band is reclaimed first; a lower I/O number is a
/// lower priority. Ancestor policies are always enforced as additional
/// ceilings, so a child cannot widen any limit it is offered.
public struct JobPolicy: Equatable, Sendable {
  public let memoryLimit: UInt64
  public let jetsamBand: UInt32
  public let qosCeiling: UInt8
  public let cpuLimitPpb: UInt64
  public let cpuWindowNS: UInt64
  public let ioCeiling: UInt8
  public let maximumProcesses: UInt32
  public let maximumThreadsPerProcess: UInt32
  public let maximumHandlesPerProcess: UInt32
  public let entitlementCeiling: UInt64
  public let killOnClose: Bool
  /// Cap on the total deadline-class reservation, in the same parts per
  /// billion of one core as reservationPpb, that processes in this job may
  /// hold at once. Section 12.3 permits the cap but does not require one;
  /// a large value is simply a loose ceiling, not a distinct unlimited mode.
  public let realtimeLimitPpb: UInt64

  public init?(
    memoryLimit: UInt64,
    jetsamBand: UInt32,
    qosCeiling: UInt8,
    cpuLimitPpb: UInt64,
    cpuWindowNS: UInt64,
    ioCeiling: UInt8,
    maximumProcesses: UInt32,
    maximumThreadsPerProcess: UInt32,
    maximumHandlesPerProcess: UInt32,
    entitlementCeiling: UInt64,
    killOnClose: Bool,
    realtimeLimitPpb: UInt64 = .max
  ) {
    guard cpuLimitPpb <= 1_000_000_000,
      cpuLimitPpb == 1_000_000_000 || cpuWindowNS != 0,
      maximumProcesses != 0, maximumProcesses <= 1_048_576,
      maximumThreadsPerProcess != 0, maximumThreadsPerProcess <= 65_536,
      maximumHandlesPerProcess != 0, maximumHandlesPerProcess <= 1_048_576
    else { return nil }
    self.memoryLimit = memoryLimit
    self.jetsamBand = jetsamBand
    self.qosCeiling = qosCeiling
    self.cpuLimitPpb = cpuLimitPpb
    self.cpuWindowNS = cpuWindowNS
    self.ioCeiling = ioCeiling
    self.maximumProcesses = maximumProcesses
    self.maximumThreadsPerProcess = maximumThreadsPerProcess
    self.maximumHandlesPerProcess = maximumHandlesPerProcess
    self.entitlementCeiling = entitlementCeiling
    self.killOnClose = killOnClose
    self.realtimeLimitPpb = realtimeLimitPpb
  }

  /// Whether this policy can live beneath `ceiling`. A child may narrow any
  /// ceiling but may never widen one. Lower jetsam and I/O numbers mean less
  /// protected bands and lower priority; higher QoS numbers mean more urgent
  /// work. CPU windows themselves are measurement intervals, not additional
  /// shares, so they are not ordered against each other.
  public func isWithinCeiling(_ ceiling: JobPolicy) -> Bool {
    memoryLimit <= ceiling.memoryLimit
      && jetsamBand <= ceiling.jetsamBand
      && qosCeiling <= ceiling.qosCeiling
      && cpuLimitPpb <= ceiling.cpuLimitPpb
      && ioCeiling <= ceiling.ioCeiling
      && maximumProcesses <= ceiling.maximumProcesses
      && maximumThreadsPerProcess <= ceiling.maximumThreadsPerProcess
      && maximumHandlesPerProcess <= ceiling.maximumHandlesPerProcess
      && entitlementCeiling & ~ceiling.entitlementCeiling == 0
      && (!ceiling.killOnClose || killOnClose)
      && realtimeLimitPpb <= ceiling.realtimeLimitPpb
  }
}

public struct JobSlot {
  fileprivate var id: UInt64 = 0
  fileprivate var parent: UInt64 = 0
  fileprivate var policy: JobPolicy?
  fileprivate var processes: UInt32 = 0
  fileprivate var memory: UInt64 = 0
  fileprivate var handles: UInt32 = 0
  fileprivate var frozen = false
  fileprivate var cpuWindowActive = false
  fileprivate var cpuWindowStart: UInt64 = 0
  fileprivate var cpuUsedInWindow: UInt64 = 0
  fileprivate var realtimeUsedPpb: UInt64 = 0
  fileprivate var exceptionChannel: UInt64 = 0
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
    slots[slot].parentSlot = -1
    slots[slot].previousSibling = -1
    slots[slot].nextSibling = -1
  }

  private func live(_ i: Int) -> Bool { slots[i].policy != nil }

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
      let parentIndex = index(of: parent), policyWithinAncestry(policy, parent: parent),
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
      slots[slot].realtimeUsedPpb == 0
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

  /// Admit one process and its initial footprint. On failure no counter changes.
  public mutating func addProcess(to job: UInt64, initialFootprint: UInt64) -> Bool {
    guard admissionChainAllows(job, memoryDelta: initialFootprint, processDelta: 1) else { return false }
    return updateChain(job, memoryDelta: initialFootprint, processDelta: 1, remove: false)
  }

  public mutating func removeProcess(from job: UInt64, finalFootprint: UInt64) -> Bool {
    guard contains(job) else { return false }
    return updateChain(job, memoryDelta: finalFootprint, processDelta: 1, remove: true)
  }

  public mutating func growFootprint(of job: UInt64, by delta: UInt64) -> Bool {
    guard delta != 0, admissionChainAllows(job, memoryDelta: delta, processDelta: 0)
    else { return false }
    return updateChain(job, memoryDelta: delta, processDelta: 0, remove: false)
  }

  public mutating func shrinkFootprint(of job: UInt64, by delta: UInt64) -> Bool {
    guard delta != 0, contains(job) else { return false }
    return updateChain(job, memoryDelta: delta, processDelta: 0, remove: true)
  }

  public func canCreateThread(in job: UInt64, existingThreadsInProcess: UInt32) -> Bool {
    ancestors(of: job) { i in
      guard let policy = slots[i].policy else { return false }
      return existingThreadsInProcess < policy.maximumThreadsPerProcess
    }
  }

  public func canInstallHandle(in job: UInt64, existingHandlesInProcess: UInt32) -> Bool {
    ancestors(of: job) { i in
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

  public func allowsQoS(in job: UInt64, qos: UInt8) -> Bool {
    ancestors(of: job) { i in
      guard let policy = slots[i].policy else { return false }
      return qos <= policy.qosCeiling
    }
  }

  /// Tightest realtime reservation cap on the ancestry. Admission of a
  /// deadline thread passes this as jobLimitPpb together with the job's
  /// current reserved total as jobUsedPpb.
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

  private func realtimeChainAllows(_ job: UInt64, request: UInt64, remove: Bool) -> Bool {
    ancestors(of: job) { i in
      guard let policy = slots[i].policy else { return false }
      if remove { return slots[i].realtimeUsedPpb >= request }
      return slots[i].realtimeUsedPpb <= policy.realtimeLimitPpb
        && request <= policy.realtimeLimitPpb - slots[i].realtimeUsedPpb
    }
  }

  /// Atomically charge one deadline reservation to the owning job and every
  /// ancestor. Failure changes no counter.
  @discardableResult
  public mutating func reserveRealtime(in job: UInt64, request: UInt64) -> Bool {
    guard request != 0, request <= 1_000_000_000, contains(job),
      realtimeChainAllows(job, request: request, remove: false)
    else { return false }
    _ = ancestors(of: job) { i in
      slots[i].realtimeUsedPpb += request
      return true
    }
    return true
  }

  /// Release exactly the chain charged by reserveRealtime. Releasing more
  /// than any ancestor holds fails closed without a partial debit.
  @discardableResult
  public mutating func releaseRealtime(in job: UInt64, request: UInt64) -> Bool {
    guard request != 0, contains(job),
      realtimeChainAllows(job, request: request, remove: true)
    else { return false }
    _ = ancestors(of: job) { i in
      slots[i].realtimeUsedPpb -= request
      return true
    }
    return true
  }

  private func realtimeReplacementAllows(
    _ job: UInt64, removing: UInt64, adding: UInt64
  ) -> Bool {
    ancestors(of: job) { i in
      guard let policy = slots[i].policy, slots[i].realtimeUsedPpb >= removing else { return false }
      let afterRemoval = slots[i].realtimeUsedPpb - removing
      return afterRemoval <= policy.realtimeLimitPpb
        && adding <= policy.realtimeLimitPpb - afterRemoval
    }
  }

  /// Atomically replace one reservation along the owning job and every
  /// ancestor. Validation happens before any counter changes, so a failed
  /// replacement leaves the old charge exact rather than half-debited.
  @discardableResult
  public mutating func replaceRealtime(
    in job: UInt64, old: UInt64, with request: UInt64
  ) -> Bool {
    guard old != 0, request != 0, request <= 1_000_000_000, contains(job),
      realtimeReplacementAllows(job, removing: old, adding: request)
    else { return false }
    _ = ancestors(of: job) { i in
      slots[i].realtimeUsedPpb -= old
      slots[i].realtimeUsedPpb += request
      return true
    }
    return true
  }

  /// Install or clear the channel that receives otherwise-unhandled exceptions
  /// for this job. Rights validation belongs to the syscall surface.
  @discardableResult
  public mutating func setExceptionChannel(of job: UInt64, to channel: UInt64) -> Bool {
    guard let i = index(of: job), live(i) else { return false }
    slots[i].exceptionChannel = channel
    return true
  }

  /// Collect nonzero job exception channels nearest-first, starting with the
  /// process's owning job. `output` must have room for the whole chain; failure
  /// writes no partial prefix that routing could mistake for complete fallback.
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

  private func rolledCPUUse(_ i: Int, now: UInt64) -> UInt64 {
    guard let policy = slots[i].policy, policy.cpuWindowNS != 0 else {
      return slots[i].cpuUsedInWindow
    }
    if !slots[i].cpuWindowActive || now < slots[i].cpuWindowStart
      || now - slots[i].cpuWindowStart >= policy.cpuWindowNS
    {
      return 0
    }
    return slots[i].cpuUsedInWindow
  }

  /// Validate every ancestor without changing a window. The job-table lock
  /// serializes this validation with the application below, so success is
  /// atomic and failure changes no counter. No fixed-depth scratch array
  /// truncates a deeper valid ancestry.
  private func cpuAdmissionChainAllows(_ job: UInt64, runtime: UInt64, now: UInt64) -> Bool {
    ancestors(of: job) { i in
      guard let policy = slots[i].policy else { return false }
      let used = rolledCPUUse(i, now: now)
      guard runtime <= .max - used else { return false }
      if policy.cpuLimitPpb != 1_000_000_000 {
        // Exact floor(window * ppb / 1e9). The wide product can overflow a
        // single word for valid policy windows, but the quotient cannot: ppb
        // is itself bounded by the divisor.
        let product = policy.cpuWindowNS.multipliedFullWidth(by: policy.cpuLimitPpb)
        let permitted = UInt64(1_000_000_000).dividingFullWidth(product).quotient
        if used > permitted || runtime > permitted - used { return false }
      }
      return true
    }
  }

  /// Ask before a thread beneath this job may consume runtime in the current
  /// window. A positive amount is charged only after the admission succeeds;
  /// failed admission changes no window. An unlimited policy still advances
  /// its window so diagnostics never read stale time as current use.
  public mutating func consumeCPU(in job: UInt64, runtime: UInt64, now: UInt64) -> Bool {
    guard runtime != 0, contains(job), cpuAdmissionChainAllows(job, runtime: runtime, now: now)
    else { return false }
    _ = ancestors(of: job) { i in
      if let policy = slots[i].policy, policy.cpuWindowNS != 0,
        !slots[i].cpuWindowActive || now < slots[i].cpuWindowStart
          || now - slots[i].cpuWindowStart >= policy.cpuWindowNS
      {
        slots[i].cpuWindowActive = true
        slots[i].cpuWindowStart = now
        slots[i].cpuUsedInWindow = 0
      }
      slots[i].cpuUsedInWindow += runtime
      return true
    }
    return true
  }

  public func cpuUsedInCurrentWindow(of job: UInt64, now: UInt64) -> UInt64? {
    guard let i = index(of: job), live(i), let policy = slots[i].policy else { return nil }
    if policy.cpuWindowNS == 0 { return slots[i].cpuUsedInWindow }
    if !slots[i].cpuWindowActive || now < slots[i].cpuWindowStart
      || now - slots[i].cpuWindowStart >= policy.cpuWindowNS
    { return 0 }
    return slots[i].cpuUsedInWindow
  }

  @discardableResult
  public mutating func freeze(_ job: UInt64) -> Bool {
    guard let i = index(of: job), live(i) else { return false }
    slots[i].frozen = true
    return true
  }

  @discardableResult
  public mutating func thaw(_ job: UInt64) -> Bool {
    guard let i = index(of: job), live(i) else { return false }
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

  @discardableResult
  public mutating func duplicateHandle(to job: UInt64) -> Bool {
    guard let i = index(of: job), live(i), slots[i].handles != 0,
      slots[i].handles != .max
    else { return false }
    slots[i].handles += 1
    return true
  }

  public mutating func closeHandle(to job: UInt64) -> JobCloseResult? {
    guard let i = index(of: job), live(i), slots[i].handles != 0 else { return nil }
    slots[i].handles -= 1
    if slots[i].handles != 0 { return .open }
    return slots[i].policy?.killOnClose == true ? .killProcesses : .closedWithoutKill
  }
}
