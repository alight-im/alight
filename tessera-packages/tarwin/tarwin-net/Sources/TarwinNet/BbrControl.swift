import TarwinNetIPv6
/// BBRv3 congestion control model in nanosecond time and integer fixed
/// point, following draft-cardwell-ccwg-bbr. The connection owns pacing
/// enforcement, loss detection and retransmission; this type answers how
/// fast the connection may pace, how much may be in flight, and which
/// state-machine phase the model is in. Inputs arrive as per-acknowledgment
/// rate samples computed by the transport from per-flight delivery stamps.
///
/// Rates are bytes per second scaled by 1024. Bytes in flight and BDP
/// products are exact byte counts. Round trips are counted in the
/// transport's acknowledgment stream, not by wall clock.
public struct BbrControl: Equatable {
  public enum Phase: UInt8, Equatable {
    case startup, drain, probeBandwidth, probeRtt
  }
  /// One acknowledgment's measurement, computed by the transport.
  public struct Sample: Equatable {
    /// Bandwidth this acknowledgment implies: bytes the acknowledged flight
    /// covered of the delivery total divided by the time its delivery stamp
    /// spanned, scaled by 1024. Zero carries no information.
    public var scaledBandwidth: UInt64
    /// Newly delivered bytes, including SACKed and cumulatively acked.
    public var deliveredBytes: UInt64
    /// Bytes newly proven lost by this acknowledgment.
    public var lostBytes: UInt64
    /// The connection's bytes in flight just after the acknowledgment.
    public var inflightBytes: UInt64
    /// Smoothed RTT sample for this acknowledgment, nanoseconds.
    public var rtt: UInt64
    /// The send that was acked began inside an application-limited bubble:
    /// the sample is a valid floor but never raises the bandwidth estimate.
    public var appLimited: Bool
    /// Monotonic time of the acknowledgment, nanoseconds.
    public var now: UInt64
    public init(
      scaledBandwidth: UInt64, deliveredBytes: UInt64, lostBytes: UInt64,
      inflightBytes: UInt64, rtt: UInt64, appLimited: Bool, now: UInt64
    ) {
      self.scaledBandwidth = scaledBandwidth
      self.deliveredBytes = deliveredBytes
      self.lostBytes = lostBytes
      self.inflightBytes = inflightBytes
      self.rtt = rtt
      self.appLimited = appLimited
      self.now = now
    }
  }

  /// Fixed-point unit for rates and gains.
  public static let scale: UInt64 = 1024
  // v3 gains in 1024ths: startup pacing 2.77×, startup cwnd 2×, drain is
  // the exact reciprocal of startup pacing, probe-up 1.25×, probe-down
  // 0.75×, cruise 1×. ProbeBW cwnd gain is 2× so the cwnd never binds the
  // bandwidth probe.
  private static let startupPacing: UInt64 = 2836
  private static let startupCwnd: UInt64 = 2048
  private static let drainPacing: UInt64 = 1024 * 1024 / 2836
  private static let probeUp: UInt64 = 1280
  private static let probeDown: UInt64 = 768
  private static let cruise: UInt64 = 1024
  private static let probeCwnd: UInt64 = 2048
  /// Loss response: the inflight cap remembers the worst recent loss
  /// inflight reduced to beta = 0.7, and inflight_lo degrades one step
  /// further toward 0.3 on persistent loss.
  private static let beta1024: UInt64 = 717
  private static let minRttWindow: UInt64 = 10_000_000_000
  private static let probeRttDuration: UInt64 = 200_000_000
  private static let probeRttCwndBytes: UInt64 = 4

