/// Stage-two translation-control and VMID publication for an AArch64 guest.
///
/// Tarwin's stage-two tables use the 16 KiB granule. With that granule the
/// architectural stage-two walk starts at level 3, 2 or 1; it never starts at
/// level 0. The initial lookup may concatenate as many as sixteen contiguous
/// table pages, so input widths 25 through 51 bits are exactly representable
/// in the concatenating walk geometry Tarwin selects.
/// Widths above 48 additionally belong to the LPA2/DS translation regime. The
/// composition chooses the width from its VM contract rather than silently
/// truncating a guest-physical address.
///
/// This file owns only architectural encodings and the CPU registers VTCR_EL2
/// and VTTBR_EL2. Table construction, VMID lifetime, vCPU quiescence, HCR_EL2
/// VM-entry ordering and invalidation after table edits remain hypervisor
/// composition. In particular publishing these registers does not make VMID
/// reuse safe: reuse requires the composition's all-CPU invalidation proof.
public enum ArmStage2Granule {
  /// Tarwin's mandatory stage-two translation granule.
  public static let pageSize: UInt64 = 16384
  /// Log2 of that granule.
  public static let pageShift: UInt8 = 14
  /// Descriptor index bits resolved by each full 16 KiB table level.
  public static let levelBits: UInt8 = 11
  /// First representable stage-two input width, fixed by the TxSZ encoding.
  public static let minimumInputAddressBits: UInt8 = 25
  /// Widest input width reachable with a level-1 start and the architectural
  /// maximum of sixteen concatenated initial tables in the 16 KiB granule.
  public static let maximumInputAddressBits: UInt8 = 51

  /// Whether `bits` is an input width this boundary represents exactly.
  @_semantics("tarwin.context.any")
  public static func inputAddressBitsValid(_ bits: UInt8) -> Bool {
    bits >= minimumInputAddressBits && bits <= maximumInputAddressBits
  }
}

/// Exact walk geometry of one 16 KiB-granule stage-two input width.
public struct ArmStage2TranslationGeometry: Equatable, Sendable {
  /// Input address width in bits: IPA[input-1:0] is translatable.
  public let inputAddressBits: UInt8
  /// Number of walk levels including the final level-three table.
  public let levelCount: UInt8
  /// Architecturally numbered first lookup level in Tarwin's regime: 2 or 1.
  public let startLevel: UInt8
  /// Index bits used at the first lookup level. Later levels use eleven.
  public let rootIndexBits: UInt8
  /// Byte size and required base alignment of the initial lookup as the
  /// architecture sizes it. Values above one page are a contiguous power-of-
  /// two concatenation of as many as sixteen 16 KiB table pages. Backing may
  /// be a whole pinned frame even when a small input width makes the initial
  /// lookup smaller.
  public let rootTableBytes: UInt64
  /// One past the highest input address.
  public let inputLimit: UInt64

  @_semantics("tarwin.context.any")
  public init?(inputAddressBits: UInt8) {
    guard ArmStage2Granule.inputAddressBitsValid(inputAddressBits) else { return nil }
    self.inputAddressBits = inputAddressBits
    // Stage two permits up to sixteen concatenated initial tables, resolving
    // four bits beyond one full root table. Match the reference geometry by
    // selecting the level count for input-4, then let the architectural root
    // width absorb those concatenation bits. Tarwin never selects a one-level
    // walk: its stage-two regime starts at level 2 or 1 so a level-two block
    // can remain one host/hypervisor huge page. Small input widths therefore
    // have a tiny architecturally sized root even though backing is pinned in
    // whole frames.
    let concatenatedInput = inputAddressBits - 4
    let referenceLevels: UInt8 = concatenatedInput <= 25 ? 1 : concatenatedInput <= 36 ? 2 : 3
    let levels = max(UInt8(2), referenceLevels)
    levelCount = levels
    startLevel = 4 - levels
    let firstIndexBits = inputAddressBits - ArmStage2Granule.pageShift
      - ArmStage2Granule.levelBits * (levels - 1)
    rootIndexBits = firstIndexBits
    rootTableBytes = UInt64(1) << UInt64(firstIndexBits + 3)
    inputLimit = UInt64(1) << UInt64(inputAddressBits)
  }

