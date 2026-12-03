import Foundation

/// One frame on a relay connection. The relay is the fallback path for
/// WireGuard packets when two peers cannot open a direct UDP path — both
/// connect to a relay, register their public key, and the relay forwards
/// `delivered` frames between them. Packets stay WireGuard-encrypted end
/// to end; the relay only sees length and timing.
///
/// Wire format (network byte order):
///
///     [u8 type][u32 length][payload]
///
/// `hello`     peerID (u8 len + utf8) | publicKey (32 bytes)
/// `packet`    peerID (u8 len + utf8) | wireguard datagram
/// `delivered` peerID (u8 len + utf8) | wireguard datagram
/// `ping`/`pong`  keepalive
/// `error`     utf8 message
public enum RelayFrame: Sendable, Equatable {
  case hello(peerID: PeerID, publicKey: WireGuardPublicKey)
  case packet(to: PeerID, data: Data)
  case delivered(from: PeerID, data: Data)
  case ping
  case pong
  case error(String)
  /// Server → client: prove the key `hello` claimed before anything
  /// routes. Ephemeral public key and nonce, 32 bytes each.
  case challenge(ephemeralPublicKey: Data, nonce: Data)
  /// Client → server: the proof answer.
  case proof(Data)

  public static let maximumDatagramSize = 65535

  /// The serialized frame, without a length prefix — the NIO
  /// `LengthFieldBasedFrameDecoder`/`LengthFieldPrepender` pair owns
  /// framing on the wire.
  public func encode() throws -> Data {
    var body = Data()
    switch self {
    case .hello(let peerID, let publicKey):
      body.append(0x01)
      body.append(Self.idBytes(peerID))
      body.append(publicKey.raw)
    case .packet(let peerID, let data):
      body.append(0x02)
      body.append(Self.idBytes(peerID))
      body.append(data)
    case .delivered(let peerID, let data):
      body.append(0x03)
      body.append(Self.idBytes(peerID))
      body.append(data)
    case .ping:
      body.append(0x04)
    case .pong:
      body.append(0x05)
    case .error(let message):
      body.append(0x06)
      body.append(Data(message.utf8))
    case .challenge(let ephemeralPublicKey, let nonce):
      body.append(0x07)
      body.append(ephemeralPublicKey)
      body.append(nonce)
    case .proof(let mac):
      body.append(0x08)
      body.append(mac)
    }
    return body
  }

  /// Parses a frame body (after the length field is stripped).
  public init?(body: Data) {
    guard let type = body.first else { return nil }
    var cursor = body.index(after: body.startIndex)
    func readPeerID() -> PeerID? {
      guard cursor < body.endIndex else { return nil }
      let length = Int(body[cursor])
      cursor += 1
      guard body.distance(from: cursor, to: body.endIndex) >= length,
        let text = String(data: body[cursor..<(cursor + length)], encoding: .utf8)
      else { return nil }
      cursor += length
      return PeerID(rawValue: text)
    }
    switch type {
    case 0x01:
      guard let peerID = readPeerID(),
        body.distance(from: cursor, to: body.endIndex) == 32
      else { return nil }
      // Copies, not slices: payloads are read from index 0 downstream, and a
      // slice of `body` keeps `body`'s indices.
      self = .hello(peerID: peerID, publicKey: WireGuardPublicKey(raw: Data(body[cursor...])))
    case 0x02:
      guard let peerID = readPeerID() else { return nil }
      self = .packet(to: peerID, data: Data(body[cursor...]))
    case 0x03:
      guard let peerID = readPeerID() else { return nil }
      self = .delivered(from: peerID, data: Data(body[cursor...]))
    case 0x04:
      self = .ping
    case 0x05:
      self = .pong
    case 0x06:
      guard let message = String(data: body[cursor...], encoding: .utf8) else { return nil }
      self = .error(message)
    case 0x07:
      guard body.distance(from: cursor, to: body.endIndex) == 64
      else { return nil }
      self = .challenge(
        ephemeralPublicKey: Data(body[cursor ..< cursor + 32]),
        nonce: Data(body[(cursor + 32)...]))
    case 0x08:
      guard body.distance(from: cursor, to: body.endIndex) == 32
      else { return nil }
      self = .proof(Data(body[cursor...]))
    default:
      return nil
    }
  }

  private static func idBytes(_ peerID: PeerID) -> Data {
    var bytes = Data([UInt8(peerID.rawValue.utf8.count)])
    bytes.append(contentsOf: peerID.rawValue.utf8)
    return bytes
  }
}
