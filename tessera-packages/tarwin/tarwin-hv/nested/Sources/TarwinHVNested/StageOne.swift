/// The stage-one translation a guest hypervisor selected for an inner guest.
/// The packed configuration word is deliberately architecture-neutral in
/// shape so the register page has one layout on every port:
///
/// - bits 0...7: virtual-address bits on aarch64, levels on x64 and rv64
/// - bits 8...15: physical-address bits
/// - bit 16: hardware access-flag/accessed-and-dirty updates
/// - bit 17: aarch64 dirty-bit management, x64 CR0.WP, rv64 SUM
/// - bit 18: aarch64 WXN, x64 NXE, rv64 Zicfiss shadow-stack memory
/// - bit 19: aarch64 FEAT_LPA2 output addresses, x64 SMEP, rv64 Svnapot
/// - bit 20: aarch64 FEAT_BTI guarded pages, x64 SMAP, rv64 Svpbmt
/// - bit 21: x64 CR4.PKE user protection keys, rv64 Svrsw60t59b
/// - bit 22: x64 CR4.CET shadow-stack memory
/// - bits 21...28: aarch64 translation-granule shift (12 or 14)
///
/// Every bit not named here is reserved and must be zero. This packing is a
/// Tarwin nested-virtualization contract, not a hardware descriptor format.
public enum NestedStageOneDescription: Equatable, Sendable {
  case arm(configuration: ArmStageOneConfiguration, rootIntermediateAddress: UInt64)
  case x64(configuration: X64StageOneConfiguration, rootIntermediateAddress: UInt64)
  case rv64(configuration: RVStageOneConfiguration, rootIntermediateAddress: UInt64)

  public var rootIntermediateAddress: UInt64 {
    switch self {
    case .arm(_, let root), .x64(_, let root), .rv64(_, let root): root
    }
  }

  public var mode: UInt64 {
    switch self {
    case .arm: 1
    case .x64: 2
    case .rv64: 3
    }
  }

  public var packedConfiguration: UInt64 {
    switch self {
    case .arm(let configuration, _):
      var value = UInt64(configuration.virtualBits) | UInt64(configuration.physicalBits) << 8
      if configuration.accessFlagUpdate { value |= 1 << 16 }
      if configuration.dirtyBitManagement { value |= 1 << 17 }
      if configuration.writeExecuteNever { value |= 1 << 18 }
      if configuration.largePhysicalAddresses { value |= 1 << 19 }
      if configuration.guardedPages { value |= 1 << 20 }
      value |= UInt64(configuration.granuleShift) << 21
      return value
    case .x64(let configuration, _):
      var value = UInt64(configuration.levels) | UInt64(configuration.physicalBits) << 8
      if configuration.accessAndDirtyBits { value |= 1 << 16 }
      if configuration.writeProtect { value |= 1 << 17 }
      if configuration.nxe { value |= 1 << 18 }
      if configuration.smep { value |= 1 << 19 }
      if configuration.smap { value |= 1 << 20 }
      if configuration.protectionKeys { value |= 1 << 21 }
      if configuration.shadowStack { value |= 1 << 22 }
      return value
    case .rv64(let configuration, _):
      var value = UInt64(configuration.levels) | UInt64(configuration.physicalBits) << 8
      if configuration.accessAndDirtyBits { value |= 1 << 16 }
      if configuration.supervisorUserMemoryAccess { value |= 1 << 17 }
      if configuration.shadowStack { value |= 1 << 18 }
      if configuration.svnapot { value |= 1 << 19 }
      if configuration.svpbmt { value |= 1 << 20 }
      if configuration.softwareBits60To59 { value |= 1 << 21 }
      return value
    }
  }

  static func hasValidRoot(
    mode: UInt64, packedConfiguration: UInt64, rootIntermediateAddress: UInt64
  ) -> Bool {
    let rootAlignment: UInt64
    switch mode {
    case 1:
      let granuleShift = UInt8(truncatingIfNeeded: packedConfiguration >> 21)
      rootAlignment = granuleShift == 14 ? 16384 : 4096
    case 2, 3:
      rootAlignment = 4096
    default:
      return false
    }
    let physicalBits = UInt8(truncatingIfNeeded: packedConfiguration >> 8)
    // This preflight runs before architecture configuration validation, so an
    // out-of-range width must be refused here rather than becoming an invalid
    // shift while malformed control is being classified.
    guard physicalBits < 64 else { return false }
    return nestedAligned(rootIntermediateAddress, to: rootAlignment)
      && rootIntermediateAddress >> UInt64(physicalBits) == 0
  }

