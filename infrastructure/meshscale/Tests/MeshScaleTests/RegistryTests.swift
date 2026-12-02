import Foundation
import MeshScaleCore
import MeshScaleManagement
import Testing

/// The control plane's peer registry: enrollment against setup keys,
/// address allocation and map assembly.
@Suite("Peer registry")
struct RegistryTests {
  let metadata = PeerMetadata(platform: "macos", osVersion: "15", hostname: "test")
  let key = WireGuardPrivateKey()

  @Test func enrollConsumesSetupKey() async throws {
    let registry = try PeerRegistry()
    let (_, secret) = await registry.createSetupKey(label: "test", expiresInSeconds: nil, uses: 1)

    let (peer, token) = try await registry.enroll(
      setupKey: secret, name: "Test Mac", publicKey: key.publicKey,
      endpoints: [], metadata: metadata)
    #expect(peer.address.description.hasPrefix("fd6d:6573:6800::"))
    #expect(!token.isEmpty)
    #expect(await registry.peer(forToken: token)?.id == peer.id)

    // Single-use key is spent.
    await #expect(throws: (any Error).self) {
      try await registry.enroll(
        setupKey: secret, name: "Other", publicKey: WireGuardPrivateKey().publicKey,
        endpoints: [], metadata: metadata)
    }
  }

  @Test func snapshotSurvivesRestart() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appending(path: "meshscale-registry-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try RegistryStore(directory: directory)

    let first = try PeerRegistry(store: store)
    let (_, secret) = await first.createSetupKey(label: "two", expiresInSeconds: nil, uses: 2)
    let (peer, token) = try await first.enroll(
      setupKey: secret, name: "Test Mac", publicKey: key.publicKey,
      endpoints: [], metadata: metadata)
    let serial = await first.currentSerial

    let restarted = try PeerRegistry(store: store)
    #expect(await restarted.currentSerial == serial)
    #expect(await restarted.peer(forToken: token)?.id == peer.id)
    // The key's second use survived, and the restored address is not reissued.
    let (other, _) = try await restarted.enroll(
      setupKey: secret, name: "Other", publicKey: WireGuardPrivateKey().publicKey,
      endpoints: [], metadata: metadata)
    #expect(other.address != peer.address)
    // Only the token's hash is stored.
    let bytes = try Data(contentsOf: store.file)
    #expect(bytes.range(of: Data(token.utf8)) == nil)
  }

  @Test func reenrollKeepsAddress() async throws {
    let registry = try PeerRegistry()
    let (_, secret) = await registry.createSetupKey(label: "t", expiresInSeconds: nil, uses: nil)
    let (first, _) = try await registry.enroll(
      setupKey: secret, name: "Mac", publicKey: key.publicKey,
      endpoints: [], metadata: metadata)
    let (second, _) = try await registry.enroll(
      setupKey: secret, name: "Mac", publicKey: key.publicKey,
      endpoints: [], metadata: metadata)
    #expect(first.id == second.id)
    #expect(first.address == second.address)
  }

  @Test func networkMapCarriesPeersAndRoutes() async throws {
    let registry = try PeerRegistry()
    let (_, secret) = await registry.createSetupKey(label: "t", expiresInSeconds: nil, uses: nil)
    let gateway = WireGuardPrivateKey()
    let (gatewayPeer, _) = try await registry.enroll(
      setupKey: secret, name: "TCS Edge", publicKey: gateway.publicKey,
      endpoints: [], metadata: metadata)
    await registry.publishRoutes(
      gatewayPeer.id, prefixes: [IPPrefix(cidr: "2001:db8:113::/48")!])
    let (laptop, _) = try await registry.enroll(
      setupKey: secret, name: "Mac", publicKey: key.publicKey,
      endpoints: [], metadata: metadata)

    let map = try await registry.networkMap(for: laptop.id)
    #expect(map.map.peers.count == 2)
    #expect(map.map.routes.count == 1)
    #expect(map.map.routes[0].gatewayPeer == gatewayPeer.id)
    #expect(map.map.remotePeers(for: laptop.id).count == 1)
    #expect(map.map.remotePeers(for: laptop.id)[0].id == gatewayPeer.id)
  }
}
