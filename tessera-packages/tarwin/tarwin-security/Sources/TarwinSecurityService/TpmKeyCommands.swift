import TarwinSecurity

// TPM custody of hardware-root-sealed keys (Tarwin.md section 25.7). The
// portable codec fixes the one Load/Unseal/Flush transaction vocabulary the
// security service may use for a TPM-sealed key object. The private area is
// opaque ciphertext of the TPM hierarchy; clear key bytes appear only in
// pinned kernel transfer scratch after TPM2_Unseal and are installed directly
// into the kernel keyring by the adapter in TarwinAttestService.

private let tpmKeyStSessions: UInt16 = 0x8002
private let tpmKeyStNoSessions: UInt16 = 0x8001
private let tpmKeyRcSuccess: UInt32 = 0
private let tpmKeyCcCreate: UInt32 = 0x0000_0153
private let tpmKeyCcLoad: UInt32 = 0x0000_0157
private let tpmKeyCcUnseal: UInt32 = 0x0000_015e
private let tpmKeyCcFlushContext: UInt32 = 0x0000_0165
private let tpmKeyCcStartAuthSession: UInt32 = 0x0000_0176
private let tpmKeyCcPolicyPCR: UInt32 = 0x0000_017f
private let tpmKeyRhPasswordSession: UInt32 = 0x4000_0009
private let tpmKeyRhNull: UInt32 = 0x4000_0007
private let tpmKeyAlgSha256: UInt16 = 0x000b
private let tpmKeyAlgNull: UInt16 = 0x0010
private let tpmKeyPolicySessionType: UInt8 = 0x01

private func tpmKeyBE16(_ bytes: UnsafeRawBufferPointer, at: Int) -> UInt16 {
  UInt16(bytes[at]) << 8 | UInt16(bytes[at + 1])
}

private func tpmKeyBE32(_ bytes: UnsafeRawBufferPointer, at: Int) -> UInt32 {
  UInt32(bytes[at]) << 24 | UInt32(bytes[at + 1]) << 16
    | UInt32(bytes[at + 2]) << 8 | UInt32(bytes[at + 3])
}

private func tpmKeyWriteBE16(
  _ value: UInt16, into output: UnsafeMutableRawBufferPointer, at position: inout Int
) {
  output[position] = UInt8(truncatingIfNeeded: value >> 8)
  output[position + 1] = UInt8(truncatingIfNeeded: value)
  position += 2
}

private func tpmKeyWriteBE32(
  _ value: UInt32, into output: UnsafeMutableRawBufferPointer, at position: inout Int
) {
  output[position] = UInt8(truncatingIfNeeded: value >> 24)
  output[position + 1] = UInt8(truncatingIfNeeded: value >> 16)
  output[position + 2] = UInt8(truncatingIfNeeded: value >> 8)
  output[position + 3] = UInt8(truncatingIfNeeded: value)
  position += 4
}

private func tpmKeyWriteBytes(
  _ input: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer,
  at position: inout Int
) {
  for byte in input {
    output[position] = byte
    position += 1
  }
}

private func tpmKeyMutableDisjoint(
  _ first: UnsafeMutableRawBufferPointer,
  _ second: UnsafeMutableRawBufferPointer
) -> Bool {
  memoryRegionsDisjoint(
    UnsafeRawPointer(first.baseAddress), first.count,
    UnsafeRawPointer(second.baseAddress), second.count)
}

private func tpmKeyCommandHeader(
  code: UInt32, commandBytes: Int, into output: UnsafeMutableRawBufferPointer
) -> Int {
  var position = 0
  tpmKeyWriteBE16(tpmKeyStSessions, into: output, at: &position)
  tpmKeyWriteBE32(UInt32(commandBytes), into: output, at: &position)
  tpmKeyWriteBE32(code, into: output, at: &position)
  return position
}

private func tpmKeyWriteEmptyPasswordAuthorization(
  into output: UnsafeMutableRawBufferPointer, at position: inout Int
) {
  tpmKeyWriteBE32(9, into: output, at: &position)
  tpmKeyWriteBE32(tpmKeyRhPasswordSession, into: output, at: &position)
  tpmKeyWriteBE16(0, into: output, at: &position)
  output[position] = 0
  position += 1
  tpmKeyWriteBE16(0, into: output, at: &position)
}

private func tpmKeyResponseHeaderValid(
  _ response: UnsafeRawBufferPointer, sessions: Bool
) -> Bool {
  guard response.count >= 10, response.count <= Int(UInt32.max) else { return false }
  return tpmKeyBE16(response, at: 0) == (sessions ? tpmKeyStSessions : tpmKeyStNoSessions)
    && tpmKeyBE32(response, at: 2) == UInt32(response.count)
    && tpmKeyBE32(response, at: 6) == tpmKeyRcSuccess
}

private func tpmKeyPasswordResponseTrailerValid(
  _ response: UnsafeRawBufferPointer, from position: Int
) -> Bool {
  guard position >= 0, position <= response.count, response.count - position == 5
  else { return false }
  for index in position..<response.count where response[index] != 0 { return false }
  return true
}

private func tpmKeyNoSessionCommandHeader(
  code: UInt32, commandBytes: Int, into output: UnsafeMutableRawBufferPointer
) -> Int {
  var position = 0
  tpmKeyWriteBE16(tpmKeyStNoSessions, into: output, at: &position)
  tpmKeyWriteBE32(UInt32(commandBytes), into: output, at: &position)
  tpmKeyWriteBE32(code, into: output, at: &position)
  return position
}

private func tpmKeyHashBE32(_ value: UInt32, into state: inout SHA256) {
  var bytes = InlineArray<4, UInt8>(repeating: 0)
  bytes[0] = UInt8(truncatingIfNeeded: value >> 24)
  bytes[1] = UInt8(truncatingIfNeeded: value >> 16)
  bytes[2] = UInt8(truncatingIfNeeded: value >> 8)
  bytes[3] = UInt8(truncatingIfNeeded: value)
  withUnsafeBytes(of: &bytes) { state.update($0) }
}

/// HMAC-SHA-256 with the empty key. Tarwin's TPM policy sessions are
/// unsalted, unbound and used with empty object authorization values, so the
/// authorization key is exactly empty. The MAC still binds the command and
/// response to the TPM's session nonces; it is transport evidence, not key
/// custody.
private struct TpmEmptyKeyHMACSHA256 {
  private var inner = SHA256()

  init() {
    var pad = InlineArray<64, UInt8>(repeating: 0x36)
    withUnsafeBytes(of: &pad) { inner.update($0) }
  }

  mutating func update(_ bytes: UnsafeRawBufferPointer) { inner.update(bytes) }

  mutating func finalize(into output: UnsafeMutableRawBufferPointer) {
    var innerDigest = InlineArray<32, UInt8>(repeating: 0)
    withUnsafeMutableBytes(of: &innerDigest) { inner.finalize(into: $0) }
    var outer = SHA256()
    var pad = InlineArray<64, UInt8>(repeating: 0x5c)
    withUnsafeBytes(of: &pad) { outer.update($0) }
    withUnsafeBytes(of: &innerDigest) { outer.update($0) }
    outer.finalize(into: output)
  }
}

