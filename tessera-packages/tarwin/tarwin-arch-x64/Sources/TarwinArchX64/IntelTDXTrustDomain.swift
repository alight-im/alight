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
  /// Add one TDCS control-structure page to a created trust domain.
  public static let managerAddCX: UInt16 = 1
  /// Copy one measured initial-memory page into the domain.
  public static let memoryPageAdd: UInt16 = 2
  /// Add one secure-EPT page to the domain's translation structure.
  public static let memorySEPTAdd: UInt16 = 3
  /// Add one TDVPS control-structure page to one virtual processor.
  public static let vpAddCX: UInt16 = 4
  /// Relocate one private page within the domain's guest-physical space.
  public static let memoryPageRelocate: UInt16 = 5
  /// Append one unmeasured private page after finalization.
  public static let memoryPageAugment: UInt16 = 6
  /// Block one secure-EPT translation range against concurrent translation.
  public static let memoryRangeBlock: UInt16 = 7
  /// Configure the domain's private key on the executing physical package.
  public static let managerKeyConfigure: UInt16 = 8
  /// Create the trust-domain root control page.
  public static let managerCreate: UInt16 = 9
  /// Create one virtual-processor root control page.
  public static let vpCreate: UInt16 = 10
  /// Read one trust-domain metadata field.
  public static let managerRead: UInt16 = 11
  /// Read private memory of a debuggable trust domain.
  public static let memoryRead: UInt16 = 12
  /// Write one trust-domain metadata field.
  public static let managerWrite: UInt16 = 13
  /// Write private memory of a debuggable trust domain.
  public static let memoryWrite: UInt16 = 14
  /// Demote one large private mapping into smaller secure-EPT structure.
  public static let memoryPageDemote: UInt16 = 15
  /// Extend the domain's measurement with one 256-byte chunk.
  public static let measurementExtend: UInt16 = 16
  /// Finalize the domain's measurement. After this succeeds the measurement
  /// build is architecturally closed.
  public static let measurementFinalize: UInt16 = 17
  /// Flush one virtual processor's cached translation and VMCS state on the
  /// current logical processor.
  public static let vpFlush: UInt16 = 18
  /// Prove that every virtual processor of the domain has been flushed.
  public static let managerVPFlushDone: UInt16 = 19
  /// Free the domain's KeyID after the architectural cache-writeback sequence.
  public static let managerKeyFreeID: UInt16 = 20
  /// Initialize the trust domain after its TDCS control structure is complete.
  public static let managerInit: UInt16 = 21
  /// Initialize one created virtual processor.
  public static let vpInit: UInt16 = 22
  /// Promote one small-mapping region into a large private mapping.
  public static let memoryPagePromote: UInt16 = 23
  /// Read the module metadata of one physical page.
  public static let physicalMemoryPageReadMetadata: UInt16 = 24
  /// Read one secure-EPT entry.
  public static let memorySEPTRead: UInt16 = 25
  /// Read one virtual-processor metadata field.
  public static let vpRead: UInt16 = 26
  /// Reclaim one TDX-private physical page for ordinary memory.
  public static let physicalMemoryPageReclaim: UInt16 = 28
  /// Remove one private page from the domain.
  public static let memoryPageRemove: UInt16 = 29
  /// Remove one secure-EPT page from the translation structure.
  public static let memorySEPTRemove: UInt16 = 30
  /// Advance the domain's TLB epoch after blocking a translation range.
  public static let memoryTrack: UInt16 = 38
  /// Unblock one previously blocked secure-EPT translation range.
  public static let memoryRangeUnblock: UInt16 = 39
  /// Write one virtual-processor metadata field.
  public static let vpWrite: UInt16 = 43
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

/// Whether `address` is a valid nonzero naturally aligned extent wholly in
/// the machine's physical-address width. Unlike a data-physical operand this
/// validation preserves KeyID bits: host input structures and source images
/// are architectural shared-memory HPAs and may name an encrypted alias.
@_semantics("tarwin.context.any")
public func x64TDXHostPhysicalExtentOperand(
  _ address: UInt64,
  bytes: UInt64,
  alignment: UInt64,
  geometry: X64IntelMemoryEncryptionGeometry
) -> Bool {
  guard address != 0, bytes != 0, alignment != 0,
    alignment & (alignment - 1) == 0,
    address & (alignment - 1) == 0
  else { return false }
  let limit = UInt64(1) << UInt64(geometry.hostAddressBits)
  return address < limit && bytes <= limit - address
}

