// §24.4 authenticated migration transport. The canonical memory and stopped-state
// and storage frames deliberately leave peer authentication to this layer. A migration control
// plane provisions one fresh 256-bit session key for one migration attempt; this
// envelope authenticates the exact stream, direction, epoch, sequence and complete
// canonical frame before any migration receiver can consume it.
//
// This layer authenticates and binds frames. It is not a key-exchange or
// confidentiality protocol: Tessera Cloud Services must provision the key and carry
// the byte stream on its confidential host-to-host channel. Reusing one key for a
// second migration epoch is outside the contract even though every envelope is
// independently authenticated.

public enum MigrationAuthenticatedStream: UInt16, Sendable {
  case memory = 1
  case stoppedState = 2
  /// The source-fencing control stream: small ownership-decision records
  /// rather than machine state. It is a stream of its own, not a kind of
  /// either data stream, so a control record can never be transplanted into
  /// a memory or stopped-state position.
  case control = 3
  /// Explicitly transferred non-RAM backing bytes. Storage is not a kind of
  /// memory and does not share memory page ordering, dirty logging or state
  /// object identity, so a storage frame can never be transplanted into either
  /// revision-one machine-state stream.
  case storage = 4
}

public enum MigrationAuthenticationDirection: UInt16, Sendable {
  case sourceToDestination = 1
  case destinationToSource = 2
}

public enum MigrationAuthenticationError: Error, Equatable, Sendable {
  case truncated
  case malformed
  case unsupportedVersion
  case wrongStream
  case wrongDirection
  case authenticationFailed
  case frameMismatch
  case trailingBytes
}

public enum MigrationAuthenticationLimit {
  /// The largest canonical revision-1 payload is a storage data frame: its
  /// fixed 56-byte header plus the shared 1 MiB migration payload bound.
  public static let frameBytes = 1_048_576 + 56
}

/// A 256-bit migration session key. The value is caller-provisioned because
/// key agreement and host identity belong to the migration control plane, not
/// to the frame format. Copies remain ordinary user-space memory; production
/// composition should hand the bytes directly to this type and erase its own
/// copy rather than treating this value as a kernel key object.
public struct MigrationAuthenticationKey: Sendable {
  private let bytes: [UInt8]

  public init?(_ bytes: [UInt8]) {
    guard bytes.count == 32 else { return nil }
    self.bytes = bytes
  }

  fileprivate func withBytes<Result>(_ body: ([UInt8]) -> Result) -> Result {
    body(bytes)
  }
}

private func migrationAuthAppend(_ bytes: inout [UInt8], _ value: UInt64, _ width: Int) {
  for index in 0..<width {
    bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(index * 8)))
  }
}

private func migrationAuthWord(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<width { value |= UInt64(bytes[at + index]) << UInt64(index * 8) }
  return value
}

private let migrationAuthenticationDomain = Array("tvmm migration authentication v1".utf8)

/// HMAC-SHA256 (RFC 2104 over FIPS 180-4). Kept internal so the vTPM and this
/// envelope share tvmm's one SHA-256 compression implementation while tests can
/// pin HMAC against public reference vectors.
func tvmmHmacSHA256(key: [UInt8], chunks: [[UInt8]]) -> [UInt8] {
  var keyBlock = [UInt8](repeating: 0, count: 64)
  if key.count > 64 {
    let reduced = TPM2SHA256.hash(key)
    for index in 0..<32 { keyBlock[index] = reduced[index] }
  } else {
    for (index, byte) in key.enumerated() { keyBlock[index] = byte }
  }

  var innerPad = [UInt8](repeating: 0x36, count: 64)
  var outerPad = [UInt8](repeating: 0x5c, count: 64)
  for index in 0..<64 {
    innerPad[index] ^= keyBlock[index]
    outerPad[index] ^= keyBlock[index]
  }

  var inner = TPM2SHA256()
  inner.add(innerPad)
  for chunk in chunks { inner.add(chunk) }
  let innerDigest = inner.finish()

  var outer = TPM2SHA256()
  outer.add(outerPad)
  outer.add(innerDigest)
  return outer.finish()
}

private func migrationAuthenticationTag(key: [UInt8], header: [UInt8], payload: [UInt8]) -> [UInt8] {
  tvmmHmacSHA256(key: key, chunks: [migrationAuthenticationDomain, header, payload])
}

