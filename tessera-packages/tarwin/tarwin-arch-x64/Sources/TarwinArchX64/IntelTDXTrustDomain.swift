/// Intel TDX trust-domain lifecycle operands, page-metadata classification
/// and ordering evidence (Tarwin §§5.1, 13.1 and 23.6).
///
/// The host-module lifecycle in `IntelTDXModule.swift` ends with an
/// initialized, configured module on a machine whose TDMRs and PAMT are
/// exact. This file begins the trust-domain half of the architecture: the
/// operand encodings and exact ordering under which one confidential guest's
/// control structures, key, memory and virtual processors exist. The surface
/// here deliberately does not allocate pages, choose KeyIDs, execute
/// SEAMCALL, serialize packages or infer that a TD is runnable from any
/// single successful call; those remain composition obligations. Every type
/// is operand validation, architectural arithmetic or exact scalar ordering
/// evidence.

/// Trust-domain leaf numbers of the TDX module host interface. Like the
/// host-lifecycle numbers in `X64TDXSEAMCallLeaf` these are architectural
/// constants, not capability policy: a number's presence never means the
/// loaded module implements it, and no operand encoding here is valid input
/// before the ordering evidence of this file admits the call.
public enum X64TDXTrustDomainSEAMCallLeaf {
  /// Enter one virtual processor of a finalized trust domain.
  public static let vpEnter: UInt16 = 0
  /// Add one control-structure page to a created trust domain.
  public static let managerAddCX: UInt16 = 1
  /// Copy one measured initial-memory page into the domain.
  public static let memoryPageAdd: UInt16 = 2
  /// Add one secure-EPT page to the domain's translation structure.
  public static let memorySEPTAdd: UInt16 = 3
  /// Add one control-structure page to one virtual processor.
  public static let vpAddCX: UInt16 = 4
  /// Relocate one private page within the domain's guest-physical space.
  public static let memoryPageRelocate: UInt16 = 5
  /// Append one unmeasured private page after finalization.
  public static let memoryPageAugment: UInt16 = 6
  /// Block one secure-EPT translation range against concurrent mapping.
  public static let memoryRangeBlock: UInt16 = 7
  /// Configure the domain's private key on the executing physical package.
  public static let managerKeyConfigure: UInt16 = 8
  /// Create the trust-domain root control page.
  public static let managerCreate: UInt16 = 9
  /// Create one virtual-processor root control page.
  public static let vpCreate: UInt16 = 10
  /// Read one trust-domain control field.
  public static let managerRead: UInt16 = 11
  /// Read one secure-EPT or private-memory control field.
  public static let memoryRead: UInt16 = 12
  /// Write one trust-domain control field.
  public static let managerWrite: UInt16 = 13
  /// Write one secure-EPT or private-memory control field.
  public static let memoryWrite: UInt16 = 14
  /// Demote one large private mapping into smaller secure-EPT structure.
  public static let memoryPageDemote: UInt16 = 15
  /// Extend the domain's measurement with one added page.
  public static let measurementExtend: UInt16 = 16
  /// Finalize the domain's measurement. After this succeeds the measurement
  /// build is architecturally closed.
  public static let measurementFinalize: UInt16 = 17
  /// Flush one virtual processor's cached translation state on a package.
  public static let vpFlush: UInt16 = 18
  /// Record that virtual-processor initialization is complete domain-wide.
  public static let managerVPInitDone: UInt16 = 19
  /// Initialize one created virtual processor.
  public static let vpInit: UInt16 = 20
  /// Initialize the trust domain after its control structure is complete.
  public static let managerInit: UInt16 = 21
  /// Read the module metadata of one physical page.
  public static let physicalMemoryPageReadMetadata: UInt16 = 22
  /// Read one secure-EPT entry.
  public static let memorySEPTRead: UInt16 = 23
  /// Remove one secure-EPT page from the translation structure.
  public static let memorySEPTRemove: UInt16 = 24
  /// Read one virtual-processor control field.
  public static let vpRead: UInt16 = 25
  /// Write one virtual-processor control field.
  public static let vpWrite: UInt16 = 26
  /// Free the domain's KeyID after every private resource is reclaimed.
  public static let managerKeyFreeID: UInt16 = 27
  /// Reclaim one TDX-private physical page for ordinary memory.
  public static let physicalMemoryPageReclaim: UInt16 = 28
  /// Promote one small-mapping region into a large private mapping.
  public static let memoryPagePromote: UInt16 = 29
  /// Report the domain's epoch-tracking evidence for blocked translations.
  public static let memoryTrack: UInt16 = 42
  /// Unblock one previously blocked secure-EPT translation range.
  public static let memoryRangeUnblock: UInt16 = 43
  /// Remove one private page from the domain.
  public static let memoryPageRemove: UInt16 = 44
}

