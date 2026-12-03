// Freestanding runtime boundary of the raw payload. LLVM lowers aggregate
// copies and fills to these symbols; they are byte loops compiled without
// optimization so the compiler cannot turn them back into calls to
// themselves. The payload never allocates: the allocation entry fails closed.

@_cdecl("memcpy")
@_optimize(none)
public func payloadCopy(
  _ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer, _ count: UInt
) -> UnsafeMutableRawPointer {
  var n: UInt = 0
  while n < count {
    destination.storeBytes(
      of: source.load(fromByteOffset: Int(n), as: UInt8.self),
      toByteOffset: Int(n), as: UInt8.self)
    n += 1
  }
  return destination
}

@_cdecl("memmove")
@_optimize(none)
public func payloadMove(
  _ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer, _ count: UInt
) -> UnsafeMutableRawPointer {
  let backward = UInt(bitPattern: destination) > UInt(bitPattern: source)
  var n: UInt = 0
  while n < count {
    let i = Int(backward ? count - 1 - n : n)
    destination.storeBytes(
      of: source.load(fromByteOffset: i, as: UInt8.self), toByteOffset: i, as: UInt8.self)
    n += 1
  }
  return destination
}

@_cdecl("memset")
@_optimize(none)
public func payloadSet(_ destination: UnsafeMutableRawPointer, _ value: Int32, _ count: UInt)
  -> UnsafeMutableRawPointer
{
  var n: UInt = 0
  while n < count {
    destination.storeBytes(
      of: UInt8(truncatingIfNeeded: value), toByteOffset: Int(n), as: UInt8.self)
    n += 1
  }
  return destination
}

@_cdecl("posix_memalign")
public func payloadAllocate(
  _ output: UnsafeMutablePointer<UnsafeMutableRawPointer?>, _ alignment: UInt, _ size: UInt
) -> Int32 {
  12  // ENOMEM: nothing in the boot path may allocate
}

@_cdecl("free")
public func payloadFree(_ pointer: UnsafeMutableRawPointer?) {}
