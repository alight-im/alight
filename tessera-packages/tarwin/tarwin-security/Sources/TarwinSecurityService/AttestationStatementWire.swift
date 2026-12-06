import TarwinSecurity

// Canonical attestation-statement bytes (Tarwin.md section 25.6). The
// canonical transcript of `AttestationTranscript.swift` is what the device
// signs; this is the separate evidence envelope a security-service client
// receives and a verifier transports. Keeping the two encodings distinct is
// deliberate: the transcript is a hash input chosen once, while the envelope
// carries the measurements, nonce, identity certificate and quote that let a
// verifier reconstruct that transcript without trusting a second copy of it.

private let statementWireMagic0: UInt8 = 0x54  // T
private let statementWireMagic1: UInt8 = 0x41  // A
private let statementWireMagic2: UInt8 = 0x53  // S
private let statementWireMagic3: UInt8 = 0x31  // 1
private let statementWireHeaderBytes = 24
private let statementWireMeasurementBytes = 32
private let statementWireMeasurementsBytes = 5 * statementWireMeasurementBytes

/// Fixed bytes before a canonical statement envelope's variable-length
/// nonce, identity certificate and quote.
public let attestationStatementWireFixedBytes =
  statementWireHeaderBytes + statementWireMeasurementsBytes

private func statementWireRange(
  _ base: UnsafeRawPointer?, _ count: Int
) -> Range<UInt64>? {
  guard count >= 0, let base else { return count == 0 ? 0..<0 : nil }
  let start = UInt64(UInt(bitPattern: base))
  guard start <= UInt64.max - UInt64(count) else { return nil }
  return start..<(start + UInt64(count))
}

private func statementWireDisjoint(
  _ left: Range<UInt64>, _ right: Range<UInt64>
) -> Bool {
  left.isEmpty || right.isEmpty || left.upperBound <= right.lowerBound
    || right.upperBound <= left.lowerBound
}

private func statementWireReadU32(
  _ bytes: UnsafeRawBufferPointer, at offset: Int
) -> UInt32 {
  UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
    | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
}

private func statementWireReadU64(
  _ bytes: UnsafeRawBufferPointer, at offset: Int
) -> UInt64 {
  var value: UInt64 = 0
  for byte in 0..<8 {
    value |= UInt64(bytes[offset + byte]) << UInt64(byte * 8)
  }
  return value
}

private func statementWireWriteU32(
  _ value: UInt32, into output: UnsafeMutableRawBufferPointer, at position: inout Int
) {
  for byte in 0..<4 {
    output[position] = UInt8(truncatingIfNeeded: value >> UInt32(byte * 8))
    position += 1
  }
}

private func statementWireWriteMeasurement(
  _ measurement: Measurement256, into output: UnsafeMutableRawBufferPointer,
  at position: inout Int
) {
  for word in [measurement.w0, measurement.w1, measurement.w2, measurement.w3] {
    for byte in 0..<8 {
      output[position] = UInt8(truncatingIfNeeded: word >> UInt64(byte * 8))
      position += 1
    }
  }
}

private func statementWireReadMeasurement(
  _ bytes: UnsafeRawBufferPointer, at offset: Int
) -> Measurement256 {
  Measurement256(
    w0: statementWireReadU64(bytes, at: offset),
    w1: statementWireReadU64(bytes, at: offset + 8),
    w2: statementWireReadU64(bytes, at: offset + 16),
    w3: statementWireReadU64(bytes, at: offset + 24))
}

private func statementWireReadMeasurements(
  _ bytes: UnsafeRawBufferPointer
) -> BootMeasurements {
  BootMeasurements(
    bootSet: statementWireReadMeasurement(bytes, at: statementWireHeaderBytes),
    bootConfiguration: statementWireReadMeasurement(bytes, at: statementWireHeaderBytes + 32),
    earlyProcesses: statementWireReadMeasurement(bytes, at: statementWireHeaderBytes + 64),
    systemSnapshot: statementWireReadMeasurement(bytes, at: statementWireHeaderBytes + 96),
    softRebootBootSet: statementWireReadMeasurement(bytes, at: statementWireHeaderBytes + 128))
}

private func statementWireVariableCountValid(
  nonceBytes: Int, identityCertificateBytes: Int, quoteBytes: Int
) -> Bool {
  attestationNonceAdmissible(nonceBytes)
    && identityCertificateBytes > 0 && quoteBytes > 0
    && nonceBytes <= Int(UInt32.max)
    && identityCertificateBytes <= Int(UInt32.max)
    && quoteBytes <= Int(UInt32.max)
}