/// Whether `address` is a valid nonzero 4 KiB-aligned host physical page
/// operand whose KeyID bits are preserved rather than required to be zero.
@_semantics("tarwin.context.any")
public func x64TDXHostPhysicalPageOperand(
  _ address: UInt64,
  geometry: X64IntelMemoryEncryptionGeometry
) -> Bool {
  x64TDXHostPhysicalExtentOperand(
    address, bytes: 4096, alignment: 4096, geometry: geometry)
}

/// Whether `address` is a valid nonzero naturally aligned data-physical
/// extent below the machine's KeyID aliases. TDX control and target content
/// operands whose contract says "HKID bits must be 0" are unencrypted data
/// physical addresses: an address reaching the KeyID bits would silently
/// select an encryption alias instead of memory.
@_semantics("tarwin.context.any")
public func x64TDXDataPhysicalExtentOperand(
  _ address: UInt64,
  bytes: UInt64,
  geometry: X64IntelMemoryEncryptionGeometry
) -> Bool {
  guard address != 0 else { return false }
  return geometry.dataExtentValid(address, size: bytes)
}

/// Whether `address` is a valid nonzero 4 KiB-aligned data-physical page
/// operand below the machine's KeyID aliases.
@_semantics("tarwin.context.any")
public func x64TDXDataPhysicalPageOperand(
  _ address: UInt64,
  geometry: X64IntelMemoryEncryptionGeometry
) -> Bool {
  x64TDXDataPhysicalExtentOperand(address, bytes: 4096, geometry: geometry)
}

/// Whether a guest-physical address is inside the architecture's 52-bit GPA
/// operand field and aligned to `alignment`. GPA zero is meaningful: guest
/// physical page zero is ordinary guest address space, unlike the null-page
/// convention Tarwin applies to host-owned physical operands.
@_semantics("tarwin.context.any")
public func x64TDXGuestPhysicalOperand(
  _ address: UInt64,
  alignment: UInt64
) -> Bool {
  guard alignment != 0, alignment & (alignment - 1) == 0,
    address & (alignment - 1) == 0
  else { return false }
  return address < (UInt64(1) << 52)
}

/// Encode the RCX Secure-EPT mapping-information operand shared by the
/// memory-management leaves. Bits 2...0 carry the level, bits 11...3 are
/// architectural zero, bits 51...12 carry the GPA page field and bits 63...52
/// are architectural zero. A level covers 512 times as much guest memory as
/// the level beneath it, so its GPA must be aligned to 2^(12 + 9 * level).
@_semantics("tarwin.context.any")
public func x64TDXEPTMappingOperand(
  guestPhysical: UInt64,
  level: UInt64,
  maximumLevel: UInt64
) -> UInt64? {
  guard maximumLevel <= 4, level <= maximumLevel else { return nil }
  let alignmentShift = 12 + level * 9
  guard alignmentShift < 64 else { return nil }
  let alignment = UInt64(1) << alignmentShift
  guard x64TDXGuestPhysicalOperand(guestPhysical, alignment: alignment)
  else { return nil }
  // Invariant: Alignment is at least one page, so the low three bits of the
  // GPA are zero and the level can be represented without rewriting them.
  return guestPhysical | level
}

/// Input operand whose whole content is the TDR data-physical address in
/// RCX. TDH.MNG.KEY.CONFIG, TDH.MNG.KEY.FREEID, TDH.MR.FINALIZE,
/// TDH.MNG.VPFLUSHDONE and TDH.MEM.TRACK share this architectural operand
/// shape; the key and measurement values themselves are module state, never
/// register input. The ordering evidence types decide when each leaf is
/// meaningful.
public struct X64TDXTDRAddressOperands: Equatable, Sendable {
  public let rcx: UInt64

  @_semantics("tarwin.context.any")
  public init?(tdrPhysical: UInt64, geometry: X64IntelMemoryEncryptionGeometry) {
    guard x64TDXDataPhysicalPageOperand(tdrPhysical, geometry: geometry)
    else { return nil }
    rcx = tdrPhysical
  }
}

