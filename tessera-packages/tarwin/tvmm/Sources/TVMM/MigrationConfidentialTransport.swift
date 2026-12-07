// §24.4 confidential migration byte-stream transport. TVMA authenticates the
// migration frames and control records themselves; this layer is the ordered
// host-to-host byte stream on which those already authenticated envelopes may
// travel without exposing guest memory, device state or ownership decisions to
// the network. It is deliberately small: ChaCha20 encryption of complete
// bounded plaintext records, then HMAC-SHA256 over the exact header and
// ciphertext. Keys are directional and connection-specific expansions of the
// attempt's provisioned transport secret.
//
// This is not a discovery, handshake or host-identity protocol. The host
// control plane supplies an already authenticated channel and provisions keys
// through MigrationKeyProvisioning. Reconnection likewise belongs to that
// control plane: both ends construct the same next connection number, which
// expands fresh keys and restarts exact per-direction sequence evidence.

/// Which migration endpoint a confidential peer is. The direction on the wire
/// is the sender's migration direction, so a source's outbound bytes are
/// source→destination and its inbound bytes are destination→source; the
/// destination peer is exactly the converse. This role check makes reflection
/// of one direction's frame back toward its sender a protocol failure rather
/// than a second valid stream.
public enum MigrationPeerRole: Sendable {
  case source
  case destination

  var outboundDirection: MigrationAuthenticationDirection {
    switch self {
    case .source: return .sourceToDestination
    case .destination: return .destinationToSource
    }
  }

  var inboundDirection: MigrationAuthenticationDirection {
    switch self {
    case .source: return .destinationToSource
    case .destination: return .sourceToDestination
    }
  }
}

public enum MigrationConfidentialTransportError: Error, Equatable, Sendable {
  /// Input ended with part of a frame still buffered. A transport close at
  /// such a point is not a clean connection end.
  case truncated
  /// Magic, revision, reserved bits, direction, length or frame arithmetic
  /// is outside the canonical format.
  case malformed
  /// The frame carries a nonzero revision other than one.
  case unsupportedVersion
  /// The HMAC-SHA256 over the exact header and ciphertext did not match.
  case authenticationFailed
  /// The frame was authentic but not at the exact next sequence for its
  /// direction and connection: a replay, gap or reordering.
  case sequenceMismatch
  /// A frame names a direction that cannot arrive at this peer role.
  case wrongDirection
  /// The plaintext is empty or larger than the bounded migration envelope.
  case plaintextTooLarge
  /// The sequence or connection space is exhausted. A migration attempt must
  /// end before either wraps; there is no silent renumbering.
  case exhausted
}

public enum MigrationConfidentialTransportLimit {
  /// The largest plaintext is the largest complete TVMA migration envelope:
  /// the canonical frame bound plus that envelope's fixed overhead.
  public static let plaintextBytes =
    MigrationAuthenticationLimit.frameBytes + MigrationAuthentication.envelopeOverhead
  public static let headerBytes = 40
  public static let tagBytes = 32
  public static let frameOverhead = headerBytes + tagBytes
  public static let frameBytes = plaintextBytes + frameOverhead
}

/// One plaintext record recovered from the confidential stream. Direction and
/// sequence are exposed as evidence even though a peer accepts only its one
/// inbound direction: diagnostics can name the exact position at which input
/// stopped without weakening the ordering check.
public struct MigrationConfidentialMessage: Equatable, Sendable {
  public let direction: MigrationAuthenticationDirection
  public let sequence: UInt64
  public let plaintext: [UInt8]
}

private func migrationTransportAppend(_ bytes: inout [UInt8], _ value: UInt64, _ width: Int) {
  for index in 0..<width {
    bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(index * 8)))
  }
}

private func migrationTransportWord(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<width { value |= UInt64(bytes[at + index]) << UInt64(index * 8) }
  return value
}

private func migrationTransportLoad32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
  UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
    | UInt32(bytes[at + 3]) << 24
}

