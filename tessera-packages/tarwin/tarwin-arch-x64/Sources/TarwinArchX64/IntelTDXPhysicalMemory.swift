/// Intel TDX physical-memory cache and dynamic-PAMT control operands
/// (Tarwin §§5.1, 13.1 and 23.6).
///
/// These leaves operate after the ordered module startup and host memory
/// configuration evidence in `IntelTDXModule.swift`. The surface here is
/// deliberately limited to architectural operand construction, validation and
/// register-image publication. It does not allocate backing pages, serialize
/// dynamic-PAMT reference counts, reclaim KeyIDs, execute SEAMCALL or turn a
/// successful cache writeback into permission to reuse a key; those proofs are
/// memory-composition obligations.

/// Whether `keyID` belongs to the TDX-private partition: either the module's
/// global KeyID or one of the guest KeyIDs remaining after that global key is
/// reserved. KeyID zero and ordinary MKTME keys are never private TDX keys.
/// Unassigned nonzero KeyIDs are not inferred to be usable here because the
/// firmware partition did not grant them to TDX.
@_semantics("tarwin.context.any")
public func x64TDXKeyIDIsPrivate(
  _ keyID: UInt32,
  partition: X64IntelKeyIDPartition
) -> Bool {
  if partition.tdxGlobalKeyID == keyID { return true }
  guard let guests = partition.tdxGuestKeyIDs else { return false }
  return guests.contains(keyID)
}

/// Initialized-module evidence that the dynamic-PAMT interface exists and
/// that its mandatory bitmap-width metadata was readable. The feature bit by
/// itself is insufficient because TDH.SYS.CONFIG cannot select dynamic PAMT
/// without the width; the width by itself is insufficient because it is
/// optional metadata and does not prove the feature bit.
public struct X64TDXDynamicPAMTEvidence: Equatable, Sendable {
  public let pageBitmapEntryBits: UInt8

  @_semantics("tarwin.context.any")
  public init?(moduleFeatures0: UInt64, capabilities: X64TDXTDMRCapabilities) {
    guard moduleFeatures0 & X64TDXModuleFeatures0.dynamicPAMT != 0,
      let bits = capabilities.dynamicPAMTPageBitmapEntryBits
    else { return nil }
    pageBitmapEntryBits = bits
  }
}

/// Base of the architectural 2 MiB dynamic-PAMT region containing one valid
/// unencrypted data physical address. The input need not itself be 2 MiB
/// aligned: backing lifetime is defined for the region surrounding a consumer
/// page, so this is exact containment arithmetic rather than a convenience
/// round-down outside the reduced KeyID data width.
@_semantics("tarwin.context.any")
public func x64TDXDynamicPAMTRegionBase(
  dataPhysical: UInt64,
  geometry: X64IntelMemoryEncryptionGeometry
) -> UInt64? {
  guard geometry.dataExtentValid(dataPhysical, size: 1) else { return nil }
  return dataPhysical & ~(X64TDXDynamicPAMTRegion.bytes - 1)
}

/// RCX region operand for the architectural 2 MiB dynamic-PAMT region
/// containing one valid unencrypted data physical address.
@_semantics("tarwin.context.any")
public func x64TDXDynamicPAMTRegionOperand(
  dataPhysical: UInt64,
  geometry: X64IntelMemoryEncryptionGeometry
) -> UInt64? {
  guard let base = x64TDXDynamicPAMTRegionBase(
    dataPhysical: dataPhysical, geometry: geometry)
  else { return nil }
  return base | X64TDXDynamicPAMTRegion.pageLevel2MiB
}

/// Architectural input encoding of one dynamic-PAMT 2 MiB region. The low
/// bits of RCX carry the page-level encoding rather than address bits. Only
/// level 1 (2 MiB) has an architectural dynamic-PAMT backing shape in the
/// current module interface; no other level is fabricated here.
public struct X64TDXDynamicPAMTRegion: Equatable, Sendable {
  /// Bytes covered by one dynamic-PAMT backing entry.
  public static let bytes: UInt64 = 1 << 21
  /// Architectural page-level encoding for a 2 MiB region in RCX.
  public static let pageLevel2MiB: UInt64 = 1
  /// Number of 4 KiB backing pages consumed or returned for one region.
  public static let backingPageCount = 2