private func tpmKeyWriteCanonicalMeasurement(
  _ measurement: Measurement256, into output: UnsafeMutableRawBufferPointer, at position: Int
) {
  var offset = position
  for word in [measurement.w0, measurement.w1, measurement.w2, measurement.w3] {
    for byte in 0..<8 {
      output[offset] = UInt8(truncatingIfNeeded: word >> UInt64(byte * 8))
      offset += 1
    }
  }
}

/// Write the canonical TPML_PCR_SELECTION used for Tarwin's five measured
/// boot PCRs: one SHA-256 selection whose two bytes name PCRs 8 through 12
/// and no others. False writes nothing when the output is not exactly nine
/// bytes.
public func writeTarwinTpmCanonicalPCRSelection(
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard output.count == 9 else { return false }
  output[0] = 0
  output[1] = 0
  output[2] = 0
  output[3] = 1
  output[4] = 0
  output[5] = UInt8(truncatingIfNeeded: tpmKeyAlgSha256)
  output[6] = 2
  output[7] = 0
  output[8] = 0x1f
  return true
}

/// Write SHA-256 of the concatenated final contents of PCRs 8 through 12.
/// This is the `pcrDigest` operand of TPM2_PolicyPCR for the canonical
/// selection. False writes nothing when the output is not exactly 32 bytes.
public func writeTarwinTpmMeasuredBootPCRDigest(
  _ measurements: BootMeasurements, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard output.count == 32 else { return false }
  var concatenated = InlineArray<160, UInt8>(repeating: 0)
  withUnsafeMutableBytes(of: &concatenated) { bytes in
    var position = 0
    for measurement in [
      measurements.bootSet, measurements.bootConfiguration, measurements.earlyProcesses,
      measurements.systemSnapshot, measurements.softRebootBootSet,
    ] {
      tpmKeyWriteCanonicalMeasurement(measurement, into: bytes, at: position)
      position += 32
    }
    sha256(UnsafeRawBufferPointer(bytes), into: output)
  }
  return true
}

/// Write the SHA-256 authPolicy digest of a trial policy consisting exactly
/// of TPM2_PolicyPCR over Tarwin's canonical PCR selection and the supplied
/// measured-boot PCR contents. The calculation is the TPM's policy hash
/// transition over the zero initial digest: the big-endian command code, the
/// marshalled selection and the raw PCR digest. False writes nothing when the
/// output is not exactly 32 bytes.
public func writeTarwinTpmMeasuredBootPolicyDigest(
  _ measurements: BootMeasurements, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard output.count == 32 else { return false }
  var pcrDigest = InlineArray<32, UInt8>(repeating: 0)
  let wroteDigest = withUnsafeMutableBytes(of: &pcrDigest) { digest in
    writeTarwinTpmMeasuredBootPCRDigest(measurements, into: digest)
  }
  guard wroteDigest else { return false }
  var selection = InlineArray<9, UInt8>(repeating: 0)
  let wroteSelection = withUnsafeMutableBytes(of: &selection) { bytes in
    writeTarwinTpmCanonicalPCRSelection(into: bytes)
  }
  guard wroteSelection else { return false }

  var state = SHA256()
  var zero = InlineArray<32, UInt8>(repeating: 0)
  withUnsafeBytes(of: &zero) { state.update($0) }
  tpmKeyHashBE32(tpmKeyCcPolicyPCR, into: &state)
  withUnsafeBytes(of: &selection) { state.update($0) }
  withUnsafeBytes(of: &pcrDigest) { state.update($0) }
  state.finalize(into: output)
  return true
}

/// Whether `handle` is a policy-session handle returned by the TPM.
public func tarwinTpmPolicySessionHandleAdmitted(_ handle: UInt32) -> Bool {
  handle >> 24 == 0x03
}

/// Whether `handle` can name the parent object of TPM2_Load or TPM2_Create.
/// Persistent and transient object handles are admitted; hierarchy, NV, PCR,
/// session and permanent handles are not storage-primary objects.
public func tarwinTpmObjectHandleAdmitted(_ handle: UInt32) -> Bool {
  let space = handle >> 24
  return space == 0x80 || space == 0x81
}

/// Byte count of the canonical public blob of a Tarwin measurement-sealed
/// TPM keyed-hash object, including its outer TPM2B length prefix.
public func tarwinTpmMeasuredSealedPublicBlobByteCount() -> Int { 48 }

/// Write the canonical public blob of a measurement-sealed keyed-hash object.
///
/// The object has exactly fixedTPM and fixedParent set, userWithAuth clear so
/// an empty password cannot bypass policy, a SHA-256 name algorithm, the
/// canonical PolicyPCR authPolicy digest of `measurements`, the NULL
/// keyed-hash scheme and an empty unique field. False writes nothing when the
/// output is not exactly 48 bytes.
public func writeTarwinTpmMeasuredSealedPublicBlob(
  measurements: BootMeasurements, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard output.count == tarwinTpmMeasuredSealedPublicBlobByteCount() else { return false }
  var policy = InlineArray<32, UInt8>(repeating: 0)
  let wrotePolicy = withUnsafeMutableBytes(of: &policy) { digest in
    writeTarwinTpmMeasuredBootPolicyDigest(measurements, into: digest)
  }
  guard wrotePolicy else { return false }

  var position = 0
  tpmKeyWriteBE16(46, into: output, at: &position)
  tpmKeyWriteBE16(0x0008, into: output, at: &position)  // TPM_ALG_KEYEDHASH
  tpmKeyWriteBE16(tpmKeyAlgSha256, into: output, at: &position)
  tpmKeyWriteBE32(0x0000_0012, into: output, at: &position)  // fixedTPM | fixedParent
  tpmKeyWriteBE16(32, into: output, at: &position)
  withUnsafeBytes(of: &policy) { tpmKeyWriteBytes($0, into: output, at: &position) }
  tpmKeyWriteBE16(tpmKeyAlgNull, into: output, at: &position)
  tpmKeyWriteBE16(0, into: output, at: &position)
  return position == tarwinTpmMeasuredSealedPublicBlobByteCount()
}

/// Byte count of the canonical TPM2_Create command for a clear transfer
/// secret of `secretBytes`, or nil when the secret cannot form a bounded TPM
/// command. The keyring-class byte counts used by Tarwin are far inside this
/// transport bound; the codec is deliberately shaped by bytes rather than by
/// class so malformed inputs cannot produce a partially valid command.
public func tarwinTpmCreateCommandByteCount(secretBytes: Int) -> Int? {
  guard secretBytes > 0, secretBytes <= 4096 else { return nil }
  // Header and parent authorization (27), TPM2B_SENSITIVE_CREATE
  // (6 + secret), canonical TPM2B_PUBLIC (48), empty outsideInfo (2) and
  // empty TPML_PCR_SELECTION (4).
  return 27 + 6 + secretBytes + 48 + 2 + 4
}

