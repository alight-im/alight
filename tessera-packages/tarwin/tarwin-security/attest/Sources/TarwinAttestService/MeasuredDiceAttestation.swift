import TarwinAttest
import TarwinBoot
import TarwinSecurity
import TarwinSecurityService

// Measured DICE attestation composition (Tarwin.md sections 6.4, 25.6 and
// 25.7). The raw certificate and evidence writers prove the byte format and
// the keyring proves key custody; this adapter joins them to the verified
// measured-boot state so a service cannot mint a statement from caller-chosen
// measurements or sign a transcript before the chain/key relationship is
// proved.

/// Whether one canonical certificate chain has the measurement-coverage
/// shape a complete DICE quote requires.
///
/// The check is structural, not trust: it proves a whole number of
/// certificates, the layer bound, a positive measurement count in every
/// certificate and exact coverage of the five canonical measurement positions
/// once, in order. It does not authenticate signatures or decide the device
/// identity root. Verification remains `validDiceEvidence`; this predicate is
/// the preflight that keeps an issuer from spending signing work on evidence
/// that can never verify.
public func diceCertificateCoverageShapeValid(
  _ certificates: UnsafeRawBufferPointer
) -> Bool {
  guard certificates.count >= diceLayerCertificateBytes,
    certificates.count % diceLayerCertificateBytes == 0,
    diceEvidenceByteCount(layers: certificates.count / diceLayerCertificateBytes) != nil
  else { return false }
  var covered = 0
  var position = 0
  while position < certificates.count {
    let count = Int(certificates[position + 32])
    guard count >= 1, count <= 5 - covered else { return false }
    covered += count
    position += diceLayerCertificateBytes
  }
  return covered == 5
}

private func constantTimeEqual32(
  _ left: UnsafeRawBufferPointer, _ right: UnsafeRawBufferPointer
) -> Bool {
  guard left.count == 32, right.count == 32 else { return false }
  var difference: UInt8 = 0
  for index in 0..<32 { difference |= left[index] ^ right[index] }
  return difference == 0
}

/// Whether the keyring signing key `leafKey` is exactly the subject key of
/// the last certificate in `certificates`.
///
/// DICE verification accepts a quote only when the final certificate's
/// subject signs the transcript. Minting evidence with any other key cannot
/// create valid evidence, but it would still consume the key and produce a
/// byte string a caller might mistake for partial evidence. The composition
/// therefore proves the relationship before transcript construction. The
/// public key is not secret; it is compared in fixed time so the operation's
/// control flow does not depend on where a mismatch first occurs.
public func diceLeafKeyMatchesCertificateChain(
  _ certificates: UnsafeRawBufferPointer, leafKey: UInt64, keyring: borrowing KernelKeyring
) -> Bool {
  guard diceCertificateCoverageShapeValid(certificates) else { return false }
  var publicKey = InlineArray<32, UInt8>(repeating: 0)
  return withUnsafeMutableBytes(of: &publicKey) { keyBytes in
    guard keyring.copyPublicKey(of: leafKey, into: keyBytes) else { return false }
    let leafStart = certificates.count - diceLayerCertificateBytes
    let subject = UnsafeRawBufferPointer(rebasing: certificates[leafStart..<(leafStart + 32)])
    return constantTimeEqual32(UnsafeRawBufferPointer(keyBytes), subject)
  }
}

/// Whether one object-resolved leaf capability is exactly the subject key of
/// the final certificate. The public-key read is capability-checked even
/// though it is only comparison evidence inside the composition: fixed object
/// custody never turns a backend reference into authority outside the keyring's
/// exact operation admission.
private func diceLeafCapabilityMatchesCertificateChain(
  _ certificates: UnsafeRawBufferPointer,
  leafKey: KernelKeyObjectCapability,
  keyring: borrowing KernelKeyring
) -> Bool {
  guard diceCertificateCoverageShapeValid(certificates) else { return false }
  var publicKey = InlineArray<32, UInt8>(repeating: 0)
  return withUnsafeMutableBytes(of: &publicKey) { keyBytes in
    guard keyring.copyPublicKey(of: leafKey, into: keyBytes) else { return false }
    let leafStart = certificates.count - diceLayerCertificateBytes
    let subject = UnsafeRawBufferPointer(rebasing: certificates[leafStart..<(leafStart + 32)])
    return constantTimeEqual32(UnsafeRawBufferPointer(keyBytes), subject)
  }
}

