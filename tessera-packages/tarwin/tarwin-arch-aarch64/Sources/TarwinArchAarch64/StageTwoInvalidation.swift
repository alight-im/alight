/// Stage-2 TLBI operation selection for guest-physical translation at EL2.
/// VMALLS12E1IS covers both stages of one VM context; IPAS2E1IS is the
/// all-levels form for one guest-physical page and IPAS2LE1IS its leaf-exact
/// form. Instruction encoding, DSB/ISB ordering and cross-core shootdown
/// coordination are composition work.
public enum ArmStage2TlbiOp: UInt8, Equatable, Sendable {
  /// One guest-physical page across stage-2 levels.
  case ipas2e1is = 1
  /// Everything of the VM context: only when no narrower form is exact.
  case vmalls12e1is = 2
  /// One guest-physical page, leaf level only — exact when a single leaf
  /// attribute changed and no cached table descriptor has to be removed.
  case ipas2le1is = 3
}

/// Optional FEAT_TLBIRANGE forms of stage-2 invalidation. They are the same
/// architectural range mechanism as the stage-one operations, but the operand
/// carries no ASID: the VM context is the one installed in VTTBR_EL2 by the
/// hypervisor composition. The raw values are the architecture package's
/// assembly selectors and deliberately continue the single-operation values.
public enum ArmStage2TlbiRangeOp: UInt8, Equatable, Sendable {
  /// A contiguous guest-physical range, all levels of the walk.
  case ripas2e1is = 4
  /// A contiguous guest-physical range, leaf level only.
  case ripas2le1is = 5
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
  case .ipas2e1is, .ipas2le1is:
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

/// FEAT_TLBIRANGE stage-2 register operand for Tarwin's 16 KiB granule. The
/// fields are ASID zero [63:48], TG=2 [47:46], SCALE [45:44], NUM [43:39],
/// TTL=0 [38:37] and BADDR [36:0]. BADDR is the 16 KiB page number in the
/// non-LPA2 encoding. In an LPA2 stage-two regime it is IPA[52:16], so a
/// range instruction must start on a 64 KiB boundary; plans use single-page
/// operations until they reach one. A base that does not fit BADDR is refused
/// rather than truncated, and callers fall back to exact single pages or a
/// VM-wide invalidation above that encoding horizon.
@_semantics("tarwin.context.any")
public func armStage2TlbiRangeOperand(
  _ op: ArmStage2TlbiRangeOp, ipa: UInt64, inputAddressBits: UInt8,
  scale: UInt8, num: UInt8, usesLPA2RangeBase: Bool = false
) -> UInt64? {
  // The instruction-op distinction does not change the operand. Keeping the
  // operation typed here prevents a caller from accidentally publishing a
  // stage-two range operand through the single-page assembly selector.
  _ = op
  guard armStage2InputAddressBitsValid(inputAddressBits), ipa & 16383 == 0,
    let pageCount = armTlbiRangePageCount(scale: scale, num: num)
  else { return nil }
  let inputLimit = UInt64(1) << inputAddressBits
  let byteCount = pageCount << 14
  guard ipa < inputLimit, byteCount <= inputLimit - ipa else { return nil }
  let baseAddress: UInt64
  if usesLPA2RangeBase {
    guard ipa & 0xffff == 0 else { return nil }
    baseAddress = ipa >> 16
  } else {
    baseAddress = ipa >> 14
  }
  guard baseAddress < UInt64(1) << 37 else { return nil }
  return UInt64(2) << 46
    | UInt64(scale) << 44
    | UInt64(num) << 39
    | baseAddress
}

/// One bounded step in a multi-instruction stage-2 invalidation plan. Range
/// instructions cover even page counts only; a final odd page therefore uses
/// the exact single-page form rather than invalidating one extra page.
public enum ArmStage2TlbiInvalidationStep: Equatable, Sendable {
  case single(operation: ArmStage2TlbiOp, ipa: UInt64, operand: UInt64)
  case range(
    operation: ArmStage2TlbiRangeOp, ipa: UInt64, pageCount: UInt64,
    scale: UInt8, num: UInt8, operand: UInt64)
}

/// Fixed-storage iterative decomposition of a contiguous guest-physical range
/// into exact broadcast invalidations for the VM context installed in
/// VTTBR_EL2. The plan never allocates and never rounds outside the requested
/// `[startIPA, endIPA)` interval. Feature evidence selects the optional range
/// encoding or the mandatory single-page fallback; a range that is not
/// encodable (for example above the BADDR horizon or not on an LPA2 64 KiB
/// boundary) is decomposed into exact single pages rather than skipped or
/// rounded.
public struct ArmStage2TlbiInvalidationPlan: Sendable {
  public private(set) var nextIPA: UInt64
  public let endIPA: UInt64
  public let inputAddressBits: UInt8
  public let leafOnly: Bool
  public let rangeInstructionsAvailable: Bool
  public let usesLPA2RangeBase: Bool

  @_semantics("tarwin.context.any")
  public init?(
    startIPA: UInt64, endIPA: UInt64, inputAddressBits: UInt8,
    leafOnly: Bool, rangeInstructionsAvailable: Bool,
    usesLPA2RangeBase: Bool = false
  ) {
    guard armStage2InputAddressBitsValid(inputAddressBits),
      startIPA < endIPA, startIPA & 16383 == 0, endIPA & 16383 == 0,
      endIPA <= UInt64(1) << inputAddressBits
    else { return nil }
    nextIPA = startIPA
    self.endIPA = endIPA
    self.inputAddressBits = inputAddressBits
    self.leafOnly = leafOnly
    self.rangeInstructionsAvailable = rangeInstructionsAvailable
    self.usesLPA2RangeBase = usesLPA2RangeBase
  }