/// Architectural PAMT page types of TDX-private memory. A page's type is
/// module-owned metadata evidence; the numbers are the architectural type
/// values and never a permission to reuse the page. Ordinary-memory reuse is
/// correct only after reclaim, writeback and key-lifetime evidence in the
/// composition, never from the type number alone.
public enum X64TDXPAMTPageType: UInt8, Equatable, Sendable {
  /// Not a direct-assigned page: the page carries no private content.
  case notDirectlyAssigned = 0
  /// Reserved module memory that is never convertible.
  case reserved = 1
  /// One trust-domain root control page.
  case trustDomainRoot = 2
  /// One trust-domain control-structure page.
  case trustDomainControl = 3
  /// One virtual-processor root control page.
  case virtualProcessorRoot = 4
  /// One virtual-processor control-structure page.
  case virtualProcessorControl = 5
  /// One private guest-content page.
  case regularPrivate = 6
  /// One secure-EPT translation-structure page.
  case secureEPT = 7
}

/// Whole 4 KiB pages occupied by a module-reported control-structure base
/// byte size. Control-structure allocations are page granular, so a size
/// that ends mid-page still consumes its final partial page entirely; the
/// architectural count is the exact ceiling. Zero is impossible because the
/// architectural object has no empty form and the metadata constructor
/// already refuses it.
@_semantics("tarwin.context.any")
public func x64TDXControlStructurePages(baseBytes: UInt16) -> UInt16 {
  // Invariant: The widening makes the ceiling addition exact for every
  // 16-bit input, and the quotient cannot exceed the input's own width
  // because one page never covers more than 4096 nonzero bytes.
  UInt16((UInt32(baseBytes) + 4095) / 4096)
}

/// Whether `address` is a valid nonzero 4 KiB-aligned data-physical page
/// operand below the machine's KeyID aliases. TDX control and content
/// operands are unencrypted data physical addresses: an address reaching the
/// KeyID bits would silently select an encryption alias instead of memory.
@_semantics("tarwin.context.any")
public func x64TDXDataPhysicalPageOperand(
  _ address: UInt64,
  geometry: X64IntelMemoryEncryptionGeometry
) -> Bool {
  guard address != 0, address & 4095 == 0 else { return false }
  let end = address.addingReportingOverflow(4096)
  guard !end.overflow else { return false }
  return x64TDXDataPhysicalExtentWithinKeyIDGeometry(
    base: address, end: end.partialValue, geometry: geometry)
}

/// Input operand whose whole content is the TDR data-physical address in
/// RCX. TDH.MNG.KEY.CONFIG, TDH.MNG.KEY.FREEID, TDH.MR.FINALIZE,
/// TDH.MNG.INIT, TDH.MNG.VPINITDONE and TDH.MEM.TRACK share this
/// architectural operand shape; the key and measurement values themselves
/// are module state, never register input. The ordering evidence types
/// decide when each leaf is meaningful.
public struct X64TDXTDRAddressOperands: Equatable, Sendable {
  public let rcx: UInt64

