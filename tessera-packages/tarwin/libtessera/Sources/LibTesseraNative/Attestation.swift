// Canonical attestation-statement evidence (Tarwin.md section 25.6). The
// security service produces the bytes; LibTessera's part is the strict,
// allocation-free reading and transcript reconstruction a client or verifier
// performs before any cryptographic quote check.

/// One 256-bit boot-chain measurement, stored as the canonical envelope
/// stores it: four little-endian 64-bit words.
public struct AttestationMeasurement: Equatable, Comparable, Sendable {
  public var w0: UInt64
  public var w1: UInt64
  public var w2: UInt64
  public var w3: UInt64

  public init(w0: UInt64, w1: UInt64, w2: UInt64, w3: UInt64) {
    self.w0 = w0
    self.w1 = w1
    self.w2 = w2
    self.w3 = w3
  }

  public init(wire bytes: UnsafeRawBufferPointer, at offset: Int) {
    w0 = Wire.u64(bytes, offset)
    w1 = Wire.u64(bytes, offset + 8)
    w2 = Wire.u64(bytes, offset + 16)
    w3 = Wire.u64(bytes, offset + 24)
  }

  /// Canonical lexicographic index order. The order has no semantic meaning
  /// for a hash; it exists so a verifier can binary-search a train's known
  /// measurements instead of scanning its whole history.
  public static func < (left: Self, right: Self) -> Bool {
    if left.w0 != right.w0 { return left.w0 < right.w0 }
    if left.w1 != right.w1 { return left.w1 < right.w1 }
    if left.w2 != right.w2 { return left.w2 < right.w2 }
    return left.w3 < right.w3
  }

  func encode(into output: UnsafeMutableRawBufferPointer, at offset: Int) {
    Wire.put(w0, output, offset)
    Wire.put(w1, output, offset + 8)
    Wire.put(w2, output, offset + 16)
    Wire.put(w3, output, offset + 24)
  }
}

/// The five independent measurements section 6.4 attests, in semantic order.
/// They are not a hash of one another: replacing one measurement changes
/// exactly the boot-chain part it names.
public struct AttestationMeasurements: Equatable, Comparable, Sendable {
  public var bootSet: AttestationMeasurement
  public var bootConfiguration: AttestationMeasurement
  public var earlyProcesses: AttestationMeasurement
  public var systemSnapshot: AttestationMeasurement
  public var softRebootBootSet: AttestationMeasurement

  public init(
    bootSet: AttestationMeasurement,
    bootConfiguration: AttestationMeasurement,
    earlyProcesses: AttestationMeasurement,
    systemSnapshot: AttestationMeasurement,
    softRebootBootSet: AttestationMeasurement
  ) {
    self.bootSet = bootSet
    self.bootConfiguration = bootConfiguration
    self.earlyProcesses = earlyProcesses
    self.systemSnapshot = systemSnapshot
    self.softRebootBootSet = softRebootBootSet
  }

  /// Canonical catalog order: boot set, boot configuration, early processes,
  /// system snapshot, then soft-reboot boot set. As with the individual
  /// measurements this order is an index order, not a security ordering.
  public static func < (left: Self, right: Self) -> Bool {
    if left.bootSet != right.bootSet { return left.bootSet < right.bootSet }
    if left.bootConfiguration != right.bootConfiguration {
      return left.bootConfiguration < right.bootConfiguration
    }
    if left.earlyProcesses != right.earlyProcesses {
      return left.earlyProcesses < right.earlyProcesses
    }
    if left.systemSnapshot != right.systemSnapshot {
      return left.systemSnapshot < right.systemSnapshot
    }
    return left.softRebootBootSet < right.softRebootBootSet
  }
}