/// Input operands for TDH.MNG.CREATE. RCX is the data-physical page in which
/// the TDR is created. RDX bits 15...0 carry the guest HKID and every other
/// bit is architectural zero. The HKID is validated against the firmware's
/// TDX guest partition here because the module-global key and MKTME keys are
/// architecturally different ownership domains, never alternate spellings of
/// a guest key.
public struct X64TDXManagerCreateOperands: Equatable, Sendable {
  public let rcx: UInt64
  public let rdx: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    tdrPhysical: UInt64,
    keyID: UInt32,
    partition: X64IntelKeyIDPartition,
    geometry: X64IntelMemoryEncryptionGeometry
  ) {
    guard x64TDXDataPhysicalPageOperand(tdrPhysical, geometry: geometry),
      let guests = partition.tdxGuestKeyIDs, guests.contains(keyID), keyID <= 0xffff
    else { return nil }
    rcx = tdrPhysical
    rdx = UInt64(keyID)
  }
}

/// Input operands for TDH.MNG.ADDCX. RCX is the data-physical address of the
/// added TDCS control-structure page and RDX is the TDR of its owning domain.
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

/// Event-filter array operand used by TDH.MNG.INIT version zero when the
/// module has enumerated performance-event filtering. The array HPA is a
/// shared host physical address and therefore preserves KeyID bits. RDX of
/// the event-filter operand itself is not a separate value: its page field
/// and the 12-bit entry count share the architectural R8 image.
public struct X64TDXEventFilterOperands: Equatable, Sendable {
  public let encodedR8: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    entryCount: UInt16,
    arrayPhysical: UInt64,
    maximumEntries: UInt16,
    geometry: X64IntelMemoryEncryptionGeometry
  ) {
    guard maximumEntries != 0, maximumEntries <= 4095,
      entryCount != 0, entryCount <= maximumEntries,
      x64TDXHostPhysicalPageOperand(arrayPhysical, geometry: geometry)
    else { return nil }
    // Invariant: The array is page aligned, so bits 11...0 are available for
    // the count without rewriting any address bit.
    encodedR8 = arrayPhysical | UInt64(entryCount)
  }
}

/// Input operands for TDH.MNG.INIT. RCX carries the TDR HPA in bits 51...12
/// and the event-filtering enable in bit zero; RDX is the 1024-byte-aligned
/// shared HPA of TD_PARAMS_STRUCT. R8 is architectural zero unless exact
/// event-filter operands were supplied. TD_PARAMS is shared memory and its
/// HPA may include KeyID bits.
public struct X64TDXManagerInitOperands: Equatable, Sendable {
  public let rcx: UInt64
  public let rdx: UInt64
  public let r8: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    tdrPhysical: UInt64,
    tdParamsPhysical: UInt64,
    eventFiltering: X64TDXEventFilterOperands?,
    geometry: X64IntelMemoryEncryptionGeometry
  ) {
    guard x64TDXDataPhysicalPageOperand(tdrPhysical, geometry: geometry),
      x64TDXHostPhysicalExtentOperand(
        tdParamsPhysical, bytes: 1024, alignment: 1024, geometry: geometry)
    else { return nil }
    if let eventFiltering {
      rcx = tdrPhysical | 1
      r8 = eventFiltering.encodedR8
    } else {
      rcx = tdrPhysical
      r8 = 0
    }
    rdx = tdParamsPhysical
  }
}

/// Input operands for TDH.VP.INIT. RCX is the TDVPR data-physical page, RDX
/// is the guest VCPU's initial RCX value, and R8 is zero for version zero.
/// Supplying a virtual x2APIC identifier selects the version-one operand
/// shape in which R8 bits 31...0 carry that identifier and bits 63...32 are
/// architectural zero. The selector's ABI version must match `abiVersion`;
/// publication is deliberately separate because selector construction owns
/// module-version evidence.
public struct X64TDXVPInitOperands: Equatable, Sendable {
  public let rcx: UInt64
  public let rdx: UInt64
  public let r8: UInt64
  public let abiVersion: UInt8

