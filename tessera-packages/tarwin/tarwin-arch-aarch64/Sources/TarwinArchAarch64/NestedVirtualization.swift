/// aarch64 FEAT_NV2 nested-virtualization primitives.
///
/// The architecture feature has two distinct halves. HCR_EL2 controls when a
/// lower exception level is executing as a virtual hypervisor, while the
/// NV2 mechanism redirects selected EL2 and virtualization-control system
/// register accesses to the memory image addressed by VNCR_EL2. This file
/// owns the exact encodings for both halves. It deliberately does not own the
/// translation of VNCR_EL2 through the guest hypervisor's EL2&0 tables, the
/// shadow stage-two tables, reflection policy or the decision to enter an
/// inner guest: those are hypervisor composition state. The primitives here
/// make malformed control and unknown register encodings unrepresentable
/// before that composition runs.

/// The architectural op0/op1/CRn/CRm/op2 selector of an AArch64 system
/// register access. `op0` is the instruction field itself (2 or 3 for the
/// MRS/MSR space), not a zero-based exception-level convenience value.
public struct ArmSystemRegisterEncoding: Equatable, Sendable {
  public let op0, op1, crn, crm, op2: UInt8

  @_semantics("tarwin.context.any")
  public init?(op0: UInt8, op1: UInt8, crn: UInt8, crm: UInt8, op2: UInt8) {
    guard (2...3).contains(op0), op1 <= 7, crn <= 15, crm <= 15, op2 <= 7
    else { return nil }
    self.op0 = op0; self.op1 = op1; self.crn = crn; self.crm = crm; self.op2 = op2
  }

  init(architecturalOp0 op0: UInt8, _ op1: UInt8, _ crn: UInt8, _ crm: UInt8, _ op2: UInt8) {
    self.op0 = op0; self.op1 = op1; self.crn = crn; self.crm = crm; self.op2 = op2
  }

  /// Dense key used only for exact lookup tables. The field widths are the
  /// architectural widths; no hash or compressed semantic is involved.
  @_semantics("tarwin.context.any")
  public var key: UInt32 {
    UInt32(op0) << 14 | UInt32(op1) << 11 | UInt32(crn) << 7 | UInt32(crm) << 3 | UInt32(op2)
  }

  /// The system-register fields in the architectural ESR ISS layout, with
  /// Rt and direction intentionally left zero.
  @_semantics("tarwin.context.any")
  public var issSystemFields: UInt32 {
    UInt32(op0) << 20 | UInt32(op2) << 17 | UInt32(op1) << 14
      | UInt32(crn) << 10 | UInt32(crm) << 1
  }

  /// Decode the register selector from an already isolated 25-bit system
  /// instruction ISS. Bits 24...22 are RES0 and op0 values zero and one are
  /// not AArch64 MRS/MSR selectors, so either is malformed evidence rather
  /// than an unknown register.
  @_semantics("tarwin.context.any")
  public init?(systemInstructionISS iss: UInt32) {
    guard iss & 0x01c0_0000 == 0 else { return nil }
    self.init(
      op0: UInt8((iss >> 20) & 3), op1: UInt8((iss >> 14) & 7),
      crn: UInt8((iss >> 10) & 0xf), crm: UInt8((iss >> 1) & 0xf),
      op2: UInt8((iss >> 17) & 7))
  }
}

/// Direction of a trapped MRS/MSR access. Direction bit zero is MSR (write)
/// and one is MRS (read); there is no third form.
public enum ArmSystemRegisterDirection: UInt8, Equatable, Sendable {
  case write = 0
  case read = 1
}

/// A strictly decoded AArch64 system-register trap. Reserved ISS bits,
/// nonzero ESR bits above ISS2, a 16-bit instruction length or the wrong
/// exception class all refuse decoding because none can be evidence for a
/// legitimate MRS/MSR transfer.
public struct ArmSystemRegisterTrap: Equatable, Sendable {
  public let encoding: ArmSystemRegisterEncoding
  public let targetRegister: UInt8
  public let direction: ArmSystemRegisterDirection

