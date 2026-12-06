/// RISC-V IOMMU architectural register facts, capability admission,
/// device-directory geometry and queue-position arithmetic (Tarwin §§5.2,
/// 18.2 and 19.4). The composition owns firmware discovery, MMIO access,
/// allocation of the pinned tables and queues, mutual exclusion and interrupt
/// service. This surface owns the architecture's exact encodings and refuses
/// malformed evidence before it can become device-visible state.
public enum RvIOMMURegister {
  public static let capabilities: UInt32 = 0x0000
  public static let featureControl: UInt32 = 0x0008
  public static let deviceDirectoryPointer: UInt32 = 0x0010
  public static let commandQueueBase: UInt32 = 0x0018
  public static let commandQueueHead: UInt32 = 0x0020
  public static let commandQueueTail: UInt32 = 0x0024
  public static let faultQueueBase: UInt32 = 0x0028
  public static let faultQueueHead: UInt32 = 0x0030
  public static let faultQueueTail: UInt32 = 0x0034
  public static let pageRequestQueueBase: UInt32 = 0x0038
  public static let pageRequestQueueHead: UInt32 = 0x0040
  public static let pageRequestQueueTail: UInt32 = 0x0044
  public static let commandQueueCSR: UInt32 = 0x0048
  public static let faultQueueCSR: UInt32 = 0x004c
  public static let pageRequestQueueCSR: UInt32 = 0x0050
  public static let interruptPendingStatus: UInt32 = 0x0054
  public static let counterOverflowStatus: UInt32 = 0x0058
  public static let counterInhibit: UInt32 = 0x005c
  public static let cyclesCounter: UInt32 = 0x0060
  public static let eventCounterBase: UInt32 = 0x0068
  public static let eventSelectorBase: UInt32 = 0x0160
  public static let translationRequestIOVA: UInt32 = 0x0258
  public static let translationRequestControl: UInt32 = 0x0260
  public static let translationResponse: UInt32 = 0x0268
  public static let interruptCauseVector: UInt32 = 0x02f8
  public static let msiConfigurationBase: UInt32 = 0x0300
  public static let registerWindowBytes: UInt32 = 0x1000
  public static let eventCounterCount: UInt32 = 31

  /// Offset of one of the 31 performance-monitor event counters. Index zero
  /// is the first programmable counter; the architecturally separate cycle
  /// counter is not part of this array.
  @_semantics("tarwin.context.any")
  public static func eventCounterOffset(_ index: UInt32) -> UInt32? {
    guard index < eventCounterCount else { return nil }
    return eventCounterBase + index * 8
  }

  /// Offset of one of the 31 event selectors, paired by index with
  /// `eventCounterOffset`.
  @_semantics("tarwin.context.any")
  public static func eventSelectorOffset(_ index: UInt32) -> UInt32? {
    guard index < eventCounterCount else { return nil }
    return eventSelectorBase + index * 8
  }

  /// Offset of one of thirty-two MSI configuration-table entries.
  @_semantics("tarwin.context.any")
  public static func msiConfigurationOffset(_ vector: UInt32) -> UInt32? {
    guard vector < 32 else { return nil }
    return msiConfigurationBase + vector * 8
  }
}

/// The interrupt-signalling forms a RISC-V IOMMU implements. MSI is the
/// mandatory Tarwin form on an AIA machine; wired signalling is admitted only
/// as platform evidence, never as a substitute that leaves MSIs unremapped.
public enum RvIOMMUInterruptGeneration: UInt64, Equatable, Sendable {
  case msi = 0
  case wired = 1
  case both = 2
}

/// Validated `capabilities` register evidence. Reserved bits must read zero:
/// a unit that violates the ratified register contract is not a safe owner of
/// DMA isolation, even when the bits it does implement look familiar.
public struct RvIOMMUCapabilities: Equatable, Sendable {
  /// The architectural 1.0 version encoding used by the ratified register.
  public static let version1: UInt8 = 0x10

