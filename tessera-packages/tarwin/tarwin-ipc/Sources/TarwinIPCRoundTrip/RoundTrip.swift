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

/// The operating system a round-trip capture was taken on (Tarwin section
/// 34.2). The gate compares Tarwin with the Linux comparator of the same
/// workload; anything else is not evidence for that budget.
public enum RoundTripCaptureSystem: Equatable, Sendable {
  case tarwin
  case linux
}

/// The fixed workload identity of a round-trip capture. The three names are
/// the baseline implementations of section 34.2: one pipe pair, one Unix
/// socket pair, and the futex word pair.
public enum RoundTripCaptureWorkload: Equatable, Sendable {
  case pipe
  case unixSocket
  case futex
}

/// The canonical `.log` capture of one IPC round-trip trial. This is the
/// Tarwin-side counterpart of the capture `linux/ping-pong.c` prints: the
/// same version, fields, order, units and decimal value format, so the two
/// systems' evidence differs only in the measured system and numbers. The
/// writer is fixed-storage and write-nothing: it first sizes every decimal
/// field, and a buffer too small for the whole capture or a trial with no
/// value yields 0 with `output` untouched.
public enum RoundTripCapture {
  private static func digits(_ value: UInt64) -> Int {
    var value = value
    var count = 1
    while value >= 10 {
      value /= 10
      count += 1
    }
    return count
  }

  private static func append(
    _ output: UnsafeMutableRawBufferPointer, at position: inout Int, _ byte: UInt8
  ) {
    unsafe output[position] = byte
    position += 1
  }

  private static func append(
    _ output: UnsafeMutableRawBufferPointer, at position: inout Int, _ text: StaticString
  ) {
    for index in 0..<text.utf8CodeUnitCount {
      unsafe append(output, at: &position, unsafe text.utf8Start[index])
    }
  }

  private static func append(
    _ output: UnsafeMutableRawBufferPointer, at position: inout Int,
    _ text: UnsafeRawBufferPointer
  ) {
    for index in 0..<text.count {
      unsafe append(output, at: &position, unsafe text[index])
    }
  }

  private static func appendDecimal(
    _ output: UnsafeMutableRawBufferPointer, at position: inout Int, _ value: UInt64
  ) {
    var digits = InlineArray<20, UInt8>(repeating: 0)
    var value = value
    var count = 0
    repeat {
      digits[count] = UInt8(ascii: "0") + UInt8(value % 10)
      value /= 10
      count += 1
    } while value != 0
    while count != 0 {
      count -= 1
      unsafe append(output, at: &position, digits[count])
    }
  }

  private static func field(
    _ output: UnsafeMutableRawBufferPointer, at position: inout Int,
    name: StaticString, value: UInt64
  ) {
    unsafe append(output, at: &position, name)
    unsafe append(output, at: &position, UInt8(ascii: "\t"))
    unsafe appendDecimal(output, at: &position, value)
    unsafe append(output, at: &position, UInt8(ascii: "\n"))
  }

  private static func field(
    _ output: UnsafeMutableRawBufferPointer, at position: inout Int,
    name: StaticString, value: UnsafeRawBufferPointer
  ) {
    unsafe append(output, at: &position, name)
    unsafe append(output, at: &position, UInt8(ascii: "\t"))
    unsafe append(output, at: &position, value)
    unsafe append(output, at: &position, UInt8(ascii: "\n"))
  }

  private static func tokenIs(_ bytes: UnsafeRawBufferPointer, _ text: StaticString) -> Bool {
    guard bytes.count == text.utf8CodeUnitCount else { return false }
    for index in 0..<bytes.count {
      let actual = unsafe bytes[index]
      let expected = unsafe text.utf8Start[index]
      if actual != expected { return false }
    }
    return true
  }

  /// Whether a token is one of the workload identities section 34.2 seals.
  /// The capture is comparative evidence, not a free-form log: a differently
  /// spelled system or workload is malformed even when it contains no
  /// separator character.
  private static func systemTokenValid(_ bytes: UnsafeRawBufferPointer) -> Bool {
    let tarwin = unsafe tokenIs(bytes, "tarwin")
    let linux = unsafe tokenIs(bytes, "linux")
    return tarwin || linux
  }

  private static func workloadTokenValid(_ bytes: UnsafeRawBufferPointer) -> Bool {
    let pipe = unsafe tokenIs(bytes, "pipe")
    let socket = unsafe tokenIs(bytes, "unix-socket")
    let futex = unsafe tokenIs(bytes, "futex")
    return pipe || socket || futex
  }

  private static func systemToken(_ system: RoundTripCaptureSystem) -> StaticString {
    system == .tarwin ? "tarwin" : "linux"
  }

  private static func workloadToken(_ workload: RoundTripCaptureWorkload) -> StaticString {
    switch workload {
    case .pipe: return "pipe"
    case .unixSocket: return "unix-socket"
    case .futex: return "futex"
    }
  }

