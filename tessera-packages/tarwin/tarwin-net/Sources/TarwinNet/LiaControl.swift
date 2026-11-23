/// Linked Increases (RFC 6356): the coupled congestion control MPTCP
/// runs across its subflows. Only the increase phase couples — slow
/// start, fast retransmit/recovery and the multiplicative decrease stay
/// standard TCP per subflow. All arithmetic is integer per §4.1: alpha
/// is stored scaled by alphaScale, and the scaled form of equation (2)
/// moves rtt_max into the denominator terms per equation (4), keeping
/// every intermediate in UInt64. Round-trip times are nanoseconds —
/// alpha is dimensionless, so any consistent unit is exact.

/// Equation (4): alpha, pre-scaled by alphaScale, over `count` paths whose
/// effective contributions `contribution` reports by index. The caller
/// supplies effective contributions already — the fast-retransmit and
/// app-limited corrections of §3 are input policy, not this arithmetic.
/// Returns 0 when the input is degenerate (no paths, zero totals).
public func liaAlphaScaled(
  count: Int, scale: UInt64, contribution: (Int) -> (cwnd: UInt64, rtt: UInt64)
) -> UInt64 {
  guard count > 0 else { return 0 }
  var best = contribution(0)
  var index = 1
  while index < count {
    let path = contribution(index)
    // cwnd/rtt² compared without division: cross-multiplied.
    if best.cwnd &* path.rtt &* path.rtt < path.cwnd &* best.rtt &* best.rtt { best = path }
    index += 1
  }
  guard best.cwnd > 0, best.rtt > 0 else { return 0 }
  var sum: UInt64 = 0
  var total: UInt64 = 0
  index = 0
  while index < count {
    let path = contribution(index)
    if path.rtt > 0 {
      sum += best.rtt * path.cwnd / path.rtt
      total += path.cwnd
    }
    index += 1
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

/// One subflow's congestion state inside a coupled connection.
public struct LiaPath {
  var id: UInt64 = 0
  var cwnd: UInt64 = 0
  var mss: UInt64 = 0
  var ssthresh: UInt64 = .max
  var rtt: UInt64 = 1  // one millisecond floor until measured
  var inRecovery = false
  var flightLimited = false
  var flightSize: UInt64 = 0

  public init() {}

  /// What this path contributes to alpha and cwnd_total: ssthresh
  /// substitutes for cwnd in fast retransmit, and a reported flight size
  /// caps either, per §3.
  var contribution: (cwnd: UInt64, rtt: UInt64) {
    var effective = inRecovery ? min(cwnd, ssthresh) : cwnd
    if flightLimited { effective = min(effective, flightSize) }
    return (max(effective, 1), rtt)
  }
}

/// Per-connection coupled state across the subflows of one MPTCP
/// connection. Owns each subflow's congestion window in bytes and the
/// slow-start/fast-recovery state machine of RFC 5681 that RFC 6356
/// leaves unmodified; the increase path alone is coupled. Alpha
/// recomputes on every congestion event and whenever the composition
/// layer calls recomputeAlpha — the RFC's once-per-RTT cadence is a
/// timer, and timers are composition-owned.
///
/// Allocation-free (decision NET-036): the paths live in storage the
/// owner supplies and passes to every operation, its first `subflowCount`
/// elements being this connection's subflows. Adding a subflow to full
/// storage is refused; the owner copies those elements into larger
/// storage and adds again. A connection has a handful of subflows, so a
/// subflow is found by walking them.
public struct LiaCoupling {
  public static var alphaScale: UInt64 { 512 }
  public private(set) var scaledAlpha: UInt64 = 512
  public private(set) var subflowCount = 0
  private let initialSegments: UInt64

  public init(initialCwndSegments: UInt64 = 2) {
    initialSegments = initialCwndSegments
  }

  private func index(_ id: UInt64, _ paths: UnsafeMutableBufferPointer<LiaPath>) -> Int? {
    precondition(subflowCount <= paths.count, "coupled paths are not this connection's storage")
    var index = 0
    while index < subflowCount {
      if paths[index].id == id { return index }
      index += 1
    }
    return nil
  }

  /// Register a subflow, or register it anew when it is known. Its window
  /// opens at the RFC 5681 initial value. False, changing nothing, when
  /// the subflow is new and `paths` is full.
  public mutating func addSubflow(
    _ id: UInt64, mss: UInt64, in paths: UnsafeMutableBufferPointer<LiaPath>
  ) -> Bool {
    var path = LiaPath()
    path.id = id
    path.cwnd = initialSegments * mss
    path.mss = mss
    if let known = index(id, paths) {
      paths[known] = path
      return true
    }
    guard subflowCount < paths.count else { return false }
    paths[subflowCount] = path
    subflowCount += 1
    return true
  }

  public mutating func removeSubflow(_ id: UInt64, in paths: UnsafeMutableBufferPointer<LiaPath>) {
    if let known = index(id, paths) {
      subflowCount -= 1
      paths[known] = paths[subflowCount]
    }
    recomputeAlpha(in: paths)
  }

  public func cwnd(_ id: UInt64, in paths: UnsafeMutableBufferPointer<LiaPath>) -> UInt64? {
    guard let known = index(id, paths) else { return nil }
    return paths[known].cwnd
  }

  /// RTTs are stored in milliseconds per §4.1's own unit choice —
  /// besides keeping every product in alpha's computation inside
  /// UInt64, the RFC's precision analysis is written for millisecond
  /// granularity. Sub-millisecond paths floor at one.
  public func updateRtt(
    _ id: UInt64, nanoseconds: UInt64, in paths: UnsafeMutableBufferPointer<LiaPath>
  ) {
    if let known = index(id, paths) { paths[known].rtt = max(1, nanoseconds / 1_000_000) }
  }

  /// Report the subflow's in-flight bytes for the app-limited correction
  /// of §3. nil restores the uncorrected contribution.
  public func updateFlightSize(
    _ id: UInt64, bytes: UInt64?, in paths: UnsafeMutableBufferPointer<LiaPath>
  ) {
    guard let known = index(id, paths) else { return }
    paths[known].flightLimited = bytes != nil
    paths[known].flightSize = bytes ?? 0
  }

  /// The cwnd_total of equation (3): the sum of the corrected contributions.
  private func cwndTotal(_ paths: UnsafeMutableBufferPointer<LiaPath>) -> UInt64 {
    var total: UInt64 = 0
    var index = 0
    while index < subflowCount {
      total += paths[index].contribution.cwnd
      index += 1
    }
    return total
  }

  /// Recompute alpha from the current path snapshot. Cheap enough to
  /// run per drop and per RTT exactly as §4.1 proposes.
  public mutating func recomputeAlpha(in paths: UnsafeMutableBufferPointer<LiaPath>) {
    precondition(subflowCount <= paths.count, "coupled paths are not this connection's storage")
    let value = liaAlphaScaled(count: subflowCount, scale: Self.alphaScale) {
      paths[$0].contribution
    }
    if value > 0 { scaledAlpha = value }
  }

  /// One acknowledgment on a subflow. Slow start grows by min(acked,
  /// mss) per RFC 5681; congestion avoidance grows by the coupled
  /// increase. Returns false for an unknown subflow.
  public func acknowledge(
    _ id: UInt64, bytesAcked: UInt64, in paths: UnsafeMutableBufferPointer<LiaPath>
  ) -> Bool {
    guard let known = index(id, paths), bytesAcked > 0, !paths[known].inRecovery else {
      return false
    }
    let path = paths[known]
    if path.cwnd < path.ssthresh {
      paths[known].cwnd += min(bytesAcked, path.mss)
    } else {
      paths[known].cwnd += liaIncrease(
        bytesAcked: bytesAcked, mss: path.mss, cwnd: path.cwnd,
        cwndTotal: cwndTotal(paths), scaledAlpha: scaledAlpha, scale: Self.alphaScale)
    }
    return true
  }

  /// Loss on a subflow: the RFC 5681 fast retransmit LIA leaves
  /// unmodified — ssthresh halves and the window inflates by three
  /// segments for recovery entry. The inflated window is exactly why
  /// cwnd_total corrects with ssthresh per RFC 6356 §3. Acknowledgments
  /// during recovery do not grow the window here; the composition layer
  /// ends recovery when the recovery point passes.
  public mutating func congestion(_ id: UInt64, in paths: UnsafeMutableBufferPointer<LiaPath>) {
    guard let known = index(id, paths) else { return }
    let path = paths[known]
    paths[known].ssthresh = max(2 * path.mss, path.cwnd / 2)
    paths[known].cwnd = paths[known].ssthresh + 3 * path.mss
    paths[known].inRecovery = true
    recomputeAlpha(in: paths)
  }

  /// Deflate to ssthresh per RFC 5681 recovery completion.
  public mutating func recoveryEnd(_ id: UInt64, in paths: UnsafeMutableBufferPointer<LiaPath>) {
    guard let known = index(id, paths), paths[known].inRecovery else { return }
    paths[known].cwnd = paths[known].ssthresh
    paths[known].inRecovery = false
    recomputeAlpha(in: paths)
  }

  /// Timeout on a subflow: collapse to one segment per RFC 5681.
  public mutating func timeout(_ id: UInt64, in paths: UnsafeMutableBufferPointer<LiaPath>) {
    guard let known = index(id, paths) else { return }
    let path = paths[known]
    paths[known].ssthresh = max(2 * path.mss, path.cwnd / 2)
    paths[known].cwnd = path.mss
    paths[known].inRecovery = false
    recomputeAlpha(in: paths)
  }
}
