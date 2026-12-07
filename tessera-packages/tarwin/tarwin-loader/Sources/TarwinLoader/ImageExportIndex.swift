// The exports of one framework image, indexed for eager binding (Tarwin.md
// section 7.2 step 3: "binds imports eagerly against the images already
// loaded or the frameworks it loads in turn (RIDL link check, TIR-RT-0200)";
// TVISA.md sections 6.3 and 18.4).
//
// An image's exported functions and data are its native dynamic symbol
// table. Binding an import by walking that table costs the table per import;
// an image with thousands of imports against a framework with tens of
// thousands of exports would pay their product at every process start. The
// index is built once per image instance, while the authenticated file is in
// hand, into storage the kernel pins with the instance:
//
//   - one record per export, sorted by the hash of its name, so a symbol is
//     found by a binary search and one comparison of bytes;
//   - a copy of the symbol names, so the comparison is exact and needs no
//     file;
//   - for a function, the type tag its entry carries (TVISA.md section 17.2),
//     read from the code after the entry was proved to be a tagged landing
//     pad of this machine, so the importer's tag is checked against what the
//     callee enforces;
//   - a copy of the image's RIDL metadata (KLF-RIDL section 24.3), which the
//     link check reads.
//
// Everything in it is relative to the image, so the processes that share an
// instance share its index.

/// One export. Thirty-two bytes of pinned storage each.
public struct ImageExportRecord {
  var hash: UInt64 = 0
  /// Image-relative address of the function entry or the data object.
  var value: UInt64 = 0
  /// Offset and length of the name in the index's copy of the names.
  var name: UInt32 = 0
  var length: UInt32 = 0
  /// A function's type tag; zero for data.
  var tag: UInt32 = 0
  var kind: UInt8 = 0

  public init() {}
}

/// What an index of an image needs pinned.
public struct ImageExportRequirement: Equatable, Sendable {
  /// Records: the image's exports.
  public let exports: Int
  /// Bytes of symbol names.
  public let nameBytes: Int
  /// Bytes of RIDL metadata; zero for an image without any.
  public let metadataBytes: Int
}

/// Pinned storage of one index, the index's alone for its lifetime.
public struct ImageExportStorage {
  public var records: UnsafeMutableBufferPointer<ImageExportRecord>
  public var names: UnsafeMutableRawBufferPointer
  public var metadata: UnsafeMutableRawBufferPointer

  public init(
    records: UnsafeMutableBufferPointer<ImageExportRecord>,
    names: UnsafeMutableRawBufferPointer, metadata: UnsafeMutableRawBufferPointer
  ) {
    self.records = records
    self.names = names
    self.metadata = metadata
  }
}

/// An export found by name.
public struct ImageExport: Equatable, Sendable {
  /// Image-relative address.
  public let address: UInt64
  public let kind: LoaderImportKind
  /// The tag the function's entry carries; zero for data.
  public let typeTag: UInt32
}

/// The longest symbol an import record can name (its text has a 16-bit
/// length); a longer export can be bound by nothing.
private let longestExportName = 0xffff

private func exportNameHash(_ bytes: UnsafeRawBufferPointer, _ range: Range<Int>) -> UInt64 {
  var hash: UInt64 = 0xcbf2_9ce4_8422_2325
  for at in range {
    hash = (hash ^ UInt64(bytes[at])) &* 0x0000_0100_0000_01b3
  }
  return hash
}

func loaderNameHash(_ name: UnsafeRawBufferPointer) -> UInt64 {
  exportNameHash(name, 0..<name.count)
}

private struct DynamicTables {
  let symbols: Range<Int>
  let strings: Range<Int>
  let sectionTable: Int
  let sectionCount: Int
}

private enum DynamicLookup {
  case absent, invalid
  case found(DynamicTables)
}

