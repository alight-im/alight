import TarwinABI
import TarwinSyscall

public enum ChannelCallOutcome {
  case submitted
  case invalidArgument
  case invalidHandle
  case wrongType
  case accessDenied
  case busy
  case outOfMemory
}

/// Kernel boundary for Channel.call. The implementation resolves the channel
/// and completion port, validates the transferred handles against the
/// caller's table, enforces the queue's occupancy caps, writes the
/// transaction into the channel and owns the reply matching: the completion
/// fires when a reply with the request's transaction id arrives, the
/// deadline passes, or the peer closes. The provider validates the wire
/// shape, message dimensions, handle-array alignment and user ranges only.
public protocol ChannelCallContext {
  var userRange: Range<UInt64> { get }
  /// §9.3.2 ordering: resolve the channel (Write) and the completion port
  /// before any user memory is inspected. Returns nil when both are usable.
  mutating func preflight(channel: UInt64, port: UInt64) -> ChannelCallOutcome?
  mutating func call(
    channel: UInt64, request: UInt64, requestCount: UInt64,
    requestHandles: UInt64, requestHandleCount: UInt32,
    response: UInt64, responseCount: UInt64,
    responseHandles: UInt64, responseHandleCapacity: UInt32,
    deadline: UInt64, port: UInt64, key: UInt64
  ) -> ChannelCallOutcome
  /// Copy through the fault-recoverable unprivileged user accessor. The
  /// provider uses it only for the Appendix A.3 argument tail, whose span
  /// the dispatcher has already proved; a call's payload copies remain the
  /// boundary's own.
  mutating func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool
}

public extension ChannelCallContext {
  /// Fail-closed default for a boundary composed before the tail copy was
  /// wired: the dispatcher refuses the argument tail as InvalidArgument
  /// rather than invoking the call with its registers alone. A composition
  /// whose calls carry tails implements this with its fault-recoverable
  /// unprivileged copy.
  mutating func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool { false }
}

/// Channel.call is asynchronous: the completion carries the response byte
/// and handle counts. The wire shape is (channel, request pointer, request
/// length, request handles pointer, request handle count, response pointer,
/// response length, response handles pointer, response handle capacity,
/// deadline, port, key). A request shorter than the 24-byte wire header can
/// never carry a transaction id, so it is malformed at the door.
public struct ChannelCallCalls<C: ChannelCallContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.channelCall ? 12 : nil
  }
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    unsafe copyTailWordsThroughBytes(from: address, into: destination) { from, bytes in
      unsafe context.readBytes(from: from, into: bytes)
    }
  }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.channelCall else { return Self.error(10) }
    guard words.count == 12 else { return Self.error(1) }
    if let failure = unsafe context.preflight(channel: words[0], port: words[10]) {
      switch failure {
      case .invalidHandle: return Self.error(2)
      case .wrongType: return Self.error(3)
      case .accessDenied: return Self.error(4)
      default: return Self.error(1)
      }
    }
    let requestCount = unsafe words[2]
    let requestHandleCount = unsafe words[4]
    let responseCount = unsafe words[6]
    let responseHandleCapacity = unsafe words[8]
    let requestHandlesAddress = unsafe words[3]
    let responseHandlesAddress = unsafe words[7]
    // These are the same operand limits the ring parameter block and the
    // IPC providers enforce: a request is one channel message, nonempty
    // handle arrays are indexed as u64 words, and an output capacity must be
    // kernel-indexable. Empty arrays perform no access, so their addresses
    // are never examined.
    guard (24...65_536).contains(requestCount), requestHandleCount <= 64,
      responseCount <= UInt64(Int.max), responseHandleCapacity <= UInt64(UInt32.max),
      requestHandleCount == 0 || requestHandlesAddress & 7 == 0,
      responseHandleCapacity == 0 || responseHandlesAddress & 7 == 0,
      unsafe userBufferInRange(words[1], requestCount, context.userRange.lowerBound, context.userRange.upperBound),
      userBufferInRange(requestHandlesAddress, requestHandleCount &* 8, context.userRange.lowerBound, context.userRange.upperBound),
      unsafe userBufferInRange(words[5], responseCount, context.userRange.lowerBound, context.userRange.upperBound),
      userBufferInRange(responseHandlesAddress, responseHandleCapacity &* 8, context.userRange.lowerBound, context.userRange.upperBound)
    else { return Self.error(1) }
    switch unsafe context.call(
      channel: words[0], request: words[1], requestCount: requestCount,
      requestHandles: words[3], requestHandleCount: UInt32(requestHandleCount),
      response: words[5], responseCount: responseCount,
      responseHandles: words[7], responseHandleCapacity: UInt32(responseHandleCapacity),
      deadline: words[9], port: words[10], key: words[11]
    ) {
    case .submitted: return CallResult()
    case .invalidArgument: return Self.error(1)
    case .invalidHandle: return Self.error(2)
    case .wrongType: return Self.error(3)
    case .accessDenied: return Self.error(4)
    case .busy: return Self.error(22)
    case .outOfMemory: return Self.error(30)
    }
  }
}
