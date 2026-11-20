/// GICv3/GICv4.1 architectural facts used by the interrupt composition.
/// The encodings in this file are the non-secure affinity-routing form: Tarwin
/// does not use the legacy GICv2-compatible distributor mode.
public enum ArmGICInterruptClass: UInt8, Sendable {
  case sgi = 0
  case ppi = 1
  case spi = 2
  case extendedPPI = 3
  case extendedSPI = 4
  case lpi = 5
}

/// Classify an architectural INTID. IDs 1020...1023 are special CPU-interface
/// values (for example spurious interrupt 1023), never wires or MSI IDs.
public func armGICInterruptClass(_ id: UInt32) -> ArmGICInterruptClass? {
  switch id {
  case 0...15: return .sgi
  case 16...31: return .ppi
  case 32...1019: return .spi
  case 1056...1119: return .extendedPPI
  case 4096...6143: return .extendedSPI
  case 8192...0x00ff_ffff: return .lpi
  default: return nil
  }
}

public func armGICIsSpecialID(_ id: UInt32) -> Bool {
  (1020...1027).contains(id)
}

public func armGICIndexedBit(_ id: UInt32) -> (word: UInt32, mask: UInt32)? {
  guard armGICInterruptClass(id) != nil else { return nil }
  return (id / 32, UInt32(1) << (id & 31))
}

/// Distributor register offsets in the non-secure affinity-routing view.
public enum ArmGICDistributorOffset: UInt64, Sendable {
  case control = 0x0000
  case typer = 0x0004
  case implementer = 0x0008
  case typer2 = 0x000c
  case status = 0x0010
  case setSPI = 0x0040
  case clearSPI = 0x0048
  case group = 0x0080
  case enableSet = 0x0100
  case enableClear = 0x0180
  case pendingSet = 0x0200
  case pendingClear = 0x0280
  case activeSet = 0x0300
  case activeClear = 0x0380
  case priority = 0x0400
  case configuration = 0x0c00
  case groupModifier = 0x0d00
  case extendedGroup = 0x1000
  case extendedEnableSet = 0x1200
  case extendedEnableClear = 0x1400
  case extendedPendingSet = 0x1600
  case extendedPendingClear = 0x1800
  case extendedActiveSet = 0x1a00
  case extendedActiveClear = 0x1c00
  case extendedPriority = 0x2000
  case extendedConfiguration = 0x3000
  case router = 0x6000
  case extendedRouter = 0x8000
  case peripheralID2 = 0xffe8
}

public struct ArmGICDistributorTyper: Equatable, Sendable {
  public let rawValue: UInt32

  public init(rawValue: UInt32) { self.rawValue = rawValue }

  public var interruptIDBits: UInt8 { UInt8(((rawValue >> 19) & 0x1f) + 1) }
  public var supportsLPIs: Bool { rawValue & (1 << 17) != 0 }
  public var supportsMessageBasedInterrupts: Bool { rawValue & (1 << 16) != 0 }
  public var supportsExtendedSPIs: Bool { rawValue & (1 << 8) != 0 }
  public var rangeSelectorSupport: Bool { rawValue & (1 << 26) != 0 }

  /// Number of ordinary SPI interrupt IDs, counting in blocks of 32.
  public var spiCount: UInt32 { ((rawValue & 0x1f) + 1) * 32 }

  /// Number of extended SPIs in the extended numbering space, zero when absent.
  public var extendedSPICount: UInt32 {
    guard supportsExtendedSPIs else { return 0 }
    return (((rawValue >> 27) & 0x1f) + 1) * 32
  }
}

public enum ArmGICDistributorControl {
  public static let registerWritePending: UInt32 = 1 << 31
  public static let noActiveSGIRequired: UInt32 = 1 << 8
  public static let disableSecurity: UInt32 = 1 << 6
  public static let affinityRoutingNonSecure: UInt32 = 1 << 4
  public static let enableGroup1Affinity: UInt32 = 1 << 1
  public static let enableGroup1: UInt32 = 1 << 0

  /// The normal Tarwin non-secure affinity-routing distributor control value.
  /// Security policy and the nASSGI request remain composition decisions and
  /// are deliberately not hidden in this constant.
  public static let tarwinBase: UInt32 =
    affinityRoutingNonSecure | enableGroup1Affinity | enableGroup1
}

