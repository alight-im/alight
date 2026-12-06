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