/// Encode TPM2_Create for one measurement-sealed keyed-hash child object.
///
/// The command uses exactly one empty-password authorization session for
/// `parentHandle`. `secret` becomes the child object's sensitive data in the
/// command; it is clear transfer material and the caller must use pinned
/// disjoint scratch erased after the transaction. `publicBlob` is a complete
/// canonical TPM2B public blob, normally produced by
/// `writeTarwinTpmMeasuredSealedPublicBlob`. outsideInfo and creationPCR are
/// empty because the object's authPolicy, not creation-PCR inclusion in the
/// ticket, is Tarwin's measurement enforcement contract. Nil writes no byte
/// when shape, capacity, parent custody or memory isolation is invalid.
public func encodeTarwinTpmCreateCommand(
  parentHandle: UInt32,
  secret: UnsafeRawBufferPointer,
  publicBlob: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  guard tarwinTpmObjectHandleAdmitted(parentHandle),
    let commandBytes = tarwinTpmCreateCommandByteCount(secretBytes: secret.count),
    output.count >= commandBytes,
    publicBlob.count == tarwinTpmMeasuredSealedPublicBlobByteCount(),
    tpmSealedPublicBlobShapeValid(publicBlob, range: 0..<publicBlob.count),
    outputDisjoint(from: secret, into: output),
    outputDisjoint(from: publicBlob, into: output)
  else { return nil }

  var position = tpmKeyCommandHeader(
    code: tpmKeyCcCreate, commandBytes: commandBytes, into: output)
  tpmKeyWriteBE32(parentHandle, into: output, at: &position)
  tpmKeyWriteEmptyPasswordAuthorization(into: output, at: &position)

  // TPM2B_SENSITIVE_CREATE: empty userAuth followed by the sensitive data.
  tpmKeyWriteBE16(UInt16(secret.count + 4), into: output, at: &position)
  tpmKeyWriteBE16(0, into: output, at: &position)
  tpmKeyWriteBE16(UInt16(secret.count), into: output, at: &position)
  tpmKeyWriteBytes(secret, into: output, at: &position)

  tpmKeyWriteBytes(publicBlob, into: output, at: &position)
  tpmKeyWriteBE16(0, into: output, at: &position)  // outsideInfo
  tpmKeyWriteBE32(0, into: output, at: &position)  // creationPCR count
  return position == commandBytes ? position : nil
}

/// Locations of the created object blobs in a validated TPM2_Create response.
/// Both ranges include their TPM2B length prefixes and are relative to the
/// response byte string passed to the decoder.
public struct TarwinTpmCreatedObjectBlobs: Equatable, Sendable {
  public let publicBlob: Range<Int>
  public let privateBlob: Range<Int>

  public init(publicBlob: Range<Int>, privateBlob: Range<Int>) {
    self.publicBlob = publicBlob
    self.privateBlob = privateBlob
  }
}

private func tpmKeyRangeBytesEqual(
  _ bytes: UnsafeRawBufferPointer, _ range: Range<Int>,
  _ expected: UnsafeRawBufferPointer
) -> Bool {
  guard range.count == expected.count, range.lowerBound >= 0,
    range.upperBound <= bytes.count
  else { return false }
  var difference: UInt8 = 0
  for index in 0..<expected.count {
    difference |= bytes[range.lowerBound + index] ^ expected[index]
  }
  return difference == 0
}

private func tpmKeyCreationDataShapeValid(
  _ bytes: UnsafeRawBufferPointer, range: Range<Int>
) -> Bool {
  guard range.count >= 3, range.upperBound <= bytes.count,
    Int(tpmKeyBE16(bytes, at: range.lowerBound)) == range.count - 2
  else { return false }
  var position = range.lowerBound + 2
  let end = range.upperBound
  func takeBytes(_ count: Int) -> Bool {
    guard count >= 0, count <= end - position else { return false }
    position += count
    return true
  }
  func takeTPM2B(minimum: Int, maximum: Int) -> Int? {
    guard end - position >= 2 else { return nil }
    let count = Int(tpmKeyBE16(bytes, at: position))
    guard count >= minimum, count <= maximum, takeBytes(2 + count) else { return nil }
    return count
  }

  guard end - position >= 4 else { return false }
  let selections = Int(tpmKeyBE32(bytes, at: position))
  guard selections <= 16, takeBytes(4) else { return false }
  for _ in 0..<selections {
    guard end - position >= 3 else { return false }
    let selectBytes = Int(bytes[position + 2])
    guard selectBytes > 0, selectBytes <= 32, takeBytes(3 + selectBytes) else { return false }
  }
  guard takeTPM2B(minimum: 1, maximum: 64) != nil, end - position >= 2
  else { return false }
  let parentAlgorithm = tpmKeyBE16(bytes, at: position)
  let parentDigestBytes: Int
  switch parentAlgorithm {
  case 0x0004: parentDigestBytes = 20
  case tpmKeyAlgSha256: parentDigestBytes = 32
  case 0x000c: parentDigestBytes = 48
  case 0x000d: parentDigestBytes = 64
  default: return false
  }
  guard takeBytes(2) else { return false }
  guard end - position >= 2,
    Int(tpmKeyBE16(bytes, at: position)) == parentDigestBytes + 2,
    end - position >= 4,
    tpmKeyBE16(bytes, at: position + 2) == parentAlgorithm,
    takeBytes(2 + parentDigestBytes + 2),
    takeTPM2B(minimum: 0, maximum: 1024) != nil
  else { return false }
  return position == end
}

