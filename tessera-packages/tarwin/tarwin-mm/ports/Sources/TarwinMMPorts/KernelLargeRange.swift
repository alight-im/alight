import KCore
import TarwinMM

// Section 14.4: "Allocations larger than 64 KiB are mapped individually with
// guard pages." TarwinMM's large-object allocator reaches the kernel's
// mapping through a `LargeMappingPlatform` (MM-218): `expose` makes a
// payload reachable, `withdraw` takes it away, `settle` completes the
// withdrawals on every processor. This file is the part of that platform
// the three architectures share: the page leaves of the range, found once
// in the kernel's tables and changed in place. The frames never move; a
// withdrawn leaf keeps its frame and attributes in an entry the processor
// does not use, so exposing it again needs no memory and cannot fail.
// What a leaf looks like, and what removes a cached translation, is each
// architecture's (`KernelLargeRange{Aarch64,X64,Rv64}.swift`).

/// The kernel's page leaf of one architecture, as the large range needs it.
/// `depth` counts tables from the one holding page leaves (0) to the root
/// (`levels - 1`).
public protocol KernelLeafFormat {
  /// log2 of the base page and of a table page.
  @_semantics("tarwin.context.any")
  var pageShift: Int { get }
  /// log2 of the entries of one table below the root.
  @_semantics("tarwin.context.any")
  var indexBits: Int { get }
  /// log2 of the root's entries that kernel addresses select.
  @_semantics("tarwin.context.any")
  var rootIndexBits: Int { get }
  @_semantics("tarwin.context.any")
  var levels: Int { get }
  /// The table the entry at `depth` (above 0) names, or nil for anything
  /// else: an absent entry, a large leaf, a reserved encoding.
  @_semantics("tarwin.context.any")
  func tablePhysical(_ entry: UInt64, depth: Int) -> UInt64?
  /// Whether a depth-0 entry is a page the processor translates (true), a
  /// page withdrawn by `withdrawn` (false), or neither (nil).
  @_semantics("tarwin.context.any")
  func pageReachable(_ entry: UInt64) -> Bool?
  /// The same page, translated. `entry` is a withdrawn page.
  @_semantics("tarwin.context.any")
  func exposed(_ entry: UInt64) -> UInt64
  /// The same page, not translated, in a form `exposed` restores exactly.
  /// `entry` is a reachable page.
  @_semantics("tarwin.context.any")
  func withdrawn(_ entry: UInt64) -> UInt64
}

/// How a kernel table entry is stored: one aligned 64-bit store through the
/// direct map, or the composition's gated writer where table frames are
/// read-only there (section 25.2.1).
@safe
public struct KernelEntryStore {
  /// `(context, table frame, index, entry, the entry's direct-map
  /// address)`; false is a refusal and nothing was stored.
  public typealias Store = @convention(c) (
    UnsafeRawPointer?, UInt64, UInt, UInt64, UnsafeMutablePointer<UInt64>
  ) -> Bool

  private let context: UnsafeRawPointer?
  private let operation: Store?

  /// Table frames are writable in the direct map.
  public static var direct: KernelEntryStore { KernelEntryStore() }

  // Invariant: both words are nil here and are only ever stored or read
  // back, never dereferenced; a nil operation is what `store` reads as the
  // direct-map store.
  private init() {
    unsafe context = nil
    unsafe operation = nil
  }

  // Invariant: the callback and the context word are supplied together by
  // the composition, which keeps the context valid for as long as the
  // callback can run; they are only stored here.
  public init(context: UnsafeRawPointer?, store: Store) {
    unsafe self.context = context
    unsafe operation = store
  }

  // Invariant: The caller of this `@unsafe` function passes the direct-map
  // address of entry `index` of the live table at `table`, which it proved
  // lies inside the direct map.
  @_semantics("tarwin.context.any.asserted")
  @unsafe func store(
    table: UInt64, index: Int, entry: UInt64, slot: UnsafeMutablePointer<UInt64>
  ) -> Bool {
    guard let operation = unsafe operation else {
      unsafe slot.pointee = entry
      return true
    }
    return unsafe operation(context, table, UInt(index), entry, slot)
  }
}

/// The page leaves of the range large allocations are placed in.
public struct KernelLargeRangeTables<Format: KernelLeafFormat> {
  public let format: Format
  private let store: KernelEntryStore
  private let root: UInt64
  private let directMapBase: UInt
  private let physicalBase: UInt64
  private let physicalEnd: UInt64
  /// The range, in whole pages.
  public let base: UInt64
  public let length: UInt64
  /// Changes the tables did not take: a store the gated writer refused, or
  /// a leaf that is no longer where it was found. Not zero means the
  /// composition changed the range's tables or its writer's policy; the
  /// pages concerned stay as they were.
  public private(set) var refusedChanges: UInt64 = 0

