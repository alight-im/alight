/// Connection identity for the composition runtime (COMPOSITION.md §4):
/// the 4-tuple. Path properties (mtu, hops) are not identity — a path MTU
/// change must never re-key a connection. The kernel-profile form is inline:
/// no array spelling belongs in the fast path (decision NET-097).
public struct TcpTuple: Equatable, Hashable, Sendable {
  public let local: NetAddress, remote: NetAddress
  public let localPort: UInt16, remotePort: UInt16

  public init(local: NetAddress, remote: NetAddress, localPort: UInt16, remotePort: UInt16) {
    self.local = local
    self.remote = remote
    self.localPort = localPort
    self.remotePort = remotePort
  }

  public init(path: TcpPath) {
    self.init(
      local: path.localAddress, remote: path.remoteAddress, localPort: path.localPort,
      remotePort: path.remotePort)
  }

  /// The reversed tuple is how this connection appears in ICMP errors and
  /// in peer-originated lookups: the embedded original packet carries the
  /// connection's own addresses in the local positions.
  public var reversed: TcpTuple {
    TcpTuple(local: remote, remote: local, localPort: remotePort, remotePort: localPort)
  }
}

extension TcpFlow {
  /// The flow of a connection path, without passing through the array form.
  init(path: TcpPath) {
    self.init(
      local: path.localAddress, remote: path.remoteAddress, localPort: path.localPort,
      remotePort: path.remotePort)
  }

  /// The flow of a tuple; nil when its ends are not one address family.
  init?(_ tuple: TcpTuple) {
    guard tuple.local.family == tuple.remote.family else { return nil }
    self.init(
      local: tuple.local, remote: tuple.remote, localPort: tuple.localPort,
      remotePort: tuple.remotePort)
  }
}