  @_semantics("tarwin.context.any")
  public init?(exceptionSyndrome rawValue: UInt64) {
    let syndrome = ArmExceptionSyndrome(rawValue: rawValue)
    guard syndrome.exceptionClass == .systemInstruction64,
      syndrome.instructionLength32, !syndrome.hasReservedBits,
      syndrome.syndrome2 == 0,
      let encoding = ArmSystemRegisterEncoding(systemInstructionISS: syndrome.syndrome)
    else { return nil }
    self.encoding = encoding
    targetRegister = UInt8((syndrome.syndrome >> 5) & 0x1f)
    direction = syndrome.syndrome & 1 == 0 ? .write : .read
  }
}

/// HCR_EL2 bits that compose FEAT_NV/NV2. FEAT_NV2 is the only nested
/// mechanism Tarwin exposes: the architecture package forces NV2 when a
/// guest enables NV, instead of pretending that the older trap-only form is
/// the same machine behavior.
public enum ArmNestedVirtualizationHCR {
  public static let nv = UInt64(1) << 42
  public static let nv1 = UInt64(1) << 43
  public static let at = UInt64(1) << 44
  public static let nv2 = UInt64(1) << 45
  public static let apk = UInt64(1) << 40
  public static let api = UInt64(1) << 41
  public static let fien = UInt64(1) << 47
  public static let ttlb = UInt64(1) << 25
  public static let twe = UInt64(1) << 14
  public static let twedEnable = UInt64(1) << 59
  public static let twedDelayMask = UInt64(0xf) << 60

  /// Guest-controlled HCR bits that must not be copied into the physical
  /// control value. TGE would destroy the EL1 host execution form of the
  /// virtual hypervisor, API/APK are host load-time pointer-authentication
  /// policy, and FIEN is fault-injection authority the guest never receives.
  public static let guestExcluded = ArmGuestHypervisorControl.tge | api | apk | fien

  /// Compose physical HCR_EL2 for a non-hypervisor-context outer guest.
  /// `hostControl` is the already admitted outer-run control and
  /// `guestControl` the virtual HCR the guest hypervisor published. The
  /// result preserves host trap policy and includes guest policy except the
  /// excluded bits. When guest NV is set, physical NV2 is forced because
  /// Tarwin implements only the memory-backed FEAT_NV2 mechanism. As in the
  /// architecture reference behavior, delayed-trap configuration is copied
  /// only when TWE itself is enabled; otherwise it cannot delay host traps
  /// invisibly. NV1 is not
  /// rewritten in this context: it is a guest-published translation-control
  /// bit while the outer world runs below virtual EL2. The physical NV1
  /// encoding needed to enter virtual hypervisor context is selected by
  /// `hypervisorContextControlWrite`.
  @_semantics("tarwin.context.any")
  public static func outerControlWrite(
    hostControl: UInt64, guestControl: UInt64,
    machineWideFeatures: ArmOptionalProcessorFeatures
  ) -> UInt64? {
    guard machineWideFeatures.contains(.nv2),
      ArmGuestHypervisorControl.admitsGuest(hostControl),
      hostControl & (UInt64(3) << 38) == 0,
      guestControl & (UInt64(3) << 38) == 0
    else { return nil }
    var guest = guestControl
    if guest & nv != 0 { guest |= nv2 }
    if guest & twe == 0 { guest &= ~(twedEnable | twedDelayMask) }
    return hostControl | (guest & ~guestExcluded)
  }

  /// Compose physical HCR_EL2 while the outer guest is executing in its
  /// virtual hypervisor context. NV, NV2, AT and TTLB are mandatory host
  /// mechanisms in this context; NV1 is set exactly when the virtual
  /// hypervisor does not use E2H. `guestControl` must already carry the
  /// architectural RES0/RES1 masking applied by the hypervisor composition;
  /// this primitive contributes the nested control bits and still removes
  /// host-only authority even though the context itself is virtualized.
  @_semantics("tarwin.context.any")
  public static func hypervisorContextControlWrite(
    hostControl: UInt64, sanitizedGuestControl guestControl: UInt64,
    machineWideFeatures: ArmOptionalProcessorFeatures
  ) -> UInt64? {
    guard machineWideFeatures.contains(.nv2),
      ArmGuestHypervisorControl.admitsGuest(hostControl),
      hostControl & (UInt64(3) << 38) == 0,
      guestControl & (UInt64(3) << 38) == 0
    else { return nil }
    var control = hostControl | nv | nv2 | at | ttlb
    if guestControl & ArmGuestHypervisorControl.e2h == 0 { control |= nv1 }
    control |= guestControl & ~guestExcluded
    return control
  }

