import TarwinObject

/// Proof that the caller presented the `Network` resource (Tarwin §9.4,
/// §21.3 rule 2). The only way to make one is from a resource object the
/// boot-time resource directory registered as `network`, so an integer or an
/// entitlement bit can never stand in for it.
public struct NetworkAuthority {
  /// nil when `resource` is not the registered Network resource.
  public init?(resource: borrowing ObjectHeader, directory: borrowing ResourceDirectory) {
    guard directory.authorizes(resource, kind: .network) else { return nil }
  }
}

extension NetWorker {
  /// Install the network service's decision on whether `application` may
  /// use this worker's interface. Application 0 names endpoints created
  /// without an application identity.
  ///
  /// A denial takes effect before this returns: the application's existing
  /// endpoints on this interface lose their transport state without one
  /// more packet leaving (no FIN, no RST, no leave report), their in-flight
  /// operations complete Cancelled, and later calls on them are refused.
  /// Allowing the application again admits new endpoints only.
  public func setApplicationInterfaceAccess(
    application: UInt64, allowed: Bool, authority: NetworkAuthority
  ) {
    if allowed {
      applicationPolicy.allow(application)
      return
    }
    guard applicationPolicy.deny(application) else { return }
    revokeClosingStreams(application: application)
    let owned = applicationPolicy.endpoints(of: application)
    guard !owned.isEmpty else { return }
    for koid in owned { revokeEndpoint(koid) }
    cancelOperations(endpoints: owned)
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
