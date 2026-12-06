import TarwinArchHostedMachine
import TarwinMM

private struct HostedMirrorTableState {
  var base: UInt64
  var depth: Int
  var active: Bool
}

private struct HostedMirrorGroupKey: Hashable {
  var table: UInt64
  var first: Int
}

private enum HostedMirrorGroupMapping {
  case individuals
  case large
}

private struct HostedMirrorGroupState {
  var base: UInt64
  var depth: Int
  var order: Int
  var mapping: HostedMirrorGroupMapping
}

/// The mirror that turns production radix-table writes into the hosted
/// machine's translation-table operations.
///
/// This is a validation mirror, not a second memory manager. The production
/// `UserPageTable` remains the only radix walker and `DirectMapTableMemory`
/// remains the only owner of table frames. The mirror keeps a shadow of the
/// entries written through the port so it can tell which child tables are
/// reachable: leaves written before their parent table is linked are pending
/// shadow state, not translations; linking the parent publishes the whole
/// subtree, and unlinking it withdraws the whole subtree before the frames
/// can be released. That ordering is what a hardware walker would be able
/// to observe, while the hosted machine's own cache still proves whether the
/// production edit performed the invalidation it owed.
///
/// Physical addresses are interpreted through the same direct map as table
/// memory: every leaf physical address must lie in the direct-mapped range
/// the port was created over. An unrepresentable entry, aliased table,
/// malformed edge or mapping the hosted unit cannot express sets `intact` to
/// false. Once false it never becomes true again, because cache evidence
/// after that point may no longer correspond to the production tables.
final class HostedUserTableMirror<Format: TranslationFormat> {
  let format: Format
  let unit: HostedTranslationUnit
  let table: HostedTranslationTable
  let directMapBase: UInt
  let physicalBase: UInt64
  let physicalEnd: UInt64
  private let entriesPerTable: Int
  private var entries: [UInt64: [UInt64]] = [:]
  private var states: [UInt64: HostedMirrorTableState] = [:]
  private var groups: [HostedMirrorGroupKey: HostedMirrorGroupState] = [:]
  private var root: UInt64?
  private(set) var intact = true

  init?(
    format: Format, unit: HostedTranslationUnit, table: HostedTranslationTable,
    directMapBase: UInt, physicalBase: UInt64, physicalEnd: UInt64
  ) {
    let requiredAlignment = Self.requiredDirectMapAlignment(format: format, unit: unit)
    guard format.pageShift == unit.pageBytes.trailingZeroBitCount,
      format.pageShift == table.pageBytes.trailingZeroBitCount,
      format.levels >= 2, format.levels <= 5, format.indexBits > 0,
      format.indexBits + 3 <= format.pageShift,
      format.userBits == 47,
      format.userBits >= format.pageShift + format.indexBits * (format.levels - 1),
      physicalBase < physicalEnd,
      UInt64(directMapBase) & (requiredAlignment - 1) == physicalBase & (requiredAlignment - 1)
    else { return nil }
    self.format = format
    self.unit = unit
    self.table = table
    self.directMapBase = directMapBase
    self.physicalBase = physicalBase
    self.physicalEnd = physicalEnd
    entriesPerTable = 1 << format.indexBits
  }

  /// The direct-map residue needed for every large translation both the
  /// format can encode and the hosted unit can cache. The hosted machine
  /// models large translations as aligned host memory, so physical alignment
  /// alone is insufficient unless the direct-map base has the same residue.
  private static func requiredDirectMapAlignment(
    format: Format, unit: HostedTranslationUnit
  ) -> UInt64 {
    var order = 0
    let probe = TranslationLeaf(physical: 0, writable: false, executable: false)
    for depth in 0..<format.levels {
      let depthOrder = format.indexBits * depth
      if unit.largePageOrders.contains(depthOrder),
        format.leaf(probe, depth: depth, grouped: false) != 0
      {
        order = max(order, depthOrder)
      }
      let grouped = format.groupEntries(depth: depth)
      if grouped > 1 {
        let groupedOrder = depthOrder + grouped.trailingZeroBitCount
        if unit.largePageOrders.contains(groupedOrder),
          format.leaf(probe, depth: depth, grouped: true) != 0
        {
          order = max(order, groupedOrder)
        }
      }
    }
    return UInt64(unit.pageBytes) << UInt64(order)
  }

  private var rootDepth: Int { format.levels - 1 }
  private var rootEntries: Int {
    1 << (format.userBits - format.pageShift - format.indexBits * (format.levels - 1))
  }

  private func span(depth: Int) -> UInt64 {
    UInt64(1) << UInt64(format.pageShift + format.indexBits * depth)
  }

