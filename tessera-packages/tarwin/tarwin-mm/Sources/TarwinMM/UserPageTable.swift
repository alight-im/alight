import KCore

// §13.1, §13.2, §13.4, §13.5: the translation tables of one user address
// space while it runs. `UserAddressSpace` decides what a fault publishes and
// which extents may become large pages; this is where those decisions become
// table entries hardware walks: tables are added as faults reach new ranges,
// leaves are published, write-protected and removed, large pages are merged
// from base pages and split back, and every change of an entry a walker
// could have cached is followed (or, where the architecture requires it,
// preceded) by its invalidation.
//
// The type knows the shape of a radix table and the order of stores and
// invalidations. It knows no entry encoding and touches no memory: the
// encodings are a `TranslationFormat` (aarch64, x64 and rv64 in
// `tarwin-mm/ports`, over the architecture packages' own encoders), and
// table pages, entry loads, entry stores (the gated writer of §25.2.1) and
// invalidation are a `TranslationTableMemory` the composition supplies.

public enum TranslationEntryKind: UInt8, Equatable, Sendable {
  case invalid = 0
  case table = 1
  case leaf = 2
}

/// Write evidence of one translation grain. `untracked` is the historical
/// conservative form: memory management accounts a writable publication as
/// written because the architecture entry cannot distinguish later writes.
/// `clean` and `dirty` are the two states of a dirty-tracked writable leaf:
/// publication starts clean, hardware or the architecture's accounting fault
/// makes the first write dirty, and a memory-management scan consumes dirty
/// evidence by re-arming the leaf to clean. The state belongs to the whole
/// leaf's translation grain; a large leaf's dirty evidence is not evidence of
/// which constituent base page was written.
public enum TranslationDirtyState: UInt8, Equatable, Sendable {
  case untracked = 0
  case clean = 1
  case dirty = 2
}

/// What one leaf grants, independent of its size and encoding. `physical`
/// is the address of the entry's own extent.
public struct TranslationLeaf: Equatable, Sendable {
  public var physical: UInt64
  public var writable: Bool
  public var executable: Bool
  public var cachePolicy: MemoryCachePolicy
  /// The page carries memory tags (§13.11).
  public var tagged: Bool
  /// Write evidence ownership of this translation. A format whose dirty
  /// tracking is enabled publishes writable ordinary data leaves in `clean`
  /// form even when the caller leaves this field `untracked`; explicit state
  /// is for decoding and reconstructing an existing leaf.
  public var dirtyState: TranslationDirtyState

  public init(
    physical: UInt64, writable: Bool, executable: Bool,
    cachePolicy: MemoryCachePolicy = .writeBack, tagged: Bool = false,
    dirtyState: TranslationDirtyState = .untracked
  ) {
    self.physical = physical
    self.writable = writable
    self.executable = executable
    self.cachePolicy = cachePolicy
    self.tagged = tagged
    self.dirtyState = dirtyState
  }
}

/// One architecture's user translation: its geometry and its entry
/// encodings. Depth 0 is the last level (base pages); the root is at depth
/// `levels - 1`.
public protocol TranslationFormat {
  var architecture: MemoryArchitecture { get }
  /// log2 of the base page and of a table page.
  var pageShift: Int { get }
  /// log2 of the entries in one table.
  var indexBits: Int { get }
  var levels: Int { get }
  /// The user range is `0 ..< 2^userBits`.
  var userBits: Int { get }
  /// Entries that form one large translation through a hint on each of them
  /// (aarch64's contiguous bit, rv64's Svnapot) at `depth`; 0 where the
  /// architecture has none.
  func groupEntries(depth: Int) -> Int
  /// Where a transparent large-page kind lives: the depth of its entries
  /// and whether it is a hinted group there (else one leaf).
  func largePage(_ kind: LargePageKind) -> (depth: Int, grouped: Bool)?
  /// Nil is a reserved encoding or one Tarwin never writes.
  func kind(_ entry: UInt64, depth: Int) -> TranslationEntryKind?
  func table(physical: UInt64) -> UInt64
  func tablePhysical(_ entry: UInt64) -> UInt64
  /// The leaf entry for `leaf` at `depth`; `grouped` gives it the group
  /// hint. 0 when the architecture has no such leaf.
  func leaf(_ leaf: TranslationLeaf, depth: Int, grouped: Bool) -> UInt64
  /// What a leaf entry grants. `index` is the entry's position in its
  /// table: a hinted entry of rv64 holds its group's address, and its own
  /// extent follows from where it stands.
  func decode(_ entry: UInt64, depth: Int, index: Int) -> (leaf: TranslationLeaf, grouped: Bool)?
  /// Whether a valid entry stored over an invalid one that walkers can
  /// reach must be followed by an invalidation, because a processor may
  /// have cached that the entry was invalid (rv64 without Svvptc).
  var newEntryNeedsInvalidation: Bool { get }
  /// Whether replacing the valid entry `old` by the valid entry `new` must
  /// go through an invalid entry and a completed invalidation, because the
  /// two may never be usable at once.
  func replacementNeedsBreak(old: UInt64, new: UInt64, depth: Int) -> Bool
  /// Whether a leaf entry's hardware access evidence is set (x64 and rv64's
  /// accessed bit, aarch64's access flag). Only meaningful when `kind` says
  /// the entry is a leaf. The bit is set when the leaf is published: the
  /// fault itself is an access. Thereafter hardware, or a hart that faults
  /// instead of updating it and whose fault republishes the leaf, is the
  /// evidence the aging scan collects.
  func leafAccessed(_ entry: UInt64, depth: Int) -> Bool
  /// The same leaf entry with only its access evidence clear. Every other
  /// bit — the translation, permissions, memory type, tag bit, software
  /// bits and the architecture's reserved or implemented bits — is kept.
  /// The result must differ from `entry` whenever `leafAccessed` is true.
  func clearingLeafAccess(_ entry: UInt64, depth: Int) -> UInt64
  /// Whether this format publishes writable ordinary data leaves in
  /// dirty-tracked form. This is an encoding-mode fact of the format, never
  /// silent degradation: a caller can require exact write evidence only when
  /// it is true. Device memory, executable memory and permission-indirect
  /// aarch64 tables remain untracked because the architecture has no such
  /// ordinary-writable encoding for them.
  var dirtyTracking: Bool { get }
  /// The same dirty-tracked leaf re-armed clean after memory management has
  /// consumed its write evidence. Every translation, permission, memory type,
  /// tag bit, access bit and software bit is preserved. Zero is refusal: an
  /// untracked leaf must never silently acquire tracking after writes software
  /// did not observe.
  func clearingLeafDirty(_ entry: UInt64, depth: Int) -> UInt64
  /// The exact entry transition represented by an architecture access/dirty
  /// accounting fault, or zero when `access`/`cause` is not explained by the
  /// current entry's evidence state alone. x64 has no software transition
  /// because its walker always updates the bits; aarch64 uses the direct
  /// dirty-state permission fault; rv64 uses the Svade translation fault whose
  /// enabled-Svadu form is the same architectural state machine.
  func accessDirtyFaultTransition(
    _ entry: UInt64, depth: Int, access: PageFaultAccess, cause: PageFaultCause
  ) -> UInt64
}

