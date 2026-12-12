/// Virtual GICv3 CPU-interface architecture for Tarwin's aarch64 hypervisor
/// boundary (Tarwin §23.4).
///
/// The in-kernel interrupt controller has two halves. The virtual distributor
/// and ITS own pending/configuration state and policy; this file owns the
/// architectural CPU-interface state that a vCPU's run boundary must exchange
/// exactly with EL2: ICH_VTR_EL2 capability evidence, ICH_VMCR_EL2 control,
/// ICH_HCR_EL2 maintenance controls, the ICH_LRn_EL2 list-register encoding,
/// empty-list-register evidence and the architected priority arithmetic used
/// when a virtual interrupt is acknowledged. It does not decide which
/// interrupt is pending, when a vCPU is resident, or how physical interrupts
/// back virtual ones; those remain hypervisor and device-assignment proofs.
///
/// Every decoder is fail-closed on reserved machine bits. The composition is
/// deliberately fixed-capacity and allocation-free: the architecture has at
/// most sixteen list registers and at most four active-priority words per
/// group on the machines whose preemption widths Tarwin admits.

// MARK: - ICH_VTR_EL2 capability evidence

/// Decoded ICH_VTR_EL2 evidence for one physical CPU's virtual interrupt
/// interface. The register is implementation evidence, not a writeable
/// control: heterogeneous-machine composition must intersect these facts over
/// every CPU that can run a vCPU before publishing a machine-wide vGIC.
public struct ArmVirtualGICCapabilities: Equatable, Sendable {
  /// Implemented list registers, one through sixteen.
  public let listRegisterCount: UInt8
  /// Implemented priority bits, five through eight. The list-register and
  /// virtual priority-mask encodings carry an eight-bit priority whose
  /// unimplemented low bits are zero.
  public let priorityBitCount: UInt8
  /// Implemented preemption bits, five through seven. Tarwin rejects other
  /// encodings as reserved evidence rather than inventing a binary-point
  /// minimum the architecture does not define for the baseline interface.
  public let preemptionBitCount: UInt8
  /// Virtual interrupt identifier width in bits: sixteen, twenty-four or
  /// thirty-two. The width controls only representability; special IDs and
  /// reserved physical interrupt ranges remain invalid list-register state.
  public let interruptIDBitCount: UInt8
  /// Whether virtual SError interrupt support is reported (`SEIS`).
  public let supportsVirtualSError: Bool
  /// Whether affinity level three is valid in virtual interrupt routing
  /// (`A3V`).
  public let affinity3Valid: Bool
  /// Whether the interface implements the GICv4 virtual-CPU architecture.
  /// This is the inverse of ICH_VTR_EL2.nV4: bit set means the v4 form is
  /// absent, never an affirmative capability.
  public let gicv4VirtualInterface: Bool
  /// Whether separate disable/enable maintenance interrupts for the two
  /// virtual groups are supported (`TDS`).
  public let supportsGroupTransitionMaintenance: Bool
  /// Original register evidence after reserved-bit validation.
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    // ICH_VTR_EL2 is a 32-bit architectural register in a 64-bit system
    // register lane: bits 63...32 and 18...5 are RES0.
    guard rawValue >> 32 == 0, rawValue & 0x0000_0000_0007_ffe0 == 0 else { return nil }
    let listEncoding = UInt8(truncatingIfNeeded: rawValue) & 0x1f
    // The architectural interface has at most sixteen list registers. The
    // five-bit field therefore has sixteen reserved upper encodings.
    guard listEncoding <= 15 else { return nil }
    let priorityBits = UInt8(truncatingIfNeeded: rawValue >> 29) + 1
    let preemptionBits = UInt8(truncatingIfNeeded: rawValue >> 26 & 7) + 1
    // An implementation cannot expose more preemption bits than priority
    // bits. Because the baseline architectural preemption width is at least
    // five bits, this also makes four-bit priority evidence unusable rather
    // than a machine Tarwin could program consistently.
    guard (5...8).contains(priorityBits), (5...7).contains(preemptionBits),
      preemptionBits <= priorityBits
    else { return nil }
    let idEncoding = UInt8(truncatingIfNeeded: rawValue >> 23 & 7)
    let idBits: UInt8
    switch idEncoding {
    case 0: idBits = 16
    case 1: idBits = 24
    case 2: idBits = 32
    default: return nil
    }
    listRegisterCount = listEncoding + 1
    priorityBitCount = priorityBits
    preemptionBitCount = preemptionBits
    interruptIDBitCount = idBits
    supportsVirtualSError = rawValue & (1 << 22) != 0
    affinity3Valid = rawValue & (1 << 21) != 0
    gicv4VirtualInterface = rawValue & (1 << 20) == 0
    supportsGroupTransitionMaintenance = rawValue & (1 << 19) != 0
    self.rawValue = rawValue
  }

  /// Machine-wide intersected evidence. `nil` means one side has a fact the
  /// other does not implement. Feature booleans are conjunctions and widths
  /// are minima: publishing the wider fact on the narrower CPU would make a
  /// migration corrupt state rather than merely lose acceleration.
  @_semantics("tarwin.context.any")
  public func intersected(with other: Self) -> Self? {
    var raw = rawValue & other.rawValue
    // nV4 is negative-polarity evidence: the intersection supports the v4
    // interface only when both CPUs have the absence bit clear. Bitwise AND
    // alone would treat one incapable CPU as proof of capability.
    if rawValue & (1 << 20) != 0 || other.rawValue & (1 << 20) != 0 {
      raw |= 1 << 20
    }
    let listBits = min(listRegisterCount, other.listRegisterCount)
    let priorityBits = min(priorityBitCount, other.priorityBitCount)
    let preemptionBits = min(preemptionBitCount, other.preemptionBitCount)
    let idBits = min(interruptIDBitCount, other.interruptIDBitCount)
    guard (5...8).contains(priorityBits), (5...7).contains(preemptionBits) else { return nil }
    let idEncoding: UInt64
    switch idBits {
    case 16: idEncoding = 0
    case 24: idEncoding = 1
    case 32: idEncoding = 2
    default: return nil
    }
    raw &= ~UInt64(0x1f)
    raw |= UInt64(listBits - 1)
    raw &= ~(UInt64(7) << 29)
    raw |= UInt64(priorityBits - 1) << 29
    raw &= ~(UInt64(7) << 26)
    raw |= UInt64(preemptionBits - 1) << 26
    raw &= ~(UInt64(7) << 23)
    raw |= idEncoding << 23
    return Self(rawValue: raw)
  }

  /// Number of implemented 32-bit active-priority registers in each group.
  /// Five, six and seven preemption bits need one, two and four words.
  @_semantics("tarwin.context.any")
  public var activePriorityRegisterCount: Int {
    1 << (Int(preemptionBitCount) - 5)
  }

  /// The minimum binary-point value for this implementation. This is the
  /// architectural `VPriorityGroup` normalization base: active-priority bits
  /// are indexed by preemption priority shifted down by this count.
  @_semantics("tarwin.context.any")
  public var minimumBinaryPoint: UInt8 {
    8 - preemptionBitCount
  }

  /// The low mask of an implemented eight-bit interrupt priority. Lower
  /// numeric values remain higher priority; unimplemented low bits must be
  /// zero in exact list-register and VMCR state.
  @_semantics("tarwin.context.any")
  public var implementedPriorityMask: UInt8 {
    UInt8(0xff) << (8 - priorityBitCount)
  }

  @_semantics("tarwin.context.any")
  public func priorityIsCanonical(_ priority: UInt8) -> Bool {
    priority & ~implementedPriorityMask == 0
  }

  /// Whether `identifier` is representable in the machine's virtual INTID
  /// width. Architectural class validity is a separate check; width alone
  /// never makes a special or reserved identifier valid.
  @_semantics("tarwin.context.any")
  public func interruptIDFitsWidth(_ identifier: UInt32) -> Bool {
    interruptIDBitCount == 32 || identifier < (UInt32(1) << interruptIDBitCount)
  }
}

// MARK: - ICH_VMCR_EL2

/// Exact baseline ICH_VMCR_EL2 virtual machine control state. The FEAT_GCIE
/// alternative low-bit meaning is deliberately not folded into this type:
/// Tarwin's vGICv3 composition uses the architectural baseline whose VENG0
/// and VENG1 bits control the virtual groups consumed by list registers.
public struct ArmVirtualGICVMControl: Equatable, Sendable {
  public static let vpmrMask: UInt64 = 0xff00_0000
  public static let vbpr0Mask: UInt64 = 0x00e0_0000
  public static let vbpr1Mask: UInt64 = 0x001c_0000
  public static let veoim: UInt64 = 1 << 9
  public static let vcbpr: UInt64 = 1 << 4
  public static let vfiqen: UInt64 = 1 << 3
  public static let vackctl: UInt64 = 1 << 2
  public static let veng1: UInt64 = 1 << 1
  public static let veng0: UInt64 = 1