  @_semantics("tarwin.context.any")
  public init?(tdrPhysical: UInt64, geometry: X64IntelMemoryEncryptionGeometry) {
    guard x64TDXDataPhysicalPageOperand(tdrPhysical, geometry: geometry)
    else { return nil }
    rcx = tdrPhysical
  }
}

/// Input operands for TDH.MNG.ADDCX. RCX is the data-physical address of the
/// added control-structure page and RDX is the TDR of its owning domain.
public struct X64TDXManagerAddControlOperands: Equatable, Sendable {
  public let rcx: UInt64
  public let rdx: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    controlPagePhysical: UInt64,
    tdrPhysical: UInt64,
    geometry: X64IntelMemoryEncryptionGeometry
  ) {
    guard x64TDXDataPhysicalPageOperand(controlPagePhysical, geometry: geometry),
      x64TDXDataPhysicalPageOperand(tdrPhysical, geometry: geometry),
      controlPagePhysical != tdrPhysical
    else { return nil }
    rcx = controlPagePhysical
    rdx = tdrPhysical
  }
}

/// Input operands for TDH.VP.CREATE. RCX is the data-physical address of the
/// new virtual-processor root page and RDX is the TDR of its owning domain.
public struct X64TDXVPCreateOperands: Equatable, Sendable {
  public let rcx: UInt64
  public let rdx: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    tdvprPhysical: UInt64,
    tdrPhysical: UInt64,
    geometry: X64IntelMemoryEncryptionGeometry
  ) {
    guard x64TDXDataPhysicalPageOperand(tdvprPhysical, geometry: geometry),
      x64TDXDataPhysicalPageOperand(tdrPhysical, geometry: geometry),
      tdvprPhysical != tdrPhysical
    else { return nil }
    rcx = tdvprPhysical
    rdx = tdrPhysical
  }
}

/// Input operands for TDH.VP.ADDCX. RCX is the data-physical address of the
/// added virtual-processor control page and RDX is its owning root page.
public struct X64TDXVPAddControlOperands: Equatable, Sendable {
  public let rcx: UInt64
  public let rdx: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    controlPagePhysical: UInt64,
    tdvprPhysical: UInt64,
    geometry: X64IntelMemoryEncryptionGeometry
  ) {
    guard x64TDXDataPhysicalPageOperand(controlPagePhysical, geometry: geometry),
      x64TDXDataPhysicalPageOperand(tdvprPhysical, geometry: geometry),
      controlPagePhysical != tdvprPhysical
    else { return nil }
    rcx = controlPagePhysical
    rdx = tdvprPhysical
  }
}

/// Input operand for TDH.VP.FLUSH. RCX is the virtual-processor root page.
public struct X64TDXVPFlushOperands: Equatable, Sendable {
  public let rcx: UInt64

  @_semantics("tarwin.context.any")
  public init?(tdvprPhysical: UInt64, geometry: X64IntelMemoryEncryptionGeometry) {
    guard x64TDXDataPhysicalPageOperand(tdvprPhysical, geometry: geometry)
    else { return nil }
    rcx = tdvprPhysical
  }
}

/// Input operands for TDH.MEM.PAGE.ADD. RCX is the data-physical address of
/// the ordinary source page whose contents the call copies, RDX is the
/// guest-physical address the domain receives them at, R8 is the TDR and R9
/// is the data-physical address of the private destination page. Source and
/// destination are distinct pages, and a destination inside the KeyID alias
/// bits is never a valid data-physical operand.
public struct X64TDXMemoryPageAddOperands: Equatable, Sendable {
  public let rcx: UInt64
  public let rdx: UInt64
  public let r8: UInt64
  public let r9: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    sourcePhysical: UInt64,
    guestPhysical: UInt64,
    tdrPhysical: UInt64,
    destinationPhysical: UInt64,
    geometry: X64IntelMemoryEncryptionGeometry
  ) {
    guard x64TDXDataPhysicalPageOperand(sourcePhysical, geometry: geometry),
      x64TDXDataPhysicalPageOperand(tdrPhysical, geometry: geometry),
      x64TDXDataPhysicalPageOperand(destinationPhysical, geometry: geometry),
      sourcePhysical != destinationPhysical,
      sourcePhysical != tdrPhysical,
      destinationPhysical != tdrPhysical,
      guestPhysical & 4095 == 0
    else { return nil }
    rcx = sourcePhysical
    rdx = guestPhysical
    r8 = tdrPhysical
    r9 = destinationPhysical
  }
}

