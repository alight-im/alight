import TarwinTime

/// Source of the current CPU's execution-accounting boundary evidence. In a
/// bare-metal composition this is normally the invariant-frequency counter;
/// in a paravirtual composition it is the serialized Monotonic boundary
/// instant from which the binding derives its exact charge cursor. The
/// scheduler samples it only at serialized execution-boundary hooks and does
/// not interpret its units; the accounting binding owns that contract.
public protocol SchedulerCounterSource {
  @_semantics("tarwin.context.any")
  mutating func sample() -> UInt64
}

/// Process/thread CPU-clock owner boundary. The implementation resolves a
/// kernel thread KOID to its caller-owned `ThreadCPUTime` and process
/// `ProcessCPUTime` objects, opens a lane run at an execution boundary and
/// later closes exactly that run. The meaning of `counter` is part of the
/// binding's machine contract: an invariant counter tick on bare metal, or
/// the boundary's Monotonic instant when the binding performs paravirtual
/// steal-time accounting. Returning nil or false is an accounting failure,
/// never a reason for the scheduler to fabricate or drop time.
public protocol SchedulerCPUAccountingBinding: ~Copyable {
  @_semantics("tarwin.context.any")
  mutating func begin(thread: UInt64, cpu: Int, counter: UInt64) -> CPUTimeRun?
  @_semantics("tarwin.context.any")
  mutating func end(_ run: CPUTimeRun, counter: UInt64) -> Bool
}

/// Scheduler-machine adapter that makes the accounting hooks of §12.5/§17.1
/// operational. The wrapped architecture machine still owns context frames;
/// this adapter owns only the exact pairing and ordering of CPU-clock runs.
///
/// A run is closed in the end hook before the outgoing frame save and opened
/// in the begin hook after the incoming frame restore. The accounting subject
/// is `charging`, not `executing`, so synchronous-IPC donation charges the
/// lender across the server's execution. Once open, the same subject must be
/// closed by the matching end hook. A mismatch, counter regression rejected by
/// the clock owner, lane collision or overflow is latched as failed rather
/// than silently producing a partially ordered clock. Kernel startup code is
/// responsible for treating a latched failure as fatal to accounting.
public struct CPUAccountingMachine<
  Machine: SchedulerMachine & ~Copyable,
  Binding: SchedulerCPUAccountingBinding & ~Copyable,
  Counter: SchedulerCounterSource
>: SchedulerMachine, ~Copyable {
  public var machine: Machine
  public var binding: Binding
  public var counter: Counter
  public let cpu: Int
  private var activeRun: CPUTimeRun?
  private var activeExecuting: UInt64 = 0
  private var activeSubject: UInt64 = 0
  public private(set) var accountingFailed = false

  @_semantics("tarwin.context.any")
  public init(machine: consuming Machine, binding: consuming Binding, counter: Counter, cpu: Int) {
    self.machine = machine
    self.binding = binding
    self.counter = counter
    self.cpu = cpu
  }

  @_semantics("tarwin.context.any")
  public var activeAccountingSubject: UInt64 { activeSubject }
  @_semantics("tarwin.context.any")
  public var activeAccountingExecuting: UInt64 { activeExecuting }
  @_semantics("tarwin.context.any")
  public var hasActiveAccountingRun: Bool { activeRun != nil }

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
  public mutating func enterIdle(state: Int?) {
    machine.enterIdle(state: state)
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
    guard binding.end(run, counter: sample) else {
      accountingFailed = true
      return
    }
    activeRun = nil
    activeExecuting = 0
    activeSubject = 0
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
  }
}
