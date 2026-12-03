// The memory primitives the compiler emits calls to. A freestanding kernel
// has no C library; these are the kernel's own. Each loop moves words while
// both operands are word aligned and bytes otherwise, so it is also correct
// before translation is on, where unaligned word access may fault.

@_cdecl("memcpy")
public func kernelMemoryCopy(
  _ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer, _ count: Int
) -> UnsafeMutableRawPointer {
  var at = 0
  if (UInt(bitPattern: destination) | UInt(bitPattern: source)) & 7 == 0 {
    while count - at >= 8 {
      (destination + at).assumingMemoryBound(to: UInt64.self).pointee =
        source.load(fromByteOffset: at, as: UInt64.self)
      at += 8
    }
  }
  while at < count {
    destination.storeBytes(
      of: source.load(fromByteOffset: at, as: UInt8.self), toByteOffset: at, as: UInt8.self)
    at += 1
  }
  return destination
}

@_cdecl("memmove")
public func kernelMemoryMove(
  _ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer, _ count: Int
) -> UnsafeMutableRawPointer {
  let to = UInt(bitPattern: destination)
  let from = UInt(bitPattern: source)
  if to <= from || to - from >= UInt(count) {
    return kernelMemoryCopy(destination, source, count)
  }
  // Overlapping with the destination above the source: copy downward.
  var at = count
  if (to | from | UInt(count)) & 7 == 0 {
    while at >= 8 {
      at -= 8
      (destination + at).assumingMemoryBound(to: UInt64.self).pointee =
        source.load(fromByteOffset: at, as: UInt64.self)
    }
  }
  while at > 0 {
    at -= 1
    destination.storeBytes(
      of: source.load(fromByteOffset: at, as: UInt8.self), toByteOffset: at, as: UInt8.self)
  }
  return destination
}

@_cdecl("memset")
public func kernelMemoryFill(
  _ destination: UnsafeMutableRawPointer, _ value: Int32, _ count: Int
) -> UnsafeMutableRawPointer {
  let byte = UInt8(truncatingIfNeeded: value)
  var at = 0
  while at < count, (UInt(bitPattern: destination) + UInt(at)) & 7 != 0 {
    destination.storeBytes(of: byte, toByteOffset: at, as: UInt8.self)
    at += 1
  }
  let word = UInt64(byte) &* 0x0101_0101_0101_0101
  while count - at >= 8 {
    (destination + at).assumingMemoryBound(to: UInt64.self).pointee = word
    at += 8
  }
  while at < count {
    destination.storeBytes(of: byte, toByteOffset: at, as: UInt8.self)
    at += 1
  }
  return destination
}

@_cdecl("memcmp")
public func kernelMemoryCompare(
  _ left: UnsafeRawPointer, _ right: UnsafeRawPointer, _ count: Int
) -> Int32 {
  var at = 0
  while at < count {
    let a = left.load(fromByteOffset: at, as: UInt8.self)
    let b = right.load(fromByteOffset: at, as: UInt8.self)
    if a != b { return a < b ? -1 : 1 }
    at += 1
  }
  return 0
}
