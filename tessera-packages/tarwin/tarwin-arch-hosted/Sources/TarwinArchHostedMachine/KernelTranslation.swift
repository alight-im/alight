import KCore

// Translation the kernel maintains itself (section 18.3): tables the
// kernel edits, a per-CPU translation cache tagged by address-space
// identifier, and invalidation that happens only when the kernel asks for
// it. `HostedAddressSpace` invalidates for its caller; this is the
// hardware under a kernel that does its own, so a missing invalidation, a
// missing shootdown or a reused identifier shows as it would on hardware.

/// The page tables of one address space, edited by the kernel. No edit
/// touches any CPU's translation cache.
///
/// Beside single pages a table holds large pages (section 13.2): one
/// entry that maps `1 << order` pages, for the orders the unit has. A
/// large page is one translation to the hardware, cached as one, so the
/// kernel splits it before it changes part of it and merges pages into
/// one when they have become a whole, contiguous, uniform block.
public final class HostedTranslationTable: @unchecked Sendable {
  public let pageBytes: Int
  /// The large-page sizes the tables can hold, in pages as a power of
  /// two, ascending.
  public let largePageOrders: [Int]
  fileprivate let pageShift: UInt64
  /// Level 0 is single pages, level `n` is `largePageOrders[n - 1]`.
  let shifts: [UInt64]
  private let tagging: HostedTagState
  private let lock = HostMonitor()
  /// Per level, the entries by `page >> shifts[level]`.
  private var levels: [[UInt64: HostedTranslation]]
  /// Per level, how many entries of lower levels lie inside each block
  /// of that level, so that mapping a large page never searches under it.
  private var occupancy: [[UInt64: UInt32]]
  private var mapped = 0
  private var writableExecutable = 0
  private var accessed = 0
  private var dirty = 0
  /// Whether a walk of these tables leaves the marks itself (see
  /// `HostedTranslationUnit.hardwareMarks`).
  public let hardwareMarks: Bool

  fileprivate init(
    pageBytes: Int, largePageOrders: [Int], hardwareMarks: Bool, tagging: HostedTagState
  ) {
    self.hardwareMarks = hardwareMarks
    self.pageBytes = pageBytes
    self.largePageOrders = largePageOrders
    self.tagging = tagging
    pageShift = UInt64(pageBytes.trailingZeroBitCount)
    shifts = [0] + largePageOrders.map { UInt64($0) }
    levels = [[UInt64: HostedTranslation]](repeating: [:], count: shifts.count)
    occupancy = [[UInt64: UInt32]](repeating: [:], count: shifts.count)
  }

  private func range(_ address: UInt64, _ pageCount: Int) -> (first: UInt64, count: UInt64)? {
    let limit = UInt64(HostedAddressSpace.userLimit)
    guard
      pageCount > 0, address & UInt64(pageBytes - 1) == 0, address < limit,
      UInt64(pageCount) <= (limit - address) >> pageShift
    else { return nil }
    return (address >> pageShift, UInt64(pageCount))
  }

  /// The level and block index of a large page at `address`; nil for an
  /// order the tables do not have or an address that is not a block's.
  private func block(_ address: UInt64, _ order: Int) -> (level: Int, index: UInt64)? {
    guard let position = largePageOrders.firstIndex(of: order) else { return nil }
    let bytes = UInt64(pageBytes) << UInt64(order)
    let limit = UInt64(HostedAddressSpace.userLimit)
    guard address & (bytes - 1) == 0, address < limit, bytes <= limit - address else { return nil }
    return (position + 1, (address >> pageShift) >> UInt64(order))
  }

  // The helpers below run under the lock.

  private func insert(_ level: Int, _ index: UInt64, _ translation: HostedTranslation) {
    levels[level][index] = translation
    mapped += 1 << Int(shifts[level])
    if translation.access.isWritableExecutable { writableExecutable += 1 << Int(shifts[level]) }
    count(translation.marks, by: 1 << Int(shifts[level]))
    for above in (level + 1)..<shifts.count {
      occupancy[above][(index << shifts[level]) >> shifts[above], default: 0] += 1
    }
  }

  private func remove(_ level: Int, _ index: UInt64) -> HostedTranslation? {
    guard let translation = levels[level].removeValue(forKey: index) else { return nil }
    mapped -= 1 << Int(shifts[level])
    if translation.access.isWritableExecutable { writableExecutable -= 1 << Int(shifts[level]) }
    count(translation.marks, by: -(1 << Int(shifts[level])))
    for above in (level + 1)..<shifts.count {
      let key = (index << shifts[level]) >> shifts[above]
      if let count = occupancy[above][key] {
        occupancy[above][key] = count > 1 ? count - 1 : nil
      }
    }
    return translation
  }

  private func count(_ marks: HostedPageMarks, by pages: Int) {
    if marks.contains(.accessed) { accessed += pages }
    if marks.contains(.dirty) { dirty += pages }
  }