/// Decode a successful TPM2_Create response for the canonical public blob.
///
/// The response is accepted only as one complete sessions response with a
/// password-session trailer, a nonempty bounded TPM2B_PRIVATE, a TPM2B_PUBLIC
/// byte-for-byte equal to `expectedPublicBlob`, well-formed creation data,
/// a 32-byte creation hash and an exact SHA-256 creation ticket. Creation
/// data and ticket bytes are checked for shape but otherwise opaque: the
/// measurement security property is the object's authPolicy and the response
/// public blob, not a host reinterpretation of creation-time PCR state. Nil
/// means malformed, unsuccessful, trailing or substituted evidence.
public func decodeTarwinTpmCreateResponse(
  _ response: UnsafeRawBufferPointer,
  expectedPublicBlob: UnsafeRawBufferPointer
) -> TarwinTpmCreatedObjectBlobs? {
  guard tpmKeyResponseHeaderValid(response, sessions: true),
    expectedPublicBlob.count == tarwinTpmMeasuredSealedPublicBlobByteCount(),
    tpmSealedPublicBlobShapeValid(expectedPublicBlob, range: 0..<expectedPublicBlob.count),
    response.count >= 14
  else { return nil }
  let parameterBytes = Int(tpmKeyBE32(response, at: 10))
  let parameterStart = 14
  guard parameterBytes >= 0, parameterBytes <= response.count - parameterStart
  else { return nil }
  let parameterEnd = parameterStart + parameterBytes
  guard parameterEnd <= response.count,
    tpmKeyPasswordResponseTrailerValid(response, from: parameterEnd)
  else { return nil }

  var position = parameterStart
  func takeTPM2B(nonempty: Bool) -> Range<Int>? {
    guard position <= parameterEnd - 2 else { return nil }
    let inner = Int(tpmKeyBE16(response, at: position))
    guard (!nonempty || inner != 0), inner <= parameterEnd - position - 2
    else { return nil }
    let range = position..<(position + 2 + inner)
    position += 2 + inner
    return range
  }

  guard let privateBlob = takeTPM2B(nonempty: true),
    privateBlob.count <= tpmSealedRecordMaximumBlobBytes,
    let publicBlob = takeTPM2B(nonempty: true),
    tpmKeyRangeBytesEqual(response, publicBlob, expectedPublicBlob),
    let creationData = takeTPM2B(nonempty: true),
    tpmKeyCreationDataShapeValid(response, range: creationData),
    let creationHash = takeTPM2B(nonempty: true),
    creationHash.count == 34
  else { return nil }

  // TPMT_TK_CREATION is tag, hierarchy and a TPM2B digest. For this SHA-256
  // object shape the ticket is exactly forty bytes and has the creation tag.
  guard position <= parameterEnd, parameterEnd - position == 40,
    tpmKeyBE16(response, at: position) == 0x8021,
    tpmKeyBE16(response, at: position + 6) == 32,
    position == parameterEnd - 40
  else { return nil }
  return TarwinTpmCreatedObjectBlobs(publicBlob: publicBlob, privateBlob: privateBlob)
}

/// Maximum output capacity a provisioning caller must supply for one
/// canonical `TTK1` record. The actual record normally occupies a prefix much
/// smaller than this transport bound and its exact length is returned.
public func tarwinTpmSealedKeyProvisioningOutputCapacity() -> Int {
  tarwinTpmSealedKeyRecordByteCount(
    publicBlobBytes: tarwinTpmMeasuredSealedPublicBlobByteCount(),
    privateBlobBytes: tpmSealedRecordMaximumBlobBytes) ?? 0
}

/// Whether mutable provisioning staging is isolated enough for one hardware
/// transfer. The canonical public blob, clear secret scratch, command and
/// response scratch and record output must all be independent intervals:
/// command encoding reads secret and public bytes while writing command
/// bytes, response decoding reads response bytes while writing the record,
/// and the clear secret must never share storage with a response or record
/// byte string.
public func tarwinTpmKeyProvisioningStorageDisjoint(
  publicScratch: UnsafeMutableRawBufferPointer,
  secretScratch: UnsafeMutableRawBufferPointer,
  commandScratch: UnsafeMutableRawBufferPointer,
  responseScratch: UnsafeMutableRawBufferPointer,
  output: UnsafeMutableRawBufferPointer
) -> Bool {
  tpmKeyMutableDisjoint(publicScratch, secretScratch)
    && tpmKeyMutableDisjoint(publicScratch, commandScratch)
    && tpmKeyMutableDisjoint(publicScratch, responseScratch)
    && tpmKeyMutableDisjoint(publicScratch, output)
    && tpmKeyMutableDisjoint(secretScratch, commandScratch)
    && tpmKeyMutableDisjoint(secretScratch, responseScratch)
    && tpmKeyMutableDisjoint(secretScratch, output)
    && tpmKeyMutableDisjoint(commandScratch, responseScratch)
    && tpmKeyMutableDisjoint(commandScratch, output)
    && tpmKeyMutableDisjoint(responseScratch, output)
}

/// The fixed byte count of TPM2_FlushContext.
public func tarwinTpmFlushContextCommandByteCount() -> Int { 14 }

/// Locations of the two TPM object blobs inside one canonical `TTK1` record.
///
/// The public and private ranges include their own TPM2B big-endian length
/// prefixes. The private area remains opaque TPM ciphertext. The public area
/// is admitted only in Tarwin's exact measurement-policy object shape and is
/// separately compared with the caller's canonical boot measurements before
/// any transfer, while enforcement of that policy remains in the TPM.
public struct TarwinTpmSealedKeyRecord: Equatable, Sendable {
  public let keyClass: KeyringKeyClass
  public let publicBlob: Range<Int>
  public let privateBlob: Range<Int>
}

private let tpmSealedRecordHeaderBytes = 20
private let tpmSealedRecordMaximumBlobBytes = 4096

private func tpmSealedReadU32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
  UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
    | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
}

private func tpmSealedWriteU32(
  _ value: UInt32, into output: UnsafeMutableRawBufferPointer, at position: inout Int
) {
  for byte in 0..<4 {
    output[position] = UInt8(truncatingIfNeeded: value >> UInt32(byte * 8))
    position += 1
  }
}

private func tpmSealedBlobShapeValid(
  _ bytes: UnsafeRawBufferPointer, range: Range<Int>
) -> Bool {
  guard range.lowerBound >= 0, range.upperBound <= bytes.count,
    range.count >= 3, range.count <= tpmSealedRecordMaximumBlobBytes
  else { return false }
  let innerCount = Int(tpmKeyBE16(bytes, at: range.lowerBound))
  return innerCount != 0 && innerCount == range.count - 2
}

/// Whether a public blob has Tarwin's exact measurement-sealed keyed-hash
/// object shape. The authPolicy bytes themselves are checked against the
/// caller's boot measurements by `tarwinTpmPublicBlobSealedToMeasurements`.
private func tpmSealedPublicBlobShapeValid(
  _ bytes: UnsafeRawBufferPointer, range: Range<Int>
) -> Bool {
  guard tpmSealedBlobShapeValid(bytes, range: range) else { return false }
  let innerCount = Int(tpmKeyBE16(bytes, at: range.lowerBound))
  // Tarwin measured sealed objects have one exact public shape: keyed hash,
  // SHA-256 name, fixedTPM and fixedParent, userWithAuth clear (so an empty
  // password cannot bypass measurement policy), a 32-byte authPolicy, the
  // NULL keyed-hash scheme and an empty unique field. The TPM remains the
  // policy enforcement point; this shape proof is what prevents a weaker
  // password-only object from entering the canonical custody path.
  guard innerCount == 46, range.count == 48,
    tpmKeyBE16(bytes, at: range.lowerBound + 2) == 0x0008,
    tpmKeyBE16(bytes, at: range.lowerBound + 4) == tpmKeyAlgSha256,
    tpmKeyBE16(bytes, at: range.lowerBound + 10) == 32,
    tpmKeyBE16(bytes, at: range.lowerBound + 44) == tpmKeyAlgNull,
    tpmKeyBE16(bytes, at: range.lowerBound + 46) == 0
  else { return false }
  let attributes = tpmKeyBE32(bytes, at: range.lowerBound + 6)
  return attributes == 0x0000_0012  // exactly fixedTPM | fixedParent
}

