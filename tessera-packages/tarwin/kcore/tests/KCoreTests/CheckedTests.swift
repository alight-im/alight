import KCore
import Testing

@inline(never)
private func allocateContextIDSpaceStorage(capacity: Int) -> (
  bits: UnsafeMutableBufferPointer<UInt64>, summary: UnsafeMutableBufferPointer<UInt64>
) {
  let bits = UnsafeMutableBufferPointer<UInt64>.allocate(
    capacity: ContextIDSpace.bitWordCount(forCapacity: capacity))
  let summary = UnsafeMutableBufferPointer<UInt64>.allocate(
    capacity: ContextIDSpace.summaryWordCount(forCapacity: capacity))
  return (bits, summary)
}

@Test func checkedArithmeticNeverWrapsIntoPermission() {
  #expect(checkedSum(UInt64(3), UInt64(4)) == 7)
  #expect(checkedSum(UInt64.max, UInt64(1)) == nil)
  #expect(checkedDifference(UInt64(3), UInt64(4)) == nil)
  #expect(checkedProduct(UInt64(1) << 32, UInt64(1) << 32) == nil)
  #expect(alignedUp(UInt64(0x1001), alignment: 0x1000) == 0x2000)
  #expect(alignedUp(UInt64.max, alignment: 0x1000) == nil)
  #expect(alignedUp(UInt64(8), alignment: 3) == nil)
  #expect(alignedUp(Int(-1), alignment: Int(0x1000)) == nil)
  #expect(alignedDown(UInt64(0x1fff), alignment: 0x1000) == 0x1000)
  #expect(alignedDown(Int(-1), alignment: Int(0x1000)) == nil)
  #expect(quotientRoundedUp(UInt64(65), divisor: 64) == 2)
  #expect(quotientRoundedUp(Int(-1), divisor: Int(64)) == nil)
  #expect(quotientRoundedUp(UInt64.max, divisor: 1) == UInt64.max)
  #expect(quotientRoundedUp(UInt64.max, divisor: 2) == UInt64(1) << 63)
  #expect(quotientRoundedUp(UInt64.max, divisor: UInt64.max) == 1)
  #expect(quotientRoundedUp(UInt64(0), divisor: UInt64.max) == 0)
  #expect(quotientRoundedUp(Int.max, divisor: 2) == Int(Int.max / 2) + 1)
  #expect(quotientRoundedUp(Int.max, divisor: 1) == Int.max)
  #expect(quotientRoundedUp(UInt8.max, divisor: 2) == 128)
  #expect(quotientRoundedUp(UInt64(7), divisor: 0) == nil)
}

@Test func roundedQuotientsMatchIndependentDivisionReference() {
  var state = UInt64(0x9e37_79b9_7f4a_7c15)
  func next() -> UInt64 {
    state &+= 0x9e37_79b9_7f4a_7c15
    var z = state
    z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
    return z ^ (z >> 31)
  }

  for dividendSmall in UInt64(0)...UInt64(1024) {
    for divisorSmall in UInt64(1)...UInt64(128) {
      let reference = dividendSmall / divisorSmall
        + (dividendSmall % divisorSmall == 0 ? 0 : 1)
      #expect(quotientRoundedUp(dividendSmall, divisor: divisorSmall) == reference)
    }
  }

  for index in 0..<20_000 {
    let dividend: UInt64
    let divisor: UInt64
    switch index & 7 {
    case 0:
      dividend = UInt64.max
      divisor = UInt64(index / 8 % 1024) + 1
    case 1:
      dividend = UInt64.max - UInt64(index / 8)
      divisor = UInt64.max
    case 2:
      dividend = UInt64(index / 8)
      divisor = UInt64.max - UInt64(index / 8 % 511)
    default:
      dividend = next()
      divisor = next() % UInt64(1 << 32) + 1
    }
    let reference = dividend / divisor + (dividend % divisor == 0 ? 0 : 1)
    #expect(quotientRoundedUp(dividend, divisor: divisor) == reference)
  }
}

