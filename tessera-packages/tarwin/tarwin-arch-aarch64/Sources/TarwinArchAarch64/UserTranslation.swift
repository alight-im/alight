import KCore
/// Storage for an unpublished 16 KiB stage-1 root in one descriptor format.
/// No replacement or live PTE edits. Never alias or activate a root in build.
@safe
private struct ArmPrivateRoot: ~Copyable {
  fileprivate let words: UnsafeMutableBufferPointer<UInt64>
  let physicalRoot: UInt64
  // Invariant: Reads only the buffer's count.
  @_semantics("tarwin.context.any")
  var tableReservation: Range<UInt64> {
    unsafe physicalRoot..<physicalRoot + UInt64(words.count) * 8
  }
  let layout: ArmPermissionLayout
  /// The descriptor format of the regime this root is built for. The tables
  /// themselves lie below 2^48 in either format (decision AA-059), so a
  /// table link is the same word in both.
  let format: ArmDescriptorFormat
  /// Input address bits of the half this root translates: 48, or 52 for the
  /// kernel half of the 52-bit format, whose root has thirty-two entries.
  let inputBits: UInt8
  /// Lowest address of the kernel half this root's regime has.
  @_semantics("tarwin.context.any")
  var kernelBase: UInt64 { armKernelHalfBase(format: format) }
  private(set) var usedPages: Int
  // Invariant: Reads only the buffer's count.
  @_semantics("tarwin.context.any")
  var tablePageCapacity: Int { unsafe words.count / 2048 }

  /// Decode one link to a table page inside this private arena. FEAT_HAFT
  /// hardware may set bit 10 after publication, so exact zero-low-bits pattern
  /// matching would misclassify a live hardware update as corruption. The
  /// decode reconstructs Tarwin's whole table encoding instead: the access
  /// flag is accepted in either state and every other reserved or foreign bit
  /// still refuses the path.
  @_semantics("tarwin.context.any")
  fileprivate func ownedTableChild(_ entry: UInt64, parent: Int) -> Int? {
    guard armTableDescriptorValid(entry, format: format) else { return nil }
    let target = format.outputAddress(entry)
    guard target >= physicalRoot + 16384, target & 16383 == 0 else { return nil }
    let child = (target - physicalRoot) >> 14
    guard child > UInt64(parent), child < UInt64(usedPages) else { return nil }
    return Int(child)
  }

  /// The link this root publishes for one of its child tables. New roots
  /// start with the HAFT access bit clear so a machine that implements
  /// FEAT_HAFT can produce exact first-walk evidence; a machine without the
  /// feature simply never sets it. Aging policy owns later rearming.
  @_semantics("tarwin.context.any")
  fileprivate func childTableLink(_ table: Int) -> UInt64 {
    armTableDescriptor(physicalRoot + UInt64(table * 16384), format: format)
  }

  // Invariant: `backing` is checked to be non-nil, word-aligned and a whole
  // number of 16 KiB pages; the caller of this `@unsafe` initializer vouches
  // that it is dedicated RAM that nothing else uses, so binding it to words and
  // zeroing it is sound.
  @_semantics("tarwin.context.any")
  @unsafe init?(
    backing: UnsafeMutableRawBufferPointer, physical: UInt64, layout: ArmPermissionLayout,
    format: ArmDescriptorFormat = .bits48, kernelHalf: Bool = false
  ) {
    guard let ptr = backing.baseAddress, UInt(bitPattern: ptr) & 7 == 0,
      backing.count >= 16384, backing.count & 16383 == 0,
      physical != 0, physical & 16383 == 0, physical < 1 << 48,
      UInt64(backing.count) <= (1 << 48) - physical
    else { return nil }
    // The backing is dedicated uninitialized RAM, not active translation tables.
    unsafe self.words = unsafe backing.bindMemory(to: UInt64.self)
    unsafe self.words.initialize(repeating: 0)
    self.physicalRoot = physical
    self.layout = layout
    self.format = format
    self.inputBits = kernelHalf && format == .bits52 ? 52 : 48
    self.usedPages = 1
  }

  // Invariant: `words` is the root's whole backing, bound and zeroed by the
  // initializer and owned exclusively by this unpublished root. A cell index is
  // `table * 2048 + walk index`, where the walk index is below 2048 and `table`
  // is 0 or a child link validated to be below `usedPages`, which never exceeds
  // `words.count / 2048`; a negative (absent) cell is tested before use.
  @_semantics("tarwin.context.any")
  mutating func insert(virtual: UInt64, physical: UInt64, leaf: UInt64) -> Bool {
    guard virtual & 16383 == 0, physical != 0, leaf != 0,
      !tableReservation.contains(physical)
    else { return false }
    var table = 0
    for level in 0..<3 {
      let cell = table * 2048 + Int(armWalkIndex(virtual, level: UInt8(level), inputBits: inputBits))
      let value = unsafe words[cell]
      if value != 0 {
        guard let child = ownedTableChild(value, parent: table) else { return false }
        table = child
      } else {
        // Preflight every missing table before changing the first descriptor.
        guard unsafe 3 - level <= words.count / 2048 - usedPages else { return false }
        table = usedPages
        usedPages += 1
        unsafe words[cell] = childTableLink(table)
      }
    }
    let entry = table * 2048 + Int(armWalkIndex(virtual, level: 3, inputBits: inputBits))
    guard unsafe words[entry] == 0 else { return false }
    unsafe words[entry] = leaf
    return true
  }

  /// Preflight for a run of `blocks` consecutive level-two blocks starting
  /// at `virtual`: the number of table pages the run would add, or nil when
  /// the path is corrupt or any destination entry is occupied. Nothing is
  /// written. The cost is one walk per level-two table the run touches plus
  /// one read per block.
  // Invariant: `words` is the root's whole backing, bound and zeroed by the
  // initializer and owned exclusively by this unpublished root. A cell index is
  // `table * 2048 + walk index`, where the walk index is below 2048 and `table`
  // is 0 or a child link validated to be below `usedPages`, which never exceeds
  // `words.count / 2048`; a negative (absent) cell is tested before use.
  @_semantics("tarwin.context.any")
  fileprivate func level2RunMissingTables(virtual: UInt64, blocks: UInt64) -> Int? {
    var missing = 0
    var va = virtual
    var remaining = blocks
    var countedRootIndex = UInt64.max
    while remaining != 0 {
      let first = armWalkIndex(va, level: 2, inputBits: inputBits)
      let run = min(remaining, 2048 - first)
      let rootIndex = armWalkIndex(va, level: 0, inputBits: inputBits)
      let rootLink = unsafe words[Int(rootIndex)]
      if rootLink == 0 {
        // One new level-one table per level-zero entry, however many
        // level-two tables of the run hang below it.
        if countedRootIndex != rootIndex {
          missing += 1
          countedRootIndex = rootIndex
        }
        missing += 1
      } else {
        guard let level1 = ownedTableChild(rootLink, parent: 0) else { return nil }
        let link = unsafe words[level1 * 2048 + Int(armWalkIndex(va, level: 1, inputBits: inputBits))]
        if link == 0 {
          missing += 1
        } else {
          guard let level2 = ownedTableChild(link, parent: level1) else { return nil }
          var entry = level2 * 2048 + Int(first)
          let end = entry + Int(run)
          while entry < end {
            guard unsafe words[entry] == 0 else { return nil }
            entry += 1
          }
        }
      }
      va &+= run << 25
      remaining -= run
    }
    return missing
  }