/// Byte count of the canonical `TTK1` record for two complete TPM2B blobs,
/// or nil when either input cannot be a nonempty bounded TPM2B byte string.
public func tarwinTpmSealedKeyRecordByteCount(
  publicBlobBytes: Int, privateBlobBytes: Int
) -> Int? {
  guard publicBlobBytes >= 3, publicBlobBytes <= tpmSealedRecordMaximumBlobBytes,
    privateBlobBytes >= 3, privateBlobBytes <= tpmSealedRecordMaximumBlobBytes
  else { return nil }
  var count = tpmSealedRecordHeaderBytes
  guard publicBlobBytes <= Int.max - count else { return nil }
  count += publicBlobBytes
  guard privateBlobBytes <= Int.max - count else { return nil }
  count += privateBlobBytes
  return count
}

/// Write the canonical at-rest record of one TPM-sealed key.
///
/// Layout is magic `TTK1`; the keyring class byte; three zero reserved bytes;
/// little-endian u32 byte counts of the public and private TPM2B blobs; one
/// zero reserved u32; then public and private bytes in that order. Both blobs
/// include their own TPM2B length prefixes. The writer validates class,
/// blob shape, canonical keyed-hash custody attributes, exact output length
/// and input/output disjointness before the first byte. Nil writes nothing; end-to-start adjacency remains valid.
public func writeTarwinTpmSealedKeyRecord(
  keyClass: KeyringKeyClass,
  publicBlob: UnsafeRawBufferPointer,
  privateBlob: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  guard let needed = tarwinTpmSealedKeyRecordByteCount(
    publicBlobBytes: publicBlob.count, privateBlobBytes: privateBlob.count),
    output.count == needed,
    tpmSealedPublicBlobShapeValid(publicBlob, range: 0..<publicBlob.count),
    tpmSealedBlobShapeValid(privateBlob, range: 0..<privateBlob.count),
    outputDisjoint(from: publicBlob, into: output),
    outputDisjoint(from: privateBlob, into: output)
  else { return nil }

  var position = 0
  output[position] = 0x54  // T
  output[position + 1] = 0x54  // T
  output[position + 2] = 0x4b  // K
  output[position + 3] = 0x31  // 1
  position += 4
  output[position] = keyClass.rawValue
  position += 1
  output[position] = 0
  output[position + 1] = 0
  output[position + 2] = 0
  position += 3
  tpmSealedWriteU32(UInt32(publicBlob.count), into: output, at: &position)
  tpmSealedWriteU32(UInt32(privateBlob.count), into: output, at: &position)
  tpmSealedWriteU32(0, into: output, at: &position)
  tpmKeyWriteBytes(publicBlob, into: output, at: &position)
  tpmKeyWriteBytes(privateBlob, into: output, at: &position)
  return position == needed ? position : nil
}

/// Parse one complete canonical `TTK1` record. Trailing bytes, reserved bits,
/// a class outside the keyring vocabulary, noncanonical public-object custody
/// attributes, inconsistent inner TPM2B lengths or malformed counts mean no key
/// record exists at all.
public func parseTarwinTpmSealedKeyRecord(
  _ bytes: UnsafeRawBufferPointer
) -> TarwinTpmSealedKeyRecord? {
  guard bytes.count >= tpmSealedRecordHeaderBytes,
    bytes[0] == 0x54, bytes[1] == 0x54, bytes[2] == 0x4b, bytes[3] == 0x31,
    bytes[5] == 0, bytes[6] == 0, bytes[7] == 0,
    tpmSealedReadU32(bytes, at: 16) == 0,
    let keyClass = KeyringKeyClass(rawValue: bytes[4])
  else { return nil }
  let publicCount = Int(tpmSealedReadU32(bytes, at: 8))
  let privateCount = Int(tpmSealedReadU32(bytes, at: 12))
  guard let needed = tarwinTpmSealedKeyRecordByteCount(
    publicBlobBytes: publicCount, privateBlobBytes: privateCount),
    needed == bytes.count
  else { return nil }
  let publicRange = tpmSealedRecordHeaderBytes..<(tpmSealedRecordHeaderBytes + publicCount)
  let privateRange = publicRange.upperBound..<bytes.count
  guard tpmSealedPublicBlobShapeValid(bytes, range: publicRange),
    tpmSealedBlobShapeValid(bytes, range: privateRange)
  else { return nil }
  return TarwinTpmSealedKeyRecord(
    keyClass: keyClass, publicBlob: publicRange, privateBlob: privateRange)
}

/// Write the object name of the canonical public blob: the SHA-256 algorithm
/// selector followed by SHA-256 of the TPMT_PUBLIC area. The name is the
/// 34-byte value TPM authorization hashes use; it does not include a TPM2B
/// length prefix. False writes nothing.
public func writeTarwinTpmObjectName(
  publicBlob: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard output.count == 34,
    tpmSealedPublicBlobShapeValid(publicBlob, range: 0..<publicBlob.count),
    outputDisjoint(from: publicBlob, into: output)
  else { return false }
  output[0] = UInt8(truncatingIfNeeded: tpmKeyAlgSha256 >> 8)
  output[1] = UInt8(truncatingIfNeeded: tpmKeyAlgSha256)
  let innerCount = Int(tpmKeyBE16(publicBlob, at: 0))
  let publicArea = UnsafeRawBufferPointer(
    start: publicBlob.baseAddress.map { $0 + 2 }, count: innerCount)
  sha256(publicArea, into: UnsafeMutableRawBufferPointer(rebasing: output[2..<34]))
  return true
}

/// Whether the public blob's authPolicy is exactly the canonical PolicyPCR
/// digest for `measurements`. This check is made before any TPM byte so a
/// record sealed to another boot state, or to no state at all, cannot spend a
/// transaction or reveal whether the TPM would accept it.
public func tarwinTpmPublicBlobSealedToMeasurements(
  _ publicBlob: UnsafeRawBufferPointer, measurements: BootMeasurements
) -> Bool {
  guard tpmSealedPublicBlobShapeValid(publicBlob, range: 0..<publicBlob.count)
  else { return false }
  var expected = InlineArray<32, UInt8>(repeating: 0)
  let wrote = withUnsafeMutableBytes(of: &expected) { digest in
    writeTarwinTpmMeasuredBootPolicyDigest(measurements, into: digest)
  }
  guard wrote else { return false }
  var difference: UInt8 = 0
  for index in 0..<32 { difference |= publicBlob[12 + index] ^ expected[index] }
  return difference == 0
}

/// The fixed byte count of the canonical TPM2_StartAuthSession command for a
/// 32-byte caller nonce.
public func tarwinTpmPolicySessionStartCommandByteCount() -> Int { 59 }