  /// The exact byte count of the capture a measurable trial serializes to.
  /// The count depends on every decimal field, so fixed-storage callers use
  /// this rather than reserving a guessed capacity. Nil is the writer's
  /// valueless-trial answer: no capture exists for it at any capacity.
  public static func byteCount(
    result: RoundTripResult, system: RoundTripCaptureSystem,
    workload: RoundTripCaptureWorkload, cpu: UInt64, warmup: UInt64
  ) -> Int? {
    guard let picoseconds = result.picosecondsEach else { return nil }
    return captureByteCount(
      picoseconds: picoseconds, systemBytes: systemToken(system).utf8CodeUnitCount,
      workloadBytes: workloadToken(workload).utf8CodeUnitCount,
      cpu: cpu, warmup: warmup, result: result)
  }

  private static func captureByteCount(
    picoseconds: UInt64, systemBytes: Int, workloadBytes: Int,
    cpu: UInt64, warmup: UInt64, result: RoundTripResult
  ) -> Int {
    let wholeDigits = digits(picoseconds / 1_000_000)
    let decimalCount = wholeDigits + 7
    // Field-name lengths include their tab and newline.
    return 25  // capture header
      + 8 + systemBytes  // "system\t?\n"
      + 10 + workloadBytes  // "workload\t?\n"
      + 5 + digits(cpu)  // "cpu\t?\n"
      + 7 + digits(UInt64(RoundTripMessage.byteCount))  // "bytes\t?\n"
      + 8 + digits(warmup)  // "warmup\t?\n"
      + 8 + digits(result.rounds)  // "rounds\t?\n"
      + 13 + digits(result.nanoseconds)  // "nanoseconds\t?\n"
      + 10 + digits(result.failures)  // "failures\t?\n"
      + 14 + decimalCount  // "microseconds\t?\n"
  }

  /// Serialize one successful trial. `system` is exactly `tarwin` or `linux`
  /// and `workload` exactly `pipe`, `unix-socket` or `futex`, the evidence
  /// metadata the capture reader parses back. `cpu` is the processor both
  /// sides were pinned to and `warmup` the untimed rounds the measurement used.
  ///
  /// Returns the exact byte count written. A malformed metadata token,
  /// a valueless trial or insufficient output is not a partial capture: the
  /// answer is 0 and no output byte is written.
  public static func write(
    result: RoundTripResult, system: UnsafeRawBufferPointer,
    workload: UnsafeRawBufferPointer, cpu: UInt64, warmup: UInt64,
    into output: UnsafeMutableRawBufferPointer
  ) -> Int {
    guard let picoseconds = result.picosecondsEach,
      unsafe systemTokenValid(system), unsafe workloadTokenValid(workload)
    else { return 0 }
    // This fixed sum is computed before the first write, preserving the
    // capture's write-nothing boundary.
    let fixed = captureByteCount(
      picoseconds: picoseconds, systemBytes: system.count, workloadBytes: workload.count,
      cpu: cpu, warmup: warmup, result: result)
    guard output.count >= fixed else { return 0 }
    let wholeDigits = digits(picoseconds / 1_000_000)

    var position = 0
    unsafe append(output, at: &position, "tarwin-ipc-round-trip\tv1\n")
    unsafe field(output, at: &position, name: "system", value: system)
    unsafe field(output, at: &position, name: "workload", value: workload)
    unsafe field(output, at: &position, name: "cpu", value: cpu)
    unsafe field(output, at: &position, name: "bytes", value: UInt64(RoundTripMessage.byteCount))
    unsafe field(output, at: &position, name: "warmup", value: warmup)
    unsafe field(output, at: &position, name: "rounds", value: result.rounds)
    unsafe field(output, at: &position, name: "nanoseconds", value: result.nanoseconds)
    unsafe field(output, at: &position, name: "failures", value: result.failures)
    unsafe append(output, at: &position, "microseconds")
    unsafe append(output, at: &position, UInt8(ascii: "\t"))

    // Exactly the `RoundTripResult.microseconds` rendering, written into the
    // already-sized capture without a temporary allocation.
    var whole = picoseconds / 1_000_000
    for index in stride(from: position + wholeDigits - 1, through: position, by: -1) {
      unsafe output[index] = UInt8(ascii: "0") + UInt8(whole % 10)
      whole /= 10
    }
    position += wholeDigits
    unsafe append(output, at: &position, UInt8(ascii: "."))
    var fraction = picoseconds % 1_000_000
    for index in stride(from: position + 5, through: position, by: -1) {
      unsafe output[index] = UInt8(ascii: "0") + UInt8(fraction % 10)
      fraction /= 10
    }
    position += 6
    unsafe append(output, at: &position, UInt8(ascii: "\n"))
    return position
  }

  private static func tokenBytes(_ text: StaticString) -> UnsafeRawBufferPointer {
    unsafe UnsafeRawBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount)
  }

  /// Serialize one successful trial with the system and workload identities
  /// typed rather than supplied as unchecked bytes. This is the canonical
  /// writer for Swift measurement code; the raw-token entry point remains
  /// for capture-producing code that already carries validated token bytes.
  public static func write(
    result: RoundTripResult, system: RoundTripCaptureSystem,
    workload: RoundTripCaptureWorkload, cpu: UInt64, warmup: UInt64,
    into output: UnsafeMutableRawBufferPointer
  ) -> Int {
    let systemBytes = unsafe tokenBytes(systemToken(system))
    let workloadBytes = unsafe tokenBytes(workloadToken(workload))
    return unsafe write(
      result: result, system: systemBytes, workload: workloadBytes,
      cpu: cpu, warmup: warmup, into: output)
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