  /// Entries in the architectural initial table across any concatenation.
  @_semantics("tarwin.context.any")
  public var rootEntryCount: UInt64 { UInt64(1) << UInt64(rootIndexBits) }

  /// Number of contiguous 16 KiB table pages in the initial lookup. A small
  /// architectural table still occupies at most one backing page.
  @_semantics("tarwin.context.any")
  public var rootConcatenatedTableCount: UInt64 {
    rootTableBytes <= 16384 ? 1 : rootTableBytes / 16384
  }

  /// The index of `ipa` at architecturally numbered `level` in this walk.
  /// Returns `nil` for an address outside the input width, a level before
  /// the walk's start, or a level after level three. The root level uses the
  /// width-dependent smaller index; every lower level uses all eleven bits.
  @_semantics("tarwin.context.any")
  public func walkIndex(ipa: UInt64, level: UInt8) -> UInt64? {
    guard ipa < inputLimit, level >= startLevel, level <= 3 else { return nil }
    let shift = UInt64(ArmStage2Granule.pageShift)
      + UInt64(3 - level) * UInt64(ArmStage2Granule.levelBits)
    let bits = level == startLevel ? rootIndexBits : ArmStage2Granule.levelBits
    return (ipa >> shift) & ((UInt64(1) << UInt64(bits)) - 1)
  }
}

/// The stage-two descriptor regime selected by VTCR_EL2.DS. This is not a
/// stage-one TCR_ELx property; reusing that type would let composition pass
/// unrelated translation-regime evidence across a privilege boundary.
public enum ArmStage2DescriptorFormat: UInt8, Equatable, Sendable {
  /// VTCR_EL2.DS clear: output addresses below 2^48.
  case bits48
  /// VTCR_EL2.DS set with machine-wide stage-two FEAT_LPA2 evidence: output
  /// addresses below 2^52 and input widths through the 16 KiB architectural
  /// concatenation limit.
  case bits52

  /// One past the largest output address a stage-two descriptor can hold.
  @_semantics("tarwin.context.any")
  public var physicalLimit: UInt64 { self == .bits52 ? 1 << 52 : 1 << 48 }
}

/// Stage-two output address widths representable in VTCR_EL2.PS. They use
/// the same architectural encoding as ID_AA64MMFR0_EL1.PARange.
@_semantics("tarwin.context.any")
public func armStage2OutputAddressBitsValid(_ bits: UInt8) -> Bool {
  switch bits {
  case 32, 36, 40, 42, 44, 48, 52: return true
  default: return false
  }
}

@_semantics("tarwin.context.any")
private func armStage2PhysicalSizeEncoding(_ bits: UInt8) -> UInt64? {
  switch bits {
  case 32: return 0
  case 36: return 1
  case 40: return 2
  case 42: return 3
  case 44: return 4
  case 48: return 5
  case 52: return 6
  default: return nil
  }
}

/// A complete Tarwin-produced VTCR_EL2 value and its architectural meaning.
/// The value fixes inner-shareable write-back/write-allocate table walks,
/// the 16 KiB granule, nonsecure stage-two operation and no hardware use of
/// descriptor high bits. Stage-two permission indirection and overlay are
/// explicit machine-evidenced controls rather than inherited accidental state.
public struct ArmStage2TranslationControl: Equatable, Sendable {
  public let rawValue: UInt64
  public let inputAddressBits: UInt8
  public let outputAddressBits: UInt8
  public let vmidBits: UInt8
  public let format: ArmStage2DescriptorFormat
  public let hardwareAccessFlag: Bool
  public let hardwareDirtyState: Bool
  /// FEAT_HDBSS dirty-state tracking-structure use. This is independent
  /// architectural evidence from descriptor DBM updates.
  public let hardwareDirtyTrackingStructure: Bool
  /// FEAT_S2PIE base-permission indirection. When true the direct HAP/DBM/XN
  /// leaf positions instead carry the scattered PIIndex.
  public let permissionIndirection: Bool
  /// FEAT_S2POE permission overlay. When true leaf bits [62:59] name the
  /// S2POR_EL1 entry that masks the indirect base permission. Tarwin admits
  /// overlay only with indirection rather than silently ignoring the mask on
  /// a direct-permission leaf.
  public let permissionOverlay: Bool
  public let geometry: ArmStage2TranslationGeometry

