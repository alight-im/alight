// Address-interval validation for kernel byte operations whose input must
// still be intact while their output is written. Raw buffers carry no
// aliasing proof with them, so the operation itself proves disjointness
// before writing rather than leaving it as a caller convention.

/// Whether two byte intervals are disjoint. Either empty interval is
/// disjoint from everything. A nonzero interval with no base, a negative
/// count or arithmetic that leaves the machine address space is not valid
/// evidence of disjointness, so the answer is false.
public func memoryRegionsDisjoint(
  _ firstBase: UnsafeRawPointer?, _ firstCount: Int,
  _ secondBase: UnsafeRawPointer?, _ secondCount: Int
) -> Bool {
  guard firstCount >= 0, secondCount >= 0 else { return false }
  if firstCount == 0 || secondCount == 0 { return true }
  guard let firstBase, let secondBase else { return false }
  let firstStart = UInt64(UInt(bitPattern: firstBase))
  let secondStart = UInt64(UInt(bitPattern: secondBase))
  guard firstStart <= UInt64.max - UInt64(firstCount),
    secondStart <= UInt64.max - UInt64(secondCount)
  else { return false }
  let firstEnd = firstStart + UInt64(firstCount)
  let secondEnd = secondStart + UInt64(secondCount)
  return firstEnd <= secondStart || secondEnd <= firstStart
}

/// Whether every byte `output` may write is outside `input`.
public func outputDisjoint(
  from input: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  memoryRegionsDisjoint(
    input.baseAddress, input.count,
    UnsafeRawPointer(output.baseAddress), output.count)
}

/// Whether every byte backing the mutable typed buffer `buffer` is outside
/// the byte interval `bytes`. Cryptographic primitives use this for scratch
/// memory: verification or signing writes scratch, and secret-bearing
/// operations erase it, while inputs are still being read. Overlap is never
/// merely inefficient aliasing — it can mutate the evidence or key material
/// being used. Empty
/// intervals remain disjoint, exactly as in `memoryRegionsDisjoint`.
public func memoryMutableBufferDisjoint<Element>(
  _ buffer: UnsafeMutableBufferPointer<Element>, from bytes: UnsafeRawBufferPointer
) -> Bool {
  let raw = UnsafeMutableRawBufferPointer(buffer)
  return memoryRegionsDisjoint(
    UnsafeRawPointer(raw.baseAddress), raw.count, bytes.baseAddress, bytes.count)
}

/// Whether every byte backing the mutable typed buffer `buffer` is outside
/// every byte `output` may write.
public func memoryMutableBufferDisjoint<Element>(
  _ buffer: UnsafeMutableBufferPointer<Element>, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  memoryMutableBufferDisjoint(buffer, from: UnsafeRawBufferPointer(output))
}
