// Live execution probe for x64 cache-line maintenance.
//
// The measured objects are the architecture package's CPUID evidence decode,
// canonical range validation, probe-address decomposition, exact instruction
// selection, completion-fence rule and the Cache.S machine entries themselves.
// QEMU's coherent memory model cannot show the cache-microarchitectural state
// transition, so byte preservation is not claimed as proof of that internal
// state. It is exact execution evidence that the real encodings retire without
// trapping, that the production range walker names bytes inside the validated
// range on every touched line, that weakly ordered forms receive their one
// completion fence, and that no entry accidentally writes memory.

import KCore
import TarwinArchX64

@_extern(c, "probe_absent") func reportAbsent()
@_extern(c, "probe_note") func reportNote(_ letter: UInt64)
@_extern(c, "probe_memory_address") func memoryAddress() -> UInt64

func absent() -> Never {
  reportAbsent()
  while true {}
}

// Invariant: Boot.S reserves `count` writable bytes at `address` for the whole
// probe. The pointer arithmetic never leaves that harness-owned block.
func bytes(_ address: UInt64, _ count: Int) -> UnsafeMutableRawBufferPointer {
  unsafe UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer(bitPattern: UInt(address)), count: count)
}

func fill(memory: UInt64, byteCount: Int, seed: UInt8) {
  let memoryBytes = bytes(memory, byteCount)
  for index in 0..<byteCount {
    unsafe memoryBytes[index] = UInt8((UInt64(seed) + UInt64(index) * 17) & 0xff)
  }
}

func verify(memory: UInt64, byteCount: Int, seed: UInt8) -> Bool {
  let memoryBytes = bytes(memory, byteCount)
  for index in 0..<byteCount {
    let expected = UInt8((UInt64(seed) + UInt64(index) * 17) & 0xff)
    if unsafe memoryBytes[index] != expected { return false }
  }
  return true
}

func cpuid(_ leaf: UInt32) -> InlineArray<4, UInt32> {
  var row = InlineArray<4, UInt32>(repeating: 0)
  // Invariant: the InlineArray is four contiguous aligned UInt32 words for
  // the whole call, and the assembly primitive writes exactly those words.
  // A false return leaves the zeroed absent-evidence row in place.
  _ = withUnsafeMutableBytes(of: &row) { raw in
    unsafe x64ReadCPUID(leaf: leaf, subleaf: 0, into: raw.bindMemory(to: UInt32.self))
  }
  return row
}

/// Execute one exact instruction over every line of an already validated range.
/// This deliberately passes the instruction as machine input: selection policy
/// remains in `x64CacheMaintenanceInstruction`, while this probe must retire
/// each enumerated encoding independently rather than only the preferred one.
func exerciseExact(
  _ instruction: X64CacheMaintenanceInstruction,
  range: X64CacheMaintenanceRange,
  machine: inout X64LocalCacheMaintenanceMachine
) -> Bool {
  var index: UInt64 = 0
  while index < range.lineCount {
    guard let probe = range.probeAddress(index: index),
      probe >= range.address,
      probe <= range.lastByte
    else { return false }
    machine.maintainCacheLine(address: probe, instruction: instruction)
    index += 1
  }
  if instruction.requiresCompletionFence {
    machine.fenceCacheMaintenance()
  }
  return true
}

