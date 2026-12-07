import TarwinSched

/// What dispatch-time process-energy accounting asks the kernel object
/// composition. All calls occur on the accounting CPU under scheduler
/// serialization and must be constant-time.
public protocol SchedulerEnergyDispatchBinding: ~Copyable {
  /// The scheduler's serialized Monotonic instant in nanoseconds.
  @_semantics("tarwin.context.any")
  mutating func monotonicNow() -> UInt64

  /// The open process-energy account of the scheduling subject `thread`, or
  /// nil when the subject is a kernel thread or otherwise not charged to a
  /// process. `thread` is the donation owner, not merely the server frame
  /// currently executing.
  @_semantics("tarwin.context.any")
  mutating func energyAccount(thread: UInt64) -> SchedulerEnergyAccount?

  /// The frequency the calling CPU is using now. A frequency absent from
  /// the certified model is honest unmodelled evidence; zero is valid only
  /// while no process account is bound.
  @_semantics("tarwin.context.any")
  mutating func frequencyHz(cpu: Int) -> UInt64
}

/// The scheduler machine adapter for exact section 26.5 process CPU-energy
/// accounting. One instance wraps one CPU's machine and shares only the
/// fixed atomic account cells of its run book with other CPUs.
///
/// Accounting boundaries are the dispatch accounting hooks, exact accepted
/// frequency writes and explicit scheduler-tick settlement. The interval
/// between outgoing and incoming dispatch hooks is scheduler handoff time
/// and is charged to no process. Donation identity is preserved because the
/// binding receives the charged subject after the inner machine has applied
/// its donation ownership rule.
///
/// A refused boundary latches `energyAccountingFailed`. That is an exact
/// accounting epoch failure, not an estimate: later intervals may continue
/// scheduling, but the owner must not publish continuity from a book that
/// has lost a boundary.
@safe
public struct SchedulerEnergyAccountingMachine<
  Machine: SchedulerMachine & ~Copyable,
  Binding: SchedulerEnergyDispatchBinding & ~Copyable
>: SchedulerMachine, ~Copyable
{
  public var machine: Machine
  public var binding: Binding
  public let runs: SchedulerEnergyRunBook
  /// Validated immutable model whose storage machine composition pins for the
  /// life of this adapter. The value is a read-only handle; copying it copies
  /// no accounting state.
  public let model: SchedulerCPUEnergyAccountingModel
  public let cpu: Int
  public private(set) var energyAccountingFailed = false

  // Invariant: The model's own unsafe initialization invariant keeps its
  // table storage valid, pinned and immutable for the machine lifetime. The
  // run book is a handle to fixed memory pinned by the same composition;
  // this adapter copies neither ownership nor policy.
  @_semantics("tarwin.context.any")
  public init(
    machine: consuming Machine, binding: consuming Binding, runs: SchedulerEnergyRunBook,
    model: SchedulerCPUEnergyAccountingModel, cpu: Int
  ) {
    self.machine = machine
    self.binding = binding
    self.runs = runs
    self.model = model
    self.cpu = cpu
  }

  /// Settle the currently open interval at the scheduler tick so process
  /// energy becomes visible without waiting for dispatch or frequency
  /// change.
  @_semantics("tarwin.context.any")
  public mutating func settleEnergy() {
    if !runs.settle(cpu: cpu, at: binding.monotonicNow()) { energyAccountingFailed = true }
  }

  /// Close the interval at the old frequency and reopen it at the binding's
  /// current frequency evidence.
  @_semantics("tarwin.context.any")
  public mutating func frequencyChanged() {
    frequencyChanged(to: binding.frequencyHz(cpu: cpu))
  }

  /// Exact form of `frequencyChanged` for evidence already observed by a
  /// trusted actuator. Zero is valid only on an idle CPU; the run book
  /// refuses the impossible pair rather than charging it.
  @_semantics("tarwin.context.any")
  public mutating func frequencyChanged(to frequencyHz: UInt64) {
    let now = binding.monotonicNow()
    let model = self.model
    if !runs.frequencyChanged(
      cpu: cpu, at: now, frequencyHz: frequencyHz,
      model: { cpu, hz in model.powerMicrowatts(cpu: cpu, frequencyHz: hz) })
    { energyAccountingFailed = true }
  }

  /// Exact accepted-write boundary forwarded by kernel frequency
  /// composition. A boundary for another CPU is malformed composition and
  /// fails closed rather than moving this CPU's charge cursor.
  @_semantics("tarwin.context.any")
  public mutating func frequencyWriteAccepted(cpu: Int, hz: UInt64) {
    guard cpu == self.cpu else {
      energyAccountingFailed = true
      return
    }
    frequencyChanged(to: hz)
  }

  @_semantics("tarwin.context.any")
  public mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {
    machine.endCPUAccounting(executing: executing, charging: charging)
    guard executing != 0, charging != 0 else { return }
    let model = self.model
    if !runs.switchCPU(
      cpu, at: binding.monotonicNow(), to: nil, frequencyHz: 0,
      model: { cpu, hz in model.powerMicrowatts(cpu: cpu, frequencyHz: hz) })
    { energyAccountingFailed = true }
  }

  @_semantics("tarwin.context.any")
  public mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {
    machine.beginCPUAccounting(executing: executing, charging: charging)
    guard executing != 0, charging != 0,
      let account = binding.energyAccount(thread: charging)
    else { return }
    let now = binding.monotonicNow()
    let hz = binding.frequencyHz(cpu: cpu)
    let model = self.model
    if !runs.switchCPU(
      cpu, at: now, to: account, frequencyHz: hz,
      model: { cpu, hz in model.powerMicrowatts(cpu: cpu, frequencyHz: hz) })
    { energyAccountingFailed = true }
  }

  @_semantics("tarwin.context.any")
  public mutating func save(thread: UInt64) { machine.save(thread: thread) }

  @_semantics("tarwin.context.any")
  public mutating func restore(thread: UInt64) { machine.restore(thread: thread) }

  @_semantics("tarwin.context.any")
  public mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {
    machine.saveUserFPForKernel(thread: thread, depth: depth)
  }

  @_semantics("tarwin.context.any")
  public mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {
    machine.restoreUserFPForKernel(thread: thread, depth: depth)
  }

  @_semantics("tarwin.context.any")
  public mutating func enterIdle() { machine.enterIdle() }

  @_semantics("tarwin.context.any")
  public mutating func enterIdle(state: Int?) { machine.enterIdle(state: state) }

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
  public mutating func schedulerEvent(_ event: SchedulerEvent) { machine.schedulerEvent(event) }

  @_semantics("tarwin.context.any")
  public mutating func schedulerMeasure(_ measure: SchedulerMeasure) {
    machine.schedulerMeasure(measure)
  }
}