/// A borrowing binary-search catalog of known-good measurement sets.
///
/// The security service's verifier uses the same canonical ordering, but its
/// catalog owns and sorts Swift arrays. That representation is unavailable to
/// LibTessera's allocation-free Embedded Swift surface. This catalog instead
/// borrows a caller-owned table that is already sorted in canonical order;
/// initialization proves strict ordering and uniqueness in one pass, and every
/// lookup is binary search. The table must outlive the catalog and must not be
/// mutated while the catalog is in use. An empty table is a valid catalog that
/// trusts no measurement.
public struct AttestationMeasurementCatalog {
  private let sortedMeasurements: UnsafeBufferPointer<AttestationMeasurements>

  /// The number of measurement sets in the borrowed table.
  public var count: Int { sortedMeasurements.count }

  /// Validates and borrows one strictly increasing duplicate-free table.
  public init?(sortedUnique measurements: UnsafeBufferPointer<AttestationMeasurements>) {
    if measurements.count > 1 {
      for index in 1..<measurements.count {
        guard measurements[index - 1] < measurements[index] else { return nil }
      }
    }
    sortedMeasurements = measurements
  }

  /// Whether exactly this five-measurement set is trusted by the catalog.
  /// Lookup cost grows logarithmically in train history, never linearly.
  public func contains(_ measurement: AttestationMeasurements) -> Bool {
    var low = 0
    var high = sortedMeasurements.count
    while low < high {
      let middle = low + (high - low) / 2
      let candidate = sortedMeasurements[middle]
      if candidate == measurement { return true }
      if candidate < measurement {
        low = middle + 1
      } else {
        high = middle
      }
    }
    return false
  }
}

/// Whether the installation is Tessera's certified one or a standard one
/// whose owner enrolled a platform key (Tarwin.md section 25.5).
public enum AttestationInstallationKind: UInt8, Sendable {
  case certified = 0
  case standard = 1
}

/// The installation facts an attestation statement reports. The boot chain
/// must have measured every bit; LibTessera treats the wire form as evidence
/// and rejects reserved bits rather than guessing at a newer mode.
public struct AttestationInstallationMode: Equatable, Sendable {
  public var kind: AttestationInstallationKind
  public var developerMode: Bool
  public var debugImage: Bool

  public init(
    kind: AttestationInstallationKind, developerMode: Bool = false,
    debugImage: Bool = false
  ) {
    self.kind = kind
    self.developerMode = developerMode
    self.debugImage = debugImage
  }

  var flags: UInt8 {
    (developerMode ? 1 : 0) | (debugImage ? 2 : 0)
  }
}

@inline(__always)
private func attestationRange(
  _ base: UnsafeRawPointer?, _ count: Int
) -> Range<UInt64>? {
  guard count >= 0, let base else { return count == 0 ? 0..<0 : nil }
  let start = UInt64(UInt(bitPattern: base))
  guard start <= UInt64.max - UInt64(count) else { return nil }
  return start..<(start + UInt64(count))
}

@inline(__always)
private func attestationDisjoint(_ left: Range<UInt64>, _ right: Range<UInt64>) -> Bool {
  left.isEmpty || right.isEmpty || left.upperBound <= right.lowerBound
    || right.upperBound <= left.lowerBound
}

/// A strict borrowing view of one canonical `TAS1` attestation-statement
/// envelope.
///
/// The envelope layout is little-endian throughout: magic `TAS1`; one
/// installation-kind byte (0 certified, 1 standard); mode flags (bit 0
/// developer mode, bit 1 debug image); two zero reserved bytes; u32 byte
/// counts of nonce, identity certificate and quote; one zero reserved u32;
/// the five measurements in semantic order, each as four little-endian u64
/// words; then nonce, identity certificate and quote bytes in that order.
///
/// Initialization proves that the input is exactly one envelope. There is no
/// partial parse: a short header, trailing bytes, nonzero reserved bytes or
/// bits, an unknown installation kind, a nonce outside the security service's
/// 16-through-64-byte challenge rule, an empty identity certificate or quote,
/// or lengths that do not add exactly to the input all produce nil. The
/// variable-length fields borrow the input, so the input must outlive the
/// view and must not be mutated while the view is in use.
public struct AttestationStatement {
  public static let fixedByteCount = 24 + 5 * 32
  public static let nonceMinimumByteCount = 16
  public static let nonceMaximumByteCount = 64