  public let rawValue: UInt64
  public let version: UInt8
  public let supportsSv32: Bool
  public let supportsSv39: Bool
  public let supportsSv48: Bool
  public let supportsSv57: Bool
  public let supportsSv32x4: Bool
  public let supportsSv39x4: Bool
  public let supportsSv48x4: Bool
  public let supportsSv57x4: Bool
  public let supportsPageBasedMemoryTypes: Bool
  public let supportsAtomicMRIFUpdate: Bool
  public let supportsFlatMSITables: Bool
  public let supportsMRIF: Bool
  public let supportsAtomicAccessDirtyUpdate: Bool
  public let supportsATS: Bool
  public let supportsTranslatedRequestsToGPA: Bool
  public let interruptGeneration: RvIOMMUInterruptGeneration
  public let supportsPerformanceMonitor: Bool
  public let supportsDebugTranslationRequest: Bool
  /// Implemented physical-address bits, the architectural PAS field.
  public let physicalAddressBits: UInt8
  public let supportsPD8: Bool
  public let supportsPD17: Bool
  public let supportsPD20: Bool

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    // Zero bits are architectural reserved bits at 14:12, 20 and 63:41. Bits
    // not named by the v1.0 register are not optional platform personality;
    // they are evidence that this is not the contract decoded here.
    let reserved = (UInt64(7) << 12) | (UInt64(1) << 20) | (UInt64.max << 41)
    let version = UInt8(rawValue & 0xff)
    let igs = (rawValue >> 28) & 3
    let pas = UInt8((rawValue >> 32) & 0x3f)
    guard version == Self.version1, igs != 3, (32...56).contains(pas),
      rawValue & reserved == 0,
      rawValue & (UInt64(1) << 10) == 0 || rawValue & (UInt64(1) << 9) != 0,
      rawValue & (UInt64(1) << 11) == 0 || rawValue & (UInt64(1) << 10) != 0,
      let interruptGeneration = RvIOMMUInterruptGeneration(rawValue: igs)
    else { return nil }
    self.rawValue = rawValue
    self.version = version
    supportsSv32 = rawValue & (UInt64(1) << 8) != 0
    supportsSv39 = rawValue & (UInt64(1) << 9) != 0
    supportsSv48 = rawValue & (UInt64(1) << 10) != 0
    supportsSv57 = rawValue & (UInt64(1) << 11) != 0
    supportsSv32x4 = rawValue & (UInt64(1) << 16) != 0
    supportsSv39x4 = rawValue & (UInt64(1) << 17) != 0
    supportsSv48x4 = rawValue & (UInt64(1) << 18) != 0
    supportsSv57x4 = rawValue & (UInt64(1) << 19) != 0
    supportsPageBasedMemoryTypes = rawValue & (UInt64(1) << 15) != 0
    supportsAtomicMRIFUpdate = rawValue & (UInt64(1) << 21) != 0
    supportsFlatMSITables = rawValue & (UInt64(1) << 22) != 0
    supportsMRIF = rawValue & (UInt64(1) << 23) != 0
    supportsAtomicAccessDirtyUpdate = rawValue & (UInt64(1) << 24) != 0
    supportsATS = rawValue & (UInt64(1) << 25) != 0
    supportsTranslatedRequestsToGPA = rawValue & (UInt64(1) << 26) != 0
    self.interruptGeneration = interruptGeneration
    supportsPerformanceMonitor = rawValue & (UInt64(1) << 30) != 0
    supportsDebugTranslationRequest = rawValue & (UInt64(1) << 31) != 0
    physicalAddressBits = pas
    supportsPD8 = rawValue & (UInt64(1) << 38) != 0
    supportsPD17 = rawValue & (UInt64(1) << 39) != 0
    supportsPD20 = rawValue & (UInt64(1) << 40) != 0
  }

  /// Whether the unit can isolate ordinary rv64 host DMA domains. Sv48 is the
  /// mandatory rv64 translation baseline of Tarwin; a unit without it cannot
  /// cover the architecture port's DMA domains.
  @_semantics("tarwin.context.any")
  public var admitsTarwinHostDomains: Bool { supportsSv48 }

  /// Whether the unit can perform Tarwin device assignment with nested
  /// guest translation and flat MSI redirection. Interrupt remapping is part
  /// of assignment, not an optional extra.
  @_semantics("tarwin.context.any")
  public var admitsTarwinDeviceAssignment: Bool {
    supportsSv48x4 && supportsFlatMSITables
  }
}

