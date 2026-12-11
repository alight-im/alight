/// Composition evidence that the boot processor's §6.6 entry state was
/// validated and bound to the admitted boot-information block.
///
/// The artifact is a fact about the handoff instant, not permission to use
/// any register or mapping later. Architecture entry code must capture the
/// raw control and register values atomically at the entry instruction; the
/// composition validates those values once, binds their claimed TBIB address
/// to the physical block it independently admitted, and records the machine's
/// one answer exactly once.
public struct KernelEntryAdmission: Equatable, Sendable {
  /// Processor family whose entry-state contract was validated.
  public let family: ProcessorFamily
  /// Physical base address of the admitted Tarwin boot information block.
  /// This is independently bound to the address supplied to handoff
  /// admission, never trusted merely because an entry register carried it.
  public let bootInformationPhysical: UInt64
  /// Boot-processor hardware identity where the architecture's entry
  /// contract carries one. RV64 enters with `a0` as the hart identity, so
  /// the artifact binds it for later comparison with the published firmware
  /// inventory. AArch64 and x64 do not carry a hardware identity in their
  /// architectural handoff registers and therefore record nil here.
  public let bootHardwareID: UInt64?

  /// Construct one validated composition artifact. Construction itself is
  /// not validation: only the architecture-specific composition admission
  /// functions should call this after their checked entry-state proof.
  init(family: ProcessorFamily, bootInformationPhysical: UInt64, bootHardwareID: UInt64?) {
    self.family = family
    self.bootInformationPhysical = bootInformationPhysical
    self.bootHardwareID = bootHardwareID
  }
}

/// Composition evidence naming the exact supervisor IMSIC interrupt-file
/// width of the rv64 boot hart.
///
/// The artifact is immutable firmware-topology evidence, not permission to
/// enable interrupt delivery. Its width is the last implemented interrupt
/// identity attested by the same immutable device-tree or ACPI root whose
/// ownership the composition bound. Identity zero is reserved and the
/// architecture requires widths ending at 63 modulo 64, so the value is also
/// the exact indirect EIP/EIE bank span a later soft-reboot boundary may
/// erase. The artifact carries no machine-mapped register authority and no
/// hart startup state.
public struct RV64BootInterruptFile: Equatable, Sendable {
  /// Hardware identity of the boot hart whose routed interrupt file was
  /// proven. This is bound to the validated rv64 kernel-entry artifact, not
  /// to a caller-selected inventory index.
  public let bootHardwareID: UInt64
  /// Last implemented supervisor interrupt identity, in the architectural
  /// inclusive range 63...2047 with the low six bits all set.
  public let interruptLastIdentity: UInt16

  /// Construct the artifact only from validated firmware evidence. The
  /// architectural width check is repeated here so no later composition path
  /// can widen a malformed count by mistake.
  init?(bootHardwareID: UInt64, interruptLastIdentity: UInt16) {
    guard interruptLastIdentity >= 63, interruptLastIdentity <= 2047,
      interruptLastIdentity & 63 == 63
    else { return nil }
    self.bootHardwareID = bootHardwareID
    self.interruptLastIdentity = interruptLastIdentity
  }
}
