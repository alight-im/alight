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
/// before exposing any. In the Tessera profile nonempty RELRO ranges are in
/// ascending, disjoint image-address order. That canonical order lets
/// validation merge them with the already ordered PT_LOAD table in one
/// linear pass rather than rescanning the loads for every range. These byte
/// ranges are not page permissions.
public struct ImageRelroCursor {
  private let file: UnsafeRawBufferPointer
  private let end: Int
  private var nextHeader: Int

  public init?(_ image: InspectedImage, file: UnsafeRawBufferPointer, addressLimit: UInt64) {
    let headers = image.programHeaders
    guard var loads = ImageLoadCursor(image, file: file, addressLimit: addressLimit) else { return nil }
    let reader = ELFReader(bytes: file)
    var load = loads.next()
    var previousEnd: UInt64 = 0
    for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
    where reader.u32(at) == 0x6474_e552 {
      let region = Self.region(reader, at: at)
      guard region.fileBytes <= region.memoryBytes,
        imageContains(UInt64(file.count), region.fileOffset, region.fileBytes),
        imageContains(addressLimit, region.address, region.memoryBytes)
      else { return nil }
      if region.memoryBytes == 0 { continue }
      guard region.address >= previousEnd else { return nil }

      var covered: UInt64 = 0
      while covered < region.memoryBytes {
        let position = region.address + covered
        while let segment = load {
          if segment.memoryBytes != 0,
            position >= segment.virtualAddress,
            position - segment.virtualAddress < segment.memoryBytes
          {
            break
          }
          // PT_LOAD addresses are ascending. A nonempty position before this
          // segment is in a gap no later segment can cover; a position beyond
          // it advances the merge and never moves backward through the table.
          if segment.memoryBytes != 0, position < segment.virtualAddress { return nil }
          load = loads.next()
        }
        guard let segment = load, segment.memoryBytes != 0,
          position >= segment.virtualAddress
        else { return nil }
        let offset = position - segment.virtualAddress
        guard offset < segment.memoryBytes else { return nil }
        let length = min(segment.memoryBytes - offset, region.memoryBytes - covered)
        if covered < region.fileBytes {
          let fileLength = min(length, region.fileBytes - covered)
          guard imageContains(segment.fileBytes, offset, fileLength),
            segment.fileOffset + offset == region.fileOffset + covered else { return nil }
        }
        covered += length
      }
      previousEnd = region.address + region.memoryBytes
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