  /// Changes the marks of an entry that exists; returns what it had.
  @discardableResult
  private func setMarks(_ level: Int, _ index: UInt64, _ marks: HostedPageMarks) -> HostedPageMarks {
    guard let old = levels[level][index]?.marks else { return [] }
    if old != marks {
      let pages = 1 << Int(shifts[level])
      count(old, by: -pages)
      count(marks, by: pages)
      levels[level][index]?.marks = marks
    }
    return old
  }

  /// Changes the access of an entry that exists.
  private func setAccess(_ level: Int, _ index: UInt64, _ access: HostedUserAccess) {
    guard let old = levels[level][index]?.access else { return }
    let pages = 1 << Int(shifts[level])
    if old.isWritableExecutable { writableExecutable -= pages }
    if access.isWritableExecutable { writableExecutable += pages }
    levels[level][index]?.access = access
  }

  /// Whether a large page above `level` covers `page`.
  private func isCovered(_ page: UInt64, above level: Int) -> Bool {
    for above in (level + 1)..<shifts.count where levels[above][page >> shifts[above]] != nil {
      return true
    }
    return false
  }

  private func find(_ page: UInt64) -> (level: Int, index: UInt64, translation: HostedTranslation)? {
    for level in 0..<shifts.count {
      if let translation = levels[level][page >> shifts[level]] {
        return (level, page >> shifts[level], translation)
      }
    }
    return nil
  }

  /// Whether any page of a range lies in a large page.
  private func reachesLargePage(_ range: (first: UInt64, count: UInt64)) -> Bool {
    guard mapped > levels[0].count else { return false }
    for offset in 0..<range.count where isCovered(range.first + offset, above: 0) { return true }
    return false
  }

  /// Maps whole host pages at a user address. Refused, with nothing
  /// mapped, over a page that is already mapped: a live translation is
  /// never replaced by another, it is unmapped and invalidated first. A
  /// tagged mapping is also refused unless the whole host range is
  /// registered tagged memory of the table's machine.
  @discardableResult
  public func map(
    _ address: UInt64, host: UnsafeMutableRawPointer, pageCount: Int, access: HostedUserAccess
  ) -> Bool {
    let hostBase = UInt(bitPattern: host)
    guard
      let range = range(address, pageCount), access.isValid, !access.isEmpty,
      hostBase & UInt(pageBytes - 1) == 0,
      UInt(pageCount) <= (UInt.max - hostBase) / UInt(pageBytes)
    else { return false }
    var tags: UnsafeMutablePointer<UInt8>?
    if access.contains(.tagged) {
      tags = tagging.tags(host: hostBase, bytes: UInt(pageCount) << pageShift)
      if tags == nil { return false }
    }
    return lock.withLock {
      for offset in 0..<range.count where levels[0][range.first + offset] != nil { return false }
      if reachesLargePage(range) { return false }
      for offset in 0..<range.count {
        insert(
          0, range.first + offset,
          HostedTranslation(
            host: hostBase + UInt(offset) * UInt(pageBytes), access: access, tags: tags))
        tags = tags.map { $0 + (pageBytes >> 4) }
      }
      return true
    }
  }

  /// Unmaps a range of single pages, skipping pages that are not mapped;
  /// returns how many were. Nil, with nothing unmapped, for a bad range
  /// and for one that reaches into a large page, which is unmapped whole
  /// or split first.
  @discardableResult
  public func unmap(_ address: UInt64, pageCount: Int) -> Int? {
    guard let range = range(address, pageCount) else { return nil }
    return lock.withLock { () -> Int? in
      if reachesLargePage(range) { return nil }
      var removed = 0
      for offset in 0..<range.count where remove(0, range.first + offset) != nil { removed += 1 }
      return removed
    }
  }

  /// Changes the access of every mapped page in a range; false, changing
  /// nothing, when a page of it is not mapped as a single page. Adding
  /// `.tagged` requires every page's host memory to be registered tagged
  /// memory; removing it drops the translations' tag pointers.
  @discardableResult
  public func protect(_ address: UInt64, pageCount: Int, access: HostedUserAccess) -> Bool {
    guard let range = range(address, pageCount), access.isValid, !access.isEmpty else {
      return false
    }
    return lock.withLock {
      var tags: [UnsafeMutablePointer<UInt8>?] = []
      tags.reserveCapacity(Int(range.count))
      for offset in 0..<range.count {
        guard let translation = levels[0][range.first + offset] else { return false }
        guard access.contains(.tagged) else {
          tags.append(nil)
          continue
        }
        guard let pageTags = tagging.tags(host: translation.host, bytes: UInt(pageBytes))
        else { return false }
        tags.append(pageTags)
      }
      for offset in 0..<range.count {
        let page = range.first + offset
        setAccess(0, page, access)
        levels[0][page]?.tags = tags[Int(offset)]
      }
      return true
    }
  }

  // MARK: Large pages

