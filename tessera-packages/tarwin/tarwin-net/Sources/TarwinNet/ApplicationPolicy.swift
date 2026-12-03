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

/// Per-application interface policy state of one worker (Tarwin §21.3 rule
/// 2). A worker serves one interface generation, so "which interfaces an
/// application may use" is one bit per application here: whether it may use
/// this interface. Every lookup is by application or endpoint identity;
/// nothing scans endpoints that belong to other applications.
struct ApplicationPolicyState {
  /// Applications the network service has barred from this interface.
  var denied: Set<UInt64> = []
  /// Owning application of each endpoint object.
  var applicationOfEndpoint: [UInt64: UInt64] = [:]
  /// Live endpoint objects of each application: what a denial revokes.
  var endpointsOfApplication: [UInt64: Set<UInt64>] = [:]
  /// Endpoints whose traffic state a denial removed. They stay unusable for
  /// the rest of the object's life even when the application is allowed
  /// again: their transport state is gone.
  var revoked: Set<UInt64> = []

  mutating func attribute(_ koid: UInt64, to application: UInt64) {
    applicationOfEndpoint[koid] = application
    endpointsOfApplication[application, default: []].insert(koid)
  }

  mutating func forget(_ koid: UInt64) {
    revoked.remove(koid)
    guard let application = applicationOfEndpoint.removeValue(forKey: koid) else { return }
    endpointsOfApplication[application]?.remove(koid)
    if endpointsOfApplication[application]?.isEmpty == true {
      endpointsOfApplication[application] = nil
    }
  }

  func refuses(_ koid: UInt64) -> Bool {
    if revoked.contains(koid) { return true }
    guard !denied.isEmpty, let application = applicationOfEndpoint[koid] else { return false }
    return denied.contains(application)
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
      applicationPolicy.denied.remove(application)
      return
    }
    guard applicationPolicy.denied.insert(application).inserted else { return }
    revokeClosingStreams(application: application)
    guard let owned = applicationPolicy.endpointsOfApplication[application] else { return }
    for koid in owned { revokeEndpoint(koid) }
    cancelOperations(endpoints: owned)
  }

  /// Whether `application` may currently use this interface.
  public func applicationInterfaceAccess(_ application: UInt64) -> Bool {
    !applicationPolicy.denied.contains(application)
  }

  /// The application an endpoint object is attributed to.
  public func endpointApplication(_ koid: UInt64) -> UInt64? {
    applicationPolicy.applicationOfEndpoint[koid]
  }

  /// Whether policy refuses traffic on this endpoint: its application is
  /// barred from the interface, or a past denial already revoked it.
  public func endpointPolicyRefuses(_ koid: UInt64) -> Bool {
    applicationPolicy.refuses(koid)
  }
}
