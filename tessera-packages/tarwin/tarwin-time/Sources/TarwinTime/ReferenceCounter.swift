/// The second reference of section 17.1 as a port reads it: a free-running
/// count at its own frequency that wraps at its width (a power-management
/// timer, a platform event timer). This extends the count past its width
/// and gives it in nanoseconds since the first read, which is what a
/// `CounterCrossStamp` takes. The owner reads the timer more than once per
/// wrap; a read that came later than that is not detectable here, and shows
/// as a reference that disagrees with the counter.
public struct ReferenceCounter {
  let frequency, mask: UInt64
  var last, total: UInt64

  /// Nil for no frequency or a width outside 1...64. `first` is the count
  /// at the instant the nanoseconds are counted from.
  @_semantics("tarwin.context.any")
  public init?(frequency: UInt64, bits: UInt64, first: UInt64) {
    guard frequency != 0, bits >= 1, bits <= 64 else { return nil }
    self.frequency = frequency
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
    let period = counterDuration(mask, frequency: frequency)
    return period.valid ? period.ns : nil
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
