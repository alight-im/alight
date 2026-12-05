import TarwinABI
import TarwinSyscall

public enum StreamOutcome {
  case submitted
  case invalidArgument
  case invalidHandle
  case wrongType
  case accessDenied
  case notEntitled
  case notFound
  case unsupported
  case badState
  case outOfRange
  case deviceLost
  case deviceBusy
  case formatUnsupported
  case userDenied
  case internalError
  /// The other end of the stream is gone, as its device end sees it.
  case peerClosed
  /// The port has no room for the completion, or no stream is free.
  case outOfMemory
  /// The caller's handle table is full (`Stream.buffer`).
  case tooManyHandles
}

/// Kernel boundary for the device-stream surface (§16). The Devices service
/// owns the hardware on every backend; the boundary routes operations to it,
/// copying descriptors, packets and control buffers through fault-recoverable
/// accessors, and completes asynchronous operations on the port with kind
/// Stream. Stream.buffer is synchronous and returns the ring slot's Memory
/// handle. The provider validates the wire shape and nothing else.
public protocol StreamContext {
  /// §9.3.2 ordering: prove the stream handle's type and required right,
  /// plus the completion port, before any user memory is inspected. A zero
  /// handle with a zero port preflights nothing and always passes; a zero
  /// port means the call is synchronous. Returns nil when usable.
  mutating func preflight(stream: UInt64, need: UInt64, port: UInt64) -> StreamOutcome?
  /// Asynchronous operations routed to the service: deviceList, streamOpen,
  /// enqueue, start, stop, flush, reconfigure, control. `number` is the exact
  /// call number.
  mutating func forward(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> StreamOutcome
  /// Synchronous Stream.buffer. On success the second element is the ring
  /// slot's Memory handle.
  mutating func buffer(stream: UInt64, index: UInt64) -> (StreamOutcome?, UInt64)
  /// Validate one user span.
  mutating func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool
  /// Copy through the fault-recoverable unprivileged user accessor. The
  /// provider uses it only for the Appendix A.3 argument tail, whose span
  /// the dispatcher has already proved; a call's payload copies remain the
  /// boundary's own.
  mutating func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool
}

public extension StreamContext {
  /// Fail-closed default for a boundary composed before the tail copy was
  /// wired: the dispatcher refuses the argument tail as InvalidArgument
  /// rather than invoking the call with its registers alone. A composition
  /// whose calls carry tails implements this with its fault-recoverable
  /// unprivileged copy.
  mutating func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool { false }
}

public struct StreamCalls<C: StreamContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.deviceList: return 5
    case TarwinCall.streamOpen, TarwinCall.streamStart, TarwinCall.streamStop,
      TarwinCall.streamFlush: return 3
    case TarwinCall.streamBuffer: return 2
    case TarwinCall.streamEnqueue: return 5
    case TarwinCall.streamReconfigure: return 4
    case TarwinCall.streamControl: return 8
    default: return nil
    }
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

  private static func map(_ outcome: StreamOutcome) -> CallResult {
    switch outcome {
    case .submitted: return CallResult()
    case .invalidArgument: return error(1)
    case .invalidHandle: return error(2)
    case .wrongType: return error(3)
    case .accessDenied: return error(4)
    case .notEntitled: return error(5)
    case .notFound: return error(20)
    case .unsupported: return error(10)
    case .badState: return error(23)
    case .outOfRange: return error(6)
    case .deviceLost: return error(70)
    case .deviceBusy: return error(71)
    case .formatUnsupported: return error(72)
    case .userDenied: return error(53)
    case .internalError: return error(90)
    case .peerClosed: return error(27)
    case .outOfMemory: return error(30)
    case .tooManyHandles: return error(33)
    }
  }

  private mutating func preflightResult(
    _ stream: UInt64, _ need: UInt64, _ port: UInt64
  ) -> CallResult? {
    guard let failure = context.preflight(stream: stream, need: need, port: port)
    else { return nil }
    return Self.map(failure)
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it. Buffers are kernel scratch,
  // sliced only inside the size they were made with; a user address is never
  // turned into a pointer and goes to the context's fault-recoverable copy.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number), words.count == Int(count) else {
      return Self.error(argumentCount(for: number) == nil ? 10 : 1)
    }
    switch number {
    case TarwinCall.deviceList:
      // No stream handle; only the port is proved. DeviceClass 0-4.
      if let failure = unsafe preflightResult(0, 0, words[3]) { return failure }
      guard unsafe words[0] <= 4, unsafe words[2] <= UInt64(UInt32.max),
        unsafe words[2] == 0 || context.spanInRange(words[1], words[2])
      else { return Self.error(1) }
      return unsafe Self.map(context.forward(number: number, words: words))
    case TarwinCall.streamOpen:
      // No stream handle exists yet; only the port is proved. The 96-byte
      // descriptor is copied by the boundary.
      if let failure = unsafe preflightResult(0, 0, words[1]) { return failure }
      guard unsafe context.spanInRange(words[0], 96) else { return Self.error(1) }
      return unsafe Self.map(context.forward(number: number, words: words))
    case TarwinCall.streamBuffer:
      // Synchronous; Inspect reads the stream's ring composition. The index
      // range check needs the negotiated buffer count, so it is the
      // boundary's.
      if let failure = unsafe preflightResult(words[0], 256, 0) { return failure }
      let (outcome, handle) = unsafe context.buffer(stream: words[0], index: words[1])
      if let outcome { return Self.map(outcome) }
      return CallResult(first: handle)
    case TarwinCall.streamEnqueue:
      // Whether the slot needs Read or Write depends on stream direction, so
      // rights are the boundary's; the type is still proved here. The 32-byte
      // packet travels by pointer.
      if let failure = unsafe preflightResult(words[0], 0, words[3]) { return failure }
      guard unsafe context.spanInRange(words[2], 32) else { return Self.error(1) }
      return unsafe Self.map(context.forward(number: number, words: words))
    case TarwinCall.streamStart, TarwinCall.streamStop, TarwinCall.streamFlush:
      // State mutation: Write.
      if let failure = unsafe preflightResult(words[0], 8, words[1]) { return failure }
      return unsafe Self.map(context.forward(number: number, words: words))
    case TarwinCall.streamReconfigure:
      // Reallocation and format negotiation: Manage. 96-byte descriptor.
      if let failure = unsafe preflightResult(words[0], 512, words[2]) { return failure }
      guard unsafe context.spanInRange(words[1], 96) else { return Self.error(1) }
      return unsafe Self.map(context.forward(number: number, words: words))
    default:
      // Stream.control: Write; in/out buffers are optional spans validated
      // here, copied by the boundary.
      if let failure = unsafe preflightResult(words[0], 8, words[6]) { return failure }
      guard unsafe words[3] <= UInt64(UInt32.max), unsafe words[5] <= UInt64(UInt32.max),
        unsafe words[3] == 0 || context.spanInRange(words[2], words[3]),
        unsafe words[5] == 0 || context.spanInRange(words[4], words[5])
      else { return Self.error(1) }
      return unsafe Self.map(context.forward(number: number, words: words))
    }
  }
}
