import TarwinSecurity

/// Verify a complete attestation statement whose `quote` is Tarwin DICE
/// evidence (section 25.6). This is the DICE counterpart of
/// `validTpmBoundAttestation`: the generic verifier establishes nonce,
/// trusted-measurement, installation-kind, mode and identity-chain policy,
/// and the certificate chain must then lead from the device identity key to
/// a key that signed the exact canonical transcript, covering exactly the
/// statement's five measurements.
///
/// `identityPublicKey` extracts the 32-byte Ed25519 device identity key from
/// the statement's identity certificate into the buffer it is given and
/// returns whether it did. It is consulted only for a certificate
/// `identityChainValid` has accepted, so the root of the DICE chain is always
/// the key the identity chain vouches for.
public func validDiceBoundAttestation(
  _ statement: AttestationStatement,
  expectedNonce: [UInt8],
  trustedMeasurements: AttestationMeasurementCatalog,
  certifiedReleaseRoot: Bool,
  enrolledUserRoot: Bool,
  measuredDeveloperMode: Bool,
  measuredDebugImage: Bool,
  transcriptStorage: UnsafeMutableRawBufferPointer,
  identityPublicKey: ([UInt8], UnsafeMutableRawBufferPointer) -> Bool,
  identityChainValid: ([UInt8]) -> Bool
) -> Bool {
  validBoundAttestation(
    statement, expectedNonce: expectedNonce, trustedMeasurements: trustedMeasurements,
    certifiedReleaseRoot: certifiedReleaseRoot, enrolledUserRoot: enrolledUserRoot,
    measuredDeveloperMode: measuredDeveloperMode, measuredDebugImage: measuredDebugImage,
    transcriptStorage: transcriptStorage,
    quoteValid: { transcript, quote in
      var root = InlineArray<32, UInt8>(repeating: 0)
      return withUnsafeMutableBytes(of: &root) { root in
        guard identityPublicKey(statement.identityCertificate, root) else { return false }
        return validDiceEvidence(
          quote, transcript: transcript, measurements: statement.bootMeasurements,
          rootPublicKey: UnsafeRawBufferPointer(root))
      }
    },
    identityChainValid: identityChainValid)
}

/// Parse and verify one canonical `TAS1` attestation envelope whose quote is
/// Tarwin DICE evidence. A malformed envelope reaches neither the identity
/// chain nor the public-key extraction callback; an accepted envelope is
/// verified exactly as `validDiceBoundAttestation`, with the DICE chain root
/// taken from the identity certificate and the quote covering the transcript
/// reconstructed from the same parsed statement.
public func validDiceAttestationStatementWire(
  _ bytes: UnsafeRawBufferPointer,
  expectedNonce: [UInt8],
  trustedMeasurements: AttestationMeasurementCatalog,
  certifiedReleaseRoot: Bool,
  enrolledUserRoot: Bool,
  measuredDeveloperMode: Bool,
  measuredDebugImage: Bool,
  transcriptStorage: UnsafeMutableRawBufferPointer,
  identityPublicKey: ([UInt8], UnsafeMutableRawBufferPointer) -> Bool,
  identityChainValid: ([UInt8]) -> Bool
) -> Bool {
  guard let statement = parseAttestationStatementWire(bytes) else { return false }
  return validDiceBoundAttestation(
    statement,
    expectedNonce: expectedNonce,
    trustedMeasurements: trustedMeasurements,
    certifiedReleaseRoot: certifiedReleaseRoot,
    enrolledUserRoot: enrolledUserRoot,
    measuredDeveloperMode: measuredDeveloperMode,
    measuredDebugImage: measuredDebugImage,
    transcriptStorage: transcriptStorage,
    identityPublicKey: identityPublicKey,
    identityChainValid: identityChainValid)
}
