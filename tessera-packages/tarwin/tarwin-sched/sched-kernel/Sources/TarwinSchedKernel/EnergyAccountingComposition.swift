import TarwinSched
import TarwinSchedEnergy
import TarwinTime

/// The kernel platform boundary as a dispatch-time process-energy binding.
///
/// The value is deliberately small: clock conversion uses the same
/// `SystemClocks` object as the scheduler, while process identity and
/// current-frequency evidence remain static platform hooks. It carries no
/// account table, frequency policy or machine state of its own, so one value
/// can be embedded in each CPU's `SchedulerEnergyAccountingMachine` without
/// copying ownership.
@safe
public struct KernelSchedulerEnergyBinding<Platform: KernelSchedulerPlatform>:
  SchedulerEnergyDispatchBinding, @unchecked Sendable
{
  private let clocks: UnsafePointer<SystemClocks>

  /// Pin the same clocks passed to `KernelScheduler.compose`. They must
  /// outlive the scheduler and must be written only while every processor is
  /// stopped, exactly as the scheduler's own clock invariant requires.
  // Invariant: the caller vouches for the clock lifetime and publication
  // discipline. This handle only reads through the pointer.
  @_semantics("tarwin.context.any")
  @unsafe public init(clocks: UnsafePointer<SystemClocks>) {
    unsafe self.clocks = unsafe clocks
  }

  /// The scheduler's Monotonic instant in nanoseconds. An unreadable clock
  /// is the same machine-composition fault as scheduler time conversion:
  /// energy accounting must never invent a boundary instant.
  // Invariant: `clocks` is the pinned composition clock of the unsafe
  // initializer.
  @_semantics("tarwin.context.any")
  public mutating func monotonicNow() -> UInt64 {
    guard let time = unsafe clocks.pointee.read(counter: Platform.counterTicks()) else {
      Platform.fault(.clockUnreadable)
    }
    return time.monotonic
  }

  @_semantics("tarwin.context.any")
  public mutating func energyAccount(thread: UInt64) -> SchedulerEnergyAccount? {
    Platform.energyAccount(thread: thread)
  }

  @_semantics("tarwin.context.any")
  public mutating func frequencyHz(cpu: Int) -> UInt64 {
    Platform.energyFrequencyHz(on: cpu)
  }
}

/// Construct one CPU's exact process-energy scheduler machine over the
/// kernel platform binding. This helper exists so a platform composition
/// cannot accidentally give the energy adapter a different clock object from
/// the scheduler or forget which CPU's frequency evidence it owns; account
/// and frequency hooks themselves remain platform evidence because only the
/// object machine knows process lifetimes and frequency hardware.
///
/// `Machine` is the architecture's inner machine, not `Platform.Machine`:
/// a composed platform normally sets `Platform.Machine` to this function's
/// adapter type and passes the inner architecture machine here for each CPU.
/// Keeping those types distinct is what lets the result satisfy
/// `KernelScheduler.compose`'s machine closure exactly instead of wrapping
/// an already-composed machine a second time.
// Invariant: `clocks`, `runs` and `model` all name caller-pinned machine
// composition storage with the scheduler lifetime documented on their types.
@_semantics("tarwin.context.any")
@unsafe public func makeKernelSchedulerEnergyMachine<
  Platform: KernelSchedulerPlatform,
  Machine: SchedulerMachine & ~Copyable
>(
  platform: Platform.Type, machine: consuming Machine, cpu: Int,
  clocks: UnsafePointer<SystemClocks>, runs: SchedulerEnergyRunBook,
  model: SchedulerCPUEnergyAccountingModel
) -> SchedulerEnergyAccountingMachine<
  Machine, KernelSchedulerEnergyBinding<Platform>
> {
  SchedulerEnergyAccountingMachine(
    machine: machine,
    binding: unsafe KernelSchedulerEnergyBinding<Platform>(clocks: clocks),
    runs: runs, model: model, cpu: cpu)
}