  public let rawValue: UInt64

  /// Decode exact machine state. High bits and the architecturally reserved
  /// fields are malformed machine evidence, never opaque bits carried forward
  /// by the hypervisor.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue >> 32 == 0, rawValue & 0x0003_fde0 == 0 else { return nil }
    self.rawValue = rawValue
  }

  @_semantics("tarwin.context.any")
  public init(
    priorityMask: UInt8,
    binaryPoint0: UInt8,
    binaryPoint1: UInt8,
    endOfInterruptMode: Bool,
    commonBinaryPoint: Bool,
    virtualFIQEnable: Bool,
    virtualAcknowledgeControl: Bool,
    group1Enabled: Bool,
    group0Enabled: Bool
  ) {
    var value = UInt64(priorityMask) << 24
    value |= UInt64(binaryPoint0 & 7) << 21
    value |= UInt64(binaryPoint1 & 7) << 18
    if endOfInterruptMode { value |= Self.veoim }
    if commonBinaryPoint { value |= Self.vcbpr }
    if virtualFIQEnable { value |= Self.vfiqen }
    if virtualAcknowledgeControl { value |= Self.vackctl }
    if group1Enabled { value |= Self.veng1 }
    if group0Enabled { value |= Self.veng0 }
    rawValue = value
  }

  @_semantics("tarwin.context.any")
  public var priorityMask: UInt8 { UInt8(truncatingIfNeeded: rawValue >> 24) }
  @_semantics("tarwin.context.any")
  public var binaryPoint0: UInt8 { UInt8(truncatingIfNeeded: rawValue >> 21) & 7 }
  @_semantics("tarwin.context.any")
  public var binaryPoint1: UInt8 { UInt8(truncatingIfNeeded: rawValue >> 18) & 7 }
  @_semantics("tarwin.context.any")
  public var endOfInterruptMode: Bool { rawValue & Self.veoim != 0 }
  @_semantics("tarwin.context.any")
  public var commonBinaryPoint: Bool { rawValue & Self.vcbpr != 0 }
  @_semantics("tarwin.context.any")
  public var virtualFIQEnable: Bool { rawValue & Self.vfiqen != 0 }
  @_semantics("tarwin.context.any")
  public var virtualAcknowledgeControl: Bool { rawValue & Self.vackctl != 0 }
  @_semantics("tarwin.context.any")
  public var group1Enabled: Bool { rawValue & Self.veng1 != 0 }
  @_semantics("tarwin.context.any")
  public var group0Enabled: Bool { rawValue & Self.veng0 != 0 }

  /// The virtual binary-point value group one uses after applying VCBPR.
  /// With common binary-point behavior, group one's effective value is the
  /// group-zero value incremented by one unless already saturated at seven.
  @_semantics("tarwin.context.any")
  public var effectiveBinaryPoint1: UInt8 {
    guard commonBinaryPoint else { return binaryPoint1 }
    return binaryPoint0 < 7 ? binaryPoint0 + 1 : 7
  }

  /// Clamp a guest BPR write as the architecture does: group zero cannot be
  /// below `minimumBinaryPoint - 1`; group one cannot be below
  /// `minimumBinaryPoint`. These are register-write semantics, not policy.
  @_semantics("tarwin.context.any")
  public func replacingBinaryPoint(
    group1: Bool, guestValue: UInt64, capabilities: ArmVirtualGICCapabilities
  ) -> Self {
    var value = UInt8(truncatingIfNeeded: guestValue) & 7
    let minimum = capabilities.minimumBinaryPoint
    if group1 {
      value = max(value, minimum)
    } else {
      value = max(value, minimum == 0 ? 0 : minimum - 1)
    }
    var fields = self
    let cleared = fields.rawValue & ~(group1 ? Self.vbpr1Mask : Self.vbpr0Mask)
    let inserted = group1 ? UInt64(value) << 18 : UInt64(value) << 21
    fields = Self(rawValue: cleared | inserted) ?? self
    return fields
  }

  /// Replace only the architectural group-enable bits. Other fields are
  /// preserved exactly because they belong to independent guest state.
  @_semantics("tarwin.context.any")
  public func replacingGroupEnable(group1: Bool, enabled: Bool) -> Self {
    let bit = group1 ? Self.veng1 : Self.veng0
    let next = enabled ? rawValue | bit : rawValue & ~bit
    return Self(rawValue: next) ?? self
  }

  /// Replace only the virtual priority-mask field.
  @_semantics("tarwin.context.any")
  public func replacingPriorityMask(_ priorityMask: UInt8) -> Self {
    let next = rawValue & ~Self.vpmrMask | UInt64(priorityMask) << 24
    return Self(rawValue: next) ?? self
  }
}

// MARK: - ICH_HCR_EL2 and maintenance evidence

/// ICH_HCR_EL2 control/status state. EOIcount is machine-maintained state in
/// bits [31:27]; it is decoded for migration and diagnostics but deliberately
/// omitted from `controlWriteValue`, whose bits are the hypervisor's writeable
/// control configuration.
public struct ArmVirtualGICHypervisorControl: Equatable, Sendable {
  public static let eoiCountMask: UInt64 = 0xf800_0000
  public static let trapDeactivation: UInt64 = 1 << 14
  public static let trapSystemError: UInt64 = 1 << 13
  public static let trapAllGroup1: UInt64 = 1 << 12
  public static let trapAllGroup0: UInt64 = 1 << 11
  public static let trapCommon: UInt64 = 1 << 10
  public static let group1DisableInterruptEnable: UInt64 = 1 << 7
  public static let group1EnableInterruptEnable: UInt64 = 1 << 6
  public static let group0DisableInterruptEnable: UInt64 = 1 << 5
  public static let group0EnableInterruptEnable: UInt64 = 1 << 4
  public static let noPendingInterruptEnable: UInt64 = 1 << 3
  public static let listRegisterEntryNotPresentInterruptEnable: UInt64 = 1 << 2
  public static let underflowInterruptEnable: UInt64 = 1 << 1
  public static let enabled: UInt64 = 1

  /// Writeable architectural control bits. Bits 9...8 and 26...15 are RES0;
  /// EOIcount is not hypervisor input state.
  public static let controlMask: UInt64 = trapDeactivation
    | trapSystemError | trapAllGroup1 | trapAllGroup0 | trapCommon
    | group1DisableInterruptEnable | group1EnableInterruptEnable
    | group0DisableInterruptEnable | group0EnableInterruptEnable | noPendingInterruptEnable
    | listRegisterEntryNotPresentInterruptEnable | underflowInterruptEnable | enabled

  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue >> 32 == 0, rawValue & 0x07ff_8300 == 0 else { return nil }
    self.rawValue = rawValue
  }

  @_semantics("tarwin.context.any")
  public init(controlWriteValue: UInt64, eoiCount: UInt8 = 0) {
    rawValue = controlWriteValue & Self.controlMask | UInt64(eoiCount & 31) << 27
  }

  @_semantics("tarwin.context.any")
  public var controlWriteValue: UInt64 { rawValue & Self.controlMask }
  @_semantics("tarwin.context.any")
  public var eoiCount: UInt8 { UInt8(truncatingIfNeeded: rawValue >> 27) & 31 }
  @_semantics("tarwin.context.any")
  public var isEnabled: Bool { rawValue & Self.enabled != 0 }

  /// Preserve the exact machine EOIcount while replacing only writeable
  /// control bits. Reserved control bits are excluded rather than carried
  /// silently into hardware.
  @_semantics("tarwin.context.any")
  public func replacingControlBits(_ controlWriteValue: UInt64) -> Self {
    Self(controlWriteValue: controlWriteValue, eoiCount: eoiCount)
  }
}

/// ICH_MISR_EL2 maintenance-interrupt status bits. The bits are evidence of
/// conditions, not independent interrupt requests software may reorder.
public struct ArmVirtualGICMaintenanceStatus: OptionSet, Sendable {
  public let rawValue: UInt8
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let endOfInterrupt = Self(rawValue: 1)
  public static let underflow = Self(rawValue: 2)
  public static let listRegisterEntryNotPresent = Self(rawValue: 4)
  public static let noPending = Self(rawValue: 8)
  public static let group0Enabled = Self(rawValue: 16)
  public static let group0Disabled = Self(rawValue: 32)
  public static let group1Enabled = Self(rawValue: 64)
  public static let group1Disabled = Self(rawValue: 128)

