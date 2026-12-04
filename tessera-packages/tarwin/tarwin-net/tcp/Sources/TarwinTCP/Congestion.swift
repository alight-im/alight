/// The congestion-control inputs every TCP control law consumes for one
/// acknowledgment. Times are nanoseconds unless a type documents otherwise;
/// rates are bytes per second scaled by 1024. The transport computes the
/// delivery-rate sample because only it knows flight boundaries and
/// application-limited bubbles.
public struct TcpCongestionAck: Equatable, Sendable {
  public var scaledBandwidth: UInt64
  public var deliveredBytes: UInt64
  public var lostBytes: UInt64
  public var inflightBytes: UInt64
  public var roundTripTime: UInt64
  public var applicationLimited: Bool
  public var ceMarkedBytes: UInt64
  public var roundEnded: Bool
  public var now: UInt64

  public init(
    scaledBandwidth: UInt64 = 0, deliveredBytes: UInt64 = 0, lostBytes: UInt64 = 0,
    inflightBytes: UInt64 = 0, roundTripTime: UInt64 = 0, applicationLimited: Bool = false,
    ceMarkedBytes: UInt64 = 0, roundEnded: Bool = false, now: UInt64 = 0
  ) {
    self.scaledBandwidth = scaledBandwidth
    self.deliveredBytes = deliveredBytes
    self.lostBytes = lostBytes
    self.inflightBytes = inflightBytes
    self.roundTripTime = roundTripTime
    self.applicationLimited = applicationLimited
    self.ceMarkedBytes = ceMarkedBytes
    self.roundEnded = roundEnded
    self.now = now
  }
}

/// BBRv3 in integer fixed point. The model here owns the control law only:
/// the transport owns loss detection, retransmission and pacing enforcement.
/// This separation is deliberate; every input is an exact measurement from
/// the acknowledgment stream rather than a second source of packet truth.
///
/// Rates are bytes/second scaled by 1024. Times are nanoseconds. Windows
/// and BDPs are bytes. ProbeBW uses the v3 refill/up/down/cruise cycle:
/// refill re-establishes the pipe before a bounded probe-up round, down
/// drains the probe queue, and cruise spends the bandwidth the path proved.
public struct BbrControl: Equatable, Sendable {
  public enum Phase: UInt8, Equatable, Sendable {
    case startup, drain, probeBandwidth, probeRoundTripTime
  }
  public enum ProbePhase: UInt8, Equatable, Sendable {
    case refill, up, down, cruise
  }

  public static let scale: UInt64 = 1024
  // 2.77 in 1024ths. Drain is the exact inverse. Probe-up/down and cwnd
  // gains are the BBRv3 model constants.
  private static let startupPacingGain: UInt64 = 2836
  private static let startupCongestionGain: UInt64 = 2048
  private static let drainPacingGain: UInt64 = 1024 * 1024 / 2836
  private static let probeUpGain: UInt64 = 1280
  // BBRv3's down phase paces at 0.9, not BBRv1's 0.75; down is a
  // queue-draining pause of roughly one eighth of the cycle, not a hard
  // undershoot.
  private static let probeDownGain: UInt64 = 922
  private static let unityGain: UInt64 = 1024
  private static let probeCongestionGain: UInt64 = 2048
  private static let probeUpCongestionGain: UInt64 = 2304
  private static let cruiseHeadroomNumerator: UInt64 = 870
  private static let cruiseHeadroomDenominator: UInt64 = 1024
  // Loss-response beta 0.7 in 1024ths. Persistent loss walks inflight_lo
  // down one beta step at a time; clean operation at the cap releases it.
  private static let beta: UInt64 = 717
  private static let maximumFilterRounds: UInt64 = 10
  private static let minimumRttWindow: UInt64 = 10_000_000_000
  private static let probeRttDuration: UInt64 = 200_000_000
  private static let probeRttSegments: UInt64 = 4

