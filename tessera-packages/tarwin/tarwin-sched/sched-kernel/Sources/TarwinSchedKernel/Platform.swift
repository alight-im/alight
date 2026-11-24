import TarwinSched
import TarwinTime

/// What the scheduler keeps in each thread. The thread's owner embeds one in
/// the thread and never writes it; everything in it is read and written
/// under the scheduler lock.
public struct KernelSchedulerThread {
  /// The processor whose run queue holds the thread.
  public internal(set) var resident: Int
  /// The timer that ends the thread's sleep, while it sleeps to a deadline,
  /// and the processor whose timer queue holds it.
  var sleepTimer: TimerKey?
  var sleepCPU: Int

  @_semantics("tarwin.context.any")
  public init() {
    resident = 0
    sleepTimer = nil
    sleepCPU = 0
  }
}

/// An invariant of the composition that did not hold. Each is a kernel
/// fault: the scheduler cannot continue on state it cannot trust.
public enum KernelSchedulerFault: UInt8, Equatable, Sendable {
  /// The counter gave a time the clocks cannot represent.
  case clockUnreadable = 1
  /// A processor's preemption window was opened or closed out of order.
  case preemptionWindow
  /// The processor's timer refused a deadline or could not be turned off.
  case timerRefused
  /// A timer's wake time cannot be expressed on the processor's timer.
  case timerUnrepresentable
  /// A reschedule interrupt could not be sent.
  case rescheduleRefused
  /// A thread the run queue no longer has ran on after it was removed.
  case removedThreadResumed
  /// A thread the run queues hold has no record.
  case threadRecordMissing
}

/// The boundary under the scheduler: one processor's counter, interrupt
/// mask, timer and register switch, the interrupt that tells another
/// processor its run queue changed, and the scheduler's record in each
/// thread. Every operation is called with interrupts masked unless it says
/// otherwise.
public protocol KernelSchedulerPlatform {
  /// The run queue's machine boundary on this architecture.
  associatedtype Machine: SchedulerMachine

  /// The counter the clocks were made over.
  @_semantics("tarwin.context.any")
  static func counterTicks() -> UInt64

  /// Mask interrupts on this processor; the result restores the state
  /// before. Called in any interrupt state.
  @_semantics("tarwin.context.any")
  static func maskInterrupts() -> UInt64

  /// Called in any interrupt state.
  @_semantics("tarwin.context.any")
  static func restoreInterrupts(_ state: UInt64)

  @_semantics("tarwin.context.any")
  static func enableInterrupts()

  /// The processor the caller is on.
  @_semantics("tarwin.context.any")
  static func currentCPU() -> Int

  /// Program this processor's one-shot timer for a Monotonic time, or turn
  /// it off. False when the timer cannot do it.
  @_semantics("tarwin.context.any")
  static func setDeadline(_ monotonic: UInt64?) -> Bool

  /// Switch this processor's registers from one thread to another; thread
  /// zero is the processor's idle context. Returns in the context of
  /// `from`, on whichever processor next switches to it.
  @_semantics("tarwin.context.any")
  static func switchThread(from: UInt64, to: UInt64, on cpu: Int)

  /// Send the reschedule interrupt to another processor, whose handler asks
  /// for `KernelScheduler.interruptThreadWork` on its way out.
  @_semantics("tarwin.context.any")
  static func sendReschedule(to cpu: Int) -> Bool

  /// The processor's pause in a spin loop. Called in any interrupt state.
  @_semantics("tarwin.context.any")
  static func spinHint()

  /// Wait for an interrupt with interrupts masked; a pending interrupt ends
  /// the wait without being taken. The idle governor's state goes here.
  @_semantics("tarwin.context.any")
  static func waitForInterrupt()

  /// The scheduler's record in a thread, or nil for a thread that does not
  /// exist. The record stays where it is while the run queues hold the
  /// thread.
  @_semantics("tarwin.context.any")
  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>?

  /// What placement must know of a thread: its job, the processor features
  /// it needs, its demand and its job's reservation figures.
  @_semantics("tarwin.context.any")
  static func placement(of thread: UInt64) -> SchedulerThreadPlacement

