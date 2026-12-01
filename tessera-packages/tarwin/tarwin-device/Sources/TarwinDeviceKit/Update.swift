// Driver updates (DeviceKit.md section 8.8). Pure decision logic: the
// manager shell owns installation notices, outstanding-request accounting,
// process replacement and the kernel restart path.

/// Stop reasons of the Driver protocol (section 8.2).
public enum StopReason: String, Equatable, Sendable {
  case unbind = "Unbind"
  case removed = "Removed"
  case update = "Update"
  case shutdown = "Shutdown"
  case restartRequested = "RestartRequested"
}

/// One newly installed driver version awaiting its node's idle point.
public struct DriverUpdateOffer: Equatable, Sendable {
  public let package: String
  public let driver: String
  public let version: String
  public let packageDigest: UInt64
  public let driverAPI: DriverAPIVersion

  public init(
    package: String, driver: String, version: String, packageDigest: UInt64,
    driverAPI: DriverAPIVersion
  ) {
    self.package = package
    self.driver = driver
    self.version = version
    self.packageDigest = packageDigest
    self.driverAPI = driverAPI
  }
}

/// The manager shell starts the ordinary restart path with `StopReason.update`.
/// `zeroRestartState` is exactly the section 8.5.2 rule: the region is zeroed
/// when the driver's version changes.
public struct DriverUpdateInstruction: Equatable, Sendable {
  public let offer: DriverUpdateOffer
  public let stopReason: StopReason
  public let zeroRestartState: Bool

  public init(offer: DriverUpdateOffer, zeroRestartState: Bool) {
    self.offer = offer
    self.stopReason = .update
    self.zeroRestartState = zeroRestartState
  }
}

/// Tracks the section 8.8 idle point: no outstanding requests for a
/// continuous 100 ms. The shell reports installation, every transition of the
// node's outstanding-request count, the idle timer it scheduled, and the end
/// of a replacement it started. Several updates installed before replacement
/// collapse to the latest installed offer (DV-014).
public struct DriverUpdateCoordinator: Equatable, Sendable {
  public static let idleMilliseconds: UInt64 = 100

  private var pending: DriverUpdateOffer?
  private var pendingZeroRestartState = false
  private var idleSince: UInt64?
  private var replacing = false

  public init() {}

  /// Whether an update is waiting for the idle point. This is diagnostic
  /// state for `devicekit status`; it is not authority to start replacement.
  public var waitingForIdle: Bool { pending != nil && !replacing }

  /// Record a newly installed update. `currentVersion` is the version of the
  /// driver instance currently bound to the node. A later installation
  /// supersedes an older still-pending offer; it never stacks two updates.
  @discardableResult
  public mutating func install(
    _ offer: DriverUpdateOffer, currentVersion: String,
    outstandingRequests: UInt64, at now: UInt64
  ) -> DriverUpdateInstruction? {
    pending = offer
    pendingZeroRestartState = offer.version != currentVersion
    if !replacing, idleSince == nil, outstandingRequests == 0 { idleSince = now }
    return evaluate(at: now)
  }

  /// Report the node's outstanding-request count. The shell must report every
  /// zero/nonzero transition; repeated zero reports do not restart the
  /// continuous idle interval.
  @discardableResult
  public mutating func outstandingRequests(
    _ count: UInt64, at now: UInt64
  ) -> DriverUpdateInstruction? {
    guard !replacing else { return nil }
    if count == 0 {
      if idleSince == nil { idleSince = now }
    } else {
      idleSince = nil
    }
    return evaluate(at: now)
  }

  /// Fire the timer the shell scheduled for the current idle deadline.
  /// Replaying or delaying a timer is harmless: only the continuous timestamp
  /// arithmetic decides whether the point has arrived.
  @discardableResult
  public mutating func idleTimer(at now: UInt64) -> DriverUpdateInstruction? {
    evaluate(at: now)
  }

  /// The replacement started by a prior instruction has finished (successfully
  /// or through the restart failure path). If a newer update was installed in
  /// the meantime, its own continuous idle interval starts now; time spent
  /// inside the earlier replacement is not idle time available to it.
  @discardableResult
  public mutating func replacementFinished(
    outstandingRequests: UInt64, at now: UInt64
  ) -> DriverUpdateInstruction? {
    guard replacing else { return nil }
    replacing = false
    idleSince = pending != nil && outstandingRequests == 0 ? now : nil
    return evaluate(at: now)
  }

  private mutating func evaluate(at now: UInt64) -> DriverUpdateInstruction? {
    guard !replacing, let offer = pending, let since = idleSince,
      now &- since >= Self.idleMilliseconds
    else { return nil }
    pending = nil
    idleSince = nil
    replacing = true
    return DriverUpdateInstruction(offer: offer, zeroRestartState: pendingZeroRestartState)
  }
}