/// Input operands for TDH.MEM.SEPT.ADD. RCX is the guest-physical address at
/// whose translation level the new secure-EPT page is inserted, RDX is the
/// architectural level, R8 is the TDR and R9 is the data-physical address of
/// the added secure-EPT page. Level zero is a leaf level and cannot hold a
/// reference to a further table; levels above the four-level architectural
/// maximum do not exist.
public struct X64TDXMemorySEPTAddOperands: Equatable, Sendable {
  public static let maximumLevel: UInt64 = 3

  public let rcx: UInt64
  public let rdx: UInt64
  public let r8: UInt64
  public let r9: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    guestPhysical: UInt64,
    level: UInt64,
    tdrPhysical: UInt64,
    septPagePhysical: UInt64,
    geometry: X64IntelMemoryEncryptionGeometry
  ) {
    guard x64TDXDataPhysicalPageOperand(tdrPhysical, geometry: geometry),
      x64TDXDataPhysicalPageOperand(septPagePhysical, geometry: geometry),
      septPagePhysical != tdrPhysical,
      guestPhysical & 4095 == 0,
      level != 0, level <= Self.maximumLevel
    else { return nil }
    rcx = guestPhysical
    rdx = level
    r8 = tdrPhysical
    r9 = septPagePhysical
  }
}

/// Input operands for TDH.MR.EXTEND. RCX is the data-physical address of the
/// ordinary memory buffer holding the measurement extension data and RDX is
/// the guest-physical address of the measured page inside the domain. The
/// buffer is read through the host's unencrypted alias, so it is a
/// data-physical operand subject to the same KeyID geometry as every other
/// host-supplied address.
public struct X64TDXMeasurementExtendOperands: Equatable, Sendable {
  public let rcx: UInt64
  public let rdx: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    dataBufferPhysical: UInt64,
    guestPhysical: UInt64,
    geometry: X64IntelMemoryEncryptionGeometry
  ) {
    guard x64TDXDataPhysicalPageOperand(dataBufferPhysical, geometry: geometry),
      guestPhysical & 4095 == 0
    else { return nil }
    rcx = dataBufferPhysical
    rdx = guestPhysical
  }
}

/// Measurement-finalize input shares the TDR-address operand shape exactly.
public typealias X64TDXMeasurementFinalizeOperands = X64TDXTDRAddressOperands

/// Input operand for TDH.MEM.PAGE.REMOVE, TDH.PHYMEM.PAGE.RECLAIM and
/// TDH.PHYMEM.PAGE.RDMD. RCX is one data-physical 4 KiB page. The leaf
/// differs only in module state machine; the operand shape is identical.
public struct X64TDXSinglePageOperands: Equatable, Sendable {
  public let rcx: UInt64

  @_semantics("tarwin.context.any")
  public init?(pagePhysical: UInt64, geometry: X64IntelMemoryEncryptionGeometry) {
    guard x64TDXDataPhysicalPageOperand(pagePhysical, geometry: geometry)
    else { return nil }
    rcx = pagePhysical
  }
}

/// Publish the input of any leaf with the TDR-address operand shape —
/// TDH.MNG.KEY.CONFIG, TDH.MNG.KEY.FREEID, TDH.MR.FINALIZE, TDH.MNG.INIT,
/// TDH.MNG.VPINITDONE or TDH.MEM.TRACK — as one complete six-cell register
/// image. RCX is the validated TDR operand and every other input cell is
/// architectural zero.
// Invariant: The six-cell clear succeeded before the indexed RCX write, so
// that write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteTDRAddressRegisterImage(
  _ operands: X64TDXTDRAddressOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  return true
}

