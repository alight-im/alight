import KCore

/// TLBI operation selection for stage-1 EL1&0 invalidation at EL2. Leaf-exact
/// forms end in ALLE/VALE; the IS forms are the inner-shareable broadcasts the
/// composition uses when more than one CPU may hold the translation. The
/// instruction encoding and DSB/ISB ordering belong to the executing
/// assembler; cross-core shootdown coordination is composition work, never
/// implied by constructing an operand.
public enum ArmTlbiOp: UInt8, Equatable, Sendable {
  /// One page, all levels: TLB entries caching any level of the walk.
  case vae1is = 1
  /// One page, leaf level only — exact when a single leaf attribute changed.
  case vale1is = 2
  /// Every translation of one ASID.
  case aside1is = 3
  /// Everything: only when no narrower form is exact.
  case vmalle1is = 4
  /// One page in every ASID, all levels. Kernel-half translations are global,
  /// so an ASID-tagged form would not name them exactly.
  case vaae1is = 7
  /// One page in every ASID, leaf level only.
  case vaale1is = 8
}

/// Width-validated stage-one operand construction. `armTlbiOperand` is the
/// architectural field encoder and intentionally has no machine-width input;
/// composition must use this wrapper so an eight-bit-ASID machine can never
/// publish nonzero reserved upper ASID bits. Sixteen-bit machines accept the
/// full UInt16 ASID space.
@_semantics("tarwin.context.any")
public func armTlbiOperandForASIDWidth(
  _ op: ArmTlbiOp, va: UInt64, asid: UInt16, asidBits: UInt8,
  format: ArmDescriptorFormat = .bits48
) -> UInt64? {
  guard armASIDWidthValid(asidBits), armASIDValid(asid, bits: asidBits) else { return nil }
  return armTlbiOperand(op, va: va, asid: asid, format: format)
}

/// Range forms of the same stage-one invalidation operations. They are
/// optional FEAT_TLBIRANGE instructions; use requires the machine-wide
/// `ArmOptionalProcessorFeatures.tlbiRange` intersection. The numeric values
/// are the assembly primitive's operation selectors and deliberately do not
/// collide with the single-page forms above.
public enum ArmTlbiRangeOp: UInt8, Equatable, Sendable {
  /// A contiguous range, all levels of the walk.
  case rvae1is = 5
  /// A contiguous range, leaf level only.
  case rvale1is = 6
  /// A contiguous range in every ASID, all levels of the walk.
  case rvaae1is = 9
  /// A contiguous range in every ASID, leaf level only.
  case rvaale1is = 10
}

/// True when `va` is a canonical address of Tarwin's fixed 48-bit non-LPA2
/// stage-one input halves. Lower-half addresses have bits [63:48] zero;
/// upper-half TTBR1 addresses have them all one. The architected TLBI field
/// sign-extends bit 55, so a canonical high-half encoding is required for
/// kernel direct-map invalidation and the noncanonical hole must fail closed.
@_semantics("tarwin.context.any")
public func armStage1NonLPA2CanonicalAddress(_ va: UInt64) -> Bool {
  let lowMask = (UInt64(1) << 48) - 1
  let high = va & ~lowMask
  return high == 0 || high == ~lowMask
}

/// True when `va` is an input address of the regime `format` selects. The
/// lower half is 48 bits in both (TTBR0, T0SZ 16). The upper half is 48 bits
/// in the 48-bit format and 52 bits under FEAT_LPA2 (T1SZ 12, Tarwin §13.1):
/// bits [63:52] all one.
@_semantics("tarwin.context.any")
public func armStage1CanonicalAddress(_ va: UInt64, format: ArmDescriptorFormat) -> Bool {
  switch format {
  case .bits48: return armStage1NonLPA2CanonicalAddress(va)
  case .bits52: return va >> 48 == 0 || va >> 52 == 0xfff
  }
}

