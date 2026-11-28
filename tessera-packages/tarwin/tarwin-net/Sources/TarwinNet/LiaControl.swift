/// Linked Increases (RFC 6356): the coupled congestion control MPTCP
/// runs across its subflows. Only the increase phase couples — slow
/// start, fast retransmit/recovery and the multiplicative decrease stay
/// standard TCP per subflow. All arithmetic is integer per §4.1: alpha
/// is stored scaled by alphaScale, and the scaled form of equation (2)
/// moves rtt_max into the denominator terms per equation (4), keeping
/// every intermediate in UInt64. Round-trip times are nanoseconds —
/// alpha is dimensionless, so any consistent unit is exact.

/// Equation (4): alpha, pre-scaled by alphaScale. The caller supplies
/// per-path effective contributions already — the fast-retransmit and
/// app-limited corrections of §3 are input policy, not this arithmetic.
/// Returns 0 when the input is degenerate (no paths, zero totals).
public func liaAlphaScaled(
  contributions: [(cwnd: UInt64, rtt: UInt64)], scale: UInt64
) -> UInt64 {
  guard let best = contributions.max(by: {
    // cwnd/rtt² compared without division: cross-multiplied.
    $0.cwnd &* $1.rtt &* $1.rtt < $1.cwnd &* $0.rtt &* $0.rtt
  }), best.cwnd > 0, best.rtt > 0 else { return 0 }
  var sum: UInt64 = 0
  var total: UInt64 = 0
  for path in contributions where path.rtt > 0 {
    sum += best.rtt * path.cwnd / path.rtt
    total += path.cwnd
  }
  guard sum > 0, total > 0 else { return 0 }
  // scale * cwnd_total * cwnd_max / sum². The numerator fits UInt64 for
  // any realistic window: 2^9 * 2^24 * 2^24 = 2^57.
  let numerator = scale &* total &* best.cwnd
  let denominator = sum &* sum
  guard denominator > 0 else { return 0 }
  return max(1, numerator / denominator)
}

/// Equation (3): the coupled increase for one acknowledgment, bounded
/// above by what unmodified TCP would do in the same circumstances —
/// the do-no-harm cap. scaledAlpha is the value liaAlphaScaled returns.
/// A zero increase becomes one byte, per the RFC's minimum-increase
/// rule.
public func liaIncrease(
  bytesAcked: UInt64, mss: UInt64, cwnd: UInt64, cwndTotal: UInt64,
  scaledAlpha: UInt64, scale: UInt64
) -> UInt64 {
  guard cwnd > 0, mss > 0, bytesAcked > 0 else { return 0 }
  let tcp = bytesAcked * mss / cwnd
  guard cwndTotal > 0, scaledAlpha > 0 else { return max(1, tcp) }
  let coupled = scaledAlpha * bytesAcked * mss / (scale * cwndTotal)
  return max(1, min(coupled, tcp))
}

