import KCore

/// Permissions of one IOMMU first-stage leaf. The IOMMU consumes standard
/// RISC-V page-table entries, so user privilege and A/D state are architectural
/// inputs rather than hart-only decoration. Write-without-read remains a
/// reserved encoding. Tarwin leaves G clear for exact scoped invalidation,
/// starts A set and sets D for writable DMA because the memory manager does
/// not use device access dirt as page-reclaim evidence; this also avoids a
/// faulting first access on units without atomic A/D update. Execute is
/// retained because instruction-fetch DMA is a distinct architectural
/// transaction class even though ordinary Tarwin DMA domains normally use
/// read/write data mappings.
public struct RvIOMMUPermissions: Equatable, Sendable {
  public let read: Bool
  public let write: Bool
  public let execute: Bool
  public let user: Bool

  @_semantics("tarwin.context.any")
  public init?(read: Bool, write: Bool, execute: Bool = false, user: Bool = true) {
    guard read || execute, !write || read else { return nil }
    self.read = read
    self.write = write
    self.execute = execute
    self.user = user
  }

  @_semantics("tarwin.context.any")
  var bits: UInt64 {
    (read ? 2 : 0) | (write ? 4 : 0) | (execute ? 8 : 0)
      | (user ? 16 : 0) | 64 | (write ? 128 : 0)
  }
}

/// Encode one valid IOMMU first-stage PTE. NAPOT contiguity is a property of
/// repeated final-level entries and is not encoded by this ordinary leaf.
@_semantics("tarwin.context.any")
public func rvIOMMUPageLeaf(
  physical: UInt64,
  permissions: RvIOMMUPermissions,
  cachePolicy: MemoryCachePolicy = .writeBack,
  largePageLevel: RvLargePageLevel? = nil,
  capabilities: RvIOMMUCapabilities
) -> UInt64 {
  guard physical != 0, physical < UInt64(1) << capabilities.physicalAddressBits else { return 0 }
  if let largePageLevel {
    let alignment = UInt64(1) << (12 + UInt64(largePageLevel.rawValue) * 9)
    guard physical & (alignment - 1) == 0 else { return 0 }
  } else {
    guard physical & 4095 == 0 else { return 0 }
  }
  let pbmt: UInt64
  pbmt = rvCachePbmt(cachePolicy)
  guard pbmt == 0 || capabilities.supportsPageBasedMemoryTypes else { return 0 }
  return 1 | permissions.bits | ((physical >> 12) << 10) | (pbmt << 61)
}