  /// Whether a virtual hypervisor control value selects the architectural
  /// memory-backed nested mode in its own E2H form. NV and NV2 must both be
  /// present; TGE would route the lower world away from the EL1 form in which
  /// a hypervisor can execute, and NV1 selects the non-E2H translation form
  /// rather than this state. Other trap-policy bits do not affect this
  /// architectural mode predicate.
  @_semantics("tarwin.context.any")
  public static func virtualHypervisorUsesMemoryBackedNV2(_ control: UInt64) -> Bool {
    let relevant = ArmGuestHypervisorControl.e2h | ArmGuestHypervisorControl.tge
      | nv | nv1 | nv2
    let required = ArmGuestHypervisorControl.e2h | nv | nv2
    return (control & relevant) == required
  }

  /// Whether the physical control value has the complete memory-backed
  /// nested mechanism, not merely one of its bits.
  @_semantics("tarwin.context.any")
  public static func memoryBackedMechanismEnabled(in control: UInt64) -> Bool {
    (control & (nv | nv2)) == (nv | nv2)
  }
}

/// Kind of trapped exception return. The architectural ISS distinguishes a
/// plain ERET from the authenticated ERETAA/ERETAB family, but it does not
/// distinguish ERETAA from ERETAB; both authenticated forms report the same
/// trap shape because the instruction pointer authentication outcome is what
/// determines whether execution continues. Values zero and three are reserved
/// trap evidence and are rejected rather than rounded into a real return.
public enum ArmNestedExceptionReturn: UInt8, Equatable, Sendable {
  case eretax = 1
  case eret = 2

  @_semantics("tarwin.context.any")
  public init?(exceptionSyndrome rawValue: UInt64) {
    let syndrome = ArmExceptionSyndrome(rawValue: rawValue)
    guard syndrome.exceptionClass == .eretTrap, syndrome.instructionLength32,
      !syndrome.hasReservedBits, syndrome.syndrome2 == 0,
      syndrome.syndrome == 1 || syndrome.syndrome == 2
    else { return nil }
    self.init(rawValue: UInt8(syndrome.syndrome))
  }
}

