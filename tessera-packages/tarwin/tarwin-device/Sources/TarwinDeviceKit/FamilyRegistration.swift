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
