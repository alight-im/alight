/// Where one thread resides in a CPU's run queue. This is observational
/// scheduler state for the SMP composition; it carries no mutable access.
public enum SchedulerThreadResidence: Equatable, Sendable {
  case absent, suspended, ready, running, sleeping, receiving, serving
}

/// Single-CPU queue for early kernel threads before the SMP scheduler is
/// online. The boot CPU owns all mutations with interrupts masked. Returns
/// a thread ID for the architecture switch; zero selects the idle context.
public struct BootstrapCPU: ~Copyable {
  fileprivate enum State { case free, suspended, ready, running, sleeping, receiving, serving }
  private struct Slot {
    var id: UInt64 = 0
    var state: State = .free
    var qos: UInt8 = 0
    var inheritedQos: UInt8 = 0
    var workIntervalQos: UInt8 = 0
    var weight: UInt64 = 17
    var slice: UInt64 = 3_000_000
    var served: UInt64 = 0
    var totalService: UInt64 = 0
    var readyAt: UInt64 = 0
    var virtualStart: UInt64 = 0
    var virtualDeadline: UInt64 = 0
    var receiveEpoch: UInt64 = 0
    var executor: UInt8 = .max
    var relativeDeadline: UInt64 = 0
    var period: UInt64 = 0
    var budgetCapacity: UInt64 = 0
    var release: UInt64 = 0
    var remainingBudget: UInt64 = 0
    var periodService: UInt64 = 0
    var reservation: UInt64 = 0
    var deadlineArmed = false
    var userReturnStopped = false
    var extendedVectorMask: UInt8 = 0
    // EEVDF lag frozen when the thread becomes non-runnable. At most one of
    // the two magnitudes is nonzero. The absolute virtual start cannot carry
    // this while the class clock advances for threads that remain runnable.
    var frozenVirtualBehind: UInt64 = 0
    var frozenVirtualAhead: UInt64 = 0
    var hasFrozenVirtualPosition = false
  }
  private var slots = InlineArray<64, Slot>(repeating: Slot())
  /// Occupancy is independent of run state: a bit stays set from create or
  /// migration import until remove/export. The mask lets observational scans
  /// visit resident threads without inspecting every fixed empty slot.
  private var occupiedSlots: UInt64 = 0
  private var clocks = InlineArray<7, UInt64>(repeating: 0)
  private var weights = InlineArray<7, UInt64>(repeating: 0)
  private var active: Int? = nil
  private var starvationQuantum = false
  private var last: UInt64
  private let identity: UInt64
  private var receiveEpoch: UInt64 = 0
  public private(set) var deadlineUsedPpb: UInt64 = 0
  private var thermalPolicy: ThermalThrottlePolicy?
  private var thermalWindowStart: UInt64 = 0
  private var thermalService = InlineArray<7, UInt64>(repeating: 0)

  /// Supply the stable, unique nonzero CPU identity for direct service calls.
  public init(now: UInt64, identity: UInt64 = 0) {
    self.identity = identity
    last = now
    thermalWindowStart = now
  }
  // Mutating reads let Embedded Swift borrow individual inline slots in place.
  public var running: UInt64 {
    mutating get {
      guard let i = active else { return 0 }
      let executor = slots[i].executor
      return slots[executor == .max ? i : Int(executor)].id
    }
  }
  public var charging: UInt64 {
    mutating get {
      if let i = active { return slots[i].id }
      return 0
    }
  }

  /// Exact storage stride of one thread slot for memory-ownership audit.
  /// The type stays private; only its size crosses the module boundary.
  public static var slotStorageBytes: Int { MemoryLayout<Slot>.stride }

  /// Visit the thread id of every occupied slot exactly once for ownership
  /// audit. A slot is occupied from create until remove, regardless of
  /// whether the thread is ready, sleeping, suspended or migrating.
  public func forEachOccupiedSlot(_ body: (UInt64) -> Void) {
    var bits = occupiedSlots
    while bits != 0 {
      let i = bits.trailingZeroBitCount
      body(slots[i].id)
      bits &= bits - 1
    }
  }

  /// Instantaneous runnable load used only as a model-relative balancing
  /// tiebreak. Sleeping, suspended, receiving and donated-server slots are
  /// not independently runnable and therefore contribute nothing.
  public var runnableLoad: UInt32 {
    mutating get {
      var load: UInt32 = 0
      for i in slots.indices
      where (slots[i].state == .ready || slots[i].state == .running)
        && !slots[i].userReturnStopped
      {
        load += 1
      }
      return load
    }
  }

  /// Locate a thread without accounting or otherwise mutating queue state.
  public mutating func residence(of id: UInt64) -> SchedulerThreadResidence {
    guard let i = find(id) else { return .absent }
    switch slots[i].state {
    case .free: return .absent
    case .suspended: return .suspended
    case .ready: return .ready
    case .running: return .running
    case .sleeping: return .sleeping
    case .receiving: return .receiving
    case .serving: return .serving
    }
  }

  /// Visit the effective class of every resident thread once. This is an
  /// observational snapshot under the caller's queue lock: sleeping and
  /// suspended threads count because a later wake can still target this CPU,
  /// and donated or interval-boosted precedence is the class that matters.
  public mutating func forEachResidentEffectiveClass(_ body: (UInt8) -> Void) {
    for i in slots.indices where slots[i].state != .free {
      body(effectiveClass(i))
    }
  }

  /// Whether this resident thread is stopped at the user-return boundary by
  /// job freezing. The bit is independent of wait state: wake, migration and
  /// QoS propagation preserve it, and only the job thaw path may clear it.
  public mutating func isStoppedAtUserReturn(_ id: UInt64) -> Bool? {
    guard let i = find(id), slots[i].state != .free else { return nil }
    return slots[i].userReturnStopped
  }

  /// Current realtime reservation of one resident thread, zero for a thread
  /// outside the deadline class. SMP admission composition reads this before
  /// replacement or teardown; it does not mutate accounting.
  public mutating func realtimeReservationPpb(of id: UInt64) -> UInt64? {
    guard let i = find(id), slots[i].state != .free else { return nil }
    return slots[i].reservation
  }

  /// Mark the scheduler-visible result of the job-freeze user-return gate.
  /// The caller sets this only when the architecture is at that boundary;
  /// freezing a job while a thread runs inside the kernel does not itself
  /// truncate kernel execution. Selection treats the bit as a hard veto.
  @discardableResult
  public mutating func setStoppedAtUserReturn(
    _ id: UInt64, stopped: Bool, now: UInt64
  ) -> Bool {
    guard account(now), let i = find(id), slots[i].state != .free else { return false }
    slots[i].userReturnStopped = stopped
    return true
  }

  private mutating func find(_ id: UInt64) -> Int? {
    guard id != 0 else { return nil }
    for i in slots.indices where slots[i].id == id { return i }
    return nil
  }

