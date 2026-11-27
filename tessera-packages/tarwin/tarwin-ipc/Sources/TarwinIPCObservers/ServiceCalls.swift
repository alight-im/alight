import TarwinABI
import TarwinSyscall

/// Errors a service syscall context may report through the private
/// Service.receive and Service.reply providers. The numeric mapping is the
/// public LibTessera error space; keeping it explicit here prevents each
/// kernel composition from inventing a different wire result.
public enum ServiceCallError: Equatable {
  case invalidArgument
  case invalidHandle
  case wrongType
  case accessDenied
  case notEntitled
  case outOfRange
  case bufferTooSmall(requiredBytes: UInt64)
  case unsupported
  case notFound
  case alreadyExists
  case busy
  case badState
  case shouldWait
  case timeout
  case cancelled
  case peerClosed
  case outOfMemory
  case noSpace
  case quotaExceeded
  case tooManyHandles
  case internalError
}

/// The LibTessera error number of `error` and the detail word it carries.
func serviceErrorCode(_ error: ServiceCallError) -> (code: UInt32, detail: UInt64) {
  let code: UInt32
  var detail: UInt64 = 0
  switch error {
  case .invalidArgument: code = 1
  case .invalidHandle: code = 2
  case .wrongType: code = 3
  case .accessDenied: code = 4
  case .notEntitled: code = 5
  case .outOfRange: code = 6
  case .bufferTooSmall(let requiredBytes):
    code = 7
    detail = requiredBytes
  case .unsupported: code = 10
  case .notFound: code = 20
  case .alreadyExists: code = 21
  case .busy: code = 22
  case .badState: code = 23
  case .shouldWait: code = 24
  case .timeout: code = 25
  case .cancelled: code = 26
  case .peerClosed: code = 27
  case .outOfMemory: code = 30
  case .noSpace: code = 31
  case .quotaExceeded: code = 32
  case .tooManyHandles: code = 33
  case .internalError: code = 90
  }
  return (code, detail)
}

func serviceCallFailure(_ error: ServiceCallError) -> CallResult {
  let (code, detail) = serviceErrorCode(error)
  return CallResult(status: syscallStatus(code, 1), detail: detail)
}

@inline(__always) private func servicePackedSize(_ bytes: UInt64, _ handles: UInt64) -> UInt64 {
  bytes << 32 | handles
}

/// Result of the kernel's service-receive fast path or queued fallback. The
/// byte and handle counts are packed into one output because CallResult's
/// first value is the transaction the server must pass to Service.reply.
public enum ServiceReceiveOutcome {
  case received(transaction: UInt64, bytes: UInt64, handles: UInt64)
  case failed(ServiceCallError)
}

/// A reply either entered exactly one live call path or failed validation.
/// Whether a live direct donation switched back is scheduler state, not a
/// distinct user-visible outcome; a late reply consumed by cancellation is a
/// successful no-op for the server.
public enum ServiceReplyOutcome {
  case replied
  case failed(ServiceCallError)
}

/// How a Service.reply that also waits for the next request ended (IP-082).
public enum ServiceReplyReceiveOutcome {
  /// The reply was accepted and the next request is in the caller's buffers.
  case received(transaction: UInt64, bytes: UInt64, handles: UInt64)
  /// The reply was accepted as `Service.reply` accepts it; the wait for the
  /// next request ended with this error and took no request.
  case replied(ServiceCallError)
  /// Nothing was replied and nothing was waited for.
  case failed(ServiceCallError)
}

/// Kernel boundary for Service.receive. The implementation resolves the
/// channel end and its private Service binding, authorizes Read, pins the
/// output buffers and server handle table, parks in the service-waiter
/// registry when no older queued message exists, and returns the transaction
/// that arrived. User addresses remain integers here; only the composition
/// may turn them into memory through its fault-recoverable copy/pin layer.
public protocol ServiceReceiveContext {
  var userRange: Range<UInt64> { get }
  /// §9.3.2 ordering: resolve and authorize the channel before looking at
  /// any user buffer operand. Returns nil when the end can receive.
  mutating func preflightReceive(channel: UInt64) -> ServiceCallError?
  mutating func receive(
    channel: UInt64, request: UInt64, requestCapacity: UInt64,
    requestHandles: UInt64, requestHandleCapacity: UInt32, deadline: UInt64
  ) -> ServiceReceiveOutcome
}

