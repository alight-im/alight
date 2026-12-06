import TarwinBoot
import TarwinSecurity

/// Overwrite secret bytes at this module's boundary. The call is never
/// inlined, so the stores are not visible to dead-store elimination as
/// writes to a dying local.
@inline(never)
func eraseSecureElementSecretBytes(_ bytes: UnsafeMutableRawBufferPointer) {
  for index in 0..<bytes.count { bytes[index] = 0 }
}

// Secure-element custody of measurement-sealed keys (Tarwin.md sections
// 5.2 and 25.7). Interface version 1 stores a slot secret only under one or
// two 32-byte measurement chains. These operations make the kernel side of
// that storage exact: canonical policy bytes, admission against the part's
// described geometry, transfer of provisioned secrets with caller-copy
// erasure, and exactly-once unsealing into the kernel keyring.

/// Whether `policies` is the canonical measurement-policy byte string for a
/// secure-element key slot: either one 32-byte chain or two distinct chains,
/// concatenated in the order they are presented to the mailbox.
///
/// A repeated second chain carries no additional access and would give the
/// same slot two canonical-looking representations, so it is malformed here
/// even though the hardware interface treats policies as a set.
public func secureElementKeyPolicyShapeValid(_ policies: UnsafeRawBufferPointer) -> Bool {
  guard policies.count == 32 || policies.count == 64 else { return false }
  guard policies.count == 64 else { return true }
  var difference: UInt8 = 0
  for index in 0..<32 { difference |= policies[index] ^ policies[32 + index] }
  return difference != 0
}

/// Write canonical measurement-policy bytes for one key slot. The current
/// boot chain comes first; `softRebootChain`, when present, is the chain of
/// the already measured next boot set and comes second. False writes no
/// byte. A duplicate second chain is refused rather than silently collapsed:
/// callers must choose the one-policy form themselves.
public func writeSecureElementKeyPolicy(
  currentChain: InlineArray<32, UInt8>, softRebootChain: InlineArray<32, UInt8>?,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  let count = softRebootChain == nil ? 32 : 64
  guard output.count == count else { return false }
  if let softRebootChain {
    var difference: UInt8 = 0
    for index in 0..<32 { difference |= currentChain[index] ^ softRebootChain[index] }
    guard difference != 0 else { return false }
  }
  for index in 0..<32 { output[index] = currentChain[index] }
  if let softRebootChain {
    for index in 0..<32 { output[32 + index] = softRebootChain[index] }
  }
  return true
}

/// Whether the described secure element can hold one key of `keyClass` in
/// `slot` and return it through its mailbox. This is geometry evidence only;
/// it says nothing about whether the slot is empty, occupied or sealed to
/// the current measurement chain.
public func secureElementKeySlotAdmitted(
  description: SecureElementDescription, slot: UInt32, keyClass: KeyringKeyClass
) -> Bool {
  description.interfaceVersion == SecureElementRegister.interfaceVersion
    && slot < description.slots
    && UInt64(keyClass.byteCount) <= UInt64(description.slotBytes)
    && UInt64(description.slotBytes) + 4 <= UInt64(description.bufferBytes)
}

/// Whether clear bytes are a valid key of `keyClass` before they are
/// provisioned. The keyring itself rejects a storage pair whose two XTS
/// halves are equal; doing the same before a non-volatile slot write keeps
/// provisioning from spending a slot on a key no kernel custody can accept.
private func secureElementKeyMaterialShapeValid(
  _ secret: UnsafeMutableRawBufferPointer, as keyClass: KeyringKeyClass
) -> Bool {
  guard keyClass == .storagePair else { return true }
  guard secret.count == 64 else { return false }
  var difference: UInt8 = 0
  for index in 0..<32 { difference |= secret[index] ^ secret[32 + index] }
  return difference != 0
}

/// The result of moving a provisioned key into secure-element sealed
/// storage.
public enum SecureElementKeySealResult: Equatable, Sendable {
  /// The part accepted the slot write.
  case sealed
  /// Slot geometry, key length, canonical policy shape, command size or
  /// input/output isolation was invalid. The caller's bytes were not erased
  /// because no transfer operation was entered.
  case invalidRequest
  /// The part understood the command but refused it, for example because
  /// the slot was occupied or its non-volatile store failed.
  case refused(SecureElementStatus)
  /// The mailbox stopped after a transport failure. Whether the write
  /// committed is unknown and must be resolved by inspecting the slot after
  /// reset or by the platform's provisioning flow.
  case transportFailure
}