  public private(set) var phase: Phase = .startup
  public private(set) var probePhase: ProbePhase = .refill
  private var maximumBandwidth: UInt64 = 0
  private var maximumBandwidthRound: UInt64 = 0
  /// BBR.bw_lo, the short-term bandwidth floor. UInt64.max is the model's
  /// infinity: no loss-derived constraint has been established.
  private var bandwidthFloor: UInt64 = .max
  private var minimumRtt: UInt64 = .max
  private var minimumRttStamp: UInt64 = 0
  public private(set) var rounds: UInt64 = 0
  private var fullBandwidth: UInt64 = 0
  private var fullBandwidthRounds: UInt64 = 0
  /// Canonical ProbeBW cycle position: 0 refill, 1 up, 2 down and 3...7
  /// cruise. This is exactly one eight-round cycle, not a four-state loop
  /// that spends only one round cruising.
  private var probeCycleIndex = 0
  private var probeRttDeadline: UInt64 = 0
  private var probeRttRoundDone = false
  private var inflightHigh: UInt64 = .max
  private var inflightLow: UInt64 = .max
  private var lossInRound = false
  /// Bytes/second × 1024. Zero before the first usable delivery sample.
  public private(set) var pacingRate: UInt64 = 0
  private let maximumSegmentSize: UInt64

  public init?(maximumSegmentSize: Int) {
    guard (1...65_535).contains(maximumSegmentSize) else { return nil }
    self.maximumSegmentSize = UInt64(maximumSegmentSize)
  }

  /// The measured bandwidth-delay product. When no minimum RTT exists yet
  /// a one-millisecond conservative propagation estimate is used so the
  /// initial window is finite rather than unbounded.
  public var bandwidthDelayProduct: UInt64 {
    Self.bdp(
      scaledBandwidth: maximumBandwidth,
      roundTripTime: minimumRtt == .max ? 1_000_000 : minimumRtt)
  }

  private static func bdp(scaledBandwidth: UInt64, roundTripTime: UInt64) -> UInt64 {
    // Split the fixed-point multiplication so 100+ Gbit/s at second-scale
    // RTTs remains exact in UInt64.
    (scaledBandwidth / scale) * roundTripTime / 1_000_000_000
      + (scaledBandwidth % scale) * roundTripTime / (scale * 1_000_000_000)
  }

  private var pacingGain: UInt64 {
    switch phase {
    case .startup:
      return Self.startupPacingGain
    case .drain:
      return Self.drainPacingGain
    case .probeRoundTripTime:
      return Self.unityGain
    case .probeBandwidth:
      switch probePhase {
      case .up: return Self.probeUpGain
      case .down: return Self.probeDownGain
      case .refill, .cruise: return Self.unityGain
      }
    }
  }

  private var congestionGain: UInt64 {
    if phase == .startup { return Self.startupCongestionGain }
    if phase == .probeBandwidth, probePhase == .up { return Self.probeUpCongestionGain }
    return Self.probeCongestionGain
  }

  private mutating func setProbeCycle(_ index: Int) {
    probeCycleIndex = index
    switch index {
    case 0:
      probePhase = .refill
      // Entering refill is the exact point where BBRv3 discards the
      // conservative short-term lower bounds and probes the long-term path
      // capacity again.
      bandwidthFloor = .max
      inflightLow = .max
    case 1: probePhase = .up
    case 2: probePhase = .down
    default: probePhase = .cruise
    }
  }

  /// Current congestion window in bytes: gain × BDP, bounded by the
  /// loss-shaped inflight ceilings, floored at one segment, and collapsed
  /// to four segments while ProbeRTT drains the pipe.
  public var congestionBytes: Int {
    var target = bandwidthDelayProduct * congestionGain / Self.scale
    var volumeCap = inflightHigh
    if (phase == .probeBandwidth && probePhase == .cruise) || phase == .probeRoundTripTime,
      inflightHigh != .max
    {
      // Cruise and ProbeRTT deliberately leave headroom beneath the
      // long-term volume ceiling so other traffic can use the bottleneck.
      volumeCap = max(maximumSegmentSize, inflightHigh * Self.cruiseHeadroomNumerator / Self.cruiseHeadroomDenominator)
    }
    target = min(target, volumeCap)
    if phase == .probeRoundTripTime {
      target = min(target, Self.probeRttSegments * maximumSegmentSize)
    }
    target = min(target, inflightLow)
    return max(Int(maximumSegmentSize), Int(min(target, UInt64(Int.max))))
  }

  /// Current bandwidth estimate in scaled bytes/second.
  public var scaledBandwidth: UInt64 {
    min(maximumBandwidth, bandwidthFloor)
  }
  public var minimumRoundTripTime: UInt64 { minimumRtt }