private func migrationTransportStore32(_ word: UInt32, into bytes: inout [UInt8], at: Int) {
  bytes[at] = UInt8(truncatingIfNeeded: word)
  bytes[at + 1] = UInt8(truncatingIfNeeded: word >> 8)
  bytes[at + 2] = UInt8(truncatingIfNeeded: word >> 16)
  bytes[at + 3] = UInt8(truncatingIfNeeded: word >> 24)
}

/// RFC 8439 ChaCha20 block and stream operations. The implementation is kept
/// inside tvmm for the same reason as SHA-256: the migration transport is a
/// fixed-protocol security boundary, not a general cryptographic library.
enum MigrationChaCha20 {
  @inline(__always) private static func rotate(_ value: UInt32, _ bits: UInt32) -> UInt32 {
    (value << bits) | (value >> (32 - bits))
  }

  @inline(__always) private static func quarterRound(
    _ state: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int
  ) {
    state[a] &+= state[b]
    state[d] = rotate(state[d] ^ state[a], 16)
    state[c] &+= state[d]
    state[b] = rotate(state[b] ^ state[c], 12)
    state[a] &+= state[b]
    state[d] = rotate(state[d] ^ state[a], 8)
    state[c] &+= state[d]
    state[b] = rotate(state[b] ^ state[c], 7)
  }

  /// One 64-byte block for a 32-byte key, 12-byte nonce and 32-bit counter.
  static func block(key: [UInt8], nonce: [UInt8], counter: UInt32) -> [UInt8]? {
    guard key.count == 32, nonce.count == 12 else { return nil }
    var initial = [UInt32](repeating: 0, count: 16)
    initial[0] = 0x6170_7865
    initial[1] = 0x3320_646e
    initial[2] = 0x7962_2d32
    initial[3] = 0x6b20_6574
    for index in 0..<8 { initial[4 + index] = migrationTransportLoad32(key, index * 4) }
    initial[12] = counter
    initial[13] = migrationTransportLoad32(nonce, 0)
    initial[14] = migrationTransportLoad32(nonce, 4)
    initial[15] = migrationTransportLoad32(nonce, 8)

    var working = initial
    for _ in 0..<10 {
      quarterRound(&working, 0, 4, 8, 12)
      quarterRound(&working, 1, 5, 9, 13)
      quarterRound(&working, 2, 6, 10, 14)
      quarterRound(&working, 3, 7, 11, 15)
      quarterRound(&working, 0, 5, 10, 15)
      quarterRound(&working, 1, 6, 11, 12)
      quarterRound(&working, 2, 7, 8, 13)
      quarterRound(&working, 3, 4, 9, 14)
    }

    var output = [UInt8](repeating: 0, count: 64)
    for index in 0..<16 {
      migrationTransportStore32(working[index] &+ initial[index], into: &output, at: index * 4)
    }
    return output
  }

  /// XOR bytes with the ChaCha20 stream starting at `initialCounter`. The
  /// migration plaintext bound is far below the 256 GiB counter space, so a
  /// valid input cannot exhaust the counter.
  static func xor(
    _ input: [UInt8], key: [UInt8], nonce: [UInt8], initialCounter: UInt32 = 0
  ) -> [UInt8]? {
    var output = [UInt8](repeating: 0, count: input.count)
    var offset = 0
    var counter = initialCounter
    while offset < input.count {
      guard let block = block(key: key, nonce: nonce, counter: counter) else { return nil }
      let count = min(64, input.count - offset)
      for index in 0..<count { output[offset + index] = input[offset + index] ^ block[index] }
      offset += count
      counter &+= 1
      guard counter != 0 || offset == input.count else { return nil }
    }
    return output
  }
}

private struct MigrationDirectionKeys: Sendable {
  let encryption: [UInt8]
  let authentication: [UInt8]
}

