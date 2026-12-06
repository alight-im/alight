/// Directional keys and channel binding for one authenticated 9P session.
///
/// The keys are outputs of the composing user-space authenticated key
/// establishment (TLS, QUIC or another Tarwin network-service protocol), not
/// long-lived passwords and not keys derived by this object. They must be
/// fresh for the session and directionally distinct. `channelBinding` is the
/// 32-byte digest or exporter binding of that establishment: records name it
/// in their authenticated data so a correct record cannot be replayed into a
/// different session or protocol use even if key reuse is misconfigured
/// elsewhere. This type intentionally has no accessor returning key bytes;
/// possession stays at the composition boundary.
public struct NinePSecureChannelSecrets {
  let clientToServerKey: [UInt8]
  let serverToClientKey: [UInt8]
  let channelBinding: [UInt8]

  /// Copies the two exactly-32-byte directional session keys and exact
  /// 32-byte channel binding. Directional equality is refused because it
  /// would turn reflection into valid authentication.
  public init?(clientToServerKey: [UInt8], serverToClientKey: [UInt8], channelBinding: [UInt8]) {
    guard clientToServerKey.count == 32, serverToClientKey.count == 32,
      channelBinding.count == 32, clientToServerKey != serverToClientKey
    else { return nil }
    self.clientToServerKey = clientToServerKey
    self.serverToClientKey = serverToClientKey
    self.channelBinding = channelBinding
  }
}

/// Which end of a mutually authenticated network session a transport is.
/// The roles only select the direction of the two session keys; no client or
/// server identity, certificate, entitlement or address policy is represented
/// here.
public enum NinePSecureChannelRole: Sendable {
  case client, server
}

/// An exact-byte 9P transport carrying encrypted and authenticated records
/// over a connected ordered byte stream.
///
/// Tarwin places TLS, QUIC and VPN protocols in user space while the kernel
/// supplies Endpoint objects. This type is therefore the composition adapter
/// between a connected network byte stream and `NinePClient`: the hosting
/// service performs endpoint policy and authenticated key establishment,
/// supplies the fresh directional keys as `NinePSecureChannelSecrets`, and
/// this transport provides the exact synchronous byte-stream surface the 9P
/// client already requires. It is not a replacement for that key
/// establishment and never claims peer identity from a pre-shared key alone.
///
/// Records have a four-byte little-endian plaintext length, ciphertext and a
/// sixteen-byte Poly1305 tag. Large writes are split at the configured record
/// bound and small reads may span records, preserving the stream semantics of
/// 9P rather than exposing records to the client. The 96-bit nonce is the
/// zero-prefixed little-endian record sequence in each direction; every
/// record additionally authenticates the `T9PSEC1` construction label,
/// channel binding, sequence and plaintext length. Reordering, truncation,
/// reflection, length edits and ciphertext edits therefore fail closed. Once
/// a failure occurs the transport is terminal because the ordered stream can
/// no longer be interpreted as the same authenticated session.
///
/// The transport is synchronous and must be serialized by its caller exactly
/// like `NinePClient`. Authentication failure or underlying stream loss
/// invalidates all buffered plaintext as well as later operations: an exact
/// read never returns a prefix and a partial plaintext fragment never becomes
/// a successful frame.
public final class NinePAuthenticatedTransport: NinePByteTransport {
  private let transport: NinePByteTransport
  private let sendKey: [UInt8]
  private let receiveKey: [UInt8]
  private let channelBinding: [UInt8]
  private let maximumRecordBytes: Int
  private var sendSequence = UInt64(0)
  private var receiveSequence = UInt64(0)
  private var plaintext: [UInt8] = []
  private var plaintextOffset = 0
  private var open = true

  /// Adapts `transport` as one end of the session. `maximumRecordBytes` is
  /// bounded at 64 KiB so framing remains small beside 9P's ordinary message
  /// sizes; a composing endpoint may choose a smaller value. Zero or excessive
  /// bounds are refused because they would either make progress impossible or
  /// create unbounded work from a length word.
  public init?(
    wrapping transport: NinePByteTransport,
    role: NinePSecureChannelRole,
    secrets: NinePSecureChannelSecrets,
    maximumRecordBytes: Int = 16 * 1024
  ) {
    guard maximumRecordBytes > 0, maximumRecordBytes <= 64 * 1024 else { return nil }
    self.transport = transport
    switch role {
    case .client:
      sendKey = secrets.clientToServerKey
      receiveKey = secrets.serverToClientKey
    case .server:
      sendKey = secrets.serverToClientKey
      receiveKey = secrets.clientToServerKey
    }
    channelBinding = secrets.channelBinding
    self.maximumRecordBytes = maximumRecordBytes
  }

