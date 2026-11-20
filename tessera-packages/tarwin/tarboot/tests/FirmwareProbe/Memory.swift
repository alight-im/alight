// LLVM can lower aggregate copies to this freestanding ABI. The compiler
// guarantees disjoint, valid ranges of 'count' bytes; never use libc here.
@_cdecl("memcpy")
@_optimize(none)
public func probeCopy(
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

// AArch64 and x64 lower 128-bit division through this compiler-runtime entry.
// Swift cannot spell the i128 C type in a @_cdecl signature. These four-word
// arguments and two-word result have the same register layout for the ELF
// targets here; the body never divides a 128-bit value, so it cannot recurse
// into the symbol it provides. Division by zero is architecturally undefined
// for compiler-rt and fails closed to zero in this freestanding diagnostic.
@_silgen_name("__udivti3")
@inline(never)
public func probeUnsigned128Division(
  _ aLow: UInt64, _ aHigh: UInt64, _ bLow: UInt64, _ bHigh: UInt64
) -> (UInt64, UInt64) {
  if bHigh == 0 && bLow == 0 { return (0, 0) }
  if aHigh == 0 && bHigh == 0 { return (aLow / bLow, 0) }

  var quotientLow: UInt64 = 0
  var quotientHigh: UInt64 = 0
  var remainderLow: UInt64 = 0
  var remainderHigh: UInt64 = 0
  for bit in stride(from: 127, through: 0, by: -1) {
    remainderHigh = remainderHigh << 1 | remainderLow >> 63
    remainderLow <<= 1
    let input = bit < 64 ? aLow >> UInt64(bit) : aHigh >> UInt64(bit - 64)
    remainderLow |= input & 1
    if remainderHigh > bHigh || (remainderHigh == bHigh && remainderLow >= bLow) {
      let borrow = remainderLow < bLow ? UInt64(1) : 0
      remainderLow &-= bLow
      remainderHigh = remainderHigh &- bHigh &- borrow
      if bit < 64 { quotientLow |= UInt64(1) << UInt64(bit) }
      else { quotientHigh |= UInt64(1) << UInt64(bit - 64) }
    }
  }
  return (quotientLow, quotientHigh)
}

// The heap diagnostic boundary is compiled without the lexical no-allocations
// flag because TarwinMM's optional tag-randomness callback is a closure type.
// Outside the signed-parser diagnostic every allocation entry in the
// compiler's weak freestanding runtime fails closed. `free` never reuses
// memory; it exists only to satisfy runtime references in the same object.
#if TARBOOT_TEST_SIGNED
// The signed QEMU diagnostic reuses tarwin-loader's hosted certificate-chain
// parser. That parser is not part of tarboot's production no-allocation boot
// half, so the diagnostic gives it a bounded bump arena backed entirely by
// static storage. Exhaustion fails closed; there is no general heap, free or
// reallocation, and production tarboot does not inherit this boundary.
nonisolated(unsafe) private var verifierHeapUsed = 0

@_extern(c, "tarboot_verifier_heap_base")
private func verifierHeapBase() -> UInt

@_extern(c, "tarboot_verifier_heap_size")
private func verifierHeapSize() -> UInt
#endif

@_cdecl("posix_memalign")
public func probePosixMemalign(
  _ output: UnsafeMutablePointer<UnsafeMutableRawPointer?>, _ alignment: UInt, _ size: UInt
) -> Int32 {
  #if TARBOOT_TEST_SIGNED
    guard alignment != 0, alignment & (alignment - 1) == 0 else { return 22 }  // EINVAL
    let start = verifierHeapBase()
    let capacity = verifierHeapSize()
    let aligned = (start + UInt(verifierHeapUsed) + alignment - 1) & ~(alignment - 1)
    let end = aligned &+ size
    guard start != 0, capacity != 0, size <= capacity, aligned >= start,
      aligned <= start + capacity, end >= aligned, end <= start + capacity
    else { return 12 }
    verifierHeapUsed = Int(end - start)
    output.pointee = UnsafeMutableRawPointer(bitPattern: aligned)
    return 0
  #else
    12  // ENOMEM
  #endif
}

@_cdecl("free")
public func probeFree(_ pointer: UnsafeMutableRawPointer?) {}

// Raw buffer copies additionally permit overlap.
@_cdecl("memmove")
@_optimize(none)
public func probeMove(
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

// As above, the destination is a writable compiler-provided extent.
@_cdecl("memset")
@_optimize(none)
public func probeSet(_ destination: UnsafeMutableRawPointer, _ value: Int32, _ count: UInt)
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
