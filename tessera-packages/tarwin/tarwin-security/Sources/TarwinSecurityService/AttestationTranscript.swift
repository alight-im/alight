import TarwinSecurity

// Canonical attestation transcript. A TPM quote or DICE authentication is
// evidence only when it covers exactly the statement being verified: the five
// independent boot measurements, nonce, device identity certificate and the
// installation mode. The backend may hash these bytes for a fixed-size quote
// input, but it must not choose a different subset or encoding.

private func transcriptMemoryRange(
  _ base: UnsafeRawPointer?, _ count: Int
) -> Range<UInt64>? {
  guard count >= 0, let base else { return count == 0 ? 0..<0 : nil }
  let start = UInt64(UInt(bitPattern: base))
  guard start <= UInt64.max - UInt64(count) else { return nil }
  return start..<(start + UInt64(count))
}

private func transcriptRangesDisjoint(
  _ left: Range<UInt64>, _ right: Range<UInt64>
) -> Bool {
  left.isEmpty || right.isEmpty || left.upperBound <= right.lowerBound
    || right.upperBound <= left.lowerBound
}

/// The security service accepts only a nonce with at least 128 bits of
/// challenge space and a fixed small upper bound. The bound keeps one
/// challenger-controlled attestation transcript bounded independently of
/// request history; the verifier still requires exact equality.
public let attestationNonceMinimumBytes = 16
public let attestationNonceMaximumBytes = 64

public func attestationNonceAdmissible(_ byteCount: Int) -> Bool {
  byteCount >= attestationNonceMinimumBytes && byteCount <= attestationNonceMaximumBytes
}

private func writeTranscriptU32(
  _ value: UInt32, into output: UnsafeMutableRawBufferPointer, at position: inout Int
) {
  for byte in 0..<4 {
    output[position] = UInt8(truncatingIfNeeded: value >> UInt32(byte * 8))
    position += 1
  }
}

