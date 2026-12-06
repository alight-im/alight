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
