// What the Swift runtime asks of a C library, for an image that has none:
// the heap and the byte moves. One processor, no interrupts: nothing here
// needs a lock.

@_silgen_name("cpu_table") func cpuTable(_ which: UInt32) -> UInt

let heapBytes = 16 << 20
let tableBytes = 8 << 20

/// Power-of-two size classes with a free list each; a block's class sits in
/// the word before it. An alignment above 16 takes fresh memory that is
/// never reused (only the monitor's page-sized, machine-lifetime blocks).
struct Heap {
  var next: UInt
  var end: UInt
  var free: (UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt, UInt,
    UInt, UInt, UInt, UInt, UInt, UInt) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
}
nonisolated(unsafe) var heap = Heap(next: 0, end: 0)

private func head(_ index: Int) -> UnsafeMutablePointer<UInt> {
  withUnsafeMutablePointer(to: &heap.free) {
    UnsafeMutableRawPointer($0).assumingMemoryBound(to: UInt.self) + index
  }
}

@_cdecl("posix_memalign")
public func monitorAllocate(
  _ out: UnsafeMutablePointer<UnsafeMutableRawPointer?>, _ alignment: Int, _ size: Int
) -> Int32 {
  if heap.end == 0 {
    heap.next = cpuTable(3)
    heap.end = heap.next + UInt(heapBytes)
  }
  if alignment > 16 {
    let start = (heap.next + 16 + UInt(alignment) - 1) & ~(UInt(alignment) - 1)
    guard start + UInt(size) <= heap.end else { return 12 }
    heap.next = start + UInt(size)
    UnsafeMutablePointer<UInt>(bitPattern: start - 8)!.pointee = .max
    out.pointee = UnsafeMutableRawPointer(bitPattern: start)
    return 0
  }
  var index = 0
  while 32 << index < size + 16 { index += 1 }
  guard index < 20 else { return 12 }
  let list = head(index)
  if list.pointee != 0 {
    let block = list.pointee
    list.pointee = UnsafeMutablePointer<UInt>(bitPattern: block)!.pointee
    out.pointee = UnsafeMutableRawPointer(bitPattern: block)
    return 0
  }
  let start = (heap.next + 15) & ~15
  guard start + UInt(32 << index) <= heap.end else { return 12 }
  heap.next = start + UInt(32 << index)
  UnsafeMutablePointer<UInt>(bitPattern: start + 8)!.pointee = UInt(index)
  out.pointee = UnsafeMutableRawPointer(bitPattern: start + 16)
  return 0
}

@_cdecl("free")
public func monitorFree(_ pointer: UnsafeMutableRawPointer?) {
  guard let pointer else { return }
  let block = UInt(bitPattern: pointer)
  let index = UnsafeMutablePointer<UInt>(bitPattern: block - 8)!.pointee
  guard index < 20 else { return }
  let list = head(Int(index))
  UnsafeMutablePointer<UInt>(bitPattern: block)!.pointee = list.pointee
  list.pointee = block
}

@_optimize(none) @_cdecl("memset")
public func monitorFill(_ dst: UnsafeMutableRawPointer, _ value: Int32, _ count: Int)
  -> UnsafeMutableRawPointer
{
  for i in 0..<count {
    dst.storeBytes(of: UInt8(truncatingIfNeeded: value), toByteOffset: i, as: UInt8.self)
  }
  return dst
}

@_optimize(none) @_cdecl("memmove")
public func monitorMove(_ dst: UnsafeMutableRawPointer, _ src: UnsafeRawPointer, _ count: Int)
  -> UnsafeMutableRawPointer
{
  if UInt(bitPattern: dst) <= UInt(bitPattern: src) {
    for i in 0..<count {
      dst.storeBytes(of: src.load(fromByteOffset: i, as: UInt8.self), toByteOffset: i, as: UInt8.self)
    }
  } else {
    var i = count
    while i > 0 {
      i -= 1
      dst.storeBytes(of: src.load(fromByteOffset: i, as: UInt8.self), toByteOffset: i, as: UInt8.self)
    }
  }
  return dst
}

@_optimize(none) @_cdecl("memcpy")
public func monitorCopy(_ dst: UnsafeMutableRawPointer, _ src: UnsafeRawPointer, _ count: Int)
  -> UnsafeMutableRawPointer
{
  monitorMove(dst, src, count)
}