  public var measurements: AttestationMeasurements
  public var nonce: UnsafeRawBufferPointer
  public var identityCertificate: UnsafeRawBufferPointer
  public var quote: UnsafeRawBufferPointer
  public var mode: AttestationInstallationMode

  /// The exact byte count of an envelope with these field lengths, or nil
  /// when one length cannot be canonical evidence. The bounds are part of the
  /// contract: the nonce rule bounds challenger-controlled transcript work,
  /// and identity and quote are never empty evidence.
  public static func byteCount(
    nonceBytes: Int, identityCertificateBytes: Int, quoteBytes: Int
  ) -> Int? {
    guard nonceBytes >= nonceMinimumByteCount, nonceBytes <= nonceMaximumByteCount,
      identityCertificateBytes > 0, quoteBytes > 0,
      nonceBytes <= Int(UInt32.max), identityCertificateBytes <= Int(UInt32.max),
      quoteBytes <= Int(UInt32.max)
    else { return nil }
    var count = fixedByteCount
    guard nonceBytes <= Int.max - count else { return nil }
    count += nonceBytes
    guard identityCertificateBytes <= Int.max - count else { return nil }
    count += identityCertificateBytes
    guard quoteBytes <= Int.max - count else { return nil }
    count += quoteBytes
    return count
  }

  /// Parses exactly one canonical envelope. The returned view borrows
  /// `bytes`; malformed input has no partial or corrected form.
  public init?(wire bytes: UnsafeRawBufferPointer) {
    guard bytes.count >= Self.fixedByteCount,
      bytes[0] == 0x54, bytes[1] == 0x41, bytes[2] == 0x53, bytes[3] == 0x31,
      bytes[4] <= 1, bytes[5] & ~UInt8(3) == 0,
      bytes[6] == 0, bytes[7] == 0, Wire.u32(bytes, 20) == 0,
      let kind = AttestationInstallationKind(rawValue: bytes[4])
    else { return nil }

    let nonceBytes = Int(Wire.u32(bytes, 8))
    let certificateBytes = Int(Wire.u32(bytes, 12))
    let quoteBytes = Int(Wire.u32(bytes, 16))
    guard
      let needed = Self.byteCount(
        nonceBytes: nonceBytes, identityCertificateBytes: certificateBytes,
        quoteBytes: quoteBytes),
      needed == bytes.count
    else { return nil }

    var position = Self.fixedByteCount
    nonce = UnsafeRawBufferPointer(rebasing: bytes[position..<(position + nonceBytes)])
    position += nonceBytes
    identityCertificate = UnsafeRawBufferPointer(
      rebasing: bytes[position..<(position + certificateBytes)])
    position += certificateBytes
    quote = UnsafeRawBufferPointer(rebasing: bytes[position..<(position + quoteBytes)])

    measurements = AttestationMeasurements(
      bootSet: AttestationMeasurement(wire: bytes, at: 24),
      bootConfiguration: AttestationMeasurement(wire: bytes, at: 56),
      earlyProcesses: AttestationMeasurement(wire: bytes, at: 88),
      systemSnapshot: AttestationMeasurement(wire: bytes, at: 120),
      softRebootBootSet: AttestationMeasurement(wire: bytes, at: 152))
    mode = AttestationInstallationMode(
      kind: kind,
      developerMode: bytes[5] & 1 != 0,
      debugImage: bytes[5] & 2 != 0)
  }

  /// Byte count of the canonical attestation transcript this statement
  /// reconstructs, or nil when the lengths cannot be represented. A statement
  /// produced by the strict envelope parser never reaches nil here.
  public var transcriptByteCount: Int? {
    Self.transcriptByteCount(
      nonceBytes: nonce.count, identityCertificateBytes: identityCertificate.count)
  }

