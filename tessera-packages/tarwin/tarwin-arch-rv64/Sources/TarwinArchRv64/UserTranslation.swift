import KCore

/// Storage for an unpublished 4 KiB Sv48/Sv57 root. No large pages, no
/// replacement or live PTE edits. Never alias or activate a root in build.
@safe
private struct RvPrivateRoot: ~Copyable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  let physicalRoot: UInt64
  let sv57: Bool
  private(set) var usedPages: Int
  private(set) var importedUpperHalf = false

  // Invariant: Reads only the buffer's count, which the initializer bounded
  // so that the sum cannot exceed 2^56.
  @_semantics("tarwin.context.any")
  var tableReservation: Range<UInt64> {
    unsafe physicalRoot..<physicalRoot + UInt64(words.count) * 8
  }

  // Invariant: The guard proved a non-nil 8-byte-aligned base and a whole
  // number of 4 KiB pages, so binding the bytes to `UInt64` and zeroing them
  // stays inside the backing. The caller of this `@unsafe` initializer
  // vouches the backing is pinned, exclusively owned for this builder's
  // lifetime and at `physical`.
  @_semantics("tarwin.context.any")
  @unsafe init?(backing: UnsafeMutableRawBufferPointer, physical: UInt64, sv57: Bool) {
    guard let ptr = backing.baseAddress, UInt(bitPattern: ptr) & 7 == 0,
      backing.count >= 4096, backing.count & 4095 == 0,
      physical != 0, physical & 4095 == 0, physical < 1 << 56,
      UInt64(backing.count) <= (1 << 56) - physical
    else { return nil }
    unsafe self.words = unsafe backing.bindMemory(to: UInt64.self)
    unsafe self.words.initialize(repeating: 0)
    self.physicalRoot = physical
    self.sv57 = sv57
    self.usedPages = 1
  }

  @_semantics("tarwin.context.any")
  private var topLevel: UInt8 { sv57 ? 4 : 3 }

  // Intermediate entries are pointers: V set, R/W/X clear, PPN of the child.
  @_semantics("tarwin.context.any")
  private func childIndex(_ entry: UInt64) -> UInt64? {
    guard entry & 0xff == 1, entry >> 61 == 0 else { return nil }
    let pa = (entry >> 10) << 12
    guard pa >= physicalRoot + 4096, pa < physicalRoot + UInt64(usedPages) * 4096,
      pa & 4095 == 0
    else { return nil }
    return (pa - physicalRoot) >> 12
  }

  /// Count the table pages an insertion would allocate while validating the
  /// existing path. Once one link is absent every lower link is new and empty;
  /// otherwise the full walk proves the target slot empty. The preflight makes
  /// capacity failure non-mutating, including for a later smaller large-page
  /// insertion in a different subtree.
  // Invariant: `table` is 0 or a `childIndex` result, which is below
  // `usedPages`, and `usedPages` never exceeds `words.count / 512`; a walk
  // index is below 512, so every cell read is inside `words`.
  @_semantics("tarwin.context.any")
  private func missingTablesForInsert(virtual: UInt64, targetLevel: UInt8) -> Int? {
    guard targetLevel <= topLevel else { return nil }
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

  /// Allocate or follow the table chain down to the parent of `targetLevel`.
  /// Zero is the final 4 KiB level; one and two are the architectural 2 MiB
  /// and 1 GiB leaf levels. A non-pointer leaf above the target is corruption
  /// for this unpublished builder and rejects the insertion.
  // Invariant: `table` is 0, a `childIndex` result (below `usedPages`) or the
  // page just taken after checking `usedPages < words.count / 512`; a walk
  // index is below 512, so every cell read or written is inside `words`.
  @_semantics("tarwin.context.any")
  private mutating func ensureParentTable(virtual: UInt64, targetLevel: UInt8) -> UInt64? {
    guard targetLevel <= topLevel else { return nil }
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

  // Invariant: `table` comes from `ensureParentTable` and is below
  // `usedPages`, which never exceeds `words.count / 512`; a walk index is
  // below 512, so `entry` is inside `words`. The count read needs no bound.
  @_semantics("tarwin.context.any")
  mutating func insert(
    virtual: UInt64, physical: UInt64, leaf: UInt64, targetLevel: UInt8 = 0
  ) -> Bool {
    guard virtual & 4095 == 0, physical != 0, leaf != 0, targetLevel <= topLevel
    else { return false }
    let leafBytes = UInt64(1) << (12 + UInt64(targetLevel) * 9)
    guard physical <= UInt64.max - (leafBytes - 1),
      !(physical..<physical + leafBytes).overlaps(tableReservation),
      let missingTables = missingTablesForInsert(virtual: virtual, targetLevel: targetLevel),
      unsafe missingTables <= words.count / 512 - usedPages,
      let table = ensureParentTable(virtual: virtual, targetLevel: targetLevel)
    else { return false }
    let entry = Int(table) * 512
      + Int(rvWalkIndex(virtual, levelFromLeaf: targetLevel, sv57: sv57))
    guard unsafe words[entry] == 0 else { return false }
    unsafe words[entry] = leaf
    return true
  }

  /// Install one 64 KiB Svnapot translation as the architecturally required
  /// sixteen identical final-level PTEs. The 64 KiB-aligned virtual base makes
  /// the first PTE index sixteen-entry aligned, so the copies never cross a
  /// page-table page boundary.
  // Invariant: `first + 15 < words.count` is checked before either loop, and
  // both loops touch only `first...first + 15`. The count read needs no
  // bound.
  @_semantics("tarwin.context.any")
  mutating func insertNapot64KiB(virtual: UInt64, physical: UInt64, leaf: UInt64) -> Bool {
    guard virtual & 65535 == 0, physical != 0, leaf != 0,
      physical <= UInt64.max - 65535,
      !(physical..<physical + 65536).overlaps(tableReservation),
      let missingTables = missingTablesForInsert(virtual: virtual, targetLevel: 0),
      unsafe missingTables <= words.count / 512 - usedPages,
      let table = ensureParentTable(virtual: virtual, targetLevel: 0)
    else { return false }
    let first = Int(table) * 512 + Int(rvWalkIndex(virtual, levelFromLeaf: 0, sv57: sv57))
    guard first & 15 == 0, unsafe first + 15 < words.count else { return false }
    for offset in 0..<16 where unsafe words[first + offset] != 0 { return false }
    for offset in 0..<16 { unsafe words[first + offset] = leaf }
    return true
  }

  // nil = corrupt path, -1 = missing intermediate table.
  // Invariant: `table` is 0 or a `childIndex` result, which is below
  // `usedPages`, and `usedPages` never exceeds `words.count / 512`; a walk
  // index is below 512, so the cell read is inside `words`.
  @_semantics("tarwin.context.any")
  func leafCell(_ va: UInt64, targetLevel: UInt8 = 0) -> Int? {
    guard targetLevel <= topLevel else { return nil }
    var table: UInt64 = 0
    var level = topLevel
    while level > targetLevel {
      let link = unsafe words[Int(table) * 512 + Int(rvWalkIndex(va, levelFromLeaf: level, sv57: sv57))]
      if link == 0 { return -1 }
      guard let child = childIndex(link), child > table else { return nil }
      table = child
      level -= 1
    }
    return Int(table) * 512 + Int(rvWalkIndex(va, levelFromLeaf: targetLevel, sv57: sv57))
  }

  // Invariant: A non-negative `leafCell` result is `table * 512 + index` with
  // `table` below `usedPages` and `index` below 512, inside `words`.
  @_semantics("tarwin.context.any")
  func leafValue(_ va: UInt64, targetLevel: UInt8 = 0) -> UInt64? {
    guard va & 4095 == 0, let cell = leafCell(va, targetLevel: targetLevel), cell >= 0,
      unsafe words[cell] != 0
    else { return nil }
    return unsafe words[cell]
  }

  // Invariant: `index < 512` is checked, and the root table is the first 512
  // words of a backing the initializer proved to be at least one page.
  @_semantics("tarwin.context.any")
  func topLevelEntry(_ index: UInt16) -> UInt64? {
    guard index < 512 else { return nil }
    return unsafe words[Int(index)]
  }

  /// Copy the kernel half's top-level spine into a user root. In Sv48 and
  /// Sv57 the canonical upper half is exactly indices 256...511; lower-level
  /// kernel tables remain shared. Import is one-shot and the source must be a
  /// distinct root for the same translation mode.
  // Invariant: Indices 256...511 are in the root table, the first 512 words
  // of this root's and of the source's backing, each proved by its
  // initializer to be at least one page.
  @_semantics("tarwin.context.any")
  mutating func importUpperHalf(from source: borrowing RvPrivateRoot) -> Bool {
    guard source.physicalRoot != physicalRoot, source.sv57 == sv57 else { return false }
    var present = false
    for index in 256..<512 {
      if unsafe words[index] != 0 { return false }
      present = unsafe present || source.words[index] != 0
    }
    guard present else { return false }
    for index in 256..<512 { unsafe words[index] = unsafe source.words[index] }
    importedUpperHalf = true
    return true
  }
}

/// A process-private Sv48/Sv57 user root. The caller owns and pins the
/// backing frames and enforces rights. Consume the writer before exposing
/// the root in satp.
public struct RvUserTranslation: ~Copyable {
  private var root: RvPrivateRoot
  public let sv57: Bool
  @_semantics("tarwin.context.any")
  public var physicalRoot: UInt64 { root.physicalRoot }
  @_semantics("tarwin.context.any")
  public var usedPages: Int { root.usedPages }

  /// Finish only after the frozen kernel half has been imported. rv64 keeps
  /// one SATP root across the user/kernel boundary, so a root without the
  /// kernel upper half cannot enter the trap vector that handles its first
  /// exception, interrupt or syscall.
  @_semantics("tarwin.context.any")
  public consuming func finish() -> RvFinishedUserRoot? {
    guard usedPages > 1, root.importedUpperHalf else { return nil }
    return RvFinishedUserRoot(physical: physicalRoot, sv57: sv57)
  }

  // Invariant: Passes the caller's backing to the private root's `@unsafe`
  // initializer, which validates it; the caller of this `@unsafe` initializer
  // vouches the backing is pinned, exclusively owned for this builder's
  // lifetime and at `physical`.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    backing: UnsafeMutableRawBufferPointer, physical: UInt64, sv57: Bool = false
  ) {
    guard let root = unsafe RvPrivateRoot(backing: backing, physical: physical, sv57: sv57)
    else { return nil }
    self.root = root
    self.sv57 = sv57
  }

  @_semantics("tarwin.context.any")
  private func userVirtualValid(_ virtual: UInt64) -> Bool {
    userVirtualRangeValid(virtual, bytes: 4096)
  }

  @_semantics("tarwin.context.any")
  private func userVirtualRangeValid(_ virtual: UInt64, bytes: UInt64) -> Bool {
    let bits: UInt64 = sv57 ? 56 : 47
    let limit = UInt64(1) << bits
    return bytes != 0 && virtual >= UInt64(1) << 32 && virtual < limit
      && bytes <= limit - virtual
  }

  /// Insert one 4 KiB user leaf with the object cache policy encoded in PBMT.
  @_semantics("tarwin.context.any")
  public mutating func insertCached(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool, cachePolicy: MemoryCachePolicy
  ) -> Bool {
    guard userVirtualValid(virtual) else { return false }
    let leaf = rvUserPageCached(physical, write: write, execute: execute, cachePolicy: cachePolicy)
    guard leaf != 0 else { return false }
    return root.insert(virtual: virtual, physical: physical, leaf: leaf)
  }

  @_semantics("tarwin.context.any")
  public mutating func insert(virtual: UInt64, physical: UInt64, write: Bool, execute: Bool) -> Bool
  {
    insertCached(
      virtual: virtual, physical: physical, write: write, execute: execute, cachePolicy: .writeBack)
  }

  /// Insert one transparent 2 MiB or 1 GiB user leaf.  The target slot must
  /// be empty; the builder never silently replaces either base-page tables or
  /// an existing large leaf during memory-object split/merge policy.
  @_semantics("tarwin.context.any")
  public mutating func insertLargeCached(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool,
    cachePolicy: MemoryCachePolicy, level: RvLargePageLevel
  ) -> Bool {
    let size = level.bytes
    guard userVirtualRangeValid(virtual, bytes: size), virtual & (size - 1) == 0,
      physical & (size - 1) == 0
    else { return false }
    let leaf = rvUserLargePageCached(
      physical, write: write, execute: execute, cachePolicy: cachePolicy, level: level)
    guard leaf != 0 else { return false }
    return root.insert(
      virtual: virtual, physical: physical, leaf: leaf, targetLevel: level.rawValue)
  }

  /// Default PBMT=PMA form of insertLargeCached.
  @_semantics("tarwin.context.any")
  public mutating func insertLarge(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool, level: RvLargePageLevel
  ) -> Bool {
    insertLargeCached(
      virtual: virtual, physical: physical, write: write, execute: execute,
      cachePolicy: .writeBack, level: level)
  }

  /// Insert one 64 KiB Svnapot user translation, replicated across the
  /// sixteen architecturally covered final-level PTE slots. This is not a
  /// generic contiguous-hint batch: hardware treats the sixteen slots as one
  /// NAPOT translation and updates require the memory composition's
  /// break-before-make invalidation sequence.
  @_semantics("tarwin.context.any")
  public mutating func insertNapot64KiBCached(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool,
    cachePolicy: MemoryCachePolicy
  ) -> Bool {
    guard userVirtualRangeValid(virtual, bytes: 65536), virtual & 65535 == 0,
      physical & 65535 == 0
    else { return false }
    let leaf = rvUserNapot64KiBPageCached(
      physical, write: write, execute: execute, cachePolicy: cachePolicy)
    guard leaf != 0 else { return false }
    return root.insertNapot64KiB(virtual: virtual, physical: physical, leaf: leaf)
  }

  /// Default PBMT=PMA form of insertNapot64KiBCached.
  @_semantics("tarwin.context.any")
  public mutating func insertNapot64KiB(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool
  ) -> Bool {
    insertNapot64KiBCached(
      virtual: virtual, physical: physical, write: write, execute: execute,
      cachePolicy: .writeBack)
  }

  /// Read a 2 MiB or 1 GiB leaf through the walk for composition audit.  The
  /// entry must be a leaf (R set) rather than a table pointer; nil means
  /// absent, corrupt or not a large leaf.
  @_semantics("tarwin.context.any")
  public func largeLeaf(_ va: UInt64, level: RvLargePageLevel) -> UInt64? {
    guard let leaf = root.leafValue(va, targetLevel: level.rawValue), leaf & 2 != 0,
      leaf & (UInt64(1) << 63) == 0
    else { return nil }
    return leaf
  }

  /// Insert one 4 KiB user shadow-stack page.  This write-only encoding is
  /// deliberately unavailable through the ordinary insert interface so data
  /// mappings cannot accidentally become control-flow state or vice versa.
  @_semantics("tarwin.context.any")
  public mutating func insertShadow(virtual: UInt64, physical: UInt64) -> Bool {
    guard userVirtualValid(virtual) else { return false }
    let leaf = rvUserShadowStackPage(physical)
    guard leaf != 0 else { return false }
    return root.insert(virtual: virtual, physical: physical, leaf: leaf)
  }

  /// Read the published leaf back through the walk, for composition audit.
  @_semantics("tarwin.context.any")
  public func leaf(_ va: UInt64) -> UInt64? {
    root.leafValue(va)
  }

  /// Audit one root top-level entry. User construction writes indices
  /// 0...255; indices 256...511 arrive solely through `importKernelHalf`.
  @_semantics("tarwin.context.any")
  public func topLevelEntry(_ index: UInt16) -> UInt64? {
    root.topLevelEntry(index)
  }

  /// Import the frozen kernel template's upper-half top-level entries. rv64
  /// has one SATP root per active address space, so the lower-level kernel
  /// tables are shared by reference and must remain pinned and immutable until
  /// every imported root is retired. Import is one-shot.
  @_semantics("tarwin.context.any")
  public mutating func importKernelHalf(_ kernel: borrowing RvKernelTranslation) -> Bool {
    kernel.importUpperHalf(into: &root)
  }
}

