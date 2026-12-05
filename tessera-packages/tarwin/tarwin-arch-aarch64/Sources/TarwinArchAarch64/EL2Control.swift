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
///
/// In the 52-bit format (FEAT_LPA2) a root may lie below 2^52: bits [47:14]
/// stay in place and bits [51:48] of the address go to register bits [5:2].
@_semantics("tarwin.context.any")
public func armKernelRootTTBR1Value(
  physicalRoot: UInt64, format: ArmDescriptorFormat = .bits48
) -> UInt64? {
  guard physicalRoot != 0, physicalRoot & 16383 == 0, physicalRoot < format.physicalLimit
  else { return nil }
  return armRootRegisterAddress(physicalRoot)
}

/// The base-address field of a TTBR for a 16 KiB-aligned root below 2^52:
/// bits [47:14] in place and bits [51:48] in register bits [5:2], which are
/// zero for every root below 2^48.
@_semantics("tarwin.context.any")
func armRootRegisterAddress(_ physicalRoot: UInt64) -> UInt64 {
  physicalRoot & ((1 << 48) - 1) | (physicalRoot >> 48) << 2
}

/// Complete stage-one translation-control state for the fixed Tarwin EL2&0
/// layout: 48-bit input addresses (see `format` for the kernel half under
/// FEAT_LPA2), 16 KiB granule in both halves, inner-shareable
/// write-back/write-allocate table walks, software access and dirty evidence unless
/// machine-wide FEAT_HAFDBS evidence selects the hardware updates (dirty only
/// in the direct permission layout, whose DBM bit is not a permission index),
/// no top-byte ignore until machine-wide MTE evidence selects the exact
/// data-only tagged-pointer controls, and the 48-bit descriptor format unless
/// `format` selects the other.
///
/// `physicalAddressBits` is machine-wide ID evidence. In the 48-bit format a
/// 52-bit machine is admitted with a 48-bit output-size field; frames above
/// 2^48 are then outside the kernel physical map. A machine reporting more
/// than 52 bits needs a descriptor model this package does not implement and
/// is unsupported rather than silently truncated.
///
/// `format: .bits52` is the FEAT_LPA2 regime (Tarwin §13.1, §13.2; decision
/// AA-059), admitted only when every CPU has the feature for stage one with
/// the 16 KiB granule: TCR_EL2.DS is set, so every descriptor of both halves
/// is in the 52-bit format, the output size is the machine's own up to 52
/// bits, the kernel half is 2^52 bytes (T1SZ 12, a root of thirty-two
/// entries) and level one has 64 GiB blocks. The user half stays 2^48 (T0SZ
/// 16). The leaves of this format have no shareability field: SH0 and SH1
/// below give inner shareable to every translation.
public struct ArmEL2TranslationConfiguration: Equatable, Sendable {
  public let format: ArmDescriptorFormat
  /// Input address bits of the kernel half: 48, or 52 in the 52-bit format.
  public let kernelInputBits: UInt8
  public let translationControl: UInt64
  public let translationControl2: UInt64?
  public let memoryAttributes: UInt64
  public let permissionIndirection: UInt64?
  public let userPermissionIndirection: UInt64?
  public let physicalOutputBits: UInt8
  public let hardwareAccessUpdate: Bool
  public let hardwareDirtyUpdate: Bool

  @_semantics("tarwin.context.any")
  public init?(
    physicalAddressBits: UInt8,
    asidBits: UInt8,
    layout: ArmPermissionLayout,
    machineWideFeatures: ArmOptionalProcessorFeatures,
    format: ArmDescriptorFormat = .bits48
  ) {
    guard armASIDWidthValid(asidBits), physicalAddressBits >= 32,
      physicalAddressBits <= 52,
      format == .bits48 || machineWideFeatures.contains(.lpa2Stage1)
    else { return nil }
    let outputBits: UInt8 =
      physicalAddressBits == 52 && format == .bits48 ? 48 : physicalAddressBits
    let ips: UInt64
    switch outputBits {
    case 32: ips = 0
    case 36: ips = 1
    case 40: ips = 2
    case 42: ips = 3
    case 44: ips = 4
    case 48: ips = 5
    case 52: ips = 6
    default: return nil
    }

    // FEAT_HAFDBS dirty-state implementations also implement access-flag
    // update. A machine-wide evidence set with only the first bit is not a
    // partial mode Tarwin may invent; it is malformed admission evidence.
    if machineWideFeatures.contains(.hardwareDirtyState),
      !machineWideFeatures.contains(.hardwareAccessFlag)
    {
      return nil
    }
    let dirtyUpdate =
      layout == .direct && machineWideFeatures.contains(.hardwareDirtyState)
    let tcr2Implemented = machineWideFeatures.contains(.translationControl2)
    let pieImplemented = machineWideFeatures.contains(.stage1PermissionIndirection)
    // Section 25.2's protected-data mechanism is the permission overlay where
    // the machine has FEAT_S1POE: enabling POE costs nothing for ordinary
    // memory because every leaf carries overlay index zero, whose permission
    // the boot programs unrestricted before translation starts, and the
    // nonzero indices start closed for the gated writer to open deliberately.
    // The overlay register does not exist without FEAT_TCR2, so inconsistent
    // hardware that reports one feature without the other simply keeps the
    // overlay off. E0POE remains composition policy: the user overlay gates
    // user-leaf indices, not kernel protected data, and the architecture
    // preserves POR_EL0 as user state whether or not it is enabled.
    let overlayImplemented =
      machineWideFeatures.contains(.stage1PermissionOverlay) && tcr2Implemented
    let overlayBits: UInt64 = overlayImplemented ? ArmPermissionOverlay.translationControlEnable : 0
    let tcr2: UInt64?
    let pir: UInt64?
    let pire0: UInt64?
    switch layout {
    case .direct:
      tcr2 = tcr2Implemented ? overlayBits : nil
      pir = nil
      pire0 = nil
    case .guarded:
      guard tcr2Implemented, pieImplemented else { return nil }
      tcr2 = 1 << 1 | overlayBits  // TCR2_EL2.PIE; E0POE and the update extension stay off.
      pir = ArmPermissionLayout.pir
      pire0 = ArmPermissionLayout.pire0
    }

    var tcr = ips << 32
    tcr |= 16  // T0SZ: 64 - 16 = 48 input address bits.
    // T1SZ: 48 input address bits, or 52 where the format has them.
    tcr |= (format == .bits52 ? 12 : 16) << 16
    if format == .bits52 { tcr |= UInt64(1) << 59 }  // DS: 52-bit descriptors.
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
    tcr = armHardwareAccessFlagUpdateWrite(
      current: tcr, enabled: machineWideFeatures.contains(.hardwareAccessFlag),
      dirtyEnabled: dirtyUpdate)

    translationControl = tcr
    translationControl2 = tcr2
    memoryAttributes = machineWideFeatures.contains(.mte2) ? armTaggedCacheMair : armCacheMair
    permissionIndirection = pir
    userPermissionIndirection = pire0
    physicalOutputBits = outputBits
    hardwareAccessUpdate = machineWideFeatures.contains(.hardwareAccessFlag)
    hardwareDirtyUpdate = dirtyUpdate
    self.format = format
    kernelInputBits = format == .bits52 ? 52 : 48
  }

  /// The exact field values that a bootstrap composition may verify after
  /// programming. Reads must compare complete values because reserved or
  /// unknown firmware bits are not ownership state Tarwin can inherit.
  @_semantics("tarwin.context.any")
  public var expectedTCR2WhenImplemented: UInt64? { translationControl2 }
}