/// `ddtp.iommu_mode`. Modes one through three select radix depth; Bare gives
/// every transaction a pass-through context and therefore is never a Tarwin
/// production DMA-isolation state. Off blocks all transactions.
public enum RvIOMMUDeviceDirectoryMode: UInt64, Equatable, Sendable {
  case off = 0
  case bare = 1
  case oneLevel = 2
  case twoLevel = 3
  case threeLevel = 4

  @_semantics("tarwin.context.any")
  public var levels: Int? {
    switch self {
    case .oneLevel: return 1
    case .twoLevel: return 2
    case .threeLevel: return 3
    case .off, .bare: return nil
    }
  }
}

/// Base and extended device-context formats. The IOMMU architecture selects
/// the extended format when flat MSI page tables are supported; Tarwin uses
/// that form because device MSIs must be remapped rather than allowed to hit
/// arbitrary interrupt-file memory.
public enum RvIOMMUDeviceContextFormat: Equatable, Sendable {
  case base
  case extended

  @_semantics("tarwin.context.any")
  public var contextBytes: UInt64 { self == .base ? 32 : 64 }

  /// Number of low device-id bits indexing the leaf context page directly.
  @_semantics("tarwin.context.any")
  public var leafIndexBits: UInt8 { self == .base ? 7 : 6 }
}

/// Number of device-id bits admitted by a radix depth and context format. A
/// three-level tree never exceeds the architecture's 24-bit device-id width;
/// base format's extra low bit is therefore absent at the top level.
@_semantics("tarwin.context.any")
public func rvIOMMUDeviceIDWidth(
  levels: Int, format: RvIOMMUDeviceContextFormat
) -> UInt8? {
  guard (1...3).contains(levels) else { return nil }
  let width = UInt16(format.leafIndexBits) + UInt16(levels - 1) * 9
  return UInt8(min(24, width))
}

/// The indices of one device id through the DDT, ordered leaf upward as the
/// hardware consumes them after reaching each radix level. Index zero is the
/// low leaf-page index. For a one-level tree it is the only index.
public struct RvIOMMUDeviceIDPath: Equatable, Sendable {
  public let levels: Int
  public let indices: InlineArray<3, UInt32>

  @_semantics("tarwin.context.any")
  public init?(deviceID: UInt32, levels: Int, format: RvIOMMUDeviceContextFormat) {
    guard (1...3).contains(levels),
      let width = rvIOMMUDeviceIDWidth(levels: levels, format: format),
      deviceID < (UInt32(1) << width)
    else { return nil }
    var indices = InlineArray<3, UInt32>(repeating: 0)
    let leafMask = (UInt32(1) << format.leafIndexBits) - 1
    indices[0] = deviceID & leafMask
    if levels >= 2 {
      indices[1] = (deviceID >> format.leafIndexBits) & 511
    }
    if levels == 3 {
      indices[2] = deviceID >> (format.leafIndexBits + 9)
    }
    self.levels = levels
    self.indices = indices
  }

  /// The top-level index used in the root table for this depth.
  @_semantics("tarwin.context.any")
  public var rootIndex: UInt32 { indices[levels - 1] }

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    left.levels == right.levels && left.indices[0] == right.indices[0]
      && left.indices[1] == right.indices[1] && left.indices[2] == right.indices[2]
  }
}

/// Encode `ddtp` for a validated mode and physical root. Off and Bare carry a
/// zero PPN in Tarwin's fail-closed form rather than ignored garbage. Active
/// roots are page aligned and entirely inside the unit's PAS evidence.
@_semantics("tarwin.context.any")
public func rvIOMMUDeviceDirectoryPointer(
  mode: RvIOMMUDeviceDirectoryMode,
  physicalRoot: UInt64,
  capabilities: RvIOMMUCapabilities
) -> UInt64? {
  switch mode {
  case .off, .bare:
    guard physicalRoot == 0 else { return nil }
    return mode.rawValue
  case .oneLevel, .twoLevel, .threeLevel:
    let physicalLimit = UInt64(1) << capabilities.physicalAddressBits
    guard physicalRoot != 0, physicalRoot & 4095 == 0, physicalRoot < physicalLimit,
      physicalRoot <= UInt64.max - 4096, physicalRoot + 4096 <= physicalLimit,
      physicalRoot < UInt64(1) << 56
    else { return nil }
    return ((physicalRoot >> 12) << 10) | mode.rawValue
  }
}

