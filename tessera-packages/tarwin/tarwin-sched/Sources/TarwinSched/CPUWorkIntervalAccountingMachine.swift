import TarwinTime

/// Scheduler-machine adapter that measures one execution slice once for both
/// execution-time owners. The process/thread CPU clock is charged to the
/// scheduling-context subject (`charging`, the lender during synchronous-IPC
/// donation), while the WorkInterval owner receives the architectural worker
/// (`executing`). Both ends of the slice use the same counter values: nesting
/// the separate accounting adapters would sample the counter once for each
/// owner and could charge scheduler accounting work itself differently to the
/// two clocks.
///
/// A slice opens in the begin hook after the incoming frame restore and
/// closes in the end hook before the outgoing frame save. Idle opens none.
/// A mismatched pair, nested open, counter regression or CPU-clock owner
/// refusal is latched as failed rather than dropping or double-charging the
/// slice; kernel startup treats a latched failure as fatal to accounting.
public struct CPUWorkIntervalAccountingMachine<
  Machine: SchedulerMachine & ~Copyable,
  Binding: SchedulerCPUAccountingBinding & ~Copyable,
  Counter: SchedulerCounterSource,
  Sink: SchedulerWorkIntervalSink
>: SchedulerMachine, ~Copyable {
  public var machine: Machine
  public var binding: Binding
  public var counter: Counter
  public var sink: Sink
  public let cpu: Int
  /// This CPU's topology capacity in the same units as the interval's
  /// reference capacity and `CpuOffer.capacity`.
  public let capacity: UInt32
  private var activeRun: CPUTimeRun?
  private var activeExecuting: UInt64 = 0
  private var activeSubject: UInt64 = 0
  private var activeCounter: UInt64 = 0
  public private(set) var accountingFailed = false

  @_semantics("tarwin.context.any")
  public init(
    machine: consuming Machine, binding: consuming Binding, counter: Counter, sink: Sink,
    cpu: Int, capacity: UInt32
  ) {
    self.machine = machine
    self.binding = binding
    self.counter = counter
    self.sink = sink
    self.cpu = cpu
    self.capacity = capacity
  }

  @_semantics("tarwin.context.any")
  public var activeAccountingSubject: UInt64 { activeSubject }
  @_semantics("tarwin.context.any")
  public var activeAccountingExecuting: UInt64 { activeExecuting }
  @_semantics("tarwin.context.any")
  public var hasActiveAccountingRun: Bool { activeRun != nil }
  @_semantics("tarwin.context.any")
  public var hasActiveWorkIntervalSlice: Bool { activeRun != nil }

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
      if activeRun != nil || activeExecuting != 0 || activeSubject != 0 {
        accountingFailed = true
      }
      return
    }
    guard let run = activeRun, activeExecuting == executing, activeSubject == charging else {
      accountingFailed = true
      return
    }
    let sample = counter.sample()
    guard sample >= activeCounter, binding.end(run, counter: sample) else {
      accountingFailed = true
      return
    }
    let opened = activeCounter
    activeRun = nil
    activeExecuting = 0
    activeSubject = 0
    activeCounter = 0
    sink.workIntervalSlice(
      thread: executing, fromCounter: opened, toCounter: sample, cpu: cpu, capacity: capacity)
  }

  @_semantics("tarwin.context.any")
  public mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {
    machine.beginCPUAccounting(executing: executing, charging: charging)
    guard executing != 0, charging != 0 else {
      if activeRun != nil || activeExecuting != 0 || activeSubject != 0 {
        accountingFailed = true
      }
      return
    }
    guard activeRun == nil, activeExecuting == 0, activeSubject == 0 else {
      accountingFailed = true
      return
    }
    let sample = counter.sample()
    guard let run = binding.begin(thread: charging, cpu: cpu, counter: sample) else {
      accountingFailed = true
      return
    }
    activeRun = run
    activeExecuting = executing
    activeSubject = charging
    activeCounter = sample
  }
}