private func migrationAuthenticationTagsEqual(_ left: ArraySlice<UInt8>, _ right: [UInt8]) -> Bool {
  guard left.count == 32, right.count == 32 else { return false }
  var difference: UInt8 = 0
  for index in 0..<32 { difference |= left[left.startIndex + index] ^ right[index] }
  return difference == 0
}

/// Migration envelope operations. The revision-1 envelope is a fixed 32-byte
/// little-endian header, the complete canonical inner frame and one 32-byte
/// HMAC-SHA256 tag. Header layout:
///
/// - bytes 0...3: magic `TVMA`
/// - bytes 4...5: version 1
/// - bytes 6...7: stream: 1 memory, 2 stopped state, 3 control or 4 storage
/// - bytes 8...9: direction, 1 source→destination or 2 destination→source
/// - bytes 10...11: flags, zero in revision 1
/// - bytes 12...19: migration epoch
/// - bytes 20...27: exact stream sequence
/// - bytes 28...31: inner canonical frame byte count
///
/// The tag covers the domain string, the complete header and the complete inner
/// frame. Envelope epoch/sequence duplication is intentional: it prevents a
/// valid frame from being transplanted into another authenticated position.
public enum MigrationAuthentication {
  public static let headerBytes = 32
  public static let tagBytes = 32
  public static let envelopeOverhead = headerBytes + tagBytes

  public static func seal(
    key: MigrationAuthenticationKey,
    stream: MigrationAuthenticatedStream,
    direction: MigrationAuthenticationDirection,
    epoch: UInt64,
    sequence: UInt64,
    payload: [UInt8]
  ) -> [UInt8]? {
    guard sequence != .max, payload.count <= MigrationAuthenticationLimit.frameBytes
    else { return nil }

    var bytes: [UInt8] = [0x54, 0x56, 0x4d, 0x41]  // "TVMA"
    migrationAuthAppend(&bytes, 1, 2)
    migrationAuthAppend(&bytes, UInt64(stream.rawValue), 2)
    migrationAuthAppend(&bytes, UInt64(direction.rawValue), 2)
    migrationAuthAppend(&bytes, 0, 2)  // flags: none defined in revision 1
    migrationAuthAppend(&bytes, epoch, 8)
    migrationAuthAppend(&bytes, sequence, 8)
    migrationAuthAppend(&bytes, UInt64(payload.count), 4)
    let header = bytes
    let tag = key.withBytes { migrationAuthenticationTag(key: $0, header: header, payload: payload) }
    bytes.append(contentsOf: payload)
    bytes.append(contentsOf: tag)
    return bytes
  }

  public static func open(
    key: MigrationAuthenticationKey,
    stream expectedStream: MigrationAuthenticatedStream,
    direction expectedDirection: MigrationAuthenticationDirection,
    bytes: [UInt8]
  ) -> Result<(epoch: UInt64, sequence: UInt64, payload: [UInt8], consumed: Int), MigrationAuthenticationError> {
    guard bytes.count >= envelopeOverhead else { return .failure(.truncated) }
    guard bytes[0] == 0x54 && bytes[1] == 0x56 && bytes[2] == 0x4d && bytes[3] == 0x41
    else { return .failure(.malformed) }
    guard migrationAuthWord(bytes, 4, 2) == 1 else { return .failure(.unsupportedVersion) }
    let stream = migrationAuthWord(bytes, 6, 2)
    let direction = migrationAuthWord(bytes, 8, 2)
    guard stream == UInt64(expectedStream.rawValue) else { return .failure(.wrongStream) }
    guard direction == UInt64(expectedDirection.rawValue) else { return .failure(.wrongDirection) }
    let epoch = migrationAuthWord(bytes, 12, 8)
    let sequence = migrationAuthWord(bytes, 20, 8)
    let payloadLength = migrationAuthWord(bytes, 28, 4)
    guard migrationAuthWord(bytes, 10, 2) == 0, sequence != .max,
      payloadLength <= UInt64(MigrationAuthenticationLimit.frameBytes),
      payloadLength <= UInt64(Int.max)
    else { return .failure(.malformed) }
    guard UInt64(bytes.count - envelopeOverhead) >= payloadLength else { return .failure(.truncated) }

    let payloadCount = Int(payloadLength)
    let header = Array(bytes[..<headerBytes])
    let payloadEnd = headerBytes + payloadCount
    let payload = Array(bytes[headerBytes..<payloadEnd])
    let suppliedTag = bytes[payloadEnd..<(payloadEnd + tagBytes)]
    let expectedTag = key.withBytes {
      migrationAuthenticationTag(key: $0, header: header, payload: payload)
    }
    guard migrationAuthenticationTagsEqual(suppliedTag, expectedTag) else {
      return .failure(.authenticationFailed)
    }
    return .success((epoch, sequence, payload, payloadEnd + tagBytes))
  }

