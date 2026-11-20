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
      maximumProcesses != 0, maximumThreadsPerProcess != 0, maximumHandlesPerProcess != 0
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

  public init() {}
}

public enum JobCloseResult: Equatable, Sendable {
  case open
  case closedWithoutKill
  case killProcesses
}

/// Fixed-capacity job tree. All stored process and memory totals are
/// aggregate totals for the job's whole subtree; every admission and charge
/// also walks every ancestor, which is what makes inherited ceilings enforceable
/// even when two windows or resource kinds are otherwise incomparable.
public struct JobTable: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<JobSlot>
  private var root: UInt64 = 0

  @unsafe public init(storage: UnsafeMutableBufferPointer<JobSlot>) {
    slots = storage
    for i in slots.indices { slots[i] = JobSlot() }
  }

  private func index(of id: UInt64) -> Int? {
    guard id != 0 else { return nil }
    for i in slots.indices where slots[i].id == id { return i }
    return nil
  }

  private func live(_ i: Int) -> Bool { slots[i].policy != nil }

  private func ancestors(of id: UInt64, body: (Int) -> Bool) -> Bool {
    var current = id
    var steps = 0
    while let i = index(of: current), live(i), steps <= slots.count {
      if !body(i) { return false }
      if current == root { return true }
      current = slots[i].parent
      steps += 1
    }
    return false
  }

  public func contains(_ id: UInt64) -> Bool {
    guard let i = index(of: id) else { return false }
    return live(i)
  }

  @discardableResult
  public mutating func createRoot(id: UInt64, policy: JobPolicy) -> Bool {
    guard id != 0, root == 0, index(of: id) == nil else { return false }
    for i in slots.indices where !live(i) {
      slots[i].id = id
      slots[i].parent = 0
      slots[i].policy = policy
      slots[i].handles = 1
      root = id
      return true
    }
    return false
  }

  @discardableResult
  public mutating func createJob(parent: UInt64, id: UInt64, policy: JobPolicy) -> Bool {
    guard id != 0, parent != 0, id != parent, contains(parent), index(of: id) == nil,
      let parentIndex = index(of: parent), let parentPolicy = slots[parentIndex].policy,
      policy.isWithinCeiling(parentPolicy)
    else { return false }
    for i in slots.indices where !live(i) {
      slots[i].id = id
      slots[i].parent = parent
      slots[i].policy = policy
      slots[i].handles = 1
      return true
    }
    return false
  }

  public func policy(of id: UInt64) -> JobPolicy? {
    guard let i = index(of: id) else { return nil }
    return slots[i].policy
  }

  public func isDescendant(_ candidate: UInt64, of job: UInt64) -> Bool {
    guard contains(candidate), contains(job) else { return false }
    var current = candidate
    var steps = 0
    while steps <= slots.count {
      if current == job { return true }
      guard let i = index(of: current), live(i), current != root else { return false }
      current = slots[i].parent
      steps += 1
    }
    return false
  }

  /// Visit the job and every descendant once. The order is stable storage
  /// order, not a semantic ordering.
  public func forEachJobInSubtree(_ job: UInt64, body: (UInt64) -> Void) -> Bool {
    guard contains(job) else { return false }
    for i in slots.indices where live(i) && isDescendant(slots[i].id, of: job) {
      body(slots[i].id)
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
        let permitted = policy.cpuWindowNS / 1_000_000_000 * policy.cpuLimitPpb
          + policy.cpuWindowNS % 1_000_000_000 * policy.cpuLimitPpb / 1_000_000_000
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
    guard contains(job) else { return false }
    var current = job
    var steps = 0
    while let i = index(of: current), live(i), steps <= slots.count {
      if slots[i].frozen { return true }
      if current == root { return false }
      current = slots[i].parent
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