/// Per-connection coupled state across the subflows of one MPTCP
/// connection. Owns each subflow's congestion window in bytes and the
/// slow-start/fast-recovery state machine of RFC 5681 that RFC 6356
/// leaves unmodified; the increase path alone is coupled. Alpha
/// recomputes on every congestion event and whenever the composition
/// layer calls recomputeAlpha — the RFC's once-per-RTT cadence is a
/// timer, and timers are composition-owned.
public struct LiaControl {
  public static let alphaScale: UInt64 = 512
  public private(set) var scaledAlpha: UInt64 = LiaControl.alphaScale
  private struct Path {
    var cwnd: UInt64
    var mss: UInt64
    var ssthresh: UInt64 = .max
    var rtt: UInt64 = 1  // one millisecond floor until measured
    var inRecovery = false
    var flightSize: UInt64?
  }
  private var paths: [UInt64: Path] = [:]
  private let initialSegments: UInt64
  public init(initialCwndSegments: UInt64 = 2) {
    initialSegments = initialCwndSegments
  }
  /// Register a subflow. Its window opens at the RFC 5681 initial value.
  public mutating func addSubflow(_ id: UInt64, mss: UInt64) {
    paths[id] = Path(cwnd: initialSegments * mss, mss: mss)
  }
  public mutating func removeSubflow(_ id: UInt64) {
    paths.removeValue(forKey: id)
    recomputeAlpha()
  }
  public func cwnd(_ id: UInt64) -> UInt64? { paths[id]?.cwnd }
  public var subflowCount: Int { paths.count }
  /// RTTs are stored in milliseconds per §4.1's own unit choice —
  /// besides keeping every product in alpha's computation inside
  /// UInt64, the RFC's precision analysis is written for millisecond
  /// granularity. Sub-millisecond paths floor at one.
  public mutating func updateRtt(_ id: UInt64, nanoseconds: UInt64) {
    paths[id]?.rtt = max(1, nanoseconds / 1_000_000)
  }
  /// Report the subflow's in-flight bytes for the app-limited correction
  /// of §3. nil restores the uncorrected contribution.
  public mutating func updateFlightSize(_ id: UInt64, bytes: UInt64?) {
    paths[id]?.flightSize = bytes
  }
  /// The effective per-path contributions: ssthresh substitutes for cwnd
  /// in fast retransmit, and a reported flight size caps either, per §3.
  private func contributions() -> [(cwnd: UInt64, rtt: UInt64)] {
    paths.values.map { path in
      var effective = path.inRecovery ? min(path.cwnd, path.ssthresh) : path.cwnd
      if let flight = path.flightSize { effective = min(effective, flight) }
      return (max(effective, 1), path.rtt)
    }
  }
  /// The cwnd_total of equation (3): the same corrected sum.
  private func cwndTotal() -> UInt64 {
    contributions().reduce(0) { $0 + $1.cwnd }
  }
  /// Recompute alpha from the current path snapshot. Cheap enough to
  /// run per drop and per RTT exactly as §4.1 proposes.
  public mutating func recomputeAlpha() {
    let value = liaAlphaScaled(contributions: contributions(), scale: Self.alphaScale)
    if value > 0 { scaledAlpha = value }
  }
  /// One acknowledgment on a subflow. Slow start grows by min(acked,
  /// mss) per RFC 5681; congestion avoidance grows by the coupled
  /// increase. Returns false for an unknown subflow.
  @discardableResult
  public mutating func acknowledge(_ id: UInt64, bytesAcked: UInt64) -> Bool {
    guard var path = paths[id], bytesAcked > 0, !path.inRecovery else { return false }
    if path.cwnd < path.ssthresh {
      path.cwnd += min(bytesAcked, path.mss)
    } else {
      path.cwnd += liaIncrease(
        bytesAcked: bytesAcked, mss: path.mss, cwnd: path.cwnd,
        cwndTotal: cwndTotal(), scaledAlpha: scaledAlpha, scale: Self.alphaScale)
    }
    paths[id] = path
    return true
  }
  /// Loss on a subflow: the RFC 5681 fast retransmit LIA leaves
  /// unmodified — ssthresh halves and the window inflates by three
  /// segments for recovery entry. The inflated window is exactly why
  /// cwnd_total corrects with ssthresh per RFC 6356 §3. Acknowledgments
  /// during recovery do not grow the window here; the composition layer
  /// ends recovery when the recovery point passes.
  public mutating func congestion(_ id: UInt64) {
    guard var path = paths[id] else { return }
    path.ssthresh = max(2 * path.mss, path.cwnd / 2)
    path.cwnd = path.ssthresh + 3 * path.mss
    path.inRecovery = true
    paths[id] = path
    recomputeAlpha()
  }
  /// Deflate to ssthresh per RFC 5681 recovery completion.
  public mutating func recoveryEnd(_ id: UInt64) {
    guard var path = paths[id], path.inRecovery else { return }
    path.cwnd = path.ssthresh
    path.inRecovery = false
    paths[id] = path
    recomputeAlpha()
  }
  /// Timeout on a subflow: collapse to one segment per RFC 5681.
  public mutating func timeout(_ id: UInt64) {
    guard var path = paths[id] else { return }
    path.ssthresh = max(2 * path.mss, path.cwnd / 2)
    path.cwnd = path.mss
    path.inRecovery = false
    paths[id] = path
    recomputeAlpha()
  }
}
