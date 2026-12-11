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
/// The result is the raw `DeviceSigningKeyPair` backend form rather than two
/// loose references. It remains available for bootstrap and legacy custody
/// transitions, but `installSecureElementDeviceSigningKeyObjects` is the
/// canonical production boundary because it never lets either backend
/// reference escape fixed object custody. If either derivation or
/// installation fails, any already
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

/// The result of secure-element device-signing installation directly into
/// fixed key-object custody.
public enum SecureElementDeviceSigningObjectInstallResult: Equatable, Sendable {
  /// Both hardware-root-derived halves were installed and exactly one fixed
  /// object owns each backend. No raw keyring reference left the composition.
  case installed(classicalObjectReference: UInt64, postQuantumObjectReference: UInt64)
  /// Transfer memory is too small or overlaps keyring backing. No mailbox
  /// command was sent.
  case malformedCustodyRequest
  /// The fixed object table cannot represent both halves. No mailbox command
  /// was sent.
  case objectTableFull
  /// The keyring cannot hold both backends. No mailbox command was sent.
  case keyringFull
  /// A secure-element derivation or keyring installation failed. Any
  /// already installed raw half was destroyed before this result and no
  /// object was minted.
  case keyInstallFailed
  /// The prevalidated object mint unexpectedly failed after keyring
  /// installation. Both backend copies were destroyed or retired immediately
  /// rather than escaping as unowned custody.
  case objectInstallFailed
}

/// Install the boot-local hybrid device signing identity directly as two
/// hardware-root key objects.
///
/// This is the fixed-table production form of
/// `installSecureElementDeviceSigningKeys`. Transfer memory shape and
/// keyring-backing isolation are proved first. The composition then proves
/// two object rows and two keyring backend slots before the first mailbox
/// command, so resource exhaustion cannot consume either hardware-root
/// derivation. Both objects are `.hardwareRoot` and their maximum type rights
/// are exactly `sign | publicKey`: the compile-service identity must sign and
/// publish its verification identity, while hardware-root custody is never
/// exportable even in wrapped form.
///
/// The lower canonical-label boundary still performs the two independent
/// derivations using the fixed purpose context `Tarwin device signing v1`;
/// the hardware root and compound device identifier never enter kernel
/// memory. Raw backend references exist only inside this composition. If the
/// second derivation fails the first backend is destroyed before object
/// minting begins. If a defensive object-install failure nevertheless occurs,
/// every installed backend copy is destroyed or retired through the canonical
/// object custody path before `.objectInstallFailed` returns. Success returns
/// only the two generation-checked object references.
public func installSecureElementDeviceSigningKeyObjects<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, keyring: inout KernelKeyring,
  objects: inout KernelKeyObjectTable,
  scratch: UnsafeMutableRawBufferPointer
) -> SecureElementDeviceSigningObjectInstallResult {
  let context = secureElementDeviceSigningContextBytes()
  guard scratch.count >= KeyringKeyClass.signing.byteCount,
    scratch.count >= KeyringKeyClass.postQuantumSigning.byteCount,
    keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(scratch))
  else { return .malformedCustodyRequest }
  guard objects.capacity - objects.liveCount >= 2 else { return .objectTableFull }
  guard keyring.capacity - keyring.liveCount >= 2 else { return .keyringFull }

  let maximumTypeRights = KernelKeyRights.sign | KernelKeyRights.publicKey
  guard objects.installationObjectShapeValid(
    kind: .hardwareRoot, keyClass: .signing,
    maximumTypeRights: maximumTypeRights),
    objects.installationObjectShapeValid(
      kind: .hardwareRoot, keyClass: .postQuantumSigning,
      maximumTypeRights: maximumTypeRights)
  else { return .malformedCustodyRequest }

  guard
    let classical = installSecureElementRootKey(
      secureElement: &secureElement, keyring: &keyring, keyClass: .signing,
      context: context, scratch: scratch)
  else { return .keyInstallFailed }
  guard
    let postQuantum = installSecureElementRootKey(
      secureElement: &secureElement, keyring: &keyring, keyClass: .postQuantumSigning,
      context: context, scratch: scratch)
  else {
    _ = keyring.destroy(classical)
    return .keyInstallFailed
  }

  guard
    let classicalObject = objects.install(
      kind: .hardwareRoot, backendReference: classical,
      maximumTypeRights: maximumTypeRights, keyring: keyring)
  else {
    _ = keyring.destroy(classical)
    _ = keyring.destroy(postQuantum)
    return .objectInstallFailed
  }
  guard
    let postQuantumObject = objects.install(
      kind: .hardwareRoot, backendReference: postQuantum,
      maximumTypeRights: maximumTypeRights, keyring: keyring)
  else {
    let retirement = objects.retire(classicalObject, keyring: &keyring)
    if retirement?.backendDestroyed != true { _ = keyring.destroy(classical) }
    _ = keyring.destroy(postQuantum)
    return .objectInstallFailed
  }
  return .installed(
    classicalObjectReference: classicalObject,
    postQuantumObjectReference: postQuantumObject)
}
