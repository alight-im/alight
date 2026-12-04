/// Nanoseconds of 2^bits counts at `frequency`, rounded down; nil when the
/// result does not fit in 64 bits. The dividend itself does not fit for a
/// 64-bit counter, so that case is derived from the division of UInt64.max:
/// 2^64 is one more than that dividend.
@_semantics("tarwin.context.any")
private func powerOfTwoDurationNS(bits: UInt64, frequency: UInt64) -> UInt64? {
  guard frequency != 0, bits >= 1, bits <= 64 else { return nil }
  let seconds: UInt64
  let remainder: UInt64
  if bits == 64 {
    let q = UInt64.max / frequency
    let r = UInt64.max % frequency + 1
    if r == frequency {
      guard q != .max else { return nil }
      seconds = q + 1
      remainder = 0
    } else {
      seconds = q
      remainder = r
    }
  } else {
    let counts = UInt64(1) << bits
    seconds = counts / frequency
    remainder = counts % frequency
  }
  guard seconds <= UInt64.max / 1_000_000_000 else { return nil }
  let base = seconds * 1_000_000_000
  let tail: UInt64
  if remainder <= UInt64.max / 1_000_000_000 {
    tail = (remainder * 1_000_000_000) / frequency
  } else {
    tail = fractionalNs(remainder, frequency: frequency)
  }
  return tail <= UInt64.max - base ? base + tail : nil
}

/// The second reference of section 17.1 as a port reads it: a free-running
/// count at its own frequency that wraps at its width (a power-management
/// timer, a platform event timer). This extends the count past its width
/// and gives it in nanoseconds since the first read, which is what a
/// `CounterCrossStamp` takes. The owner reads the timer more than once per
/// wrap; a read that came later than that is not detectable here, and shows
/// as a reference that disagrees with the counter.
public struct ReferenceCounter {
  let frequency, bits, mask: UInt64
  var last, total: UInt64

  /// Nil for no frequency or a width outside 1...64. `first` is the count
  /// at the instant the nanoseconds are counted from.
  @_semantics("tarwin.context.any")
  public init?(frequency: UInt64, bits: UInt64, first: UInt64) {
    guard frequency != 0, bits >= 1, bits <= 64 else { return nil }
    self.frequency = frequency
    self.bits = bits
    mask = bits == 64 ? .max : (UInt64(1) << bits) - 1
    last = first & mask
    total = 0
  }

  /// Nanoseconds one count is, rounded up: what the reference cannot
  /// resolve, for the error budget of a calibration.
  @_semantics("tarwin.context.any")
  public var resolutionNS: UInt64 {
    frequency >= 1_000_000_000 ? 1 : (1_000_000_000 + frequency - 1) / frequency
  }

  /// Nanoseconds from one wrap to the next, rounded down; nil when that
  /// does not fit 64 bits, which no read interval can exceed.
  @_semantics("tarwin.context.any")
  public var wrapNS: UInt64? {
    return powerOfTwoDurationNS(bits: bits, frequency: frequency)
  }

  /// Takes the next read of the timer and answers the nanoseconds since
  /// the first, rounded down. Nil, changing nothing, when the extended
  /// count or its nanoseconds no longer fit 64 bits.
  @_semantics("tarwin.context.any")
  public mutating func advance(to count: UInt64) -> UInt64? {
    let step = ((count & mask) &- last) & mask
    let (sum, overflow) = total.addingReportingOverflow(step)
    guard !overflow else { return nil }
    let elapsed = counterDuration(sum, frequency: frequency)
    guard elapsed.valid else { return nil }
    last = count & mask
    total = sum
    return elapsed.ns
  }
}
