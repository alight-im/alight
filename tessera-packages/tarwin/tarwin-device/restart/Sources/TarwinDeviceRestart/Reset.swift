/// Device reset mechanisms available to a slot (Tarwin §19.2 and §19.6).
/// The platform evidence is supplied by the kernel/registry; the manager does
/// not infer capability from device class.
public struct DeviceResetCapabilities: Equatable, Sendable {
  public let functionLevel: Bool
  public let bus: Bool
  public let platform: Bool

  public init(functionLevel: Bool, bus: Bool, platform: Bool) {
    self.functionLevel = functionLevel
    self.bus = bus
    self.platform = platform
  }

  public var hasAny: Bool { functionLevel || bus || platform }
}

public enum DeviceResetKind: UInt8, Equatable, Sendable {
  case functionLevel = 1
  case bus = 2
  case platform = 3
}

public enum DeviceResetOutcome: Equatable, Sendable {
  /// The reset completed and the device is in its reset state.
  case succeeded
  /// The mechanism ran or was rejected and did not reset the device. The next
  /// stronger mechanism may be tried.
  case failed
  /// The answer was lost or the device stopped responding during the reset.
  /// The operation may have happened, so the same mechanism is retried rather
  /// than escalating past a possibly half-completed reset.
  case uncertain
}

public enum DeviceResetDirection: Equatable, Sendable {
  case attempt(DeviceResetKind)
  case retry(DeviceResetKind)
  case complete(DeviceResetKind)
  /// No available mechanism can reset the device. Tarwin's no-compromise rule
  /// means the device cannot be offered for transparent driver restart.
  case unavailable
}

/// Reset escalation for containment. Function-level reset is the least
/// disruptive and therefore first when the function exposes it; bus reset is
/// next; platform reset is the last resort. Escalation happens only after a
/// definite failure. An uncertain answer repeats the same mechanism because
/// the device may already be inside that reset.
public struct DeviceResetPlan: Equatable, Sendable {
  public let capabilities: DeviceResetCapabilities
  public private(set) var current: DeviceResetKind?
  public private(set) var completed: DeviceResetKind?
  private var failedKinds: Set<DeviceResetKind> = []

  public init(capabilities: DeviceResetCapabilities) {
    self.capabilities = capabilities
  }

  private func available(_ kind: DeviceResetKind) -> Bool {
    guard !failedKinds.contains(kind) else { return false }
    switch kind {
    case .functionLevel: return capabilities.functionLevel
    case .bus: return capabilities.bus
    case .platform: return capabilities.platform
    }
  }

  private func firstAvailable() -> DeviceResetKind? {
    if available(.functionLevel) { return .functionLevel }
    if available(.bus) { return .bus }
    if available(.platform) { return .platform }
    return nil
  }

  /// The first reset attempt, or `.unavailable` when no mechanism exists.
  @discardableResult
  public mutating func begin() -> DeviceResetDirection {
    guard completed == nil else { return .complete(completed!) }
    guard let kind = firstAvailable() else { return .unavailable }
    current = kind
    return .attempt(kind)
  }

  /// Consume the outcome of the current attempt and decide the next step.
  @discardableResult
  public mutating func finish(
    _ kind: DeviceResetKind, outcome: DeviceResetOutcome
  ) -> DeviceResetDirection {
    guard current == kind, completed == nil else {
      if let completed { return .complete(completed) }
      return current.map { .retry($0) } ?? .unavailable
    }
    switch outcome {
    case .succeeded:
      completed = kind
      current = nil
      return .complete(kind)
    case .uncertain:
      return .retry(kind)
    case .failed:
      failedKinds.insert(kind)
      current = nil
      guard let next = firstAvailable() else { return .unavailable }
      current = next
      return .attempt(next)
    }
  }
}
