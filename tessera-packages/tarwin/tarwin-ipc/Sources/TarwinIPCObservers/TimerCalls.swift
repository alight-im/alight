import TarwinABI
import TarwinObject
import TarwinSched
import TarwinSyscall
import TarwinTime

/// Kernel boundary for timer calls. The implementation owns timer object
/// minting, the caller's process identity and table, the monotonic clock and
/// the entitlement check. Handle publication happens inside withNewTimer,
/// with the object and table locks held exactly as for ports.
public protocol TimerCaller {
  associatedtype Ports: SignalPorts
  /// Allocate and charge a fresh timer object of the given clock, then hold
  /// the registry and table locks until publication commits or rolls back.
  /// The body registers the object in the shared timer table and publishes
  /// its handle.
  mutating func withNewTimer(
    clock: UInt64,
    _ body: (UnsafePointer<ObjectHeader>, inout TimerTable, inout HandleTable) -> CallResult
  ) -> CallResult
  /// Hold the caller's table writer lock, the lock of the timer table that
  /// holds the timer `source` names in that table, and the clock across the
  /// body. A name that is no timer still runs the body, on any table, so
  /// that the body reports what is wrong with it. The first operand is the caller process's KOID, the
  /// last the kernel Monotonic time. The table itself places a Boottime
  /// timer on the Boot clock, from the time slept the kernel reports to it
  /// on resume (`TimerTable.systemSlept(for:)`).
  mutating func withTimers<R>(
    source: UInt64,
    _ body: (UInt64, borrowing HandleTable, inout TimerTable, inout Ports, UInt64) -> R
  ) -> R
  /// tessera.power.wake, intersected with the job ceiling.
  var wakeEntitled: Bool { get }
  /// The calling thread's scheduling class (the numbering of `SchedClass`),
  /// for the slack cap of section 17.2 rule 1; nil where no class is known,
  /// which leaves a stated slack as it is.
  var callerSchedulingClass: UInt8? { get }
}

extension TimerCaller {
  public var callerSchedulingClass: UInt8? { nil }
}

private enum CancelOutcome { case invalidHandle, wrongType, denied, cancelled, idle }

private func timerError(_ code: UInt32) -> CallResult {
  CallResult(status: syscallStatus(code, 1))
}

/// The system-call provider of `Timer.create`, `Timer.set`,
/// `Timer.setPeriodic` and `Timer.cancel` (Tarwin §17.2). Register-word
/// validation happens before any timer shard lock; an arming that is taken
/// on owes exactly one completion, synchronously refused with `OutOfMemory`
/// when the destination port has no completion reservation left.
public struct TimerCalls<C: TimerCaller>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.timerCreate, TarwinCall.timerCancel: return 1
    case TarwinCall.timerSet: return 6
    case TarwinCall.timerSetPeriodic: return 7
    default: return nil
    }
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  private static func result(_ arm: TimerArmResult) -> CallResult {
    switch arm {
    case .armed: return CallResult()
    case .invalidArgument: return timerError(1)
    case .invalidHandle: return timerError(2)
    case .wrongType: return timerError(3)
    case .denied: return timerError(4)
    case .notEntitled: return timerError(5)
    // A system call arms under locks it may wait for, so it is never busy.
    // Fixed completion-reservation storage is kernel memory.
    case .limit, .busy: return timerError(30)
    }
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number) else { return timerError(10) }
    guard words.count == Int(count) else { return timerError(1) }
    switch number {
    case TarwinCall.timerCreate:
      // Clock must be Monotonic (0) or Boottime (1).
      guard let clock = unsafe TimerClock(rawValue: words[0]) else { return timerError(1) }
      return unsafe context.withNewTimer(clock: words[0]) { header, timers, table in
        guard unsafe timers.register(header.pointee.koid, clock: clock) else { return timerError(30) }
        switch unsafe table.install(header, rights: TarwinRights.defaultCreated) {
        case .installed(let name): return CallResult(first: name)
        default:
          unsafe timers.free(header.pointee.koid)
          return timerError(33)
        }
      }
    case TarwinCall.timerCancel:
      let outcome = unsafe context.withTimers(source: words[0]) { process, table, timers, ports, now in
        var object: UInt64 = 0
        switch unsafe table.reader.pinWithinEpoch(words[0], kind: TarwinKind.timer, need: 8) {
        case .invalidHandle: return CancelOutcome.invalidHandle
        case .wrongType: return .wrongType
        case .accessDenied: return .denied
        case .found(let ref):
          object = unsafe ref.header.pointee.koid
          unsafe ref.drop { _ in preconditionFailure("lost locked timer reference") }
        }
        guard let cancelled = timers.cancel(object, at: now, ports: &ports) else {
          return CancelOutcome.invalidHandle
        }
        return cancelled ? .cancelled : .idle
      }
      switch outcome {
      case .cancelled: return CallResult(first: 1)
      case .idle: return CallResult()
      case .invalidHandle: return timerError(2)
      case .wrongType: return timerError(3)
      case .denied: return timerError(4)
      }
    default:
      let periodic = number == TarwinCall.timerSetPeriodic
      let first = unsafe words[1]
      let slackOrPeriod = unsafe words[2]
      let slack = unsafe words[periodic ? 3 : 2]
      let options = unsafe words[periodic ? 4 : 3]
      let destination = unsafe words[periodic ? 5 : 4]
      let key = unsafe words[periodic ? 6 : 5]
      // Only the Wake flag exists; period zero would fire unboundedly often.
      guard options & ~1 == 0, !periodic || slackOrPeriod != 0 else { return timerError(1) }
      let wakeEntitled = context.wakeEntitled
      let schedulingClass = context.callerSchedulingClass
      let arm = unsafe context.withTimers(source: words[0]) { process, table, timers, ports, now in
        // Section 17.2 rule 1: the thread's class caps the slack a timer of
        // its may carry ("up to 1 ms for UserInteractive" and so on). A
        // stated slack is permission, so the cap never widens it, and a
        // caller that states none of its own precision need (slack 0) keeps
        // precise timing whatever its class. The interval a periodic timer
        // measures is its period; a one-shot measures arming to deadline.
        var effective = slack
        if let schedulingClass {
          let period = periodic ? slackOrPeriod : 0
          let interval = periodic ? period : (first > now ? first - now : 0)
          let cap = timerTolerance(forSchedulingClass: schedulingClass).limit(interval: interval)
          effective = min(slack, cap)
        }
        return unsafe timers.arm(
          process: process, source: words[0], first: first,
          period: periodic ? slackOrPeriod : 0, slack: effective,
          wake: options & 1 != 0, wakeEntitled: wakeEntitled,
          destination: destination, key: key,
          table: table, at: now, ports: &ports)
      }
      return Self.result(arm)
    }
  }
}