/// One MPIDR affinity value in the form used by GIC affinity routing.
public struct ArmGICAffinity: Equatable, Sendable {
  public let aff0: UInt8
  public let aff1: UInt8
  public let aff2: UInt8
  public let aff3: UInt8

  public init?(aff0: UInt8, aff1: UInt8, aff2: UInt8, aff3: UInt8) {
    self.aff0 = aff0
    self.aff1 = aff1
    self.aff2 = aff2
    self.aff3 = aff3
  }

  /// Extract the architectural affinity fields from MPIDR_EL1. MPIDR bit 31
  /// is the multiprocessing-extension marker and is not part of affinity.
  public init(mpidr: UInt64) {
    aff0 = UInt8(mpidr & 0xff)
    aff1 = UInt8((mpidr >> 8) & 0xff)
    aff2 = UInt8((mpidr >> 16) & 0xff)
    aff3 = UInt8((mpidr >> 32) & 0xff)
  }

  public var routerValue: UInt64 {
    UInt64(aff0) | UInt64(aff1) << 8 | UInt64(aff2) << 16 | UInt64(aff3) << 32
  }
}

/// Validate and encode one ICC_SGI1R_EL1 value for an interrupt routed to a
/// target list in one affinity cluster. Target-list bit n names Aff0 value
/// `(rangeSelector << 4) + n`, where the range selector is the high nibble of
/// `affinity.aff0`. Every target in the list must share that high nibble and
/// all of Aff1...Aff3; membership and CPU serialization are composition
/// invariants because one register value cannot encode a cross-cluster mask.
///
/// SGIs are the architectural IPI mechanism used by §18.3. This helper does
/// not assign Tarwin's rescheduling, remote-call or stop interrupt numbers;
/// the scheduler composition owns that policy. `rangeSelectorsSupported` is
/// the intersection of the local CPU interface's RSS capability and the
/// distributor's RSS capability. A nonzero range without both capabilities is
/// architecturally constrained-unpredictable on some implementations, so it is
/// rejected rather than silently truncated to the wrong target cluster.
public func armGICSGI1RTargetListValue(
  interrupt: UInt8, affinity: ArmGICAffinity, targetList: UInt16,
  rangeSelectorsSupported: Bool
) -> UInt64? {
  let rangeSelector = affinity.aff0 >> 4
  guard interrupt < 16, targetList != 0,
    rangeSelector == 0 || rangeSelectorsSupported
  else { return nil }
  return UInt64(targetList)
    | UInt64(affinity.aff1) << 16
    | UInt64(interrupt) << 24
    | UInt64(affinity.aff2) << 32
    | UInt64(rangeSelector) << 44
    | UInt64(affinity.aff3) << 48
}

/// Encode a single-target IPI. This is the common scheduler form and is exact
/// for every Aff0 width: the low nibble selects the target-list bit and the
/// high nibble selects the architected range.
public func armGICSGI1RSingleTargetValue(
  interrupt: UInt8, affinity: ArmGICAffinity, rangeSelectorsSupported: Bool
) -> UInt64? {
  armGICSGI1RTargetListValue(
    interrupt: interrupt, affinity: affinity,
    targetList: UInt16(1) << (affinity.aff0 & 15),
    rangeSelectorsSupported: rangeSelectorsSupported)
}

/// Encode an IRM=1 group-one SGI, routed to every CPU except the sender. The
/// affinity, target-list and range-selector fields are zero because they do
/// not participate in IRM=1 routing.
public func armGICSGI1RBroadcastValue(interrupt: UInt8) -> UInt64? {
  guard interrupt < 16 else { return nil }
  return UInt64(interrupt) << 24 | UInt64(1) << 40
}

public enum ArmGICSPIMode: UInt8, Sendable {
  case oneTarget = 0
  case anyTarget = 1
}

public func armGICRouterValue(_ affinity: ArmGICAffinity, mode: ArmGICSPIMode) -> UInt64 {
  affinity.routerValue | (mode == .anyTarget ? UInt64(1) << 31 : 0)
}

/// GICD_IROUTER is indexed by the architectural SPI interrupt ID (32...1019),
/// not by the zero-based SPI number. Extended routers use the zero-based ESPI index.
public func armGICRouterOffset(forSPI id: UInt32) -> UInt64? {
  guard armGICInterruptClass(id) == .spi else { return nil }
  return ArmGICDistributorOffset.router.rawValue + UInt64(id) * 8
}