  /// Deadline admission is not available before SMP startup.
  public mutating func create(id: UInt64, qos: UInt8, priority: Int = 0, slice: UInt64 = 3_000_000)
    -> Bool
  {
    guard id != 0, find(id) == nil, (SchedClass.background...SchedClass.interactive).contains(qos),
      virtualSlice(slice, priority) != 0
    else { return false }
    for i in slots.indices where slots[i].state == .free {
      slots[i] = Slot(
        id: id, state: .suspended, qos: qos, weight: UInt64(priority + 17), slice: slice)
      occupiedSlots |= UInt64(1) << UInt64(i)
      return true
    }
    return false
  }

  /// Admit one real-time thread on this bootstrap CPU/cluster. The job
  /// reservation totals are maintained by the job object across CPUs; this
  /// early scheduler owns the one-CPU cluster total itself.
  public mutating func createDeadline(
    id: UInt64, budget: UInt64, period: UInt64, deadline: UInt64,
    priority: Int = 0, slice: UInt64 = 3_000_000,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    clusterCapacityPpb: UInt64 = 1_000_000_000
  ) -> Bool {
    let request = reservationPpb(budget, period, deadline)
    guard id != 0, find(id) == nil, request != 0,
      canAdmit(
        request, deadlineUsedPpb, clusterCapacityPpb,
        jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled),
      virtualSlice(slice, priority) != 0
    else { return false }
    for i in slots.indices where slots[i].state == .free {
      slots[i] = Slot(
        id: id, state: .suspended, qos: SchedClass.deadline,
        weight: UInt64(priority + 17), slice: slice)
      slots[i].relativeDeadline = deadline
      slots[i].period = period
      slots[i].budgetCapacity = budget
      slots[i].remainingBudget = budget
      slots[i].reservation = request
      deadlineUsedPpb += request
      occupiedSlots |= UInt64(1) << UInt64(i)
      return true
    }
    return false
  }

  private static func sum(_ a: UInt64, _ b: UInt64) -> UInt64 {
    let (v, overflow) = a.addingReportingOverflow(b)
    return overflow ? .max : v
  }

  private mutating func resetThermalService() {
    for i in thermalService.indices { thermalService[i] = 0 }
  }

  private mutating func advanceThermalWindow(now: UInt64, cursor: inout UInt64) {
    guard let policy = thermalPolicy else { return }
    let boundary = Self.sum(thermalWindowStart, policy.windowNS)
    guard now >= boundary else { return }
    let elapsed = now - thermalWindowStart
    let windows = elapsed / policy.windowNS
    guard windows != 0 else { return }
    thermalWindowStart += windows * policy.windowNS
    resetThermalService()
    if cursor < thermalWindowStart { cursor = thermalWindowStart }
  }

  private mutating func chargeThermal(_ qos: UInt8, elapsed: UInt64) {
    guard thermalPolicy != nil, qos < 7 else { return }
    thermalService[Int(qos)] = Self.sum(thermalService[Int(qos)], elapsed)
  }

  // These helpers borrow the noncopyable queue: passing the nearly 10 KiB
  // BootstrapCPU by value would materialize a full copy in a dispatch-path
  // stack frame. thermalLimit is also always inline because embedded
  // codegen otherwise preserves that copy around the outlined helper call.
  private borrowing func thermalCapPpb(for qos: UInt8) -> UInt32? {
    thermalPolicy?.capPpb(for: qos)
  }

  @inline(__always)
  private borrowing func thermalLimit(for qos: UInt8) -> UInt64? {
    guard let policy = thermalPolicy, let cap = thermalCapPpb(for: qos) else { return nil }
    return thermalRuntimeLimit(windowNS: policy.windowNS, capPpb: cap)
  }

  private mutating func thermalAllows(_ i: Int) -> Bool {
    let qos = effectiveClass(i)
    guard let limit = thermalLimit(for: qos) else { return true }
    return thermalService[Int(qos)] < limit
  }

  /// Install the CPU-time caps selected by the thermal composer. Installing
  /// a policy starts a fresh accounting window; the composer owns the thermal
  /// state machine and cadence, while the run queue owns enforcement.
  public mutating func setThermalThrottlePolicy(
    _ policy: ThermalThrottlePolicy?, now: UInt64
  ) -> Bool {
    if let policy, !policy.isValid { return false }
    guard account(now) else { return false }
    thermalPolicy = policy
    thermalWindowStart = now
    resetThermalService()
    return true
  }

  // Compute floor(17 * runtime / weight) without overflowing at long uptimes.
  private static func scaled(_ runtime: UInt64, _ weight: UInt64) -> UInt64 {
    let (whole, overflow) = (runtime / weight).multipliedReportingOverflow(by: 17)
    return overflow ? .max : sum(whole, runtime % weight * 17 / weight)
  }

  private mutating func effectiveClass(_ i: Int) -> UInt8 {
    if slots[i].qos == SchedClass.deadline {
      return slots[i].remainingBudget == 0 ? SchedClass.interactive : SchedClass.deadline
    }
    return max(max(slots[i].qos, slots[i].inheritedQos), slots[i].workIntervalQos)
  }

  private mutating func account(_ now: UInt64) -> Bool {
    guard now >= last else { return false }
    defer { last = now }
    var cursor = last
    advanceThermalWindow(now: now, cursor: &cursor)
    for i in slots.indices where slots[i].state == .ready || slots[i].state == .running {
      replenishDeadline(i, at: cursor)
    }
    while cursor < now {
      var end = now
      // A waiting exhausted deadline thread changes the interactive weight
      // once when its next period begins, even if the timer arrives late.
      for i in slots.indices where slots[i].state == .ready {
        if slots[i].qos == SchedClass.deadline && slots[i].deadlineArmed
          && slots[i].remainingBudget == 0
        {
          let release = Self.sum(slots[i].release, slots[i].period)
          if release > cursor { end = min(end, release) }
        }
      }
      accountInterval(from: cursor, to: end)
      cursor = end
      for i in slots.indices where slots[i].state == .ready {
        replenishDeadline(i, at: cursor)
      }
    }
    return true
  }

  private mutating func replenishDeadline(_ i: Int, at now: UInt64) {
    guard slots[i].qos == SchedClass.deadline, slots[i].deadlineArmed,
      slots[i].period != 0, now >= slots[i].release
    else { return }
    let elapsed = now - slots[i].release
    guard elapsed >= slots[i].period else { return }
    let old = effectiveClass(i)
    slots[i].release += elapsed / slots[i].period * slots[i].period
    slots[i].remainingBudget = slots[i].budgetCapacity
    slots[i].periodService = 0
    let new = effectiveClass(i)
    if old != new, slots[i].state == .ready || slots[i].state == .running {
      weights[Int(old)] -= slots[i].weight
      weights[Int(new)] += slots[i].weight
      request(i, clocks[Int(new)])
    }
  }

