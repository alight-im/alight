// Family endpoint registration authority (DeviceKit.md sections 4.3 and
// 9.1). Pure decision logic: the manager shell owns endpoint objects, RIDL
// implementation validation and registry mutation. This file decides whether
// one DriverContext.register request may create an endpoint.

public enum FamilyRegistrationRejection: Equatable, Sendable {
  /// The family name is empty. Family names are exact registered protocol
  /// names; whitespace or normalization is not invented here.
  case malformedFamily
  /// The driver is neither bound to the node nor its publisher. Section 4.3
  /// makes publication and endpoint registration the same driver's job, so
  /// both forms of ownership are valid, and no other form is.
  case notNodeDriver
  /// The node is gone; an endpoint to it cannot appear after removal.
  case nodeRemoved
  /// The family is not in the Driver API version catalog the manager is
  /// serving. Unknown families fail closed because devices of a class with
  /// no family in the current version cannot be supported (section 15).
  case unknownFamily
  /// The driver package did not declare this family in `offers`. Registration
  /// cannot widen the launch-time sandbox beyond its manifest (section 18.1).
  case undeclaredFamily
  /// A node offers a family at most once. Re-registration would make client
  /// connection routing ambiguous and could replace a live endpoint behind
  /// existing clients.
  case duplicateEndpoint
}

/// Validate one `DriverContext.register` request.
///
/// - `authority` is the requesting driver's exact bound/published-node
///   inventory (the same typed evidence used for publication).
/// - `offeredFamilies` is the `offers` set of the driver entry selected at
///   match time, not the package-wide union of unrelated driver entries.
/// - `apiFamilies` is the complete catalog for the Driver API version the
///   driver targets. Compatibility layers own differences inside the window;
///   this evaluator intentionally has no version-dependent special cases.
/// - `existingFamilies` is the registry's family set already present on the
///   node, whether registered by this driver or inherited from an earlier
///   endpoint registration attempt.
///
/// Validation order is fail-closed: shape and ownership are evaluated before
/// catalog/policy facts, and existence of a conflicting endpoint is checked
/// last. The exact rejection is diagnostic evidence, not authority.
public func evaluateRegisterFamily(
  family: String,
  node: UInt64,
  authority: PublicationAuthority,
  nodeStateRemoved: Bool,
  apiFamilies: Set<String>,
  offeredFamilies: Set<String>,
  existingFamilies: Set<String>
) -> FamilyRegistrationRejection? {
  guard !family.isEmpty else { return .malformedFamily }
  guard authority.boundNodes.contains(node) || authority.publishedNodes.contains(node) else {
    return .notNodeDriver
  }
  guard !nodeStateRemoved else { return .nodeRemoved }
  guard apiFamilies.contains(family) else { return .unknownFamily }
  guard offeredFamilies.contains(family) else { return .undeclaredFamily }
  guard !existingFamilies.contains(family) else { return .duplicateEndpoint }
  return nil
}

public enum DriverFamilyConnectionRejection: Equatable, Sendable {
  /// The family name is empty.
  case malformedFamily
  /// The consumer node identity is zero and therefore cannot own a launch
  /// grant.
  case zeroConsumerNode
  /// The family is absent from the Driver API catalog being served.
  case unknownFamily
  /// The family exists but section 18.4 does not allow any driver to consume
  /// it, regardless of what a malformed manifest declares.
  case familyNotDriverAccessible
  /// The selected driver entry did not declare the family in `uses`.
  case undeclaredUse
  /// The launch inventory has no exact endpoint grant for this consumer node
  /// and family. A grant belonging to another node of the same shared process
  /// is not authority for this node (section 8.6).
  case endpointNotGranted
  /// The target node handle does not resolve to a live registry node.
  case unknownTargetNode
  /// The target existed when the handle was minted but has since been removed.
  case targetNodeRemoved
  /// The target node is live but has no registered endpoint for this family.
  case endpointUnavailable
}

/// Validate one driver-side `DriverContext.connect(family:node:)` request.
///
/// The shell must already have authenticated the caller as the driver context
/// bound to `consumerNode`; this evaluator does not prove that principal. It
/// then requires the exact driver entry's `uses` set and the launch
/// inventory's endpoint grants. Authority is evaluated before target
/// lookup so an unauthorized driver cannot use connection errors to probe
/// the registry. A live target must actually have registered the family:
/// connecting never fabricates an endpoint for a device whose driver has not
/// published one. Provider-plane suitability and family-specific session
/// policy remain family composition decisions above this boundary.
public func evaluateDriverConnectFamily(
  family: String,
  consumerNode: UInt64,
  target: NodeInfo?,
  apiFamilies: Set<String>,
  usedFamilies: Set<String>,
  endpointGrants: Set<DriverFamilyEndpointGrant>
) -> DriverFamilyConnectionRejection? {
  guard !family.isEmpty else { return .malformedFamily }
  guard consumerNode != 0 else { return .zeroConsumerNode }
  guard apiFamilies.contains(family) else { return .unknownFamily }
  guard FamilyAuthority.admitsDriverUse(family) else { return .familyNotDriverAccessible }
  guard usedFamilies.contains(family) else { return .undeclaredUse }
  guard endpointGrants.contains(DriverFamilyEndpointGrant(node: consumerNode, family: family))
  else { return .endpointNotGranted }
  guard let target, target.id != 0 else { return .unknownTargetNode }
  guard target.state != .removed else { return .targetNodeRemoved }
  guard target.families.contains(family) else { return .endpointUnavailable }
  return nil
}