  /// Decode exact 32-bit-register lane evidence. Every bit above seven is
  /// reserved and malformed machine state.
  @_semantics("tarwin.context.any")
  public init?(registerValue: UInt64) {
    guard registerValue <= 0xff else { return nil }
    self.init(rawValue: UInt8(registerValue))
  }
}

// MARK: - ICH_LRn_EL2 list registers

/// Architectural list-register state bits [63:62]. The invalid encoding is
/// exactly zero state and, in Tarwin's canonical bank, a wholly zero register
/// so foreign bits cannot masquerade as empty state.
public enum ArmVirtualGICListRegisterState: UInt8, Equatable, Sendable {
  case invalid = 0
  case pending = 1
  case active = 2
  case pendingActive = 3

  @_semantics("tarwin.context.any")
  public var pending: Bool { self == .pending || self == .pendingActive }
  @_semantics("tarwin.context.any")
  public var active: Bool { self == .active || self == .pendingActive }
}

/// One exact ICH_LRn_EL2 value. The encoding has the virtual INTID in bits
/// [31:0], physical ID in bits [41:32] for HW-backed state, EOI in bit 41 for
/// software-maintained state, priority in bits [55:48], group in bit 60,
/// hardware backing in bit 61 and state in bits [63:62]. Bits [59:56] and
/// [47:42] are architecturally zero.
public struct ArmVirtualGICListRegister: Equatable, Sendable {
  public static let stateMask: UInt64 = 3 << 62
  public static let pendingBit: UInt64 = 1 << 62
  public static let activeBit: UInt64 = 1 << 63
  public static let hardwareBackedBit: UInt64 = 1 << 61
  public static let group1Bit: UInt64 = 1 << 60
  public static let priorityMask: UInt64 = 0xff << 48
  public static let eoiBit: UInt64 = 1 << 41
  public static let physicalIDMask: UInt64 = 0x3ff << 32
  public static let virtualIDMask: UInt64 = 0xffff_ffff
  private static let reservedMask: UInt64 = 0x0f00_0000_0000_0000 | 0x0000_fc00_0000_0000

  public let rawValue: UInt64

  /// Decode machine state. State bits in the invalid encoding do not erase
  /// the rest of the register: the architecture uses a software-maintained
  /// invalid register with EOI set as end-of-interrupt maintenance evidence,
  /// and folding hardware state must preserve exactly what the machine
  /// reports. Pending or active state additionally requires a deliverable
  /// architectural virtual interrupt identifier. Software state may carry
  /// EOI but no physical-ID bits below it. Hardware-backed state may use the
  /// full ten-bit physical-ID field, but the special values 1020...1023 are
  /// never physical interrupt identities.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue & Self.reservedMask == 0 else { return nil }
    let state = UInt8(truncatingIfNeeded: rawValue >> 62) & 3
    if rawValue & Self.hardwareBackedBit == 0 {
      // With HW clear bit 41 is EOI. Bits 40...32 remain physical-ID space
      // and cannot be repurposed by software state.
      guard rawValue & ((UInt64(0x1ff) << 32)) == 0 else { return nil }
    } else {
      let physical = UInt32(truncatingIfNeeded: (rawValue & Self.physicalIDMask) >> 32)
      guard physical < 1020 else { return nil }
    }
    if state != 0 {
      let virtualID = UInt32(truncatingIfNeeded: rawValue)
      guard armGICInterruptClass(virtualID) != nil, !armGICIsSpecialID(virtualID) else { return nil }
    }
    self.rawValue = rawValue
  }

  /// Construct exact canonical state. `physicalInterruptID` is required for
  /// hardware-backed state and forbidden otherwise. Width and implemented
  /// priority canonicalization are machine-dependent and are checked by the
  /// bank initializer before publication.
  @_semantics("tarwin.context.any")
  public init?(
    virtualInterruptID: UInt32,
    priority: UInt8,
    group1: Bool,
    state: ArmVirtualGICListRegisterState,
    hardwareBackedPhysicalID: UInt32? = nil,
    endOfInterruptMaintenance: Bool = false
  ) {
    guard armGICInterruptClass(virtualInterruptID) != nil,
      !armGICIsSpecialID(virtualInterruptID), state != .invalid
    else { return nil }
    var value = UInt64(virtualInterruptID) | UInt64(priority) << 48 | UInt64(state.rawValue) << 62
    if group1 { value |= Self.group1Bit }
    if let physicalInterruptID = hardwareBackedPhysicalID {
      guard physicalInterruptID < 1020, !armGICIsSpecialID(physicalInterruptID) else { return nil }
      value |= Self.hardwareBackedBit | UInt64(physicalInterruptID) << 32
    } else if endOfInterruptMaintenance {
      value |= Self.eoiBit
    }
    self.init(rawValue: value)
  }

  @_semantics("tarwin.context.any")
  public var state: ArmVirtualGICListRegisterState {
    ArmVirtualGICListRegisterState(rawValue: UInt8(truncatingIfNeeded: rawValue >> 62) & 3) ?? .invalid
  }
  @_semantics("tarwin.context.any")
  public var hardwareBacked: Bool { rawValue & Self.hardwareBackedBit != 0 }
  @_semantics("tarwin.context.any")
  public var group1: Bool { rawValue & Self.group1Bit != 0 }
  @_semantics("tarwin.context.any")
  public var priority: UInt8 { UInt8(truncatingIfNeeded: rawValue >> 48) }
  @_semantics("tarwin.context.any")
  public var endOfInterruptMaintenance: Bool { rawValue & Self.eoiBit != 0 }
  @_semantics("tarwin.context.any")
  public var physicalInterruptID: UInt32? {
    guard hardwareBacked else { return nil }
    return UInt32(truncatingIfNeeded: (rawValue & Self.physicalIDMask) >> 32)
  }
  @_semantics("tarwin.context.any")
  public var virtualInterruptID: UInt32 { UInt32(truncatingIfNeeded: rawValue) }

  /// Whether this invalid software-maintained register requests the
  /// architectural end-of-interrupt maintenance condition. The state bits,
  /// EOI bit and HW polarity are all part of the condition; priority and
  /// interrupt identity remain payload evidence for the maintenance consumer.
  @_semantics("tarwin.context.any")
  public var signalsEndOfInterruptMaintenance: Bool {
    state == .invalid && endOfInterruptMaintenance && !hardwareBacked
  }

  /// Return the same architectural content with only the two state bits
  /// replaced. In particular an active-to-invalid transition preserves the
  /// register payload exactly as the virtual CPU interface does; EOI in a
  /// software-maintained invalid register is the maintenance evidence folded
  /// by the hypervisor, not stale bytes to be zeroed early.
  @_semantics("tarwin.context.any")
  public func replacingState(_ replacement: ArmVirtualGICListRegisterState) -> Self {
    let replaced = rawValue & ~Self.stateMask | UInt64(replacement.rawValue) << 62
    return Self(rawValue: replaced) ?? self
  }

  /// Whether this exact register is representable on `capabilities`.
  @_semantics("tarwin.context.any")
  public func admitted(by capabilities: ArmVirtualGICCapabilities) -> Bool {
    capabilities.interruptIDFitsWidth(virtualInterruptID)
      && capabilities.priorityIsCanonical(priority)
  }
}

// MARK: - Fixed-capacity CPU-interface bank

/// Canonical fixed-capacity list-register bank for one stopped or resident
/// vCPU. The bank is deliberately indexed by architectural register number;
/// sparse empty holes remain holes because ELRSR reports them exactly and
/// composition must never compact a live bank behind hardware's back.
///
/// Publication to a real CPU is a caller-side serialized operation: validate
/// or construct the bank here while the vCPU is stopped, write every
/// implemented ICH_LRn in order, then sample ELRSR/EISR/MISR after the exit
/// before mutating this canonical copy. Interrupt delivery order, virtual
/// distributor ownership and direct-injection residency are composition
/// proofs outside this value.
public struct ArmVirtualGICListRegisterBank: Equatable, Sendable {
  public let capabilities: ArmVirtualGICCapabilities
  private var registers = InlineArray<16, ArmVirtualGICListRegister?>(
    repeating: ArmVirtualGICListRegister?.none)

  @_semantics("tarwin.context.any")
  public init(capabilities: ArmVirtualGICCapabilities) {
    self.capabilities = capabilities
  }