extension ELFReader {
  /// The dynamic symbol table and its strings, bounded. The inventory check
  /// of image inspection has validated their structure; this repeats only
  /// what keeps every later read inside the file.
  fileprivate func dynamicTables() -> DynamicLookup {
    let offset = u64(40)
    let count = Int(u16(60))
    if offset == 0 { return count == 0 ? .absent : .invalid }
    guard (1..<0xff00).contains(count), u16(58) == 64, offset >= 64,
      imageContains(UInt64(bytes.count), offset, UInt64(count) * 64)
    else { return .invalid }
    let table = Int(offset)
    var symbolsAt: Int?
    for index in 1..<count {
      let header = table + index * 64
      if u32(header + 4) == 11 {
        guard symbolsAt == nil else { return .invalid }
        symbolsAt = header
      }
    }
    guard let symbolsAt else { return .absent }
    let link = Int(u32(symbolsAt + 40))
    guard u64(symbolsAt + 56) == 24, link > 0, link < count,
      let symbols = extent(at: symbolsAt + 24), symbols.count >= 24, symbols.count % 24 == 0
    else { return .invalid }
    let stringsAt = table + link * 64
    guard u32(stringsAt + 4) == 3, let strings = extent(at: stringsAt + 24),
      strings.count >= 1, strings.count <= Int(UInt32.max),
      bytes[strings.lowerBound] == 0, bytes[strings.upperBound - 1] == 0,
      !symbols.overlaps(strings)
    else { return .invalid }
    return .found(
      DynamicTables(symbols: symbols, strings: strings, sectionTable: table, sectionCount: count))
  }

  /// The type tag stored before a function entry, when the entry is a tagged
  /// landing pad of `machine` inside a read-execute segment.
  fileprivate func entryTag(
    _ entry: UInt64, machine: UInt16, programs: Range<Int>, hint: inout Int?
  ) -> UInt32? {
    guard entry & 15 == 0, entry >= 4 else { return nil }
    func tagAddress(_ header: Int) -> Int? {
      let address = u64(header + 16)
      guard u32(header) == 1, u32(header + 4) == 5, entry - 4 >= address,
        imageContains(u64(header + 32), entry - 4 - address, 4),
        imageContains(UInt64(bytes.count), u64(header + 8), u64(header + 32))
      else { return nil }
      return Int(u64(header + 8) + (entry - 4 - address))
    }
    var at = hint.flatMap { tagAddress($0) }
    if at == nil {
      for header in stride(from: programs.lowerBound, to: programs.upperBound, by: 56) {
        if let found = tagAddress(header) {
          at = found
          hint = header
          break
        }
      }
    }
    guard let at else { return nil }
    let tag = u32(at)
    var entryHint = hint
    guard WireCursor.functionTag(tag),
      validLocalEntry(entry, tag: tag, machine: machine, programs: programs, hint: &entryHint)
    else { return nil }
    return tag
  }
}

/// What pinning an index of `image` takes, or nil when its export tables are
/// not the ones inspection admitted. `file` is the snapshot `image` was
/// inspected from.
public func imageExportRequirement(_ image: InspectedImage, file: UnsafeRawBufferPointer)
  -> ImageExportRequirement?
{
  guard relocationExtent(file.baseAddress, file.count) != nil, file.count >= 64 else { return nil }
  let reader = ELFReader(bytes: file)
  var exports = 0
  var names = 0
  switch reader.dynamicTables() {
  case .invalid: return nil
  case .absent: break
  case .found(let tables):
    exports = tables.symbols.count / 24 - 1
    names = tables.strings.count
  }
  var metadata = 0
  switch reader.findMetadataSection(".ridlmeta", programs: image.programHeaders, unloaded: true) {
  case .invalid: return nil
  case .absent: break
  case .found(let extent): metadata = extent.count
  }
  return ImageExportRequirement(exports: exports, nameBytes: names, metadataBytes: metadata)
}

public struct ImageExportIndex {
  let records: UnsafeBufferPointer<ImageExportRecord>
  let names: UnsafeRawBufferPointer
  /// The image's RIDL metadata; empty when it has none.
  let metadata: UnsafeRawBufferPointer

  /// Exports in the index.
  public var count: Int { records.count }
  /// True when the image is a RIDL module (it carries metadata).
  public var hasMetadata: Bool { !metadata.isEmpty }

