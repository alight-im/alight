import Foundation
import MeshScaleCore

/// The mesh's live name table, rebuilt from each network map. Magic DNS
/// answers `name.zone`, explicit names and `….ip6.arpa` out of this — nothing
/// else requires a lookup structure beyond a dictionary.
public actor NameRegistry {
  private var zone: String = "mesh"
  /// `fqdn → address` for AAAA answers.
  private var names: [String: MeshAddress] = [:]
  /// `reversed nibbles + ip6.arpa → fqdn` for PTR.
  private var reverses: [String: String] = [:]
  /// Label → full name, so `priams-macbook` also resolves without the
  /// zone suffix (the system resolver appends search domains anyway).
  private var labels: [String: String] = [:]

  public init() {}

  /// Replaces the whole table from a network map. Peer names come from the
  /// map's DNS zone; every peer gets its own `label.zone` A record and a
  /// reverse PTR.
  public func apply(_ map: NetworkMap) {
    zone = map.dns.zone
    var names: [String: MeshAddress] = [:]
    var reverses: [String: String] = [:]
    var labels: [String: String] = [:]
    for peer in map.peers {
      let name = peer.meshName(zone: map.dns.zone)
      names[name.fqdn] = peer.address
      // Only zone names answer as bare labels: an explicit name's first
      // label (`tcs` in `tcs.us-east-1.control-plane.ab3k9`) is shared.
      if peer.dnsName == nil { labels[name.label] = name.fqdn }
      reverses[Self.reverseName(for: peer.address)] = name.fqdn
    }
    self.names = names
    self.reverses = reverses
    self.labels = labels
  }

  /// The overlay address a mesh name resolves to — `nil` when the name is
  /// outside our zone or unknown.
  public func lookup(_ queryName: String) -> MeshAddress? {
    let name = queryName.lowercased().trimmingCharacters(
      in: CharacterSet(charactersIn: "."))
    if let address = names[name] { return address }
    // A bare label resolves too, for platforms that don't apply search
    // domains to single-label queries.
    if !name.contains("."), let fqdn = labels[name] { return names[fqdn] }
    return nil
  }

  /// Whether the resolver should answer this name itself: inside our zone,
  /// a peer's explicit name, or a known bare label. `ip6.arpa` PTRs for
  /// overlay addresses count; ordinary reverse lookups don't.
  public func isMeshQuery(_ queryName: String) -> Bool {
    let name = queryName.lowercased().trimmingCharacters(
      in: CharacterSet(charactersIn: "."))
    if name.hasSuffix(".\(zone)") || names[name] != nil { return true }
    if !name.contains("."), labels[name] != nil { return true }
    if name.hasSuffix(".ip6.arpa"), reverses[name] != nil { return true }
    return false
  }

  /// PTR answer for a reverse query, if it names an overlay address.
  public func reverseLookup(_ queryName: String) -> String? {
    let name = queryName.lowercased().trimmingCharacters(
      in: CharacterSet(charactersIn: "."))
    return reverses[name]
  }

  /// The zone the registry answers for.
  public var currentZone: String { zone }

  /// Every name the registry answers, for resolver integrations that route
  /// by suffix.
  public var allNames: [String] { names.keys.sorted() }

  /// The `ip6.arpa` name of an address: its 32 nibbles reversed,
  /// `2.0.0.0.…0.0.8.6.3.7.5.6.5.6.d.6.d.f.ip6.arpa` for `fd6d:6573:6800::2`.
  static func reverseName(for address: MeshAddress) -> String {
    let nibbles = address.bytes.flatMap { [$0 >> 4, $0 & 0x0F] }
    return nibbles.reversed().map { String($0, radix: 16) }.joined(separator: ".") + ".ip6.arpa"
  }
}
