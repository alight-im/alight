// Execution evidence for exact-range data-cache maintenance on Tarwin's
// aarch64 port. The probe runs the production validation and assembly
// primitives on cacheable translated memory. QEMU does not model a software
// visible dirty-cache mismatch, so the evidence here is exact admission,
// instruction execution, ordering-boundary completion and preservation of
// memory across clean/flush; destructive partial-invalidate refusal is proved
// before any maintenance can run.

import TarwinArchAarch64

@_extern(c, "probe_buffer_address") func bufferAddress() -> UInt64

// Invariant: `address` is inside the probe's aligned, writable buffer.
func store64(_ address: UInt64, _ value: UInt64) {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address))!.pointee = value
}

// Invariant: `address` is inside the probe's aligned, writable buffer.
func load64(_ address: UInt64) -> UInt64 {
  unsafe UnsafePointer<UInt64>(bitPattern: UInt(address))!.pointee
}

@_cdecl("probe_main")
func main() -> UInt64 {
  let buffer = bufferAddress()
  let bufferBytes: UInt64 = 131072

  // Arithmetic validation is part of the production boundary: malformed
  // ranges must not produce a cache-maintenance sequence.
  if armCleanCacheRangeToPointOfCoherence(base: buffer, byteCount: 0) { return 0x01 }
  if armFlushCacheRangeToPointOfCoherence(base: UInt64.max, byteCount: 2) { return 0x02 }
  if armInvalidateCacheRangeToPointOfCoherence(base: buffer, byteCount: 0) { return 0x03 }
  if armInvalidateCacheRangeToPointOfCoherence(base: UInt64.max, byteCount: 1) { return 0x04 }

  // Clean and flush accept exact unaligned nonempty ranges because both
  // preserve dirty data in partial edge lines.
  store64(buffer, 0x1122_3344_5566_7788)
  store64(buffer + 8, 0x8877_6655_4433_2211)
  guard armCleanCacheRangeToPointOfCoherence(base: buffer + 3, byteCount: 13)
  else { return 0x10 }
  guard armFlushCacheRangeToPointOfCoherence(base: buffer + 1, byteCount: 15)
  else { return 0x11 }
  guard load64(buffer) == 0x1122_3344_5566_7788,
    load64(buffer + 8) == 0x8877_6655_4433_2211
  else { return 0x12 }

  // Invalidate is destructive to dirty bytes in every line it touches, so a
  // partial first or last line is refused before maintenance. The probe
  // buffer is naturally aligned and sized for every representable DminLine
  // encoding, making the complete buffer valid whole-line ownership.
  if armInvalidateCacheRangeToPointOfCoherence(base: buffer + 1, byteCount: 64) { return 0x20 }
  if armInvalidateCacheRangeToPointOfCoherence(base: buffer, byteCount: 65) { return 0x21 }
  guard armInvalidateCacheRangeToPointOfCoherence(base: buffer, byteCount: bufferBytes)
  else { return 0x22 }

  // The machine remains usable after the complete invalidation sequence.
  store64(buffer, 0xa5a5_5a5a_3c3c_c3c3)
  guard armCleanCacheRangeToPointOfCoherence(base: buffer, byteCount: 8)
  else { return 0x30 }
  guard load64(buffer) == 0xa5a5_5a5a_3c3c_c3c3 else { return 0x31 }

  return 0
}