  /// Maps one large page of `1 << order` pages. The user address and the
  /// host memory are both aligned to its size, as a block's are on
  /// hardware. Refused, with nothing mapped, when anything is mapped
  /// inside it or over it, and for shadow-stack or tagged access, which
  /// are mapped by the page.
  @discardableResult
  public func mapLarge(
    _ address: UInt64, host: UnsafeMutableRawPointer, order: Int, access: HostedUserAccess
  ) -> Bool {
    let hostBase = UInt(bitPattern: host)
    let bytes = UInt(pageBytes) << UInt(order)
    guard
      let block = block(address, order), !access.isEmpty,
      access.isSubset(of: [.read, .write, .execute]), hostBase & (bytes - 1) == 0,
      bytes <= UInt.max - hostBase
    else { return false }
    return lock.withLock {
      guard
        levels[block.level][block.index] == nil, occupancy[block.level][block.index] == nil,
        !isCovered(block.index << shifts[block.level], above: block.level)
      else { return false }
      insert(block.level, block.index, HostedTranslation(host: hostBase, access: access))
      return true
    }
  }

  /// Unmaps the large page of that order at `address`; false when there
  /// is none.
  @discardableResult
  public func unmapLarge(_ address: UInt64, order: Int) -> Bool {
    guard let block = block(address, order) else { return false }
    return lock.withLock { remove(block.level, block.index) != nil }
  }

  /// Changes the access of the large page of that order at `address`;
  /// false when there is none.
  @discardableResult
  public func protectLarge(_ address: UInt64, order: Int, access: HostedUserAccess) -> Bool {
    guard let block = block(address, order), !access.isEmpty, access.isSubset(of: [.read, .write, .execute])
    else { return false }
    return lock.withLock {
      guard levels[block.level][block.index] != nil else { return false }
      setAccess(block.level, block.index, access)
      return true
    }
  }

  /// Replaces the large page of that order at `address` by entries that
  /// map the same memory with the same access: single pages, or large
  /// pages of the smaller order `into`, each with the marks the large page
  /// had. A CPU that cached the large page
  /// still has it, whole, until the kernel invalidates it. False when
  /// there is no such large page or `into` is not a smaller size the
  /// tables have.
  @discardableResult
  public func split(_ address: UInt64, order: Int, into: Int = 0) -> Bool {
    guard let block = block(address, order), into < order else { return false }
    let level: Int
    if into == 0 {
      level = 0
    } else if let position = largePageOrders.firstIndex(of: into) {
      level = position + 1
    } else {
      return false
    }
    return lock.withLock {
      guard let whole = remove(block.level, block.index) else { return false }
      let first = (block.index << shifts[block.level]) >> shifts[level]
      let step = UInt(pageBytes) << UInt(shifts[level])
      for offset in 0..<(UInt64(1) << (shifts[block.level] - shifts[level])) {
        insert(
          level, first + offset,
          HostedTranslation(
            host: whole.host + UInt(offset) * step, access: whole.access, marks: whole.marks))
      }
      return true
    }
  }

  /// Replaces what is mapped in the block of that order at `address` by
  /// one large page. False, changing nothing, unless the whole block is
  /// mapped, by smaller entries only, with one access a large page can
  /// have, onto host memory that is contiguous and aligned to the block.
  /// The large page has every mark any of the entries had.
  /// CPUs that cached the smaller entries still have them: one that then
  /// caches the large page too holds two translations of one address,
  /// which is a conflict (`translationConflictCount`).
  @discardableResult
  public func merge(_ address: UInt64, order: Int) -> Bool {
    guard let block = block(address, order) else { return false }
    let base = block.index << shifts[block.level]
    let size = UInt64(1) << shifts[block.level]
    return lock.withLock {
      guard
        levels[block.level][block.index] == nil, !isCovered(base, above: block.level),
        let first = find(base), first.translation.tags == nil,
        first.translation.access.isSubset(of: [.read, .write, .execute]),
        first.translation.host & ((UInt(pageBytes) << UInt(order)) - 1) == 0
      else { return false }
      var found: [(level: Int, index: UInt64)] = []
      var whole = first.translation
      var cursor = base
      while cursor < base + size {
        guard
          let entry = find(cursor), entry.level < block.level,
          entry.translation.access == first.translation.access,
          entry.translation.host == first.translation.host + UInt(cursor - base) * UInt(pageBytes)
        else { return false }
        found.append((entry.level, entry.index))
        whole.marks.formUnion(entry.translation.marks)
        cursor += 1 << shifts[entry.level]
      }
      for entry in found { _ = remove(entry.level, entry.index) }
      insert(block.level, block.index, whole)
      return true
    }
  }

  /// Unmaps everything, as when the address space is destroyed.
  public func removeAll() {
    lock.withLock {
      for level in levels.indices {
        levels[level] = [:]
        occupancy[level] = [:]
      }
      mapped = 0
      writableExecutable = 0
      accessed = 0
      dirty = 0
    }
  }

  // MARK: Access and dirty marks

  /// The marks of the entry that maps the page at `address`, a large
  /// page having one set of marks for all of it; nil when nothing maps
  /// the page.
  public func marks(at address: UInt64) -> HostedPageMarks? {
    guard let range = range(address & ~UInt64(pageBytes - 1), 1) else { return nil }
    return lock.withLock { find(range.first)?.translation.marks }
  }