/// Encode TPM2_StartAuthSession for one unsalted, unbound SHA-256 policy
/// session with parameter encryption off. The caller nonce is public session
/// transcript evidence rather than key material; the TPM supplies its own
/// nonce in the response. Nil writes no byte.
public func encodeTarwinTpmPolicySessionStartCommand(
  nonceCaller: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  guard nonceCaller.count == 32,
    output.count >= tarwinTpmPolicySessionStartCommandByteCount(),
    outputDisjoint(from: nonceCaller, into: output)
  else { return nil }
  var position = tpmKeyNoSessionCommandHeader(
    code: tpmKeyCcStartAuthSession,
    commandBytes: tarwinTpmPolicySessionStartCommandByteCount(), into: output)
  tpmKeyWriteBE32(tpmKeyRhNull, into: output, at: &position)  // tpmKey
  tpmKeyWriteBE32(tpmKeyRhNull, into: output, at: &position)  // bind
  tpmKeyWriteBE16(32, into: output, at: &position)
  tpmKeyWriteBytes(nonceCaller, into: output, at: &position)
  tpmKeyWriteBE16(0, into: output, at: &position)  // encryptedSalt
  output[position] = tpmKeyPolicySessionType
  position += 1
  tpmKeyWriteBE16(tpmKeyAlgNull, into: output, at: &position)  // symmetric
  tpmKeyWriteBE16(tpmKeyAlgSha256, into: output, at: &position)  // authHash
  return position == tarwinTpmPolicySessionStartCommandByteCount() ? position : nil
}

/// The validated result of starting one policy session.
public struct TarwinTpmPolicySession: Equatable, Sendable {
  public let handle: UInt32
  public let nonceTPM: InlineArray<32, UInt8>

  public init(handle: UInt32, nonceTPM: InlineArray<32, UInt8>) {
    self.handle = handle
    self.nonceTPM = nonceTPM
  }

  public static func == (left: TarwinTpmPolicySession, right: TarwinTpmPolicySession) -> Bool {
    guard left.handle == right.handle else { return false }
    for index in 0..<32 where left.nonceTPM[index] != right.nonceTPM[index] { return false }
    return true
  }
}

/// Decode exactly a successful TPM2_StartAuthSession response for a SHA-256
/// policy session whose caller nonce was 32 bytes. Nil means malformed,
/// failed, trailing or wrong-kind evidence.
public func decodeTarwinTpmPolicySessionStartResponse(
  _ response: UnsafeRawBufferPointer
) -> TarwinTpmPolicySession? {
  guard response.count == 48, tpmKeyResponseHeaderValid(response, sessions: false)
  else { return nil }
  let handle = tpmKeyBE32(response, at: 10)
  guard tarwinTpmPolicySessionHandleAdmitted(handle),
    tpmKeyBE16(response, at: 14) == 32
  else { return nil }
  var nonce = InlineArray<32, UInt8>(repeating: 0)
  for index in 0..<32 { nonce[index] = response[16 + index] }
  return TarwinTpmPolicySession(handle: handle, nonceTPM: nonce)
}

/// The fixed byte count of canonical TPM2_PolicyPCR over the measured-boot
/// selection.
public func tarwinTpmPolicyPCRCommandByteCount() -> Int { 57 }

/// Encode TPM2_PolicyPCR for `sessionHandle` against the final PCR contents
/// represented by `measurements`. This command itself needs no authorization
/// area because it mutates only the policy session named by its handle. Nil
/// writes no byte.
public func encodeTarwinTpmPolicyPCRCommand(
  sessionHandle: UInt32, measurements: BootMeasurements,
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  guard tarwinTpmPolicySessionHandleAdmitted(sessionHandle),
    output.count >= tarwinTpmPolicyPCRCommandByteCount()
  else { return nil }
  var pcrDigest = InlineArray<32, UInt8>(repeating: 0)
  let wroteDigest = withUnsafeMutableBytes(of: &pcrDigest) { digest in
    writeTarwinTpmMeasuredBootPCRDigest(measurements, into: digest)
  }
  guard wroteDigest else { return nil }
  var position = tpmKeyNoSessionCommandHeader(
    code: tpmKeyCcPolicyPCR, commandBytes: tarwinTpmPolicyPCRCommandByteCount(), into: output)
  tpmKeyWriteBE32(sessionHandle, into: output, at: &position)
  tpmKeyWriteBE16(32, into: output, at: &position)
  withUnsafeBytes(of: &pcrDigest) { tpmKeyWriteBytes($0, into: output, at: &position) }
  tpmKeyWriteBE32(1, into: output, at: &position)
  tpmKeyWriteBE16(tpmKeyAlgSha256, into: output, at: &position)
  output[position] = 2
  output[position + 1] = 0
  output[position + 2] = 0x1f
  position += 3
  return position == tarwinTpmPolicyPCRCommandByteCount() ? position : nil
}

/// Whether `response` is exactly the successful empty response to canonical
/// TPM2_PolicyPCR.
public func tarwinTpmPolicyPCRResponseValid(_ response: UnsafeRawBufferPointer) -> Bool {
  response.count == 10 && tpmKeyResponseHeaderValid(response, sessions: false)
}

/// Byte count of the canonical TPM2_Load command for these complete TPM2B
/// blobs, or nil when the command would exceed the fixed TPM transport bound.
public func tarwinTpmLoadCommandByteCount(
  publicBlobBytes: Int, privateBlobBytes: Int
) -> Int? {
  guard publicBlobBytes >= 3, privateBlobBytes >= 3,
    publicBlobBytes <= tpmSealedRecordMaximumBlobBytes,
    privateBlobBytes <= tpmSealedRecordMaximumBlobBytes
  else { return nil }
  let total = 27 + publicBlobBytes + privateBlobBytes
  return total <= 4096 ? total : nil
}

/// Encode TPM2_Load for one child object under `parentHandle`.
///
/// The command uses exactly one empty-password authorization session for the
/// parent. `publicBlob` and `privateBlob` are complete TPM2B byte strings and
/// are copied without changing them. The public blob is admitted only in the
/// exact measurement-sealed keyed-hash shape whose authPolicy is checked by
/// the higher transfer composition before the command is encoded. Nil writes
/// no byte when the parent is not an
/// object handle, output capacity is insufficient or an input overlaps the
/// command output.
public func encodeTarwinTpmLoadCommand(
  parentHandle: UInt32,
  publicBlob: UnsafeRawBufferPointer,
  privateBlob: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  guard tarwinTpmObjectHandleAdmitted(parentHandle),
    let commandBytes = tarwinTpmLoadCommandByteCount(
      publicBlobBytes: publicBlob.count, privateBlobBytes: privateBlob.count),
    output.count >= commandBytes,
    outputDisjoint(from: publicBlob, into: output),
    outputDisjoint(from: privateBlob, into: output),
    tpmSealedPublicBlobShapeValid(publicBlob, range: 0..<publicBlob.count),
    tpmSealedBlobShapeValid(privateBlob, range: 0..<privateBlob.count)
  else { return nil }

  var position = tpmKeyCommandHeader(
    code: tpmKeyCcLoad, commandBytes: commandBytes, into: output)
  tpmKeyWriteBE32(parentHandle, into: output, at: &position)
  tpmKeyWriteEmptyPasswordAuthorization(into: output, at: &position)
  tpmKeyWriteBytes(privateBlob, into: output, at: &position)
  tpmKeyWriteBytes(publicBlob, into: output, at: &position)
  return position == commandBytes ? position : nil
}

