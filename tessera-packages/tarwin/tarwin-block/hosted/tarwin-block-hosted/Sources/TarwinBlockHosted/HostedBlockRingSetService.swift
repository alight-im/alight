import TarwinBlockDriver
import TarwinBlockWire
import TarwinDevice

/// A hosted media backend bound to the canonical multi-queue driver ring
/// fanout.
///
/// `HostedBlockRingService` binds one lane; section 20.1 devices commonly
/// register several hardware queues. This type binds the same hosted driver
/// to one `BlockDriverRingSet`, making the production fanout invariants
/// structural rather than a loop a caller must recreate correctly: the media
/// closure cannot construct completion identity, lane service remains
/// round-robin and bounded, completion backpressure is lane-local, and
/// malformed records are consumed without becoming media work.
///
/// The service intentionally does not reinterpret registered shape. Its
/// registration is derived from the hosted driver's media limits and the
/// queue geometry supplied by the composition, then the fanout is constructed
/// from exactly that registration. Pair storage and ring mappings remain
/// caller-pinned for the epoch. The hosted media backend is synchronous: one
/// call to its service boundary finishes media work before the fanout admits
/// another request on that lane. Restart, reset and IOMMU revocation remain
/// tarwind's composition responsibilities.
public struct HostedBlockRingSetService: ~Copyable {
  /// The hosted media backend every lane serves.
  public let driver: HostedBlockDriver
  /// The exact control-plane shape this service represents.
  public let registration: BlockDeviceRegistration
  private var fanout: BlockDriverRingSet

  /// Bind `driver` to pinned initialized lane pairs whose count and positions
  /// describe the registered hardware queues. `queueDepth` is control-plane
  /// admission geometry; the synchronous hosted backend still completes one
  /// media operation before admitting another on a lane. Nil means the hosted
  /// limits cannot form that registration, the epoch is zero, or the pinned
  /// pairs do not exactly match the registered queue order and epoch.
  public init?(
    driver: HostedBlockDriver, queueCount: UInt32, queueDepth: UInt32, epoch: UInt64,
    pairs: UnsafeMutableBufferPointer<BlockDriverRingPair>
  ) {
    guard let registration = driver.registration(queueCount: queueCount, queueDepth: queueDepth),
      let fanout = BlockDriverRingSet(registration: registration, epoch: epoch, pairs: pairs)
    else { return nil }
    self.driver = driver
    self.registration = registration
    self.fanout = fanout
  }

  /// Number of registered hardware queues served by this attachment.
  public var queueCount: UInt32 { fanout.queueCount }
  /// The immutable driver-instance epoch of this attachment.
  public var epoch: UInt64 { fanout.epoch }
  /// Whether any lane retains exactly-once completion evidence behind a full
  /// kernel completion ring.
  public var hasPendingCompletion: Bool { fanout.hasPendingCompletion }
  /// Whether any lane endpoint has latched terminal wire-contract evidence.
  public var isFailed: Bool { fanout.isFailed }

  /// Set polling or notification-driven mode on every lane. This boot or
  /// power-policy transition is proportional to the registered queue count;
  /// per-record service remains bounded by the lanes visited.
  public mutating func setBusy(_ value: Bool) {
    fanout.setBusy(value)
  }

  /// Serve bounded request work across the registered lanes. `map` is the
  /// hosted composition's exact granted-range evidence for the vector list
  /// and data of each request. All lane, per-lane and total admission bounds
  /// are those of the production driver fanout, as is the exact malformed,
  /// backpressure, notification and endpoint-fault accounting.
  @discardableResult
  public mutating func drain(
    laneBudget: UInt32, perLaneBudget: UInt32, operationBudget: UInt32,
    map: HostedBlockDriver.Map
  ) -> BlockDriverFanoutDrain {
    let driver = self.driver
    return fanout.drain(
      laneBudget: laneBudget, perLaneBudget: perLaneBudget,
      operationBudget: operationBudget
    ) { request in
      driver.serveValidRequest(request, map: map)
    }
  }

  /// Retry retained completions across bounded lanes without consuming any
  /// request record or starting media work. Recovery and completion-consumer
  /// wake handling use this turn: unpublished old-epoch completions can make
  /// progress while admission is stopped, and a full lane cannot starve the
  /// other registered queues.
  @discardableResult
  public mutating func drainCompletions(laneBudget: UInt32) -> BlockDriverFanoutDrain {
    fanout.drainCompletions(laneBudget: laneBudget)
  }
}
