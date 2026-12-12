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
@_semantics("tarwin.context.any")
public func armGICInterruptClass(_ id: UInt32) -> ArmGICInterruptClass? {
  switch id {
  case 0...15: return .sgi
  case 16...31: return .ppi
  case 32...1019: return .spi
  case 1056...1119: return .extendedPPI
  // GICv3.1 extended SPIs are the 1,024-ID range 4096...5119. IDs
  // 5120...8191 are reserved architectural space, not additional ESPIs.
  case 4096...5119: return .extendedSPI
  case 8192...0x00ff_ffff: return .lpi
  default: return nil
  }
}

@_semantics("tarwin.context.any")
public func armGICIsSpecialID(_ id: UInt32) -> Bool {
  (1020...1023).contains(id)
}

/// Decode the interrupt identifier returned by ICC_IAR1. The architectural
/// field is 24 bits; special IDs are acknowledgment completion states rather
/// than device or IPI interrupts and must never enter the §18.2 completion
/// path. Reserved upper bits make the acknowledgement unusable fail-closed.
@_semantics("tarwin.context.any")
public func armGICAcknowledgedGroup1Interrupt(_ iar: UInt64) -> UInt32? {
  guard iar <= 0x00ff_ffff, let id = UInt32(exactly: iar),
    armGICInterruptClass(id) != nil, !armGICIsSpecialID(id)
  else { return nil }
  return id
}

/// ICC_CTLR_EL1.EOImode. The set encoding is separate priority drop and
/// deactivation (`EOImode_drop` in the architecture); clear means an EOIR
/// write performs both. Capability fields in ICC_CTLR are CPU-owned read-only
/// facts, so the update preserves every other bit of a value read from the
/// current CPU rather than inventing or validating implementation policy here.
@_semantics("tarwin.context.any")
public func armGICCPUInterfaceSeparateDeactivationWrite(current: UInt64) -> UInt64 {
  current | (UInt64(1) << 1)
}

@_semantics("tarwin.context.any")
public func armGICCPUInterfaceUsesSeparateDeactivation(_ control: UInt64) -> Bool {
  control & (UInt64(1) << 1) != 0
}

/// Bit position of a zero-based register index. Extended interrupt register
/// blocks use this form directly; unlike architectural INTID classification,
/// indices 1020...1023 are meaningful for the last four extended SPIs.
@_semantics("tarwin.context.any")
public func armGICZeroBasedIndexedBit(_ index: UInt32) -> (word: UInt32, mask: UInt32) {
  (index / 32, UInt32(1) << (index & 31))
}

@_semantics("tarwin.context.any")
public func armGICIndexedBit(_ id: UInt32) -> (word: UInt32, mask: UInt32)? {
  guard armGICInterruptClass(id) != nil else { return nil }
  return armGICZeroBasedIndexedBit(id)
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
  case extendedGroupModifier = 0x3400
  case router = 0x6000
  case extendedRouter = 0x8000
  case peripheralID2 = 0xffe8
}

public struct ArmGICDistributorTyper: Equatable, Sendable {
  public let rawValue: UInt32

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt32) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  public var interruptIDBits: UInt8 { UInt8(((rawValue >> 19) & 0x1f) + 1) }
  @_semantics("tarwin.context.any")
  public var supportsLPIs: Bool { rawValue & (1 << 17) != 0 }
  @_semantics("tarwin.context.any")
  public var supportsMessageBasedInterrupts: Bool { rawValue & (1 << 16) != 0 }
  @_semantics("tarwin.context.any")
  public var supportsExtendedSPIs: Bool { rawValue & (1 << 8) != 0 }
  @_semantics("tarwin.context.any")
  public var rangeSelectorSupport: Bool { rawValue & (1 << 26) != 0 }

  /// Number of ordinary SPI interrupt IDs, counting in blocks of 32.
  @_semantics("tarwin.context.any")
  public var spiCount: UInt32 { ((rawValue & 0x1f) + 1) * 32 }

  /// Number of extended SPIs in the extended numbering space, zero when absent.
  @_semantics("tarwin.context.any")
  public var extendedSPICount: UInt32 {
    guard supportsExtendedSPIs else { return 0 }
    return (((rawValue >> 27) & 0x1f) + 1) * 32
  }
}