  /// Construct exact VTCR_EL2 evidence. `outputAddressBits` is the stage-two
  /// output size the hypervisor selected after applying the machine's
  /// PARange ceiling; it may be narrower than the machine but never wider
  /// than the descriptor format. A 52-bit output requires `.bits52`, which
  /// in turn requires machine-wide FEAT_LPA2 stage-two evidence. Sixteen-bit
  /// VMIDs require exact FEAT_VMID16 evidence. Hardware dirty state requires
  /// hardware access-flag update architecturally and in feature evidence.
  /// HDBSS is effective only together with both hardware access and dirty
  /// updates, so Tarwin never publishes an architecturally inert control.
  @_semantics("tarwin.context.any")
  public init?(
    inputAddressBits: UInt8,
    outputAddressBits: UInt8,
    vmidBits: UInt8,
    format: ArmStage2DescriptorFormat,
    hardwareAccessFlag: Bool,
    hardwareDirtyState: Bool,
    hardwareDirtyTrackingStructure: Bool = false,
    permissionIndirection: Bool = false,
    permissionOverlay: Bool = false,
    optionalFeatures: ArmOptionalProcessorFeatures
  ) {
    guard let geometry = ArmStage2TranslationGeometry(inputAddressBits: inputAddressBits),
      armStage2OutputAddressBitsValid(outputAddressBits),
      outputAddressBits <= (format == .bits52 ? 52 : 48),
      inputAddressBits <= (format == .bits52 ? 51 : 48),
      vmidBits == 8 || vmidBits == 16,
      vmidBits == 8 || optionalFeatures.contains(.vmid16),
      format == .bits48 || optionalFeatures.contains(.lpa2Stage2),
      !hardwareAccessFlag || optionalFeatures.contains(.hardwareAccessFlag),
      !hardwareDirtyState || optionalFeatures.contains(.hardwareDirtyState),
      !hardwareDirtyState || hardwareAccessFlag,
      !hardwareDirtyTrackingStructure
        || (hardwareAccessFlag && hardwareDirtyState
          && optionalFeatures.contains(.hardwareDirtyBitmap)),
      !permissionIndirection || optionalFeatures.contains(.stage2PermissionIndirection),
      !permissionOverlay
        || (permissionIndirection && optionalFeatures.contains(.stage2PermissionOverlay)),
      let ps = armStage2PhysicalSizeEncoding(outputAddressBits)
    else { return nil }

    self.inputAddressBits = inputAddressBits
    self.outputAddressBits = outputAddressBits
    self.vmidBits = vmidBits
    self.format = format
    self.hardwareAccessFlag = hardwareAccessFlag
    self.hardwareDirtyState = hardwareDirtyState
    self.hardwareDirtyTrackingStructure = hardwareDirtyTrackingStructure
    self.permissionIndirection = permissionIndirection
    self.permissionOverlay = permissionOverlay
    self.geometry = geometry

    let t0sz = UInt64(64 - inputAddressBits)
    let sl0 = UInt64(geometry.levelCount - 1)
    rawValue = (UInt64(1) << 31)
      | t0sz
      | sl0 << 6
      | UInt64(1) << 8  // IRGN0: write-back/write-allocate
      | UInt64(1) << 10  // ORGN0: write-back/write-allocate
      | UInt64(3) << 12  // SH0: inner shareable
      | UInt64(2) << 14  // TG0: 16 KiB
      | ps << 16
      | (vmidBits == 16 ? UInt64(1) << 19 : 0)
      | (hardwareAccessFlag ? UInt64(1) << 21 : 0)
      | (hardwareDirtyState ? UInt64(1) << 22 : 0)
      | (format == .bits52 ? UInt64(1) << 32 : 0)
      | (permissionIndirection ? UInt64(1) << 36 : 0)
      | (permissionOverlay ? UInt64(1) << 37 : 0)
      | (hardwareDirtyTrackingStructure ? armStage2HDBSSControlBit : 0)
  }

