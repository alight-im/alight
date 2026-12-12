import TarwinNetIPv6
/// RFC 9438 CUBIC congestion control law in nanosecond time and integer
/// fixed point. Segments are scaled by 256 inside; the exposed window is a
/// floored segment count. Times entering the curve are scaled seconds
/// (×1024). The connection owns loss detection, recovery entry and the
/// retransmission queue; this type answers only how large the congestion
/// window may be and how it evolves.
public struct CubicControl: Equatable {
  public static let scale: UInt64 = 256
  /// beta = 0.7 and C = 0.4 in 1024ths; TCP-friendly alpha ≈ 0.529.
  private static let beta1024: UInt64 = 717
  private static let alpha1024: UInt64 = 542

  /// Congestion window in scaled segments; never below one segment.
  private var window: UInt64
  /// Slow-start threshold in scaled segments.
  public private(set) var threshold: UInt64
  /// Window at the last congestion event, after fast convergence.
  private var maximum: UInt64
  /// Epoch start in nanoseconds; zero means the cubic epoch has not begun.
  private var epoch: UInt64 = 0
  /// K in scaled seconds: time the curve needs to regrow to maximum.
  private var kScaled: UInt64 = 0
  /// ACK remainder carrying the cnt pacing of congestion-avoidance growth.
  private var remainder: UInt64 = 0

  /// Congestion window in whole segments, floored, minimum one.
  public var segments: Int { max(1, Int(window / Self.scale)) }
  /// In slow start while the window is below the threshold.
  public var slowStart: Bool { window < threshold }

  public init?(initialSegments: Int = 2) {
    // RFC 5681 initial window; the caller sizes the byte budget. Slow start
    // runs until the first loss sets a finite threshold.
    guard (1...64).contains(initialSegments) else { return nil }
    window = UInt64(initialSegments) * Self.scale
    threshold = UInt64.max / 2
    maximum = window
  }

  /// Integer cubic root, rounding down.
  private static func cubeRoot(_ value: UInt64) -> UInt64 {
    if value == 0 { return 0 }
    var x: UInt64 = 1
    while x <= 1_320_000, x <= value / (x * x) { x <<= 1 }
    while true {
      let next = (2 * x + value / (x * x)) / 3
      if next >= x { return x }
      x = next
    }
  }

  /// K in scaled seconds. Ks³ = 3 × 1024² × maximum, derived from
  /// K³ = W_max(1 - beta)/C with W_max in unscaled segments: expanding the
  /// scaled-second and scaled-segment factors cancels exactly to this.
  static func scaledK(_ maximum: UInt64) -> UInt64 {
    cubeRoot(3 * 1024 * 1024 * maximum)
  }

  /// RFC 9438 W_cubic(t) in scaled segments; both times scaled seconds.
  /// The curve is concave below K (approaching maximum) and convex above.
  func cubicForTest(_ tScaled: UInt64) -> UInt64 { cubic(tScaled) }
  private func cubic(_ tScaled: UInt64) -> UInt64 {
    let positive = tScaled >= kScaled
    let d = positive ? tScaled - kScaled : kScaled - tScaled
    // C(t-K)^3 in scaled segments: d^3 × 410 × 256 / 1024^4, with C = 0.4
    // in 1024ths. Epoch times up to about ten seconds keep every
    // intermediate in 64 bits.
    let value = d * d * d * 410 * 256 / (1024 * 1024 * 1024 * 1024)
    if positive {
      return maximum + min(value, UInt64.max - maximum)
    }
    return value < maximum ? maximum - value : 0
  }

  /// RFC 9438 W_est(t) in scaled segments; t in nanoseconds, rtt in
  /// nanoseconds. W_est = maximum×beta + alpha × t/RTT segments.
  func friendlyForTest(tNanos: UInt64, rtt: UInt64) -> UInt64 { friendly(tNanos: tNanos, rtt: rtt) }
  private func friendly(tNanos: UInt64, rtt: UInt64) -> UInt64 {
    guard rtt > 0 else { return maximum * Self.beta1024 / 1024 }
    let linear = tNanos / rtt * Self.alpha1024 / 1024 * Self.scale
      + tNanos % rtt * Self.alpha1024 * Self.scale / (1024 * rtt)
    return maximum * Self.beta1024 / 1024 + linear
  }

  /// One acknowledgment of new data covering `acked` whole scaled segments
  /// (scaled by 256), at smoothed RTT `rtt` nanoseconds. Call only when
  /// growth is legal: outside fast recovery, or for data beyond the
  /// recovery point.
  public mutating func acknowledge(scaledAcked acked: UInt64, rtt: UInt64, now: UInt64) {
    guard acked > 0 else { return }
    if window < threshold {
      // RFC 5681 slow start: the window grows by at most one segment per
      // incoming acknowledgment, however much new data it covers.
      let growth = min(acked, Self.scale)
      if window > UInt64.max / 2 - growth {
        window = UInt64.max / 2
      } else {
        window += growth
      }
      return
    }
    if epoch == 0 { epoch = now }
    let t = now >= epoch ? now - epoch : 0
    // Epochs longer than about 30 scaled seconds risk no precision loss
    // worth keeping; the curve above K is already convex-unbounded there.
    // RFC 9438 aims one RTT ahead: the target is where the curve will be
    // when the growth being paced now has happened, which keeps the cnt
    // rate self-limiting instead of oscillating past the curve.
    let ahead = t + rtt
    let tScaled = min(ahead * 1024 / 1_000_000_000, 30 * 1024)
    let target = max(cubic(tScaled), friendly(tNanos: ahead, rtt: max(rtt, 1)))
    // cnt pacing: grow one segment per cnt scaled segments acknowledged,
    // where cnt = window/(target-window). At or below the target there is
    // no growth: the TCP-friendly estimate is already the floor, and Reno
    // linear growth on top of it would diverge above the curve.
    guard target > window else { return }
    let cnt = max(1, window / (target - window))
    remainder += acked
    let step = cnt * Self.scale
    while remainder >= step {
      remainder -= step
      window += Self.scale
    }
  }

  /// One congestion event (loss or ECN mark): fast convergence, threshold
  /// reduction to beta × window, epoch reset.
  public mutating func congestion(now: UInt64) {
    if window < maximum {
      // Fast convergence: remember less of the old maximum.
      maximum = maximum * (1024 + Self.beta1024) / 2048
    } else {
      maximum = window
    }
    threshold = max(window * Self.beta1024 / 1024, 2 * Self.scale)
    window = threshold
    kScaled = Self.scaledK(maximum)
    epoch = 0
    remainder = 0
  }

  /// Test seam: install a remembered maximum and its K as if a congestion
  /// event had happened at a high window, without perturbing the window.
  mutating func installMaximumForTest(_ scaledMaximum: UInt64) {
    maximum = scaledMaximum
    kScaled = Self.scaledK(scaledMaximum)
  }

  /// Retransmission timeout: RFC 5681 drops the window to one segment while
  /// the threshold still follows the congestion-law reduction.
  public mutating func timeout(now: UInt64) {
    congestion(now: now)
    window = Self.scale
  }

  /// Sender left recovery without a further loss: restart the epoch clock
  /// so growth continues from the reduced window.
  public mutating func resume(now: UInt64) {
    if epoch == 0 { epoch = now }
  }
}