/// Byte count of the canonical statement envelope for these field lengths,
/// or nil when one length violates the evidence contract or the total no
/// longer fits in memory. The nonce rule is the same 128-bit-minimum bounded
/// challenge rule as transcript construction; identity and quote are never
/// empty evidence.
public func attestationStatementWireByteCount(
  nonceBytes: Int, identityCertificateBytes: Int, quoteBytes: Int
) -> Int? {
  guard statementWireVariableCountValid(
    nonceBytes: nonceBytes, identityCertificateBytes: identityCertificateBytes,
    quoteBytes: quoteBytes)
  else { return nil }
  var count = attestationStatementWireFixedBytes
  guard nonceBytes <= Int.max - count else { return nil }
  count += nonceBytes
  guard identityCertificateBytes <= Int.max - count else { return nil }
  count += identityCertificateBytes
  guard quoteBytes <= Int.max - count else { return nil }
  count += quoteBytes
  return count
}

/// Write one canonical attestation-statement envelope and return its exact
/// length.
///
/// Layout, little-endian throughout: magic `TAS1`; installation-kind byte
/// (0 certified, 1 standard); mode flags (bit 0 developer mode, bit 1 debug
/// image); two zero reserved bytes; u32 byte counts of nonce, identity
/// certificate and quote; one zero reserved u32; the five measurements in
/// semantic order, each as four little-endian u64 words; then nonce,
/// identity-certificate and quote bytes in that order.
///
/// The writer validates shape, lengths, output capacity and input/output
/// disjointness before its first byte. Nil writes nothing. Intervals that
/// merely touch end to start remain valid. This is a transport envelope, not
/// verification: a verifier parses it, reconstructs the canonical transcript
/// from the resulting statement and authenticates certificate chain and quote
/// through the usual attestation verification boundary.
public func writeAttestationStatementWire(
  measurements: BootMeasurements,
  nonce: UnsafeRawBufferPointer,
  identityCertificate: UnsafeRawBufferPointer,
  quote: UnsafeRawBufferPointer,
  mode: InstallationMode,
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  guard
    let needed = attestationStatementWireByteCount(
      nonceBytes: nonce.count, identityCertificateBytes: identityCertificate.count,
      quoteBytes: quote.count),
    output.count >= needed,
    let nonceRange = statementWireRange(nonce.baseAddress, nonce.count),
    let certificateRange = statementWireRange(
      identityCertificate.baseAddress, identityCertificate.count),
    let quoteRange = statementWireRange(quote.baseAddress, quote.count),
    let outputRange = statementWireRange(
      UnsafeRawPointer(output.baseAddress), output.count),
    statementWireDisjoint(nonceRange, outputRange),
    statementWireDisjoint(certificateRange, outputRange),
    statementWireDisjoint(quoteRange, outputRange)
  else { return nil }

  var position = 0
  output[position] = statementWireMagic0
  output[position + 1] = statementWireMagic1
  output[position + 2] = statementWireMagic2
  output[position + 3] = statementWireMagic3
  position += 4
  output[position] = mode.kind == .certified ? 0 : 1
  position += 1
  var flags: UInt8 = 0
  if mode.developerMode { flags |= 1 }
  if mode.debugImage { flags |= 2 }
  output[position] = flags
  position += 1
  output[position] = 0
  output[position + 1] = 0
  position += 2
  statementWireWriteU32(UInt32(nonce.count), into: output, at: &position)
  statementWireWriteU32(UInt32(identityCertificate.count), into: output, at: &position)
  statementWireWriteU32(UInt32(quote.count), into: output, at: &position)
  statementWireWriteU32(0, into: output, at: &position)

  statementWireWriteMeasurement(measurements.bootSet, into: output, at: &position)
  statementWireWriteMeasurement(measurements.bootConfiguration, into: output, at: &position)
  statementWireWriteMeasurement(measurements.earlyProcesses, into: output, at: &position)
  statementWireWriteMeasurement(measurements.systemSnapshot, into: output, at: &position)
  statementWireWriteMeasurement(measurements.softRebootBootSet, into: output, at: &position)

  for byte in nonce {
    output[position] = byte
    position += 1
  }
  for byte in identityCertificate {
    output[position] = byte
    position += 1
  }
  for byte in quote {
    output[position] = byte
    position += 1
  }
  return position == needed ? position : nil
}

/// Write the canonical envelope of one already formed attestation statement.
/// Nil carries the primitive writer's exact write-nothing refusal behavior.
public func writeAttestationStatementWire(
  _ statement: AttestationStatement,
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  var written: Int?
  statement.nonce.withUnsafeBytes { nonce in
    statement.identityCertificate.withUnsafeBytes { certificate in
      statement.quote.withUnsafeBytes { quote in
        written = writeAttestationStatementWire(
          measurements: statement.bootMeasurements,
          nonce: nonce,
          identityCertificate: certificate,
          quote: quote,
          mode: statement.mode,
          into: output)
      }
    }
  }
  return written
}

