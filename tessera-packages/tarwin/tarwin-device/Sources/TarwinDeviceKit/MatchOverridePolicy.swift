// Registry recording and validation of device-policy match overrides
// (DeviceKit.md section 6.5). The policy owner and its authentication live in
// the manager shell; this boundary owns bounded atomic registry state.

/// Who installed one node's override set. Section 6.5 admits exactly these
/// origins: the device maker's certified-device policy, or the user while the
/// system is in developer mode.
public enum MatchOverrideOrigin: Equatable, Sendable {
  case certifiedDevicePolicy
  case developerModeUser
}

/// The complete override set recorded for one node. Keeping the origin with
/// the overrides makes the registry record and its mandatory log entry
/// unambiguous when developer policy replaces certified policy.
public struct MatchOverridePolicy: Equatable, Sendable {
  public let origin: MatchOverrideOrigin
  public let overrides: [MatchOverride]

  public init(origin: MatchOverrideOrigin, overrides: [MatchOverride]) {
    self.origin = origin
    self.overrides = overrides
  }
}

public enum MatchOverrideRejection: Equatable, Sendable {
  /// The node does not exist, or has already reached Removed.
  case unknownNode
  /// A node's active policy is bounded at sixteen entries so registry memory
  /// remains proportional to the bounded node inventory rather than to the
  /// length or history of policy input.
  case tooManyOverrides
  /// Pin/exclude identities must be nonempty and at most 128 UTF-8 bytes in
  /// each position. Empty identities cannot name a driver; longer input is
  /// not registry state, however much memory the caller supplied.
  case malformedIdentity
  /// The exact same override appears twice. Repetition has no additional
  /// meaning and would only make policy replacement ambiguous.
  case duplicateOverride
  /// At most one pin can exist in one complete policy replacement.
  case multiplePins
  /// A pin and an exclusion of the same driver cannot both express the
  /// policy. The exclusion would win under application order, making the pin
  /// false evidence of what the manager will do.
  case conflictingPinAndExclusion
}

/// Validate one complete replacement set before the registry commits it.
/// Validation is deliberately independent of the current value so an invalid
/// replacement can never partially mutate the recorded policy.
public func validateMatchOverrides(_ overrides: [MatchOverride]) -> MatchOverrideRejection? {
  guard overrides.count <= 16 else { return .tooManyOverrides }
  var pin: (package: String, driver: String)?
  var exclusions: [(package: String, driver: String)] = []
  for index in overrides.indices {
    let override = overrides[index]
    for prior in overrides[..<index] where prior == override { return .duplicateOverride }
    switch override {
    case .pin(let package, let driver):
      guard !package.isEmpty, !driver.isEmpty,
        package.utf8.count <= 128, driver.utf8.count <= 128
      else { return .malformedIdentity }
      guard pin == nil else { return .multiplePins }
      pin = (package, driver)
    case .exclude(let package, let driver):
      guard !package.isEmpty, !driver.isEmpty,
        package.utf8.count <= 128, driver.utf8.count <= 128
      else { return .malformedIdentity }
      exclusions.append((package, driver))
    case .preferGeneric:
      break
    }
  }
  if let pin {
    for exclusion in exclusions
    where exclusion.package == pin.package && exclusion.driver == pin.driver {
      return .conflictingPinAndExclusion
    }
  }
  return nil
}