  /// Advance one round trip of the acknowledgment stream. Startup pipe-full
  /// estimation, the ProbeBW cycle, ProbeRTT exit and the windowed max
  /// filter are all round-based rather than wall-clock scans.
  public mutating func endRound(now: UInt64) {
    rounds &+= 1
    if phase == .startup {
      if maximumBandwidth >= fullBandwidth + fullBandwidth / 4, maximumBandwidth > 0 {
        fullBandwidth = maximumBandwidth
        fullBandwidthRounds = 0
      } else {
        fullBandwidthRounds &+= 1
        if fullBandwidthRounds >= 3 { phase = .drain }
      }
    }

    if phase == .probeBandwidth {
      setProbeCycle((probeCycleIndex + 1) % 8)
    }

    if phase == .probeRoundTripTime {
      if now >= probeRttDeadline, probeRttRoundDone {
        phase = fullBandwidth > 0 ? .probeBandwidth : .startup
        setProbeCycle(0)
      } else {
        probeRttRoundDone = true
      }
    }

    if rounds &- maximumBandwidthRound >= Self.maximumFilterRounds {
      maximumBandwidth = 0
      maximumBandwidthRound = rounds
    }
    lossInRound = false
  }

  /// Consume one acknowledgment measurement. A limited sample may raise
  /// the bandwidth filter but never lowers it on the strength of a bubble;
  /// loss shapes both the byte-inflight ceilings and the bandwidth floor.
  public mutating func acknowledge(_ sample: TcpCongestionAck) {
    if sample.roundTripTime > 0, sample.roundTripTime <= minimumRtt {
      minimumRtt = sample.roundTripTime
      minimumRttStamp = sample.now
    }

    if phase != .probeRoundTripTime, minimumRtt != .max,
      sample.now >= minimumRttStamp &+ Self.minimumRttWindow
    {
      phase = .probeRoundTripTime
      probeRttDeadline = sample.now + Self.probeRttDuration
      probeRttRoundDone = false
    }

    if sample.scaledBandwidth > 0 {
      let expired = rounds &- maximumBandwidthRound >= Self.maximumFilterRounds
      if sample.scaledBandwidth >= maximumBandwidth || (!sample.applicationLimited && expired) {
        maximumBandwidth = sample.scaledBandwidth
        maximumBandwidthRound = rounds
      }
    }

    if sample.lostBytes > 0 {
      let reduced = max(
        maximumSegmentSize, sample.inflightBytes * Self.beta / Self.scale)
      inflightHigh = min(inflightHigh, reduced)
      // Lower bounds adapt once per lossy round, not once per ACK. The
      // first episode initializes infinity to the current long-term model;
      // the adaptation itself is max(latest delivery, beta × old bound).
      if !lossInRound, phase != .probeBandwidth {
        if bandwidthFloor == .max { bandwidthFloor = maximumBandwidth }
        if inflightLow == .max { inflightLow = max(maximumSegmentSize, sample.inflightBytes) }
        bandwidthFloor = max(
          maximumSegmentSize,
          max(sample.scaledBandwidth, bandwidthFloor * Self.beta / Self.scale))
        inflightLow = max(
          maximumSegmentSize,
          max(sample.deliveredBytes, inflightLow * Self.beta / Self.scale))
        lossInRound = true
      }
    } else if inflightHigh != .max, sample.inflightBytes >= inflightHigh {
      inflightHigh = .max
    }

    switch phase {
    case .startup:
      break
    case .drain:
      // Drain ends once inflight fits one BDP: the queue startup created
      // has left the network.
      if sample.inflightBytes <= max(maximumSegmentSize, bandwidthDelayProduct) {
        phase = .probeBandwidth
        setProbeCycle(0)
      }
    case .probeBandwidth:
      // Down has done its work once inflight is inside the measured BDP;
      // waiting longer only needlessly gives up utilization.
      if probePhase == .down,
        sample.inflightBytes <= max(maximumSegmentSize, bandwidthDelayProduct)
      {
        setProbeCycle(3)
      }
    case .probeRoundTripTime:
      break
    }

    let effectiveBandwidth = min(maximumBandwidth, bandwidthFloor)
    pacingRate = effectiveBandwidth * pacingGain / Self.scale
  }

  /// A retransmission timeout is a severe loss signal. Measurement filters
  /// survive because the path did not change merely because retransmission
  /// state collapsed; the inflight ceiling does not.
  public mutating func timeout(inflightBytes: UInt64) {
    let collapsed = max(maximumSegmentSize, min(inflightBytes, maximumSegmentSize))
    inflightHigh = min(inflightHigh, collapsed)
    inflightLow = inflightHigh
  }
}

