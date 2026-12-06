import TarwinABI
import TarwinIPC
import TarwinIPCChannels
import TarwinSyscall

/// A blocking `Channel.call` whose caller has to wait. The kernel keeps the
/// channel end and the caller's response output referenced for as long as
/// one of these is outstanding, so it resolves the same objects even after
/// the caller's handle is closed.
public struct BlockingCallWait {
  public let channel: UInt64
  public let parameters: ChannelCallParameters
  public let transaction: UInt64
  public let deadline: UInt64
  /// True while the caller is suspended inside a scheduling-context
  /// donation; false while it is an ordinary blocked thread.
  public internal(set) var donated: Bool
}

/// Why a waiting caller runs again.
public enum BlockingCallWake: Equatable {
  /// The donation ended, or the caller's end of the channel changed.
  case resumed
  /// The caller's deadline passed.
  case timeout
  /// The caller's wait was cancelled from outside (its thread is being
  /// stopped).
  case cancelled
}

/// Kernel boundary for the blocking `Channel.call`. The implementation owns
/// the caller's identity, the tables and the locks; `startCall` and
/// `collectCall` are `BlockingChannelCall.start` and `.collect` run inside
/// its service lock section over the objects the names resolve to. The
/// provider owns the wire shape, the order of checks, the wait and what the
/// caller is told.
public protocol BlockingChannelCallCaller {
  var userRange: Range<UInt64> { get }
  /// Zero when `name` is a channel end the caller holds with Read and Write,
  /// the LibTessera error code otherwise. It runs before any user address is
  /// looked at (section 9.3.2).
  mutating func authorizeChannel(_ name: UInt64) -> UInt32
  /// Capture the request, pin the response output and start the call. On
  /// `.blocked` the implementation has also delivered the service wake the
  /// result names.
  mutating func startCall(
    channel: UInt64, parameters: ChannelCallParameters, deadline: UInt64
  ) -> BlockingCallStart
  /// Stop running the caller until it has a reason to look again. For a
  /// donated wait this returns only once the donation is gone: replied,
  /// expired, revoked by the channel's close or by the server thread's exit.
  /// Otherwise it returns when the caller's end of the channel changes, its
  /// deadline passes or its wait is cancelled.
  mutating func parkCaller(_ wait: BlockingCallWait) -> BlockingCallWake
  /// Look for the reply at the present time.
  mutating func collectCall(_ wait: BlockingCallWait) -> BlockingCallCollect
  /// The call is over: release what `startCall` pinned and end the caller's
  /// recorded wait (`QueuedServiceWaits.end`) if it had one. Called exactly
  /// once for every call that waited.
  mutating func endCall(_ wait: BlockingCallWait)
}

/// One step of a blocking `Channel.call` whose thread switch happens
/// outside the system call frame: either the call is over and `completed`
/// carries its user result, or the caller is parked and `waiting` carries
/// the move-only proof the later `resume` and `endCall` consume exactly once.
public enum BlockingCallStep {
  case completed(CallResult)
  case waiting(BlockingCallWait)
}

private func blockingError(_ code: UInt32, detail: UInt64 = 0) -> CallResult {
  CallResult(status: syscallStatus(code, 1), detail: detail)
}

/// The blocking `Channel.call` in the two steps a trap layer needs when its
/// thread switch happens outside the system call frame: `begin` sends the
/// request, and `resume` runs each time the caller is running again, until
/// one of them completes.
public struct SplitBlockingChannelCalls<C: BlockingChannelCallCaller> {
  public var context: C
  public init(context: C) { self.context = context }