private func migrationDirectionInfo(
  epoch: UInt64, connection: UInt64, direction: MigrationAuthenticationDirection
) -> [UInt8] {
  var info = Array("tvmm migration v1 direction keys".utf8)
  migrationTransportAppend(&info, epoch, 8)
  migrationTransportAppend(&info, connection, 8)
  migrationTransportAppend(&info, UInt64(direction.rawValue), 2)
  return info
}

private func migrationDirectionKeys(
  secret: MigrationTransportSecret,
  epoch: UInt64,
  connection: UInt64,
  direction: MigrationAuthenticationDirection
) -> MigrationDirectionKeys? {
  let derived = secret.withBytes { bytes in
    // The provisioned transport secret is already a pseudorandom HKDF key for
    // this exact migration attempt. Per-direction and per-connection keys are
    // expansions of it; extracting again would add no identity evidence.
    MigrationHKDF.expand(
      pseudoRandomKey: bytes,
      info: migrationDirectionInfo(epoch: epoch, connection: connection, direction: direction),
      length: 64)
  }
  guard let derived else { return nil }
  return MigrationDirectionKeys(encryption: Array(derived[..<32]), authentication: Array(derived[32...]))
}

private func migrationTransportNonce(connection: UInt64, sequence: UInt64) -> [UInt8] {
  var nonce: [UInt8] = []
  migrationTransportAppend(&nonce, connection & 0xffff_ffff, 4)
  migrationTransportAppend(&nonce, sequence, 8)
  return nonce
}

private func migrationTransportHeader(
  direction: MigrationAuthenticationDirection,
  epoch: UInt64,
  connection: UInt64,
  sequence: UInt64,
  plaintextBytes: Int
) -> [UInt8] {
  var bytes: [UInt8] = [0x54, 0x56, 0x4d, 0x53]  // "TVMS"
  migrationTransportAppend(&bytes, 1, 2)
  migrationTransportAppend(&bytes, UInt64(direction.rawValue), 2)
  migrationTransportAppend(&bytes, epoch, 8)
  migrationTransportAppend(&bytes, connection, 8)
  migrationTransportAppend(&bytes, sequence, 8)
  migrationTransportAppend(&bytes, UInt64(plaintextBytes), 4)
  migrationTransportAppend(&bytes, 0, 4)  // flags: none in revision 1
  return bytes
}

private let migrationTransportAuthenticationDomain = Array(
  "tvmm migration confidential transport v1".utf8)

private func migrationTransportTag(
  key: [UInt8], header: [UInt8], ciphertext: [UInt8]
) -> [UInt8] {
  tvmmHmacSHA256(key: key, chunks: [migrationTransportAuthenticationDomain, header, ciphertext])
}

private struct MigrationRawFrame {
  let direction: MigrationAuthenticationDirection
  let epoch: UInt64
  let connection: UInt64
  let sequence: UInt64
  let header: [UInt8]
  let ciphertext: [UInt8]
  let tag: [UInt8]
}

/// Bounded ordered byte-stream reassembly. The parser holds at most one
/// maximum-size incomplete frame plus newly supplied input and never scans
/// for magic: the stream is length-framed, so work stays proportional to the
/// bytes supplied rather than to connection or migration history.
private struct MigrationConfidentialFrameParser {
  private var buffered: [UInt8] = []
  private var start = 0
  private var failed = false

  var bufferedBytes: Int { buffered.count - start }

  private mutating func reject(
    _ error: MigrationConfidentialTransportError
  ) -> Result<[MigrationRawFrame], MigrationConfidentialTransportError> {
    failed = true
    return .failure(error)
  }

