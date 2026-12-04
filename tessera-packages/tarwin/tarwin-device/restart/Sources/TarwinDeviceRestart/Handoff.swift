import TarwinDeviceKit

/// Exact identity of one driver binary for restart-state purposes. `version`
/// is the package version string DeviceKit already carries; equality is exact
/// because §8.5.2 says the region is zeroed when the driver's version changes,
/// not when a semantic-version comparison considers it compatible.
public struct DriverVersionIdentity: Equatable, Hashable, Sendable {
  public let package: String
  public let driver: String
  public let version: String

  public init?(package: String, driver: String, version: String) {
    guard !package.isEmpty, !driver.isEmpty, !version.isEmpty else { return nil }
    self.package = package
    self.driver = driver
    self.version = version
  }
}

public struct RestartStateHandoffPreparation: Equatable, Sendable {
  public let memory: MemoryObjectHandle
  /// True when the manager must finish zeroing the object before the
  /// replacement is started. The effects of the orchestrator are ordered, so
  /// the start effect must not be executed before this one completes.
  public let zeroRequired: Bool
  /// True when the same driver version is inheriting the object after a prior
  /// instance reached Running. This decides whether `RestartInfo.state` is the
  /// memory handle or nil; a zeroed object means no prior state survived.
  public let preserved: Bool

  public init(memory: MemoryObjectHandle, zeroRequired: Bool, preserved: Bool) {
    self.memory = memory
    self.zeroRequired = zeroRequired
    self.preserved = preserved
  }
}

/// Manager-side custody of the restart-state Memory object across driver
/// instances (DeviceKit §8.5.2). The object itself is created, mapped and
/// zeroed by the manager shell through its memory capabilities; this value is
/// the exact version transition rule and cannot confuse a replacement for the
/// same binary with one whose state must be invalidated.
public struct RestartStateHandoffController: Equatable, Sendable {
  public let memory: MemoryObjectHandle
  public let byteCount: Int
  private var runningVersion: DriverVersionIdentity?
  private var instanceReachedRunning = false

  public init?(memory: MemoryObjectHandle, byteCount: Int) {
    guard byteCount >= RestartStateLimits.minimumBytes,
      byteCount <= RestartStateLimits.maximumBytes
    else { return nil }
    self.memory = memory
    self.byteCount = byteCount
  }

  /// Record the first successful start. The first launch never inherits state;
  /// the object starts zeroed by construction.
  public mutating func initialStartSucceeded(version: DriverVersionIdentity) {
    runningVersion = version
    instanceReachedRunning = true
  }

  /// Decide what the replacement may inherit. No mutation happens here: if the
  /// replacement itself fails before Running, a later attempt still evaluates
  /// against the last instance that actually reached Running.
  public func prepareReplacement(
    version: DriverVersionIdentity
  ) -> RestartStateHandoffPreparation {
    let sameVersion = runningVersion == version
    let zero = !sameVersion
    return RestartStateHandoffPreparation(
      memory: memory, zeroRequired: zero, preserved: sameVersion && instanceReachedRunning)
  }

  /// The replacement reached Running. Its version becomes the version any
  /// later replacement compares against.
  public mutating func replacementStartSucceeded(version: DriverVersionIdentity) {
    runningVersion = version
    instanceReachedRunning = true
  }

  /// The binding is gone. A future binding of the same object must not treat
  /// bytes of an older driver incarnation as inherited state.
  public mutating func invalidate() {
    runningVersion = nil
    instanceReachedRunning = false
  }
}