  /// Decode a VTCR_EL2 value accepted as Tarwin-produced stage-two control.
  /// Nonzero bits belonging to mechanisms this package does not produce make
  /// the value malformed rather than silently ignored machine policy. The
  /// result does not prove implementation support: use the validating
  /// initializer or compare its fields against machine-wide feature evidence.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    let t0sz = rawValue & 0x3f
    guard t0sz <= 39 else { return nil }
    let input = UInt8(64 - t0sz)
    guard let geometry = ArmStage2TranslationGeometry(inputAddressBits: input),
      UInt8((rawValue >> 6) & 3) == geometry.levelCount - 1,
      rawValue & (UInt64(1) << 31) != 0,
      (rawValue >> 8) & 3 == 1,
      (rawValue >> 10) & 3 == 1,
      (rawValue >> 12) & 3 == 3,
      (rawValue >> 14) & 3 == 2,
      let output = armStage2OutputBits(fromPSEncoding: (rawValue >> 16) & 7)
    else { return nil }

    // Produced bits are T0SZ, SL0, IRGN0/ORGN0/SH0/TG0/PS, VS, HA, HD,
    // DS, S2PIE, S2POE, HDBSS and the RES1 bit. Every other bit is reserved
    // or belongs to an optional mechanism this architecture boundary
    // deliberately does not infer from nonzero machine state.
    let produced = UInt64(0x3f)
      | UInt64(3) << 6
      | UInt64(0xff) << 8
      | UInt64(7) << 16
      | UInt64(1) << 19
      | UInt64(3) << 21
      | UInt64(1) << 31
      | UInt64(1) << 32
      | UInt64(3) << 36
      | armStage2HDBSSControlBit
    guard rawValue & ~produced == 0 else { return nil }

    let access = rawValue & (UInt64(1) << 21) != 0
    let dirty = rawValue & (UInt64(1) << 22) != 0
    let tracking = rawValue & armStage2HDBSSControlBit != 0
    guard !dirty || access,
      !tracking || (access && dirty)
    else { return nil }
    let format: ArmStage2DescriptorFormat = rawValue & (UInt64(1) << 32) != 0 ? .bits52 : .bits48
    guard output <= (format == .bits52 ? 52 : 48),
      input <= (format == .bits52 ? 51 : 48),
      rawValue & (UInt64(1) << 37) == 0 || rawValue & (UInt64(1) << 36) != 0
    else { return nil }

    self.rawValue = rawValue
    inputAddressBits = input
    outputAddressBits = output
    vmidBits = rawValue & (UInt64(1) << 19) != 0 ? 16 : 8
    self.format = format
    hardwareAccessFlag = access
    hardwareDirtyState = dirty
    hardwareDirtyTrackingStructure = tracking
    permissionIndirection = rawValue & (UInt64(1) << 36) != 0
    permissionOverlay = rawValue & (UInt64(1) << 37) != 0
    self.geometry = geometry
  }
}

@_semantics("tarwin.context.any")
private func armStage2OutputBits(fromPSEncoding encoding: UInt64) -> UInt8? {
  switch encoding {
  case 0: return 32
  case 1: return 36
  case 2: return 40
  case 3: return 42
  case 4: return 44
  case 5: return 48
  case 6: return 52
  default: return nil
  }
}

/// Validate one VMID for the machine width selected in VTCR_EL2. VMID zero
/// is architecturally valid; the hypervisor may reserve it by policy, but no
/// architectural rule makes it malformed.
@_semantics("tarwin.context.any")
public func armStage2VMIDValid(_ vmid: UInt16, bits: UInt8) -> Bool {
  (bits == 8 || bits == 16) && UInt32(vmid) < (UInt32(1) << bits)
}

/// Construct the exact VTTBR_EL2 for a root and VMID under `control`.
/// Bits [63:48] carry the VMID selected by VTCR.VS, bit zero (CnP) remains
/// clear because common-not-private stage-two translations need separate
/// machine and shootdown evidence, and BADDR carries the root identity-
/// positioned. The root must satisfy the width-dependent initial-table
/// alignment and lie entirely below the control's output-address limit.
@_semantics("tarwin.context.any")
public func armStage2VTTBRValue(
  physicalRoot: UInt64, vmid: UInt16, control: ArmStage2TranslationControl
) -> UInt64? {
  let alignment = control.geometry.rootTableBytes
  let outputLimit = UInt64(1) << UInt64(control.outputAddressBits)
  guard armStage2VMIDValid(vmid, bits: control.vmidBits),
    physicalRoot & (alignment - 1) == 0,
    physicalRoot < outputLimit,
    control.geometry.rootTableBytes <= outputLimit - physicalRoot
  else { return nil }
  return physicalRoot | UInt64(vmid) << 48
}