  /// Insert one aligned level-two block descriptor. Levels zero and one must
  /// still be tables: a block occupying either of those wider positions is a
  /// completely different translation grain and is never silently replaced.
  // Invariant: `words` is the root's whole backing, bound and zeroed by the
  // initializer and owned exclusively by this unpublished root. A cell index is
  // `table * 2048 + walk index`, where the walk index is below 2048 and `table`
  // is 0 or a child link validated to be below `usedPages`, which never exceeds
  // `words.count / 2048`; a negative (absent) cell is tested before use.
  @_semantics("tarwin.context.any")
  mutating func insertLevel2Block(virtual: UInt64, leaf: UInt64) -> Bool {
    guard virtual & (armBlock32MiBSize - 1) == 0, leaf != 0, leaf & 3 == 1
    else { return false }
    var table = 0
    for level in 0..<2 {
      let cell = table * 2048 + Int(armWalkIndex(virtual, level: UInt8(level), inputBits: inputBits))
      let value = unsafe words[cell]
      if value != 0 {
        guard let child = ownedTableChild(value, parent: table) else { return false }
        table = child
      } else {
        // Preflight every missing table before changing the first descriptor.
        guard unsafe 2 - level <= words.count / 2048 - usedPages else { return false }
        table = usedPages
        usedPages += 1
        unsafe words[cell] = childTableLink(table)
      }
    }
    let entry = table * 2048 + Int(armWalkIndex(virtual, level: 2, inputBits: inputBits))
    guard unsafe words[entry] == 0 else { return false }
    unsafe words[entry] = leaf
    return true
  }

  /// State of the final-level table that would hold `va`. A missing link
  /// reports exactly how many table pages insertion of that path will consume;
  /// corruption is distinct so a caller never treats it as free space.
  // Invariant: `words` is the root's whole backing, bound and zeroed by the
  // initializer and owned exclusively by this unpublished root. A cell index is
  // `table * 2048 + walk index`, where the walk index is below 2048 and `table`
  // is 0 or a child link validated to be below `usedPages`, which never exceeds
  // `words.count / 2048`; a negative (absent) cell is tested before use.
  @_semantics("tarwin.context.any")
  fileprivate func leafTableState(_ va: UInt64) -> (table: Int?, missingTables: Int, corrupt: Bool) {
    var table = 0
    for level in 0..<3 {
      let link = unsafe words[table * 2048 + Int(armWalkIndex(va, level: UInt8(level), inputBits: inputBits))]
      if link == 0 { return (nil, 3 - level, false) }
      guard let child = ownedTableChild(link, parent: table) else { return (nil, 0, true) }
      table = child
    }
    return (table, 0, false)
  }

  /// Cell of the level-two entry covering `va`, using the same nil/-1
  /// convention as leafCell. Block and small-page descriptors are both left
  /// for the caller to interpret; table-shape corruption remains nil.
  // Invariant: `words` is the root's whole backing, bound and zeroed by the
  // initializer and owned exclusively by this unpublished root. A cell index is
  // `table * 2048 + walk index`, where the walk index is below 2048 and `table`
  // is 0 or a child link validated to be below `usedPages`, which never exceeds
  // `words.count / 2048`; a negative (absent) cell is tested before use.
  @_semantics("tarwin.context.any")
  fileprivate func level1Cell(_ va: UInt64) -> Int? {
    let link = unsafe words[Int(armWalkIndex(va, level: 0, inputBits: inputBits))]
    if link == 0 { return -1 }
    guard let child = ownedTableChild(link, parent: 0) else { return nil }
    return child * 2048 + Int(armWalkIndex(va, level: 1, inputBits: inputBits))
  }

  /// Store a 64 GiB block at level one, which only the 52-bit format has.
  /// It allocates the level-one table when the root entry is empty and
  /// changes nothing when it refuses.
  // Invariant: `words` is the root's whole backing, bound and zeroed by the
  // initializer and owned exclusively by this unpublished root. A cell index is
  // `table * 2048 + walk index`, where the walk index is below 2048 and `table`
  // is 0 or a child link validated to be below `usedPages`, which never exceeds
  // `words.count / 2048`; a negative (absent) cell is tested before use.
  @_semantics("tarwin.context.any")
  mutating func insertLevel1Block(virtual: UInt64, leaf: UInt64) -> Bool {
    guard format == .bits52, virtual & (armBlock64GiBSize - 1) == 0, leaf != 0, leaf & 3 == 1,
      let found = level1Cell(virtual)
    else { return false }
    var cell = found
    if cell < 0 {
      guard unsafe usedPages < words.count / 2048 else { return false }
      let table = usedPages
      usedPages += 1
      unsafe words[Int(armWalkIndex(virtual, level: 0, inputBits: inputBits))] =
        childTableLink(table)
      cell = table * 2048 + Int(armWalkIndex(virtual, level: 1, inputBits: inputBits))
    }
    guard unsafe words[cell] == 0 else { return false }
    unsafe words[cell] = leaf
    return true
  }

  // Invariant: `words` is the root's whole backing, bound and zeroed by the
  // initializer and owned exclusively by this unpublished root. A cell index is
  // `table * 2048 + walk index`, where the walk index is below 2048 and `table`
  // is 0 or a child link validated to be below `usedPages`, which never exceeds
  // `words.count / 2048`; a negative (absent) cell is tested before use.
  @_semantics("tarwin.context.any")
  fileprivate func level2Cell(_ va: UInt64) -> Int? {
    var table = 0
    for level in 0..<2 {
      let link = unsafe words[table * 2048 + Int(armWalkIndex(va, level: UInt8(level), inputBits: inputBits))]
      if link == 0 { return -1 }
      guard let child = ownedTableChild(link, parent: table) else { return nil }
      table = child
    }
    return table * 2048 + Int(armWalkIndex(va, level: 2, inputBits: inputBits))
  }

