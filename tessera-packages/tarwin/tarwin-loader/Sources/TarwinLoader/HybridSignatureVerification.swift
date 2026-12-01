import TarwinSecurity

/// Hybrid-signature verification outcome. `signatureInvalid` is the exact
/// admission cause for a well-formed TSG1 envelope whose cryptographic proof
/// does not verify against independently trusted keys. Malformed envelopes,
/// malformed caller evidence and insufficient workspace are `invalid`.
public enum HybridSignatureVerificationResult: Equatable {
  case valid
  case invalid
  case signatureInvalid
}

/// Verify both TSG1 signatures against independently trusted keys. This is
/// cryptographic evidence only: it grants no identity, chain, revocation,
/// train, target or execution authority by itself.
public func hybridSignatureVerification(
  message: UnsafeRawBufferPointer, envelope: UnsafeRawBufferPointer,
  ed25519Key: UnsafeRawBufferPointer, mldsa65Key: UnsafeRawBufferPointer,
  work: UnsafeMutableBufferPointer<Int32>
) -> HybridSignatureVerificationResult {
  guard let signature = HybridEnvelope(envelope, descriptor: 0..<envelope.count),
    ed25519Key.count == 32, mldsa65Key.count == 1952, work.count >= 2048
  else { return .invalid }
  guard ed25519Verify(
    publicKey: ed25519Key,
    signature: .init(rebasing: envelope[signature.ed25519]),
    message: message)
  else { return .signatureInvalid }
  guard verifyMLDSA65(
    key: mldsa65Key, message: message, context: .init(start: nil, count: 0),
    signature: .init(rebasing: envelope[signature.mldsa65]), work: work)
  else { return .signatureInvalid }
  return .valid
}

/// Boolean compatibility wrapper over `hybridSignatureVerification`.
public func verifyHybridSignature(
  message: UnsafeRawBufferPointer, envelope: UnsafeRawBufferPointer,
  ed25519Key: UnsafeRawBufferPointer, mldsa65Key: UnsafeRawBufferPointer,
  work: UnsafeMutableBufferPointer<Int32>
) -> Bool {
  hybridSignatureVerification(
    message: message, envelope: envelope, ed25519Key: ed25519Key,
    mldsa65Key: mldsa65Key, work: work) == .valid
}