extension TranslationFormat {
  /// Formats without a dirty-state encoding are conservatively untracked.
  /// They must not invent write evidence or an accounting-fault transition.
  public var dirtyTracking: Bool { false }
  public func clearingLeafDirty(_ entry: UInt64, depth: Int) -> UInt64 { 0 }
  public func accessDirtyFaultTransition(
    _ entry: UInt64, depth: Int, access: PageFaultAccess, cause: PageFaultCause
  ) -> UInt64 { 0 }
}

/// The memory behind a translation table. `table` arguments are the
/// physical addresses `allocateTable` returned.
public protocol TranslationTableMemory: ~Copyable {
  /// A zero-filled table page, or nil when no frame is free.
  mutating func allocateTable() -> UInt64?
  /// Return a table page no entry names and no walker can still reach.
  mutating func releaseTable(_ physical: UInt64)
  func load(table: UInt64, index: Int) -> UInt64
  /// Store one entry through the gated writer (§25.2.1). False is the
  /// writer's refusal.
  mutating func store(table: UInt64, index: Int, depth: Int, entry: UInt64) -> Bool
  /// Remove every cached translation of `[base, base + size)` in this
  /// address space from every processor, and return when that is complete.
  /// `tables` says cached table entries of the range go too.
  mutating func invalidate(base: UInt64, size: UInt64, tables: Bool)
}

public enum TranslationEditResult: UInt8, Equatable, Sendable {
  case done = 0
  /// The tables already said so; nothing was stored or invalidated.
  case unchanged = 1
  /// A table page was needed and none was free. Nothing changed that a
  /// retry after reclamation does not repeat.
  case noMemory = 2
  /// The request is not one this address space can hold: outside the user
  /// range, misaligned, writable and executable at once, not encodable, or
  /// (for a promotion) not what the tables hold.
  case invalid = 3
  /// The gated writer refused a store, or a table holds an entry this
  /// kernel never writes. The tables are not to be trusted further.
  case refused = 4
}

public struct TranslationLookup: Equatable, Sendable {
  /// The base page containing the address.
  public let leaf: TranslationLeaf
  /// Bytes the translation holding it covers: the base page, or the large
  /// page.
  public let size: UInt64
}

public struct UserPageTable<Format: TranslationFormat>: ~Copyable {
  public let format: Format
  /// Physical address of the root table: what the processor's root register
  /// and a device's PASID entry (§13.12) are given.
  public let root: UInt64
  /// Table pages this address space holds, the root included. They are
  /// kernel memory charged to the process (§13.13).
  public private(set) var tablePages: Int

  /// Entries loaded and stored by the most recent operation: evidence that
  /// its cost follows what it changes, not what the address space holds.
  public private(set) var lastLoads = 0
  public private(set) var lastStores = 0

  public init?<Memory: TranslationTableMemory & ~Copyable>(
    format: Format, memory: inout Memory
  ) {
    guard format.levels >= 2, format.levels <= 5, format.indexBits > 0, format.pageShift >= 12,
      format.userBits >= format.pageShift + format.indexBits * (format.levels - 1),
      format.userBits <= format.pageShift + format.indexBits * format.levels,
      let root = memory.allocateTable()
    else { return nil }
    self.format = format
    self.root = root
    tablePages = 1
  }

  public var tableBytes: UInt64 { UInt64(tablePages) << UInt64(format.pageShift) }
  public var pageSize: UInt64 { UInt64(1) << UInt64(format.pageShift) }

  private var entries: Int { 1 << format.indexBits }
  /// Entries of the root that belong to user space. On x64 and rv64 the
  /// rest of the root is the kernel's half, which the composition fills
  /// through `adoptKernelHalf` and this type never reads, changes or
  /// releases.
  private var rootEntries: Int {
    1 << (format.userBits - format.pageShift - format.indexBits * (format.levels - 1))
  }
  private var rootDepth: Int { format.levels - 1 }

  /// Bytes one entry at `depth` translates.
  public func span(depth: Int) -> UInt64 {
    UInt64(1) << UInt64(format.pageShift + format.indexBits * depth)
  }

  private func index(_ address: UInt64, depth: Int) -> Int {
    Int((address >> UInt64(format.pageShift + format.indexBits * depth)) & UInt64(entries - 1))
  }

  private func inUserRange(_ base: UInt64, _ size: UInt64) -> Bool {
    let limit = UInt64(1) << UInt64(format.userBits)
    return size != 0 && base < limit && size <= limit - base
      && (base | size) & (pageSize - 1) == 0
  }

  private mutating func load<Memory: TranslationTableMemory & ~Copyable>(
    _ memory: inout Memory, _ table: UInt64, _ index: Int
  ) -> UInt64 {
    lastLoads += 1
    return memory.load(table: table, index: index)
  }

  private mutating func store<Memory: TranslationTableMemory & ~Copyable>(
    _ memory: inout Memory, _ table: UInt64, _ index: Int, _ depth: Int, _ entry: UInt64
  ) -> Bool {
    lastStores += 1
    return memory.store(table: table, index: index, depth: depth, entry: entry)
  }

