import Foundation

/// Fixed-size cache of recently read sorted-table data blocks, kept decoded.
///
/// The slot mapping follows the storage specification: block `n` in table `t`
/// uses `(n + 61 * t) mod cachedBlocks`. A different block replaces the slot,
/// so cache eviction needs no linked list or timestamp bookkeeping. A block is
/// read, checked and decoded once when it enters its slot; a hit costs
/// nothing more than the slot lookup.
///
/// The cache is a reference type with one lock per slot because store read
/// snapshots use it concurrently. Holding a slot lock through the decode makes
/// two readers of the same block do the work once; readers whose blocks map
/// to different slots proceed in parallel. Entries are immutable value-type
/// arrays once installed, so handing an array to a reader never shares mutable
/// state.
internal final class KeptBlocks: @unchecked Sendable {
  private struct Slot {
    var table: DatabaseUInt
    var block: Int
    var packed: PackedBlock
    /// What the decoded block holds in memory (``BlockCacheBudget``).
    var cost: Int
  }

  private final class SlotState: @unchecked Sendable {
    let lock = NSLock()
    var slot: Slot?
  }

  private let slots: [SlotState]

  /// The largest decompressed block a slot keeps: twice
  /// ``Tuning/blockBytes``, so the cache stays near its intended size.
  static let largestKeptBlock = 2 * Tuning.blockBytes

  /// What its kept blocks count against.
  private let budget: BlockCacheBudget

  init(count: Int = Tuning.cachedBlocks, budget: BlockCacheBudget = .shared) {
    slots = (0..<count).map { _ in SlotState() }
    self.budget = budget
    budget.register(self)
  }

  /// Drops the block of a random slot no reader is using, giving its bytes
  /// back to the budget; false when the tries found none.
  fileprivate func evictOne() -> Bool {
    for _ in 0..<4 {
      let state = slots[Int.random(in: 0..<slots.count)]
      guard state.lock.try() else { continue }
      let dropped = state.slot
      state.slot = nil
      state.lock.unlock()
      if let dropped {
        budget.release(dropped.cost)
        return true
      }
    }
    return false
  }

  /// Leave in-flight reads alone. A later pressure event can reclaim them.
  fileprivate func discardIdleBlocks() {
    var freed = 0
    for state in slots where state.lock.try() {
      freed += state.slot?.cost ?? 0
      state.slot = nil
      state.lock.unlock()
    }
    budget.release(freed)
  }

  deinit {
    var held = 0
    for state in slots {
      state.lock.lock()
      held += state.slot?.cost ?? 0
      state.lock.unlock()
    }
    budget.release(held)
  }

  /// Returns a block's entries in table order, packed, from its slot or
  /// read, checked, decoded and installed there.
  func block(
    table: DatabaseUInt,
    number: Int,
    handle: BlockHandle,
    file: StorageFile,
    format: TableCodec.Format
  ) throws -> PackedBlock {
    let tablePart = table.remainder(dividingBy: UInt64(slots.count))
    let slotIndex = (number % slots.count + 61 * Int(tablePart) % slots.count)
      % slots.count
    let state = slots[slotIndex]
    state.lock.lock()
    defer { state.lock.unlock() }
    if let slot = state.slot, slot.table == table, slot.block == number {
      return slot.packed
    }

    let checkedLength = handle.length.addingReportingOverflow(4)
    guard handle.length >= 0, !checkedLength.overflow else {
      throw KwiftDBError.corruptStorage("data block length overflow")
    }
    let stored = try file.read(at: handle.offset, count: checkedLength.partialValue)
    let content = stored.prefix(handle.length)
    let checksumBytes = Array(stored.suffix(4))
    let expected = (UInt32(checksumBytes[0]) << 24)
      | (UInt32(checksumBytes[1]) << 16)
      | (UInt32(checksumBytes[2]) << 8)
      | UInt32(checksumBytes[3])
    guard CRC32C.checksum(content) == expected else {
      throw KwiftDBError.corruptStorage("data block checksum mismatch at offset \(handle.offset)")
    }
    let block: Data
    switch format {
    case .v1: block = Data(content)
    case .v2: block = try BlockCompression.load(Data(content))
    }
    // A block far over the target size holds a large value (a blob chunk is
    // 256 KiB): kept, it would make a slot cost several times what the cache
    // is sized for, and a cache of them grew to hundreds of megabytes in
    // Cairn's server (2026-12-07). Reading one again costs one read and
    // decode, which a value that size dwarfs anyway; it is not packed
    // either, which would copy its values once more.
    let decoded = try Self.decode(block, format: format)
    guard block.count <= Self.largestKeptBlock else { return PackedBlock(unpacked: decoded) }
    let packed = PackedBlock(decoded)
    // Exactly what the packed block holds.
    let cost = packed.heldBytes
    // Past the budget, a random kept block somewhere (in any store) makes
    // room: without that, whichever blocks came first stayed forever and a
    // newly hot block was decoded again on every read (the 2026-12-07
    // storm: most of blobs/missing's time).
    let old = state.slot?.cost ?? 0
    var kept = budget.replace(old, with: cost)
    var tries = 0
    while !kept, tries < 8, budget.evictSomewhere() {
      kept = budget.replace(old, with: cost)
      tries += 1
    }
    if kept {
      state.slot = Slot(table: table, block: number, packed: packed, cost: cost)
    }
    return packed
  }