  public let base: UInt64
  /// The complete RCX operand: region base with the 2 MiB page-level value.
  public let rcx: UInt64

  @_semantics("tarwin.context.any")
  public init?(base: UInt64, geometry: X64IntelMemoryEncryptionGeometry) {
    guard base & (Self.bytes - 1) == 0,
      geometry.dataExtentValid(base, size: Self.bytes)
    else { return nil }
    self.base = base
    rcx = base | Self.pageLevel2MiB
  }
}

/// Inputs for TDH.PHYMEM.PAMT.ADD. RCX names the aligned 2 MiB physical
/// region and its architectural page level; RDX and R8 are the unencrypted
/// data physical addresses of the two distinct 4 KiB backing pages. The
/// backing pages need not be adjacent. Allocation, reuse serialization and
/// conversion policy remain with the memory composition.
public struct X64TDXDynamicPAMTAddOperands: Equatable, Sendable {
  public let rcx: UInt64
  public let rdx: UInt64
  public let r8: UInt64
  /// Exact initialized-module evidence under which these operands exist.
  public let dynamicPAMT: X64TDXDynamicPAMTEvidence

  @_semantics("tarwin.context.any")
  public init?(
    regionBase: UInt64,
    firstBackingPagePhysical: UInt64,
    secondBackingPagePhysical: UInt64,
    keyIDEvidence: X64IntelTDXHostKeyIDEvidence,
    dynamicPAMT: X64TDXDynamicPAMTEvidence
  ) {
    let geometry = keyIDEvidence.geometry
    guard let region = X64TDXDynamicPAMTRegion(base: regionBase, geometry: geometry),
      geometry.dataExtentValid(firstBackingPagePhysical, size: 4096),
      geometry.dataExtentValid(secondBackingPagePhysical, size: 4096),
      firstBackingPagePhysical != secondBackingPagePhysical
    else { return nil }
    rcx = region.rcx
    rdx = firstBackingPagePhysical
    r8 = secondBackingPagePhysical
    self.dynamicPAMT = dynamicPAMT
  }
}

/// Input for TDH.PHYMEM.PAMT.REMOVE. RCX names the same aligned region and
/// page-level encoding as the add operation. A successful call returns the
/// backing pages in RDX and R8.
public struct X64TDXDynamicPAMTRemoveOperands: Equatable, Sendable {
  public let rcx: UInt64
  /// Exact initialized-module evidence under which this operand exists.
  public let dynamicPAMT: X64TDXDynamicPAMTEvidence

  @_semantics("tarwin.context.any")
  public init?(
    regionBase: UInt64,
    keyIDEvidence: X64IntelTDXHostKeyIDEvidence,
    dynamicPAMT: X64TDXDynamicPAMTEvidence
  ) {
    guard let region = X64TDXDynamicPAMTRegion(
      base: regionBase, geometry: keyIDEvidence.geometry)
    else { return nil }
    rcx = region.rcx
    self.dynamicPAMT = dynamicPAMT
  }
}

/// Backing-page output of successful TDH.PHYMEM.PAMT.REMOVE. The module
/// returns unencrypted data physical page addresses in RDX and R8. They are
/// decoded rather than trusted: malformed width, alignment or aliasing makes
/// the output unusable even when the SEAMCALL status itself was success.
public struct X64TDXDynamicPAMTRemoveOutput: Equatable, Sendable {
  public let firstBackingPagePhysical: UInt64
  public let secondBackingPagePhysical: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    firstBackingPageRDX: UInt64,
    secondBackingPageR8: UInt64,
    keyIDEvidence: X64IntelTDXHostKeyIDEvidence
  ) {
    let geometry = keyIDEvidence.geometry
    guard geometry.dataExtentValid(firstBackingPageRDX, size: 4096),
      geometry.dataExtentValid(secondBackingPageR8, size: 4096),
      firstBackingPageRDX != secondBackingPageR8
    else { return nil }
    firstBackingPagePhysical = firstBackingPageRDX
    secondBackingPagePhysical = secondBackingPageR8
  }
}

