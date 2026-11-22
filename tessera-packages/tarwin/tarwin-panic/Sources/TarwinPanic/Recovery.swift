// Tarwin §30.3: "The recovery boot set (section 6.5) can repair or reinstall
// both slots, erase the device after confirming the user's credential, and
// export diagnostics."
//
// These powers exist only in a kernel booted from the recovery boot set
// (boot information block slot 2). A recovery session is the single holder
// of them: it decides, from evidence produced by the verifiers that own each
// fact (the boot-set signature chain, the anti-rollback counter, the secure
// element's credential check), whether an operation may proceed and in what
// order its irreversible steps run. It performs no I/O itself.

/// The slot field of the boot information block (Appendix A.1, offset 176).
public enum BootSlot: UInt8, Sendable, Equatable {
  case a = 0
  case b = 1
  case recovery = 2
}

/// What the signature chain and the anti-rollback counter established about
/// a boot set offered for installation or found in a slot.
public struct BootSetEvidence: Sendable, Equatable {
  /// The archive's signature verifies against the platform key chain (§25.5).
  public let signatureValid: Bool
  /// The boot set's security version (§6.5).
  public let securityVersion: UInt64
  /// The monotonic counter held in the TPM's NV storage or the secure
  /// element, or nil when it could not be read.
  public let rollbackFloor: UInt64?
  /// The boot set is built for this device's CPU target.
  public let targetMatches: Bool
  /// The slot's system image snapshot has the root hash the boot set expects.
  public let systemImageMatches: Bool

  @_semantics("tarwin.context.any")
  public init(
    signatureValid: Bool, securityVersion: UInt64, rollbackFloor: UInt64?, targetMatches: Bool,
    systemImageMatches: Bool
  ) {
    self.signatureValid = signatureValid
    self.securityVersion = securityVersion
    self.rollbackFloor = rollbackFloor
    self.targetMatches = targetMatches
    self.systemImageMatches = systemImageMatches
  }
}

/// The secure element's answer to a credential check. The secure element
/// owns attempt counting and delays; the kernel never sees the credential.
public enum CredentialVerdict: Sendable, Equatable {
  case confirmed
  case rejected
  /// Too many failures; the secure element refuses attempts for now.
  case lockedOut
  /// The device has no user credential enrolled.
  case notEnrolled
}

public enum RecoveryRefusal: Error, Sendable, Equatable {
  /// Only slots A and B can be repaired or reinstalled.
  case notASystemSlot
  /// `TARWIN-B0001`: the boot set's signature is invalid.
  case signatureInvalid
  /// `TARWIN-B0002`: the boot set is below the anti-rollback version, or
  /// the counter could not be read.
  case belowRollbackVersion
  /// The boot set is for another CPU target.
  case wrongTarget
  /// The slot's contents are not what its boot set expects; repair cannot
  /// vouch for it. Reinstall the slot.
  case slotDamaged
  /// The user's credential has not been confirmed in this session.
  case credentialNotConfirmed
  /// Another operation is in progress, or the device has been erased and
  /// must be reinstalled first.
  case busy
}

/// The protected slot state a successful repair or reinstall writes (§6.5):
/// the slot is unconfirmed again, with a full set of tries.
public struct SlotReset: Sendable, Equatable {
  public let slot: BootSlot
  public let triesRemaining: UInt8
  public let successFlag: Bool
}

/// The steps of an erase, in the only order they may run. Destroying the
/// keys comes first: once it has happened the data is unreadable whatever
/// happens next, so an interrupted erase can never leave readable user data
/// behind a device that looks erased.
public enum EraseStep: UInt8, Sendable, Equatable {
  /// Destroy the volume and class keys in the secure element.
  case destroyKeys = 0
  /// Remove the user's credential enrollment.
  case removeCredential = 1
  /// Discard the user data volume's blocks.
  case discardUserData = 2
  /// Erase is complete; both slots must be reinstalled or re-confirmed.
  case finished = 3
}

/// What a diagnostics export may contain. Everything listed is kernel or
/// boot state readable without the user's credential; user data stays
/// locked and is never exported.
public enum DiagnosticArtifact: UInt8, Sendable, Equatable {
  /// The previous kernel's panic record (§28.4).
  case panicRecord = 0
  /// Debug images' kernel memory dump partition.
  case kernelDump = 1
  /// The TCG measurement log (§6.4).
  case measurementLog = 2
  /// Both slots' tries, success flags and security versions.
  case slotState = 3
  /// The recovery kernel's own log.
  case recoveryLog = 4
}

public struct RecoverySession: ~Copyable {
  /// Tries a repaired or reinstalled slot starts with (§6.5).
  @_semantics("tarwin.context.any")
  public static var initialTries: UInt8 { 3 }

