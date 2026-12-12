import TarwinNetIPv6
/// Prague scalable congestion control for L4S paths, following
/// draft-briscoe-iccrg-prague-congestion-control-04. The connection owns
/// loss detection, round-trip delimiting and ECN feedback decoding (RFC
/// 9768); this type answers how large the congestion window may be, in
/// fixed-point segments scaled by 2^20 — the same ONE_CWND unit as the
/// Linux reference, since performance is sensitive to this precision.
///
/// Units: cwnd and carries count segments × 2^20. alpha is stored upscaled
/// (alpha/g) in 20-bit resolution, so that high-BDP operating points with
/// very small alpha do not round away to zero responsiveness.

private let oneCwnd: Int64 = 1 << 20
private let maxAlpha: Int64 = 1 << 20
/// EWMA gain g = 1/16 (draft §2.3.2 default).
private let ewmaShift: Int64 = 4
/// rtt_virt floor for the public Internet (draft §2.4.4), milliseconds.
private let rttVirtMin: UInt64 = 25
/// Rounds before reduced RTT-dependence engages (draft §2.4.4 default D).
private let rttIndependenceDelay: UInt64 = 500

public struct PragueControl: Equatable {
  public private(set) var cwnd: Int64
  public private(set) var ssthresh: Int64
  /// Upscaled alpha: alpha = upscaledAlpha >> ewmaShift, both in 2^-20 units.
  public private(set) var upscaledAlpha: Int64 = 0
  private var carry: Int64 = 0
  /// Round-trip delimiting state: bytes acked and CE-marked in the current
  /// round feed the per-round EWMA update.
  private var roundAcked: Int64 = 0
  private var roundCe: Int64 = 0
  internal var rounds: UInt64 = 0
  /// Congestion-window-reduced: further decreases suppressed this round.
  public private(set) var cwr = false
  /// True once any CE feedback has arrived; alpha initializes to maximum
  /// on first feedback so the first response is full strength.
  private var seenCe = false

  public init(initialCwndSegments: Int64 = 10) {
    cwnd = initialCwndSegments * oneCwnd
    ssthresh = Int64.max / 2
  }

  public var cwndSegmentsX1024: Int { Int((cwnd * 1024) / oneCwnd) }

  /// One acknowledgment. `ackedBytes` counts newly acked or sacked bytes,
  /// `ceBytes` the subset newly reported CE-marked (ece_delta × SMSS units
  /// — the caller converts AccECN packet deltas to bytes), `srtt` in
  /// milliseconds, `roundEnd` true when the ack completes a round trip of
  /// sequence space. mss in bytes.
  public mutating func onAck(
    ackedBytes: Int64, ceBytes: Int64, mss: Int64, srtt: UInt64, roundEnd: Bool
  ) {
    roundAcked += ackedBytes
    roundCe += ceBytes
    // §2.4.2: multiplicative decrease once per round, on CE feedback.
    if ceBytes > 0 {
      if !seenCe {
        seenCe = true
        upscaledAlpha = maxAlpha << ewmaShift  // alpha = 1
      }
      if !cwr {
        cwr = true
        // reduction = alpha×cwnd/2 in fixed point; cwnd already carries
        // the ONE_CWND scale. The +maxAlpha term compensates integer
        // division rounding, as in the Linux reference. Fractional
        // remainders carry into later reductions.
        let alpha = upscaledAlpha >> ewmaShift
        let reduction = (alpha * cwnd + maxAlpha) / maxAlpha / 2
        carry -= reduction
        if carry <= -oneCwnd {
          carry += oneCwnd
          cwnd = max(cwnd - oneCwnd, oneCwnd)
          ssthresh = cwnd
        }
      }
    }
    // §2.4.3: additive increase continues irrespective of CWR, but only
    // on bytes acked without ECN feedback. ai_per_rtt is one SMSS except
    // under reduced RTT-dependence, where the 1/M² scaling applies.
    let clean = ackedBytes - ceBytes
    if clean > 0, cwnd > 0, mss > 0 {
      // cwnd += (acked_sacked − ece_delta) × ai_per_rtt / cwnd, in
      // fixed-point segments: ai_per_rtt is one segment per virtual RTT.
      var numerator = (clean * oneCwnd / mss) * oneCwnd
      if rounds >= rttIndependenceDelay, srtt > 0, srtt < rttVirtMin {
        // M = rtt_virt/srtt; increase scales by 1/M².
        let ratioSq = (rttVirtMin * rttVirtMin) / (srtt * srtt)
        numerator /= Int64(max(ratioSq, 1))
      }
      cwnd += numerator / cwnd
    }
    if roundEnd {
      // §2.3.2: per-rtt_virt EWMA update, upscaled form.
      if roundAcked > 0 {
        let frac = (roundCe * maxAlpha) / roundAcked
        upscaledAlpha += frac - (upscaledAlpha >> ewmaShift)
      }
      roundAcked = 0
      roundCe = 0
      rounds += 1
      cwr = false
    }
  }

  /// Loss response must stay Reno-friendly (RFC 9331): halve the window
  /// once per round, same suppression discipline as CE.
  public mutating func onLoss() {
    guard !cwr else { return }
    cwr = true
    cwnd = max(cwnd / 2, 2 * oneCwnd)
    ssthresh = cwnd
  }

  /// Timeout collapses the window to one segment.
  public mutating func onTimeout() {
    cwnd = oneCwnd
    ssthresh = max(cwnd, 2 * oneCwnd)
    cwr = false
    carry = 0
  }
}
