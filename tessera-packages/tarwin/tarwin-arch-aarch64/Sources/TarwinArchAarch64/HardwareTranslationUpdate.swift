/// Hardware management of stage-one access evidence.
///
/// Software table scans are exact on every supported CPU, but they cost a
/// second access-flag fault after every aging epoch. FEAT_HAFDBS lets the
/// walker set the access flag itself. Dirty-state hardware update is decoded
/// as machine evidence but is not a composition option here: ordinary and
/// permission-indirect descriptors carry clean/dirty state differently, so
/// that separate contract must not be enabled merely by setting TCR_EL2.HD.
public enum ArmHardwareTranslationControl {
  /// TCR_EL2 bit 39, hardware access-flag update.
  public static let accessFlagBit = UInt64(1) << 39
  /// TCR_EL2 bit 40, hardware dirty-bit-state update. The composition owns
  /// this bit and keeps it clear while no dirty-state contract is admitted.
  public static let dirtyStateBit = UInt64(1) << 40
}

/// Write exactly the hardware table-update controls in a TCR_EL2 value. HD
/// is deliberately cleared in both modes: an inherited dirty-update bit is
/// not ownership state Tarwin can preserve. Every other validated
/// translation-control bit keeps its owner.
@_semantics("tarwin.context.any")
public func armHardwareAccessFlagUpdateWrite(current: UInt64, enabled: Bool) -> UInt64 {
  let mask = ArmHardwareTranslationControl.accessFlagBit
    | ArmHardwareTranslationControl.dirtyStateBit
  return (current & ~mask) | (enabled ? ArmHardwareTranslationControl.accessFlagBit : 0)
}
