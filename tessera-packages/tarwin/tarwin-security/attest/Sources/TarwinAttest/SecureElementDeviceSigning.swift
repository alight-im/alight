import TarwinBoot
import TarwinSecurity

// Secure-element custody of the compile-service device signing identity
// (Tarwin.md sections 25.3 and 25.7). The identity is boot-local: interface
// version 1 binds every derivation to the secure element's compound device
// identifier, so a measured software change produces a different device key
// and code produced by the compile service is sealed again under the new
// measured state. That is the correct lifetime for compile-service memory
// objects and keeps the long-term secret inside the element rather than in a
// persistent kernel key file.

private let secureElementDeviceSigningContext: StaticString = "Tarwin device signing v1"

private func secureElementDeviceSigningContextBytes() -> UnsafeRawBufferPointer {
  UnsafeRawBufferPointer(
    start: secureElementDeviceSigningContext.utf8Start,
    count: secureElementDeviceSigningContext.utf8CodeUnitCount)
}

/// Install the boot-local hybrid device signing identity from a SoC secure
/// element into the kernel keyring.
///
/// The operation derives the Ed25519 seed and the ML-DSA-65 key-generation
/// seed independently through SE-107's canonical hardware-root label using
/// the fixed purpose context `Tarwin device signing v1`. The secure element
/// additionally binds both answers to the compound device identifier of the
/// measured boot state. The hardware root and compound identifier never enter
/// kernel memory; each 32-byte child seed exists only in erased transfer
/// scratch and keyring custody. `scratch` is reused for the two independent
/// transfers because each transfer erases it before returning.
///
/// The result is the canonical `DeviceSigningKeyPair` rather than two loose
/// references. If either derivation or installation fails, any already
/// installed half is destroyed before nil is returned, so provisioning can
/// never leave a partial device identity for the compile-service composition
/// to mistake for a complete one. The pair remains evidence only while both
/// keyring entries are live and unlocked; every signing operation revalidates
/// it through `DeviceSigningKeyPair.usable`.
public func installSecureElementDeviceSigningKeys<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, keyring: inout KernelKeyring,
  scratch: UnsafeMutableRawBufferPointer
) -> DeviceSigningKeyPair? {
  let context = secureElementDeviceSigningContextBytes()
  guard scratch.count >= KeyringKeyClass.signing.byteCount,
    scratch.count >= KeyringKeyClass.postQuantumSigning.byteCount
  else { return nil }

  guard
    let classical = installSecureElementRootKey(
      secureElement: &secureElement, keyring: &keyring, keyClass: .signing,
      context: context, scratch: scratch)
  else { return nil }
  guard
    let postQuantum = installSecureElementRootKey(
      secureElement: &secureElement, keyring: &keyring, keyClass: .postQuantumSigning,
      context: context, scratch: scratch)
  else {
    _ = keyring.destroy(classical)
    return nil
  }
  guard let pair = keyring.deviceSigningPair(
    classical: classical, postQuantum: postQuantum)
  else {
    _ = keyring.destroy(classical)
    _ = keyring.destroy(postQuantum)
    return nil
  }
  return pair
}