  private mutating func release<Memory: TranslationTableMemory & ~Copyable>(
    _ memory: inout Memory, _ table: UInt64
  ) {
    memory.releaseTable(table)
    tablePages -= 1
  }

  /// A valid entry has just been stored over an invalid one walkers could
  /// reach.
  private func settle<Memory: TranslationTableMemory & ~Copyable>(
    _ memory: inout Memory, base: UInt64, size: UInt64, tables: Bool
  ) {
    if format.newEntryNeedsInvalidation {
      memory.invalidate(base: base, size: size, tables: tables)
    }
  }

  /// Change one reachable entry from `old` to `new` in the order the
  /// architecture requires. `tables` is whether `old` is a table.
  private mutating func replace<Memory: TranslationTableMemory & ~Copyable>(
    _ memory: inout Memory, table: UInt64, index: Int, depth: Int, base: UInt64,
    old: UInt64, new: UInt64, oldKind: TranslationEntryKind
  ) -> Bool {
    if old == new { return true }
    let size = span(depth: depth)
    if oldKind == .invalid {
      guard store(&memory, table, index, depth, new) else { return false }
      settle(&memory, base: base, size: size, tables: depth > 0)
      return true
    }
    let tables = oldKind == .table
    if new == 0 || tables || format.replacementNeedsBreak(old: old, new: new, depth: depth) {
      guard store(&memory, table, index, depth, 0) else { return false }
      memory.invalidate(base: base, size: size, tables: tables)
      if new == 0 { return true }
      guard store(&memory, table, index, depth, new) else { return false }
      settle(&memory, base: base, size: size, tables: depth > 0)
      return true
    }
    guard store(&memory, table, index, depth, new) else { return false }
    memory.invalidate(base: base, size: size, tables: false)
    return true
  }

  /// Replace the large leaf at (`table`, `index`, `depth`) by a table of
  /// the next smaller leaves that grant the same.
  private mutating func split<Memory: TranslationTableMemory & ~Copyable>(
    _ memory: inout Memory, table: UInt64, index: Int, depth: Int, base: UInt64, entry: UInt64
  ) -> TranslationEditResult {
    guard depth >= 1, let decoded = format.decode(entry, depth: depth, index: index) else {
      return .refused
    }
    var piece = decoded.leaf
    guard format.leaf(piece, depth: depth - 1, grouped: false) != 0 else { return .refused }
    guard let child = memory.allocateTable() else { return .noMemory }
    tablePages += 1
    let step = span(depth: depth - 1)
    var position = 0
    while position < entries {
      // The child is not reachable yet: these stores need no invalidation.
      guard
        store(
          &memory, child, position, depth - 1,
          format.leaf(piece, depth: depth - 1, grouped: false))
      else { return .refused }
      piece.physical += step
      position += 1
    }
    guard
      replace(
        &memory, table: table, index: index, depth: depth, base: base, old: entry,
        new: format.table(physical: child), oldKind: .leaf)
    else { return .refused }
    return .done
  }

  /// Take the group hint off the group holding entry `index` of a table at
  /// `depth`. The hinted entries are one translation, so all of them are
  /// invalidated before any is stored again.
  private mutating func ungroup<Memory: TranslationTableMemory & ~Copyable>(
    _ memory: inout Memory, table: UInt64, index: Int, depth: Int, address: UInt64
  ) -> TranslationEditResult {
    let count = format.groupEntries(depth: depth)
    guard count > 1 else { return .refused }
    let first = index & ~(count - 1)
    let step = span(depth: depth)
    let base = (address & ~(step - 1)) - UInt64(index - first) * step
    var position = first
    while position < first + count {
      let entry = load(&memory, table, position)
      guard let decoded = format.decode(entry, depth: depth, index: position), decoded.grouped
      else { return .refused }
      position += 1
    }
    // Decode before breaking: an rv64 entry's own address is not in a
    // broken entry. The leaves are rebuilt from the first one.
    guard
      var piece = format.decode(load(&memory, table, first), depth: depth, index: first)?.leaf
    else { return .refused }
    position = first
    while position < first + count {
      guard store(&memory, table, position, depth, 0) else { return .refused }
      position += 1
    }
    memory.invalidate(base: base, size: step * UInt64(count), tables: false)
    position = first
    while position < first + count {
      guard store(&memory, table, position, depth, format.leaf(piece, depth: depth, grouped: false))
      else { return .refused }
      piece.physical += step
      position += 1
    }
    settle(&memory, base: base, size: step * UInt64(count), tables: false)
    return .done
  }

  /// The deepest entry that translates `address`, found by walking tables
  /// from the root, and not below `floor`.
  private mutating func walk<Memory: TranslationTableMemory & ~Copyable>(
    _ memory: inout Memory, _ address: UInt64, floor: Int = 0
  ) -> (table: UInt64, depth: Int, entry: UInt64, kind: TranslationEntryKind)? {
    var table = root
    var depth = rootDepth
    while true {
      let entry = load(&memory, table, index(address, depth: depth))
      guard let kind = format.kind(entry, depth: depth) else { return nil }
      if kind != .table || depth == floor { return (table, depth, entry, kind) }
      guard depth > 0 else { return nil }
      table = format.tablePhysical(entry)
      depth -= 1
    }
  }

  // MARK: Publishing