/// Kernel boundary for Service.reply. The implementation authenticates the
/// replying server thread and transaction, moves reply handles exactly once,
/// uses the register/per-thread-area path for a live direct donation, uses
/// the bounded channel path otherwise, and discards the reply when deadline,
/// cancellation or peer death won first.
public protocol ServiceReplyContext {
  var userRange: Range<UInt64> { get }
  /// §9.3.2 ordering: resolve and authorize the channel before looking at
  /// any user buffer operand. Returns nil when the end can reply.
  mutating func preflightReply(channel: UInt64) -> ServiceCallError?
  mutating func reply(
    channel: UInt64, transaction: UInt64, response: UInt64, responseCount: UInt64,
    responseHandles: UInt64, responseHandleCount: UInt32
  ) -> ServiceReplyOutcome

  /// Service.reply in its waiting form (IP-082): answer `transaction`, then
  /// wait without a deadline for the next request on the same end, as
  /// `Service.receive` does, in the one system call. The rights and buffers
  /// of both halves are checked before anything is replied. A context that
  /// also receives has this from `reply` and `receive`; one that owns the
  /// scheduler state implements it so that the thread is waiting again by
  /// the time the caller it answered runs.
  mutating func replyAndReceive(
    channel: UInt64, transaction: UInt64, response: UInt64, responseCount: UInt64,
    responseHandles: UInt64, responseHandleCount: UInt32,
    request: UInt64, requestCapacity: UInt64,
    requestHandles: UInt64, requestHandleCapacity: UInt32
  ) -> ServiceReplyReceiveOutcome
}

extension ServiceReplyContext {
  /// A context that cannot receive has no waiting form.
  public mutating func replyAndReceive(
    channel: UInt64, transaction: UInt64, response: UInt64, responseCount: UInt64,
    responseHandles: UInt64, responseHandleCount: UInt32,
    request: UInt64, requestCapacity: UInt64,
    requestHandles: UInt64, requestHandleCapacity: UInt32
  ) -> ServiceReplyReceiveOutcome { .failed(.unsupported) }
}

extension ServiceReplyContext where Self: ServiceReceiveContext {
  /// The two calls one after the other. The end is authorized for the
  /// receive before the reply is made, so a name that cannot receive
  /// replies nothing.
  public mutating func replyAndReceive(
    channel: UInt64, transaction: UInt64, response: UInt64, responseCount: UInt64,
    responseHandles: UInt64, responseHandleCount: UInt32,
    request: UInt64, requestCapacity: UInt64,
    requestHandles: UInt64, requestHandleCapacity: UInt32
  ) -> ServiceReplyReceiveOutcome {
    if let failure = preflightReceive(channel: channel) { return .failed(failure) }
    switch reply(
      channel: channel, transaction: transaction, response: response,
      responseCount: responseCount, responseHandles: responseHandles,
      responseHandleCount: responseHandleCount)
    {
    case .failed(let error): return .failed(error)
    case .replied: break
    }
    switch receive(
      channel: channel, request: request, requestCapacity: requestCapacity,
      requestHandles: requestHandles, requestHandleCapacity: requestHandleCapacity,
      deadline: .max)
    {
    case .received(let transaction, let bytes, let handles):
      return .received(transaction: transaction, bytes: bytes, handles: handles)
    case .failed(let error): return .replied(error)
    }
  }
}

private func serviceInvalid() -> CallResult { serviceCallFailure(.invalidArgument) }

/// Blocking Service.receive provider: private call 65545. Its wire shape is
/// (channel, request pointer, request capacity, request-handle pointer,
/// request-handle capacity, deadline). A successful result is
/// first = transaction and second = (bytes << 32) | handles.
public struct ServiceReceiveCalls<C: ServiceReceiveContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.serviceReceive ? 6 : nil
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.serviceReceive else { return serviceCallFailure(.unsupported) }
    guard words.count == 6 else { return serviceInvalid() }
    if let failure = unsafe context.preflightReceive(channel: words[0]) {
      return serviceCallFailure(failure)
    }
    let byteCapacity = unsafe words[2]
    let handleCapacity = unsafe words[4]
    guard byteCapacity <= 65_536, handleCapacity <= 64,
      unsafe handleCapacity == 0 || words[3] & 7 == 0,
      unsafe userBufferInRange(
        words[1], byteCapacity, context.userRange.lowerBound, context.userRange.upperBound),
      unsafe userBufferInRange(
        words[3], handleCapacity &* 8, context.userRange.lowerBound, context.userRange.upperBound)
    else { return serviceInvalid() }
    switch unsafe context.receive(
      channel: words[0], request: words[1], requestCapacity: byteCapacity,
      requestHandles: words[3], requestHandleCapacity: UInt32(handleCapacity), deadline: words[5])
    {
    case .received(let transaction, let bytes, let handles):
      guard transaction != 0, bytes <= byteCapacity, handles <= handleCapacity else {
        return serviceCallFailure(.internalError)
      }
      return CallResult(first: transaction, second: servicePackedSize(bytes, handles))
    case .failed(let error):
      return serviceCallFailure(error)
    }
  }
}

