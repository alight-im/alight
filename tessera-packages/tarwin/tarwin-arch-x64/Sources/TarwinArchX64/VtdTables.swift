import KCore

/// Storage for an unpublished Intel VT-d second-level translation root.
/// Same 4 KiB four-level walk discipline as the user builder but the leaf
/// permissions are device read/write only: no user bit, no execute, no PAT.
/// Never alias or activate a root in build; the caller owns the contiguous
/// pinned arena for the domain's lifetime and stops every DMA requester
/// throughout every edit.
@safe
private struct VtdPrivateRoot: ~Copyable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  let physicalRoot: UInt64
  let totalPages: Int
  private(set) var usedPages: Int

  // Invariant: The guard proved a non-nil 8-byte-aligned base and a whole
  // number of 4 KiB pages, so binding the bytes to `UInt64` and zeroing them
  // stays inside the backing. The caller of this `@unsafe` initializer
  // vouches the arena is pinned, exclusively owned for the domain's lifetime
  // and at `physical`.
  @_semantics("tarwin.context.any")
  @unsafe init?(backing: UnsafeMutableRawBufferPointer, physical: UInt64) {
    guard let ptr = backing.baseAddress, UInt(bitPattern: ptr) & 7 == 0,
      backing.count >= 4096, backing.count & 4095 == 0,
      physical != 0, physical & 4095 == 0, physical < 1 << 48,
      UInt64(backing.count) <= (1 << 48) - physical
    else { return nil }
    unsafe self.words = unsafe backing.bindMemory(to: UInt64.self)
    unsafe self.words.initialize(repeating: 0)
    self.physicalRoot = physical
    self.totalPages = backing.count / 4096
    self.usedPages = 1
  }

  // Intermediate entries carry both read and write permission: VT-d
  // permissions are the AND of all levels, and restricting a subtree is the
  // leaf's exact job, never a partial-installation shortcut.
  @_semantics("tarwin.context.any")
  private func childIndex(_ descriptor: UInt64) -> UInt64? {
    guard descriptor & 4095 == 3, descriptor >= physicalRoot + 3 else { return nil }
    let child = (descriptor - 3 - physicalRoot) >> 12
    guard child < UInt64(usedPages) else { return nil }
    return child
  }

  /// Count the table pages one insertion would allocate, validating the
  /// complete existing path before any write.  VT-d mappings always continue
  /// to the final level, so an absent link at level L needs exactly L new
  /// table pages below it.  The preflight preserves the type's non-mutating
  /// failure contract even when the arena is nearly full.
  // Invariant: `table` is 0 or a `childIndex` result, which is below
  // `usedPages`, and `usedPages` never exceeds `words.count / 512`; a walk
  // index is below 512, so every cell read is inside `words`.
  @_semantics("tarwin.context.any")
  private func missingTablesForInsert(iova: UInt64) -> Int? {
    var table: UInt64 = 0
    for level in stride(from: UInt8(3), through: 1, by: -1) {
      let cell = Int(table) * 512 + Int(x64WalkIndex(iova, levelFromLeaf: level, la57: false))
      let value = unsafe words[cell]
      if value == 0 { return Int(level) }
      guard let child = childIndex(value), child > table else { return nil }
      table = child
    }
    let entry = Int(table) * 512 + Int(x64WalkIndex(iova, levelFromLeaf: 0, la57: false))
    return unsafe words[entry] == 0 ? 0 : nil
  }

  // Invariant: `table` is 0, a `childIndex` result (below `usedPages`) or the
  // next unused page, which the preflight proved exists (`missingTables <=
  // words.count / 512 - usedPages`); a walk index is below 512, so every cell
  // read or written is inside `words`.
  @_semantics("tarwin.context.any")
  mutating func insert(iova: UInt64, leaf: UInt64) -> Bool {
    guard iova & 4095 == 0, leaf != 0,
      let missingTables = missingTablesForInsert(iova: iova),
      unsafe missingTables <= words.count / 512 - usedPages
    else { return false }
    var table: UInt64 = 0
    for level in stride(from: UInt8(3), through: 1, by: -1) {
      let cell = Int(table) * 512 + Int(x64WalkIndex(iova, levelFromLeaf: level, la57: false))
      let value = unsafe words[cell]
      if value != 0 {
        guard let child = childIndex(value), child > table else { return false }
        table = child
      } else {
        table = UInt64(usedPages)
        usedPages += 1
        unsafe words[cell] = physicalRoot + table * 4096 + 3
      }
    }
    let entry = Int(table) * 512 + Int(x64WalkIndex(iova, levelFromLeaf: 0, la57: false))
    guard unsafe words[entry] == 0 else { return false }
    unsafe words[entry] = leaf
    return true
  }

  // Invariant: `table` is 0 or a `childIndex` result, which is below
  // `usedPages`, and `usedPages` never exceeds `words.count / 512`; a walk
  // index is below 512, so the cell read is inside `words`.
  @_semantics("tarwin.context.any")
  func leafCell(_ iova: UInt64) -> Int? {
    var table: UInt64 = 0
    for level in stride(from: UInt8(3), through: 1, by: -1) {
      let link = unsafe words[Int(table) * 512 + Int(x64WalkIndex(iova, levelFromLeaf: level, la57: false))]
      if link == 0 { return -1 }
      guard let child = childIndex(link), child > table else { return nil }
      table = child
    }
    return Int(table) * 512 + Int(x64WalkIndex(iova, levelFromLeaf: 0, la57: false))
  }

  // Invariant: A non-negative `leafCell` result is `table * 512 + index` with
  // `table` below `usedPages` and `index` below 512, inside `words`.
  @_semantics("tarwin.context.any")
  func leafValue(_ iova: UInt64) -> UInt64? {
    guard iova & 4095 == 0, let cell = leafCell(iova), cell >= 0, unsafe words[cell] != 0 else { return nil }
    return unsafe words[cell]
  }

  /// Clear one published leaf and answer its retired value. A leaf with
  /// neither read nor write permission is architecturally not present, so
  /// zeroing the cell is the complete table-side retirement; the unit's
  /// cached copy dies with the page-selective IOTLB invalidation the caller
  /// issues before the frame's pin is released. Intermediate tables stay
  /// allocated: the arena is owned for the domain's whole lifetime and an
  /// emptied link's children cannot return to the bump frontier, so no
  /// reclamation is ever correct here. A malformed walk refuses without
  /// changing any cell.
  // Invariant: A non-negative `leafCell` result is `table * 512 + index` with
  // `table` below `usedPages` and `index` below 512, inside `words`; the
  // write touches exactly that one cell.
  @_semantics("tarwin.context.any")
  mutating func removeLeaf(_ iova: UInt64) -> UInt64? {
    guard let cell = leafCell(iova), cell >= 0, unsafe words[cell] != 0 else { return nil }
    let retired = unsafe words[cell]
    unsafe words[cell] = 0
    return retired
  }
}

