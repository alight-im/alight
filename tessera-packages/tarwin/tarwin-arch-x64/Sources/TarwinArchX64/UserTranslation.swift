import KCore

/// Storage for an unpublished 4 KiB x64 root. No large pages, no replacement
/// or live PTE edits. Never alias or activate a root in build. Table pages
/// are consumed linearly out of the caller-owned contiguous backing exactly
/// like the arm64 root builder.
@safe
private struct X64PrivateRoot: ~Copyable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  let physicalRoot: UInt64
  let la57: Bool
  let tableFlags: UInt64
  let tableEncryptionBit: UInt64
  private(set) var usedPages: Int
  private(set) var importedUpperHalf = false

  // Invariant: Reads only the buffer's count, which the initializer bounded
  // inside the effective data physical-address width.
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
  @unsafe init?(
    backing: UnsafeMutableRawBufferPointer, physical: UInt64, paBits: UInt8, la57: Bool,
    tableFlags: UInt64, encryption: X64MemoryEncryptionEncoding? = nil
  ) {
    guard let dataWidth = x64MemoryEncryptionDataWidth(paBits: paBits, encryption: encryption),
      let encryptionBit = x64MemoryEncryptionLeafBit(paBits: paBits, encryption: encryption)
    else { return nil }
    let physicalLimit = UInt64(1) << UInt64(dataWidth)
    guard let ptr = backing.baseAddress, UInt(bitPattern: ptr) & 7 == 0,
      backing.count >= 4096, backing.count & 4095 == 0,
      physical != 0, physical & 4095 == 0, physical < physicalLimit,
      UInt64(backing.count) <= physicalLimit - physical,
      tableFlags == 3 || tableFlags == 7
    else { return nil }
    unsafe self.words = unsafe backing.bindMemory(to: UInt64.self)
    unsafe self.words.initialize(repeating: 0)
    self.physicalRoot = physical
    self.la57 = la57
    self.tableFlags = tableFlags
    tableEncryptionBit = encryptionBit
    self.usedPages = 1
  }

  @_semantics("tarwin.context.any")
  private var topLevel: UInt8 { la57 ? 4 : 3 }

  /// The architectural root value loaded into CR3. With encrypted table
  /// memory AMD uses the same C-bit position there; the backing's data
  /// physical address remains `physicalRoot` and never contains that bit.
  @_semantics("tarwin.context.any")
  var publishedRoot: UInt64 { physicalRoot | tableEncryptionBit }

  @_semantics("tarwin.context.any")
  private func childIndex(_ descriptor: UInt64) -> UInt64? {
    let entryBits = tableFlags | tableEncryptionBit
    guard descriptor & 4095 == tableFlags, descriptor & tableEncryptionBit == tableEncryptionBit,
      descriptor >= physicalRoot + entryBits
    else { return nil }
    let child = (descriptor - entryBits - physicalRoot) >> 12
    guard child < UInt64(usedPages) else { return nil }
    return child
  }

  /// Count the table pages an insertion would allocate, validating the whole
  /// existing path first.  Once one link is absent every lower link is new
  /// and empty; otherwise a full walk can also prove the target slot empty.
  /// This preflight is what makes an insertion failure non-mutating.
  // Invariant: `table` is 0 or a `childIndex` result, which is below
  // `usedPages`, and `usedPages` never exceeds `words.count / 512`; a walk
  // index is below 512, so every cell read is inside `words`.
  @_semantics("tarwin.context.any")
  private func missingTablesForInsert(virtual: UInt64, targetLevel: UInt8) -> Int? {
    guard targetLevel <= topLevel else { return nil }
    var table: UInt64 = 0
    var level = topLevel
    while level > targetLevel {
      let cell = Int(table) * 512 + Int(x64WalkIndex(virtual, levelFromLeaf: level, la57: la57))
      let value = unsafe words[cell]
      if value == 0 { return Int(level - targetLevel) }
      guard let child = childIndex(value), child > table else { return nil }
      table = child
      level -= 1
    }
    let entry = Int(table) * 512
      + Int(x64WalkIndex(virtual, levelFromLeaf: targetLevel, la57: la57))
    return unsafe words[entry] == 0 ? 0 : nil
  }

  /// Insert a leaf at `targetLevel`: zero for a 4 KiB PTE, one for a 2 MiB
  /// PD leaf or two for a 1 GiB PDPT leaf. Levels above the target must be
  /// table pointers; an existing leaf or table at the target rejects the
  /// insert, so publication never silently splits or replaces a mapping.
  /// Capacity and occupancy are proved before the first write: a false result
  /// leaves both the tables and the backing-page watermark unchanged.
  // Invariant: `table` is 0, a `childIndex` result (below `usedPages`) or the
  // page just taken after checking `usedPages < words.count / 512`; a walk
  // index is below 512, so every cell read or written is inside `words`.
  @_semantics("tarwin.context.any")
  mutating func insert(virtual: UInt64, physical: UInt64, leaf: UInt64, targetLevel: UInt8 = 0) -> Bool {
    guard virtual & 4095 == 0, physical != 0, leaf != 0, targetLevel <= topLevel
    else { return false }
    let leafBytes = UInt64(1) << (12 + UInt64(targetLevel) * 9)
    guard physical <= UInt64.max - (leafBytes - 1),
      !(physical..<physical + leafBytes).overlaps(tableReservation),
      let missingTables = missingTablesForInsert(virtual: virtual, targetLevel: targetLevel),
      unsafe missingTables <= words.count / 512 - usedPages
    else { return false }
    var table: UInt64 = 0
    var level = topLevel
    while level > targetLevel {
      let cell = Int(table) * 512 + Int(x64WalkIndex(virtual, levelFromLeaf: level, la57: la57))
      let value = unsafe words[cell]
      if value != 0 {
        guard let child = childIndex(value), child > table else { return false }
        table = child
      } else {
        guard unsafe usedPages < words.count / 512 else { return false }
        table = UInt64(usedPages)
        usedPages += 1
        unsafe words[cell] = physicalRoot + table * 4096 + tableFlags + tableEncryptionBit
      }
      level -= 1
    }
    let entry = Int(table) * 512
      + Int(x64WalkIndex(virtual, levelFromLeaf: targetLevel, la57: la57))
    guard unsafe words[entry] == 0 else { return false }
    unsafe words[entry] = leaf
    return true
  }

  /// Table pages a run of leaves at `targetLevel` would allocate, counting
  /// each missing table once however many leaves of the run share it. nil
  /// when any destination entry is occupied or a path is not table pointers.
  /// Leaves are visited in ascending address order, so a missing table
  /// shared with the previous leaf is recognized by its address prefix.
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
        let cell = Int(table) * 512 + Int(x64WalkIndex(va, levelFromLeaf: level, la57: la57))
        let value = unsafe words[cell]
        if value == 0 { present = false; break }
        guard let child = childIndex(value), child > table else { return nil }
        table = child
        level -= 1
      }
      if present {
        let entry = Int(table) * 512
          + Int(x64WalkIndex(va, levelFromLeaf: targetLevel, la57: la57))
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
      let link = unsafe words[Int(table) * 512 + Int(x64WalkIndex(va, levelFromLeaf: level, la57: la57))]
      if link == 0 { return -1 }
      guard let child = childIndex(link), child > table else { return nil }
      table = child
      level -= 1
    }
    return Int(table) * 512 + Int(x64WalkIndex(va, levelFromLeaf: targetLevel, la57: la57))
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

  /// Copy the kernel half's top-level spine into a user root. Indices 256...511
  /// are exactly the canonical upper half in both four- and five-level x64
  /// paging. The lower-level kernel tables stay shared; this root must not
  /// already carry any upper-half entries, and the source must be a distinct
  /// kernel-flagged template for the same paging mode.
  // Invariant: Indices 256...511 are in the root table, the first 512 words
  // of this root's and of the source's backing, each proved by its
  // initializer to be at least one page.
  @_semantics("tarwin.context.any")
  mutating func importUpperHalf(
    from source: borrowing X64PrivateRoot, transition: Bool = false
  ) -> Bool {
    guard source.physicalRoot != physicalRoot, source.la57 == la57,
      tableFlags == (transition ? 3 : 7), source.tableFlags == 3
    else { return false }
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

/// A process-private x64 user root for four- or five-level paging. The caller
/// owns and pins the backing frames and enforces rights, including aliases in
/// other mappings. Consume the writer before exposing the root in CR3.
public struct X64UserTranslation: ~Copyable {
  private var root: X64PrivateRoot
  public let la57: Bool
  public let paBits: UInt8
  @_semantics("tarwin.context.any")
  public var physicalRoot: UInt64 { root.publishedRoot }
  @_semantics("tarwin.context.any")
  public var usedPages: Int { root.usedPages }

  /// Finish only after the frozen kernel half has been imported. x64 keeps
  /// one CR3 across the user/kernel boundary, so a root without the kernel
  /// upper half would fault the first exception or syscall entry before any
  /// dispatcher could run.
  @_semantics("tarwin.context.any")
  public consuming func finish() -> X64FinishedUserRoot? {
    guard usedPages > 1, root.importedUpperHalf else { return nil }
    return X64FinishedUserRoot(physical: physicalRoot, la57: la57, paBits: paBits)
  }

  // Invariant: Passes the caller's backing to the private root's `@unsafe`
  // initializer, which validates it; the caller of this `@unsafe` initializer
  // vouches the backing is pinned, exclusively owned for this builder's
  // lifetime and at `physical`. `tableEncryption` describes only this
  // backing's page-table memory; leaf mappings choose encryption separately.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    backing: UnsafeMutableRawBufferPointer, physical: UInt64, paBits: UInt8, la57: Bool = false,
    tableEncryption: X64MemoryEncryptionEncoding? = nil
  ) {
    guard paBits >= 32, paBits <= 52,
      let root = unsafe X64PrivateRoot(
        backing: backing, physical: physical, paBits: paBits, la57: la57, tableFlags: 7,
        encryption: tableEncryption)
    else { return nil }
    self.root = root
    self.la57 = la57
    self.paBits = paBits
  }

  @_semantics("tarwin.context.any")
  private func userVirtualValid(_ virtual: UInt64) -> Bool {
    userVirtualRangeValid(virtual, bytes: 4096)
  }

  @_semantics("tarwin.context.any")
  private func userVirtualRangeValid(_ virtual: UInt64, bytes: UInt64) -> Bool {
    let bits: UInt64 = la57 ? 56 : 47
    let limit = UInt64(1) << bits
    return bytes != 0 && virtual >= UInt64(1) << 32 && virtual < limit
      && bytes <= limit - virtual
  }

  /// Insert one 4 KiB user leaf with the object cache policy encoded through
  /// the PAT index. The policy comes from the fault resolution, never from a
  /// mapping-time snapshot.
  @_semantics("tarwin.context.any")
  public mutating func insertCached(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool, cachePolicy: MemoryCachePolicy,
    protectionKey: UInt8 = 0, encryption: X64MemoryEncryptionEncoding? = nil
  ) -> Bool {
    guard userVirtualValid(virtual) else { return false }
    let leaf = x64UserPageCached(
      physical, paBits: paBits, write: write, execute: execute, cachePolicy: cachePolicy,
      protectionKey: protectionKey, encryption: encryption)
    guard leaf != 0 else { return false }
    return root.insert(virtual: virtual, physical: physical, leaf: leaf)
  }

  @_semantics("tarwin.context.any")
  public mutating func insert(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool, protectionKey: UInt8 = 0,
    encryption: X64MemoryEncryptionEncoding? = nil
  ) -> Bool {
    insertCached(
      virtual: virtual, physical: physical, write: write, execute: execute, cachePolicy: .writeBack,
      protectionKey: protectionKey, encryption: encryption)
  }

  /// Insert one transparent 2 MiB or 1 GiB user leaf.  The virtual and
  /// physical bases must both carry the large-page alignment; a base-page
  /// mapping, table or large leaf anywhere in the target slot rejects the
  /// insertion rather than being replaced underneath the memory object's
  /// ownership protocol.
  @_semantics("tarwin.context.any")
  public mutating func insertLargeCached(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool,
    cachePolicy: MemoryCachePolicy, level: X64LargePageLevel, protectionKey: UInt8 = 0,
    encryption: X64MemoryEncryptionEncoding? = nil
  ) -> Bool {
    let size = level.bytes
    guard userVirtualRangeValid(virtual, bytes: size), virtual & (size - 1) == 0,
      physical & (size - 1) == 0
    else { return false }
    let leaf = x64UserLargePageCached(
      physical, paBits: paBits, write: write, execute: execute, cachePolicy: cachePolicy,
      level: level, protectionKey: protectionKey, encryption: encryption)
    guard leaf != 0 else { return false }
    return root.insert(
      virtual: virtual, physical: physical, leaf: leaf, targetLevel: level.rawValue)
  }

  /// Default write-back form of insertLargeCached.
  @_semantics("tarwin.context.any")
  public mutating func insertLarge(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool, level: X64LargePageLevel,
    protectionKey: UInt8 = 0, encryption: X64MemoryEncryptionEncoding? = nil
  ) -> Bool {
    insertLargeCached(
      virtual: virtual, physical: physical, write: write, execute: execute,
      cachePolicy: .writeBack, level: level, protectionKey: protectionKey, encryption: encryption)
  }

  /// Read a 2 MiB or 1 GiB leaf through the walk for composition audit.  An
  /// address anywhere in the large page names the same architectural parent
  /// slot. nil means absent, corrupt or not a large leaf.
  @_semantics("tarwin.context.any")
  public func largeLeaf(_ va: UInt64, level: X64LargePageLevel) -> UInt64? {
    guard let leaf = root.leafValue(va, targetLevel: level.rawValue), leaf & (1 << 7) != 0
    else { return nil }
    return leaf
  }

  /// Insert one 4 KiB user shadow-stack page.  This encoding is deliberately
  /// separate from ordinary read-only data: CET recognizes Write=0/Dirty=1
  /// as shadow-stack memory, so no caller can accidentally produce it through
  /// the ordinary insert interface.
  @_semantics("tarwin.context.any")
  public mutating func insertShadow(
    virtual: UInt64, physical: UInt64, encryption: X64MemoryEncryptionEncoding? = nil
  ) -> Bool {
    guard userVirtualValid(virtual) else { return false }
    let leaf = x64UserShadowStackPage(physical, paBits: paBits, encryption: encryption)
    guard leaf != 0 else { return false }
    return root.insert(virtual: virtual, physical: physical, leaf: leaf)
  }

  /// Read the published leaf back through the walk, for composition audit.
  /// nil when the address is unmapped or the path is corrupt.
  @_semantics("tarwin.context.any")
  public func leaf(_ va: UInt64) -> UInt64? {
    root.leafValue(va)
  }

  /// Audit one root top-level entry. User construction writes only indices
  /// 0...255; indices 256...511 arrive solely through `importKernelHalf`.
  @_semantics("tarwin.context.any")
  public func topLevelEntry(_ index: UInt16) -> UInt64? {
    root.topLevelEntry(index)
  }

  /// Import the frozen kernel template's upper-half top-level entries. The
  /// lower-level kernel tables are shared by reference, exactly as x64's
  /// single-CR3 address-space model requires; the template and every table in
  /// its backing must remain pinned and immutable until all imported roots are
  /// retired. Import is one-shot so a later template cannot be mixed into this
  /// address space.
  @_semantics("tarwin.context.any")
  public mutating func importKernelHalf(_ kernel: borrowing X64KernelTranslation) -> Bool {
    kernel.importUpperHalf(into: &root)
  }
}