/// A register in the architectural VNCR memory image. Raw values are byte
/// offsets from VNCR_EL2. The table is the complete architecturally assigned
/// image used by this package, including timer, interrupt-controller,
/// debug/trace, permission, RAS and MPAM windows; holes remain unmapped.
public enum ArmVNCRRegister: UInt16, CaseIterable, Sendable {
  case vttbrEL2 = 0x20
  case vtcrEL2 = 0x40
  case vmpidrEL2 = 0x50
  case cntvoffEL2 = 0x60
  case nvhcrEL2 = 0x78
  case hstrEL2 = 0x80
  case vpidrEL2 = 0x88
  case tpidrEL2 = 0x90
  case hcrxEL2 = 0xa0
  case vncrEL2 = 0xb0
  case cpacrEL1 = 0x100
  case contextidrEL1 = 0x108
  case sctlrEL1 = 0x110
  case actlrEL1 = 0x118
  case tcrEL1 = 0x120
  case afsr0EL1 = 0x128
  case afsr1EL1 = 0x130
  case esrEL1 = 0x138
  case mairEL1 = 0x140
  case amairEL1 = 0x148
  case mdscrEL1 = 0x158
  case spsrEL1 = 0x160
  case cntvCVALEL0 = 0x168
  case cntvCTLEL0 = 0x170
  case cntpCVALEL0 = 0x178
  case cntpCTLEL0 = 0x180
  case scxtnumEL1 = 0x188
  case tfsrEL1 = 0x190
  case hdfgrtr2EL2 = 0x1a0
  case hdfgwtr2EL2 = 0x1b0
  case hfgrtrEL2 = 0x1b8
  case hfgwtrEL2 = 0x1c0
  case hfgitrEL2 = 0x1c8
  case hdfgrtrEL2 = 0x1d0
  case hdfgwtrEL2 = 0x1d8
  case zcrEL1 = 0x1e0
  case hafgrtrEL2 = 0x1e8
  case ttbr0EL1 = 0x200
  case ttbr1EL1 = 0x210
  case farEL1 = 0x220
  case elrEL1 = 0x230
  case spEL1 = 0x240
  case vbarEL1 = 0x250
  case tcr2EL1 = 0x270
  case sctlr2EL1 = 0x278
  case pire0EL1 = 0x290
  case pirEL1 = 0x2a0
  case porEL1 = 0x2a8
  case hfgrtr2EL2 = 0x2c0
  case hfgwtr2EL2 = 0x2c8
  case hfgitr2EL2 = 0x310
  case ichLR0EL2 = 0x400
  case ichLR1EL2 = 0x408
  case ichLR2EL2 = 0x410
  case ichLR3EL2 = 0x418
  case ichLR4EL2 = 0x420
  case ichLR5EL2 = 0x428
  case ichLR6EL2 = 0x430
  case ichLR7EL2 = 0x438
  case ichLR8EL2 = 0x440
  case ichLR9EL2 = 0x448
  case ichLR10EL2 = 0x450
  case ichLR11EL2 = 0x458
  case ichLR12EL2 = 0x460
  case ichLR13EL2 = 0x468
  case ichLR14EL2 = 0x470
  case ichLR15EL2 = 0x478
  case ichAP0R0EL2 = 0x480
  case ichAP0R1EL2 = 0x488
  case ichAP0R2EL2 = 0x490
  case ichAP0R3EL2 = 0x498
  case ichAP1R0EL2 = 0x4a0
  case ichAP1R1EL2 = 0x4a8
  case ichAP1R2EL2 = 0x4b0
  case ichAP1R3EL2 = 0x4b8
  case ichHCREL2 = 0x4c0
  case ichVMCREL2 = 0x4c8
  case vdisrEL2 = 0x500
  case vsesrEL2 = 0x508
  case pmblimitrEL1 = 0x800
  case pmbptrEL1 = 0x810
  case pmbsrEL1 = 0x820
  case pmscrEL1 = 0x828
  case pmsevfrEL1 = 0x830
  case pmsicrEL1 = 0x838
  case pmsirrEL1 = 0x840
  case pmslatfrEL1 = 0x848
  case pmsnevfrEL1 = 0x850
  case pmsdsfrEL1 = 0x858
  case trfcrEL1 = 0x880
  case mpam1EL1 = 0x900
  case mpamhcrEL2 = 0x930
  case mpamvpmvEL2 = 0x938
  case mpamvpm0EL2 = 0x940
  case mpamvpm1EL2 = 0x948
  case mpamvpm2EL2 = 0x950
  case mpamvpm3EL2 = 0x958
  case mpamvpm4EL2 = 0x960
  case mpamvpm5EL2 = 0x968
  case mpamvpm6EL2 = 0x970
  case mpamvpm7EL2 = 0x978
  case ichHFGITREL2 = 0xb10
  case ichHFGRTREL2 = 0xb18
  case ichHFGWTREL2 = 0xb20

  private static func encoding(
    _ op0: UInt8, _ op1: UInt8, _ crn: UInt8, _ crm: UInt8, _ op2: UInt8
  ) -> ArmSystemRegisterEncoding {
    ArmSystemRegisterEncoding(
      architecturalOp0: op0, op1, crn, crm, op2)
  }

  private static func key(
    _ op0: UInt8, _ op1: UInt8, _ crn: UInt8, _ crm: UInt8, _ op2: UInt8
  ) -> UInt32 {
    UInt32(op0) << 14 | UInt32(op1) << 11 | UInt32(crn) << 7 | UInt32(crm) << 3 | UInt32(op2)
  }