  /// InlineArray does not yet synthesize Equatable through the fixed-capacity
  /// storage in this toolchain, so compare the architectural slots explicitly.
  /// The comparison is fixed-cost at the architectural maximum and allocates
  /// nothing.
  @_semantics("tarwin.context.any")
  public static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.capabilities == rhs.capabilities else { return false }
    for index in 0..<16 where lhs.registers[index] != rhs.registers[index] {
      return false
    }
    return true
  }

  /// Decode machine registers through a serialized register-read operation.
  /// The closure is indexed over the sixteen architectural slots and must
  /// return zero for slots the implementation does not have. Keeping the
  /// transfer indexed and fixed-capacity avoids both heap allocation and the
  /// unsafe buffer copy at the privileged machine boundary.
  @_semantics("tarwin.context.any")
  public init?(
    capabilities: ArmVirtualGICCapabilities,
    readRegister: (Int) -> UInt64
  ) {
    self.init(capabilities: capabilities)
    for index in 0..<16 {
      let raw = readRegister(index)
      if index >= Int(capabilities.listRegisterCount) {
        guard raw == 0 else { return nil }
        continue
      }
      guard raw != 0 else { continue }
      guard let decoded = ArmVirtualGICListRegister(rawValue: raw), decoded.admitted(by: capabilities)
      else { return nil }
      registers[index] = decoded
    }
  }

  /// Decode a complete raw machine bank. Indices at or beyond the machine's
  /// implemented count must be zero: nonzero evidence there belongs to a
  /// different machine shape and cannot be silently dropped.
  @_semantics("tarwin.context.any")
  public init?(
    capabilities: ArmVirtualGICCapabilities,
    rawRegisters: UnsafeBufferPointer<UInt64>
  ) {
    guard rawRegisters.count == 16 else { return nil }
    self.init(capabilities: capabilities)
    for index in 0..<16 {
      let raw = unsafe rawRegisters[index]
      if index >= Int(capabilities.listRegisterCount) {
        guard raw == 0 else { return nil }
        continue
      }
      guard raw != 0 else { continue }
      guard let decoded = ArmVirtualGICListRegister(rawValue: raw), decoded.admitted(by: capabilities)
      else { return nil }
      registers[index] = decoded
    }
  }

  /// The raw value exactly as it should appear in ICH_LR`index`; nil outside
  /// the sixteen architectural slots. Unimplemented slots read as zero.
  @_semantics("tarwin.context.any")
  public func rawRegister(_ index: Int) -> UInt64? {
    guard (0..<16).contains(index) else { return nil }
    guard index < Int(capabilities.listRegisterCount), let value = registers[index] else { return 0 }
    return value.rawValue
  }

  @_semantics("tarwin.context.any")
  public func register(_ index: Int) -> ArmVirtualGICListRegister? {
    guard (0..<16).contains(index), index < Int(capabilities.listRegisterCount) else { return nil }
    return registers[index]
  }

  /// ICH_ELRSR_EL2 evidence: bit `index` is one exactly when the register is
  /// empty in the architectural sense. That is invalid state whose payload is
  /// either hardware-backed or does not request software EOI maintenance. A
  /// software-backed invalid register with EOI set is deliberately **not**
  /// empty: it is maintenance evidence the hypervisor must consume before the
  /// slot can be reused. Bits for unimplemented registers are zero exact
  /// machine-lane evidence.
  @_semantics("tarwin.context.any")
  public var emptyStatus: UInt16 {
    var result: UInt16 = 0
    for index in 0..<Int(capabilities.listRegisterCount) {
      guard let value = registers[index] else {
        result |= UInt16(1) << index
        continue
      }
      if value.state == .invalid && (value.hardwareBacked || !value.endOfInterruptMaintenance) {
        result |= UInt16(1) << index
      }
    }
    return result
  }

  /// ICH_EISR_EL2 evidence: one bit per implemented list register whose
  /// invalid software-backed payload requests end-of-interrupt maintenance.
  /// Unimplemented upper bits are zero architectural register lane evidence.
  @_semantics("tarwin.context.any")
  public var endOfInterruptStatus: UInt16 {
    var result: UInt16 = 0
    for index in 0..<Int(capabilities.listRegisterCount) {
      if (registers[index]?.signalsEndOfInterruptMaintenance) == true {
        result |= UInt16(1) << index
      }
    }
    return result
  }

  /// Exact maintenance-condition evidence for the current bank, VMCR and
  /// hypervisor control. EOI is unconditional evidence of EISR state; the
  /// underflow/no-pending/group transition bits are conditioned by their
  /// ICH_HCR enables exactly as ICH_MISR defines them. LRENP means the
  /// machine-maintained EOIcount is nonzero while its enable is set.
  @_semantics("tarwin.context.any")
  public func maintenanceStatus(
    control: ArmVirtualGICHypervisorControl,
    vmcr: ArmVirtualGICVMControl
  ) -> ArmVirtualGICMaintenanceStatus {
    var validCount = 0
    var seenPending = false
    for index in 0..<Int(capabilities.listRegisterCount) {
      guard let value = registers[index] else { continue }
      if value.state != .invalid { validCount += 1 }
      if value.state == .pending { seenPending = true }
    }
    var result: ArmVirtualGICMaintenanceStatus = []
    if endOfInterruptStatus != 0 { result.insert(.endOfInterrupt) }
    if validCount < 2,
      control.controlWriteValue & ArmVirtualGICHypervisorControl.underflowInterruptEnable != 0
    { result.insert(.underflow) }
    if !seenPending,
      control.controlWriteValue & ArmVirtualGICHypervisorControl.noPendingInterruptEnable != 0
    { result.insert(.noPending) }
    let lrenpEnable = control.controlWriteValue
      & ArmVirtualGICHypervisorControl.listRegisterEntryNotPresentInterruptEnable
    if control.eoiCount != 0, lrenpEnable != 0 { result.insert(.listRegisterEntryNotPresent) }
    if vmcr.group0Enabled,
      control.controlWriteValue & ArmVirtualGICHypervisorControl.group0EnableInterruptEnable != 0
    { result.insert(.group0Enabled) }
    if !vmcr.group0Enabled,
      control.controlWriteValue & ArmVirtualGICHypervisorControl.group0DisableInterruptEnable != 0
    { result.insert(.group0Disabled) }
    if vmcr.group1Enabled,
      control.controlWriteValue & ArmVirtualGICHypervisorControl.group1EnableInterruptEnable != 0
    { result.insert(.group1Enabled) }
    if !vmcr.group1Enabled,
      control.controlWriteValue & ArmVirtualGICHypervisorControl.group1DisableInterruptEnable != 0
    { result.insert(.group1Disabled) }
    return result
  }

  /// Validate replacement state for one architectural slot and publish it as
  /// one atomic update of this canonical bank. Nil means the slot is outside
  /// the machine, the state is malformed for the implementation, or the
  /// decoded value is noncanonical. Passing nil clears the slot exactly.
  @_semantics("tarwin.context.any")
  public mutating func write(_ index: Int, _ value: ArmVirtualGICListRegister?) -> Bool {
    guard (0..<16).contains(index), index < Int(capabilities.listRegisterCount) else { return false }
    if let value {
      guard value.admitted(by: capabilities) else { return false }
    }
    registers[index] = value
    return true
  }

  /// Install `value` in the numerically first architecturally empty
  /// implemented register. This is allocation over a fixed bank, not
  /// compaction: existing holes and indices retain their architectural
  /// meaning, and an unconsumed software EOI-maintenance register is not
  /// empty merely because its interrupt state is invalid.
  @_semantics("tarwin.context.any")
  public mutating func installFirstEmpty(_ value: ArmVirtualGICListRegister) -> Int? {
    guard value.admitted(by: capabilities) else { return nil }
    for index in 0..<Int(capabilities.listRegisterCount) {
      let existing = registers[index]
      let empty = existing == nil
        || (existing?.state == .invalid
          && (existing?.hardwareBacked == true || existing?.endOfInterruptMaintenance == false))
      guard empty else { continue }
      registers[index] = value
      return index
    }
    return nil
  }

  /// Whether any list register carries interrupt `virtualInterruptID` in a
  /// state whose active bit is set. Duplicate identities are malformed
  /// composition, not something this scan merges.
  @_semantics("tarwin.context.any")
  public func activeIndex(virtualInterruptID: UInt32) -> Int? {
    for index in 0..<Int(capabilities.listRegisterCount) {
      guard let value = registers[index],
        value.virtualInterruptID == virtualInterruptID, value.state.active
      else { continue }
      return index
    }
    return nil
  }

  /// Whether any implemented register contains the same virtual interrupt in
  /// a pending or active state. Invalid payload bits are maintenance evidence,
  /// not a live interrupt identity. The virtual distributor uses this as a
  /// fail-closed duplicate-injection check; hardware does not deduplicate
  /// list registers.
  @_semantics("tarwin.context.any")
  public func contains(virtualInterruptID: UInt32) -> Bool {
    for index in 0..<Int(capabilities.listRegisterCount) {
      guard let value = registers[index], value.state != .invalid else { continue }
      if value.virtualInterruptID == virtualInterruptID { return true }
    }
    return false
  }

  /// Index and value of the highest-priority pending-only interrupt visible
  /// through `vmcr`, or nil when no candidate exists. The scan is the
  /// architectural acknowledge candidate scan: pending-and-active entries are
  /// not candidates because the same interrupt is already active, disabled
  /// groups do not participate, and ties select the lower list-register index.
  @_semantics("tarwin.context.any")
  public func highestPriorityPending(
    visibleThrough vmcr: ArmVirtualGICVMControl,
    group1: Bool? = nil
  ) -> (index: Int, value: ArmVirtualGICListRegister)? {
    var bestIndex = -1
    var best: ArmVirtualGICListRegister?
    for index in 0..<Int(capabilities.listRegisterCount) {
      guard let value = registers[index], value.state == .pending else { continue }
      if let group1, value.group1 != group1 { continue }
      if value.group1 {
        guard vmcr.group1Enabled else { continue }
      } else {
        guard vmcr.group0Enabled else { continue }
      }
      if let existing = best, value.priority >= existing.priority { continue }
      bestIndex = index
      best = value
    }
    guard let best else { return nil }
    return (bestIndex, best)
  }

  /// Mark one pending register active after the acknowledge decision has
  /// already been made. Returning false performs no mutation.
  @_semantics("tarwin.context.any")
  public mutating func markActive(_ index: Int) -> Bool {
    guard (0..<16).contains(index), index < Int(capabilities.listRegisterCount),
      let value = registers[index], value.state.pending
    else { return false }
    registers[index] = value.replacingState(value.state == .pendingActive ? .pendingActive : .active)
    return true
  }

  /// Clear the active bit of a register while preserving a still-pending
  /// state. A formerly active-only register becomes invalid with its payload
  /// intact, exactly as machine folding must treat an EOI-marked software
  /// interrupt.
  @_semantics("tarwin.context.any")
  public mutating func clearActive(_ index: Int) -> Bool {
    guard (0..<16).contains(index), index < Int(capabilities.listRegisterCount),
      let value = registers[index], value.state.active
    else { return false }
    registers[index] = value.replacingState(value.state.pending ? .pending : .invalid)
    return true
  }

  /// Fold raw state read after a stopped run into this canonical bank. This
  /// is all-or-nothing: any malformed or machine-inconsistent register leaves
  /// the existing bank untouched and returns nil, because half-folded
  /// interrupt state is worse than explicit corruption evidence.
  @_semantics("tarwin.context.any")
  public mutating func foldRawMachineBank(_ rawRegisters: UnsafeBufferPointer<UInt64>) -> Bool {
    guard let replacement = unsafe Self(capabilities: capabilities, rawRegisters: rawRegisters)
    else { return false }
    self = replacement
    return true
  }
}

