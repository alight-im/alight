import TarwinABI
import TarwinObject
import TarwinSyscall

/// Kernel boundary for the private Port.enter call. LibTessera enters the
/// kernel only to consume the submission ring and to sleep; the completions
/// themselves are read from the shared ring in user space. The implementation
/// supplies the submitting process's identity, the ring-work capture that
/// turns operation records into backend work, and the waiter slots.
public protocol PortEnterCaller {
  associatedtype Work: PortRingWork
  associatedtype Scheduler: PortWaitScheduler
  /// Hold the port and the caller's table locks across the body, exactly as
  /// for the public port calls. The operands are the caller process's KOID,
  /// the capture implementation and the monotonic clock. An implementation
  /// with handle-close cancellation must open the exact-name wait pin before
  /// those locks and keep it open until the body's enrollment outcome is
  /// known; opening it inside the body would re-enter the table lock beneath
  /// the port lock.
  mutating func withPort(
    named: UInt64,
    _ body: (inout PortObject, inout HandleTable, UInt64, inout Work, inout Scheduler, UInt64) ->
      PortEnterOutcome<Scheduler.Ticket>
  ) -> PortEnterOutcome<Scheduler.Ticket>
  /// Park a previously enrolled waiter exactly once. The implementation owns
  /// the thread switch; the provider only consumes the terminal result.
  mutating func park(_ ticket: Scheduler.Ticket) -> PortWaitEnd
}

/// The outcome of one `Port.enter` step. `blocked` carries the scheduler
/// ticket of an already-enrolled waiter: the ticket is parked exactly once
/// by the caller, and readiness, a peer doorbell or a spurious wake are the
/// only ways the wait ends.
public enum PortEnterOutcome<Ticket> {
  case completed(CallResult)
  case blocked(Ticket)
}

private func enterError(_ code: UInt32) -> CallResult {
  CallResult(status: syscallStatus(code, 1))
}

/// The `Port.enter` system call in the two steps a trap layer needs when
/// its thread switch happens outside the system call frame: `begin`
/// validates, consumes submissions and flushes completions under the port
/// lock, and the caller parks a blocked outcome exactly once before
/// re-entering.
public enum SplitPortEnterCalls {
  /// Validate, consume submissions and flush completions under the port lock.
  /// A blocked outcome is already enrolled; the caller must park it exactly
  /// once, then re-enter, because readiness, a peer doorbell or a spurious
  /// wake are the only ways out.
  public static func begin<C: PortEnterCaller>(
    context: inout C, words: UnsafeBufferPointer<UInt64>
  ) -> PortEnterOutcome<C.Scheduler.Ticket> {
    guard words.count == 2 else { return .completed(enterError(1)) }
    let name = unsafe words[0]
    let deadline = unsafe words[1]
    return context.withPort(named: name) { entry, table, process, work, scheduler, now in
      switch entry.prepareEnter(
        name: name, process: process, table: &table, deadline: deadline, now: now, work: &work)
      {
      case .error(let code): return .completed(enterError(code))
      case .ready: return .completed(CallResult())
      case .wouldSleep:
        guard
          let ticket = unsafe scheduler.enrollWaiter(
            named: name, on: entry.header, deadline: deadline, now: now)
        else { return .completed(enterError(30)) }
        return .blocked(ticket)
      }
    }
  }
}

/// Blocking Port.enter provider: private call 65543, two words (port handle,
/// deadline). Ringless ports are Unsupported, other processes' rings are
/// AccessDenied; both come from prepareEnter's own validation.
public struct PortEnterCalls<C: PortEnterCaller>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.portEnter ? 2 : nil
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.portEnter else { return enterError(10) }
    while true {
      switch unsafe SplitPortEnterCalls.begin(context: &context, words: words) {
      case .completed(let result): return result
      case .blocked(let ticket):
        switch context.park(ticket) {
        case .woken: continue
        case .timeout: return enterError(25)
        case .cancelled: return enterError(26)
        }
      }
    }
  }
}