  // nil = corrupt path, -1 = missing intermediate table.
  // Invariant: `words` is the root's whole backing, bound and zeroed by the
  // initializer and owned exclusively by this unpublished root. A cell index is
  // `table * 2048 + walk index`, where the walk index is below 2048 and `table`
  // is 0 or a child link validated to be below `usedPages`, which never exceeds
  // `words.count / 2048`; a negative (absent) cell is tested before use.
  @_semantics("tarwin.context.any")
  fileprivate func leafCell(_ va: UInt64) -> Int? {
    var table = 0
    for level in 0..<3 {
      let link = unsafe words[table * 2048 + Int(armWalkIndex(va, level: UInt8(level), inputBits: inputBits))]
      if link == 0 { return -1 }
      guard let child = ownedTableChild(link, parent: table) else { return nil }
      table = child
    }
    return table * 2048 + Int(armWalkIndex(va, level: 3, inputBits: inputBits))
  }

  // Invariant: `words` is the root's whole backing, bound and zeroed by the
  // initializer and owned exclusively by this unpublished root. A cell index is
  // `table * 2048 + walk index`, where the walk index is below 2048 and `table`
  // is 0 or a child link validated to be below `usedPages`, which never exceeds
  // `words.count / 2048`; a negative (absent) cell is tested before use.
  @_semantics("tarwin.context.any")
  private func mutableUserDataCell(_ va: UInt64) -> Int? {
    guard let cell = leafCell(va), cell >= 0 else { return nil }
    let leaf = unsafe words[cell]
    let physical = format.outputAddress(leaf)
    guard physical != 0 else { return nil }
    let untracked = armUserPage(physical, write: true, execute: false, lpa2: format == .bits52)
    if leaf == untracked { return cell }
    // A dirty-tracked writable page is logically mutable in both its clean
    // and dirty forms even while the clean form's AP bits first make a write
    // observable. Only the direct layout has that encoding.
    guard layout == .direct else { return nil }
    let clean = armDirectDirtyTrackingInitialEntry(
      untracked, level: 3, layout: .direct, format: format)
    guard clean != 0 else { return nil }
    let dirty = armDirectDirtyAfterWriteEntry(clean, level: 3, layout: .direct, format: format)
    return leaf == clean || leaf == dirty ? cell : nil
  }

  // Invariant: `words` is the root's whole backing, bound and zeroed by the
  // initializer and owned exclusively by this unpublished root. A cell index is
  // `table * 2048 + walk index`, where the walk index is below 2048 and `table`
  // is 0 or a child link validated to be below `usedPages`, which never exceeds
  // `words.count / 2048`; a negative (absent) cell is tested before use.
  @_semantics("tarwin.context.any")
  func hasLeaf(_ va: UInt64, _ role: ArmEntryPage) -> Bool {
    guard let cell = leafCell(va) else { return false }
    let leaf = unsafe cell < 0 ? 0 : words[cell]
    if role == .guardPage { return leaf == 0 }
    let pa = format.outputAddress(leaf)
    guard pa != 0 else { return false }
    let code = role == .code
    let intended = armUserPage(pa, write: !code, execute: code, lpa2: format == .bits52)
    if leaf == intended | (code ? 1 << 50 : 0) { return true }
    // Initial data may be published in either dirty-tracked form. It is
    // still exactly writable data: the read-only AP bit of the clean form is
    // the write-observation mechanism, and its loss in the dirty form is the
    // consumed evidence, never a reduced right.
    guard !code, layout == .direct else { return false }
    let clean = armDirectDirtyTrackingInitialEntry(
      intended, level: 3, layout: .direct, format: format)
    guard clean != 0 else { return false }
    let dirty = armDirectDirtyAfterWriteEntry(clean, level: 3, layout: .direct, format: format)
    return leaf == clean || leaf == dirty
  }

  // Invariant: `words` is the root's whole backing, bound and zeroed by the
  // initializer and owned exclusively by this unpublished root. A cell index is
  // `table * 2048 + walk index`, where the walk index is below 2048 and `table`
  // is 0 or a child link validated to be below `usedPages`, which never exceeds
  // `words.count / 2048`; a negative (absent) cell is tested before use.
  @_semantics("tarwin.context.any")
  func privateWritableFrame(_ va: UInt64) -> UInt64? {
    guard let cell = mutableUserDataCell(va) else { return nil }
    return unsafe format.outputAddress(words[cell])
  }

  // Invariant: `words` is the root's whole backing, bound and zeroed by the
  // initializer and owned exclusively by this unpublished root. A cell index is
  // `table * 2048 + walk index`, where the walk index is below 2048 and `table`
  // is 0 or a child link validated to be below `usedPages`, which never exceeds
  // `words.count / 2048`; a negative (absent) cell is tested before use.
  @_semantics("tarwin.context.any")
  func mapsKernelData(_ va: UInt64, physical: UInt64) -> Bool {
    guard let cell = leafCell(va), cell >= 0 else { return false }
    let leaf = armKernelPage(physical, access: .data, format: format)
    return unsafe leaf != 0 && words[cell] == leaf
  }

  /// Turn a kernel data page into a shadow-stack page of the same frame.
  // Invariant: `words` is the root's whole backing, bound and zeroed by the
  // initializer and owned exclusively by this unpublished root. A cell index is
  // `table * 2048 + walk index`, where the walk index is below 2048 and `table`
  // is 0 or a child link validated to be below `usedPages`, which never exceeds
  // `words.count / 2048`; a negative (absent) cell is tested before use.
  @_semantics("tarwin.context.any")
  mutating func protectKernelShadow(_ va: UInt64, physical: UInt64) -> Bool {
    let shadow = armKernelShadowStackPage(physical, layout: layout, format: format)
    guard shadow != 0, mapsKernelData(va, physical: physical), let cell = leafCell(va), cell >= 0
    else { return false }
    unsafe words[cell] = shadow
    return true
  }

  // Invariant: `words` is the root's whole backing, bound and zeroed by the
  // initializer and owned exclusively by this unpublished root. A cell index is
  // `table * 2048 + walk index`, where the walk index is below 2048 and `table`
  // is 0 or a child link validated to be below `usedPages`, which never exceeds
  // `words.count / 2048`; a negative (absent) cell is tested before use.
  @_semantics("tarwin.context.any")
  func mapsExactly(_ va: UInt64, leaf: UInt64) -> Bool {
    guard leaf != 0, let cell = leafCell(va), cell >= 0 else { return false }
    return unsafe words[cell] == leaf
  }