  mutating func append(
    _ chunk: [UInt8]
  ) -> Result<[MigrationRawFrame], MigrationConfidentialTransportError> {
    guard !failed else { return .failure(.malformed) }
    buffered.append(contentsOf: chunk)
    var frames: [MigrationRawFrame] = []

    // Reject malformed fixed fields as soon as their bytes exist. Waiting
    // for a whole header first would let hostile plaintext remain merely
    // buffered even though its first bytes already prove it is not TVMS.
    let available = buffered.count - start
    if available >= 4 {
      let at = start
      guard buffered[at] == 0x54, buffered[at + 1] == 0x56,
        buffered[at + 2] == 0x4d, buffered[at + 3] == 0x53
      else { return reject(.malformed) }
    }
    if available >= 6 {
      guard migrationTransportWord(buffered, start + 4, 2) == 1 else {
        return reject(.unsupportedVersion)
      }
    }
    if available >= 8 {
      let directionWord = migrationTransportWord(buffered, start + 6, 2)
      guard directionWord == 1 || directionWord == 2 else { return reject(.malformed) }
    }
    if available >= 36 {
      let length = migrationTransportWord(buffered, start + 32, 4)
      guard length != 0, length <= UInt64(MigrationConfidentialTransportLimit.plaintextBytes)
      else { return reject(.malformed) }
    }
    if available >= 40 {
      guard migrationTransportWord(buffered, start + 36, 4) == 0
      else { return reject(.malformed) }
    }

    while buffered.count - start >= MigrationConfidentialTransportLimit.headerBytes {
      let at = start
      guard buffered[at] == 0x54, buffered[at + 1] == 0x56,
        buffered[at + 2] == 0x4d, buffered[at + 3] == 0x53
      else { return reject(.malformed) }
      guard migrationTransportWord(buffered, at + 4, 2) == 1 else {
        return reject(.unsupportedVersion)
      }
      let directionWord = migrationTransportWord(buffered, at + 6, 2)
      guard directionWord == 1 || directionWord == 2 else { return reject(.malformed) }
      let length = migrationTransportWord(buffered, at + 32, 4)
      guard length != 0, length <= UInt64(MigrationConfidentialTransportLimit.plaintextBytes),
        migrationTransportWord(buffered, at + 36, 4) == 0
      else { return reject(.malformed) }
      let plaintextCount = Int(length)
      let total = MigrationConfidentialTransportLimit.frameOverhead + plaintextCount
      guard buffered.count - start >= total else { break }

      let end = start + total
      let header = Array(buffered[start..<(start + MigrationConfidentialTransportLimit.headerBytes)])
      let ciphertext = Array(
        buffered[(start + MigrationConfidentialTransportLimit.headerBytes)..<(end - MigrationConfidentialTransportLimit.tagBytes)])
      let tag = Array(buffered[(end - MigrationConfidentialTransportLimit.tagBytes)..<end])
      let direction: MigrationAuthenticationDirection = directionWord == 1 ? .sourceToDestination : .destinationToSource
      frames.append(
        MigrationRawFrame(
          direction: direction,
          epoch: migrationTransportWord(header, 8, 8),
          connection: migrationTransportWord(header, 16, 8),
          sequence: migrationTransportWord(header, 24, 8),
          header: header,
          ciphertext: ciphertext,
          tag: tag))
      start = end
    }

    if start == buffered.count {
      buffered.removeAll(keepingCapacity: true)
      start = 0
    } else if start >= 65_536 {
      buffered.removeFirst(start)
      start = 0
    }
    return .success(frames)
  }

  mutating func finish() -> Result<Void, MigrationConfidentialTransportError> {
    guard !failed else { return .failure(.malformed) }
    guard bufferedBytes == 0 else {
      failed = true
      return .failure(.truncated)
    }
    return .success(())
  }
}

private struct MigrationConfidentialSender {
  let keys: MigrationDirectionKeys
  let direction: MigrationAuthenticationDirection
  let epoch: UInt64
  let connection: UInt64
  private(set) var nextSequence: UInt64 = 1