  /// Byte count of a canonical transcript with these field lengths.
  public static func transcriptByteCount(nonceBytes: Int, identityCertificateBytes: Int) -> Int? {
    guard nonceBytes >= nonceMinimumByteCount, nonceBytes <= nonceMaximumByteCount,
      identityCertificateBytes >= 0, identityCertificateBytes <= Int(UInt32.max)
    else { return nil }
    // Domain plus NUL, five 32-byte measurements, kind and mode bytes, and
    // two little-endian u32 lengths.
    var count = 21 + 1 + 5 * 32 + 2 + 8
    guard nonceBytes <= Int.max - count else { return nil }
    count += nonceBytes
    guard identityCertificateBytes <= Int.max - count else { return nil }
    count += identityCertificateBytes
    return count
  }

  /// Whether the noncryptographic attestation policy facts hold. The nonce
  /// must be exactly the verifier's challenge, the whole measurement set must
  /// be in `trustedMeasurements`, the measured mode bits must be the bits the
  /// verifier expects of this device, and a certified or standard installation
  /// must chain to respectively the certified release root or the enrolled
  /// user root. Certificate-chain and quote validity are cryptographic facts
  /// outside this predicate.
  public func policyHolds(
    expectedNonce: UnsafeRawBufferPointer,
    trustedMeasurements: AttestationMeasurementCatalog,
    certifiedReleaseRoot: Bool,
    enrolledUserRoot: Bool,
    measuredDeveloperMode: Bool,
    measuredDebugImage: Bool
  ) -> Bool {
    guard nonce.count >= Self.nonceMinimumByteCount,
      nonce.count <= Self.nonceMaximumByteCount,
      !identityCertificate.isEmpty, !quote.isEmpty,
      nonce.count == expectedNonce.count,
      trustedMeasurements.contains(measurements),
      mode.developerMode == measuredDeveloperMode,
      mode.debugImage == measuredDebugImage
    else { return false }
    for index in 0..<nonce.count where nonce[index] != expectedNonce[index] {
      return false
    }
    switch mode.kind {
    case .certified: return certifiedReleaseRoot
    case .standard: return enrolledUserRoot
    }
  }

  /// Validate one attestation through the generic cryptographic boundary.
  ///
  /// The method first applies `policyHolds`, then reconstructs exactly the
  /// canonical transcript in caller-owned `transcriptStorage`, authenticates
  /// the identity-certificate bytes through `identityChainValid`, and finally
  /// asks `quoteValid` whether the quote authenticates that transcript. The
  /// callbacks receive borrowing byte slices only; no allocation or second
  /// encoding is introduced. Because this statement borrows its evidence, the
  /// transcript storage must additionally be disjoint from the quote: writing
  /// the transcript may never overwrite quote bytes before the quote callback
  /// reads them. Transcript scratch after a false result carries no authority.
  public func validateBound(
    expectedNonce: UnsafeRawBufferPointer,
    trustedMeasurements: AttestationMeasurementCatalog,
    certifiedReleaseRoot: Bool,
    enrolledUserRoot: Bool,
    measuredDeveloperMode: Bool,
    measuredDebugImage: Bool,
    transcriptStorage: UnsafeMutableRawBufferPointer,
    quoteValid: (UnsafeRawBufferPointer, UnsafeRawBufferPointer) -> Bool,
    identityChainValid: (UnsafeRawBufferPointer) -> Bool
  ) -> Bool {
    guard policyHolds(
      expectedNonce: expectedNonce,
      trustedMeasurements: trustedMeasurements,
      certifiedReleaseRoot: certifiedReleaseRoot,
      enrolledUserRoot: enrolledUserRoot,
      measuredDeveloperMode: measuredDeveloperMode,
      measuredDebugImage: measuredDebugImage),
      let quoteRange = attestationRange(quote.baseAddress, quote.count),
      let transcriptRange = attestationRange(
        UnsafeRawPointer(transcriptStorage.baseAddress), transcriptStorage.count),
      attestationDisjoint(quoteRange, transcriptRange)
    else { return false }

    guard let count = writeTranscript(into: transcriptStorage),
      count <= transcriptStorage.count,
      identityChainValid(identityCertificate)
    else { return false }
    let transcript = UnsafeRawBufferPointer(
      start: transcriptStorage.baseAddress, count: count)
    return quoteValid(transcript, quote)
  }