  @_semantics("tarwin.context.any")
  public init?(
    tdvprPhysical: UInt64,
    initialRCX: UInt64,
    x2APICID: UInt32?,
    geometry: X64IntelMemoryEncryptionGeometry
  ) {
    guard x64TDXDataPhysicalPageOperand(tdvprPhysical, geometry: geometry)
    else { return nil }
    rcx = tdvprPhysical
    rdx = initialRCX
    if let x2APICID {
      r8 = UInt64(x2APICID)
      abiVersion = 1
    } else {
      r8 = 0
      abiVersion = 0
    }
  }
}

/// Input operands for TDH.MEM.PAGE.ADD. RCX is the Secure-EPT mapping
/// encoding of the destination GPA at leaf level zero, RDX is the TDR, R8 is
/// the data-physical target page and R9 is the shared host-physical source
/// page image. The source HPA may include KeyID bits. In-place conversion is
/// architectural: source and target may be the same page. The operation is
/// meaningful only in the measured build window and also extends MRTD with
/// the destination GPA.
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
    guard let mapping = x64TDXEPTMappingOperand(
      guestPhysical: guestPhysical, level: 0, maximumLevel: 0),
      x64TDXHostPhysicalPageOperand(sourcePhysical, geometry: geometry),
      x64TDXDataPhysicalPageOperand(tdrPhysical, geometry: geometry),
      x64TDXDataPhysicalPageOperand(destinationPhysical, geometry: geometry),
      destinationPhysical != tdrPhysical,
      sourcePhysical != tdrPhysical
    else { return nil }
    rcx = mapping
    rdx = tdrPhysical
    r8 = destinationPhysical
    r9 = sourcePhysical
  }
}

/// Input operands for version zero of TDH.MEM.SEPT.ADD. RCX is the
/// Secure-EPT mapping encoding of the non-leaf entry that will map the new
/// table, RDX is the TDR field with ALLOW_EXISTING in bit zero, and R8 is
/// the new L1 secure-EPT page. `secureEPTLevels` is the machine's translated
/// EPT depth: level one through three exist for four-level translation and
/// level four additionally exists for five-level translation.
public struct X64TDXMemorySEPTAddOperands: Equatable, Sendable {
  public let rcx: UInt64
  public let rdx: UInt64
  public let r8: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    guestPhysical: UInt64,
    level: UInt64,
    secureEPTLevels: UInt8,
    tdrPhysical: UInt64,
    septPagePhysical: UInt64,
    allowExisting: Bool = false,
    geometry: X64IntelMemoryEncryptionGeometry
  ) {
    guard secureEPTLevels == 4 || secureEPTLevels == 5,
      level != 0,
      let mapping = x64TDXEPTMappingOperand(
        guestPhysical: guestPhysical,
        level: level,
        maximumLevel: UInt64(secureEPTLevels - 1)),
      x64TDXDataPhysicalPageOperand(tdrPhysical, geometry: geometry),
      x64TDXDataPhysicalPageOperand(septPagePhysical, geometry: geometry),
      septPagePhysical != tdrPhysical
    else { return nil }
    rcx = mapping
    rdx = tdrPhysical | (allowExisting ? 1 : 0)
    r8 = septPagePhysical
  }
}

/// Input operands for TDH.MEM.PAGE.AUG. RCX is the mapping encoding of a
/// pending 4 KiB or 2 MiB private page, RDX is the TDR and R8 is the target
/// data-physical page. A 2 MiB mapping requires both the GPA and the target
/// HPA to be 2 MiB aligned; the architecture treats the two addresses as the
/// same page operand in different address spaces.
public struct X64TDXMemoryPageAugmentOperands: Equatable, Sendable {
  public let rcx: UInt64
  public let rdx: UInt64
  public let r8: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    guestPhysical: UInt64,
    level: UInt64,
    tdrPhysical: UInt64,
    targetPhysical: UInt64,
    geometry: X64IntelMemoryEncryptionGeometry
  ) {
    guard level <= 1,
      let mapping = x64TDXEPTMappingOperand(
        guestPhysical: guestPhysical, level: level, maximumLevel: 1),
      x64TDXDataPhysicalPageOperand(tdrPhysical, geometry: geometry)
    else { return nil }
    let targetBytes = UInt64(1) << (12 + level * 9)
    guard x64TDXDataPhysicalExtentOperand(
      targetPhysical, bytes: targetBytes, geometry: geometry),
      targetPhysical != tdrPhysical
    else { return nil }
    rcx = mapping
    rdx = tdrPhysical
    r8 = targetPhysical
  }
}

