import Foundation

/// One message on the signal channel, JSON-encoded inside a
/// length-prefixed frame. The channel exists to swap encrypted
/// rendezvous envelopes between peers — it sees only who is online and
/// who is talking to whom.
public struct SignalMessage: Sendable, Codable {
  public enum Kind: String, Sendable, Codable {
    /// First message on a connection: registers this peer for delivery.
    case hello
    /// A peer-to-peer sealed envelope the server forwards.
    case envelope
    /// Server → client diagnostics.
    case error
    /// Server → client: prove the key `hello` claimed. Registration is
    /// pending until the proof verifies.
    case challenge
    /// Client → server: the proof answer.
    case proof
  }

  public var kind: Kind
  /// `hello`: the sender's identity.
  public var peerID: PeerID?
  public var publicKey: WireGuardPublicKey?
  /// `envelope`: the sealed message to forward.
  public var envelope: SignalEnvelope?
  /// `error`: human-readable text.
  public var message: String?
  /// `challenge`: the server's ephemeral key and nonce.
  public var challenge: PossessionProof.Challenge?
  /// `proof`: the client's answer.
  public var proof: Data?

  public static func hello(peerID: PeerID, publicKey: WireGuardPublicKey) -> SignalMessage {
    SignalMessage(kind: .hello, peerID: peerID, publicKey: publicKey)
  }

  public static func forward(_ envelope: SignalEnvelope) -> SignalMessage {
    SignalMessage(kind: .envelope, envelope: envelope)
  }

  public static func error(_ message: String) -> SignalMessage {
    SignalMessage(kind: .error, message: message)
  }

  public static func challenge(_ challenge: PossessionProof.Challenge) -> SignalMessage {
    SignalMessage(kind: .challenge, challenge: challenge)
  }

  public static func proof(_ mac: Data) -> SignalMessage {
    SignalMessage(kind: .proof, proof: mac)
  }

  private init(
    kind: Kind, peerID: PeerID? = nil, publicKey: WireGuardPublicKey? = nil,
    envelope: SignalEnvelope? = nil, message: String? = nil,
    challenge: PossessionProof.Challenge? = nil, proof: Data? = nil
  ) {
    self.kind = kind
    self.peerID = peerID
    self.publicKey = publicKey
    self.envelope = envelope
    self.message = message
    self.challenge = challenge
    self.proof = proof
  }
}
