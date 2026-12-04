private func tlsExtent(_ base: UnsafeRawPointer?, _ count: Int) -> Range<UInt>? {
  guard count >= 0 else { return nil }
  if count == 0 { return 0..<0 }
  guard let base else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(count) <= UInt.max - start else { return nil }
  return start..<start + UInt(count)
}

private func tlsDestinationLess(
  _ left: Int, _ right: Int,
  in destinations: UnsafeBufferPointer<UnsafeMutableRawBufferPointer>
) -> Bool {
  func start(_ index: Int) -> UInt {
    guard let base = destinations[index].baseAddress else { return 0 }
    return UInt(bitPattern: base)
  }
  let leftStart = start(left), rightStart = start(right)
  if leftStart != rightStart { return leftStart < rightStart }
  return left < right
}

private func tlsSiftDown(
  _ order: UnsafeMutableBufferPointer<Int>, root: Int, end: Int,
  destinations: UnsafeBufferPointer<UnsafeMutableRawBufferPointer>
) {
  var root = root
  while true {
    let child = root * 2 + 1
    if child >= end { return }
    var largest = root
    if tlsDestinationLess(order[largest], order[child], in: destinations) {
      largest = child
    }
    if child + 1 < end,
      tlsDestinationLess(order[largest], order[child + 1], in: destinations)
    {
      largest = child + 1
    }
    if largest == root { return }
    let value = order[root]
    order[root] = order[largest]
    order[largest] = value
    root = largest
  }
}

/// Heap-sort destination ordinals by address in caller-pinned scratch. This
/// allocates nothing and costs O(count log count) comparisons even when the
/// thread list is already ordered or exactly reversed.
private func sortTLSDestinationOrder(
  _ order: UnsafeMutableBufferPointer<Int>,
  destinations: UnsafeBufferPointer<UnsafeMutableRawBufferPointer>
) {
  let count = order.count
  var start = count / 2
  while start != 0 {
    start -= 1
    tlsSiftDown(order, root: start, end: count, destinations: destinations)
  }
  var end = count
  while end > 1 {
    end -= 1
    let value = order[0]
    order[0] = order[end]
    order[end] = value
    tlsSiftDown(order, root: 0, end: end, destinations: destinations)
  }
}

/// Initialize one late-loaded TLS block in each existing thread.
///
/// The caller authenticates the image, holds the relocated image and file
/// immutable, quiesces all affected threads, owns every destination
/// exclusively, and keeps the destination descriptors stable and disjoint
/// from all destinations. No thread may run the new image until this succeeds.
/// `orderScratch` is caller-pinned kernel memory with exactly one `Int` per
/// destination. It must be disjoint from every input and destination; its
/// contents are undefined when the call returns. The scratch lets the
/// overlap proof sort destination ordinals in place: validation costs
/// O(count log count) rather than comparing every pair, while the copies
/// themselves necessarily cost the sum of the blocks' bytes.
///
/// All destinations and their disjointness are checked before any destination
/// write. Failure leaves every destination unchanged; scratch may be rewritten.
@unsafe public func initializeLateTLSBlocks(
  _ template: ImageTLSTemplate, image: InspectedImage, file: UnsafeRawBufferPointer,
  relocatedImage: UnsafeRawBufferPointer,
  destinations: UnsafeBufferPointer<UnsafeMutableRawBufferPointer>,
  orderScratch: UnsafeMutableBufferPointer<Int>
) -> Bool {
  guard template.memoryBytes <= UInt64(Int.max),
    let fileRange = tlsExtent(file.baseAddress, file.count),
    let imageRange = tlsExtent(relocatedImage.baseAddress, relocatedImage.count),
    destinations.count <= Int.max / MemoryLayout<UnsafeMutableRawBufferPointer>.stride,
    orderScratch.count == destinations.count,
    orderScratch.count <= Int.max / MemoryLayout<Int>.stride,
    let descriptorRange = tlsExtent(
      UnsafeRawPointer(destinations.baseAddress),
      destinations.count * MemoryLayout<UnsafeMutableRawBufferPointer>.stride),
    let scratchRange = tlsExtent(
      UnsafeRawPointer(orderScratch.baseAddress),
      orderScratch.count * MemoryLayout<Int>.stride),
    let initializer = loadedTLSInitializer(
      template, image: image, file: file, relocatedImage: relocatedImage)
  else { return false }
  let size = Int(template.memoryBytes)

  // Before scratch is written it must be proved not to be any of the inputs
  // or outputs. This first pass is linear and writes nothing.
  guard !scratchRange.overlaps(fileRange), !scratchRange.overlaps(imageRange),
    !scratchRange.overlaps(descriptorRange)
  else { return false }
  for destination in destinations {
    guard destination.count >= size,
      let range = tlsExtent(UnsafeRawPointer(destination.baseAddress), destination.count),
      !range.overlaps(scratchRange)
    else { return false }
  }

  for index in orderScratch.indices { orderScratch[index] = index }
  sortTLSDestinationOrder(orderScratch, destinations: destinations)

  // Sorted intervals overlap exactly when one reaches the start of a later
  // one. Keeping the greatest end also catches one long block spanning
  // several later blocks; no pair-by-pair scan is needed.
  var greatestEnd: UInt = 0
  var havePrevious = false
  for ordinal in orderScratch {
    let destination = destinations[ordinal]
    guard destination.count >= size,
      let range = tlsExtent(UnsafeRawPointer(destination.baseAddress), destination.count),
      !range.overlaps(fileRange), !range.overlaps(imageRange),
      !range.overlaps(descriptorRange), !range.overlaps(scratchRange)
    else { return false }
    if havePrevious, range.lowerBound < greatestEnd { return false }
    greatestEnd = havePrevious ? max(greatestEnd, range.upperBound) : range.upperBound
    havePrevious = true
  }

  for destination in destinations {
    guard initializeTLSBlock(template, initializer: initializer, memory: destination) else {
      return false
    }
  }
  return true
}