  // Invariant: `words` is the root's whole backing, bound and zeroed by the
  // initializer and owned exclusively by this unpublished root. A cell index is
  // `table * 2048 + walk index`, where the walk index is below 2048 and `table`
  // is 0 or a child link validated to be below `usedPages`, which never exceeds
  // `words.count / 2048`; a negative (absent) cell is tested before use.
  @_semantics("tarwin.context.any")
  func mapsControl(_ va: UInt64, _ pa: UInt64) -> Bool {
    let leaf = layout.controlLeaf(pa, format: format)
    guard leaf != 0, let cell = leafCell(va), cell >= 0 else { return false }
    return unsafe words[cell] == leaf
  }

  // Invariant: Reads only the buffer's count.
  @_semantics("tarwin.context.any")
  func canSeal(_ range: Range<UInt64>) -> Bool {
    let lo = range.lowerBound, hi = range.upperBound
    guard lo < hi, lo >= 1 << 32, hi <= 1 << 47, (lo | hi) & 16383 == 0,
      unsafe (hi - lo) >> 14 <= UInt64(words.count) else { return false }
    var va = lo
    while va < hi {
      guard mutableUserDataCell(va) != nil else { return false }
      va += 16384
    }
    return true
  }

  // Invariant: Called only after `canSeal(_:)` returned true for the same range
  // with the root held exclusively, so every page has a present writable leaf
  // and the force-unwrap and its cell index cannot fail. `words` is the root's
  // whole backing, bound and zeroed by the initializer and owned exclusively by
  // this unpublished root. A cell index is `table * 2048 + walk index`, where
  // the walk index is below 2048 and `table` is 0 or a child link validated to
  // be below `usedPages`, which never exceeds `words.count / 2048`; a negative
  // (absent) cell is tested before use.
  @_semantics("tarwin.context.any")
  mutating func sealValidated(_ range: Range<UInt64>) -> Bool {
    // Prove every final encoding before changing the first leaf. In the
    // direct layout DBM must clear with a dirty-tracked writable page: if it
    // stayed set, AP[2] set would be the writable-clean encoding rather than
    // read-only memory. Under PIE bit 51 is instead part of the permission
    // index and selects the read-only index.
    var va = range.lowerBound
    while va < range.upperBound {
      guard let cell = mutableUserDataCell(va) else { return false }
      let leaf = unsafe words[cell]
      if layout == .direct {
        guard armDirectDirtySealedReadOnlyEntry(leaf, level: 3, layout: .direct, format: format) != 0
        else { return false }
      }
      va += 16384
    }
    va = range.lowerBound
    while va < range.upperBound {
      guard let cell = mutableUserDataCell(va) else { return false }
      let leaf = unsafe words[cell]
      if layout == .direct {
        let sealed = armDirectDirtySealedReadOnlyEntry(leaf, level: 3, layout: .direct, format: format)
        guard sealed != 0 else { return false }
        unsafe words[cell] = sealed
      } else {
        // PIE ignores AP[2] for base permission; select EL0 index 15 (RO)
        // rather than leaving a nominally sealed page at index 13 (RW).
        unsafe words[cell] = leaf | (1 << 7) | (1 << 51)
      }
      va += 16384
    }
    return true
  }
}

/// A process-private lower-half TTBR0 root. The caller owns and pins the
/// arena and frames and enforces rights, including aliases in other mappings.
public struct ArmUserTranslation: ~Copyable {
  private var root: ArmPrivateRoot
  @_semantics("tarwin.context.any")
  public var physicalRoot: UInt64 { root.physicalRoot }
  @_semantics("tarwin.context.any")
  public var usedPages: Int { root.usedPages }
  @_semantics("tarwin.context.any")
  public var layout: ArmPermissionLayout { root.layout }
  @_semantics("tarwin.context.any")
  public var format: ArmDescriptorFormat { root.format }

  /// Consume the writer before exposing this root to a hardware walker.
  /// Borrowers must keep its pinned frames immutable until every CPU retires it.
  @_semantics("tarwin.context.any")
  public consuming func finish() -> ArmFinishedUserRoot? {
    guard usedPages > 1 else { return nil }
    return ArmFinishedUserRoot(physical: physicalRoot, layout: layout, format: root.format)
  }

  // Invariant: Passes the caller's backing unchanged to the private root, which
  // validates it; the caller of this `@unsafe` initializer vouches that it is
  // dedicated, pinned RAM.
  @_semantics("tarwin.context.any")
  @unsafe public init?(backing: UnsafeMutableRawBufferPointer, physical: UInt64,
    layout: ArmPermissionLayout = .direct, format: ArmDescriptorFormat = .bits48) {
    guard
      let root = unsafe ArmPrivateRoot(
        backing: backing, physical: physical, layout: layout, format: format, kernelHalf: false)
    else { return nil }
    self.root = root
  }

  @_semantics("tarwin.context.any")
  public mutating func insert(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool, dirtyTracked: Bool = false
  ) -> Bool {
    insertCached(
      virtual: virtual, physical: physical, write: write, execute: execute,
      cachePolicy: .writeBack, dirtyTracked: dirtyTracked)
  }

  /// Insert with the object cache policy encoded in the leaf's MAIR index.
  /// The policy comes from the fault resolution, never from a mapping-time
  /// snapshot: MM-038/MM-049 require the live object attribute at publication.
  @_semantics("tarwin.context.any")
  public mutating func insertCached(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool, cachePolicy: MemoryCachePolicy,
    dirtyTracked: Bool = false
  ) -> Bool {
    guard virtual < 1 << 47, virtual >= 1 << 32 else { return false }
    let leaf: UInt64
    if dirtyTracked {
      // Dirty tracking is an exact writable ordinary-memory mode. Never
      // silently degrade it to untracked memory, device memory, read-only
      // memory or the permission-indirection encoding.
      guard write, !execute else { return false }
      leaf = armUserDirtyTrackedPageCached(
        physical, lpa2: root.format == .bits52, cachePolicy: cachePolicy, layout: layout)
    } else {
      leaf = layout.userLeafCached(physical, write: write, execute: execute, cachePolicy: cachePolicy, format: root.format)
    }
    guard leaf != 0 else { return false }
    return root.insert(
      virtual: virtual, physical: physical,
      leaf: leaf | (execute ? (UInt64(1) << 50) : 0))
  }

