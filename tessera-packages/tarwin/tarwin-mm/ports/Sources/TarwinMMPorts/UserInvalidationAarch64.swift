#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  import TarwinArchAarch64
  import TarwinMM

  // The invalidation half of a user address space's table memory on aarch64
  // (Tarwin sections 13.1 and 18.3): "TLB invalidation uses broadcast
  // instructions where the architecture has them". The inner-shareable TLBI
  // forms reach every processor and each carries its barriers, so an
  // invalidation issued here is complete on the whole machine when it
  // returns and no processor is interrupted for it.

  /// `TranslationInvalidator` of one address space, named by its ASID.
  public struct ArmUserInvalidator: TranslationInvalidator {
    public let asid: UInt16
    public let asidBits: UInt8
    /// FEAT_TLBIRANGE on every processor.
    public let rangeInstructions: Bool
    /// The stage-one descriptor format of the translation regime. Canonical
    /// range validation and the TLBI operand's address bits depend on it;
    /// a 52-bit regime must never have its invalidations encoded as 48-bit
    /// ones merely because the user address width stays 47 bits.
    public let descriptorFormat: ArmDescriptorFormat
    /// False once an instruction was refused: the address space's cached
    /// translations are then unknown and it must not run further.
    public private(set) var intact = true

    /// Refuses an ASID the machine's width cannot hold.
    public init?(
      asid: UInt16, asidBits: UInt8, machineWideFeatures: ArmOptionalProcessorFeatures,
      descriptorFormat: ArmDescriptorFormat = .bits48
    ) {
      guard armASIDWidthValid(asidBits), armASIDValid(asid, bits: asidBits) else { return nil }
      self.asid = asid
      self.asidBits = asidBits
      rangeInstructions = machineWideFeatures.contains(.tlbiRange)
      self.descriptorFormat = descriptorFormat
    }

    /// Every page of the range, with the last-level form when no table
    /// entry changed. A range that would take more instructions than one
    /// edit may issue (`armLiveEditMaximumInvalidations`), or that the
    /// instructions cannot name, drops the whole address space instead:
    /// more than was asked, never less.
    public mutating func invalidate(base: UInt64, size: UInt64, tables: Bool) {
      guard size != 0 else { return }
      let (end, overflow) = base.addingReportingOverflow(size)
      let pages = size >> 14
      let instructions = rangeInstructions ? max(pages >> 21, 1) : pages
      if !overflow, instructions <= armLiveEditMaximumInvalidations,
        var plan = ArmTlbiInvalidationPlan(
          startVA: base, endVA: end, asid: asid, asidBits: asidBits, leafOnly: !tables,
          rangeInstructionsAvailable: rangeInstructions, format: descriptorFormat),
        armInvalidateStage1Plan(&plan)
      {
        return
      }
      if !armInvalidateStage1(
        .aside1is, va: 0, asid: asid, asidBits: asidBits, format: descriptorFormat)
      { intact = false }
    }
  }
#endif
