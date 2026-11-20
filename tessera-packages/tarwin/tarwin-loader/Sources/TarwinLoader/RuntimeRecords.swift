/// One structurally decoded runtime-entry slot and identifier.
public struct LoaderRuntimeRecord: Sendable {
  public let slot: UInt64
  public let identifier: UInt16
}

/// A non-allocating cursor over syntactically valid runtime records.
///
/// The section is borrowed and must remain alive and immutable for the
/// cursor's lifetime. Decoding does not establish that an identifier is
/// known or that its target has the required runtime ABI and tag. The caller
/// must establish those facts and validate the whole image before binding.
public struct LoaderRuntimeCursor {
  private var cursor: WireCursor
  private var remaining: UInt32

  /// The section must be the same immutable TLD1 that produced `directory`.
  /// Returns nil for a truncated or malformed runtime table.
  public init?(_ directory: LoaderDirectory, section: UnsafeRawBufferPointer) {
    let table = directory[.runtime]
    guard relocationExtent(section.baseAddress, section.count) != nil,
      table.bytes.lowerBound >= 0, table.bytes.upperBound <= section.count
    else { return nil }
    let reader = ELFReader(bytes: section)
    var validation = WireCursor(reader: reader, pos: table.bytes.lowerBound, end: table.bytes.upperBound)
    guard validation.validate(.runtime, count: table.count, limit: UInt64.max) else { return nil }
    cursor = WireCursor(reader: reader, pos: table.bytes.lowerBound, end: table.bytes.upperBound)
    remaining = table.count
  }

  /// Returns the next runtime entry in binding order, or nil at the end.
  public mutating func next() -> LoaderRuntimeRecord? {
    guard remaining != 0, let record = cursor.take(10) else { return nil }
    remaining -= 1
    return LoaderRuntimeRecord(
      slot: cursor.reader.u64(record), identifier: cursor.reader.u16(record + 8))
  }
}