/// Parse one canonical attestation-statement envelope.
///
/// Parsing proves the complete byte string is exactly one envelope: no short
/// header, trailing bytes, reserved bits, noncanonical kind, empty identity
/// or quote, or nonce outside transcript policy. The returned statement owns
/// immutable copies of its variable-length fields, so later mutation of the
/// input cannot alter evidence. Nil means no statement exists at all; there
/// is no partial-parse or error-correction mode.
public func parseAttestationStatementWire(
  _ bytes: UnsafeRawBufferPointer
) -> AttestationStatement? {
  guard bytes.count >= attestationStatementWireFixedBytes,
    bytes[0] == statementWireMagic0, bytes[1] == statementWireMagic1,
    bytes[2] == statementWireMagic2, bytes[3] == statementWireMagic3,
    bytes[4] <= 1,
    bytes[5] & ~UInt8(3) == 0,
    bytes[6] == 0, bytes[7] == 0,
    statementWireReadU32(bytes, at: 20) == 0
  else { return nil }

  let nonceCount = Int(statementWireReadU32(bytes, at: 8))
  let certificateCount = Int(statementWireReadU32(bytes, at: 12))
  let quoteCount = Int(statementWireReadU32(bytes, at: 16))
  guard
    let needed = attestationStatementWireByteCount(
      nonceBytes: nonceCount, identityCertificateBytes: certificateCount,
      quoteBytes: quoteCount),
    needed == bytes.count
  else { return nil }

  var position = attestationStatementWireFixedBytes
  let nonceRange = position..<(position + nonceCount)
  position += nonceCount
  let certificateRange = position..<(position + certificateCount)
  position += certificateCount
  let quoteRange = position..<(position + quoteCount)

  let kind: InstallationKind = bytes[4] == 0 ? .certified : .standard
  let mode = InstallationMode(
    kind: kind,
    developerMode: bytes[5] & 1 != 0,
    debugImage: bytes[5] & 2 != 0)
  return AttestationStatement(
    bootMeasurements: statementWireReadMeasurements(bytes),
    nonce: Array(UnsafeRawBufferPointer(rebasing: bytes[nonceRange])),
    identityCertificate: Array(UnsafeRawBufferPointer(rebasing: bytes[certificateRange])),
    quote: Array(UnsafeRawBufferPointer(rebasing: bytes[quoteRange])),
    mode: mode)
}

private func statementWireInputIsolated(
  _ input: UnsafeRawBufferPointer,
  transcriptStorage: UnsafeMutableRawBufferPointer,
  quoteStorage: UnsafeMutableRawBufferPointer,
  output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard
    let inputRange = statementWireRange(input.baseAddress, input.count),
    let transcriptRange = statementWireRange(
      UnsafeRawPointer(transcriptStorage.baseAddress), transcriptStorage.count),
    let quoteRange = statementWireRange(
      UnsafeRawPointer(quoteStorage.baseAddress), quoteStorage.count),
    let outputRange = statementWireRange(
      UnsafeRawPointer(output.baseAddress), output.count)
  else { return false }
  return statementWireDisjoint(inputRange, transcriptRange)
    && statementWireDisjoint(inputRange, quoteRange)
    && statementWireDisjoint(inputRange, outputRange)
}

