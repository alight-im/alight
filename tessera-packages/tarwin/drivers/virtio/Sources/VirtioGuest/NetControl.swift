// Virtio-net control virtqueue multi-queue steering (virtio 1.3 §5.1.6.5.5
// and §5.1.6.5.6): the driver enables or disables multiqueue with one
// VIRTIO_NET_CTRL_MQ/VIRTIO_NET_CTRL_MQ_VQ_PAIRS_SET command, a three-part
// chain of driver-written class/command byte, little-endian pair count and
// one device-written acknowledgement byte.

/// What the device's acknowledgement byte reports. `refused` is the device's
/// own VIRTIO_NET_ERR answer: the command was well-formed and the device
/// would not apply it, so the steering in force does not change. Anything
/// else is a protocol violation.
public enum NetControlAck: Equatable, Sendable {
  case ok
  case refused
  case invalid
}

/// Validate one control-command completion. The chain has exactly one
/// device-writable byte, so a conformant device writes exactly that one;
/// zero means the acknowledgement was never written and anything more is not
/// this command. Only 0 (VIRTIO_NET_OK) and 1 (VIRTIO_NET_ERR) are
/// acknowledgements.
public func netControlCompletion(written: UInt32, ack: UInt8) -> NetControlAck {
  guard written == 1 else { return .invalid }
  switch ack {
  case 0: return .ok
  case 1: return .refused
  default: return .invalid
  }
}

/// Publish one VIRTIO_NET_CTRL_MQ_VQ_PAIRS_SET command on the control queue.
/// `pairs` must be inside 1...maxPairs, the validated `max_virtqueue_pairs`
/// evidence of the negotiated configuration: zero and anything above it are
/// commands the specification forbids the driver to send at all. The three
/// areas are distinct driver-owned DMA spans: two bytes of header, two bytes
/// of little-endian pair count and one device-writable acknowledgement byte,
/// each held pinned until the completion.
public func submitNetControlPairsSet(
  _ queue: inout SplitQueue, _ cookie: UInt64, pairs: UInt32, maxPairs: UInt32,
  header: UInt64, data: UInt64, ack: UInt64,
  _ writeHeader: (UInt64, [UInt8]) -> Void,
  _ writeData: (UInt64, [UInt8]) -> Void,
  _ descriptor: (Int, UInt64, UInt32, UInt16, UInt16) -> Void,
  _ putAvailable: (Int, UInt16) -> Void, _ releaseAvailable: (UInt16) -> Void
) -> Bool {
  guard pairs >= 1, pairs <= maxPairs, maxPairs >= 1, maxPairs <= 0x8000,
    validArea(header, 2, 1), validArea(data, 2, 1), validArea(ack, 1, 1),
    distinctAreas(header, 2, data, 2), distinctAreas(header, 2, ack, 1),
    distinctAreas(data, 2, ack, 1)
  else { return false }
  writeHeader(header, [4, 0])  // VIRTIO_NET_CTRL_MQ, VIRTIO_NET_CTRL_MQ_VQ_PAIRS_SET
  writeData(data, [UInt8(truncatingIfNeeded: pairs), UInt8(truncatingIfNeeded: pairs >> 8)])
  let parts = [
    Segment(iova: header, length: 2, deviceWrites: false),
    Segment(iova: data, length: 2, deviceWrites: false),
    Segment(iova: ack, length: 1, deviceWrites: true),
  ]
  return queue.submit(cookie, parts, descriptor, putAvailable, releaseAvailable)
}

/// The steering decision state of virtio-net automatic receive steering.
/// Multiqueue is disabled by default: exactly one queue pair is in force at
/// negotiation, and the pair count in force changes only when the device
/// acknowledges a command. The transmit ordering of virtio 1.3 §5.1.6.5.6.1
/// is exact here: before any command is placed only the first transmit queue
/// is open; once a command asking for `pairs` is in the available ring,
/// queues up to that count are open even before the acknowledgement, because
/// the specification's own rule keys the limit on the command the driver
/// placed. A refused command changes nothing; a malformed completion breaks
/// the steering closed rather than guessing what the device applied.
public struct NetQueuePairSteering: Equatable, Sendable {
  /// Queue pairs in force: one until the first acknowledged expansion.
  public private(set) var active: UInt32 = 1
  /// The pair count of the one outstanding command, if any.
  public private(set) var requested: UInt32?
  public private(set) var broken = false
  /// The validated `max_virtqueue_pairs` evidence; no command may ask for
  /// more, and the composition never creates more pairs than this.
  public let maximum: UInt32

  public init?(maximum: UInt32) {
    guard maximum >= 1, maximum <= 0x8000 else { return nil }
    self.maximum = maximum
  }

  /// Whether zero-based transmit queue `queue` may carry a packet now. The
  /// limit is the outstanding command's count when one is placed, the
  /// acknowledged count otherwise; both are expressed as open upper bounds.
  /// A broken device answers nothing: the completion evidence can no longer
  /// say what it applies, so no queue is open until the composition resets
  /// the device and starts over.
  public func transmitQueueOpen(_ queue: UInt32) -> Bool {
    guard !broken else { return false }
    return queue < (requested ?? active)
  }

  /// The pair count to ask for, or nil when the request itself is malformed:
  /// zero, above the device maximum, or a second command behind one the
  /// device has not answered. Asking for the count already in force would
  /// be a legal but informationless command, so it is not issued; asking
  /// for one pair while several are in force is how multiqueue is disabled.
  public func activation(_ pairs: UInt32) -> UInt32? {
    guard !broken, requested == nil, pairs >= 1, pairs <= maximum, pairs != active
    else { return nil }
    return pairs
  }

  /// Record that the activation command was placed in the available ring.
  /// From this instant the transmit limit follows the command, whatever the
  /// device later answers.
  public mutating func placed(_ pairs: UInt32) -> Bool {
    guard activation(pairs) == pairs else { return false }
    requested = pairs
    return true
  }

  /// Apply one validated acknowledgement. An accepted count becomes the
  /// steering in force; a refusal keeps what was there. Either way the
  /// command is done and another may be placed.
  public mutating func complete(_ pairs: UInt32, _ ack: NetControlAck) -> Bool {
    guard !broken, requested == pairs else { return false }
    switch ack {
    case .ok:
      active = pairs
      requested = nil
    case .refused:
      requested = nil
    case .invalid:
      broken = true
    }
    return true
  }
}