@safe
private struct RvIOMMUPrivateRoot: ~Copyable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  let physicalRoot: UInt64
  let sv57: Bool
  private(set) var usedPages: Int

  // Invariant: The initializer bounded backing count so this sum cannot
  // exceed the physical-address limit it validated.
  @_semantics("tarwin.context.any")
  var tableReservation: Range<UInt64> {
    unsafe physicalRoot..<physicalRoot + UInt64(words.count) * 8
  }

  // Invariant: The guard proves an aligned non-empty whole number of pages;
  // binding and zeroing is exactly inside the backing. The caller vouches
  // the backing is pinned, exclusively owned and located at `physical`.
  @_semantics("tarwin.context.any")
  @unsafe init?(backing: UnsafeMutableRawBufferPointer, physical: UInt64, sv57: Bool) {
    guard let base = backing.baseAddress, UInt(bitPattern: base) & 7 == 0,
      backing.count >= 4096, backing.count & 4095 == 0,
      physical != 0, physical & 4095 == 0, physical < UInt64(1) << 56,
      UInt64(backing.count) <= (UInt64(1) << 56) - physical
    else { return nil }
    unsafe self.words = unsafe backing.bindMemory(to: UInt64.self)
    unsafe self.words.initialize(repeating: 0)
    self.physicalRoot = physical
    self.sv57 = sv57
    usedPages = 1
  }

  @_semantics("tarwin.context.any")
  private var topLevel: UInt8 { sv57 ? 4 : 3 }

  // Invariant: A child link carries V with R/W/X clear. The physical address
  // must be one of this root's own allocated pages after the root, which also
  // keeps device translation tables unreachable by device DMA mappings.
  @_semantics("tarwin.context.any")
  private func childIndex(_ entry: UInt64) -> UInt64? {
    guard entry & 0xff == 1, entry >> 61 == 0 else { return nil }
    let physical = (entry >> 10) << 12
    guard physical >= physicalRoot + 4096,
      physical < physicalRoot + UInt64(usedPages) * 4096,
      physical & 4095 == 0
    else { return nil }
    return (physical - physicalRoot) >> 12
  }

  // Invariant: `table` is zero or below `usedPages`; every walk index is
  // below 512 and `usedPages` is bounded by the backing, so cell access is in
  // range.
  @_semantics("tarwin.context.any")
  private func missingTablesForInsert(virtual: UInt64, targetLevel: UInt8) -> Int? {
    var table: UInt64 = 0
    var level = topLevel
    while level > targetLevel {
      let cell = Int(table) * 512 + Int(rvWalkIndex(virtual, levelFromLeaf: level, sv57: sv57))
      let value = unsafe words[cell]
      if value == 0 { return Int(level - targetLevel) }
      guard let child = childIndex(value), child > table else { return nil }
      table = child
      level -= 1
    }
    let entry = Int(table) * 512
      + Int(rvWalkIndex(virtual, levelFromLeaf: targetLevel, sv57: sv57))
    return unsafe words[entry] == 0 ? 0 : nil
  }

  // Invariant: `table` is zero, an existing validated child or a newly taken
  // page whose index is below the backing table capacity.
  @_semantics("tarwin.context.any")
  private mutating func ensureParentTable(virtual: UInt64, targetLevel: UInt8) -> UInt64? {
    var table: UInt64 = 0
    var level = topLevel
    while level > targetLevel {
      let cell = Int(table) * 512 + Int(rvWalkIndex(virtual, levelFromLeaf: level, sv57: sv57))
      let value = unsafe words[cell]
      if value != 0 {
        guard let child = childIndex(value), child > table else { return nil }
        table = child
      } else {
        guard unsafe usedPages < words.count / 512 else { return nil }
        table = UInt64(usedPages)
        usedPages += 1
        unsafe words[cell] = (((physicalRoot + table * 4096) >> 12) << 10) | 1
      }
      level -= 1
    }
    return table
  }

  // Invariant: `table` is the result of `ensureParentTable`; the entry index
  // is below 512, so the write is within the backing. Capacity and absence
  // were preflighted so failure before this point is non-mutating.
  @_semantics("tarwin.context.any")
  mutating func insert(virtual: UInt64, leaf: UInt64, targetLevel: UInt8) -> Bool {
    guard virtual & 4095 == 0, leaf != 0, targetLevel <= topLevel,
      virtual < (UInt64(1) << (sv57 ? 57 : 48))
    else { return false }
    let leafBytes = UInt64(1) << (12 + UInt64(targetLevel) * 9)
    let physical = ((leaf >> 10) << 12) & ~(leafBytes - 1)
    guard physical <= UInt64.max - (leafBytes - 1),
      !(physical..<physical + leafBytes).overlaps(tableReservation),
      let missing = missingTablesForInsert(virtual: virtual, targetLevel: targetLevel),
      unsafe missing <= words.count / 512 - usedPages,
      let table = ensureParentTable(virtual: virtual, targetLevel: targetLevel)
    else { return false }
    let entry = Int(table) * 512
      + Int(rvWalkIndex(virtual, levelFromLeaf: targetLevel, sv57: sv57))
    guard unsafe words[entry] == 0 else { return false }
    unsafe words[entry] = leaf
    return true
  }

  // Invariant: Every non-negative returned cell was produced by validated
  // tables below `usedPages`; the caller checks the sign before access.
  @_semantics("tarwin.context.any")
  func leafCell(_ virtual: UInt64) -> Int? {
    var table: UInt64 = 0
    var level = topLevel
    while level > 0 {
      let value = unsafe words[Int(table) * 512 + Int(rvWalkIndex(virtual, levelFromLeaf: level, sv57: sv57))]
      if value == 0 { return -1 }
      if value & 0xe != 0 {
        // A large leaf encountered before level zero terminates translation
        // at that level. Encode the level in a synthetic positive cell index;
        // this builder supports only valid paths it installed.
        return Int(table) * 512 + Int(rvWalkIndex(virtual, levelFromLeaf: level, sv57: sv57))
      }
      guard let child = childIndex(value), child > table else { return nil }
      table = child
      level -= 1
    }
    return Int(table) * 512 + Int(rvWalkIndex(virtual, levelFromLeaf: 0, sv57: sv57))
  }

  // Invariant: `leafCell` bounds every non-negative index; nil means missing
  // or corrupt, zero means absent.
  @_semantics("tarwin.context.any")
  func leafValue(_ virtual: UInt64) -> UInt64? {
    guard virtual & 4095 == 0, let cell = leafCell(virtual), cell >= 0 else { return nil }
    let value = unsafe words[cell]
    return value == 0 ? nil : value
  }

  // Invariant: `leafCell` bounds the index; clearing the one entry cannot
  // touch any other table or mapping.
  @_semantics("tarwin.context.any")
  mutating func removeLeaf(_ virtual: UInt64) -> UInt64? {
    guard virtual & 4095 == 0, let cell = leafCell(virtual), cell >= 0 else { return nil }
    let value = unsafe words[cell]
    guard value != 0, value & 0xe != 0 else { return nil }
    unsafe words[cell] = 0
    return value
  }
}

