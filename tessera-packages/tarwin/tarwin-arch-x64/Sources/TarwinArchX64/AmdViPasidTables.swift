/// AMD-Vi PASID context-table (guest CR3 table) structure and ownership
/// state machine. These tables select the processor-format page-table root
/// used for one PASID. They are architectural memory, not policy: PASID
/// allocation, process-root pinning, privileged-request exclusion and the
/// invalidation chain that makes a detached PASID reusable remain composition
/// obligations.
///
/// The encoding is deliberately strict. A present table link or context entry
/// is exactly a nonzero aligned AMD-Vi structure address plus the valid bit;
/// a detached context is exactly that same address with the valid bit clear.
/// Any other nonzero value is damage evidence, never a partially valid table.

/// Decomposition of one PASID through the architectural GLX table shape.
/// `tableLevels` is the encoded level count of the device-table entry: zero
/// means the root page directly holds context entries, one adds one
/// intermediate nine-bit level and two adds two. Twenty bits is the
/// architectural PASID wire width, so the third form already reaches every
/// representable PASID.
public struct X64AmdViPasidSlots: Equatable, Sendable {
  public let pasid: UInt32
  public let tableLevels: UInt8

  /// The number of PASID bits representable by one GLX shape, capped at the
  /// architectural twenty-bit wire width.
  @_semantics("tarwin.context.any")
  public static func widthBits(tableLevels: UInt8) -> UInt8? {
    guard tableLevels <= 2 else { return nil }
    let bits = UInt32(tableLevels) + 1
    return UInt8(min(UInt32(20), bits * 9))
  }

  /// The smallest GLX shape that can represent `pasidBits` meaningful PASID
  /// bits. Widths outside the architectural one-to-twenty-bit wire contract
  /// are malformed machine evidence. This calculation chooses table geometry;
  /// it does not prove that a unit's GLX feature field supports that shape.
  @_semantics("tarwin.context.any")
  public static func minimumTableLevels(pasidBits: UInt8) -> UInt8? {
    guard pasidBits >= 1, pasidBits <= 20 else { return nil }
    var levels = UInt8(0)
    while let width = widthBits(tableLevels: levels), width < pasidBits {
      levels += 1
    }
    return levels
  }

  @_semantics("tarwin.context.any")
  public init?(pasid: UInt32, tableLevels: UInt8) {
    guard let width = Self.widthBits(tableLevels: tableLevels), width != 0,
      pasid < (UInt32(1) << width)
    else { return nil }
    self.pasid = pasid
    self.tableLevels = tableLevels
  }

  /// The nine-bit index used at one walk position. `level` counts downward
  /// exactly as the architecture walk does: the root uses `tableLevels`, and
  /// the final context-table page uses level zero.
  @_semantics("tarwin.context.any")
  public func index(level: UInt8) -> UInt16? {
    guard level <= tableLevels else { return nil }
    return UInt16((pasid >> (UInt32(level) * 9)) & 511)
  }

  @_semantics("tarwin.context.any")
  public var leafIndex: UInt16? { index(level: 0) }
}

/// One validated PASID context-table entry. Architecturally intermediate
/// table links and final guest-CR3 pointers use the same present shape; the
/// walk position, not extra software bits in the entry, decides which meaning
/// it has.
public struct X64AmdViPasidContextEntry: Equatable, Sendable {
  public let rawValue: UInt64

  public static let valid: UInt64 = 1
  public static let addressMask: UInt64 = 0x000f_ffff_ffff_f000

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  private static func makePresent(_ root: UInt64) -> Self? {
    guard x64AmdViStructureAddressValid(root, bytes: 4096) else { return nil }
    return Self(rawValue: root | valid)
  }

  /// A link to the next PASID context-table page.
  @_semantics("tarwin.context.any")
  public static func tableLink(to table: UInt64) -> Self? {
    makePresent(table)
  }

  /// A final pointer to the processor-format page-table root of one PASID.
  @_semantics("tarwin.context.any")
  public static func context(root: UInt64) -> Self? {
    makePresent(root)
  }