  /// Publish the base-page translation a resolved fault asks for (§13.5):
  /// afterwards `virtual` translates to exactly `leaf`. Missing tables are
  /// added; a different leaf already there (a copy-on-write copy, a write
  /// upgrade) is replaced; a large page that already says the same is left
  /// whole, and one that says anything else is split first.
  public mutating func publish<Memory: TranslationTableMemory & ~Copyable>(
    virtual: UInt64, leaf: TranslationLeaf, memory: inout Memory
  ) -> TranslationEditResult {
    lastLoads = 0
    lastStores = 0
    let new = format.leaf(leaf, depth: 0, grouped: false)
    guard inUserRange(virtual, pageSize), leaf.physical & (pageSize - 1) == 0,
      !(leaf.writable && leaf.executable), new != 0
    else { return .invalid }
    while true {
      guard let found = walk(&memory, virtual) else { return .refused }
      let position = index(virtual, depth: found.depth)
      let base = virtual & ~(span(depth: found.depth) - 1)
      switch found.kind {
      case .table:
        return .refused
      case .invalid:
        if found.depth == 0 {
          guard store(&memory, found.table, position, 0, new) else { return .refused }
          settle(&memory, base: base, size: pageSize, tables: false)
          return .done
        }
        return addPath(
          &memory, table: found.table, index: position, depth: found.depth, virtual: virtual,
          leaf: new)
      case .leaf:
        guard let old = format.decode(found.entry, depth: found.depth, index: position) else {
          return .refused
        }
        if found.depth > 0 {
          var page = old.leaf
          page.physical += virtual - base
          // Compared as encodings: two policies may be one memory type.
          if format.leaf(page, depth: 0, grouped: false) == new { return .unchanged }
          let result = split(
            &memory, table: found.table, index: position, depth: found.depth, base: base,
            entry: found.entry)
          guard result == .done else { return result }
          continue
        }
        if old.grouped {
          if format.leaf(old.leaf, depth: 0, grouped: false) == new { return .unchanged }
          let result = ungroup(
            &memory, table: found.table, index: position, depth: 0, address: virtual)
          guard result == .done else { return result }
          continue
        }
        if found.entry == new { return .unchanged }
        // Publication input is owner intent, not evidence of whether writes
        // already happened. Replacing a leaf whose machine dirty state is
        // still live would erase that state; the owner must consume it first
        // (or replay the exact dirty leaf through a split/reconstruction).
        guard old.leaf.dirtyState != .dirty else { return .refused }
        return replace(
          &memory, table: found.table, index: position, depth: 0, base: base, old: found.entry,
          new: new, oldKind: .leaf) ? .done : .refused
      }
    }
  }

  /// Consume one architecture access/dirty accounting fault in place.
  /// `.done` means the entry now contains the exact architectural transition
  /// and the faulting instruction may be resumed. `.unchanged` means the
  /// fault is not such an accounting fault — there is no leaf, the entry is
  /// not in the state the architecture would update, or the access is a real
  /// permission/translation failure — so the ordinary fault resolver must
  /// classify it. `.refused` is table corruption or a gated-writer refusal.
  ///
  /// The update is deliberately performed before object-fault resolution: a
  /// dirty-state fault already proves that the mapping and leaf grant the
  /// write, so resolving backing again could republish the still-clean form
  /// and make the instruction fault forever. The edit is a live leaf edit
  /// with the same invalidation discipline as every other rights/evidence
  /// change.
  public mutating func consumeAccessDirtyFault<Memory: TranslationTableMemory & ~Copyable>(
    virtual: UInt64, access: PageFaultAccess, cause: PageFaultCause,
    memory: inout Memory
  ) -> TranslationEditResult {
    lastLoads = 0
    lastStores = 0
    guard inUserRange(virtual, pageSize), let found = walk(&memory, virtual),
      found.kind == .leaf
    else { return .unchanged }
    let position = index(virtual, depth: found.depth)
    let updated = format.accessDirtyFaultTransition(
      found.entry, depth: found.depth, access: access, cause: cause)
    guard updated != 0 else { return .unchanged }
    let base = virtual & ~(span(depth: found.depth) - 1)
    return replace(
      &memory, table: found.table, index: position, depth: found.depth, base: base,
      old: found.entry, new: updated, oldKind: .leaf) ? .done : .refused
  }

  /// Add the `depth` tables missing below the invalid entry (`table`,
  /// `index`) and the leaf in the last of them. Every table is taken before
  /// anything is stored, and the entry that makes them reachable is stored
  /// last, so a walker sees either nothing or the whole path.
  private mutating func addPath<Memory: TranslationTableMemory & ~Copyable>(
    _ memory: inout Memory, table: UInt64, index position: Int, depth: Int, virtual: UInt64,
    leaf: UInt64
  ) -> TranslationEditResult {
    var added = InlineArray<5, UInt64>(repeating: 0)
    var count = 0
    while count < depth {
      guard let page = memory.allocateTable() else {
        while count > 0 {
          count -= 1
          memory.releaseTable(added[count])
        }
        return .noMemory
      }
      added[count] = page
      count += 1
    }
    tablePages += depth
    // added[i] is the table at depth i.
    guard store(&memory, added[0], index(virtual, depth: 0), 0, leaf) else { return .refused }
    var level = 1
    while level < depth {
      guard
        store(
          &memory, added[level], index(virtual, depth: level), level,
          format.table(physical: added[level - 1]))
      else { return .refused }
      level += 1
    }
    guard store(&memory, table, position, depth, format.table(physical: added[depth - 1]))
    else { return .refused }
    let size = span(depth: depth)
    settle(&memory, base: virtual & ~(size - 1), size: size, tables: true)
    return .done
  }

  // MARK: Removing and write-protecting

  /// Release every table below `table` (a table at `depth`) and the table
  /// itself. Nothing reaches them any more. The way down is kept in this
  /// frame, one position per level.
  private mutating func releaseSubtree<Memory: TranslationTableMemory & ~Copyable>(
    _ memory: inout Memory, table: UInt64, depth: Int
  ) -> Bool {
    var tables = InlineArray<5, UInt64>(repeating: 0)
    var next = InlineArray<5, Int>(repeating: 0)
    var level = depth
    tables[level] = table
    while true {
      if level == 0 || next[level] == (level == rootDepth ? rootEntries : entries) {
        release(&memory, tables[level])
        if level == depth { return true }
        level += 1
        continue
      }
      let entry = load(&memory, tables[level], next[level])
      next[level] += 1
      guard let kind = format.kind(entry, depth: level) else { return false }
      if kind == .table {
        level -= 1
        tables[level] = format.tablePhysical(entry)
        next[level] = 0
      }
    }
  }

  private mutating func tableIsEmpty<Memory: TranslationTableMemory & ~Copyable>(
    _ memory: inout Memory, _ table: UInt64
  ) -> Bool {
    var position = 0
    while position < entries {
      if load(&memory, table, position) != 0 { return false }
      position += 1
    }
    return true
  }

