/// The wire kind of an imported symbol.
public enum LoaderImportKind: UInt8, Sendable {
  case function = 0
  case data = 1
}

/// The wire kind of an imported module.
public enum LoaderImportModuleKind: UInt8, Sendable {
  case ridl = 0
  case packageFramework = 1
}

/// One structurally decoded import; ranges are relative to the TLD1 section.
public struct LoaderImportRecord: Sendable {
  public let slot: UInt64
  public let kind: LoaderImportKind
  public let moduleKind: LoaderImportModuleKind
  public let abiUUID: Range<Int>
  public let typeTag: UInt32
  public let module: Range<Int>
  public let symbol: Range<Int>
}

/// A non-allocating cursor over syntactically valid import records.
///
/// The section is borrowed and must remain alive and immutable for the
/// cursor's lifetime and while using any ranges it returns. Decoding does
/// not authorize an image, prove an export's semantic type, perform RIDL
/// linking or validate cross-table destinations. Those remain the caller's
/// responsibilities before applying any binding.
public struct LoaderImportCursor {
  private var cursor: WireCursor
  private var remaining: UInt32

  /// The section must be the same immutable TLD1 that produced `directory`.
  /// Returns nil for a truncated or malformed import table.
  public init?(_ directory: LoaderDirectory, section: UnsafeRawBufferPointer) {
    let table = directory[.imports]
    guard relocationExtent(section.baseAddress, section.count) != nil,
      table.bytes.lowerBound >= 0, table.bytes.upperBound <= section.count
    else { return nil }
    let reader = ELFReader(bytes: section)
    var validation = WireCursor(reader: reader, pos: table.bytes.lowerBound, end: table.bytes.upperBound)
    guard validation.validate(.imports, count: table.count, limit: UInt64.max) else { return nil }
    cursor = WireCursor(reader: reader, pos: table.bytes.lowerBound, end: table.bytes.upperBound)
    remaining = table.count
  }

  /// Returns the next import in binding order, or nil at the end.
  public mutating func next() -> LoaderImportRecord? {
    guard remaining != 0, let record = cursor.take(30), let module = cursor.text(),
      let symbol = cursor.text(),
      let kind = LoaderImportKind(rawValue: cursor.reader.bytes[record + 8]),
      let moduleKind = LoaderImportModuleKind(rawValue: cursor.reader.bytes[record + 9])
    else { return nil }
    remaining -= 1
    return LoaderImportRecord(
      slot: cursor.reader.u64(record), kind: kind, moduleKind: moduleKind,
      abiUUID: (record + 10)..<(record + 26), typeTag: cursor.reader.u32(record + 26),
      module: module, symbol: symbol)
  }
}