private func writeTranscriptMeasurement(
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

/// Byte count of the canonical transcript, or nil when a variable-length
/// field cannot be represented in its 32-bit length prefix or the total no
/// longer fits in memory.
public func attestationTranscriptByteCount(
  nonceBytes: Int, identityCertificateBytes: Int
) -> Int? {
  guard attestationNonceAdmissible(nonceBytes), identityCertificateBytes >= 0,
    identityCertificateBytes <= Int(UInt32.max)
  else { return nil }
  // Domain plus NUL, five 32-byte measurements, kind and mode bytes, and two
  // 32-bit lengths.
  var count = 21 + 1 + 5 * 32 + 2 + 8
  guard nonceBytes <= Int.max - count else { return nil }
  count += nonceBytes
  guard identityCertificateBytes <= Int.max - count else { return nil }
  count += identityCertificateBytes
  return count
}

/// Write the canonical attestation transcript and return its exact length.
///
/// Layout: ASCII `Tarwin attestation v1`, NUL, the five measurements in
/// semantic order (boot set, boot configuration, early processes, system
/// snapshot, soft-reboot boot set) with each 256-bit measurement as four
/// little-endian 64-bit words, the installation kind byte (0 certified,
/// 1 standard), mode flags (bit 0 developer mode, bit 1 debug image), then
/// little-endian u32 length-prefixed nonce and identity-certificate bytes.
/// Input and output storage must be disjoint; false nil means no byte of the
/// output is part of a transcript.
public func writeAttestationTranscript(
  measurements: BootMeasurements,
  nonce: UnsafeRawBufferPointer,
  identityCertificate: UnsafeRawBufferPointer,
  mode: InstallationMode,
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  guard let needed = attestationTranscriptByteCount(
    nonceBytes: nonce.count, identityCertificateBytes: identityCertificate.count),
    output.count >= needed,
    let nonceRange = transcriptMemoryRange(nonce.baseAddress, nonce.count),
    let certificateRange = transcriptMemoryRange(
      identityCertificate.baseAddress, identityCertificate.count),
    let outputRange = transcriptMemoryRange(
      UnsafeRawPointer(output.baseAddress), output.count),
    transcriptRangesDisjoint(nonceRange, outputRange),
    transcriptRangesDisjoint(certificateRange, outputRange)
  else { return nil }

  var position = 0
  let domain: StaticString = "Tarwin attestation v1"
  for index in 0..<domain.utf8CodeUnitCount {
    output[position] = domain.utf8Start[index]
    position += 1
  }
  output[position] = 0
  position += 1

  writeTranscriptMeasurement(measurements.bootSet, into: output, at: &position)
  writeTranscriptMeasurement(measurements.bootConfiguration, into: output, at: &position)
  writeTranscriptMeasurement(measurements.earlyProcesses, into: output, at: &position)
  writeTranscriptMeasurement(measurements.systemSnapshot, into: output, at: &position)
  writeTranscriptMeasurement(measurements.softRebootBootSet, into: output, at: &position)

  output[position] = mode.kind == .certified ? 0 : 1
  position += 1
  var flags: UInt8 = 0
  if mode.developerMode { flags |= 1 }
  if mode.debugImage { flags |= 2 }
  output[position] = flags
  position += 1

  writeTranscriptU32(UInt32(nonce.count), into: output, at: &position)
  for byte in nonce {
    output[position] = byte
    position += 1
  }
  writeTranscriptU32(UInt32(identityCertificate.count), into: output, at: &position)
  for byte in identityCertificate {
    output[position] = byte
    position += 1
  }
  return position == needed ? position : nil
}

func attestationPolicyHolds(
  _ statement: AttestationStatement,
  expectedNonce: [UInt8],
  trustedMeasurements: AttestationMeasurementCatalog,
  certifiedReleaseRoot: Bool,
  enrolledUserRoot: Bool,
  measuredDeveloperMode: Bool,
  measuredDebugImage: Bool
) -> Bool {
  guard attestationNonceAdmissible(statement.nonce.count), statement.nonce == expectedNonce,
    trustedMeasurements.contains(statement.bootMeasurements),
    !statement.identityCertificate.isEmpty, !statement.quote.isEmpty,
    statement.mode.developerMode == measuredDeveloperMode,
    statement.mode.debugImage == measuredDebugImage
  else { return false }
  switch statement.mode.kind {
  case .certified:
    return certifiedReleaseRoot
  case .standard:
    return enrolledUserRoot
  }
}

/// Verify an attestation whose quote callback receives the exact canonical
/// transcript bytes. `transcriptStorage` is caller-owned scratch and remains
/// disjoint from the statement's variable-length inputs by construction of
/// `writeAttestationTranscript`; no heap allocation or re-encoding choice is
/// introduced at verification time.
public func validBoundAttestation(
  _ statement: AttestationStatement,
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
  guard attestationPolicyHolds(
    statement, expectedNonce: expectedNonce, trustedMeasurements: trustedMeasurements,
    certifiedReleaseRoot: certifiedReleaseRoot, enrolledUserRoot: enrolledUserRoot,
    measuredDeveloperMode: measuredDeveloperMode, measuredDebugImage: measuredDebugImage)
  else { return false }

  var transcriptCount: Int?
  statement.nonce.withUnsafeBytes { nonce in
    statement.identityCertificate.withUnsafeBytes { certificate in
      transcriptCount = writeAttestationTranscript(
        measurements: statement.bootMeasurements, nonce: nonce,
        identityCertificate: certificate, mode: statement.mode, into: transcriptStorage)
    }
  }
  guard let count = transcriptCount, count <= transcriptStorage.count,
    identityChainValid(statement.identityCertificate)
  else { return false }
  let transcript = UnsafeRawBufferPointer(start: transcriptStorage.baseAddress, count: count)
  return statement.quote.withUnsafeBytes { quote in
    quoteValid(transcript, quote)
  }
}

/// Produce one attestation statement for the security service.
///
/// The measurements and installation mode are trusted kernel/boot evidence,
/// not caller-chosen claims. `challengerNonce` is the verifier's exact nonce.
/// The TPM/DICE backend receives the canonical transcript and only the
/// canonical transcript as its quote input, then writes the quote into
/// caller-owned `quoteStorage` and returns its nonzero length. Transcript and
/// quote storage must be disjoint; that proof runs before the first transcript
/// byte, so an overlap refusal writes neither storage and never invokes the
/// backend. No partial or empty quote produces a statement. The returned arrays
/// are the service boundary's immutable copies of the variable-length evidence.
public func issueAttestationStatement(
  currentMeasurements: BootMeasurements,
  challengerNonce: [UInt8],
  deviceIdentityCertificate: [UInt8],
  installation: InstallationMode,
  transcriptStorage: UnsafeMutableRawBufferPointer,
  quoteStorage: UnsafeMutableRawBufferPointer,
  quoteBackend: (UnsafeRawBufferPointer, UnsafeMutableRawBufferPointer) -> Int?
) -> AttestationStatement? {
  guard attestationNonceAdmissible(challengerNonce.count), !deviceIdentityCertificate.isEmpty,
    let transcriptRange = transcriptMemoryRange(
      UnsafeRawPointer(transcriptStorage.baseAddress), transcriptStorage.count),
    let quoteRange = transcriptMemoryRange(
      UnsafeRawPointer(quoteStorage.baseAddress), quoteStorage.count),
    transcriptRangesDisjoint(transcriptRange, quoteRange)
  else { return nil }
  var transcriptCount: Int?
  challengerNonce.withUnsafeBytes { nonce in
    deviceIdentityCertificate.withUnsafeBytes { certificate in
      transcriptCount = writeAttestationTranscript(
        measurements: currentMeasurements, nonce: nonce,
        identityCertificate: certificate, mode: installation,
        into: transcriptStorage)
    }
  }
  guard let transcriptCount, transcriptCount <= transcriptStorage.count else { return nil }
  let transcript = UnsafeRawBufferPointer(
    start: transcriptStorage.baseAddress, count: transcriptCount)
  guard let quoteCount = quoteBackend(transcript, quoteStorage),
    quoteCount > 0, quoteCount <= quoteStorage.count
  else { return nil }
  let quote = Array(UnsafeRawBufferPointer(start: quoteStorage.baseAddress, count: quoteCount))
  return AttestationStatement(
    bootMeasurements: currentMeasurements, nonce: challengerNonce,
    identityCertificate: deviceIdentityCertificate, quote: quote,
    mode: installation)
}
