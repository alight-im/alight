import TarwinSched

/// What the energy accounting of one CPU asks the kernel composition.
public protocol EnergyDispatchBinding {
  /// The scheduler's Monotonic time on the calling CPU.
  @_semantics("tarwin.context.any")
  mutating func monotonicNow() -> UInt64
  /// The energy account of the process `thread` belongs to, or nil for a
  /// thread no process is charged for (a kernel thread). Constant time:
  /// the thread object holds its process's account.
  @_semantics("tarwin.context.any")
  mutating func energyAccount(thread: UInt64) -> EnergyAccount?
  /// The frequency `cpu`, the calling CPU, runs at now; never zero while
  /// it runs a thread. A CPU whose frequency is not known reports any
  /// value its energy model does not have, and its time is unmodelled.
  @_semantics("tarwin.context.any")
  mutating func frequencyHz(cpu: Int) -> UInt64
}

/// The scheduler's switch joined to the run book (Tarwin §26.5: "CPU
/// energy from the energy model and its run time per frequency"). One per
/// CPU, wrapped around that CPU's machine like `CPUAccountingMachine`.
///
/// The accounting hooks are the boundaries: the outgoing run is closed
/// before its frame is saved and the incoming one opened after its frame
/// is restored, charged to the thread that owns the scheduling context, so
/// a server working on a donated context is charged to its caller
/// (§12.5). The time between the two hooks is the switch itself and is
/// charged to no process. Nothing here is shared with another CPU but the
/// cells of the processes this CPU runs.
///
/// A boundary the book refuses (time running backwards, an account that
/// is not open) latches `energyAccountingFailed`; the CPU then accounts
/// nothing for that run and goes on with the next.
public struct EnergyAccountingMachine<Machine: SchedulerMachine, Binding: EnergyDispatchBinding>:
  SchedulerMachine
{
  public var machine: Machine
  public var binding: Binding
  public let runs: EnergyRunBook
  /// The validated model, pinned by the composition for as long as the
  /// machine exists.
  public let models: UnsafePointer<CPUEnergyModelSet>
  public let cpu: Int
  public private(set) var energyAccountingFailed = false

  @_semantics("tarwin.context.any")
  public init(
    machine: Machine, binding: Binding, runs: EnergyRunBook,
    models: UnsafePointer<CPUEnergyModelSet>, cpu: Int
  ) {
    self.machine = machine
    self.binding = binding
    self.runs = runs
    self.models = models
    self.cpu = cpu
  }

  private func power(_ cpu: Int, _ hz: UInt64) -> UInt32? {
    models.pointee.powerMicrowatts(cpu: cpu, frequencyHz: hz)
  }

  /// The scheduler tick of a running CPU: what the current thread used
  /// since the last boundary reaches its process now rather than at the
  /// next switch.
  @_semantics("tarwin.context.any")
  public mutating func settleEnergy() {
    if !runs.settle(cpu: cpu, at: binding.monotonicNow()) { energyAccountingFailed = true }
  }

  /// This CPU's frequency changed (its performance request was written):
  /// the run so far is charged at the old frequency and what follows at
  /// the one the binding reports now.
  @_semantics("tarwin.context.any")
  public mutating func frequencyChanged() {
    frequencyChanged(to: binding.frequencyHz(cpu: cpu))
  }

  /// This CPU's frequency changed to a frequency the caller observed
  /// directly. The frequency actuator uses this form because the accepted
  /// control point is the exact frequency evidence; the binding does not
  /// need to re-read or infer it.
  @_semantics("tarwin.context.any")
  public mutating func frequencyChanged(to frequencyHz: UInt64) {
    let now = binding.monotonicNow()
    if !runs.frequencyChanged(cpu: cpu, at: now, frequencyHz: frequencyHz, model: power) {
      energyAccountingFailed = true
    }
  }

  @_semantics("tarwin.context.any")
  public mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {
    machine.endCPUAccounting(executing: executing, charging: charging)
    guard executing != 0, charging != 0 else { return }
    if !runs.switchCPU(cpu, at: binding.monotonicNow(), to: nil, frequencyHz: 0, model: power) {
      energyAccountingFailed = true
    }
  }

  @_semantics("tarwin.context.any")
  public mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {
    machine.beginCPUAccounting(executing: executing, charging: charging)
    guard executing != 0, charging != 0,
      let account = binding.energyAccount(thread: charging)
    else { return }
    let now = binding.monotonicNow()
    let hz = binding.frequencyHz(cpu: cpu)
    if !runs.switchCPU(cpu, at: now, to: account, frequencyHz: hz, model: power) {
      energyAccountingFailed = true
    }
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
  public mutating func schedulerEvent(_ event: SchedulerEvent) { machine.schedulerEvent(event) }

  @_semantics("tarwin.context.any")
  public mutating func schedulerMeasure(_ measure: SchedulerMeasure) {
    machine.schedulerMeasure(measure)
  }
}

extension EnergyAccountingMachine: FrequencyWriteObserver {
  /// The actuator's accepted frequency is the exact frequency evidence this
  /// machine exists to observe. A mismatched CPU is malformed composition
  /// evidence: it fails accounting rather than charging the boundary to a
  /// CPU whose run it does not own.
  @_semantics("tarwin.context.any")
  public mutating func frequencyWriteAccepted(cpu: Int, hz: UInt64) {
    guard cpu == self.cpu else {
      energyAccountingFailed = true
      return
    }
    frequencyChanged(to: hz)
  }
}
