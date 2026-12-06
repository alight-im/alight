/// Destination of one exactly paired execution slice for WorkInterval
/// accounting. The scheduler calls it under the same run-queue serialization
/// as the machine switch, in the end accounting hook before that thread's
/// frame is saved. `thread` is the executing thread, not the scheduling-
/// context charging subject: synchronous-IPC donation decides who pays the
/// CPU clock, while the interval estimate records which registered worker
/// executed. The counters are the invariant-frequency counter values of
/// `cpu`. `capacity` is this CPU's topology capacity in the same units as
/// the interval's reference capacity; converting the counters to the
/// Monotonic clock, splitting at interval epochs and charging the interval
/// object are the sink's composition boundary.
public protocol SchedulerWorkIntervalSink {
  @_semantics("tarwin.context.any")
  mutating func workIntervalSlice(
    thread: UInt64, fromCounter: UInt64, toCounter: UInt64, cpu: Int, capacity: UInt32)
}

/// Scheduler-machine adapter that gives a WorkInterval owner every execution
/// slice once. The wrapped architecture machine still owns context frames;
/// this adapter owns only the exact pairing of execution boundaries and the
/// choice of the executing thread as the interval worker.
///
/// A slice opens in the begin hook after the incoming frame restore and
/// closes in the end hook before the outgoing frame save. Idle opens none.
/// A mismatched pair, a nested open or a counter regression is latched as
/// failed rather than silently dropping or double-charging interval work;
/// kernel startup treats a latched failure as fatal to accounting.
public struct WorkIntervalAccountingMachine<
  Machine: SchedulerMachine & ~Copyable,
  Counter: SchedulerCounterSource,
  Sink: SchedulerWorkIntervalSink
>: SchedulerMachine, ~Copyable {
  public var machine: Machine
  public var counter: Counter
  public var sink: Sink
  public let cpu: Int
  /// This CPU's topology capacity in the units of the interval reference
  /// capacity. Frequency selection's per-point normalized ppb is a different
  /// unit and is not what a WorkInterval charge takes.
  public let capacity: UInt32
  private var active = false
  private var activeExecuting: UInt64 = 0
  private var activeCharging: UInt64 = 0
  private var activeCounter: UInt64 = 0
  public private(set) var accountingFailed = false

  @_semantics("tarwin.context.any")
  public init(
    machine: consuming Machine, counter: Counter, sink: Sink, cpu: Int, capacity: UInt32
  ) {
    self.machine = machine
    self.counter = counter
    self.sink = sink
    self.cpu = cpu
    self.capacity = capacity
  }

  @_semantics("tarwin.context.any")
  public var hasActiveWorkIntervalSlice: Bool { active }

  @_semantics("tarwin.context.any")
  public mutating func save(thread: UInt64) {
    machine.save(thread: thread)
  }

  @_semantics("tarwin.context.any")
  public mutating func restore(thread: UInt64) {
    machine.restore(thread: thread)
  }

  @_semantics("tarwin.context.any")
  public mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {
    machine.saveUserFPForKernel(thread: thread, depth: depth)
  }

  @_semantics("tarwin.context.any")
  public mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {
    machine.restoreUserFPForKernel(thread: thread, depth: depth)
  }

  @_semantics("tarwin.context.any")
  public mutating func enterIdle() {
    machine.enterIdle()
  }

  @_semantics("tarwin.context.any")
  public mutating func enterIdle(state: Int?) {
    machine.enterIdle(state: state)
  }

  @_semantics("tarwin.context.any")
  public mutating func saveExtendedVectors(thread: UInt64, mask: UInt8) {
    machine.saveExtendedVectors(thread: thread, mask: mask)
  }

  @_semantics("tarwin.context.any")
  public mutating func restoreExtendedVectors(thread: UInt64, mask: UInt8) {
    machine.restoreExtendedVectors(thread: thread, mask: mask)
  }

  @_semantics("tarwin.context.any")
  public mutating func enableExtendedVector(
    _ unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8
  ) -> Bool {
    machine.enableExtendedVector(unit, thread: thread, mask: mask)
  }

  @_semantics("tarwin.context.any")
  public mutating func releaseExtendedVectors(thread: UInt64) {
    machine.releaseExtendedVectors(thread: thread)
  }

  @_semantics("tarwin.context.any")
  public mutating func schedulerEvent(_ event: SchedulerEvent) {
    machine.schedulerEvent(event)
  }

  @_semantics("tarwin.context.any")
  public mutating func schedulerMeasure(_ measure: SchedulerMeasure) {
    machine.schedulerMeasure(measure)
  }

  @_semantics("tarwin.context.any")
  public mutating func settleEnergy() {
    machine.settleEnergy()
  }

  @_semantics("tarwin.context.any")
  public mutating func frequencyChanged() {
    machine.frequencyChanged()
  }

  @_semantics("tarwin.context.any")
  public mutating func frequencyWriteAccepted(cpu: Int, hz: UInt64) {
    machine.frequencyWriteAccepted(cpu: cpu, hz: hz)
  }

  @_semantics("tarwin.context.any")
  public mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {
    machine.endCPUAccounting(executing: executing, charging: charging)
    guard executing != 0, charging != 0 else {
      if active { accountingFailed = true }
      return
    }
    guard active, activeExecuting == executing, activeCharging == charging else {
      accountingFailed = true
      return
    }
    let from = activeCounter
    let to = counter.sample()
    guard to >= from else {
      accountingFailed = true
      return
    }
    active = false
    activeExecuting = 0
    activeCharging = 0
    activeCounter = 0
    sink.workIntervalSlice(
      thread: executing, fromCounter: from, toCounter: to, cpu: cpu, capacity: capacity)
  }

  @_semantics("tarwin.context.any")
  public mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {
    machine.beginCPUAccounting(executing: executing, charging: charging)
    guard executing != 0, charging != 0 else {
      if active { accountingFailed = true }
      return
    }
    guard !active else {
      accountingFailed = true
      return
    }
    active = true
    activeExecuting = executing
    activeCharging = charging
    activeCounter = counter.sample()
  }
}