  /// Release every table the removal of `[base, base + size)` left empty.
  /// The descent is depth-first and iterative (section 8.1 rule 5): the
  /// fixed arrays hold one position per radix level. A subtree wholly inside
  /// the removed range cannot hold a live leaf any more, so it is cut off at
  /// its top and released in one pass. Boundary subtrees are examined after
  /// their children; one whose remaining entries were all inside the range
  /// is then empty even though part of its span was never mapped.
  private mutating func pruneRange<Memory: TranslationTableMemory & ~Copyable>(
    _ memory: inout Memory, base: UInt64, size: UInt64
  ) -> Bool {
    let end = base + size
    var tables = InlineArray<5, UInt64>(repeating: 0)
    var bases = InlineArray<5, UInt64>(repeating: 0)
    var next = InlineArray<5, Int>(repeating: 0)
    var depth = rootDepth
    tables[depth] = root
    while true {
      let count = depth == rootDepth ? rootEntries : entries
      if next[depth] == count {
        if depth == rootDepth { return true }
        let child = tables[depth]
        let childBase = bases[depth]
        let childSpan = span(depth: depth + 1)
        depth += 1
        guard tableIsEmpty(&memory, child) else { continue }
        guard store(&memory, tables[depth], next[depth] - 1, depth, 0) else { return false }
        memory.invalidate(base: childBase, size: childSpan, tables: true)
        release(&memory, child)
        continue
      }

      let position = next[depth]
      next[depth] += 1
      let extent = span(depth: depth)
      let entryBase = bases[depth] + UInt64(position) * extent
      let entryEnd = entryBase + extent
      if entryEnd <= base || entryBase >= end { continue }
      let entry = load(&memory, tables[depth], position)
      guard let kind = format.kind(entry, depth: depth) else { return false }
      guard kind == .table else { continue }
      guard depth > 0 else { return false }
      let child = format.tablePhysical(entry)
      if entryBase >= base && entryEnd <= end {
        // Removal has already broken every leaf below this entry. Cut the
        // subtree off before invalidating it, then release the frames with
        // no second descent from the root.
        guard store(&memory, tables[depth], position, depth, 0) else { return false }
        memory.invalidate(base: entryBase, size: extent, tables: true)
        guard releaseSubtree(&memory, table: child, depth: depth - 1) else { return false }
        continue
      }
      if depth == 1 {
        // A last-level table has no child structure to inspect. It survives
        // only while one of its leaf entries outside the removed range is
        // still present.
        guard tableIsEmpty(&memory, child) else { continue }
        guard store(&memory, tables[depth], position, depth, 0) else { return false }
        memory.invalidate(base: entryBase, size: extent, tables: true)
        release(&memory, child)
        continue
      }
      depth -= 1
      tables[depth] = child
      bases[depth] = entryBase
      next[depth] = 0
    }
  }

  private enum RangeEdit {
    case remove
    case revokeWrite
    case revokeExecute
    case revokeWriteOrExecute

    var write: Bool { self == .revokeWrite || self == .revokeWriteOrExecute }
    var execute: Bool { self == .revokeExecute || self == .revokeWriteOrExecute }
  }

  /// Remove every translation of `[base, base + size)`. On return no
  /// processor holds one, so the frames behind them may be given to
  /// someone else. Tables the range leaves empty are released.
  public mutating func remove<Memory: TranslationTableMemory & ~Copyable>(
    base: UInt64, size: UInt64, memory: inout Memory
  ) -> TranslationEditResult {
    let result = edit(.remove, base: base, size: size, memory: &memory)
    guard result == .done else { return result }
    guard pruneRange(&memory, base: base, size: size) else { return .refused }
    return result
  }

  /// Take the write permission off every translation of the range (a
  /// copy-on-write snapshot, `Memory.protect`). On return no processor can
  /// write through one.
  public mutating func revokeWrite<Memory: TranslationTableMemory & ~Copyable>(
    base: UInt64, size: UInt64, memory: inout Memory
  ) -> TranslationEditResult {
    edit(.revokeWrite, base: base, size: size, memory: &memory)
  }

  /// Take the execute permission off every translation of the range
  /// (`Memory.protect`). On return no processor can execute through one.
  public mutating func revokeExecute<Memory: TranslationTableMemory & ~Copyable>(
    base: UInt64, size: UInt64, memory: inout Memory
  ) -> TranslationEditResult {
    edit(.revokeExecute, base: base, size: size, memory: &memory)
  }

  /// Take the write and execute permissions off every translation of the
  /// range. Read authority remains; Tarwin's W^X rule means no live leaf
  /// needs more than one of the two revoked bits, but malformed already-live
  /// entries lose both rather than retaining either.
  public mutating func revokeWriteOrExecute<Memory: TranslationTableMemory & ~Copyable>(
    base: UInt64, size: UInt64, memory: inout Memory
  ) -> TranslationEditResult {
    edit(.revokeWriteOrExecute, base: base, size: size, memory: &memory)
  }

