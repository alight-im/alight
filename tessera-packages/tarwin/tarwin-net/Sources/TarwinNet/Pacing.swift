// Each flow contributes only its FIFO head. The finish tag is local to
// the interface, in bytes of service; after an idle period a flow starts
// at the current virtual time instead of banking credit.
public struct FlowHead: Equatable {
  public let notBefore: UInt64
  public let background: Bool
  public let finish: UInt64
  public let ordinal: UInt64

  public init(notBefore: UInt64, background: Bool, finish: UInt64, ordinal: UInt64) {
    self.notBefore = notBefore
    self.background = background
    self.finish = finish
    self.ordinal = ordinal
  }
}

public func flowFinish(_ last: UInt64, _ virtualTime: UInt64, _ bytes: UInt32) -> UInt64 {
  let start = last > virtualTime ? last : virtualTime
  if UInt64(bytes) > 0xffff_ffff_ffff_ffff - start { return 0xffff_ffff_ffff_ffff }
  return start + UInt64(bytes)
}

/// The index of the head to transmit next, or -1 when none may depart yet.
public func nextFlow(_ heads: UnsafeBufferPointer<FlowHead>, _ now: UInt64, _ congested: Bool) -> Int {
  var best: Int = -1
  for i in 0..<heads.count {
    let head = heads[i]
    if head.notBefore > now { continue }
    if best >= 0 {
      let old = heads[best]
      if congested && old.background != head.background {
        if head.background { continue }
      } else if head.finish > old.finish
        || (head.finish == old.finish && head.ordinal >= old.ordinal)
      {
        continue
      }
    }
    best = Int(i)
  }
  return best
}

/// Per-flow departure-time pacing (COMPOSITION.md §3): the congestion
/// control law owns the rate; this mechanism turns it into per-packet
/// `notBefore` values for the interface queue. No credit banking — after a
/// quiet spell the flow restarts at `now` instead of bursting.
public struct FlowPacer: Equatable, Sendable {
  /// Bytes per second. Zero is disarmed: schedule() then returns `now`,
  /// placing no pacing constraint — the queue's fairness still applies.
  public private(set) var rate: UInt64
  /// The departure time the next packet would carry if the flow never idles.
  private var next: UInt64 = 0

  public init(rate: UInt64 = 0) { self.rate = rate }

  public mutating func setRate(_ bytesPerSecond: UInt64) { rate = bytesPerSecond }

  /// The `notBefore` for a packet of `bytes` at time `now` (monotonic ns).
  /// Saturating arithmetic: an absurdly small rate delays at most to the
  /// clock ceiling rather than wrapping into the past.
  public mutating func schedule(bytes: UInt32, now: UInt64) -> UInt64 {
    guard rate > 0, bytes > 0 else { return now }
    let depart = max(now, next)
    let gap = UInt64(bytes) &* 1_000_000_000 / rate
    next = depart > .max - gap ? .max : depart + gap
    return depart
  }
}

/// Congestion-control pacing rate in bytes per second: window over smoothed
/// RTT, the conversion every window-based law shares. Headroom policy (how
/// far above the exact rate the law allows) belongs to the control law, not
/// here. Zero RTT is meaningless input and yields zero (disarmed).
public func pacingRate(windowBytes: UInt64, srttNanos: UInt64) -> UInt64 {
  guard srttNanos > 0 else { return 0 }
  return windowBytes &* 1_000_000_000 / srttNanos
}

/// 5-tuple flow identity for fair queuing: a deterministic mixer over
/// family, addresses, ports and protocol. Collisions share a queue slot —
/// they degrade fairness between two flows, never correctness.
public func flowKey(
  source: NetAddress, destination: NetAddress, sourcePort: UInt16, destinationPort: UInt16,
  transportProtocol: UInt8
) -> UInt64 {
  var key = FlowKeyMixer(family: source.family)
  var at = 0
  while at < source.count {
    key.absorb(source[at])
    at += 1
  }
  at = 0
  while at < destination.count {
    key.absorb(destination[at])
    at += 1
  }
  return key.finish(
    sourcePort: sourcePort, destinationPort: destinationPort, transportProtocol: transportProtocol)
}

/// The mixer behind `flowKey`: address bytes in order, then ports and
/// protocol.
struct FlowKeyMixer {
  private var acc: UInt64

  init(family: IpFamily) { acc = family == .v4 ? 4 : 6 }

  private static func mix(_ z: UInt64) -> UInt64 {
    var x = z &+ 0x9e37_79b9_7f4a_7c15
    x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
    x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
    return x ^ (x >> 31)
  }

  mutating func absorb(_ byte: UInt8) { acc = Self.mix(acc &+ UInt64(byte)) }

  mutating func finish(sourcePort: UInt16, destinationPort: UInt16, transportProtocol: UInt8)
    -> UInt64
  {
    acc = Self.mix(acc &+ UInt64(sourcePort) &<< 16 &+ UInt64(destinationPort))
    acc = Self.mix(acc &+ UInt64(transportProtocol))
    return acc == 0 ? 1 : acc
  }
}