/// The waiting form of Service.reply (IP-082): the bit of the last argument
/// word that asks for it and the fields it packs into the two count words.
public enum ServiceReplyWait {
  /// Set in the response-handle count word: wait for the next request.
  public static var flag: UInt64 { 1 << 63 }
  /// The response byte count word: the reply's bytes and the buffer's room.
  public static func byteWord(count: UInt64, capacity: UInt64) -> UInt64 {
    capacity << 32 | count
  }
  /// The response-handle count word: the reply's handles and the buffer's
  /// room, with `flag`.
  public static func handleWord(count: UInt64, capacity: UInt64) -> UInt64 {
    flag | capacity << 32 | count
  }
}

/// Service.reply provider: private call 65546. Its wire shape is (channel,
/// transaction, response pointer, response byte count, response-handle
/// pointer, response-handle count). The response is a service wire message,
/// so it always carries the 24-byte header even when its body is empty.
///
/// With `ServiceReplyWait.flag` set in the last word the call also waits
/// for the next request (IP-082). The two buffers are then the server's
/// message buffers: the reply is read from them and the next request is
/// written to them. The low halves of the count words are the reply's
/// counts and the high halves the buffers' capacities for the request. A
/// request comes back as `Service.receive` returns it: first = transaction,
/// second = (bytes << 32) | handles. When the reply was accepted and the
/// wait took no request the call succeeds with first = 0 and second = the
/// error number the wait ended with, the bytes a request needs above it
/// for BufferTooSmall. A failed call replied nothing.
public struct ServiceReplyCalls<C: ServiceReplyContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.serviceReply ? 6 : nil
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.serviceReply else { return serviceCallFailure(.unsupported) }
    guard words.count == 6 else { return serviceInvalid() }
    if let failure = unsafe context.preflightReply(channel: words[0]) {
      return serviceCallFailure(failure)
    }
    let wait = unsafe words[5] & ServiceReplyWait.flag != 0
    let byteCapacity = unsafe wait ? words[3] >> 32 : 0
    let handleCapacity = unsafe wait ? (words[5] & ~ServiceReplyWait.flag) >> 32 : 0
    let responseCount = unsafe wait ? words[3] & 0xFFFF_FFFF : words[3]
    let handleCount = unsafe wait ? words[5] & 0xFFFF_FFFF : words[5]
    guard unsafe words[1] != 0, (24...65_536).contains(responseCount), handleCount <= 64,
      byteCapacity <= 65_536, handleCapacity <= 64,
      unsafe (handleCount == 0 && handleCapacity == 0) || words[4] & 7 == 0,
      unsafe userBufferInRange(
        words[2], max(responseCount, byteCapacity), context.userRange.lowerBound,
        context.userRange.upperBound),
      unsafe userBufferInRange(
        words[4], max(handleCount, handleCapacity) &* 8, context.userRange.lowerBound,
        context.userRange.upperBound)
    else { return serviceInvalid() }
    guard wait else {
      switch unsafe context.reply(
        channel: words[0], transaction: words[1], response: words[2],
        responseCount: responseCount, responseHandles: words[4],
        responseHandleCount: UInt32(handleCount))
      {
      case .replied: return CallResult()
      case .failed(let error): return serviceCallFailure(error)
      }
    }
    switch unsafe context.replyAndReceive(
      channel: words[0], transaction: words[1], response: words[2],
      responseCount: responseCount, responseHandles: words[4],
      responseHandleCount: UInt32(handleCount), request: words[2],
      requestCapacity: byteCapacity, requestHandles: words[4],
      requestHandleCapacity: UInt32(handleCapacity))
    {
    case .received(let transaction, let bytes, let handles):
      guard transaction != 0, bytes <= byteCapacity, handles <= handleCapacity else {
        return serviceCallFailure(.internalError)
      }
      return CallResult(first: transaction, second: servicePackedSize(bytes, handles))
    case .replied(let error):
      let (code, detail) = serviceErrorCode(error)
      return CallResult(first: 0, second: detail << 32 | UInt64(code))
    case .failed(let error):
      return serviceCallFailure(error)
    }
  }
}
