/// Stage-2 TLBI operation selection for guest-physical translation at EL2.
/// VMALLS12E1IS covers both stages of one VM context; IPAS2E1IS is the
/// leaf-exact form for one guest-physical page. Instruction encoding, DSB/ISB
/// ordering and cross-core shootdown coordination are composition work.
public enum ArmStage2TlbiOp: UInt8, Equatable, Sendable {
  /// One guest-physical page across stage-2 levels.
  case ipas2e1is = 1
  /// Everything of the VM context: only when no narrower form is exact.
  case vmalls12e1is = 2
}

/// Stage-2 TLBI operand. IPA[55:12] sits in bits [43:0]; the hosted model
/// caps IPA at 36 bits. Guest-physical zero is a valid page operand: the
/// operation selector, not the operand value, distinguishes it from
/// vmalls12e1is. (ArmStageTwo.ipaLimit), so the operand is exact with
/// the upper bits zero. vmalls12e1is carries no operand.
@_semantics("tarwin.context.any")
public func armStage2TlbiOperand(_ op: ArmStage2TlbiOp, ipa: UInt64) -> UInt64? {
  switch op {
  case .vmalls12e1is:
    return ipa == 0 ? 0 : nil
  case .ipas2e1is:
    guard ipa < (UInt64(1) << 36), ipa & 16383 == 0 else { return nil }
    return ipa >> 12
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_tlbi_stage2")
  @_semantics("tarwin.context.any")
  private func tlbiStage2(_ operation: UInt64, _ operand: UInt64) -> UInt64

  /// Execute one validated broadcast invalidation against the stage-two VM
  /// context currently installed in VTTBR_EL2. The caller owns VMID selection
  /// and every cross-core shootdown decision; this primitive supplies only the
  /// architected instruction and completion barriers on the executing CPU.
  @_semantics("tarwin.context.any")
  public func armInvalidateStage2(_ operation: ArmStage2TlbiOp, ipa: UInt64) -> Bool {
    guard let operand = armStage2TlbiOperand(operation, ipa: ipa) else { return false }
    return tlbiStage2(UInt64(operation.rawValue), operand) == 1
  }
#endif