/// RFC 9438 CUBIC in nanosecond time and integer fixed point. Windows are
/// scaled segments ×256 internally; exposed segment counts are floored.
/// The transport decides when growth is legal (outside recovery or beyond
/// the recovery point) and owns loss detection.
public struct CubicControl: Equatable, Sendable {
  public static let scale: UInt64 = 256
  private static let beta1024: UInt64 = 717  // beta = 0.7
  private static let alpha1024: UInt64 = 542 // TCP-friendly alpha ~= 0.529

  private var window: UInt64
  public private(set) var threshold: UInt64
  private var maximum: UInt64
  private var epoch: UInt64 = 0
  private var kScaled: UInt64 = 0
  private var remainder: UInt64 = 0

  public var segments: Int { max(1, Int(window / Self.scale)) }
  public var slowStart: Bool { window < threshold }
  public var scaledWindow: UInt64 { window }

  public init?(initialSegments: Int = 2) {
    guard (1...64).contains(initialSegments) else { return nil }
    window = UInt64(initialSegments) * Self.scale
    threshold = UInt64.max / 2
    maximum = window
  }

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

  /// K in scaled seconds. Ks³ = 3 × 1024² × maximum, the exact expansion
  /// of K³ = Wmax(1-beta)/C under the fixed-point units.
  static func scaledK(_ maximum: UInt64) -> UInt64 {
    cubeRoot(3 * 1024 * 1024 * maximum)
  }

  func cubicForTest(_ tScaled: UInt64) -> UInt64 { cubic(tScaled) }
  private func cubic(_ tScaled: UInt64) -> UInt64 {
    let positive = tScaled >= kScaled
    let distance = positive ? tScaled - kScaled : kScaled - tScaled
    // C(t-K)^3 with C=0.4, in scaled segments. The clamp on callers' epoch
    // duration keeps d³ inside UInt64 at realistic window sizes.
    let value = distance * distance * distance * 410 * 256 / (1024 * 1024 * 1024 * 1024)
    if positive { return maximum + min(value, UInt64.max - maximum) }
    return value < maximum ? maximum - value : 0
  }

  func friendlyForTest(nanoseconds: UInt64, roundTripTime: UInt64) -> UInt64 {
    friendly(nanoseconds: nanoseconds, roundTripTime: roundTripTime)
  }
  private func friendly(nanoseconds: UInt64, roundTripTime: UInt64) -> UInt64 {
    guard roundTripTime > 0 else { return maximum * Self.beta1024 / 1024 }
    let linear = nanoseconds / roundTripTime * Self.alpha1024 / 1024 * Self.scale
      + nanoseconds % roundTripTime * Self.alpha1024 * Self.scale / (1024 * roundTripTime)
    return maximum * Self.beta1024 / 1024 + linear
  }

  /// Grow for newly acknowledged scaled segments. `now` and `roundTripTime`
  /// are nanoseconds. Call only for acknowledgment that legally grows the
  /// congestion window under RFC 5681 recovery rules.
  public mutating func acknowledge(scaledAcknowledged: UInt64, roundTripTime: UInt64, now: UInt64) {
    guard scaledAcknowledged > 0 else { return }
    if window < threshold {
      let growth = min(scaledAcknowledged, Self.scale)
      window = min(UInt64.max / 2, window + growth)
      return
    }
    if epoch == 0 { epoch = now }
    let elapsed = now >= epoch ? now - epoch : 0
    // RFC 9438 aims one RTT ahead so growth paced now reaches the curve
    // when it takes effect. The 30-second clamp preserves fixed-point
    // precision without constraining practical paths: the convex branch is
    // already well beyond the remembered maximum there.
    let ahead = elapsed + roundTripTime
    let tScaled = min(ahead * 1024 / 1_000_000_000, 30 * 1024)
    let target = max(cubic(tScaled), friendly(nanoseconds: ahead, roundTripTime: max(roundTripTime, 1)))
    guard target > window else { return }
    let count = max(1, window / (target - window))
    remainder += scaledAcknowledged
    let step = count * Self.scale
    while remainder >= step {
      remainder -= step
      window += Self.scale
    }
  }

