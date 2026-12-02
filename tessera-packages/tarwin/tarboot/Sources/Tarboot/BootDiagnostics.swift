import TarwinBoot

/// The normative section 35 diagnostics tarboot can raise. The raw value is
/// the diagnostic's number inside the `B` (boot) area; no private codes exist.
public enum BootDiagnostic: UInt8, Equatable, Sendable {
  /// `TARWIN-B0001`: the boot set's signature is invalid.
  case bootSetSignatureInvalid = 1
  /// `TARWIN-B0002`: the boot set is below the anti-rollback version.
  case bootSetBelowRollbackFloor = 2
  /// `TARWIN-B0003`: the active slot's tries are exhausted; falling back.
  case slotTriesExhausted = 3
  /// `TARWIN-B0004`: a mandatory hardware feature is missing.
  case mandatoryHardwareMissing = 4
}

/// What tarboot does once a diagnostic has been raised. A diagnostic is never
/// only a printed label: the composition must take exactly this action.
public enum BootDiagnosticResponse: Equatable, Sendable {
  /// The selected boot set is not booted. Nothing in it is measured,
  /// installed or entered during this boot.
  case rejectBootSet
  /// The exhausted slot is abandoned and the other boot path is attempted.
  case fallBackToOtherSlot
  /// The machine is not supported; no boot set is opened at all.
  case refuseBoot
}

/// The response section 35 mandates for `diagnostic`.
public func bootDiagnosticResponse(_ diagnostic: BootDiagnostic) -> BootDiagnosticResponse {
  switch diagnostic {
  case .bootSetSignatureInvalid, .bootSetBelowRollbackFloor: return .rejectBootSet
  case .slotTriesExhausted: return .fallBackToOtherSlot
  case .mandatoryHardwareMissing: return .refuseBoot
  }
}

/// The diagnostic owed for a measured-kernel preparation outcome, if section
/// 35 names one. Only a refused archive signature is `TARWIN-B0001`: a
/// structurally damaged archive, a member whose digest disagrees with its
/// directory or an inadmissible native image are refusals without a normative
/// code, and reporting them as a signature failure would misdirect recovery.
public func bootDiagnostic(for preparation: borrowing KernelBootPreparation) -> BootDiagnostic? {
  switch preparation {
  case .authenticationRefused(let refusal):
    return refusal == .archiveSignatureInvalid ? .bootSetSignatureInvalid : nil
  case .rollback: return .bootSetBelowRollbackFloor
  default: return nil
  }
}

/// The diagnostic owed when section 5 admission produced no token: either
/// the normalized platform facts or one processor's mandatory evidence was
/// refused, or no processor was admitted at all.
public func bootDiagnostic(
  forAdmission admission: PlatformAdmission?
) -> BootDiagnostic? {
  admission == nil ? .mandatoryHardwareMissing : nil
}

/// The diagnostic owed for a slot selection, given the protected state read
/// immediately before `selectProtectedBootSlot` ran on the same exclusively
/// held store.
///
/// `TARWIN-B0003` is raised exactly when well-formed protected state named an
/// unconfirmed active slot with no tries left and selection therefore left
/// that slot: for the other normal slot, or for recovery when the other slot
/// is exhausted as well. A recovery request, malformed state (recovery
/// without any fallback decision) and uncertain persistence raise nothing.
public func bootDiagnostic(
  forSelection selection: ProtectedBootSelection,
  before: ProtectedSlotConfiguration?
) -> BootDiagnostic? {
  guard let before, !before.recoveryRequested, before.active <= 1,
    before.a.tries <= 3, before.b.tries <= 3
  else { return nil }
  let active = before.active == 0 ? before.a : before.b
  guard !active.confirmed, active.tries == 0 else { return nil }
  switch selection {
  case .slot(let slot): return slot.rawValue != before.active ? .slotTriesExhausted : nil
  case .recovery: return .slotTriesExhausted
  case .persistenceUncertain: return nil
  }
}

/// Number of UTF-16 code units `writeBootDiagnostic` produces, including the
/// terminating NUL the UEFI text-output protocol requires.
public let bootDiagnosticLineUnits = 15

/// Write the diagnostic's code as one NUL-terminated UCS-2 console line
/// (`TARWIN-Bnnnn`, carriage return, line feed) into caller-owned storage.
/// Returns the number of code units written, or nil when `output` is too
/// small; a truncated code is never produced.
public func writeBootDiagnostic(
  _ diagnostic: BootDiagnostic, into output: UnsafeMutableBufferPointer<UInt16>
) -> Int? {
  guard output.count >= bootDiagnosticLineUnits else { return nil }
  let prefix: StaticString = "TARWIN-B"
  var at = 0
  for i in 0..<prefix.utf8CodeUnitCount {
    output[at] = UInt16(prefix.utf8Start[i])
    at += 1
  }
  var divisor: UInt16 = 1000
  let number = UInt16(diagnostic.rawValue)
  while divisor > 0 {
    output[at] = 48 + number / divisor % 10
    at += 1
    divisor /= 10
  }
  output[at] = 13
  output[at + 1] = 10
  output[at + 2] = 0
  return at + 3
}
