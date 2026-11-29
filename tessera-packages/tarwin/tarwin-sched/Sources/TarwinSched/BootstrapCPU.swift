/// Single-CPU queue for early kernel threads before the SMP scheduler is
/// online. The boot CPU owns all mutations with interrupts masked. Returns
/// a thread ID for the architecture switch; zero selects the idle context.
public struct BootstrapCPU: ~Copyable {
  private enum State { case free, suspended, ready, running, sleeping, receiving, serving }
  private struct Slot {
    var id: UInt64 = 0
    var state: State = .free
    var qos: UInt8 = 0
    var inheritedQos: UInt8 = 0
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
    var reservation: UInt64 = 0
    var deadlineArmed = false
  }
  private var slots = InlineArray<64, Slot>(repeating: Slot())
  private var clocks = InlineArray<7, UInt64>(repeating: 0)
  private var weights = InlineArray<7, UInt64>(repeating: 0)
  private var active: Int? = nil
  private var starvationQuantum = false
  private var last: UInt64
  private let identity: UInt64
  private var receiveEpoch: UInt64 = 0
  public private(set) var deadlineUsedPpb: UInt64 = 0

  /// Supply the stable, unique nonzero CPU identity for direct service calls.
  public init(now: UInt64, identity: UInt64 = 0) {
    self.identity = identity
    last = now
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

  private mutating func find(_ id: UInt64) -> Int? {
    guard id != 0 else { return nil }
    for i in slots.indices where slots[i].id == id { return i }
    return nil
  }

  /// Deadline admission is not available before SMP startup.
  public mutating func create(id: UInt64, qos: UInt8, priority: Int = 0, slice: UInt64 = 3_000_000)
    -> Bool
  {
    guard id != 0, find(id) == nil, (SchedClass.idle...SchedClass.interactive).contains(qos),
      virtualSlice(slice, priority) != 0
    else { return false }
    for i in slots.indices where slots[i].state == .free {
      slots[i] = Slot(
        id: id, state: .suspended, qos: qos, weight: UInt64(priority + 17), slice: slice)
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
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool
  ) -> Bool {
    let request = reservationPpb(budget, period, deadline)
    guard id != 0, find(id) == nil, request != 0,
      canAdmit(
        request, deadlineUsedPpb, 1_000_000_000,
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
      return true
    }
    return false
  }

  private static func sum(_ a: UInt64, _ b: UInt64) -> UInt64 {
    let (v, overflow) = a.addingReportingOverflow(b)
    return overflow ? .max : v
  }

  // Compute floor(17 * runtime / weight) without overflowing at long uptimes.
  private static func scaled(_ runtime: UInt64, _ weight: UInt64) -> UInt64 {
    let (whole, overflow) = (runtime / weight).multipliedReportingOverflow(by: 17)
    return overflow ? .max : sum(whole, runtime % weight * 17 / weight)
  }

  private func effectiveClass(_ i: Int) -> UInt8 {
    if slots[i].qos == SchedClass.deadline { return SchedClass.deadline }
    return max(slots[i].qos, slots[i].inheritedQos)
  }

  private mutating func account(_ now: UInt64) -> Bool {
    guard now >= last else { return false }
    defer { last = now }
    guard let i = active else { return true }
    let elapsed = now - last
    let q = Int(effectiveClass(i))
    clocks[q] = Self.sum(clocks[q], Self.scaled(elapsed, weights[q]))
    if slots[i].qos == SchedClass.deadline { chargeDeadline(i, from: last, to: now) }
    slots[i].served = Self.sum(slots[i].served, elapsed)
    slots[i].totalService = Self.sum(slots[i].totalService, elapsed)
    return true
  }

  private mutating func replenishDeadline(_ i: Int, at now: UInt64) {
    guard slots[i].qos == SchedClass.deadline, slots[i].deadlineArmed,
      slots[i].period != 0, now >= slots[i].release
    else { return }
    let elapsed = now - slots[i].release
    guard elapsed >= slots[i].period else { return }
    slots[i].release += elapsed / slots[i].period * slots[i].period
    slots[i].remainingBudget = slots[i].budgetCapacity
  }

  private mutating func chargeDeadline(_ i: Int, from start: UInt64, to end: UInt64) {
    guard start < end, slots[i].period != 0 else { return }
    replenishDeadline(i, at: start)
    let boundary = Self.sum(slots[i].release, slots[i].period)
    if end <= boundary {
      let elapsed = end - start
      let remaining = slots[i].remainingBudget
      slots[i].remainingBudget = elapsed >= remaining ? 0 : remaining - elapsed
    } else {
      // Complete periods before the last one cannot affect its budget.
      // Use end - 1 so a charge ending exactly at a release leaves that
      // release for the next replenishment, as with a split interval.
      let finalInstant = end - 1
      let elapsed = finalInstant - slots[i].release
      slots[i].release = finalInstant - elapsed % slots[i].period
      let served = end - slots[i].release
      let capacity = slots[i].budgetCapacity
      slots[i].remainingBudget = served >= capacity ? 0 : capacity - served
    }
  }

  private mutating func request(_ i: Int, _ start: UInt64) {
    slots[i].virtualStart = start
    slots[i].virtualDeadline = Self.sum(
      start, virtualSlice(slots[i].slice, Int(slots[i].weight) - 17))
    slots[i].served = 0
  }

  public mutating func wake(_ id: UInt64, now: UInt64) -> Bool {
    guard let i = find(id), slots[i].state == .suspended || slots[i].state == .sleeping,
      account(now)
    else { return false }
    makeReady(i, now: now)
    return true
  }

  private mutating func makeReady(_ i: Int, now: UInt64) {
    if slots[i].qos == SchedClass.deadline {
      if !slots[i].deadlineArmed {
        slots[i].release = now
        slots[i].remainingBudget = slots[i].budgetCapacity
        slots[i].deadlineArmed = true
      }
      replenishDeadline(i, at: now)
    }
    let q = Int(effectiveClass(i))
    request(i, max(clocks[q], slots[i].virtualStart))
    slots[i].state = .ready
    slots[i].readyAt = now
    weights[q] += slots[i].weight
  }

  private mutating func deschedule(_ i: Int, now: UInt64) {
    let service = Self.scaled(slots[i].served, slots[i].weight)
    request(i, Self.sum(slots[i].virtualStart, service))
    slots[i].readyAt = now
    active = nil
    starvationQuantum = false
  }

  /// Install or clear the temporary class computed by WaitPropagation.
  /// Virtual service remains comparable across classes; only subsequent
  /// accounting and ordering move to the inherited class. Passing nil ends
  /// propagation when the wait ends. Deadline threads already outrank QoS.
  public mutating func propagateQoS(_ id: UInt64, to inherited: UInt8?, now: UInt64) -> Bool {
    guard account(now), let i = find(id), slots[i].state != .free else { return false }
    if let inherited,
      !(SchedClass.background...SchedClass.interactive).contains(inherited)
    { return false }
    let old = effectiveClass(i)
    slots[i].inheritedQos = inherited ?? 0
    let new = effectiveClass(i)
    if old != new, slots[i].state == .ready || slots[i].state == .running {
      weights[Int(old)] -= slots[i].weight
      weights[Int(new)] += slots[i].weight
    }
    return true
  }

  /// Cumulative CPU nanoseconds charged to the thread across every request it
  /// has served, including service donated through direct-service loans, for
  /// as long as the slot lives. Removal retires the total with the slot; a
  /// boundary that reports final accounting must read it before removing.
  public mutating func serviceTime(_ id: UInt64, now: UInt64) -> UInt64? {
    guard account(now), let i = find(id), slots[i].state != .free else { return nil }
    return slots[i].totalService
  }

  /// Preflight under the same scheduler lock and timestamp as reclassify.
  public mutating func canReclassify(_ id: UInt64, qos: UInt8, now: UInt64) -> Bool {
    now >= last && find(id) != nil && (SchedClass.idle...SchedClass.interactive).contains(qos)
  }

  /// Change the base class of a live thread, ending any realtime reservation
  /// it held. Virtual service remains comparable across classes exactly as in
  /// propagateQoS; the reservation total is repaid before the class moves, so
  /// a revoked realtime thread rejoins its new band with no deadline state.
  public mutating func reclassify(_ id: UInt64, qos: UInt8, now: UInt64) -> Bool {
    guard account(now), let i = find(id), slots[i].state != .free,
      (SchedClass.idle...SchedClass.interactive).contains(qos)
    else { return false }
    let old = effectiveClass(i)
    if slots[i].qos == SchedClass.deadline {
      deadlineUsedPpb -= min(deadlineUsedPpb, slots[i].reservation)
      slots[i].reservation = 0
      slots[i].deadlineArmed = false
      slots[i].relativeDeadline = 0
      slots[i].period = 0
      slots[i].budgetCapacity = 0
      slots[i].remainingBudget = 0
    }
    slots[i].qos = qos
    let new = effectiveClass(i)
    if old != new, slots[i].state == .ready || slots[i].state == .running {
      weights[Int(old)] -= slots[i].weight
      weights[Int(new)] += slots[i].weight
    }
    return true
  }

  /// Preflight under the same scheduler lock and timestamp as the commit.
  /// `jobUsedPpb` excludes the reservation being replaced.
  public mutating func canReclassifyDeadline(
    _ id: UInt64, budget: UInt64, period: UInt64, deadline: UInt64, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool
  ) -> Bool {
    guard now >= last, let i = find(id) else { return false }
    return deadlineAdmission(
      i, budget: budget, period: period, deadline: deadline,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled) != nil
  }

  private mutating func deadlineAdmission(
    _ i: Int, budget: UInt64, period: UInt64, deadline: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool
  ) -> (request: UInt64, netUsed: UInt64)? {
    let request = reservationPpb(budget, period, deadline)
    guard request != 0 else { return nil }
    let prior = slots[i].qos == SchedClass.deadline ? slots[i].reservation : 0
    let netUsed = deadlineUsedPpb - min(deadlineUsedPpb, prior)
    guard canAdmit(
      request, netUsed, 1_000_000_000,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
    else { return nil }
    return (request, netUsed)
  }

  /// Replace the reservation, arming a runnable thread's first period in place.
  /// `jobUsedPpb` excludes the reservation being replaced.
  public mutating func reclassifyDeadline(
    _ id: UInt64, budget: UInt64, period: UInt64, deadline: UInt64, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool
  ) -> Bool {
    guard account(now), let i = find(id), slots[i].state != .free else { return false }
    guard let (request, netUsed) = deadlineAdmission(
      i, budget: budget, period: period, deadline: deadline,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
    else { return false }
    let old = effectiveClass(i)
    deadlineUsedPpb = netUsed + request
    slots[i].qos = SchedClass.deadline
    slots[i].reservation = request
    slots[i].relativeDeadline = deadline
    slots[i].period = period
    slots[i].budgetCapacity = budget
    slots[i].deadlineArmed = false
    slots[i].remainingBudget = 0
    if slots[i].state == .ready || slots[i].state == .running {
      slots[i].release = now
      slots[i].remainingBudget = budget
      slots[i].deadlineArmed = true
    }
    let new = effectiveClass(i)
    if old != new, slots[i].state == .ready || slots[i].state == .running {
      weights[Int(old)] -= slots[i].weight
      weights[Int(new)] += slots[i].weight
    }
    return true
  }

  public mutating func sleepRunning(now: UInt64) -> Bool {
    guard let i = active, slots[i].executor == .max, account(now) else { return false }
    weights[Int(effectiveClass(i))] -= slots[i].weight
    deschedule(i, now: now)
    slots[i].state = .sleeping
    return true
  }

  /// Block any runnable thread. Hosted dispatchers can observe a thread block
  /// while another logical thread is the incumbent; native CPUs use this with
  /// their running thread and get exactly sleepRunning's transition.
  public mutating func sleep(_ id: UInt64, now: UInt64) -> Bool {
    guard let i = find(id), slots[i].executor == .max,
      slots[i].state == .ready || slots[i].state == .running, account(now)
    else { return false }
    weights[Int(effectiveClass(i))] -= slots[i].weight
    if active == i { deschedule(i, now: now) }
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
    return true
  }

  private mutating func key(_ i: Int) -> DispatchKey {
    let s = slots[i]
    let q = effectiveClass(i)
    return DispatchKey(
      qos: q, readySince: s.readyAt, virtualStart: s.virtualStart,
      virtualDeadline: s.virtualDeadline, classVirtualTime: clocks[Int(q)],
      absoluteDeadline: s.qos == SchedClass.deadline
        ? Self.sum(s.release, s.relativeDeadline) : 0,
      remainingBudget: s.qos == SchedClass.deadline ? s.remainingBudget : 0,
      threadId: s.id)
  }

  /// Call on wake, block, yield or timer expiry; a preemption before the
  /// end of a request preserves the outstanding virtual deadline.
  public mutating func select(now: UInt64, yield: Bool = false) -> UInt64 {
    guard account(now) else { return running }
    for i in slots.indices where slots[i].state == .ready || slots[i].state == .running {
      replenishDeadline(i, at: now)
    }
    if let i = active {
      if yield || slots[i].served >= slots[i].slice {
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
    var next: Int?
    for i in slots.indices where slots[i].state == .ready {
      if let old = next, !dispatchBefore(key(i), key(old), now) { continue }
      next = i
    }
    active = next
    guard let i = next else { return 0 }
    starvationQuantum = key(i).starvationWait(now) > 0
    let q = Int(effectiveClass(i))
    clocks[q] = max(clocks[q], slots[i].virtualStart)
    slots[i].state = .running
    return running
  }

  /// A lone runnable thread is tickless. Additional wakes trigger select.
  public mutating func nextSliceEnd(now: UInt64) -> UInt64? {
    guard account(now), let i = active else { return nil }
    replenishDeadline(i, at: now)
    var hasCompetitor = false
    var end = Self.sum(now, slots[i].slice - min(slots[i].slice, slots[i].served))
    if slots[i].qos == SchedClass.deadline {
      if slots[i].remainingBudget != 0 {
        end = min(end, Self.sum(now, slots[i].remainingBudget))
      }
      end = min(end, Self.sum(slots[i].release, slots[i].period))
    }
    let runningClass = key(i).effective()
    for j in slots.indices where slots[j].state == .ready {
      hasCompetitor = true
      if slots[j].qos == SchedClass.deadline && slots[j].deadlineArmed
        && slots[j].remainingBudget == 0
      {
        end = min(end, max(now, Self.sum(slots[j].release, slots[j].period)))
      }
      let readyClass = effectiveClass(j)
      let bound = starvationBound(readyClass)
      if !starvationQuantum && runningClass != SchedClass.deadline
        && readyClass < runningClass && bound != 0
      {
        end = min(end, max(now, Self.sum(slots[j].readyAt, bound)))
      }
    }
    return hasCompetitor ? end : nil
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
    makeReady(loan.receiver.slot, now: now)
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