  /// Adds marks to every page of a range, as a kernel does for hardware
  /// that leaves marking to it, or to spare the hardware a walk; false,
  /// changing nothing, when a page of it is not mapped as a single page.
  @discardableResult
  public func setMarks(_ marks: HostedPageMarks, address: UInt64, pageCount: Int) -> Bool {
    guard let range = range(address, pageCount) else { return false }
    return lock.withLock {
      for offset in 0..<range.count where levels[0][range.first + offset] == nil { return false }
      for offset in 0..<range.count {
        guard let old = levels[0][range.first + offset]?.marks else { continue }
        setMarks(0, range.first + offset, old.union(marks))
      }
      return true
    }
  }

  /// Adds marks to the large page of that order at `address`; false when
  /// there is none.
  @discardableResult
  public func setMarksLarge(_ marks: HostedPageMarks, address: UInt64, order: Int) -> Bool {
    guard let block = block(address, order) else { return false }
    return lock.withLock {
      guard let old = levels[block.level][block.index]?.marks else { return false }
      setMarks(block.level, block.index, old.union(marks))
      return true
    }
  }

  /// Reads which pages of a range have any of `marks` into a bitmap, bit
  /// `n` of the range in bit `n % 64` of word `n / 64`, and with `clear`
  /// takes those marks back. A page inside a large page has the large
  /// page's marks. Returns how many pages had one; nil, having changed
  /// nothing, for a bad range, a bitmap too small for it, and a clearing
  /// read that reaches into a large page (`clearMarksLarge` clears one).
  ///
  /// Clearing touches no CPU's translation cache. A CPU that cached a
  /// page does not mark it accessed again, and one that cached it after
  /// storing through it does not mark it dirty again, until the cached
  /// translation is invalidated: clearing without invalidating loses
  /// later accesses and stores, as on hardware.
  public func collectMarks(
    _ marks: HostedPageMarks, address: UInt64, pageCount: Int, clear: Bool,
    into bitmap: UnsafeMutableBufferPointer<UInt64>
  ) -> Int? {
    guard let range = range(address, pageCount), bitmap.count >= (pageCount + 63) / 64 else {
      return nil
    }
    return lock.withLock { () -> Int? in
      if clear, reachesLargePage(range) { return nil }
      for word in 0..<(pageCount + 63) / 64 { bitmap[word] = 0 }
      // Nothing marked anywhere: nothing to read in the range either.
      guard
        (marks.contains(.accessed) && accessed > 0) || (marks.contains(.dirty) && dirty > 0)
      else { return 0 }
      var found = 0
      for offset in 0..<range.count {
        guard let entry = find(range.first + offset),
          !entry.translation.marks.isDisjoint(with: marks)
        else { continue }
        bitmap[Int(offset / 64)] |= UInt64(1) << (offset % 64)
        found += 1
        if clear { setMarks(entry.level, entry.index, entry.translation.marks.subtracting(marks)) }
      }
      return found
    }
  }

  /// Takes `marks` back from the large page of that order at `address`
  /// and returns which of them it had; nil when there is none.
  @discardableResult
  public func clearMarksLarge(_ marks: HostedPageMarks, address: UInt64, order: Int)
    -> HostedPageMarks?
  {
    guard let block = block(address, order) else { return nil }
    return lock.withLock {
      guard let old = levels[block.level][block.index]?.marks else { return nil }
      setMarks(block.level, block.index, old.subtracting(marks))
      return old.intersection(marks)
    }
  }

  /// How many pages are marked accessed, a large page counting for all
  /// of its.
  public var accessedPageCount: Int { lock.withLock { accessed } }

  /// How many pages are marked dirty, a large page counting for all of
  /// its.
  public var dirtyPageCount: Int { lock.withLock { dirty } }

  /// What a walk for an access finds.
  enum AccessWalk {
    /// The entry, its level, its index at that level and the translation
    /// of its first page, with the marks the access needs.
    case entry(level: Int, index: UInt64, translation: HostedTranslation)
    case notMapped
    case permission
    /// The entry allows the access and lacks a mark the access needs, in
    /// tables whose marks the kernel keeps.
    case unmarked
  }

  /// The hardware's walk for an access that needs `need`: the entry that
  /// maps the page when it allows the access, marked accessed, and dirty
  /// for a store, when the hardware marks.
  func walk(_ page: UInt64, for need: HostedUserAccess) -> AccessWalk {
    lock.withLock {
      guard var found = find(page) else { return .notMapped }
      guard found.translation.access.contains(need) else { return .permission }
      let wanted: HostedPageMarks = need.isStore ? [.accessed, .dirty] : .accessed
      if !found.translation.marks.isSuperset(of: wanted) {
        guard hardwareMarks else { return .unmarked }
        found.translation.marks.formUnion(wanted)
        setMarks(found.level, found.index, found.translation.marks)
      }
      return .entry(level: found.level, index: found.index, translation: found.translation)
    }
  }