/// GICD_TYPER2 capability facts. The register exists in the architectural
/// distributor frame on every GICv3 implementation; bits whose meaning is
/// implementation-discovery policy are decoded exactly and never treated as
/// permission to use a feature by themselves.
public struct ArmGICDistributorTyper2: Equatable, Sendable {
  public let rawValue: UInt32

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt32) { self.rawValue = rawValue }

  /// GICD_TYPER2.VIL: when set, VID limits the implemented vPE identifier
  /// width. When clear the architectural width is the full sixteen bits.
  @_semantics("tarwin.context.any")
  public var vpeIdentifierWidthLimited: Bool { rawValue & (1 << 7) != 0 }

  /// Implemented vPE identifier width in bits, or nil for reserved evidence.
  /// VID occupies bits [4:0] without a shift: its value is width−1. The
  /// architectural command field is sixteen bits wide, so a limited width
  /// reported above sixteen is not a larger space; it is malformed discovery
  /// evidence and must fail closed.
  @_semantics("tarwin.context.any")
  public var vpeIdentifierBits: UInt8? {
    guard vpeIdentifierWidthLimited else { return 16 }
    let width = UInt8(rawValue & 0x1f) &+ 1
    guard width <= 16 else { return nil }
    return width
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

  @_semantics("tarwin.context.any")
  public init?(aff0: UInt8, aff1: UInt8, aff2: UInt8, aff3: UInt8) {
    self.aff0 = aff0
    self.aff1 = aff1
    self.aff2 = aff2
    self.aff3 = aff3
  }

  /// Extract the architectural affinity fields from MPIDR_EL1. MPIDR bit 31
  /// is the multiprocessing-extension marker and is not part of affinity.
  @_semantics("tarwin.context.any")
  public init(mpidr: UInt64) {
    aff0 = UInt8(mpidr & 0xff)
    aff1 = UInt8((mpidr >> 8) & 0xff)
    aff2 = UInt8((mpidr >> 16) & 0xff)
    aff3 = UInt8((mpidr >> 32) & 0xff)
  }

  @_semantics("tarwin.context.any")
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
/// SGIs are the architectural IPI mechanism used by §18.3. `ArmKernelIPI`
/// assigns Tarwin's rescheduling, remote-call and stop interrupt numbers and
/// calls this encoder. `rangeSelectorsSupported` is
/// the intersection of the local CPU interface's RSS capability and the
/// distributor's RSS capability. A nonzero range without both capabilities is
/// architecturally constrained-unpredictable on some implementations, so it is
/// rejected rather than silently truncated to the wrong target cluster.
@_semantics("tarwin.context.any")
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
@_semantics("tarwin.context.any")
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
@_semantics("tarwin.context.any")
public func armGICSGI1RBroadcastValue(interrupt: UInt8) -> UInt64? {
  guard interrupt < 16 else { return nil }
  return UInt64(interrupt) << 24 | UInt64(1) << 40
}

public enum ArmGICSPIMode: UInt8, Sendable {
  case oneTarget = 0
  case anyTarget = 1
}

@_semantics("tarwin.context.any")
public func armGICRouterValue(_ affinity: ArmGICAffinity, mode: ArmGICSPIMode) -> UInt64 {
  affinity.routerValue | (mode == .anyTarget ? UInt64(1) << 31 : 0)
}

/// GICD_IROUTER is indexed by the architectural SPI interrupt ID (32...1019),
/// not by the zero-based SPI number. Extended routers use the zero-based ESPI index.
@_semantics("tarwin.context.any")
public func armGICRouterOffset(forSPI id: UInt32) -> UInt64? {
  guard armGICInterruptClass(id) == .spi else { return nil }
  return ArmGICDistributorOffset.router.rawValue + UInt64(id) * 8
}

@_semantics("tarwin.context.any")
public func armGICExtendedRouterOffset(forExtendedSPI id: UInt32) -> UInt64? {
  guard armGICInterruptClass(id) == .extendedSPI else { return nil }
  return ArmGICDistributorOffset.extendedRouter.rawValue + UInt64(id - 4096) * 8
}

@_semantics("tarwin.context.any")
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

/// Priority byte offset in the distributor. With affinity routing enabled,
/// SGIs, PPIs and extended PPIs live in each redistributor's SGI frame, never
/// in the distributor; exposing them here would silently write the wrong frame.
@_semantics("tarwin.context.any")
public func armGICDistributorPriorityOffset(for id: UInt32) -> UInt64? {
  guard let kind = armGICInterruptClass(id), kind == .spi || kind == .extendedSPI else { return nil }
  return armGICPriorityOffset(for: id)
}

/// Return the byte offset and mask of an indexed one-bit distributor/redistributor field.
@_semantics("tarwin.context.any")
public func armGICIndexedOffset(base: ArmGICDistributorOffset, id: UInt32) -> (offset: UInt64, mask: UInt32)? {
  guard let bit = armGICIndexedBit(id) else { return nil }
  return (base.rawValue + UInt64(bit.word) * 4, bit.mask)
}

/// Enable-set/clear register location for one SPI or extended SPI. Ordinary
/// SPIs are indexed by architectural INTID in the original distributor block;
/// extended SPIs are indexed from zero in the extended block. The distinction
/// matters for IDs 5116...5119: their zero-based indices 1020...1023 are not
/// valid architectural INTIDs but are valid extended-register bit positions.
@_semantics("tarwin.context.any")
public func armGICEnableOffset(for id: UInt32, enabled: Bool) -> (offset: UInt64, mask: UInt32)? {
  guard let kind = armGICInterruptClass(id), kind == .spi || kind == .extendedSPI else { return nil }
  if kind == .extendedSPI {
    let base = enabled ? ArmGICDistributorOffset.extendedEnableSet : .extendedEnableClear
    let bit = armGICZeroBasedIndexedBit(id - 4096)
    return (base.rawValue + UInt64(bit.word) * 4, bit.mask)
  }
  return armGICIndexedOffset(base: enabled ? .enableSet : .enableClear, id: id)
}

public enum ArmGICTrigger: UInt8, Sendable {
  case level = 0
  case edge = 1
}

/// GICD_ICFGR holds sixteen two-bit fields. Bit 1 of each field selects edge
/// trigger; bit 0 is the architectural NSE bit and remains zero for Tarwin's
/// non-secure Group-1 use.
@_semantics("tarwin.context.any")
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

/// GICv4/GICv4.1 virtual-LPI frame offsets. On the redistributor layouts
/// Tarwin admits this frame starts 128 KiB after RD_base, immediately after
/// the RD and SGI frames. These offsets are architectural register positions
/// within that frame; mapping the frame remains machine-composition evidence.
public enum ArmGICVirtualLPIFrameOffset: UInt64, Sendable {
  case virtualPropertiesBase = 0x0070
  case virtualPendingBase = 0x0078
  case virtualSGI = 0x0080
  case virtualSGIPending = 0x0088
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

  @_semantics("tarwin.context.any")
  public static func wakeWrite(current: UInt32) -> UInt32 { current & ~processorSleep }
  @_semantics("tarwin.context.any")
  public static func sleepWrite(current: UInt32) -> UInt32 { current | processorSleep }
  @_semantics("tarwin.context.any")
  public static func isAwake(_ value: UInt32) -> Bool {
    value & processorSleep == 0 && value & childrenAsleep == 0
  }
}

public enum ArmGICRedistributorSynchronize {
  /// GICR_SYNCR bit zero is busy while an invalidate operation is in flight.
  public static let busy: UInt32 = 1 << 0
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

  @_semantics("tarwin.context.any")
  public var bytes: UInt64 {
    switch self {
    case .page4K: return 4096
    case .page16K: return 16384
    case .page64K: return 65536
    }
  }
}

@_semantics("tarwin.context.any")
private func armGICCacheShareFields(
  inner: ArmGICCacheability, outer: ArmGICCacheability, shareability: ArmGICShareability,
  innerShift: UInt64, outerShift: UInt64, shareShift: UInt64
) -> UInt64 {
  inner.rawValue << innerShift | outer.rawValue << outerShift | shareability.rawValue << shareShift
}

/// Encode GICR_PROPBASER. The LPI property table is one byte per interrupt ID,
/// 4 KiB aligned at minimum, and idBits is the architectural number of ID bits.
@_semantics("tarwin.context.any")
public func armGICRPropertiesBase(
  physical: UInt64, idBits: UInt8,
  inner: ArmGICCacheability = .readWriteAllocateWriteBack,
  outer: ArmGICCacheability = .readWriteAllocateWriteBack,
  shareability: ArmGICShareability = .innerShareable
) -> UInt64? {
  // Fourteen identifier bits are required to name the first LPI. Tarwin's
  // MSI/MSI-X path uses LPIs, so a narrower property table description is not
  // a usable configuration even though the architectural field can encode it.
  guard (14...32).contains(idBits), physical != 0, physical & 4095 == 0,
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
@_semantics("tarwin.context.any")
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

  @_semantics("tarwin.context.any")
  public static func value(priority: UInt8, enabled: Bool) -> UInt8? {
    // Architectural LPI properties store the six implemented priority bits in
    // byte bits [7:2]; bits [1:0] are the group and enable controls, not low
    // priority bits. Reject a priority that would overlap the controls.
    guard priority & 0x03 == 0 else { return nil }
    return (priority & 0xfc) | group1 | (enabled ? Self.enabled : 0)
  }
}

/// Number of bytes needed for the architectural LPI configuration entries
/// covered by a GICR_PROPBASER interrupt-ID width. IDs below 8,192 are not
/// LPIs and have no table entries, so entry zero belongs to INTID 8,192.
/// The table allocation may be larger for alignment; it may never be smaller.
@_semantics("tarwin.context.any")
public func armGICLPIConfigurationMinimumBytes(interruptIDBits: UInt8) -> UInt64? {
  // Fourteen bits are required to name the first LPI (8,192). The five-bit
  // architectural IDBITS encoding can describe at most 32 identifier bits.
  guard (14...32).contains(interruptIDBits) else { return nil }
  return (UInt64(1) << Int(interruptIDBits)) - 8192
}

/// Byte offset of one physical LPI's configuration byte in the property
/// table. `interruptIDBits` is the exact width published through
/// GICR_PROPBASER; an implemented INTID outside it must never be indexed as
/// if another redistributor or a wider table owned it.
@_semantics("tarwin.context.any")
public func armGICLPIConfigurationOffset(
  interrupt: UInt32, interruptIDBits: UInt8
) -> UInt64? {
  guard armGICInterruptClass(interrupt) == .lpi,
    let byteCount = armGICLPIConfigurationMinimumBytes(interruptIDBits: interruptIDBits),
    UInt64(interrupt - 8192) < byteCount
  else { return nil }
  return UInt64(interrupt - 8192)
}

/// Caller-owned physical-LPI configuration memory. The table is the memory
/// whose physical address is installed in GICR_PROPBASER; it is not copied
/// into this value. Writes are single-byte read-modify-write operations and
/// preserve the priority field exactly. The composition owns serialization
/// against concurrent priority updates, cache maintenance for its chosen
/// memory attributes, and the subsequent direct/ITS invalidation that makes
/// redistributors observe the byte. This type performs no allocation.
@safe
public struct ArmGICLPIConfigurationTable: ~Copyable {
  private let bytes: UnsafeMutableBufferPointer<UInt8>
  public let interruptIDBits: UInt8

  /// Pin already initialized configuration-table memory for this value's
  /// lifetime. `bytes.count` may exceed the architectural minimum because a
  /// composition rounds the allocation to pages or cache lines.
  // Invariant: Stores the buffer after checking its count against the
  // architectural minimum; nothing is read. The caller of this `@unsafe`
  // initializer vouches that the table is initialized and pinned for this
  // value's lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    bytes: UnsafeMutableBufferPointer<UInt8>, interruptIDBits: UInt8
  ) {
    guard let minimum = armGICLPIConfigurationMinimumBytes(interruptIDBits: interruptIDBits),
      UInt64(bytes.count) >= minimum
    else { return nil }
    unsafe self.bytes = unsafe bytes
    self.interruptIDBits = interruptIDBits
  }

  // Invariant: Reads only the buffer's count.
  @_semantics("tarwin.context.any")
  private func byteIndex(for interrupt: UInt32) -> Int? {
    guard let offset = armGICLPIConfigurationOffset(
      interrupt: interrupt, interruptIDBits: interruptIDBits),
      unsafe offset < UInt64(bytes.count)
    else { return nil }
    return Int(offset)
  }

  // Invariant: `byteIndex(for:)` returns an offset checked to be below
  // `bytes.count`; the table is initialized and pinned per the initializer's
  // contract, and the caller of this `@unsafe` function serializes access to
  // it.
  @_semantics("tarwin.context.any")
  @unsafe public func read(_ interrupt: UInt32) -> UInt8? {
    guard let index = byteIndex(for: interrupt) else { return nil }
    return unsafe bytes[index]
  }

  /// Current kernel virtual address of one validated configuration byte. The
  /// composition uses this only for cache maintenance before invalidation;
  /// exposing the integer does not transfer ownership or make user/DMA access
  /// to the table valid.
  // Invariant: Converts the base address to an integer; nothing is
  // dereferenced.
  @_semantics("tarwin.context.any")
  @unsafe public func memoryAddress(for interrupt: UInt32) -> UInt64? {
    guard let index = byteIndex(for: interrupt), let base = unsafe bytes.baseAddress
    else { return nil }
    return UInt64(UInt(bitPattern: base)) + UInt64(index)
  }

  /// Write one complete property byte. The priority must already be in the
  /// architectural high-bit form checked by `ArmGICLPIProperty.value`.
  // Invariant: `byteIndex(for:)` returns an offset checked to be below
  // `bytes.count`; the table is initialized and pinned per the initializer's
  // contract, and the caller of this `@unsafe` function serializes access to
  // it.
  @discardableResult
  @_semantics("tarwin.context.any")
  @unsafe public mutating func write(
    _ interrupt: UInt32, priority: UInt8, enabled: Bool
  ) -> Bool {
    guard let value = ArmGICLPIProperty.value(priority: priority, enabled: enabled),
      let index = byteIndex(for: interrupt)
    else { return false }
    unsafe bytes[index] = value
    return true
  }

  /// Mask or unmask one physical LPI while preserving its configured six
  /// priority bits. Tarwin uses non-secure Group 1 for device interrupts, so
  /// the group bit is republished rather than left to stale table contents.
  /// Returns the byte written, or nil when the interrupt is outside the
  /// validated architectural table.
  // Invariant: `byteIndex(for:)` returns an offset checked to be below
  // `bytes.count`; the table is initialized and pinned per the initializer's
  // contract, and the caller of this `@unsafe` function serializes access to
  // it.
  @discardableResult
  @_semantics("tarwin.context.any")
  @unsafe public mutating func setEnabled(_ interrupt: UInt32, enabled: Bool) -> UInt8? {
    guard let index = byteIndex(for: interrupt) else { return nil }
    let priority = unsafe bytes[index] & 0xfc
    let value = priority | ArmGICLPIProperty.group1 | (enabled ? ArmGICLPIProperty.enabled : 0)
    unsafe bytes[index] = value
    return value
  }
}