  /// Index the exports of the framework `image`, inspected from `file` for
  /// `machine` and authenticated by the caller. Nil when the image is not a
  /// framework, `storage` is smaller than `imageExportRequirement` asks, two
  /// exports share a name, a function export is not a tagged landing pad in
  /// executable code, or the metadata is not a well-formed blob. `storage`
  /// may hold anything before and holds nothing meaningful after a refusal.
  public init?(
    _ image: InspectedImage, file: UnsafeRawBufferPointer, machine: UInt16,
    storage: ImageExportStorage
  ) {
    guard let need = imageExportRequirement(image, file: file),
      storage.records.count >= need.exports, storage.names.count >= need.nameBytes,
      storage.metadata.count >= need.metadataBytes,
      image.entry == 0, let profile = image.notes.profile, profile.count >= 2,
      profile.lowerBound >= 0, profile.upperBound <= file.count,
      file[profile.lowerBound + 1] == 1,
      let fileExtent = relocationExtent(file.baseAddress, file.count),
      let recordExtent = pinnedBufferExtent(storage.records),
      let nameExtent = relocationExtent(storage.names.baseAddress, storage.names.count),
      let metadataExtent = relocationExtent(storage.metadata.baseAddress, storage.metadata.count),
      !fileExtent.overlaps(recordExtent), !fileExtent.overlaps(nameExtent),
      !fileExtent.overlaps(metadataExtent), !recordExtent.overlaps(nameExtent),
      !recordExtent.overlaps(metadataExtent), !nameExtent.overlaps(metadataExtent)
    else { return nil }
    let reader = ELFReader(bytes: file)
    let records = storage.records

    if need.metadataBytes != 0 {
      guard
        case .found(let extent) = reader.findMetadataSection(
          ".ridlmeta", programs: image.programHeaders, unloaded: true)
      else { return nil }
      for at in 0..<extent.count { storage.metadata[at] = file[extent.lowerBound + at] }
      let copy = UnsafeRawBufferPointer(rebasing: storage.metadata[0..<extent.count])
      guard RIDLMetadata(bytes: copy).isValid else { return nil }
      metadata = copy
    } else {
      metadata = UnsafeRawBufferPointer(start: nil, count: 0)
    }

    if need.exports != 0 {
      guard case .found(let tables) = reader.dynamicTables() else { return nil }
      for at in 0..<tables.strings.count {
        storage.names[at] = file[tables.strings.lowerBound + at]
      }
      let strings = tables.strings
      var hint: Int?
      var index = 0
      for symbol in stride(from: tables.symbols.lowerBound + 24, to: tables.symbols.upperBound, by: 24)
      {
        let name = Int(reader.u32(symbol))
        guard name > 0, name < strings.count else { return nil }
        let start = strings.lowerBound + name
        let limit = min(strings.upperBound, start + longestExportName + 1)
        var end = start
        while end < limit && file[end] != 0 { end += 1 }
        guard end < limit, end != start, file[symbol + 5] == 0 else { return nil }
        var record = ImageExportRecord()
        record.hash = exportNameHash(file, start..<end)
        record.value = reader.u64(symbol + 8)
        record.name = UInt32(name)
        record.length = UInt32(end - start)
        switch file[symbol + 4] {
        case 0x12:
          guard
            let tag = reader.entryTag(
              record.value, machine: machine, programs: image.programHeaders, hint: &hint)
          else { return nil }
          record.tag = tag
          record.kind = LoaderImportKind.function.rawValue
        case 0x11:
          record.kind = LoaderImportKind.data.rawValue
        default: return nil
        }
        records[index] = record
        index += 1
      }
      // Heap sort by (hash, length, name bytes): no allocation and no
      // recursion, n log n whatever the input order. The full key makes
      // equal names adjacent and a lookup a binary search even among names
      // made to share a hash.
      let copied = UnsafeRawBufferPointer(rebasing: storage.names[0..<strings.count])
      func above(_ a: Int, _ b: Int) -> Bool {
        Self.order(records[a], records[b], copied) > 0
      }
      func siftDown(_ root: Int, _ count: Int) {
        var at = root
        while true {
          let left = at * 2 + 1
          guard left < count else { return }
          var large = left
          if left + 1 < count, above(left + 1, left) { large = left + 1 }
          guard above(large, at) else { return }
          let moved = records[at]
          records[at] = records[large]
          records[large] = moved
          at = large
        }
      }
      var heap = index / 2
      while heap > 0 {
        heap -= 1
        siftDown(heap, index)
      }
      var sorted = index
      while sorted > 1 {
        sorted -= 1
        let moved = records[0]
        records[0] = records[sorted]
        records[sorted] = moved
        siftDown(0, sorted)
      }
      // One name, one export.
      if index > 1 {
        for at in 1..<index where !above(at, at - 1) { return nil }
      }
      names = copied
      self.records = UnsafeBufferPointer(rebasing: records[0..<index])
    } else {
      names = UnsafeRawBufferPointer(start: nil, count: 0)
      self.records = UnsafeBufferPointer(start: nil, count: 0)
    }
  }

