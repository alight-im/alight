import TarwinBoot
import TarwinSecurity

// Provisioning of measurement-sealed secure-element keys (Tarwin.md sections
// 25.7 and 30.3). Sealing a slot and recording that slot in the destruction
// inventory are one custody transition: a key that may have entered
// non-volatile storage must already have an erase association before the
// mailbox command can commit, and a provisioning attempt that never reaches
// hardware must not consume an association.

/// The terminal outcome of one measured-key provisioning attempt.
public enum SecureElementMeasuredKeyProvisionOutcome: Equatable, Sendable {
  /// Random key material was generated inside erased transfer storage, the
  /// secure element accepted it under the canonical measurement policy and
  /// the slot has a live destruction-inventory association.
  case provisioned
  /// Slot geometry, policy shape, scratch shape or inventory state was
  /// invalid. No random bytes were consumed after a failure this boundary
  /// could prove in advance, no mailbox command was sent and no inventory
  /// association remains from the attempt.
  case invalidRequest
  /// The fixed destruction inventory has no free association. No random
  /// bytes were consumed and no mailbox command was sent.
  case inventoryFull
  /// The entropy source did not fill the exact transfer key, or the bytes it
  /// produced cannot form the requested key class. No mailbox command was
  /// sent, the partial caller copy was erased and no inventory association
  /// remains from the attempt.
  case randomUnavailable
  /// The secure element understood the seal command but refused it. The
  /// destruction association remains because the answer may describe a key
  /// already in the slot (`.occupied`) or an uncertain non-volatile store
  /// (`.storageFailure`); even an unexpected refusal is treated as a command
  /// that reached hardware rather than as positive proof of emptiness.
  case refused(SecureElementStatus)
  /// The mailbox stopped after the seal transfer was entered. Whether the
  /// write committed is unknown, so the destruction association remains for
  /// inspection, erase or retry after reset.
  case transportFailure
}

/// Evidence produced by one provisioning attempt.
///
/// `bindingReference` exists exactly while the attempt's inventory
/// association is live. It is present for `.provisioned`, `.refused` and
/// `.transportFailure`, and absent for failures proved before the hardware
/// command was entered. The reference is trusted-composition state, not a
/// kernel object handle; unsealing later uses
/// `unsealSecureElementKeyIntoKeyringAndInventory` with this exact value.
public struct SecureElementMeasuredKeyProvisionReport: Equatable, Sendable {
  public let outcome: SecureElementMeasuredKeyProvisionOutcome
  public let bindingReference: UInt64?

  public init(
    outcome: SecureElementMeasuredKeyProvisionOutcome,
    bindingReference: UInt64? = nil
  ) {
    self.outcome = outcome
    self.bindingReference = bindingReference
  }

  /// Whether the non-volatile key was proved sealed and accounted for.
  public var complete: Bool {
    outcome == .provisioned && bindingReference != nil
  }
}

