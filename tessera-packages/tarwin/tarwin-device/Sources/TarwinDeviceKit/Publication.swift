// Driver-published nodes and declared power dependencies (DeviceKit.md
// sections 5.3, 9.1). Pure decision logic: the manager shell owns driver
// process identity, NodeHandle wiring and registry mutation. This file
// decides whether one `publish`, `unpublish` or `declareDependency` request
// from a driver may proceed.

/// The kinds of power-plane dependency a driver may declare (section 5.3:
// "power, clocks, resets or interconnect bandwidth"). The specification
/// names `DependencyKind` without enumerating it; these four are exactly the
/// resources the power plane is defined over (DV-026).
public enum DependencyKind: String, Equatable, Sendable {
  case power = "power"
  case clock = "clock"
  case reset = "reset"
  case interconnect = "interconnect"
}

/// What a driver says about one child node it publishes. The manager, not
/// the driver, assigns the registry identifier and derives the stable
/// identifier from the parent's stable identifier, the bus-local address or
/// serial the driver supplies, and the system's device salt (section 5.1);
/// this type is only the driver's input to that derivation.
public struct NodeDescriptionInput: Equatable, Sendable {
  public let name: String
  /// The bus-local position of the child (a USB port number, a function
  /// number, an I2C address) as the driver reports it. Opaque bytes here;
  /// `derivePublishedStableNodeID` mixes them into the stable-ID derivation
  /// verbatim.
  public let busLocalAddress: [UInt8]
  /// The device's serial number bytes where the bus exposes one; empty
  /// otherwise. Position-only stable IDs are weaker but exactly what
  /// section 5.1 requires for devices without a serial.
  public let serial: [UInt8]
  public let properties: [String: PropertyValue]

  public init(
    name: String, busLocalAddress: [UInt8], serial: [UInt8] = [],
    properties: [String: PropertyValue]
  ) {
    self.name = name
    self.busLocalAddress = busLocalAddress
    self.serial = serial
    self.properties = properties
  }
}

public enum PublicationRejection: Equatable, Sendable {
  /// The driver is not bound to the node it named as the parent. A driver
  /// reaches only what it was granted (section 18.1): publishing under
  /// somebody else's node is never a driver mistake the manager may honor.
  case notParentDriver
  /// The parent is gone; nothing may appear under it.
  case parentRemoved
  /// The child description has an empty name or no bus-local address, so no
  /// stable identity or diagnostic name can be derived for it.
  case malformedDescription
  /// The node being unpublished was not published by the requesting driver.
  case notPublisher
  /// The node being unpublished is already gone.
  case alreadyRemoved
  /// The dependent node is not one the requesting driver is bound to.
  case notDependentDriver
  /// The dependency target does not exist in the registry.
  case unknownDependencyTarget
  /// The dependency would close a power-plane cycle (section 5.3 is an
  /// ordering for suspend and resume; a cycle has no order).
  case dependencyCycle
}

/// The publication authority the manager has already established for the
/// requesting driver, passed in as typed evidence: the identifiers of the
/// nodes the driver is bound to, and the identifiers of the nodes it has
/// itself published (and not yet unpublished). Both are required because a
/// bus driver's children include nodes it published under its own node, and
/// a driver serving several nodes in the shared process model publishes
/// under each of them.
public struct PublicationAuthority: Equatable, Sendable {
  public let boundNodes: Set<UInt64>
  public let publishedNodes: Set<UInt64>

  public init(boundNodes: Set<UInt64>, publishedNodes: Set<UInt64>) {
    self.boundNodes = boundNodes
    self.publishedNodes = publishedNodes
  }

  /// The nodes this driver may act on: nodes it drives directly and nodes
  /// it created. Publication under a node it merely published is admissible
  /// only where it is also bound — a class driver binds to a device another
  /// driver published, and only binding carries authority over the node.
  public func drives(_ node: UInt64) -> Bool { boundNodes.contains(node) }
}

/// Validate one `publish` request. `parentStateRemoved` is the registry's
/// fact about the parent. On success the shell inserts the node under the
/// parent with the requesting driver recorded as its publisher.
public func evaluatePublish(
  parent: UInt64, description: NodeDescriptionInput, authority: PublicationAuthority,
  parentStateRemoved: Bool
) -> PublicationRejection? {
  guard authority.drives(parent) else { return .notParentDriver }
  guard !parentStateRemoved else { return .parentRemoved }
  guard !description.name.isEmpty, !description.busLocalAddress.isEmpty,
    description.busLocalAddress.count <= StableNodeIdentityLimits.busLocalAddressBytes,
    description.serial.count <= StableNodeIdentityLimits.serialBytes
  else { return .malformedDescription }
  return nil
}

/// Validate one `unpublish` request. The manager removes the child's whole
/// provider-plane subtree through the removal path (section 8.7): a bus
/// driver reporting a gone device cannot selectively keep that device's own
/// children alive, because their provider is gone. `publisher` is the
/// driver the registry recorded when the node was published.
public func evaluateUnpublish(
  node: UInt64, publisher: UInt64, requestingDriver: UInt64,
  nodeStateRemoved: Bool
) -> PublicationRejection? {
  guard !nodeStateRemoved else { return .alreadyRemoved }
  guard publisher == requestingDriver else { return .notPublisher }
  return nil
}

/// Validate one `declareDependency(on:kind:)` request. The dependent is the
/// node the driver names first; only a driver bound to that node may extend
/// its power-plane edges, because the edge changes when the whole system
/// suspends and resumes the device (section 16.3). `wouldCycle` is the
/// registry's reachability fact: true when the target already depends on
/// the dependent through any power-plane path.
public func evaluateDeclareDependency(
  dependent: UInt64, target: UInt64, authority: PublicationAuthority,
  targetExists: Bool, wouldCycle: Bool
) -> PublicationRejection? {
  guard authority.drives(dependent) else { return .notDependentDriver }
  guard targetExists else { return .unknownDependencyTarget }
  guard !wouldCycle else { return .dependencyCycle }
  return nil
}