/// Decode the VMID and root of a VTTBR_EL2 accepted under `control`. CnP or
/// low address bits outside the aligned BADDR are malformed, never ignored.
@_semantics("tarwin.context.any")
public func armStage2VTTBRDecode(
  _ value: UInt64, control: ArmStage2TranslationControl
) -> (physicalRoot: UInt64, vmid: UInt16)? {
  guard value & 1 == 0 else { return nil }
  let vmid = UInt16(truncatingIfNeeded: value >> 48)
  guard armStage2VMIDValid(vmid, bits: control.vmidBits) else { return nil }
  let mask = control.outputAddressBits == 52 ? (UInt64(1) << 52) - 1 : (UInt64(1) << 48) - 1
  let root = value & mask & ~(control.geometry.rootTableBytes - 1)
  guard armStage2VTTBRValue(physicalRoot: root, vmid: vmid, control: control) == value
  else { return nil }
  return (root, vmid)
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_read_vtcr")
  @_semantics("tarwin.context.any")
  private func readVTCR() -> UInt64
  @_extern(c, "tarwin_aarch64_write_vtcr")
  @_semantics("tarwin.context.any")
  private func writeVTCR(_ value: UInt64)
  @_extern(c, "tarwin_aarch64_read_vttbr")
  @_semantics("tarwin.context.any")
  private func readVTTBR() -> UInt64
  @_extern(c, "tarwin_aarch64_write_vttbr")
  @_semantics("tarwin.context.any")
  private func writeVTTBR(_ value: UInt64)

  /// Current raw VTCR_EL2/VTTBR_EL2 machine state. These reads are evidence
  /// only; decoding through `ArmStage2TranslationControl(rawValue:)` is what
  /// distinguishes a Tarwin-produced control value from foreign or reserved
  /// machine state.
  @_semantics("tarwin.context.any")
  public func armReadStage2TranslationControlRaw() -> UInt64 { readVTCR() }
  @_semantics("tarwin.context.any")
  public func armReadStage2RootRaw() -> UInt64 { readVTTBR() }

  // Internal raw writes are used only by the guest-shootdown implementation
  // for a quiesced CPU's save/install/restore sequence. They are not public
  // publication machinery: foreign or transitional values are exactly the
  // states that sequence may have to restore.
  @_semantics("tarwin.context.any")
  func armWriteStage2TranslationControlRawForContextSwitch(_ value: UInt64) {
    writeVTCR(value)
  }
  @_semantics("tarwin.context.any")
  func armWriteStage2RootRawForContextSwitch(_ value: UInt64) {
    writeVTTBR(value)
  }

  /// Publish validated stage-two control, root and VMID on this CPU. All
  /// software validation completes before the first register write. VTCR_EL2
  /// is written before VTTBR_EL2 because both take effect only when the
  /// hypervisor composition enters the guest regime. The caller must have
  /// quiesced every use of the stage-two regime on this CPU; this primitive
  /// does not perform a context shootdown or make concurrent translation
  /// safe. Assembly writes carry the architected ISB. Readback equality is
  /// required before true is
  /// returned. False after validation means hardware did not accept the
  /// exact architectural state and the composition must treat the CPU as
  /// unsuitable rather than assuming part of it.
  @_semantics("tarwin.context.any")
  public func armPublishStage2Translation(
    control: ArmStage2TranslationControl, physicalRoot: UInt64, vmid: UInt16
  ) -> Bool {
    guard let rootValue = armStage2VTTBRValue(
      physicalRoot: physicalRoot, vmid: vmid, control: control)
    else { return false }
    writeVTCR(control.rawValue)
    writeVTTBR(rootValue)
    return readVTCR() == control.rawValue && readVTTBR() == rootValue
  }
#endif
