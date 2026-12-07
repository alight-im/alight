import KCore

/// Storage for an unpublished Sv48/Sv57 root. No replacement or live PTE
/// edits. Never alias or activate a root in build.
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

  /// Count the table pages a run of `count` leaves at `targetLevel` from
  /// `virtual` would allocate, proving every destination entry free and
  /// charging each missing table once however many leaves of the run share
  /// it. nil when any destination entry is occupied or a path is not table
  /// pointers. Leaves are visited in ascending address order, so a missing
  /// table shared with the previous leaf is recognized by its address
  /// prefix.
  // Invariant: `table` is 0 or a `childIndex` result, which is below
  // `usedPages`, and `usedPages` never exceeds `words.count / 512`; a walk
  // index is below 512, so every cell read is inside `words`.
  @_semantics("tarwin.context.any")
  func missingTablesForRun(virtual: UInt64, count: UInt64, targetLevel: UInt8) -> Int? {
    guard targetLevel < topLevel, count != 0 else { return nil }
    let shift = 12 + UInt64(targetLevel) * 9
    var counted = InlineArray<5, UInt64>(repeating: UInt64.max)
    var missing = 0
    var index: UInt64 = 0
    while index < count {
      let va = virtual &+ index << shift
      var table: UInt64 = 0
      var level = topLevel
      var present = true
      while level > targetLevel {
        let cell = Int(table) * 512 + Int(rvWalkIndex(va, levelFromLeaf: level, sv57: sv57))
        let value = unsafe words[cell]
        if value == 0 { present = false; break }
        guard let child = childIndex(value), child > table else { return nil }
        table = child
        level -= 1
      }
      if present {
        let entry = Int(table) * 512
          + Int(rvWalkIndex(va, levelFromLeaf: targetLevel, sv57: sv57))
        guard unsafe words[entry] == 0 else { return nil }
      } else {
        // The link at `level` is absent: the tables of every level from
        // `level - 1` down to `targetLevel` are new, each named by the
        // address bits above its own span.
        var below = level
        while below > targetLevel {
          let prefix = va >> (12 + UInt64(below) * 9)
          if counted[Int(below)] != prefix {
            counted[Int(below)] = prefix
            missing += 1
          }
          below -= 1
        }
      }
      index += 1
    }
    return missing
  }

  // Invariant: Reads only the buffer's count; `usedPages` never exceeds
  // `words.count / 512`.
  @_semantics("tarwin.context.any")
  var freeTablePages: Int { unsafe words.count / 512 - usedPages }

  /// Allocate or follow the table chain down to the parent of `targetLevel`.
  /// Zero is the final 4 KiB level; nonzero levels are the architectural
  /// large-leaf levels. A non-pointer leaf above the target is corruption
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
  /// Machine-wide Svrsw60t59b evidence for this address-space builder. It is
  /// machine state rather than per-process policy: when false, even nominal
  /// clear software metadata cannot be published because nonzero bits 60:59
  /// would be malformed on any hart lacking the extension.
  public let extendedSoftwareBits: Bool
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
    backing: UnsafeMutableRawBufferPointer,
    physical: UInt64,
    sv57: Bool = false,
    extendedSoftwareBits: Bool = false
  ) {
    guard let root = unsafe RvPrivateRoot(backing: backing, physical: physical, sv57: sv57)
    else { return nil }
    self.root = root
    self.sv57 = sv57
    self.extendedSoftwareBits = extendedSoftwareBits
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

  /// Insert one ordinary 4 KiB user leaf carrying Svrsw60t59b metadata.
  /// Publication is separate from the permission encoder because metadata is
  /// an ownership payload rather than a permission. Machine-wide evidence is
  /// required even for a nominal clear value; without it the architecture has
  /// no metadata ownership contract to preserve.
  @_semantics("tarwin.context.any")
  public mutating func insertCachedWithExtendedMetadata(
    virtual: UInt64,
    physical: UInt64,
    write: Bool,
    execute: Bool,
    cachePolicy: MemoryCachePolicy,
    metadata: RvExtendedPTEMetadata
  ) -> Bool {
    guard extendedSoftwareBits, userVirtualValid(virtual) else { return false }
    let plain = rvUserPageCached(
      physical, write: write, execute: execute, cachePolicy: cachePolicy)
    guard plain != 0,
      let leaf = rvExtendedPTEMetadataWrite(
        metadata, into: plain, extendedSoftwareBits: true)
    else { return false }
    return root.insert(virtual: virtual, physical: physical, leaf: leaf)
  }

  /// Default physical-memory-attribute form of
  /// `insertCachedWithExtendedMetadata`.
  @_semantics("tarwin.context.any")
  public mutating func insertWithExtendedMetadata(
    virtual: UInt64,
    physical: UInt64,
    write: Bool,
    execute: Bool,
    metadata: RvExtendedPTEMetadata
  ) -> Bool {
    insertCachedWithExtendedMetadata(
      virtual: virtual,
      physical: physical,
      write: write,
      execute: execute,
      cachePolicy: .writeBack,
      metadata: metadata)
  }

  /// Insert one dirty-tracked writable 4 KiB user leaf. This is a distinct
  /// publication operation rather than a write/execute flag combination
  /// because the A/D publication state is memory-management ownership
  /// evidence, not a permission the ordinary encoder should synthesize by
  /// accident.
  @_semantics("tarwin.context.any")
  public mutating func insertDirtyTrackedCached(
    virtual: UInt64, physical: UInt64, cachePolicy: MemoryCachePolicy
  ) -> Bool {
    guard userVirtualValid(virtual) else { return false }
    let leaf = rvUserDirtyTrackedPageCached(physical, cachePolicy: cachePolicy, sv57: sv57)
    guard leaf != 0 else { return false }
    return root.insert(virtual: virtual, physical: physical, leaf: leaf)
  }

  /// Default physical-memory-attribute form of `insertDirtyTrackedCached`.
  @_semantics("tarwin.context.any")
  public mutating func insertDirtyTracked(virtual: UInt64, physical: UInt64) -> Bool {
    insertDirtyTrackedCached(virtual: virtual, physical: physical, cachePolicy: .writeBack)
  }

  /// Insert one dirty-tracked writable 4 KiB user leaf carrying
  /// Svrsw60t59b metadata. The low RSW marker remains Tarwin's first-write
  /// ownership evidence while bits 60:59 carry opaque composition metadata;
  /// both are preserved by the architectural A/D transitions.
  @_semantics("tarwin.context.any")
  public mutating func insertDirtyTrackedCachedWithExtendedMetadata(
    virtual: UInt64,
    physical: UInt64,
    cachePolicy: MemoryCachePolicy,
    metadata: RvExtendedPTEMetadata
  ) -> Bool {
    guard extendedSoftwareBits, userVirtualValid(virtual) else { return false }
    let plain = rvUserDirtyTrackedPageCached(
      physical, cachePolicy: cachePolicy, sv57: sv57)
    guard plain != 0,
      let leaf = rvExtendedPTEMetadataWrite(
        metadata, into: plain, extendedSoftwareBits: true)
    else { return false }
    return root.insert(virtual: virtual, physical: physical, leaf: leaf)
  }

  /// Default physical-memory-attribute form of
  /// `insertDirtyTrackedCachedWithExtendedMetadata`.
  @_semantics("tarwin.context.any")
  public mutating func insertDirtyTrackedWithExtendedMetadata(
    virtual: UInt64,
    physical: UInt64,
    metadata: RvExtendedPTEMetadata
  ) -> Bool {
    insertDirtyTrackedCachedWithExtendedMetadata(
      virtual: virtual, physical: physical, cachePolicy: .writeBack, metadata: metadata)
  }

  /// Insert one dirty-tracked writable large user leaf. The composition must
  /// retain `level` beside the published mapping: RISC-V leaf bits do not
  /// encode their depth, so dirty evidence cannot be rediscovered correctly
  /// from the entry after a split or merge.
  @_semantics("tarwin.context.any")
  public mutating func insertDirtyTrackedLargeCached(
    virtual: UInt64, physical: UInt64, cachePolicy: MemoryCachePolicy,
    level: RvLargePageLevel
  ) -> Bool {
    let size = level.bytes
    guard userVirtualRangeValid(virtual, bytes: size), virtual & (size - 1) == 0,
      physical & (size - 1) == 0
    else { return false }
    let leaf = rvUserDirtyTrackedLargePageCached(
      physical, cachePolicy: cachePolicy, level: level, sv57: sv57)
    guard leaf != 0 else { return false }
    return root.insert(
      virtual: virtual, physical: physical, leaf: leaf, targetLevel: level.rawValue)
  }

  /// Default physical-memory-attribute form of
  /// `insertDirtyTrackedLargeCached`.
  @_semantics("tarwin.context.any")
  public mutating func insertDirtyTrackedLarge(
    virtual: UInt64, physical: UInt64, level: RvLargePageLevel
  ) -> Bool {
    insertDirtyTrackedLargeCached(
      virtual: virtual, physical: physical, cachePolicy: .writeBack, level: level)
  }

  /// Insert one dirty-tracked writable Svnapot 64 KiB translation, replicated
  /// across all sixteen architectural PTE slots. The replication rule is
  /// unchanged from ordinary NAPOT publication; every copy carries the same
  /// initial A/D evidence because hardware may choose any copy for the first
  /// write.
  @_semantics("tarwin.context.any")
  public mutating func insertDirtyTrackedNapot64KiBCached(
    virtual: UInt64, physical: UInt64, cachePolicy: MemoryCachePolicy
  ) -> Bool {
    guard userVirtualRangeValid(virtual, bytes: 65536), virtual & 65535 == 0,
      physical & 65535 == 0
    else { return false }
    let leaf = rvUserDirtyTrackedNapot64KiBPageCached(
      physical, cachePolicy: cachePolicy, sv57: sv57)
    guard leaf != 0 else { return false }
    return root.insertNapot64KiB(virtual: virtual, physical: physical, leaf: leaf)
  }

  /// Default physical-memory-attribute form of
  /// `insertDirtyTrackedNapot64KiBCached`.
  @_semantics("tarwin.context.any")
  public mutating func insertDirtyTrackedNapot64KiB(
    virtual: UInt64, physical: UInt64
  ) -> Bool {
    insertDirtyTrackedNapot64KiBCached(
      virtual: virtual, physical: physical, cachePolicy: .writeBack)
  }

  /// Insert one transparent non-NAPOT large user leaf.  The target slot must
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

  /// Read a large leaf through the walk for composition audit.  The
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

  /// Insert one kernel non-NAPOT large leaf with natural alignment and no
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

  /// Map physical memory into the kernel direct map (Tarwin section 13.14):
  /// supervisor read-write, never executable, global, PBMT=PMA. The extent
  /// is mapped with 1 GiB leaves where both addresses are 1 GiB aligned with
  /// at least 1 GiB left, and with 2 MiB leaves elsewhere. `virtual`,
  /// `physical` and `byteCount` are multiples of 2 MiB. The physical extent
  /// is disjoint from this root's table reservation: the direct map never
  /// covers the tables that describe it. Insertion is all-or-nothing:
  /// alignment, bounds, occupancy of every destination entry and table
  /// capacity are proved before the first store, so a refusal leaves the
  /// root unchanged. It costs one store per leaf and one table page per
  /// 1 GiB of 2 MiB leaves or 512 GiB of 1 GiB leaves (decision AR-051).
  @_semantics("tarwin.context.any")
  public mutating func insertDirectMap(
    virtual: UInt64, physical: UInt64, byteCount: UInt64
  ) -> Bool {
    let small = RvLargePageLevel.page2MiB.bytes
    let large = RvLargePageLevel.page1GiB.bytes
    let limit = UInt64(1) << 56
    guard !frozen, byteCount != 0, (virtual | physical | byteCount) & (small - 1) == 0,
      kernelVirtualRangeValid(virtual, bytes: byteCount),
      physical < limit, byteCount <= limit - physical
    else { return false }
    let tables = root.tableReservation
    guard physical + byteCount <= tables.lowerBound || physical >= tables.upperBound
    else { return false }
    // Three runs: 2 MiB leaves up to the first 1 GiB boundary, 1 GiB leaves,
    // then 2 MiB leaves for what is left.
    var headBytes = byteCount
    var middleBytes: UInt64 = 0
    if (virtual ^ physical) & (large - 1) == 0 {
      let toBoundary = (large - physical & (large - 1)) & (large - 1)
      if toBoundary <= byteCount, byteCount - toBoundary >= large {
        headBytes = toBoundary
        middleBytes = (byteCount - toBoundary) & ~(large - 1)
      }
    }
    let tailBytes = byteCount - headBytes - middleBytes
    let middleVirtual = virtual &+ headBytes
    let tailVirtual = middleVirtual &+ middleBytes
    var missing = 0
    if headBytes != 0 {
      guard let count = root.missingTablesForRun(
        virtual: virtual, count: headBytes >> 21, targetLevel: 1)
      else { return false }
      missing += count
    }
    if middleBytes != 0 {
      guard let count = root.missingTablesForRun(
        virtual: middleVirtual, count: middleBytes >> 30, targetLevel: 2)
      else { return false }
      missing += count
    }
    if tailBytes != 0 {
      guard let count = root.missingTablesForRun(
        virtual: tailVirtual, count: tailBytes >> 21, targetLevel: 1)
      else { return false }
      missing += count
    }
    // The three runs lie in different 1 GiB slots, so the only table two of
    // them can both lack is one above the 1 GiB level; counting it twice can
    // only overstate the need.
    guard missing <= root.freeTablePages else { return false }
    var offset: UInt64 = 0
    while offset < byteCount {
      let inMiddle = offset >= headBytes && offset < headBytes + middleBytes
      let level: RvLargePageLevel = inMiddle ? .page1GiB : .page2MiB
      let leaf = rvKernelLargePageCached(
        physical + offset, write: true, execute: false, cachePolicy: .writeBack,
        level: level, global: true)
      // The preflight proved every entry free and every table affordable.
      guard leaf != 0,
        root.insert(
          virtual: virtual &+ offset, physical: physical + offset, leaf: leaf,
          targetLevel: level.rawValue)
      else { return false }
      offset += level.bytes
    }
    return true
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

  /// Read a kernel large leaf at its architectural parent level.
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

/// The root in force only while `enterRv64KernelTranslation` moves the boot
/// hart from satp = 0 (Tarwin section 6.6) to the kernel's own tables. Its
/// lower half maps the pages holding the entry trampoline at their physical
/// addresses, supervisor read-execute and not global, and nothing else; its
/// upper half is the frozen kernel template's. The instruction after the
/// satp write is therefore fetched through this root at the address it
/// already had, and the trampoline can jump to the kernel's upper-half
/// address. `retireRv64TransitionRoot` then installs the kernel root, which
/// has no identity translation (decision AR-051).
public struct RvTransitionTranslation: ~Copyable {
  private var root: RvPrivateRoot
  public let sv57: Bool
  @_semantics("tarwin.context.any")
  public var physicalRoot: UInt64 { root.physicalRoot }
  @_semantics("tarwin.context.any")
  public var usedPages: Int { root.usedPages }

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
  private func identityLeaf(_ physical: UInt64) -> UInt64 {
    // The lower half ends where the kernel half's mask begins.
    guard physical != 0, physical <= ~rvKernelHalfBase(sv57: sv57) else { return 0 }
    return rvKernelPage(physical, write: false, execute: true, global: false)
  }

  /// Map one 4 KiB page of trampoline code at its own physical address.
  @_semantics("tarwin.context.any")
  public mutating func insertIdentityCode(physical: UInt64) -> Bool {
    let leaf = identityLeaf(physical)
    guard leaf != 0 else { return false }
    return root.insert(virtual: physical, physical: physical, leaf: leaf)
  }

  @_semantics("tarwin.context.any")
  public func mapsIdentityCode(_ physical: UInt64) -> Bool {
    let leaf = identityLeaf(physical)
    return leaf != 0 && root.leafValue(physical) == leaf
  }

  /// Share the frozen kernel template's upper half. One-shot.
  @_semantics("tarwin.context.any")
  public mutating func importKernelHalf(_ kernel: borrowing RvKernelTranslation) -> Bool {
    kernel.importUpperHalf(into: &root)
  }

  @_semantics("tarwin.context.any")
  public func topLevelEntry(_ index: UInt16) -> UInt64? { root.topLevelEntry(index) }

  /// A transition root is finished once it has both the trampoline and the
  /// kernel half; anything less cannot carry the switch.
  @_semantics("tarwin.context.any")
  public consuming func finish() -> RvFinishedTransitionRoot? {
    guard usedPages > 1, root.importedUpperHalf else { return nil }
    return RvFinishedTransitionRoot(physical: physicalRoot, sv57: sv57)
  }
}

public struct RvFinishedTransitionRoot: ~Copyable {
  public let physical: UInt64
  public let sv57: Bool
  @_semantics("tarwin.context.any")
  fileprivate init(physical: UInt64, sv57: Bool) {
    self.physical = physical
    self.sv57 = sv57
  }
}

/// satp for a root that holds only kernel-half translations plus, for the
/// transition root, the trampoline: ASID 0, the mode the tables were built
/// for.
@_semantics("tarwin.context.any")
public func rvKernelSatp(rootPhysical: UInt64, sv57: Bool) -> UInt64? {
  sv57
    ? Rv64Satp.sv57(rootPhysical: rootPhysical, asid: 0)
    : Rv64Satp.sv48(rootPhysical: rootPhysical, asid: 0)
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
  /// builder. ASIDs are assigned, and the fence a switch owes decided, by
  /// `switchRv64UserRoot` in `AddressSpaceID.swift`.
  @_semantics("tarwin.context.any")
  public func satp(asid: UInt16) -> UInt64? {
    sv57
      ? Rv64Satp.sv57(rootPhysical: physical, asid: asid)
      : Rv64Satp.sv48(rootPhysical: physical, asid: asid)
  }
}