/// Input operands shared by TDH.MEM.RANGE.BLOCK and TDH.MEM.RANGE.UNBLOCK.
/// RCX is the Secure-EPT mapping encoding of the blocked range and RDX is
/// the TDR. Leaf level zero is valid here because the operation can block a
/// single private page as well as translation-structure ranges.
public struct X64TDXMemoryRangeOperands: Equatable, Sendable {
  public let rcx: UInt64
  public let rdx: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    guestPhysical: UInt64,
    level: UInt64,
    secureEPTLevels: UInt8,
    tdrPhysical: UInt64,
    geometry: X64IntelMemoryEncryptionGeometry
  ) {
    guard secureEPTLevels == 4 || secureEPTLevels == 5,
      let mapping = x64TDXEPTMappingOperand(
        guestPhysical: guestPhysical,
        level: level,
        maximumLevel: UInt64(secureEPTLevels - 1)),
      x64TDXDataPhysicalPageOperand(tdrPhysical, geometry: geometry)
    else { return nil }
    rcx = mapping
    rdx = tdrPhysical
  }
}

/// Input operands for TDH.MEM.PAGE.REMOVE. The architectural operand names
/// the guest mapping, not the host page: the module returns the removed HPA
/// in RCX on success. Levels zero, one and two select 4 KiB, 2 MiB and 1 GiB
/// private pages respectively.
public struct X64TDXMemoryPageRemoveOperands: Equatable, Sendable {
  public let rcx: UInt64
  public let rdx: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    guestPhysical: UInt64,
    level: UInt64,
    tdrPhysical: UInt64,
    geometry: X64IntelMemoryEncryptionGeometry
  ) {
    guard let mapping = x64TDXEPTMappingOperand(
      guestPhysical: guestPhysical, level: level, maximumLevel: 2),
      x64TDXDataPhysicalPageOperand(tdrPhysical, geometry: geometry)
    else { return nil }
    rcx = mapping
    rdx = tdrPhysical
  }
}

/// Input operands for TDH.MR.EXTEND. RCX is the guest-physical address of
/// the 256-byte chunk to be measured and RDX is the TDR. The operation reads
/// the chunk through the domain's Secure-EPT translation; there is no host
/// data-buffer operand. A full page is measured by sixteen exact chunk calls
/// under the composition's ordering, never by widening this operand.
public struct X64TDXMeasurementExtendOperands: Equatable, Sendable {
  public let rcx: UInt64
  public let rdx: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    chunkGuestPhysical: UInt64,
    tdrPhysical: UInt64,
    geometry: X64IntelMemoryEncryptionGeometry
  ) {
    guard x64TDXGuestPhysicalOperand(chunkGuestPhysical, alignment: 256),
      x64TDXDataPhysicalPageOperand(tdrPhysical, geometry: geometry)
    else { return nil }
    rcx = chunkGuestPhysical
    rdx = tdrPhysical
  }
}

/// Measurement-finalize input shares the TDR-address operand shape exactly.
public typealias X64TDXMeasurementFinalizeOperands = X64TDXTDRAddressOperands

/// Input operand for TDH.PHYMEM.PAGE.RECLAIM and TDH.PHYMEM.PAGE.RDMD. RCX
/// is one data-physical 4 KiB page. TDH.MEM.PAGE.REMOVE deliberately does
/// not use this shape: it names a guest mapping and returns the removed HPA.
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
/// TDH.MNG.KEY.CONFIG, TDH.MNG.KEY.FREEID, TDH.MR.FINALIZE,
/// TDH.MNG.VPFLUSHDONE or TDH.MEM.TRACK — as one complete six-cell register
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

/// Publish TDH.MNG.CREATE input as one complete six-cell register image.
// Invariant: The six-cell clear succeeded before the indexed operand writes,
// so every write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteManagerCreateRegisterImage(
  _ operands: X64TDXManagerCreateOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rdx] = operands.rdx
  return true
}

