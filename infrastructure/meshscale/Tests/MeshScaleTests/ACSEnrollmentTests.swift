import Foundation
import MeshScaleCore
import Testing

@testable import MeshScaleManagement

/// The mesh's side of key-authority enrollment: peers carry their ACS
/// device identity in every map, and re-enrollment — a laptop reinstalling,
/// a container restarting — keeps the identity it already has rather than
/// minting the device twice. Stability is the property rotation depends
/// on: peers pull pair keys against the device id they see in the map, so
/// the id must never churn beneath them.
@Suite("ACS enrollment")
struct ACSEnrollmentTests {
  let metadata = PeerMetadata(platform: "linux", osVersion: "6", hostname: "test")

  @Test func thePeerCarriesItsACSDevice() async throws {
    let registry = try PeerRegistry()
    let (peer, _) = try await registry.enroll(
      setupKey: nil, trusted: true, name: "laptop", publicKey: WireGuardPrivateKey().publicKey,
      endpoints: [], metadata: metadata, acsDevice: "d-abc123")
    #expect(peer.acsDevice == "d-abc123")
    // And the map carries it — the broker on every other peer reads the
    // id out of exactly this structure.
    let (_, map, _) = try await registry.networkMap(for: peer.id)
    #expect(map.peers.first { $0.id == peer.id }?.acsDevice == "d-abc123")
  }

  @Test func reenrollmentKeepsTheIdentityItHad() async throws {
    let registry = try PeerRegistry()
    let key = WireGuardPrivateKey().publicKey
    let (first, _) = try await registry.enroll(
      setupKey: nil, trusted: true, name: "laptop", publicKey: key,
      endpoints: [], metadata: metadata, acsDevice: "d-first")
    // The device enrolls again — same key, no explicit device id, the
    // reinstalled-laptop shape. The identity survives.
    let (again, _) = try await registry.enroll(
      setupKey: nil, trusted: true, name: "laptop", publicKey: key,
      endpoints: [], metadata: metadata)
    #expect(again.id == first.id)
    #expect(again.acsDevice == "d-first")
  }

  @Test func theLookupTheServiceMintsAgainstIsStable() async throws {
    let registry = try PeerRegistry()
    let key = WireGuardPrivateKey().publicKey
    #expect(await registry.peer(forPublicKey: key) == nil)
    let (peer, _) = try await registry.enroll(
      setupKey: nil, trusted: true, name: "laptop", publicKey: key,
      endpoints: [], metadata: metadata, acsDevice: "d-abc123")
    let found = await registry.peer(forPublicKey: key)
    #expect(found?.id == peer.id)
    #expect(found?.acsDevice == "d-abc123")
  }

  @Test func peersWithoutTheAuthorityStayClassical() async throws {
    let registry = try PeerRegistry()
    let (peer, _) = try await registry.enroll(
      setupKey: nil, trusted: true, name: "legacy", publicKey: WireGuardPrivateKey().publicKey,
      endpoints: [], metadata: metadata)
    #expect(peer.acsDevice == nil)
  }
}
