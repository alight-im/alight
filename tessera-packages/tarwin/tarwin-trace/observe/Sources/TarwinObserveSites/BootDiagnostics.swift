// Section 35's boot diagnostics, from the boot package's own selection and
// startup evidence (decision OB-089). These initializers answer nil for a
// successful outcome, so a boot path passes its result through without a
// parallel copy of the diagnostic policy.

import TarwinBoot
import TarwinTrace

extension TarwinDiagnosticReport {
  /// The boot-set refusal `bootSetError` names. A valid boot set is not a
  /// diagnostic. For an invalid signature the detail is the set's security
  /// version; for rollback it is the anti-rollback floor that refused it.
  @inlinable
  public init?(bootSetAuthenticated authenticated: Bool, version: UInt64, floor: UInt64, slot: UInt64) {
    switch bootSetError(authenticated, version: version, floor: floor) {
    case 1:
      self.init(.bootSetSignatureInvalid, subject: slot, detail: version)
    case 2:
      self.init(.bootSetBelowAntiRollback, subject: slot, detail: floor)
    default:
      return nil
    }
  }

  /// `TARWIN-B0003`: the active slot's tries are exhausted and the selection
  /// falls back to the other slot. Recovery boots, malformed slot numbers and
  /// corrupt try counts are not this ordinary fallback diagnostic.
  @inlinable
  public init?(
    slotFallbackActive active: UInt8, a: SlotState, b: SlotState, recover: Bool,
    selection: BootSelection
  ) {
    guard !recover, active <= 1, selection.slot == 1 - active else { return nil }
    let state = active == 0 ? a : b
    guard !state.confirmed, state.tries == 0 else { return nil }
    self.init(.slotTriesExhausted, subject: UInt64(active), detail: UInt64(selection.slot))
  }

  /// `TARWIN-B0004`: one mandatory security feature is missing before a CPU
  /// enters ordinary kernel code. The detail is the feature's boot-package
  /// number, so the report names the evidence rather than a free-form string.
  @inlinable
  public init?(missingStartupFeature feature: CPUStartupSecurityFeature, cpu: UInt64) {
    self.init(.mandatoryHardwareMissing, subject: cpu, detail: UInt64(feature.rawValue))
  }

  /// The first mandatory startup feature `present` lacks, in the feature
  /// table's order. Nil when the CPU has the complete mandatory set.
  @inlinable
  public init?(
    missingRequiredStartupFeaturesIn present: CPUStartupSecurityFeatureSet,
    family: ProcessorFamily, cpu: UInt64
  ) {
    let required = CPUStartupSecurityFeatureSet.required(for: family)
    var raw: UInt8 = 0
    while raw < 9 {
      guard let feature = CPUStartupSecurityFeature(rawValue: raw) else { return nil }
      if required.contains(feature), !present.contains(feature) {
        self.init(missingStartupFeature: feature, cpu: cpu)
        return
      }
      raw += 1
    }
    return nil
  }
}