  public static func openExact(
    key: MigrationAuthenticationKey,
    stream: MigrationAuthenticatedStream,
    direction: MigrationAuthenticationDirection,
    bytes: [UInt8]
  ) -> Result<(epoch: UInt64, sequence: UInt64, payload: [UInt8]), MigrationAuthenticationError> {
    switch open(key: key, stream: stream, direction: direction, bytes: bytes) {
    case .failure(let error): return .failure(error)
    case .success(let decoded):
      guard decoded.consumed == bytes.count else { return .failure(.trailingBytes) }
      return .success((decoded.epoch, decoded.sequence, decoded.payload))
    }
  }
}

private func migrationAuthenticatedMemoryFrame(
  _ payload: [UInt8], epoch: UInt64, sequence: UInt64
) -> Result<MigrationFrame, MigrationAuthenticationError> {
  switch decodeMigrationFrame(payload) {
  case .failure:
    return .failure(.malformed)
  case .success(let decoded):
    guard decoded.consumed == payload.count else { return .failure(.malformed) }
    guard decoded.frame.epoch == epoch, decoded.frame.sequence == sequence else {
      return .failure(.frameMismatch)
    }
    return .success(decoded.frame)
  }
}

private func migrationAuthenticatedStateFrame(
  _ payload: [UInt8], epoch: UInt64, sequence: UInt64
) -> Result<MigrationStateFrame, MigrationAuthenticationError> {
  switch decodeMigrationStateFrame(payload) {
  case .failure:
    return .failure(.malformed)
  case .success(let decoded):
    guard decoded.consumed == payload.count else { return .failure(.malformed) }
    guard decoded.frame.epoch == epoch, decoded.frame.sequence == sequence else {
      return .failure(.frameMismatch)
    }
    return .success(decoded.frame)
  }
}

private func migrationAuthenticatedStorageFrame(
  _ payload: [UInt8], epoch: UInt64, sequence: UInt64
) -> Result<MigrationStorageFrame, MigrationAuthenticationError> {
  switch decodeMigrationStorageFrame(payload) {
  case .failure:
    return .failure(.malformed)
  case .success(let decoded):
    guard decoded.consumed == payload.count else { return .failure(.malformed) }
    guard decoded.frame.epoch == epoch, decoded.frame.sequence == sequence else {
      return .failure(.frameMismatch)
    }
    return .success(decoded.frame)
  }
}

/// Seal one canonical memory-precopy frame for the source→destination stream.
public func sealAuthenticatedMigrationMemoryFrame(
  key: MigrationAuthenticationKey, frame: MigrationFrame
) -> [UInt8]? {
  guard let payload = encodeMigrationFrame(frame) else { return nil }
  return MigrationAuthentication.seal(
    key: key, stream: .memory, direction: .sourceToDestination,
    epoch: frame.epoch, sequence: frame.sequence, payload: payload)
}

/// Open one memory envelope from the front of a byte stream. Authentication and
/// canonical validation both complete before the frame is returned; a short
/// suffix is truncation only after the authenticated envelope's declared shape.
public func openAuthenticatedMigrationMemoryFrame(
  key: MigrationAuthenticationKey, bytes: [UInt8]
) -> Result<(frame: MigrationFrame, consumed: Int), MigrationAuthenticationError> {
  switch MigrationAuthentication.open(
    key: key, stream: .memory, direction: .sourceToDestination, bytes: bytes)
  {
  case .failure(let error): return .failure(error)
  case .success(let envelope):
    switch migrationAuthenticatedMemoryFrame(
      envelope.payload, epoch: envelope.epoch, sequence: envelope.sequence)
    {
    case .failure(let error): return .failure(error)
    case .success(let frame): return .success((frame, envelope.consumed))
    }
  }
}

