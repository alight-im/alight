/// Multi-queue virtio-net composition (virtio 1.3 §5.1.2 and §5.1.6.5.6).
/// The exact virtqueue index arithmetic, the validated choice of how many of
/// the device's exposed pairs to use, and the establishment ordering the
/// specification demands: every virtqueue the activation would steer to is
/// configured before the VIRTIO_NET_CTRL_MQ_VQ_PAIRS_SET command reaches the
/// available ring — §5.1.6.5.6.1's first driver requirement, "The driver
/// MUST configure the virtqueues before enabling them". Steering in force,
/// the transmit-queue limit and acknowledgement handling remain
/// `NetQueuePairSteering`'s; this object is the composition boundary in
/// front of it.

/// Exact virtqueue indices of §5.1.2. Pairs are zero-based here: pair 0 is
/// the specification's receiveq1/transmitq1. `N` is the device maximum when
/// MQ or RSS is negotiated, one otherwise — the control queue's index does
/// not move when the driver uses fewer pairs than the device exposes.
public enum NetQueueIndex {
  /// The receive virtqueue index of zero-based pair `pair`.
  public static func receive(pair: UInt32) -> UInt32 { pair &* 2 }
  /// The transmit virtqueue index of zero-based pair `pair`.
  public static func transmit(pair: UInt32) -> UInt32 { pair &* 2 &+ 1 }
  /// The control virtqueue index for a device exposing `maximumPairs` pairs,
  /// or nil when the count itself is outside the architected window. This is
  /// `2N` of §5.1.2: it follows the device maximum, never the count in use.
  public static func control(maximumPairs: UInt32) -> UInt32? {
    guard maximumPairs >= 1, maximumPairs <= 0x8000 else { return nil }
    return maximumPairs &* 2
  }
}

/// One composition's validated multi-queue plan and its establishment
/// ordering. Created once at initialization from the negotiated evidence;
/// every decision is constant-time bit arithmetic — nothing here allocates,
/// and the cost of activation never grows with the pair count. The plan
/// tracks at most 32 pairs: one ring pair per hardware queue is Tarwin's
/// shape (Tarwin.md §21.4), and reference machines expose far fewer queues
/// than processors, so 32 pairs is a composition ceiling, not a device
/// limitation — a device exposing more still validates, the composition
/// simply never chooses above its own ceiling.
public struct NetMultiQueue: Sendable {
  /// The most pairs this composition tracks: two establishment bits each in
  /// one 64-bit record.
  public static let maximumTrackedPairs: UInt32 = 32
  /// The validated device maximum (`max_virtqueue_pairs`).
  public let maximum: UInt32
  /// The pairs the composition will use: never zero, never more than the
  /// device maximum or the tracking ceiling.
  public let chosen: UInt32
  /// Whether a control queue exists in this negotiation at all. Without
  /// CTRL_VQ there is no queue to carry an activation command, so the device
  /// stays on its first pair whatever it offered.
  public let hasControlQueue: Bool
  /// Bit `2p` records pair `p`'s receive queue configured, bit `2p+1` its
  /// transmit queue.
  private var established: UInt64 = 0
  private var controlEstablished = false
  private var steering: NetQueuePairSteering

  /// Validate the composition decision. `chosen` is how many of the exposed
  /// pairs the composition means to use: zero, a count above the device
  /// maximum or above the tracking ceiling, or a device maximum outside the
  /// architected 1...0x8000 window are all malformed evidence and refuse the
  /// whole plan rather than activating a partial one. A chosen count above
  /// one with no control queue can never be enabled, so it is refused at
  /// plan time rather than after the queues are built.
  public init?(maximum: UInt32, chosen: UInt32, controlQueue: Bool) {
    guard maximum >= 1, maximum <= 0x8000,
      chosen >= 1, chosen <= maximum, chosen <= Self.maximumTrackedPairs,
      let steering = NetQueuePairSteering(maximum: maximum),
      chosen == 1 || controlQueue
    else { return nil }
    self.maximum = maximum
    self.chosen = chosen
    hasControlQueue = controlQueue
    self.steering = steering
  }

  /// The control virtqueue index of this composition, when it has one.
  public var controlIndex: UInt32? {
    hasControlQueue ? NetQueueIndex.control(maximumPairs: maximum) : nil
  }

  /// Record one virtqueue configured in the transport (its size read, its
  /// memory published, its MSI-X binding written). False for a pair outside
  /// the chosen set: a composition that configures queues outside its plan
  /// has lost track of the device, and nothing it later activates can be
  /// trusted.
  public mutating func establishedReceive(pair: UInt32) -> Bool {
    guard pair < chosen else { return false }
    established |= UInt64(1) << (pair * 2)
    return true
  }

  public mutating func establishedTransmit(pair: UInt32) -> Bool {
    guard pair < chosen else { return false }
    established |= UInt64(1) << (pair * 2 + 1)
    return true
  }

  /// Record the control queue configured. False when the negotiation has no
  /// control queue.
  public mutating func establishedControl() -> Bool {
    guard hasControlQueue else { return false }
    controlEstablished = true
    return true
  }

  /// Every queue of the plan is configured: both queues of each chosen
  /// pair, and the control queue that carries the activation command when
  /// the plan uses more than one pair. With one chosen pair there is nothing
  /// to enable — multiqueue stays disabled — so readiness there is simply
  /// the pair's own establishment, and `activation` still answers nil below
  /// because a single-pair plan never places a command.
  public var readyToActivate: Bool {
    var need: UInt64 = 0
    for pair in 0..<chosen {
      need |= UInt64(1) << (pair * 2) | UInt64(1) << (pair * 2 + 1)
    }
    return established & need == need && (chosen == 1 || controlEstablished)
  }

  /// The pair count to command, when activation may proceed. Nil when any
  /// chosen queue is still unconfigured (the specification's first driver
  /// requirement would be violated), when the plan is single-pair (nothing
  /// to enable), or when the steering state already has a command out or is
  /// broken. The caller publishes the command with `submitNetControlPairsSet`
  /// and reports placement through `placedActivation`.
  public mutating func activation() -> UInt32? {
    guard chosen > 1, readyToActivate else { return nil }
    return steering.activation(chosen)
  }

  /// Record the activation command placed in the available ring: from here
  /// the transmit-queue limit follows the command, exactly as §5.1.6.5.6.1
  /// keys it. False when the plan may not activate, so a placement the plan
  /// never permitted cannot open transmit queues.
  public mutating func placedActivation() -> Bool {
    guard chosen > 1, readyToActivate else { return false }
    return steering.placed(chosen)
  }

  /// Apply one validated completion of the activation command.
  public mutating func completeActivation(_ ack: NetControlAck) -> Bool {
    steering.complete(chosen, ack)
  }

  /// Whether zero-based transmit queue `queue` may carry a packet now,
  /// exactly the steering's rule: only the first queue before the command is
  /// placed, up to the commanded count once it is placed, nothing once the
  /// completion evidence is malformed. A queue outside the chosen set is
  /// never open here whatever the steering says — the composition built no
  /// such queue.
  public func transmitQueueOpen(_ queue: UInt32) -> Bool {
    queue < chosen && steering.transmitQueueOpen(queue)
  }

  /// The pair count in force: one until an acknowledged expansion.
  public var activePairs: UInt32 { steering.active }
  /// The activation command's count while it is outstanding.
  public var requestedPairs: UInt32? { steering.requested }
  /// Malformed completion evidence closed the steering.
  public var broken: Bool { steering.broken }
}