  private func fail() {
    intact = false
  }

  private func isKernelRootEntry(table: UInt64, index: Int, depth: Int) -> Bool {
    table == root && depth == rootDepth && index >= rootEntries
  }

  /// Registers a zeroed table frame. A reused frame starts with no linkage
  /// state even if its physical address was a table before.
  func allocateTable(_ physical: UInt64) {
    entries[physical] = [UInt64](repeating: 0, count: entriesPerTable)
    states[physical] = nil
  }

  /// Makes the production root reachable at virtual base zero. The mirror
  /// models one user address space; adopting a second live root is evidence
  /// that the composition is not the one this port validates.
  func adoptRoot(_ physical: UInt64) {
    guard entries[physical] != nil else {
      fail()
      return
    }
    if let root, root != physical, states[root]?.active == true {
      fail()
      return
    }
    if root == physical, states[physical]?.active == true { return }
    root = physical
    activateTable(physical, base: 0, depth: rootDepth)
  }

  /// Records one successful radix-entry store and applies its hosted
  /// machine consequence when the entry is reachable.
  func store(table physical: UInt64, index: Int, depth: Int, entry: UInt64) {
    guard var words = entries[physical], index >= 0, index < words.count else {
      fail()
      return
    }
    let old = words[index]
    words[index] = entry
    entries[physical] = words
    guard !isKernelRootEntry(table: physical, index: index, depth: depth) else { return }
    guard let state = states[physical], state.active else { return }
    guard state.depth == depth else {
      fail()
      return
    }
    let base = state.base &+ UInt64(index) &* span(depth: depth)
    withdrawEntry(old, table: physical, index: index, depth: depth, base: base)
    publishEntry(entry, table: physical, index: index, depth: depth, base: base)
  }

  /// Reads back one radix entry, folding in access evidence a hosted CPU
  /// has made since the entry was last written. Real hardware writes that
  /// evidence to the radix memory itself. The hosted machine models it in
  /// its translation table instead, so the mirror returns the logical radix
  /// entry and refreshes its shadow; production stores remain the only
  /// source of every other control bit.
  func load(table physical: UInt64, index: Int, entry: UInt64) -> UInt64 {
    guard entry != 0, let state = states[physical], state.active,
      !isKernelRootEntry(table: physical, index: index, depth: state.depth),
      format.kind(entry, depth: state.depth) == .leaf,
      !format.leafAccessed(entry, depth: state.depth),
      let decoded = format.decode(entry, depth: state.depth, index: index)
    else { return entry }
    let base = state.base &+ UInt64(index) &* span(depth: state.depth)
    guard table.marks(at: base)?.contains(.accessed) == true else { return entry }
    let canonical = format.leaf(decoded.leaf, depth: state.depth, grouped: decoded.grouped)
    let accessBits = canonical & ~format.clearingLeafAccess(canonical, depth: state.depth)
    guard accessBits != 0 else { return entry }
    let marked = entry | accessBits
    if var words = entries[physical], index >= 0, index < words.count {
      words[index] = marked
      entries[physical] = words
    }
    return marked
  }

  /// Withdraws anything still reachable through a table before its frame is
  /// released or reused. Teardown relies on this: `UserPageTable.destroy`
  /// releases interior tables without first zeroing every leaf in them.
  func releaseTable(_ physical: UInt64) {
    if states[physical]?.active == true { deactivateTable(physical) }
    entries[physical] = nil
    states[physical] = nil
    let tableGroups = groups.keys.filter { $0.table == physical }
    for key in tableGroups { groups[key] = nil }
  }

  private func entryKind(_ entry: UInt64, depth: Int) -> TranslationEntryKind? {
    format.kind(entry, depth: depth)
  }

  private func publishEntry(
    _ entry: UInt64, table: UInt64, index: Int, depth: Int, base: UInt64
  ) {
    guard let kind = entryKind(entry, depth: depth) else {
      if entry != 0 { fail() }
      return
    }
    switch kind {
    case .invalid:
      break
    case .leaf:
      publishLeaf(entry, table: table, index: index, depth: depth, base: base)
    case .table:
      guard depth > 0 else {
        fail()
        return
      }
      activateTable(format.tablePhysical(entry), base: base, depth: depth - 1)
    }
  }

  private func withdrawEntry(
    _ entry: UInt64, table: UInt64, index: Int, depth: Int, base: UInt64
  ) {
    guard entry != 0 else { return }
    guard let kind = entryKind(entry, depth: depth) else {
      fail()
      return
    }
    switch kind {
    case .invalid:
      break
    case .leaf:
      withdrawLeaf(entry, table: table, index: index, depth: depth, base: base)
    case .table:
      deactivateTable(format.tablePhysical(entry))
    }
  }

