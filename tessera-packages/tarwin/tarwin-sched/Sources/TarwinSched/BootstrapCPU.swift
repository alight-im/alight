/// Where one thread resides in a CPU's run queue. This is observational
/// scheduler state for the SMP composition; it carries no mutable access.
public enum SchedulerThreadResidence: Equatable, Sendable {
  case absent, suspended, ready, running, sleeping, receiving, serving
}

/// One cumulative execution snapshot for frequency-utilization accounting.
/// The counter is the exact scheduler-attributed thread execution on this
/// CPU since the queue's initialization sample. It excludes idle time and is
/// cumulative across thread creation, migration and removal; subtracting two
/// snapshots from the same queue therefore needs no scan of resident or
/// historical threads. It is scheduling-work utilization, not a substitute
/// for ThreadCpu or ProcessCpu accounting and not a claim about interrupt or
/// machine-switch overhead outside the portable scheduler boundary.
public struct SchedulerCPUUtilizationSample: Equatable, Sendable {
  public let at: UInt64
  public let executionNS: UInt64

  public init(at: UInt64, executionNS: UInt64) {
    self.at = at
    self.executionNS = executionNS
  }

  /// Exact busy/elapsed window between an earlier sample from this same CPU
  /// and this sample. Reordered timestamps, a nonmonotonic counter or samples
  /// from different queues are invalid evidence rather than a utilization
  /// estimate.
  public func windowSince(
    _ earlier: SchedulerCPUUtilizationSample
  ) -> (busyNS: UInt64, elapsedNS: UInt64)? {
    guard at >= earlier.at, executionNS >= earlier.executionNS else { return nil }
    return (executionNS - earlier.executionNS, at - earlier.at)
  }
}