/// Whether a `ddtp` transition is architectural. Once a directory mode is
/// active it must pass through Off or Bare before a different active root may
/// be selected; replacing one live radix root directly is not a defined
/// transition.
@_semantics("tarwin.context.any")
public func rvIOMMUDeviceDirectoryTransitionValid(
  from oldMode: RvIOMMUDeviceDirectoryMode,
  to newMode: RvIOMMUDeviceDirectoryMode
) -> Bool {
  if oldMode == newMode { return true }
  switch newMode {
  case .off, .bare:
    return true
  case .oneLevel, .twoLevel, .threeLevel:
    return oldMode == .off || oldMode == .bare
  }
}

/// The architectural queue kinds and their entry sizes in bytes.
public enum RvIOMMUQueueKind: Equatable, Sendable {
  case command
  case fault
  case pageRequest

  @_semantics("tarwin.context.any")
  public var entryBytes: UInt64 {
    switch self {
    case .command, .pageRequest: return 16
    case .fault: return 32
    }
  }
}

/// Geometry of one circular in-memory IOMMU queue. The register's five-bit
/// size field `n` means `2^(n+1)` entries. Indices are architectural entry
/// numbers, never byte offsets.
public struct RvIOMMUQueueGeometry: Equatable, Sendable {
  public let log2SizeMinusOne: UInt8
  public let kind: RvIOMMUQueueKind
  public let entryCount: UInt64
  public let byteCount: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    log2SizeMinusOne: UInt8,
    kind: RvIOMMUQueueKind,
    physicalAddressBits: UInt8
  ) {
    guard log2SizeMinusOne <= 31, (32...56).contains(physicalAddressBits) else { return nil }
    let entries = UInt64(2) << UInt64(log2SizeMinusOne)
    guard entries <= UInt64.max / kind.entryBytes else { return nil }
    let bytes = entries * kind.entryBytes
    guard bytes <= UInt64(1) << physicalAddressBits else { return nil }
    self.log2SizeMinusOne = log2SizeMinusOne
    self.kind = kind
    entryCount = entries
    byteCount = bytes
  }

  /// Mask applied to the architectural 32-bit head and tail indices. For the
  /// maximum `2^32`-entry encoding this is exactly `UInt32.max`.
  @_semantics("tarwin.context.any")
  public var indexMask: UInt64 { entryCount - 1 }

  /// Encode the queue-base register for contiguous pinned queue memory. The
  /// base is PPN-encoded. The memory is naturally aligned to the greater of
  /// 4 KiB and its byte extent, and the whole extent must fit inside the
  /// unit's physical-address width.
  @_semantics("tarwin.context.any")
  public func baseRegister(physical: UInt64, capabilities: RvIOMMUCapabilities) -> UInt64? {
    let physicalLimit = UInt64(1) << capabilities.physicalAddressBits
    let alignment = byteCount > 4096 ? byteCount : 4096
    guard physical != 0, physical & (alignment - 1) == 0, physical < UInt64(1) << 56,
      physical < physicalLimit, byteCount - 1 <= physicalLimit - 1 - physical
    else { return nil }
    return ((physical >> 12) << 10) | UInt64(log2SizeMinusOne)
  }
}

/// Positions in one circular queue. The type models only architectural index
/// arithmetic; memory ordering and register publication remain composition
/// responsibilities. A ring has one unusable entry because full is defined as
/// tail equal to head minus one.
public struct RvIOMMURingPositions: Equatable, Sendable {
  public let capacity: UInt64
  public private(set) var head: UInt64
  public private(set) var tail: UInt64

  @_semantics("tarwin.context.any")
  public init?(capacity: UInt64) {
    guard capacity >= 2, capacity & (capacity - 1) == 0 else { return nil }
    self.capacity = capacity
    head = 0
    tail = 0
  }