/// Generate and seal one key in a secure-element slot under the canonical
/// measurement policy, recording the slot in the destruction inventory as
/// part of the same custody boundary.
///
/// `currentChain` is the compound measurement chain of the boot being
/// provisioned. `softRebootChain`, when present, is the already measured
/// next boot-set chain; the two chains must be distinct and are encoded in
/// the canonical order of `writeSecureElementKeyPolicy`. The key material is
/// drawn directly into the first `keyClass.byteCount` bytes of
/// `secretScratch`, pinned memory outside any mailbox staging the caller may
/// reuse. Those bytes are zeroed before the draw and erased on every path;
/// a failed partial draw leaves no key bytes behind.
///
/// Validation ordering is part of the security contract. Slot geometry,
/// canonical policy shape, transfer-scratch size, duplicate inventory
/// association and free inventory capacity are all proved before machine
/// randomness is consumed. The inventory association is then recorded before
/// the first seal command: once a command may commit, even a refusal or
/// transport failure leaves the slot accounted for in device erase. A
/// defensive `.invalidRequest` from the lower seal boundary is the only
/// post-record outcome that retires the association, because that boundary
/// defines it as proof that no transfer operation was entered.
///
/// The composition does not install clear key material in the kernel
/// keyring. Provisioning creates only non-volatile hardware custody plus a
/// destruction association; a later measured boot uses the exactly-once
/// unseal composition to make the key usable.
public func provisionSecureElementMeasuredKey<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, description: SecureElementDescription,
  slot: UInt32, keyClass: KeyringKeyClass,
  currentChain: InlineArray<32, UInt8>, softRebootChain: InlineArray<32, UInt8>?,
  inventory: inout SecureElementKeyInventory,
  secretScratch: UnsafeMutableRawBufferPointer,
  random: (UnsafeMutableRawBufferPointer) -> Bool
) -> SecureElementMeasuredKeyProvisionReport {
  let keyBytes = keyClass.byteCount
  guard secureElementKeySlotAdmitted(
    description: description, slot: slot, keyClass: keyClass),
    secretScratch.count >= keyBytes,
    let secretBase = secretScratch.baseAddress
  else { return SecureElementMeasuredKeyProvisionReport(outcome: .invalidRequest) }
  let secret = UnsafeMutableRawBufferPointer(start: secretBase, count: keyBytes)

  var policyStorage = InlineArray<64, UInt8>(repeating: 0)
  let policyCount = softRebootChain == nil ? 32 : 64
  let policyWritten = withUnsafeMutableBytes(of: &policyStorage) { policyBytes in
    writeSecureElementKeyPolicy(
      currentChain: currentChain, softRebootChain: softRebootChain,
      into: UnsafeMutableRawBufferPointer(rebasing: policyBytes[0..<policyCount]))
  }
  guard policyWritten else {
    return SecureElementMeasuredKeyProvisionReport(outcome: .invalidRequest)
  }

  guard !inventory.slotAlreadyLive(slot) else {
    return SecureElementMeasuredKeyProvisionReport(outcome: .invalidRequest)
  }
  guard UInt64(slot) < UInt64(inventory.capacity), inventory.liveCount < inventory.capacity
  else {
    return SecureElementMeasuredKeyProvisionReport(outcome: .inventoryFull)
  }

  eraseSecureElementSecretBytes(secret)
  defer { eraseSecureElementSecretBytes(secret) }
  guard random(secret) else {
    eraseSecureElementSecretBytes(secret)
    return SecureElementMeasuredKeyProvisionReport(outcome: .randomUnavailable)
  }
  guard secureElementKeyMaterialShapeValid(secret, as: keyClass) else {
    eraseSecureElementSecretBytes(secret)
    return SecureElementMeasuredKeyProvisionReport(outcome: .randomUnavailable)
  }

  guard let binding = inventory.record(description: description, slot: slot) else {
    // The preflight proved capacity and uniqueness in the serialized
    // provisioning composition. Treat a defensive failure as exhaustion
    // rather than as license to send an untracked key to the element.
    return SecureElementMeasuredKeyProvisionReport(outcome: .inventoryFull)
  }

  let sealed = withUnsafeBytes(of: &policyStorage) { policyBytes in
    sealSecureElementKey(
      secureElement: &secureElement, description: description, slot: slot,
      keyClass: keyClass,
      policies: UnsafeRawBufferPointer(rebasing: policyBytes[0..<policyCount]),
      secret: secret)
  }
  switch sealed {
  case .sealed:
    return SecureElementMeasuredKeyProvisionReport(
      outcome: .provisioned, bindingReference: binding)
  case .invalidRequest:
    // This cannot arise from inputs admitted above. If a later maintenance
    // change breaks that invariant, the lower boundary's contract still says
    // the transfer was never entered, so the reservation must not become a
    // false destruction association.
    _ = inventory.retire(binding)
    return SecureElementMeasuredKeyProvisionReport(outcome: .invalidRequest)
  case .refused(let status):
    return SecureElementMeasuredKeyProvisionReport(
      outcome: .refused(status), bindingReference: binding)
  case .transportFailure:
    return SecureElementMeasuredKeyProvisionReport(
      outcome: .transportFailure, bindingReference: binding)
  }
}
