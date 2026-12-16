import AlightKeys
import AlightKeysClient
import Crypto
import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
import MeshScaleCore
import NIOPosix
import Testing

@testable import MeshScaleAgent
@testable import MeshScaleWireGuard

/// A test authority: the server half of pair brokering, implemented over
/// the same hierarchy primitives the real one uses. Never a mock of the
/// client — the client under test runs its real code against answers this
/// double derives and seals exactly as ACS does.
actor TestAuthority {
  let root = SymmetricKey(size: .bits256)
  private(set) var requests = 0
  private var unavailable = false

  func setUnavailable(_ value: Bool) { unavailable = value }
  /// device id → device key, as enrollment would have established.
  var devices: [String: SymmetricKey] = [:]

  func addDevice(_ id: String, key: SymmetricKey) {
    devices[id] = key
  }

  /// The exact derivation ACSCore's KeyAuthority performs.
  func pairKey(first: String, second: String, purpose: String, hour: UInt64) throws -> SymmetricKey {
    requests += 1
    if unavailable { throw URLError(.cannotConnectToHost) }
    let ordered = [first, second].sorted()
    var hourId = Data()
    var big = hour.bigEndian
    withUnsafeBytes(of: &big) { hourId.append(contentsOf: $0) }
    return try KeyHierarchy.derive(
      root: root,
      path: KeyHierarchy.Path([
        .init("pair", ordered[0]),
        .init("with", ordered[1]),
        .init("purpose", purpose),
        .init("hour", hourId.base64EncodedString()),
      ]))
  }
}

/// The session seam: answers pair requests the way the authority does —
/// sealed under the caller's channel key for the requested hour.
struct AuthoritySession: KeyClientSession {
  let authority: TestAuthority
  /// The caller's device key, as the authority would look it up.
  let callerDevice: String
  let callerKey: SymmetricKey

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    struct PairBody: Decodable { var device: String; var purpose: String; var hour: String? }
    let body = try JSONDecoder().decode(PairBody.self, from: request.httpBody ?? Data())
    let current = KeyHierarchy.epochHour()
    let hour = body.hour.flatMap(UInt64.init) ?? current
    let pair = try await authority.pairKey(
      first: callerDevice, second: body.device, purpose: body.purpose, hour: hour)
    let channel = try KeyHierarchy.hourly(key: callerKey, purpose: "acs-channel", hour: hour)
    let ordered = [callerDevice, body.device].sorted()
    let sealed = try KeySeal.seal(
      pair.withUnsafeBytes { Data($0) }, with: channel,
      context: "pair-key \(callerDevice) \(ordered[0]) \(ordered[1]) \(hour) \(body.purpose)")
    let response: [String: Any] = [
      "sealedKey": sealed.base64EncodedString(),
      "hour": String(hour),
      "device": body.device,
      "purpose": body.purpose,
    ]
    let data = try JSONSerialization.data(withJSONObject: response)
    let http = HTTPURLResponse(
      url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
    return (data, http)
  }
}

/// The vertical the whole feature hangs on: a broker pull lands the
/// converging key in the engine's rotating table, indexed by the hour the
/// authority answered with.
@Suite("pair-key broker")
struct BrokerVerticalTests {
  private func makeDevice(
    id: String, keyData: Data, session: any KeyClientSession
  ) -> ACSKeyDevice {
    ACSKeyDevice(
      client: ACSKeyClient(baseURL: URL(string: "https://authority.test")!, session: session),
      enrollment: KeyDeviceEnrollment(device: id, user: "u", organization: "o", key: keyData))
  }