// MARK: - Architectural priority arithmetic

/// Effective group-one binary-point value after VCBPR.
@_semantics("tarwin.context.any")
public func armVirtualGICEffectiveBinaryPoint1(_ vmcr: ArmVirtualGICVMControl) -> UInt8 {
  vmcr.effectiveBinaryPoint1
}

/// Convert an interrupt priority to the architectural preemption priority
/// for its group. Group zero uses BPR0 + 1 subpriority bits; group one uses
/// its effective BPR1 value. Low subpriority bits are zeroed rather than
/// rounded: numerically lower values remain higher priority exactly as the
/// GIC priority comparison requires.
@_semantics("tarwin.context.any")
public func armVirtualGICPreemptionPriority(
  priority: UInt8,
  group1: Bool,
  vmcr: ArmVirtualGICVMControl
) -> UInt8 {
  let binaryPoint = group1 ? vmcr.effectiveBinaryPoint1 : vmcr.binaryPoint0 + 1
  guard binaryPoint < 8 else { return 0 }
  return priority & (UInt8(0xff) << binaryPoint)
}

/// The active-priority register index and bit index for a preemption
/// priority under machine evidence. Nil means the priority cannot be
/// represented by the implementation's preemption width.
@_semantics("tarwin.context.any")
public func armVirtualGICActivePriorityPosition(
  preemptionPriority: UInt8,
  capabilities: ArmVirtualGICCapabilities
) -> (word: Int, bit: Int)? {
  let normalized = Int(preemptionPriority) >> capabilities.minimumBinaryPoint
  let word = normalized / 32
  guard word < capabilities.activePriorityRegisterCount else { return nil }
  return (word, normalized % 32)
}

/// Fixed-capacity active-priority state for both virtual groups. This is the
/// architected state behind running-priority and acknowledgement decisions;
/// it is not a log of every interrupt ever activated.
public struct ArmVirtualGICActivePriorities: Equatable, Sendable {
  public let capabilities: ArmVirtualGICCapabilities
  private var group0 = InlineArray<4, UInt32>(repeating: 0)
  private var group1 = InlineArray<4, UInt32>(repeating: 0)

  @_semantics("tarwin.context.any")
  public init(capabilities: ArmVirtualGICCapabilities) {
    self.capabilities = capabilities
  }

  /// Compare the four architectural words explicitly; fixed-capacity
  /// InlineArray storage does not yet synthesize Equatable in this toolchain.
  @_semantics("tarwin.context.any")
  public static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.capabilities == rhs.capabilities else { return false }
    for index in 0..<4 {
      guard lhs.group0[index] == rhs.group0[index], lhs.group1[index] == rhs.group1[index]
      else { return false }
    }
    return true
  }

  @_semantics("tarwin.context.any")
  public func words(group1: Bool) -> (UInt32, UInt32, UInt32, UInt32) {
    group1 ? (group1Words()) : (group0[0], group0[1], group0[2], group0[3])
  }

  @_semantics("tarwin.context.any")
  private func group1Words() -> (UInt32, UInt32, UInt32, UInt32) {
    (group1[0], group1[1], group1[2], group1[3])
  }

  /// Decode machine active-priority words through serialized indexed reads.
  /// Indices run over the four architectural words in each group even though
  /// machines implement at most that many; unimplemented words must read as
  /// zero exactly as with a raw machine snapshot.
  @_semantics("tarwin.context.any")
  public init?(
    capabilities: ArmVirtualGICCapabilities,
    readGroup0: (Int) -> UInt64,
    readGroup1: (Int) -> UInt64
  ) {
    self.init(capabilities: capabilities)
    for index in 0..<4 {
      let firstRaw = readGroup0(index)
      let secondRaw = readGroup1(index)
      guard firstRaw <= 0xffff_ffff, secondRaw <= 0xffff_ffff else { return nil }
      let first = UInt32(firstRaw)
      let second = UInt32(secondRaw)
      if index >= capabilities.activePriorityRegisterCount {
        guard first == 0, second == 0 else { return nil }
      }
      group0[index] = first
      group1[index] = second
    }
  }

  /// Decode machine active-priority words. Words outside the implementation
  /// width must be zero, because otherwise they are evidence of a different
  /// preemption-width machine rather than spare software state.
  @_semantics("tarwin.context.any")
  public init?(
    capabilities: ArmVirtualGICCapabilities,
    group0Words: UnsafeBufferPointer<UInt32>,
    group1Words: UnsafeBufferPointer<UInt32>
  ) {
    guard group0Words.count == 4, group1Words.count == 4 else { return nil }
    self.init(capabilities: capabilities)
    for index in 0..<4 {
      let first = unsafe group0Words[index]
      let second = unsafe group1Words[index]
      if index >= capabilities.activePriorityRegisterCount {
        guard first == 0, second == 0 else { return nil }
      }
      group0[index] = first
      group1[index] = second
    }
  }

  /// Highest running preemption priority across both groups, or 0xff when
  /// idle. The bit position is scaled by the implementation's minimum binary
  /// point exactly as the architecture's running-priority construction does.
  @_semantics("tarwin.context.any")
  public var highestActivePriority: UInt8 {
    var base = 0
    for word in 0..<capabilities.activePriorityRegisterCount {
      let bits = group0[word] | group1[word]
      guard bits != 0 else {
        base += 32
        continue
      }
      let position = base + bits.trailingZeroBitCount
      let scaled = position << capabilities.minimumBinaryPoint
      return UInt8(min(scaled, 0xff))
    }
    return 0xff
  }

  /// Set the active-priority bit for an acknowledged interrupt. False means
  /// the priority is outside the implementation width and no bit changed.
  @_semantics("tarwin.context.any")
  public mutating func activate(
    priority: UInt8,
    group1 isGroup1: Bool,
    vmcr: ArmVirtualGICVMControl
  ) -> Bool {
    let preemption = armVirtualGICPreemptionPriority(
      priority: priority, group1: isGroup1, vmcr: vmcr)
    guard let position = armVirtualGICActivePriorityPosition(
      preemptionPriority: preemption, capabilities: capabilities)
    else { return false }
    let mask = UInt32(1) << position.bit
    if isGroup1 {
      group1[position.word] |= mask
    } else {
      group0[position.word] |= mask
    }
    return true
  }

  /// Clear the numerically lowest active-priority bit across both groups and
  /// return its rescaled priority. The architectural scan walks each
  /// implemented active-priority word in order and compares the group-zero
  /// and group-one least-significant active bits in that word; the lower bit
  /// position is the higher priority, with group zero winning an exact tie.
  /// 0xff means there was no active priority to drop.
  @_semantics("tarwin.context.any")
  public mutating func dropHighestActivePriority() -> UInt8 {
    var base = 0
    for word in 0..<capabilities.activePriorityRegisterCount {
      let zeroBits = group0[word]
      let oneBits = group1[word]
      guard zeroBits != 0 || oneBits != 0 else {
        base += 32
        continue
      }
      let zero = zeroBits == 0 ? 32 : zeroBits.trailingZeroBitCount
      let one = oneBits == 0 ? 32 : oneBits.trailingZeroBitCount
      let bit: Int
      if zero <= one {
        bit = zero
        group0[word] &= ~(UInt32(1) << bit)
      } else {
        bit = one
        group1[word] &= ~(UInt32(1) << bit)
      }
      return UInt8(min((base + bit) << capabilities.minimumBinaryPoint, 0xff))
    }
    return 0xff
  }

  /// Whether any active-priority bit is set.
  @_semantics("tarwin.context.any")
  public var isIdle: Bool { highestActivePriority == 0xff }
}

