import TarwinSecurity

// TPM quote evidence for Tarwin attestation. The portable verifier owns the
// security content of the quote: exact quote type, challenge binding, PCR
// selection and measurement digest. The platform cryptographic backend owns
// only authentication of the attestation bytes and signature under the device
// identity key.

private let tpmGeneratedValue: UInt32 = 0xff54_4347
private let tpmStAttestQuote: UInt16 = 0x8018
private let tpmAlgSha256: UInt16 = 0x000b

private func be16(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt16 {
  UInt16(bytes[at]) << 8 | UInt16(bytes[at + 1])
}

private func be32(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt32 {
  UInt32(bytes[at]) << 24 | UInt32(bytes[at + 1]) << 16
    | UInt32(bytes[at + 2]) << 8 | UInt32(bytes[at + 3])
}

private func bytesEqual(
  _ left: UnsafeRawBufferPointer, _ leftAt: Int, _ right: UnsafeRawBufferPointer
) -> Bool {
  guard leftAt >= 0, leftAt <= left.count - right.count else { return false }
  for index in 0..<right.count where left[leftAt + index] != right[index] { return false }
  return true
}

/// Locations of the two evidence fields inside a Tarwin TPM quote blob.
///
/// The blob is a binary concatenation of TPM2B_ATTEST (big-endian u16 length,
/// then the complete TPMS_ATTEST bytes) and a big-endian-u16-length-prefixed
/// opaque TPMT_SIGNATURE byte string. Tarwin does not re-encode the signature
/// algorithm because the device identity certificate already determines the
/// accepted algorithm and key; the cryptographic backend receives exact bytes.
public struct TarwinTpmQuoteParts: Equatable {
  public let attestation: Range<Int>
  public let signature: Range<Int>
}

/// Split a complete quote blob. Trailing, truncated, empty or overhanging
/// fields are malformed rather than partially verified.
public func tarwinTpmQuoteParts(
  _ quote: UnsafeRawBufferPointer
) -> TarwinTpmQuoteParts? {
  guard quote.count >= 4 else { return nil }
  let attestationBytes = Int(be16(quote, 0))
  guard attestationBytes != 0, attestationBytes <= quote.count - 4 else { return nil }
  let signatureLengthAt = 2 + attestationBytes
  let signatureBytes = Int(be16(quote, signatureLengthAt))
  guard signatureBytes != 0, signatureBytes == quote.count - signatureLengthAt - 2
  else { return nil }
  return TarwinTpmQuoteParts(
    attestation: 2..<signatureLengthAt,
    signature: (signatureLengthAt + 2)..<quote.count)
}

private func writeMeasurementCanonicalBytes(
  _ measurement: Measurement256, into output: inout InlineArray<32, UInt8>
) {
  // Measurement256 is Tarwin's word form of a 32-byte measurement. Its byte
  // spelling is the canonical transcript spelling: four little-endian u64s.
  var position = 0
  for word in [measurement.w0, measurement.w1, measurement.w2, measurement.w3] {
    for byte in 0..<8 {
      output[position] = UInt8(truncatingIfNeeded: word >> UInt64(byte * 8))
      position += 1
    }
  }
}

private func tpmPcrDigest(
  _ measurements: BootMeasurements, into output: UnsafeMutableRawBufferPointer
) {
  var state = SHA256()
  var measurementBytes = InlineArray<32, UInt8>(repeating: 0)
  for measurement in [
    measurements.bootSet, measurements.bootConfiguration, measurements.earlyProcesses,
    measurements.systemSnapshot, measurements.softRebootBootSet,
  ] {
    writeMeasurementCanonicalBytes(measurement, into: &measurementBytes)
    withUnsafeBytes(of: &measurementBytes) { state.update($0) }
  }
  state.finalize(into: output)
}

private func subrange(
  _ bytes: UnsafeRawBufferPointer, _ range: Range<Int>
) -> UnsafeRawBufferPointer {
  UnsafeRawBufferPointer(
    start: bytes.baseAddress.map { $0 + range.lowerBound }, count: range.count)
}

/// Verify the security content of one TPM quote over the canonical
/// attestation transcript.
///
/// The TPMS_ATTEST structure must be a quote over exactly PCRs 8 through 12
/// in the SHA-256 bank. Their digests are the exact final PCR contents for
/// the five independent section 6.4 measurements in boot-set,
/// boot-configuration, early-process, system-snapshot and soft-reboot order.
/// PCR 10 and PCR 12 values are therefore extend-chain outputs rather than
/// unextended image hashes; PCR 12 is the never-extended zero value when no
/// soft reboot occurred. `extraData` is SHA-256 of the whole
/// canonical transcript produced by SE-020; a TPM2B_DATA field cannot carry
/// the variable-length transcript itself, so hashing is the fixed-size binding.
/// `signatureValid` is trusted kernel/TPM certificate verification code and
/// is invoked only after every structural and measurement check passes. It
/// receives the exact TPMS_ATTEST bytes and opaque signature bytes.
public func validTarwinTpmQuote(
  _ quote: UnsafeRawBufferPointer,
  transcript: UnsafeRawBufferPointer,
  measurements: BootMeasurements,
  signatureValid: (UnsafeRawBufferPointer, UnsafeRawBufferPointer) -> Bool
) -> Bool {
  guard let parts = tarwinTpmQuoteParts(quote),
    relocationFreeSubrangeValid(quote, parts.attestation),
    relocationFreeSubrangeValid(quote, parts.signature)
  else { return false }
  let attestation = parts.attestation
  var position = attestation.lowerBound
  let end = attestation.upperBound

  func take(_ count: Int) -> Range<Int>? {
    guard count >= 0, position <= end - count else { return nil }
    let result = position..<(position + count)
    position += count
    return result
  }

  guard let magic = take(4), be32(quote, magic.lowerBound) == tpmGeneratedValue,
    let type = take(2), be16(quote, type.lowerBound) == tpmStAttestQuote,
    let signerLengthBytes = take(2)
  else { return false }
  let signerBytes = Int(be16(quote, signerLengthBytes.lowerBound))
  guard signerBytes != 0, take(signerBytes) != nil,
    let extraLengthBytes = take(2)
  else { return false }
  let extraBytes = Int(be16(quote, extraLengthBytes.lowerBound))
  guard extraBytes == 32, let extra = take(extraBytes) else { return false }

  var transcriptDigestStorage = InlineArray<32, UInt8>(repeating: 0)
  var transcriptDigestValid = true
  withUnsafeMutableBytes(of: &transcriptDigestStorage) { digest in
    sha256(transcript, into: digest)
    transcriptDigestValid = bytesEqual(
      quote, extra.lowerBound,
      UnsafeRawBufferPointer(start: digest.baseAddress, count: digest.count))
  }
  guard transcriptDigestValid else { return false }

  // TPMS_CLOCK_INFO is clock, resetCount, restartCount and safe (17 bytes),
  // followed by firmwareVersion (8 bytes). They are opaque TPM evidence in
  // this verification: freshness comes from the transcript nonce binding, not
  // from a host-trusted interpretation of the TPM clock.
  guard take(17 + 8) != nil,
    let selectionCountBytes = take(4), be32(quote, selectionCountBytes.lowerBound) == 1,
    let hashBytes = take(2), be16(quote, hashBytes.lowerBound) == tpmAlgSha256,
    let selectionSize = take(1), quote[selectionSize.lowerBound] == 2,
    let selection = take(2), quote[selection.lowerBound] == 0,
      quote[selection.lowerBound + 1] == 0x1f,
    let digestLengthBytes = take(2), Int(be16(quote, digestLengthBytes.lowerBound)) == 32,
    let digest = take(32)
  else { return false }

  var pcrDigestStorage = InlineArray<32, UInt8>(repeating: 0)
  var pcrDigestValid = true
  withUnsafeMutableBytes(of: &pcrDigestStorage) { expected in
    tpmPcrDigest(measurements, into: expected)
    pcrDigestValid = bytesEqual(
      quote, digest.lowerBound,
      UnsafeRawBufferPointer(start: expected.baseAddress, count: expected.count))
  }
  guard pcrDigestValid, position == end else { return false }

  return signatureValid(
    subrange(quote, parts.attestation), subrange(quote, parts.signature))
}

// The ranges were produced from the same byte buffer and are already bounded.
// This helper keeps the admission predicate explicit without exposing pointer
// arithmetic to callers.
private func relocationFreeSubrangeValid(
  _ bytes: UnsafeRawBufferPointer, _ range: Range<Int>
) -> Bool {
  range.lowerBound >= 0 && range.upperBound <= bytes.count
    && range.lowerBound <= range.upperBound
}

/// Verify a complete attestation statement whose `quote` is Tarwin TPM quote
/// evidence. This is the TPM backend specialization of
/// `validBoundAttestation`: the generic verifier establishes nonce, trusted
/// measurement, installation-kind, mode and identity-chain policy, while this
/// function makes the quote prove the exact transcript and PCR evidence
/// before its signature backend is consulted. The signature backend receives
/// the statement's identity-certificate bytes together with the attestation
/// and signature; accepting the quote without binding that key to the
/// certificate chain violates the attestation contract.
public func validTpmBoundAttestation(
  _ statement: AttestationStatement,
  expectedNonce: [UInt8],
  trustedMeasurements: AttestationMeasurementCatalog,
  certifiedReleaseRoot: Bool,
  enrolledUserRoot: Bool,
  measuredDeveloperMode: Bool,
  measuredDebugImage: Bool,
  transcriptStorage: UnsafeMutableRawBufferPointer,
  quoteSignatureValid: ([UInt8], UnsafeRawBufferPointer, UnsafeRawBufferPointer) -> Bool,
  identityChainValid: ([UInt8]) -> Bool
) -> Bool {
  validBoundAttestation(
    statement, expectedNonce: expectedNonce, trustedMeasurements: trustedMeasurements,
    certifiedReleaseRoot: certifiedReleaseRoot, enrolledUserRoot: enrolledUserRoot,
    measuredDeveloperMode: measuredDeveloperMode, measuredDebugImage: measuredDebugImage,
    transcriptStorage: transcriptStorage,
    quoteValid: { transcript, quote in
      validTarwinTpmQuote(
        quote, transcript: transcript, measurements: statement.bootMeasurements,
        signatureValid: { attestation, signature in
          quoteSignatureValid(statement.identityCertificate, attestation, signature)
        })
    },
    identityChainValid: identityChainValid)
}

/// Parse and verify one canonical `TAS1` attestation envelope whose quote is
/// Tarwin TPM evidence. The wire parser must accept the complete envelope
/// before any identity or signature callback is reachable; after that the
/// behavior is exactly `validTpmBoundAttestation`, including reconstruction
/// of the signed transcript from the parsed statement rather than trust in a
/// second transcript copy transported beside the quote.
public func validTpmAttestationStatementWire(
  _ bytes: UnsafeRawBufferPointer,
  expectedNonce: [UInt8],
  trustedMeasurements: AttestationMeasurementCatalog,
  certifiedReleaseRoot: Bool,
  enrolledUserRoot: Bool,
  measuredDeveloperMode: Bool,
  measuredDebugImage: Bool,
  transcriptStorage: UnsafeMutableRawBufferPointer,
  quoteSignatureValid: ([UInt8], UnsafeRawBufferPointer, UnsafeRawBufferPointer) -> Bool,
  identityChainValid: ([UInt8]) -> Bool
) -> Bool {
  guard let statement = parseAttestationStatementWire(bytes) else { return false }
  return validTpmBoundAttestation(
    statement,
    expectedNonce: expectedNonce,
    trustedMeasurements: trustedMeasurements,
    certifiedReleaseRoot: certifiedReleaseRoot,
    enrolledUserRoot: enrolledUserRoot,
    measuredDeveloperMode: measuredDeveloperMode,
    measuredDebugImage: measuredDebugImage,
    transcriptStorage: transcriptStorage,
    quoteSignatureValid: quoteSignatureValid,
    identityChainValid: identityChainValid)
}
