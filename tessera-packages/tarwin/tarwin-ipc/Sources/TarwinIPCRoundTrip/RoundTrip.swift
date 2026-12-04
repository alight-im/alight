/// The IPC round trip of Tarwin sections 16.4 rule 4 and 34.2 as a workload:
/// one process calls, another serves, and the caller times the calls. It is
/// what a reference device runs as the `tarwin` system of the `ipc.pipe`,
/// `ipc.unix-socket` and `ipc.futex` budgets; `linux/ping-pong.c` beside the
/// package is the `linux` system of each and measures the same way.
///
/// The workload is written against three system calls and a clock and
/// nothing else, so the same loops run over LibTessera on a device and over
/// the kernel's service context in the tests.
public protocol RoundTripKernel: ~Copyable {
  /// Blocking `Channel.call` on the client's end. `request` is a whole wire
  /// message; the conformance gives it this call's transaction identifier in
  /// its first eight bytes. Returns the reply's byte count, nil on failure.
  mutating func call(
    request: UnsafeMutableRawBufferPointer, response: UnsafeMutableRawBufferPointer
  ) -> Int?
  /// `Service.receive` on the server's end; nil when the wait ended without
  /// a request (the peer closed).
  mutating func receive(request: UnsafeMutableRawBufferPointer)
    -> (transaction: UInt64, bytes: Int)?
  /// `Service.reply` in its waiting form: answer `transaction` with the
  /// first `responseBytes` of `message`, then take the next request into
  /// `message`, in one system call.
  mutating func replyAndReceive(
    transaction: UInt64, message: UnsafeMutableRawBufferPointer, responseBytes: Int
  ) -> RoundTripNext
  /// The Monotonic clock, in nanoseconds.
  mutating func now() -> UInt64
}

/// How a server's reply-and-wait ended.
public enum RoundTripNext {
  /// The reply was accepted and the next request is in the buffer.
  case request(transaction: UInt64, bytes: Int)
  /// The reply was accepted; the wait ended without a request.
  case replied
  /// Nothing was replied.
  case failed
}

/// The message both systems exchange: 64 bytes each way, the size section
/// 16.4 rule 4 names. On Tarwin the first 24 are the wire header.
public enum RoundTripMessage {
  public static let byteCount = 64
  static let headerBytes = 24
  static let flagsOffset = 16
  static let responseFlag: UInt8 = 1

  /// A request whose body is `seed` repeated; the transaction is the
  /// caller's to fill.
  public static func request(into bytes: UnsafeMutableRawBufferPointer, seed: UInt8) {
    for index in 0..<headerBytes { unsafe bytes[index] = 0 }
    for index in headerBytes..<byteCount { unsafe bytes[index] = seed }
  }

  /// Turn the request in `bytes` into its reply in place: the same
  /// transaction and ordinal, the RESPONSE flag, every body byte
  /// incremented, so a reply cannot be a request handed back.
  static func answer(_ bytes: UnsafeMutableRawBufferPointer) {
    unsafe bytes[flagsOffset] = responseFlag
    for index in headerBytes..<byteCount { unsafe bytes[index] = unsafe bytes[index] &+ 1 }
  }

  /// Whether `bytes` is the reply to a request with body `seed`.
  static func isAnswer(_ bytes: UnsafeMutableRawBufferPointer, count: Int, seed: UInt8) -> Bool {
    guard count == byteCount, unsafe bytes[flagsOffset] & responseFlag != 0 else { return false }
    for index in headerBytes..<byteCount where unsafe bytes[index] != seed &+ 1 { return false }
    return true
  }
}

/// The serving process: answers calls until its wait ends.
public enum RoundTripServer {
  /// `scratch` holds one message. Returns the calls answered.
  public static func serve<K: RoundTripKernel & ~Copyable>(
    _ kernel: inout K, scratch: UnsafeMutableRawBufferPointer
  ) -> UInt64 {
    precondition(scratch.count >= RoundTripMessage.byteCount)
    var served: UInt64 = 0
    guard var request = unsafe kernel.receive(request: scratch) else { return 0 }
    while request.bytes == RoundTripMessage.byteCount {
      unsafe RoundTripMessage.answer(scratch)
      // One system call a request: the reply and the wait for the next.
      switch unsafe kernel.replyAndReceive(
        transaction: request.transaction, message: scratch,
        responseBytes: RoundTripMessage.byteCount)
      {
      case .failed: return served
      case .request(let transaction, let bytes):
        served &+= 1
        request = (transaction, bytes)
      case .replied:
        served &+= 1
        guard let next = unsafe kernel.receive(request: scratch) else { return served }
        request = next
      }
    }
    return served
  }
}

