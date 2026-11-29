/// Architecture boundary for the run queue. The scheduler never knows the
/// layout of a machine frame; the architecture owns saving the outgoing
/// thread, restoring the incoming thread and entering the idle context.
/// Implementations must make the FP/vector part of every user frame eager and
/// apply their lazy extended-unit mask inside save/restore.
public protocol SchedulerMachine {
  /// Save the complete machine context of a thread that was dispatched on
  /// this CPU. The thread is never destroyed by this call.
  mutating func save(thread: UInt64)
  /// Restore the complete machine context of a thread selected for this CPU.
  mutating func restore(thread: UInt64)
  /// Enter the architecture's idle context. No user frame is loaded for the
  /// idle context and no user frame is saved into it.
  mutating func enterIdle()
}

public enum SchedulerSwitch: Equatable, Sendable {
  case unchanged(thread: UInt64)
  case switched(from: UInt64, to: UInt64)
  case enteredIdle(from: UInt64)
  case remainedIdle
  case leftIdle(to: UInt64)
}

/// Serialize one CPU's run queue with its architecture switch. This type is
/// deliberately small: all policy remains in BootstrapCPU, while the switch
/// side effects are impossible to reorder or omit. A dispatching operation
/// accounts time in the queue first, then saves the old frame, then restores
/// the new frame or enters idle. That is the only ordering exposed here.
public struct SchedulerHeart<Machine: SchedulerMachine>: ~Copyable {
  public private(set) var cpu: BootstrapCPU
  public var machine: Machine

  public init(now: UInt64, identity: UInt64, machine: Machine) {
    cpu = BootstrapCPU(now: now, identity: identity)
    self.machine = machine
  }

  public var running: UInt64 {
    mutating get { cpu.running }
  }

  private mutating func steady() -> SchedulerSwitch {
    let current = cpu.running
    return current == 0 ? .remainedIdle : .unchanged(thread: current)
  }

  private mutating func performSwitch(from old: UInt64, to next: UInt64) -> SchedulerSwitch {
    if old == next { return steady() }
    if old != 0 { machine.save(thread: old) }
    if next == 0 {
      machine.enterIdle()
      return .enteredIdle(from: old)
    }
    machine.restore(thread: next)
    return old == 0 ? .leftIdle(to: next) : .switched(from: old, to: next)
  }

  /// Run the selection discipline and carry out the resulting machine switch.
  /// Yield and slice-expiry semantics are exactly those of BootstrapCPU.
  @discardableResult
  public mutating func dispatch(now: UInt64, yield: Bool = false) -> SchedulerSwitch {
    let old = cpu.running
    let next = cpu.select(now: now, yield: yield)
    return performSwitch(from: old, to: next)
  }

  /// Create a suspended thread in the run queue. It cannot dispatch until
  /// wake; creation itself therefore never causes a machine switch.
  @discardableResult
  public mutating func create(id: UInt64, qos: UInt8, priority: Int = 0, slice: UInt64 = 3_000_000) -> Bool {
    cpu.create(id: id, qos: qos, priority: priority, slice: slice)
  }