  private mutating func accountInterval(from start: UInt64, to end: UInt64) {
    guard let i = active, end > start else { return }
    let elapsed = end - start
    let old = effectiveClass(i)
    if slots[i].qos != SchedClass.deadline {
      let q = Int(old)
      clocks[q] = Self.sum(clocks[q], Self.scaled(elapsed, weights[q]))
      slots[i].served = Self.sum(slots[i].served, elapsed)
      slots[i].totalService = Self.sum(slots[i].totalService, elapsed)
      chargeThermal(old, elapsed: elapsed)
      return
    }

    let period = slots[i].period
    let budget = slots[i].budgetCapacity
    precondition(slots[i].deadlineArmed && period != 0 && start >= slots[i].release)
    let untilRelease = period - (start - slots[i].release)
    let first = min(elapsed, untilRelease)
    let remaining = slots[i].remainingBudget
    var deadlineService = min(first, remaining)
    let crossedRelease = elapsed >= untilRelease
    let afterRelease = elapsed - first
    var finalPhase = UInt64(0)
    if crossedRelease {
      let fullPeriods = afterRelease / period
      let tail = afterRelease % period
      deadlineService += fullPeriods * budget + min(tail, budget)
      slots[i].release = start + untilRelease + fullPeriods * period
      slots[i].remainingBudget = budget - min(tail, budget)
      slots[i].periodService = min(tail, budget)
      finalPhase = tail < budget ? tail : tail - budget
    } else {
      slots[i].remainingBudget = remaining - deadlineService
      slots[i].periodService = Self.sum(slots[i].periodService, deadlineService)
      if remaining != 0 && first >= remaining { finalPhase = first - remaining }
    }
    let interactiveService = elapsed - deadlineService
    let deadline = Int(SchedClass.deadline)
    let interactive = Int(SchedClass.interactive)
    let deadlineWeight = weights[deadline] + (old == SchedClass.deadline ? 0 : slots[i].weight)
    let interactiveWeight = weights[interactive] + (old == SchedClass.interactive ? 0 : slots[i].weight)
    let deadlineClock = clocks[deadline]
    let interactiveClock = clocks[interactive]
    clocks[deadline] = Self.sum(deadlineClock, Self.scaled(deadlineService, deadlineWeight))
    clocks[interactive] = Self.sum(interactiveClock, Self.scaled(interactiveService, interactiveWeight))

    let new = effectiveClass(i)
    if old != new {
      weights[Int(old)] -= slots[i].weight
      weights[Int(new)] += slots[i].weight
    }
    if crossedRelease || (remaining != 0 && first >= remaining) {
      let service = new == SchedClass.deadline ? deadlineService : interactiveService
      let clock = new == SchedClass.deadline ? deadlineClock : interactiveClock
      let weight = new == SchedClass.deadline ? deadlineWeight : interactiveWeight
      request(i, Self.sum(clock, Self.scaled(service - finalPhase, weight)))
      slots[i].served = finalPhase
    } else {
      slots[i].served = Self.sum(slots[i].served, elapsed)
    }
    slots[i].totalService = Self.sum(slots[i].totalService, elapsed)
    chargeThermal(SchedClass.deadline, elapsed: deadlineService)
    chargeThermal(SchedClass.interactive, elapsed: interactiveService)
  }

  private mutating func request(_ i: Int, _ start: UInt64) {
    slots[i].virtualStart = start
    slots[i].virtualDeadline = Self.sum(
      start, virtualSlice(slots[i].slice, Int(slots[i].weight) - 17))
    slots[i].served = 0
  }

  public mutating func wake(_ id: UInt64, now: UInt64) -> Bool {
    guard let i = executorSlot(id), slots[i].state == .suspended || slots[i].state == .sleeping,
      account(now)
    else { return false }
    makeReady(i, now: now)
    return true
  }

  private mutating func executorSlot(_ id: UInt64) -> Int? {
    guard let i = find(id) else { return nil }
    if slots[i].state == .serving {
      for source in slots.indices where slots[source].executor == UInt8(i) {
        return source
      }
      return nil
    }
    return slots[i].executor == .max ? i : nil
  }

  private static func virtualPosition(clock: UInt64, behind: UInt64, ahead: UInt64) -> UInt64 {
    ahead != 0 ? sum(clock, ahead) : clock - min(clock, behind)
  }

  /// Rebase the frozen position onto the current value of its class clock.
  /// The magnitudes themselves are the portable lag truth; they do not grow
  /// or decay while the thread is non-runnable.
  private mutating func rebaseFrozenVirtualPosition(_ i: Int, class qos: UInt8) {
    let clock = clocks[Int(qos)]
    let start = Self.virtualPosition(
      clock: clock, behind: slots[i].frozenVirtualBehind,
      ahead: slots[i].frozenVirtualAhead)
    slots[i].virtualStart = start
    slots[i].virtualDeadline = Self.sum(
      start, virtualSlice(slots[i].slice, Int(slots[i].weight) - 17))
  }

  /// Freeze the exact lag at the transition out of the runnable set. Without
  /// this, a class clock advanced by other threads would either manufacture
  /// additional positive lag while the thread sleeps or, if clamped at wake,
  /// erase lag the thread had already earned. EEVDF defines eligibility from
  /// the lag at the instant the thread stops being runnable.
  private mutating func freezeVirtualPosition(_ i: Int) {
    let clock = clocks[Int(effectiveClass(i))]
    let start = slots[i].virtualStart
    slots[i].frozenVirtualBehind = start < clock ? clock - start : 0
    slots[i].frozenVirtualAhead = start > clock ? start - clock : 0
    slots[i].hasFrozenVirtualPosition = true
  }

  private mutating func makeReady(_ i: Int, now: UInt64) {
    let old = effectiveClass(i)
    if slots[i].qos == SchedClass.deadline {
      if !slots[i].deadlineArmed {
        slots[i].release = now
        slots[i].remainingBudget = slots[i].budgetCapacity
        slots[i].deadlineArmed = true
      }
      replenishDeadline(i, at: now)
    }
    let new = effectiveClass(i)
    moveClass(i, from: old, to: new)
    let q = Int(new)
    let start = slots[i].hasFrozenVirtualPosition
      ? Self.virtualPosition(
        clock: clocks[q], behind: slots[i].frozenVirtualBehind,
        ahead: slots[i].frozenVirtualAhead)
      : clocks[q]
    request(i, start)
    slots[i].frozenVirtualBehind = 0
    slots[i].frozenVirtualAhead = 0
    slots[i].hasFrozenVirtualPosition = false
    slots[i].state = .ready
    slots[i].readyAt = now
    weights[q] += slots[i].weight
  }

