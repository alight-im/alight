// Execution evidence for written-instruction cache synchronization on
// Tarwin's aarch64 port (decision AA-085). The probe writes real A64 code
// into cacheable memory, executes it so its lines hold the old instructions,
// replaces the instructions and executes the same address again through the
// production synchronization primitive.
//
// The generated body deliberately straddles a cache-line boundary for every
// architectural line stride up to 4 KiB: the first instruction occupies the
// final four bytes of a 4 KiB page and the second starts the next page. Its
// two variant-dependent immediates prove that both touched lines were
// maintained; maintaining only one side produces a mixed result, not the
// expected value.

import TarwinArchAarch64

@_extern(c, "probe_code_address") func codeAddress() -> UInt64
@_extern(c, "probe_call_code") func callCode(_ address: UInt64) -> UInt64

let prologueBytes: UInt64 = 8
let targetOffset: UInt64 = 4092
let targetBytes: UInt64 = 12
let retInstruction: UInt32 = 0xd65f_03c0
let btiCInstruction: UInt32 = 0xd503_245f

// Invariant: `address` is inside the probe's aligned, writable code buffer.
func store32(_ address: UInt64, _ value: UInt32) {
  unsafe UnsafeMutablePointer<UInt32>(bitPattern: UInt(address))!.pointee = value
}

func writeInstruction(at offset: UInt64, _ instruction: UInt32) {
  store32(codeAddress() + offset, instruction)
}

func movzX0(_ immediate: UInt32) -> UInt32 {
  0xd280_0000 | (immediate << 5)
}

func movkX0Shift16(_ immediate: UInt32) -> UInt32 {
  0xf2a0_0000 | (immediate << 5)
}

func expectedResult(low: UInt32, high: UInt32) -> UInt64 {
  UInt64(high) << 16 | UInt64(low)
}

func writePrologue() {
  writeInstruction(at: 0, btiCInstruction)
  // Branch from byte 4 to byte 4092. The range beyond the branch remains
  // unused; execution never falls through it.
  let immediate = UInt32((targetOffset - 4) / 4)
  writeInstruction(at: 4, 0x1400_0000 | immediate)
}

func writeVariant(low: UInt32, high: UInt32) {
  writeInstruction(at: targetOffset, movzX0(low))
  writeInstruction(at: targetOffset + 4, movkX0Shift16(high))
  writeInstruction(at: targetOffset + 8, retInstruction)
}

func synchronizeGenerated(offset: UInt64, bytes: UInt64) -> Bool {
  armSynchronizeInstructionCache(base: codeAddress() + offset, byteCount: bytes)
}

func runGenerated() -> UInt64 {
  callCode(codeAddress())
}

func checkVariant(low: UInt32, high: UInt32, failure: UInt64) -> UInt64 {
  writeVariant(low: low, high: high)
  guard synchronizeGenerated(offset: targetOffset, bytes: targetBytes) else { return failure }
  return runGenerated() == expectedResult(low: low, high: high) ? 0 : failure + 1
}

@_cdecl("probe_main")
func main() -> UInt64 {
  // Arithmetic validation is part of the production boundary: malformed
  // ranges must not produce a cache-maintenance sequence.
  if armSynchronizeInstructionCache(base: codeAddress(), byteCount: 0) { return 0x01 }
  if armSynchronizeInstructionCache(base: UInt64.max, byteCount: 2) { return 0x02 }

  writePrologue()
  guard synchronizeGenerated(offset: 0, bytes: prologueBytes) else { return 0x03 }

  var result = checkVariant(low: 0x1111, high: 0x2222, failure: 0x10)
  if result != 0 { return result }
  result = checkVariant(low: 0x3333, high: 0x4444, failure: 0x20)
  if result != 0 { return result }

  // Narrow exact updates: each half of the line-crossing instruction pair
  // can be republished independently without disturbing the other half.
  writeInstruction(at: targetOffset + 4, movkX0Shift16(0x5555))
  guard synchronizeGenerated(offset: targetOffset + 4, bytes: 4) else { return 0x30 }
  guard runGenerated() == expectedResult(low: 0x3333, high: 0x5555) else { return 0x31 }

  writeInstruction(at: targetOffset, movzX0(0x6666))
  guard synchronizeGenerated(offset: targetOffset, bytes: 4) else { return 0x40 }
  guard runGenerated() == expectedResult(low: 0x6666, high: 0x5555) else { return 0x41 }

  // A caller's byte range need not be instruction- or cache-line-aligned.
  // This range starts one byte before the rewritten body and ends one byte
  // after it; exact alignment arithmetic must still cover every touched
  // cache line and no execution outside the rewritten body is required.
  writeVariant(low: 0x7777, high: 0x1111)
  guard synchronizeGenerated(offset: targetOffset - 1, bytes: targetBytes + 2)
  else { return 0x50 }
  guard runGenerated() == expectedResult(low: 0x7777, high: 0x1111) else { return 0x51 }

  return 0
}