private func measuredDiceStorageIsolated(
  certificates: UnsafeRawBufferPointer,
  transcriptStorage: UnsafeMutableRawBufferPointer,
  quoteStorage: UnsafeMutableRawBufferPointer
) -> Bool {
  outputDisjoint(from: certificates, into: transcriptStorage)
    && outputDisjoint(from: certificates, into: quoteStorage)
}

/// Issue a measured attestation statement whose quote is canonical DICE
/// evidence signed by the keyring-custodied current-layer key `leafKey`.
///
/// `certificates` is the authenticated chain earlier layers handed to this
/// layer, in canonical order. It is evidence input, not a mutable template:
/// it must already cover all five measurements exactly once and its final
/// subject must be `leafKey`'s public key. Those proofs, exact evidence
/// capacity and certificate/scratch disjointness are made before the measured
/// state's readiness is consulted and before any transcript or quote byte is
/// written. The five measurements and installation facts then come only from
/// `state`; the nonce and device identity certificate are the service inputs;
/// and the keyring signs the exact canonical transcript without exposing its
/// seed.
///
/// Nil means no statement exists. Malformed chain shape, a mismatched or
/// unusable leaf key, overlapping storage, an unready measurement state, an
/// inadmissible nonce or a keyring signing failure all produce nil; the quote
/// output is never partially written because the underlying evidence writer
/// is write-nothing on every failure.
public func issueMeasuredDiceAttestationStatement(
  state: TarwinAttestationState,
  challengerNonce: [UInt8],
  deviceIdentityCertificate: [UInt8],
  leafKey: UInt64,
  certificates: UnsafeRawBufferPointer,
  keyring: inout KernelKeyring,
  transcriptStorage: UnsafeMutableRawBufferPointer,
  quoteStorage: UnsafeMutableRawBufferPointer
) -> AttestationStatement? {
  guard diceCertificateCoverageShapeValid(certificates),
    let evidenceBytes = diceEvidenceByteCount(
      layers: certificates.count / diceLayerCertificateBytes),
    quoteStorage.count >= evidenceBytes,
    measuredDiceStorageIsolated(
      certificates: certificates, transcriptStorage: transcriptStorage,
      quoteStorage: quoteStorage),
    keyring.storageIsDisjoint(from: certificates),
    keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(transcriptStorage)),
    keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(quoteStorage)),
    diceLeafKeyMatchesCertificateChain(certificates, leafKey: leafKey, keyring: keyring)
  else { return nil }

  return issueMeasuredAttestationStatement(
    state: state,
    challengerNonce: challengerNonce,
    deviceIdentityCertificate: deviceIdentityCertificate,
    transcriptStorage: transcriptStorage,
    quoteStorage: quoteStorage
  ) { transcript, quoteOutput in
    keyring.writeDiceEvidence(
      key: leafKey, certificates: certificates, transcript: transcript,
      into: quoteOutput)
  }
}