/// Move a provisioned clear key into a secure-element slot sealed to
/// `policies`.
///
/// This is a provisioning operation, not a way to export a keyring key: the
/// input is already outside the keyring, for example a random provisioned
/// secret inside kernel memory. After the request is admitted the caller's
/// copy is erased whether the part accepts, refuses or loses the command.
/// Admission first proves the slot exists, the secret is exactly the target
/// key class's length, the policy bytes are canonical, the whole command
/// fits the described mailbox buffer, and erasing `secret` cannot disturb
/// `policies`. `.invalidRequest` therefore leaves the caller's bytes intact;
/// every other result means their clear caller copy is gone.
public func sealSecureElementKey<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, description: SecureElementDescription,
  slot: UInt32, keyClass: KeyringKeyClass, policies: UnsafeRawBufferPointer,
  secret: UnsafeMutableRawBufferPointer
) -> SecureElementKeySealResult {
  let (withPolicies, policiesOverflow) = 16.addingReportingOverflow(policies.count)
  let (commandBytes, commandOverflow) = withPolicies.addingReportingOverflow(secret.count)
  guard !policiesOverflow, !commandOverflow,
    secureElementKeySlotAdmitted(
      description: description, slot: slot, keyClass: keyClass),
    secret.count == keyClass.byteCount,
    secureElementKeyMaterialShapeValid(secret, as: keyClass),
    secureElementKeyPolicyShapeValid(policies),
    UInt64(commandBytes) <= UInt64(description.bufferBytes),
    outputDisjoint(from: policies, into: secret)
  else { return .invalidRequest }
  defer { eraseSecureElementSecretBytes(secret) }
  guard let status = secureElement.seal(
    slot: slot, policies: policies, secret: UnsafeRawBufferPointer(secret))
  else { return .transportFailure }
  return status == .done ? .sealed : .refused(status)
}

/// The result of exactly-once transfer of a secure-element slot key into
/// the kernel keyring.
public enum SecureElementKeyUnsealResult: Equatable, Sendable {
  /// The slot was unsealed, locked against a second extraction in this
  /// boot and installed in the keyring under this reference.
  case installed(UInt64)
  /// Slot geometry, scratch length or keyring-storage isolation was invalid.
  case invalidRequest
  /// The part understood unseal but refused it. `.policyMismatch` means the
  /// current measurement chain is not one the key was sealed to.
  case refused(SecureElementStatus)
  /// The answer was not exactly the requested key class's byte count, or
  /// the part ended the command without a well-formed answer before the
  /// mailbox entered its terminal transport state.
  case malformedSecret
  /// The mailbox stopped after a transport failure. The part may or may
  /// not have completed the unseal or slot lock.
  case transportFailure
  /// The secret was returned but the slot could not be locked against a
  /// second extraction in this boot. No keyring key was installed.
  case lockFailed
  /// The keyring did not accept the extracted bytes (usually because it is
  /// full, or because both halves of a storage key are equal). The slot was
  /// already locked and the temporary copy was erased.
  case keyringRefused
}

/// Unseal one secure-element slot exactly once and move its key into the
/// kernel keyring.
///
/// The first `keyClass.byteCount` bytes of `scratch` are pinned kernel
/// memory outside the keyring's backing and outside the scratch already
/// lent to `SecureElementMailbox`; the two staging areas must be separate
/// so key transfer cannot overwrite a command in flight. Those bytes are
/// zeroed before the mailbox command and erased on every path. A
/// well-formed secret must be exactly the class length. After a successful
/// unseal the adapter locks the slot before keyring installation: a second
/// kernel or driver path cannot pull the same clear key out of the part
/// again during this boot, while the next reset can unseal it again under
/// the same measured software. If the lock cannot be proved, installation
/// never happens; if installation then fails, no clear copy survives. The
/// returned reference is suitable for
/// `KernelKey(unsealedBootKey:reference:sealedTo:)` after the caller has
/// bound the slot policy to the boot's measurements.
public func unsealSecureElementKeyIntoKeyring<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, description: SecureElementDescription,
  slot: UInt32, keyClass: KeyringKeyClass, keyring: inout KernelKeyring,
  scratch: UnsafeMutableRawBufferPointer
) -> SecureElementKeyUnsealResult {
  let needed = keyClass.byteCount
  guard secureElementKeySlotAdmitted(
    description: description, slot: slot, keyClass: keyClass),
    scratch.count >= needed, let scratchBase = scratch.baseAddress
  else { return .invalidRequest }
  let secret = UnsafeMutableRawBufferPointer(start: scratchBase, count: needed)
  guard keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(secret))
  else { return .invalidRequest }
  eraseSecureElementSecretBytes(secret)
  defer { eraseSecureElementSecretBytes(secret) }

  guard let answer = secureElement.unseal(slot: slot, into: secret) else {
    return secureElement.stopped ? .transportFailure : .malformedSecret
  }
  let secretBytes: Int
  switch answer {
  case .failure(let refusal): return .refused(refusal.status)
  case .success(let count): secretBytes = count
  }
  guard secretBytes == needed else { return .malformedSecret }
  guard secureElement.lockSlot(slot) else {
    return secureElement.stopped ? .transportFailure : .lockFailed
  }
  guard let reference = keyring.install(material: secret, as: keyClass)
  else { return .keyringRefused }
  return .installed(reference)
}