  /// Insert Tarwin §13.2's 2 MiB contiguous-hint extent as exactly 128
  /// adjacent final-level pages. Contiguity is a hardware TLB hint, not a
  /// separate permission kind: every small page remains independently present
  /// with the same protection and cache policy, so a later split needs no
  /// privilege or attribute reconstruction. The physical and virtual extents
  /// must both be 2 MiB-aligned, contiguous, inside the user range and disjoint
  /// from the private table reservation. Insertion is all-or-nothing for every
  /// caller-visible error: occupancy and exact table capacity are proved before
  /// the first descriptor is written.
  // Invariant: Reads the private root's `words` at a cell the root's own walk
  // returned: a table below `usedPages` times 2048 plus an index below 2048,
  // inside the backing the initializer bound; an absent cell returns before the
  // read.
  @_semantics("tarwin.context.any")
  public mutating func insertContiguous2MiB(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool,
    cachePolicy: MemoryCachePolicy = .writeBack, dirtyTracked: Bool = false
  ) -> Bool {
    let size = armContiguous2MiBSize
    guard virtual >= 1 << 32, virtual < 1 << 47,
      virtual & (size - 1) == 0, physical != 0,
      physical & (size - 1) == 0, physical < root.format.physicalLimit
    else { return false }
    let tables = root.tableReservation
    guard physical + size <= tables.lowerBound || physical >= tables.upperBound
    else { return false }

    let state = root.leafTableState(virtual)
    guard !state.corrupt, state.missingTables <= root.tablePageCapacity - root.usedPages
    else { return false }
    let firstIndex = Int(armWalkIndex(virtual, level: 3))
    guard firstIndex % armContiguous2MiBPageCount == 0,
      firstIndex + armContiguous2MiBPageCount <= 2048
    else { return false }
    if let table = state.table {
      for entry in firstIndex..<(firstIndex + armContiguous2MiBPageCount) {
        guard unsafe root.words[table * 2048 + entry] == 0 else { return false }
      }
    }

    for index in 0..<armContiguous2MiBPageCount {
      let offset = UInt64(index) * 16384
      let leaf: UInt64
      if dirtyTracked {
        guard write, !execute else { return false }
        leaf = armUserDirtyTrackedPageCached(
          physical + offset, lpa2: root.format == .bits52, cachePolicy: cachePolicy, layout: root.layout)
      } else {
        leaf = root.layout.userLeafCached(
          physical + offset, write: write, execute: execute, cachePolicy: cachePolicy, format: root.format)
      }
      guard leaf != 0 else { return false }
      let publish = leaf | (UInt64(1) << 52) | (execute ? UInt64(1) << 50 : 0)
      guard root.insert(
        virtual: virtual + offset, physical: physical + offset, leaf: publish)
      else { return false }
    }
    return true
  }

  /// Insert one aligned 32 MiB level-two block. Blocks are the architecture's
  /// large-page translation for fully populated extents; small pages may
  /// coexist outside the block, while any existing translation inside it makes
  /// insertion fail closed. The descriptor is published only in an unpublished
  /// root, so this primitive performs no TLB maintenance.
  @_semantics("tarwin.context.any")
  public mutating func insertBlock32MiB(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool,
    cachePolicy: MemoryCachePolicy = .writeBack, dirtyTracked: Bool = false
  ) -> Bool {
    guard virtual >= 1 << 32, virtual < 1 << 47,
      virtual & (armBlock32MiBSize - 1) == 0, physical != 0,
      physical & (armBlock32MiBSize - 1) == 0
    else { return false }
    let tables = root.tableReservation
    guard physical + armBlock32MiBSize <= tables.lowerBound || physical >= tables.upperBound
    else { return false }
    let leaf: UInt64
    if dirtyTracked {
      guard write, !execute else { return false }
      leaf = armUserDirtyTrackedBlock32MiBCached(
        physical, lpa2: root.format == .bits52, cachePolicy: cachePolicy, layout: root.layout)
    } else {
      leaf = root.layout.userLeafCached(
        physical, write: write, execute: execute, cachePolicy: cachePolicy, format: root.format)
    }
    guard leaf != 0 else { return false }
    let block = dirtyTracked ? leaf : (leaf & ~UInt64(3)) | 1 | (execute ? UInt64(1) << 50 : 0)
    return root.insertLevel2Block(virtual: virtual, leaf: block)
  }

  /// Exact reader for one contiguous-hint extent. Every one of the 128 small
  /// pages must carry the contiguous bit, the same permissions and the expected
  /// consecutive physical frame; a partial or mixed extent is not a large page.
  // Invariant: Reads the private root's `words` at a cell the root's own walk
  // returned: a table below `usedPages` times 2048 plus an index below 2048,
  // inside the backing the initializer bound; an absent cell returns before the
  // read.
  @_semantics("tarwin.context.any")
  public func mapsContiguous2MiB(
    _ va: UInt64, physical: UInt64, write: Bool, execute: Bool,
    cachePolicy: MemoryCachePolicy = .writeBack, dirtyTracked: Bool = false
  ) -> Bool {
    guard va & (armContiguous2MiBSize - 1) == 0,
      physical & (armContiguous2MiBSize - 1) == 0
    else { return false }
    for index in 0..<armContiguous2MiBPageCount {
      let offset = UInt64(index) * 16384
      guard let cell = root.leafCell(va + offset), cell >= 0 else { return false }
      let leaf: UInt64
      if dirtyTracked {
        guard write, !execute else { return false }
        leaf = armUserDirtyTrackedPageCached(
          physical + offset, lpa2: root.format == .bits52, cachePolicy: cachePolicy, layout: root.layout)
      } else {
        leaf = root.layout.userLeafCached(
          physical + offset, write: write, execute: execute, cachePolicy: cachePolicy, format: root.format)
      }
      let expected = leaf | (UInt64(1) << 52) | (execute ? UInt64(1) << 50 : 0)
      guard leaf != 0 else { return false }
      if dirtyTracked {
        let dirtyLeaf = armDirectDirtyAfterWriteEntry(
          leaf, level: 3, layout: root.layout, format: root.format)
        let dirtyExpected = dirtyLeaf | (UInt64(1) << 52)
        let published = unsafe root.words[cell]
        guard published == expected || published == dirtyExpected else { return false }
      } else {
        guard unsafe root.words[cell] == expected else { return false }
      }
    }
    return true
  }