  @_semantics("tarwin.context.any")
  public init?(capacity: UInt64, head: UInt64, tail: UInt64) {
    guard capacity >= 2, capacity & (capacity - 1) == 0,
      head < capacity, tail < capacity
    else { return nil }
    self.capacity = capacity
    self.head = head
    self.tail = tail
  }

  @_semantics("tarwin.context.any")
  private var mask: UInt64 { capacity - 1 }

  /// Entries currently produced but not consumed.
  @_semantics("tarwin.context.any")
  public var occupied: UInt64 { (tail &- head) & mask }

  /// Entries that may still be produced while preserving the architectural
  /// full/empty distinction. This is `capacity - occupied - 1`.
  @_semantics("tarwin.context.any")
  public var free: UInt64 { capacity - occupied - 1 }

  @_semantics("tarwin.context.any")
  public var empty: Bool { head == tail }

  /// Reserve `count` producer entries and return the first index. No memory
  /// write or tail-register publication is performed here: the caller writes
  /// entries first, orders them for device visibility and only then publishes
  /// the returned new tail.
  @_semantics("tarwin.context.any")
  public func reserving(count: UInt64) -> (firstIndex: UInt64, newTail: UInt64)? {
    guard count != 0, count <= free else { return nil }
    return (tail, (tail + count) & mask)
  }

  /// Commit positions previously reserved. The bounds check prevents the
  /// published tail from overtaking the head or erasing the architectural
  /// empty/full distinction.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func publish(newTail: UInt64) -> Bool {
    guard newTail < capacity, ((newTail &- tail) & mask) <= free else { return false }
    tail = newTail
    return true
  }

  /// Consume `count` entries after their records have been processed.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func consume(count: UInt64) -> Bool {
    guard count != 0, count <= occupied else { return false }
    head = (head + count) & mask
    return true
  }
}

/// Queue CSR bits shared by command, fault and page-request queues, plus the
/// command-specific error bits. The composition uses these to audit hardware
/// status; this package never treats a write as completion evidence.
public enum RvIOMMUQueueCSR {
  public static let enable: UInt32 = 1
  public static let interruptEnable: UInt32 = 1 << 1
  public static let memoryFault: UInt32 = 1 << 8
  public static let overflow: UInt32 = 1 << 9
  public static let commandTimeout: UInt32 = 1 << 9
  public static let commandIllegal: UInt32 = 1 << 10
  public static let fenceWritePending: UInt32 = 1 << 11
  public static let active: UInt32 = 1 << 16
  public static let busy: UInt32 = 1 << 17

  @_semantics("tarwin.context.any")
  public static func enableValue(interruptsEnabled: Bool) -> UInt32 {
    enable | (interruptsEnabled ? interruptEnable : 0)
  }
}

/// The four nibble fields of `icvec`, one wired-vector number per interrupt
/// cause. A value is exact only when the high 48 bits are zero.
public struct RvIOMMUInterruptCauseVectors: Equatable, Sendable {
  public let command: UInt8
  public let fault: UInt8
  public let performanceMonitor: UInt8
  public let pageRequest: UInt8

  @_semantics("tarwin.context.any")
  public init?(command: UInt8, fault: UInt8, performanceMonitor: UInt8, pageRequest: UInt8) {
    guard command < 16, fault < 16, performanceMonitor < 16, pageRequest < 16
    else { return nil }
    self.command = command
    self.fault = fault
    self.performanceMonitor = performanceMonitor
    self.pageRequest = pageRequest
  }

  @_semantics("tarwin.context.any")
  public init?(registerValue: UInt64) {
    guard registerValue >> 16 == 0 else { return nil }
    self.init(
      command: UInt8(registerValue & 0xf),
      fault: UInt8((registerValue >> 4) & 0xf),
      performanceMonitor: UInt8((registerValue >> 8) & 0xf),
      pageRequest: UInt8((registerValue >> 12) & 0xf))
  }

  @_semantics("tarwin.context.any")
  public var registerValue: UInt64 {
    UInt64(command) | UInt64(fault) << 4 | UInt64(performanceMonitor) << 8
      | UInt64(pageRequest) << 12
  }
}