/// Decode the successful response to the canonical TPM2_Load command and
/// prove that the returned object name is the SHA-256 name of the public
/// blob being loaded. Nil means transport, TPM failure, malformed evidence,
/// a response handle outside the transient-object range or a different
/// object than the record's public blob. The returned handle is transient.
public func decodeTarwinTpmLoadResponse(
  _ response: UnsafeRawBufferPointer,
  expectedPublicBlob: UnsafeRawBufferPointer
) -> UInt32? {
  guard response.count >= 25, tpmKeyResponseHeaderValid(response, sessions: true),
    tpmSealedPublicBlobShapeValid(expectedPublicBlob, range: 0..<expectedPublicBlob.count)
  else { return nil }
  let handle = tpmKeyBE32(response, at: 10)
  guard handle >> 24 == 0x80 else { return nil }
  let parameterBytes = Int(tpmKeyBE32(response, at: 14))
  let parameterStart = 18
  guard parameterBytes >= 0, parameterBytes <= response.count - parameterStart
  else { return nil }
  let parameterEnd = parameterStart + parameterBytes
  guard tpmKeyPasswordResponseTrailerValid(response, from: parameterEnd),
    parameterBytes >= 3,
    parameterEnd <= response.count
  else { return nil }
  let nameCount = Int(tpmKeyBE16(response, at: parameterStart))
  guard nameCount == parameterBytes - 2, nameCount == 34 else { return nil }

  let publicInnerCount = Int(tpmKeyBE16(expectedPublicBlob, at: 0))
  guard publicInnerCount == expectedPublicBlob.count - 2,
    expectedPublicBlob.count >= 6,
    tpmKeyBE16(expectedPublicBlob, at: 4) == tpmKeyAlgSha256
  else { return nil }

  var digest = InlineArray<32, UInt8>(repeating: 0)
  return withUnsafeMutableBytes(of: &digest) { digestBytes in
    let publicArea = UnsafeRawBufferPointer(
      start: expectedPublicBlob.baseAddress.map { $0 + 2 }, count: publicInnerCount)
    sha256(publicArea, into: digestBytes)
    guard response[parameterStart + 2] == UInt8(truncatingIfNeeded: tpmKeyAlgSha256 >> 8),
      response[parameterStart + 3] == UInt8(truncatingIfNeeded: tpmKeyAlgSha256)
    else { return nil }
    for index in 0..<32 {
      guard response[parameterStart + 4 + index] == digestBytes[index] else { return nil }
    }
    return handle
  }
}

/// The fixed byte count of the canonical TPM2_Unseal command using one
/// SHA-256 policy-session authorization with a 32-byte caller nonce.
public func tarwinTpmPolicyUnsealCommandByteCount() -> Int { 91 }

private func tpmKeyWriteUnsealCpHash(
  objectName: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard objectName.count == 34, output.count == 32 else { return false }
  var state = SHA256()
  tpmKeyHashBE32(tpmKeyCcUnseal, into: &state)
  state.update(objectName)
  // TPM2_Unseal has no parameters beyond its object handle, whose name is
  // already part of the cpHash.
  state.finalize(into: output)
  return true
}

private func tpmKeyWriteUnsealAuthorizationHMAC(
  objectName: UnsafeRawBufferPointer,
  nonceCaller: UnsafeRawBufferPointer,
  nonceTPM: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard nonceCaller.count == 32, nonceTPM.count == 32, output.count == 32
  else { return false }
  var cpHash = InlineArray<32, UInt8>(repeating: 0)
  let wroteCpHash = withUnsafeMutableBytes(of: &cpHash) { digest in
    tpmKeyWriteUnsealCpHash(objectName: objectName, into: digest)
  }
  guard wroteCpHash else { return false }
  var mac = TpmEmptyKeyHMACSHA256()
  withUnsafeBytes(of: &cpHash) { mac.update($0) }
  mac.update(nonceCaller)
  mac.update(nonceTPM)
  var attributes = InlineArray<1, UInt8>(repeating: 0)
  withUnsafeBytes(of: &attributes) { mac.update($0) }
  mac.finalize(into: output)
  return true
}

/// Encode canonical TPM2_Unseal for a policy-measured sealed object.
///
/// The one session is the policy session whose PolicyPCR command has already
/// matched the canonical PCR selection. Session attributes are zero, so the
/// TPM flushes that session when it consumes this authorization. The HMAC is
/// the standard session proof for an unsalted, unbound session and an empty
/// object auth value; it is computed over the command code, the object name,
/// both nonces and the zero attribute byte. Nil writes no byte.
public func encodeTarwinTpmPolicyUnsealCommand(
  objectHandle: UInt32,
  objectName: UnsafeRawBufferPointer,
  sessionHandle: UInt32,
  nonceCaller: UnsafeRawBufferPointer,
  nonceTPM: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  guard objectHandle >> 24 == 0x80,
    tarwinTpmPolicySessionHandleAdmitted(sessionHandle),
    objectName.count == 34,
    nonceCaller.count == 32,
    nonceTPM.count == 32,
    output.count >= tarwinTpmPolicyUnsealCommandByteCount(),
    outputDisjoint(from: objectName, into: output),
    outputDisjoint(from: nonceCaller, into: output),
    outputDisjoint(from: nonceTPM, into: output)
  else { return nil }

  var hmac = InlineArray<32, UInt8>(repeating: 0)
  let wroteHmac = withUnsafeMutableBytes(of: &hmac) { digest in
    tpmKeyWriteUnsealAuthorizationHMAC(
      objectName: objectName, nonceCaller: nonceCaller, nonceTPM: nonceTPM,
      into: digest)
  }
  guard wroteHmac else { return nil }

  var position = tpmKeyCommandHeader(
    code: tpmKeyCcUnseal, commandBytes: tarwinTpmPolicyUnsealCommandByteCount(), into: output)
  tpmKeyWriteBE32(objectHandle, into: output, at: &position)
  // authorizationAreaSize: handle (4), TPM2B caller nonce (34), attributes
  // (1) and TPM2B HMAC (34).
  tpmKeyWriteBE32(73, into: output, at: &position)
  tpmKeyWriteBE32(sessionHandle, into: output, at: &position)
  tpmKeyWriteBE16(32, into: output, at: &position)
  tpmKeyWriteBytes(nonceCaller, into: output, at: &position)
  output[position] = 0
  position += 1
  tpmKeyWriteBE16(32, into: output, at: &position)
  withUnsafeBytes(of: &hmac) { tpmKeyWriteBytes($0, into: output, at: &position) }
  return position == tarwinTpmPolicyUnsealCommandByteCount() ? position : nil
}