  /// Exact reader for one 32 MiB block descriptor.
  // Invariant: Reads the private root's `words` at a cell the root's own walk
  // returned: a table below `usedPages` times 2048 plus an index below 2048,
  // inside the backing the initializer bound; an absent cell returns before the
  // read.
  @_semantics("tarwin.context.any")
  public func mapsBlock32MiB(
    _ va: UInt64, physical: UInt64, write: Bool, execute: Bool,
    cachePolicy: MemoryCachePolicy = .writeBack, dirtyTracked: Bool = false
  ) -> Bool {
    guard va & (armBlock32MiBSize - 1) == 0,
      physical & (armBlock32MiBSize - 1) == 0,
      let cell = root.level2Cell(va), cell >= 0
    else { return false }
    let leaf: UInt64
    if dirtyTracked {
      guard write, !execute else { return false }
      leaf = armUserDirtyTrackedBlock32MiBCached(
        physical, lpa2: root.format == .bits52, cachePolicy: cachePolicy, layout: root.layout)
    } else {
      leaf = root.layout.userLeafCached(
        physical, write: write, execute: execute, cachePolicy: cachePolicy, format: root.format)
    }
    guard leaf != 0 else { return false }
    if dirtyTracked {
      let dirtyLeaf = armDirectDirtyAfterWriteEntry(
        leaf, level: 2, layout: root.layout, format: root.format)
      let published = unsafe root.words[cell]
      return published == leaf || published == dirtyLeaf
    }
    let expected = (leaf & ~UInt64(3)) | 1 | (execute ? UInt64(1) << 50 : 0)
    return unsafe root.words[cell] == expected
  }

  /// Dedicated fresh, pinned normal RAM in a private GCS reservation. No
  /// other writable mapping (ordinary, GCS or DMA) may alias this frame.
  @_semantics("tarwin.context.any")
  public mutating func insertControlPage(virtual: UInt64, physical: UInt64) -> Bool {
    guard virtual >= 1 << 43, virtual < 1 << 46 else { return false }
    return root.insert(virtual: virtual, physical: physical, leaf: layout.controlLeaf(physical, format: root.format))
  }

  @_semantics("tarwin.context.any")
  public func mapsControlPage(_ va: UInt64, physical: UInt64) -> Bool {
    va >= 1 << 43 && va < 1 << 46 && va & 16383 == 0 && root.mapsControl(va, physical)
  }

  /// Seal complete RELRO pages in an exclusively held, never-active root.
  /// The caller owns the frames and must exclude writable aliases and DMA.
  /// No TLB invalidation: this is not an active address-space edit.
  @_semantics("tarwin.context.any")
  public mutating func sealReadOnly(_ range: Range<UInt64>) -> Bool {
    guard root.canSeal(range) else { return false }
    return root.sealValidated(range)
  }

  @_semantics("tarwin.context.any")
  func entryPage(_ va: UInt64, is role: ArmEntryPage) -> Bool {
    va >= 1 << 32 && va < 1 << 47 && root.hasLeaf(va, role)
  }

  @_semantics("tarwin.context.any")
  public func mapsPrivateDataPage(_ va: UInt64, physical: UInt64) -> Bool {
    va >= 1 << 32 && va < 1 << 47 && (va | physical) & 16383 == 0
      && root.privateWritableFrame(va) == physical
  }

  /// Install one process-key-signed pointer, then seal the complete RELRO
  /// segment. `frame` is the kernel's exclusive writable mapping of precisely
  /// `physical` (no aliases to the rest of the process, page tables, or DMA).
  /// Hold that frame and this unpublished root exclusively throughout.
  // Invariant: `frame` is checked to be exactly one word-aligned 16 KiB page,
  // and `at` is `slot & 16383` with `slot` a multiple of 8, so the 8-byte store
  // ends inside the page. The caller of this `@unsafe` function holds the frame
  // exclusively and the root's own walk proved it backs `slot`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func bindPrivateImport(slot: UInt64, target: UInt64, modifier: UInt64,
    libraryCode: Range<UInt64>, relro: Range<UInt64>, frame: UnsafeMutableRawBufferPointer,
    physical: UInt64, sign: (UInt64, UInt64) -> UInt64?) -> Bool {
    let page: UInt64 = 16384
    guard slot & 7 == 0, target & 3 == 0, libraryCode.contains(target),
      libraryCode.upperBound - target >= 4, libraryCode.lowerBound >= 1 << 32,
      libraryCode.upperBound <= 1 << 43, relro.contains(slot), relro.upperBound - slot >= 8,
      relro.lowerBound >= 1 << 32, relro.upperBound <= 1 << 43,
      !relro.overlaps(libraryCode), (relro.lowerBound | relro.upperBound) & (page-1) == 0,
      modifier & 0x0000_ffff_ffff_ffff == slot, frame.count == Int(page),
      let p = frame.baseAddress, UInt(bitPattern: p) & 7 == 0,
      root.privateWritableFrame(slot) == physical, entryPage(target, is: .code), root.canSeal(relro),
      let signed = sign(target, modifier)
    else { return false }
    let at = Int(slot & (page-1))
    unsafe p.storeBytes(of: signed.littleEndian, toByteOffset: at, as: UInt64.self)
    return root.sealValidated(relro)
  }
}

/// A separate upper-half TTBR1 root; all leaves deny EL0, including EL0
/// instruction fetch. Caller pins and owns the arena and all mapped frames.
public struct ArmKernelTranslation: ~Copyable {
  private var root: ArmPrivateRoot
  @_semantics("tarwin.context.any")
  public var physicalRoot: UInt64 { root.physicalRoot }
  /// Includes reserved table pages that have not acquired any descriptors yet.
  @_semantics("tarwin.context.any")
  public var tableReservation: Range<UInt64> { root.tableReservation }
  @_semantics("tarwin.context.any")
  public var usedPages: Int { root.usedPages }
  @_semantics("tarwin.context.any")
  public var layout: ArmPermissionLayout { root.layout }
  @_semantics("tarwin.context.any")
  public var format: ArmDescriptorFormat { root.format }

  @_semantics("tarwin.context.any")
  public func mapsPrivateDataPage(_ va: UInt64, physical: UInt64) -> Bool {
    va >= root.kernelBase && physical > 0 && physical < root.format.physicalLimit
      && (va | physical) & 16383 == 0 && root.mapsKernelData(va, physical: physical)
  }

  @_semantics("tarwin.context.any")
  func isGuard(_ va: UInt64) -> Bool {
    va >= root.kernelBase && root.hasLeaf(va, .guardPage)
  }

