// Removal and hot-unplug sequencing (DeviceKit.md section 8.7). Pure
// sequencing logic: the manager shell performs driver calls, kernel removal
// completion and registry mutation in the order this script prescribes.

/// One driver-lifecycle operation in provider-plane removal order.
public enum RemovalStep: Equatable, Sendable {
  /// Orderly removal only: ask the driver to quiesce and release its client
  /// sessions before the device disappears.
  case prepareForRemoval(node: UInt64)
  /// Stop the driver with `StopReason.removed`. Surprise removal reaches this
  /// step directly; orderly removal reaches it after every prepare phase.
  case stopRemoved(node: UInt64)
}

extension DeviceKitRegistry {
  /// Section 8.7 removal order. The provider plane is always leaf-to-root.
  /// Orderly removal is two phases — every `prepareForRemoval` leaf-to-root,
  /// then every `stop(.Removed)` in the same order — so no provider is
  /// prepared while its children still depend on it, and no child is left
  /// running after its provider has stopped. Surprise removal skips
  /// `prepareForRemoval` entirely; the kernel independently completes
  /// outstanding requests with `DeviceRemoved` before the manager executes
  /// these stops (DV-020).
  public func removalScript(root: UInt64, ordering: RemovalOrdering) -> [RemovalStep] {
    let order = removalOrder(root: root)
    guard !order.isEmpty else { return [] }
    switch ordering {
    case .orderly:
      return order.map { .prepareForRemoval(node: $0) }
        + order.map { .stopRemoved(node: $0) }
    case .surprise:
      return order.map { .stopRemoved(node: $0) }
    }
  }
}