  public init?(mode: UInt64, packedConfiguration: UInt64, rootIntermediateAddress: UInt64) {
    // A root table address is part of the control image, not a faulting
    // guest access: an address whose low bits cannot select a naturally
    // aligned root table or whose high bits exceed the admitted physical
    // width is malformed before an inner CPU is formed. Keep the walkers'
    // own guards as well because they are public walkers, but never let
    // control reach them in that state.
    guard Self.hasValidRoot(
      mode: mode, packedConfiguration: packedConfiguration,
      rootIntermediateAddress: rootIntermediateAddress)
    else { return nil }
    let first = UInt8(truncatingIfNeeded: packedConfiguration)
    let physical = UInt8(truncatingIfNeeded: packedConfiguration >> 8)
    let flag = { (bit: UInt64) in packedConfiguration & (1 << bit) != 0 }
    switch mode {
    case 1:
      // Bit 19 is aarch64's FEAT_LPA2 evidence and bit 20 its FEAT_BTI
      // guarded-page evidence. The granule shift alone owns bits 21...28;
      // silently ignoring either remaining reserved bit would admit malformed
      // control that no architectural configuration encodes.
      let armNamedBits = (UInt64(1) << 21) - 1 | UInt64(0xff) << 21
      guard packedConfiguration & ~armNamedBits == 0 else { return nil }
      let configuration = ArmStageOneConfiguration(
        virtualBits: first, physicalBits: physical,
        granuleShift: UInt8(truncatingIfNeeded: packedConfiguration >> 21),
        accessFlagUpdate: flag(16), dirtyBitManagement: flag(17),
        writeExecuteNever: flag(18), largePhysicalAddresses: flag(19),
        guardedPages: flag(20))
      guard configuration.valid,
        rootIntermediateAddress >> UInt64(configuration.physicalBits) == 0
      else { return nil }
      self = .arm(configuration: configuration, rootIntermediateAddress: rootIntermediateAddress)
    case 2:
      // Bit 21 is x64 CR4.PKE evidence and bit 22 its CR4.CET shadow-stack
      // evidence. Higher bits remain reserved so malformed control cannot
      // smuggle a future encoding into the page.
      guard packedConfiguration >> 23 == 0 else { return nil }
      let configuration = X64StageOneConfiguration(
        levels: first, physicalBits: physical, nxe: flag(18),
        writeProtect: flag(17), smep: flag(19), smap: flag(20),
        protectionKeys: flag(21), shadowStack: flag(22), accessAndDirtyBits: flag(16))
      guard configuration.valid,
        rootIntermediateAddress >> UInt64(configuration.physicalBits) == 0
      else { return nil }
      self = .x64(configuration: configuration, rootIntermediateAddress: rootIntermediateAddress)
    case 3:
      // Bits 18...21 are the rv64 optional-memory exposures; every higher
      // bit remains reserved so malformed control cannot smuggle a future
      // encoding into a version-one register page.
      guard packedConfiguration >> 22 == 0 else { return nil }
      let configuration = RVStageOneConfiguration(
        levels: first, physicalBits: physical,
        supervisorUserMemoryAccess: flag(17), accessAndDirtyBits: flag(16),
        shadowStack: flag(18), svnapot: flag(19), svpbmt: flag(20),
        softwareBits60To59: flag(21))
      guard configuration.valid,
        rootIntermediateAddress >> UInt64(configuration.physicalBits) == 0
      else { return nil }
      self = .rv64(configuration: configuration, rootIntermediateAddress: rootIntermediateAddress)
    default:
      return nil
    }
  }