  /// Close the current EEVDF request at its consumed virtual-service position.
  /// Blocking ends a request even when it was partially consumed; a later wake
  /// starts a fresh request from the frozen lag rather than either continuing
  /// stale slice state or discarding the lag.
  private mutating func closeRequest(_ i: Int, now: UInt64) {
    let service = Self.scaled(slots[i].served, slots[i].weight)
    request(i, Self.sum(slots[i].virtualStart, service))
    slots[i].readyAt = now
  }

  private mutating func deschedule(_ i: Int, now: UInt64, freezing: Bool = false) {
    closeRequest(i, now: now)
    if freezing { freezeVirtualPosition(i) }
    active = nil
    starvationQuantum = false
  }

  private mutating func moveClass(_ i: Int, from old: UInt8, to new: UInt8) {
    guard old != new else { return }
    if slots[i].state == .ready || slots[i].state == .running {
      weights[Int(old)] -= slots[i].weight
      weights[Int(new)] += slots[i].weight
    }
    // Each class has its own clock. Preserve the request's lag relative to
    // its old clock rather than comparing absolute timestamps across classes.
    // For a non-runnable thread the frozen magnitudes are already that lag;
    // the absolute start is only a cache rebased onto the new class clock.
    if slots[i].hasFrozenVirtualPosition {
      rebaseFrozenVirtualPosition(i, class: new)
    } else {
      let start = slots[i].virtualStart
      let oldClock = clocks[Int(old)]
      let newClock = clocks[Int(new)]
      let rebased =
        start >= oldClock ? Self.sum(newClock, start - oldClock)
        : newClock - min(newClock, oldClock - start)
      slots[i].virtualStart = rebased
      slots[i].virtualDeadline = Self.sum(
        rebased, virtualSlice(slots[i].slice, Int(slots[i].weight) - 17))
    }
  }

  /// Install or clear a work-interval miss boost. This state is independent
  /// of synchronous-IPC and wait donation so one cannot erase the other.
  /// A boost targets UserInteractive, the highest non-realtime class; an
  /// active deadline thread already outranks it.
  public mutating func propagateWorkIntervalBoost(_ id: UInt64, enabled: Bool, now: UInt64) -> Bool {
    guard account(now), let i = find(id), slots[i].state != .free else { return false }
    let old = effectiveClass(i)
    slots[i].workIntervalQos = enabled ? SchedClass.interactive : 0
    let new = effectiveClass(i)
    moveClass(i, from: old, to: new)
    return true
  }

  /// Install or clear the temporary class computed by WaitPropagation.
  /// Passing nil ends propagation when the wait ends. Deadline threads already
  /// outrank QoS.
  public mutating func propagateQoS(_ id: UInt64, to inherited: UInt8?, now: UInt64) -> Bool {
    guard account(now), let i = find(id), slots[i].state != .free else { return false }
    if let inherited,
      !(SchedClass.background...SchedClass.interactive).contains(inherited)
    { return false }
    let old = effectiveClass(i)
    slots[i].inheritedQos = inherited ?? 0
    let new = effectiveClass(i)
    moveClass(i, from: old, to: new)
    return true
  }

  /// Effective scheduling class of the context currently executing on this
  /// CPU, after deadline-budget exhaustion, wait donation and work-interval
  /// boost. During synchronous-IPC donation this is the caller's donated
  /// context, because that context is what section 12.5 schedules and charges.
  /// Accounting is brought current first so an exhausted deadline never
  /// reports a stale realtime class.
  public mutating func runningEffectiveClass(now: UInt64) -> UInt8? {
    guard account(now), let i = active else { return nil }
    return effectiveClass(i)
  }

  /// Cumulative CPU nanoseconds charged to the thread across every request it
  /// has served, including service donated through direct-service loans, for
  /// as long as the slot lives. Removal retires the total with the slot; a
  /// boundary that reports final accounting must read it before removing.
  public mutating func serviceTime(_ id: UInt64, now: UInt64) -> UInt64? {
    guard account(now), let i = find(id), slots[i].state != .free else { return nil }
    return slots[i].totalService
  }

  /// Record a lazy extended-vector first-use trap for the architectural
  /// thread live on this CPU. Returns true exactly when this trap must enable
  /// the unit, false when the unit is already in the thread's switch mask,
  /// and nil when the named thread is not the running machine thread. During
  /// synchronous-IPC donation the machine thread is the server even though
  /// the caller's scheduling context is executing, and this correctly records
  /// the state on the server.
  public mutating func noteExtendedVectorFirstUse(
    _ unit: ExtendedVectorUnit, thread: UInt64, now: UInt64
  ) -> Bool? {
    guard account(now), thread != 0, running == thread,
      let i = find(thread), slots[i].state != .free
    else { return nil }
    let bit = unit.bit
    if slots[i].extendedVectorMask & bit != 0 { return false }
    slots[i].extendedVectorMask |= bit
    return true
  }

  /// The lazy extended-unit mask that must travel with this thread's machine
  /// frame and limit what every context switch saves for it. Ordinary
  /// floating-point/vector state remains eager and is not represented here.
  public mutating func extendedVectorSaveMask(of id: UInt64) -> UInt8? {
    guard let i = find(id), slots[i].state != .free else { return nil }
    return slots[i].extendedVectorMask
  }

  /// Preflight under the same scheduler lock and timestamp as reclassify.
  public mutating func canReclassify(_ id: UInt64, qos: UInt8, now: UInt64) -> Bool {
    now >= last && find(id) != nil && (SchedClass.background...SchedClass.interactive).contains(qos)
  }

  /// Change the base class of a live thread, ending any realtime reservation
  /// it held. The reservation total is repaid before the class moves, so a
  /// revoked realtime thread rejoins its new band with no deadline state.
  public mutating func reclassify(_ id: UInt64, qos: UInt8, now: UInt64) -> Bool {
    guard account(now), let i = find(id), slots[i].state != .free,
      (SchedClass.background...SchedClass.interactive).contains(qos)
    else { return false }
    let old = effectiveClass(i)
    if slots[i].qos == SchedClass.deadline {
      deadlineUsedPpb -= min(deadlineUsedPpb, slots[i].reservation)
      slots[i].reservation = 0
      slots[i].relativeDeadline = 0
      slots[i].budgetCapacity = 0
      slots[i].remainingBudget = 0
    }
    slots[i].qos = qos
    let new = effectiveClass(i)
    moveClass(i, from: old, to: new)
    return true
  }

  /// Preflight under the same scheduler lock and timestamp as the commit.
  /// `jobUsedPpb` excludes the reservation being replaced.
  public mutating func canReclassifyDeadline(
    _ id: UInt64, budget: UInt64, period: UInt64, deadline: UInt64, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    clusterCapacityPpb: UInt64 = 1_000_000_000
  ) -> Bool {
    guard now >= last, let i = find(id) else { return false }
    return deadlineAdmission(
      i, budget: budget, period: period, deadline: deadline, now: now,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      clusterCapacityPpb: clusterCapacityPpb) != nil
  }

