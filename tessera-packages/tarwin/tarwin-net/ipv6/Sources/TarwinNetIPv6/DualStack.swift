/// Dual-stack endpoint-surface normalization (Tarwin §21.1 and LibTessera
/// §15). Wire tuples remain family-exact inside the network stack; only an
/// IPv6 endpoint surface may spell IPv4 traffic as ::ffff/96. Keeping these
/// transformations in one pure value makes bind, connect, accept and
/// receive rendering apply one rule rather than four approximate copies.

public enum DualStackEnd {
  case local
  case remote
}

/// The family and dual-stack mode fixed for one endpoint. `dualStack` is
/// meaningful only on IPv6 TCP/UDP endpoint objects; the transport check is
/// the endpoint layer's, while this value owns the address semantics.
public struct DualStackEndpointSurface: Equatable, Sendable {
  public let family: IpFamily
  public let dualStack: Bool

  public init(family: IpFamily, dualStack: Bool = false) {
    self.family = family
    self.dualStack = family == .v6 && dualStack
  }

  /// Whether `surface` has this endpoint surface's address family.
  public func validSurface(_ surface: NetAddress) -> Bool { surface.family == family }

  /// Normalize an endpoint-surface remote into its wire address. On a
  /// dual-stack IPv6 endpoint, and only there, ::ffff/96 means an IPv4 wire
  /// destination. Every other tuple remains family-exact. Nil means the
  /// address is not even in the endpoint's family.
  public func wireRemote(surface remote: NetAddress) -> NetAddress? {
    guard validSurface(remote) else { return nil }
    if dualStack, let mapped = remote.mappedV4 { return mapped }
    return remote
  }

  /// Normalize a local binding for an already normalized wire remote.
  /// A dual-stack wildcard binding admits either family; a mapped binding is
  /// the corresponding IPv4 binding. Native IPv6 and IPv4 bindings never
  /// cross families. Nil means the binding cannot source this wire flow.
  public func wireLocal(bound: NetAddress?, wireRemote remote: NetAddress) -> NetAddress? {
    guard let bound else { return .unspecified(remote.family) }
    guard validSurface(bound) else { return nil }
    if dualStack, bound.isV6, bound.mappedV4 != nil, remote.isV6 { return nil }
    if bound.family == remote.family { return bound }
    guard dualStack, bound.isV6, !remote.isV6 else { return nil }
    if bound.isUnspecified { return .unspecified(.v4) }
    return bound.mappedV4
  }

  /// The IPv4 wire tuple shadowed by an IPv6 dual-stack local binding.
  /// Only a wildcard or explicitly mapped binding captures IPv4; native
  /// IPv6 never aliases into IPv4 ownership.
  public func shadowLocal(surface local: NetAddress) -> NetAddress? {
    guard dualStack, local.isV6 else { return nil }
    if local.isUnspecified { return .unspecified(.v4) }
    return local.mappedV4
  }

  /// Endpoint-surface spelling of a wire tuple. IPv4 tuples owned by a
  /// dual-stack IPv6 endpoint are ::ffff/96 addresses; every other tuple is
  /// already in the endpoint family's spelling.
  public func surfaceAddress(wire: NetAddress) -> NetAddress {
    if dualStack, !wire.isV6, let mapped = wire.v4Mapped { return mapped }
    return wire
  }

  /// Locality evidence for a surface binding. A mapped address is the IPv4
  /// address it names when dual-stack is enabled; otherwise the surface
  /// tuple itself is authoritative.
  public func localOnlyEvidence(surface local: NetAddress) -> NetAddress {
    if dualStack, let mapped = local.mappedV4 { return mapped }
    return local
  }

  /// The exact wire-family local port claims a bound dual-stack endpoint
  /// must own. The first element is the surface tuple's own family; the
  /// optional second is its IPv4 shadow. Both are claims even though wire
  /// input reaches only the shadow: ownership of the surface tuple prevents
  /// a same-family endpoint from silently splitting the port namespace.
  public func portClaims(surface local: NetAddress) -> (primary: NetAddress, shadow: NetAddress?)? {
    guard validSurface(local) else { return nil }
    return (local, shadowLocal(surface: local))
  }
}

/// The conflict relation between two local bindings in one transport port
/// namespace. Socket wildcard semantics are family-width exact after the
/// dual-stack shadow expansion above: a wildcard overlaps every binding of
/// the same family and port; two distinct exact addresses do not overlap.
public enum DualStackPortRelation: Equatable, Sendable {
  case disjoint
  case overlap
}

public func dualStackPortRelation(
  _ first: NetAddress, _ firstPort: UInt16, _ second: NetAddress, _ secondPort: UInt16
) -> DualStackPortRelation {
  guard firstPort == secondPort, first.family == second.family else { return .disjoint }
  return first == second || first.isUnspecified || second.isUnspecified ? .overlap : .disjoint
}

/// Whether two endpoint bindings conflict after dual-stack shadow expansion.
/// `reuse` is the socket-standard sharing gate supplied by the endpoint layer;
/// strict listeners pass false for it. This function is only the tuple
/// relation: ReuseAddress policy remains endpoint composition.
public func dualStackBindingsConflict(
  firstSurface: NetAddress, firstPort: UInt16, first: DualStackEndpointSurface,
  secondSurface: NetAddress, secondPort: UInt16, second: DualStackEndpointSurface,
  reusePermitted: Bool = false
) -> Bool? {
  guard let firstClaims = first.portClaims(surface: firstSurface),
    let secondClaims = second.portClaims(surface: secondSurface)
  else { return nil }
  if reusePermitted { return false }
  if dualStackPortRelation(firstClaims.primary, firstPort, secondClaims.primary, secondPort)
    == .overlap
  { return true }
  if let shadow = firstClaims.shadow,
    dualStackPortRelation(shadow, firstPort, secondClaims.primary, secondPort) == .overlap
  { return true }
  if let shadow = secondClaims.shadow,
    dualStackPortRelation(firstClaims.primary, firstPort, shadow, secondPort) == .overlap
  { return true }
  if let firstShadow = firstClaims.shadow, let secondShadow = secondClaims.shadow,
    dualStackPortRelation(firstShadow, firstPort, secondShadow, secondPort) == .overlap
  { return true }
  return false
}