  /// Map one page of a kernel shadow stack (Tarwin §8.3). Refused under the
  /// direct layout, which has no guarded control-stack permission.
  @_semantics("tarwin.context.any")
  public mutating func insertShadowStack(virtual: UInt64, physical: UInt64) -> Bool {
    guard virtual >= root.kernelBase else { return false }
    let leaf = armKernelShadowStackPage(physical, layout: layout, format: root.format)
    return leaf != 0 && root.insert(virtual: virtual, physical: physical, leaf: leaf)
  }

  /// Give a private data page the shadow-stack permission in this
  /// unpublished root: the step that follows seeding a first context's
  /// return entry with `initializeArmMachineContext`. It refuses a page
  /// that is not the private data page of `physical`, and the direct layout.
  /// In a live root the same change is a store of `armKernelShadowStackPage`
  /// followed by the page's invalidation on every CPU.
  @_semantics("tarwin.context.any")
  public mutating func protectShadowStack(virtual: UInt64, physical: UInt64) -> Bool {
    mapsPrivateDataPage(virtual, physical: physical)
      && root.protectKernelShadow(virtual, physical: physical)
  }

  @_semantics("tarwin.context.any")
  public func mapsShadowStackPage(_ va: UInt64, physical: UInt64) -> Bool {
    va >= root.kernelBase && (va | physical) & 16383 == 0
      && root.mapsExactly(
        va, leaf: armKernelShadowStackPage(physical, layout: layout, format: root.format))
  }

  @_semantics("tarwin.context.any")
  public consuming func finish() -> ArmFinishedKernelRoot? {
    guard usedPages > 1 else { return nil }
    return ArmFinishedKernelRoot(physical: physicalRoot, layout: layout, format: root.format)
  }

  // Invariant: Passes the caller's backing unchanged to the private root, which
  // validates it; the caller of this `@unsafe` initializer vouches that it is
  // dedicated, pinned RAM.
  @_semantics("tarwin.context.any")
  @unsafe public init?(backing: UnsafeMutableRawBufferPointer, physical: UInt64,
    layout: ArmPermissionLayout = .direct, format: ArmDescriptorFormat = .bits48) {
    guard
      let root = unsafe ArmPrivateRoot(
        backing: backing, physical: physical, layout: layout, format: format, kernelHalf: true)
    else { return nil }
    self.root = root
  }

  @_semantics("tarwin.context.any")
  public mutating func insert(virtual: UInt64, physical: UInt64, write: Bool, execute: Bool) -> Bool
  {
    guard virtual >= root.kernelBase, physical & 16383 == 0, !(write && execute)
    else { return false }
    let leaf = armKernelPage(
      physical, access: execute ? .code : (write ? .data : .readOnly), layout: layout,
      format: root.format)
    return leaf != 0 && root.insert(virtual: virtual, physical: physical, leaf: leaf)
  }

  /// Insert the direct map of one physical extent as 32 MiB level-two
  /// blocks (decision AA-043). The direct map is privileged read-write normal
  /// memory, tagged when `tagged`, and never executable or user visible.
  /// `virtual`, `physical` and `byteCount` are multiples of 32 MiB; the
  /// physical extent ends at or below 2^48 and is disjoint from the private
  /// table reservation. Insertion is all-or-nothing: alignment, bounds,
  /// occupancy of every destination entry and table capacity are proved
  /// before the first descriptor is written, so a refusal leaves the root
  /// unchanged. It costs one table page per 64 GiB and one store per block.
  /// Insertion is into an unpublished root, so it performs no TLB
  /// maintenance; changing a live root remains gated-writer composition.
  @_semantics("tarwin.context.any")
  public mutating func insertDirectMap(
    virtual: UInt64, physical: UInt64, byteCount: UInt64, tagged: Bool = false
  ) -> Bool {
    let size = armBlock32MiBSize
    guard byteCount != 0, (virtual | physical | byteCount) & (size - 1) == 0,
      virtual >= root.kernelBase, byteCount - 1 <= UInt64.max - virtual,
      physical < root.format.physicalLimit, byteCount <= root.format.physicalLimit - physical
    else { return false }
    let tables = root.tableReservation
    guard physical + byteCount <= tables.lowerBound || physical >= tables.upperBound
    else { return false }
    let blocks = byteCount >> 25
    guard let missing = root.level2RunMissingTables(virtual: virtual, blocks: blocks),
      missing <= root.tablePageCapacity - root.usedPages
    else { return false }
    var index: UInt64 = 0
    while index < blocks {
      let frame = physical + index << 25
      let leaf = armKernelDirectMapBlock32MiB(frame, tagged: tagged, format: root.format)
      // The preflight proved every entry free and every table affordable.
      guard leaf != 0, root.insertLevel2Block(virtual: virtual &+ index << 25, leaf: leaf)
      else { return false }
      index += 1
    }
    return true
  }

  /// Exact reader for one 32 MiB direct-map block. A missing, small-page,
  /// writable-executable, user-accessible, execute-permission or
  /// wrong-memory-type translation is not the §13.14 direct-map block
  /// requested.
  // Invariant: Reads the private root's `words` at a cell the root's own walk
  // returned: a table below `usedPages` times 2048 plus an index below 2048,
  // inside the backing the initializer bound; an absent cell returns before the
  // read.
  @_semantics("tarwin.context.any")
  public func mapsDirectMapBlock32MiB(_ va: UInt64, physical: UInt64, tagged: Bool = false) -> Bool {
    let size = armBlock32MiBSize
    guard va >= root.kernelBase, va & (size - 1) == 0,
      let cell = root.level2Cell(va), cell >= 0
    else { return false }
    let expected = armKernelDirectMapBlock32MiB(physical, tagged: tagged, format: root.format)
    return unsafe expected != 0 && root.words[cell] == expected
  }