private func tpmKeyWriteUnsealResponseHMAC(
  responseCode: UInt32,
  parameters: UnsafeRawBufferPointer,
  newNonceTPM: UnsafeRawBufferPointer,
  nonceCaller: UnsafeRawBufferPointer,
  attributes: UInt8,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard newNonceTPM.count == 32, nonceCaller.count == 32, output.count == 32
  else { return false }
  var rpDigestState = SHA256()
  tpmKeyHashBE32(responseCode, into: &rpDigestState)
  tpmKeyHashBE32(tpmKeyCcUnseal, into: &rpDigestState)
  rpDigestState.update(parameters)
  var rpHash = InlineArray<32, UInt8>(repeating: 0)
  withUnsafeMutableBytes(of: &rpHash) { rpDigestState.finalize(into: $0) }

  var mac = TpmEmptyKeyHMACSHA256()
  withUnsafeBytes(of: &rpHash) { mac.update($0) }
  mac.update(newNonceTPM)
  mac.update(nonceCaller)
  var attributeByte = InlineArray<1, UInt8>(repeating: attributes)
  withUnsafeBytes(of: &attributeByte) { mac.update($0) }
  mac.finalize(into: output)
  return true
}

/// Decode a successful policy-session TPM2_Unseal response and copy exactly
/// its TPM2B_SENSITIVE_DATA payload. The complete response must have the
/// canonical one-session shape: exact parameter area, a 32-byte replacement
/// TPM nonce, zero attributes because the session was consumed, and a valid
/// response HMAC. Nil means malformed, unsuccessful or unauthenticated
/// evidence, insufficient output or overlapping storage; it writes no output
/// byte.
public func decodeTarwinTpmPolicyUnsealResponse(
  _ response: UnsafeRawBufferPointer,
  nonceCaller: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  guard response.count >= 86, tpmKeyResponseHeaderValid(response, sessions: true),
    nonceCaller.count == 32,
    outputDisjoint(from: response, into: output),
    outputDisjoint(from: nonceCaller, into: output)
  else { return nil }
  let parameterBytes = Int(tpmKeyBE32(response, at: 10))
  let parameterStart = 14
  guard parameterBytes >= 3, parameterBytes <= response.count - parameterStart
  else { return nil }
  let parameterEnd = parameterStart + parameterBytes
  let authStart = parameterEnd
  guard authStart <= response.count - 69,
    authStart + 69 == response.count,
    tpmKeyBE16(response, at: authStart) == 32
  else { return nil }
  let attributes = response[authStart + 34]
  guard attributes == 0,
    tpmKeyBE16(response, at: authStart + 35) == 32
  else { return nil }

  let parameters = UnsafeRawBufferPointer(
    start: response.baseAddress.map { $0 + parameterStart }, count: parameterBytes)
  let newNonce = UnsafeRawBufferPointer(
    start: response.baseAddress.map { $0 + authStart + 2 }, count: 32)
  var expectedHmac = InlineArray<32, UInt8>(repeating: 0)
  let wroteHmac = withUnsafeMutableBytes(of: &expectedHmac) { digest in
    tpmKeyWriteUnsealResponseHMAC(
      responseCode: tpmKeyRcSuccess, parameters: parameters,
      newNonceTPM: newNonce, nonceCaller: nonceCaller,
      attributes: attributes, into: digest)
  }
  guard wroteHmac else { return nil }
  var difference: UInt8 = 0
  for index in 0..<32 {
    difference |= response[authStart + 37 + index] ^ expectedHmac[index]
  }
  guard difference == 0 else { return nil }

  let payloadCount = Int(tpmKeyBE16(response, at: parameterStart))
  guard payloadCount != 0, payloadCount == parameterBytes - 2,
    output.count >= payloadCount
  else { return nil }
  for index in 0..<payloadCount {
    output[index] = response[parameterStart + 2 + index]
  }
  return payloadCount
}

/// Encode TPM2_FlushContext for a transient object handle. This command has
/// no authorization area and uses TPM_ST_NO_SESSIONS.
public func encodeTarwinTpmFlushContextCommand(
  objectHandle: UInt32,
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  guard objectHandle >> 24 == 0x80,
    output.count >= tarwinTpmFlushContextCommandByteCount()
  else { return nil }
  var position = 0
  tpmKeyWriteBE16(tpmKeyStNoSessions, into: output, at: &position)
  tpmKeyWriteBE32(UInt32(tarwinTpmFlushContextCommandByteCount()), into: output, at: &position)
  tpmKeyWriteBE32(tpmKeyCcFlushContext, into: output, at: &position)
  tpmKeyWriteBE32(objectHandle, into: output, at: &position)
  return position == tarwinTpmFlushContextCommandByteCount() ? position : nil
}

/// Encode TPM2_FlushContext for a policy-session handle. Sessions accept the
/// same command and wire shape as transient objects, but the handle-space
/// proof is deliberately separate so an object flusher cannot accidentally be
/// pointed at session state.
public func encodeTarwinTpmFlushPolicySessionCommand(
  sessionHandle: UInt32,
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  guard tarwinTpmPolicySessionHandleAdmitted(sessionHandle),
    output.count >= tarwinTpmFlushContextCommandByteCount()
  else { return nil }
  var position = 0
  tpmKeyWriteBE16(tpmKeyStNoSessions, into: output, at: &position)
  tpmKeyWriteBE32(UInt32(tarwinTpmFlushContextCommandByteCount()), into: output, at: &position)
  tpmKeyWriteBE32(tpmKeyCcFlushContext, into: output, at: &position)
  tpmKeyWriteBE32(sessionHandle, into: output, at: &position)
  return position == tarwinTpmFlushContextCommandByteCount() ? position : nil
}

/// Whether `response` is exactly the successful empty response to
/// TPM2_FlushContext. Error responses and trailing bytes are not evidence
/// that the transient object left the TPM.
public func tarwinTpmFlushContextResponseValid(
  _ response: UnsafeRawBufferPointer
) -> Bool {
  response.count == 10 && tpmKeyResponseHeaderValid(response, sessions: false)
}

/// Whether mutable command and response staging areas, sealed input bytes
/// and secret output staging are isolated enough for the one hardware
/// transfer. Keyring backing isolation is proved separately by the caller.
public func tarwinTpmKeyTransferStorageDisjoint(
  record: UnsafeRawBufferPointer,
  commandScratch: UnsafeMutableRawBufferPointer,
  responseScratch: UnsafeMutableRawBufferPointer,
  secretScratch: UnsafeMutableRawBufferPointer
) -> Bool {
  outputDisjoint(from: record, into: commandScratch)
    && outputDisjoint(from: record, into: responseScratch)
    && outputDisjoint(from: record, into: secretScratch)
    && tpmKeyMutableDisjoint(commandScratch, responseScratch)
    && tpmKeyMutableDisjoint(commandScratch, secretScratch)
    && tpmKeyMutableDisjoint(responseScratch, secretScratch)
}
