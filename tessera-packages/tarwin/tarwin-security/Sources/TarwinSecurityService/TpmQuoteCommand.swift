import TarwinSecurity

// TPM2_Quote production for the canonical attestation transcript. The
// verifier in `TpmAttestationQuote.swift` proves what a quote means; this
// boundary produces the one command shape a Tarwin security service may send
// and converts the complete response into the canonical Tarwin quote blob.
// Keeping both halves canonical prevents each platform adapter from choosing
// its own PCR selection, challenge encoding, authorization shape or trailing
// response validation.

/// The hash algorithm selector of a TPM signature scheme. Tarwin quote
/// production does not use SHA-1; SHA-256 is the interoperable baseline and
/// SHA-384/SHA-512 remain available for device attestation keys whose
/// certificate chain requires them.
public enum TarwinTpmHashAlgorithm: UInt16, Equatable, Sendable {
  case sha256 = 0x000b
  case sha384 = 0x000c
  case sha512 = 0x000d
}

/// The asymmetric signature scheme requested of a TPM attestation key.
///
/// Each case is encoded as the two-byte scheme selector followed by its hash
/// selector in TPMT_SIG_SCHEME. Multi-part schemes such as ECDAA are outside
/// the Tarwin device-identity contract and have no production encoding here.
public enum TarwinTpmSignatureScheme: Equatable, Sendable {
  case rsassa(TarwinTpmHashAlgorithm)
  case rsaPSS(TarwinTpmHashAlgorithm)
  case ecdsa(TarwinTpmHashAlgorithm)

  /// The TPM_ALG_SIG_SCHEME selector.
  public var schemeSelector: UInt16 {
    switch self {
    case .rsassa: return 0x0014
    case .rsaPSS: return 0x0016
    case .ecdsa: return 0x0018
    }
  }

  /// The hash selector of the scheme.
  public var hashSelector: UInt16 {
    switch self {
    case .rsassa(let hash), .rsaPSS(let hash), .ecdsa(let hash): return hash.rawValue
    }
  }
}

private let tpmQuoteCommandBytes = 74
private let tpmQuoteCommandCode: UInt32 = 0x0000_0158
private let tpmStSessions: UInt16 = 0x8002
private let tpmRhPasswordSession: UInt32 = 0x4000_0009
private let tpmAlgSha256: UInt16 = 0x000b
private let tpmAlgRsassa: UInt16 = 0x0014
private let tpmAlgRsaPss: UInt16 = 0x0016
private let tpmAlgEcdsa: UInt16 = 0x0018

private func quoteBE16(_ bytes: UnsafeRawBufferPointer, at: Int) -> UInt16 {
  UInt16(bytes[at]) << 8 | UInt16(bytes[at + 1])
}

private func quoteBE32(_ bytes: UnsafeRawBufferPointer, at: Int) -> UInt32 {
  UInt32(bytes[at]) << 24 | UInt32(bytes[at + 1]) << 16
    | UInt32(bytes[at + 2]) << 8 | UInt32(bytes[at + 3])
}

private func writeQuoteBE16(
  _ value: UInt16, into output: UnsafeMutableRawBufferPointer, at: Int
) {
  output[at] = UInt8(truncatingIfNeeded: value >> 8)
  output[at + 1] = UInt8(truncatingIfNeeded: value)
}

private func writeQuoteBE32(
  _ value: UInt32, into output: UnsafeMutableRawBufferPointer, at: Int
) {
  output[at] = UInt8(truncatingIfNeeded: value >> 24)
  output[at + 1] = UInt8(truncatingIfNeeded: value >> 16)
  output[at + 2] = UInt8(truncatingIfNeeded: value >> 8)
  output[at + 3] = UInt8(truncatingIfNeeded: value)
}

/// Whether `handle` names an object the TPM may use as the quoting key.
///
/// Persistent and transient object handles are admitted; PCR, NV-index,
/// session, permanent hierarchy and null handles are not signing objects.
/// The TPM still proves whether the particular object exists and may sign.
public func tarwinTpmQuoteSignerHandleAdmitted(_ handle: UInt32) -> Bool {
  let space = handle >> 24
  return space == 0x80 || space == 0x81
}

