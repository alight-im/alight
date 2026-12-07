import Foundation

/// One immutable sorted table, with its Bloom filter and index held in memory.
///
/// Opening a table reads only its footer, filter, and index. Data blocks are
/// fetched on demand and checked against their CRC-32C before entering the
/// shared fixed-size block cache. `KIRADB01` and `KIRADB02` tables both open;
/// every new table is written as `KIRADB02`.
internal final class SortedTable: @unchecked Sendable {
  let record: TableRecord
  let size: UInt64
  /// Nil only for an unavailable table, which has no readable file.
  private let file: StorageFile?
  /// Why the table cannot be read at all (its footer or index is
  /// unreadable), for a table the store keeps in place so reads that reach
  /// its keys fail instead of skipping them.
  let unavailable: String?
  /// Nil only for a table opened for salvage whose filter block is
  /// unreadable: every key may then be in it.
  private let filter: BloomFilter?
  /// Why the filter block could not be read, for a table opened for salvage.
  let filterFailure: String?
  private let handles: [BlockHandle]
  private let format: TableCodec.Format
  /// Read snapshots pin a table while it is retired from the manifest. The
  /// count itself is the table's only mutable state; table bytes, index and
  /// filter are immutable after opening, and file reads are synchronized in
  /// `StorageFile`.
  private let readPinLock = NSLock()
  private var readPins = 0

  private init(
    record: TableRecord, size: UInt64, file: StorageFile?, filter: BloomFilter?, filterFailure: String? = nil,
    handles: [BlockHandle], format: TableCodec.Format, unavailable: String? = nil
  ) {
    self.unavailable = unavailable
    self.record = record
    self.size = size
    self.file = file
    self.filter = filter
    self.filterFailure = filterFailure
    self.handles = handles
    self.format = format
    heldBytes = Self.heldBytes(filter: filter, handles: handles)
  }

  /// About how many bytes of memory the table holds for as long as it is
  /// open: its Bloom filter and its block index, every block's last key a
  /// heap array of its own. Neither is in the block cache, and both grow
  /// with the table, so a store's open tables cost memory in proportion to
  /// its size (``StoreMemoryUse/tableIndexBytes``).
  let heldBytes: Int

  /// The filter's bits and the index: each handle inline in its array, and
  /// each last key an array allocation (a 32-byte header, rounded to 16).
  private static func heldBytes(filter: BloomFilter?, handles: [BlockHandle]) -> Int {
    let arrayHeader = 32
    let filterBytes = filter.map { arrayHeader + $0.bits.count } ?? 0
    let indexBytes = arrayHeader + handles.count * MemoryLayout<BlockHandle>.stride
    let keyBytes = handles.reduce(0) { total, handle in
      total + (arrayHeader + handle.lastKey.count + 15) / 16 * 16
    }
    return filterBytes + indexBytes + keyBytes
  }

  /// Opens a table and reads the footer, filter, and block index.
  ///
  /// With `toleratingFilter`, a filter block that fails its checksum or does
  /// not decode leaves the table without a filter (``filterFailure`` says
  /// why) instead of failing the open: salvage reads such a table's data
  /// blocks, whose own checksums still guard them.
  static func open(record: TableRecord, at url: URL, toleratingFilter: Bool = false) throws -> SortedTable {
    let file = try StorageFile.openForReading(at: url)
    do {
      let size = try file.size()
      guard size >= UInt64(TableCodec.footerBytes) else {
        throw KwiftDBError.corruptStorage("table is shorter than its footer")
      }
      let footerOffset = size - UInt64(TableCodec.footerBytes)
      let footerData = try file.read(at: footerOffset, count: TableCodec.footerBytes)
      var footer = BinaryReader(footerData)
      let filterOffset = UInt64(try footer.readBigEndianUInt32())
      let filterLength = Int(try footer.readBigEndianUInt32())
      let indexOffset = UInt64(try footer.readBigEndianUInt32())
      let indexLength = Int(try footer.readBigEndianUInt32())
      let format = try TableCodec.format(magic: footer.readBytes(count: TableCodec.magicV2.count))
      guard footer.isAtEnd else {
        throw KwiftDBError.corruptStorage("table footer magic or length is invalid")
      }

      let filterEnd = try checkedEnd(offset: filterOffset, length: filterLength)
      let indexEnd = try checkedEnd(offset: indexOffset, length: indexLength)
      guard filterEnd == indexOffset, indexEnd == footerOffset else {
        throw KwiftDBError.corruptStorage("table footer ranges are inconsistent")
      }
      var filter: BloomFilter?
      var filterFailure: String?
      do {
        filter = try BloomFilter.decode(try readCheckedBlock(file, offset: filterOffset, length: filterLength))
      } catch let error as KwiftDBError {
        guard toleratingFilter, case .corruptStorage = error else { throw error }
        filterFailure = "filter block: \(error)"
      }
      let indexData = try readCheckedBlock(file, offset: indexOffset, length: indexLength)
      var indexReader = BinaryReader(indexData)
      var handles: [BlockHandle] = []
      while !indexReader.isAtEnd {
        let handle = try TableCodec.readBlockHandle(from: &indexReader)
        guard handle.length > 0, handle.offset < filterOffset else {
          throw KwiftDBError.corruptStorage("table index points outside its data blocks")
        }
        handles.append(handle)
      }
      guard !handles.isEmpty else { throw KwiftDBError.corruptStorage("table has no data blocks") }
      for pair in zip(handles, handles.dropFirst()) {
        guard !KeyOrder.precedes(pair.1.lastKey, pair.0.lastKey) else {
          throw KwiftDBError.corruptStorage("table index keys are out of order")
        }
      }
      return SortedTable(
        record: record, size: size, file: file, filter: filter, filterFailure: filterFailure, handles: handles, format: format)
    } catch {
      try? file.close()
      throw error
    }
  }