public func openExactAuthenticatedMigrationMemoryFrame(
  key: MigrationAuthenticationKey, bytes: [UInt8]
) -> Result<MigrationFrame, MigrationAuthenticationError> {
  switch openAuthenticatedMigrationMemoryFrame(key: key, bytes: bytes) {
  case .failure(let error): return .failure(error)
  case .success(let decoded):
    guard decoded.consumed == bytes.count else { return .failure(.trailingBytes) }
    return .success(decoded.frame)
  }
}

/// Seal one canonical stopped CPU/device-state frame for the source→destination
/// stream. Memory and state use distinct stream labels so one cannot be
/// transplanted into the other even at the same epoch and sequence.
public func sealAuthenticatedMigrationStateFrame(
  key: MigrationAuthenticationKey, frame: MigrationStateFrame
) -> [UInt8]? {
  guard let payload = encodeMigrationStateFrame(frame) else { return nil }
  return MigrationAuthentication.seal(
    key: key, stream: .stoppedState, direction: .sourceToDestination,
    epoch: frame.epoch, sequence: frame.sequence, payload: payload)
}

public func openAuthenticatedMigrationStateFrame(
  key: MigrationAuthenticationKey, bytes: [UInt8]
) -> Result<(frame: MigrationStateFrame, consumed: Int), MigrationAuthenticationError> {
  switch MigrationAuthentication.open(
    key: key, stream: .stoppedState, direction: .sourceToDestination, bytes: bytes)
  {
  case .failure(let error): return .failure(error)
  case .success(let envelope):
    switch migrationAuthenticatedStateFrame(
      envelope.payload, epoch: envelope.epoch, sequence: envelope.sequence)
    {
    case .failure(let error): return .failure(error)
    case .success(let frame): return .success((frame, envelope.consumed))
    }
  }
}

public func openExactAuthenticatedMigrationStateFrame(
  key: MigrationAuthenticationKey, bytes: [UInt8]
) -> Result<MigrationStateFrame, MigrationAuthenticationError> {
  switch openAuthenticatedMigrationStateFrame(key: key, bytes: bytes) {
  case .failure(let error): return .failure(error)
  case .success(let decoded):
    guard decoded.consumed == bytes.count else { return .failure(.trailingBytes) }
    return .success(decoded.frame)
  }
}

/// Seal one canonical storage-transfer frame for the source→destination
/// storage stream. Like memory and stopped state, the exact inner epoch and
/// sequence are repeated in the authenticated envelope so a valid frame cannot
/// be replayed at another position.
public func sealAuthenticatedMigrationStorageFrame(
  key: MigrationAuthenticationKey, frame: MigrationStorageFrame
) -> [UInt8]? {
  guard let payload = encodeMigrationStorageFrame(frame) else { return nil }
  return MigrationAuthentication.seal(
    key: key, stream: .storage, direction: .sourceToDestination,
    epoch: frame.epoch, sequence: frame.sequence, payload: payload)
}

/// Open one authenticated storage envelope from the front of a byte stream.
/// Authentication, canonical storage validation and inner epoch/sequence
/// binding all complete before the frame is returned.
public func openAuthenticatedMigrationStorageFrame(
  key: MigrationAuthenticationKey, bytes: [UInt8]
) -> Result<(frame: MigrationStorageFrame, consumed: Int), MigrationAuthenticationError> {
  switch MigrationAuthentication.open(
    key: key, stream: .storage, direction: .sourceToDestination, bytes: bytes)
  {
  case .failure(let error): return .failure(error)
  case .success(let envelope):
    switch migrationAuthenticatedStorageFrame(
      envelope.payload, epoch: envelope.epoch, sequence: envelope.sequence)
    {
    case .failure(let error): return .failure(error)
    case .success(let frame): return .success((frame, envelope.consumed))
    }
  }
}

/// Open one authenticated storage envelope that must occupy its complete byte
/// array. A suffix is protocol drift, not an ignorable implementation detail.
public func openExactAuthenticatedMigrationStorageFrame(
  key: MigrationAuthenticationKey, bytes: [UInt8]
) -> Result<MigrationStorageFrame, MigrationAuthenticationError> {
  switch openAuthenticatedMigrationStorageFrame(key: key, bytes: bytes) {
  case .failure(let error): return .failure(error)
  case .success(let decoded):
    guard decoded.consumed == bytes.count else { return .failure(.trailingBytes) }
    return .success(decoded.frame)
  }
}