/// Redistributor capability register facts used before relying on direct
/// physical-LPI invalidation. The raw register is 64 bits; affinity remains
/// composition evidence and is not decoded into CPU identity here.
public struct ArmGICRedistributorTyper: Equatable, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  public var supportsPhysicalLPIs: Bool { rawValue & 1 != 0 }
  @_semantics("tarwin.context.any")
  public var supportsVirtualLPIs: Bool { rawValue & 2 != 0 }
  @_semantics("tarwin.context.any")
  public var supportsDirectLPIInvalidationBit: Bool { rawValue & (1 << 3) != 0 }
  @_semantics("tarwin.context.any")
  public var isLastRedistributor: Bool { rawValue & (1 << 4) != 0 }
  @_semantics("tarwin.context.any")
  public var reportsRVPEID: Bool { rawValue & (1 << 7) != 0 }
  @_semantics("tarwin.context.any")
  public var cpuNumber: UInt16 { UInt16((rawValue >> 8) & 0xffff) }
  @_semantics("tarwin.context.any")
  public var commonLPIAffinity: UInt8 { UInt8((rawValue >> 24) & 3) }

  /// Architectural count of implemented PPIs: 16 ordinarily, 48 or 80 when
  /// the extended-PPI encodings are present. The count includes the ordinary
  /// PPIs at INTIDs 16...31, so encoding 2 admits all sixty-four extended
  /// PPIs at 1056...1119. Other encodings are reserved and are nil rather
  /// than silently rounded into a wrong register range.
  @_semantics("tarwin.context.any")
  public var privatePeripheralInterruptCount: Int? {
    switch (rawValue >> 27) & 0x1f {
    case 0: return 16
    case 1: return 48
    case 2: return 80
    default: return nil
    }
  }
}

/// Zero-based bit position of one SGI, PPI or extended PPI in the
/// redistributor's contiguous private-interrupt register files. SGIs and
/// ordinary PPIs use their architectural INTID directly (bits 0...31); the
/// extended PPIs follow them, so INTID 1056 is bit 32. That is why indices
/// 1020...1023, special architectural INTIDs elsewhere, are never produced
/// here: bit numbers are register indices, not architectural identifiers.
@_semantics("tarwin.context.any")
public func armGICPrivateRegisterBit(_ id: UInt32) -> (word: UInt32, mask: UInt32)? {
  guard let kind = armGICInterruptClass(id) else { return nil }
  switch kind {
  case .sgi, .ppi:
    return armGICZeroBasedIndexedBit(id)
  case .extendedPPI:
    return armGICZeroBasedIndexedBit(id - 1056 + 32)
  case .spi, .extendedSPI, .lpi:
    return nil
  }
}

/// Whether `id` names private interrupt state implemented by the
/// redistributor that reported `typer`. SGIs and ordinary PPIs exist on every
/// conforming redistributor; extended PPIs exist only inside the count the
/// architectural PPInum encoding reports. A reserved count encoding makes the
/// redistributor's private-register evidence unusable as a whole, so even an
/// ordinary PPI is refused rather than programmed through a misunderstood
/// register file.
@_semantics("tarwin.context.any")
public func armGICPrivateInterruptImplemented(
  _ id: UInt32, typer: ArmGICRedistributorTyper
) -> Bool {
  guard let count = typer.privatePeripheralInterruptCount,
    let kind = armGICInterruptClass(id)
  else { return false }
  switch kind {
  case .sgi, .ppi:
    return true
  case .extendedPPI:
    return Int(id - 1056) < count - 16
  case .spi, .extendedSPI, .lpi:
    return false
  }
}

/// Whether direct GICR_INVLPIR invalidation is safe for a physical LPI.
/// DirectLPIS is the explicit TYPER capability. The architecture also exposes
/// implementations through GICR_CTLR.IR and, on implementations reporting
/// RVPEID, through the direct-injection behavior implied by that field. The
/// composition must still serialize the write and wait for GICR_SYNCR.
@_semantics("tarwin.context.any")
public func armGICSupportsDirectLPIInvalidation(
  typer: ArmGICRedistributorTyper, control: UInt32
) -> Bool {
  typer.supportsDirectLPIInvalidationBit
    || control & ArmGICRedistributorControl.implementationDefinedResponse != 0
    || typer.reportsRVPEID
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
  case virtualSGITrigger = 0x20020
  case peripheralID2 = 0xffe8
}

public enum ArmGICITSControl {
  public static let enable: UInt32 = 1 << 0
  public static let quiescent: UInt32 = 1 << 31
}

public struct ArmGICITSTyper: Equatable, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  public var supportsPhysicalLPIs: Bool { rawValue & 1 != 0 }
  @_semantics("tarwin.context.any")
  public var supportsVirtualLPIs: Bool { rawValue & 2 != 0 }
  @_semantics("tarwin.context.any")
  public var ittEntrySize: UInt8 { UInt8(((rawValue >> 4) & 0xf) + 1) }
  @_semantics("tarwin.context.any")
  public var interruptIDBits: UInt8 { UInt8(((rawValue >> 8) & 0x1f) + 1) }
  @_semantics("tarwin.context.any")
  public var deviceIDBits: UInt8 { UInt8(((rawValue >> 13) & 0x1f) + 1) }
  @_semantics("tarwin.context.any")
  public var targetsArePhysicalAddresses: Bool { rawValue & (1 << 19) != 0 }
  @_semantics("tarwin.context.any")
  public var hardwareCollectionCount: UInt8 { UInt8((rawValue >> 24) & 0xff) }
}