/// Single-CPU queue for early kernel threads before the SMP scheduler is
/// online. The boot CPU owns all mutations with interrupts masked. Returns
/// a thread ID for the architecture switch; zero selects the idle context.
public struct BootstrapCPU: ~Copyable {
  fileprivate enum State { case free, suspended, ready, running, sleeping, receiving, serving }
  private struct Slot {
    var id: UInt64 = 0
    // Exact-match identity-index chain. UInt8.max is the empty link; the
    // fixed queue never has more than 64 valid slot numbers.
    var idNext: UInt8 = .max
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
    // Reverse synchronous-service link owned by the receiver slot while it
    // is serving: the caller scheduling slot currently executing its machine
    // thread. This makes operations addressed to the machine thread exact
    // rather than a scan of every resident slot.
    var servingSource: UInt8 = .max
    var relativeDeadline: UInt64 = 0
    var period: UInt64 = 0
    var budgetCapacity: UInt64 = 0
    var release: UInt64 = 0
    var remainingBudget: UInt64 = 0
    var periodService: UInt64 = 0
    var reservation: UInt64 = 0
    var deadlineArmed = false
    var userReturnStopped = false
    var extendedVectors = LazyExtendedVectorState()
    // EEVDF lag frozen when the thread becomes non-runnable. At most one of
    // the two magnitudes is nonzero. The absolute virtual start cannot carry
    // this while the class clock advances for threads that remain runnable.
    var frozenVirtualBehind: UInt64 = 0
    var frozenVirtualAhead: UInt64 = 0
    var hasFrozenVirtualPosition = false
    // Numerator of the not-yet-integer part of 17 times consumed real
    // service divided by this thread's fixed weight. It survives request
    // boundaries so preemption does not discard fractional virtual service.
    var virtualServiceRemainder: UInt64 = 0
    // Position in the per-class runnable ordering heaps. A thread is queued
    // in exactly one heap while its state is ready or running; heapClass is
    // the effective class at insertion. The two heap families make selection
    // logarithmic in the fixed resident-set capacity instead of scanning all
    // slots for every timer, wake or yield.
    var heapClass: UInt8 = .max
    var heapPosition: UInt8 = .max
    var heapEligible = false
  }
  private var slots = InlineArray<64, Slot>(repeating: Slot())
  /// Occupancy is independent of run state: a bit stays set from create or
  /// migration import until remove/export. The mask lets observational scans
  /// visit resident threads without inspecting every fixed empty slot.
  private var occupiedSlots: UInt64 = 0
  // Exact-match thread identity index over the fixed occupied slots. The
  // kernel owns thread IDs, so avalanche mixing makes sequential IDs occupy
  // independent buckets while every lookup remains exact. Chains live in the
  // slots themselves and need no allocation or tombstones.
  private var idBuckets = InlineArray<128, UInt8>(repeating: .max)
  // Resident slots whose base class is Deadline. Most SMP CPUs have none;
  // the mask makes periodic-deadline catch-up cost proportional to realtime
  // residents instead of scanning the whole fixed queue on every accounting
  // event. Effective-class demotions remain visible through budget state.
  private var deadlineSlots: UInt64 = 0
  private var clocks = InlineArray<7, UInt64>(repeating: 0)
  private var weights = InlineArray<7, UInt64>(repeating: 0)
  // Flat per-class binary heaps over slot indices, 64 entries per scheduling
  // class. Eligible EEVDF threads are ordered by virtual deadline; ineligible
  // threads by virtual start. Deadline reservations use only the eligible
  // family ordered by absolute deadline. Positions live in each slot, making
  // removal and key replacement logarithmic without allocation.
  private var eligibleHeaps = InlineArray<448, UInt8>(repeating: 0)
  private var ineligibleHeaps = InlineArray<448, UInt8>(repeating: 0)
  private var eligibleCounts = InlineArray<7, UInt8>(repeating: 0)
  private var ineligibleCounts = InlineArray<7, UInt8>(repeating: 0)
  // Runnable threads vetoed at the user-return boundary, indexed by their
  // queued effective class. This count lets empty or fully frozen classes be
  // skipped without repeatedly dismantling their heaps.
  private var stoppedCounts = InlineArray<7, UInt8>(repeating: 0)
  // Conservative oldest-ready evidence for the three classes that have a
  // section-12.2 starvation bound. A hint may be older than the true minimum
  // after the minimum-thread leaves or resets its request, but never newer:
  // insertion lowers it and a scan recomputes it. That makes a negative
  // answer exact without paying a second ordered heap on every dispatch.
  private var starvationReadyHints = InlineArray<7, UInt64>(repeating: .max)
  // Fixed-slot fractional class-clock state. The denominator is the last
  // nonzero aggregate weight; conversion at a weight change is floored,
  // keeping the integer clock monotone without allocation or widening state.
  private var clockRemainders = InlineArray<7, UInt64>(repeating: 0)
  private var clockRemainderWeights = InlineArray<7, UInt64>(repeating: 0)
  private var active: Int? = nil
  private var starvationQuantum = false
  private var executedThreadNS: UInt64 = 0
  private let initializedAt: UInt64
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
    initializedAt = now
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
      for qos in 1...Int(SchedClass.deadline) {
        var ordinal = 0
        while ordinal < totalRunHeapCount(qos) {
          let i = runHeapEntry(qos, ordinal: ordinal)
          if (slots[i].state == .ready || slots[i].state == .running)
            && !slots[i].userReturnStopped
          {
            load += 1
          }
          ordinal += 1
        }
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
    var bits = occupiedSlots
    while bits != 0 {
      let i = bits.trailingZeroBitCount
      body(effectiveClass(i))
      bits &= bits - 1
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
    let wasStopped = slots[i].userReturnStopped
    slots[i].userReturnStopped = stopped
    if wasStopped != stopped, queuedInRunHeap(i) {
      let qos = Int(slots[i].heapClass)
      if stopped { stoppedCounts[qos] += 1 }
      else if stoppedCounts[qos] != 0 { stoppedCounts[qos] -= 1 }
    }
    return true
  }

  @inline(__always)
  private static func idBucket(_ id: UInt64) -> Int {
    Int(mixedKernelThreadID(id) & 127)
  }

  private mutating func linkID(_ i: Int) {
    let bucket = Self.idBucket(slots[i].id)
    slots[i].idNext = idBuckets[bucket]
    idBuckets[bucket] = UInt8(i)
  }

  private mutating func unlinkID(_ i: Int) {
    let bucket = Self.idBucket(slots[i].id)
    var previous = UInt8.max
    var current = idBuckets[bucket]
    while current != .max {
      if current == UInt8(i) {
        let next = slots[Int(current)].idNext
        if previous == .max {
          idBuckets[bucket] = next
        } else {
          slots[Int(previous)].idNext = next
        }
        slots[i].idNext = .max
        return
      }
      previous = current
      current = slots[Int(current)].idNext
    }
    slots[i].idNext = .max
  }

  private mutating func find(_ id: UInt64) -> Int? {
    guard id != 0 else { return nil }
    var current = idBuckets[Self.idBucket(id)]
    while current != .max {
      let i = Int(current)
      if slots[i].id == id { return i }
      current = slots[i].idNext
    }
    return nil
  }

  @inline(__always)
  private static func slotBit(_ i: Int) -> UInt64 {
    UInt64(1) << UInt64(i)
  }

  /// First free fixed slot, or nil at the explicit capacity. The occupancy
  /// mask is maintained at create/remove and migration import/export, so
  /// allocation never scans unrelated resident slots.
  private func firstFreeSlot() -> Int? {
    occupiedSlots == .max ? nil : (~occupiedSlots).trailingZeroBitCount
  }

  private mutating func markDeadlineSlot(_ i: Int) {
    deadlineSlots |= Self.slotBit(i)
  }

  private mutating func clearDeadlineSlot(_ i: Int) {
    deadlineSlots &= ~Self.slotBit(i)
  }

  /// Deadline admission is not available before SMP startup.
  public mutating func create(id: UInt64, qos: UInt8, priority: Int = 0, slice: UInt64 = 3_000_000)
    -> Bool
  {
    guard id != 0, find(id) == nil, (SchedClass.background...SchedClass.interactive).contains(qos),
      virtualSlice(slice, priority) != 0
    else { return false }
    guard let i = firstFreeSlot() else { return false }
    slots[i] = Slot(
      id: id, state: .suspended, qos: qos, weight: UInt64(priority + 17), slice: slice)
    linkID(i)
    occupiedSlots |= UInt64(1) << UInt64(i)
    return true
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
    guard let i = firstFreeSlot() else { return false }
    slots[i] = Slot(
      id: id, state: .suspended, qos: SchedClass.deadline,
      weight: UInt64(priority + 17), slice: slice)
    slots[i].relativeDeadline = deadline
    slots[i].period = period
    slots[i].budgetCapacity = budget
    slots[i].remainingBudget = budget
    slots[i].reservation = request
    deadlineUsedPpb += request
    linkID(i)
    markDeadlineSlot(i)
    occupiedSlots |= UInt64(1) << UInt64(i)
    return true
  }

  private static func sum(_ a: UInt64, _ b: UInt64) -> UInt64 {
    let (v, overflow) = a.addingReportingOverflow(b)
    return overflow ? .max : v
  }

  private mutating func resetThermalService() {
    for i in thermalService.indices { thermalService[i] = 0 }
  }

  private mutating func advanceThermalWindow(now: UInt64) {
    guard let policy = thermalPolicy else { return }
    let boundary = Self.sum(thermalWindowStart, policy.windowNS)
    guard now >= boundary else { return }
    let elapsed = now - thermalWindowStart
    let windows = elapsed / policy.windowNS
    guard windows != 0 else { return }
    thermalWindowStart += windows * policy.windowNS
    resetThermalService()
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

  // Invert the carried class-clock fraction for a positive virtual-time
  // distance: the first real-time delta whose scaled value reaches it,
  // saturated rather than overflowing. With remainder r and aggregate weight
  // w, one real delta dt advances floor((17 * dt + r) / w) virtual units.
  private static func realTime(
    forVirtualDelta delta: UInt64, weight: UInt64, remainder: UInt64
  ) -> UInt64 {
    guard delta != 0, weight != 0 else { return 0 }
    let product = delta.multipliedFullWidth(by: weight)
    var high = product.high
    var low = product.low
    if low < remainder {
      low = low &- remainder
      high &-= 1
    } else {
      low -= remainder
    }
    // Subtracting the carried numerator can borrow exactly across the
    // 17×2^64 boundary, so the overflow test belongs after that borrow.
    guard high < 17 else { return .max }
    let division = divideFullWidthBySmall(high: high, low: low, divisor: 17)
    if division.remainder == 0 { return division.quotient }
    return division.quotient == .max ? .max : division.quotient + 1
  }

  /// Convert the carried fractional value when the aggregate denominator
  /// changes. Conversion happens at the weight-change instant, so it is valid
  /// to perform lazily before the next advance or prediction: no time can be
  /// attributed to either denominator in zero elapsed time.
  private mutating func normalizeClassClockRemainder(_ q: Int, weight: UInt64) {
    guard weight != 0, clockRemainderWeights[q] != weight else { return }
    let old = clockRemainderWeights[q]
    clockRemainders[q] = old == 0 ? 0 : clockRemainders[q] * weight / old
    clockRemainderWeights[q] = weight
  }

  /// Advance one class clock by real execution time while carrying the
  /// fractional numerator across scheduler events. Without this carry every
  /// preemption or timer probe would round the class clock down again and
  /// make EEVDF eligibility depend on event splitting rather than service.
  private static func scaledCarrying(
    _ elapsed: UInt64, weight: UInt64, remainder: UInt64
  ) -> (advance: UInt64, remainder: UInt64) {
    guard weight != 0 else { return (0, remainder) }
    let whole = elapsed / weight
    let partial = elapsed % weight
    let wholeScaled = whole.multipliedReportingOverflow(by: 17)
    var advance = wholeScaled.overflow ? .max : wholeScaled.partialValue
    let numerator = remainder + partial * 17
    advance = sum(advance, numerator / weight)
    return (advance, numerator % weight)
  }

  private mutating func advanceClassClock(_ q: Int, elapsed: UInt64, weight: UInt64) {
    guard weight != 0 else { return }
    normalizeClassClockRemainder(q, weight: weight)
    guard elapsed != 0 else { return }
    let scaled = Self.scaledCarrying(elapsed, weight: weight, remainder: clockRemainders[q])
    clockRemainders[q] = scaled.remainder
    clocks[q] = Self.sum(clocks[q], scaled.advance)
  }

  private mutating func advanceClassClock(_ q: Int, elapsed: UInt64) {
    advanceClassClock(q, elapsed: elapsed, weight: weights[q])
  }

  /// Exact integer part of this thread's scaled service for the segment just
  /// closed, carrying the fractional numerator across request boundaries.
  private mutating func closeScaledService(_ i: Int) -> UInt64 {
    let weight = slots[i].weight
    let whole = slots[i].served / weight
    let remainder = slots[i].served % weight
    let wholeScaled = whole.multipliedReportingOverflow(by: 17)
    var service = wholeScaled.overflow ? .max : wholeScaled.partialValue
    let numerator = slots[i].virtualServiceRemainder + remainder * 17
    service = Self.sum(service, numerator / weight)
    slots[i].virtualServiceRemainder = numerator % weight
    return service
  }

  private mutating func effectiveClass(_ i: Int) -> UInt8 {
    if slots[i].qos == SchedClass.deadline {
      return slots[i].remainingBudget == 0 ? SchedClass.interactive : SchedClass.deadline
    }
    return max(max(slots[i].qos, slots[i].inheritedQos), slots[i].workIntervalQos)
  }

  @inline(__always)
  private static func heapIndex(_ qos: Int, _ position: Int) -> Int {
    qos * 64 + position
  }

  private mutating func heapCount(_ qos: Int, eligible: Bool) -> Int {
    Int(eligible ? eligibleCounts[qos] : ineligibleCounts[qos])
  }

  private mutating func setHeapCount(_ qos: Int, eligible: Bool, _ count: Int) {
    if eligible { eligibleCounts[qos] = UInt8(count) }
    else { ineligibleCounts[qos] = UInt8(count) }
  }

  private mutating func heapValue(_ qos: Int, _ position: Int, eligible: Bool) -> Int {
    let at = Self.heapIndex(qos, position)
    return Int(eligible ? eligibleHeaps[at] : ineligibleHeaps[at])
  }

  private mutating func placeHeapValue(
    _ index: Int, _ qos: Int, _ position: Int, eligible: Bool
  ) {
    let at = Self.heapIndex(qos, position)
    if eligible { eligibleHeaps[at] = UInt8(index) }
    else { ineligibleHeaps[at] = UInt8(index) }
    slots[index].heapClass = UInt8(qos)
    slots[index].heapPosition = UInt8(position)
    slots[index].heapEligible = eligible
  }

  private mutating func heapBefore(_ lhs: Int, _ rhs: Int, qos: Int, eligible: Bool) -> Bool {
    if qos == Int(SchedClass.deadline) {
      let leftDeadline = Self.sum(slots[lhs].release, slots[lhs].relativeDeadline)
      let rightDeadline = Self.sum(slots[rhs].release, slots[rhs].relativeDeadline)
      return leftDeadline == rightDeadline ? slots[lhs].id < slots[rhs].id
        : leftDeadline < rightDeadline
    }
    if !eligible && slots[lhs].virtualStart != slots[rhs].virtualStart {
      return slots[lhs].virtualStart < slots[rhs].virtualStart
    }
    if slots[lhs].virtualDeadline != slots[rhs].virtualDeadline {
      return slots[lhs].virtualDeadline < slots[rhs].virtualDeadline
    }
    return slots[lhs].id < slots[rhs].id
  }

  private mutating func repairHeap(
    _ index: Int, from: Int, qos: Int, eligible: Bool, count: Int
  ) {
    var position = from
    while position > 0 {
      let parent = (position - 1) / 2
      let other = heapValue(qos, parent, eligible: eligible)
      guard heapBefore(index, other, qos: qos, eligible: eligible) else { break }
      placeHeapValue(other, qos, position, eligible: eligible)
      position = parent
    }
    while position * 2 + 1 < count {
      var child = position * 2 + 1
      if child + 1 < count,
        heapBefore(
          heapValue(qos, child + 1, eligible: eligible),
          heapValue(qos, child, eligible: eligible), qos: qos, eligible: eligible)
      {
        child += 1
      }
      let other = heapValue(qos, child, eligible: eligible)
      guard heapBefore(other, index, qos: qos, eligible: eligible) else { break }
      placeHeapValue(other, qos, position, eligible: eligible)
      position = child
    }
    placeHeapValue(index, qos, position, eligible: eligible)
  }

  private mutating func queuedInRunHeap(_ i: Int) -> Bool {
    slots[i].heapClass != .max
  }

  private mutating func insertRunHeap(_ i: Int, qos: Int) {
    guard !queuedInRunHeap(i) else { return }
    let eligible = qos == Int(SchedClass.deadline) || slots[i].virtualStart <= clocks[qos]
    let count = heapCount(qos, eligible: eligible)
    guard count < 64 else { return }
    repairHeap(i, from: count, qos: qos, eligible: eligible, count: count + 1)
    setHeapCount(qos, eligible: eligible, count + 1)
    if starvationBound(UInt8(qos)) != 0,
      slots[i].readyAt < starvationReadyHints[qos]
    {
      starvationReadyHints[qos] = slots[i].readyAt
    }
    if slots[i].userReturnStopped { stoppedCounts[qos] += 1 }
  }

  private mutating func removeRunHeap(_ i: Int) {
    guard queuedInRunHeap(i) else { return }
    let qos = Int(slots[i].heapClass)
    let eligible = slots[i].heapEligible
    let position = Int(slots[i].heapPosition)
    let count = heapCount(qos, eligible: eligible) - 1
    if position < count {
      let moved = heapValue(qos, count, eligible: eligible)
      repairHeap(moved, from: position, qos: qos, eligible: eligible, count: count)
    }
    setHeapCount(qos, eligible: eligible, count)
    if slots[i].userReturnStopped, stoppedCounts[qos] != 0 { stoppedCounts[qos] -= 1 }
    slots[i].heapClass = .max
    slots[i].heapPosition = .max
    slots[i].heapEligible = false
  }

  private mutating func updateRunHeap(_ i: Int) {
    guard queuedInRunHeap(i) else { return }
    let qos = Int(slots[i].heapClass)
    removeRunHeap(i)
    insertRunHeap(i, qos: qos)
  }

  private mutating func migrateEligibleRunHeapEntries(_ qos: Int) {
    guard qos != Int(SchedClass.deadline) else { return }
    while heapCount(qos, eligible: false) != 0 {
      let root = heapValue(qos, 0, eligible: false)
      guard slots[root].virtualStart <= clocks[qos] else { return }
      removeRunHeap(root)
      insertRunHeap(root, qos: qos)
    }
  }

  private mutating func migrateAllEligibleRunHeapEntries() {
    for qos in 1...Int(SchedClass.deadline) { migrateEligibleRunHeapEntries(qos) }
  }

  private func totalRunHeapCount(_ qos: Int) -> Int {
    Int(eligibleCounts[qos]) + Int(ineligibleCounts[qos])
  }

  /// Return one queued slot by ordinal within a class, eligible entries first.
  /// This is an enumeration primitive for rare scans, not dispatcher order:
  /// each heap only promises its root ordering. It keeps those scans
  /// proportional to runnable occupancy instead of the fixed slot capacity.
  private mutating func runHeapEntry(_ qos: Int, ordinal: Int) -> Int {
    let eligibleCount = Int(eligibleCounts[qos])
    return ordinal < eligibleCount
      ? heapValue(qos, ordinal, eligible: true)
      : heapValue(qos, ordinal - eligibleCount, eligible: false)
  }

  private mutating func thermalClassOpen(_ qos: Int) -> Bool {
    guard let limit = thermalLimit(for: UInt8(qos)) else { return true }
    return thermalService[qos] < limit
  }

  private mutating func peekBestRunHeapEntry(_ qos: Int) -> Int? {
    migrateEligibleRunHeapEntries(qos)
    if heapCount(qos, eligible: true) != 0 { return heapValue(qos, 0, eligible: true) }
    guard qos != Int(SchedClass.deadline), heapCount(qos, eligible: false) != 0 else { return nil }
    return heapValue(qos, 0, eligible: false)
  }

  /// Return the first candidate in exact class order that is not vetoed at
  /// the user-return boundary. Stopped entries are temporarily removed only
  /// while probing and then restored; ordinary selections cost one heap-root
  /// read. Thermal exclusion is class-wide and is checked before the probe.
  private mutating func bestDispatchableRunHeapEntry(_ qos: Int) -> Int? {
    guard thermalClassOpen(qos),
      totalRunHeapCount(qos) > Int(stoppedCounts[qos])
    else { return nil }
    var skipped = InlineArray<64, UInt8>(repeating: 0)
    var skippedCount = 0
    var result: Int?
    while let root = peekBestRunHeapEntry(qos) {
      if !slots[root].userReturnStopped {
        result = root
        break
      }
      removeRunHeap(root)
      skipped[skippedCount] = UInt8(root)
      skippedCount += 1
    }
    for index in 0..<skippedCount {
      insertRunHeap(Int(skipped[index]), qos: qos)
    }
    return result
  }

  private mutating func account(_ now: UInt64) -> Bool {
    guard now >= last else { return false }
    defer { last = now }
    var cursor = last
    advanceThermalWindow(now: now)
    // Ready threads consume no budget, so their missed releases can be caught
    // up immediately. The running thread cannot: accountInterval reconstructs
    // its budget consumption through every period in the unaccounted span.
    var initialDeadlineBits = deadlineSlots
    while initialDeadlineBits != 0 {
      let i = initialDeadlineBits.trailingZeroBitCount
      if slots[i].state == .ready { replenishDeadline(i, at: cursor) }
      initialDeadlineBits &= initialDeadlineBits - 1
    }
    while cursor < now {
      var end = now
      // Expired thermal windows do not erase scheduler or CPU-time service.
      // Their service is irrelevant to the current cap; split once at the
      // live window boundary so only execution in that window is charged.
      if thermalPolicy != nil, cursor < thermalWindowStart {
        end = min(end, thermalWindowStart)
      }
      // A waiting exhausted deadline thread changes the interactive weight
      // once when its next period begins, even if the timer arrives late.
      var exhaustedDeadlineBits = deadlineSlots
      while exhaustedDeadlineBits != 0 {
        let i = exhaustedDeadlineBits.trailingZeroBitCount
        if slots[i].state == .ready && slots[i].deadlineArmed
          && slots[i].remainingBudget == 0
        {
          let release = Self.sum(slots[i].release, slots[i].period)
          if release > cursor { end = min(end, release) }
        }
        exhaustedDeadlineBits &= exhaustedDeadlineBits - 1
      }
      accountInterval(
        from: cursor, to: end,
        chargeThermal: thermalPolicy == nil || cursor >= thermalWindowStart)
      cursor = end
      var boundaryDeadlineBits = deadlineSlots
      while boundaryDeadlineBits != 0 {
        let i = boundaryDeadlineBits.trailingZeroBitCount
        if slots[i].state == .ready { replenishDeadline(i, at: cursor) }
        boundaryDeadlineBits &= boundaryDeadlineBits - 1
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
    if slots[i].state == .ready || slots[i].state == .running {
      if old != new {
        removeRunHeap(i)
        weights[Int(old)] -= slots[i].weight
        weights[Int(new)] += slots[i].weight
        request(i, clocks[Int(new)])
        insertRunHeap(i, qos: Int(new))
      } else {
        // A periodic deadline release advances the absolute EDF key even when
        // replenishment does not change the effective scheduling class.
        updateRunHeap(i)
      }
    }
  }

  private mutating func accountInterval(
    from start: UInt64, to end: UInt64, chargeThermal shouldChargeThermal: Bool
  ) {
    guard let i = active, end > start else { return }
    let elapsed = end - start
    executedThreadNS = Self.sum(executedThreadNS, elapsed)
    let old = effectiveClass(i)
    if slots[i].qos != SchedClass.deadline {
      let q = Int(old)
      advanceClassClock(q, elapsed: elapsed)
      slots[i].served = Self.sum(slots[i].served, elapsed)
      slots[i].totalService = Self.sum(slots[i].totalService, elapsed)
      if shouldChargeThermal { chargeThermal(old, elapsed: elapsed) }
      return
    }

    let period = slots[i].period
    let budget = slots[i].budgetCapacity
    precondition(slots[i].deadlineArmed && period != 0 && start >= slots[i].release)
    let untilRelease = period - min(period, start - slots[i].release)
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

    // Within every deadline phase of this compressed span the running thread
    // is present in the deadline weight; within every interactive phase it is
    // present in the interactive weight. Each denominator is therefore constant
    // for all service charged to that class, however many periods the span
    // covers. Carrying each fractional numerator makes the result independent
    // of observer probes without iterating one period at a time.
    let deadlineWeight = weights[deadline] + (old == SchedClass.deadline ? 0 : slots[i].weight)
    let interactiveWeight = weights[interactive] + (old == SchedClass.interactive ? 0 : slots[i].weight)
    let deadlineClock = clocks[deadline]
    let interactiveClock = clocks[interactive]
    normalizeClassClockRemainder(deadline, weight: deadlineWeight)
    normalizeClassClockRemainder(interactive, weight: interactiveWeight)
    let deadlineRemainder = clockRemainders[deadline]
    let interactiveRemainder = clockRemainders[interactive]
    advanceClassClock(deadline, elapsed: deadlineService, weight: deadlineWeight)
    advanceClassClock(interactive, elapsed: interactiveService, weight: interactiveWeight)

    let new = effectiveClass(i)
    let keyReposition = old != new || crossedRelease || (remaining != 0 && first >= remaining)
    if keyReposition { removeRunHeap(i) }
    if old != new {
      weights[Int(old)] -= slots[i].weight
      weights[Int(new)] += slots[i].weight
    }
    if crossedRelease || (remaining != 0 && first >= remaining) {
      let service = new == SchedClass.deadline ? deadlineService : interactiveService
      let clock = new == SchedClass.deadline ? deadlineClock : interactiveClock
      let weight = new == SchedClass.deadline ? deadlineWeight : interactiveWeight
      let remainder = new == SchedClass.deadline ? deadlineRemainder : interactiveRemainder
      let beforeFinalPhase = service - finalPhase
      let virtualBeforeFinalPhase = Self.scaledCarrying(
        beforeFinalPhase, weight: weight, remainder: remainder).advance
      request(i, Self.sum(clock, virtualBeforeFinalPhase))
      slots[i].served = finalPhase
    } else {
      slots[i].served = Self.sum(slots[i].served, elapsed)
    }
    if keyReposition { insertRunHeap(i, qos: Int(new)) }
    slots[i].totalService = Self.sum(slots[i].totalService, elapsed)
    if shouldChargeThermal {
      chargeThermal(SchedClass.deadline, elapsed: deadlineService)
      chargeThermal(SchedClass.interactive, elapsed: interactiveService)
    }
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
      let source = slots[i].servingSource
      guard source != .max, slots[Int(source)].executor == UInt8(i) else { return nil }
      return Int(source)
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
    insertRunHeap(i, qos: q)
  }

  /// Close the current EEVDF request at its consumed virtual-service position.
  /// Blocking ends a request even when it was partially consumed; a later wake
  /// starts a fresh request from the frozen lag rather than either continuing
  /// stale slice state or discarding the lag.
  private mutating func closeRequest(_ i: Int, now: UInt64) {
    let service = closeScaledService(i)
    request(i, Self.sum(slots[i].virtualStart, service))
    slots[i].readyAt = now
    updateRunHeap(i)
  }

  private mutating func deschedule(_ i: Int, now: UInt64, freezing: Bool = false) {
    closeRequest(i, now: now)
    if freezing { freezeVirtualPosition(i) }
    active = nil
    starvationQuantum = false
  }

  private mutating func moveClass(_ i: Int, from old: UInt8, to new: UInt8) {
    guard old != new else { return }
    let runnable = slots[i].state == .ready || slots[i].state == .running
    if runnable {
      removeRunHeap(i)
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
    if runnable { insertRunHeap(i, qos: Int(new)) }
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

  /// Zero-execution origin of this queue's utilization counter. Cluster
  /// measurement uses it for the first window, making boot-to-now execution
  /// visible without treating a missing caller snapshot as zero elapsed time.
  public func initialUtilizationSample() -> SchedulerCPUUtilizationSample {
    SchedulerCPUUtilizationSample(at: initializedAt, executionNS: 0)
  }

  /// Snapshot this CPU's cumulative scheduler-attributed execution at one
  /// serialized accounting boundary. The frequency composer subtracts two
  /// snapshots from the same queue and aggregates the resulting per-CPU
  /// windows into cluster utilization. Unlike per-thread serviceTime, this
  /// total survives migration, teardown and class changes; unlike observable
  /// resident scans it is constant in the queue's occupancy.
  public mutating func utilizationSample(now: UInt64) -> SchedulerCPUUtilizationSample? {
    guard account(now) else { return nil }
    return SchedulerCPUUtilizationSample(at: now, executionNS: executedThreadNS)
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
    return slots[i].extendedVectors.noteFirstUse(unit)
  }

  /// The lazy extended-unit mask that must travel with this thread's machine
  /// frame and limit what every context switch saves for it. Ordinary
  /// floating-point/vector state remains eager and is not represented here.
  public mutating func extendedVectorSaveMask(of id: UInt64) -> UInt8? {
    guard let i = find(id), slots[i].state != .free else { return nil }
    return slots[i].extendedVectors.saveMask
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
      clearDeadlineSlot(i)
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
    markDeadlineSlot(i)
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
    if old == new { updateRunHeap(i) }
    return true
  }

  public mutating func sleepRunning(now: UInt64) -> Bool {
    guard let i = active, account(now) else { return false }
    weights[Int(effectiveClass(i))] -= slots[i].weight
    deschedule(i, now: now, freezing: true)
    removeRunHeap(i)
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
    removeRunHeap(i)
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
    removeRunHeap(i)
    clearDeadlineSlot(i)
    unlinkID(i)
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
    // An ineligible EEVDF peer does not wait for the incumbent's whole slice
    // when its earlier virtual deadline only lacks eligibility. The class
    // clock advances with the aggregate runnable weight; program the exact
    // first execution instant at which the peer becomes eligible and would
    // win by deadline. Until then eligibility correctly keeps it behind the
    // incumbent regardless of that deadline.
    if !starvationQuantum, readyClass == runningClass, readyClass != SchedClass.deadline {
      let clock = clocks[Int(runningClass)]
      let start = slots[j].virtualStart
      if start > clock {
        let earlierDeadline = slots[j].virtualDeadline != slots[i].virtualDeadline
          ? slots[j].virtualDeadline < slots[i].virtualDeadline
          : slots[j].id < slots[i].id
        if earlierDeadline {
          let weight = weights[Int(runningClass)]
          normalizeClassClockRemainder(Int(runningClass), weight: weight)
          let wait = Self.realTime(
            forVirtualDelta: start - clock, weight: weight,
            remainder: clockRemainders[Int(runningClass)])
          end = min(end, Self.sum(now, wait))
        }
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

  /// Find the strongest strictly starved lower-class candidate. Per-class
  /// ready-age hints give an exact negative answer without touching the
  /// runnable set: when even the oldest possible resident of a class has not
  /// strictly exceeded that class's bound, no scan of that class can find a
  /// candidate. A stale hint costs one scan, which recomputes the minimum;
  /// the starvation decision itself keeps the exact dispatchBefore order.
  private mutating func starvationCandidate(now: UInt64, highest: UInt8) -> Int? {
    guard highest > SchedClass.background else { return nil }
    var best: Int?
    var bestWait: UInt64 = 0
    for heapClass in Int(SchedClass.background)..<Int(highest) {
      let heapClassQos = UInt8(heapClass)
      let bound = starvationBound(heapClassQos)
      guard bound != 0, totalRunHeapCount(heapClass) != 0 else { continue }
      let hint = starvationReadyHints[heapClass]
      // This is exactly the negation of DispatchKey.starvationWait != 0 for
      // every thread whose ready time is at or after the hint. Overflow cannot
      // occur because the subtraction is guarded by now >= hint.
      if now < hint || now - hint <= bound { continue }

      var oldestQueued = UInt64.max
      var ordinal = 0
      while ordinal < totalRunHeapCount(heapClass) {
        let i = runHeapEntry(heapClass, ordinal: ordinal)
        ordinal += 1
        oldestQueued = min(oldestQueued, slots[i].readyAt)
        guard dispatchEligible(i) else { continue }
        let qos = effectiveClass(i)
        guard qos == heapClassQos else { continue }
        let wait = key(i).starvationWait(now)
        guard wait != 0 else { continue }
        guard let old = best else {
          best = i
          bestWait = wait
          continue
        }
        if wait > bestWait
          || (wait == bestWait && dispatchBefore(key(i), key(old), now, highestClass: highest))
        {
          best = i
          bestWait = wait
        }
      }
      // Even a currently stopped or thermally vetoed resident can become
      // dispatchable later without changing its original waiting age. The
      // hint therefore remains the oldest queued resident, not merely the
      // oldest currently eligible one; that is conservative in exactly the
      // direction that cannot miss a starvation boundary.
      starvationReadyHints[heapClass] = oldestQueued
    }
    return best
  }

  /// Choose the next runnable slot from the indexed per-class heaps while
  /// preserving dispatchBefore's cross-class starvation rule. A nonnegative
  /// starvation result means the returned index received a starvation grant.
  private mutating func selectQueuedCandidate(now: UInt64) -> (index: Int?, starvation: Bool) {
    migrateAllEligibleRunHeapEntries()
    var highest = SchedClass.idle
    for reverseQoS in 1...Int(SchedClass.deadline) {
      let qos = Int(SchedClass.deadline) + 1 - reverseQoS
      guard totalRunHeapCount(qos) > Int(stoppedCounts[qos]), thermalClassOpen(qos)
      else { continue }
      highest = UInt8(qos)
      break
    }
    guard highest != SchedClass.idle else { return (nil, false) }
    if highest != SchedClass.deadline,
      let starved = starvationCandidate(now: now, highest: highest)
    {
      return (starved, true)
    }
    for reverseQoS in 1...Int(SchedClass.deadline) {
      let qos = Int(SchedClass.deadline) + 1 - reverseQoS
      guard totalRunHeapCount(qos) > Int(stoppedCounts[qos]) else { continue }
      if let candidate = bestDispatchableRunHeapEntry(qos) { return (candidate, false) }
    }
    return (nil, false)
  }

  /// Call on wake, block, yield or timer expiry; a preemption before the
  /// end of a request preserves the outstanding virtual deadline.
  public mutating func select(now: UInt64, yield: Bool = false) -> UInt64 {
    guard account(now) else { return running }
    var selectDeadlineBits = deadlineSlots
    while selectDeadlineBits != 0 {
      let i = selectDeadlineBits.trailingZeroBitCount
      if slots[i].state == .ready || slots[i].state == .running {
        replenishDeadline(i, at: now)
      }
      selectDeadlineBits &= selectDeadlineBits - 1
    }
    if let i = active {
      if yield || slots[i].served >= slots[i].slice || !dispatchEligible(i) {
        deschedule(i, now: now)
      } else {
        if starvationQuantum && totalRunHeapCount(Int(SchedClass.deadline)) == 0 {
          return running
        }
        // A deadline may interrupt a starvation grant, but the remaining
        // quantum stays owed and keeps its original waiting age.
        if !starvationQuantum { slots[i].readyAt = now }
      }
      slots[i].state = .ready
    }
    let selection = selectQueuedCandidate(now: now)
    active = selection.index
    guard let i = selection.index else { return 0 }
    starvationQuantum = selection.starvation
    let q = Int(effectiveClass(i))
    clocks[q] = max(clocks[q], slots[i].virtualStart)
    migrateEligibleRunHeapEntries(q)
    slots[i].state = .running
    return running
  }

  /// Thermal window renewal is needed only when a runnable resident belongs
  /// to a capped class. Keep the scan out of line: `nextSliceEnd` is on the
  /// timer-programming path and its own frame has a strict embedded budget.
  @inline(never)
  private mutating func thermalRenewalEnd() -> UInt64? {
    guard let policy = thermalPolicy else { return nil }
    let boundary = Self.sum(thermalWindowStart, policy.windowNS)
    for qos in 1...Int(SchedClass.deadline) {
      var ordinal = 0
      while ordinal < totalRunHeapCount(qos) {
        let i = runHeapEntry(qos, ordinal: ordinal)
        if slots[i].state == .ready || slots[i].state == .running,
          thermalCapPpb(for: effectiveClass(i)) != nil
        { return boundary }
        ordinal += 1
      }
    }
    return nil
  }

  /// Earliest event caused by a ready competitor. Outlining the scan keeps
  /// only its result in the public timer-programming frame; `readyEvent` is
  /// already the exact per-competitor ordering helper.
  @inline(never)
  private mutating func competitorEventEnd(
    running i: Int, now: UInt64
  ) -> (end: UInt64, hasCompetitor: Bool) {
    var end = UInt64.max
    var hasCompetitor = false
    for qos in 1...Int(SchedClass.deadline) {
      var ordinal = 0
      while ordinal < totalRunHeapCount(qos) {
        let j = runHeapEntry(qos, ordinal: ordinal)
        ordinal += 1
        guard slots[j].state == .ready, dispatchEligible(j) else { continue }
        hasCompetitor = true
        end = min(end, readyEvent(j, running: i, now: now))
      }
    }
    return (end, hasCompetitor)
  }

  /// A lone ordinary thread is tickless unless thermal policy caps its
  /// class. Deadline state changes and thermal cap exhaustion or window
  /// renewal still need one-shot events without a competing thread.
  public mutating func nextSliceEnd(now: UInt64) -> UInt64? {
    guard account(now) else { return nil }
    var end = UInt64.max
    var needsEvent = false
    if let renewal = thermalRenewalEnd() {
      end = renewal
      needsEvent = true
    }
    guard let i = active else { return needsEvent ? end : nil }
    replenishDeadline(i, at: now)
    if slots[i].qos == SchedClass.deadline {
      if slots[i].remainingBudget != 0 {
        end = min(end, Self.sum(now, slots[i].remainingBudget))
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
    let competition = competitorEventEnd(running: i, now: now)
    end = min(end, competition.end)
    if competition.hasCompetitor {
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
    fileprivate let virtualServiceRemainder: UInt64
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
      migration.virtualServiceRemainder < migration.weight,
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
    occupiedSlots != .max
  }

  /// Catch up ready deadline residents using the realtime occupancy mask.
  /// Migration observation must see the same release state as dispatch, but
  /// must not pay a scan of empty slots or non-deadline residents for it.
  private mutating func replenishReadyDeadlines(at now: UInt64) {
    var bits = deadlineSlots
    while bits != 0 {
      let i = bits.trailingZeroBitCount
      if slots[i].state == .ready { replenishDeadline(i, at: now) }
      bits &= bits - 1
    }
  }

  /// Choose the donor's first migratable ready thread in the same order the
  /// dispatcher would consider it. Sleeping and suspended threads are not
  /// work for an idle puller; running threads require machine-level quiescing.
  public mutating func readyMigrationCandidate(now: UInt64) -> UInt64? {
    guard account(now) else { return nil }
    replenishReadyDeadlines(at: now)
    var highest: UInt8 = SchedClass.idle
    for heapClass in 1...Int(SchedClass.deadline) {
      var ordinal = 0
      while ordinal < totalRunHeapCount(heapClass) {
        let i = runHeapEntry(heapClass, ordinal: ordinal)
        if slots[i].state == .ready, dispatchEligible(i) {
          highest = max(highest, effectiveClass(i))
        }
        ordinal += 1
      }
    }
    var best: Int?
    for heapClass in 1...Int(SchedClass.deadline) {
      var ordinal = 0
      while ordinal < totalRunHeapCount(heapClass) {
        let i = runHeapEntry(heapClass, ordinal: ordinal)
        ordinal += 1
        guard slots[i].state == .ready, slots[i].executor == .max, dispatchEligible(i)
        else { continue }
        if let old = best, !dispatchBefore(key(i), key(old), now, highestClass: highest) { continue }
        best = i
      }
    }
    guard let i = best else { return nil }
    return slots[i].id
  }

  /// Visit every quiesced ready migration candidate in the same order the
  /// dispatcher would consider it, stopping when `body` returns false. The
  /// closure is observational: it may preflight a candidate but must not
  /// mutate this queue. Returns false when the timestamp or an internal
  /// snapshot invariant is rejected; otherwise true even when the closure
  /// stopped the visit early. Iteration uses the runnable heaps and the
  /// realtime occupancy mask, never allocation or a scan proportional to
  /// empty queue storage.
  @discardableResult
  public mutating func forEachReadyMigrationCandidate(
    now: UInt64, _ body: (UInt64, Migration) -> Bool
  ) -> Bool {
    guard account(now) else { return false }
    replenishReadyDeadlines(at: now)
    var emitted = UInt64(0)
    while true {
      var highest: UInt8 = SchedClass.idle
      for heapClass in 1...Int(SchedClass.deadline) {
        var ordinal = 0
        while ordinal < totalRunHeapCount(heapClass) {
          let i = runHeapEntry(heapClass, ordinal: ordinal)
          if slots[i].state == .ready, dispatchEligible(i) {
            highest = max(highest, effectiveClass(i))
          }
          ordinal += 1
        }
      }
      var best: Int?
      for heapClass in 1...Int(SchedClass.deadline) {
        var ordinal = 0
        while ordinal < totalRunHeapCount(heapClass) {
          let i = runHeapEntry(heapClass, ordinal: ordinal)
          ordinal += 1
          guard slots[i].state == .ready, slots[i].executor == .max, dispatchEligible(i),
            emitted & (UInt64(1) << UInt64(i)) == 0
          else { continue }
          if let old = best, !dispatchBefore(key(i), key(old), now, highestClass: highest) { continue }
          best = i
        }
      }
      guard let i = best else { return true }
      emitted |= UInt64(1) << UInt64(i)
      guard let migration = migrationSnapshot(slots[i].id, now: now) else { return false }
      if !body(slots[i].id, migration) { return true }
    }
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
      virtualServiceRemainder: slots[i].virtualServiceRemainder,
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
      extendedVectorMask: slots[i].extendedVectors.saveMask,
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
      && slots[i].served == migration.served
      && slots[i].virtualServiceRemainder == migration.virtualServiceRemainder
      && slots[i].totalService == migration.totalService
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
      && slots[i].extendedVectors.saveMask == migration.extendedVectorMask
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
    removeRunHeap(i)
    clearDeadlineSlot(i)
    unlinkID(i)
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
      extendedVectors: LazyExtendedVectorState(validatedMask: migration.extendedVectorMask),
      frozenVirtualBehind: migration.virtualBehind,
      frozenVirtualAhead: migration.virtualAhead,
      hasFrozenVirtualPosition: migration.hasFrozenVirtualPosition,
      virtualServiceRemainder: migration.virtualServiceRemainder)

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

    guard let i = firstFreeSlot() else { return false }
    if slot.state == .ready {
      weights[Int(q)] += slot.weight
    }
    deadlineUsedPpb += slot.reservation
    slots[i] = slot
    linkID(i)
    if slot.qos == SchedClass.deadline { markDeadlineSlot(i) }
    if slot.state == .ready { insertRunHeap(i, qos: Int(q)) }
    occupiedSlots |= UInt64(1) << UInt64(i)
    return true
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
    slots[waiting.slot].servingSource = UInt8(i)
    slots[waiting.slot].state = .serving
    return Donation(receiver: waiting, caller: slots[i].id, source: i)
  }

  private mutating func outstanding(_ loan: Donation) -> Bool {
    matches(loan.receiver, .serving) && slots[loan.source].id == loan.caller
      && slots[loan.source].executor == UInt8(loan.receiver.slot)
      && slots[loan.receiver.slot].servingSource == UInt8(loan.source)
  }

  private mutating func restore(_ loan: Donation, now: UInt64) {
    slots[loan.source].executor = .max
    slots[loan.receiver.slot].servingSource = .max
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