  private func activateTable(_ physical: UInt64, base: UInt64, depth: Int) {
    guard let words = entries[physical] else {
      fail()
      return
    }
    if let old = states[physical], old.active || old.base != base || old.depth != depth {
      fail()
      return
    }
    states[physical] = HostedMirrorTableState(base: base, depth: depth, active: true)
    for index in words.indices {
      guard !isKernelRootEntry(table: physical, index: index, depth: depth) else { continue }
      let entry = words[index]
      let entryBase = base &+ UInt64(index) &* span(depth: depth)
      publishEntry(entry, table: physical, index: index, depth: depth, base: entryBase)
    }
  }

  private func deactivateTable(_ physical: UInt64) {
    guard var state = states[physical], state.active, let words = entries[physical] else { return }
    state.active = false
    states[physical] = state
    for index in words.indices {
      guard !isKernelRootEntry(table: physical, index: index, depth: state.depth) else { continue }
      let entry = words[index]
      let entryBase = state.base &+ UInt64(index) &* span(depth: state.depth)
      withdrawEntry(entry, table: physical, index: index, depth: state.depth, base: entryBase)
    }
  }

  private func order(depth: Int) -> Int { format.indexBits * depth }

  private func hostRange(physical: UInt64, bytes: UInt64) -> UnsafeMutableRawPointer? {
    guard physical >= physicalBase, physical < physicalEnd,
      bytes <= physicalEnd - physical,
      physical - physicalBase <= UInt64(UInt.max - directMapBase)
    else { return nil }
    return UnsafeMutableRawPointer(
      bitPattern: directMapBase + UInt(physical - physicalBase))
  }

  private func hostedAccess(_ leaf: TranslationLeaf) -> HostedUserAccess {
    var access: HostedUserAccess = .read
    if leaf.writable { access.insert(.write) }
    if leaf.executable { access.insert(.execute) }
    if leaf.tagged { access.insert(.tagged) }
    return access
  }

  private func installPlain(
    _ leaf: TranslationLeaf, base: UInt64, depth: Int, accessed: Bool
  ) -> Bool {
    let leafOrder = order(depth: depth)
    let bytes = UInt64(table.pageBytes) << UInt64(leafOrder)
    guard let host = hostRange(physical: leaf.physical, bytes: bytes) else { return false }
    let mapped: Bool
    if leafOrder == 0 {
      mapped = table.map(base, host: host, pageCount: 1, access: hostedAccess(leaf))
    } else if leaf.tagged {
      // The hosted machine models tag checking by the page, never in a
      // large translation. Preserve the translation's reach and access
      // behavior as pages rather than rejecting a legal tagged large leaf.
      mapped = table.map(
        base, host: host, pageCount: 1 << leafOrder, access: hostedAccess(leaf))
    } else {
      guard unit.largePageOrders.contains(leafOrder) else { return false }
      mapped = table.mapLarge(base, host: host, order: leafOrder, access: hostedAccess(leaf))
    }
    guard mapped else { return false }
    if accessed {
      if leafOrder == 0 {
        _ = table.setMarks(.accessed, address: base, pageCount: 1)
      } else if leaf.tagged {
        _ = table.setMarks(.accessed, address: base, pageCount: 1 << leafOrder)
      } else {
        _ = table.setMarksLarge(.accessed, address: base, order: leafOrder)
      }
    }
    return true
  }

  private func removePlain(base: UInt64, depth: Int, individuals: Bool = false) -> Bool {
    let leafOrder = order(depth: depth)
    if leafOrder == 0 {
      return table.unmap(base, pageCount: 1) != nil
    }
    if individuals {
      // As with large withdrawal below, absence is already withdrawn. The
      // page form is used for tagged large leaves because the hosted machine
      // cannot represent tag checking in one large translation.
      _ = table.unmap(base, pageCount: 1 << leafOrder)
      return true
    }
    guard unit.largePageOrders.contains(leafOrder) else { return false }
    // Absence is already the withdrawn state; false means either that or a
    // shape mismatch. Both are harmless here because group and subtree
    // withdrawal may revisit an entry after teardown of a sibling edge.
    _ = table.unmapLarge(base, order: leafOrder)
    return true
  }

  private func publishLeaf(
    _ entry: UInt64, table physical: UInt64, index: Int, depth: Int, base: UInt64
  ) {
    if format.groupEntries(depth: depth) > 1 {
      reevaluateGroup(table: physical, index: index, depth: depth)
      return
    }
    guard let decoded = format.decode(entry, depth: depth, index: index) else {
      fail()
      return
    }
    if !installPlain(decoded.leaf, base: base, depth: depth, accessed: format.leafAccessed(entry, depth: depth)) {
      fail()
    }
  }