/// Publish TDH.MR.EXTEND input as one complete six-cell register image. RCX
/// is the measurement data buffer, RDX the measured guest-physical address
/// and every other input cell architectural zero.
// Invariant: The six-cell clear succeeded before the indexed operand writes,
// so every write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteMeasurementExtendRegisterImage(
  _ operands: X64TDXMeasurementExtendOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rdx] = operands.rdx
  return true
}

/// Publish TDH.MNG.ADDCX input as one complete six-cell register image.
// Invariant: The six-cell clear succeeded before the indexed operand writes,
// so every write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteManagerAddControlRegisterImage(
  _ operands: X64TDXManagerAddControlOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rdx] = operands.rdx
  return true
}

/// Publish TDH.VP.CREATE input as one complete six-cell register image.
// Invariant: The six-cell clear succeeded before the indexed operand writes,
// so every write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteVPCreateRegisterImage(
  _ operands: X64TDXVPCreateOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rdx] = operands.rdx
  return true
}

/// Publish TDH.VP.ADDCX input as one complete six-cell register image.
// Invariant: The six-cell clear succeeded before the indexed operand writes,
// so every write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteVPAddControlRegisterImage(
  _ operands: X64TDXVPAddControlOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rdx] = operands.rdx
  return true
}

/// Publish TDH.VP.FLUSH input as one complete six-cell register image.
// Invariant: The six-cell clear succeeded before the indexed RCX write, so
// that write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteVPFlushRegisterImage(
  _ operands: X64TDXVPFlushOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  return true
}

/// Publish TDH.MEM.PAGE.ADD input as one complete six-cell register image.
// Invariant: The six-cell clear succeeded before the indexed operand writes,
// so every write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteMemoryPageAddRegisterImage(
  _ operands: X64TDXMemoryPageAddOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rdx] = operands.rdx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.r8] = operands.r8
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.r9] = operands.r9
  return true
}

/// Publish TDH.MEM.SEPT.ADD input as one complete six-cell register image.
// Invariant: The six-cell clear succeeded before the indexed operand writes,
// so every write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteMemorySEPTAddRegisterImage(
  _ operands: X64TDXMemorySEPTAddOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rdx] = operands.rdx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.r8] = operands.r8
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.r9] = operands.r9
  return true
}

/// Publish TDH.MEM.PAGE.REMOVE, TDH.PHYMEM.PAGE.RECLAIM or
/// TDH.PHYMEM.PAGE.RDMD input as one complete six-cell register image.
// Invariant: The six-cell clear succeeded before the indexed RCX write, so
// that write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteSinglePageRegisterImage(
  _ operands: X64TDXSinglePageOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  return true
}

/// Architectural construction phase of one trust domain. The order is not a
/// software policy choice: the TDR must exist before key configuration or
/// control-structure addition, the control structure must be complete before
/// initialization, initialization must precede key use, measurement
/// finalization closes the measured build, and teardown cannot free the key
/// before the domain's private resources are gone.
public enum X64TDXTrustDomainPhase: UInt8, Equatable, Sendable {
  /// TDH.MNG.CREATE succeeded; the TDR exists with uninitialized contents.
  case created
  /// Control-structure pages are being added before initialization.
  case controlStructureBuilding
  /// TDH.MNG.INIT succeeded; measured initial memory may be added.
  case initialized
  /// TDH.MR.FINALIZE succeeded; the measurement build is closed and the
  /// domain's virtual processors may enter once they are initialized.
  case finalized
  /// The domain is being torn down; no new resource may be added and the
  /// only forward progress is reclamation.
  case tearingDown
  /// Every private resource is reclaimed and the key is free. This is
  /// terminal evidence: no further operation on the domain is meaningful.
  case keyReleased
}