/// Issue one attestation statement directly as its canonical transport
/// envelope and return the exact envelope length.
///
/// The measurements and installation mode are trusted boot evidence and the
/// nonce is the verifier's challenge. The backend receives only the canonical
/// transcript reconstructed in `transcriptStorage`; it writes its evidence
/// into `quoteStorage` and returns that evidence's nonzero length. The final
/// output is not a second negotiated encoding: it is exactly the `TAS1`
/// envelope parsed by `parseAttestationStatementWire`.
///
/// Output capacity is preflighted for a quote as large as `quoteStorage`, so
/// a successful backend answer can never make the final envelope too large.
/// Transcript scratch, quote scratch and output are pairwise disjoint, and
/// nonce/certificate input bytes are disjoint from all three. Every proof is
/// made before transcript construction and before the backend is invoked.
/// Nil never writes a byte of the final output and never invokes the backend
/// when the failure is knowable in advance; scratch contents after a backend
/// or cryptographic failure carry no authority.
public func issueAttestationStatementWire(
  currentMeasurements: BootMeasurements,
  challengerNonce: [UInt8],
  deviceIdentityCertificate: [UInt8],
  installation: InstallationMode,
  transcriptStorage: UnsafeMutableRawBufferPointer,
  quoteStorage: UnsafeMutableRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer,
  quoteBackend: (UnsafeRawBufferPointer, UnsafeMutableRawBufferPointer) -> Int?
) -> Int? {
  guard attestationNonceAdmissible(challengerNonce.count),
    !deviceIdentityCertificate.isEmpty,
    let maximumCount = attestationStatementWireByteCount(
      nonceBytes: challengerNonce.count,
      identityCertificateBytes: deviceIdentityCertificate.count,
      quoteBytes: quoteStorage.count),
    output.count >= maximumCount,
    let transcriptRange = statementWireRange(
      UnsafeRawPointer(transcriptStorage.baseAddress), transcriptStorage.count),
    let quoteRange = statementWireRange(
      UnsafeRawPointer(quoteStorage.baseAddress), quoteStorage.count),
    let outputRange = statementWireRange(
      UnsafeRawPointer(output.baseAddress), output.count),
    statementWireDisjoint(transcriptRange, quoteRange),
    statementWireDisjoint(transcriptRange, outputRange),
    statementWireDisjoint(quoteRange, outputRange)
  else { return nil }

  var inputsIsolated = false
  challengerNonce.withUnsafeBytes { nonce in
    deviceIdentityCertificate.withUnsafeBytes { certificate in
      inputsIsolated = statementWireInputIsolated(
        nonce, transcriptStorage: transcriptStorage, quoteStorage: quoteStorage,
        output: output)
        && statementWireInputIsolated(
          certificate, transcriptStorage: transcriptStorage, quoteStorage: quoteStorage,
          output: output)
    }
  }
  guard inputsIsolated else { return nil }

  var transcriptCount: Int?
  challengerNonce.withUnsafeBytes { nonce in
    deviceIdentityCertificate.withUnsafeBytes { certificate in
      transcriptCount = writeAttestationTranscript(
        measurements: currentMeasurements,
        nonce: nonce,
        identityCertificate: certificate,
        mode: installation,
        into: transcriptStorage)
    }
  }
  guard let transcriptCount, transcriptCount <= transcriptStorage.count,
    let quoteCount = quoteBackend(
      UnsafeRawBufferPointer(start: transcriptStorage.baseAddress, count: transcriptCount),
      quoteStorage),
    quoteCount > 0, quoteCount <= quoteStorage.count
  else { return nil }

  return challengerNonce.withUnsafeBytes { nonce in
    deviceIdentityCertificate.withUnsafeBytes { certificate in
      writeAttestationStatementWire(
        measurements: currentMeasurements,
        nonce: nonce,
        identityCertificate: certificate,
        quote: UnsafeRawBufferPointer(start: quoteStorage.baseAddress, count: quoteCount),
        mode: installation,
        into: output)
    }
  }
}

/// Parse and verify one canonical attestation-statement envelope through the
/// generic attestation boundary.
///
/// This is the transport composition a verifier uses when evidence arrives as
/// bytes. A malformed or noncanonical envelope is not evidence and reaches no
/// callback. A syntactically valid envelope is copied once into immutable
/// statement fields, after which the ordinary policy predicate, canonical
/// transcript reconstruction, identity-chain check and backend quote check all
/// operate on exactly the same facts. `quoteValid` receives the reconstructed
/// canonical transcript and the statement's quote bytes.
public func validAttestationStatementWire(
  _ bytes: UnsafeRawBufferPointer,
  expectedNonce: [UInt8],
  trustedMeasurements: AttestationMeasurementCatalog,
  certifiedReleaseRoot: Bool,
  enrolledUserRoot: Bool,
  measuredDeveloperMode: Bool,
  measuredDebugImage: Bool,
  transcriptStorage: UnsafeMutableRawBufferPointer,
  quoteValid: (UnsafeRawBufferPointer, UnsafeRawBufferPointer) -> Bool,
  identityChainValid: ([UInt8]) -> Bool
) -> Bool {
  guard let statement = parseAttestationStatementWire(bytes) else { return false }
  return validBoundAttestation(
    statement,
    expectedNonce: expectedNonce,
    trustedMeasurements: trustedMeasurements,
    certifiedReleaseRoot: certifiedReleaseRoot,
    enrolledUserRoot: enrolledUserRoot,
    measuredDeveloperMode: measuredDeveloperMode,
    measuredDebugImage: measuredDebugImage,
    transcriptStorage: transcriptStorage,
    quoteValid: quoteValid,
    identityChainValid: identityChainValid)
}
