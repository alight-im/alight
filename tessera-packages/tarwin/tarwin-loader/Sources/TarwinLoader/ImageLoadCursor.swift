/// Iterates the complete validated PT_LOAD geometry in program-header order.
///
/// The file must be the same immutable image used for `image` and remain
/// alive and unchanged throughout iteration. Construction checks every load
/// before exposing the first one. This does not authenticate the image,
/// establish placement or mappings, relocate data, or authorize execution.
public struct ImageLoadCursor {
  private let file: UnsafeRawBufferPointer
  private let end: Int
  private var nextHeader: Int

  public init?(_ image: InspectedImage, file: UnsafeRawBufferPointer, addressLimit: UInt64) {
    let headers = image.programHeaders
    guard file.count >= 64, headers.lowerBound >= 64, headers.upperBound <= file.count,
      headers.count > 0, headers.count % 56 == 0,
      relocationExtent(file.baseAddress, file.count) != nil else { return nil }
    let reader = ELFReader(bytes: file)
    let machine = reader.u16(18)
    guard imagePage(machine) != 0 else { return nil }
    var order = LoadOrder(afterLastPage: 0, seen: false)
    for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
    where reader.u32(at) == 1 {
      guard order.append(Self.segment(reader, at: at), machine, UInt64(file.count), addressLimit)
      else { return nil }
    }
    guard order.seen else { return nil }
    self.file = file
    self.nextHeader = headers.lowerBound
    self.end = headers.upperBound
  }

  /// Returns the next segment, including zero-length segments, or nil at end.
  public mutating func next() -> LoadSegment? {
    let reader = ELFReader(bytes: file)
    while nextHeader < end {
      let at = nextHeader
      nextHeader += 56
      if reader.u32(at) == 1 { return Self.segment(reader, at: at) }
    }
    return nil
  }

  private static func segment(_ reader: ELFReader, at: Int) -> LoadSegment {
    LoadSegment(
      fileOffset: reader.u64(at + 8), fileBytes: reader.u64(at + 32),
      virtualAddress: reader.u64(at + 16), memoryBytes: reader.u64(at + 40),
      alignment: reader.u64(at + 48), flags: reader.u32(at + 4))
  }
}