public func armGICExtendedRouterOffset(forExtendedSPI id: UInt32) -> UInt64? {
  guard armGICInterruptClass(id) == .extendedSPI else { return nil }
  return ArmGICDistributorOffset.extendedRouter.rawValue + UInt64(id - 4096) * 8
}

public func armGICPriorityOffset(for id: UInt32) -> UInt64? {
  guard let kind = armGICInterruptClass(id) else { return nil }
  switch kind {
  case .sgi, .ppi, .spi:
    return ArmGICDistributorOffset.priority.rawValue + UInt64(id)
  case .extendedSPI:
    return ArmGICDistributorOffset.extendedPriority.rawValue + UInt64(id - 4096)
  case .extendedPPI:
    // EPPI entries are contiguous with the ordinary PPI entries in the redistributor.
    return ArmGICDistributorOffset.priority.rawValue + UInt64(id - 1056 + 32)
  case .lpi:
    return nil
  }
}

/// Return the byte offset and mask of an indexed one-bit distributor/redistributor field.
public func armGICIndexedOffset(base: ArmGICDistributorOffset, id: UInt32) -> (offset: UInt64, mask: UInt32)? {
  guard let bit = armGICIndexedBit(id) else { return nil }
  return (base.rawValue + UInt64(bit.word) * 4, bit.mask)
}

public enum ArmGICTrigger: UInt8, Sendable {
  case level = 0
  case edge = 1
}

/// GICD_ICFGR holds sixteen two-bit fields. Bit 1 of each field selects edge
/// trigger; bit 0 is the architectural NSE bit and remains zero for Tarwin's
/// non-secure Group-1 use.
public func armGICConfigurationWrite(current: UInt32, indexInWord: UInt8, trigger: ArmGICTrigger) -> UInt32? {
  guard indexInWord < 16 else { return nil }
  let shift = UInt32(indexInWord) * 2
  let mask = UInt32(3) << shift
  let bits = trigger == .edge ? UInt32(2) << shift : 0
  return (current & ~mask) | bits
}

/// Redistributor offsets. RD_base and SGI_base are separate 64 KiB frames.
public enum ArmGICRedistributorOffset: UInt64, Sendable {
  case control = 0x0000
  case implementer = 0x0004
  case typer = 0x0008
  case status = 0x0010
  case waker = 0x0014
  case setLPI = 0x0040
  case clearLPI = 0x0048
  case propertiesBase = 0x0070
  case pendingBase = 0x0078
  case invalidateLPI = 0x00a0
  case invalidateAll = 0x00b0
  case synchronize = 0x00c0
  case peripheralID2 = 0xffe8
}

public enum ArmGICRedistributorControl {
  public static let enableLPIs: UInt32 = 1 << 0
  public static let controlErrorSignaling: UInt32 = 1 << 1
  public static let implementationDefinedResponse: UInt32 = 1 << 2
  public static let registerWritePending: UInt32 = 1 << 3
}

public enum ArmGICRedistributorWaker {
  public static let processorSleep: UInt32 = 1 << 1
  public static let childrenAsleep: UInt32 = 1 << 2

  public static func wakeWrite(current: UInt32) -> UInt32 { current & ~processorSleep }
  public static func sleepWrite(current: UInt32) -> UInt32 { current | processorSleep }
  public static func isAwake(_ value: UInt32) -> Bool {
    value & processorSleep == 0 && value & childrenAsleep == 0
  }
}

public enum ArmGICCacheability: UInt64, Sendable {
  case nonCacheableNonBufferable = 0
  case nonCacheable = 1
  case readAllocateWriteThrough = 2
  case readAllocateWriteBack = 3
  case writeAllocateWriteThrough = 4
  case writeAllocateWriteBack = 5
  case readWriteAllocateWriteThrough = 6
  case readWriteAllocateWriteBack = 7
}

public enum ArmGICShareability: UInt64, Sendable {
  case nonShareable = 0
  case innerShareable = 1
  case outerShareable = 2
}

public enum ArmGICPageSize: UInt64, Sendable {
  case page4K = 0
  case page16K = 1
  case page64K = 2

  public var bytes: UInt64 {
    switch self {
    case .page4K: return 4096
    case .page16K: return 16384
    case .page64K: return 65536
    }
  }
}

