import TarwinBoot
import TarwinSecurity

/// Overwrite secret bytes at this module's boundary. The call is never
/// inlined, so the stores are not visible to dead-store elimination as writes
/// to a dying local.
@inline(never)
private func eraseBridgeSecretBytes(_ bytes: UnsafeMutableRawBufferPointer) {
  for index in 0..<bytes.count { bytes[index] = 0 }
}

// Secure-element custody of DICE attestation keys (Tarwin.md sections 6.4,
// 25.6 and 25.7). Interface version 1 of the SoC secure element does not
// expose an Ed25519 signing command. It does expose `deriveKey`, whose empty
// label is exactly the HMAC-SHA-256 derivation `Tarwin DICE key 1` from the
// current compound device identifier. These operations use that one output
// as the layer seed, move it straight into the kernel keyring and destroy the
// keyring reference after quote issuance. The compound device identifier
// itself never leaves the secure element.

/// Move the current DICE layer's canonical Ed25519 signing seed from a secure
/// element into the kernel keyring.
///
/// The mailbox command is `deriveKey` with the empty caller label. Interface
/// version 1 prefixes that label with `Tarwin DICE key 1`, so the answer is
/// exactly the seed that `installDiceLayerKey(cdi:)` derives inside the
/// kernel when the CDI is available to a boot layer. Here the CDI stays inside
/// the secure element; the 32-byte answer exists only in this function's
/// temporary storage and in the keyring. That temporary is erased whether the
/// command, installation or keyring admission succeeds or fails. Nil means no
/// key was installed; a transport failure follows the mailbox's terminal
/// stopped-state contract.
public func installSecureElementDiceLayerKey<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, keyring: inout KernelKeyring
) -> UInt64? {
  var seed = InlineArray<32, UInt8>(repeating: 0)
  defer {
    withUnsafeMutableBytes(of: &seed) { eraseBridgeSecretBytes($0) }
  }
  guard secureElement.deriveKey(label: UnsafeRawBufferPointer(start: nil, count: 0), into: &seed)
  else { return nil }
  return withUnsafeMutableBytes(of: &seed) {
    keyring.install(material: $0, as: .signing)
  }
}

/// Produce complete canonical DICE evidence for one attestation transcript
/// using the secure element's current layer key.
///
/// `certificates` is the certificate chain earlier layers handed down in the
/// canonical order required by `writeDiceEvidence`; this function does not
/// reinterpret or reorder it. The operation installs the element-derived leaf
/// signing seed in the keyring, writes byte-identical evidence to the
/// keyring-custodied reference implementation and destroys that keyring key
/// on every path, including malformed input, quote failure and success. The
/// returned evidence remains verifiable after the temporary key is destroyed
/// because verification uses only public keys and signatures.
///
/// Nil means no evidence bytes were written. A secure-element transport
/// failure, a full keyring, a wrong-shaped certificate chain, overlapping
/// input/output storage or an output buffer too small for the canonical
/// evidence are the same failure surface as the two composed boundaries: no
/// partial quote is produced and no key material remains outside the secure
/// element or keyring.
public func writeSecureElementDiceEvidence<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, keyring: inout KernelKeyring,
  certificates: UnsafeRawBufferPointer, transcript: UnsafeRawBufferPointer,
  into evidence: UnsafeMutableRawBufferPointer
) -> Int? {
  guard let key = installSecureElementDiceLayerKey(
    secureElement: &secureElement, keyring: &keyring)
  else { return nil }
  defer { _ = keyring.destroy(key) }
  return keyring.writeDiceEvidence(
    key: key, certificates: certificates, transcript: transcript, into: evidence)
}