/// TLBI register operand: ASID in bits [63:48], VA[55:12] in bits [43:0].
/// TTL stays zero — a level hint is an optimization, never correctness.
/// vmalle1is carries no operand at all. The input address is the canonical
/// non-LPA2 form above; high bits outside the architectural field are not
/// simply shifted into the ASID field.
@_semantics("tarwin.context.any")
public func armTlbiOperand(
  _ op: ArmTlbiOp, va: UInt64, asid: UInt16, format: ArmDescriptorFormat = .bits48
) -> UInt64? {
  switch op {
  case .vmalle1is:
    return va == 0 && asid == 0 ? 0 : nil
  case .aside1is:
    guard va == 0 else { return nil }
    return UInt64(asid) << 48
  case .vae1is, .vale1is:
    // The field holds VA[55:12], which covers both input sizes.
    guard armStage1CanonicalAddress(va, format: format), va & 16383 == 0 else { return nil }
    return (UInt64(asid) << 48) | ((va >> 12) & ((UInt64(1) << 44) - 1))
  case .vaae1is, .vaale1is:
    // VAA operations match every ASID. Their operand's ASID field is zero:
    // accepting a nonzero field would make the same architectural operation
    // depend on a bit the architecture does not use.
    guard asid == 0, armStage1CanonicalAddress(va, format: format), va & 16383 == 0
    else { return nil }
    return (va >> 12) & ((UInt64(1) << 44) - 1)
  }
}

/// True when the nonempty half-open interval `[start, end)` lies entirely in
/// one canonical stage-one input half. `end` is the ordinary UInt64 exclusive
/// bound; zero therefore means 2^64 and is valid only as the end of the upper
/// half. Crossing the noncanonical hole or wrapping into the lower half is
/// never a contiguous translation range and fails closed.
@_semantics("tarwin.context.any")
public func armStage1CanonicalRange(start: UInt64, end: UInt64, format: ArmDescriptorFormat) -> Bool {
  // TTBR0 stays a 48-bit user input in both formats; only TTBR1 widens to
  // 52 bits under FEAT_LPA2.
  let lowerHalfSize = UInt64(1) << 48
  let upperHalfSize: UInt64 = format == .bits48 ? UInt64(1) << 48 : UInt64(1) << 52
  let upperBase = UInt64(0) &- upperHalfSize
  guard end &- start != 0,
    armStage1CanonicalAddress(start, format: format),
    armStage1CanonicalAddress(end &- 1, format: format)
  else { return false }
  if start < lowerHalfSize {
    return end != 0 && end <= lowerHalfSize && start < end
  }
  return start >= upperBase && (end == 0 || end > start)
}

/// Number of 16 KiB pages covered by one range-TLBI encoding. SCALE selects
/// a power-of-two pair-of-pages unit and NUM selects one through 32 of those
/// units, so every range instruction covers an even number of pages.
@_semantics("tarwin.context.any")
public func armTlbiRangePageCount(scale: UInt8, num: UInt8) -> UInt64? {
  guard scale <= 3, num <= 31 else { return nil }
  return (UInt64(num) + 1) << (UInt64(scale) * 5 + 1)
}

/// FEAT_TLBIRANGE register operand for Tarwin's 16 KiB stage-one translation
/// regimes. The fields are ASID[63:48], TG=2[47:46],
/// SCALE[45:44], NUM[43:39], TTL=0[38:37] and BADDR[36:0]. TTL zero is the
/// architected no-level-hint form, matching the single-page operations.
/// BADDR is the 16 KiB page number in the 48-bit format. Under FEAT_LPA2
/// (TCR_ELx.DS set) the field is bits [52:16] of the address whatever the
/// granule, so the range must start on a 64 KiB boundary: an operand for any
/// other start is refused, and the plan below reaches the boundary with
/// single-page instructions.
@_semantics("tarwin.context.any")
public func armTlbiRangeOperand(
  _ op: ArmTlbiRangeOp, va: UInt64, asid: UInt16, asidBits: UInt8,
  scale: UInt8, num: UInt8, format: ArmDescriptorFormat = .bits48
) -> UInt64? {
  // The instruction-op distinction does not change the BADDR encoding, but
  // VAA forms have a zero-ASID validation rule. Keeping the operation typed
  // here prevents a caller from accidentally publishing a range operand
  // through the single-page assembly selector.
  guard armASIDWidthValid(asidBits), armASIDValid(asid, bits: asidBits),
    let pageCount = armTlbiRangePageCount(scale: scale, num: num),
    va & 16383 == 0
  else { return nil }
  // VAA range operations match every ASID and carry a zero ASID field. Their
  // input range must still lie in exactly one canonical stage-one half; BADDR
  // truncates to the architectural field, whose top sign bit distinguishes
  // the upper half rather than aliasing it onto user addresses.
  let allASIDs = op == .rvaae1is || op == .rvaale1is
  let byteCount = pageCount << 14
  guard !allASIDs || asid == 0,
    armStage1CanonicalRange(start: va, end: va &+ byteCount, format: format)
  else { return nil }
  let baseAddress: UInt64
  switch format {
  case .bits48: baseAddress = va >> 14
  case .bits52:
    guard va & 0xffff == 0 else { return nil }
    baseAddress = va >> 16
  }
  // BADDR is exactly the low 37 bits of this shifted base. Canonicality
  // proved above that bit 36 is the half's sign bit and that every higher
  // bit is its extension, so the truncation cannot alias upper-half kernel
  // addresses onto lower-half user addresses.
  let encodedBase = baseAddress & ((UInt64(1) << 37) - 1)
  return UInt64(asid) << 48
    | UInt64(2) << 46
    | UInt64(scale) << 44
    | UInt64(num) << 39
    | encodedBase
}