  /// Nil unless every page of `[base, base + length)` has a page leaf,
  /// reachable or withdrawn, under `root`, in tables inside the direct map.
  /// That is what lets `change` never need a table.
  // Invariant: The caller of this `@unsafe` initializer passes the kernel's
  // direct map (`directMapBase + (p - physicalBase)` is the mapped address
  // of every physical address `p` of `physicalBase ..< physicalEnd`,
  // readable and, without a gated store, writable for as long as this value
  // is used) and the root of the kernel half's tables, and vouches that
  // nothing else changes or frees the tables that translate the range from
  // this call on.
  @unsafe public init?(
    format: Format, store: KernelEntryStore, root: UInt64, directMapBase: UInt,
    physicalBase: UInt64, physicalEnd: UInt64, base: UInt64, length: UInt64
  ) {
    let shift = format.pageShift
    guard shift >= 12, shift < 32, format.indexBits >= 1, format.indexBits + 3 <= shift,
      format.rootIndexBits >= 1, format.rootIndexBits + 3 <= shift, format.levels >= 2
    else { return nil }
    let page = UInt64(1) << UInt64(shift)
    let (end, overflow) = base.addingReportingOverflow(length)
    guard length != 0, base & (page - 1) == 0, length & (page - 1) == 0, !overflow || end == 0,
      length >> UInt64(shift) < UInt64(UInt32.max),
      physicalBase < physicalEnd, physicalBase & (page - 1) == 0, physicalEnd & (page - 1) == 0,
      root & (page - 1) == 0, UInt64(directMapBase) & (page - 1) == 0,
      physicalEnd - physicalBase <= UInt64(UInt.max - directMapBase)
    else { return nil }
    self.format = format
    self.store = store
    self.root = root
    self.directMapBase = directMapBase
    self.physicalBase = physicalBase
    self.physicalEnd = physicalEnd
    self.base = base
    self.length = length
    var address = base
    var remaining = length
    while remaining != 0 {
      guard let table = leafTable(address) else { return nil }
      var index = leafIndex(address)
      while index < 1 << format.indexBits, remaining != 0 {
        guard let slot = unsafe slot(table: table, index: index, bits: format.indexBits),
          format.pageReachable(unsafe slot.pointee) != nil
        else { return nil }
        index += 1
        address &+= page
        remaining -= page
      }
    }
  }

  public var pageBytes: UInt64 { UInt64(1) << UInt64(format.pageShift) }

  /// Whether `[address, address + length)` is whole pages of the range.
  @_semantics("tarwin.context.any")
  public func covers(address: UInt64, length: UInt64) -> Bool {
    let page = pageBytes
    return length != 0 && address >= base && address - base < self.length
      && length <= self.length - (address - base) && address & (page - 1) == 0
      && length & (page - 1) == 0
  }

  // Invariant: the address is formed only for an aligned frame inside the
  // direct-mapped physical range and an index inside the table, so it lies
  // in the direct map the creator vouched for; nothing is dereferenced.
  @_semantics("tarwin.context.any")
  private func slot(table: UInt64, index: Int, bits: Int) -> UnsafeMutablePointer<UInt64>? {
    guard table & (pageBytes - 1) == 0, table >= physicalBase, table < physicalEnd, index >= 0,
      index < 1 << bits
    else { return nil }
    let address = directMapBase + UInt(table - physicalBase) + UInt(index) * 8
    return unsafe UnsafeMutablePointer<UInt64>(bitPattern: address)
  }

  @_semantics("tarwin.context.any")
  private func leafIndex(_ address: UInt64) -> Int {
    Int((address >> UInt64(format.pageShift)) & ((UInt64(1) << UInt64(format.indexBits)) - 1))
  }

  /// The table holding the page leaf of `address`: one load per level
  /// above it.
  // Invariant: `slot` answers only for an entry of a table frame inside the
  // direct map, which the creator keeps mapped and readable.
  @_semantics("tarwin.context.any")
  private func leafTable(_ address: UInt64) -> UInt64? {
    var table = root
    var depth = format.levels - 1
    while depth > 0 {
      let bits = depth == format.levels - 1 ? format.rootIndexBits : format.indexBits
      let shift = UInt64(format.pageShift + format.indexBits * depth)
      let index = Int((address >> shift) & ((UInt64(1) << UInt64(bits)) - 1))
      guard let slot = unsafe slot(table: table, index: index, bits: bits),
        let next = format.tablePhysical(unsafe slot.pointee, depth: depth)
      else { return nil }
      table = next
      depth -= 1
    }
    return table
  }