  /// The system register access that hardware redirects to this memory word
  /// when NV2 redirection is active.
  @_semantics("tarwin.context.any")
  public var systemRegister: ArmSystemRegisterEncoding {
    switch self {
    case .vttbrEL2: return Self.encoding(3, 4, 2, 1, 0)
    case .vtcrEL2: return Self.encoding(3, 4, 2, 1, 2)
    case .vmpidrEL2: return Self.encoding(3, 4, 0, 0, 5)
    case .cntvoffEL2: return Self.encoding(3, 4, 14, 0, 3)
    case .nvhcrEL2: return Self.encoding(3, 4, 1, 5, 0)
    case .hstrEL2: return Self.encoding(3, 4, 1, 1, 3)
    case .vpidrEL2: return Self.encoding(3, 4, 0, 0, 0)
    case .tpidrEL2: return Self.encoding(3, 4, 13, 0, 2)
    case .hcrxEL2: return Self.encoding(3, 4, 1, 2, 2)
    case .vncrEL2: return Self.encoding(3, 4, 2, 2, 0)
    case .cpacrEL1: return Self.encoding(3, 0, 1, 0, 2)
    case .contextidrEL1: return Self.encoding(3, 0, 13, 0, 1)
    case .sctlrEL1: return Self.encoding(3, 0, 1, 0, 0)
    case .actlrEL1: return Self.encoding(3, 0, 1, 0, 1)
    case .tcrEL1: return Self.encoding(3, 0, 2, 0, 2)
    case .afsr0EL1: return Self.encoding(3, 0, 5, 1, 0)
    case .afsr1EL1: return Self.encoding(3, 0, 5, 1, 1)
    case .esrEL1: return Self.encoding(3, 0, 5, 2, 0)
    case .mairEL1: return Self.encoding(3, 0, 10, 2, 0)
    case .amairEL1: return Self.encoding(3, 0, 10, 3, 0)
    case .mdscrEL1: return Self.encoding(2, 0, 0, 2, 2)
    case .spsrEL1: return Self.encoding(3, 0, 4, 0, 0)
    case .cntvCVALEL0: return Self.encoding(3, 3, 14, 3, 2)
    case .cntvCTLEL0: return Self.encoding(3, 3, 14, 3, 1)
    case .cntpCVALEL0: return Self.encoding(3, 3, 14, 2, 2)
    case .cntpCTLEL0: return Self.encoding(3, 3, 14, 2, 1)
    case .scxtnumEL1: return Self.encoding(3, 0, 13, 0, 7)
    case .tfsrEL1: return Self.encoding(3, 0, 5, 6, 0)
    case .hdfgrtr2EL2: return Self.encoding(3, 4, 3, 1, 0)
    case .hdfgwtr2EL2: return Self.encoding(3, 4, 3, 1, 1)
    case .hfgrtrEL2: return Self.encoding(3, 4, 1, 1, 4)
    case .hfgwtrEL2: return Self.encoding(3, 4, 1, 1, 5)
    case .hfgitrEL2: return Self.encoding(3, 4, 1, 1, 6)
    case .hdfgrtrEL2: return Self.encoding(3, 4, 3, 1, 4)
    case .hdfgwtrEL2: return Self.encoding(3, 4, 3, 1, 5)
    case .zcrEL1: return Self.encoding(3, 0, 1, 2, 0)
    case .hafgrtrEL2: return Self.encoding(3, 4, 3, 1, 6)
    case .ttbr0EL1: return Self.encoding(3, 0, 2, 0, 0)
    case .ttbr1EL1: return Self.encoding(3, 0, 2, 0, 1)
    case .farEL1: return Self.encoding(3, 0, 6, 0, 0)
    case .elrEL1: return Self.encoding(3, 0, 4, 0, 1)
    case .spEL1: return Self.encoding(3, 4, 4, 1, 0)
    case .vbarEL1: return Self.encoding(3, 0, 12, 0, 0)
    case .tcr2EL1: return Self.encoding(3, 0, 2, 0, 3)
    case .sctlr2EL1: return Self.encoding(3, 0, 1, 0, 3)
    case .pire0EL1: return Self.encoding(3, 0, 10, 2, 2)
    case .pirEL1: return Self.encoding(3, 0, 10, 2, 3)
    case .porEL1: return Self.encoding(3, 0, 10, 2, 4)
    case .hfgrtr2EL2: return Self.encoding(3, 4, 3, 1, 2)
    case .hfgwtr2EL2: return Self.encoding(3, 4, 3, 1, 3)
    case .hfgitr2EL2: return Self.encoding(3, 4, 3, 1, 7)
    case .ichLR0EL2: return Self.encoding(3, 4, 12, 12, 0)
    case .ichLR1EL2: return Self.encoding(3, 4, 12, 12, 1)
    case .ichLR2EL2: return Self.encoding(3, 4, 12, 12, 2)
    case .ichLR3EL2: return Self.encoding(3, 4, 12, 12, 3)
    case .ichLR4EL2: return Self.encoding(3, 4, 12, 12, 4)
    case .ichLR5EL2: return Self.encoding(3, 4, 12, 12, 5)
    case .ichLR6EL2: return Self.encoding(3, 4, 12, 12, 6)
    case .ichLR7EL2: return Self.encoding(3, 4, 12, 12, 7)
    case .ichLR8EL2: return Self.encoding(3, 4, 12, 13, 0)
    case .ichLR9EL2: return Self.encoding(3, 4, 12, 13, 1)
    case .ichLR10EL2: return Self.encoding(3, 4, 12, 13, 2)
    case .ichLR11EL2: return Self.encoding(3, 4, 12, 13, 3)
    case .ichLR12EL2: return Self.encoding(3, 4, 12, 13, 4)
    case .ichLR13EL2: return Self.encoding(3, 4, 12, 13, 5)
    case .ichLR14EL2: return Self.encoding(3, 4, 12, 13, 6)
    case .ichLR15EL2: return Self.encoding(3, 4, 12, 13, 7)
    case .ichAP0R0EL2: return Self.encoding(3, 4, 12, 8, 0)
    case .ichAP0R1EL2: return Self.encoding(3, 4, 12, 8, 1)
    case .ichAP0R2EL2: return Self.encoding(3, 4, 12, 8, 2)
    case .ichAP0R3EL2: return Self.encoding(3, 4, 12, 8, 3)
    case .ichAP1R0EL2: return Self.encoding(3, 4, 12, 9, 0)
    case .ichAP1R1EL2: return Self.encoding(3, 4, 12, 9, 1)
    case .ichAP1R2EL2: return Self.encoding(3, 4, 12, 9, 2)
    case .ichAP1R3EL2: return Self.encoding(3, 4, 12, 9, 3)
    case .ichHCREL2: return Self.encoding(3, 4, 12, 11, 0)
    case .ichVMCREL2: return Self.encoding(3, 4, 12, 11, 7)
    case .vdisrEL2: return Self.encoding(3, 4, 12, 1, 1)
    case .vsesrEL2: return Self.encoding(3, 4, 5, 2, 3)
    case .pmblimitrEL1: return Self.encoding(3, 0, 9, 10, 0)
    case .pmbptrEL1: return Self.encoding(3, 0, 9, 10, 1)
    case .pmbsrEL1: return Self.encoding(3, 0, 9, 10, 3)
    case .pmscrEL1: return Self.encoding(3, 0, 9, 9, 0)
    case .pmsevfrEL1: return Self.encoding(3, 0, 9, 9, 5)
    case .pmsicrEL1: return Self.encoding(3, 0, 9, 9, 2)
    case .pmsirrEL1: return Self.encoding(3, 0, 9, 9, 3)
    case .pmslatfrEL1: return Self.encoding(3, 0, 9, 9, 6)
    case .pmsnevfrEL1: return Self.encoding(3, 0, 9, 9, 1)
    case .pmsdsfrEL1: return Self.encoding(3, 0, 9, 10, 4)
    case .trfcrEL1: return Self.encoding(3, 0, 1, 2, 1)
    case .mpam1EL1: return Self.encoding(3, 0, 10, 5, 0)
    case .mpamhcrEL2: return Self.encoding(3, 4, 10, 4, 0)
    case .mpamvpmvEL2: return Self.encoding(3, 4, 10, 4, 1)
    case .mpamvpm0EL2: return Self.encoding(3, 4, 10, 6, 0)
    case .mpamvpm1EL2: return Self.encoding(3, 4, 10, 6, 1)
    case .mpamvpm2EL2: return Self.encoding(3, 4, 10, 6, 2)
    case .mpamvpm3EL2: return Self.encoding(3, 4, 10, 6, 3)
    case .mpamvpm4EL2: return Self.encoding(3, 4, 10, 6, 4)
    case .mpamvpm5EL2: return Self.encoding(3, 4, 10, 6, 5)
    case .mpamvpm6EL2: return Self.encoding(3, 4, 10, 6, 6)
    case .mpamvpm7EL2: return Self.encoding(3, 4, 10, 6, 7)
    case .ichHFGITREL2: return Self.encoding(3, 4, 12, 9, 7)
    case .ichHFGRTREL2: return Self.encoding(3, 4, 12, 9, 4)
    case .ichHFGWTREL2: return Self.encoding(3, 4, 12, 9, 6)
    }
  }