  private static func append32(_ value: UInt32, to bytes: inout [UInt8]) {
    for index in 0..<4 { bytes.append(UInt8(truncatingIfNeeded: value >> UInt32(index * 8))) }
  }

  private static func append64(_ value: UInt64, to bytes: inout [UInt8]) {
    for index in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(index * 8))) }
  }

  private func nonce(sequence: UInt64) -> [UInt8] {
    var result = [UInt8](repeating: 0, count: 12)
    for index in 0..<8 { result[4 + index] = UInt8(truncatingIfNeeded: sequence >> UInt64(index * 8)) }
    return result
  }

  private func authenticatedData(sequence: UInt64, plaintextBytes: Int) -> [UInt8] {
    var result = Array("T9PSEC1\0".utf8)
    result += channelBinding
    Self.append64(sequence, to: &result)
    Self.append32(UInt32(plaintextBytes), to: &result)
    return result
  }

  private func close() {
    open = false
    plaintext.removeAll(keepingCapacity: false)
    plaintextOffset = 0
  }

  /// Writes all plaintext as one or more authenticated records. An underlying
  /// failure after some records were written is terminal: the peer may have
  /// consumed them, but this exact write cannot report success and no later
  /// write can make the operation atomic.
  public func writeAll(_ bytes: [UInt8]) -> Bool {
    guard open else { return false }
    if bytes.isEmpty { return true }
    var offset = 0
    while offset < bytes.count {
      let amount = min(maximumRecordBytes, bytes.count - offset)
      let piece = Array(bytes[offset..<(offset + amount)])
      let sequence = sendSequence
      guard sequence != UInt64.max,
        let sealed = NinePChaCha20Poly1305.seal(
          key: sendKey, nonce: nonce(sequence: sequence),
          aad: authenticatedData(sequence: sequence, plaintextBytes: amount), plaintext: piece)
      else {
        close()
        return false
      }
      var record = [UInt8]()
      record.reserveCapacity(4 + amount + 16)
      Self.append32(UInt32(amount), to: &record)
      record += sealed.ciphertext
      record += sealed.tag
      guard transport.writeAll(record) else {
        close()
        return false
      }
      sendSequence += 1
      offset += amount
    }
    return true
  }

  private func readRecord() -> Bool {
    guard let lengthBytes = transport.readAll(4), lengthBytes.count == 4 else { return false }
    let length = Int(UInt32(lengthBytes[0]) | UInt32(lengthBytes[1]) << 8
      | UInt32(lengthBytes[2]) << 16 | UInt32(lengthBytes[3]) << 24)
    // Empty records are not produced by this channel. They would add an
    // unauthenticated padding semantic without helping ordered byte delivery,
    // so the fixed contract rejects them as malformed rather than consuming
    // sequence numbers for no data.
    guard length > 0, length <= maximumRecordBytes,
      let sealed = transport.readAll(length + 16), sealed.count == length + 16
    else { return false }
    let ciphertext = Array(sealed[0..<length])
    let tag = Array(sealed[length..<(length + 16)])
    let sequence = receiveSequence
    guard sequence != UInt64.max,
      let opened = NinePChaCha20Poly1305.open(
        key: receiveKey, nonce: nonce(sequence: sequence),
        aad: authenticatedData(sequence: sequence, plaintextBytes: length),
        ciphertext: ciphertext, tag: tag)
    else { return false }
    plaintext += opened
    receiveSequence += 1
    return true
  }

  /// Reads exactly `count` plaintext bytes, decrypting enough complete
  /// records to satisfy the request. Protocol framing above this transport
  /// remains byte exact; record boundaries are intentionally invisible.
  public func readAll(_ count: Int) -> [UInt8]? {
    guard open, count >= 0 else { return nil }
    if count == 0 { return [] }
    while plaintext.count - plaintextOffset < count {
      guard readRecord() else {
        close()
        return nil
      }
    }
    let result = Array(plaintext[plaintextOffset..<(plaintextOffset + count)])
    plaintextOffset += count
    if plaintextOffset == plaintext.count {
      plaintext.removeAll(keepingCapacity: false)
      plaintextOffset = 0
    } else if plaintextOffset >= 4096 {
      plaintext.removeFirst(plaintextOffset)
      plaintextOffset = 0
    }
    return result
  }

  /// Makes later operations fail without closing or otherwise interpreting
  /// the underlying endpoint. Endpoint lifetime and shutdown remain with the
  /// composition that established the connection.
  public func invalidate() { close() }
}