/// The frozen upper-half kernel translation template imported into every user
/// root. Splitting construction this way keeps user-table backing private
/// while every process shares the kernel half required by rv64's single-SATP
/// address-space model.
public struct RvKernelTranslation: ~Copyable {
  private var root: RvPrivateRoot
  private var frozen = false
  public let sv57: Bool
  @_semantics("tarwin.context.any")
  public var physicalRoot: UInt64 { root.physicalRoot }
  @_semantics("tarwin.context.any")
  public var usedPages: Int { root.usedPages }
  @_semantics("tarwin.context.any")
  public var tableReservation: Range<UInt64> { root.tableReservation }
  @_semantics("tarwin.context.any")
  public var isFrozen: Bool { frozen }

  // Invariant: Passes the caller's backing to the private root's `@unsafe`
  // initializer, which validates it; the caller of this `@unsafe` initializer
  // vouches the backing is pinned, exclusively owned for this builder's
  // lifetime and at `physical`.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    backing: UnsafeMutableRawBufferPointer, physical: UInt64, sv57: Bool = false
  ) {
    guard let root = unsafe RvPrivateRoot(backing: backing, physical: physical, sv57: sv57)
    else { return nil }
    self.root = root
    self.sv57 = sv57
  }

  @_semantics("tarwin.context.any")
  private func kernelVirtualValid(_ virtual: UInt64) -> Bool {
    rvCanonicalKernelAddress(virtual, sv57: sv57)
  }

  @_semantics("tarwin.context.any")
  private func kernelVirtualRangeValid(_ virtual: UInt64, bytes: UInt64) -> Bool {
    bytes != 0 && kernelVirtualValid(virtual) && virtual <= UInt64.max - (bytes - 1)
  }

  /// Insert one kernel 4 KiB leaf. User is always clear, writable and
  /// executable are mutually exclusive, and A/D start in their published
  /// kernel state rather than as demand-accounting evidence.
  @_semantics("tarwin.context.any")
  public mutating func insertCached(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool,
    cachePolicy: MemoryCachePolicy, global: Bool = false
  ) -> Bool {
    guard !frozen, kernelVirtualValid(virtual) else { return false }
    let leaf = rvKernelPageCached(
      physical, write: write, execute: execute, cachePolicy: cachePolicy, global: global)
    guard leaf != 0 else { return false }
    return root.insert(virtual: virtual, physical: physical, leaf: leaf)
  }

  @_semantics("tarwin.context.any")
  public mutating func insert(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool, global: Bool = false
  ) -> Bool {
    insertCached(
      virtual: virtual, physical: physical, write: write, execute: execute,
      cachePolicy: .writeBack, global: global)
  }

  /// Insert one kernel 2 MiB or 1 GiB leaf with natural alignment and no
  /// implicit replacement. Svnapot is not used for kernel mappings: it is a
  /// final-level user large-page form in Tarwin's memory policy.
  @_semantics("tarwin.context.any")
  public mutating func insertLargeCached(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool,
    cachePolicy: MemoryCachePolicy, level: RvLargePageLevel, global: Bool = false
  ) -> Bool {
    let size = level.bytes
    guard !frozen, kernelVirtualRangeValid(virtual, bytes: size),
      virtual & (size - 1) == 0, physical & (size - 1) == 0
    else { return false }
    let leaf = rvKernelLargePageCached(
      physical, write: write, execute: execute, cachePolicy: cachePolicy,
      level: level, global: global)
    guard leaf != 0 else { return false }
    return root.insert(
      virtual: virtual, physical: physical, leaf: leaf, targetLevel: level.rawValue)
  }

  @_semantics("tarwin.context.any")
  public mutating func insertLarge(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool,
    level: RvLargePageLevel, global: Bool = false
  ) -> Bool {
    insertLargeCached(
      virtual: virtual, physical: physical, write: write, execute: execute,
      cachePolicy: .writeBack, level: level, global: global)
  }

  /// Insert one supervisor shadow-stack page. The Zicfiss write-only leaf is
  /// deliberately unavailable through ordinary kernel insertion: a data mapping
  /// must never become control-flow state, and a shadow page must never become
  /// writable or executable kernel data. The page is PBMT=PMA and non-global.
  @_semantics("tarwin.context.any")
  public mutating func insertShadow(virtual: UInt64, physical: UInt64) -> Bool {
    guard !frozen, kernelVirtualValid(virtual) else { return false }
    let leaf = rvSupervisorShadowStackPage(physical)
    guard leaf != 0 else { return false }
    return root.insert(virtual: virtual, physical: physical, leaf: leaf)
  }

  /// Insert one non-executable MMIO page with PBMT=IO. Device mappings are
  /// never global because hot-plug and remapping must not outlive their root.
  @_semantics("tarwin.context.any")
  public mutating func insertDevice(virtual: UInt64, physical: UInt64, write: Bool) -> Bool {
    insertCached(
      virtual: virtual, physical: physical, write: write, execute: false,
      cachePolicy: .device, global: false)
  }

  /// Freeze after all boot-time kernel mappings have been inserted. Frozen is
  /// irreversible and is required before import so address spaces cannot
  /// diverge by observing different template generations.
  @_semantics("tarwin.context.any")
  public mutating func freezeTemplate() -> Bool {
    guard !frozen, usedPages > 1 else { return false }
    frozen = true
    return true
  }

  @_semantics("tarwin.context.any")
  fileprivate func importUpperHalf(into userRoot: inout RvPrivateRoot) -> Bool {
    guard frozen else { return false }
    return userRoot.importUpperHalf(from: root)
  }

  /// Read a kernel leaf through the template walk for composition audit.
  @_semantics("tarwin.context.any")
  public func leaf(_ va: UInt64) -> UInt64? {
    guard kernelVirtualValid(va) else { return nil }
    return root.leafValue(va)
  }

  /// Read a kernel 2 MiB or 1 GiB leaf at its architectural parent level.
  /// The entry must be a leaf (R set) rather than a table pointer.
  @_semantics("tarwin.context.any")
  public func largeLeaf(_ va: UInt64, level: RvLargePageLevel) -> UInt64? {
    guard kernelVirtualValid(va), let leaf = root.leafValue(va, targetLevel: level.rawValue),
      leaf & 2 != 0, leaf & (UInt64(1) << 63) == 0
    else { return nil }
    return leaf
  }

  /// Audit one root top-level entry. Kernel construction writes only the
  /// canonical upper half, normally indices 256...511.
  @_semantics("tarwin.context.any")
  public func topLevelEntry(_ index: UInt16) -> UInt64? {
    root.topLevelEntry(index)
  }

  /// Consume the writer after freezing. The backing remains caller-pinned
  /// because user roots contain references to its lower-level tables.
  @_semantics("tarwin.context.any")
  public consuming func finish() -> RvFinishedKernelRoot? {
    guard frozen, usedPages > 1 else { return nil }
    return RvFinishedKernelRoot(physical: physicalRoot, sv57: sv57)
  }
}

/// Finished kernel-template facts. This is not independently sufficient for
/// process activation: process SATP roots are user roots that imported this
/// template's upper half.
public struct RvFinishedKernelRoot: ~Copyable {
  public let physical: UInt64
  public let sv57: Bool
  @_semantics("tarwin.context.any")
  fileprivate init(physical: UInt64, sv57: Bool) {
    self.physical = physical
    self.sv57 = sv57
  }
}

/// Finished descriptors, not a runnable process or an ASID allocation.
public struct RvFinishedUserRoot: ~Copyable {
  public let physical: UInt64
  public let sv57: Bool
  @_semantics("tarwin.context.any")
  fileprivate init(physical: UInt64, sv57: Bool) {
    self.physical = physical
    self.sv57 = sv57
  }

  /// Encode this root and one allocated ASID in satp's mode selected by the
  /// builder. ASID lifetime and the sfence.vma shootdown protocol belong to
  /// the memory composition; this is only the architectural descriptor.
  @_semantics("tarwin.context.any")
  public func satp(asid: UInt16) -> UInt64? {
    sv57
      ? Rv64Satp.sv57(rootPhysical: physical, asid: asid)
      : Rv64Satp.sv48(rootPhysical: physical, asid: asid)
  }
}