@Test func contextIDSpaceAllocatesReleasesAndBoundsExactly() {
  let storage = allocateContextIDSpaceStorage(capacity: 128)
  defer {
    storage.bits.deallocate()
    storage.summary.deallocate()
  }
  guard var space = ContextIDSpace(
    bits: storage.bits, summary: storage.summary, capacity: 128)
  else {
    Issue.record("init")
    return
  }
  let empty = space.activeCount
  #expect(empty == 0)
  let a = space.allocate()
  let b = space.allocate()
  let two = space.activeCount
  #expect(a == 0 && b == 1 && two == 2)
  let hasA = space.contains(0)
  let hasTwo = space.contains(2)
  let hasHigh = space.contains(200)
  #expect(hasA && !hasTwo && !hasHigh)
  let badRelease = space.release(2)
  #expect(!badRelease)
  let released = space.release(0)
  #expect(released)
  let c = space.allocate()
  #expect(c == 0)
  let outOfRange = space.release(200)
  let valid = space.validate()
  #expect(!outOfRange)
  #expect(valid)

  let rejectedStorage = allocateContextIDSpaceStorage(capacity: 4)
  defer {
    rejectedStorage.bits.deallocate()
    rejectedStorage.summary.deallocate()
  }
  let zeroSpace = ContextIDSpace(
    bits: rejectedStorage.bits, summary: rejectedStorage.summary, capacity: 0)
  if case .some = zeroSpace { Issue.record("zero capacity accepted") }

  let smallStorage = allocateContextIDSpaceStorage(capacity: 4)
  defer {
    smallStorage.bits.deallocate()
    smallStorage.summary.deallocate()
  }
  var ids: [UInt16] = []
  guard var small = ContextIDSpace(
    bits: smallStorage.bits, summary: smallStorage.summary, capacity: 4)
  else { return }
  while let id = small.allocate() { ids.append(id) }
  let smallValid = small.validate()
  #expect(ids == [0, 1, 2, 3])
  #expect(small.activeCount == 4)
  #expect(smallValid)

  // A 16-bit aarch64/rv64 ASID space has 65,536 identities, one more than
  // UInt16.max; the space capacity therefore cannot itself be a UInt16.
  let wideStorage = allocateContextIDSpaceStorage(capacity: 65536)
  defer {
    wideStorage.bits.deallocate()
    wideStorage.summary.deallocate()
  }
  guard var wide = ContextIDSpace(
    bits: wideStorage.bits, summary: wideStorage.summary, capacity: 65536)
  else {
    Issue.record("16-bit identity space rejected")
    return
  }
  var seen = 0
  var last: UInt16?
  while let id = wide.allocate() {
    seen += 1
    last = id
  }
  let wideValid = wide.validate()
  #expect(seen == 65536)
  #expect(last == UInt16.max)
  #expect(wide.activeCount == 65536)
  #expect(wideValid)
}

@Test func contextIDSpaceRefusesForeignLeafGeometry() {
  let storage = allocateContextIDSpaceStorage(capacity: 128)
  defer {
    storage.bits.deallocate()
    storage.summary.deallocate()
  }
  let wider = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: storage.bits.count + 1)
  defer { wider.deallocate() }
  let wideBits = ContextIDSpace(bits: wider, summary: storage.summary, capacity: 128)
  if case .some = wideBits { Issue.record("oversized leaf storage accepted") }

  let wideLeaf = UnsafeMutableBufferPointer<UInt64>.allocate(
    capacity: ContextIDSpace.bitWordCount(forCapacity: 65536))
  defer { wideLeaf.deallocate() }
  let shortSummary = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
  defer { shortSummary.deallocate() }
  let narrow = ContextIDSpace(bits: wideLeaf, summary: shortSummary, capacity: 65536)
  if case .some = narrow { Issue.record("undersized summary storage accepted") }

  // Negative input is outside the identity-space domain, not merely another
  // small capacity. Both formation paths must refuse before subtracting it
  // from the word-rounded capacity or treating zero-sized storage as exact.
  let emptyBits = UnsafeMutableBufferPointer<UInt64>(start: nil, count: 0)
  let emptySummary = UnsafeMutableBufferPointer<UInt64>(start: nil, count: 0)
  let negative = ContextIDSpace(
    bits: emptyBits, summary: emptySummary, capacity: -1)
  if case .some = negative { Issue.record("negative capacity accepted") }
  let negativePreserving = ContextIDSpace(
    preservingBits: emptyBits, summary: emptySummary, capacity: -1)
  if case .some = negativePreserving { Issue.record("negative preserving capacity accepted") }
}

@Test func contextIDSpacePreservingFormationAndReservationAreExact() {
  let capacity = 65
  let storage = allocateContextIDSpaceStorage(capacity: capacity)
  defer {
    storage.bits.deallocate()
    storage.summary.deallocate()
  }
  storage.bits.initialize(repeating: 0)
  // Bit zero is authoritative initial ownership. Bit 100 is padding in the
  // second leaf for capacity 65 and must not become population even when it
  // was seeded before formation.
  storage.bits[0] = 1
  storage.bits[1] = UInt64(1) << UInt64(100 - 64)
  guard var space = ContextIDSpace(
    preservingBits: storage.bits, summary: storage.summary, capacity: capacity)
  else {
    Issue.record("preserving formation refused")
    return
  }
  let initiallyValid = space.validate()
  let initiallyContainsZero = space.contains(0)
  #expect(space.activeCount == 1)
  #expect(initiallyContainsZero)
  #expect(initiallyValid)

  let first = space.allocate()
  #expect(first == 1)
  let reserved = space.reserve(3)
  let repeated = space.reserve(3)
  let outOfRange = space.reserve(65)
  #expect(reserved)
  #expect(!repeated)
  let finallyValid = space.validate()
  #expect(!outOfRange)
  #expect(space.activeCount == 3)
  #expect(finallyValid)
}