  /// The same walk for one that caches by the page: the translation of
  /// the page itself.
  func walkPage(_ page: UInt64, for need: HostedUserAccess) -> (HostedTranslation?, AccessWalk) {
    let walked = walk(page, for: need)
    guard case .entry(let level, let index, var translation) = walked else { return (nil, walked) }
    translation.host += UInt(page - (index << shifts[level])) * UInt(pageBytes)
    return (translation, walked)
  }

  /// How many pages are mapped, a large page counting for all of its.
  public var mappedPageCount: Int { lock.withLock { mapped } }

  /// How many pages are mapped both writable and executable, which
  /// section 7.4 says a process never has.
  public var writableExecutablePageCount: Int { lock.withLock { writableExecutable } }

  /// How many large pages of that order are mapped.
  public func largePageCount(order: Int) -> Int {
    guard let position = largePageOrders.firstIndex(of: order) else { return 0 }
    return lock.withLock { levels[position + 1].count }
  }

  /// The translation of one page, whatever size of entry maps it.
  func walk(_ page: UInt64) -> HostedTranslation? {
    lock.withLock {
      guard let found = find(page) else { return nil }
      var translation = found.translation
      translation.host += UInt(page - (found.index << shifts[found.level])) * UInt(pageBytes)
      return translation
    }
  }

  func entry(level: Int, index: UInt64) -> HostedTranslation? {
    lock.withLock { level < levels.count ? levels[level][index] : nil }
  }
}

/// The translation hardware of a machine's CPUs.
///
/// A CPU translates through the table and identifier it last installed.
/// What it has cached is found by identifier and page alone, whichever
/// table it came from, and stays until an invalidation names it: locally,
/// by broadcast where the unit has it, or by the kernel running the local
/// one on each CPU with an inter-processor interrupt.
///
/// A unit made with `largePageOrders` has large pages (section 13.2). A
/// CPU caches a large page as one translation, which an invalidation of
/// any page inside it drops. Two cached translations of one address, of
/// different sizes, are a conflict: the access is refused and counted
/// until the kernel has invalidated, as on hardware that requires a
/// translation to be removed and invalidated before its size changes.
public final class HostedTranslationUnit: @unchecked Sendable {
  public let machine: HostedMachine
  public let pageBytes: Int
  /// Identifiers are `0 ..< identifierCount`.
  public let identifierCount: Int
  /// Whether the unit has broadcast invalidation.
  public let hasBroadcast: Bool
  /// Whether a CPU's walk marks the entry it reads accessed, and dirty
  /// for a store, itself (x64; aarch64 with hardware management of the
  /// access flag and dirty state; rv64 with Svadu). Without it an access
  /// that needs a mark the entry lacks is refused and counted
  /// (`markFaultCount`), and the kernel marks the entry (`setMarks`) as
  /// it handles the fault.
  public let hardwareMarks: Bool
  /// The large-page sizes of the unit, in pages as a power of two,
  /// ascending; empty on a unit without large pages.
  public let largePageOrders: [Int]
  private let pageShift: UInt64
  /// Level 0 is single pages, level `n` is `largePageOrders[n - 1]`.
  private let shifts: [UInt64]

  /// The sizes section 13.2 uses on an architecture with pages of
  /// `pageBytes`: 2 MiB and 1 GiB for 4 KiB pages, 2 MiB and 32 MiB for
  /// 16 KiB pages, 2 MiB where it is a larger power of two otherwise.
  public static func largePageOrders(forPageBytes pageBytes: Int) -> [Int] {
    guard pageBytes > 0, pageBytes & (pageBytes - 1) == 0, pageBytes < 2 << 20 else { return [] }
    let twoMegabytes = 21 - pageBytes.trailingZeroBitCount
    switch pageBytes {
    case 4 << 10: return [twoMegabytes, 30 - 12]
    case 16 << 10: return [twoMegabytes, 25 - 14]
    default: return [twoMegabytes]
    }
  }

  private struct Entry {
    var valid = false
    var identifier: UInt16 = 0
    var level: UInt8 = 0
    /// The page shifted down by the level's order.
    var page: UInt64 = 0
    var translation = HostedTranslation(host: 0, access: [])
    var table: HostedTranslationTable?
  }

  private final class Processor {
    let lock = HostMonitor()
    var table: HostedTranslationTable?
    var identifier: UInt16 = 0
    var entries: [Entry]
    var hits: UInt64 = 0
    var misses: UInt64 = 0
    var conflicts: UInt64 = 0
    var markFaults: UInt64 = 0
    let shifts: [UInt64]
    init(entryCount: Int, shifts: [UInt64]) {
      entries = [Entry](repeating: Entry(), count: entryCount)
      self.shifts = shifts
    }

    func slot(_ identifier: UInt16, _ page: UInt64, level: Int = 0) -> Int {
      Int(
        truncatingIfNeeded: (page ^ (UInt64(identifier) &* 0x9E37_79B9)
          ^ (UInt64(level) &* 0x85EB_CA6B)) & UInt64(entries.count - 1))
    }