/// Encode GITS_CBASER for a naturally aligned command queue. Size is in 4 KiB
/// pages and the architectural field stores pages-1 in bits [7:0], allowing
/// one through 256 pages.
@_semantics("tarwin.context.any")
public func armGICITSCommandBase(
  physical: UInt64, pages: UInt16,
  inner: ArmGICCacheability = .readWriteAllocateWriteBack,
  outer: ArmGICCacheability = .readWriteAllocateWriteBack,
  shareability: ArmGICShareability = .innerShareable
) -> UInt64? {
  guard (1...256).contains(pages), physical != 0, physical & 4095 == 0,
    physical < UInt64(1) << 52
  else { return nil }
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
/// architected entry size in bytes; the field stores entrySize-1. Size is in
/// pages of `pageSize`, one through 256.
///
/// The register's physical-address field is page-size dependent. With 4 KiB
/// or 16 KiB pages bits [47:12] hold the 48-bit address directly. With 64 KiB
/// pages the naturally zero low address bits [15:12] instead carry physical
/// address bits [51:48], which is the architecture's only 52-bit table-address
/// form. Reject a wider address for the smaller page sizes rather than
/// truncating it onto a different table.
@_semantics("tarwin.context.any")
public func armGICITSTableBase(
  type: ArmGICITSTableType, physical: UInt64, entrySize: UInt8, pages: UInt16,
  pageSize: ArmGICPageSize,
  inner: ArmGICCacheability = .readWriteAllocateWriteBack,
  outer: ArmGICCacheability = .readWriteAllocateWriteBack,
  shareability: ArmGICShareability = .innerShareable
) -> UInt64? {
  let physicalLimit = pageSize == .page64K ? UInt64(1) << 52 : UInt64(1) << 48
  guard entrySize != 0, entrySize <= 32, (1...256).contains(pages), physical != 0,
    physical & (pageSize.bytes - 1) == 0, physical < physicalLimit
  else { return nil }
  let physicalField = if pageSize == .page64K {
    (physical & 0x0000_ffff_ffff_0000) | ((physical >> 48) & 0xf) << 12
  } else {
    physical & 0x0000_ffff_ffff_f000
  }
  return UInt64(1) << 63
    | type.rawValue << 56
    | inner.rawValue << 59
    | outer.rawValue << 53
    | UInt64(entrySize - 1) << 48
    | physicalField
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

  @_semantics("tarwin.context.any")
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
  case moveVirtualInterrupt = 0x21
  case moveVirtualPE = 0x22
  case virtualSGI = 0x23
  case virtualSynchronize = 0x25
  case mapVirtualPE = 0x29
  case mapVirtualEventToInterrupt = 0x2a
  case invalidateVirtualAll = 0x2d
  case invalidateDoorbell = 0x2e
}

@_semantics("tarwin.context.any")
private func armITSCommand(_ opcode: ArmITSCommandOpcode) -> ArmITSCommand {
  ArmITSCommand(word0: opcode.rawValue)
}

@_semantics("tarwin.context.any")
private func armITSDeviceEventCommand(
  _ opcode: ArmITSCommandOpcode, device: UInt32, event: UInt32
) -> ArmITSCommand {
  var command = armITSCommand(opcode)
  command.word0 |= UInt64(device) << 32
  command.word1 |= UInt64(event)
  return command
}

@_semantics("tarwin.context.any")
public func armITSMapDeviceCommand(
  device: UInt32, interruptTranslationTablePhysical: UInt64, entriesLog2: UInt8, valid: Bool
) -> ArmITSCommand? {
  guard entriesLog2 > 0, entriesLog2 <= 32,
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

@_semantics("tarwin.context.any")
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

@_semantics("tarwin.context.any")
public func armITSMapEventCommand(
  device: UInt32, event: UInt32, physicalInterrupt: UInt32, collection: UInt16
) -> ArmITSCommand? {
  guard armGICInterruptClass(physicalInterrupt) == .lpi else { return nil }
  var command = armITSDeviceEventCommand(.mapEventToInterrupt, device: device, event: event)
  command.word1 |= UInt64(physicalInterrupt) << 32
  command.word2 |= UInt64(collection)
  return command
}

@_semantics("tarwin.context.any")
public func armITSMoveInterruptCommand(device: UInt32, event: UInt32, collection: UInt16) -> ArmITSCommand {
  var command = armITSDeviceEventCommand(.moveInterrupt, device: device, event: event)
  command.word2 |= UInt64(collection)
  return command
}

@_semantics("tarwin.context.any")
public func armITSDiscardCommand(device: UInt32, event: UInt32) -> ArmITSCommand {
  armITSDeviceEventCommand(.discard, device: device, event: event)
}

@_semantics("tarwin.context.any")
public func armITSInvalidateCommand(device: UInt32, event: UInt32) -> ArmITSCommand {
  armITSDeviceEventCommand(.invalidate, device: device, event: event)
}

@_semantics("tarwin.context.any")
public func armITSInterruptCommand(device: UInt32, event: UInt32) -> ArmITSCommand {
  armITSDeviceEventCommand(.interrupt, device: device, event: event)
}

@_semantics("tarwin.context.any")
public func armITSClearCommand(device: UInt32, event: UInt32) -> ArmITSCommand {
  armITSDeviceEventCommand(.clear, device: device, event: event)
}

@_semantics("tarwin.context.any")
public func armITSInvalidateAllCommand(collection: UInt16) -> ArmITSCommand {
  var command = armITSCommand(.invalidateAll)
  command.word2 |= UInt64(collection)
  return command
}

@_semantics("tarwin.context.any")
public func armITSSynchronizeCommand(targetRedistributor: UInt64) -> ArmITSCommand? {
  guard targetRedistributor & 0xffff == 0, targetRedistributor < UInt64(1) << 52 else { return nil }
  var command = armITSCommand(.synchronize)
  command.word2 |= targetRedistributor & 0x000f_ffff_ffff_0000
  return command
}

// MARK: - GICv4.1 direct-injection commands

/// The doorbell field value meaning "no per-interrupt doorbell". GICv4.1
/// uses the vPE's default doorbell instead; 1,023 is a command-field selector
/// here, not the CPU interface's spurious-interrupt report.
public let armGICv41NoDoorbell: UInt32 = 1023

@_semantics("tarwin.context.any")
private func armGICv41AddressField(_ address: UInt64) -> UInt64? {
  guard address & 0xffff == 0, address < UInt64(1) << 52 else { return nil }
  return address & 0x000f_ffff_ffff_0000
}

/// VMAPP, the GICv4.1 form that maps a virtual processing element into one
/// physical ITS. The table base addresses occupy bits [51:16]
/// identity-positioned and are 64 KiB aligned; the target is either such a
/// physical redistributor base or a processor number, according to the ITS's
/// target evidence. `tableBits` is the vLPI identifier width both tables
/// cover (the command stores width minus one). `allocate` is the architectural
/// Alloc transition bit: set for the first ITS that allocates this vPE identifier,
/// clear for another ITS sharing that allocation. `doorbell` is the vPE's
/// physical default-doorbell LPI.
///
/// The command performs no mapping by itself: memory lifetime, cacheability,
/// command serialization, multi-ITS membership and the following VSYNC remain
/// composition invariants.
@_semantics("tarwin.context.any")
public func armGICv41MapVPECommand(
  vpe: UInt16, target: ArmGICITSTarget, pendingTable: UInt64,
  configurationTable: UInt64, tableBits: UInt8, doorbell: UInt32,
  allocate: Bool, pendingTableZeroed: Bool
) -> ArmITSCommand? {
  guard tableBits >= 14, tableBits <= 32,
    armGICInterruptClass(doorbell) == .lpi,
    let targetField = armGICITSTargetField(target),
    let pendingField = armGICv41AddressField(pendingTable),
    let configurationField = armGICv41AddressField(configurationTable)
  else { return nil }
  var command = armITSCommand(.mapVirtualPE)
  command.word0 |= configurationField
  if allocate { command.word0 |= UInt64(1) << 8 }
  if pendingTableZeroed { command.word0 |= UInt64(1) << 9 }
  command.word1 |= UInt64(vpe) << 32 | UInt64(doorbell)
  command.word2 |= UInt64(1) << 63 | targetField
  command.word3 |= pendingField | UInt64(tableBits - 1)
  return command
}

/// VMAPP with Valid clear. `deallocate` is the architectural final-deallocation
/// transition bit: true only when no other ITS still maps the vPE. A v4.1
/// unmap is self-synchronizing, so there is deliberately no implicit VSYNC in
/// this encoding.
@_semantics("tarwin.context.any")
public func armGICv41UnmapVPECommand(vpe: UInt16, deallocate: Bool) -> ArmITSCommand {
  var command = armITSCommand(.mapVirtualPE)
  if deallocate { command.word0 |= UInt64(1) << 8 }
  command.word1 |= UInt64(vpe) << 32
  return command
}

/// VMAPTI, routing a physical device's (device, event) input directly to
/// `virtualInterrupt` of `vpe`. In GICv4.1 the doorbell field carries the
/// architectural no-doorbell selector because notification is the vPE's
/// default doorbell. The virtual interrupt must itself be an architectural
/// LPI; whether it fits the vPE table width is checked by the validated
/// composition wrapper below.
@_semantics("tarwin.context.any")
public func armGICv41MapVirtualInterruptCommand(
  device: UInt32, event: UInt32, vpe: UInt16, virtualInterrupt: UInt32
) -> ArmITSCommand? {
  guard armGICInterruptClass(virtualInterrupt) == .lpi else { return nil }
  var command = armITSCommand(.mapVirtualEventToInterrupt)
  command.word0 |= UInt64(device) << 32
  command.word1 |= UInt64(vpe) << 32 | UInt64(event)
  command.word2 |= UInt64(armGICv41NoDoorbell) << 32 | UInt64(virtualInterrupt)
  return command
}

/// VMOVI, moving a direct-injection mapping to another vPE while preserving
/// its virtual LPI number. Bit 0 of word 2 is the architectural doorbell
/// field-valid bit; in the v4.1 encoding that field is the no-doorbell
/// selector above.
@_semantics("tarwin.context.any")
public func armGICv41MoveVirtualInterruptCommand(
  device: UInt32, event: UInt32, vpe: UInt16
) -> ArmITSCommand {
  var command = armITSCommand(.moveVirtualInterrupt)
  command.word0 |= UInt64(device) << 32
  command.word1 |= UInt64(vpe) << 32 | UInt64(event)
  command.word2 |= UInt64(armGICv41NoDoorbell) << 32 | 1
  return command
}

/// VMOVP, moving a vPE to the redistributor named by `target`. `sequence`
/// and `itsList` are the architecture's movement-serialization words; whether
/// a machine needs the multi-ITS list form is discovered from GITS_TYPER.VMOVP.
/// Bit 63 of word 2 is the command's DB field-present bit, and word 3 carries
/// the vPE's physical default-doorbell LPI.
@_semantics("tarwin.context.any")
public func armGICv41MoveVPECommand(
  vpe: UInt16, target: ArmGICITSTarget, sequence: UInt16, itsList: UInt16,
  doorbell: UInt32
) -> ArmITSCommand? {
  guard armGICInterruptClass(doorbell) == .lpi,
    let targetField = armGICITSTargetField(target)
  else { return nil }
  var command = armITSCommand(.moveVirtualPE)
  command.word0 |= UInt64(sequence) << 32
  command.word1 |= UInt64(vpe) << 32 | UInt64(itsList)
  command.word2 |= UInt64(1) << 63 | targetField
  command.word3 |= UInt64(doorbell)
  return command
}

/// VSYNC, completion serialization for prior commands affecting `vpe`.
@_semantics("tarwin.context.any")
public func armGICv41SynchronizeCommand(vpe: UInt16) -> ArmITSCommand {
  var command = armITSCommand(.virtualSynchronize)
  command.word1 |= UInt64(vpe) << 32
  return command
}

/// VINVALL, reloading every cached vLPI configuration of `vpe`.
@_semantics("tarwin.context.any")
public func armGICv41InvalidateAllCommand(vpe: UInt16) -> ArmITSCommand {
  var command = armITSCommand(.invalidateVirtualAll)
  command.word1 |= UInt64(vpe) << 32
  return command
}

/// GICR_INVLPIR for one vLPI: V in bit 63, vPEID in bits [47:32] and the
/// virtual INTID in bits [31:0]. This is the virtual form; the physical-LPI
/// form leaves V and vPEID zero and is emitted by `invalidateLPI` on the MMIO
/// redistributor type.
@_semantics("tarwin.context.any")
public func armGICv41InvalidateLPIRegisterValue(vpe: UInt16, virtualInterrupt: UInt32) -> UInt64? {
  guard armGICInterruptClass(virtualInterrupt) == .lpi else { return nil }
  return UInt64(1) << 63 | UInt64(vpe) << 32 | UInt64(virtualInterrupt)
}

/// GICR_INVALLR for every vLPI configuration of one vPE.
@_semantics("tarwin.context.any")
public func armGICv41InvalidateAllRegisterValue(vpe: UInt16) -> UInt64 {
  UInt64(1) << 63 | UInt64(vpe) << 32
}

/// The GICR_VPENDBASER write that makes `vpe` resident on its CPU while the
/// virtual CPU runs, with the virtual group enables in their architectural
/// positions.
@_semantics("tarwin.context.any")
public func armGICv41VPEPendingBaseResidentValue(vpe: UInt16, group0: Bool, group1: Bool) -> UInt64 {
  UInt64(1) << 63 | (group0 ? UInt64(1) << 59 : 0) | (group1 ? UInt64(1) << 58 : 0)
    | UInt64(vpe)
}

/// The control-only GICR_VPENDBASER non-resident bit pattern, used when no
/// resident fields need to be preserved (notably initial table teardown). A
/// live vCPU deschedule normally starts from clean machine readback with
/// `armGICv41VPEPendingBaseNonResidentTransition`. When the vCPU
/// is blocked, bit 62 requests its default doorbell if another interrupt becomes
/// pending while it is parked. When the vCPU was merely preempted and remains
/// runnable, bit 61 is written instead: that is the architecture's
/// pending-last/no-doorbell parking state, because a preempted vCPU must not
/// consume a doorbell merely for losing the CPU. Passing zero here would ask
/// for neither behavior and could strand a wake-producing interrupt.
@_semantics("tarwin.context.any")
public func armGICv41VPEPendingBaseNonResidentValue(requestDoorbell: Bool) -> UInt64 {
  UInt64(1) << (requestDoorbell ? 62 : 61)
}

/// Form the exact non-resident transition write from a current resident
/// GICR_VPENDBASER sample whose initial pending-table scan is complete. The
/// architecture uses read-modify-write polarity here: Valid is cleared, but
/// the resident vPE/group fields already present in the sample are preserved;
/// a blocked vCPU clears PendingLast and sets DB so a later wake requests its
/// doorbell, while a preempted runnable vCPU sets PendingLast and clears DB.
/// Nil means the input is not a clean resident sample (Valid clear or Dirty
/// still set), so writing a parking value now would conflate incomplete
/// machine evidence with a deliberate deschedule.
@_semantics("tarwin.context.any")
public func armGICv41VPEPendingBaseNonResidentTransition(
  currentReadback: UInt64, requestDoorbell: Bool
) -> UInt64? {
  let valid = UInt64(1) << 63
  let dirty = UInt64(1) << 60
  let pendingLast = UInt64(1) << 61
  let doorbell = UInt64(1) << 62
  guard currentReadback & valid != 0, currentReadback & dirty == 0 else { return nil }
  var value = currentReadback & ~valid
  if requestDoorbell {
    value &= ~pendingLast
    value |= doorbell
  } else {
    value &= ~doorbell
    value |= pendingLast
  }
  return value
}

/// The two completion facts software reads back from GICR_VPENDBASER after a
/// non-resident write: Dirty clear means the pending-table writeout has
/// finished, and PendingLast records whether vLPIs remained pending.
@_semantics("tarwin.context.any")
public func armGICv41VPEPendingBaseReadbackState(_ rawValue: UInt64) -> (dirty: Bool, pendingLast: Bool) {
  (rawValue & (UInt64(1) << 60) != 0, rawValue & (UInt64(1) << 61) != 0)
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Validated Group-1 acknowledgement and completion operations for the
  /// architectural half of §18.2. Masking the interrupt source/controller and
  /// posting the driver completion occur between these operations in the
  /// composition. `finish` is valid only for the exact acknowledged ID and
  /// uses separate EOIR/DIR mode so deactivation is never implicit or repeated.
  public enum ArmGICGroup1InterruptIO {
    /// Program this CPU interface for the explicit EOIR-then-DIR completion
    /// sequence below. The read-modify-write preserves the implementation's
    /// capability fields; only the architectural EOImode control changes.
    @_semantics("tarwin.context.any")
    public static func enableSeparateDeactivation() {
      ArmGICCPUInterface.writeControl(
        armGICCPUInterfaceSeparateDeactivationWrite(current: ArmGICCPUInterface.readControl()))
    }

    @_semantics("tarwin.context.any")
    public static func acknowledge() -> UInt32? {
      armGICAcknowledgedGroup1Interrupt(ArmGICCPUInterface.acknowledgeGroup1())
    }

    @_semantics("tarwin.context.any")
    public static func finish(_ interrupt: UInt32) {
      ArmGICCPUInterface.endGroup1(UInt64(interrupt))
      // An LPI has no active state: the priority drop completes it, and
      // ICC_DIR_EL1 names only SGIs, PPIs and SPIs.
      guard armGICInterruptClass(interrupt) != .lpi else { return }
      ArmGICCPUInterface.deactivate(UInt64(interrupt))
    }
  }

  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_load8") private func mmioLoad8(_ address: UInt64) -> UInt8
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_load32") private func mmioLoad32(_ address: UInt64) -> UInt32
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_load64") private func mmioLoad64(_ address: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_store8") private func mmioStore8(_ address: UInt64, _ value: UInt8)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_store32") private func mmioStore32(_ address: UInt64, _ value: UInt32)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_store64") private func mmioStore64(_ address: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_sync") private func mmioSync()
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_cache_clean_poc") private func cacheCleanPoC(_ address: UInt64)

  /// Make one updated LPI property byte visible to redistributors before a
  /// direct or ITS invalidation. The configuration table's GICR_PROPBASER
  /// memory type decides whether a point-of-coherency clean is required. A
  /// non-cacheable/shareable composition still needs the system barrier that
  /// orders the table write before the subsequent invalidation register or
  /// command-queue write; the cacheable form includes that completion barrier.
  @_semantics("tarwin.context.any")
  public func armGICPublishLPIConfigurationByte(
    atKernelVirtualAddress address: UInt64, requiresPointOfCoherencyClean: Bool
  ) -> Bool {
    guard address != 0 else { return false }
    if requiresPointOfCoherencyClean {
      cacheCleanPoC(address)
    } else {
      mmioSync()
    }
    return true
  }

  /// A mapped GIC distributor frame. `base` is the kernel virtual address of a
  /// device-nGnRnE mapping of the architectural 64 KiB GICD frame. The caller
  /// owns mapping lifetime and serializes register sequences that require it.
  public struct ArmGICDistributorMMIO: ~Copyable {
    public let base: UInt64

    @_semantics("tarwin.context.any")
    public init?(base: UInt64) {
      guard base != 0, base & 4095 == 0 else { return nil }
      self.base = base
    }

    @_semantics("tarwin.context.any")
    private func address(_ offset: UInt64) -> UInt64 { base + offset }
    @_semantics("tarwin.context.any")
    public func read32(_ offset: ArmGICDistributorOffset) -> UInt32 { mmioLoad32(address(offset.rawValue)) }
    @_semantics("tarwin.context.any")
    public func write32(_ offset: ArmGICDistributorOffset, _ value: UInt32) {
      mmioStore32(address(offset.rawValue), value)
    }
    @_semantics("tarwin.context.any")
    public func write64(at offset: UInt64, _ value: UInt64) { mmioStore64(address(offset), value) }

    @_semantics("tarwin.context.any")
    public func synchronize() { mmioSync() }

    @_semantics("tarwin.context.any")
    public func waitForRegisterWriteComplete() -> Bool {
      // The caller supplies the timeout policy. This single read is the exact
      // completion bit test; polling composition can repeat it with a deadline.
      read32(.control) & ArmGICDistributorControl.registerWritePending == 0
    }

    @_semantics("tarwin.context.any")
    public func setSPIEnabled(_ id: UInt32, enabled: Bool) -> Bool {
      guard let field = armGICEnableOffset(for: id, enabled: enabled) else { return false }
      mmioStore32(address(field.offset), field.mask)
      return true
    }

    /// Make one ordinary SPI a non-secure Group 1 interrupt: its GICD_IGROUPR
    /// bit set and its GICD_IGRPMODR bit clear. Interrupts reset to Group 0,
    /// which the CPU interface signals as FIQ and `ICC_IAR1` never returns, so
    /// this precedes enabling. The registers are shared by 32 interrupts and
    /// have no set/clear form; the caller serializes distributor programming.
    @_semantics("tarwin.context.any")
    public func assignSPIToGroup1(_ id: UInt32) -> Bool {
      guard armGICInterruptClass(id) == .spi,
        let group = armGICIndexedOffset(base: .group, id: id),
        let modifier = armGICIndexedOffset(base: .groupModifier, id: id)
      else { return false }
      mmioStore32(address(modifier.offset), mmioLoad32(address(modifier.offset)) & ~modifier.mask)
      mmioStore32(address(group.offset), mmioLoad32(address(group.offset)) | group.mask)
      return mmioLoad32(address(group.offset)) & group.mask != 0
    }

    @_semantics("tarwin.context.any")
    public func writePriority(_ id: UInt32, _ priority: UInt8) -> Bool {
      guard let offset = armGICDistributorPriorityOffset(for: id) else { return false }
      mmioStore8(address(offset), priority)
      return true
    }

    @_semantics("tarwin.context.any")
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
    @_semantics("tarwin.context.any")
    public var sgiBase: UInt64 { rdBase + 65536 }
    /// The architectural vLPI frame in the redistributor layout. On GICv4.1
    /// this frame carries vPE table/residency and virtual-SGI registers.
    @_semantics("tarwin.context.any")
    public var vlpiBase: UInt64 { rdBase + 131072 }

    @_semantics("tarwin.context.any")
    public init?(rdBase: UInt64) {
      guard rdBase != 0, rdBase & 4095 == 0 else { return nil }
      self.rdBase = rdBase
    }

    @_semantics("tarwin.context.any")
    public func read32(_ offset: ArmGICRedistributorOffset) -> UInt32 {
      mmioLoad32(rdBase + offset.rawValue)
    }
    @_semantics("tarwin.context.any")
    public func write32(_ offset: ArmGICRedistributorOffset, _ value: UInt32) {
      mmioStore32(rdBase + offset.rawValue, value)
    }
    @_semantics("tarwin.context.any")
    public func read64(_ offset: ArmGICRedistributorOffset) -> UInt64 {
      mmioLoad64(rdBase + offset.rawValue)
    }
    @_semantics("tarwin.context.any")
    public func write64(_ offset: ArmGICRedistributorOffset, _ value: UInt64) {
      mmioStore64(rdBase + offset.rawValue, value)
    }

    @_semantics("tarwin.context.any")
    public func wakeWrite() {
      write32(.waker, ArmGICRedistributorWaker.wakeWrite(current: read32(.waker)))
    }

    @_semantics("tarwin.context.any")
    public func wakeReadComplete() -> Bool {
      ArmGICRedistributorWaker.isAwake(read32(.waker))
    }

    /// Make one implemented SGI, PPI or extended PPI of this CPU a
    /// non-secure Group 1 interrupt: its GICR_IGROUPR bit set and its
    /// GICR_IGRPMODR bit clear, read back. Private interrupts reset to
    /// Group 0, which the CPU interface signals as FIQ and `ICC_IAR1` never
    /// returns, so this precedes enabling. Only the CPU that owns the
    /// redistributor programs it. The implemented-PPI evidence is read from
    /// that same redistributor rather than assumed from the architectural
    /// extended-PPI range.
    @_semantics("tarwin.context.any")
    public func assignPrivateToGroup1(_ id: UInt32) -> Bool {
      let typer = ArmGICRedistributorTyper(rawValue: read64(.typer))
      guard armGICPrivateInterruptImplemented(id, typer: typer),
        let bit = armGICPrivateRegisterBit(id)
      else { return false }
      let group = sgiBase + 0x80 + UInt64(bit.word) * 4
      let modifier = sgiBase + 0xd00 + UInt64(bit.word) * 4
      mmioStore32(modifier, mmioLoad32(modifier) & ~bit.mask)
      mmioStore32(group, mmioLoad32(group) | bit.mask)
      return mmioLoad32(group) & bit.mask != 0
    }

    @_semantics("tarwin.context.any")
    public func setPrivateEnabled(_ id: UInt32, enabled: Bool) -> Bool {
      let typer = ArmGICRedistributorTyper(rawValue: read64(.typer))
      guard armGICPrivateInterruptImplemented(id, typer: typer),
        let bit = armGICPrivateRegisterBit(id)
      else { return false }
      let offset: UInt64 = enabled ? 0x100 : 0x180
      mmioStore32(sgiBase + offset + UInt64(bit.word) * 4, bit.mask)
      return true
    }

    @_semantics("tarwin.context.any")
    public func writePrivatePriority(_ id: UInt32, _ priority: UInt8) -> Bool {
      let typer = ArmGICRedistributorTyper(rawValue: read64(.typer))
      guard armGICPrivateInterruptImplemented(id, typer: typer),
        let offset = armGICPriorityOffset(for: id)
      else { return false }
      mmioStore8(sgiBase + offset, priority)
      return true
    }

    /// Make the kernel's IPIs (Tarwin §18.3) deliverable to the CPU that owns
    /// this redistributor: apply `ArmKernelIPIRedistributorPlan` in its
    /// order, waiting for GICR_CTLR.RWP after the disable as the
    /// architecture requires, and prove the result by reading it back. Only
    /// the owning CPU calls this, after its redistributor is awake.
    /// `registerWritePolls` bounds the wait; false means the write never
    /// completed or a register did not hold what was written, and no IPI may
    /// be sent to this CPU.
    @_semantics("tarwin.context.any")
    public func installKernelIPIs(policy: ArmGICPseudoNMIPolicy, registerWritePolls: UInt32) -> Bool {
      let plan = ArmKernelIPIRedistributorPlan(
        policy: policy, currentGroup: mmioLoad32(sgiBase + ArmKernelIPIRedistributorPlan.group0))
      var index = 0
      while let write = plan.write(at: index) {
        switch write.width {
        case .byte: mmioStore8(sgiBase + write.offset, UInt8(truncatingIfNeeded: write.value))
        case .word: mmioStore32(sgiBase + write.offset, write.value)
        }
        if index == 0 {
          var polls = registerWritePolls
          while read32(.control) & ArmGICRedistributorControl.registerWritePending != 0 {
            guard polls != 0 else { return false }
            polls -= 1
          }
        }
        index += 1
      }
      mmioSync()
      let sgis = ArmKernelIPIRedistributorPlan.kernelSGIs
      guard mmioLoad32(sgiBase + ArmKernelIPIRedistributorPlan.group0) & sgis == sgis,
        mmioLoad32(sgiBase + ArmKernelIPIRedistributorPlan.enableSet0)
          & ArmKernelIPIRedistributorPlan.allSGIs == sgis
      else { return false }
      var ipi: UInt8 = 0
      while let kind = ArmKernelIPI(rawValue: ipi) {
        guard
          mmioLoad8(sgiBase + ArmKernelIPIRedistributorPlan.priority + UInt64(kind.interruptID))
            == kind.priority(in: policy)
        else { return false }
        ipi += 1
      }
      return true
    }

    /// Give this redistributor its LPI tables and turn physical LPIs on
    /// (Tarwin §18.1: LPIs carry MSIs). `propertiesBase` and `pendingBase`
    /// are `armGICRPropertiesBase` and `armGICRPendingBase` values over
    /// memory the caller pinned and initialized: every property byte written
    /// (zero is a disabled LPI) and the pending table zeroed. The tables
    /// cannot change while LPIs are enabled, so a redistributor that already
    /// has them on is refused, and the result is true only when the table
    /// addresses, the identifier width and the enable bit read back.
    @_semantics("tarwin.context.any")
    public func enableLPIs(propertiesBase: UInt64, pendingBase: UInt64) -> Bool {
      let control = read32(.control)
      guard control & ArmGICRedistributorControl.enableLPIs == 0,
        ArmGICRedistributorTyper(rawValue: read64(.typer)).supportsPhysicalLPIs
      else { return false }
      let propertiesFields: UInt64 = 0x000f_ffff_ffff_f01f
      let pendingFields: UInt64 = 0x000f_ffff_ffff_0000
      write64(.propertiesBase, propertiesBase)
      write64(.pendingBase, pendingBase)
      guard read64(.propertiesBase) & propertiesFields == propertiesBase & propertiesFields,
        read64(.pendingBase) & pendingFields == pendingBase & pendingFields
      else { return false }
      write32(.control, control | ArmGICRedistributorControl.enableLPIs)
      mmioSync()
      return read32(.control) & ArmGICRedistributorControl.enableLPIs != 0
    }

    /// Read or write one architectural register in this redistributor's vLPI
    /// frame. The caller must already have proved the frame exists (GICR_TYPER
    /// virtual-LPI evidence), mapped it as device memory and serialized the
    /// vPE/residency transition it is performing. These are exact register
    /// access primitives, not a hidden parking or completion policy.
    @_semantics("tarwin.context.any")
    public func readVirtualLPI32(_ offset: ArmGICVirtualLPIFrameOffset) -> UInt32 {
      mmioLoad32(vlpiBase + offset.rawValue)
    }
    @_semantics("tarwin.context.any")
    public func writeVirtualLPI32(_ offset: ArmGICVirtualLPIFrameOffset, _ value: UInt32) {
      mmioStore32(vlpiBase + offset.rawValue, value)
    }
    @_semantics("tarwin.context.any")
    public func readVirtualLPI64(_ offset: ArmGICVirtualLPIFrameOffset) -> UInt64 {
      mmioLoad64(vlpiBase + offset.rawValue)
    }
    @_semantics("tarwin.context.any")
    public func writeVirtualLPI64(_ offset: ArmGICVirtualLPIFrameOffset, _ value: UInt64) {
      mmioStore64(vlpiBase + offset.rawValue, value)
    }

    /// Probe this redistributor's vPE-table page granularity and read-only
    /// entry size before any valid table exists. Nil means a table is already
    /// live; probing then would mutate machine state rather than discover it.
    /// The caller performs this before publishing `ArmGICv41VPETableBase` and
    /// uses the exact returned entry size in the table shape.
    @_semantics("tarwin.context.any")
    public func probeVPETableGeometry() -> ArmGICv41VPETableDiscovery? {
      guard readVirtualLPI64(.virtualPropertiesBase) & (UInt64(1) << 63) == 0
      else { return nil }
      writeVirtualLPI64(
        .virtualPropertiesBase, armGICv41VPETablePageSizeProbeWrite(.page64K))
      mmioSync()
      return ArmGICv41VPETableDiscovery(rawValue: readVirtualLPI64(.virtualPropertiesBase))
    }

    /// Publish a validated vPE table exactly once and prove the complete
    /// architectural register value by readback. False means a table is
    /// already valid or the machine did not retain the exact publication;
    /// replacing a live table is a composition teardown sequence, never an
    /// overwrite hidden inside this primitive.
    @_semantics("tarwin.context.any")
    public func publishVPETableBase(_ table: ArmGICv41VPETableBase) -> Bool {
      guard readVirtualLPI64(.virtualPropertiesBase) & (UInt64(1) << 63) == 0
      else { return false }
      writeVirtualLPI64(.virtualPropertiesBase, table.rawValue)
      mmioSync()
      return readVirtualLPI64(.virtualPropertiesBase) == table.rawValue
    }

    /// Publish a resident vPE exactly and prove the architectural lane by
    /// readback. This does not imply that the ITS VMAPP/VSYNC residency proof
    /// has completed; it is only the local redistributor write half.
    @_semantics("tarwin.context.any")
    public func publishVPEResident(vpe: UInt16, group0: Bool, group1: Bool) -> Bool {
      let value = armGICv41VPEPendingBaseResidentValue(vpe: vpe, group0: group0, group1: group1)
      writeVirtualLPI64(.virtualPendingBase, value)
      mmioSync()
      return readVirtualLPI64(.virtualPendingBase) & 0x8c00_0000_0000_ffff == value
    }

    /// Park the current vPE in the exact blocked or preempted form when the
    /// present readback is a clean resident sample, then return one immediate
    /// post-write sample. Nil means no write was made because the machine was
    /// still dirty or not resident; the caller decides the bounded retry and
    /// interprets Dirty/PendingLast completion evidence.
    @_semantics("tarwin.context.any")
    public func parkVPE(requestDoorbell: Bool) -> UInt64? {
      let current = readVirtualLPI64(.virtualPendingBase)
      guard
        let transition = armGICv41VPEPendingBaseNonResidentTransition(
          currentReadback: current, requestDoorbell: requestDoorbell)
      else { return nil }
      writeVirtualLPI64(.virtualPendingBase, transition)
      mmioSync()
      return readVirtualLPI64(.virtualPendingBase)
    }

    /// Select one vPE for a subsequent GICR_VSGIPENDR sample. Selection and
    /// sampling are separate because the busy bit is architectural completion
    /// evidence; composing them into a bounded poll remains caller policy.
    @_semantics("tarwin.context.any")
    public func selectVirtualSGIPendingVPE(_ vpe: UInt16) {
      writeVirtualLPI32(.virtualSGI, UInt32(vpe))
    }

    /// One validated virtual-SGI pending sample after selection. Busy remains
    /// explicit in the result; nil is reserved malformed machine evidence,
    /// never an empty pend bitmap.
    @_semantics("tarwin.context.any")
    public func virtualSGIPendingStatus() -> ArmGICv41VirtualSGIPendingStatus? {
      ArmGICv41VirtualSGIPendingStatus(rawValue: readVirtualLPI32(.virtualSGIPending))
    }

    /// Directly invalidate one physical LPI configuration entry. The caller
    /// must already have proved direct invalidation with
    /// `armGICSupportsDirectLPIInvalidation`, ordered the configuration-table
    /// write for the redistributor's chosen memory type, and then wait with
    /// `synchronizationComplete` before treating the mask/unmask as complete.
    @_semantics("tarwin.context.any")
    public func invalidateLPI(_ interrupt: UInt32) -> Bool {
      guard armGICInterruptClass(interrupt) == .lpi else { return false }
      write64(.invalidateLPI, UInt64(interrupt))
      return true
    }

    /// One read of GICR_SYNCR's completion state. Repeating it with the
    /// composition's bounded timeout is deliberate: hiding an unbounded loop
    /// here would make an interrupt-mask path non-AnyContext.
    @_semantics("tarwin.context.any")
    public func synchronizationComplete() -> Bool {
      read32(.synchronize) & ArmGICRedistributorSynchronize.busy == 0
    }
  }

  /// A mapped ITS control frame. Queue ownership, command completion waiting
  /// and device-table lifetime are deliberately composition responsibilities.
  public struct ArmGICITSMMIO: ~Copyable {
    public let base: UInt64

    @_semantics("tarwin.context.any")
    public init?(base: UInt64) {
      guard base != 0, base & 4095 == 0 else { return nil }
      self.base = base
    }

    @_semantics("tarwin.context.any")
    public func read32(_ offset: ArmGICITSOffset) -> UInt32 { mmioLoad32(base + offset.rawValue) }
    @_semantics("tarwin.context.any")
    public func write32(_ offset: ArmGICITSOffset, _ value: UInt32) {
      mmioStore32(base + offset.rawValue, value)
    }
    @_semantics("tarwin.context.any")
    public func read64(_ offset: ArmGICITSOffset) -> UInt64 { mmioLoad64(base + offset.rawValue) }
    @_semantics("tarwin.context.any")
    public func write64(_ offset: ArmGICITSOffset, _ value: UInt64) {
      mmioStore64(base + offset.rawValue, value)
    }

    /// Trigger one already configured virtual SGI through GITS_SGIR. False
    /// means the architectural SGI number is unrepresentable; vPE width and
    /// configuration correctness are validated before this machine write by
    /// the direct-injection composition.
    @_semantics("tarwin.context.any")
    public func triggerVirtualSGI(vpe: UInt16, interrupt: UInt8) -> Bool {
      guard let value = armGICv41VirtualSGITriggerValue(vpe: vpe, interrupt: interrupt)
      else { return false }
      write64(.virtualSGITrigger, value)
      return true
    }

    @_semantics("tarwin.context.any")
    public func writeTableBase(index: UInt8, value: UInt64) -> Bool {
      guard index < 8 else { return false }
      mmioStore64(base + ArmGICITSOffset.tableBase0.rawValue + UInt64(index) * 8, value)
      return true
    }
    @_semantics("tarwin.context.any")
    public func readTableBase(index: UInt8) -> UInt64? {
      guard index < 8 else { return nil }
      return mmioLoad64(base + ArmGICITSOffset.tableBase0.rawValue + UInt64(index) * 8)
    }
    @_semantics("tarwin.context.any")
    public func synchronize() { mmioSync() }
  }

  /// The command queue of one ITS, live. `queueKernelAddress` is where the
  /// kernel reaches the memory whose physical address GITS_CBASER holds, and
  /// `queueBytes` its size. The holder of the ITS's command lock is the only
  /// writer of that memory and of GITS_CWRITER.
  public struct ArmGICITSCommandQueue: ~Copyable {
    private let its: UInt64
    private let queue: UInt64
    public let queueBytes: UInt32

    @_semantics("tarwin.context.any")
    public init?(its: borrowing ArmGICITSMMIO, queueKernelAddress: UInt64, queueBytes: UInt32) {
      guard queueKernelAddress != 0, queueKernelAddress & 4095 == 0,
        queueBytes >= 4096, queueBytes & 4095 == 0, queueBytes <= 256 * 4096
      else { return nil }
      self.its = its.base
      self.queue = queueKernelAddress
      self.queueBytes = queueBytes
    }

    /// Append one command and hand it to the ITS. False, with nothing
    /// written, when the queue is full, the ITS reports a stall, or a
    /// register holds no valid offset: the caller waits or treats the ITS as
    /// failed, and never overwrites a command the ITS has not read.
    // Invariant: `tail` was validated against `queueBytes` by
    // `armGICITSCommandQueueFreeBytes`, so the four words lie inside the
    // queue memory the initializer's caller pinned; the command lock makes
    // this the only writer, and the ITS reads the entry only after the
    // GITS_CWRITER write below.
    @_semantics("tarwin.context.any")
    public func submit(_ command: ArmITSCommand) -> Bool {
      let writer = mmioLoad64(its + ArmGICITSOffset.commandWrite.rawValue)
      guard writer & ~UInt64(0xf_ffe0) == 0,
        let reader = armGICITSCommandReaderValue(
          mmioLoad64(its + ArmGICITSOffset.commandRead.rawValue)),
        !reader.stalled
      else { return false }
      let tail = UInt32(writer)
      guard
        let free = armGICITSCommandQueueFreeBytes(
          writer: tail, reader: reader.byteOffset, queueBytes: queueBytes),
        free >= UInt32(ArmITSCommand.byteCount),
        let next = armGICITSCommandQueueAdvance(byteOffset: tail, queueBytes: queueBytes),
        let value = armGICITSCommandWriterValue(byteOffset: next, queueBytes: queueBytes)
      else { return false }
      let entry = queue + UInt64(tail)
      let words = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(entry))!
      unsafe words[0] = command.word0
      unsafe words[1] = command.word1
      unsafe words[2] = command.word2
      unsafe words[3] = command.word3
      // The ITS reads memory, not this CPU's cache; the smallest cache line
      // the architecture allows is sixteen bytes.
      cacheCleanPoC(entry)
      cacheCleanPoC(entry + 16)
      mmioStore64(its + ArmGICITSOffset.commandWrite.rawValue, value)
      return true
    }

    /// Publish one fixed bounded command batch transactionally. The queue
    /// writer and reader are validated and the whole batch is prefitted
    /// before the first queue-memory write; the entries are then copied in
    /// order, cleaned to the point of coherence, and committed by one final
    /// GITS_CWRITER update. False means no command in the batch became
    /// visible to the ITS: either preflight failed before any write, or an
    /// impossible post-preflight inconsistency stopped before the committing
    /// writer update. True means every command became visible in publication
    /// order.
    ///
    /// Completion waiting remains composition-owned. A batch whose last
    /// command is SYNC or VSYNC is drained architecturally only when the ITS
    /// has consumed that final command; `isDrained` is the single machine
    /// sample a bounded wait may repeat.
    // Invariant: `armGICITSCommandQueueBatchWriter` proved that every offset
    // visited below is a whole in-queue command slot and that the slots were
    // free at the preflight sample. The command lock makes this the only
    // writer, so the ITS cannot consume any of them until the single writer
    // update after all cache maintenance. The caller pinned the whole queue.
    @_semantics("tarwin.context.any")
    public func publish(_ batch: ArmGICITSCommandBatch) -> Bool {
      let writer = mmioLoad64(its + ArmGICITSOffset.commandWrite.rawValue)
      guard writer & ~UInt64(0xf_ffe0) == 0,
        let reader = armGICITSCommandReaderValue(
          mmioLoad64(its + ArmGICITSOffset.commandRead.rawValue)),
        !reader.stalled
      else { return false }
      let tail = UInt32(writer)
      guard
        let finalTail = armGICITSCommandQueueBatchWriter(
          writer: tail, reader: reader.byteOffset, queueBytes: queueBytes,
          commandCount: batch.count),
        let finalValue = armGICITSCommandWriterValue(
          byteOffset: finalTail, queueBytes: queueBytes)
      else { return false }

      var entryOffset = tail
      var index = 0
      while index < Int(batch.count) {
        guard let command = batch.command(at: index),
          let next = armGICITSCommandQueueAdvance(
            byteOffset: entryOffset, queueBytes: queueBytes)
        else { return false }
        let entry = queue + UInt64(entryOffset)
        let words = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(entry))!
        unsafe words[0] = command.word0
        unsafe words[1] = command.word1
        unsafe words[2] = command.word2
        unsafe words[3] = command.word3
        // As for a single command, the smallest cache line the architecture
        // allows is sixteen bytes and the ITS reads memory, not this CPU's
        // cache. Cleaning precedes the one committing writer update.
        cacheCleanPoC(entry)
        cacheCleanPoC(entry + 16)
        entryOffset = next
        index += 1
      }
      mmioStore64(its + ArmGICITSOffset.commandWrite.rawValue, finalValue)
      return true
    }

    /// One read of the queue's state: true when the ITS has taken every
    /// command submitted, false while it still works, nil when it stalled on
    /// a command error or reports no valid offset.
    @_semantics("tarwin.context.any")
    public func isDrained() -> Bool? {
      guard
        let reader = armGICITSCommandReaderValue(
          mmioLoad64(its + ArmGICITSOffset.commandRead.rawValue)),
        !reader.stalled
      else { return nil }
      return UInt64(reader.byteOffset) == mmioLoad64(its + ArmGICITSOffset.commandWrite.rawValue)
    }
  }
#endif
