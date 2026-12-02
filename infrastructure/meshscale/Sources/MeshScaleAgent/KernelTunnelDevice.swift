import CMeshScaleTunnel
import Foundation
import KwiftLog
import MeshScaleCore
import MeshScaleWireGuard

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The kernel's layer-3 tunnel: `/dev/net/tun` on Linux, `utun` on macOS.
///
/// The kernel's own TCP and UDP stacks (and ICMPv6, and anything else
/// that rides on IPv6) run over the mesh through it: an application connects to
/// a mesh address, the kernel routes the packet into this interface, the
/// engine seals it to the peer, and the peer's engine writes it into its
/// own tunnel, where its kernel delivers it to the listening socket.
/// Needs root (or `CAP_NET_ADMIN`).
public final class KernelTunnelDevice: TunnelDevice {
  /// The interface the kernel created: `meshscale0`, `utun4`.
  public let interfaceName: String
  public let mtu: Int
  /// Outbound IP packets, read by a dedicated thread: the device only
  /// offers blocking reads, which must never hold a cooperative thread.
  public let packets: any AsyncSequence<Data, Never> & Sendable

  private let descriptor: Int32
  private let state = TunnelConfigurationState()

  /// WireGuard over IPv6 costs 80 bytes inside a 1500-byte Internet path;
  /// IPv6 links never go below 1280.
  public static let defaultMTU = 1420

  /// Opens the device. On Linux `requestedName` names the interface; macOS
  /// always picks the next free `utunN`.
  public init(requestedName: String = "meshscale0", mtu: Int = KernelTunnelDevice.defaultMTU) throws {
    var name = [CChar](repeating: 0, count: 64)
    for (index, byte) in requestedName.utf8.prefix(15).enumerated() { name[index] = CChar(bitPattern: byte) }
    let result = meshscale_tunnel_open(&name, name.count)
    guard result >= 0 else {
      throw MeshScaleError.tunnelUnavailable("opening the tunnel device: \(String(cString: strerror(-result)))")
    }
    descriptor = result
    let interfaceName = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    self.interfaceName = interfaceName
    self.mtu = mtu
    let (stream, continuation) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .bufferingNewest(1024))
    packets = stream
    let fd = result
    let reader = Thread {
      var buffer = [UInt8](repeating: 0, count: 65_536)
      while true {
        let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        if count < 0, errno == EINTR { continue }
        guard count > 0 else { break }
        #if canImport(Darwin)
        // utun prefixes every packet with its 4-byte address family.
        guard count > 4 else { continue }
        continuation.yield(Data(buffer[4 ..< count]))
        #else
        continuation.yield(Data(buffer[0 ..< count]))
        #endif
      }
      continuation.finish()
    }
    reader.name = "meshscale tunnel reader (\(interfaceName))"
    reader.start()
  }

  /// Delivers an inbound packet to the kernel.
  public func write(_ packet: Data) async throws {
    #if canImport(Darwin)
    let family: UInt8 = packet.first.map { $0 >> 4 == 6 ? UInt8(AF_INET6) : UInt8(AF_INET) } ?? UInt8(AF_INET)
    let framed = Data([0, 0, 0, family]) + packet
    #else
    let framed = packet
    #endif
    let written = framed.withUnsafeBytes { Foundation.write(descriptor, $0.baseAddress, $0.count) }
    guard written == framed.count else {
      throw MeshScaleError.tunnelUnavailable("tunnel write: \(String(cString: strerror(errno)))")
    }
  }

  /// Gives the interface its mesh address and routes each prefix into it,
  /// removing routes a previous call added that are no longer wanted.
  public func configure(address: MeshAddress, routes: [IPPrefix]) async throws {
    let removed = await state.replace(address: address, routes: routes)
    #if os(Linux)
    try await SystemCommand.run("/usr/sbin/ip", ["link", "set", "dev", interfaceName, "mtu", "\(mtu)", "up"])
    try await SystemCommand.run(
      "/usr/sbin/ip", ["-6", "addr", "replace", "\(address)/128", "dev", interfaceName, "nodad"])
    for prefix in routes {
      try await SystemCommand.run("/usr/sbin/ip", ["-6", "route", "replace", prefix.description, "dev", interfaceName])
    }
    for prefix in removed {
      try await SystemCommand.run("/usr/sbin/ip", ["-6", "route", "del", prefix.description, "dev", interfaceName])
    }
    #elseif os(macOS)
    try await SystemCommand.run(
      "/sbin/ifconfig", [interfaceName, "inet6", "\(address)", "prefixlen", "128", "mtu", "\(mtu)", "up"])
    for prefix in routes {
      do {
        try await SystemCommand.run("/sbin/route", ["-q", "-n", "add", "-inet6", prefix.description, "-interface", interfaceName])
      } catch {
        try await SystemCommand.run("/sbin/route", ["-q", "-n", "change", "-inet6", prefix.description, "-interface", interfaceName])
      }
    }
    for prefix in removed {
      try await SystemCommand.run("/sbin/route", ["-q", "-n", "delete", "-inet6", prefix.description, "-interface", interfaceName])
    }
    #else
    throw MeshScaleError.tunnelUnavailable("no interface configuration on this platform")
    #endif
    #log(.info, "tunnel configured", in: "meshscale.tun") {
      "interface" => interfaceName
      "address" => address.description
      "routes" => routes.map(\.description).joined(separator: ",")
    }
  }
}

/// What ``KernelTunnelDevice/configure(address:routes:)`` last applied.
private actor TunnelConfigurationState {
  private var routes: Set<IPPrefix> = []

  /// Records the new route set; returns the routes it drops.
  func replace(address: MeshAddress, routes: [IPPrefix]) -> [IPPrefix] {
    let wanted = Set(routes)
    let removed = self.routes.subtracting(wanted)
    self.routes = wanted
    return removed.sorted { $0.description < $1.description }
  }
}