/// A VT-d second-level translation root for one isolation domain. IOVA space
/// is the DMA aperture, not a process address space: bit 47 and above is
/// never a valid device input here.
public struct VtdTranslation: ~Copyable {
  private var root: VtdPrivateRoot
  public let apertureLimit: UInt64
  @_semantics("tarwin.context.any")
  public var physicalRoot: UInt64 { root.physicalRoot }
  @_semantics("tarwin.context.any")
  public var usedPages: Int { root.usedPages }

  /// apertureLimit is the firmware-reported guest address width (DMAR
  /// addressBits), never an invented reach.
  // Invariant: Passes the caller's arena to the private root's `@unsafe`
  // initializer, which validates it; the caller of this `@unsafe` initializer
  // vouches the arena is pinned, exclusively owned for the domain's lifetime
  // and at `physical`.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    backing: UnsafeMutableRawBufferPointer, physical: UInt64, apertureLimit: UInt64
  ) {
    guard apertureLimit >= 1 << 32, apertureLimit <= 1 << 48, apertureLimit & 4095 == 0,
      let root = unsafe VtdPrivateRoot(backing: backing, physical: physical)
    else { return nil }
    self.root = root
    self.apertureLimit = apertureLimit
  }

  @_semantics("tarwin.context.any")
  public consuming func finish() -> VtdFinishedRoot? {
    guard usedPages > 1 else { return nil }
    return VtdFinishedRoot(physical: physicalRoot)
  }

  /// VT-d second-level leaf: read permission bit 0, write permission bit 1,
  /// address in bits [51:12]. Write-only is a valid mapping — a device
  /// producing into memory never needs to read it. Permissions 1/2/3 only.
  @_semantics("tarwin.context.any")
  public static func leaf(physical: UInt64, permissions: UInt64) -> UInt64 {
    guard physical != 0, physical & 4095 == 0, physical < 1 << 48,
      permissions >= 1, permissions <= 3
    else { return 0 }
    return physical | permissions
  }

  /// Install one 4 KiB device leaf. The pin owner supplies the physical
  /// frame; an error changes neither the tables nor arena capacity.
  @_semantics("tarwin.context.any")
  public mutating func insert(iova: UInt64, physical: UInt64, permissions: UInt64) -> Bool {
    guard iova < apertureLimit, iova >= 4096 else { return false }
    let leaf = Self.leaf(physical: physical, permissions: permissions)
    guard leaf != 0 else { return false }
    // The translation arena itself is unreachable by devices.
    guard physical < root.physicalRoot
      || physical >= root.physicalRoot + UInt64(root.totalPages) * 4096
    else { return false }
    return root.insert(iova: iova, leaf: leaf)
  }

  /// Retire one 4 KiB device leaf, answering the exact leaf value that was
  /// published or nil when nothing was. The answer binds the retirement to
  /// the pin owner: the caller compares the returned frame against the pin it
  /// is releasing, issues the page-selective IOTLB invalidation of
  /// `x64IotlbInvalidation` for exactly this IOVA, and only then releases the
  /// frame. A refusal (misaligned or never-valid IOVA, absent mapping or a
  /// malformed walk) changes no table cell, so a failed retirement never
  /// half-unmaps. The removable IOVA domain is exactly the insertable one.
  /// The retired entry can be inserted again afterwards; no device may touch
  /// the aperture between the clear and the invalidation completing.
  @_semantics("tarwin.context.any")
  public mutating func remove(iova: UInt64) -> UInt64? {
    guard iova & 4095 == 0, iova < apertureLimit, iova >= 4096 else { return nil }
    return root.removeLeaf(iova)
  }

  /// Read the published leaf back through the walk, for composition audit
  /// and retirement decisions.
  @_semantics("tarwin.context.any")
  public func leaf(_ iova: UInt64) -> UInt64? {
    root.leafValue(iova)
  }
}

/// Finished descriptors, not an activated context entry or IOTLB state.
public struct VtdFinishedRoot: ~Copyable {
  public let physical: UInt64
  @_semantics("tarwin.context.any")
  fileprivate init(physical: UInt64) {
    self.physical = physical
  }
}