  /// Reconstructs the canonical transcript the device signed and returns its
  /// exact length.
  ///
  /// Layout: ASCII `Tarwin attestation v1`, NUL, the five measurements in
  /// semantic order with each measurement as four little-endian u64 words,
  /// the installation kind byte, mode flags, then little-endian u32
  /// length-prefixed nonce and identity-certificate bytes. The output must be
  /// disjoint from the nonce and certificate bytes the transcript hashes;
  /// overlap is a write-nothing refusal because otherwise the copy could
  /// mutate evidence while it is being canonicalized. Nil writes no output
  /// byte. This is not itself verification: a verifier still checks nonce,
  /// measurement policy, certificate chain and quote cryptographically, but
  /// every one of those checks must cover exactly these transcript bytes.
  public func writeTranscript(into output: UnsafeMutableRawBufferPointer) -> Int? {
    guard
      let needed = transcriptByteCount,
      output.count >= needed,
      let nonceRange = attestationRange(nonce.baseAddress, nonce.count),
      let certificateRange = attestationRange(
        identityCertificate.baseAddress, identityCertificate.count),
      let outputRange = attestationRange(
        UnsafeRawPointer(output.baseAddress), output.count),
      attestationDisjoint(nonceRange, outputRange),
      attestationDisjoint(certificateRange, outputRange)
    else { return nil }

    var position = 0
    let domain: StaticString = "Tarwin attestation v1"
    for index in 0..<domain.utf8CodeUnitCount {
      output[position] = domain.utf8Start[index]
      position += 1
    }
    output[position] = 0
    position += 1

    measurements.bootSet.encode(into: output, at: position)
    position += 32
    measurements.bootConfiguration.encode(into: output, at: position)
    position += 32
    measurements.earlyProcesses.encode(into: output, at: position)
    position += 32
    measurements.systemSnapshot.encode(into: output, at: position)
    position += 32
    measurements.softRebootBootSet.encode(into: output, at: position)
    position += 32

    output[position] = mode.kind.rawValue
    position += 1
    output[position] = mode.flags
    position += 1

    Wire.put(UInt32(nonce.count), output, position)
    position += 4
    UnsafeMutableRawBufferPointer(rebasing: output[position..<(position + nonce.count)])
      .copyMemory(from: nonce)
    position += nonce.count
    Wire.put(UInt32(identityCertificate.count), output, position)
    position += 4
    UnsafeMutableRawBufferPointer(
      rebasing: output[position..<(position + identityCertificate.count)]
    ).copyMemory(from: identityCertificate)
    position += identityCertificate.count

    return position == needed ? position : nil
  }
}

/// The application-facing request protocol of the security service,
/// `tessera.security` (Tarwin.md section 25.6).
///
/// The service is reached through an ordinary channel because producing a
/// statement is security-service policy, not a kernel object operation: the
/// kernel and secure element supply measurements and quotes, while the
/// service binds them to the caller's fresh challenge and the device's
/// identity certificate. Version 1 has one method, `requestAttestation`. Its
/// request body is one Bytes field containing the challenger nonce; its
/// successful reply body is one Bytes field containing exactly one canonical
/// `TAS1` statement envelope. Neither message carries handles. The ordinal
/// is the wire format's canonical hash of
/// `tessera.security/requestAttestation`.
public enum AttestationProtocol {
  /// The CalVer the protocol was introduced in, as the header carries it.
  public static let version: UInt32 = 2026_10
  /// `requestAttestation(nonce)`.
  public static let requestAttestation = MessageHeader.ordinal(
    service: "tessera.security", method: "requestAttestation")