/// The outcome of an architectural virtual-interrupt acknowledgement scan.
/// `spurious` is the CPU-interface completion value 1,023; it is not a
/// deliverable interrupt and therefore never appears in a list register.
public enum ArmVirtualGICAcknowledgeOutcome: Equatable, Sendable {
  case acknowledged(virtualInterruptID: UInt32, listRegister: Int, priority: UInt8)
  case spurious
}

/// Perform the architectural acknowledge candidate scan and atomic state
/// transition over a canonical list-register bank and active-priority bank.
/// The priority mask masks low-priority work, the running priority excludes
/// equal-or-lower preemption levels, group ownership must match the accessed
/// virtual CPU-interface register, and only then does the pending bit become
/// active. Failure leaves both banks untouched.
///
/// This helper models the architectural decision boundary needed by trapped
/// system-register handling and by machine validation. It does not deliver a
/// physical interrupt, complete a virtual distributor state transition, or
/// decide whether an FIQ or IRQ exception is presented; those remain
/// hypervisor composition behavior.
@_semantics("tarwin.context.any")
public func armVirtualGICAcknowledge(
  group1: Bool,
  vmcr: ArmVirtualGICVMControl,
  listRegisters: inout ArmVirtualGICListRegisterBank,
  activePriorities: inout ArmVirtualGICActivePriorities
) -> ArmVirtualGICAcknowledgeOutcome {
  guard let candidate = listRegisters.highestPriorityPending(visibleThrough: vmcr, group1: group1),
    candidate.value.priority < vmcr.priorityMask
  else { return .spurious }
  let preemption = armVirtualGICPreemptionPriority(
    priority: candidate.value.priority, group1: group1, vmcr: vmcr)
  guard activePriorities.highestActivePriority > preemption else { return .spurious }

  var nextListRegisters = listRegisters
  var nextActivePriorities = activePriorities
  guard nextListRegisters.markActive(candidate.index),
    nextActivePriorities.activate(
      priority: candidate.value.priority, group1: group1, vmcr: vmcr)
  else { return .spurious }
  listRegisters = nextListRegisters
  activePriorities = nextActivePriorities
  return .acknowledged(
    virtualInterruptID: candidate.value.virtualInterruptID,
    listRegister: candidate.index,
    priority: candidate.value.priority)
}

// MARK: - End-of-interrupt and deactivation transitions

/// Architectural result of a virtual EOIR write.
public enum ArmVirtualGICEndOfInterruptOutcome: Equatable, Sendable {
  /// The written identifier was one of the architectural special values
  /// 1020...1023. The write is ignored before any priority drop.
  case ignored
  /// No active list register carried the written virtual interrupt. The
  /// priority drop still happened. `incrementsEOICount` is clear for an LPI
  /// because direct-injection pending state is not reconstructed from the
  /// list registers.
  case noActiveInterrupt(droppedPriority: UInt8, incrementsEOICount: Bool)
  /// The interrupt was found but separate-deactivation mode makes EOIR a
  /// priority-drop-only operation for this non-LPI.
  case priorityDropOnly(droppedPriority: UInt8, listRegister: Int)
  /// The interrupt was found, but the accessing group or its preemption
  /// priority did not match the priority just dropped. The mismatched active
  /// state is deliberately left intact.
  case mismatchedActiveEvidence(droppedPriority: UInt8, listRegister: Int)
  /// Deactivation completed in virtual list-register state. A physical
  /// interrupt identifier is present when the HW bit obligates the physical
  /// deactivation side effect at the composition boundary.
  case deactivated(droppedPriority: UInt8, listRegister: Int, physicalInterruptID: UInt32?)
}

/// Architectural result of a virtual DIR write in separate-deactivation mode.
public enum ArmVirtualGICDeactivationOutcome: Equatable, Sendable {
  /// EOImode is clear or the identifier is an LPI, so DIR has no virtual
  /// list-register deactivation work here.
  case notRequired
  /// No active list register carried the identifier; the machine's EOIcount
  /// maintenance evidence must be incremented.
  case noActiveInterrupt
  /// Deactivation completed. A physical interrupt identifier is the exact HW
  /// backing obligation exposed to the composition boundary.
  case deactivated(listRegister: Int, physicalInterruptID: UInt32?)
}

/// Perform a virtual end-of-interrupt write over canonical CPU-interface
/// state. Special identifiers are ignored before any state transition. For
/// every other identifier priority drop happens first and unconditionally,
/// matching the architectural behavior even when no active list-register
/// evidence matches. Deactivation then occurs only when
/// EOImode permits it, group ownership matches and the list register's
/// preemption priority equals the priority just dropped.
///
/// The physical identifier in a `.deactivated` outcome is not optional
/// policy. It is the exact physical DIR obligation created by the LR's HW
/// bit. This helper deliberately does not issue that physical operation:
/// only the composition that owns the physical interrupt controller may order
/// it with device state.
@_semantics("tarwin.context.any")
public func armVirtualGICEndOfInterrupt(
  group1: Bool,
  virtualInterruptID: UInt32,
  vmcr: ArmVirtualGICVMControl,
  listRegisters: inout ArmVirtualGICListRegisterBank,
  activePriorities: inout ArmVirtualGICActivePriorities
) -> ArmVirtualGICEndOfInterruptOutcome {
  guard !armGICIsSpecialID(virtualInterruptID) else { return .ignored }
  let dropped = activePriorities.dropHighestActivePriority()
  guard let index = listRegisters.activeIndex(virtualInterruptID: virtualInterruptID),
    let register = listRegisters.register(index)
  else {
    // In split priority-drop/deactivation mode the deactivation half has
    // not happened yet: a missing non-LPI is counted by the later DIR write,
    // not by this EOIR. LPIs never reconstruct missing active evidence
    // through list registers in either mode.
    let incrementsEOICount = virtualInterruptID < 8192 && !vmcr.endOfInterruptMode
    return .noActiveInterrupt(
      droppedPriority: dropped, incrementsEOICount: incrementsEOICount)
  }

  if vmcr.endOfInterruptMode && virtualInterruptID < 8192 {
    return .priorityDropOnly(droppedPriority: dropped, listRegister: index)
  }

  let preemption = armVirtualGICPreemptionPriority(
    priority: register.priority, group1: group1, vmcr: vmcr)
  guard register.group1 == group1, preemption == dropped else {
    return .mismatchedActiveEvidence(droppedPriority: dropped, listRegister: index)
  }

  guard listRegisters.clearActive(index) else {
    return .mismatchedActiveEvidence(droppedPriority: dropped, listRegister: index)
  }
  return .deactivated(
    droppedPriority: dropped, listRegister: index,
    physicalInterruptID: register.physicalInterruptID)
}

