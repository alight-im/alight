import TarwinBlockQos
import TarwinSched
import TarwinSchedKernel

/// Conversion between the scheduler's internal class numbering and the
/// six-class thread QoS numbering of the system-call ABI. The scheduler keeps
/// class zero for the idle context; the ABI scale has no idle class and starts
/// at Background. A block command is part of the ABI-facing enforcement
/// contract, so using the scheduler number directly would stamp every class
/// one band too high.
public enum BlockQosKernelClass {
  /// The ABI thread class of a live scheduler class, or nil for idle and
  /// values outside the scheduler's live-thread range. Nil is not clamped:
  /// a kernel thread report that cannot authenticate its class is no report,
  /// never evidence of either Background or Deadline urgency.
  @_semantics("tarwin.context.any")
  public static func abiClass(ofSchedulingClass schedulingClass: UInt8) -> UInt8? {
    guard (SchedClass.background...SchedClass.deadline).contains(schedulingClass) else {
      return nil
    }
    return schedulingClass - SchedClass.background
  }
}

/// The production execution snapshot of one attributed submission over the
/// native kernel scheduler. The composition constructs this value at the
/// boundary where it has already authenticated which process the running
/// thread belongs to — normally the syscall or kernel-service context that is
/// submitting the block command. `process` is that process object's KOID.
///
/// A thread's process membership is immutable, so the snapshot question that
/// remains submission-time state is its effective class. That class is read
/// under the scheduler lock through `runningEffectiveClass`, bringing deadline
/// accounting current and including wait donation and work-interval boost.
/// The scheduler's internal numbering is translated before it reaches block
/// QoS: `BlockQosExecutionReport` is specified in the ABI scale.
///
/// Taking the scheduler lock is part of the report. The caller therefore uses
/// this adapter only where the composition's lock order allows block
/// submission to enter the scheduler; the adapter never caches a class to
/// avoid that ordering question.
@safe
public struct BlockQosKernelExecution<Platform: KernelSchedulerPlatform>:
  BlockQosExecutionContext
{
  /// The kernel scheduler value. It is copyable because every copy names the
  /// same pinned scheduler storage.
  public let scheduler: KernelScheduler<Platform>
  /// Kernel object ID of the process the submitting thread belongs to.
  public let process: UInt64

  @_semantics("tarwin.context.any")
  public init(scheduler: KernelScheduler<Platform>, process: UInt64) {
    self.scheduler = scheduler
    self.process = process
  }

  /// The running thread's effective class, translated to the ABI scale, with
  /// the process identity supplied by the composition. Nil when the processor
  /// is in its idle or otherwise unattributed context, the process identity is
  /// absent, or the scheduler reports a class outside the live-thread range.
  @_semantics("tarwin.context.any")
  public mutating func executionReport() -> BlockQosExecutionReport? {
    guard process != 0 else { return nil }
    let scheduler = self.scheduler
    let mask = scheduler.enter()
    let cpu = Platform.currentCPU()
    let now = scheduler.monotonic()
    let schedulingClass: UInt8?
    if let reported = scheduler.withRunQueue(cpu, { queue in
      queue.runningEffectiveClass(now: now)
    }) {
      schedulingClass = reported
    } else {
      schedulingClass = nil
    }
    scheduler.leave(mask)
    guard let schedulingClass,
      let effectiveClass = BlockQosKernelClass.abiClass(ofSchedulingClass: schedulingClass)
    else { return nil }
    return BlockQosExecutionReport(effectiveClass: effectiveClass, process: process)
  }
}