/// Exact scalar ordering evidence for one trust domain's architectural
/// lifecycle. The count fields bound the control-structure additions that
/// must precede TDH.MNG.INIT: module metadata supplies the TDCS base size,
/// whose whole pages are added by TDH.MNG.ADDCX after the root page of the
/// region exists at creation. The composition owns page identity,
/// serialization, KeyID selection and per-package key configuration; this
/// value records only ordering and saturation, so a repeated success is
/// never silently meaningful and an out-of-phase operation never advances
/// the domain.
public struct X64TDXTrustDomainLifecycle: Equatable, Sendable {
  /// Whole control-structure pages the module metadata requires, including
  /// the root pages that exist at creation rather than through ADDCX.
  public let requiredControlStructurePages: UInt16
  public private(set) var phase: X64TDXTrustDomainPhase = .created
  public private(set) var addedControlStructurePages: UInt16 = 0
  /// One-shot fact that TDH.MNG.VPINITDONE succeeded for the domain.
  public private(set) var virtualProcessorInitializationDone = false
  /// Number of distinct virtual processors whose flush completion the
  /// teardown has recorded. Identity evidence belongs to the composition.
  public private(set) var flushedVirtualProcessors: UInt16 = 0
  /// Number of distinct private or control pages whose reclaim completion
  /// the teardown has recorded. The TDR itself is reclaimed last; see
  /// `recordRootReclaimAndKeyRelease`.
  public private(set) var reclaimedPages: UInt32 = 0

  /// Begin lifecycle evidence at creation. `controlStructurePages` is the
  /// whole-page count of the module-reported TDCS base size. A domain
  /// whose metadata yields no control structure at all is malformed
  /// evidence rather than an empty guest.
  @_semantics("tarwin.context.any")
  public init?(controlStructurePages: UInt16) {
    guard controlStructurePages != 0 else { return nil }
    requiredControlStructurePages = controlStructurePages
  }

  /// TDH.MNG.ADDCX is meaningful only after creation and before the control
  /// structure is saturated. Once initialization begins the structure is
  /// architecturally closed.
  @_semantics("tarwin.context.any")
  public var controlStructureAdditionPermitted: Bool {
    (phase == .created || phase == .controlStructureBuilding)
      && addedControlStructurePages + 1 < requiredControlStructurePages
  }

  /// TDH.MNG.INIT requires the complete control structure: the root pages
  /// exist at creation, so initialization becomes permitted exactly when the
  /// remaining pages have all been added.
  @_semantics("tarwin.context.any")
  public var initializationPermitted: Bool {
    (phase == .created || phase == .controlStructureBuilding)
      && addedControlStructurePages + 1 == requiredControlStructurePages
  }

  /// Measured initial-memory addition and measurement extension are
  /// meaningful only in the initialized-but-unfinalized window.
  @_semantics("tarwin.context.any")
  public var measuredMemoryAdditionPermitted: Bool { phase == .initialized }

  /// TDH.MR.FINALIZE closes the measurement build. Repeating or preceding
  /// initialization is not lifecycle progress.
  @_semantics("tarwin.context.any")
  public var finalizationPermitted: Bool { phase == .initialized }

  /// A virtual processor of the domain may enter only after finalization.
  /// Finalization is the architectural gate; individual virtual-processor
  /// readiness is the per-VCPU ordering evidence's obligation.
  @_semantics("tarwin.context.any")
  public var virtualProcessorEntryPermitted: Bool { phase == .finalized }

  /// Record one successful TDH.MNG.ADDCX of a distinct control-structure
  /// page. False means the structure was already saturated or the domain had
  /// left its construction phase; no count is saturated silently.
  @_semantics("tarwin.context.any")
  public mutating func recordControlStructureAddition() -> Bool {
    guard controlStructureAdditionPermitted else { return false }
    addedControlStructurePages += 1
    phase = .controlStructureBuilding
    return true
  }