  /// Inverse lookup by exact architectural system-register encoding.
  /// Aliased EL12/EL02 encodings are deliberately absent: the VNCR image is
  /// indexed by the architectural register the virtual hypervisor names,
  /// not by host VHE aliases.
  @_semantics("tarwin.context.any")
  public init?(systemRegister: ArmSystemRegisterEncoding) {
    switch systemRegister.key {
    case 0xe108: self = .vttbrEL2
    case 0xe10a: self = .vtcrEL2
    case 0xe005: self = .vmpidrEL2
    case 0xe703: self = .cntvoffEL2
    case 0xe0a8: self = .nvhcrEL2
    case 0xe08b: self = .hstrEL2
    case 0xe000: self = .vpidrEL2
    case 0xe682: self = .tpidrEL2
    case 0xe092: self = .hcrxEL2
    case 0xe110: self = .vncrEL2
    case 0xc082: self = .cpacrEL1
    case 0xc681: self = .contextidrEL1
    case 0xc080: self = .sctlrEL1
    case 0xc081: self = .actlrEL1
    case 0xc102: self = .tcrEL1
    case 0xc288: self = .afsr0EL1
    case 0xc289: self = .afsr1EL1
    case 0xc290: self = .esrEL1
    case 0xc510: self = .mairEL1
    case 0xc518: self = .amairEL1
    case 0x8012: self = .mdscrEL1
    case 0xc200: self = .spsrEL1
    case 0xdf1a: self = .cntvCVALEL0
    case 0xdf19: self = .cntvCTLEL0
    case 0xdf12: self = .cntpCVALEL0
    case 0xdf11: self = .cntpCTLEL0
    case 0xc687: self = .scxtnumEL1
    case 0xc2b0: self = .tfsrEL1
    case 0xe188: self = .hdfgrtr2EL2
    case 0xe189: self = .hdfgwtr2EL2
    case 0xe08c: self = .hfgrtrEL2
    case 0xe08d: self = .hfgwtrEL2
    case 0xe08e: self = .hfgitrEL2
    case 0xe18c: self = .hdfgrtrEL2
    case 0xe18d: self = .hdfgwtrEL2
    case 0xc090: self = .zcrEL1
    case 0xe18e: self = .hafgrtrEL2
    case 0xc100: self = .ttbr0EL1
    case 0xc101: self = .ttbr1EL1
    case 0xc300: self = .farEL1
    case 0xc201: self = .elrEL1
    case 0xe208: self = .spEL1
    case 0xc600: self = .vbarEL1
    case 0xc103: self = .tcr2EL1
    case 0xc083: self = .sctlr2EL1
    case 0xc512: self = .pire0EL1
    case 0xc513: self = .pirEL1
    case 0xc514: self = .porEL1
    case 0xe18a: self = .hfgrtr2EL2
    case 0xe18b: self = .hfgwtr2EL2
    case 0xe18f: self = .hfgitr2EL2
    case 0xe660: self = .ichLR0EL2
    case 0xe661: self = .ichLR1EL2
    case 0xe662: self = .ichLR2EL2
    case 0xe663: self = .ichLR3EL2
    case 0xe664: self = .ichLR4EL2
    case 0xe665: self = .ichLR5EL2
    case 0xe666: self = .ichLR6EL2
    case 0xe667: self = .ichLR7EL2
    case 0xe668: self = .ichLR8EL2
    case 0xe669: self = .ichLR9EL2
    case 0xe66a: self = .ichLR10EL2
    case 0xe66b: self = .ichLR11EL2
    case 0xe66c: self = .ichLR12EL2
    case 0xe66d: self = .ichLR13EL2
    case 0xe66e: self = .ichLR14EL2
    case 0xe66f: self = .ichLR15EL2
    case 0xe640: self = .ichAP0R0EL2
    case 0xe641: self = .ichAP0R1EL2
    case 0xe642: self = .ichAP0R2EL2
    case 0xe643: self = .ichAP0R3EL2
    case 0xe648: self = .ichAP1R0EL2
    case 0xe649: self = .ichAP1R1EL2
    case 0xe64a: self = .ichAP1R2EL2
    case 0xe64b: self = .ichAP1R3EL2
    case 0xe658: self = .ichHCREL2
    case 0xe65f: self = .ichVMCREL2
    case 0xe609: self = .vdisrEL2
    case 0xe293: self = .vsesrEL2
    case 0xc4d0: self = .pmblimitrEL1
    case 0xc4d1: self = .pmbptrEL1
    case 0xc4d3: self = .pmbsrEL1
    case 0xc4c8: self = .pmscrEL1
    case 0xc4cd: self = .pmsevfrEL1
    case 0xc4ca: self = .pmsicrEL1
    case 0xc4cb: self = .pmsirrEL1
    case 0xc4ce: self = .pmslatfrEL1
    case 0xc4c9: self = .pmsnevfrEL1
    case 0xc4d4: self = .pmsdsfrEL1
    case 0xc091: self = .trfcrEL1
    case 0xc528: self = .mpam1EL1
    case 0xe520: self = .mpamhcrEL2
    case 0xe521: self = .mpamvpmvEL2
    case 0xe530: self = .mpamvpm0EL2
    case 0xe531: self = .mpamvpm1EL2
    case 0xe532: self = .mpamvpm2EL2
    case 0xe533: self = .mpamvpm3EL2
    case 0xe534: self = .mpamvpm4EL2
    case 0xe535: self = .mpamvpm5EL2
    case 0xe536: self = .mpamvpm6EL2
    case 0xe537: self = .mpamvpm7EL2
    case 0xe64f: self = .ichHFGITREL2
    case 0xe64c: self = .ichHFGRTREL2
    case 0xe64e: self = .ichHFGWTREL2
    default: return nil
    }
  }
}