/// Publish TDH.MNG.INIT input as one complete six-cell register image.
// Invariant: The six-cell clear succeeded before the indexed operand writes,
// so every write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteManagerInitRegisterImage(
  _ operands: X64TDXManagerInitOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rdx] = operands.rdx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.r8] = operands.r8
  return true
}

/// Publish TDH.MR.EXTEND input as one complete six-cell register image. RCX
/// is the measured 256-byte chunk GPA, RDX the TDR and every other input
/// cell architectural zero.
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

/// Publish TDH.VP.INIT input as one complete six-cell register image.
// Invariant: The six-cell clear succeeded before the indexed operand writes,
// so every write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteVPInitRegisterImage(
  _ operands: X64TDXVPInitOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rdx] = operands.rdx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.r8] = operands.r8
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
/// Version zero has no L2 table operands; R9 through R11 are architectural
/// zero in the caller-pinned image rather than stale data.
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
  return true
}

/// Publish TDH.MEM.PAGE.AUG input as one complete six-cell register image.
// Invariant: The six-cell clear succeeded before the indexed operand writes,
// so every write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteMemoryPageAugmentRegisterImage(
  _ operands: X64TDXMemoryPageAugmentOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rdx] = operands.rdx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.r8] = operands.r8
  return true
}

/// Publish TDH.MEM.RANGE.BLOCK or TDH.MEM.RANGE.UNBLOCK input as one
/// complete six-cell register image.
// Invariant: The six-cell clear succeeded before the indexed operand writes,
// so every write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteMemoryRangeRegisterImage(
  _ operands: X64TDXMemoryRangeOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rdx] = operands.rdx
  return true
}

/// Publish TDH.MEM.PAGE.REMOVE input as one complete six-cell register
/// image. The removed page HPA is an output, never an input operand.
// Invariant: The six-cell clear succeeded before the indexed operand writes,
// so every write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteMemoryPageRemoveRegisterImage(
  _ operands: X64TDXMemoryPageRemoveOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rdx] = operands.rdx
  return true
}

/// Publish TDH.PHYMEM.PAGE.RECLAIM or TDH.PHYMEM.PAGE.RDMD input as one
/// complete six-cell register image.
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

/// Architectural construction and reclamation phase of one trust domain.
/// The order is not a software policy choice: the TDR must exist before key
/// configuration or TDCS addition, the TDCS structure must be complete before
/// initialization, initialization must precede the measured build, measurement
/// finalization closes the build, and teardown proceeds through virtual-
/// processor flush evidence, cache-writeback evidence and KeyID release before
/// private pages and finally the TDR are reclaimed.
public enum X64TDXTrustDomainPhase: UInt8, Equatable, Sendable {
  /// TDH.MNG.CREATE succeeded; the TDR exists with uninitialized contents.
  case created
  /// TDCS control-structure pages are being added before initialization.
  case controlStructureBuilding
  /// TDH.MNG.INIT succeeded; measured initial memory may be added.
  case initialized
  /// TDH.MR.FINALIZE succeeded; the measurement build is closed and the
  /// domain's initialized virtual processors may enter.
  case finalized
  /// The domain is being torn down; no new resource may be added. Forward
  /// progress is virtual-processor flush, writeback and KeyID release.
  case tearingDown
  /// TDH.MNG.KEY.FREEID succeeded. Non-root private, secure-EPT and control
  /// pages are now the only forward reclamation work.
  case keyReleased
  /// At least one non-root page has been reclaimed after KeyID release.
  case reclaiming
  /// The TDR itself has been reclaimed after every non-root page. This is
  /// terminal evidence: no further operation on the domain is meaningful.
  case reclaimed
}

/// Whether teardown has satisfied the cache-writeback half of the TDX key
/// release ordering. The architectural skip is not a completed writeback and
/// completion is not a policy bypass; keeping them distinct prevents a later
/// machine-configuration change from rewriting evidence retroactively.
public enum X64TDXTeardownWritebackEvidence: UInt8, Equatable, Sendable {
  case none = 0
  case completed = 1
  case architecturallySkipped = 2
}