  private static func request(into bytes: UnsafeMutableRawBufferPointer) -> MessageEncoder {
    MessageEncoder(
      bytes: bytes,
      header: MessageHeader(ordinal: requestAttestation, version: version))
  }

  /// Builds `requestAttestation(nonce)` and returns the exact request length.
  /// The challenge must be the 16-through-64-byte freshness evidence the
  /// security service accepts; invalid input is refused before anything is
  /// offered to a service.
  public static func encodeRequestAttestation(
    nonce: UnsafeRawBufferPointer, into bytes: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    guard nonce.count >= AttestationStatement.nonceMinimumByteCount,
      nonce.count <= AttestationStatement.nonceMaximumByteCount
    else { throw TesseraError(.invalidArgument) }
    var encoder = request(into: bytes)
    encoder.put(bytes: nonce)
    return try encoder.finish()
  }

  /// Validates a successful `requestAttestation` reply and returns the
  /// borrowing statement view of exactly the envelope it carries.
  ///
  /// The reply is exact: the response ordinal and transaction were already
  /// matched by the transport, while this boundary requires no handles, one
  /// Bytes field, canonical zero padding and no trailing bytes. The statement
  /// parser then proves the complete `TAS1` envelope. Error replies are
  /// unfolded by `openReply` before the schema is read. The returned view
  /// borrows the reply storage and remains valid only while that storage is
  /// kept unchanged.
  public static func requestAttestationReply(
    bytes: UnsafeRawBufferPointer, handles: UnsafeBufferPointer<Handle>, transactionId: UInt64
  ) throws(TesseraError) -> AttestationStatement {
    var decoder = try MessageDecoder(bytes: bytes, handles: handles)
    try SystemProtocol.openReply(&decoder, ordinal: requestAttestation, id: transactionId)
    guard handles.isEmpty else { throw TesseraError(.invalidArgument) }
    let envelope = try decoder.getBytes()
    try decoder.finish()
    guard let statement = AttestationStatement(wire: envelope) else {
      throw TesseraError(.invalidArgument)
    }
    return statement
  }
}

extension LibTessera {
  /// Requests one attestation statement from the security service over its
  /// channel.
  ///
  /// `nonce` is the caller's fresh challenge and must be 16 through 64
  /// bytes. `request` and `response` are caller-owned channel scratch; the
  /// returned statement borrows the successful reply bytes inside `response`,
  /// so that storage must remain valid and unchanged for as long as the
  /// statement or any of its slices are used. No heap allocation, copy of
  /// the evidence or hidden service connection is introduced: service
  /// discovery remains the caller's explicit `tessera.system` composition.
  ///
  /// A malformed service answer is never partially accepted. If the answer
  /// carries handles, surplus or otherwise, the transport's received handles
  /// are closed before the answer is refused so accepting malformed evidence
  /// cannot leak capabilities into the caller's table.
  public mutating func attestationRequest(
    _ security: Handle, nonce: UnsafeRawBufferPointer,
    request: UnsafeMutableRawBufferPointer, response: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<Handle> = UnsafeMutableBufferPointer(
      start: nil, count: 0),
    deadline: UInt64, transactions: borrowing TransactionIds
  ) throws(TesseraError) -> AttestationStatement {
    let length = try AttestationProtocol.encodeRequestAttestation(nonce: nonce, into: request)
    guard length <= request.count else { throw TesseraError(.invalidArgument) }
    let reply = try channelRequest(
      security,
      request: UnsafeMutableRawBufferPointer(rebasing: request[..<length]),
      response: response, responseHandles: responseHandles, deadline: deadline,
      transactions: transactions)
    if !reply.handles.isEmpty {
      for handle in reply.handles where handle.isValid { try? handleClose(handle) }
    }
    return try AttestationProtocol.requestAttestationReply(
      bytes: reply.bytes, handles: reply.handles,
      transactionId: reply.header.transactionId)
  }
}