  /// Decodes a checked, decompressed data block into its entries.
  static func decode(_ bytes: Data, format: TableCodec.Format) throws -> [Entry] {
    var reader = BinaryReader(bytes)
    var entries: [Entry] = []
    while !reader.isAtEnd {
      let entry: Entry
      switch format {
      case .v1:
        entry = try TableCodec.readEntry(from: &reader)
      case .v2:
        entry = try TableCodec.readEntry(from: &reader, sharingPrefixWith: entries.last?.key ?? [])
      }
      if let previous = entries.last,
         !previous.precedes(key: entry.key, sequence: entry.sequence) {
        throw KwiftDBError.corruptStorage("sorted-table data block is out of order")
      }
      entries.append(entry)
    }
    return entries
  }
}

/// How much memory the decoded blocks of every store in the process may
/// hold together.
///
/// Each store keeps a point-read cache of 2,048 blocks and a scan cache of
/// 256, sized for 64 MiB of block bytes; before blocks were kept packed
/// (``PackedBlock``) a block of small entries took about twice that, and a process with five
/// stores (Cairn's records, blobs, accounts, replication log) and the
/// compactions' own caches could hold well over a gigabyte that way. On
/// 2026-12-07 Cairn's server reached 1.9 GiB under load, most of it decoded
/// blocks, on a machine with 1.3 GiB. Past the limit a newly read block
/// takes the place of a random kept one, in whichever store holds it.
public final class BlockCacheBudget: @unchecked Sendable {
  /// The process's budget.
  public static let shared = BlockCacheBudget()

  private let lock = NSLock()
  private var limit: Int
  private var held = 0

  init(limit: Int = 256 << 20) {
    self.limit = limit
  }

  /// Sets the bytes every store's decoded blocks may hold together
  /// (256 MiB unless set). A smaller limit than what is held now applies as
  /// blocks are replaced.
  public func setLimit(bytes: Int) {
    lock.lock()
    limit = max(bytes, 0)
    lock.unlock()
  }

  /// Releases idle decoded blocks across stores sharing this budget.
  /// Does not wait for readers, close a store, change the budget or
  /// discard pending writes. Later reads repopulate the cache on demand.
  public func discardIdleBlocks() {
    lock.lock()
    let live = caches.compactMap(\.cache)
    lock.unlock()
    for cache in live { cache.discardIdleBlocks() }
  }

  /// The bytes decoded blocks hold now.
  public var heldBytes: Int {
    lock.lock()
    defer { lock.unlock() }
    return held
  }

  /// Swaps a kept block of `old` bytes for one of `new`, when the budget
  /// allows; false keeps the old one.
  func replace(_ old: Int, with new: Int) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard new <= old || held - old + new <= limit else { return false }
    held += new - old
    return true
  }

  func release(_ bytes: Int) {
    lock.lock()
    held -= bytes
    lock.unlock()
  }

  private struct Registered {
    weak var cache: KeptBlocks?
  }

  /// Every live cache charged here, for eviction.
  private var caches: [Registered] = []

  func register(_ cache: KeptBlocks) {
    lock.lock()
    caches.removeAll { $0.cache == nil }
    caches.append(Registered(cache: cache))
    lock.unlock()
  }

  /// Drops one kept block from a random cache; false when none was found.
  /// Called without any budget lock held: the victim takes its slot's lock
  /// only if it is free, so two readers evicting at once cannot deadlock.
  func evictSomewhere() -> Bool {
    lock.lock()
    let live = caches.compactMap(\.cache)
    lock.unlock()
    guard !live.isEmpty else { return false }
    return live.randomElement()!.evictOne()
  }
}