/// Exact scalar ordering evidence for one trust domain's architectural
/// lifecycle. `requiredControlStructurePages` is the number of TDCS pages
/// that must be supplied by TDH.MNG.ADDCX, as computed from module metadata;
/// the TDR is created by TDH.MNG.CREATE and is not one of those additions.
/// The composition owns page identity, serialization, KeyID selection,
/// per-package key configuration, writeback execution and the exact count of
/// allocated non-root pages. This value records ordering and saturation only,
/// so a repeated success is never silently meaningful and an out-of-phase
/// operation never advances the domain.
public struct X64TDXTrustDomainLifecycle: Equatable, Sendable {
  /// TDCS pages the module metadata requires to be added through
  /// TDH.MNG.ADDCX before TDH.MNG.INIT.
  public let requiredControlStructurePages: UInt16
  public private(set) var phase: X64TDXTrustDomainPhase = .created
  public private(set) var addedControlStructurePages: UInt16 = 0
  /// One-shot fact that TDH.MNG.VPFLUSHDONE succeeded for the domain.
  public private(set) var virtualProcessorFlushDone = false
  /// Exact writeback evidence supplied before TDH.MNG.KEY.FREEID.
  public private(set) var teardownWritebackEvidence: X64TDXTeardownWritebackEvidence = .none
  /// Number of distinct virtual processors whose flush completion the
  /// teardown has recorded. Identity evidence belongs to the composition.
  public private(set) var flushedVirtualProcessors: UInt16 = 0
  /// Number of distinct non-root private, secure-EPT or control pages whose
  /// post-KeyID-release reclaim completion the teardown has recorded.
  public private(set) var reclaimedPages: UInt32 = 0

  /// Begin lifecycle evidence at creation. `controlStructurePages` is the
  /// module-metadata count of pages that must be added by TDH.MNG.ADDCX. A
  /// domain whose metadata yields no TDCS control structure at all is
  /// malformed evidence rather than an empty guest.
  @_semantics("tarwin.context.any")
  public init?(controlStructurePages: UInt16) {
    guard controlStructurePages != 0 else { return nil }
    requiredControlStructurePages = controlStructurePages
  }

  /// TDH.MNG.ADDCX is meaningful only after creation and before the TDCS
  /// structure is saturated. Once initialization begins the structure is
  /// architecturally closed.
  @_semantics("tarwin.context.any")
  public var controlStructureAdditionPermitted: Bool {
    (phase == .created || phase == .controlStructureBuilding)
      && addedControlStructurePages < requiredControlStructurePages
  }