/// Issue a measured attestation statement whose canonical DICE evidence is
/// signed through fixed key-object custody rather than a caller-assembled
/// backend reference.
///
/// Nonce and identity shape, exact transcript capacity, chain shape, exact
/// evidence capacity and every memory isolation proof are made before object
/// lookup, so malformed public evidence cannot be used as an object-existence
/// oracle. The fixed table then resolves the
/// generation-checked object and narrowed rights. Both exact uses are
/// admitted before transcript construction: reading the leaf public key for
/// the constant-time chain correspondence proof and signing the quote itself.
/// The object may have any provenance kind admitted by the object layer; this
/// composition does not reinterpret provenance as attestation evidence. It
/// requires only live Ed25519 signing custody whose public key is the final
/// certified subject.
///
/// Successful output is byte-for-byte identical to the raw keyring-custodied
/// composition over the same canonical transcript. Nil means malformed chain
/// or memory shape, no such object, insufficient or narrowed rights, a chain
/// leaf mismatch, an unready measurement state or signing failure; the quote
/// output remains unwritten on every path.
public func issueMeasuredDiceAttestationObjectStatement(
  state: TarwinAttestationState,
  challengerNonce: [UInt8],
  deviceIdentityCertificate: [UInt8],
  objectReference: UInt64,
  rights: UInt64,
  certificates: UnsafeRawBufferPointer,
  objects: borrowing KernelKeyObjectTable,
  keyring: borrowing KernelKeyring,
  transcriptStorage: UnsafeMutableRawBufferPointer,
  quoteStorage: UnsafeMutableRawBufferPointer
) -> AttestationStatement? {
  var attestationInputsIsolated = false
  challengerNonce.withUnsafeBytes { nonce in
    deviceIdentityCertificate.withUnsafeBytes { certificate in
      attestationInputsIsolated = outputDisjoint(from: nonce, into: transcriptStorage)
        && outputDisjoint(from: nonce, into: quoteStorage)
        && outputDisjoint(from: certificate, into: transcriptStorage)
        && outputDisjoint(from: certificate, into: quoteStorage)
    }
  }
  guard attestationNonceAdmissible(challengerNonce.count),
    !deviceIdentityCertificate.isEmpty,
    let transcriptBytes = attestationTranscriptByteCount(
      nonceBytes: challengerNonce.count,
      identityCertificateBytes: deviceIdentityCertificate.count),
    transcriptStorage.count >= transcriptBytes,
    attestationInputsIsolated,
    outputDisjoint(
      from: UnsafeRawBufferPointer(transcriptStorage), into: quoteStorage),
    diceCertificateCoverageShapeValid(certificates),
    let evidenceBytes = diceEvidenceByteCount(
      layers: certificates.count / diceLayerCertificateBytes),
    quoteStorage.count >= evidenceBytes,
    measuredDiceStorageIsolated(
      certificates: certificates, transcriptStorage: transcriptStorage,
      quoteStorage: quoteStorage),
    keyring.storageIsDisjoint(from: certificates),
    keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(transcriptStorage)),
    keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(quoteStorage))
  else { return nil }

  guard objects.admission(
    objectReference: objectReference, rights: rights,
    use: .readEd25519PublicKey, keyring: keyring) == .admitted,
    objects.admission(
      objectReference: objectReference, rights: rights,
      use: .signEd25519, keyring: keyring) == .admitted,
    let leafKey = objects.capability(
      objectReference: objectReference, rights: rights, keyring: keyring),
    diceLeafCapabilityMatchesCertificateChain(
      certificates, leafKey: leafKey, keyring: keyring)
  else { return nil }

  return issueMeasuredAttestationStatement(
    state: state,
    challengerNonce: challengerNonce,
    deviceIdentityCertificate: deviceIdentityCertificate,
    transcriptStorage: transcriptStorage,
    quoteStorage: quoteStorage
  ) { transcript, quoteOutput in
    keyring.writeDiceEvidence(
      key: leafKey, certificates: certificates, transcript: transcript,
      into: quoteOutput)
  }
}

/// Issue a measured attestation statement whose DICE leaf key is derived in
/// the SoC secure element and exists in the keyring only for this quote.
///
/// This is the secure-element form of
/// `issueMeasuredDiceAttestationStatement`. It performs the same chain-shape,
/// capacity and storage-isolation preflights, then delegates the canonical
/// transcript and write-nothing quote construction to
/// `writeSecureElementDiceEvidence`, which derives the element's layer seed,
/// installs it in the keyring, signs and destroys the temporary reference on
/// every path. The compound identifier itself never leaves the element.
/// Because the leaf key is minted inside the backend rather than supplied as
/// an existing reference, chain/leaf equality is proved by the certificate
/// chain verification contract at verification time; a wrong chain still
/// yields no acceptable evidence, though it may consume one derivation
/// attempt. Platforms that need no such attempt preflight the chain against
/// a previously installed leaf and use the keyring form instead.
public func issueMeasuredSecureElementDiceAttestationStatement<R: SecureElementRegisters>(
  state: TarwinAttestationState,
  challengerNonce: [UInt8],
  deviceIdentityCertificate: [UInt8],
  certificates: UnsafeRawBufferPointer,
  secureElement: inout SecureElementMailbox<R>,
  keyring: inout KernelKeyring,
  transcriptStorage: UnsafeMutableRawBufferPointer,
  quoteStorage: UnsafeMutableRawBufferPointer
) -> AttestationStatement? {
  guard diceCertificateCoverageShapeValid(certificates),
    let evidenceBytes = diceEvidenceByteCount(
      layers: certificates.count / diceLayerCertificateBytes),
    quoteStorage.count >= evidenceBytes,
    measuredDiceStorageIsolated(
      certificates: certificates, transcriptStorage: transcriptStorage,
      quoteStorage: quoteStorage),
    keyring.storageIsDisjoint(from: certificates),
    keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(transcriptStorage)),
    keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(quoteStorage))
  else { return nil }

  return issueMeasuredAttestationStatement(
    state: state,
    challengerNonce: challengerNonce,
    deviceIdentityCertificate: deviceIdentityCertificate,
    transcriptStorage: transcriptStorage,
    quoteStorage: quoteStorage
  ) { transcript, quoteOutput in
    writeSecureElementDiceEvidence(
      secureElement: &secureElement, keyring: &keyring,
      certificates: certificates, transcript: transcript, into: quoteOutput)
  }
}