  /// Map `byteCount` bytes of the direct map with 64 GiB level-one blocks,
  /// which Tarwin §13.2 uses where FEAT_LPA2 is in use. It refuses in a root
  /// of the 48-bit format, which has no such block, on a range that is not
  /// 64 GiB aligned, that leaves the kernel half or the 52-bit physical
  /// space, that covers this root's own tables, or that meets an entry
  /// already present. A refusal leaves the root as it was.
  // Invariant: Reads level-one cells the private root located and validated.
  @_semantics("tarwin.context.any")
  public mutating func insertDirectMap64GiB(
    virtual: UInt64, physical: UInt64, byteCount: UInt64, tagged: Bool = false
  ) -> Bool {
    let size = armBlock64GiBSize
    let limit = root.format.physicalLimit
    guard root.format == .bits52, byteCount != 0,
      (virtual | physical | byteCount) & (size - 1) == 0,
      virtual >= root.kernelBase, byteCount - 1 <= UInt64.max - virtual,
      physical < limit, byteCount <= limit - physical
    else { return false }
    let tables = root.tableReservation
    guard physical + byteCount <= tables.lowerBound || physical >= tables.upperBound
    else { return false }
    // Preflight: every cell empty, and room for each level-one table missing.
    let blocks = byteCount >> 36
    var missing = 0
    var lastMissingRoot = UInt64.max
    var index: UInt64 = 0
    while index < blocks {
      let va = virtual &+ index << 36
      guard let cell = root.level1Cell(va) else { return false }
      if cell < 0 {
        let rootIndex = armWalkIndex(va, level: 0, inputBits: root.inputBits)
        if rootIndex != lastMissingRoot { missing += 1; lastMissingRoot = rootIndex }
      } else {
        guard unsafe root.words[cell] == 0 else { return false }
      }
      index += 1
    }
    guard missing <= root.tablePageCapacity - root.usedPages else { return false }
    index = 0
    while index < blocks {
      let leaf = armKernelDirectMapBlock64GiB(physical + index << 36, tagged: tagged)
      guard leaf != 0, root.insertLevel1Block(virtual: virtual &+ index << 36, leaf: leaf)
      else { return false }
      index += 1
    }
    return true
  }

  /// True when `va` is mapped by exactly the 64 GiB direct-map block of
  /// `physical`.
  // Invariant: Reads one level-one cell the private root located and validated.
  @_semantics("tarwin.context.any")
  public func mapsDirectMapBlock64GiB(_ va: UInt64, physical: UInt64, tagged: Bool = false) -> Bool {
    guard va >= root.kernelBase, va & (armBlock64GiBSize - 1) == 0,
      let cell = root.level1Cell(va), cell >= 0
    else { return false }
    let expected = armKernelDirectMapBlock64GiB(physical, tagged: tagged)
    return unsafe expected != 0 && root.words[cell] == expected
  }

  /// One independently identified page of device registers, never normal
  /// RAM: Device-nGnRE through MAIR index 1, privileged only, never
  /// executable, with no cacheable or user alias.
  @_semantics("tarwin.context.any")
  public mutating func insertDevice(virtual: UInt64, physical: UInt64, write: Bool) -> Bool {
    guard virtual >= root.kernelBase else { return false }
    let leaf = armKernelDevicePage(physical, write: write, layout: layout, format: root.format)
    return leaf != 0 && root.insert(virtual: virtual, physical: physical, leaf: leaf)
  }

  /// `insertDevice` for registers the kernel only reads.
  @_semantics("tarwin.context.any")
  public mutating func insertReadOnlyDevice(virtual: UInt64, physical: UInt64) -> Bool {
    insertDevice(virtual: virtual, physical: physical, write: false)
  }
}

/// The lower-half root in force only while `armEnableTranslation` turns the
/// MMU on (Tarwin §6.6 enters the kernel with it off). It maps the pages
/// holding the enable trampoline at their physical addresses, privileged
/// read-execute and nothing else, so the instruction after the system-control
/// write is fetched through a translation and the trampoline can branch to
/// the kernel's upper-half address. `armRetireTransitionRoot` then replaces
/// it and drops its translations (decision AA-044).
public struct ArmTransitionTranslation: ~Copyable {
  private var root: ArmPrivateRoot
  @_semantics("tarwin.context.any")
  public var physicalRoot: UInt64 { root.physicalRoot }
  @_semantics("tarwin.context.any")
  public var usedPages: Int { root.usedPages }

  // Invariant: Passes the caller's backing unchanged to the private root, which
  // validates it; the caller of this `@unsafe` initializer vouches that it is
  // dedicated, pinned RAM.
  @_semantics("tarwin.context.any")
  @unsafe public init?(backing: UnsafeMutableRawBufferPointer, physical: UInt64,
    layout: ArmPermissionLayout = .direct, format: ArmDescriptorFormat = .bits48) {
    guard
      let root = unsafe ArmPrivateRoot(
        backing: backing, physical: physical, layout: layout, format: format, kernelHalf: false)
    else { return nil }
    self.root = root
  }

  /// Map one 16 KiB page of trampoline code at its own physical address:
  /// privileged read-only and executable, never executable or accessible at
  /// EL0, a guarded branch-target page. The encoding is the kernel text
  /// leaf, which is PIIndex 8 (kernel RX) under permission indirection.
  @_semantics("tarwin.context.any")
  public mutating func insertIdentityCode(physical: UInt64) -> Bool {
    guard physical != 0, physical & 16383 == 0, physical < UInt64(1) << 48 else { return false }
    let leaf = armKernelPage(physical, access: .code, format: root.format)
    return leaf != 0 && root.insert(virtual: physical, physical: physical, leaf: leaf)
  }

  @_semantics("tarwin.context.any")
  public func mapsIdentityCode(_ physical: UInt64) -> Bool {
    physical & 16383 == 0
      && root.mapsExactly(physical, leaf: armKernelPage(physical, access: .code, format: root.format))
  }

  @_semantics("tarwin.context.any")
  public consuming func finish() -> ArmFinishedTransitionRoot? {
    guard usedPages > 1 else { return nil }
    return ArmFinishedTransitionRoot(physical: physicalRoot, format: root.format)
  }
}

public struct ArmFinishedTransitionRoot: ~Copyable {
  public let physical: UInt64
  public let format: ArmDescriptorFormat
  @_semantics("tarwin.context.any")
  fileprivate init(physical: UInt64, format: ArmDescriptorFormat) {
    self.physical = physical; self.format = format
  }
}

/// Finished descriptors, not a runnable process or an ASID allocation.
public struct ArmFinishedUserRoot: ~Copyable {
  public let physical: UInt64
  public let layout: ArmPermissionLayout
  public let format: ArmDescriptorFormat
  @_semantics("tarwin.context.any")
  fileprivate init(physical: UInt64, layout: ArmPermissionLayout, format: ArmDescriptorFormat) {
    self.physical = physical; self.layout = layout; self.format = format
  }
}

public struct ArmFinishedKernelRoot: ~Copyable {
  public let physical: UInt64
  public let layout: ArmPermissionLayout
  public let format: ArmDescriptorFormat
  @_semantics("tarwin.context.any")
  fileprivate init(physical: UInt64, layout: ArmPermissionLayout, format: ArmDescriptorFormat) {
    self.physical = physical; self.layout = layout; self.format = format
  }
}