  /// Writes sorted entries into a new table, including checksums and footer.
  ///
  /// The caller supplies entries ordered by key ascending and sequence
  /// descending. The returned manifest record uses the first and last keys in
  /// that order. The file is synchronized before this method returns.
  static func write(
    entries: [Entry],
    level: Int,
    number: DatabaseUInt,
    at url: URL,
    format: TableCodec.Format = .v2
  ) throws -> (record: TableRecord, size: UInt64) {
    guard !entries.isEmpty else { throw KwiftDBError.io("cannot write an empty sorted table") }
    var iterator = entries.makeIterator()
    return try write(level: level, number: number, at: url, format: format) { iterator.next() }
  }

  /// Writes the entries `next` yields, in the same order as
  /// ``write(entries:level:number:at:format:)``, holding only one block of
  /// them at a time: a merge of large tables streams through it.
  static func write(
    level: Int,
    number: DatabaseUInt,
    at url: URL,
    format: TableCodec.Format = .v2,
    next: () throws -> Entry?
  ) throws -> (record: TableRecord, size: UInt64) {
    let file = try StorageFile.createNew(at: url)
    do {
      var first: Entry?
      var last: Entry?
      var handles: [BlockHandle] = []
      var firstKeys: [[UInt8]] = []
      var keys: [[UInt8]] = []
      var block = Data()
      var blockFirstKey: [UInt8] = []
      var previousKey: [UInt8] = []

      while let entry = try next() {
        if first == nil { first = entry }
        last = entry
        if block.isEmpty {
          blockFirstKey = entry.key
          previousKey = []
        }
        switch format {
        case .v1: TableCodec.append(entry, to: &block)
        case .v2: TableCodec.append(entry, sharingPrefixWith: previousKey, to: &block)
        }
        previousKey = entry.key
        if keys.last != entry.key { keys.append(entry.key) }
        if block.count >= Tuning.blockBytes {
          try appendDataBlock(block, lastKey: entry.key, firstKey: blockFirstKey, format: format, to: file, handles: &handles, firstKeys: &firstKeys)
          block.removeAll(keepingCapacity: true)
        }
      }
      guard let first, let last else { throw KwiftDBError.io("cannot write an empty sorted table") }
      if !block.isEmpty {
        try appendDataBlock(block, lastKey: last.key, firstKey: blockFirstKey, format: format, to: file, handles: &handles, firstKeys: &firstKeys)
      }

      let filter = try BloomFilter.build(keys: keys)
      let filterBlock = filter.encode()
      let filterOffset = try file.append(checked(filterBlock))
      let indexOffset = try file.size()
      var indexBlock = Data()
      for (number, handle) in handles.enumerated() {
        let indexKey: [UInt8]
        switch format {
        case .v1:
          indexKey = handle.lastKey
        case .v2:
          indexKey = number + 1 < handles.count
            ? TableCodec.separator(after: handle.lastKey, before: firstKeys[number + 1])
            : TableCodec.successor(of: handle.lastKey)
        }
        TableCodec.append(BlockHandle(lastKey: indexKey, offset: handle.offset, length: handle.length), to: &indexBlock)
      }
      let storedIndexOffset = try file.append(checked(indexBlock))
      guard storedIndexOffset == indexOffset else {
        throw KwiftDBError.io("sorted-table index offset changed unexpectedly")
      }

      let footerValues = [
        filterOffset,
        UInt64(filterBlock.count),
        indexOffset,
        UInt64(indexBlock.count),
      ]
      guard footerValues.allSatisfy({ $0 <= UInt64(UInt32.max) }) else {
        throw KwiftDBError.io("sorted table exceeds the four-byte footer range")
      }
      var footer = Data()
      for value in footerValues { BinaryWriter.appendBigEndian(UInt32(value), to: &footer) }
      footer.append(contentsOf: format == .v2 ? TableCodec.magicV2 : TableCodec.magicV1)
      _ = try file.append(footer)
      try file.synchronize()
      let size = try file.size()
      try file.close()

      return (
        TableRecord(level: level, number: number, smallest: first.key, largest: last.key),
        size
      )
    } catch {
      try? file.close()
      throw error
    }
  }