  /// Whether the page at `address` is translated; nil outside the range or
  /// where the tables no longer hold its leaf.
  // Invariant: as for `leafTable`.
  @_semantics("tarwin.context.any")
  public func isReachable(_ address: UInt64) -> Bool? {
    guard covers(address: address & ~(pageBytes - 1), length: pageBytes),
      let table = leafTable(address),
      let slot = unsafe slot(table: table, index: leafIndex(address), bits: format.indexBits)
    else { return nil }
    return format.pageReachable(unsafe slot.pointee)
  }

  /// Make every page of `[address, address + length)` reachable or not.
  /// Each entry is one store, so a concurrent walk reads the old leaf or
  /// the new one. Returns how many entries were stored; a page already in
  /// the state asked for is not stored again. The caller serializes
  /// changes (the heap's lock) and removes cached translations afterwards.
  // Invariant: `slot` answers only for an entry of a table frame inside the
  // direct map, which the creator keeps mapped; the leaf tables are the
  // ones found under the root the creator vouched for, and the range was
  // checked against the one they were verified for.
  @_semantics("tarwin.context.any")
  public mutating func change(address: UInt64, length: UInt64, reachable: Bool) -> Int {
    guard covers(address: address, length: length) else {
      refusedChanges &+= 1
      return 0
    }
    let page = pageBytes
    var address = address
    var remaining = length
    var stored = 0
    while remaining != 0 {
      let first = leafIndex(address)
      let count = Int(min(UInt64((1 << format.indexBits) - first), remaining >> UInt64(format.pageShift)))
      if let table = leafTable(address) {
        var index = first
        while index < first + count {
          if let slot = unsafe slot(table: table, index: index, bits: format.indexBits),
            let state = format.pageReachable(unsafe slot.pointee)
          {
            if state != reachable {
              let entry = unsafe slot.pointee
              let new = reachable ? format.exposed(entry) : format.withdrawn(entry)
              if unsafe store.store(table: table, index: index, entry: new, slot: slot) {
                stored += 1
              } else {
                refusedChanges &+= 1
              }
            }
          } else {
            refusedChanges &+= 1
          }
          index += 1
        }
      } else {
        refusedChanges &+= 1
      }
      address &+= UInt64(count) * page
      remaining -= UInt64(count) * page
    }
    return stored
  }
}

/// The pages withdrawn since the last `settle`, as one extent of the range:
/// a single word, so a withdrawal under the heap's lock and a `settle`
/// outside it never see half of each other's update.
public struct KernelRangePending: ~Copyable {
  /// First page in the high half, end page in the low half; 0 is nothing.
  private let word = KernelAtomicUInt64(0)

  public init() {}

  /// Add pages `first ..< end` of the range (`end` at most 2^32 - 1).
  @_semantics("tarwin.context.any")
  public borrowing func note(first: UInt32, end: UInt32) {
    guard first < end else { return }
    var seen = word.loadRelaxed()
    while true {
      var low = first
      var high = end
      if seen != 0 {
        low = min(low, UInt32(truncatingIfNeeded: seen >> 32))
        high = max(high, UInt32(truncatingIfNeeded: seen))
      }
      let result = word.compareExchangeAcqRel(
        expected: seen, desired: UInt64(low) << 32 | UInt64(high))
      if result.exchanged { return }
      seen = result.original
    }
  }

  /// The extent noted since the last call, which this call empties.
  @_semantics("tarwin.context.any")
  public borrowing func take() -> (first: UInt32, end: UInt32)? {
    let seen = word.exchangeSeqCst(0)
    guard seen != 0 else { return nil }
    return (UInt32(truncatingIfNeeded: seen >> 32), UInt32(truncatingIfNeeded: seen))
  }
}

/// The composition's removal of cached kernel translations on every
/// processor, for the architectures whose invalidation instructions act on
/// the processor that runs them (x64 without INVLPGB, rv64). It runs the
/// request on the calling processor and on every other one, through its
/// remote calls, and returns when each has run it.
@safe
public struct KernelRangeCarrier {
  /// `(context, start, end)`: every cached translation of the kernel
  /// addresses `[start, end)`, which the port has checked the architecture
  /// can name page by page, or, with `start == end`, every translation,
  /// global ones included. False when it could not be completed.
  public typealias Run = @convention(c) (UnsafeRawPointer?, UInt64, UInt64) -> Bool

  private let context: UnsafeRawPointer?
  private let operation: Run

  // Invariant: the callback and the context word are supplied together by
  // the composition, which keeps the context valid for as long as the
  // callback can run; they are only stored here.
  public init(context: UnsafeRawPointer? = nil, run: Run) {
    unsafe self.context = context
    unsafe operation = run
  }

  // Invariant: as for the initializer; the addresses are passed as numbers
  // and not accessed.
  @_semantics("tarwin.context.any.asserted")
  func run(start: UInt64, end: UInt64) -> Bool {
    unsafe operation(context, start, end)
  }
}
