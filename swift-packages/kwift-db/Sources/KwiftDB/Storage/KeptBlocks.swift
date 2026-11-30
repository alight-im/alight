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
    var entries: [Entry]
  }

  private final class SlotState: @unchecked Sendable {
    let lock = NSLock()
    var slot: Slot?
  }

  private let slots: [SlotState]

  init(count: Int = Tuning.cachedBlocks) {
    slots = (0..<count).map { _ in SlotState() }
  }

  /// Returns a block's entries in table order, from its slot or read,
  /// checked, decoded and installed there.
  func entries(
    table: DatabaseUInt,
    number: Int,
    handle: BlockHandle,
    file: StorageFile,
    format: TableCodec.Format
  ) throws -> [Entry] {
    let tablePart = table.remainder(dividingBy: UInt64(slots.count))
    let slotIndex = (number % slots.count + 61 * Int(tablePart) % slots.count)
      % slots.count
    let state = slots[slotIndex]
    state.lock.lock()
    defer { state.lock.unlock() }
    if let slot = state.slot, slot.table == table, slot.block == number {
      return slot.entries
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
    let entries = try Self.decode(block, format: format)
    state.slot = Slot(table: table, block: number, entries: entries)
    return entries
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
