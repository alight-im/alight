import TarwinNetIPv6
extension NetWorker {
  /// Install the network service's decision on whether `application` may
  /// use this worker's interface. Application 0 names endpoints created
  /// without an application identity.
  ///
  /// A denial takes effect before this returns: the application's existing
  /// endpoints on this interface lose their transport state without one
  /// more packet leaving (no FIN, no RST, no leave report), their in-flight
  /// operations complete Cancelled, and later calls on them are refused.
  /// Allowing the application again admits new endpoints only. False means
  /// the fixed policy memory has no record for a newly denied application
  /// and nothing changed (decision NET-168).
  @discardableResult
  public func setApplicationInterfaceAccess(
    application: UInt64, allowed: Bool, authority: NetworkAuthority
  ) -> Bool {
    if allowed {
      applicationPolicy.allow(application)
      return true
    }
    switch applicationPolicy.deny(application) {
    case .full:
      return false
    case .unchanged:
      return true
    case .denied:
      break
    }
    revokeClosingStreams(application: application)
    // Revocation marks each member but does not unlink or forget it, so the
    // policy table's own endpoint chain remains the exact iteration memory.
    var endpoint = applicationPolicy.firstEndpoint(of: application)
    while let koid = endpoint {
      endpoint = applicationPolicy.endpoint(after: koid)
      revokeEndpoint(koid)
    }
    cancelOperations(application: application)
    return true
  }

  /// Whether `application` may currently use this interface.
  public func applicationInterfaceAccess(_ application: UInt64) -> Bool {
    !applicationPolicy.isDenied(application)
  }

  /// The application an endpoint object is attributed to.
  public func endpointApplication(_ koid: UInt64) -> UInt64? {
    applicationPolicy.application(of: koid)
  }

  /// Whether policy refuses traffic on this endpoint: its application is
  /// barred from the interface, or a past denial already revoked it.
  public func endpointPolicyRefuses(_ koid: UInt64) -> Bool {
    applicationPolicy.refuses(koid)
  }
}