/// Result of one dynamic-PAMT backing acquisition while the composition's
/// region serialization is held. `.installationRequired` means the region is
/// still unbacked and the caller must successfully invoke PAMT.ADD before
/// committing the first reference; no count changed yet. `.alreadyBacked`
/// means the count was incremented and no SEAMCALL is needed.
public enum X64TDXDynamicPAMTAcquireResult: UInt8, Equatable, Sendable {
  case alreadyBacked
  case installationRequired
}

/// Result of one dynamic-PAMT backing release under the same serialization.
/// `.removalRequired` leaves the final reference in place until PAMT.REMOVE
/// succeeds; `.released` means a non-final reference was dropped immediately.
public enum X64TDXDynamicPAMTReleaseResult: UInt8, Equatable, Sendable {
  case released
  case removalRequired
}

/// Owner-backed occupancy state for dynamic-PAMT backing at 2 MiB region
/// granularity. This is the exact lifetime evidence needed by the
/// architecture: backing must be installed before the first consumer of a
/// region and must not be removed until the last consumer has gone. The table
/// performs no allocation, knows no NUMA or page-allocator policy and never
/// invokes SEAMCALL. Its caller owns region serialization and must keep that
/// serialization across the acquire/release decision, the architectural
/// SEAMCALL when one is required, and the matching commit.
@safe
public struct X64TDXDynamicPAMTBackingTable: ~Copyable {
  private let counts: UnsafeMutableBufferPointer<UInt32>
  /// Number of 2 MiB regions represented in caller storage.
  public let regionCount: Int

  /// Bytes of contiguous backing storage required for `regionCount` regions.
  @_semantics("tarwin.context.any")
  public static func backingBytes(regionCount: Int) -> Int? {
    guard regionCount > 0 else { return nil }
    let product = regionCount.multipliedReportingOverflow(by: 4)
    return product.overflow ? nil : product.partialValue
  }

