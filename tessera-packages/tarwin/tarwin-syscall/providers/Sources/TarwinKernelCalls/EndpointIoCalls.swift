import TarwinABI
import TarwinSyscall

public enum EndpointIoOutcome {
  case submitted
  case created
  case invalidArgument
  case invalidHandle
  case wrongType
  case accessDenied
  case notEntitled
  case unsupported
  case quotaExceeded
  case badState
  case busy
  case internalError
}

/// Kernel boundary for the Endpoint surface (§15). The implementation
/// resolves endpoint and port handles with the required rights, copies
/// addresses, scatter lists and datagram arrays through fault-recoverable
/// accessors, and performs the socket operation, completing asynchronous
/// operations on the port with kind Net. The provider validates the wire
/// shape and nothing else.
public protocol EndpointIoContext {
  /// §9.3.2 ordering: prove the endpoint handle's type and required right,
  /// plus the completion port, before any user memory is inspected. `need` is
  /// the exact rights mask; a zero port means the call is synchronous.
  /// Returns nil when usable.
  mutating func preflight(endpoint: UInt64, need: UInt64, port: UInt64) -> EndpointIoOutcome?
  /// Synchronous creation. On outcome created the second element is the new
  /// endpoint handle, published into the caller's table.
  mutating func create(family: UInt32, proto: UInt32, options: UInt64) -> (EndpointIoOutcome, UInt64)
  /// Synchronous state operations: bind, listen, shutdown, setOption,
  /// getOption. `number` is the exact call number so the boundary never
  /// re-decodes words it did not validate.
  mutating func state(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> EndpointIoOutcome
  /// Asynchronous operations: accept, connect, send, receive, sendTo,
  /// receiveFrom, sendMany, receiveMany. All complete on the port.
  mutating func async(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> EndpointIoOutcome
  /// Validate one user span; used for address structs, scatter arrays and
  /// datagram arrays.
  mutating func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool
  /// Copy through the fault-recoverable unprivileged user accessor. The
  /// provider uses it only for the Appendix A.3 argument tail, whose span
  /// the dispatcher has already proved; a call's payload copies remain the
  /// boundary's own.
  mutating func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool
}

public extension EndpointIoContext {
  /// Fail-closed default for a boundary composed before the tail copy was
  /// wired: the dispatcher refuses the argument tail as InvalidArgument
  /// rather than invoking the call with its registers alone. A composition
  /// whose calls carry tails implements this with its fault-recoverable
  /// unprivileged copy.
  mutating func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool { false }
}

public struct EndpointIoCalls<C: EndpointIoContext>: CallProvider {
  /// Scatter entries are (pointer, length) pairs; datagram entries are 56
  /// bytes. The cap bounds the arrays the boundary copies before validating
  /// each entry.
  public static var maximumScatterEntries: UInt64 { 1024 }

  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.endpointCreate: return 3
    case TarwinCall.endpointBind, TarwinCall.endpointListen, TarwinCall.endpointShutdown: return 2
    case TarwinCall.endpointAccept, TarwinCall.endpointConnect: return 4
    case TarwinCall.endpointSend, TarwinCall.endpointReceive,
      TarwinCall.endpointSendMany, TarwinCall.endpointReceiveMany: return 6
    case TarwinCall.endpointSendTo, TarwinCall.endpointReceiveFrom: return 7
    case TarwinCall.endpointSetOption, TarwinCall.endpointGetOption: return 4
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

  private static func map(_ outcome: EndpointIoOutcome) -> CallResult {
    switch outcome {
    case .submitted, .created: return CallResult()
    case .invalidArgument: return error(1)
    case .invalidHandle: return error(2)
    case .wrongType: return error(3)
    case .accessDenied: return error(4)
    case .notEntitled: return error(5)
    case .unsupported: return error(10)
    case .quotaExceeded: return error(32)
    case .badState: return error(20)
    case .busy: return error(22)
    case .internalError: return error(90)
    }
  }

  private mutating func preflightResult(
    _ endpoint: UInt64, _ need: UInt64, _ port: UInt64
  ) -> CallResult? {
    guard let failure = context.preflight(endpoint: endpoint, need: need, port: port)
    else { return nil }
    return Self.map(failure)
  }

  // Invariant: The dispatcher's `words` buffer is handed on unchanged; nothing
  // is read through it here.
  private mutating func scatterChecked(
    _ endpoint: UInt64, _ need: UInt64, _ buffers: UInt64, _ count: UInt64, _ flags: UInt64,
    _ port: UInt64, number: UInt64, words: UnsafeBufferPointer<UInt64>
  ) -> CallResult {
    if let failure = preflightResult(endpoint, need, port) { return failure }
    guard count <= Self.maximumScatterEntries,
      context.spanInRange(buffers, count &* 16),
      flags & ~3 == 0
    else { return Self.error(1) }
    return unsafe Self.map(context.async(number: number, words: words))
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number), words.count == Int(count) else {
      return Self.error(argumentCount(for: number) == nil ? 10 : 1)
    }
    switch number {
    case TarwinCall.endpointCreate:
      // family 0-1, protocol 0-3, options bits 0-1; DualStack is only
      // meaningful on an Ipv6 endpoint.
      guard unsafe words[0] <= 1, unsafe words[1] <= 3, unsafe words[2] & ~3 == 0,
        unsafe words[2] & 2 == 0 || words[0] == 1
      else { return Self.error(1) }
      let (outcome, handle) = unsafe context.create(
        family: UInt32(words[0]), proto: UInt32(words[1]), options: words[2])
      if outcome == .created { return CallResult(first: handle) }
      return Self.map(outcome)
    case TarwinCall.endpointBind:
      if let failure = unsafe preflightResult(words[0], 8, 0) { return failure }
      guard unsafe context.spanInRange(words[1], 32) else { return Self.error(1) }
      return unsafe Self.map(context.state(number: number, words: words))
    case TarwinCall.endpointListen:
      if let failure = unsafe preflightResult(words[0], 8, 0) { return failure }
      guard unsafe words[1] <= UInt64(UInt32.max) else { return Self.error(1) }
      return unsafe Self.map(context.state(number: number, words: words))
    case TarwinCall.endpointShutdown:
      if let failure = unsafe preflightResult(words[0], 8, 0) { return failure }
      guard unsafe words[1] <= 2 else { return Self.error(1) }
      return unsafe Self.map(context.state(number: number, words: words))
    case TarwinCall.endpointAccept:
      if let failure = unsafe preflightResult(words[0], 4, words[2]) { return failure }
      guard unsafe context.spanInRange(words[1], 32) else { return Self.error(1) }
      return unsafe Self.map(context.async(number: number, words: words))
    case TarwinCall.endpointConnect:
      if let failure = unsafe preflightResult(words[0], 8, words[2]) { return failure }
      guard unsafe context.spanInRange(words[1], 32) else { return Self.error(1) }
      return unsafe Self.map(context.async(number: number, words: words))
    case TarwinCall.endpointSend, TarwinCall.endpointSendMany:
      let send = number == TarwinCall.endpointSend
      let spanEntry: UInt64 = send ? 16 : 56
      if let failure = unsafe preflightResult(words[0], 8, words[4]) { return failure }
      guard unsafe words[2] <= Self.maximumScatterEntries,
        unsafe context.spanInRange(words[1], words[2] &* spanEntry),
        unsafe words[3] & ~3 == 0
      else { return Self.error(1) }
      return unsafe Self.map(context.async(number: number, words: words))
    case TarwinCall.endpointReceive, TarwinCall.endpointReceiveMany:
      let receive = number == TarwinCall.endpointReceive
      let spanEntry: UInt64 = receive ? 16 : 56
      if let failure = unsafe preflightResult(words[0], 4, words[4]) { return failure }
      guard unsafe words[2] <= Self.maximumScatterEntries,
        unsafe context.spanInRange(words[1], words[2] &* spanEntry),
        unsafe words[3] & ~3 == 0
      else { return Self.error(1) }
      return unsafe Self.map(context.async(number: number, words: words))
    case TarwinCall.endpointSendTo:
      if let failure = unsafe preflightResult(words[0], 8, words[5]) { return failure }
      guard unsafe words[2] <= Self.maximumScatterEntries,
        unsafe context.spanInRange(words[1], words[2] &* 16),
        unsafe context.spanInRange(words[3], 32),
        unsafe words[4] & ~3 == 0
      else { return Self.error(1) }
      return unsafe Self.map(context.async(number: number, words: words))
    case TarwinCall.endpointReceiveFrom:
      if let failure = unsafe preflightResult(words[0], 4, words[5]) { return failure }
      guard unsafe words[2] <= Self.maximumScatterEntries,
        unsafe context.spanInRange(words[1], words[2] &* 16),
        unsafe context.spanInRange(words[3], 32),
        unsafe words[4] & ~3 == 0
      else { return Self.error(1) }
      return unsafe Self.map(context.async(number: number, words: words))
    case TarwinCall.endpointSetOption:
      if let failure = unsafe preflightResult(words[0], 512, 0) { return failure }
      guard unsafe words[1] <= 21, unsafe words[3] <= UInt64(UInt32.max),
        unsafe words[3] == 0 || context.spanInRange(words[2], words[3])
      else { return Self.error(1) }
      return unsafe Self.map(context.state(number: number, words: words))
    default:
      // endpointGetOption: synchronous; Inspect reads endpoint state.
      if let failure = unsafe preflightResult(words[0], 256, 0) { return failure }
      guard unsafe words[1] <= 21, unsafe words[3] <= UInt64(UInt32.max),
        unsafe words[3] == 0 || context.spanInRange(words[2], words[3])
      else { return Self.error(1) }
      return unsafe Self.map(context.state(number: number, words: words))
    }
  }
}
