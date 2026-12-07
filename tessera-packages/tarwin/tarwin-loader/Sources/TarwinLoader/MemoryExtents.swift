
func pinnedBufferExtent<T>(_ buffer: UnsafeBufferPointer<T>) -> Range<UInt>? {
  let stride = MemoryLayout<T>.stride
  guard stride != 0 else { return 0..<0 }
  let (bytes, overflow) = buffer.count.multipliedReportingOverflow(by: stride)
  guard !overflow else { return nil }
  return relocationExtent(UnsafeRawPointer(buffer.baseAddress), bytes)
}

func pinnedBufferExtent<T>(_ buffer: UnsafeMutableBufferPointer<T>) -> Range<UInt>? {
  pinnedBufferExtent(UnsafeBufferPointer(buffer))
}

func relocationExtent(_ base: UnsafeRawPointer?, _ count: Int) -> Range<UInt>? {
  guard count >= 0 else { return nil }
  if count == 0 { return 0..<0 }
  guard let base else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(count) <= UInt.max - start else { return nil }
  return start..<start + UInt(count)
}

func disjointRelocationInput(
  _ input: UnsafeRawBufferPointer, memory: UnsafeMutableRawBufferPointer
) -> Bool {
  guard let inputRange = relocationExtent(input.baseAddress, input.count),
    let memoryRange = relocationExtent(UnsafeRawPointer(memory.baseAddress), memory.count)
  else { return false }
  return !inputRange.overlaps(memoryRange)
}