@_cdecl("probe_main")
func probeMain() -> UInt64 {
  let leaf0 = cpuid(0)
  // A leaf outside the processor's enumerated basic range is no evidence.
  // Feed zero rows rather than trusting the architecturally undefined read.
  let zeroLeaf = InlineArray<4, UInt32>(repeating: 0)
  let leaf1 = leaf0[0] >= 1 ? cpuid(1) : zeroLeaf
  let leaf7 = leaf0[0] >= 7 ? cpuid(7) : zeroLeaf
  guard let features = X64CacheMaintenanceFeatures(
    cpuid1EBX: UInt64(leaf1[1]), cpuid1EDX: UInt64(leaf1[3]),
    cpuid7EBX: UInt64(leaf7[1]), cpuid7ECX: UInt64(leaf7[2]))
  else { absent() }

  // The harness memory has one 64-byte guard line, four measured 64-byte
  // lines and one trailing guard line. A processor reporting a narrower line
  // simply touches more lines inside the same owned memory; a wider reported
  // line is still covered because probes remain inside the measured span.
  let memory = memoryAddress()
  let byteCount = 384
  let seed = UInt8(0x31)
  fill(memory: memory, byteCount: byteCount, seed: seed)
  guard verify(memory: memory, byteCount: byteCount, seed: seed) else { return 0x01 }

  // Empty and overflowing ranges are refused before any machine operation.
  if X64CacheMaintenanceRange(
    address: memory + 64, count: 0, la57: false, features: features) != nil
  {
    return 0x02
  }
  if X64CacheMaintenanceRange(
    address: UInt64.max, count: 2, la57: false, features: features) != nil
  {
    return 0x03
  }

  // Start one byte into the first measured line and finish one byte before
  // the fourth measured line ends. For a 64-byte line this is exactly four
  // intersected lines, with every probe an interior byte of the owned span.
  let address = memory + 65
  let count = UInt64(254)
  guard let range = X64CacheMaintenanceRange(
    address: address, count: count, la57: false, features: features)
  else { return 0x04 }
  guard range.address == address, range.count == count, range.lastByte == address + count - 1,
    range.space == .kernel
  else { return 0x05 }
  if features.lineBytes == 64, range.lineCount != 4 { return 0x06 }

  // Live instruction-selection evidence: the best writeback encoding must be
  // CLWB when enumerated, then CLFLUSHOPT, then baseline CLFLUSH. CLWB is
  // never eligible for the invalidating meaning because it does not promise
  // invalidation, and demotion exists only as CLDEMOTE.
  let expectedWriteBack: X64CacheMaintenanceInstruction =
    features.clwb ? .clwb : (features.clflushopt ? .clflushopt : .clflush)
  guard x64CacheMaintenanceInstruction(for: .writeBack, features: features) == expectedWriteBack,
    x64CacheMaintenanceInstruction(for: .writeBackAndInvalidate, features: features)
      == (features.clflushopt ? .clflushopt : .clflush),
    x64CacheMaintenanceInstruction(for: .demote, features: features)
      == (features.cldemote ? .cldemote : nil)
  else { return 0x07 }

  var machine = X64LocalCacheMaintenanceMachine()

  // Production selection and execution of the writeback intent. On a CPU with
  // CLWB this is CLWB; otherwise CLFLUSHOPT or baseline CLFLUSH. In every
  // case the memory contents are architectural input/output bytes and must
  // survive exactly.
  guard x64ExecuteCacheMaintenance(
    range: range, intent: .writeBack, features: features, machine: &machine),
    verify(memory: memory, byteCount: byteCount, seed: seed)
  else { return 0x10 }

  // Writeback plus invalidation is a distinct architectural meaning. CLWB is
  // not eligible for it because CLWB does not guarantee invalidation.
  guard x64ExecuteCacheMaintenance(
    range: range, intent: .writeBackAndInvalidate, features: features,
    machine: &machine),
    verify(memory: memory, byteCount: byteCount, seed: seed)
  else { return 0x11 }

  // Demotion has no weaker substitute. Its absence must be a pre-machine
  // refusal; its presence must execute the exact CLDEMOTE form and finish
  // with the weak-ordering completion fence selected by the production rule.
  if features.cldemote {
    guard x64ExecuteCacheMaintenance(
      range: range, intent: .demote, features: features, machine: &machine),
      verify(memory: memory, byteCount: byteCount, seed: seed)
    else { return 0x12 }
  } else if x64ExecuteCacheMaintenance(
    range: range, intent: .demote, features: features, machine: &machine)
  {
    return 0x13
  }

  // Retire every enumerated encoding independently. This distinguishes a
  // missing byte in Cache.S or a trapping optimized encoding from the
  // selection-policy evidence above. The exact baseline is mandatory for the
  // probe; optimized forms are run only when the CPU enumerated them.
  guard exerciseExact(.clflush, range: range, machine: &machine),
    verify(memory: memory, byteCount: byteCount, seed: seed)
  else { return 0x20 }
  reportNote(102)  // f: baseline CLFLUSH retired on every touched line

  if features.clflushopt {
    guard exerciseExact(.clflushopt, range: range, machine: &machine),
      verify(memory: memory, byteCount: byteCount, seed: seed)
    else { return 0x21 }
    reportNote(111)  // o: CLFLUSHOPT retired
  }
  if features.clwb {
    guard exerciseExact(.clwb, range: range, machine: &machine),
      verify(memory: memory, byteCount: byteCount, seed: seed)
    else { return 0x22 }
    reportNote(119)  // w: CLWB retired
  }
  if features.cldemote {
    guard exerciseExact(.cldemote, range: range, machine: &machine),
      verify(memory: memory, byteCount: byteCount, seed: seed)
    else { return 0x23 }
    reportNote(100)  // d: CLDEMOTE retired
  }

  // Restore a different nonzero pattern and perform one final production
  // writeback pass. This proves the loop is not merely succeeding because a
  // first fill happened to remain in memory.
  fill(memory: memory, byteCount: byteCount, seed: 0x94)
  guard x64ExecuteCacheMaintenance(
    range: range, intent: .writeBack, features: features, machine: &machine),
    verify(memory: memory, byteCount: byteCount, seed: 0x94)
  else { return 0x30 }
  reportNote(114)  // r: production range execution completed twice
  return 0
}