  private func withdrawLeaf(
    _ entry: UInt64, table physical: UInt64, index: Int, depth: Int, base: UInt64
  ) {
    if format.groupEntries(depth: depth) > 1 {
      reevaluateGroup(table: physical, index: index, depth: depth)
      return
    }
    guard let decoded = format.decode(entry, depth: depth, index: index) else {
      fail()
      return
    }
    if !removePlain(base: base, depth: depth, individuals: decoded.leaf.tagged) { fail() }
  }

  private func uninstallGroup(_ key: HostedMirrorGroupKey) {
    guard let state = groups[key] else { return }
    switch state.mapping {
    case .individuals:
      let count = 1 << (state.order - order(depth: state.depth))
      for offset in 0..<count {
        _ = removePlain(
          base: state.base &+ UInt64(offset) &* span(depth: state.depth), depth: state.depth)
      }
    case .large:
      _ = table.unmapLarge(state.base, order: state.order)
    }
    groups[key] = nil
  }

  /// Recomputes one hinted group after any entry in it changes. Incomplete
  /// or nonuniform groups remain independent translations; a complete,
  /// contiguous, uniform untagged hinted group becomes the hosted machine's
  /// one large translation. Tagged groups stay as pages because the hosted
  /// machine models tag checking only by the page. This is a conservative
  /// hosted interpretation of the hint:
  /// the intermediate states remain translatable, while the final untagged
  /// state has the cache granularity and conflict behavior the production
  /// tables ask for.
  private func reevaluateGroup(table physical: UInt64, index: Int, depth: Int) {
    let count = format.groupEntries(depth: depth)
    guard count > 1, count & (count - 1) == 0, let words = entries[physical],
      let state = states[physical]
    else {
      fail()
      return
    }
    let first = index & ~(count - 1)
    guard first + count <= words.count else {
      fail()
      return
    }
    let key = HostedMirrorGroupKey(table: physical, first: first)
    uninstallGroup(key)
    guard state.active else { return }

    let groupBase = state.base &+ UInt64(first) &* span(depth: depth)
    let step = span(depth: depth)
    var firstLeaf: TranslationLeaf?
    var completeAndGrouped = true
    var contiguousAndUniform = true
    var anyAccessed = false
    var valid: [(offset: Int, leaf: TranslationLeaf, accessed: Bool)] = []
    for offset in 0..<count {
      let position = first + offset
      let entry = words[position]
      guard format.kind(entry, depth: depth) == .leaf,
        let decoded = format.decode(entry, depth: depth, index: position)
      else {
        completeAndGrouped = false
        continue
      }
      let accessed = format.leafAccessed(entry, depth: depth)
      anyAccessed = anyAccessed || accessed
      valid.append((offset, decoded.leaf, accessed))
      if !decoded.grouped { completeAndGrouped = false }
      if let firstDecoded = firstLeaf {
        var expected = firstDecoded
        let (advance, overflow) = UInt64(offset).multipliedReportingOverflow(by: step)
        let (physical, addOverflow) = firstDecoded.physical.addingReportingOverflow(advance)
        expected.physical = physical
        if overflow || addOverflow || decoded.leaf != expected { contiguousAndUniform = false }
      } else {
        firstLeaf = decoded.leaf
      }
    }

    if completeAndGrouped, contiguousAndUniform, let leaf = firstLeaf, !leaf.tagged {
      let largeOrder = order(depth: depth) + count.trailingZeroBitCount
      let bytes = UInt64(table.pageBytes) << UInt64(largeOrder)
      guard unit.largePageOrders.contains(largeOrder),
        let host = hostRange(physical: leaf.physical, bytes: bytes),
        table.mapLarge(groupBase, host: host, order: largeOrder, access: hostedAccess(leaf))
      else {
        fail()
        return
      }
      if anyAccessed { _ = table.setMarksLarge(.accessed, address: groupBase, order: largeOrder) }
      groups[key] = HostedMirrorGroupState(
        base: groupBase, depth: depth, order: largeOrder, mapping: .large)
      return
    }

    var installed = false
    for piece in valid {
      let base = groupBase &+ UInt64(piece.offset) &* step
      guard installPlain(piece.leaf, base: base, depth: depth, accessed: piece.accessed) else {
        fail()
        return
      }
      installed = true
    }
    if installed {
      groups[key] = HostedMirrorGroupState(
        base: groupBase, depth: depth, order: order(depth: depth) + count.trailingZeroBitCount,
        mapping: .individuals)
    }
  }
}

