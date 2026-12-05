// Address-interval validation for kernel byte operations whose input must
// still be intact while their output is written. Raw buffers carry no
// aliasing proof with them, so the operation itself proves disjointness
// before writing rather than leaving it as a caller convention.

/// Whether two byte intervals are disjoint. Either empty interval is
/// disjoint from everything. A nonzero interval with no base, a negative
/// count or arithmetic that leaves the machine address space is not valid
/// evidence of disjointness, so the answer is false.
func memoryRegionsDisjoint(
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