private func armGICCacheShareFields(
  inner: ArmGICCacheability, outer: ArmGICCacheability, shareability: ArmGICShareability,
  innerShift: UInt64, outerShift: UInt64, shareShift: UInt64
) -> UInt64 {
  inner.rawValue << innerShift | outer.rawValue << outerShift | shareability.rawValue << shareShift
}

/// Encode GICR_PROPBASER. The LPI property table is one byte per interrupt ID,
/// 4 KiB aligned at minimum, and idBits is the architectural number of ID bits.
public func armGICRPropertiesBase(
  physical: UInt64, idBits: UInt8,
  inner: ArmGICCacheability = .readWriteAllocateWriteBack,
  outer: ArmGICCacheability = .readWriteAllocateWriteBack,
  shareability: ArmGICShareability = .innerShareable
) -> UInt64? {
  guard (1...32).contains(idBits), physical != 0, physical & 4095 == 0,
    physical < UInt64(1) << 52
  else { return nil }
  return (physical & 0x000f_ffff_ffff_f000)
    | UInt64(idBits - 1)
    | armGICCacheShareFields(
      inner: inner, outer: outer, shareability: shareability,
      innerShift: 7, outerShift: 56, shareShift: 10)
}

/// Encode GICR_PENDBASER. Pending tables are 64 KiB aligned; PTZ is explicit
/// because passing zero pend bits is a semantic initialization operation.
public func armGICRPendingBase(
  physical: UInt64, passZero: Bool,
  inner: ArmGICCacheability = .readWriteAllocateWriteBack,
  outer: ArmGICCacheability = .readWriteAllocateWriteBack,
  shareability: ArmGICShareability = .innerShareable
) -> UInt64? {
  guard physical != 0, physical & 0xffff == 0, physical < UInt64(1) << 52 else { return nil }
  return (physical & 0x000f_ffff_ffff_0000)
    | (passZero ? UInt64(1) << 62 : 0)
    | armGICCacheShareFields(
      inner: inner, outer: outer, shareability: shareability,
      innerShift: 7, outerShift: 56, shareShift: 10)
}

public enum ArmGICLPIProperty {
  public static let group1: UInt8 = 1 << 1
  public static let enabled: UInt8 = 1 << 0

  public static func value(priority: UInt8, enabled: Bool) -> UInt8? {
    // Architectural LPI properties store only the top four priority bits.
    guard priority & 0x0f == 0 else { return nil }
    return priority | group1 | (enabled ? Self.enabled : 0)
  }
}

/// ITS register offsets from the ITS control frame.
public enum ArmGICITSOffset: UInt64, Sendable {
  case control = 0x0000
  case implementer = 0x0004
  case typer = 0x0008
  case mpidr = 0x0018
  case commandBase = 0x0080
  case commandWrite = 0x0088
  case commandRead = 0x0090
  case tableBase0 = 0x0100
  case translater = 0x10040
  case peripheralID2 = 0xffe8
}

public enum ArmGICITSControl {
  public static let enable: UInt32 = 1 << 0
  public static let quiescent: UInt32 = 1 << 31
}

public struct ArmGICITSTyper: Equatable, Sendable {
  public let rawValue: UInt64
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  public var supportsPhysicalLPIs: Bool { rawValue & 1 != 0 }
  public var supportsVirtualLPIs: Bool { rawValue & 2 != 0 }
  public var ittEntrySize: UInt8 { UInt8(((rawValue >> 4) & 0xf) + 1) }
  public var interruptIDBits: UInt8 { UInt8(((rawValue >> 8) & 0x1f) + 1) }
  public var deviceIDBits: UInt8 { UInt8(((rawValue >> 13) & 0x1f) + 1) }
  public var targetsArePhysicalAddresses: Bool { rawValue & (1 << 19) != 0 }
  public var hardwareCollectionCount: UInt8 { UInt8((rawValue >> 24) & 0xff) }
}

/// Encode GITS_CBASER for a naturally aligned command queue. Size is in 4 KiB
/// pages and the architectural field stores pages-1 in bits [7:0].
public func armGICITSCommandBase(
  physical: UInt64, pages: UInt8,
  inner: ArmGICCacheability = .readWriteAllocateWriteBack,
  outer: ArmGICCacheability = .readWriteAllocateWriteBack,
  shareability: ArmGICShareability = .innerShareable
) -> UInt64? {
  guard pages != 0, physical != 0, physical & 4095 == 0, physical < UInt64(1) << 52 else { return nil }
  return UInt64(1) << 63
    | (physical & 0x000f_ffff_ffff_f000)
    | UInt64(pages - 1)
    | inner.rawValue << 59
    | outer.rawValue << 53
    | shareability.rawValue << 10
}