  /// Construct the plan directly from machine-wide optional-feature evidence.
  /// FEAT_TLBIRANGE is optional: without it every step uses the
  /// architecturally mandatory single-page inner-shareable broadcast rather
  /// than emitting an undefined range instruction.
  @_semantics("tarwin.context.any")
  public init?(
    startIPA: UInt64, endIPA: UInt64, inputAddressBits: UInt8,
    leafOnly: Bool, optionalFeatures: ArmOptionalProcessorFeatures,
    usesLPA2RangeBase: Bool = false
  ) {
    self.init(
      startIPA: startIPA, endIPA: endIPA, inputAddressBits: inputAddressBits,
      leafOnly: leafOnly,
      rangeInstructionsAvailable: optionalFeatures.contains(.tlbiRange),
      usesLPA2RangeBase: usesLPA2RangeBase)
  }

  @_semantics("tarwin.context.any")
  public var isFinished: Bool { nextIPA >= endIPA }

  /// Produce the next exact invalidation. The largest encodable range is
  /// selected first. In an LPA2 regime a range start must be 64 KiB aligned;
  /// single-page operations reach that boundary without rounding outside the
  /// request. A final odd page is never folded into a larger over-invalidating
  /// range.
  @_semantics("tarwin.context.any")
  public mutating func nextStep() -> ArmStage2TlbiInvalidationStep? {
    guard !isFinished else { return nil }
    let ipa = nextIPA
    let remainingPages = (endIPA - ipa) >> 14
    let singleOp: ArmStage2TlbiOp = leafOnly ? .ipas2le1is : .ipas2e1is
    let rangeOp: ArmStage2TlbiRangeOp = leafOnly ? .ripas2le1is : .ripas2e1is

    if rangeInstructionsAvailable, remainingPages != 1,
      !usesLPA2RangeBase || ipa & 0xffff == 0
    {
      var scale = 3
      while scale >= 0 {
        let unitPages = UInt64(2) << (UInt64(scale) * 5)
        let units = min(remainingPages / unitPages, 32)
        if units != 0 {
          let num = UInt8(units - 1)
          let unsignedScale = UInt8(scale)
          if let pageCount = armTlbiRangePageCount(scale: unsignedScale, num: num),
            let operand = armStage2TlbiRangeOperand(
              rangeOp, ipa: ipa, inputAddressBits: inputAddressBits,
              scale: unsignedScale, num: num, usesLPA2RangeBase: usesLPA2RangeBase)
          {
            nextIPA = ipa + (pageCount << 14)
            return .range(
              operation: rangeOp, ipa: ipa, pageCount: pageCount,
              scale: unsignedScale, num: num, operand: operand)
          }
        }
        scale -= 1
      }
    }

    guard
      let operand = armStage2TlbiOperand(
        singleOp, ipa: ipa, inputAddressBits: inputAddressBits)
    else { return nil }
    nextIPA = ipa + 16384
    return .single(operation: singleOp, ipa: ipa, operand: operand)
  }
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

  /// Execute one validated FEAT_TLBIRANGE stage-two broadcast invalidation.
  /// The caller must already have proved the feature machine-wide; on a CPU
  /// without it the instruction is undefined, so this entry point deliberately
  /// does not probe or fall back. `usesLPA2RangeBase` is the range-encoding
  /// fact of the VM's stage-two translation regime.
  @_semantics("tarwin.context.any")
  public func armInvalidateStage2Range(
    _ operation: ArmStage2TlbiRangeOp, ipa: UInt64, inputAddressBits: UInt8,
    scale: UInt8, num: UInt8, usesLPA2RangeBase: Bool = false
  ) -> Bool {
    guard let operand = armStage2TlbiRangeOperand(
      operation, ipa: ipa, inputAddressBits: inputAddressBits,
      scale: scale, num: num, usesLPA2RangeBase: usesLPA2RangeBase)
    else { return false }
    return tlbiStage2(UInt64(operation.rawValue), operand) == 1
  }

  /// Execute every remaining step of a fixed-storage stage-two invalidation
  /// plan on this CPU. Each assembly primitive carries the required barrier
  /// pair, so every completed instruction is individually synchronized. A
  /// false return means an implementation rejected an operation after earlier
  /// steps had already become globally visible. The unexecuted step remains at
  /// the front of the plan, so a caller can diagnose or retry it; earlier
  /// invalidation cannot be rolled back, but over-invalidation never violates
  /// memory correctness. VMID selection and guest-physical table-write
  /// ordering remain composition invariants.
  @_semantics("tarwin.context.any")
  public func armInvalidateStage2Plan(_ plan: inout ArmStage2TlbiInvalidationPlan) -> Bool {
    while !plan.isFinished {
      let beforeStep = plan
      guard let step = plan.nextStep() else { return false }
      let completed: Bool
      switch step {
      case let .single(operation, _, operand):
        completed = tlbiStage2(UInt64(operation.rawValue), operand) == 1
      case let .range(operation, _, _, _, _, operand):
        completed = tlbiStage2(UInt64(operation.rawValue), operand) == 1
      }
      guard completed else {
        plan = beforeStep
        return false
      }
    }
    return plan.isFinished
  }
#endif