  @Test func aPullLandsTheHoursKeyInTheEngine() async throws {
    let authority = TestAuthority()
    let keyA = SymmetricKey(size: .bits256)
    let keyB = SymmetricKey(size: .bits256)
    await authority.addDevice("d-a", key: keyA)
    await authority.addDevice("d-b", key: keyB)

    let session = AuthoritySession(authority: authority, callerDevice: "d-a", callerKey: keyA)
    let device = makeDevice(id: "d-a", keyData: keyA.withUnsafeBytes { Data($0) }, session: session)
    let engine = UserspaceWireGuardEngine(
      privateKey: WireGuardPrivateKey(), tunnel: MemoryTunnel(),
      eventLoopGroup: MultiThreadedEventLoopGroup(numberOfThreads: 1), listenHost: "::1")
    let broker = PairKeyBroker(device: device, engine: engine)

    // The map says peer bob is ACS device d-b; the broker pulls both hours.
    let bobKey = WireGuardPrivateKey().publicKey
    let bob = Peer(
      id: PeerID(), name: "bob", publicKey: bobKey,
      address: try #require(MeshAddress("fd6d:6573:6800::2")), endpoints: [],
      metadata: PeerMetadata(platform: "linux", osVersion: "6", hostname: "bob"),
      acsDevice: "d-b")
    await broker.updatePeers([bob])

    // The engine's table now answers the current hour with the key both
    // sides derive — convergence proven against the authority's own math.
    let hour = KeyRotation.hour()
    let expected = try await authority.pairKey(
      first: "d-a", second: "d-b", purpose: PairKeyBroker.purpose, hour: hour)
    let table = await engine.rotatingKeysForTesting(bobKey)
    let landed = try #require(table?[hour])
    #expect(landed.raw == expected.withUnsafeBytes { Data($0) })
    // And next hour pre-distributed — the boundary never waits on a pull.
    #expect(table?[hour + 1] != nil)
  }

  @Test func departedPeersLoseTheirKeys() async throws {
    let authority = TestAuthority()
    let keyA = SymmetricKey(size: .bits256)
    await authority.addDevice("d-a", key: keyA)
    let session = AuthoritySession(authority: authority, callerDevice: "d-a", callerKey: keyA)
    let device = makeDevice(id: "d-a", keyData: keyA.withUnsafeBytes { Data($0) }, session: session)
    let engine = UserspaceWireGuardEngine(
      privateKey: WireGuardPrivateKey(), tunnel: MemoryTunnel(),
      eventLoopGroup: MultiThreadedEventLoopGroup(numberOfThreads: 1), listenHost: "::1")
    let broker = PairKeyBroker(device: device, engine: engine)
    let bobKey = WireGuardPrivateKey().publicKey
    let bob = Peer(
      id: PeerID(), name: "bob", publicKey: bobKey,
      address: try #require(MeshAddress("fd6d:6573:6800::2")), endpoints: [],
      metadata: PeerMetadata(platform: "linux", osVersion: "6", hostname: "bob"),
      acsDevice: "d-b")
    await broker.updatePeers([bob])
    #expect(await engine.rotatingKeysForTesting(bobKey) != nil)
    let requests = await authority.requests
    let hour = KeyRotation.hour()
    let clock = ContinuousClock()
    let elapsed = await clock.measure {
      for _ in 0..<10_000 { await broker.updatePeers([bob]) }
    }
    if hour == KeyRotation.hour() {
      #expect(await authority.requests == requests)
    }
    print("Applied 10000 repeated peer maps in \(elapsed)")
    await authority.setUnavailable(true)
    await broker.refresh()
    let afterFailure = await authority.requests
    await broker.updatePeers([bob])
    #expect(await authority.requests == afterFailure)
    #expect(await engine.rotatingKeysForTesting(bobKey) != nil)
    // The next map drops bob: his keys leave the engine with him.
    await broker.updatePeers([])
    #expect(await engine.rotatingKeysForTesting(bobKey) == nil)
    await broker.updatePeers([bob])
    let coldFailure = await authority.requests
    #expect(coldFailure > afterFailure)
    await broker.updatePeers([bob])
    #expect(await authority.requests == coldFailure)
    #expect(await engine.rotatingKeysForTesting(bobKey) == nil)
    await authority.setUnavailable(false)
    await broker.refresh()
    #expect(await engine.rotatingKeysForTesting(bobKey) != nil)
  }
}
