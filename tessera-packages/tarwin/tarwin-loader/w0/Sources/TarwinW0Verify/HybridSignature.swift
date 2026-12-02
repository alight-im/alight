import TarwinLoader

/// Hybrid-signature verification outcome. `signatureInvalid` carries the
/// exact `TIR-RT-0401` admission cause for a well-formed TSG1 envelope whose
/// cryptographic proof does not verify against the independently trusted keys.
/// Malformed envelopes, malformed caller evidence and insufficient workspace
/// are `invalid` instead.
public enum HybridSignatureVerificationResult: Equatable {
  case valid
  case invalid
  case signatureInvalid
}

/// Checks both TSG1 signatures against independently trusted keys; grants no
/// identity or execution authority.
public func hybridSignatureVerification(
  message: UnsafeRawBufferPointer, envelope: UnsafeRawBufferPointer,
  ed25519Key: UnsafeRawBufferPointer, mldsa65Key: UnsafeRawBufferPointer,
  work: UnsafeMutableBufferPointer<Int32>
) -> HybridSignatureVerificationResult {
  guard let signature = HybridEnvelope(envelope, descriptor: 0..<envelope.count),
    ed25519Key.count == 32, mldsa65Key.count == 1952, message.count <= 65536,
    work.count >= 2048
  else { return .invalid }
  guard verifyEd25519(
    key: ed25519Key, message: message,
    signature: .init(rebasing: envelope[signature.ed25519]))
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
  TarwinW0Verify.hybridSignatureVerification(
    message: message, envelope: envelope, ed25519Key: ed25519Key,
    mldsa65Key: mldsa65Key, work: work) == .valid
}
