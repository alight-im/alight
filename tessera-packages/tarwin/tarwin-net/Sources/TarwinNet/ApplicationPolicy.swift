import TarwinNetIPv6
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