  /// One loss or ECN congestion event: fast convergence, beta reduction,
  /// epoch restart. Repeated events while already reduced correctly shrink
  /// the remembered maximum rather than pinning it.
  public mutating func congestion(now: UInt64) {
    if window < maximum {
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

  /// Test seam for curve arithmetic.
  mutating func installMaximumForTest(_ scaledMaximum: UInt64) {
    maximum = scaledMaximum
    kScaled = Self.scaledK(scaledMaximum)
  }

  /// RFC 5681 timeout: the threshold follows the congestion-law reduction
  /// while the window itself collapses to one segment.
  public mutating func timeout(now: UInt64) {
    congestion(now: now)
    window = Self.scale
  }

  /// Leaving recovery without new loss restarts the cubic epoch clock.
  public mutating func resume(now: UInt64) {
    if epoch == 0 { epoch = now }
  }
}

private let pragueOneCwnd: Int64 = 1 << 20
private let pragueMaxAlpha: Int64 = 1 << 20
private let pragueEwmaShift: Int64 = 4       // g = 1/16
private let pragueVirtualRttFloorMilliseconds: UInt64 = 25
private let pragueRttIndependenceDelay: UInt64 = 500

/// Prague scalable congestion control for an L4S path. Windows and carries
/// are segments ×2^20. Alpha is stored upscaled by the EWMA gain so very
/// small high-BDP marking probabilities remain responsive rather than
/// rounding to zero.
public struct PragueControl: Equatable, Sendable {
  public private(set) var congestionWindow: Int64
  public private(set) var slowStartThreshold: Int64
  public private(set) var upscaledAlpha: Int64 = 0
  private var carry: Int64 = 0
  private var roundAcknowledged: Int64 = 0
  private var roundCe: Int64 = 0
  public private(set) var rounds: UInt64 = 0
  public private(set) var congestionWindowReduced = false
  private var seenCe = false

  public init(initialSegments: Int64 = 10) {
    congestionWindow = max(1, initialSegments) * pragueOneCwnd
    slowStartThreshold = Int64.max / 2
  }

  /// Congestion window in segments ×1024, for transport arithmetic that
  /// keeps subsegment precision without floating point.
  public var segmentsX1024: Int {
    Int((congestionWindow * 1024) / pragueOneCwnd)
  }

  /// One acknowledgment. `acknowledgedBytes` is newly delivered bytes;
  /// `ceBytes` is the subset newly reported CE-marked. `roundTripTime` is
  /// milliseconds because Prague's virtual-RTT constants are millisecond
  /// quantities. `roundEnded` delimits the feedback EWMA round.
  public mutating func acknowledge(
    acknowledgedBytes: Int64, ceBytes: Int64, maximumSegmentSize: Int64,
    roundTripTime: UInt64, roundEnded: Bool
  ) {
    roundAcknowledged += acknowledgedBytes
    roundCe += ceBytes

    if ceBytes > 0 {
      if !seenCe {
        seenCe = true
        upscaledAlpha = pragueMaxAlpha << pragueEwmaShift
      }
      if !congestionWindowReduced {
        congestionWindowReduced = true
        // Multiplicative decrease alpha×cwnd/2 once per round. Fractional
        // reductions carry so low marking rates are not rounded away.
        let alpha = upscaledAlpha >> pragueEwmaShift
        let reduction = (alpha * congestionWindow + pragueMaxAlpha) / pragueMaxAlpha / 2
        carry -= reduction
        if carry <= -pragueOneCwnd {
          carry += pragueOneCwnd
          congestionWindow = max(congestionWindow - pragueOneCwnd, pragueOneCwnd)
          slowStartThreshold = congestionWindow
        }
      }
    }

    // Additive increase continues on unmarked bytes even in CWR. After the
    // reduced-RTT-dependence delay, paths below the 25 ms virtual floor
    // scale increase by (srtt/rtt_virt)^2.
    let clean = acknowledgedBytes - ceBytes
    if clean > 0, congestionWindow > 0, maximumSegmentSize > 0 {
      var numerator = (clean * pragueOneCwnd / maximumSegmentSize) * pragueOneCwnd
      if rounds >= pragueRttIndependenceDelay, roundTripTime > 0,
        roundTripTime < pragueVirtualRttFloorMilliseconds
      {
        let ratioSquared = (pragueVirtualRttFloorMilliseconds * pragueVirtualRttFloorMilliseconds)
          / (roundTripTime * roundTripTime)
        numerator /= Int64(max(ratioSquared, 1))
      }
      congestionWindow += numerator / congestionWindow
    }

    if roundEnded {
      if roundAcknowledged > 0 {
        let fraction = (roundCe * pragueMaxAlpha) / roundAcknowledged
        upscaledAlpha += fraction - (upscaledAlpha >> pragueEwmaShift)
      }
      roundAcknowledged = 0
      roundCe = 0
      rounds += 1
      congestionWindowReduced = false
    }
  }

  /// Loss remains Reno-compatible on an L4S path: halve once per round.
  public mutating func loss() {
    guard !congestionWindowReduced else { return }
    congestionWindowReduced = true
    congestionWindow = max(congestionWindow / 2, 2 * pragueOneCwnd)
    slowStartThreshold = congestionWindow
  }

  /// Timeout collapses to one segment and clears fractional decrease state.
  public mutating func timeout() {
    congestionWindow = pragueOneCwnd
    slowStartThreshold = max(congestionWindow, 2 * pragueOneCwnd)
    congestionWindowReduced = false
    carry = 0
  }
}

/// The spec's selectable control laws. BBRv3 is the default; CUBIC is a
/// loss-based alternative; Prague is used only when accurate ECN negotiates
/// an L4S half-connection. The transport may use the concrete controls
/// directly when it needs law-specific detail; this enum supplies one
/// uniform window/pacing surface to the output scheduler.
public enum TcpCongestionControl: Equatable, Sendable {
  case bbr(BbrControl)
  case cubic(CubicControl)
  case prague(PragueControl)

  public static func `default`(maximumSegmentSize: Int) -> Self? {
    guard let bbr = BbrControl(maximumSegmentSize: maximumSegmentSize) else { return nil }
    return .bbr(bbr)
  }

  public var isL4SScalable: Bool {
    if case .prague = self { return true }
    return false
  }

  /// Byte window the law currently admits. CUBIC and Prague are converted
  /// from segments with the caller's MSS because their laws are segmentular.
  public func congestionBytes(maximumSegmentSize: Int) -> Int {
    switch self {
    case .bbr(let control): return control.congestionBytes
    case .cubic(let control): return control.segments * maximumSegmentSize
    case .prague(let control):
      return max(maximumSegmentSize, control.segmentsX1024 * maximumSegmentSize / 1024)
    }
  }

  /// Scaled pacing rate, or zero when a window-based law leaves pacing to
  /// the transport's cwnd/srtt fallback.
  public var scaledPacingRate: UInt64 {
    switch self {
    case .bbr(let control): return control.pacingRate
    case .cubic, .prague: return 0
    }
  }

  public mutating func acknowledge(
    _ sample: TcpCongestionAck, maximumSegmentSize: Int
  ) {
    switch self {
    case .bbr(var control):
      control.acknowledge(sample)
      if sample.roundEnded { control.endRound(now: sample.now) }
      self = .bbr(control)
    case .cubic(var control):
      if maximumSegmentSize > 0 {
        control.acknowledge(
          scaledAcknowledged: sample.deliveredBytes * CubicControl.scale
            / UInt64(maximumSegmentSize),
          roundTripTime: sample.roundTripTime, now: sample.now)
      }
      self = .cubic(control)
    case .prague(var control):
      control.acknowledge(
        acknowledgedBytes: Int64(min(sample.deliveredBytes, UInt64(Int64.max))),
        ceBytes: Int64(min(sample.ceMarkedBytes, UInt64(Int64.max))),
        maximumSegmentSize: Int64(maximumSegmentSize),
        roundTripTime: sample.roundTripTime / 1_000_000,
        roundEnded: sample.roundEnded)
      self = .prague(control)
    }
  }

  /// Explicit congestion signal outside the per-ACK sample path.
  public mutating func congestion(now: UInt64) {
    switch self {
    case .bbr:
      // BBR consumes exact loss measurements in its acknowledgment samples;
      // a bare event carries no extra information.
      break
    case .cubic(var control):
      control.congestion(now: now)
      self = .cubic(control)
    case .prague(var control):
      control.loss()
      self = .prague(control)
    }
  }

  public mutating func timeout(inflightBytes: UInt64, now: UInt64) {
    switch self {
    case .bbr(var control):
      control.timeout(inflightBytes: inflightBytes)
      self = .bbr(control)
    case .cubic(var control):
      control.timeout(now: now)
      self = .cubic(control)
    case .prague(var control):
      control.timeout()
      self = .prague(control)
    }
  }

  public mutating func resume(now: UInt64) {
    if case .cubic(var control) = self {
      control.resume(now: now)
      self = .cubic(control)
    }
  }
}
