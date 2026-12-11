/// The operating system a round-trip capture was taken on (Tarwin section
/// 34.2). The gate compares Tarwin with the Linux comparator of the same
/// workload; anything else is not evidence for that budget.
public enum RoundTripCaptureSystem: Equatable {
  case tarwin
  case linux
}

/// The fixed workload identity of a round-trip capture. The three names are
/// the baseline implementations of section 34.2: one pipe pair, one Unix
/// socket pair, and the futex word pair.
public enum RoundTripCaptureWorkload: Equatable {
  case pipe
  case unixSocket
  case futex
}

/// One complete round-trip capture, parsed and cross-checked. Every value is
/// the value the capture carries; `picoseconds` is additionally checked
/// against `nanoseconds` and `rounds` exactly, so a truncated or edited
/// microseconds line cannot stand for the trial's measured interval.
public struct RoundTripCaptureMeasurement: Equatable {
  public var system: RoundTripCaptureSystem
  public var workload: RoundTripCaptureWorkload
  public var cpu: UInt64
  public var warmup: UInt64
  public var rounds: UInt64
  public var nanoseconds: UInt64
  public var picoseconds: UInt64

  public init(
    system: RoundTripCaptureSystem,
    workload: RoundTripCaptureWorkload,
    cpu: UInt64,
    warmup: UInt64,
    rounds: UInt64,
    nanoseconds: UInt64,
    picoseconds: UInt64
  ) {
    self.system = system
    self.workload = workload
    self.cpu = cpu
    self.warmup = warmup
    self.rounds = rounds
    self.nanoseconds = nanoseconds
    self.picoseconds = picoseconds
  }
}

/// Ordering of the exact products of ten round-trip measurements. The
/// products are integers in picoseconds; no floating-point or decimal
/// rounding participates in the comparison.
public enum RoundTripProductOrdering: Equatable {
  case less
  case equal
  case greater
}

/// Reader and gate for the exact capture format of section 34.2. The writer
/// in `RoundTrip.swift` emits the Tarwin side and `linux/ping-pong.c` emits
/// the Linux baseline; this reader accepts only that canonical line shape,
/// in that field order, with no extra byte before or after it.
///
/// Parsing is fixed-memory and never allocates. The input is bytes, not a
/// Unicode string: every digit is positional ASCII and every separator must
/// be exactly the tab, newline or dot the writer emits. Numbers are canonical
/// decimal notation, so a leading zero, a sign, whitespace or an exponent is
/// not a different spelling of the same evidence — it is malformed evidence.
public enum RoundTripCaptureReading {

  private static func byte(_ input: UnsafeRawBufferPointer, _ index: Int) -> UInt8 {
    unsafe input[index]
  }

  private static func expect(
    _ input: UnsafeRawBufferPointer, at position: inout Int, _ text: StaticString
  ) -> Bool {
    let inputCount = input.count
    guard text.utf8CodeUnitCount <= inputCount - position else { return false }
    for index in 0..<text.utf8CodeUnitCount {
      let actual = unsafe byte(input, position + index)
      let expected = unsafe text.utf8Start[index]
      if actual != expected { return false }
    }
    position += text.utf8CodeUnitCount
    return true
  }

  /// Read one token terminated by newline. Tabs and carriage returns are
  /// rejected rather than treated as part of an otherwise plausible name.
  private static func token(
    _ input: UnsafeRawBufferPointer, at position: inout Int, _ text: StaticString
  ) -> Bool {
    let start = position
    var end = start
    let inputCount = input.count
    while end < inputCount {
      let current = unsafe byte(input, end)
      if current == 10 { break }
      if current == 9 || current == 13 { return false }
      end += 1
    }
    guard end < inputCount, end > start else { return false }
    let count = end - start
    guard count == text.utf8CodeUnitCount else { return false }
    for index in 0..<count {
      let actual = unsafe byte(input, start + index)
      let expected = unsafe text.utf8Start[index]
      if actual != expected { return false }
    }
    position = end + 1
    return true
  }

  /// Read one canonical unsigned decimal field terminated by newline.
  private static func decimal(
    _ input: UnsafeRawBufferPointer, at position: inout Int
  ) -> UInt64? {
    let start = position
    var value: UInt64 = 0
    let inputCount = input.count
    while position < inputCount {
      let digit = unsafe byte(input, position)
      if digit == 10 { break }
      guard digit >= 48, digit <= 57 else { return nil }
      let (multiplied, multiplicationOverflow) = value.multipliedReportingOverflow(by: 10)
      guard !multiplicationOverflow else { return nil }
      let (added, additionOverflow) = multiplied.addingReportingOverflow(UInt64(digit - 48))
      guard !additionOverflow else { return nil }
      value = added
      position += 1
    }
    guard position < inputCount, position > start else { return nil }
    if position - start > 1, unsafe byte(input, start) == 48 { return nil }
    position += 1
    return value
  }