    func flushAll() {
      for index in entries.indices { entries[index] = Entry() }
    }

    func flush(identifier: UInt16) {
      for index in entries.indices where entries[index].valid && entries[index].identifier == identifier {
        entries[index] = Entry()
      }
    }

    /// Costs the smaller of the range and the cache. A large page is
    /// dropped when any page of it is in the range.
    func flush(identifier: UInt16, firstPage: UInt64, pageCount: UInt64) {
      if pageCount >= UInt64(entries.count) {
        for index in entries.indices
        where entries[index].valid && entries[index].identifier == identifier {
          let shift = shifts[Int(entries[index].level)]
          let last = (firstPage + pageCount - 1) >> shift
          if entries[index].page >= firstPage >> shift, entries[index].page <= last {
            entries[index] = Entry()
          }
        }
      } else {
        for level in shifts.indices {
          let shift = shifts[level]
          for page in (firstPage >> shift)...((firstPage + pageCount - 1) >> shift) {
            let index = slot(identifier, page, level: level)
            if entries[index].valid, entries[index].identifier == identifier,
              Int(entries[index].level) == level, entries[index].page == page
            {
              entries[index] = Entry()
            }
          }
        }
      }
    }
  }
  private let processors: [Processor]

  /// The most large-page sizes a unit can have.
  public static let maximumLargePageSizes = 3

  /// `cacheEntries` is the size of each CPU's translation cache, a power
  /// of two. `largePageOrders` are the unit's large-page sizes, in pages
  /// as a power of two, strictly ascending, each inside the user address
  /// range (`largePageOrders(forPageBytes:)` gives an architecture's).
  /// Nil for a size the unit cannot have.
  public init?(
    machine: HostedMachine, identifierBits: Int = 16, cacheEntries: Int = 256,
    broadcast: Bool = true, largePageOrders: [Int] = [], hardwareMarks: Bool = true
  ) {
    let pageBytes = hostPageBytes()
    let pageShift = pageBytes.trailingZeroBitCount
    guard
      identifierBits >= 1, identifierBits <= 16, cacheEntries > 0, cacheEntries <= 1 << 16,
      cacheEntries & (cacheEntries - 1) == 0,
      largePageOrders.count <= Self.maximumLargePageSizes
    else { return nil }
    var previous = 0
    for order in largePageOrders {
      guard order > previous, order + pageShift < 47 else { return nil }
      previous = order
    }
    self.machine = machine
    self.pageBytes = pageBytes
    self.pageShift = UInt64(pageShift)
    self.largePageOrders = largePageOrders
    let shifts = [0] + largePageOrders.map { UInt64($0) }
    self.shifts = shifts
    identifierCount = 1 << identifierBits
    hasBroadcast = broadcast
    self.hardwareMarks = hardwareMarks
    processors = (0..<machine.cpuCount).map { _ in
      Processor(entryCount: cacheEntries, shifts: shifts)
    }
  }

  /// A new, empty set of page tables, with the unit's large-page sizes.
  public func makeTable() -> HostedTranslationTable {
    HostedTranslationTable(
      pageBytes: pageBytes, largePageOrders: largePageOrders, hardwareMarks: hardwareMarks,
      tagging: machine.tagging)
  }

  private func current() -> Processor? {
    guard let cpu = machine.currentCPU else { return nil }
    return processors[cpu]
  }

  // MARK: Switching

  /// Makes `table`, under `identifier`, what the calling CPU translates
  /// through; nil leaves it with no user translation. With `flushLocal`
  /// the CPU first drops everything it has cached. Nothing else is
  /// dropped: translations cached under the identifier are used again,
  /// whichever table they were read from. False when the caller executes
  /// for no CPU or the identifier is not one the unit has.
  @discardableResult
  public func install(
    _ table: HostedTranslationTable?, identifier: UInt16, flushLocal: Bool = false
  ) -> Bool {
    guard let processor = current(), Int(identifier) < identifierCount else { return false }
    processor.lock.withLock {
      if flushLocal { processor.flushAll() }
      processor.table = table
      processor.identifier = identifier
    }
    return true
  }

  // MARK: Invalidation

  private func pages(_ address: UInt64, _ pageCount: Int) -> (first: UInt64, count: UInt64)? {
    let limit = UInt64(HostedAddressSpace.userLimit)
    guard
      pageCount > 0, address & UInt64(pageBytes - 1) == 0, address < limit,
      UInt64(pageCount) <= (limit - address) >> pageShift
    else { return nil }
    return (address >> pageShift, UInt64(pageCount))
  }

  /// Drops the calling CPU's cached translations of a range under an
  /// identifier.
  @discardableResult
  public func invalidateLocal(identifier: UInt16, address: UInt64, pageCount: Int) -> Bool {
    guard let processor = current(), let range = pages(address, pageCount) else { return false }
    processor.lock.withLock {
      processor.flush(identifier: identifier, firstPage: range.first, pageCount: range.count)
    }
    return true
  }

