import TarwinArchHostedMachine
import TarwinCountersHosted
import TarwinObserve
import TarwinObserveEntries
import TarwinProbe
import TarwinProbeEntries

/// The observation platform of a kernel composed over the hosted machine
/// (Tarwin.md sections 27.2 and 28.2): Monotonic timestamps come from the
/// composed kernel's published clock, the probe instruction meter is the
/// boot-claimed counter exposed by `HostedCounters`, and native probes enter
/// through the composition's one pinned `ProbeDispatcher`.
///
/// `monotonic` is the composition's clock read, ordinarily the hosted
/// timekeeper's `now().monotonic`, and answers nil when Monotonic is absent.
/// It is injected rather than read from the raw machine counter because the
/// raw counter counts through system sleep while Monotonic does not. The
/// dispatcher must have storage for every CPU of `machine`. The kernel arms
/// the meter once on each CPU with `HostedCounters.armInstructionMeter` when
/// that CPU's counters start; until then `retiredInstructions` is zero,
/// which is exactly why a machine without the meter must not attach probes.
public struct HostedObserverPlatform: KernelProbeDispatcherPlatform, @unchecked Sendable {
  public let machine: HostedMachine
  public let counters: HostedCounters
  public let dispatcher: UnsafePointer<ProbeDispatcher>
  public let monotonicClock: @Sendable () -> UInt64?

  // Invariant: `dispatcher` is pinned for the kernel's life and has one
  // running-image slot for every CPU of `machine`; `monotonicClock` is the
  // kernel's published Monotonic clock for the same lifetime.
  public init(
    machine: HostedMachine, counters: HostedCounters,
    dispatcher: UnsafePointer<ProbeDispatcher>,
    monotonic: @escaping @Sendable () -> UInt64?
  ) {
    self.machine = machine
    self.counters = counters
    self.dispatcher = dispatcher
    monotonicClock = monotonic
  }

  public var probeDispatcher: UnsafePointer<ProbeDispatcher> { dispatcher }

  /// The CPU the hit runs on. A hook of a hosted kernel is hit only while a
  /// hosted CPU executes; answering zero here would silently use another
  /// CPU's running-image slot, so misuse of the platform is a composition
  /// error rather than a hit on the wrong CPU.
  public func probeCPU() -> UInt64 {
    guard let cpu = machine.currentCPU else {
      preconditionFailure("a hosted probe hook was hit while no hosted CPU executed")
    }
    return UInt64(cpu)
  }

  /// The published Monotonic clock. It is absent while the system is asleep
  /// (when no hook can run) or when the clock composition is broken; neither
  /// is a timestamp to invent.
  public func monotonicNanos() -> UInt64 {
    guard let time = monotonicClock() else {
      preconditionFailure("a hosted observation hook ran without a Monotonic clock")
    }
    return time
  }

  /// The calling CPU's widened retired-kernel-instruction count.
  public func retiredInstructions() -> UInt64 {
    counters.readInstructionMeter()
  }
}