  /// TDH.MNG.INIT requires exactly the complete TDCS control structure.
  @_semantics("tarwin.context.any")
  public var initializationPermitted: Bool {
    (phase == .created || phase == .controlStructureBuilding)
      && addedControlStructurePages == requiredControlStructurePages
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

  /// Record one successful TDH.MNG.ADDCX of a distinct TDCS page. False
  /// means the structure was already saturated or the domain had left its
  /// construction phase; no count is saturated silently.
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

  /// Begin teardown. Every forward operation of the domain closes at once:
  /// teardown is a one-way transition out of any pre-terminal phase, and a
  /// domain whose resources are already reclaimed has no operations left.
  @_semantics("tarwin.context.any")
  public mutating func beginTeardown() -> Bool {
    guard phase != .reclaimed, phase != .tearingDown,
      phase != .keyReleased, phase != .reclaiming
    else { return false }
    phase = .tearingDown
    return true
  }

  /// Record flush completion of one distinct virtual processor. Flushes are
  /// teardown progress only and must precede the one domain-wide
  /// TDH.MNG.VPFLUSHDONE success.
  @_semantics("tarwin.context.any")
  public mutating func recordVirtualProcessorFlush() -> Bool {
    guard phase == .tearingDown, !virtualProcessorFlushDone,
      flushedVirtualProcessors != UInt16.max
    else { return false }
    flushedVirtualProcessors += 1
    return true
  }

  /// Record successful TDH.MNG.VPFLUSHDONE after the composition's exact
  /// distinctness evidence shows every virtual processor has been flushed.
  /// A zero count is meaningful for a domain that never gained a virtual
  /// processor. False means the module call would be premature or repeated.
  @_semantics("tarwin.context.any")
  public mutating func recordVirtualProcessorFlushDone(
    virtualProcessorCount: UInt16
  ) -> Bool {
    guard phase == .tearingDown, !virtualProcessorFlushDone,
      flushedVirtualProcessors == virtualProcessorCount
    else { return false }
    virtualProcessorFlushDone = true
    return true
  }

  /// Record completion of TDH.PHYMEM.CACHE.WB over every required WBINVD
  /// domain. The composition supplies the per-domain and resumable-operation
  /// completeness proof; this scalar records only that the architectural
  /// ordering prerequisite has been satisfied once.
  @_semantics("tarwin.context.any")
  public mutating func recordCacheWritebackCompletion() -> Bool {
    guard phase == .tearingDown, virtualProcessorFlushDone,
      teardownWritebackEvidence == .none
    else { return false }
    teardownWritebackEvidence = .completed
    return true
  }

  /// Record module enumeration evidence that the platform does not require
  /// TDH.PHYMEM.CACHE.WB for this teardown. This is exact architectural
  /// evidence, not a host policy shortcut.
  @_semantics("tarwin.context.any")
  public mutating func recordCacheWritebackNotRequired() -> Bool {
    guard phase == .tearingDown, virtualProcessorFlushDone,
      teardownWritebackEvidence == .none
    else { return false }
    teardownWritebackEvidence = .architecturallySkipped
    return true
  }

  /// TDH.MNG.KEY.FREEID is meaningful only after the domain-wide flush proof
  /// and either complete writeback evidence or the architectural skip.
  @_semantics("tarwin.context.any")
  public var keyFreePermitted: Bool {
    phase == .tearingDown && virtualProcessorFlushDone
      && teardownWritebackEvidence != .none
  }

  /// Record successful TDH.MNG.KEY.FREEID. After this point the key may be
  /// vended again by the allocator under its own serialization, while the
  /// domain's non-root pages and TDR remain module-owned until reclaimed.
  @_semantics("tarwin.context.any")
  public mutating func recordKeyFreeSuccess() -> Bool {
    guard keyFreePermitted else { return false }
    phase = .keyReleased
    return true
  }

  /// Record reclaim completion of one distinct non-root private, secure-EPT
  /// or control page. Reclaim is architectural teardown progress only after
  /// KeyID release; the composition owns the identity and exact total count.
  @_semantics("tarwin.context.any")
  public mutating func recordPageReclaim() -> Bool {
    guard phase == .keyReleased || phase == .reclaiming,
      reclaimedPages != UInt32.max
    else { return false }
    reclaimedPages += 1
    phase = .reclaiming
    return true
  }

  /// Reclaiming the TDR is meaningful only after the composition's exact
  /// count of every allocated non-root page has been reclaimed. The module
  /// enforces the same ownership ordering in PAMT; this scalar makes the
  /// composition prove it rather than treating one successful root reclaim
  /// as self-authenticating evidence.
  @_semantics("tarwin.context.any")
  public var rootReclaimPermitted: Bool {
    phase == .keyReleased || phase == .reclaiming
  }

  /// Record successful reclaim of the TDR itself. False means the supplied
  /// exact non-root allocation count does not match the distinct reclaim
  /// evidence or the domain has not released its key.
  @_semantics("tarwin.context.any")
  public mutating func recordRootReclaim(
    reclaimableNonRootPageCount: UInt32
  ) -> Bool {
    guard rootReclaimPermitted,
      reclaimedPages == reclaimableNonRootPageCount
    else { return false }
    phase = .reclaimed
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
/// control-structure page count includes the TDVPR root page created by
/// TDH.VP.CREATE. The module metadata formula therefore yields one fewer
/// TDH.VP.ADDCX page than the whole-page TDVPS size. The composition owns
/// package serialization and identity; this value records ordering and
/// saturation only.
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
  /// and before initialization closes construction. The root already exists,
  /// so a total of `requiredControlStructurePages - 1` additions saturates
  /// the structure.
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
  /// Initialization is required because TDH.VP.INIT is what creates the
  /// initial LP association that flush tears down. Flush is one-way terminal
  /// evidence for the VP; after it, no entry or control operation on the VP
  /// is meaningful and its backing pages are reclaim candidates.
  @_semantics("tarwin.context.any")
  public mutating func recordFlush() -> Bool {
    guard phase == .initialized else { return false }
    phase = .flushed
    return true
  }
}
