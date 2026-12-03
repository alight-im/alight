import TarwinObject

/// Proof that the caller presented the registered `Power` resource (Tarwin
/// §9.4): the authority for system sleep, reboot, shutdown and CPU and
/// device power policy. Every operation of `PowerResourcePolicy` that the
/// power service starts takes one; kernel-internal consequences (a process
/// exits, a CPU goes offline, a sleep finishes) do not.
public struct PowerAuthority {
  /// nil when `resource` is not the registered Power resource.
  public init?(resource: borrowing ObjectHeader, directory: borrowing ResourceDirectory) {
    guard directory.authorizes(resource, kind: .power) else { return nil }
  }
}
