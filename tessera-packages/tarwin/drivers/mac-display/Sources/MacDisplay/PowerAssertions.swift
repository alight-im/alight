import MacPowerHost

/// The display service's narrow boundary into the host's centralized power
/// assertion owner. Implementations must make each transition all-or-nothing:
/// a failed activation leaves no assertion active, and a failed deactivation
/// leaves the exact assertion active so a later reconciliation retries it.
public protocol MacDisplayScanoutPowerAssertions: Sendable {
  func setScanoutPowerAssertionActive(_ active: Bool) throws
}

extension MacPowerAssertionController: MacDisplayScanoutPowerAssertions {
  /// Scanout owns the user-idle display assertion rather than taking a second
  /// assertion in AppKit or the window server. IOKit's display assertion also
  /// prevents user-idle system sleep while not blocking lid close, explicit
  /// user sleep, low-battery sleep or thermal sleep.
  public func setScanoutPowerAssertionActive(_ active: Bool) throws {
    try setActive(active, kind: .userIdleDisplaySleep)
  }
}
