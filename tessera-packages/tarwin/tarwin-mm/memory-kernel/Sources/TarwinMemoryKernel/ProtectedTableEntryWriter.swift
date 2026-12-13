import TarwinMM
import TarwinSecurity
import TarwinSecurityKernel

/// The protected-data gate as memory management needs it for translation
/// tables (Tarwin sections 13.1 and 25.2.1). The requirements are exactly
/// the region-local operations of `KernelProtectedData`; the word count lets
/// the bridge prove that one protected page is one translation-table page
/// before it ever clears through the gate.
public protocol ProtectedPageTableGate {
  /// 64-bit words in one protected page of the translation-table region.
  var protectedPageWordCount: Int { get }

  /// Store one hardware entry after the gate's own fail-closed validation.
  /// The role lookup runs inside the gate's masked alias-open window, so it
  /// must be allocation-free, nonblocking and independent of the gate's lock.
  @_semantics("tarwin.context.any")
  func writeProtectedPageTableEntry(
    _ word: Int, value: UInt64, architecture: CpuArchitecture, depthFromLeaf: UInt8,
    space: PageTableSpace,
    targetRole: (_ physicalAddress: UInt64, _ byteCount: UInt64) -> PageRole?
  ) -> GatedWriteOutcome

  /// Zero one region-local translation-table page before it is linked.
  @_semantics("tarwin.context.any")
  func clearProtectedPageTablePage(_ page: Int) -> GatedWriteOutcome
}

extension KernelProtectedData: ProtectedPageTableGate {
  public var protectedPageWordCount: Int { port.pageWordCount }
}

/// The memory manager's exact physical-page metadata, as the validating
/// gate consumes it. Implementations answer one role for the whole extent,
/// or nil when the extent is unknown, outside managed memory or not of one
/// role. This is called with interrupts masked inside the gated writer: it
/// may inspect indexed memory-management state, never allocate, sleep or take
/// a lock that the memory lock could invert.
public protocol ProtectedPhysicalPageRoles {
  @_semantics("tarwin.context.any")
  func pageRole(physicalAddress: UInt64, byteCount: UInt64) -> PageRole?
}

/// A `TableEntryWriter` for translation tables whose frames live in the
/// protected page-table region (Tarwin section 25.2.1). Loads still use the
/// read-only direct map through `DirectMapTableMemory`; every initialization
/// and store passes the validating gate, so a malformed hardware encoding,
/// an impermissible mapping or a target frame with the wrong physical role is
/// refused before the writable alias is used.
///
/// `space` is the exact address-space half whose table is being edited. User
/// writers pass `.user`; writers of kernel-half tables pass `.kernel`. The
/// gate's machine-format validation owns the per-space vocabulary, so the
/// bridge never widens a user write into kernel authority or narrows a kernel
/// write into a user encoding.
///
/// `regionPhysicalBase` is the physical base of the contiguous protected
/// translation-table region. Table-frame allocation for this writer must be
/// confined to that region by the composition's frame source. Frames outside
/// it cannot be converted to a region word and are refused rather than
/// written through a guessed alias.
public struct ProtectedTableEntryWriter<
  Gate: ProtectedPageTableGate, Roles: ProtectedPhysicalPageRoles
>: TableEntryWriter {
  public let gate: Gate
  public let roles: Roles
  public let architecture: CpuArchitecture
  public let space: PageTableSpace
  public let regionPhysicalBase: UInt64
  public let tableBytes: UInt64
  private let tableWords: Int

  /// Nil when the architecture's table page is not exactly one protected
  /// page, or the region base is not table aligned. Clearing requires exact
  /// equality: if one protected page held several tables the gate's clear
  /// would erase neighbours, and if one table spanned protected pages a
  /// single gate call would leave part of it uncleared.
  @_semantics("tarwin.context.any")
  public init?(
    gate: consuming Gate, roles: consuming Roles, architecture: CpuArchitecture,
    regionPhysicalBase: UInt64, space: PageTableSpace
  ) {
    let bytes = pageTableByteCount(architecture)
    let protectedBytes = gate.protectedPageWordCount.multipliedReportingOverflow(by: 8)
    guard bytes <= UInt64(Int.max), bytes & 7 == 0,
      !protectedBytes.overflow, protectedBytes.partialValue > 0,
      UInt64(protectedBytes.partialValue) == bytes,
      regionPhysicalBase & (bytes - 1) == 0
    else { return nil }
    self.gate = gate
    self.roles = roles
    self.architecture = architecture
    self.space = space
    self.regionPhysicalBase = regionPhysicalBase
    tableBytes = bytes
    tableWords = Int(bytes / 8)
  }

  /// The region-local word of `index` in the table at `physical`, or nil
  /// when the frame is outside the linear protected-table geometry. The
  /// gate itself bounds the word against its region, so overflow or an
  /// unaligned frame is refused here while an in-region-format but
  /// out-of-region index still fails closed there.
  private func regionWord(physical: UInt64, index: Int) -> Int? {
    guard physical >= regionPhysicalBase, physical & (tableBytes - 1) == 0,
      index >= 0, index < tableWords
    else { return nil }
    let table = (physical - regionPhysicalBase) / tableBytes
    let first = table.multipliedReportingOverflow(by: UInt64(tableWords))
    let word = first.partialValue.addingReportingOverflow(UInt64(index))
    guard !first.overflow, !word.overflow, word.partialValue <= UInt64(Int.max) else { return nil }
    return Int(word.partialValue)
  }

  // Invariant: by `TableEntryWriter`'s contract `table` is the direct-map
  // address of one whole table frame the caller owns. The protected write
  // does not use that writable address: the gate opens its own alias for
  // exactly the region page and clears it there.
  @unsafe public mutating func clearTable(
    physical: UInt64, table: UnsafeMutablePointer<UInt64>, entries: Int
  ) -> Bool {
    _ = unsafe table
    guard entries == tableWords, let firstWord = regionWord(physical: physical, index: 0),
      firstWord % tableWords == 0
    else { return false }
    return gate.clearProtectedPageTablePage(firstWord / tableWords) == .written
  }

  // Invariant: by `TableEntryWriter`'s contract `slot` is the direct-map
  // address of entry `index` of the live table at `physical`. It is not
  // stored through: validation and the single aligned store both happen
  // inside the protected-data gate.
  @unsafe public mutating func storeEntry(
    physical: UInt64, index: Int, depth: Int, entry: UInt64,
    slot: UnsafeMutablePointer<UInt64>
  ) -> Bool {
    _ = unsafe slot
    guard let word = regionWord(physical: physical, index: index),
      depth >= 0, depth <= Int(UInt8.max)
    else { return false }
    return gate.writeProtectedPageTableEntry(
      word, value: entry, architecture: architecture, depthFromLeaf: UInt8(depth),
      space: space
    ) { physicalAddress, byteCount in
      roles.pageRole(physicalAddress: physicalAddress, byteCount: byteCount)
    } == .written
  }
}
