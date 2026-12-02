import Foundation
import KwiftLog
import MeshScaleCore
import MeshScaleWireGuard

/// A ``TunnelDevice`` that drops outbound packets — the placeholder the
/// daemon runs with until platform tunnel backends land:
///
/// - macOS/iOS/tvOS: `NEPacketTunnelProvider` / utun.
/// - Linux: `/dev/net/tun`.
/// - Windows: wireguard-nt or wintun.
///
/// Everything above the tunnel — enrollment, signal, handshake, encrypted
/// transport — is real; only the kernel's IP handoff is stubbed, so
/// `meshscaled` still exercises the full control plane.
public struct NullTunnelDevice: TunnelDevice {
  /// Nothing arrives — there is no kernel feeding us packets.
  public var packets: any AsyncSequence<Data, Never> & Sendable {
    AsyncStream { _ in }
  }

  public init() {}

  public func write(_ packet: Data) async throws {
    #log(.debug, "null tunnel dropped inbound packet", in: "meshscale.tun") {
      "bytes" => packet.count
    }
  }

  public func configure(address: MeshAddress, routes: [IPPrefix]) async throws {
    #log(.info, "null tunnel configured (no kernel device)", in: "meshscale.tun") {
      "address" => address.description
      "routes" => routes.count
    }
  }
}
