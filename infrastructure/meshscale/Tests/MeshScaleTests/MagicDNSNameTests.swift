import Foundation
import MeshScaleCore
import MeshScaleDNS
import MeshScaleManagement
import Testing

/// Explicit Magic DNS names: what a peer may claim, who may hold it, and
/// how the resolver answers it.
@Suite("Magic DNS names")
struct MagicDNSNameTests {
  let metadata = PeerMetadata(platform: "linux", osVersion: "6", hostname: "test")

  @Test func validNamesAreNormalized() {
    #expect(MeshName.validatedFQDN("TCS.us-east-1.Control-Plane.ab3k9.") == "tcs.us-east-1.control-plane.ab3k9")
    #expect(MeshName.validatedFQDN("worker.mesh") == "worker.mesh")
  }

  @Test func invalidNamesAreRefused() {
    for name in [
      "single", "tcs:us-east-1:control-plane:ab3k9", "tcs..ab3k9", "-tcs.ab3k9", "tcs.ab3k9-",
      "tcs.under_score", "tcs.\(String(repeating: "a", count: 64))", "tcs.héllo",
    ] {
      #expect(MeshName.validatedFQDN(name) == nil, "\(name)")
    }
  }

  @Test func aPeerEnrollsUnderItsExplicitName() async throws {
    let registry = try PeerRegistry()
    let (peer, _) = try await registry.enroll(
      setupKey: nil, trusted: true, name: "control plane", publicKey: WireGuardPrivateKey().publicKey,
      endpoints: [], metadata: metadata, dnsName: "TCS.us-east-1.control-plane.ab3k9")
    #expect(peer.dnsName == "tcs.us-east-1.control-plane.ab3k9")
    #expect(peer.meshName(zone: "mesh").fqdn == "tcs.us-east-1.control-plane.ab3k9")
  }

  @Test func anotherDeviceCannotTakeAName() async throws {
    let registry = try PeerRegistry()
    let owner = WireGuardPrivateKey().publicKey
    _ = try await registry.enroll(
      setupKey: nil, trusted: true, name: "a", publicKey: owner, endpoints: [], metadata: metadata,
      dnsName: "tcs.us-east-1.worker.x7q2m")
    await #expect(throws: MeshScaleError.conflict("tcs.us-east-1.worker.x7q2m belongs to another peer")) {
      try await registry.enroll(
        setupKey: nil, trusted: true, name: "b", publicKey: WireGuardPrivateKey().publicKey,
        endpoints: [], metadata: metadata, dnsName: "tcs.us-east-1.worker.x7q2m")
    }
    // The owner re-enrolling keeps it.
    let (again, _) = try await registry.enroll(
      setupKey: nil, trusted: true, name: "a", publicKey: owner, endpoints: [], metadata: metadata,
      dnsName: "tcs.us-east-1.worker.x7q2m")
    #expect(again.dnsName == "tcs.us-east-1.worker.x7q2m")
  }

  @Test func malformedNamesAreRefusedAtEnrollment() async throws {
    let registry = try PeerRegistry()
    await #expect(throws: MeshScaleError.self) {
      try await registry.enroll(
        setupKey: nil, trusted: true, name: "a", publicKey: WireGuardPrivateKey().publicKey,
        endpoints: [], metadata: self.metadata, dnsName: "tcs:us-east-1:control-plane:ab3k9")
    }
  }

  @Test func theResolverAnswersExplicitAndZoneNames() async throws {
    let registry = try PeerRegistry()
    let (control, _) = try await registry.enroll(
      setupKey: nil, trusted: true, name: "control", publicKey: WireGuardPrivateKey().publicKey,
      endpoints: [], metadata: metadata, dnsName: "tcs.us-east-1.control-plane.ab3k9")
    let (laptop, laptopToken) = try await registry.enroll(
      setupKey: nil, trusted: true, name: "Priam's Laptop", publicKey: WireGuardPrivateKey().publicKey,
      endpoints: [], metadata: metadata)
    let laptopID = try #require(await registry.peer(forToken: laptopToken)?.id)
    let map = try await registry.networkMap(for: laptopID).map

    let names = NameRegistry()
    await names.apply(map)
    #expect(await names.lookup("tcs.us-east-1.control-plane.ab3k9") == control.address)
    #expect(await names.lookup("TCS.us-east-1.control-plane.ab3k9.") == control.address)
    #expect(await names.isMeshQuery("tcs.us-east-1.control-plane.ab3k9"))
    #expect(await names.lookup("priams-laptop.mesh") == laptop.address)
    #expect(await names.lookup("priams-laptop") == laptop.address)
    // An explicit name's first label is shared, never a bare name.
    #expect(await names.lookup("tcs") == nil)
    #expect(!(await names.isMeshQuery("tcs.us-east-1.control-plane.zzzz9")))
    #expect(await names.allNames.contains("tcs.us-east-1.control-plane.ab3k9"))
  }
}
