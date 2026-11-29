private func tlsExtent(_ base: UnsafeRawPointer?, _ count: Int) -> Range<UInt>? {
  guard count >= 0 else { return nil }
  if count == 0 { return 0..<0 }
  guard let base else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(count) <= UInt.max - start else { return nil }
  return start..<start + UInt(count)
}

/// Initialize one late-loaded TLS block in each existing thread.
///
/// The caller authenticates the image, holds the relocated image and file
/// immutable, quiesces all affected threads, owns every destination
/// exclusively, and keeps the destination descriptors stable and disjoint
/// from all destinations. No thread may run the new image until this succeeds.
/// All destinations and their disjointness are checked before any write.
/// Failure leaves every destination unchanged.
@unsafe public func initializeLateTLSBlocks(
  _ template: ImageTLSTemplate, image: InspectedImage, file: UnsafeRawBufferPointer,
  relocatedImage: UnsafeRawBufferPointer,
  destinations: UnsafeBufferPointer<UnsafeMutableRawBufferPointer>
) -> Bool {
  guard template.memoryBytes <= UInt64(Int.max),
    let fileRange = tlsExtent(file.baseAddress, file.count),
    let imageRange = tlsExtent(relocatedImage.baseAddress, relocatedImage.count),
    destinations.count <= Int.max / MemoryLayout<UnsafeMutableRawBufferPointer>.stride,
    let descriptorRange = tlsExtent(
      UnsafeRawPointer(destinations.baseAddress),
      destinations.count * MemoryLayout<UnsafeMutableRawBufferPointer>.stride),
    let initializer = loadedTLSInitializer(
      template, image: image, file: file, relocatedImage: relocatedImage)
  else { return false }
  let size = Int(template.memoryBytes)
  for i in destinations.indices {
    let destination = destinations[i]
    guard destination.count >= size,
      let range = tlsExtent(UnsafeRawPointer(destination.baseAddress), destination.count),
      !range.overlaps(fileRange), !range.overlaps(imageRange), !range.overlaps(descriptorRange)
    else { return false }
    for j in destinations.indices where j < i {
      guard let previous = tlsExtent(
        UnsafeRawPointer(destinations[j].baseAddress), destinations[j].count),
        !range.overlaps(previous) else { return false }
    }
  }
  for destination in destinations {
    guard initializeTLSBlock(template, initializer: initializer, memory: destination) else { return false }
  }
  return true
}