  /// Record the one successful TDH.MNG.INIT. False means the control
  /// structure was incomplete or initialization was repeated.
  @_semantics("tarwin.context.any")
  public mutating func recordInitializationSuccess() -> Bool {
    guard initializationPermitted else { return false }
    phase = .initialized
    return true
  }

  /// Record the one successful TDH.MR.FINALIZE. False means the domain was
  /// not in its initialized window or finalization was repeated.
  @_semantics("tarwin.context.any")
  public mutating func recordFinalizationSuccess() -> Bool {
    guard finalizationPermitted else { return false }
    phase = .finalized
    return true
  }

  /// Record successful TDH.MNG.VPINITDONE. The operation is one-shot per
  /// domain; false means it was repeated and no state changed.
  @_semantics("tarwin.context.any")
  public mutating func recordVirtualProcessorInitializationDone() -> Bool {
    guard !virtualProcessorInitializationDone, phase == .finalized
    else { return false }
    virtualProcessorInitializationDone = true
    return true
  }

  /// Begin teardown. Every forward operation of the domain closes at once:
  /// teardown is a one-way transition out of any pre-terminal phase, and a
  /// domain whose key is already released has no operations left.
  @_semantics("tarwin.context.any")
  public mutating func beginTeardown() -> Bool {
    guard phase != .keyReleased, phase != .tearingDown else { return false }
    phase = .tearingDown
    return true
  }

  /// Record flush completion of one distinct virtual processor. Flush is
  /// teardown progress only; a running domain does not partially flush
  /// itself into this evidence.
  @_semantics("tarwin.context.any")
  public mutating func recordVirtualProcessorFlush() -> Bool {
    guard phase == .tearingDown, flushedVirtualProcessors != UInt16.max
    else { return false }
    flushedVirtualProcessors += 1
    return true
  }

  /// Record reclaim completion of one distinct non-root private or control
  /// page. The count is bounded only by machine memory and is exact evidence
  /// paired with the composition's per-page identity tracking.
  @_semantics("tarwin.context.any")
  public mutating func recordPageReclaim() -> Bool {
    guard phase == .tearingDown, reclaimedPages != UInt32.max else { return false }
    reclaimedPages += 1
    return true
  }

  /// Record reclaim of the TDR itself and free the key. The root is the
  /// architectural anchor of every other control structure, so the module
  /// holds it live until nothing references it; Tarwin therefore admits the
  /// root reclaim and TDH.MNG.KEY.FREEID as one terminal transition only
  /// after the composition's distinctness evidence shows every virtual
  /// processor flushed. The per-page identity proof remains outside this
  /// scalar value.
  @_semantics("tarwin.context.any")
  public mutating func recordRootReclaimAndKeyRelease(
    virtualProcessorCount: UInt16
  ) -> Bool {
    guard phase == .tearingDown,
      flushedVirtualProcessors == virtualProcessorCount
    else { return false }
    phase = .keyReleased
    return true
  }
}

/// Exact scalar evidence for per-package key configuration of one trust
/// domain. TDH.MNG.KEY.CONFIG binds the domain's module-held key on the
/// executing physical package; a package may execute the domain's private
/// memory operations only after its own configuration succeeded. The
/// composition owns package enumeration, the KeyID allocation and the
/// serialization of each package's call; this value records only ordering
/// and saturation over the declared package count, so a repeated success on
/// an already-saturated machine is never silently meaningful.
public struct X64TDXKeyPackageConfiguration: Equatable, Sendable {
  public let physicalPackageCount: UInt16
  public private(set) var configuredPackages: UInt16 = 0

  @_semantics("tarwin.context.any")
  public init?(physicalPackageCount: UInt16) {
    guard physicalPackageCount != 0 else { return nil }
    self.physicalPackageCount = physicalPackageCount
  }

  /// Key configuration remains meaningful while any declared package lacks
  /// distinct success evidence.
  @_semantics("tarwin.context.any")
  public var configurationPermitted: Bool {
    configuredPackages < physicalPackageCount
  }

