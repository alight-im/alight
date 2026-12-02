import Foundation
import MeshScaleCore

/// How the agent points the system resolver at ``MagicDNSServer`` so
/// ordinary name lookups (`getaddrinfo`, browsers, `curl`) reach mesh
/// names. Each platform has its own plumbing — this is the seam it plugs
/// into.
///
/// Peers live under the mesh zone (`priams-macbook.mesh`) or under explicit
/// names of their own (`tcs.us-east-1.control-plane.ab3k9`), which share no
/// suffix, so integrations route by name, not by one zone:
///
/// - Linux: `systemd-resolved` sends every query to Magic DNS, which
///   answers mesh names and forwards the rest upstream.
/// - macOS: one `/etc/resolver/<suffix>` file per distinct last label.
/// - iOS / tvOS: `NEDNSSettings.matchDomains` while the tunnel is up.
/// - Windows: NRPT rules (`Add-DnsClientNrptRule`).
public protocol ResolverIntegration: Sendable {
  /// Routes the mesh zone and every name in `names` to `server`. Called
  /// after every network map; implementations skip work when nothing
  /// changed.
  func route(zone: String, names: [String], to server: Endpoint) async throws
  /// Removes everything `route` installed — part of agent shutdown.
  func release() async
}
