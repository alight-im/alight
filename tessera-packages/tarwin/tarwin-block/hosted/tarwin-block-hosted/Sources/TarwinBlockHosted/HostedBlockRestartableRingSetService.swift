import TarwinBlockDriver
import TarwinBlockWire

/// Why a replacement hosted ring attachment could not be installed.
/// `invalidReplacementRings` means the caller-pinned pair storage does not
/// form exactly the registered hardware-queue fanout at the next epoch.
/// `driverService` is the production restart owner's exact ordering refusal.
public enum HostedBlockReplacementRejection: Equatable {
  case invalidReplacementRings
  case driverService(BlockDriverReplacementRejection)
}

/// A restart-capable hosted multi-queue block driver attachment.
///
/// `HostedBlockRingSetService` binds hosted media to one immutable driver
/// fanout. Real device ownership is different: a driver instance can die and
/// its replacement must begin serving only after the old instance has stopped
/// admission, drained the synchronous media boundary and advanced exactly one
/// epoch under unchanged registered geometry. Device removal uses the same
/// drain boundary but ends permanently instead of installing a replacement.
/// This type makes that lifecycle
/// structural for the hosted backend by binding `HostedBlockDriver` to
/// `BlockDriverSyncService` rather than asking every hosted composition to
/// recreate the ordering correctly.
///
/// The service is synchronous in the same sense as the hosted media backend:
/// one serve call completes media work before the lane consumes another
/// request. Ring memory, pair storage and the sparse image remain
/// caller-pinned. Replacement pairs must be fresh pinned storage initialized
/// for the replacement instance's quiescent rings; old pair and ring memory
/// remains pinned until the embedding composition has proved reset and DMA
/// revocation of the old instance. This type performs the block-wire half of
/// that proof and deliberately does not imitate the machine reset proof.
/// Serialize every method with the device owner's fanout and media-backend
/// serialization; the value itself is lock-free fixed state, not a concurrent
/// service object.
public struct HostedBlockRestartableRingSetService: ~Copyable {
  /// The hosted media backend every lane serves.
  public let driver: HostedBlockDriver
  /// The immutable registered shape both the original and replacement fanout
  /// must preserve.
  public let registration: BlockDeviceRegistration
  private var service: BlockDriverSyncService

  /// Bind `driver` to pinned initialized lane pairs for one initial epoch.
  /// Nil means the media limits cannot form the requested registration, the
  /// epoch is zero, or the pinned pairs do not exactly match the registered
  /// hardware-queue order and epoch.
  public init?(
    driver: HostedBlockDriver, queueCount: UInt32, queueDepth: UInt32, epoch: UInt64,
    pairs: UnsafeMutableBufferPointer<BlockDriverRingPair>
  ) {
    guard let registration = driver.registration(queueCount: queueCount, queueDepth: queueDepth),
      let fanout = BlockDriverRingSet(registration: registration, epoch: epoch, pairs: pairs)
    else { return nil }
    self.driver = driver
    self.registration = registration
    service = BlockDriverSyncService(fanout: fanout)
  }

  /// The lifecycle phase of the current attachment.
  public var phase: BlockDriverServicePhase { service.phase }
  /// Number of registered hardware queues served by this attachment.
  public var queueCount: UInt32 { service.queueCount }
  /// Registered per-hardware-queue admission depth.
  public var queueDepth: UInt32 { service.queueDepth }
  /// The driver-instance epoch of the current attachment.
  public var epoch: UInt64 { service.epoch }
  /// Whether any lane retains exactly-once completion evidence behind a full
  /// kernel completion ring.
  public var hasPendingCompletion: Bool { service.hasPendingCompletion }
  /// Whether any lane endpoint has latched terminal wire-contract evidence.
  public var isFailed: Bool { service.isFailed }
  /// Noncommitting exact removal-drain evidence for the embedding device
  /// owner. It does not make the hosted attachment terminal by itself, so the
  /// owner can order kernel scheduler removal before `finishRemoval` without
  /// losing retryability when that kernel transition refuses recovery.
  public var isRemovalDrained: Bool { service.isRemovalDrained }

  /// Set polling or notification-driven mode on every lane. This boot or
  /// power-policy transition is proportional to the registered queue count;
  /// per-record service remains bounded by the lanes visited.
  public mutating func setBusy(_ value: Bool) {
    service.setBusy(value)
  }

  /// Serve bounded request work across the registered lanes while serving.
  /// Once draining begins this entry point consumes no request record and
  /// starts no media operation even when its caller still supplies request
  /// budgets; it becomes the production completion-only recovery drain.
  @discardableResult
  public mutating func drain(
    laneBudget: UInt32, perLaneBudget: UInt32, operationBudget: UInt32,
    map: HostedBlockDriver.Map
  ) -> BlockDriverFanoutDrain {
    let driver = self.driver
    return service.drain(
      laneBudget: laneBudget, perLaneBudget: perLaneBudget,
      operationBudget: operationBudget
    ) { request in
      driver.serveValidRequest(request, map: map)
    }
  }

  /// Publish retained completions without consuming a request or starting
  /// hosted media work. Completion-consumer wake handling uses this while the
  /// service remains in `serving`; it does not advance or alter the recovery
  /// lifecycle.
  @discardableResult
  public mutating func drainCompletions(laneBudget: UInt32) -> BlockDriverFanoutDrain {
    service.drainCompletions(laneBudget: laneBudget)
  }

  /// Stop admission of new hosted media work. The current synchronous service
  /// call remains the whole backend occupancy boundary: once it returns, no
  /// hosted operation can still be in flight.
  public mutating func beginDrain() {
    service.beginDrain()
  }

  /// Publish retained completions and report exact recovery occupancy.
  /// Retained old-epoch completions do not block replacement because epoch
  /// advancement makes them stale and the kernel scheduler replays their
  /// operations when they had not already been accepted. A removed attachment
  /// reports `.removed` so teardown evidence cannot be confused with the
  /// drain evidence that authorizes replacement.
  @discardableResult
  public mutating func drainRecovery(laneBudget: UInt32) -> BlockDriverRecoveryDrain {
    service.drainRecovery(laneBudget: laneBudget)
  }

  /// Terminally end this attachment for device removal. Removal is admitted
  /// only at the same exact drain boundary as replacement; after it all hosted
  /// service entry points are inert and no replacement fanout can revive the
  /// removed driver instance. Retrying this level-state transition after
  /// removal is harmless, while calling it before drain completion is false
  /// evidence and leaves the lifecycle unchanged.
  @discardableResult
  public mutating func finishRemoval() -> Bool {
    service.finishRemoval()
  }

  /// Install fresh replacement lane pairs after exact drain evidence. The
  /// replacement epoch is derived here as the current epoch plus one rather
  /// than trusted as a second caller-supplied fact, and the fanout is built
  /// from the same immutable registration. Pair storage must already be
  /// initialized in hardware-queue order for that epoch. On success later
  /// drains serve the replacement rings; on refusal the current lifecycle
  /// state is unchanged.
  @discardableResult
  public mutating func installReplacement(
    pairs: UnsafeMutableBufferPointer<BlockDriverRingPair>
  ) -> HostedBlockReplacementRejection? {
    guard phase != .removed else { return .driverService(.removed) }
    guard phase == .drained else { return .driverService(.notDrained) }
    guard epoch != UInt64.max else { return .driverService(.invalidEpoch) }
    guard let replacement = BlockDriverRingSet(
      registration: registration, epoch: epoch + 1, pairs: pairs)
    else { return .invalidReplacementRings }
    if let rejection = service.installReplacement(replacement) {
      return .driverService(rejection)
    }
    return nil
  }
}
