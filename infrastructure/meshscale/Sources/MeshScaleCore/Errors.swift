import Foundation

/// Errors MeshScale surfaces to callers. Internal failures that never cross
/// an API boundary stay as ordinary thrown `Error` values at their site.
public enum MeshScaleError: Error, Sendable, Equatable {
  /// A peer presented a setup key or token the control plane rejected.
  case unauthorized(String)
  /// The control plane has no room left in the address pool.
  case addressPoolExhausted
  /// A name, key or packet could not be parsed.
  case malformed(String)
  /// The peer is not enrolled, or the enrollment was revoked.
  case notEnrolled
  /// The device already belongs to a control plane — agents hold exactly
  /// one enrollment; switch requires an explicit reset.
  case alreadyEnrolled
  /// A WireGuard peer session failed or timed out.
  case sessionFailed(String)
  /// The local tunnel device could not be created or configured.
  case tunnelUnavailable(String)
  /// A signal or relay message failed its cryptographic checks.
  case cryptographicFailure(String)
  /// The request asks for something another peer already holds, such as
  /// its Magic DNS name.
  case conflict(String)
  /// A service the control plane depends on — the key authority, the TCS
  /// gate — could not be reached or refused the operation.
  case unavailable(String)
}