  public func translate<M: NestedPhysicalMemory, S: NestedStageTwoSpace>(
    virtualAddress: UInt64,
    operation: NestedMemoryOperation,
    privilege: NestedPrivilege,
    stage2: S,
    memory: M,
    protectionKey: UInt32 = 0
  ) -> NestedTranslation {
    switch self {
    case .arm(let configuration, let root):
      return ArmStageOneWalker(configuration: configuration).translate(
        virtualAddress: virtualAddress, rootIntermediateAddress: root,
        operation: operation, privilege: privilege, stage2: stage2, memory: memory)
    case .x64(let configuration, let root):
      return X64StageOneWalker(configuration: configuration).translate(
        virtualAddress: virtualAddress, rootIntermediateAddress: root,
        operation: operation, privilege: privilege, stage2: stage2, memory: memory,
        protectionKey: protectionKey)
    case .rv64(let configuration, let root):
      return RVStageOneWalker(configuration: configuration).translate(
        virtualAddress: virtualAddress, rootIntermediateAddress: root,
        operation: operation, privilege: privilege, stage2: stage2, memory: memory)
    }
  }
}

/// The two translation-table banks of an AArch64 stage-one regime. TTBR0
/// translates the low canonical half and TTBR1 the high canonical half; an
/// address in the hole between them faults before either table is read. The
/// two banks have independent widths, feature evidence and roots exactly as
/// the architecture's TCR/TTBR pair does.
public struct ArmStageOneBank: Equatable, Sendable {
  public let lowConfiguration: ArmStageOneConfiguration
  public let lowRootIntermediateAddress: UInt64
  public let highConfiguration: ArmStageOneConfiguration
  public let highRootIntermediateAddress: UInt64

  public init?(
    lowConfiguration: ArmStageOneConfiguration,
    lowRootIntermediateAddress: UInt64,
    highConfiguration: ArmStageOneConfiguration,
    highRootIntermediateAddress: UInt64
  ) {
    guard lowConfiguration.valid, highConfiguration.valid,
      NestedStageOneDescription.hasValidRoot(
        mode: 1, packedConfiguration: NestedStageOneDescription.arm(
          configuration: lowConfiguration,
          rootIntermediateAddress: lowRootIntermediateAddress).packedConfiguration,
        rootIntermediateAddress: lowRootIntermediateAddress),
      NestedStageOneDescription.hasValidRoot(
        mode: 1, packedConfiguration: NestedStageOneDescription.arm(
          configuration: highConfiguration,
          rootIntermediateAddress: highRootIntermediateAddress).packedConfiguration,
        rootIntermediateAddress: highRootIntermediateAddress)
    else { return nil }
    self.lowConfiguration = lowConfiguration
    self.lowRootIntermediateAddress = lowRootIntermediateAddress
    self.highConfiguration = highConfiguration
    self.highRootIntermediateAddress = highRootIntermediateAddress
  }

  public init?(low: NestedStageOneDescription, high: NestedStageOneDescription) {
    guard case .arm(let lowConfiguration, let lowRoot) = low,
      case .arm(let highConfiguration, let highRoot) = high
    else { return nil }
    self.init(
      lowConfiguration: lowConfiguration, lowRootIntermediateAddress: lowRoot,
      highConfiguration: highConfiguration, highRootIntermediateAddress: highRoot)
  }

  /// Translate through the canonical half that owns `virtualAddress`. The
  /// canonical test is part of bank selection, so an address in neither
  /// half is a stage-one non-canonical fault rather than a missing low or
  /// high table entry. When a half owns the address its walker performs the
  /// complete radix-table walk, including hierarchical permissions and
  /// access-state updates.
  public func translate<M: NestedPhysicalMemory, S: NestedStageTwoSpace>(
    virtualAddress: UInt64,
    operation: NestedMemoryOperation,
    privilege: NestedPrivilege,
    stage2: S,
    memory: M
  ) -> NestedTranslation {
    let lowWalker = ArmStageOneWalker(configuration: lowConfiguration)
    if lowWalker.canonical(virtualAddress, region: .low) {
      return lowWalker.translate(
        virtualAddress: virtualAddress, rootIntermediateAddress: lowRootIntermediateAddress,
        operation: operation, privilege: privilege, stage2: stage2, memory: memory,
        region: .low)
    }
    let highWalker = ArmStageOneWalker(configuration: highConfiguration)
    if highWalker.canonical(virtualAddress, region: .high) {
      return highWalker.translate(
        virtualAddress: virtualAddress, rootIntermediateAddress: highRootIntermediateAddress,
        operation: operation, privilege: privilege, stage2: stage2, memory: memory,
        region: .high)
    }
    return .fault(.nonCanonical(virtualAddress))
  }
}