/// Exact byte count of the canonical TPM2_Quote command this module emits.
///
/// The command uses the one empty-password authorization session Tarwin's
/// device identity keys use, a 32-byte transcript digest, a four-byte
/// signature scheme and the fixed PCR 8-through-12 selection.
public func tarwinTpmQuoteCommandByteCount() -> Int { tpmQuoteCommandBytes }

/// Encode the canonical TPM2_Quote command over `transcript`.
///
/// The command is TPM_ST_SESSIONS, TPM_CC_Quote, one empty-password password
/// session, SHA-256 PCRs 8 through 12, and `qualifyingData` equal to SHA-256
/// of the complete canonical attestation transcript. This mirrors the quote
/// verifier exactly: the TPM cannot be asked to quote a different PCR set or
/// a caller-invented nonce encoding. `signerHandle` must be a transient or
/// persistent object handle and `scheme` is the complete TPMT_SIG_SCHEME.
///
/// The result is the fixed command length, or nil when the handle is not an
/// object handle, the output is too small, or transcript and output storage
/// overlap. Nil writes no byte. End-to-start adjacency remains valid.
public func encodeTarwinTpmQuoteCommand(
  signerHandle: UInt32, transcript: UnsafeRawBufferPointer,
  scheme: TarwinTpmSignatureScheme,
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  guard tarwinTpmQuoteSignerHandleAdmitted(signerHandle),
    output.count >= tpmQuoteCommandBytes,
    outputDisjoint(from: transcript, into: output)
  else { return nil }

  var digestStorage = InlineArray<32, UInt8>(repeating: 0)
  withUnsafeMutableBytes(of: &digestStorage) { digest in
    sha256(transcript, into: digest)
  }

  writeQuoteBE16(tpmStSessions, into: output, at: 0)
  writeQuoteBE32(UInt32(tpmQuoteCommandBytes), into: output, at: 2)
  writeQuoteBE32(tpmQuoteCommandCode, into: output, at: 6)
  writeQuoteBE32(signerHandle, into: output, at: 10)

  // authorizationAreaSize: one password session. The session body is a
  // TPM_RS_PW handle, a zero-length caller nonce, zero session attributes and
  // a zero-length authorization value.
  writeQuoteBE32(9, into: output, at: 14)
  writeQuoteBE32(tpmRhPasswordSession, into: output, at: 18)
  writeQuoteBE16(0, into: output, at: 22)
  output[24] = 0
  writeQuoteBE16(0, into: output, at: 25)

  // qualifyingData, TPMT_SIG_SCHEME and TPML_PCR_SELECTION.
  writeQuoteBE16(32, into: output, at: 27)
  withUnsafeBytes(of: &digestStorage) { digest in
    for index in 0..<32 { output[29 + index] = digest[index] }
  }
  writeQuoteBE16(scheme.schemeSelector, into: output, at: 61)
  writeQuoteBE16(scheme.hashSelector, into: output, at: 63)
  writeQuoteBE32(1, into: output, at: 65)
  writeQuoteBE16(tpmAlgSha256, into: output, at: 69)
  output[71] = 2
  output[72] = 0
  output[73] = 0x1f
  return tpmQuoteCommandBytes
}

private func tpm2bEnd(
  _ bytes: UnsafeRawBufferPointer, at: Int, end: Int, minimumPayload: Int = 1
) -> Int? {
  guard at >= 0, at <= end - 2 else { return nil }
  let length = Int(quoteBE16(bytes, at: at))
  guard length >= minimumPayload else { return nil }
  let payload = at + 2
  guard length <= end - payload else { return nil }
  return payload + length
}