  /// A table that cannot be read, kept in its level so every read reaching
  /// its keys fails rather than silently missing them.
  static func unavailable(record: TableRecord, reason: String) -> SortedTable {
    SortedTable(record: record, size: 0, file: nil, filter: nil, handles: [], format: .v2, unavailable: reason)
  }

  /// The error every read of an unavailable table throws.
  func unavailableError() -> KwiftDBError? {
    unavailable.map { KwiftDBError.corruptStorage("table \(record.number) is damaged and its keys cannot be read: \($0)") }
  }

  /// Opens a table just written and checks every block's checksum, so a
  /// table the disk did not store faithfully never enters the manifest.
  /// Opening checks the footer, filter and index; the data blocks are read
  /// raw and checked without being decoded, which keeps the read-back cheap
  /// next to the writes it runs beside.
  ///
  /// - Throws: `KwiftDBError.corruptStorage` naming the table when a block
  ///   fails its checksum.
  static func readBack(_ record: TableRecord, at url: URL) throws {
    let table = try open(record: record, at: url)
    do {
      guard let file = table.file else { throw KwiftDBError.corruptStorage("table \(record.number) has no file") }
      for handle in table.handles {
        _ = try readCheckedBlock(file, offset: handle.offset, length: handle.length)
      }
    } catch {
      try table.close()
      throw KwiftDBError.corruptStorage("table \(record.number) failed its read-back after writing: \(error)")
    }
    try table.close()
  }

  /// Returns the newest version of `key` visible at `snapshot`.
  func find(
    _ key: [UInt8],
    at snapshot: DatabaseUInt,
    cache: KeptBlocks
  ) throws -> Version? {
    if let error = unavailableError() { throw error }
    if let filter, !filter.mayContain(key) { return nil }
    var index = firstBlock(whoseLastKeyIsAtLeast: key)
    while index < handles.count {
      let handle = handles[index]
      let entries = try readEntries(in: index, cache: cache)
      for entry in entries[Self.firstEntry(atLeast: key, in: entries)...] {
        guard entry.key == key else { return nil }
        if entry.sequence <= snapshot { return entry.version }
      }
      if handle.lastKey != key { return nil }
      index += 1
    }
    return nil
  }

  /// Whether any version of `key` is physically present, ignoring sequence
  /// visibility. Compaction uses this to decide whether a deletion still
  /// shadows an older version in a deeper table.
  func contains(_ key: [UInt8], cache: KeptBlocks) throws -> Bool {
    if let error = unavailableError() { throw error }
    if let filter, !filter.mayContain(key) { return false }
    var index = firstBlock(whoseLastKeyIsAtLeast: key)
    while index < handles.count {
      let handle = handles[index]
      let entries = try readEntries(in: index, cache: cache)
      for entry in entries[Self.firstEntry(atLeast: key, in: entries)...] {
        guard entry.key == key else { return false }
        return true
      }
      if handle.lastKey != key { return false }
      index += 1
    }
    return false
  }

  /// Returns all key versions in the half-open range `[start, end)`.
  func entries(
    from start: [UInt8],
    to end: [UInt8],
    cache: KeptBlocks
  ) throws -> [Entry] {
    guard KeyOrder.precedes(start, end) else { return [] }
    if let error = unavailableError() { throw error }
    var result: [Entry] = []
    var index = firstBlock(whoseLastKeyIsAtLeast: start)
    while index < handles.count {
      let handle = handles[index]
      let entries = try readEntries(in: index, cache: cache)
      for entry in entries[Self.firstEntry(atLeast: start, in: entries)...] {
        guard KeyOrder.precedes(entry.key, end) else { break }
        result.append(entry)
      }
      if !KeyOrder.precedes(handle.lastKey, end) { break }
      index += 1
    }
    return result
  }

  /// The number of data blocks, which ``entries(inBlock:cache:)`` reads one at a time.
  var blockCount: Int { handles.count }

  /// Reads one data block's entries in table order, for merges that stream.
  func entries(inBlock number: Int, cache: KeptBlocks) throws -> [Entry] {
    if let error = unavailableError() { throw error }
    return try readEntries(in: number, cache: cache)
  }

  /// The last key of data block `number`, inclusive: with the previous
  /// block's, it bounds the keys the block holds.
  func lastKey(ofBlock number: Int) -> [UInt8] { handles[number].lastKey }