  private mutating func deadlineAdmission(
    _ i: Int, budget: UInt64, period: UInt64, deadline: UInt64, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    clusterCapacityPpb: UInt64
  ) -> (request: UInt64, netUsed: UInt64)? {
    let request = reservationPpb(budget, period, deadline)
    guard request != 0 else { return nil }
    if slots[i].deadlineArmed && period != slots[i].period {
      guard slots[i].qos != SchedClass.deadline, now >= slots[i].release,
        now - slots[i].release >= slots[i].period
      else { return nil }
    }
    let prior = slots[i].qos == SchedClass.deadline ? slots[i].reservation : 0
    let netUsed = deadlineUsedPpb - min(deadlineUsedPpb, prior)
    guard canAdmit(
      request, netUsed, clusterCapacityPpb,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
    else { return nil }
    return (request, netUsed)
  }

  /// Replace the reservation without replenishing service consumed in the
  /// current period, including service before a temporary QoS demotion.
  /// A period change requires revocation and expiry of the previous period.
  /// `jobUsedPpb` excludes the reservation being replaced.
  public mutating func reclassifyDeadline(
    _ id: UInt64, budget: UInt64, period: UInt64, deadline: UInt64, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    clusterCapacityPpb: UInt64 = 1_000_000_000
  ) -> Bool {
    guard account(now), let i = find(id), slots[i].state != .free else { return false }
    guard let (request, netUsed) = deadlineAdmission(
      i, budget: budget, period: period, deadline: deadline, now: now,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      clusterCapacityPpb: clusterCapacityPpb)
    else { return false }
    if slots[i].deadlineArmed, slots[i].qos == SchedClass.deadline,
      slots[i].state != .ready && slots[i].state != .running
    {
      let old = effectiveClass(i)
      replenishDeadline(i, at: now)
      let new = effectiveClass(i)
      moveClass(i, from: old, to: new)
    } else if slots[i].deadlineArmed, slots[i].qos != SchedClass.deadline,
      now - slots[i].release >= slots[i].period
    {
      slots[i].deadlineArmed = false
      slots[i].periodService = 0
    }
    let old = effectiveClass(i)
    let continuing = slots[i].deadlineArmed
    deadlineUsedPpb = netUsed + request
    slots[i].qos = SchedClass.deadline
    slots[i].reservation = request
    slots[i].relativeDeadline = deadline
    slots[i].period = period
    slots[i].budgetCapacity = budget
    if continuing {
      slots[i].remainingBudget = budget - min(budget, slots[i].periodService)
    } else if slots[i].state == .ready || slots[i].state == .running {
      slots[i].release = now
      slots[i].remainingBudget = budget
      slots[i].deadlineArmed = true
    } else {
      slots[i].remainingBudget = 0
      slots[i].deadlineArmed = false
    }
    let new = effectiveClass(i)
    moveClass(i, from: old, to: new)
    return true
  }

  public mutating func sleepRunning(now: UInt64) -> Bool {
    guard let i = active, account(now) else { return false }
    weights[Int(effectiveClass(i))] -= slots[i].weight
    deschedule(i, now: now, freezing: true)
    slots[i].state = .sleeping
    return true
  }

  /// Block any runnable thread. Hosted dispatchers can observe a thread block
  /// while another logical thread is the incumbent; native CPUs use this with
  /// their running thread and get exactly sleepRunning's transition.
  public mutating func sleep(_ id: UInt64, now: UInt64) -> Bool {
    guard let i = executorSlot(id),
      slots[i].state == .ready || slots[i].state == .running, account(now)
    else { return false }
    weights[Int(effectiveClass(i))] -= slots[i].weight
    if active == i {
      deschedule(i, now: now, freezing: true)
    } else {
      closeRequest(i, now: now)
      freezeVirtualPosition(i)
    }
    slots[i].state = .sleeping
    return true
  }

  public mutating func remove(_ id: UInt64, now: UInt64) -> Bool {
    guard let i = find(id), slots[i].executor == .max, slots[i].state != .serving, account(now)
    else { return false }
    if slots[i].state == .ready || slots[i].state == .running {
      weights[Int(effectiveClass(i))] -= slots[i].weight
    }
    if active == i {
      active = nil
      starvationQuantum = false
    }
    deadlineUsedPpb -= min(deadlineUsedPpb, slots[i].reservation)
    slots[i] = Slot()
    occupiedSlots &= ~(UInt64(1) << UInt64(i))
    return true
  }

  private mutating func key(_ i: Int) -> DispatchKey {
    let q = effectiveClass(i)
    let deadline = slots[i].qos == SchedClass.deadline
    return DispatchKey(
      qos: deadline ? SchedClass.deadline : q,
      readySince: slots[i].readyAt, virtualStart: slots[i].virtualStart,
      virtualDeadline: slots[i].virtualDeadline, classVirtualTime: clocks[Int(q)],
      absoluteDeadline: deadline ? Self.sum(slots[i].release, slots[i].relativeDeadline) : 0,
      remainingBudget: deadline ? slots[i].remainingBudget : 0,
      threadId: slots[i].id)
  }

  // Match dispatchBefore's same-class ordering without materializing keys on the kernel stack.
  @inline(never)
  private mutating func beforeInClass(_ a: Int, _ b: Int, _ qos: UInt8) -> Bool {
    if qos == SchedClass.deadline {
      let ad = Self.sum(slots[a].release, slots[a].relativeDeadline)
      let bd = Self.sum(slots[b].release, slots[b].relativeDeadline)
      return ad == bd ? slots[a].id < slots[b].id : ad < bd
    }
    let clock = clocks[Int(qos)]
    let ae = slots[a].virtualStart <= clock
    let be = slots[b].virtualStart <= clock
    if ae != be { return ae }
    if !ae && slots[a].virtualStart != slots[b].virtualStart {
      return slots[a].virtualStart < slots[b].virtualStart
    }
    if slots[a].virtualDeadline != slots[b].virtualDeadline {
      return slots[a].virtualDeadline < slots[b].virtualDeadline
    }
    return slots[a].id < slots[b].id
  }

  @inline(never)
  private mutating func readyEvent(_ j: Int, running i: Int, now: UInt64) -> UInt64 {
    var end = UInt64.max
    if slots[j].qos == SchedClass.deadline && slots[j].deadlineArmed
      && slots[j].remainingBudget == 0
    {
      end = max(now, Self.sum(slots[j].release, slots[j].period))
    }
    let runningClass = effectiveClass(i)
    let readyClass = effectiveClass(j)
    if !starvationQuantum || readyClass == SchedClass.deadline {
      if readyClass > runningClass
        || (readyClass == runningClass && beforeInClass(j, i, runningClass))
      {
        end = now
      }
    }
    let bound = starvationBound(readyClass)
    if !starvationQuantum && runningClass != SchedClass.deadline
      && readyClass < runningClass && bound != 0
    {
      let exactBoundary = Self.sum(slots[j].readyAt, bound)
      let strictBoundary = exactBoundary == .max ? .max : exactBoundary + 1
      end = min(end, max(now, strictBoundary))
    }
    return end
  }

  private mutating func dispatchEligible(_ i: Int) -> Bool {
    !slots[i].userReturnStopped && thermalAllows(i)
  }

  /// Call on wake, block, yield or timer expiry; a preemption before the
  /// end of a request preserves the outstanding virtual deadline.
  public mutating func select(now: UInt64, yield: Bool = false) -> UInt64 {
    guard account(now) else { return running }
    for i in slots.indices where slots[i].state == .ready || slots[i].state == .running {
      replenishDeadline(i, at: now)
    }
    if let i = active {
      if yield || slots[i].served >= slots[i].slice || !dispatchEligible(i) {
        deschedule(i, now: now)
      } else {
        if starvationQuantum {
          var deadlineReady = false
          for j in slots.indices where slots[j].state == .ready {
            if slots[j].qos == SchedClass.deadline && slots[j].remainingBudget > 0 {
              deadlineReady = true
              break
            }
          }
          if !deadlineReady { return running }
        }
        // A deadline may interrupt a starvation grant, but the remaining
        // quantum stays owed and keeps its original waiting age.
        if !starvationQuantum { slots[i].readyAt = now }
      }
      slots[i].state = .ready
    }
    var highest: UInt8 = SchedClass.idle
    for i in slots.indices where slots[i].state == .ready && dispatchEligible(i) {
      highest = max(highest, effectiveClass(i))
    }
    var next: Int?
    for i in slots.indices where slots[i].state == .ready && dispatchEligible(i) {
      if let old = next, !dispatchBefore(key(i), key(old), now, highestClass: highest) { continue }
      next = i
    }
    active = next
    guard let i = next else { return 0 }
    starvationQuantum = effectiveClass(i) < highest && key(i).starvationWait(now) > 0
    let q = Int(effectiveClass(i))
    clocks[q] = max(clocks[q], slots[i].virtualStart)
    slots[i].state = .running
    return running
  }

  /// A lone ordinary thread is tickless unless thermal policy caps its
  /// class. Deadline state changes and thermal cap exhaustion or window
  /// renewal still need one-shot events without a competing thread.
  public mutating func nextSliceEnd(now: UInt64) -> UInt64? {
    guard account(now) else { return nil }
    var end = UInt64.max
    var needsEvent = false
    if let policy = thermalPolicy {
      let boundary = Self.sum(thermalWindowStart, policy.windowNS)
      for i in slots.indices
      where slots[i].state == .ready || slots[i].state == .running {
        if thermalCapPpb(for: effectiveClass(i)) != nil {
          end = min(end, boundary)
          needsEvent = true
          break
        }
      }
    }
    guard let i = active else { return needsEvent ? end : nil }
    replenishDeadline(i, at: now)
    var hasCompetitor = false
    if slots[i].qos == SchedClass.deadline {
      if slots[i].remainingBudget != 0 {
        end = min(end, Self.sum(now, slots[i].remainingBudget))
        needsEvent = true
      }
      end = min(end, Self.sum(slots[i].release, slots[i].period))
      needsEvent = true
    }
    let runningClass = effectiveClass(i)
    if let limit = thermalLimit(for: runningClass) {
      let service = thermalService[Int(runningClass)]
      end = min(end, service >= limit ? now : Self.sum(now, limit - service))
      needsEvent = true
    }
    for j in slots.indices where slots[j].state == .ready {
      hasCompetitor = true
      end = min(end, readyEvent(j, running: i, now: now))
    }
    if hasCompetitor {
      end = min(end, Self.sum(now, slots[i].slice - min(slots[i].slice, slots[i].served)))
      return end
    }
    guard needsEvent else { return nil }
    if end == now && now == .max { return nil }
    return end
  }
}


extension BootstrapCPU {
  /// A quiesced thread's complete run-queue state. The value is valid only
  /// for the exact state it snapshots; export revalidates it before removing
  /// the source slot, so a stale or mutated snapshot fails closed.
  public struct Migration {
    public let thread: UInt64
    fileprivate let state: State
    fileprivate let qos: UInt8
    fileprivate let inheritedQos: UInt8
    fileprivate let workIntervalQos: UInt8
    fileprivate let weight: UInt64
    fileprivate let slice: UInt64
    fileprivate let served: UInt64
    fileprivate let totalService: UInt64
    fileprivate let readyAt: UInt64
    fileprivate let virtualBehind: UInt64
    fileprivate let virtualAhead: UInt64
    fileprivate let virtualLength: UInt64
    fileprivate let relativeDeadline: UInt64
    fileprivate let period: UInt64
    fileprivate let budgetCapacity: UInt64
    fileprivate let release: UInt64
    fileprivate let remainingBudget: UInt64
    fileprivate let periodService: UInt64
    fileprivate let reservation: UInt64
    fileprivate let deadlineArmed: Bool
    fileprivate let userReturnStopped: Bool
    fileprivate let extendedVectorMask: UInt8
    fileprivate let hasFrozenVirtualPosition: Bool

