/// One PT_GNU_RELRO range, relative to the image load bias.
public struct ImageRelroRegion: Sendable {
  public let address: UInt64
  public let memoryBytes: UInt64
  public let fileOffset: UInt64
  public let fileBytes: UInt64
}

/// Iterates RELRO headers after checking their complete load containment.
///
/// The caller must authenticate the same immutable file before inspection,
/// keep it alive and unchanged during iteration, and independently authorize
/// mappings and page-level sealing. Construction checks every RELRO header
/// before exposing any. Work can be quadratic in the program-header count;
/// the caller must bound that count under its load policy. These byte ranges
/// are not page permissions.
public struct ImageRelroCursor {
  private let file: UnsafeRawBufferPointer
  private let end: Int
  private var nextHeader: Int

  public init?(_ image: InspectedImage, file: UnsafeRawBufferPointer, addressLimit: UInt64) {
    let headers = image.programHeaders
    guard let loads = ImageLoadCursor(image, file: file, addressLimit: addressLimit) else { return nil }
    let reader = ELFReader(bytes: file)
    for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
    where reader.u32(at) == 0x6474_e552 {
      let region = Self.region(reader, at: at)
      guard region.fileBytes <= region.memoryBytes,
        imageContains(UInt64(file.count), region.fileOffset, region.fileBytes),
        imageContains(addressLimit, region.address, region.memoryBytes)
      else { return nil }
      var cursor = loads
      var covered: UInt64 = 0
      while let load = cursor.next(), covered < region.memoryBytes {
        if load.memoryBytes == 0 { continue }
        let position = region.address + covered
        guard position >= load.virtualAddress else { return nil }
        let offset = position - load.virtualAddress
        if offset >= load.memoryBytes { continue }
        let length = min(load.memoryBytes - offset, region.memoryBytes - covered)
        if covered < region.fileBytes {
          let fileLength = min(length, region.fileBytes - covered)
          guard imageContains(load.fileBytes, offset, fileLength),
            load.fileOffset + offset == region.fileOffset + covered else { return nil }
        }
        covered += length
      }
      guard covered == region.memoryBytes else { return nil }
    }
    self.file = file
    self.nextHeader = headers.lowerBound
    self.end = headers.upperBound
  }

  /// Returns the next RELRO range, including an empty range, or nil at end.
  public mutating func next() -> ImageRelroRegion? {
    let reader = ELFReader(bytes: file)
    while nextHeader < end {
      let at = nextHeader
      nextHeader += 56
      if reader.u32(at) == 0x6474_e552 { return Self.region(reader, at: at) }
    }
    return nil
  }

  private static func region(_ reader: ELFReader, at: Int) -> ImageRelroRegion {
    ImageRelroRegion(
      address: reader.u64(at + 16), memoryBytes: reader.u64(at + 40),
      fileOffset: reader.u64(at + 8), fileBytes: reader.u64(at + 32))
  }
}