/// Perform the separate virtual deactivation write. Unlike EOIR this never
/// drops active priority. In the combined mode (EOImode clear) or for an LPI
/// the write has no list-register deactivation work at this boundary.
@_semantics("tarwin.context.any")
public func armVirtualGICDeactivate(
  virtualInterruptID: UInt32,
  vmcr: ArmVirtualGICVMControl,
  listRegisters: inout ArmVirtualGICListRegisterBank
) -> ArmVirtualGICDeactivationOutcome {
  guard vmcr.endOfInterruptMode, virtualInterruptID < 8192 else { return .notRequired }
  guard let index = listRegisters.activeIndex(virtualInterruptID: virtualInterruptID),
    let register = listRegisters.register(index)
  else { return .noActiveInterrupt }
  guard listRegisters.clearActive(index) else { return .noActiveInterrupt }
  return .deactivated(listRegister: index, physicalInterruptID: register.physicalInterruptID)
}

// MARK: - Maintenance-control composition

/// Whether group transition maintenance state is representable on this
/// machine. ICH_VTR_EL2.TDS is the only evidence for the four group
/// transition conditions; without it the hypervisor must not enable the four
/// corresponding ICH_HCR bits.
@_semantics("tarwin.context.any")
public func armVirtualGICGroupTransitionControlAdmitted(
  controlWriteValue: UInt64,
  capabilities: ArmVirtualGICCapabilities
) -> Bool {
  let transitionBits = ArmVirtualGICHypervisorControl.group1DisableInterruptEnable
    | ArmVirtualGICHypervisorControl.group1EnableInterruptEnable
    | ArmVirtualGICHypervisorControl.group0DisableInterruptEnable
    | ArmVirtualGICHypervisorControl.group0EnableInterruptEnable
  return controlWriteValue & transitionBits == 0 || capabilities.supportsGroupTransitionMaintenance
}

/// Machine admission of one complete writeable hypervisor-control value.
/// Reserved bits never reach hardware; feature-controlled bits require the
/// exact ICH_VTR evidence that makes them exist.
@_semantics("tarwin.context.any")
public func armVirtualGICHypervisorControlAdmitted(
  controlWriteValue: UInt64,
  capabilities: ArmVirtualGICCapabilities
) -> Bool {
  guard controlWriteValue & ~ArmVirtualGICHypervisorControl.controlMask == 0 else { return false }
  return armVirtualGICGroupTransitionControlAdmitted(
    controlWriteValue: controlWriteValue, capabilities: capabilities)
}