public enum ArmGICITSTableType: UInt64, Sendable {
  case device = 1
  case vcpu = 2
  case collection = 4
}

/// Encode a direct (non-indirect) GITS_BASER table. `entrySize` is the actual
/// architected entry size in bytes; the field stores entrySize-1.
public func armGICITSTableBase(
  type: ArmGICITSTableType, physical: UInt64, entrySize: UInt8, pages: UInt8,
  pageSize: ArmGICPageSize,
  inner: ArmGICCacheability = .readWriteAllocateWriteBack,
  outer: ArmGICCacheability = .readWriteAllocateWriteBack,
  shareability: ArmGICShareability = .innerShareable
) -> UInt64? {
  guard entrySize != 0, entrySize <= 32, pages != 0, physical != 0,
    physical & (pageSize.bytes - 1) == 0, physical < UInt64(1) << 48
  else { return nil }
  return UInt64(1) << 63
    | type.rawValue << 56
    | inner.rawValue << 59
    | outer.rawValue << 53
    | UInt64(entrySize - 1) << 48
    | (physical & 0x0000_ffff_ffff_0000)
    | shareability.rawValue << 10
    | pageSize.rawValue << 8
    | UInt64(pages - 1)
}

/// One little-endian 32-byte ITS command queue entry. Tarwin targets are
/// little-endian aarch64 systems, so the words are the queue wire encoding.
public struct ArmITSCommand: Equatable, Sendable {
  public var word0: UInt64
  public var word1: UInt64
  public var word2: UInt64
  public var word3: UInt64

  public init(word0: UInt64 = 0, word1: UInt64 = 0, word2: UInt64 = 0, word3: UInt64 = 0) {
    self.word0 = word0
    self.word1 = word1
    self.word2 = word2
    self.word3 = word3
  }

  public static let byteCount = 32
}

public enum ArmITSCommandOpcode: UInt64, Sendable {
  case moveInterrupt = 0x01
  case interrupt = 0x03
  case clear = 0x04
  case synchronize = 0x05
  case mapDevice = 0x08
  case mapCollection = 0x09
  case mapEventToInterrupt = 0x0a
  case mapInterrupt = 0x0b
  case invalidate = 0x0c
  case invalidateAll = 0x0d
  case moveAll = 0x0e
  case discard = 0x0f
}

private func armITSCommand(_ opcode: ArmITSCommandOpcode) -> ArmITSCommand {
  ArmITSCommand(word0: opcode.rawValue)
}

private func armITSDeviceEventCommand(
  _ opcode: ArmITSCommandOpcode, device: UInt32, event: UInt32
) -> ArmITSCommand {
  var command = armITSCommand(opcode)
  command.word0 |= UInt64(device) << 32
  command.word1 |= UInt64(event)
  return command
}

public func armITSMapDeviceCommand(
  device: UInt32, interruptTranslationTablePhysical: UInt64, entriesLog2: UInt8, valid: Bool
) -> ArmITSCommand? {
  guard entriesLog2 > 0, entriesLog2 < 32,
    interruptTranslationTablePhysical & 0xff == 0,
    interruptTranslationTablePhysical < UInt64(1) << 52
  else { return nil }
  var command = armITSCommand(.mapDevice)
  command.word0 |= UInt64(device) << 32
  command.word1 |= UInt64(entriesLog2 == 0 ? 0 : entriesLog2 - 1)
  command.word2 |= interruptTranslationTablePhysical & 0x000f_ffff_ffff_ff00
  if valid { command.word2 |= UInt64(1) << 63 }
  return command
}

public func armITSMapCollectionCommand(
  collection: UInt16, targetRedistributor: UInt64, valid: Bool
) -> ArmITSCommand? {
  guard targetRedistributor & 0xffff == 0, targetRedistributor < UInt64(1) << 52 else { return nil }
  var command = armITSCommand(.mapCollection)
  command.word2 |= UInt64(collection)
  command.word2 |= targetRedistributor & 0x000f_ffff_ffff_0000
  if valid { command.word2 |= UInt64(1) << 63 }
  return command
}