  /// A window in which the processor could not be preempted has ended
  /// (section 12.9). The trace records it.
  @_semantics("tarwin.context.any")
  static func preemptionWindowClosed(_ window: PreemptionWindow, on cpu: Int)

  /// The timer objects whose deadlines this processor's timer carries: the
  /// earliest instant one of them needs the processor at.
  @_semantics("tarwin.context.any")
  static func timerObjectsWake(on cpu: Int, at now: SystemTime) -> TimerWakePlan

  /// Fire the timer objects of this processor that are due. Called under
  /// the scheduler lock on the interrupted thread's stack; what it wakes it
  /// wakes with `KernelScheduler.wakeLocked`.
  @_semantics("tarwin.context.any")
  static func fireTimerObjects(on cpu: Int, at now: SystemTime)

  /// Stop the kernel on a broken invariant.
  @_semantics("tarwin.context.any")
  static func fault(_ fault: KernelSchedulerFault) -> Never
}

extension KernelSchedulerPlatform {
  @_semantics("tarwin.context.any")
  public static func preemptionWindowClosed(_ window: PreemptionWindow, on cpu: Int) {}

  @_semantics("tarwin.context.any")
  public static func timerObjectsWake(on cpu: Int, at now: SystemTime) -> TimerWakePlan { .none }

  @_semantics("tarwin.context.any")
  public static func fireTimerObjects(on cpu: Int, at now: SystemTime) {}
}

/// One processor as the scheduler is told of it at boot.
public struct KernelSchedulerCPU: Equatable, Sendable {
  /// The frequency domain the processor belongs to.
  public let cluster: UInt32
  /// The instruction-set features it has, as placement compares them.
  public let features: UInt64
  /// Its capacity and energy cost from the firmware model (section 12.6).
  public let capacity: UInt32
  public let energy: UInt32
  public let efficiency: Bool
  /// Whether it shares a core with another processor (section 25.8).
  public let isolatedSiblings: Bool

  @_semantics("tarwin.context.any")
  public init(
    cluster: UInt32, features: UInt64, capacity: UInt32, energy: UInt32, efficiency: Bool,
    isolatedSiblings: Bool
  ) {
    self.cluster = cluster
    self.features = features
    self.capacity = capacity
    self.energy = energy
    self.efficiency = efficiency
    self.isolatedSiblings = isolatedSiblings
  }
}

/// What one processor keeps for itself. Only that processor writes it, with
/// interrupts masked; `onProcessor` is also read by the others under the
/// scheduler lock.
public struct KernelSchedulerProcessor {
  /// The thread whose stack the processor is on; zero is its idle context.
  public internal(set) var onProcessor: UInt64 = 0
  public internal(set) var timerInterrupts: UInt64 = 0
  public internal(set) var rescheduleInterrupts: UInt64 = 0
  /// Threads this processor pulled when it became idle.
  public internal(set) var pulls: UInt64 = 0
  /// Section 12.9: the window in which this processor cannot be preempted.
  var budget = PreemptionBudgetMonitor()
  var disabledSince: UInt64 = 0
  /// The longest such window under the scheduler lock, in nanoseconds, how
  /// many there were and how many were over the bound.
  public internal(set) var longestDisabled: UInt64 = 0
  public internal(set) var disabledWindows: UInt64 = 0
  public internal(set) var disabledWindowsOverBudget: UInt64 = 0

  @_semantics("tarwin.context.any")
  init() {}
}

/// Counts of the whole composition, written under the scheduler lock.
public struct KernelSchedulerCounters {
  /// Reschedule interrupts sent.
  public internal(set) var reschedulesSent: UInt64 = 0
  /// Moves refused because the thread's registers were still on a processor.
  public internal(set) var liveFrameRefusals: UInt64 = 0
  /// Longest stretch, in counter ticks, from the start of interrupt thread
  /// work to the switch it ends in.
  public internal(set) var longestThreadWorkTicks: UInt64 = 0

  @_semantics("tarwin.context.any")
  init() {}
}

/// How a sleep to a deadline ended.
public enum KernelSleepEnd: Equatable, Sendable {
  /// The deadline had passed, or passed while the thread slept.
  case deadline
  /// Another thread woke this one first.
  case woken
  /// The timer queue is full: the thread did not sleep.
  case refused
}
