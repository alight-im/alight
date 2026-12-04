/// IPv6 next-hop selection for a host packet path. The table supplies
/// on-link prefixes and configured gateways; RouterDiscovery supplies the
/// learned routers a composition may install as gateways. Selection itself
/// is deterministic and does not scan unrelated routes.

public enum IPv6NextHop: Equatable, Sendable {
  /// Multicast is sent to its mapped link-layer group address; no neighbor
  /// resolution takes place.
  case multicast(NetAddress)
  /// Resolve this unicast next hop in neighbor discovery. It is the
  /// destination itself when the destination is on-link, otherwise a
  /// gateway.
  case resolve(NetAddress)
  /// The destination cannot be sent: unspecified, loopback handled by the
  /// composition rather than a link, or no covering prefix or gateway.
  case unavailable
}

/// Choose the link next hop for an IPv6 destination. `onLink` is true when
/// a declared prefix covers the destination; passing the table's
/// `onLinkLength(destination) != nil` keeps this function independent of
/// the table implementation. A gateway must already be valid unicast.
public func selectIPv6NextHop(
  destination: NetAddress, onLink: Bool, gateway: NetAddress?
) -> IPv6NextHop {
  guard destination.isV6, !destination.isUnspecified, !destination.isLoopbackV6 else {
    return .unavailable
  }
  if destination.isMulticast { return .multicast(destination) }
  guard destination.isUnicastV6 else { return .unavailable }
  if onLink { return .resolve(destination) }
  if let gateway, gateway.isUnicastV6 { return .resolve(gateway) }
  return .unavailable
}

/// Choose through an `EthernetRouteTable`. The table remains dual-family
/// for the link layer; this wrapper is the IPv6-only packet-path contract.
public func selectIPv6NextHop(
  destination: NetAddress, routes: EthernetRouteTable
) -> IPv6NextHop {
  selectIPv6NextHop(
    destination: destination, onLink: routes.onLinkLength(destination) != nil,
    gateway: routes.gateway(.v6))
}

/// The Ethernet destination a selected IPv6 next-hop kind uses once
/// neighbor discovery has an answer. Multicast mapping is RFC 2464 exact;
/// unresolved unicast remains the caller's hold-or-drop decision.
public enum IPv6LinkDestination: Equatable, Sendable {
  case link(LinkAddress)
  case unresolved
  case unavailable
}

public func ipv6LinkDestination(
  _ nextHop: IPv6NextHop, resolved: LinkAddress? = nil
) -> IPv6LinkDestination {
  switch nextHop {
  case .multicast(let group): return .link(multicastMac(group))
  case .resolve(let ip):
    guard validNextHop(ip) else { return .unavailable }
    if let resolved { return .link(resolved) }
    return .unresolved
  case .unavailable: return .unavailable
  }
}