/// A VNCR memory-image base with exact non-wrapping address arithmetic. The
/// architecture does not make zero, alignment or translation width part of
/// the scalar register-image encoding: hardware adds byte displacements to
/// the address in VNCR_EL2 and the resulting accesses obey the active memory
/// translation and alignment rules. This type therefore validates only that
/// the complete 4 KiB displacement space can be represented without wrapping
/// the machine word. Whether the address is a guest virtual address, an IPA
/// or a host mapping, whether it is translated and pinned, and which
/// invalidations it needs are proofs owned by the hypervisor composition.
public struct ArmVNCRWindow: Equatable, Sendable {
  public static let byteCount = UInt64(4096)
  public let baseAddress: UInt64

  @_semantics("tarwin.context.any")
  public init?(baseAddress: UInt64) {
    guard baseAddress <= UInt64.max - (Self.byteCount - 1) else { return nil }
    self.baseAddress = baseAddress
  }

  /// Canonicalize the VNCR_EL2 address value using the architectural
  /// bit-48 sign extension used when the register is interpreted as a virtual
  /// address. Bits 49...63 of the input are discarded and replaced by copies
  /// of bit 48. This is representation arithmetic only; it does not prove
  /// that the result is translated.
  @_semantics("tarwin.context.any")
  public static func signExtendedFromBit48(_ rawValue: UInt64) -> UInt64 {
    let sign = UInt64(1) << 48
    let lowMask = (UInt64(1) << 49) - 1
    let low = rawValue & lowMask
    return rawValue & sign == 0 ? low : low | ~lowMask
  }