/// Table memory for running tarwin-mm's production `UserPageTable` over a
/// hosted machine's translation cache.
///
/// The type composes production `DirectMapTableMemory` with
/// `HostedUserTableMirror`. Allocation, clearing, gated stores and
/// invalidation therefore keep their production implementation and cost;
/// after every successful store the mirror makes the corresponding hosted
/// table edit. Loads are the opposite half of access evidence alone: when a
/// hosted CPU walk marks a hosted translation accessed, the mirror folds that
/// mark into the logical radix entry the production aging scan reads. Call
/// `adoptUserRoot` with the root `UserPageTable` allocated before installing
/// the hosted table on a CPU. Until then child-table writes are only
/// shadowed, exactly as unreachable radix entries are invisible to a hardware
/// walker.
///
/// The direct-mapped physical range must describe memory that remains valid
/// for every table and leaf frame used through this value. The hosted machine
/// dereferences those host addresses when a test accesses user memory. A
/// malformed mirror edge sets `intact` false; the radix memory itself still
/// reports the production edit result, but translation-cache evidence must be
/// discarded rather than silently treated as meaningful.
public struct HostedUserTableMemory<
  Format: TranslationFormat,
  Frames: TableFrameSource & ~Copyable,
  Writer: TableEntryWriter & ~Copyable,
  Invalidator: TranslationInvalidator & ~Copyable
>: TranslationTableMemory, ~Copyable {
  /// The production table-memory implementation used for frame ownership,
  /// entry access, gated stores and invalidation ordering.
  public var direct: DirectMapTableMemory<Frames, Writer, Invalidator>
  /// Cache-mirror health: false is terminal evidence that hosted table state
  /// may no longer be the production radix state.
  public var intact: Bool { mirror.intact }
  private let mirror: HostedUserTableMirror<Format>

  /// Creates table memory over the same physical/direct-map geometry as
  /// `DirectMapTableMemory`. `hostedTable` must have been made by `unit` and
  /// must use the same page size as `format`; it is the machine-visible table
  /// installed in the unit after the production root is adopted. For every
  /// large translation format and unit share, the direct-map base and
  /// physical base must have the same residue modulo that translation's size:
  /// the hosted model needs the host address of an architecturally aligned
  /// large frame to carry the same alignment.
  @unsafe public init?(
    format: Format,
    unit: HostedTranslationUnit,
    hostedTable: HostedTranslationTable,
    frames: consuming Frames,
    writer: consuming Writer,
    invalidator: consuming Invalidator,
    directMapBase: UInt,
    physicalBase: UInt64,
    physicalEnd: UInt64
  ) {
    guard
      let mirror = HostedUserTableMirror(
        format: format, unit: unit, table: hostedTable,
        directMapBase: directMapBase, physicalBase: physicalBase, physicalEnd: physicalEnd),
      let direct = unsafe DirectMapTableMemory(
        frames: frames, writer: writer, invalidator: invalidator,
        directMapBase: directMapBase, physicalBase: physicalBase,
        physicalEnd: physicalEnd, pageShift: format.pageShift, indexBits: format.indexBits)
    else { return nil }
    self.direct = direct
    self.mirror = mirror
  }

  /// The number of live production table frames.
  public var liveTables: Int { direct.liveTables }
  /// The peak number of live production table frames.
  public var peakTables: Int { direct.peakTables }
  /// Invalidations issued through the production table memory.
  public var invalidations: UInt64 { direct.invalidations }

  /// Adopts the root frame returned by `UserPageTable.init`. Call exactly
  /// once for one address space, before hosted CPUs install the table.
  public func adoptUserRoot(_ root: UInt64) {
    mirror.adoptRoot(root)
  }

  public mutating func allocateTable() -> UInt64? {
    guard let physical = direct.allocateTable() else { return nil }
    mirror.allocateTable(physical)
    return physical
  }

  public mutating func releaseTable(_ physical: UInt64) {
    mirror.releaseTable(physical)
    direct.releaseTable(physical)
  }

  public func load(table: UInt64, index: Int) -> UInt64 {
    mirror.load(table: table, index: index, entry: direct.load(table: table, index: index))
  }

  public mutating func store(table: UInt64, index: Int, depth: Int, entry: UInt64) -> Bool {
    guard direct.store(table: table, index: index, depth: depth, entry: entry) else { return false }
    mirror.store(table: table, index: index, depth: depth, entry: entry)
    return true
  }

  public mutating func invalidate(base: UInt64, size: UInt64, tables: Bool) {
    direct.invalidate(base: base, size: size, tables: tables)
  }
}