  /// Read the fixed six-digit positional microseconds field. The exact value
  /// represented is picoseconds, the unit the comparison multiplies.
  private static func microseconds(
    _ input: UnsafeRawBufferPointer, at position: inout Int
  ) -> UInt64? {
    let start = position
    var whole: UInt64 = 0
    let inputCount = input.count
    while position < inputCount {
      let digit = unsafe byte(input, position)
      if digit == 46 { break }
      guard digit >= 48, digit <= 57 else { return nil }
      let (multiplied, multiplicationOverflow) = whole.multipliedReportingOverflow(by: 10)
      guard !multiplicationOverflow else { return nil }
      let (added, additionOverflow) = multiplied.addingReportingOverflow(UInt64(digit - 48))
      guard !additionOverflow else { return nil }
      whole = added
      position += 1
    }
    guard position < inputCount, position > start else { return nil }
    if position - start > 1, unsafe byte(input, start) == 48 { return nil }
    position += 1
    guard position + 7 <= inputCount else { return nil }
    var fraction: UInt64 = 0
    for offset in 0..<6 {
      let digit = unsafe byte(input, position + offset)
      guard digit >= 48, digit <= 57 else { return nil }
      fraction = fraction * 10 + UInt64(digit - 48)
    }
    position += 6
    guard position < inputCount, unsafe byte(input, position) == 10 else { return nil }
    position += 1
    let (scaled, multiplicationOverflow) = whole.multipliedReportingOverflow(by: 1_000_000)
    guard !multiplicationOverflow else { return nil }
    let (picoseconds, additionOverflow) = scaled.addingReportingOverflow(fraction)
    guard !additionOverflow else { return nil }
    return picoseconds
  }

  /// Parse one complete capture. Nil means malformed or inconsistent in any
  /// way; a zero-length interval is not the positive measurement section 34.2
  /// requires. There is no partial measurement because conformance evidence is
  /// either exact or absent.
  @_semantics("tarwin.context.any")
  public static func read(
    _ input: UnsafeRawBufferPointer
  ) -> RoundTripCaptureMeasurement? {
    var position = 0
    guard unsafe expect(input, at: &position, "tarwin-ipc-round-trip\tv1\n") else { return nil }

    guard unsafe expect(input, at: &position, "system\t") else { return nil }
    let system: RoundTripCaptureSystem
    if unsafe token(input, at: &position, "tarwin") {
      system = .tarwin
    } else if unsafe token(input, at: &position, "linux") {
      system = .linux
    } else {
      return nil
    }

    guard unsafe expect(input, at: &position, "workload\t") else { return nil }
    let workload: RoundTripCaptureWorkload
    if unsafe token(input, at: &position, "pipe") {
      workload = .pipe
    } else if unsafe token(input, at: &position, "unix-socket") {
      workload = .unixSocket
    } else if unsafe token(input, at: &position, "futex") {
      workload = .futex
    } else {
      return nil
    }

    guard unsafe expect(input, at: &position, "cpu\t"), let cpu = unsafe decimal(input, at: &position),
      unsafe expect(input, at: &position, "bytes\t"), let bytes = unsafe decimal(input, at: &position),
      unsafe expect(input, at: &position, "warmup\t"), let warmup = unsafe decimal(input, at: &position),
      unsafe expect(input, at: &position, "rounds\t"), let rounds = unsafe decimal(input, at: &position),
      unsafe expect(input, at: &position, "nanoseconds\t"),
      let nanoseconds = unsafe decimal(input, at: &position),
      unsafe expect(input, at: &position, "failures\t"),
      let failures = unsafe decimal(input, at: &position),
      unsafe expect(input, at: &position, "microseconds\t"),
      let picoseconds = unsafe microseconds(input, at: &position),
      input.count == position
    else { return nil }

    guard bytes == UInt64(RoundTripMessage.byteCount), rounds != 0, nanoseconds != 0,
      picoseconds != 0, failures == 0
    else { return nil }
    let result = RoundTripResult(rounds: rounds, nanoseconds: nanoseconds, failures: failures)
    guard result.picosecondsEach == picoseconds else { return nil }

    return RoundTripCaptureMeasurement(
      system: system, workload: workload, cpu: cpu, warmup: warmup, rounds: rounds,
      nanoseconds: nanoseconds, picoseconds: picoseconds)
  }
}

/// A 640-bit unsigned integer in little-endian base 2^16. Ten UInt64 factors
/// never overflow it because `(2^64 - 1)^10 < 2^640`; multiplication is
/// therefore exact without allocation, floating point or scientific notation.
private struct RoundTripProduct {
  private var limbs = InlineArray<40, UInt16>(repeating: 0)

