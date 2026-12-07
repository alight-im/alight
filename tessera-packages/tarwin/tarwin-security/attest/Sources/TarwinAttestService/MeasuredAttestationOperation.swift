import TarwinAttest
import TarwinSecurity
import TarwinSecurityService

// The security service's measured-attestation operation plane (Tarwin.md
// sections 25.1 and 25.6). `issueMeasuredAttestationStatement` is the
// mechanism that binds verified state to a backend quote; this boundary adds
// the production admission contract around it. A call provider copies the
// challenger nonce into pinned memory, proves the direct caller and the
// boot-created Security resource through the object layer, and invokes this
// operation exactly once. The mechanism never treats a caller-supplied boot
// measurement, installation claim or service identity as evidence: those
// facts come only from `TarwinAttestationState` or service custody.

/// Why one measured-attestation operation did not produce an envelope.
///
/// The failure cases are intentionally distinct at the provider boundary.
/// Authority errors mean the operation was never a security-service operation;
/// a malformed request never reaches measurement evidence; a not-ready state
/// is a truthful refusal of attestation rather than malformed input; and a
/// quote failure is backend or cryptographic failure after all admission and
/// shape checks passed.
public enum MeasuredAttestationOperationFailure: Error, Equatable, Sendable {
  /// An application reached the direct service operation boundary. Clients
  /// receive attestation only indirectly through LibTessera's service call.
  case applicationCaller
  /// The caller did not prove the boot-time singleton Security resource.
  case missingSecurityResource
  /// A system service other than the security service attempted the operation.
  case wrongService
  /// Nonce length, certificate shape, scratch geometry, output capacity or
  /// byte-interval isolation does not form one canonical attestation request.
  case malformedRequest
  /// The measured-boot chain does not currently describe exactly the running
  /// software, so no statement may be issued for it.
  case attestationNotReady
  /// Canonical transcript construction, the quote backend or final envelope
  /// serialization failed after admission. No envelope is returned.
  case quoteFailed
}

private func attestationOperationAdmissionFailure(
  _ admission: SecurityOperationAdmission
) -> MeasuredAttestationOperationFailure? {
  switch admission {
  case .admitted: return nil
  case .applicationCaller: return .applicationCaller
  case .missingSecurityResource: return .missingSecurityResource
  case .wrongService: return .wrongService
  }
}

private func attestationOperationRaw(
  _ bytes: UnsafeMutableRawBufferPointer
) -> UnsafeRawBufferPointer {
  UnsafeRawBufferPointer(start: bytes.baseAddress, count: bytes.count)
}

private func attestationOperationDisjoint(
  _ first: UnsafeMutableRawBufferPointer,
  _ second: UnsafeMutableRawBufferPointer
) -> Bool {
  outputDisjoint(from: attestationOperationRaw(first), into: second)
}

/// Whether the copied inputs and service scratch form one canonical measured
/// attestation request. This proof deliberately runs before readiness is
/// examined and before the quote backend exists as an executable influence:
/// malformed memory cannot become an oracle for measurement state, and a
/// backend is never invoked for storage it could rewrite while still in use.
private func measuredAttestationRequestCanonical(
  challengerNonce: UnsafeRawBufferPointer,
  deviceIdentityCertificate: UnsafeRawBufferPointer,
  transcriptStorage: UnsafeMutableRawBufferPointer,
  quoteStorage: UnsafeMutableRawBufferPointer,
  output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard attestationNonceAdmissible(challengerNonce.count),
    !deviceIdentityCertificate.isEmpty,
    deviceIdentityCertificate.count <= Int(UInt32.max),
    !quoteStorage.isEmpty,
    quoteStorage.count <= Int(UInt32.max),
    let transcriptBytes = attestationTranscriptByteCount(
      nonceBytes: challengerNonce.count,
      identityCertificateBytes: deviceIdentityCertificate.count),
    transcriptStorage.count >= transcriptBytes,
    let maximumEnvelopeBytes = attestationStatementWireByteCount(
      nonceBytes: challengerNonce.count,
      identityCertificateBytes: deviceIdentityCertificate.count,
      quoteBytes: quoteStorage.count),
    output.count >= maximumEnvelopeBytes
  else { return false }

  return outputDisjoint(from: challengerNonce, into: transcriptStorage)
    && outputDisjoint(from: challengerNonce, into: quoteStorage)
    && outputDisjoint(from: challengerNonce, into: output)
    && outputDisjoint(from: deviceIdentityCertificate, into: transcriptStorage)
    && outputDisjoint(from: deviceIdentityCertificate, into: quoteStorage)
    && outputDisjoint(from: deviceIdentityCertificate, into: output)
    && attestationOperationDisjoint(transcriptStorage, quoteStorage)
    && attestationOperationDisjoint(transcriptStorage, output)
    && attestationOperationDisjoint(quoteStorage, output)
}