/// End of a structurally complete TPMT_SIGNATURE beginning at `start`.
///
/// RSASSA and RSA-PSS signatures are hash selector plus one TPM2B RSA
/// signature. ECDSA is hash selector plus the r and s TPM2B ECC parameters.
/// The hash selector must be one of the same SHA-2 selectors command
/// production can request; SHA-1, null and unknown hashes are not canonical
/// Tarwin evidence even before cryptographic backend policy runs.
private func tpmSignatureEnd(
  _ bytes: UnsafeRawBufferPointer, start: Int, end: Int
) -> Int? {
  guard start >= 0, start <= end - 4 else { return nil }
  let scheme = quoteBE16(bytes, at: start)
  let hash = quoteBE16(bytes, at: start + 2)
  guard hash == 0x000b || hash == 0x000c || hash == 0x000d else { return nil }
  switch scheme {
  case tpmAlgRsassa, tpmAlgRsaPss:
    return tpm2bEnd(bytes, at: start + 4, end: end)
  case tpmAlgEcdsa:
    guard let rEnd = tpm2bEnd(bytes, at: start + 4, end: end) else { return nil }
    return tpm2bEnd(bytes, at: rEnd, end: end)
  default:
    return nil
  }
}

/// Decode a complete TPM2_Quote response into the canonical Tarwin quote
/// blob consumed by `validTarwinTpmQuote`.
///
/// The input is the complete TPM response including its header. Because the
/// canonical command uses one empty-password session, only a TPM_ST_SESSIONS
/// success response is evidence. Its parameter-size field must describe
/// exactly the TPM2B_ATTEST and one structurally complete asymmetric
/// TPMT_SIGNATURE, and the trailing password-session response must be exactly
/// the five zero bytes of empty nonce, zero attributes and empty HMAC. Clock
/// or authorization bytes are never silently dropped; malformed or trailing
/// input is refusal.
///
/// The output blob is TPM2B_ATTEST followed by a big-endian-u16-length-
/// prefixed copy of the exact TPMT_SIGNATURE bytes, the same representation
/// `tarwinTpmQuoteParts` parses. The result is that blob's length, or nil
/// when the response is malformed, unsuccessful, the output is too small or
/// input and output overlap. Nil writes no output byte.
public func decodeTarwinTpmQuoteResponse(
  _ response: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  guard response.count >= 15, response.count <= Int(UInt32.max),
    quoteBE16(response, at: 0) == tpmStSessions,
    quoteBE32(response, at: 2) == UInt32(response.count),
    quoteBE32(response, at: 6) == 0
  else { return nil }

  let parameterBytes = Int(quoteBE32(response, at: 10))
  let parameterStart = 14
  guard parameterBytes >= 0, parameterBytes <= response.count - parameterStart
  else { return nil }
  let parameterEnd = parameterStart + parameterBytes
  guard response.count - parameterEnd == 5 else { return nil }
  for index in parameterEnd..<response.count where response[index] != 0 {
    return nil
  }

  var position = parameterStart
  guard position <= parameterEnd - 2 else { return nil }
  let attestationPayloadBytes = Int(quoteBE16(response, at: position))
  guard attestationPayloadBytes != 0,
    attestationPayloadBytes <= parameterEnd - position - 2
  else { return nil }
  let attestationEnd = position + 2 + attestationPayloadBytes
  position = attestationEnd

  guard let signatureEnd = tpmSignatureEnd(response, start: position, end: parameterEnd),
    signatureEnd == parameterEnd
  else { return nil }
  let signatureBytes = parameterEnd - position
  guard signatureBytes <= Int(UInt16.max) else { return nil }
  let needed = 2 + attestationPayloadBytes + 2 + signatureBytes
  guard output.count >= needed,
    outputDisjoint(from: response, into: output)
  else { return nil }

  var write = 0
  for index in parameterStart..<attestationEnd {
    output[write] = response[index]
    write += 1
  }
  writeQuoteBE16(UInt16(signatureBytes), into: output, at: write)
  write += 2
  for index in position..<signatureEnd {
    output[write] = response[index]
    write += 1
  }
  return write
}