    /// Whether importing this migration makes the thread runnable. Sleeping
    /// and suspended transfers never dispatch by themselves.
    public var isReady: Bool { state == .ready }

    /// Base scheduling class used by the composition's placement filter.
    public var schedulingClass: UInt8 { qos }

    /// Effective class after donation, work-interval boost and deadline
    /// budget exhaustion. Wake placement follows this class because section
    /// 12.2 makes the donation the thread's current scheduling precedence.
    public var effectiveSchedulingClass: UInt8 {
      BootstrapCPU.migrationClass(
        qos: qos, inherited: inheritedQos, workInterval: workIntervalQos,
        remainingBudget: remainingBudget)
    }

    /// Realtime reservation in parts per billion. This is accounting
    /// metadata, not authority: import still performs admission preflight.
    public var realtimeReservationPpb: UInt64 { reservation }

    /// Job-freeze stop state. This travels with the queue slot so thawing the
    /// job cannot accidentally release the thread on the wrong CPU or drop
    /// the stop bit during migration.
    public var isStoppedAtUserReturn: Bool { userReturnStopped }

    /// Lazy SVE/SME/AMX units ever used by the thread. Section 12.10 makes
    /// this exact mask part of migration: the destination machine-frame owner
    /// saves and restores only these units, never the units the thread has
    /// not used and never a mask dropped by queue migration.
    public var extendedVectorSaveMask: UInt8 { extendedVectorMask }
  }

  private static func migrationClass(
    qos: UInt8, inherited: UInt8, workInterval: UInt8, remainingBudget: UInt64
  ) -> UInt8 {
    if qos == SchedClass.deadline {
      return remainingBudget == 0 ? SchedClass.interactive : SchedClass.deadline
    }
    return max(max(qos, inherited), workInterval)
  }

