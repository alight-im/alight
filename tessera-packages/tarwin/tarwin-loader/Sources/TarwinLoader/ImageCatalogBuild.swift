import TarwinSecurity

// What a kernel builds once for an admitted image and shares between the
// processes that load it (`ImageCatalogBuilt`): the page index its code
// pages are verified against at page-in (section 25.3 rule 2), its one
// executable segment, and for a framework the index of its exports
// (section 7.2 step 3).

/// What building an image's shared state takes pinned.
public struct ImageCatalogRequirement: Equatable, Sendable {
  /// Chaining values of the page index.
  public let pageNodes: Int
  /// The export index of a framework; nil for an executable.
  public let exports: ImageExportRequirement?
}

/// The storage `buildCatalogImage` fills, the image's until it is
/// discarded. It does not overlap the file.
public struct ImageCatalogStorage {
  public var pageNodes: UnsafeMutableBufferPointer<BlakeCv>
  public var exports: ImageExportStorage?

  public init(pageNodes: UnsafeMutableBufferPointer<BlakeCv>, exports: ImageExportStorage?) {
    self.pageNodes = pageNodes
    self.exports = exports
  }
}

/// The program header of the image's executable segment, or nil when it has
/// none or more than one: an image instance has one code object.
private func executableProgramHeader(_ image: InspectedImage, file: UnsafeRawBufferPointer) -> Int? {
  let headers = image.programHeaders
  guard file.count >= 64, headers.lowerBound >= 64, headers.upperBound <= file.count,
    headers.count % 56 == 0
  else { return nil }
  let reader = ELFReader(bytes: file)
  var found: Int? = nil
  for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
  where reader.u32(at) == 1 && reader.u32(at + 4) & 1 != 0 {
    guard found == nil else { return nil }
    found = at
  }
  return found
}

/// What `buildCatalogImage` needs for the admitted `image`; `framework`
/// says whether other images import it. Nil for an image that cannot be
/// built.
public func imageCatalogRequirement(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, framework: Bool
) -> ImageCatalogRequirement? {
  guard let nodes = NativePageIndex.capacity(fileBytes: file.count),
    executableProgramHeader(image, file: file) != nil
  else { return nil }
  guard framework else { return ImageCatalogRequirement(pageNodes: nodes, exports: nil) }
  guard let exports = imageExportRequirement(image, file: file) else { return nil }
  return ImageCatalogRequirement(pageNodes: nodes, exports: exports)
}

/// Build the shared state of the admitted `image` in `storage`, which holds
/// at least `imageCatalogRequirement`'s counts and an export storage exactly
/// when the image is a framework. `token` names the storage for whoever
/// frees it. Nil leaves nothing the caller has to undo but the storage.
public func buildCatalogImage(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, machine: UInt16,
  storage: ImageCatalogStorage, token: UInt64
) -> ImageCatalogBuilt? {
  guard let header = executableProgramHeader(image, file: file),
    let index = NativePageIndex(file: file, image: image, storage: storage.pageNodes),
    let code = NativeExecutableSegment(
      file: file, image: image, programHeader: header, index: index),
    code.pageSize == imagePage(machine)
  else { return nil }
  guard let exportStorage = storage.exports else {
    return ImageCatalogBuilt(code: code, exports: nil, token: token)
  }
  guard
    let exports = ImageExportIndex(image, file: file, machine: machine, storage: exportStorage)
  else { return nil }
  return ImageCatalogBuilt(code: code, exports: exports, token: token)
}
