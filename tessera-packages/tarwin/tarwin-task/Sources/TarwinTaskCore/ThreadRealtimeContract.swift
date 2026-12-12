/// One exact deadline-reservation contract for a thread. The values are the
/// user-visible realtime policy in nanoseconds; `reservationPpb` is the
/// exact integer utilization charged to job and scheduler admission ledgers.
///
/// The reservation fraction is `computation / period` in parts per billion,
/// rounded upward. Rounding down would admit slightly more bandwidth than the
/// thread declared whenever the exact rational is not an integer. Full-width
/// multiplication and division keep the conversion exact for every valid
/// nanosecond input rather than only for small benchmark values.
public struct ThreadRealtimeContract: Equatable, Sendable {
  public let period: UInt64
  public let computation: UInt64
  public let constraint: UInt64
  public let reservationPpb: UInt64

  /// Validate the three policy words in their public syscall order. This is
  /// the scalar form of the same canonical authority as the 24-byte wire
  /// record below: malformed input is classified before object ownership,
  /// entitlement or job bandwidth is consulted.
  public static func assess(
    period: UInt64,
    computation: UInt64,
    constraint: UInt64
  ) -> ThreadRealtimePolicyAssessment {
    guard computation != 0 else { return .refused(.zeroComputation) }
    guard computation <= constraint else {
      return .refused(.computationExceedsConstraint(computation: computation, constraint: constraint))
    }
    guard constraint <= period else {
      return .refused(.constraintExceedsPeriod(constraint: constraint, period: period))
    }
    guard let contract = ThreadRealtimeContract(
      period: period, computation: computation, constraint: constraint)
    else { return .refused(.reservationNotRepresentable) }
    return .valid(contract)
  }

  /// Emit the policy words in `Thread.setRealtime` syscall order. The
  /// contract is valid by construction; the exact arity check is still made
  /// before word one so an undersized output cannot look like a shorter
  /// valid realtime operation.
  @discardableResult
  public func writeArguments(into output: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard output.count == 3 else { return false }
    output[0] = period
    output[1] = computation
    output[2] = constraint
    return true
  }

  /// Convert a valid computation/period pair to parts per billion, rounded
  /// upward. nil means the inputs cannot describe a deadline reservation:
  /// zero computation is no realtime admission, computation above period is
  /// more than one whole core, and division evidence must never wrap.
  public static func reservationPpb(computation: UInt64, period: UInt64) -> UInt64? {
    guard computation != 0, period != 0, computation <= period else { return nil }
    let product = computation.multipliedFullWidth(by: 1_000_000_000)
    let division = period.dividingFullWidth(product)
    guard division.quotient <= 1_000_000_000 else { return nil }
    if division.remainder == 0 { return division.quotient }
    return division.quotient < 1_000_000_000 ? division.quotient + 1 : nil
  }

  /// Validate the public realtime shape kernel-side. LibTessera performs the
  /// same inexpensive check before the call, but user input is never
  /// authoritative: computation must be nonzero and fit within the constraint,
  /// which must fit within the period. A valid reservation never exceeds one
  /// full core because `computation <= period`.
  public init?(period: UInt64, computation: UInt64, constraint: UInt64) {
    guard computation != 0, computation <= constraint, constraint <= period,
      let reservation = Self.reservationPpb(computation: computation, period: period)
    else { return nil }
    self.period = period
    self.computation = computation
    self.constraint = constraint
    reservationPpb = reservation
  }
}

/// Canonical byte form of LibTessera's fixed 24-byte version-one
/// `RealtimePolicy`: little-endian period, computation and constraint
/// nanoseconds with no implicit padding. The syscall carries the same three
/// values as scalar words; this codec is the byte authority for tests,
/// service transport and any owner that persists or forwards the public
/// policy rather than restating field order locally. Parsing is exact-size
/// and validation-total before a semantic contract exists; writing validates
/// output capacity before byte one.
public enum ThreadRealtimePolicyWire {
  public static let byteCount = 24

  /// Parse one exact 24-byte record. Byte-wise little-endian loads impose no
  /// host alignment requirement and make the encoding identical on every
  /// supported architecture.
  public static func parse(
    _ bytes: UnsafeRawBufferPointer
  ) -> ThreadRealtimePolicyWireAssessment {
    guard bytes.count == byteCount else {
      return .refused(.inexactByteCount(expected: byteCount, actual: bytes.count))
    }
    switch ThreadRealtimeContract.assess(
      period: loadUInt64(bytes, at: 0),
      computation: loadUInt64(bytes, at: 8),
      constraint: loadUInt64(bytes, at: 16))
    {
    case .valid(let contract): return .valid(contract)
    case .refused(let issue): return .refused(.policy(issue))
    }
  }

  /// Write the canonical record. A short output is refused before the first
  /// store; a larger output receives the 24-byte canonical prefix, matching
  /// the other fixed input codecs whose callers own maximum-sized scratch.
  @discardableResult
  public static func write(
    _ contract: ThreadRealtimeContract,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard output.count >= byteCount else { return false }
    storeUInt64(contract.period, into: output, at: 0)
    storeUInt64(contract.computation, into: output, at: 8)
    storeUInt64(contract.constraint, into: output, at: 16)
    return true
  }

  private static func loadUInt32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
    UInt32(bytes[offset])
      | UInt32(bytes[offset + 1]) << 8
      | UInt32(bytes[offset + 2]) << 16
      | UInt32(bytes[offset + 3]) << 24
  }

  private static func loadUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
    UInt64(loadUInt32(bytes, at: offset))
      | UInt64(loadUInt32(bytes, at: offset + 4)) << 32
  }

  private static func storeUInt32(
    _ value: UInt32, into output: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    output[offset] = UInt8(truncatingIfNeeded: value)
    output[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    output[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
    output[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
  }

  private static func storeUInt64(
    _ value: UInt64, into output: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    storeUInt32(UInt32(truncatingIfNeeded: value), into: output, at: offset)
    storeUInt32(UInt32(truncatingIfNeeded: value >> 32), into: output, at: offset + 4)
  }
}

public enum ThreadRealtimePolicyIssue: Equatable, Sendable {
  case zeroComputation
  case computationExceedsConstraint(computation: UInt64, constraint: UInt64)
  case constraintExceedsPeriod(constraint: UInt64, period: UInt64)
  case reservationNotRepresentable
}

public enum ThreadRealtimePolicyAssessment: Equatable, Sendable {
  case valid(ThreadRealtimeContract)
  case refused(ThreadRealtimePolicyIssue)
}

public enum ThreadRealtimePolicyWireIssue: Equatable, Sendable {
  case inexactByteCount(expected: Int, actual: Int)
  case policy(ThreadRealtimePolicyIssue)
}

public enum ThreadRealtimePolicyWireAssessment: Equatable, Sendable {
  case valid(ThreadRealtimeContract)
  case refused(ThreadRealtimePolicyWireIssue)
}