  private mutating func edit<Memory: TranslationTableMemory & ~Copyable>(
    _ operation: RangeEdit, base: UInt64, size: UInt64, memory: inout Memory
  ) -> TranslationEditResult {
    lastLoads = 0
    lastStores = 0
    guard inUserRange(base, size) else { return .invalid }
    let end = base + size
    var address = base
    // Leaves changed in place are invalidated together, once, before return.
    var staleBase: UInt64 = 0
    var staleEnd: UInt64 = 0
    var outcome = TranslationEditResult.unchanged
    // The last-level table the walk last reached, so a run of pages in one
    // table costs one load each instead of a walk from the root.
    var leafTable: UInt64 = 0
    var leafTableBase: UInt64 = 0
    var haveLeafTable = false
    let leafTableSpan = span(depth: 1)
    while address < end {
      var found: (table: UInt64, depth: Int, entry: UInt64, kind: TranslationEntryKind)
      if haveLeafTable && address - leafTableBase < leafTableSpan && address >= leafTableBase {
        let entry = load(&memory, leafTable, index(address, depth: 0))
        guard let kind = format.kind(entry, depth: 0) else { outcome = .refused; break }
        found = (leafTable, 0, entry, kind)
      } else {
        guard let walked = walk(&memory, address) else { outcome = .refused; break }
        found = walked
        haveLeafTable = found.depth == 0
        if haveLeafTable {
          leafTable = found.table
          leafTableBase = address & ~(leafTableSpan - 1)
        }
      }
      let extent = span(depth: found.depth)
      let entryBase = address & ~(extent - 1)
      let position = index(address, depth: found.depth)
      let whole = entryBase == address && end - address >= extent
      if found.kind == .invalid {
        address = entryBase + extent
        continue
      }
      if found.kind == .table {
        // walk stops at a table only below depth 0, which has none.
        outcome = .refused
        break
      }
      guard let decoded = format.decode(found.entry, depth: found.depth, index: position) else {
        outcome = .refused
        break
      }
      if operation == .remove || operation.write {
        // Removal and write withdrawal are the edits after which no dirty-
        // tracked writable encoding remains. The owner must consume dirty
        // evidence first; this table layer has nowhere to put that fact and
        // refuses rather than losing a write.
        guard decoded.leaf.dirtyState != .dirty else { outcome = .refused; break }
      }
      if operation != .remove {
        let writes = operation.write && decoded.leaf.writable
        let executes = operation.execute && decoded.leaf.executable
        if !writes && !executes {
          address = entryBase + extent
          continue
        }
      }
      if !whole {
        // A large page the range only partly covers becomes small ones.
        let result = split(
          &memory, table: found.table, index: position, depth: found.depth, base: entryBase,
          entry: found.entry)
        guard result == .done else { outcome = result; break }
        haveLeafTable = false
        continue
      }
      if decoded.grouped {
        // A group the range removes whole is cleared entry by entry: its
        // frames are not reused before the invalidation below. Any other
        // change to a group first makes it ordinary pages.
        let group = extent * UInt64(format.groupEntries(depth: found.depth))
        let groupBase = address & ~(group - 1)
        if operation != .remove || groupBase < base || end - groupBase < group {
          let result = ungroup(
            &memory, table: found.table, index: position, depth: found.depth, address: address)
          guard result == .done else { outcome = result; break }
          continue
        }
      }
      if operation != .remove {
        var leaf = decoded.leaf
        if operation.write {
          // Dirty evidence cannot be discarded by a permission edit. The
          // translation owner must consume and re-arm it first; only a clean
          // tracked leaf may end its tracking ownership as it becomes
          // read-only.
          guard leaf.dirtyState != .dirty else { outcome = .refused; break }
          leaf.writable = false
          leaf.dirtyState = .untracked
        }
        if operation.execute { leaf.executable = false }
        let new = format.leaf(leaf, depth: found.depth, grouped: false)
        guard new != 0 else { outcome = .refused; break }
        if format.replacementNeedsBreak(old: found.entry, new: new, depth: found.depth) {
          guard
            replace(
              &memory, table: found.table, index: position, depth: found.depth, base: entryBase,
              old: found.entry, new: new, oldKind: .leaf)
          else { outcome = .refused; break }
          outcome = .done
          address = entryBase + extent
          continue
        }
        guard store(&memory, found.table, position, found.depth, new) else {
          outcome = .refused
          break
        }
      } else {
        guard store(&memory, found.table, position, found.depth, 0) else {
          outcome = .refused
          break
        }
      }
      if staleEnd == 0 { staleBase = entryBase }
      staleEnd = entryBase + extent
      outcome = .done
      address = entryBase + extent
    }
    if staleEnd != 0 {
      memory.invalidate(base: staleBase, size: staleEnd - staleBase, tables: false)
    }
    return outcome
  }

  // MARK: Large pages

  /// Merge the base translations of a proved extent into one large
  /// translation (§13.2). The proof is memory management's (`UserAddressSpace`
  /// produced it from the mapping and its frames); the tables are checked
  /// against it all the same, and an extent whose entries are not all
  /// present, consecutive in physical memory, aligned and alike is left as
  /// it is.
  public mutating func promote<Memory: TranslationTableMemory & ~Copyable>(
    _ proof: LargePagePromotionProof, memory: inout Memory
  ) -> TranslationEditResult {
    lastLoads = 0
    lastStores = 0
    guard let place = format.largePage(proof.kind), inUserRange(proof.base, proof.size) else {
      return .invalid
    }
    let childDepth = place.grouped ? place.depth : place.depth - 1
    guard childDepth >= 0 else { return .invalid }
    let count = place.grouped ? format.groupEntries(depth: place.depth) : entries
    let step = span(depth: childDepth)
    guard count > 1, step * UInt64(count) == proof.size, proof.base & (proof.size - 1) == 0
    else { return .invalid }
    guard let found = walk(&memory, proof.base, floor: place.depth) else { return .refused }
    guard found.depth == place.depth else { return .invalid }
    let position = index(proof.base, depth: place.depth)
    let children: UInt64
    let first: Int
    if place.grouped {
      children = found.table
      first = position
    } else {
      if found.kind == .leaf { return .unchanged }
      guard found.kind == .table else { return .invalid }
      children = format.tablePhysical(found.entry)
      first = 0
    }
    var merged = TranslationLeaf(physical: 0, writable: false, executable: false)
    var alreadyGrouped = true
    var offset = 0
    while offset < count {
      let entry = load(&memory, children, first + offset)
      guard let kind = format.kind(entry, depth: childDepth) else { return .refused }
      guard kind == .leaf else { return .invalid }
      guard let decoded = format.decode(entry, depth: childDepth, index: first + offset) else {
        return .refused
      }
      if !decoded.grouped { alreadyGrouped = false }
      if offset == 0 {
        merged = decoded.leaf
        guard merged.physical & (proof.size - 1) == 0 else { return .invalid }
      } else {
        var expected = merged
        expected.physical += UInt64(offset) * step
        guard decoded.leaf == expected else { return .invalid }
      }
      offset += 1
    }
    if place.grouped {
      if alreadyGrouped { return .unchanged }
      guard format.leaf(merged, depth: place.depth, grouped: true) != 0 else { return .invalid }
      offset = 0
      while offset < count {
        guard store(&memory, children, first + offset, place.depth, 0) else { return .refused }
        offset += 1
      }
      memory.invalidate(base: proof.base, size: proof.size, tables: false)
      offset = 0
      while offset < count {
        guard
          store(
            &memory, children, first + offset, place.depth,
            format.leaf(merged, depth: place.depth, grouped: true))
        else { return .refused }
        merged.physical += step
        offset += 1
      }
      settle(&memory, base: proof.base, size: proof.size, tables: false)
      return .done
    }
    let block = format.leaf(merged, depth: place.depth, grouped: false)
    guard block != 0 else { return .invalid }
    guard
      replace(
        &memory, table: found.table, index: position, depth: place.depth, base: proof.base,
        old: found.entry, new: block, oldKind: .table)
    else { return .refused }
    release(&memory, children)
    return .done
  }