  /// Negative, zero or positive as `a` sorts before, with or after `b`.
  private static func order(
    _ a: ImageExportRecord, _ b: ImageExportRecord, _ names: UnsafeRawBufferPointer
  ) -> Int {
    if a.hash != b.hash { return a.hash < b.hash ? -1 : 1 }
    if a.length != b.length { return a.length < b.length ? -1 : 1 }
    for at in 0..<Int(a.length) {
      let x = names[Int(a.name) + at]
      let y = names[Int(b.name) + at]
      if x != y { return x < y ? -1 : 1 }
    }
    return 0
  }

  /// Whether the index's immutable record, name and metadata storage is
  /// entirely outside `extent`. Loading operations use this before writing
  /// memory pinned for another role: overlap is symmetric, so proving one
  /// write extent outside all three index extents keeps a loader write from
  /// rewriting the export evidence later resolution depends on.
  public func memoryDisjoint(from extent: Range<UInt>?) -> Bool {
    guard let extent, let recordExtent = pinnedBufferExtent(records),
      let nameExtent = relocationExtent(names.baseAddress, names.count),
      let metadataExtent = relocationExtent(metadata.baseAddress, metadata.count)
    else { return false }
    return !extent.overlaps(recordExtent) && !extent.overlaps(nameExtent)
      && !extent.overlaps(metadataExtent)
  }

  /// The export named exactly `symbol`, by one binary search over
  /// (hash, length, bytes).
  public func find(_ symbol: UnsafeRawBufferPointer) -> ImageExport? {
    guard !symbol.isEmpty, symbol.count <= longestExportName,
      relocationExtent(symbol.baseAddress, symbol.count) != nil
    else { return nil }
    let hash = loaderNameHash(symbol)
    var low = 0
    var high = records.count
    while low < high {
      let mid = low + (high - low) / 2
      let record = records[mid]
      var order = 0
      if record.hash != hash {
        order = record.hash < hash ? -1 : 1
      } else if Int(record.length) != symbol.count {
        order = Int(record.length) < symbol.count ? -1 : 1
      } else {
        for at in 0..<symbol.count {
          let x = names[Int(record.name) + at]
          let y = symbol[at]
          if x != y {
            order = x < y ? -1 : 1
            break
          }
        }
      }
      if order == 0 {
        guard let kind = LoaderImportKind(rawValue: record.kind) else { return nil }
        return ImageExport(address: record.value, kind: kind, typeTag: record.tag)
      }
      if order < 0 { low = mid + 1 } else { high = mid }
    }
    return nil
  }

  /// True when the image's metadata names it `module`.
  func isNamed(_ module: UnsafeRawBufferPointer) -> Bool {
    let reader = ELFReader(bytes: metadata)
    var cursor = WireCursor(reader: reader, pos: 0, end: metadata.count)
    guard cursor.take(8) != nil, let name = cursor.metadataString() else { return false }
    return bytesMatch(.init(rebasing: metadata[name]), module)
  }

  /// The RIDL link check for one import (KLF-RIDL section 24.5): the module
  /// lists `uuid` as current or supported. A retired ABI is refused.
  func supports(module: UnsafeRawBufferPointer, uuid: UnsafeRawBufferPointer) -> Bool {
    guard hasMetadata else { return false }
    return RIDLMetadata(bytes: metadata).supports(RIDLIdentity(name: module, uuid: uuid))
  }
}