/// One bounded step in a multi-instruction invalidation plan. Range
/// instructions cover even page counts only; a final odd page therefore uses
/// the exact single-page form rather than invalidating one extra page.
public enum ArmTlbiInvalidationStep: Equatable, Sendable {
  case single(operation: ArmTlbiOp, virtualAddress: UInt64, operand: UInt64)
  case range(
    operation: ArmTlbiRangeOp, virtualAddress: UInt64, pageCount: UInt64,
    scale: UInt8, num: UInt8, operand: UInt64)
}

/// Fixed-storage iterative decomposition of a contiguous canonical stage-one
/// range into exact broadcast invalidations. The plan never allocates and
/// never rounds outside the requested `[startVA, endVA)` interval. Lower-half
/// ranges use the ASID forms; upper-half ranges use the all-ASID forms because
/// Tarwin's kernel translations are global. It is a local construction only:
/// the memory-management composition still owns shootdown membership and
/// ordering around page-table writes. Feature evidence selects the optional
/// range encoding or the mandatory single-page fallback; neither form ever
/// rounds outside the requested interval.
public struct ArmTlbiInvalidationPlan: Sendable {
  public private(set) var nextVirtualAddress: UInt64
  public let endVirtualAddress: UInt64
  public let asid: UInt16
  public let asidBits: UInt8
  public let leafOnly: Bool
  public let rangeInstructionsAvailable: Bool
  public let format: ArmDescriptorFormat
  /// Whether the steps are VAA/RVAA operations matching every ASID. This is
  /// derived from the canonical half rather than trusted as independent input.
  public let usesAllASIDs: Bool

  @_semantics("tarwin.context.any")
  public init?(
    startVA: UInt64, endVA: UInt64, asid: UInt16, asidBits: UInt8,
    leafOnly: Bool, rangeInstructionsAvailable: Bool, format: ArmDescriptorFormat = .bits48
  ) {
    let upperHalfSize: UInt64 = format == .bits48 ? UInt64(1) << 48 : UInt64(1) << 52
    let upperBase = UInt64(0) &- upperHalfSize
    let upperHalf = startVA >= upperBase
    guard startVA & 16383 == 0, endVA & 16383 == 0,
      armStage1CanonicalRange(start: startVA, end: endVA, format: format),
      armASIDWidthValid(asidBits), armASIDValid(asid, bits: asidBits),
      !upperHalf || asid == 0
    else { return nil }
    nextVirtualAddress = startVA
    self.endVirtualAddress = endVA
    self.asid = asid
    self.asidBits = asidBits
    self.leafOnly = leafOnly
    self.rangeInstructionsAvailable = rangeInstructionsAvailable
    self.format = format
    usesAllASIDs = upperHalf
  }