  private func makeFrame(
    _ plaintext: [UInt8], sequence: UInt64
  ) -> Result<[UInt8], MigrationConfidentialTransportError> {
    guard !plaintext.isEmpty, plaintext.count <= MigrationConfidentialTransportLimit.plaintextBytes
    else { return .failure(.plaintextTooLarge) }
    let header = migrationTransportHeader(
      direction: direction, epoch: epoch, connection: connection,
      sequence: sequence, plaintextBytes: plaintext.count)
    let nonce = migrationTransportNonce(connection: connection, sequence: sequence)
    guard let ciphertext = MigrationChaCha20.xor(plaintext, key: keys.encryption, nonce: nonce)
    else { return .failure(.malformed) }
    let tag = migrationTransportTag(key: keys.authentication, header: header, ciphertext: ciphertext)
    return .success(header + ciphertext + tag)
  }

  mutating func protect(
    _ plaintext: [UInt8]
  ) -> Result<[UInt8], MigrationConfidentialTransportError> {
    guard nextSequence != .max else { return .failure(.exhausted) }
    switch makeFrame(plaintext, sequence: nextSequence) {
    case .failure(let error): return .failure(error)
    case .success(let frame):
      nextSequence += 1
      return .success(frame)
    }
  }

  /// Protect a record only when the byte-stream consumer accepts the whole
  /// frame. False acceptance is definite pre-send backpressure: the transport
  /// sequence is not consumed, so a later retry cannot invent a gap the
  /// receiver must refuse. True acceptance publishes the frame and consumes
  /// exactly one sequence.
  mutating func protectWhenAccepted(
    _ plaintext: [UInt8], accept: ([UInt8]) -> Bool
  ) -> Result<Bool, MigrationConfidentialTransportError> {
    guard nextSequence != .max else { return .failure(.exhausted) }
    switch makeFrame(plaintext, sequence: nextSequence) {
    case .failure(let error): return .failure(error)
    case .success(let frame):
      guard accept(frame) else { return .success(false) }
      nextSequence += 1
      return .success(true)
    }
  }
}

/// One end of the confidential migration byte stream. Frames are encrypted
/// before authentication-independent bytes leave the peer, and input is
/// authenticated before sequence or plaintext interpretation. Failure poisons
/// the receiving side of this connection: migration reconnects on fresh
/// connection keys rather than continuing after ambiguous input.
public struct MigrationConfidentialPeer: Sendable {
  public let role: MigrationPeerRole
  public let epoch: UInt64
  public let connection: UInt64
  private var sender: MigrationConfidentialSender
  private let inboundKeys: MigrationDirectionKeys
  private var parser = MigrationConfidentialFrameParser()
  private var expectedIncomingSequence: UInt64 = 1
  private var inputFailed = false

  public init?(
    role: MigrationPeerRole,
    transport: MigrationTransportSecret,
    epoch: UInt64,
    connection: UInt64 = 1
  ) {
    guard epoch != 0, epoch != .max, connection != 0, connection <= UInt64(UInt32.max)
    else { return nil }
    guard
      let outbound = migrationDirectionKeys(
        secret: transport, epoch: epoch, connection: connection,
        direction: role.outboundDirection),
      let inbound = migrationDirectionKeys(
        secret: transport, epoch: epoch, connection: connection,
        direction: role.inboundDirection)
    else { return nil }
    self.role = role
    self.epoch = epoch
    self.connection = connection
    sender = MigrationConfidentialSender(
      keys: outbound, direction: role.outboundDirection,
      epoch: epoch, connection: connection)
    inboundKeys = inbound
  }

  public var bufferedInputBytes: Int { parser.bufferedBytes }
  public var inputIsFailed: Bool { inputFailed }
  /// Whether the outbound sequence space has reached its terminal reserved
  /// value. Control-plane composition checks this before making an ownership
  /// decision so protection cannot fail after the decision exists.
  public var outboundSequenceIsExhausted: Bool { sender.nextSequence == .max }

  /// Encrypt and authenticate one complete plaintext record for this peer's
  /// outbound direction. The plaintext will normally be a complete TVMA
  /// migration envelope; this transport deliberately does not inspect or
  /// reorder migration streams inside it.
  public mutating func protect(
    _ plaintext: [UInt8]
  ) -> Result<[UInt8], MigrationConfidentialTransportError> {
    sender.protect(plaintext)
  }