  public mutating func begin(words: UnsafeBufferPointer<UInt64>) -> BlockingCallStep {
    // Words 10 and 11 are the completion port and key of the asynchronous
    // form. The blocking form has neither.
    guard words.count == 12, unsafe words[10] == 0, unsafe words[11] == 0 else {
      return .completed(blockingError(1))
    }
    let channel = unsafe words[0]
    let deadline = unsafe words[9]
    let denied = context.authorizeChannel(channel)
    guard denied == 0 else { return .completed(blockingError(denied)) }

    let range = context.userRange
    guard
      let parameters = unsafe ChannelCallParameters(
        requestAddress: words[1], requestByteCount: words[2],
        requestHandlesAddress: words[3], requestHandleCount: words[4],
        responseAddress: words[5], responseByteCapacity: words[6],
        responseHandlesAddress: words[7], responseHandleCapacity: words[8]),
      parameters.operandsAreIndexable,
      unsafe userBufferInRange(words[1], words[2], range.lowerBound, range.upperBound),
      unsafe userBufferInRange(words[3], words[4] &* 8, range.lowerBound, range.upperBound),
      unsafe userBufferInRange(words[5], words[6], range.lowerBound, range.upperBound),
      unsafe userBufferInRange(words[7], words[8] &* 8, range.lowerBound, range.upperBound)
    else { return .completed(blockingError(1)) }

    switch context.startCall(channel: channel, parameters: parameters, deadline: deadline) {
    case .failed(let code):
      return .completed(blockingError(code))
    case .switched(let transaction):
      return .waiting(
        BlockingCallWait(
          channel: channel, parameters: parameters, transaction: transaction,
          deadline: deadline, donated: true))
    case .blocked(let transaction, _):
      return .waiting(
        BlockingCallWait(
          channel: channel, parameters: parameters, transaction: transaction,
          deadline: deadline, donated: false))
    }
  }

  /// The caller of `wait` is running again for the reason given. The reply
  /// is looked for first whatever the reason, so a reply that arrived
  /// together with the deadline or a cancellation is the call's result.
  public mutating func resume(_ wait: BlockingCallWait, wake: BlockingCallWake) -> BlockingCallStep {
    let result: CallResult
    switch context.collectCall(wait) {
    case .reply(let bytes, let handles):
      result = CallResult(first: UInt64(bytes), second: UInt64(handles))
    case .failed(let code, let detail):
      result = blockingError(code, detail: detail)
    case .pending:
      switch wake {
      case .timeout: result = blockingError(25)
      case .cancelled: result = blockingError(26)
      case .resumed:
        // Whatever it was before, the caller now waits as a blocked thread.
        var next = wait
        next.donated = false
        return .waiting(next)
      }
    }
    context.endCall(wait)
    return .completed(result)
  }
}

/// `Channel.call`, blocking form: public call, twelve words (channel, request
/// pointer, request length, request handles pointer, request handle count,
/// response pointer, response capacity, response handles pointer, response
/// handle capacity, deadline, zero, zero). Returns the reply's byte count
/// and handle count, the reply and its handle names being in the response
/// output. `BufferTooSmall` carries the reply's byte count in its detail.
public struct BlockingChannelCalls<C: BlockingChannelCallCaller>: CallProvider {
  public var split: SplitBlockingChannelCalls<C>
  public init(context: C) { split = SplitBlockingChannelCalls(context: context) }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.channelCall ? 12 : nil
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.channelCall else { return blockingError(10) }
    var step = unsafe split.begin(words: words)
    while true {
      switch step {
      case .completed(let result): return result
      case .waiting(let wait):
        let wake = split.context.parkCaller(wait)
        step = split.resume(wait, wake: wake)
      }
    }
  }
}

/// `Channel.call` as the kernel registers it: one call number, both forms.
/// A handle name is never zero, so a zero port word cannot name a completion
/// port; it selects the blocking form, and anything else the asynchronous
/// one.
public struct ChannelCalls<Async: ChannelCallCaller, Blocking: BlockingChannelCallCaller>:
  CallProvider
{
  public var asynchronous: AsyncChannelCalls<Async>
  public var blocking: BlockingChannelCalls<Blocking>
  public init(asynchronous: Async, blocking: Blocking) {
    self.asynchronous = AsyncChannelCalls(context: asynchronous)
    self.blocking = BlockingChannelCalls(context: blocking)
  }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.channelCall ? 12 : nil
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard words.count == 12, unsafe words[10] != 0 else {
      return unsafe blocking.invoke(number: number, words: words)
    }
    return unsafe asynchronous.invoke(number: number, words: words)
  }
}