  init() {
    limbs[0] = 1
  }

  mutating func multiply(_ value: UInt64) {
    var factor = InlineArray<4, UInt64>(repeating: 0)
    factor[0] = value & 0xffff
    factor[1] = (value >> 16) & 0xffff
    factor[2] = (value >> 32) & 0xffff
    factor[3] = value >> 48

    var result = InlineArray<40, UInt16>(repeating: 0)
    for inputIndex in 0..<40 {
      let multiplicand = UInt64(limbs[inputIndex])
      if multiplicand == 0 { continue }
      var carry: UInt64 = 0
      for factorIndex in 0..<4 {
        let outputIndex = inputIndex + factorIndex
        let total = UInt64(result[outputIndex]) + multiplicand * factor[factorIndex] + carry
        result[outputIndex] = UInt16(total & 0xffff)
        carry = total >> 16
      }
      var outputIndex = inputIndex + 4
      while carry != 0, outputIndex < 40 {
        let total = UInt64(result[outputIndex]) + carry
        result[outputIndex] = UInt16(total & 0xffff)
        carry = total >> 16
        outputIndex += 1
      }
    }
    limbs = result
  }

  static func == (left: Self, right: Self) -> Bool {
    compare(left, right) == .equal
  }

  static func compare(_ left: Self, _ right: Self) -> RoundTripProductOrdering {
    var index = 39
    while index >= 0 {
      if left.limbs[index] < right.limbs[index] { return .less }
      if left.limbs[index] > right.limbs[index] { return .greater }
      index -= 1
    }
    return .equal
  }
}

/// The exact geometric-mean comparison of section 34.2. When `a` and `b` are
/// the products of ten positive values, the two geometric means are their
/// tenth roots; the root is monotonic, so the ordering is exactly the ordering
/// of `a` and `b`. This gate compares those products at full integer width.
/// It refuses evidence that is not exactly ten trials, is on the wrong side,
/// or mixes processors, workloads, warmup counts or round counts.
public enum RoundTripSeriesGate {

  private static func product(
    _ measurements: UnsafeBufferPointer<RoundTripCaptureMeasurement>
  ) -> RoundTripProduct {
    var product = RoundTripProduct()
    for index in 0..<measurements.count {
      let picoseconds = unsafe measurements[index].picoseconds
      product.multiply(picoseconds)
    }
    return product
  }

  /// Compare one ten-trial Tarwin series with its ten-trial Linux baseline.
  /// Nil is malformed evidence, including a positive measurement count other
  /// than ten. A non-nil answer is exact: `.less` or `.equal` satisfies the
  /// ratio limit of one and `.greater` violates it.
  @_semantics("tarwin.context.any")
  public static func compare(
    tarwin: UnsafeBufferPointer<RoundTripCaptureMeasurement>,
    linux: UnsafeBufferPointer<RoundTripCaptureMeasurement>
  ) -> RoundTripProductOrdering? {
    guard tarwin.count == 10, linux.count == 10 else { return nil }
    let workload = unsafe tarwin[0].workload
    let cpu = unsafe tarwin[0].cpu
    let warmup = unsafe tarwin[0].warmup
    let rounds = unsafe tarwin[0].rounds
    for index in 0..<10 {
      let measured = unsafe tarwin[index]
      let baseline = unsafe linux[index]
      guard measured.system == .tarwin, baseline.system == .linux,
        measured.workload == workload, baseline.workload == workload,
        measured.cpu == cpu, baseline.cpu == cpu,
        measured.warmup == warmup, baseline.warmup == warmup,
        measured.rounds == rounds, baseline.rounds == rounds,
        measured.nanoseconds != 0, baseline.nanoseconds != 0,
        measured.picoseconds != 0, baseline.picoseconds != 0,
        RoundTripResult(rounds: measured.rounds, nanoseconds: measured.nanoseconds, failures: 0)
          .picosecondsEach == measured.picoseconds,
        RoundTripResult(rounds: baseline.rounds, nanoseconds: baseline.nanoseconds, failures: 0)
          .picosecondsEach == baseline.picoseconds
      else { return nil }
    }
    return RoundTripProduct.compare(unsafe product(tarwin), unsafe product(linux))
  }

  /// True exactly when the Tarwin geometric mean is no greater than Linux's;
  /// nil remains nil because malformed evidence is neither a pass nor a
  /// measured regression.
  @_semantics("tarwin.context.any")
  public static func passes(
    tarwin: UnsafeBufferPointer<RoundTripCaptureMeasurement>,
    linux: UnsafeBufferPointer<RoundTripCaptureMeasurement>
  ) -> Bool? {
    guard let ordering = unsafe compare(tarwin: tarwin, linux: linux) else { return nil }
    return ordering != .greater
  }
}