// MARK: - Privileged machine access

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_ich_read_vtr") private func ichReadVTR() -> UInt64
  @_extern(c, "tarwin_aarch64_ich_read_vmcr") private func ichReadVMCR() -> UInt64
  @_extern(c, "tarwin_aarch64_ich_write_vmcr") private func ichWriteVMCR(_ value: UInt64)
  @_extern(c, "tarwin_aarch64_ich_read_hcr") private func ichReadHCR() -> UInt64
  @_extern(c, "tarwin_aarch64_ich_write_hcr") private func ichWriteHCR(_ value: UInt64)
  @_extern(c, "tarwin_aarch64_ich_read_misr") private func ichReadMISR() -> UInt64
  @_extern(c, "tarwin_aarch64_ich_read_eisr") private func ichReadEISR() -> UInt64
  @_extern(c, "tarwin_aarch64_ich_read_elrsr") private func ichReadELRSR() -> UInt64
  @_extern(c, "tarwin_aarch64_ich_read_lr") private func ichReadLR(_ index: UInt64) -> UInt64
  @_extern(c, "tarwin_aarch64_ich_write_lr") private func ichWriteLR(_ index: UInt64, _ value: UInt64)
  @_extern(c, "tarwin_aarch64_ich_read_apr") private func ichReadAPR(
    _ group1: UInt64, _ index: UInt64) -> UInt64
  @_extern(c, "tarwin_aarch64_ich_write_apr") private func ichWriteAPR(
    _ group1: UInt64, _ index: UInt64, _ value: UInt64)

  /// Serialized local-machine access to the virtual GIC CPU interface. Every
  /// caller must already own the current EL2 CPU and the vCPU residency or
  /// stopped-vCPU serialization that makes these hypervisor registers mean the
  /// intended virtual machine. These functions do not publish a vCPU, switch
  /// its redistributor/vPE residency or sequence physical backing.
  public enum ArmVirtualGICMachineInterface {
    /// Read and validate this CPU's exact ICH_VTR_EL2 evidence.
    @_semantics("tarwin.context.any")
    public static func readCapabilities() -> ArmVirtualGICCapabilities? {
      ArmVirtualGICCapabilities(rawValue: ichReadVTR())
    }

    @_semantics("tarwin.context.any")
    public static func readVMControl() -> ArmVirtualGICVMControl? {
      ArmVirtualGICVMControl(rawValue: ichReadVMCR())
    }

    /// Write exact baseline VMCR state. Reserved bits are impossible by
    /// construction because `ArmVirtualGICVMControl` exposes only canonical
    /// architectural fields.
    @_semantics("tarwin.context.any")
    public static func writeVMControl(_ value: ArmVirtualGICVMControl) {
      ichWriteVMCR(value.rawValue)
    }

    @_semantics("tarwin.context.any")
    public static func readHypervisorControl() -> ArmVirtualGICHypervisorControl? {
      ArmVirtualGICHypervisorControl(rawValue: ichReadHCR())
    }

    /// Write HCR state. EOIcount is machine state, so normal control updates
    /// should pass `readHypervisorControl()?.replacingControlBits(...)` after
    /// proving the readback rather than constructing a zero-count value by
    /// accident.
    @_semantics("tarwin.context.any")
    public static func writeHypervisorControl(_ value: ArmVirtualGICHypervisorControl) {
      ichWriteHCR(value.rawValue)
    }

    /// Replace writeable maintenance controls while preserving the exact
    /// machine EOIcount read in the same serialized local-CPU section.
    /// Returns false when the machine value is malformed or the requested
    /// control bits are not admitted by machine evidence; no write occurs.
    @_semantics("tarwin.context.any")
    public static func replaceHypervisorControlBits(
      _ controlWriteValue: UInt64,
      capabilities: ArmVirtualGICCapabilities
    ) -> Bool {
      guard armVirtualGICHypervisorControlAdmitted(
        controlWriteValue: controlWriteValue, capabilities: capabilities),
        let current = readHypervisorControl()
      else { return false }
      writeHypervisorControl(current.replacingControlBits(controlWriteValue))
      return true
    }

    @_semantics("tarwin.context.any")
    public static func readMaintenanceStatus() -> ArmVirtualGICMaintenanceStatus? {
      ArmVirtualGICMaintenanceStatus(registerValue: ichReadMISR())
    }

    /// Raw ICH_EISR_EL2 lane, cropped to the canonical sixteen-bit list-register
    /// position space. Higher machine bits are reserved architectural evidence.
    @_semantics("tarwin.context.any")
    public static func readEndOfInterruptStatus() -> UInt16? {
      let value = ichReadEISR()
      guard value <= 0xffff else { return nil }
      return UInt16(value)
    }

    /// Raw ICH_ELRSR_EL2 lane, cropped likewise.
    @_semantics("tarwin.context.any")
    public static func readEmptyListRegisterStatus() -> UInt16? {
      let value = ichReadELRSR()
      guard value <= 0xffff else { return nil }
      return UInt16(value)
    }

    /// Read one architectural list register exactly. Nil means the index is
    /// outside the sixteen architectural slots or the machine evidence is
    /// malformed for Tarwin's canonical decoder.
    @_semantics("tarwin.context.any")
    public static func readListRegister(_ index: Int) -> ArmVirtualGICListRegister? {
      guard (0..<16).contains(index) else { return nil }
      return ArmVirtualGICListRegister(rawValue: ichReadLR(UInt64(index)))
    }

    /// Read and validate a complete canonical bank for the supplied machine
    /// evidence. Slots outside the implemented count are read as architectural
    /// zero rather than accessed, while any nonzero foreign evidence in the
    /// canonical sixteen-slot readback is rejected by the bank initializer.
    /// Nil means machine state is malformed or belongs to a different shape.
    @_semantics("tarwin.context.any")
    public static func readListRegisterBank(
      capabilities: ArmVirtualGICCapabilities
    ) -> ArmVirtualGICListRegisterBank? {
      ArmVirtualGICListRegisterBank(capabilities: capabilities) { index in
        index < Int(capabilities.listRegisterCount) ? ichReadLR(UInt64(index)) : 0
      }
    }

    /// Write one canonical list-register value after machine admission.
    /// Passing nil writes the exact zero invalid register. False performs no
    /// machine write.
    @_semantics("tarwin.context.any")
    public static func writeListRegister(
      _ index: Int,
      _ value: ArmVirtualGICListRegister?,
      capabilities: ArmVirtualGICCapabilities
    ) -> Bool {
      guard (0..<16).contains(index), index < Int(capabilities.listRegisterCount)
      else { return false }
      if let value {
        guard value.admitted(by: capabilities) else { return false }
        ichWriteLR(UInt64(index), value.rawValue)
      } else {
        ichWriteLR(UInt64(index), 0)
      }
      return true
    }

    /// Publish every implemented list register in architectural index order.
    /// Unimplemented architectural slots are not accessed. This is only the
    /// register-transfer half of publication; VMCR/APR/HCR ordering and vCPU
    /// residency remain caller serialization proofs.
    @_semantics("tarwin.context.any")
    public static func writeListRegisterBank(_ bank: ArmVirtualGICListRegisterBank) {
      for index in 0..<Int(bank.capabilities.listRegisterCount) {
        ichWriteLR(UInt64(index), bank.rawRegister(index) ?? 0)
      }
    }

    /// Read one virtual active-priority word. `group1` selects ICH_AP1Rn;
    /// clear selects ICH_AP0Rn. Nil means the index is outside the four
    /// architectural words.
    @_semantics("tarwin.context.any")
    public static func readActivePriority(group1: Bool, index: Int) -> UInt32? {
      guard (0..<4).contains(index) else { return nil }
      let value = ichReadAPR(group1 ? 1 : 0, UInt64(index))
      guard value <= 0xffff_ffff else { return nil }
      return UInt32(value)
    }

    /// Read and validate the canonical active-priority state for the supplied
    /// machine evidence. Unimplemented architectural words are read as zero
    /// rather than accessed; malformed foreign nonzero evidence fails the
    /// canonical initializer.
    @_semantics("tarwin.context.any")
    public static func readActivePriorities(
      capabilities: ArmVirtualGICCapabilities
    ) -> ArmVirtualGICActivePriorities? {
      ArmVirtualGICActivePriorities(
        capabilities: capabilities,
        readGroup0: { index in
          guard index < capabilities.activePriorityRegisterCount else { return 0 }
          return ichReadAPR(0, UInt64(index))
        },
        readGroup1: { index in
          guard index < capabilities.activePriorityRegisterCount else { return 0 }
          return ichReadAPR(1, UInt64(index))
        })
    }

    /// Publish every implemented active-priority word in architectural word
    /// order. This transfer is not a residency or atomicity proof: the caller
    /// must serialize the stopped/resident vCPU and order APR publication
    /// relative to VMCR, list registers and HCR for the architectural state
    /// transition it is performing.
    @_semantics("tarwin.context.any")
    public static func writeActivePriorities(_ priorities: ArmVirtualGICActivePriorities) {
      let group0Words = priorities.words(group1: false)
      let group1Words = priorities.words(group1: true)
      for index in 0..<priorities.capabilities.activePriorityRegisterCount {
        let zeroWord: UInt32
        let oneWord: UInt32
        switch index {
        case 0:
          zeroWord = group0Words.0
          oneWord = group1Words.0
        case 1:
          zeroWord = group0Words.1
          oneWord = group1Words.1
        case 2:
          zeroWord = group0Words.2
          oneWord = group1Words.2
        default:
          zeroWord = group0Words.3
          oneWord = group1Words.3
        }
        ichWriteAPR(0, UInt64(index), UInt64(zeroWord))
        ichWriteAPR(1, UInt64(index), UInt64(oneWord))
      }
    }

    /// Write one active-priority word after proving it is implemented by the
    /// machine's preemption width. False performs no access.
    @_semantics("tarwin.context.any")
    public static func writeActivePriority(
      group1: Bool,
      index: Int,
      value: UInt32,
      capabilities: ArmVirtualGICCapabilities
    ) -> Bool {
      guard (0..<4).contains(index), index < capabilities.activePriorityRegisterCount
      else { return false }
      ichWriteAPR(group1 ? 1 : 0, UInt64(index), UInt64(value))
      return true
    }

    /// Capture the complete stopped CPU-interface state for one machine
    /// shape. The caller must already serialize the stopped vCPU and own the
    /// hypervisor registers on this CPU; the architecture supplies no atomic
    /// multi-register sample. The machine's ICH_VTR evidence is reread and
    /// must exactly equal the supplied shape before any payload register is
    /// sampled. Nil means any register carried malformed or cross-shape
    /// evidence, in which case no partial canonical state is manufactured.
    @_semantics("tarwin.context.any")
    public static func captureCpuInterfaceState(
      capabilities: ArmVirtualGICCapabilities
    ) -> ArmVirtualGICCpuInterfaceState? {
      guard readCapabilities() == capabilities,
        let vmControl = readVMControl(),
        let hypervisorControl = readHypervisorControl(),
        let listRegisters = readListRegisterBank(capabilities: capabilities),
        let activePriorities = readActivePriorities(capabilities: capabilities)
      else { return nil }
      return ArmVirtualGICCpuInterfaceState(
        capabilities: capabilities,
        vmControl: vmControl,
        hypervisorControl: hypervisorControl,
        listRegisters: listRegisters,
        activePriorities: activePriorities)
    }

    /// Capture the complete stopped CPU-interface state directly in the
    /// canonical fixed-width snapshot format.
    @_semantics("tarwin.context.any")
    public static func captureCpuInterfaceSnapshot(
      capabilities: ArmVirtualGICCapabilities
    ) -> ArmVirtualGICCpuInterfaceSnapshot? {
      guard let state = captureCpuInterfaceState(capabilities: capabilities)
      else { return nil }
      return state.snapshot
    }

    /// Publish one coherent stopped CPU-interface state and prove the exact
    /// machine image by readback. The machine's ICH_VTR evidence must exactly
    /// equal the state's fixed shape before the first payload write. Active-
    /// priority and list-register payloads are installed before the VMCR/HCR
    /// control images so the control halves are the last architectural state
    /// to become visible. This ordering is not a residency or maintenance-
    /// quiescence proof: the caller must stop the vCPU, own this CPU's
    /// hypervisor registers and prevent entry or live maintenance delivery
    /// for the whole transfer.
    ///
    /// False after validation means the machine rejected or failed to retain
    /// part of the exact image. As with every multi-register publication the
    /// transfer cannot be rolled back atomically, so the caller must treat the
    /// vCPU's machine context as unenterable until it has repaired or
    /// discarded that context.
    @_semantics("tarwin.context.any")
    @discardableResult
    public static func publishCpuInterfaceState(
      _ state: ArmVirtualGICCpuInterfaceState
    ) -> Bool {
      let capabilities = state.capabilities
      guard readCapabilities() == capabilities,
        armVirtualGICVMControlAdmitted(state.vmControl, capabilities: capabilities),
        armVirtualGICHypervisorControlAdmitted(
          controlWriteValue: state.hypervisorControl.controlWriteValue,
          capabilities: capabilities)
      else { return false }

      writeActivePriorities(state.activePriorities)
      writeListRegisterBank(state.listRegisters)
      writeVMControl(state.vmControl)
      writeHypervisorControl(state.hypervisorControl)
      guard let readback = captureCpuInterfaceState(capabilities: capabilities)
      else { return false }
      return readback == state
    }

    /// Publish one already validated canonical snapshot. The image is
    /// restored as one whole architectural value before the first machine
    /// write; malformed input can therefore never produce a partial transfer.
    @_semantics("tarwin.context.any")
    @discardableResult
    public static func publishCpuInterfaceSnapshot(
      _ snapshot: ArmVirtualGICCpuInterfaceSnapshot
    ) -> Bool {
      publishCpuInterfaceState(snapshot.restore())
    }
  }
#endif