  public let image: KernelImageKind
  private var credentialConfirmed = false
  private var eraseStep: EraseStep? = nil
  private var mustReinstall = false

  /// Nil unless the kernel was booted from the recovery boot set.
  @_semantics("tarwin.context.any")
  public init?(bootSlot: BootSlot, image: KernelImageKind) {
    guard bootSlot == .recovery else { return nil }
    self.image = image
  }

  @_semantics("tarwin.context.any")
  private func admit(_ slot: BootSlot, _ evidence: BootSetEvidence) -> RecoveryRefusal? {
    guard slot == .a || slot == .b else { return .notASystemSlot }
    guard eraseStep == nil else { return .busy }
    guard evidence.signatureValid else { return .signatureInvalid }
    guard evidence.targetMatches else { return .wrongTarget }
    // Equality with the counter is the currently installed security
    // version and is admissible; an unreadable counter admits nothing.
    guard let floor = evidence.rollbackFloor, evidence.securityVersion >= floor else {
      return .belowRollbackVersion
    }
    return nil
  }

  /// Repair `slot`: its existing boot set and system image, re-verified,
  /// become bootable again with fresh tries. Nothing is rewritten, so the
  /// slot's contents must already be exactly what its boot set expects.
  @_semantics("tarwin.context.any")
  public func repair(
    slot: BootSlot, found evidence: BootSetEvidence
  ) -> Result<SlotReset, RecoveryRefusal> {
    if let refusal = admit(slot, evidence) { return .failure(refusal) }
    guard !mustReinstall else { return .failure(.busy) }
    guard evidence.systemImageMatches else { return .failure(.slotDamaged) }
    return .success(
      SlotReset(slot: slot, triesRemaining: RecoverySession.initialTries, successFlag: false))
  }

  /// Reinstall `slot` from a boot set and system image supplied to
  /// recovery. Call after the image has been written and verified in the
  /// slot; `evidence` describes what is now there.
  @_semantics("tarwin.context.any")
  public mutating func reinstall(
    slot: BootSlot, installed evidence: BootSetEvidence
  ) -> Result<SlotReset, RecoveryRefusal> {
    if let refusal = admit(slot, evidence) { return .failure(refusal) }
    guard evidence.systemImageMatches else { return .failure(.slotDamaged) }
    mustReinstall = false
    return .success(
      SlotReset(slot: slot, triesRemaining: RecoverySession.initialTries, successFlag: false))
  }

  /// Record the secure element's verdict on the credential the user
  /// entered. Returns whether erase is now permitted. A device with no
  /// credential enrolled has none to confirm, and may be erased.
  @_semantics("tarwin.context.any")
  public mutating func credentialChecked(_ verdict: CredentialVerdict) -> Bool {
    switch verdict {
    case .confirmed, .notEnrolled: credentialConfirmed = true
    case .rejected, .lockedOut: credentialConfirmed = false
    }
    return credentialConfirmed
  }

  /// Begin erasing the device. Consumes the confirmation: a second erase
  /// needs the credential again. Returns the first step to perform.
  @_semantics("tarwin.context.any")
  public mutating func beginErase() -> Result<EraseStep, RecoveryRefusal> {
    guard eraseStep == nil else { return .failure(.busy) }
    guard credentialConfirmed else { return .failure(.credentialNotConfirmed) }
    credentialConfirmed = false
    eraseStep = .destroyKeys
    return .success(.destroyKeys)
  }

  /// The erase step now due, or nil when no erase is in progress.
  @_semantics("tarwin.context.any")
  public var pendingEraseStep: EraseStep? { eraseStep }

  /// `step` finished. Steps complete only in order; returns the next step,
  /// or nil when `step` is not the one due. A step that failed is simply
  /// due again: every step is idempotent.
  @_semantics("tarwin.context.any")
  public mutating func eraseStepCompleted(_ step: EraseStep) -> EraseStep? {
    guard let due = eraseStep, due == step, step != .finished,
      let next = EraseStep(rawValue: step.rawValue + 1)
    else { return nil }
    if next == .finished {
      eraseStep = nil
      // An erased device holds no state a slot's first boot can rely on.
      mustReinstall = true
    } else {
      eraseStep = next
    }
    return next
  }

  /// Whether recovery may export `artifact`. Kernel memory dumps exist only
  /// on debug images, and nothing is exported in the middle of an erase.
  @_semantics("tarwin.context.any")
  public func mayExport(_ artifact: DiagnosticArtifact) -> Bool {
    guard eraseStep == nil else { return false }
    return artifact != .kernelDump || image == .debug
  }
}