  // Invariant: The exact byte and alignment proofs make the binding cover
  // `regionCount` initialized UInt32 counters inside caller-pinned storage.
  // The caller of this `@unsafe` initializer vouches that no other owner uses
  // that storage for the table's lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    backing: UnsafeMutableRawBufferPointer,
    regionCount: Int
  ) {
    guard let bytes = Self.backingBytes(regionCount: regionCount),
      backing.count == bytes,
      let base = backing.baseAddress,
      UInt(bitPattern: base) & 3 == 0
    else { return nil }
    unsafe counts = unsafe backing.bindMemory(to: UInt32.self)
    unsafe counts.initialize(repeating: 0)
    self.regionCount = regionCount
  }

  // Invariant: The width proof and exact alignment mask make the shift the
  // architectural containing-region index. The table-count guard precedes
  // every counter access.
  @_semantics("tarwin.context.any")
  private func regionIndex(
    dataPhysical: UInt64,
    geometry: X64IntelMemoryEncryptionGeometry
  ) -> Int? {
    guard let base = x64TDXDynamicPAMTRegionBase(
      dataPhysical: dataPhysical, geometry: geometry),
      base >> 21 <= UInt64(Int.max)
    else { return nil }
    let index = Int(base >> 21)
    return index < regionCount ? index : nil
  }

  /// Current consumer count of the region containing one valid represented
  /// data physical address. Zero means no backing is installed by this table.
  // Invariant: `regionIndex` bounded the read to initialized caller storage.
  @_semantics("tarwin.context.any")
  public func consumerCount(
    dataPhysical: UInt64,
    geometry: X64IntelMemoryEncryptionGeometry
  ) -> UInt32? {
    guard let index = regionIndex(dataPhysical: dataPhysical, geometry: geometry) else { return nil }
    return unsafe counts[index]
  }

  /// Acquire one consumer reference for the region containing `dataPhysical`.
  /// A positive count is incremented only when it does not saturate; a zero
  /// count is left unchanged while the
  /// caller performs the required PAMT.ADD and `commitInstallation`. Nil
  /// means malformed region geometry, an unrepresented region or count
  /// saturation; saturation is never wrapped.
  // Invariant: `regionIndex` bounded the read and possible write. External
  // serialization makes the read/increment sequence one ownership update.
  @_semantics("tarwin.context.any")
  public mutating func acquire(
    dataPhysical: UInt64,
    geometry: X64IntelMemoryEncryptionGeometry
  ) -> X64TDXDynamicPAMTAcquireResult? {
    guard let index = regionIndex(dataPhysical: dataPhysical, geometry: geometry) else { return nil }
    let old = unsafe counts[index]
    if old == 0 { return .installationRequired }
    guard old != UInt32.max else { return nil }
    unsafe counts[index] = old + 1
    return .alreadyBacked
  }

  /// Publish the first reference after PAMT.ADD succeeded for the region
  /// containing `dataPhysical` whose acquire decision was
  /// `.installationRequired`. False means the region is
  /// malformed/unrepresented or the count is no longer zero, so successful
  /// installation evidence cannot be paired with this decision.
  // Invariant: `regionIndex` bounded the read/write. The caller's external
  // serialization proves no acquire or release intervened since the decision.
  @_semantics("tarwin.context.any")
  public mutating func commitInstallation(
    dataPhysical: UInt64,
    geometry: X64IntelMemoryEncryptionGeometry
  ) -> Bool {
    guard let index = regionIndex(dataPhysical: dataPhysical, geometry: geometry),
      unsafe counts[index] == 0
    else { return false }
    unsafe counts[index] = 1
    return true
  }

  /// Release one consumer reference for the region containing `dataPhysical`.
  /// Non-final references drop immediately. The final reference remains one
  /// and returns `.removalRequired`; it is
  /// dropped only by `commitRemoval` after PAMT.REMOVE succeeds, so a failed
  /// removal cannot fabricate an unbacked region that still has module state.
  // Invariant: `regionIndex` bounded every counter access. External
  // serialization makes the read/decrement sequence one ownership update.
  @_semantics("tarwin.context.any")
  public mutating func release(
    dataPhysical: UInt64,
    geometry: X64IntelMemoryEncryptionGeometry
  ) -> X64TDXDynamicPAMTReleaseResult? {
    guard let index = regionIndex(dataPhysical: dataPhysical, geometry: geometry) else { return nil }
    let old = unsafe counts[index]
    guard old != 0 else { return nil }
    if old == 1 { return .removalRequired }
    unsafe counts[index] = old - 1
    return .released
  }

  /// Drop the final reference after PAMT.REMOVE succeeded for the region
  /// containing `dataPhysical` whose release decision was `.removalRequired`.
  /// False means the region is
  /// malformed/unrepresented or its count is no longer exactly one.
  // Invariant: `regionIndex` bounded the read/write. The caller's external
  // serialization proves no acquire or release intervened since the decision.
  @_semantics("tarwin.context.any")
  public mutating func commitRemoval(
    dataPhysical: UInt64,
    geometry: X64IntelMemoryEncryptionGeometry
  ) -> Bool {
    guard let index = regionIndex(dataPhysical: dataPhysical, geometry: geometry),
      unsafe counts[index] == 1
    else { return false }
    unsafe counts[index] = 0
    return true
  }
}

/// The architectural operation selector in RCX for TDH.PHYMEM.CACHE.WB.
/// A first call starts the writeback sequence; a resumption continues the
/// interrupted sequence rather than restarting it. Retry policy remains with
/// the lifecycle composition.
public enum X64TDXPhysicalMemoryCacheWritebackOperation: UInt8, Equatable, Sendable {
  case start = 0
  case resume = 1
}

/// Input for TDH.PHYMEM.CACHE.WB. RCX is exactly zero for the initial
/// operation and exactly one for resumption.
public struct X64TDXPhysicalMemoryCacheWritebackOperands: Equatable, Sendable {
  public let rcx: UInt64