  /// The nonzero not-present quarantine image of a detached context. The
  /// root remains identifiable for exact invalidation and reuse admission.
  @_semantics("tarwin.context.any")
  public static func detached(root: UInt64) -> Self? {
    guard x64AmdViStructureAddressValid(root, bytes: 4096) else { return nil }
    return Self(rawValue: root)
  }

  @_semantics("tarwin.context.any")
  public var isPresent: Bool { rawValue & Self.valid != 0 }

  @_semantics("tarwin.context.any")
  public var address: UInt64 { rawValue & Self.addressMask }

  /// Whether the present entry is exactly the narrow architectural shape
  /// Tarwin writes. Reserved or softwired bits are not ignored because they
  /// could alter walk behavior on another unit.
  @_semantics("tarwin.context.any")
  public func validPresent() -> Bool {
    isPresent && rawValue == address | Self.valid
      && x64AmdViStructureAddressValid(address, bytes: 4096)
  }
}

/// What one final PASID context cell holds after a validated walk.
/// `detached` is quarantined ownership evidence, never vacancy.
public enum X64AmdViPasidContextState: Equatable, Sendable {
  case vacant
  case live(root: UInt64)
  case detached(root: UInt64)
  case damaged
}

@safe
private struct AmdViPasidRoot: ~Copyable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  let physicalRoot: UInt64
  let totalPages: Int
  let tableLevels: UInt8
  private(set) var usedPages: Int

  // Invariant: The guard proved a non-nil 8-byte-aligned base and a whole
  // number of 4 KiB pages, so binding the bytes to `UInt64` and zeroing them
  // stays inside the backing. The caller of this `@unsafe` initializer
  // vouches the arena is pinned, physically contiguous, exclusively owned for
  // the PASID table's lifetime and starts at `physical`.
  @_semantics("tarwin.context.any")
  @unsafe init?(backing: UnsafeMutableRawBufferPointer, physical: UInt64, tableLevels: UInt8) {
    guard tableLevels <= 2, let ptr = backing.baseAddress, UInt(bitPattern: ptr) & 7 == 0,
      backing.count >= 4096, backing.count & 4095 == 0,
      x64AmdViStructureAddressValid(physical, bytes: UInt64(backing.count))
    else { return nil }
    unsafe self.words = unsafe backing.bindMemory(to: UInt64.self)
    unsafe self.words.initialize(repeating: 0)
    physicalRoot = physical
    totalPages = backing.count / 4096
    self.tableLevels = tableLevels
    usedPages = 1
  }

  @_semantics("tarwin.context.any")
  private static func cell(table: UInt64, index: UInt16) -> Int {
    Int(table) * 512 + Int(index)
  }

  /// Decode one intermediate-table link and translate its target into the
  /// arena-local page index. Children are allocated monotonically after their
  /// parents; requiring that ordering makes a corrupted sideways or backward
  /// link damage evidence rather than a cycle the walker follows.
  // Invariant: A successful result is below `usedPages`, hence below
  // `words.count / 512`.
  @_semantics("tarwin.context.any")
  private func childIndex(_ descriptor: UInt64, after table: UInt64) -> UInt64? {
    let entry = X64AmdViPasidContextEntry(rawValue: descriptor)
    guard entry.validPresent(), entry.address >= physicalRoot + 4096 else { return nil }
    let child = (entry.address - physicalRoot) >> 12
    guard child > table, child < UInt64(usedPages) else { return nil }
    return child
  }

  /// Count how many table pages insertion needs, validating the complete
  /// existing path before the first mutation. Zero means the final context
  /// cell already exists and is vacant; nil means an occupied or damaged path.
  // Invariant: `table` is zero or a validated child below `usedPages`; every
  // index is below 512, so reads stay inside `words`.
  @_semantics("tarwin.context.any")
  private func missingTablesForInsert(slots: X64AmdViPasidSlots) -> Int? {
    var table: UInt64 = 0
    var level = slots.tableLevels
    while level > 0 {
      guard let index = slots.index(level: level) else { return nil }
      let raw = unsafe words[Self.cell(table: table, index: index)]
      if raw == 0 { return Int(level) }
      guard let child = childIndex(raw, after: table) else { return nil }
      table = child
      level -= 1
    }
    guard let leafIndex = slots.leafIndex else { return nil }
    return unsafe words[Self.cell(table: table, index: leafIndex)] == 0 ? 0 : nil
  }

  /// Insert one prevalidated context entry. Preflight proves capacity and
  /// the entire existing path, so the writes below never widen, overwrite or
  /// repair an occupied cell.
  // Invariant: `table` is zero, a validated child below `usedPages`, or the
  // bump-frontier page whose existence the capacity guard proved; every
  // computed cell is inside `words`.
  @_semantics("tarwin.context.any")
  mutating func insert(slots: X64AmdViPasidSlots, contextRoot: UInt64) -> Bool {
    guard let missingTables = missingTablesForInsert(slots: slots),
      unsafe missingTables <= words.count / 512 - usedPages,
      let context = X64AmdViPasidContextEntry.context(root: contextRoot)
    else { return false }
    var table: UInt64 = 0
    var level = slots.tableLevels
    while level > 0 {
      guard let index = slots.index(level: level) else { return false }
      let cell = Self.cell(table: table, index: index)
      let raw = unsafe words[cell]
      if raw == 0 {
        let child = UInt64(usedPages)
        usedPages += 1
        let target = physicalRoot + child * 4096
        guard let link = X64AmdViPasidContextEntry.tableLink(to: target) else { return false }
        unsafe words[cell] = link.rawValue
        table = child
      } else {
        guard let child = childIndex(raw, after: table) else { return false }
        table = child
      }
      level -= 1
    }
    guard let leafIndex = slots.leafIndex else { return false }
    let leafCell = Self.cell(table: table, index: leafIndex)
    guard unsafe words[leafCell] == 0 else { return false }
    unsafe words[leafCell] = context.rawValue
    return true
  }

  /// Walk to one final context cell. Nil is structural damage; `-1` is a
  /// vacant path whose intermediate table was never installed.
  // Invariant: `table` is zero or a validated child below `usedPages`; every
  // index is below 512, so reads stay inside `words`.
  @_semantics("tarwin.context.any")
  func leafCell(slots: X64AmdViPasidSlots) -> Int? {
    var table: UInt64 = 0
    var level = slots.tableLevels
    while level > 0 {
      guard let index = slots.index(level: level) else { return nil }
      let raw = unsafe words[Self.cell(table: table, index: index)]
      if raw == 0 { return -1 }
      guard let child = childIndex(raw, after: table) else { return nil }
      table = child
      level -= 1
    }
    guard let leafIndex = slots.leafIndex else { return nil }
    return Self.cell(table: table, index: leafIndex)
  }

  // Invariant: A non-negative `leafCell` result addresses one UInt64 inside
  // `words`; the method reads exactly that cell.
  @_semantics("tarwin.context.any")
  func contextState(slots: X64AmdViPasidSlots) -> X64AmdViPasidContextState? {
    guard let cell = leafCell(slots: slots) else { return nil }
    if cell < 0 { return .vacant }
    let raw = unsafe words[cell]
    if raw == 0 { return .vacant }
    let entry = X64AmdViPasidContextEntry(rawValue: raw)
    if entry.isPresent {
      guard entry.validPresent() else { return .damaged }
      return .live(root: entry.address)
    }
    guard raw == entry.address, entry.address != 0,
      x64AmdViStructureAddressValid(entry.address, bytes: 4096)
    else { return .damaged }
    return .detached(root: entry.address)
  }

  // Invariant: A non-negative `leafCell` result addresses exactly one UInt64
  // inside `words`; detach writes only that cell.
  @_semantics("tarwin.context.any")
  mutating func detach(slots: X64AmdViPasidSlots) -> UInt64? {
    guard let cell = leafCell(slots: slots), cell >= 0,
      case .some(.live(let root)) = contextState(slots: slots),
      let detached = X64AmdViPasidContextEntry.detached(root: root)
    else { return nil }
    unsafe words[cell] = detached.rawValue
    return root
  }

  // Invariant: A non-negative `leafCell` result addresses exactly one UInt64
  // inside `words`; clearing writes only that cell.
  @_semantics("tarwin.context.any")
  mutating func clearDetached(slots: X64AmdViPasidSlots, root: UInt64) -> Bool? {
    guard let cell = leafCell(slots: slots), cell >= 0,
      let detached = X64AmdViPasidContextEntry.detached(root: root),
      unsafe words[cell] == detached.rawValue
    else { return nil }
    unsafe words[cell] = 0
    return true
  }
}