public func armITSMapEventCommand(
  device: UInt32, event: UInt32, physicalInterrupt: UInt32, collection: UInt16
) -> ArmITSCommand? {
  guard armGICInterruptClass(physicalInterrupt) == .lpi else { return nil }
  var command = armITSDeviceEventCommand(.mapEventToInterrupt, device: device, event: event)
  command.word1 |= UInt64(physicalInterrupt) << 32
  command.word2 |= UInt64(collection)
  return command
}

public func armITSMoveInterruptCommand(device: UInt32, event: UInt32, collection: UInt16) -> ArmITSCommand {
  var command = armITSDeviceEventCommand(.moveInterrupt, device: device, event: event)
  command.word2 |= UInt64(collection)
  return command
}

public func armITSDiscardCommand(device: UInt32, event: UInt32) -> ArmITSCommand {
  armITSDeviceEventCommand(.discard, device: device, event: event)
}

public func armITSInvalidateCommand(device: UInt32, event: UInt32) -> ArmITSCommand {
  armITSDeviceEventCommand(.invalidate, device: device, event: event)
}

public func armITSInterruptCommand(device: UInt32, event: UInt32) -> ArmITSCommand {
  armITSDeviceEventCommand(.interrupt, device: device, event: event)
}

public func armITSClearCommand(device: UInt32, event: UInt32) -> ArmITSCommand {
  armITSDeviceEventCommand(.clear, device: device, event: event)
}

public func armITSInvalidateAllCommand(collection: UInt16) -> ArmITSCommand {
  var command = armITSCommand(.invalidateAll)
  command.word2 |= UInt64(collection)
  return command
}