  /// Split whatever large translations overlap `[base, base + size)` back
  /// into base pages that grant the same (§13.2), for the operations that
  /// are about to treat the pages of the range differently.
  public mutating func splitLargePages<Memory: TranslationTableMemory & ~Copyable>(
    base: UInt64, size: UInt64, memory: inout Memory
  ) -> TranslationEditResult {
    lastLoads = 0
    lastStores = 0
    guard inUserRange(base, size) else { return .invalid }
    let end = base + size
    var address = base
    var outcome = TranslationEditResult.unchanged
    while address < end {
      guard let found = walk(&memory, address) else { return .refused }
      let extent = span(depth: found.depth)
      let entryBase = address & ~(extent - 1)
      let position = index(address, depth: found.depth)
      if found.kind == .leaf && found.depth > 0 {
        let result = split(
          &memory, table: found.table, index: position, depth: found.depth, base: entryBase,
          entry: found.entry)
        guard result == .done else { return result }
        outcome = .done
        continue
      }
      if found.kind == .leaf {
        guard let decoded = format.decode(found.entry, depth: 0, index: position) else {
          return .refused
        }
        if decoded.grouped {
          let result = ungroup(&memory, table: found.table, index: position, depth: 0, address: address)
          guard result == .done else { return result }
          outcome = .done
          let group = extent * UInt64(format.groupEntries(depth: 0))
          address = (address & ~(group - 1)) + group
          continue
        }
        // Ungrouped base pages: nothing large before the next table.
        let table = span(depth: 1)
        let groupCount = format.groupEntries(depth: 0)
        let stride = groupCount > 1 ? extent * UInt64(groupCount) : table
        address = (address & ~(stride - 1)) + stride
        continue
      }
      address = entryBase + extent
    }
    return outcome
  }

  // MARK: Access aging

  /// Collect and clear the hardware access evidence of every leaf of the
  /// user half, visiting `(virtual, physical, size)` once for each leaf whose
  /// evidence was set. The scan is the compressed-memory aging epoch's way
  /// of seeing uses the fault path does not: a processor walks these tables
  /// without calling the memory manager, so section 13.6's coldness order
  /// would otherwise age a hot page exactly as a cold one.
  ///
  /// Every cleared entry is invalidated before return: a walker may still
  /// hold the more permissive accessed form until then, and an extra access
  /// through it is conservative but never wrong. The scan invalidates the
  /// user range once rather than once a leaf. Hardware or the access-flag
  /// fault path sets the evidence again on the next use. Entries this
  /// kernel never writes make the tables untrusted exactly as they do every
  /// other edit. The work is the table entries; an aging epoch necessarily
  /// reads what it ages.
  public mutating func clearAccessedLeaves<Memory: TranslationTableMemory & ~Copyable>(
    memory: inout Memory, visit: (UInt64, UInt64, UInt64) -> Void
  ) -> TranslationEditResult {
    scanLeafEvidence(memory: &memory, consumeDirty: false) { virtual, physical, size, accessed, _ in
      if accessed { visit(virtual, physical, size) }
      return true
    }
  }

  /// Collect access and dirty evidence in one table walk. The visitor receives
  /// `(virtual, physical, size, accessed, dirty)` for every leaf that carried
  /// either kind of evidence. `dirty` is the evidence of the whole translation
  /// grain named by `size`: for a large leaf it means a write somewhere in
  /// that grain, never which constituent base page was written. The leaf is
  /// re-armed clean in the same serialized scan, so a later write is observed
  /// again; an untracked leaf never has its write state inferred.
  ///
  /// Access aging may use the narrower `clearAccessedLeaves` without consuming
  /// dirty evidence. Consumers that need both must use this scan: running the
  /// two scans separately would cost a second walk and could erase the race
  /// between evidence collection and re-arming.
  public mutating func collectAccessAndDirtyEvidence<Memory: TranslationTableMemory & ~Copyable>(
    memory: inout Memory,
    visit: (UInt64, UInt64, UInt64, Bool, Bool) -> Bool
  ) -> TranslationEditResult {
    scanLeafEvidence(memory: &memory, consumeDirty: true, visit: visit)
  }