  private static func migratable(_ state: State) -> Bool {
    state == .suspended || state == .ready || state == .sleeping
  }

  private func migrationAdmissionValid(_ migration: Migration) -> Bool {
    guard migration.inheritedQos == 0
      || (SchedClass.background...SchedClass.interactive).contains(migration.inheritedQos),
      migration.workIntervalQos == 0 || migration.workIntervalQos == SchedClass.interactive,
      (1...32).contains(migration.weight), migration.slice != 0,
      (migration.extendedVectorMask & ~UInt8(0b111)) == 0,
      migration.state != .ready || migration.virtualLength != 0,
      migration.virtualBehind == 0 || migration.virtualAhead == 0,
      migration.hasFrozenVirtualPosition == (migration.state == .sleeping)
    else { return false }
    if migration.qos == SchedClass.deadline {
      return migration.reservation == reservationPpb(
        migration.budgetCapacity, migration.period, migration.relativeDeadline)
    }
    return (SchedClass.background...SchedClass.interactive).contains(migration.qos)
      && migration.reservation == 0 && migration.relativeDeadline == 0
      && migration.budgetCapacity == 0 && migration.remainingBudget == 0
  }

  private func hasMigrationSlot() -> Bool {
    for i in slots.indices where slots[i].state == .free { return true }
    return false
  }

  /// Choose the donor's first migratable ready thread in the same order the
  /// dispatcher would consider it. Sleeping and suspended threads are not
  /// work for an idle puller; running threads require machine-level quiescing.
  public mutating func readyMigrationCandidate(now: UInt64) -> UInt64? {
    guard account(now) else { return nil }
    for i in slots.indices where slots[i].state == .ready {
      replenishDeadline(i, at: now)
    }
    var highest: UInt8 = SchedClass.idle
    for i in slots.indices where slots[i].state == .ready && dispatchEligible(i) {
      highest = max(highest, effectiveClass(i))
    }
    var best: Int?
    for i in slots.indices
    where slots[i].state == .ready && slots[i].executor == .max && dispatchEligible(i)
    {
      if let old = best, !dispatchBefore(key(i), key(old), now, highestClass: highest) { continue }
      best = i
    }
    guard let i = best else { return nil }
    return slots[i].id
  }

  /// Capture a non-running, non-donated thread for migration. Running threads
  /// must first be quiesced by the owning CPU; receiving and serving threads
  /// cannot move because their synchronous-IPC donation is CPU-local.
  public mutating func migrationSnapshot(_ id: UInt64, now: UInt64) -> Migration? {
    guard account(now), let i = find(id), slots[i].executor == .max,
      Self.migratable(slots[i].state)
    else { return nil }
    let q = effectiveClass(i)
    let start = slots[i].virtualStart
    let clock = clocks[Int(q)]
    let frozen = slots[i].hasFrozenVirtualPosition
    return Migration(
      thread: slots[i].id,
      state: slots[i].state,
      qos: slots[i].qos,
      inheritedQos: slots[i].inheritedQos,
      workIntervalQos: slots[i].workIntervalQos,
      weight: slots[i].weight,
      slice: slots[i].slice,
      served: slots[i].served,
      totalService: slots[i].totalService,
      readyAt: slots[i].readyAt,
      virtualBehind: frozen ? slots[i].frozenVirtualBehind : (start < clock ? clock - start : 0),
      virtualAhead: frozen ? slots[i].frozenVirtualAhead : (start > clock ? start - clock : 0),
      virtualLength: slots[i].virtualDeadline >= start ? slots[i].virtualDeadline - start : 0,
      relativeDeadline: slots[i].relativeDeadline,
      period: slots[i].period,
      budgetCapacity: slots[i].budgetCapacity,
      release: slots[i].release,
      remainingBudget: slots[i].remainingBudget,
      periodService: slots[i].periodService,
      reservation: slots[i].reservation,
      deadlineArmed: slots[i].deadlineArmed,
      userReturnStopped: slots[i].userReturnStopped,
      extendedVectorMask: slots[i].extendedVectorMask,
      hasFrozenVirtualPosition: frozen)
  }

  private mutating func matches(_ migration: Migration, _ i: Int) -> Bool {
    let start = slots[i].virtualStart
    let q = effectiveClass(i)
    let clock = clocks[Int(q)]
    let frozen = slots[i].hasFrozenVirtualPosition
    let behind = frozen ? slots[i].frozenVirtualBehind : (start < clock ? clock - start : 0)
    let ahead = frozen ? slots[i].frozenVirtualAhead : (start > clock ? start - clock : 0)
    return slots[i].id == migration.thread && slots[i].state == migration.state
      && slots[i].qos == migration.qos && slots[i].inheritedQos == migration.inheritedQos
      && slots[i].workIntervalQos == migration.workIntervalQos
      && slots[i].weight == migration.weight && slots[i].slice == migration.slice
      && slots[i].served == migration.served && slots[i].totalService == migration.totalService
      && slots[i].readyAt == migration.readyAt
      && behind == migration.virtualBehind
      && ahead == migration.virtualAhead
      && (slots[i].virtualDeadline >= start ? slots[i].virtualDeadline - start : 0)
        == migration.virtualLength
      && slots[i].relativeDeadline == migration.relativeDeadline
      && slots[i].period == migration.period && slots[i].budgetCapacity == migration.budgetCapacity
      && slots[i].release == migration.release && slots[i].remainingBudget == migration.remainingBudget
      && slots[i].periodService == migration.periodService
      && slots[i].reservation == migration.reservation
      && slots[i].deadlineArmed == migration.deadlineArmed
      && slots[i].userReturnStopped == migration.userReturnStopped
      && slots[i].extendedVectorMask == migration.extendedVectorMask
      && frozen == migration.hasFrozenVirtualPosition
  }