  @discardableResult
  public mutating func createDeadline(
    id: UInt64, budget: UInt64, period: UInt64, deadline: UInt64,
    priority: Int = 0, slice: UInt64 = 3_000_000,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool
  ) -> Bool {
    cpu.createDeadline(
      id: id, budget: budget, period: period, deadline: deadline, priority: priority,
      slice: slice, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
  }

  /// Wake a thread and redispatch. If the woken thread does not win the
  /// selection, the machine state remains with the incumbent.
  @discardableResult
  public mutating func wake(_ id: UInt64, now: UInt64) -> SchedulerSwitch? {
    guard cpu.wake(id, now: now) else { return nil }
    return dispatch(now: now)
  }

  /// Block the running thread and redispatch. The outgoing frame is saved
  /// once, after the queue has accounted its execution.
  @discardableResult
  public mutating func blockRunning(now: UInt64) -> SchedulerSwitch? {
    let old = cpu.running
    guard cpu.sleepRunning(now: now) else { return nil }
    let next = cpu.select(now: now)
    return performSwitch(from: old, to: next)
  }

  /// Block a specific runnable thread. If it was not the incumbent, the queue
  /// state changes without a machine switch; blocking the incumbent dispatches.
  @discardableResult
  public mutating func block(_ id: UInt64, now: UInt64) -> SchedulerSwitch? {
    let old = cpu.running
    guard cpu.sleep(id, now: now) else { return nil }
    guard old == id else { return steady() }
    let next = cpu.select(now: now)
    return performSwitch(from: old, to: next)
  }

  /// Remove a non-serving thread. Removing the running thread retires its
  /// queue slot before the machine switch; the architecture still receives a
  /// final save so the owning object can drop the frame at its own safe point.
  @discardableResult
  public mutating func remove(_ id: UInt64, now: UInt64) -> SchedulerSwitch? {
    let old = cpu.running
    let wasRunning = old == id
    guard cpu.remove(id, now: now) else { return nil }
    guard wasRunning else { return steady() }
    let next = cpu.select(now: now)
    return performSwitch(from: old, to: next)
  }

  /// Park the running receiver and switch to the next runnable thread.
  public mutating func waitForService(
    _ service: UInt64, now: UInt64
  ) -> (receiver: BootstrapCPU.Receiver, transition: SchedulerSwitch)? {
    let old = cpu.running
    guard let receiver = cpu.waitForService(service, now: now) else { return nil }
    let next = cpu.select(now: now)
    return (receiver, performSwitch(from: old, to: next))
  }

  /// Withdraw a pending receive and schedule the newly runnable thread.
  @discardableResult
  public mutating func withdraw(
    _ receiver: BootstrapCPU.Receiver, now: UInt64
  ) -> SchedulerSwitch? {
    guard cpu.withdraw(receiver, now: now) else { return nil }
    return dispatch(now: now)
  }

  /// Publish a synchronous call and directly switch to its waiting receiver.
  /// The caller's scheduling context remains responsible for service time.
  public mutating func call(
    _ service: UInt64, waiting receiver: BootstrapCPU.Receiver, now: UInt64,
    deliver: () -> Bool
  ) -> BootstrapCPU.Donation? {
    let old = cpu.running
    guard let loan = cpu.call(service, waiting: receiver, now: now, deliver: deliver) else {
      return nil
    }
    _ = performSwitch(from: old, to: cpu.running)
    return loan
  }

  /// Deliver a reply and return directly to the caller's saved context.
  @discardableResult
  public mutating func reply(
    _ loan: BootstrapCPU.Donation, now: UInt64, deliver: () -> Bool
  ) -> Bool {
    let old = cpu.running
    guard cpu.reply(loan, now: now, deliver: deliver) else { return false }
    _ = performSwitch(from: old, to: cpu.running)
    return true
  }

  /// Revoke a loan; a blocked receiver returns the now-runnable caller.
  @discardableResult
  public mutating func revoke(_ loan: BootstrapCPU.Donation, now: UInt64) -> Bool {
    let old = cpu.running
    let blocked = cpu.blocked(loan)
    guard cpu.revoke(loan, now: now) else { return false }
    let next = blocked ? cpu.select(now: now) : cpu.running
    _ = performSwitch(from: old, to: next)
    return true
  }

  /// Apply an inherited class and immediately reconsider the running thread.
  public mutating func propagateQoS(_ id: UInt64, to inherited: UInt8?, now: UInt64) -> Bool {
    guard cpu.propagateQoS(id, to: inherited, now: now) else { return false }
    _ = dispatch(now: now)
    return true
  }

  @discardableResult
  public mutating func serviceTime(_ id: UInt64, now: UInt64) -> UInt64? {
    cpu.serviceTime(id, now: now)
  }

  public mutating func canReclassify(_ id: UInt64, qos: UInt8, now: UInt64) -> Bool {
    cpu.canReclassify(id, qos: qos, now: now)
  }

  /// Preflight and commit must share the scheduler lock and timestamp.
  public mutating func canReclassifyDeadline(
    _ id: UInt64, budget: UInt64, period: UInt64, deadline: UInt64, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool
  ) -> Bool {
    cpu.canReclassifyDeadline(
      id, budget: budget, period: period, deadline: deadline, now: now,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
  }

  /// Mutate the queue without switching. After committing related policy
  /// metadata, the caller must dispatch before releasing the scheduler lock.
  @discardableResult
  public mutating func reclassify(_ id: UInt64, qos: UInt8, now: UInt64) -> Bool {
    cpu.reclassify(id, qos: qos, now: now)
  }

  /// Mutate the reservation without switching; dispatch after committing
  /// related policy metadata and before releasing the scheduler lock.
  @discardableResult
  public mutating func reclassifyDeadline(
    _ id: UInt64, budget: UInt64, period: UInt64, deadline: UInt64, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool
  ) -> Bool {
    cpu.reclassifyDeadline(
      id, budget: budget, period: period, deadline: deadline, now: now,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
  }

  public mutating func nextSliceEnd(now: UInt64) -> UInt64? {
    cpu.nextSliceEnd(now: now)
  }
}