  /// Reads every data block once, checking its checksum, encoding and entry
  /// order without materializing the table. Verification and scrubbing use
  /// this so a table larger than memory costs one decoded block at a time.
  ///
  /// The per-block decoder checks order inside each block; the boundary check
  /// here is the only place the order of one block's last entry against the
  /// next block's first is verified.
  func validateBlocks(cache: KeptBlocks) throws {
    if let error = unavailableError() { throw error }
    var previous: Entry?
    for index in handles.indices {
      for entry in try readEntries(in: index, cache: cache) {
        if let previous, !previous.precedes(key: entry.key, sequence: entry.sequence) {
          throw KwiftDBError.corruptStorage("sorted-table entries are out of order across data blocks")
        }
        previous = entry
      }
    }
  }

  /// Reads every entry in table order.
  func allEntries(cache: KeptBlocks) throws -> [Entry] {
    if let error = unavailableError() { throw error }
    var result: [Entry] = []
    for index in handles.indices {
      result.append(contentsOf: try readEntries(in: index, cache: cache))
    }
    return result
  }

  /// Pins the table for a read snapshot. The store calls this while the
  /// table is still in its manifest, so a compaction cannot close it first.
  func pinForRead() {
    readPinLock.lock()
    readPins += 1
    readPinLock.unlock()
  }

  /// Releases a read snapshot's pin.
  func unpinForRead() {
    readPinLock.lock()
    readPins -= 1
    readPinLock.unlock()
  }

  /// Whether no read snapshot can still be using the table's file.
  var isIdleForClose: Bool {
    readPinLock.lock()
    defer { readPinLock.unlock() }
    return readPins == 0
  }

  /// Invalidates the cached read handle after the table leaves the manifest
  /// and all readers have released their pins.
  func close() throws { try file?.close() }

  /// The first data block that can hold `key` or anything after it.
  func firstBlock(whoseLastKeyIsAtLeast key: [UInt8]) -> Int {
    var lower = 0
    var upper = handles.count
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if KeyOrder.precedes(handles[middle].lastKey, key) {
        lower = middle + 1
      } else {
        upper = middle
      }
    }
    return lower
  }

  private func readEntries(in number: Int, cache: KeptBlocks) throws -> [Entry] {
    guard let file else { throw unavailableError() ?? KwiftDBError.corruptStorage("table \(record.number) has no file") }
    return try cache.entries(table: record.number, number: number, handle: handles[number], file: file, format: format)
  }

  /// The index of the first entry in `entries` whose key is not before `key`.
  private static func firstEntry(atLeast key: [UInt8], in entries: [Entry]) -> Int {
    var lower = 0
    var upper = entries.count
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if KeyOrder.precedes(entries[middle].key, key) { lower = middle + 1 } else { upper = middle }
    }
    return lower
  }

  private static func appendDataBlock(
    _ block: Data,
    lastKey: [UInt8],
    firstKey: [UInt8],
    format: TableCodec.Format,
    to file: StorageFile,
    handles: inout [BlockHandle],
    firstKeys: inout [[UInt8]]
  ) throws {
    let stored = format == .v2 ? BlockCompression.store(block) : block
    let offset = try file.append(checked(stored))
    handles.append(BlockHandle(lastKey: lastKey, offset: offset, length: stored.count))
    firstKeys.append(firstKey)
  }

  private static func checked(_ block: Data) -> Data {
    var stored = block
    CRC32C.append(CRC32C.checksum(block), to: &stored)
    return stored
  }

  private static func readCheckedBlock(_ file: StorageFile, offset: UInt64, length: Int) throws -> Data {
    let (storedLength, overflow) = length.addingReportingOverflow(4)
    guard length >= 0, !overflow else { throw KwiftDBError.corruptStorage("table block length overflow") }
    let stored = try file.read(at: offset, count: storedLength)
    let content = stored.prefix(length)
    let checksum = Array(stored.suffix(4))
    let expected = (UInt32(checksum[0]) << 24)
      | (UInt32(checksum[1]) << 16)
      | (UInt32(checksum[2]) << 8)
      | UInt32(checksum[3])
    guard CRC32C.checksum(content) == expected else {
      throw KwiftDBError.corruptStorage("table block checksum mismatch at offset \(offset)")
    }
    return Data(content)
  }

  private static func checkedEnd(offset: UInt64, length: Int) throws -> UInt64 {
    guard length >= 0 else { throw KwiftDBError.corruptStorage("negative table block length") }
    let (withBlock, blockOverflow) = offset.addingReportingOverflow(UInt64(length))
    let (end, checksumOverflow) = withBlock.addingReportingOverflow(4)
    guard !blockOverflow, !checksumOverflow else {
      throw KwiftDBError.corruptStorage("table block range overflow")
    }
    return end
  }

}
