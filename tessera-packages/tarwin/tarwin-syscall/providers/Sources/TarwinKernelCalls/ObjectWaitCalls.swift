import TarwinABI
import TarwinObject
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall

/// Resolve with Wait rights and hold the signal lock through the callback.
public protocol ObjectWaitContext: WaitQueueContext {
  /// Separate from physical-address waits: object koids are a different key space.
  var objectWaits: UnsafePointer<AddressQueue> { get }
  /// Transfer a pin to the wait only when body returns blocked; release on ready.
  func withWaitObject(name: UInt64, mask: UInt32,
    _ body: (UnsafePointer<ObjectHeader>) -> SplitWaitResult) -> SplitWaitResult
  /// The thread's object wait reached its terminal completion edge. This is
  /// where the calling thread drops wait-lifetime state such as its object
  /// pin; wake publication may have happened on another thread and cannot
  /// release that state for it.
  func finishedObjectWait(_ ticket: SleepTicket, reason: WaitEnd)
}

public extension ObjectWaitContext {
  /// Compositions without per-thread object lifetime state have nothing to
  /// settle at the terminal edge.
  func finishedObjectWait(_ ticket: SleepTicket, reason: WaitEnd) {}
}

/// Native callers can keep the stack parked until the ticket completes.
public protocol ObjectWaitParkContext: ObjectWaitContext {
  func park(_ ticket: SleepTicket) -> WaitEnd
}

/// Wake synchronous Object.wait sleepers after a signal update. Call this from
/// the same serialized object notification path that delivers waitAsync
/// observers, after the object's new signal word is visible. It returns the
/// number of tickets made ready; waiters for disjoint signal bits stay queued.
// Invariant: The wait queue is the context's stable kernel storage, alive for
// as long as the context.
public func wakeObjectWaiters(
  _ queue: UnsafePointer<AddressQueue>, object: UnsafePointer<ObjectHeader>,
  change: (AddressChange) -> Void
) -> UInt32 {
  unsafe queue.pointee.wakeObject(
    WaitAddress(frame: object.pointee.koid, offset: 0), signals: object.pointee.signals,
    change: change) ?? 0
}

/// Object.wait is a synchronous ABI call with a non-parking kernel entry.
public struct ObjectWaitCalls<C: ObjectWaitContext> {
  public let context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.objectWait ? 3 : nil
  }
  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it. The wait queue is the
  // context's stable kernel storage, alive for as long as the context. An
  // object header comes from a pinned handle, a held grant or a fresh mint and
  // is alive for the whole use. Buffers are kernel scratch, sliced only inside
  // the size they were made with; a user address is never turned into a pointer
  // and goes to the context's fault-recoverable copy.
  public func begin(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> SplitWaitResult {
    guard number == TarwinCall.objectWait else {
      return .completed(CallResult(status: syscallStatus(10, 1)))
    }
    guard words.count == 3, let mask = unsafe UInt32(exactly: words[1]), mask != 0 else {
      return .completed(CallResult(status: syscallStatus(1, 1)))
    }
    let deadline = unsafe words[2]
    return unsafe context.withWaitObject(name: words[0], mask: mask) { object in
      guard TarwinObjectSignals.waitMaskValid(kind: unsafe object.pointee.kind, signals: mask) else {
        return .completed(CallResult(status: syscallStatus(1, 1)))
      }
      let signals = unsafe object.pointee.signals
      if signals & mask != 0 { return .completed(CallResult(first: UInt64(signals))) }
      let result = unsafe context.objectWaits.pointee.armObject(slot: context.threadSlot,
        key: WaitAddress(frame: object.pointee.koid, offset: 0), objectMask: mask,
        deadline: deadline,
        load: { unsafe UInt64(object.pointee.signals) }, now: { context.monotonic() },
        change: { context.change($0, deadline: deadline) })
      switch result {
      case .blocked(let ticket): return .blocked(ticket)
      case .ready(let signals): return .completed(CallResult(first: UInt64(signals)))
      case .timeout: return .completed(CallResult(status: syscallStatus(25, 1)))
      case .badState: return .completed(CallResult(status: syscallStatus(23, 1)))
      case .invalidArgument, .fault: return .completed(CallResult(status: syscallStatus(1, 1)))
      }
    }
  }
  // Invariant: The wait queue is the context's stable kernel storage, alive for
  // as long as the context.
  public func complete(_ ticket: SleepTicket, reason: WaitEnd) -> CallResult {
    context.finishedObjectWait(ticket, reason: reason)
    let result = waitCallCompletion(reason)
    guard reason == .woken else { return CallResult(status: result.status) }
    // The result is the publication that satisfied the wait. Sampling the
    // object again here would race a clear before resumption and could make a
    // successful wait report no signals at all.
    guard let signals = unsafe context.objectWaits.pointee.objectWakeSnapshot(ticket) else {
      return CallResult(status: syscallStatus(23, 1))
    }
    return CallResult(first: UInt64(signals))
  }
}

extension ObjectWaitCalls: CallProvider where C: ObjectWaitParkContext {
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }
  // Invariant: The dispatcher's `words` buffer is handed on unchanged; nothing
  // is read through it here.
  public func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    switch unsafe begin(number: number, words: words) {
    case .completed(let result): return result
    case .blocked(let ticket): return complete(ticket, reason: context.park(ticket))
    }
  }
}