public func armITSSynchronizeCommand(targetRedistributor: UInt64) -> ArmITSCommand? {
  guard targetRedistributor & 0xffff == 0, targetRedistributor < UInt64(1) << 52 else { return nil }
  var command = armITSCommand(.synchronize)
  command.word2 |= targetRedistributor & 0x000f_ffff_ffff_0000
  return command
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_mmio_load8") private func mmioLoad8(_ address: UInt64) -> UInt8
  @_extern(c, "tarwin_aarch64_mmio_load32") private func mmioLoad32(_ address: UInt64) -> UInt32
  @_extern(c, "tarwin_aarch64_mmio_load64") private func mmioLoad64(_ address: UInt64) -> UInt64
  @_extern(c, "tarwin_aarch64_mmio_store8") private func mmioStore8(_ address: UInt64, _ value: UInt8)
  @_extern(c, "tarwin_aarch64_mmio_store32") private func mmioStore32(_ address: UInt64, _ value: UInt32)
  @_extern(c, "tarwin_aarch64_mmio_store64") private func mmioStore64(_ address: UInt64, _ value: UInt64)
  @_extern(c, "tarwin_aarch64_mmio_sync") private func mmioSync()

  /// A mapped GIC distributor frame. `base` is the kernel virtual address of a
  /// device-nGnRnE mapping of the architectural 64 KiB GICD frame. The caller
  /// owns mapping lifetime and serializes register sequences that require it.
  public struct ArmGICDistributorMMIO: ~Copyable {
    public let base: UInt64

    public init?(base: UInt64) {
      guard base != 0, base & 4095 == 0 else { return nil }
      self.base = base
    }

    private func address(_ offset: UInt64) -> UInt64 { base + offset }
    public func read32(_ offset: ArmGICDistributorOffset) -> UInt32 { mmioLoad32(address(offset.rawValue)) }
    public func write32(_ offset: ArmGICDistributorOffset, _ value: UInt32) {
      mmioStore32(address(offset.rawValue), value)
    }
    public func write64(at offset: UInt64, _ value: UInt64) { mmioStore64(address(offset), value) }
    public func synchronize() { mmioSync() }

    public func waitForRegisterWriteComplete() -> Bool {
      // The caller supplies the timeout policy. This single read is the exact
      // completion bit test; polling composition can repeat it with a deadline.
      read32(.control) & ArmGICDistributorControl.registerWritePending == 0
    }

    public func setSPIEnabled(_ id: UInt32, enabled: Bool) -> Bool {
      guard let field = armGICIndexedOffset(
        base: enabled ? .enableSet : .enableClear, id: id),
        armGICInterruptClass(id) == .spi || armGICInterruptClass(id) == .extendedSPI
      else { return false }
      if armGICInterruptClass(id) == .extendedSPI {
        let rebase = enabled ? ArmGICDistributorOffset.extendedEnableSet : .extendedEnableClear
        guard let extended = armGICIndexedOffset(base: rebase, id: id - 4096) else { return false }
        mmioStore32(address(extended.offset), extended.mask)
      } else {
        mmioStore32(address(field.offset), field.mask)
      }
      return true
    }

    public func writePriority(_ id: UInt32, _ priority: UInt8) -> Bool {
      guard let offset = armGICPriorityOffset(for: id) else { return false }
      mmioStore8(address(offset), priority)
      return true
    }

    public func routeSPI(_ id: UInt32, affinity: ArmGICAffinity, mode: ArmGICSPIMode) -> Bool {
      guard let offset = armGICRouterOffset(forSPI: id) else { return false }
      write64(at: offset, armGICRouterValue(affinity, mode: mode))
      return true
    }
  }

  /// A redistributor pair. `rdBase` is the mapped RD_base frame; SGI_base is
  /// the architecturally adjacent next 64 KiB frame in a GICv3 two-frame layout.
  public struct ArmGICRedistributorMMIO: ~Copyable {
    public let rdBase: UInt64
    public var sgiBase: UInt64 { rdBase + 65536 }

    public init?(rdBase: UInt64) {
      guard rdBase != 0, rdBase & 4095 == 0 else { return nil }
      self.rdBase = rdBase
    }

    public func read32(_ offset: ArmGICRedistributorOffset) -> UInt32 {
      mmioLoad32(rdBase + offset.rawValue)
    }
    public func write32(_ offset: ArmGICRedistributorOffset, _ value: UInt32) {
      mmioStore32(rdBase + offset.rawValue, value)
    }
    public func read64(_ offset: ArmGICRedistributorOffset) -> UInt64 {
      mmioLoad64(rdBase + offset.rawValue)
    }
    public func write64(_ offset: ArmGICRedistributorOffset, _ value: UInt64) {
      mmioStore64(rdBase + offset.rawValue, value)
    }

    public func wakeWrite() {
      write32(.waker, ArmGICRedistributorWaker.wakeWrite(current: read32(.waker)))
    }

    public func wakeReadComplete() -> Bool {
      ArmGICRedistributorWaker.isAwake(read32(.waker))
    }

    public func setPrivateEnabled(_ id: UInt32, enabled: Bool) -> Bool {
      guard let kind = armGICInterruptClass(id), kind == .sgi || kind == .ppi || kind == .extendedPPI,
        let bit = armGICIndexedBit(kind == .extendedPPI ? id - 1056 + 32 : id)
      else { return false }
      let offset: UInt64 = enabled ? 0x100 : 0x180
      mmioStore32(sgiBase + offset + UInt64(bit.word) * 4, bit.mask)
      return true
    }

    public func writePrivatePriority(_ id: UInt32, _ priority: UInt8) -> Bool {
      guard let offset = armGICPriorityOffset(for: id),
        let kind = armGICInterruptClass(id), kind == .sgi || kind == .ppi || kind == .extendedPPI
      else { return false }
      mmioStore8(sgiBase + offset, priority)
      return true
    }
  }

  /// A mapped ITS control frame. Queue ownership, command completion waiting
  /// and device-table lifetime are deliberately composition responsibilities.
  public struct ArmGICITSMMIO: ~Copyable {
    public let base: UInt64

    public init?(base: UInt64) {
      guard base != 0, base & 4095 == 0 else { return nil }
      self.base = base
    }

    public func read32(_ offset: ArmGICITSOffset) -> UInt32 { mmioLoad32(base + offset.rawValue) }
    public func write32(_ offset: ArmGICITSOffset, _ value: UInt32) {
      mmioStore32(base + offset.rawValue, value)
    }
    public func read64(_ offset: ArmGICITSOffset) -> UInt64 { mmioLoad64(base + offset.rawValue) }
    public func write64(_ offset: ArmGICITSOffset, _ value: UInt64) {
      mmioStore64(base + offset.rawValue, value)
    }
    public func writeTableBase(index: UInt8, value: UInt64) -> Bool {
      guard index < 8 else { return false }
      mmioStore64(base + ArmGICITSOffset.tableBase0.rawValue + UInt64(index) * 8, value)
      return true
    }
    public func synchronize() { mmioSync() }
  }
#endif