/// Perform one measured-attestation operation through the security service.
///
/// The exact ordering is part of the security contract. First trusted
/// provider evidence must prove that the direct caller is the security
/// service holding the boot-created Security resource. Then the copied nonce,
/// service identity certificate, transcript scratch, quote scratch and output
/// envelope storage must form the canonical shape: nonce lengths have the
/// transcript contract's 128-bit minimum and bounded maximum, certificate and
/// quote lengths fit their wire fields, transcript and maximum-envelope sizes
/// are preflighted, and every input, scratch and output byte interval is
/// isolated. Only then is measured-boot readiness consulted. The quote
/// backend runs at most once and receives only canonical transcript bytes.
///
/// Success is the exact byte count of one canonical `TAS1` envelope in
/// `output`. Failure writes no byte of `output` and produces no partial
/// statement. Transcript or quote scratch may contain backend bytes after a
/// quote failure, but those bytes are not returned evidence. The state is a
/// value snapshot serialized by its owner; issuance itself neither mutates
/// measurements nor records history, so repeated attestation remains a
/// fixed-size operation rather than a scan of boot or request history.
public func performMeasuredSecurityServiceAttestation(
  state: TarwinAttestationState,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller,
  challengerNonce: UnsafeRawBufferPointer,
  deviceIdentityCertificate: UnsafeRawBufferPointer,
  transcriptStorage: UnsafeMutableRawBufferPointer,
  quoteStorage: UnsafeMutableRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer,
  quoteBackend: (UnsafeRawBufferPointer, UnsafeMutableRawBufferPointer) -> Int?
) -> Result<Int, MeasuredAttestationOperationFailure> {
  if let failure = attestationOperationAdmissionFailure(
    admitSecurityOperation(
      .attestationQuote,
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return .failure(failure)
  }
  guard measuredAttestationRequestCanonical(
    challengerNonce: challengerNonce,
    deviceIdentityCertificate: deviceIdentityCertificate,
    transcriptStorage: transcriptStorage,
    quoteStorage: quoteStorage,
    output: output)
  else { return .failure(.malformedRequest) }
  guard state.attestationMeasurements != nil,
    measuredInstallationMode(of: state) != nil
  else { return .failure(.attestationNotReady) }

  // The array-based issuance primitive is not used here because it would copy
  // evidence back into heap objects before serializing it; this boundary
  // writes exactly one transport envelope and returns only its length.
  let issued = writeMeasuredAttestationEnvelope(
    state: state,
    challengerNonce: challengerNonce,
    deviceIdentityCertificate: deviceIdentityCertificate,
    transcriptStorage: transcriptStorage,
    quoteStorage: quoteStorage,
    into: output,
    quoteBackend: quoteBackend)
  guard let issued else { return .failure(.quoteFailed) }
  return .success(issued)
}

/// Issue the canonical envelope of a ready measured state without heap
/// copying. This is the internal composition point of the operation plane and
/// is separate from `issueMeasuredAttestationStatement`, whose array result
/// is useful to service-internal producers but is not the copied client
/// operation boundary.
private func writeMeasuredAttestationEnvelope(
  state: TarwinAttestationState,
  challengerNonce: UnsafeRawBufferPointer,
  deviceIdentityCertificate: UnsafeRawBufferPointer,
  transcriptStorage: UnsafeMutableRawBufferPointer,
  quoteStorage: UnsafeMutableRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer,
  quoteBackend: (UnsafeRawBufferPointer, UnsafeMutableRawBufferPointer) -> Int?
) -> Int? {
  guard let measurements = state.attestationMeasurements,
    let installation = measuredInstallationMode(of: state)
  else { return nil }

  var transcriptCount: Int?
  transcriptCount = writeAttestationTranscript(
    measurements: measurements,
    nonce: challengerNonce,
    identityCertificate: deviceIdentityCertificate,
    mode: installation,
    into: transcriptStorage)
  guard let transcriptCount, transcriptCount <= transcriptStorage.count,
    let quoteCount = quoteBackend(
      UnsafeRawBufferPointer(start: transcriptStorage.baseAddress, count: transcriptCount),
      quoteStorage),
    quoteCount > 0, quoteCount <= quoteStorage.count
  else { return nil }

  return writeAttestationStatementWire(
    measurements: measurements,
    nonce: challengerNonce,
    identityCertificate: deviceIdentityCertificate,
    quote: UnsafeRawBufferPointer(start: quoteStorage.baseAddress, count: quoteCount),
    mode: installation,
    into: output)
}
