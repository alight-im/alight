/// The half-open address-space extent of one relocation input, or nil when
/// the pointer arithmetic would wrap. Zero-length inputs never overlap
/// anything and are the empty extent at zero.
func relocationExtent(_ base: UnsafeRawPointer?, _ count: Int) -> Range<UInt>? {
  guard count >= 0 else { return nil }
  if count == 0 { return 0..<0 }
  guard let base else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(count) <= UInt.max - start else { return nil }
  return start..<start + UInt(count)
}

/// True when an immutable relocation input and the exclusive memory
/// reservation are disjoint in the address space.
func disjointRelocationInput(
  _ input: UnsafeRawBufferPointer, memory: UnsafeMutableRawBufferPointer
) -> Bool {
  guard let inputRange = relocationExtent(input.baseAddress, input.count),
    let memoryRange = relocationExtent(UnsafeRawPointer(memory.baseAddress), memory.count)
  else { return false }
  return !inputRange.overlaps(memoryRange)
}