/// One AMD-Vi PASID context-table hierarchy in caller-owned physically
/// contiguous pinned memory. Installation is strict ownership transition:
/// a context root must be outside the table arena, insertion preflights the
/// complete walk and never overwrites an occupied or damaged cell. Detach
/// preserves the root in a nonzero not-present quarantine image; only exact
/// invalidation evidence represented by the caller permits clearing it.
public struct X64AmdViPasidContextTables: ~Copyable {
  private var root: AmdViPasidRoot

  @_semantics("tarwin.context.any")
  public var physicalRoot: UInt64 { root.physicalRoot }

  @_semantics("tarwin.context.any")
  public var usedPages: Int { root.usedPages }

  @_semantics("tarwin.context.any")
  public var tableLevels: UInt8 { root.tableLevels }

  // Invariant: Passes the caller's arena to the private root's `@unsafe`
  // initializer, which validates it; the caller of this `@unsafe` initializer
  // vouches the arena is pinned, physically contiguous, exclusively owned for
  // the PASID table's lifetime and starts at `physical`.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    backing: UnsafeMutableRawBufferPointer, physical: UInt64, tableLevels: UInt8
  ) {
    guard let root = unsafe AmdViPasidRoot(
      backing: backing, physical: physical, tableLevels: tableLevels)
    else { return nil }
    self.root = root
  }

  /// Install one vacant PASID context. The process-memory owner supplies a
  /// pinned processor-format page-table root. Roots inside the table arena
  /// are refused because a guest table must never alias the architectural
  /// table pages that select it.
  @_semantics("tarwin.context.any")
  public mutating func install(pasid: UInt32, contextRoot: UInt64) -> Bool {
    guard let slots = X64AmdViPasidSlots(pasid: pasid, tableLevels: root.tableLevels),
      x64AmdViStructureAddressValid(contextRoot, bytes: 4096)
    else { return false }
    let arenaEnd = root.physicalRoot + UInt64(root.totalPages) * 4096
    guard contextRoot < root.physicalRoot || contextRoot >= arenaEnd else { return false }
    return root.insert(slots: slots, contextRoot: contextRoot)
  }

  /// Read one final context through the complete validated walk. Structural
  /// damage is distinct from vacancy so composition cannot reuse memory whose
  /// ownership shape it no longer understands.
  @_semantics("tarwin.context.any")
  public func contextState(pasid: UInt32) -> X64AmdViPasidContextState? {
    guard let slots = X64AmdViPasidSlots(pasid: pasid, tableLevels: root.tableLevels)
    else { return nil }
    return root.contextState(slots: slots)
  }

  /// Detach one live context into quarantine and answer the exact root whose
  /// PASID translations and table caches must be invalidated before reuse.
  @_semantics("tarwin.context.any")
  public mutating func detach(pasid: UInt32) -> UInt64? {
    guard let slots = X64AmdViPasidSlots(pasid: pasid, tableLevels: root.tableLevels)
    else { return nil }
    return root.detach(slots: slots)
  }

  /// Clear a detached context only after the caller's domain, PASID and
  /// device-cache invalidation chain has completed. The exact root returned
  /// by `detach` must be supplied so a retry cannot release a different PASID.
  @_semantics("tarwin.context.any")
  public mutating func clearDetached(pasid: UInt32, root: UInt64) -> Bool? {
    guard let slots = X64AmdViPasidSlots(pasid: pasid, tableLevels: self.root.tableLevels)
    else { return nil }
    return self.root.clearDetached(slots: slots, root: root)
  }
}
