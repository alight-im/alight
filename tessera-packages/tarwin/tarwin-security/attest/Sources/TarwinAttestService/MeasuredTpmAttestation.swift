import TarwinAttest
import TarwinBoot
import TarwinSecurity
import TarwinSecurityService

// Composition of measured-boot admission, canonical transcript issuance and
// hardware quote production. This is the service surface a platform uses when
// its evidence backend is a TPM2 `TpmPort`; it does not replace the more
// general `issueMeasuredAttestationStatement` callback used by DICE,
// firmware and hybrid backends.

/// Issue a measured attestation statement whose quote is produced by TPM2.
///
/// The state must already be ready: its five PCR measurements, installation
/// kind, developer mode and debug-image fact define the statement. The
/// canonical transcript is written first and the transcript bytes passed to
/// the TPM are exactly those in the statement; the TPM is never asked to sign
/// a nonce or measurements assembled by the adapter. `responseScratch` is the
/// transport scratch documented by `issueTarwinTpmQuote` and must be disjoint
/// from all other caller storage.
///
/// The result is nil when the state cannot attest, statement storage is
/// malformed or overlapping, the TPM transaction fails or the response is not
/// canonical quote evidence. No partial `AttestationStatement` exists: a
/// failure either wrote no statement output or returns evidence that callers
/// must discard as a whole.
public func issueMeasuredTpmAttestationStatement<Port: TpmPort>(
  state: TarwinAttestationState,
  challengerNonce: [UInt8],
  deviceIdentityCertificate: [UInt8],
  signerHandle: UInt32,
  scheme: TarwinTpmSignatureScheme,
  port: inout Port,
  responseScratch: UnsafeMutableRawBufferPointer,
  transcriptStorage: UnsafeMutableRawBufferPointer,
  quoteStorage: UnsafeMutableRawBufferPointer
) -> AttestationStatement? {
  guard outputDisjoint(
    from: UnsafeRawBufferPointer(responseScratch), into: transcriptStorage),
    outputDisjoint(from: UnsafeRawBufferPointer(responseScratch), into: quoteStorage)
  else { return nil }
  return issueMeasuredAttestationStatement(
    state: state,
    challengerNonce: challengerNonce,
    deviceIdentityCertificate: deviceIdentityCertificate,
    transcriptStorage: transcriptStorage,
    quoteStorage: quoteStorage
  ) { transcript, quoteOutput in
    issueTarwinTpmQuote(
      port: &port,
      signerHandle: signerHandle,
      transcript: transcript,
      scheme: scheme,
      responseScratch: responseScratch,
      into: quoteOutput)
  }
}
