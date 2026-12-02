import Foundation
import MeshScaleCore
import MeshScaleManagement
import Testing

/// Federation: two control planes linking into one merged mesh — offers,
/// grants, map exchange, and the rules that keep the merge sound.
@Suite("Federation")
struct FederationTests {
  let metadata = PeerMetadata(platform: "macos", osVersion: "15", hostname: "t")

  private func mesh(
    _ name: String, pool: String, zone: String
  ) -> (registry: FederationRegistry, descriptor: MeshDescriptor) {
    let descriptor = MeshDescriptor(
      id: MeshID(), name: name, endpoint: "http://\(name).example:8081",
      pool: IPPrefix(cidr: pool)!, dnsZone: zone)
    return (FederationRegistry(local: descriptor), descriptor)
  }

  @Test func grantExchangeAndMapMerge() async throws {
    let (fedA, meshA) = mesh("alpha", pool: "fd6d:6573:6800::/48", zone: "alpha.mesh")
    let (fedB, meshB) = mesh("beta", pool: "fd62:6574:6100::/48", zone: "beta.mesh")

    // A sends its offer to B; B grants; A records the grant.
    let grant = try await fedB.grant(meshA)
    #expect(grant.mesh.id == meshB.id)
    #expect(!grant.federationToken.isEmpty)
    await fedA.applyGrant(grant)
    #expect(await fedA.allLinks().count == 1)
    #expect(await fedB.allLinks().count == 1)

    // A enrolls a peer; its snapshot exports it.
    let peersA = try PeerRegistry(dns: DNSConfig(zone: "alpha.mesh"))
    let (_, secret) = await peersA.createSetupKey(label: "t", expiresInSeconds: nil, uses: nil)
    let (alphaPeer, _) = try await peersA.enroll(
      setupKey: secret, name: "Alpha Mac", publicKey: WireGuardPrivateKey().publicKey,
      endpoints: [], metadata: metadata)
    let snapshot = await peersA.federationSnapshot()
    #expect(snapshot.peers.count == 1)
    #expect(snapshot.peers[0].origin == nil)

    // B pulls A's map and merges it — the peer arrives tagged with A's
    // mesh ID so the merged mesh knows who governs it.
    let peersB = try PeerRegistry(dns: DNSConfig(zone: "beta.mesh"))
    let (_, secretB) = await peersB.createSetupKey(label: "t", expiresInSeconds: nil, uses: nil)
    let (betaPeer, _) = try await peersB.enroll(
      setupKey: secretB, name: "Beta Mac", publicKey: WireGuardPrivateKey().publicKey,
      endpoints: [], metadata: metadata)
    await peersB.applyFederatedPeers(meshID: meshA.id, peers: snapshot.peers)

    let map = try await peersB.networkMap(for: betaPeer.id)
    #expect(map.map.peers.count == 2)
    let federatedPeer = try #require(map.map.peers.first { $0.id == alphaPeer.id })
    #expect(federatedPeer.origin == meshA.id)

    // The merged map is one massive client: B sees A's peer, its routes,
    // and can dial it by address.
    #expect(map.map.remotePeers(for: betaPeer.id).contains { $0.id == alphaPeer.id })
  }

  @Test func federatedExternalRoutesMerge() async throws {
    let (_, meshA) = mesh("alpha", pool: "fd6d:6573:6800::/48", zone: "alpha.mesh")
    let peersA = try PeerRegistry(dns: DNSConfig(zone: "alpha.mesh"))
    let (_, secret) = await peersA.createSetupKey(label: "t", expiresInSeconds: nil, uses: nil)
    let (gateway, _) = try await peersA.enroll(
      setupKey: secret, name: "TCS Edge", publicKey: WireGuardPrivateKey().publicKey,
      endpoints: [], metadata: metadata)
    await peersA.publishRoutes(gateway.id, prefixes: [IPPrefix(cidr: "2001:db8:113::/48")!])

    let peersB = try PeerRegistry(dns: DNSConfig(zone: "beta.mesh"))
    let (_, secretB) = await peersB.createSetupKey(label: "t", expiresInSeconds: nil, uses: nil)
    let (betaPeer, _) = try await peersB.enroll(
      setupKey: secretB, name: "Beta Mac", publicKey: WireGuardPrivateKey().publicKey,
      endpoints: [], metadata: metadata)

    let snapshot = await peersA.federationSnapshot()
    #expect(snapshot.routes.count == 1)
    await peersB.applyFederatedPeers(meshID: meshA.id, peers: snapshot.peers)

    let map = try await peersB.networkMap(for: betaPeer.id)
    #expect(map.map.routes.count == 1)
    #expect(map.map.routes[0].prefix.description == "2001:db8:113::/48")
    #expect(map.map.routes[0].gatewayPeer == gateway.id)
  }

  @Test func overlappingPoolsAreRejected() async throws {
    let (fed, _) = mesh("alpha", pool: "fd6d:6573:6800::/48", zone: "alpha.mesh")
    let overlapping = MeshDescriptor(
      id: MeshID(), name: "evil", endpoint: "http://e:1",
      pool: IPPrefix(cidr: "fd6d:6573:6800:8000::/49")!, dnsZone: "evil.mesh")
    await #expect(throws: (any Error).self) {
      try await fed.grant(overlapping)
    }
  }

  @Test func overlappingWithExistingLinkIsRejected() async throws {
    let (fed, _) = mesh("alpha", pool: "fd6d:6573:6800::/48", zone: "alpha.mesh")
    let first = MeshDescriptor(
      id: MeshID(), name: "one", endpoint: "http://1:1",
      pool: IPPrefix(cidr: "fd01:1::/48")!, dnsZone: "one.mesh")
    _ = try await fed.grant(first)
    let colliding = MeshDescriptor(
      id: MeshID(), name: "two", endpoint: "http://2:1",
      pool: IPPrefix(cidr: "fd01:1:0:4::/64")!, dnsZone: "two.mesh")
    await #expect(throws: (any Error).self) {
      try await fed.grant(colliding)
    }
  }

  @Test func selfAndZoneCollisionsAreRejected() async throws {
    let (fed, local) = mesh("alpha", pool: "fd6d:6573:6800::/48", zone: "alpha.mesh")
    await #expect(throws: (any Error).self) { try await fed.grant(local) }
    let zoneTwin = MeshDescriptor(
      id: MeshID(), name: "twin", endpoint: "http://t:1",
      pool: IPPrefix(cidr: "fd05:5::/48")!, dnsZone: "alpha.mesh")
    await #expect(throws: (any Error).self) { try await fed.grant(zoneTwin) }
  }

  @Test func peerOriginDecodesWhenAbsent() throws {
    // A peer serialized before `origin` existed must still decode —
    // federated and local peers share the wire type.
    let json = """
      {"id":"p1","name":"Mac","dnsLabel":"mac","publicKey":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
       "address":"fd6d:6573:6800::2","endpoints":[],"metadata":{"platform":"macos","osVersion":"15","hostname":"m"},
       "advertisedRoutes":[],"enrolledAt":0,"lastSeen":0}
      """
    let peer = try JSONDecoder().decode(Peer.self, from: Data(json.utf8))
    #expect(peer.origin == nil)
  }
}
