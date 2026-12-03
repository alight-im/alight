import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinSyscall
import TarwinTime

/// The time calls over the native call context (Tarwin §10.4, §17.1):
/// `TimeCalls`, `TimeDetailsCalls` and `ClockCalls` compose over it directly.
@safe
public struct KernelTimeContext<M: TimeCallMachine> {
  public let task: KernelTaskContext<M>
  public let clocks: KernelClockSpace

  @_semantics("tarwin.context.any")
  public init(task: KernelTaskContext<M>, clocks: KernelClockSpace) {
    self.task = task
    self.clocks = clocks
  }
}

extension KernelTimeContext: TimeCallClock {
  /// `Monotonic`, `Boottime` and `Realtime` from the clocks; `ProcessCpu`
  /// and `ThreadCpu` from the scheduler's accounts of the caller. Nil for
  /// `Realtime` while UTC is unset and for every clock while suspending.
  // Invariant: `task.process` is the caller's pinned process state.
  @_semantics("tarwin.context.any")
  public func read(clock: UInt32) -> UInt64? {
    switch clock {
    case 0: return clocks.read(machine: task.machine)?.monotonic
    case 1: return clocks.read(machine: task.machine)?.boot
    case 2: return clocks.read(machine: task.machine)?.utc
    case 3: return unsafe task.machine.usage(ofProcess: task.process).cpuTime
    case 4: return task.machine.cpuTimeOfCurrentThread()
    default: return nil
    }
  }
}

extension KernelTimeContext: TimeDetailsSource {
  @_semantics("tarwin.context.any")
  public func resolution(clock: UInt32) -> UInt64? { clock <= 4 ? clocks.resolution : nil }

  @_semantics("tarwin.context.any")
  public func realtimeDetails() -> RealtimeDetailsState? { clocks.details(machine: task.machine) }

  public var userRange: Range<UInt64> {
    @_semantics("tarwin.context.any") get { task.machine.userRange }
  }

  // Invariant: `from` is the provider's kernel storage; the user address
  // goes only to the machine's fault-recoverable accessor.
  @_semantics("tarwin.context.any")
  public mutating func writeBytes(to address: UInt64, from: UnsafeRawBufferPointer) -> Bool {
    unsafe copyBytesToUser(
      to: address, from: from, range: task.machine.userRange, primitive: task.machine.copy)
  }
}

extension KernelTimeContext: ClockControlContext {
  /// The handle must be the registered `Clock` resource (Tarwin §9.4); its
  /// koid is what the clocks accept as authority.
  @_semantics("tarwin.context.any")
  public mutating func changeClock(
    resource: UInt64, _ change: ClockChange, trusted: Bool, errorBound: UInt64
  ) -> ClockControlOutcome {
    let koid: UInt64
    switch task.proveResource(resource, kind: .clock) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .proven(let proven): koid = proven
    }
    let update: ClockUpdate =
      switch change {
      case .step(let utc): .stepUTC(utc)
      case .slew(let nanoseconds): .slewUTC(nanoseconds)
      case .leap(let insertion, let start):
        .leap(insertion ? .insertion : .deletion, startingAtBoot: start)
      }
    return clocks.update(
      update, authorizedBy: koid, trusted: trusted, errorBound: errorBound, machine: task.machine)
      ? .done : .badState
  }
}
