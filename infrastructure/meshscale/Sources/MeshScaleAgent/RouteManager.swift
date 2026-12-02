import Foundation
import MeshScaleCore

/// Applies the mesh's routes to the OS: the pool prefix plus every
/// advertised external route, all pointing at the tunnel device. Each
/// platform has its own table —
///
/// - macOS/iOS/tvOS: `NEPacketTunnelProvider`'s `includedRoutes`.
/// - Linux: `ip route`/`netlink` on the tun device.
/// - Windows: the wireguard-nt driver's route list.
///
/// The agent swaps in the platform implementation; ``NullRouteManager``
/// keeps headless/test runs functional.
public protocol RouteManager: Sendable {
  /// The routes the OS should send into the tunnel.
  func apply(pool: IPPrefix, routes: [IPPrefix]) async throws
  /// Clears everything — on `down` and shutdown.
  func clear() async throws
}

/// The no-op route manager for headless runs.
public struct NullRouteManager: RouteManager {
  public init() {}
  public func apply(pool: IPPrefix, routes: [IPPrefix]) async throws {}
  public func clear() async throws {}
}