  /// Offer one protected record to a byte-stream consumer. The sequence
  /// advances only when `accept` returns true, which makes this the correct
  /// primitive underneath migration emission's definite pre-effect
  /// backpressure contract.
  public mutating func protectWhenAccepted(
    _ plaintext: [UInt8], accept: ([UInt8]) -> Bool
  ) -> Result<Bool, MigrationConfidentialTransportError> {
    sender.protectWhenAccepted(plaintext, accept: accept)
  }

  private mutating func reject(
    _ error: MigrationConfidentialTransportError
  ) -> Result<[MigrationConfidentialMessage], MigrationConfidentialTransportError> {
    inputFailed = true
    return .failure(error)
  }

  /// Accept inbound bytes at arbitrary chunk boundaries. The first failure is
  /// the exact unaccepted position and poisons the rest of this connection.
  /// Because a confidential migration connection is abandoned after such a
  /// failure, frames parsed earlier in the same chunk are withheld with that
  /// failure rather than being half-consumed by the caller. Plaintext is never
  /// released before the encrypt-then-MAC tag, direction, epoch, connection
  /// and exact sequence all validate.
  public mutating func acceptInput(
    _ chunk: [UInt8]
  ) -> Result<[MigrationConfidentialMessage], MigrationConfidentialTransportError> {
    guard !inputFailed else { return .failure(.malformed) }
    let frames: [MigrationRawFrame]
    switch parser.append(chunk) {
    case .failure(let error):
      inputFailed = true
      return .failure(error)
    case .success(let parsed): frames = parsed
    }

    var messages: [MigrationConfidentialMessage] = []
    for frame in frames {
      guard frame.direction == role.inboundDirection else {
        return reject(.wrongDirection)
      }
      guard frame.epoch == epoch, frame.connection == connection else {
        return reject(.malformed)
      }
      guard frame.header.count == MigrationConfidentialTransportLimit.headerBytes,
        frame.tag.count == MigrationConfidentialTransportLimit.tagBytes
      else { return reject(.malformed) }
      let ciphertext = frame.ciphertext
      let suppliedTag = frame.tag
      let expectedTag = migrationTransportTag(
        key: inboundKeys.authentication, header: frame.header, ciphertext: ciphertext)
      var difference: UInt8 = 0
      for index in 0..<32 { difference |= suppliedTag[index] ^ expectedTag[index] }
      guard difference == 0 else { return reject(.authenticationFailed) }
      guard frame.sequence == expectedIncomingSequence, frame.sequence != .max
      else { return reject(.sequenceMismatch) }
      let nonce = migrationTransportNonce(connection: connection, sequence: frame.sequence)
      guard let plaintext = MigrationChaCha20.xor(ciphertext, key: inboundKeys.encryption, nonce: nonce)
      else { return reject(.malformed) }
      expectedIncomingSequence += 1
      messages.append(
        MigrationConfidentialMessage(
          direction: frame.direction, sequence: frame.sequence, plaintext: plaintext))
    }
    return .success(messages)
  }

  /// Finish this connection's inbound stream. Clean closure is meaningful to
  /// the host transport, but a partial encrypted frame is never a clean end.
  public mutating func finishInput() -> Result<Void, MigrationConfidentialTransportError> {
    switch parser.finish() {
    case .failure(let error):
      inputFailed = true
      return .failure(error)
    case .success: return .success(())
    }
  }

  /// Construct the next connection when the caller still holds the attempt's
  /// provisioned transport secret. Keeping the secret outside the peer means
  /// an active peer object does not unnecessarily retain key material needed
  /// only at connection establishment.
  public func replacementConnection(
    transport: MigrationTransportSecret
  ) -> MigrationConfidentialPeer? {
    guard connection < UInt64(UInt32.max) else { return nil }
    return MigrationConfidentialPeer(
      role: role, transport: transport, epoch: epoch, connection: connection + 1)
  }
}