  /// Preflight destination capacity and realtime admission. The caller holds
  /// source, destination, cluster and job locks across preflight, export and
  /// import; `jobUsedPpb` excludes the reservation being migrated.
  public mutating func canImportMigration(
    _ migration: Migration, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    clusterCapacityPpb: UInt64 = 1_000_000_000
  ) -> Bool {
    guard now >= last, Self.migratable(migration.state), migration.thread != 0,
      find(migration.thread) == nil, hasMigrationSlot(), migrationAdmissionValid(migration),
      virtualSlice(migration.slice, Int(migration.weight) - 17) != 0
    else { return false }
    if migration.reservation == 0 { return true }
    return canAdmit(
      migration.reservation, deadlineUsedPpb, clusterCapacityPpb,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
  }

  /// Remove exactly the preflighted source state. Failure leaves the source
  /// queue unchanged; the caller retains the snapshot and can retry or keep
  /// the thread on its original CPU.
  @discardableResult
  public mutating func exportMigration(_ migration: Migration, now: UInt64) -> Bool {
    guard account(now), let i = find(migration.thread), slots[i].executor == .max,
      matches(migration, i)
    else { return false }
    if slots[i].state == .ready {
      weights[Int(effectiveClass(i))] -= slots[i].weight
    }
    deadlineUsedPpb -= min(deadlineUsedPpb, slots[i].reservation)
    slots[i] = Slot()
    occupiedSlots &= ~(UInt64(1) << UInt64(i))
    return true
  }

  /// Install a preflighted migration. EEVDF lag is rebased onto the
  /// destination class clock rather than copying an absolute virtual time
  /// across independently advancing run queues. Deadline releases use the
  /// system-wide monotonic clock and are caught up before insertion.
  @discardableResult
  public mutating func importMigration(
    _ migration: Migration, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    clusterCapacityPpb: UInt64 = 1_000_000_000
  ) -> Bool {
    guard account(now), canImportMigration(
      migration, now: now, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      clusterCapacityPpb: clusterCapacityPpb)
    else { return false }
    var slot = Slot(
      id: migration.thread, state: migration.state, qos: migration.qos,
      inheritedQos: migration.inheritedQos, workIntervalQos: migration.workIntervalQos,
      weight: migration.weight,
      slice: migration.slice, served: migration.served,
      totalService: migration.totalService, readyAt: migration.readyAt,
      relativeDeadline: migration.relativeDeadline, period: migration.period,
      budgetCapacity: migration.budgetCapacity, release: migration.release,
      remainingBudget: migration.remainingBudget, periodService: migration.periodService,
      reservation: migration.reservation, deadlineArmed: migration.deadlineArmed,
      userReturnStopped: migration.userReturnStopped,
      extendedVectorMask: migration.extendedVectorMask,
      frozenVirtualBehind: migration.virtualBehind,
      frozenVirtualAhead: migration.virtualAhead,
      hasFrozenVirtualPosition: migration.hasFrozenVirtualPosition)

    let oldClass = Self.migrationClass(
      qos: slot.qos, inherited: slot.inheritedQos, workInterval: slot.workIntervalQos,
      remainingBudget: slot.remainingBudget)
    var crossedDeadlineRelease = false
    if slot.qos == SchedClass.deadline, slot.deadlineArmed, slot.period != 0,
      now >= slot.release
    {
      let elapsed = now - slot.release
      if elapsed >= slot.period {
        slot.release += elapsed / slot.period * slot.period
        slot.remainingBudget = slot.budgetCapacity
        slot.periodService = 0
        crossedDeadlineRelease = true
      }
    }
    let q = Self.migrationClass(
      qos: slot.qos, inherited: slot.inheritedQos, workInterval: slot.workIntervalQos,
      remainingBudget: slot.remainingBudget)
    let clock = clocks[Int(q)]
    if crossedDeadlineRelease, oldClass != q, slot.state == .ready {
      slot.virtualStart = clock
      slot.virtualDeadline = Self.sum(
        clock, virtualSlice(slot.slice, Int(slot.weight) - 17))
      slot.served = 0
    } else {
      slot.virtualStart = Self.virtualPosition(
        clock: clock, behind: migration.virtualBehind, ahead: migration.virtualAhead)
      slot.virtualDeadline = Self.sum(
        slot.virtualStart,
        migration.hasFrozenVirtualPosition
          ? virtualSlice(slot.slice, Int(slot.weight) - 17)
          : migration.virtualLength)
    }

    for i in slots.indices where slots[i].state == .free {
      if slot.state == .ready {
        weights[Int(q)] += slot.weight
      }
      deadlineUsedPpb += slot.reservation
      slots[i] = slot
      occupiedSlots |= UInt64(1) << UInt64(i)
      return true
    }
    return false
  }
}

extension BootstrapCPU {
  /// Opaque single-receive token. Service and thread KOIDs are kernel-owned.
  public struct Receiver {
    public let service, thread: UInt64
    fileprivate let cpu, epoch: UInt64
    fileprivate let slot: Int
  }

  public struct Donation {
    public let receiver: Receiver
    public let caller: UInt64
    fileprivate let source: Int
  }

  public mutating func waitForService(_ service: UInt64, now: UInt64) -> Receiver? {
    guard identity != 0, service != 0, receiveEpoch != .max, let i = active,
      slots[i].executor == .max,
      sleepRunning(now: now)
    else { return nil }
    receiveEpoch += 1
    slots[i].receiveEpoch = receiveEpoch
    slots[i].state = .receiving
    return Receiver(
      service: service, thread: slots[i].id, cpu: identity,
      epoch: receiveEpoch, slot: i)
  }

  private mutating func matches(_ wait: Receiver, _ state: State) -> Bool {
    wait.cpu == identity && slots[wait.slot].id == wait.thread
      && slots[wait.slot].state == state && slots[wait.slot].receiveEpoch == wait.epoch
  }

  public mutating func withdraw(_ wait: Receiver, now: UInt64) -> Bool {
    guard matches(wait, .receiving), account(now) else { return false }
    makeReady(wait.slot, now: now)
    return true
  }

  /// The IPC owner holds the service and task locks and masks local interrupts
  /// through the switch. Deliver only to the preflighted, pinned receiver.
  /// On false, delivery must have published nothing. No run queue scan or
  /// reweighting: the caller's existing scheduling slot now executes the server.
  public mutating func call(
    _ service: UInt64, waiting: Receiver, now: UInt64,
    deliver: () -> Bool
  ) -> Donation? {
    guard let i = active, slots[i].executor == .max, service == waiting.service,
      matches(waiting, .receiving), account(now), deliver()
    else { return nil }
    slots[i].executor = UInt8(waiting.slot)
    slots[waiting.slot].state = .serving
    return Donation(receiver: waiting, caller: slots[i].id, source: i)
  }

  private mutating func outstanding(_ loan: Donation) -> Bool {
    matches(loan.receiver, .serving) && slots[loan.source].id == loan.caller
      && slots[loan.source].executor == UInt8(loan.receiver.slot)
  }

  private mutating func restore(_ loan: Donation, now: UInt64) {
    slots[loan.source].executor = .max
    if slots[loan.source].state == .sleeping {
      slots[loan.receiver.slot].state = .sleeping
      makeReady(loan.source, now: now)
    } else {
      makeReady(loan.receiver.slot, now: now)
    }
  }

  public mutating func reply(_ loan: Donation, now: UInt64, deliver: () -> Bool) -> Bool {
    guard active == loan.source, outstanding(loan), account(now), deliver() else { return false }
    restore(loan, now: now)
    return true
  }

  /// Return the loan even if preempted. If active, switch from the worker to
  /// the caller before unmasking interrupts; a late reply cannot deliver data.
  public mutating func revoke(_ loan: Donation, now: UInt64) -> Bool {
    guard outstanding(loan), account(now) else { return false }
    restore(loan, now: now)
    return true
  }
}