  /// Every declared physical package has distinct success evidence. Only a
  /// fully configured domain may rely on machine-wide private-memory
  /// execution regardless of scheduling.
  @_semantics("tarwin.context.any")
  public var fullyConfigured: Bool {
    configuredPackages == physicalPackageCount
  }

  /// Record successful TDH.MNG.KEY.CONFIG on one distinct physical package.
  /// False means every declared package already had completion evidence; the
  /// caller owns the distinctness proof.
  @_semantics("tarwin.context.any")
  public mutating func recordPackageConfigurationSuccess() -> Bool {
    guard configurationPermitted else { return false }
    configuredPackages += 1
    return true
  }
}

/// Architectural construction phase of one virtual processor inside a trust
/// domain. The root page must exist before control pages are added, the
/// control structure must be complete before initialization, initialization
/// must precede entry, and flush during teardown is required before the
/// root's backing pages may be reclaimed.
public enum X64TDXVCPUPhase: UInt8, Equatable, Sendable {
  /// TDH.VP.CREATE succeeded; the root page exists uninitialized.
  case created
  /// TDH.VP.INIT succeeded; entry is permitted once the owning domain is
  /// finalized.
  case initialized
  /// The virtual processor has been torn down far enough that its flush is
  /// recorded. This is terminal for the VP object.
  case flushed
}

/// Exact scalar ordering evidence for one virtual processor. The required
/// control-structure page count comes from the module metadata's TDVPS base
/// size. The composition owns package serialization and identity; this value
/// records ordering and saturation only.
public struct X64TDXVCPULifecycle: Equatable, Sendable {
  /// Whole control-structure pages the module metadata requires for one
  /// virtual processor, including the root page that exists at creation.
  public let requiredControlStructurePages: UInt16
  public private(set) var phase: X64TDXVCPUPhase = .created
  public private(set) var addedControlStructurePages: UInt16 = 0

  @_semantics("tarwin.context.any")
  public init?(controlStructurePages: UInt16) {
    guard controlStructurePages != 0 else { return nil }
    requiredControlStructurePages = controlStructurePages
  }

  /// TDH.VP.ADDCX is meaningful only before the control structure saturates
  /// and before initialization closes construction.
  @_semantics("tarwin.context.any")
  public var controlStructureAdditionPermitted: Bool {
    phase == .created
      && addedControlStructurePages + 1 < requiredControlStructurePages
  }

  /// TDH.VP.INIT requires the complete virtual-processor control structure.
  @_semantics("tarwin.context.any")
  public var initializationPermitted: Bool {
    phase == .created
      && addedControlStructurePages + 1 == requiredControlStructurePages
  }

  /// Entry is a composition decision combining this evidence with the owning
  /// domain's finalized phase; an initialized VP is the architectural
  /// prerequisite and nothing in later phases may re-enter construction.
  @_semantics("tarwin.context.any")
  public var entryPrerequisiteMet: Bool { phase == .initialized }

  /// Record one successful TDH.VP.ADDCX of a distinct control page. False
  /// means the structure was saturated or construction had closed.
  @_semantics("tarwin.context.any")
  public mutating func recordControlStructureAddition() -> Bool {
    guard controlStructureAdditionPermitted else { return false }
    addedControlStructurePages += 1
    return true
  }

  /// Record the one successful TDH.VP.INIT. False means the control
  /// structure was incomplete or initialization was repeated.
  @_semantics("tarwin.context.any")
  public mutating func recordInitializationSuccess() -> Bool {
    guard initializationPermitted else { return false }
    phase = .initialized
    return true
  }

  /// Record successful TDH.VP.FLUSH during the owning domain's teardown.
  /// Flush is one-way terminal evidence for the VP; after it, no entry or
  /// control operation on the VP is meaningful and its backing pages are
  /// reclaim candidates.
  @_semantics("tarwin.context.any")
  public mutating func recordFlush() -> Bool {
    guard phase != .flushed else { return false }
    phase = .flushed
    return true
  }
}