/// A private first-stage IOMMU translation domain. It is deliberately not a
/// hart page-table object: user privilege and A/D state are explicit stable
/// architectural state, global remains clear, device tables cannot map
/// themselves, and every removal is only a table edit. The caller
/// must perform IOTINVAL plus the correct IOFENCE ordering and device-ATC
/// invalidation before reusing frames, exactly as Tarwin §19.4 requires.
public struct RvIOMMUTranslation: ~Copyable {
  private var root: RvIOMMUPrivateRoot
  public let sv57: Bool

  @_semantics("tarwin.context.any")
  public var physicalRoot: UInt64 { root.physicalRoot }
  @_semantics("tarwin.context.any")
  public var usedPages: Int { root.usedPages }
  @_semantics("tarwin.context.any")
  public var firstStageMode: RvIOMMUFirstStageMode { sv57 ? .sv57 : .sv48 }

  /// Build in pinned caller-owned memory. `backing` must be an integral
  /// number of physical frames beginning at `physical`; frame zero is the
  /// root and remaining frames are allocated only as radix tables. The memory
  /// must never be mapped writable into a device domain.
  @_semantics("tarwin.context.any")
  public init?(backing: UnsafeMutableRawBufferPointer, physical: UInt64, sv57: Bool = false) {
    // Invariant: the caller pins and exclusively owns backing for the lifetime
    // of the translation object; the root stores no additional memory outside it.
    guard let root = unsafe RvIOMMUPrivateRoot(backing: backing, physical: physical, sv57: sv57)
    else { return nil }
    self.root = root
    self.sv57 = sv57
  }

  /// Insert one 4 KiB or architecturally aligned large translation. false is
  /// fail-closed and non-mutating for malformed addresses, occupied entries,
  /// corrupt paths, forbidden self-reachability or insufficient table memory.
  @_semantics("tarwin.context.any")
  public mutating func insert(
    iova: UInt64,
    physical: UInt64,
    permissions: RvIOMMUPermissions,
    cachePolicy: MemoryCachePolicy = .writeBack,
    largePageLevel: RvLargePageLevel? = nil,
    capabilities: RvIOMMUCapabilities
  ) -> Bool {
    let targetLevel = largePageLevel?.rawValue ?? 0
    guard targetLevel <= 2, targetLevel < (sv57 ? 4 : 3) else { return false }
    let leafBytes = UInt64(1) << (12 + UInt64(targetLevel) * 9)
    let leaf = rvIOMMUPageLeaf(
      physical: physical, permissions: permissions, cachePolicy: cachePolicy,
      largePageLevel: largePageLevel, capabilities: capabilities)
    guard iova & (leafBytes - 1) == 0, leaf != 0 else { return false }
    return root.insert(virtual: iova, leaf: leaf, targetLevel: targetLevel)
  }

  /// Read the architectural PTE for an exactly page-aligned IOVA. nil means
  /// no translation or a corrupt unpublished path; this is inspection, not
  /// permission to bypass translation.
  @_semantics("tarwin.context.any")
  public func translation(at iova: UInt64) -> UInt64? {
    root.leafValue(iova)
  }

  /// Remove exactly one translation and return its old PTE. This does not
  /// invalidate the IOATC or device ATC; Tarwin must finish that ordering
  /// protocol before the backing frames can be reused.
  @_semantics("tarwin.context.any")
  public mutating func remove(iova: UInt64) -> UInt64? {
    guard iova < (UInt64(1) << (sv57 ? 57 : 48)) else { return nil }
    return root.removeLeaf(iova)
  }
}
