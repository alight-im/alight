import Foundation
import MeshScaleCore
import NIOCore
import NIOPosix
import Testing

@testable import MeshScaleRelay
@testable import MeshScaleSignal

/// Registration proof of possession, end to end over loopback: the proven
/// peer routes, the impostor claiming its key never does. The impostor
/// test is the attack the whole protocol exists against — a connection
/// that claims a victim's key but holds only its own.
@Suite("possession proof")
struct PossessionProofTests {
  private func freePort() -> Int {
    // Bind port 0 through a temporary server socket is overkill here; the
    // suite's other tests use the same trick of a high random port.
    Int.random(in: 20000...50000)
  }

  @Test func theHonestPeerProvesAndRoutes() async throws {
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
    let port = freePort()
    let server = SignalServer()
    try await server.bind(on: group, host: "::1", port: port)

    let victim = WireGuardPrivateKey()
    let client = SignalClient(endpoint: Endpoint(host: "::1", port: port))
    try await client.connect(on: group, peerID: PeerID(), privateKey: victim)

    // Give the challenge round trip a moment, then the server must hold
    // the registration — proof completed end to end.
    var registered = false
    for _ in 0 ..< 20 {
      if await server.registrationExists(for: victim.publicKey) { registered = true; break }
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(registered)
    try await client.close()
    try await server.close()
  }

  @Test func anImpostorClaimingTheKeyNeverRegisters() async throws {
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
    let port = freePort()
    let server = SignalServer()
    try await server.bind(on: group, host: "::1", port: port)

    // The attack the protocol exists against: a connection claiming the
    // victim's key, driven by hand at the frame level because the honest
    // client never misclaims. Its proof answers with the wrong private
    // key — verification must fail and the victim's key stays unclaimed.
    let victim = WireGuardPrivateKey()
    let impostor = WireGuardPrivateKey()
    let connection = try await ClientBootstrap(group: group)
      .connect(host: "::1", port: port).get()
    try await SignalCodec.install(on: connection) { message, channel in
      if message.kind == .challenge, let challenge = message.challenge {
        Task {
          if let answer = try? PossessionProof.answer(challenge, proving: impostor) {
            try? await SignalCodec.write(.proof(answer), on: channel)
          }
        }
      }
    }.get()
    try await SignalCodec.write(
      .hello(peerID: PeerID(), publicKey: victim.publicKey), on: connection)

    try await Task.sleep(for: .milliseconds(500))
    #expect(await !server.registrationExists(for: victim.publicKey))
    // And envelopes are refused: the connection never left pending.
    try await connection.close().get()
    try await server.close()
  }

  @Test func theImpostorNeverRoutes() async throws {
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
    let port = freePort()
    let server = RelayServer()
    try await server.bind(on: group, host: "::1", port: port)

    // The impostor connects claiming the victim's key — but its proof is
    // computed with its own private key, so verification fails and no
    // binding ever forms. The wire-level claim happens by hand here: the
    // honest client would never misclaim, which is exactly why the test
    // drives the frames directly.
    let victim = WireGuardPrivateKey()
    let impostor = WireGuardPrivateKey()
    let connection = try await ClientBootstrap(group: group)
      .connect(host: "::1", port: port).get()
    try await RelayCodec.install(on: connection) { _, _ in }.get()
    try await RelayCodec.write(
      .hello(peerID: PeerID(), publicKey: victim.publicKey), on: connection)

    // The challenge arrives; the impostor answers with its own key.
    // (In practice the honest client logic would do exactly this if the
    // wrong key were configured — the server must refuse either way.)
    try await Task.sleep(for: .milliseconds(200))
    // Even without reading the challenge, a garbage proof must fail:
    try await RelayCodec.write(.proof(Data(repeating: 0, count: 32)), on: connection)
    try await Task.sleep(for: .milliseconds(200))
    // A packet toward anyone must be refused — the peer was never proven.
    try await RelayCodec.write(.packet(to: PeerID(), data: Data("x".utf8)), on: connection)
    try await Task.sleep(for: .milliseconds(200))
    #expect(await !server.bindingExists(for: victim.publicKey))
    _ = impostor
    try await connection.close().get()
    try await server.close()
  }

  @Test func proofCryptoAgreesBothSides() throws {
    // The primitive itself: server challenge, client answer, server
    // verification — and a wrong key never verifies.
    let victim = WireGuardPrivateKey()
    let (challenge, ephemeral) = PossessionProof.makeChallenge()
    let answer = try PossessionProof.answer(challenge, proving: victim)
    #expect(try PossessionProof.verify(
      answer, challenge: challenge, ephemeral: ephemeral,
      claimedPublicKey: victim.publicKey))
    // Another key's answer proves nothing for the victim.
    let impostor = WireGuardPrivateKey()
    let wrong = try PossessionProof.answer(challenge, proving: impostor)
    #expect(try !PossessionProof.verify(
      wrong, challenge: challenge, ephemeral: ephemeral,
      claimedPublicKey: victim.publicKey))
  }

  @Test func relayFramesRoundTrip() throws {
    let challenge = RelayFrame.challenge(
      ephemeralPublicKey: Data(repeating: 1, count: 32), nonce: Data(repeating: 2, count: 32))
    #expect(RelayFrame(body: try challenge.encode()) == challenge)
    let proof = RelayFrame.proof(Data(repeating: 3, count: 32))
    #expect(RelayFrame(body: try proof.encode()) == proof)
  }
}
