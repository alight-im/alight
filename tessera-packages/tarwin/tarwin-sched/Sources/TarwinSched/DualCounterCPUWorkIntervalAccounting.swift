import TarwinTime

/// Scheduler-machine adapter for machines whose process-clock accounting
/// boundary and invariant work counter are different clocks. The motivating
/// composition is Tarwin as a guest: paravirtual steal accounting needs the
/// serialized Monotonic boundary instant, while WorkInterval execution slices
/// remain defined over the CPU's invariant-frequency counter. Using one
/// sample for both would either charge host-stolen time to a thread or give
/// the interval owner a counter in the wrong units.
///
/// The adapter otherwise preserves the combined accounting contract of
/// `CPUWorkIntervalAccountingMachine`: the process/thread CPU clock is
/// charged to `charging` (the lender during synchronous-IPC donation), the
/// WorkInterval owner receives `executing`, a run closes before the outgoing
/// frame save and opens after the incoming frame restore, and mismatched or
/// nested boundaries latch failure rather than dropping time. The two counter
/// reads are adjacent inside the same serialized scheduler boundary. Neither
/// is reused for another purpose; the accounting sample goes only to the CPU
/// clock binding and the invariant pair only to the interval sink.
public struct DualCounterCPUWorkIntervalAccountingMachine<
  Machine: SchedulerMachine & ~Copyable,
  Binding: SchedulerCPUAccountingBinding & ~Copyable,
  AccountingCounter: SchedulerCounterSource,
  WorkCounter: SchedulerCounterSource,
  Sink: SchedulerWorkIntervalSink
>: SchedulerMachine, ~Copyable {
  public var machine: Machine
  public var binding: Binding
  public var accountingCounter: AccountingCounter
  public var workCounter: WorkCounter
  public var sink: Sink
  public let cpu: Int
  /// This CPU's topology capacity in the same units as the interval's
  /// reference capacity and `CpuOffer.capacity`.
  public let capacity: UInt32
  private var activeRun: CPUTimeRun?
  private var activeExecuting: UInt64 = 0
  private var activeSubject: UInt64 = 0
  private var activeAccountingCounter: UInt64 = 0
  private var activeWorkCounter: UInt64 = 0
  public private(set) var accountingFailed = false

  @_semantics("tarwin.context.any")
  public init(
    machine: consuming Machine, binding: consuming Binding,
    accountingCounter: AccountingCounter, workCounter: WorkCounter,
    sink: Sink, cpu: Int, capacity: UInt32
  ) {
    self.machine = machine
    self.binding = binding
    self.accountingCounter = accountingCounter
    self.workCounter = workCounter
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

  /// Close the active execution slice. The accounting counter is interpreted
  /// only by `binding`; the invariant counter pair is emitted only to `sink`.
  /// Counter regression, a mismatched token or a binding refusal latches
  /// failure before any interval slice is published.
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
    let accountingEnd = accountingCounter.sample()
    let workEnd = workCounter.sample()
    guard workEnd >= activeWorkCounter, binding.end(run, counter: accountingEnd) else {
      accountingFailed = true
      return
    }
    let workStart = activeWorkCounter
    activeRun = nil
    activeExecuting = 0
    activeSubject = 0
    activeAccountingCounter = 0
    activeWorkCounter = 0
    sink.workIntervalSlice(
      thread: executing, fromCounter: workStart, toCounter: workEnd,
      cpu: cpu, capacity: capacity)
  }

  /// Open one execution slice. Both counters are sampled before the binding
  /// opens its run so scheduler accounting work after the sample is not made
  /// part of the incoming thread's baseline by construction of this adapter.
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
    let accountingBegin = accountingCounter.sample()
    let workBegin = workCounter.sample()
    guard let run = binding.begin(thread: charging, cpu: cpu, counter: accountingBegin) else {
      accountingFailed = true
      return
    }
    activeRun = run
    activeExecuting = executing
    activeSubject = charging
    activeAccountingCounter = accountingBegin
    activeWorkCounter = workBegin
  }
}
