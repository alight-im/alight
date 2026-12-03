/// Host VHE value for HCR_EL2. E2H selects the EL2&0 translation regime,
/// TGE routes lower-EL physical exceptions to EL2, and RW requires AArch64
/// state below EL2. Trap controls remain clear: Tarwin is the host and does
/// not emulate, lazily virtualize or forward architectural events to a lower
/// hypervisor. Optional-feature controls (GCS, MTE, pointer authentication
/// key access and extended vector widths) are deliberately not folded into
/// this baseline; composition writes them only from machine-wide evidence.
public let armEL2VHEHypervisorControl: UInt64 =
  (UInt64(1) << 34) | (UInt64(1) << 31) | (UInt64(1) << 27)

/// Construct TTBR1_EL2 for the immutable kernel upper-half root. TTBR1 does
/// not carry an ASID in the EL2&0 host regime; process identity belongs only
/// to TTBR0. CnP remains zero for the same machine-wide-evidence reason as
/// user roots.
@_semantics("tarwin.context.any")
public func armKernelRootTTBR1Value(physicalRoot: UInt64) -> UInt64? {
  guard physicalRoot != 0, physicalRoot & 16383 == 0,
    physicalRoot < UInt64(1) << 48
  else { return nil }
  return physicalRoot
}

/// Complete stage-one translation-control state for the fixed Tarwin EL2&0
/// layout: 48-bit input addresses, 16 KiB granule in both halves, inner-
/// shareable write-back/write-allocate table walks, no hardware dirty state,
/// no top-byte ignore until machine-wide MTE evidence selects the exact
/// data-only tagged-pointer controls, and no LPA2 descriptor reinterpretation.
///
/// `physicalAddressBits` is machine-wide ID evidence. A 52-bit machine is
/// admitted with a 48-bit output-size field because this implementation
/// deliberately rejects FEAT_LPA2 stage-one leaves; frames above 2^48 are
/// therefore outside the kernel physical map. A machine reporting more than
/// 52 bits needs a descriptor model this package does not implement and is
/// unsupported rather than silently truncated.
public struct ArmEL2TranslationConfiguration: Equatable, Sendable {
  public let translationControl: UInt64
  public let translationControl2: UInt64?
  public let memoryAttributes: UInt64
  public let permissionIndirection: UInt64?
  public let userPermissionIndirection: UInt64?
  public let physicalOutputBits: UInt8

  @_semantics("tarwin.context.any")
  public init?(
    physicalAddressBits: UInt8,
    asidBits: UInt8,
    layout: ArmPermissionLayout,
    machineWideFeatures: ArmOptionalProcessorFeatures
  ) {
    guard armASIDWidthValid(asidBits), physicalAddressBits >= 32,
      physicalAddressBits <= 52
    else { return nil }
    let outputBits: UInt8 = physicalAddressBits == 52 ? 48 : physicalAddressBits
    let ips: UInt64
    switch outputBits {
    case 32: ips = 0
    case 36: ips = 1
    case 40: ips = 2
    case 42: ips = 3
    case 44: ips = 4
    case 48: ips = 5
    default: return nil
    }

    let tcr2Implemented = machineWideFeatures.contains(.translationControl2)
    let pieImplemented = machineWideFeatures.contains(.stage1PermissionIndirection)
    let tcr2: UInt64?
    let pir: UInt64?
    let pire0: UInt64?
    switch layout {
    case .direct:
      tcr2 = tcr2Implemented ? 0 : nil
      pir = nil
      pire0 = nil
    case .guarded:
      guard tcr2Implemented, pieImplemented else { return nil }
      tcr2 = 1 << 1  // TCR2_EL2.PIE; POE/E0POE and hardware update extension stay off.
      pir = ArmPermissionLayout.pir
      pire0 = ArmPermissionLayout.pire0
    }

    var tcr = ips << 32
    tcr |= 16  // T0SZ: 64 - 16 = 48 input address bits.
    tcr |= 16 << 16  // T1SZ.
    tcr |= UInt64(1) << 8  // IRGN0: normal WBWA.
    tcr |= UInt64(1) << 10  // ORGN0.
    tcr |= UInt64(3) << 12  // SH0: inner shareable.
    tcr |= UInt64(2) << 14  // TG0: 16 KiB.
    tcr |= UInt64(1) << 24  // IRGN1.
    tcr |= UInt64(1) << 26  // ORGN1.
    tcr |= UInt64(3) << 28  // SH1.
    tcr |= UInt64(1) << 30  // TG1: 16 KiB.
    if asidBits == 16 { tcr |= UInt64(1) << 36 }  // AS: sixteen-bit ASIDs.
    if machineWideFeatures.contains(.mte2) {
      tcr = armMTETranslationControlWrite(current: tcr)
    }

    translationControl = tcr
    translationControl2 = tcr2
    memoryAttributes = machineWideFeatures.contains(.mte2) ? armTaggedCacheMair : armCacheMair
    permissionIndirection = pir
    userPermissionIndirection = pire0
    physicalOutputBits = outputBits
  }

  /// The exact field values that a bootstrap composition may verify after
  /// programming. Reads must compare complete values because reserved or
  /// unknown firmware bits are not ownership state Tarwin can inherit.
  @_semantics("tarwin.context.any")
  public var expectedTCR2WhenImplemented: UInt64? { translationControl2 }
}
