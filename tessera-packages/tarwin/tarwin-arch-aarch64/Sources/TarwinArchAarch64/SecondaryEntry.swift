/// Caller-owned handoff block consumed by `tarwin_aarch64_secondary_entry`
/// while the secondary CPU still has its MMU off.  The block is physical-memory
/// state, not a Swift object; these constants make the layout explicit so the
/// boot owner can place and validate it without depending on Swift layout.
public enum ArmSecondaryEntryLayout {
  public static let stackTop = 0
  public static let context = 8
  public static let keys = 16
  public static let reserved1 = 24
  public static let size = 32
  public static let alignment = 32

  /// Validate the scalar fields before the block is published to PSCI.
  /// `keysPhysical` is the physical address of the machine-wide kernel PAC
  /// key block (ArmKernelPACKeyLayout), copied from the boot CPU's published
  /// storage: every CPU must install the same per-boot key set because
  /// threads migrate, and Tarwin §6.7 admits no kernel code on the new CPU
  /// before its keys exist. Page ownership, physical contiguity of the
  /// handoff, stack and key block, stack size, guard placement and lifetime
  /// are boot-composition proofs.
  @_semantics("tarwin.context.any")
  public static func validate(
    handoffPhysical: UInt64,
    stackTopPhysical: UInt64,
    keysPhysical: UInt64,
    reserved1: UInt64 = 0,
    format: ArmDescriptorFormat
  ) -> Bool {
    let physicalLimit = format.physicalLimit
    return handoffPhysical != 0
      && handoffPhysical <= physicalLimit - UInt64(size)
      && handoffPhysical & UInt64(alignment - 1) == 0
      && stackTopPhysical != 0 && stackTopPhysical <= physicalLimit
      && stackTopPhysical & 15 == 0
      && keysPhysical <= physicalLimit - UInt64(ArmKernelPACKeyLayout.size)
      && ArmKernelPACKeyLayout.validateHandoff(keysPhysical: keysPhysical)
      && reserved1 == 0
  }
}
