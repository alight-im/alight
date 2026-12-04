import TarwinAttest
import TarwinSecurity
import TarwinSecurityService

// Hosted security-service composition of the kernel attestation state. The
// kernel-resident TarwinAttest target proves which software is running and
// when measurements may be exposed; this target only adapts that proof to the
// variable-length statement machinery of TarwinSecurityService. It does not
// weaken the kernel boundary by making the embedded target depend on arrays
// or service evidence parsing.

/// The installation mode section 25.6 requires a statement to report, but
/// only while the measurement chain describes exactly the running software.
/// No mode is produced during boot, during a soft-reboot handoff or after a
/// measurement failure: quoting one then would attribute installation facts
/// to a state the measurements no longer prove.
public func measuredInstallationMode(
  of state: TarwinAttestationState
) -> InstallationMode? {
  guard let facts = state.attestationFacts else { return nil }
  return InstallationMode(
    kind: facts.kind,
    developerMode: facts.developerMode,
    debugImage: facts.debugImage)
}

/// Produce one section 25.6 attestation statement from a ready attestation
/// state.
///
/// This adapter deliberately has no measurement or installation parameters
/// beyond `state`: the canonical transcript's five measurements and its mode
/// bits must come from the same verified state transition chain. Callers can
/// choose only the verifier nonce, device identity certificate and backend
/// quote operation. If the state is not ready the backend is never invoked,
/// so a failure cannot mint partial quote evidence.
public func issueMeasuredAttestationStatement(
  state: TarwinAttestationState,
  challengerNonce: [UInt8],
  deviceIdentityCertificate: [UInt8],
  transcriptStorage: UnsafeMutableRawBufferPointer,
  quoteStorage: UnsafeMutableRawBufferPointer,
  quoteBackend: (UnsafeRawBufferPointer, UnsafeMutableRawBufferPointer) -> Int?
) -> AttestationStatement? {
  guard let measurements = state.attestationMeasurements,
    let installation = measuredInstallationMode(of: state)
  else { return nil }
  return TarwinSecurityService.issueAttestationStatement(
    currentMeasurements: measurements,
    challengerNonce: challengerNonce,
    deviceIdentityCertificate: deviceIdentityCertificate,
    installation: installation,
    transcriptStorage: transcriptStorage,
    quoteStorage: quoteStorage,
    quoteBackend: quoteBackend)
}

/// Build the verifier's canonical known-measurement index from independently
/// verified measured-boot logs.
///
/// The input is verification results, not unauthenticated measurement claims:
/// a caller cannot add a state to the trusted set without first proving the
/// complete section 6.4 event sequence that produced it. Catalog construction
/// still rejects duplicates canonically, and lookup remains the catalog's
/// binary-search operation rather than a scan over train history.
public func attestationMeasurementCatalog(
  verifiedBoots: [MeasuredBootVerification]
) -> AttestationMeasurementCatalog? {
  AttestationMeasurementCatalog(verifiedBoots.map { $0.measurements })
}
