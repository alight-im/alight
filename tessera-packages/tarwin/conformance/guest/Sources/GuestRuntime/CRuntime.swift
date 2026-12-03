// Freestanding runtime the compiled guest links against.
//
// Embedded Swift and LLVM emit calls to these C-named routines for ordinary
// copies, fills and heap allocation. The build compiles this module with
// loop-idiom recognition off: that pass would recognise the loops below as the
// very routines they implement and replace each body with a call to itself.

import KCore

@_cdecl("memcpy")
public func guestMemcpy(
  _ destination: UnsafeMutableRawPointer?, _ source: UnsafeRawPointer?, _ count: Int
) -> UnsafeMutableRawPointer? {
  guard let destination, let source else { return destination }
  let to = destination.assumingMemoryBound(to: UInt8.self)
  let from = source.assumingMemoryBound(to: UInt8.self)
  var index = 0
  while index < count {
    (to + index).pointee = (from + index).pointee
    index &+= 1
  }
  return destination
}

@_cdecl("memmove")
public func guestMemmove(
  _ destination: UnsafeMutableRawPointer?, _ source: UnsafeRawPointer?, _ count: Int
) -> UnsafeMutableRawPointer? {
  guard let destination, let source else { return destination }
  let to = destination.assumingMemoryBound(to: UInt8.self)
  let from = source.assumingMemoryBound(to: UInt8.self)
  if UInt(bitPattern: destination) <= UInt(bitPattern: source) {
    var index = 0
    while index < count {
      (to + index).pointee = (from + index).pointee
      index &+= 1
    }
  } else {
    var index = count
    while index > 0 {
      index &-= 1
      (to + index).pointee = (from + index).pointee
    }
  }
  return destination
}

@_cdecl("memset")
public func guestMemset(
  _ destination: UnsafeMutableRawPointer?, _ value: Int32, _ count: Int
) -> UnsafeMutableRawPointer? {
  guard let destination else { return destination }
  let to = destination.assumingMemoryBound(to: UInt8.self)
  let byte = UInt8(truncatingIfNeeded: value)
  var index = 0
  while index < count {
    (to + index).pointee = byte
    index &+= 1
  }
  return destination
}

@_cdecl("memcmp")
public func guestMemcmp(_ left: UnsafeRawPointer?, _ right: UnsafeRawPointer?, _ count: Int) -> Int32 {
  guard let left, let right else { return 0 }
  let a = left.assumingMemoryBound(to: UInt8.self)
  let b = right.assumingMemoryBound(to: UInt8.self)
  var index = 0
  while index < count {
    let x = (a + index).pointee
    let y = (b + index).pointee
    if x != y { return x < y ? -1 : 1 }
    index &+= 1
  }
  return 0
}

// Embedded Swift reports a runtime failure through `putchar` before it traps.
// The serial port carries a framed transcript that such text would corrupt, so
// the text is dropped; the trap that follows is what the transcript records.
@_cdecl("putchar")
public func guestPutchar(_ character: Int32) -> Int32 { character }

// Suites run actors on several processors at once, and any of them may
// allocate. Traps are the only interruption the guest takes and they never
// return, so a spin lock is sufficient.
private let heapLock = RawSpinLock()

@_cdecl("posix_memalign")
public func guestPosixMemalign(
  _ result: UnsafeMutablePointer<UnsafeMutableRawPointer?>, _ alignment: Int, _ size: Int
) -> Int32 {
  heapLock.lock(pause: {})
  let address = guestHeapAllocate(size: UInt(bitPattern: size), alignment: UInt(bitPattern: alignment))
  heapLock.unlock()
  guard address != 0 else {
    result.pointee = nil
    return 12
  }
  result.pointee = UnsafeMutableRawPointer(bitPattern: address)
  return 0
}

@_cdecl("free")
public func guestFree(_ pointer: UnsafeMutableRawPointer?) {
  guard let pointer else { return }
  heapLock.lock(pause: {})
  guestHeapRelease(UInt(bitPattern: pointer))
  heapLock.unlock()
}

// Embedded Swift seeds its hashed collections through this routine. The guest
// has no entropy requirement for them: conformance transcripts are meant to be
// reproducible, so the stream is a fixed-seed SplitMix64.
nonisolated(unsafe) private var hashSeedState: UInt64 = 0x9e37_79b9_7f4a_7c15

@_cdecl("arc4random_buf")
public func guestArc4RandomBuf(_ buffer: UnsafeMutableRawPointer?, _ count: Int) {
  guard let buffer else { return }
  var index = 0
  while index < count {
    hashSeedState &+= 0x9e37_79b9_7f4a_7c15
    var z = hashSeedState
    z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
    z ^= z >> 31
    buffer.storeBytes(of: UInt8(truncatingIfNeeded: z), toByteOffset: index, as: UInt8.self)
    index &+= 1
  }
}