/// The frozen upper-half kernel translation template imported into every user
/// root. x64 has one architectural root per active address space rather than
/// separate user/kernel roots, so kernel construction is deliberately split
/// into a shareable template and a one-shot copy of top-level entries.
public struct X64KernelTranslation: ~Copyable {
  private var root: X64PrivateRoot
  private var frozen = false
  public let la57: Bool
  public let paBits: UInt8
  @_semantics("tarwin.context.any")
  public var physicalRoot: UInt64 { root.publishedRoot }
  @_semantics("tarwin.context.any")
  public var usedPages: Int { root.usedPages }
  @_semantics("tarwin.context.any")
  public var tableReservation: Range<UInt64> { root.tableReservation }
  @_semantics("tarwin.context.any")
  public var isFrozen: Bool { frozen }

  // Invariant: Passes the caller's backing to the private root's `@unsafe`
  // initializer, which validates it; the caller of this `@unsafe` initializer
  // vouches the backing is pinned, exclusively owned for this builder's
  // lifetime and at `physical`. `tableEncryption` is exact AMD evidence when
  // the table backing itself is encrypted memory; it is not inferred from the
  // encryption of any leaf inserted later.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    backing: UnsafeMutableRawBufferPointer, physical: UInt64, paBits: UInt8, la57: Bool = false,
    tableEncryption: X64MemoryEncryptionEncoding? = nil
  ) {
    guard paBits >= 32, paBits <= 52,
      let root = unsafe X64PrivateRoot(
        backing: backing, physical: physical, paBits: paBits, la57: la57, tableFlags: 3,
        encryption: tableEncryption)
    else { return nil }
    self.root = root
    self.la57 = la57
    self.paBits = paBits
  }

  @_semantics("tarwin.context.any")
  private func kernelVirtualValid(_ virtual: UInt64) -> Bool {
    x64CanonicalKernelAddress(virtual, la57: la57)
  }

  @_semantics("tarwin.context.any")
  private func kernelVirtualRangeValid(_ virtual: UInt64, bytes: UInt64) -> Bool {
    bytes != 0 && kernelVirtualValid(virtual) && virtual <= UInt64.max - (bytes - 1)
  }

  /// Insert one kernel 4 KiB leaf. Kernel User is always clear; writable and
  /// executable remain mutually exclusive. `global` must be reserved for
  /// translations identical on every CPU, never per-CPU windows.
  @_semantics("tarwin.context.any")
  public mutating func insertCached(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool,
    cachePolicy: MemoryCachePolicy, global: Bool = false,
    encryption: X64MemoryEncryptionEncoding? = nil
  ) -> Bool {
    guard !frozen, kernelVirtualValid(virtual) else { return false }
    let leaf = x64KernelPageCached(
      physical, paBits: paBits, write: write, execute: execute,
      cachePolicy: cachePolicy, global: global, encryption: encryption)
    guard leaf != 0 else { return false }
    return root.insert(virtual: virtual, physical: physical, leaf: leaf)
  }

  @_semantics("tarwin.context.any")
  public mutating func insert(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool, global: Bool = false,
    encryption: X64MemoryEncryptionEncoding? = nil
  ) -> Bool {
    insertCached(
      virtual: virtual, physical: physical, write: write, execute: execute,
      cachePolicy: .writeBack, global: global, encryption: encryption)
  }

  /// Insert one transparent kernel 2 MiB or 1 GiB leaf. The same W^X,
  /// physical-width, natural-alignment and no-replacement rules as user large
  /// pages apply; kernel User is clear.
  @_semantics("tarwin.context.any")
  public mutating func insertLargeCached(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool,
    cachePolicy: MemoryCachePolicy, level: X64LargePageLevel, global: Bool = false,
    encryption: X64MemoryEncryptionEncoding? = nil
  ) -> Bool {
    let size = level.bytes
    guard !frozen, kernelVirtualRangeValid(virtual, bytes: size),
      virtual & (size - 1) == 0, physical & (size - 1) == 0
    else { return false }
    let leaf = x64KernelLargePageCached(
      physical, paBits: paBits, write: write, execute: execute,
      cachePolicy: cachePolicy, level: level, global: global, encryption: encryption)
    guard leaf != 0 else { return false }
    return root.insert(
      virtual: virtual, physical: physical, leaf: leaf, targetLevel: level.rawValue)
  }

  @_semantics("tarwin.context.any")
  public mutating func insertLarge(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool,
    level: X64LargePageLevel, global: Bool = false,
    encryption: X64MemoryEncryptionEncoding? = nil
  ) -> Bool {
    insertLargeCached(
      virtual: virtual, physical: physical, write: write, execute: execute,
      cachePolicy: .writeBack, level: level, global: global, encryption: encryption)
  }

  /// Insert the direct map of one physical extent (Tarwin section 13.14,
  /// decision AX-047): supervisor read-write, never executable, global,
  /// write-back. The extent is mapped with 1 GiB leaves where `gigabytePages`
  /// (CPUID.80000001H:EDX bit 26) allows and both addresses are 1 GiB
  /// aligned with at least 1 GiB left, and with 2 MiB leaves elsewhere.
  /// `virtual`, `physical` and `byteCount` are multiples of 2 MiB, and
  /// `virtual` and `physical` are congruent modulo 1 GiB when 1 GiB leaves
  /// are to be used at all. The physical extent is disjoint from this root's
  /// table reservation: the direct map never covers the tables that describe
  /// it. Insertion is all-or-nothing: alignment, bounds, occupancy of every
  /// destination entry and table capacity are proved before the first store,
  /// so a refusal leaves the root unchanged. It costs one store per leaf and
  /// one table page per 1 GiB of 2 MiB leaves or 512 GiB of 1 GiB leaves.
  @_semantics("tarwin.context.any")
  public mutating func insertDirectMap(
    virtual: UInt64, physical: UInt64, byteCount: UInt64, gigabytePages: Bool,
    encryption: X64MemoryEncryptionEncoding? = nil
  ) -> Bool {
    let small = X64LargePageLevel.page2MiB.bytes
    let large = X64LargePageLevel.page1GiB.bytes
    guard let dataWidth = x64MemoryEncryptionDataWidth(paBits: paBits, encryption: encryption)
    else { return false }
    let limit = UInt64(1) << UInt64(dataWidth)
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
    if gigabytePages, (virtual ^ physical) & (large - 1) == 0 {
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
      let level: X64LargePageLevel = inMiddle ? .page1GiB : .page2MiB
      let leaf = x64KernelLargePageCached(
        physical + offset, paBits: paBits, write: true, execute: false,
        cachePolicy: .writeBack, level: level, global: true, encryption: encryption)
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

  /// Insert one supervisor shadow-stack page. The encoding is separate from
  /// ordinary read-only data because CET recognizes Write=0/Dirty=1 as shadow
  /// memory; no caller can produce it through the ordinary kernel insertion
  /// interface. Pages are write-back, non-global and kernel-only.
  @_semantics("tarwin.context.any")
  public mutating func insertShadow(
    virtual: UInt64, physical: UInt64, encryption: X64MemoryEncryptionEncoding? = nil
  ) -> Bool {
    guard !frozen, kernelVirtualValid(virtual) else { return false }
    let leaf = x64SupervisorShadowStackPage(physical, paBits: paBits, encryption: encryption)
    guard leaf != 0 else { return false }
    return root.insert(virtual: virtual, physical: physical, leaf: leaf)
  }

  /// Insert one non-executable device MMIO page using the device PAT policy.
  /// Device mappings are never global: hot-plug and remapping must not leave
  /// translation state behind a root switch.
  @_semantics("tarwin.context.any")
  public mutating func insertDevice(virtual: UInt64, physical: UInt64, write: Bool) -> Bool {
    insertCached(
      virtual: virtual, physical: physical, write: write, execute: false,
      cachePolicy: .device, global: false)
  }

  /// Freeze after all boot-time kernel mappings have been inserted. Freezing
  /// is irreversible and is required before any user root may import the
  /// template, so later mutation cannot diverge among address spaces.
  @_semantics("tarwin.context.any")
  public mutating func freezeTemplate() -> Bool {
    guard !frozen, usedPages > 1 else { return false }
    frozen = true
    return true
  }

  @_semantics("tarwin.context.any")
  fileprivate func importUpperHalf(
    into userRoot: inout X64PrivateRoot, transition: Bool = false
  ) -> Bool {
    guard frozen else { return false }
    return userRoot.importUpperHalf(from: root, transition: transition)
  }

  /// Read a kernel leaf through the template walk for composition audit.
  @_semantics("tarwin.context.any")
  public func leaf(_ va: UInt64) -> UInt64? {
    guard kernelVirtualValid(va) else { return nil }
    return root.leafValue(va)
  }

  /// Read a kernel 2 MiB or 1 GiB leaf at its architectural parent level.
  /// nil means absent, corrupt or not a large leaf.
  @_semantics("tarwin.context.any")
  public func largeLeaf(_ va: UInt64, level: X64LargePageLevel) -> UInt64? {
    guard kernelVirtualValid(va), let leaf = root.leafValue(va, targetLevel: level.rawValue),
      leaf & (1 << 7) != 0
    else { return nil }
    return leaf
  }

  /// Audit one root top-level entry. Kernel construction writes only the
  /// canonical upper half, normally indices 256...511.
  @_semantics("tarwin.context.any")
  public func topLevelEntry(_ index: UInt16) -> UInt64? {
    root.topLevelEntry(index)
  }

  /// Consume the writer after freezing. The backing remains caller-pinned:
  /// user roots import references to its lower-level kernel tables.
  @_semantics("tarwin.context.any")
  public consuming func finish() -> X64FinishedKernelRoot? {
    guard frozen, usedPages > 1 else { return nil }
    return X64FinishedKernelRoot(physical: physicalRoot, la57: la57, paBits: paBits)
  }
}

/// The root in force only while `x64EnterKernelTranslation` moves the boot
/// CPU from the boot loader's identity map (Tarwin section 6.6) to the
/// kernel's own tables. Its lower half maps the pages holding the entry
/// trampoline at their physical addresses, supervisor read-execute and not
/// global, and nothing else; its upper half is the frozen kernel template's.
/// The instruction after the CR3 load is therefore fetched through this root
/// at the address it already had, and the trampoline can jump to the kernel's
/// upper-half address. `x64RetireTransitionRoot` then loads the kernel root,
/// which drops every identity translation (decision AX-047).
public struct X64TransitionTranslation: ~Copyable {
  private var root: X64PrivateRoot
  public let la57: Bool
  public let paBits: UInt8
  public let memoryEncryption: X64MemoryEncryptionEncoding?
  @_semantics("tarwin.context.any")
  public var physicalRoot: UInt64 { root.publishedRoot }
  @_semantics("tarwin.context.any")
  public var usedPages: Int { root.usedPages }

  // Invariant: Passes the caller's backing to the private root's `@unsafe`
  // initializer, which validates it; the caller of this `@unsafe` initializer
  // vouches the backing is pinned, exclusively owned for this builder's
  // lifetime and at `physical`. When `encryption` is present it applies both
  // to the table backing and to the temporary identity leaf: they are the
  // same ordinary kernel-memory encryption domain during the root switch.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    backing: UnsafeMutableRawBufferPointer, physical: UInt64, paBits: UInt8, la57: Bool = false,
    encryption: X64MemoryEncryptionEncoding? = nil
  ) {
    guard paBits >= 32, paBits <= 52,
      let root = unsafe X64PrivateRoot(
        backing: backing, physical: physical, paBits: paBits, la57: la57, tableFlags: 3,
        encryption: encryption)
    else { return nil }
    self.root = root
    self.la57 = la57
    self.paBits = paBits
    memoryEncryption = encryption
  }

  @_semantics("tarwin.context.any")
  private func identityLeaf(_ physical: UInt64) -> UInt64 {
    // The lower canonical half ends where the kernel half's mask begins.
    guard physical != 0, physical <= ~x64KernelHalfBase(la57: la57) else { return 0 }
    return x64KernelPageCached(
      physical, paBits: paBits, write: false, execute: true, cachePolicy: .writeBack,
      global: false, encryption: memoryEncryption)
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
  public mutating func importKernelHalf(_ kernel: borrowing X64KernelTranslation) -> Bool {
    kernel.la57 == la57 && kernel.paBits == paBits
      && kernel.importUpperHalf(into: &root, transition: true)
  }

  @_semantics("tarwin.context.any")
  public func topLevelEntry(_ index: UInt16) -> UInt64? { root.topLevelEntry(index) }

  /// A transition root is finished once it has both the trampoline and the
  /// kernel half; anything less cannot carry the switch.
  @_semantics("tarwin.context.any")
  public consuming func finish() -> X64FinishedTransitionRoot? {
    guard usedPages > 1, root.importedUpperHalf else { return nil }
    return X64FinishedTransitionRoot(physical: physicalRoot, la57: la57)
  }

  /// Whether the kernel template's upper half has been imported.
  @_semantics("tarwin.context.any")
  public var hasKernelHalf: Bool { root.importedUpperHalf }

  /// Finish a root that carries the boot CPU from four-level to five-level
  /// paging (`x64EnterFiveLevelTranslation`, decision AX-063). Such a root
  /// is four-level, identity-maps the published switch page and the code
  /// that jumps to it, and has no kernel half: the kernel's tables are
  /// five-level and cannot be shared with it.
  @_semantics("tarwin.context.any")
  public consuming func finishFiveLevelHop(switchPage: UInt64) -> X64FinishedHopRoot? {
    guard !la57, !root.importedUpperHalf, switchPage < UInt64(1) << 32,
      switchPage & 4095 == 0, mapsIdentityCode(switchPage)
    else { return nil }
    return X64FinishedHopRoot(physical: physicalRoot, switchPage: switchPage)
  }
}

/// A four-level root in force only between leaving the boot loader's tables
/// and the moment paging is turned off to select five-level paging.
public struct X64FinishedHopRoot: ~Copyable {
  public let physical: UInt64
  public let switchPage: UInt64
  @_semantics("tarwin.context.any")
  fileprivate init(physical: UInt64, switchPage: UInt64) {
    self.physical = physical
    self.switchPage = switchPage
  }
}

public struct X64FinishedTransitionRoot: ~Copyable {
  public let physical: UInt64
  public let la57: Bool
  @_semantics("tarwin.context.any")
  fileprivate init(physical: UInt64, la57: Bool) {
    self.physical = physical
    self.la57 = la57
  }
}

/// Finished kernel-template facts. This is not independently sufficient for
/// process activation: x64 process CR3s name user roots that imported this
/// template's upper half.
public struct X64FinishedKernelRoot: ~Copyable {
  public let physical: UInt64
  public let la57: Bool
  public let paBits: UInt8
  @_semantics("tarwin.context.any")
  fileprivate init(physical: UInt64, la57: Bool, paBits: UInt8) {
    self.physical = physical
    self.la57 = la57
    self.paBits = paBits
  }
}

/// Finished descriptors, not a runnable process or a PCID allocation.
public struct X64FinishedUserRoot: ~Copyable {
  public let physical: UInt64
  public let la57: Bool
  public let paBits: UInt8
  @_semantics("tarwin.context.any")
  fileprivate init(physical: UInt64, la57: Bool, paBits: UInt8) {
    self.physical = physical
    self.la57 = la57
    self.paBits = paBits
  }
}
