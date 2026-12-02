/// The file initializer and memory geometry of one PT_TLS template.
public struct ImageTLSTemplate: Equatable, Sendable {
  public let fileRange: Range<Int>
  public let imageAddress: UInt64
  public let memoryBytes: UInt64
  public let alignment: UInt64
}

/// A structurally inspected image either has one TLS template or none.
public enum ImageTLS: Equatable, Sendable {
  case absent
  case template(ImageTLSTemplate)
}


extension ELFReader {
  /// A PT_TLS template is not independent storage: ELF places it in one
  /// PT_LOAD, with the file-backed prefix at the same displacement in file
  /// and image memory. Returning the match count also rejects synthetic or
  /// corrupted program-header tables with overlapping claims.
  func tlsLoadContainmentCount(
    programs: Range<Int>, fileOffset: UInt64, address: UInt64,
    fileBytes: UInt64, memoryBytes: UInt64
  ) -> Int {
    var count = 0
    for at in stride(from: programs.lowerBound, to: programs.upperBound, by: 56)
    where u32(at) == 1 {
      let loadFile = u64(at + 8), loadAddress = u64(at + 16)
      let loadFileBytes = u64(at + 32), loadMemoryBytes = u64(at + 40)
      guard address >= loadAddress else { continue }
      let displacement = address - loadAddress
      let fileBackedPrefixMatches = fileBytes == 0
        || (imageContains(loadFileBytes, displacement, fileBytes)
          && loadFile <= UInt64.max - displacement
          && loadFile + displacement == fileOffset)
      guard imageContains(loadMemoryBytes, displacement, memoryBytes), fileBackedPrefixMatches
      else { continue }
      count += 1
    }
    return count
  }
}

/// Inspect the image's PT_TLS template without choosing a process TLS layout.
///
/// `file` must be the same immutable image that produced `image`. A result
/// does not authenticate the image, establish process placement or verify
/// the TLS relocation records. Nil means malformed or duplicate PT_TLS.
public func inspectImageTLS(_ image: InspectedImage, file: UnsafeRawBufferPointer) -> ImageTLS? {
  let headers = image.programHeaders
  guard file.count >= 64, headers.lowerBound >= 64, headers.upperBound <= file.count,
    headers.count > 0, headers.count % 56 == 0,
    relocationExtent(file.baseAddress, file.count) != nil
  else { return nil }
  let reader = ELFReader(bytes: file)
  var template: ImageTLSTemplate?
  for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
  where reader.u32(at) == 7 {
    let offset = reader.u64(at + 8), address = reader.u64(at + 16)
    let fileBytes = reader.u64(at + 32), memoryBytes = reader.u64(at + 40)
    let alignment = max(1, reader.u64(at + 48))
    guard template == nil, memoryBytes != 0, fileBytes <= memoryBytes,
      imageContains(UInt64(file.count), offset, fileBytes),
      imageContains(UInt64.max, address, memoryBytes), alignment.nonzeroBitCount == 1,
      offset % alignment == address % alignment,
      reader.tlsLoadContainmentCount(
        programs: headers, fileOffset: offset, address: address,
        fileBytes: fileBytes, memoryBytes: memoryBytes) == 1
    else { return nil }
    template = ImageTLSTemplate(
      fileRange: Int(offset)..<Int(offset + fileBytes), imageAddress: address,
      memoryBytes: memoryBytes, alignment: alignment)
  }
  if let template { return .template(template) }
  return .absent
}

/// Initialize one private TLS block from an inspected template.
///
/// `initializer` contains exactly the template's file-backed bytes after all
/// applicable image relocations, and must be disjoint from exclusive `memory`.
/// The caller authenticates the image and chooses and aligns the block under
/// the process TLS layout. Only the first `memoryBytes` are modified: the
/// initializer is copied and the remainder zero-filled. All bounds are
/// checked first; false leaves memory intact.
public func initializeTLSBlock(
  _ template: ImageTLSTemplate, initializer: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer
) -> Bool {
  guard initializer.count == template.fileRange.count,
    UInt64(initializer.count) <= template.memoryBytes, template.memoryBytes <= UInt64(memory.count),
    disjointRelocationInput(initializer, memory: memory)
  else { return false }
  let length = Int(template.memoryBytes)
  for i in 0..<length { memory[i] = 0 }
  if initializer.count != 0, let start = initializer.baseAddress, let target = memory.baseAddress {
    target.copyMemory(from: start, byteCount: initializer.count)
  }
  return true
}
