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

/// Architectural limits of the stage-two input address width fact a VM
/// composition programs through its translation control register. Twenty-five
/// bits is the smallest input size of the TxSZ encoding; fifty-six is the
/// widest address representable in the TLBI operand's IPA[55:12] field. The
/// width is machine composition evidence, not something this encoder guesses
/// from one machine model.
@_semantics("tarwin.context.any")
public func armStage2InputAddressBitsValid(_ bits: UInt8) -> Bool {
  bits >= 25 && bits <= 56
}

/// Stage-2 TLBI operand for a VM whose stage-two input address width is
/// `inputAddressBits`. IPA[55:12] sits in operand bits [43:0]. Guest-physical
/// zero is a valid page operand: the operation selector, not the operand
/// value, distinguishes it from vmalls12e1is, which carries no operand. An
/// address outside the composition's input width is refused rather than
/// silently invalidating a different low alias.
@_semantics("tarwin.context.any")
public func armStage2TlbiOperand(
  _ op: ArmStage2TlbiOp, ipa: UInt64, inputAddressBits: UInt8
) -> UInt64? {
  switch op {
  case .vmalls12e1is:
    return ipa == 0 ? 0 : nil
  case .ipas2e1is:
    guard armStage2InputAddressBitsValid(inputAddressBits), ipa & 16383 == 0,
      ipa < (UInt64(1) << inputAddressBits)
    else { return nil }
    return ipa >> 12
  }
}

/// Compatibility spelling for the existing 36-bit guest-physical composition
/// (`ArmStageTwo.ipaLimit`). New architecture callers pass the VM's input
/// width explicitly so a wider or narrower guest cannot alias through the
/// invalidation operand.
@_semantics("tarwin.context.any")
public func armStage2TlbiOperand(_ op: ArmStage2TlbiOp, ipa: UInt64) -> UInt64? {
  armStage2TlbiOperand(op, ipa: ipa, inputAddressBits: 36)
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_tlbi_stage2")
  @_semantics("tarwin.context.any")
  private func tlbiStage2(_ operation: UInt64, _ operand: UInt64) -> UInt64

  /// Execute one validated broadcast invalidation against the stage-two VM
  /// context currently installed in VTTBR_EL2. `inputAddressBits` is the input
  /// width the hypervisor composition programmed for that VM. The caller owns
  /// VMID selection and every cross-core shootdown decision; this primitive
  /// supplies only the architected instruction and completion barriers on the
  /// executing CPU.
  @_semantics("tarwin.context.any")
  public func armInvalidateStage2(
    _ operation: ArmStage2TlbiOp, ipa: UInt64, inputAddressBits: UInt8
  ) -> Bool {
    guard let operand = armStage2TlbiOperand(
      operation, ipa: ipa, inputAddressBits: inputAddressBits)
    else { return false }
    return tlbiStage2(UInt64(operation.rawValue), operand) == 1
  }
#endif