  /// Drops everything the calling CPU has cached under an identifier.
  @discardableResult
  public func invalidateLocal(identifier: UInt16) -> Bool {
    guard let processor = current() else { return false }
    processor.lock.withLock { processor.flush(identifier: identifier) }
    return true
  }

  /// Drops everything the calling CPU has cached.
  @discardableResult
  public func invalidateLocalAll() -> Bool {
    guard let processor = current() else { return false }
    processor.lock.withLock { processor.flushAll() }
    return true
  }

  /// Drops every CPU's cached translations of a range under an
  /// identifier. Accesses in flight on other CPUs have ended when this
  /// returns. False, having done nothing, on a unit without broadcast
  /// invalidation: the kernel then reaches the other CPUs itself.
  @discardableResult
  public func invalidateBroadcast(identifier: UInt16, address: UInt64, pageCount: Int) -> Bool {
    guard hasBroadcast, let range = pages(address, pageCount) else { return false }
    for processor in processors {
      processor.lock.withLock {
        processor.flush(identifier: identifier, firstPage: range.first, pageCount: range.count)
      }
    }
    return true
  }

  /// Drops everything any CPU has cached under an identifier; false on a
  /// unit without broadcast invalidation.
  @discardableResult
  public func invalidateBroadcast(identifier: UInt16) -> Bool {
    guard hasBroadcast else { return false }
    for processor in processors {
      processor.lock.withLock { processor.flush(identifier: identifier) }
    }
    return true
  }

  // MARK: Access

  /// Under the processor's lock. A cached translation without the access
  /// asked for, or read before the page was marked dirty when the access
  /// is a store, is walked again; any other is used without a look at
  /// the tables, so it leaves no mark. The cache is probed once for each size
  /// the unit has; translations of two sizes for the page are a conflict,
  /// which refuses the access.
  private func translate(
    _ processor: Processor, page: UInt64, need: HostedUserAccess
  ) -> (host: UInt, translation: HostedTranslation)? {
    var cached: Entry?
    for level in shifts.indices {
      let key = page >> shifts[level]
      let entry = processor.entries[processor.slot(processor.identifier, key, level: level)]
      if entry.valid, entry.identifier == processor.identifier, Int(entry.level) == level,
        entry.page == key
      {
        if cached != nil {
          processor.conflicts &+= 1
          return nil
        }
        cached = entry
      }
    }
    if let cached, cached.translation.access.contains(need),
      !need.isStore || cached.translation.marks.contains(.dirty)
    {
      processor.hits &+= 1
      let shift = shifts[Int(cached.level)]
      return (
        cached.translation.host + UInt(page - (cached.page << shift)) * UInt(pageBytes),
        cached.translation)
    }
    processor.misses &+= 1
    guard let table = processor.table else { return nil }
    switch table.walk(page, for: need) {
    case .entry(let level, let index, let translation):
      processor.entries[processor.slot(processor.identifier, index, level: level)] =
        Entry(
          valid: true, identifier: processor.identifier, level: UInt8(level),
          page: index, translation: translation, table: table)
      return (
        translation.host + UInt(page - (index << shifts[level])) * UInt(pageBytes), translation)
    case .unmarked:
      processor.markFaults &+= 1
      return nil
    case .notMapped, .permission:
      return nil
    }
  }

  /// Whether a tagged user-copy chunk may happen. A synchronous mismatch
  /// is recorded even on copy-out's preflight because that copy will never
  /// reach its writing pass; an asymmetric write is reported only by the
  /// pass that performs it.
  private func tagsAllow(
    pointer: UInt64, translation: HostedTranslation, offset: Int, count: Int,
    access: HostedFaultAccess, dryRun: Bool
  ) -> Bool {
    guard let cpu = machine.current(), cpu.tagging.userMode != .disabled,
      let tags = translation.tags
    else { return true }
    let tag = HostedMemoryTag.tag(of: pointer)
    guard let memoryTag = cpu.mismatch(tags, offset: offset, count: count, tag: tag)
    else { return true }
    let synchronous = cpu.tagging.userMode == .synchronous || access == .read
    if synchronous || !dryRun {
      cpu.recordTagFault(
        HostedTagFault(
          address: pointer, access: access, pointerTag: tag, memoryTag: memoryTag,
          origin: .kernel, synchronous: synchronous))
    }
    return !synchronous
  }

  private func transfer(
    _ processor: Processor, _ address: UInt64, taggedBase: UInt64, _ count: Int,
    _ need: HostedUserAccess, faultAccess: HostedFaultAccess, dryRun: Bool = false,
    _ body: (UnsafeMutableRawPointer, Int, Int) -> Void
  ) -> Bool {
    var done = 0
    while done < count {
      let at = address + UInt64(done)
      guard let resolved = translate(processor, page: at >> pageShift, need: need) else {
        return false
      }
      let within = Int(at & UInt64(pageBytes - 1))
      let chunk = min(count - done, pageBytes - within)
      guard tagsAllow(
        pointer: taggedBase + UInt64(done), translation: resolved.translation,
        offset: within, count: chunk, access: faultAccess, dryRun: dryRun)
      else { return false }
      body(UnsafeMutableRawPointer(bitPattern: resolved.host + UInt(within))!, done, chunk)
      done += chunk
    }
    return true
  }