  public private(set) var phase: Phase = .startup
  /// Maximum bandwidth filter: scaled bytes/second, windowed over rounds.
  private var maxBandwidth: UInt64 = 0
  /// Round stamp of the last max-bandwidth sample; after ten rounds without
  // a sample at or above the filter, the filter decays to the newest sample.
  private var maxBandwidthRound: UInt64 = 0
  /// Minimum RTT filter in nanoseconds and when it was last refreshed.
  private var minRtt: UInt64 = .max
  private var minRttStamp: UInt64 = 0
  /// Round-trip counter: advances when the transport reports the end of a
  /// round, tracked here as cumulative rounds for filter aging.
  public private(set) var rounds: UInt64 = 0
  /// Startup pipe-full estimation: the best bandwidth seen in the current
  // round and how many rounds have passed without 25% growth.
  private var fullBandwidth: UInt64 = 0
  private var fullBandwidthRounds: UInt64 = 0
  /// ProbeBW cycle position: 0 is probe-up, 1 is probe-down, 2-7 cruise.
  private var cycleIndex: Int = 0
  /// ProbeRTT exit time: the earliest the phase may end.
  private var probeRttDeadline: UInt64 = 0
  private var probeRttRoundDone = false
  /// Loss-shaped inflight caps in bytes; max means never set.
  private var inflightHi: UInt64 = .max
  private var inflightLo: UInt64 = .max
  /// Bytes per second × 1024 the connection may pace at right now.
  public private(set) var pacingRate: UInt64 = 0
  /// Segment size in bytes, supplied at setup: cwnd arithmetic is in bytes,
  /// and the floor is one segment.
  private let mss: UInt64
  public init?(mss: Int) {
    guard (1...65535).contains(mss) else { return nil }
    self.mss = UInt64(mss)
  }

  /// Bytes in flight the model targets at bandwidth `bw` (scaled) and RTT
  /// `rtt`: the bandwidth-delay product in bytes.
  private static func bdp(scaledBandwidth bw: UInt64, rtt: UInt64) -> UInt64 {
    // bw × rtt / scale / 10^9 in exact integers; overflow headroom spans
    // 400 Gbit/s at one second RTT in 64 bits.
    (bw / Self.scale) * rtt / 1_000_000_000
      + (bw % Self.scale) * rtt / (Self.scale * 1_000_000_000)
  }

  /// ProbeBW gain cycle: one round of probe-up per seven of cruise after
  /// the drain probe-down.
  private static let cycle: InlineArray<8, UInt64> = [
    probeUp, probeDown, cruise, cruise, cruise, cruise, cruise, cruise,
  ]

  private var pacingGain: UInt64 {
    switch phase {
    case .startup: return Self.startupPacing
    case .drain: return Self.drainPacing
    case .probeBandwidth: return Self.cycle[cycleIndex]
    case .probeRtt: return Self.cruise
    }
  }
  private var cwndGain: UInt64 {
    phase == .startup ? Self.startupCwnd : Self.probeCwnd
  }

  /// Current congestion window in bytes: gain × BDP, loss-capped, floored
  /// at one segment, collapsed to four segments in ProbeRTT.
  public var congestionBytes: Int {
    let bdp = Self.bdp(scaledBandwidth: maxBandwidth, rtt: minRtt == .max ? 1_000_000 : minRtt)
    var target = bdp * cwndGain / Self.scale
    target = min(target, inflightHi)
    if phase == .probeRtt { target = min(target, Self.probeRttCwndBytes * mss) }
    target = min(target, inflightLo)
    return max(Int(mss), Int(min(target, UInt64(Int.max))))
  }

