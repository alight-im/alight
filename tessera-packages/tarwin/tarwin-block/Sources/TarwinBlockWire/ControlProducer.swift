import TarwinIPC

/// Why one publication pass over a driver control ring stopped. Capacity is
/// ordinary backpressure: the record remains pending in the writer and is
/// offered unchanged once the kernel catches up. Peer failure is terminal
/// because a control endpoint may not reinterpret corrupted shared memory.
public enum BlockControlWriteStop: Equatable {
  case idle
  case capacity
  case budget
  case invalidPeer
  case wrongSide
}

/// The tally of one bounded control-publication pass.
public struct BlockControlWriteDrain: Equatable {
  public let count: UInt32
  public let notifyPeer: Bool
  public let stop: BlockControlWriteStop

  public init(count: UInt32, notifyPeer: Bool, stop: BlockControlWriteStop) {
    self.count = count
    self.notifyPeer = notifyPeer
    self.stop = stop
  }
}

/// The producer side of one storage driver instance's block control ring.
///
/// Section 20.1 registration is control-plane evidence, not a data-ring
/// operation. This writer owns the producer endpoint so a driver cannot
/// publish registration bytes down the wrong direction or reuse the endpoint
/// for an ad-hoc record. The first record transferred is always the exact
/// validated registration the writer was constructed with. Health reports
/// are current-state evidence: while the kernel is behind, a newer report
/// replaces an unpublished older one, so backpressure cannot build an
/// unbounded history inside the driver. Generations still advance strictly
/// at the producer; the consumer receives a monotonically ordered subset,
/// never a stale or reordered report.
///
/// The writer holds at most two records — the registration and the newest
/// unpublished health report — so every operation is constant-time and
/// allocates nothing. `drain` is explicit and budgeted. A full ring is not
/// loss: the same registration or health record is offered again after the
/// consumer catches up. A corrupted peer cursor or wrong endpoint is
/// terminal for the writer because continuing would attribute control
/// evidence to shared memory whose ordering can no longer be proved.
public struct BlockControlWriter: ~Copyable {
  private var ring: RingEndpoint
  /// Immutable device shape this driver instance must publish first.
  public let registration: BlockDeviceRegistration
  private var registrationPublished = false
  private var pendingHealth: BlockDeviceHealth?
  private var newestGeneration: UInt64 = 0
  private var terminalStop: BlockControlWriteStop?

  private var failed: Bool { terminalStop != nil }

  /// Construct the writer over the producer endpoint of the control request
  /// direction. `registration` is immutable for the life of this driver
  /// instance; a replacement driver constructs a fresh writer and its kernel
  /// session independently enforces exact-shape replacement.
  public init(registration: BlockDeviceRegistration, ring: consuming RingEndpoint) {
    self.registration = registration
    self.ring = ring
  }

  /// Whether the registration record has been transferred into the ring.
  /// This is publication evidence only; admission into the kernel's control
  /// directory remains the authenticated consumer session's decision.
  public var isRegistrationPublished: Bool { registrationPublished }

  /// Whether the writer is terminally failed by endpoint evidence.
  public var isFailed: Bool { failed }

  /// The newest health generation accepted at this producer. Drivers can use
  /// this to avoid constructing reports that cannot be admitted, while the
  /// wire validation in `BlockDeviceHealth` remains the authoritative shape
  /// check.
  public var newestHealthGeneration: UInt64 { newestGeneration }

  /// Whether control evidence is waiting for ring capacity.
  public var hasPendingWork: Bool {
    !failed && (!registrationPublished || pendingHealth != nil)
  }

  /// Offer a current health report to the control plane. True means the
  /// report advanced the producer's generation sequence and will be published
  /// unless a still newer report replaces it before transfer. False means the
  /// report was stale or identical and changes nothing. Reports may be
  /// submitted before registration has reached the ring; the drain order
  /// still puts registration first.
  @discardableResult
  public mutating func reportHealth(_ health: BlockDeviceHealth) -> Bool {
    guard !failed, health.generation > newestGeneration else { return false }
    newestGeneration = health.generation
    pendingHealth = health
    return true
  }

  /// Publish pending control evidence in wire order, transferring at most
  /// `budget` records. A zero budget touches no shared-memory state and
  /// reports `.budget`. Notification evidence is accumulated across the
  /// records transferred; the caller acts on it after leaving whatever
  /// serialization protects the endpoint.
  @discardableResult
  public mutating func drain(budget: UInt32) -> BlockControlWriteDrain {
    if let terminalStop {
      return BlockControlWriteDrain(count: 0, notifyPeer: false, stop: terminalStop)
    }
    var count: UInt32 = 0
    var notifyPeer = false
    while count < budget, !failed {
      let record: RingRecord
      let healthRecord: BlockDeviceHealth?
      if !registrationPublished {
        record = registration.record()
        healthRecord = nil
      } else if let health = pendingHealth {
        record = health.record()
        healthRecord = health
      } else {
        return BlockControlWriteDrain(count: count, notifyPeer: notifyPeer, stop: .idle)
      }

      switch ring.push(record) {
      case .transferred(let notify):
        count += 1
        notifyPeer = notifyPeer || notify
        if healthRecord != nil {
          // Endpoint calls are serialized by the writer owner, so no newer
          // report can interleave between the copy above and publication.
          pendingHealth = nil
        } else {
          registrationPublished = true
        }
      case .wait:
        return BlockControlWriteDrain(count: count, notifyPeer: notifyPeer, stop: .capacity)
      case .invalidPeer, .exhausted:
        terminalStop = .invalidPeer
        return BlockControlWriteDrain(count: count, notifyPeer: notifyPeer, stop: .invalidPeer)
      case .wrongSide:
        terminalStop = .wrongSide
        return BlockControlWriteDrain(count: count, notifyPeer: notifyPeer, stop: .wrongSide)
      }
    }
    return BlockControlWriteDrain(count: count, notifyPeer: notifyPeer, stop: .budget)
  }

  /// Enter or leave polling mode on the owned endpoint. A polling driver
  /// receives no peer notification obligation for control capacity because
  /// it has promised to revisit the ring itself.
  public mutating func setBusy(_ value: Bool) { ring.setBusy(value) }

  /// Whether the owned endpoint is in polling mode.
  public var isBusy: Bool { ring.isBusy }
}