  private mutating func scanLeafEvidence<Memory: TranslationTableMemory & ~Copyable>(
    memory: inout Memory, consumeDirty: Bool,
    visit: (UInt64, UInt64, UInt64, Bool, Bool) -> Bool
  ) -> TranslationEditResult {
    lastLoads = 0
    lastStores = 0
    var tables = InlineArray<5, UInt64>(repeating: 0)
    var next = InlineArray<5, Int>(repeating: 0)
    var bases = InlineArray<5, UInt64>(repeating: 0)
    var level = rootDepth
    tables[level] = root
    var changed = false
    while true {
      let count = level == rootDepth ? rootEntries : entries
      if next[level] == count {
        if level == rootDepth { break }
        level += 1
        continue
      }
      let position = next[level]
      next[level] += 1
      let entry = load(&memory, tables[level], position)
      guard let kind = format.kind(entry, depth: level) else { return .refused }
      let entryBase = bases[level] + UInt64(position) * span(depth: level)
      switch kind {
      case .invalid:
        continue
      case .table:
        guard level > 0 else { return .refused }
        level -= 1
        tables[level] = format.tablePhysical(entry)
        bases[level] = entryBase
        next[level] = 0
      case .leaf:
        let accessed = format.leafAccessed(entry, depth: level)
        guard accessed || consumeDirty else { continue }
        guard let decoded = format.decode(entry, depth: level, index: position) else {
          return .refused
        }
        let dirty = consumeDirty && decoded.leaf.dirtyState == .dirty
        guard accessed || dirty else { continue }
        var cleared = entry
        // Re-arm dirty before access aging clears the access bit: rv64's
        // architectural re-arm contract requires the accessed-plus-dirty form
        // a write update produces. Neither operation alters the other's bit.
        if dirty {
          let rearmed = format.clearingLeafDirty(cleared, depth: level)
          guard rearmed != 0, rearmed != cleared else { return .refused }
          cleared = rearmed
        }
        if accessed {
          let aged = format.clearingLeafAccess(cleared, depth: level)
          guard aged != cleared else { return .refused }
          cleared = aged
        }
        // Consume the evidence before re-arming it. A consumer refusal leaves
        // this leaf's dirty state intact; failing after the store would make
        // the same write invisible to every later epoch.
        guard visit(entryBase, decoded.leaf.physical, span(depth: level), accessed, dirty),
          cleared != entry, store(&memory, tables[level], position, level, cleared)
        else {
          return .refused
        }
        changed = true
      }
    }
    guard changed else { return .unchanged }
    memory.invalidate(base: 0, size: UInt64(1) << UInt64(format.userBits), tables: false)
    return .done
  }

  /// Consume and re-arm dirty evidence of every dirty-tracked leaf whose
  /// translation intersects `[base, base + size)`. The visitor receives the
  /// whole leaf grain `(virtual, physical, size)`, not merely the overlap,
  /// because one large leaf's dirty bit cannot name a constituent base page.
  /// False from the visitor leaves that leaf's evidence intact and fails the
  /// scan. Entries outside the range are neither decoded nor changed. This is
  /// the evidence-consume step required before write authority or the whole
  /// translation is withdrawn: aarch64 and x64 have no ordinary read-only
  /// leaf encoding that can carry their live dirty bit onward.
  public mutating func consumeDirtyEvidence<Memory: TranslationTableMemory & ~Copyable>(
    base: UInt64, size: UInt64, memory: inout Memory,
    visit: (UInt64, UInt64, UInt64) -> Bool
  ) -> TranslationEditResult {
    lastLoads = 0
    lastStores = 0
    guard inUserRange(base, size) else { return .invalid }
    let end = base + size
    var address = base
    var staleBase: UInt64 = 0
    var staleEnd: UInt64 = 0
    var outcome = TranslationEditResult.unchanged
    while address < end {
      guard let found = walk(&memory, address) else { return .refused }
      let extent = span(depth: found.depth)
      let entryBase = address & ~(extent - 1)
      if found.kind != .leaf {
        address = entryBase + extent
        continue
      }
      let position = index(address, depth: found.depth)
      guard let decoded = format.decode(found.entry, depth: found.depth, index: position)
      else { return .refused }
      if decoded.leaf.dirtyState == .dirty {
        let rearmed = format.clearingLeafDirty(found.entry, depth: found.depth)
        guard rearmed != 0, rearmed != found.entry,
          visit(entryBase, decoded.leaf.physical, extent),
          store(&memory, found.table, position, found.depth, rearmed)
        else { return .refused }
        if staleEnd == 0 { staleBase = entryBase }
        staleEnd = entryBase + extent
        outcome = .done
      }
      address = entryBase + extent
    }
    if staleEnd != 0 {
      memory.invalidate(base: staleBase, size: staleEnd - staleBase, tables: false)
    }
    return outcome
  }

  // MARK: Reading

  /// What the tables translate `address` to, as a walker would find it.
  public mutating func lookup<Memory: TranslationTableMemory & ~Copyable>(
    _ address: UInt64, memory: inout Memory
  ) -> TranslationLookup? {
    lastLoads = 0
    guard address < UInt64(1) << UInt64(format.userBits), let found = walk(&memory, address),
      found.kind == .leaf,
      let decoded = format.decode(
        found.entry, depth: found.depth, index: index(address, depth: found.depth))
    else { return nil }
    let extent = span(depth: found.depth)
    var leaf = decoded.leaf
    leaf.physical += (address & (extent - 1)) & ~(pageSize - 1)
    let size = decoded.grouped ? extent * UInt64(format.groupEntries(depth: found.depth)) : extent
    return TranslationLookup(leaf: leaf, size: size)
  }

  // MARK: The kernel's half

  /// Entries of the root above the user range: the kernel's half on x64
  /// and rv64, where one root translates both. Zero on aarch64, whose user
  /// root translates user addresses only.
  public var kernelRootEntries: Int { entries - rootEntries }

  /// Give the root the kernel's half: entry `rootEntries + i` becomes
  /// `entry(i)`, the same position of the kernel's template root, for
  /// every `i` below `kernelRootEntries`. The composition calls this once,
  /// before the root is installed on any processor, with the entries of a
  /// template whose top-level tables no longer change (a kernel table
  /// added below them is then seen through every root). The entries are
  /// stored as given, through the table memory's writer, and are never
  /// read back, changed or released by this type. False is the writer's
  /// refusal: the root must not be installed.
  public mutating func adoptKernelHalf<Memory: TranslationTableMemory & ~Copyable>(
    memory: inout Memory, entry: (Int) -> UInt64
  ) -> Bool {
    lastLoads = 0
    lastStores = 0
    var position = 0
    while position < kernelRootEntries {
      guard store(&memory, root, rootEntries + position, rootDepth, entry(position)) else {
        return false
      }
      position += 1
    }
    return true
  }

  // MARK: Teardown

  /// Release every table of an address space that has ended. The caller
  /// has invalidated the whole context and no processor runs in it.
  public consuming func destroy<Memory: TranslationTableMemory & ~Copyable>(
    memory: inout Memory
  ) -> Bool {
    releaseSubtree(&memory, table: root, depth: rootDepth)
  }
}