  /// Construct the plan directly from machine-wide optional-feature evidence.
  /// This is the preferred spelling because FEAT_TLBIRANGE is optional: on a
  /// CPU set whose intersection lacks it, every step uses the architecturally
  /// mandatory single-page inner-shareable broadcast rather than emitting an
  /// undefined range instruction.
  @_semantics("tarwin.context.any")
  public init?(
    startVA: UInt64, endVA: UInt64, asid: UInt16, asidBits: UInt8,
    leafOnly: Bool, optionalFeatures: ArmOptionalProcessorFeatures,
    format: ArmDescriptorFormat = .bits48
  ) {
    self.init(
      startVA: startVA, endVA: endVA, asid: asid, asidBits: asidBits,
      leafOnly: leafOnly,
      rangeInstructionsAvailable: optionalFeatures.contains(.tlbiRange), format: format)
  }

  @_semantics("tarwin.context.any")
  public var isFinished: Bool { nextVirtualAddress == endVirtualAddress }

  /// Produce the next exact invalidation. The largest encodable aligned-free
  /// range is selected first; the architectural encoding does not require the
  /// range start to be aligned to its length. Under FEAT_LPA2 a range starts
  /// on a 64 KiB boundary, so up to three single pages come first. A final
  /// odd page is never folded into a larger over-invalidating range.
  @_semantics("tarwin.context.any")
  public mutating func nextStep() -> ArmTlbiInvalidationStep? {
    guard !isFinished else { return nil }
    let va = nextVirtualAddress
    let remainingPages = (endVirtualAddress &- va) >> 14
    let singleOp: ArmTlbiOp = switch (usesAllASIDs, leafOnly) {
    case (true, true): .vaale1is
    case (true, false): .vaae1is
    case (false, true): .vale1is
    case (false, false): .vae1is
    }
    let rangeOp: ArmTlbiRangeOp = switch (usesAllASIDs, leafOnly) {
    case (true, true): .rvaale1is
    case (true, false): .rvaae1is
    case (false, true): .rvale1is
    case (false, false): .rvae1is
    }

    if rangeInstructionsAvailable, remainingPages != 1,
      format == .bits48 || va & 0xffff == 0
    {
      var scale = 3
      while scale >= 0 {
        let unitPages = UInt64(2) << (UInt64(scale) * 5)
        let units = min(remainingPages / unitPages, 32)
        if units != 0 {
          let num = UInt8(units - 1)
          let unsignedScale = UInt8(scale)
          if let pageCount = armTlbiRangePageCount(scale: unsignedScale, num: num),
            let operand = armTlbiRangeOperand(
              rangeOp, va: va, asid: asid, asidBits: asidBits,
              scale: unsignedScale, num: num, format: format)
          {
            nextVirtualAddress = va &+ (pageCount << 14)
            return .range(
              operation: rangeOp, virtualAddress: va, pageCount: pageCount,
              scale: unsignedScale, num: num, operand: operand)
          }
        }
        scale -= 1
      }
    }

    guard
      let operand = armTlbiOperandForASIDWidth(
        singleOp, va: va, asid: asid, asidBits: asidBits, format: format)
    else { return nil }
    nextVirtualAddress = va &+ 16384
    return .single(operation: singleOp, virtualAddress: va, operand: operand)
  }
}

/// Generation-driven selective invalidation for one published user leaf.
/// Nothing is invalidated while the object's generation is unchanged — the
/// published attribute is still the live one. Once the generation moves, a
/// leaf whose encoding no longer matches the current policy is stale and the
/// answer is the leaf-exact operand; a leaf that still matches was never
/// published with a wrong attribute and must not be invalidated spuriously.
/// nil means no invalidation is required.
@_semantics("tarwin.context.any")
public func armStaleLeafInvalidation(
  leaf: UInt64, va: UInt64, asid: UInt16, cachePolicy: MemoryCachePolicy,
  publishedGeneration: UInt64, currentGeneration: UInt64
) -> (ArmTlbiOp, UInt64)? {
  guard publishedGeneration != currentGeneration,
    !armUserLeafMatchesCachePolicy(leaf, cachePolicy: cachePolicy),
    let operand = armTlbiOperand(.vale1is, va: va, asid: asid)
  else { return nil }
  return (.vale1is, operand)
}
