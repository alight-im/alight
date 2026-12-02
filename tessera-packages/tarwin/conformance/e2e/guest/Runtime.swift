// The three memory routines LLVM may call from freestanding code, as plain
// byte loops. Each is excluded from optimization, and `build-guest.sh` keeps
// this file out of link-time optimization, so no pass turns a loop back into
// a call to the routine it implements.
@_cdecl("memset")
@_optimize(none)
public func e2eMemset(_ destination: UnsafeMutableRawPointer, _ value: Int32, _ count: UInt)
  -> UnsafeMutableRawPointer
{
  var index: UInt = 0
  while index < count {
    destination.storeBytes(
      of: UInt8(truncatingIfNeeded: value), toByteOffset: Int(bitPattern: index), as: UInt8.self)
    index &+= 1
  }
  return destination
}

@_cdecl("memcpy")
@_optimize(none)
public func e2eMemcpy(
  _ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer, _ count: UInt
) -> UnsafeMutableRawPointer {
  var index: UInt = 0
  while index < count {
    let offset = Int(bitPattern: index)
    destination.storeBytes(
      of: source.load(fromByteOffset: offset, as: UInt8.self), toByteOffset: offset, as: UInt8.self)
    index &+= 1
  }
  return destination
}

@_cdecl("memmove")
@_optimize(none)
public func e2eMemmove(
  _ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer, _ count: UInt
) -> UnsafeMutableRawPointer {
  if UInt(bitPattern: destination) <= UInt(bitPattern: source) {
    var index: UInt = 0
    while index < count {
      let offset = Int(bitPattern: index)
      destination.storeBytes(
        of: source.load(fromByteOffset: offset, as: UInt8.self), toByteOffset: offset,
        as: UInt8.self)
      index &+= 1
    }
  } else {
    var index = count
    while index > 0 {
      index &-= 1
      let offset = Int(bitPattern: index)
      destination.storeBytes(
        of: source.load(fromByteOffset: offset, as: UInt8.self), toByteOffset: offset,
        as: UInt8.self)
    }
  }
  return destination
}