  /// Exact byte address of one architectural register word.
  @_semantics("tarwin.context.any")
  public func address(of register: ArmVNCRRegister) -> UInt64 {
    baseAddress + UInt64(register.rawValue)
  }

  /// Resolve one trapped system-register access to its VNCR memory word.
  /// Nil means the access is outside the architecturally redirected image;
  /// the hypervisor must handle it as an ordinary virtualization trap.
  @_semantics("tarwin.context.any")
  public func address(forSystemRegister encoding: ArmSystemRegisterEncoding) -> UInt64? {
    guard let register = ArmVNCRRegister(systemRegister: encoding) else { return nil }
    return address(of: register)
  }

  /// Translate the hardware VNCR image into the dense qword slot used by
  /// Tarwin's architecture-neutral nested control page. Only architecturally
  /// valid eight-byte offsets within the image are slots; holes are absent.
  @_semantics("tarwin.context.any")
  public static func controlSlot(forRegister register: ArmVNCRRegister) -> UInt64 {
    UInt64(register.rawValue / 8)
  }

  @_semantics("tarwin.context.any")
  public static func register(forControlSlot slot: UInt64) -> ArmVNCRRegister? {
    guard slot < 512, let offset = UInt16(exactly: slot * 8) else { return nil }
    return ArmVNCRRegister(rawValue: offset)
  }
}
