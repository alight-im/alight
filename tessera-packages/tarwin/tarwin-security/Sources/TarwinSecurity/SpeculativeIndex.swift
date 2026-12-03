// Index masking of section 25.8: "no kernel data accessed speculatively from
// user-controlled indices without masking". A bounds check is a conditional
// branch, and a mispredicted one lets the CPU run the indexed load with an
// index the check refused. The mask is computed from the same comparison as
// data, with no branch to predict, so the load a wrong prediction reaches has
// index zero.

/// All ones when `index < bound`, zero otherwise, for every pair of values.
///
/// The value is the borrow of `index - bound`, spread over the word by
/// arithmetic alone. The function is never inlined: a caller that has just
/// compared the same two values would otherwise let the optimizer conclude
/// the mask is all ones on the path that uses it and remove it, which is
/// exactly the path a misprediction runs. `check-speculation-index-embedded.sh`
/// holds the compiled body to straight-line arithmetic on every kernel target.
@inline(never)
public func speculationIndexMask(_ index: UInt, bound: UInt) -> UInt {
  let borrow = (~index & bound) | (~(index ^ bound) & (index &- bound))
  return 0 &- (borrow >> (UInt.bitWidth - 1))
}

/// `index` when it is below `bound`, zero otherwise. The kernel indexes a
/// table with the result after its ordinary bounds check, never instead of
/// it: an index the check refuses still takes the refusal path, and zero is
/// only what a mispredicted path loads with. A table indexed this way
/// therefore has an entry zero that is safe to read on behalf of any caller.
@inline(__always)
public func speculationSafeIndex(_ index: UInt, bound: UInt) -> UInt {
  index & speculationIndexMask(index, bound: bound)
}

/// The same for the signed indices Swift collections take. A negative index
/// or bound is out of range and yields zero.
@inline(__always)
public func speculationSafeIndex(_ index: Int, bound: Int) -> Int {
  let limit = UInt(bitPattern: bound) & ~UInt(bitPattern: bound >> (Int.bitWidth - 1))
  return Int(bitPattern: speculationSafeIndex(UInt(bitPattern: index), bound: limit))
}