  @_semantics("tarwin.context.any")
  public init(_ operation: X64TDXPhysicalMemoryCacheWritebackOperation) {
    rcx = UInt64(operation.rawValue)
  }
}

/// Whether one TDH.PHYMEM.CACHE.WB status completes the architectural
/// writeback sequence. Raw success is complete. The exact no-KeyID-waiting
/// status is also terminal because there is no cache-writeback work for the
/// sequence to resume; whether that absence proves a particular key-destruction
/// step still depends on the composition's package-wide serialization evidence.
@_semantics("tarwin.context.any")
public func x64TDXPhysicalMemoryCacheWritebackComplete(
  status: X64TDXSEAMCallStatus
) -> Bool {
  status.succeeded || status.noHKIDReadyToWritebackCache
}

/// Whether one TDH.PHYMEM.CACHE.WB status requires the next invocation to be
/// the resume form. Only the exact interrupted-resumable status has that
/// meaning. Busy, invalid-operand, entropy and instruction-entry statuses are
/// not silently converted into retries here.
@_semantics("tarwin.context.any")
public func x64TDXPhysicalMemoryCacheWritebackMustResume(
  status: X64TDXSEAMCallStatus
) -> Bool {
  status.resumableInterruption
}

/// Input for TDH.PHYMEM.PAGE.WBINVD. RCX is one 4 KiB-aligned data physical
/// page encoded under a TDX-private KeyID. The leaf accepts the keyed alias
/// because cache writeback is defined over encrypted memory ownership, not
/// over the unencrypted data alias. This type validates the private partition
/// but deliberately does not prove that the key is currently allocated to a
/// particular TD or that the page belongs to it.
public struct X64TDXPhysicalMemoryPageWritebackOperands: Equatable, Sendable {
  public let rcx: UInt64
  public let keyID: UInt32
  public let dataPhysicalPage: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    pageDataPhysical: UInt64,
    keyID: UInt32,
    keyIDEvidence: X64IntelTDXHostKeyIDEvidence
  ) {
    let geometry = keyIDEvidence.geometry
    guard x64TDXKeyIDIsPrivate(keyID, partition: keyIDEvidence.partition),
      geometry.dataExtentValid(pageDataPhysical, size: 4096),
      let keyed = geometry.encode(dataPhysical: pageDataPhysical, keyID: keyID)
    else { return nil }
    rcx = keyed
    self.keyID = keyID
    dataPhysicalPage = pageDataPhysical
  }
}

/// Publish TDH.PHYMEM.PAMT.ADD input as one complete six-cell register
/// image. RCX, RDX and R8 carry the validated operands; every other common
/// input cell is architectural zero.
// Invariant: The six-cell clear succeeded before the indexed operand writes,
// so every write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteDynamicPAMTAddRegisterImage(
  _ operands: X64TDXDynamicPAMTAddOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rdx] = operands.rdx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.r8] = operands.r8
  return true
}

/// Publish TDH.PHYMEM.PAMT.REMOVE input as one complete six-cell register
/// image. RCX names the region and every other input cell is zero; RDX and R8
/// become meaningful only as output after a successful invocation.
// Invariant: The six-cell clear succeeded before the indexed RCX write, so
// that write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteDynamicPAMTRemoveRegisterImage(
  _ operands: X64TDXDynamicPAMTRemoveOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  return true
}

/// Publish TDH.PHYMEM.CACHE.WB input as one complete six-cell register
/// image. RCX is the exact start/resume selector and every other input cell
/// is zero.
// Invariant: The six-cell clear succeeded before the indexed RCX write, so
// that write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWritePhysicalMemoryCacheWritebackRegisterImage(
  _ operands: X64TDXPhysicalMemoryCacheWritebackOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  return true
}

/// Publish TDH.PHYMEM.PAGE.WBINVD input as one complete six-cell register
/// image. RCX is the keyed private page address and every other input cell is
/// zero.
// Invariant: The six-cell clear succeeded before the indexed RCX write, so
// that write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWritePhysicalMemoryPageWritebackRegisterImage(
  _ operands: X64TDXPhysicalMemoryPageWritebackOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  return true
}