  /// End of a round trip in the acknowledgment stream: the transport calls
  /// this when an acknowledgment arrives for data sent after the current
  /// round began. Filter aging and ProbeBW cycling key off rounds.
  public mutating func endRound(now: UInt64) {
    rounds &+= 1
    if phase == .startup {
      // Full pipe: the bandwidth estimate grew less than 25% over three
      // consecutive rounds, so startup's doubling no longer fills the pipe.
      if maxBandwidth >= fullBandwidth + fullBandwidth / 4, maxBandwidth > 0 {
        fullBandwidth = maxBandwidth
        fullBandwidthRounds = 0
      } else {
        fullBandwidthRounds &+= 1
        if fullBandwidthRounds >= 3 { phase = .drain }
      }
    }
    if phase == .probeBandwidth {
      cycleIndex = (cycleIndex + 1) % Self.cycle.count
    }
    if phase == .probeRtt, now >= probeRttDeadline, probeRttRoundDone {
      phase = fullBandwidth > 0 ? .probeBandwidth : .startup
      cycleIndex = 0
    }
    if phase == .probeRtt { probeRttRoundDone = true }
    // Max-bandwidth filter: samples older than ten rounds expire, so the
    // estimate decays toward whatever the path sustains now.
    if rounds &- maxBandwidthRound >= 10 {
      maxBandwidth = 0
      maxBandwidthRound = rounds
    }
  }

  /// Application limitation is a property of each sample, decided at send
  /// time: the transport stamps every flight with the delivery counter and
  /// the app-limited watermark, and marks the rate sample when the
  /// acknowledged flight was sent inside a bubble.

  /// One acknowledgment's measurement. Updates the bandwidth and RTT
  /// filters, feeds loss adaptation, advances the state machine, and
  /// recomputes pacing rate and window targets.
  public mutating func acknowledge(_ s: Sample) {
    if s.rtt > 0, s.rtt < minRtt {
      minRtt = s.rtt
      minRttStamp = s.now
    }
    // ProbeRTT entry: the minimum-RTT filter is ten seconds stale, so the
    // pipe must drain to re-measure the path's propagation delay.
    if phase != .probeRtt, minRtt != .max,
      s.now >= minRttStamp &+ Self.minRttWindow
    {
      phase = .probeRtt
      probeRttDeadline = s.now + Self.probeRttDuration
      probeRttRoundDone = false
    }
    if s.scaledBandwidth > 0 {
      // The windowed maximum accepts any non-limited sample, and accepts a
      // limited one only when it raises the filter: a bubble-bounded sample
      // is evidence the path sustains at least that rate, never evidence of
      // a ceiling.
      let expired = rounds &- maxBandwidthRound >= 10
      if s.scaledBandwidth >= maxBandwidth || (!s.appLimited && expired) {
        maxBandwidth = s.scaledBandwidth
        maxBandwidthRound = rounds
      }
    }
    // Loss adaptation: each congestion signal shapes the inflight ceiling
    // down to beta of what was in flight; persistent loss walks inflightLo
    // down toward a third of that.
    if s.lostBytes > 0 {
      inflightHi = min(inflightHi, max(mss, s.inflightBytes * Self.beta1024 / 1024))
      if phase == .probeBandwidth {
        inflightLo = min(inflightLo, max(mss, inflightHi * Self.beta1024 / 1024))
      }
    } else if inflightHi != .max, s.inflightBytes >= inflightHi {
      // Sustained operation at the cap without loss relaxes it.
      inflightHi = .max
    }
    switch phase {
    case .startup:
      break
    case .drain:
      // Drain ends when inflight fits the measured BDP: the startup queue
      // has left the network.
      let bdp = Self.bdp(scaledBandwidth: maxBandwidth, rtt: minRtt == .max ? 1_000_000 : minRtt)
      if s.inflightBytes <= max(mss, bdp) {
        phase = .probeBandwidth
        cycleIndex = 0
      }
    case .probeBandwidth, .probeRtt:
      break
    }
    pacingRate = maxBandwidth * pacingGain / Self.scale
  }

  /// One retransmission timeout: the model treats it as a severe loss
  /// signal, collapsing the inflight ceiling to one segment. Bandwidth and
  /// RTT filters survive; the path did not change because the sender broke.
  public mutating func timeout(inflight: UInt64) {
    inflightHi = max(mss, min(inflightHi == .max ? inflight : inflightHi, mss))
    inflightLo = inflightHi
  }

  /// Exposed for tests and diagnostics: current filter contents.
  public var scaledBandwidth: UInt64 { maxBandwidth }
  public var minimumRtt: UInt64 { minRtt }
}
