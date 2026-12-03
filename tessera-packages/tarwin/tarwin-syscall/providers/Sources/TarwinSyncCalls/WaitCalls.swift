import TarwinABI
import TarwinSync
import TarwinSyscall

public protocol PinnedWaitWord {
  var physical: WaitAddress { get }
  /// Non-faulting atomic acquire load of the previously validated width.
  @_semantics("tarwin.context.any")
  func load() -> UInt64?
}

public protocol WaitQueueContext {
  associatedtype Word: PinnedWaitWord
  /// Stable kernel storage, never a user pointer.
  var waits: UnsafePointer<AddressQueue> { get }
  var threadSlot: Int { get }
  /// Enforce the caller's user address range, read permission and width,
  /// and hold a frame pin through body. Resolve faults outside all wait locks.
  func withReadable<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R?
  /// Disable preemption and prevent interrupts taking a queue lock on this CPU;
  /// restore the previous state on return. Never covers a VM fault or park.
  func critical<R>(_ body: () -> R) -> R
  /// The monotonic clock. A queue reads it with its lock held to decide
  /// whether a deadline has passed, so it must not sleep.
  @_semantics("tarwin.context.any")
  func monotonic() -> UInt64
  /// Resolve the owner bits of one already sampled 32-bit PI word to a live
  /// thread; ordinary or dead owners return 0. This deliberately receives the
  /// word value rather than the user-memory accessor: implementations must
  /// never take a second, racier user-word sample while a wait is being armed.
  @_semantics("tarwin.context.any")
  func liveOwner32(encodedWord: UInt32) -> UInt64
  /// Commit scheduler state, retain/transfer/release frame pins, update PI,
  /// and arm/disarm this ticket's timer. Queues call this with their locks held.
  @_semantics("tarwin.context.any")
  func change(_ event: AddressChange, deadline: UInt64)
}

extension WaitQueueContext {
  /// Sample the current 32-bit PI word and resolve its owner. Sync.wait uses
  /// the equality-checked entry point because its expected word is normative;
  /// requeue has no expected target word, only the owner encoding carried by
  /// the target at the locked queue decision point. That requeue sample is the
  /// one and only user-word sample used for the owner decision.
  @_semantics("tarwin.context.any")
  func currentOwner32(of word: Word) -> UInt64 {
    guard let value = word.load(), value <= UInt64(UInt32.max) else { return 0 }
    return liveOwner32(encodedWord: UInt32(value))
  }
}

public protocol WaitCallContext: WaitQueueContext {
  /// If already woken, consume the saved result rather than sleeping. No queue
  /// lock or temporary VM pin remains held. A timer expires via waits.finish.
  func park(_ ticket: SleepTicket) -> WaitEnd
}

public struct WaitCalls<C: WaitCallContext>: CallProvider {
  public let context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.syncWait32, TarwinCall.syncWait64: 3
    case TarwinCall.syncWake: 2
    case TarwinCall.syncRequeue: 4
    default: nil
    }
  }
  // All four private calls fit entirely in registers on every target.
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }
  private func error(_ c: UInt32) -> CallResult { CallResult(status: syscallStatus(c, 1)) }
  private func aligned(_ address: UInt64, _ width: UInt32) -> Bool {
    address != 0 && address % UInt64(width) == 0 && address <= UInt64.max - UInt64(width - 1)
  }
  // Invariant: The dispatcher's `words` buffer is handed on unchanged; nothing
  // is read through it here.
  public func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    switch unsafe SplitWaitCalls(context: context).begin(number: number, words: words) {
    case .completed(let result): return result
    case .blocked(let ticket): return waitCallCompletion(context.park(ticket))
    }
  }
}

/// A blocked ticket completes exactly once through AddressChange.ready.
public enum SplitWaitResult {
  case completed(CallResult)
  case blocked(SleepTicket)
}

/// Translate the winning queue completion into the syscall ABI.
public func waitCallCompletion(_ end: WaitEnd) -> CallResult {
  switch end {
  case .woken: return CallResult()
  case .timeout: return CallResult(status: syscallStatus(25, 1))
  case .cancelled: return CallResult(status: syscallStatus(26, 1))
  }
}

/// Arm without parking; consume ready callbacks even if they precede return.
public struct SplitWaitCalls<C: WaitQueueContext> {
  public let context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.syncWait32, TarwinCall.syncWait64: return 3
    case TarwinCall.syncWake: return 2
    case TarwinCall.syncRequeue: return 4
    default: return nil
    }
  }
  private func error(_ c: UInt32) -> SplitWaitResult {
    .completed(CallResult(status: syscallStatus(c, 1)))
  }
  private func aligned(_ address: UInt64, _ width: UInt32) -> Bool {
    address != 0 && address % UInt64(width) == 0 && address <= UInt64.max - UInt64(width - 1)
  }
  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it. Buffers are kernel scratch,
  // sliced only inside the size they were made with; a user address is never
  // turned into a pointer and goes to the context's fault-recoverable copy.
  public func begin(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> SplitWaitResult {
    guard let arity = argumentCount(for: number) else { return error(10) }
    guard words.count == Int(arity) else { return error(1) }
    let address = unsafe words[0]
    let width: UInt32 = number == TarwinCall.syncWait64 ? 8 : 4
    guard aligned(address, width) else { return error(1) }
    let q = unsafe context.waits
    switch number {
    case TarwinCall.syncWait32, TarwinCall.syncWait64:
      let expected = unsafe words[1]
      let deadline = unsafe words[2]
      guard width != 4 || expected <= UInt32.max else { return error(1) }
      let arm = context.withReadable(address, width: width) { word in
        context.critical {
          unsafe q.pointee.arm(
            slot: context.threadSlot, key: word.physical, width: width, expected: expected,
            deadline: deadline,
            owner: width == 4 ? context.liveOwner32(encodedWord: UInt32(expected)) : 0,
            load: { word.load() }, now: { context.monotonic() },
            change: { context.change($0, deadline: deadline) })
        }
      }
      switch arm {
      case .none, .invalidArgument, .fault: return error(1)
      case .badState: return error(23)
      case .timeout: return error(25)
      case .blocked(let t):
        return .blocked(t)
      }
    case TarwinCall.syncWake:
      guard let count = unsafe UInt32(exactly: words[1]) else { return error(1) }
      return context.withReadable(address, width: 4) { word in
        guard
          let n = context.critical({
            unsafe q.pointee.wake(
              word.physical, count: count, change: { context.change($0, deadline: .max) })
          })
        else { return error(1) }
        return .completed(CallResult(first: UInt64(n)))
      } ?? error(1)
    default:
      let target = unsafe words[2]
      guard aligned(target, 4), let wake = unsafe UInt32(exactly: words[1]),
        let move = unsafe UInt32(exactly: words[3])
      else { return error(1) }
      return context.withReadable(address, width: 4) { source in
        context.withReadable(target, width: 4) { dest in
          guard
            let n = context.critical({
              unsafe q.pointee.requeue(
                from: source.physical, wake: wake, to: dest.physical, move: move,
                newOwner: { context.currentOwner32(of: dest) },
                change: { context.change($0, deadline: .max) })
            })
          else { return error(1) }
          return .completed(CallResult(first: UInt64(n.woken)))
        } ?? error(1)
      } ?? error(1)
    }
  }
}