/// One trial's measurement.
public struct RoundTripResult: Equatable, Sendable {
  /// Round trips timed.
  public var rounds: UInt64
  /// Nanoseconds the timed round trips took together.
  public var nanoseconds: UInt64
  /// Calls that failed or came back with the wrong reply, warm-up included.
  /// A trial with any is not a measurement.
  public var failures: UInt64

  public init(rounds: UInt64, nanoseconds: UInt64, failures: UInt64) {
    self.rounds = rounds
    self.nanoseconds = nanoseconds
    self.failures = failures
  }

  /// Picoseconds per round trip, rounded down: the trial's value. Nil when
  /// the trial is not a measurement.
  public var picosecondsEach: UInt64? {
    guard failures == 0, rounds > 0, nanoseconds > 0 else { return nil }
    let (high, low) = nanoseconds.multipliedFullWidth(by: 1000)
    guard high < rounds else { return nil }
    return rounds.dividingFullWidth((high, low)).quotient
  }

  /// The trial's value in microseconds, the unit of the section 34.2 budget,
  /// as decimal text with six fractional digits written to `text`. Returns
  /// the bytes written, 0 when there is no value or no room.
  public func microseconds(into text: UnsafeMutableRawBufferPointer) -> Int {
    guard let each = picosecondsEach else { return 0 }
    var whole = each / 1_000_000
    var digits = 1
    var scale: UInt64 = 10
    while whole >= scale, digits < 20 {
      digits += 1
      if scale > UInt64.max / 10 { break }
      scale *= 10
    }
    guard text.count >= digits + 7 else { return 0 }
    for index in stride(from: digits - 1, through: 0, by: -1) {
      unsafe text[index] = UInt8(ascii: "0") + UInt8(whole % 10)
      whole /= 10
    }
    unsafe text[digits] = UInt8(ascii: ".")
    var fraction = each % 1_000_000
    for index in stride(from: digits + 6, to: digits, by: -1) {
      unsafe text[index] = UInt8(ascii: "0") + UInt8(fraction % 10)
      fraction /= 10
    }
    return digits + 7
  }
}

/// The calling process.
public enum RoundTripClient {
  /// Make `warmup` untimed calls, then time `rounds` of them as one
  /// interval. `request` and `response` each hold one message.
  public static func run<K: RoundTripKernel & ~Copyable>(
    _ kernel: inout K, request: UnsafeMutableRawBufferPointer,
    response: UnsafeMutableRawBufferPointer, warmup: UInt64, rounds: UInt64
  ) -> RoundTripResult {
    precondition(
      request.count >= RoundTripMessage.byteCount && response.count >= RoundTripMessage.byteCount)
    let message = unsafe UnsafeMutableRawBufferPointer(
      start: request.baseAddress, count: RoundTripMessage.byteCount)
    var failures: UInt64 = 0
    var seed: UInt8 = 0
    for _ in 0..<warmup { unsafe once(&kernel, message, response, &seed, &failures) }
    let start = kernel.now()
    for _ in 0..<rounds { unsafe once(&kernel, message, response, &seed, &failures) }
    let end = kernel.now()
    return RoundTripResult(rounds: rounds, nanoseconds: end &- start, failures: failures)
  }

  @inline(__always)
  private static func once<K: RoundTripKernel & ~Copyable>(
    _ kernel: inout K, _ message: UnsafeMutableRawBufferPointer,
    _ response: UnsafeMutableRawBufferPointer, _ seed: inout UInt8, _ failures: inout UInt64
  ) {
    seed &+= 1
    unsafe RoundTripMessage.request(into: message, seed: seed)
    guard let count = unsafe kernel.call(request: message, response: response),
      unsafe RoundTripMessage.isAnswer(response, count: count, seed: seed)
    else {
      failures &+= 1
      return
    }
  }
}
