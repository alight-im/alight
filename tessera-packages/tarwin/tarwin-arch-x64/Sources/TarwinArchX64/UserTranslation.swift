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
  private(set) var usedPages: Int
  private(set) var importedUpperHalf = false

  // Invariant: Reads only the buffer's count, which the initializer bounded
  // so that the sum cannot exceed 2^52.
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
    backing: UnsafeMutableRawBufferPointer, physical: UInt64, la57: Bool, tableFlags: UInt64
  ) {
    guard let ptr = backing.baseAddress, UInt(bitPattern: ptr) & 7 == 0,
      backing.count >= 4096, backing.count & 4095 == 0,
      physical != 0, physical & 4095 == 0, physical < 1 << 52,
      UInt64(backing.count) <= (1 << 52) - physical,
      tableFlags == 3 || tableFlags == 7
    else { return nil }
    unsafe self.words = unsafe backing.bindMemory(to: UInt64.self)
    unsafe self.words.initialize(repeating: 0)
    self.physicalRoot = physical
    self.la57 = la57
    self.tableFlags = tableFlags
    self.usedPages = 1
  }

  @_semantics("tarwin.context.any")
  private var topLevel: UInt8 { la57 ? 4 : 3 }

  @_semantics("tarwin.context.any")
  private func childIndex(_ descriptor: UInt64) -> UInt64? {
    guard descriptor & 4095 == tableFlags, descriptor >= physicalRoot + tableFlags
    else { return nil }
    let child = (descriptor - tableFlags - physicalRoot) >> 12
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
        unsafe words[cell] = physicalRoot + table * 4096 + tableFlags
      }
      level -= 1
    }
    let entry = Int(table) * 512
      + Int(x64WalkIndex(virtual, levelFromLeaf: targetLevel, la57: la57))
    guard unsafe words[entry] == 0 else { return false }
    unsafe words[entry] = leaf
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
  mutating func importUpperHalf(from source: borrowing X64PrivateRoot) -> Bool {
    guard source.physicalRoot != physicalRoot, source.la57 == la57,
      tableFlags == 7, source.tableFlags == 3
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
  public var physicalRoot: UInt64 { root.physicalRoot }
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
  // lifetime and at `physical`.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    backing: UnsafeMutableRawBufferPointer, physical: UInt64, paBits: UInt8, la57: Bool = false
  ) {
    guard paBits >= 32, paBits <= 52,
      let root = unsafe X64PrivateRoot(backing: backing, physical: physical, la57: la57, tableFlags: 7)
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
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool, cachePolicy: MemoryCachePolicy
  ) -> Bool {
    guard userVirtualValid(virtual) else { return false }
    let leaf = x64UserPageCached(
      physical, paBits: paBits, write: write, execute: execute, cachePolicy: cachePolicy)
    guard leaf != 0 else { return false }
    return root.insert(virtual: virtual, physical: physical, leaf: leaf)
  }

  @_semantics("tarwin.context.any")
  public mutating func insert(virtual: UInt64, physical: UInt64, write: Bool, execute: Bool) -> Bool
  {
    insertCached(
      virtual: virtual, physical: physical, write: write, execute: execute, cachePolicy: .writeBack)
  }

  /// Insert one transparent 2 MiB or 1 GiB user leaf.  The virtual and
  /// physical bases must both carry the large-page alignment; a base-page
  /// mapping, table or large leaf anywhere in the target slot rejects the
  /// insertion rather than being replaced underneath the memory object's
  /// ownership protocol.
  @_semantics("tarwin.context.any")
  public mutating func insertLargeCached(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool,
    cachePolicy: MemoryCachePolicy, level: X64LargePageLevel
  ) -> Bool {
    let size = level.bytes
    guard userVirtualRangeValid(virtual, bytes: size), virtual & (size - 1) == 0,
      physical & (size - 1) == 0
    else { return false }
    let leaf = x64UserLargePageCached(
      physical, paBits: paBits, write: write, execute: execute, cachePolicy: cachePolicy,
      level: level)
    guard leaf != 0 else { return false }
    return root.insert(
      virtual: virtual, physical: physical, leaf: leaf, targetLevel: level.rawValue)
  }

  /// Default write-back form of insertLargeCached.
  @_semantics("tarwin.context.any")
  public mutating func insertLarge(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool, level: X64LargePageLevel
  ) -> Bool {
    insertLargeCached(
      virtual: virtual, physical: physical, write: write, execute: execute,
      cachePolicy: .writeBack, level: level)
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
  public mutating func insertShadow(virtual: UInt64, physical: UInt64) -> Bool {
    guard userVirtualValid(virtual) else { return false }
    let leaf = x64UserShadowStackPage(physical, paBits: paBits)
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
    backing: UnsafeMutableRawBufferPointer, physical: UInt64, paBits: UInt8, la57: Bool = false
  ) {
    guard paBits >= 32, paBits <= 52,
      let root = unsafe X64PrivateRoot(backing: backing, physical: physical, la57: la57, tableFlags: 3)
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
    cachePolicy: MemoryCachePolicy, global: Bool = false
  ) -> Bool {
    guard !frozen, kernelVirtualValid(virtual) else { return false }
    let leaf = x64KernelPageCached(
      physical, paBits: paBits, write: write, execute: execute,
      cachePolicy: cachePolicy, global: global)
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

  /// Insert one transparent kernel 2 MiB or 1 GiB leaf. The same W^X,
  /// physical-width, natural-alignment and no-replacement rules as user large
  /// pages apply; kernel User is clear.
  @_semantics("tarwin.context.any")
  public mutating func insertLargeCached(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool,
    cachePolicy: MemoryCachePolicy, level: X64LargePageLevel, global: Bool = false
  ) -> Bool {
    let size = level.bytes
    guard !frozen, kernelVirtualRangeValid(virtual, bytes: size),
      virtual & (size - 1) == 0, physical & (size - 1) == 0
    else { return false }
    let leaf = x64KernelLargePageCached(
      physical, paBits: paBits, write: write, execute: execute,
      cachePolicy: cachePolicy, level: level, global: global)
    guard leaf != 0 else { return false }
    return root.insert(
      virtual: virtual, physical: physical, leaf: leaf, targetLevel: level.rawValue)
  }

  @_semantics("tarwin.context.any")
  public mutating func insertLarge(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool,
    level: X64LargePageLevel, global: Bool = false
  ) -> Bool {
    insertLargeCached(
      virtual: virtual, physical: physical, write: write, execute: execute,
      cachePolicy: .writeBack, level: level, global: global)
  }

  /// Insert one supervisor shadow-stack page. The encoding is separate from
  /// ordinary read-only data because CET recognizes Write=0/Dirty=1 as shadow
  /// memory; no caller can produce it through the ordinary kernel insertion
  /// interface. Pages are write-back, non-global and kernel-only.
  @_semantics("tarwin.context.any")
  public mutating func insertShadow(virtual: UInt64, physical: UInt64) -> Bool {
    guard !frozen, kernelVirtualValid(virtual) else { return false }
    let leaf = x64SupervisorShadowStackPage(physical, paBits: paBits)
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
  fileprivate func importUpperHalf(into userRoot: inout X64PrivateRoot) -> Bool {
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
