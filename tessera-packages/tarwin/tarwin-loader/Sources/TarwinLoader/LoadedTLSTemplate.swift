/// Initialize TLS from the corresponding already-relocated PT_LOAD bytes.
///
/// The caller authenticates the same immutable `file` and holds the relocated
/// image immutable until return. `memory` is exclusive and disjoint from both.
/// This checks the template identity and every file-backed template byte
/// against the load mappings; TLS BSS need not occupy image memory. It does not
/// choose a process TLS layout, verify relocation completion or authorize
/// execution. False leaves `memory` unchanged.
public func initializeTLSBlockFromLoadedImage(
  _ template: ImageTLSTemplate, image: InspectedImage, file: UnsafeRawBufferPointer,
  relocatedImage: UnsafeRawBufferPointer, memory: UnsafeMutableRawBufferPointer
) -> Bool {
  guard disjointRelocationInput(file, memory: memory),
    disjointRelocationInput(relocatedImage, memory: memory),
    let initializer = loadedTLSInitializer(
    template, image: image, file: file, relocatedImage: relocatedImage)
  else { return false }
  return initializeTLSBlock(template, initializer: initializer, memory: memory)
}

func loadedTLSInitializer(
  _ template: ImageTLSTemplate, image: InspectedImage, file: UnsafeRawBufferPointer,
  relocatedImage: UnsafeRawBufferPointer
) -> UnsafeRawBufferPointer? {
  guard relocationExtent(relocatedImage.baseAddress, relocatedImage.count) != nil,
    case .template(let actual) = inspectImageTLS(image, file: file),
    actual.fileRange == template.fileRange, actual.imageAddress == template.imageAddress,
    actual.memoryBytes == template.memoryBytes, actual.alignment == template.alignment,
    var loads = ImageLoadCursor(image, file: file, addressLimit: UInt64(relocatedImage.count))
  else { return nil }
  let size = UInt64(template.fileRange.count)
  if size == 0 {
    return .init(start: nil, count: 0)
  }
  guard imageContains(UInt64(relocatedImage.count), template.imageAddress, size) else { return nil }
  var covered: UInt64 = 0
  while let load = loads.next(), covered < size {
    if load.memoryBytes == 0 { continue }
    let position = template.imageAddress + covered
    guard position >= load.virtualAddress else { return nil }
    let offset = position - load.virtualAddress
    if offset >= load.memoryBytes { continue }
    let length = min(load.memoryBytes - offset, size - covered)
    guard imageContains(load.fileBytes, offset, length),
      load.fileOffset + offset == UInt64(template.fileRange.lowerBound) + covered
    else { return nil }
    covered += length
  }
  guard covered == size else { return nil }
  let start = Int(template.imageAddress)
  return .init(rebasing: relocatedImage[start..<start + Int(size)])
}