  private func access(
    _ address: UInt64, _ count: Int, _ body: (Processor, UInt64) -> Bool
  ) -> Bool {
    guard let processor = current() else { return false }
    guard count > 0 else { return true }
    var untagged = address
    if address >> HostedMemoryTag.shift != 0 {
      guard let cpu = machine.current(), cpu.tagging.userMode != .disabled else { return false }
      untagged = HostedMemoryTag.address(of: address)
    }
    let limit = UInt64(HostedAddressSpace.userLimit)
    guard untagged < limit, UInt64(count) <= limit - untagged else { return false }
    return processor.lock.withLock { body(processor, untagged) }
  }

  /// Copies user memory into a kernel buffer through the calling CPU's
  /// translation. False when any byte is unreadable; the buffer's
  /// contents are then unspecified. When user tag checking is enabled, a
  /// tagged pointer is translated without its top byte and checked against
  /// the allocation tags of tagged pages exactly as a user read would be.
  public func copyIn(from address: UInt64, to buffer: UnsafeMutableRawBufferPointer) -> Bool {
    access(address, buffer.count) { processor, untagged in
      transfer(
        processor, untagged, taggedBase: address, buffer.count, .read, faultAccess: .read)
      { user, offset, count in
        buffer.baseAddress?.advanced(by: offset).copyMemory(from: user, byteCount: count)
      }
    }
  }

  /// Copies a kernel buffer into user memory through the calling CPU's
  /// translation. False when any byte is unwritable; nothing is written
  /// then. Tag mismatches follow the calling CPU's user mode: synchronous
  /// mismatches refuse the copy before it writes, while an asymmetric write
  /// happens and is reported for later delivery.
  public func copyOut(_ buffer: UnsafeRawBufferPointer, to address: UInt64) -> Bool {
    access(address, buffer.count) { processor, untagged in
      guard transfer(
        processor, untagged, taggedBase: address, buffer.count, .write,
        faultAccess: .write, dryRun: true, { _, _, _ in })
      else { return false }
      return transfer(
        processor, untagged, taggedBase: address, buffer.count, .write, faultAccess: .write)
      { user, offset, count in
        if let source = buffer.baseAddress { user.copyMemory(from: source + offset, byteCount: count) }
      }
    }
  }

  /// The host address of the byte at a user address, through the calling
  /// CPU's translation, when the page allows `need`.
  func resolve(_ address: UInt64, _ need: HostedUserAccess) -> UnsafeMutableRawPointer? {
    guard let processor = current(), address < UInt64(HostedAddressSpace.userLimit) else {
      return nil
    }
    return processor.lock.withLock {
      guard let resolved = translate(processor, page: address >> pageShift, need: need) else {
        return nil
      }
      return UnsafeMutableRawPointer(
        bitPattern: resolved.host + UInt(address & UInt64(pageBytes - 1)))
    }
  }

  // MARK: Inspection

  /// Translation-cache hits and misses of the calling CPU.
  public var translationCacheCounts: (hits: UInt64, misses: UInt64) {
    guard let processor = current() else { return (0, 0) }
    return processor.lock.withLock { (processor.hits, processor.misses) }
  }

  /// How many accesses a CPU has refused because it had cached two
  /// translations of the address, of different sizes.
  public func translationConflictCount(cpu: Int) -> UInt64? {
    guard cpu >= 0, cpu < processors.count else { return nil }
    return processors[cpu].lock.withLock { processors[cpu].conflicts }
  }

  /// How many accesses a CPU has refused because the entry lacked a mark
  /// the access needs; always zero on a unit whose hardware marks.
  public func markFaultCount(cpu: Int) -> UInt64? {
    guard cpu >= 0, cpu < processors.count else { return nil }
    return processors[cpu].lock.withLock { processors[cpu].markFaults }
  }

  /// How many translations a CPU has cached that the table they were read
  /// from no longer holds, as an entry of that size: a large page that
  /// has been split counts, whatever the pages it became map. While any CPU has one, the page it names can
  /// still be reached and must not be reused. This reads the whole cache:
  /// it is for a test to assert on, not something a kernel calls.
  public func staleTranslationCount(cpu: Int) -> Int? {
    guard cpu >= 0, cpu < processors.count else { return nil }
    let processor = processors[cpu]
    return processor.lock.withLock {
      var count = 0
      for entry in processor.entries where entry.valid {
        let now = entry.table?.entry(level: Int(entry.level), index: entry.page)
        if now?.host != entry.translation.host || now?.access != entry.translation.access {
          count += 1
        }
      }
      return count
    }
  }

  /// The sum of `staleTranslationCount(cpu:)` over every CPU.
  public var staleTranslationCount: Int {
    var count = 0
    for cpu in processors.indices { count += staleTranslationCount(cpu: cpu) ?? 0 }
    return count
  }
}
