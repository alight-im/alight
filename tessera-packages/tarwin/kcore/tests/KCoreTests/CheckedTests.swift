import KCore
import Testing

@Test func checkedArithmeticNeverWrapsIntoPermission() {
  #expect(checkedSum(UInt64(3), UInt64(4)) == 7)
  #expect(checkedSum(UInt64.max, UInt64(1)) == nil)
  #expect(checkedDifference(UInt64(3), UInt64(4)) == nil)
  #expect(checkedProduct(UInt64(1) << 32, UInt64(1) << 32) == nil)
  #expect(alignedUp(UInt64(0x1001), alignment: 0x1000) == 0x2000)
  #expect(alignedUp(UInt64.max, alignment: 0x1000) == nil)
  #expect(alignedUp(UInt64(8), alignment: 3) == nil)
  #expect(alignedDown(UInt64(0x1fff), alignment: 0x1000) == 0x1000)
  #expect(quotientRoundedUp(UInt64(65), divisor: 64) == 2)
  #expect(quotientRoundedUp(UInt64.max, divisor: 1) == UInt64.max)
  #expect(quotientRoundedUp(UInt64.max, divisor: 2) == nil)
}

@Test func contextIDSpaceAllocatesReleasesAndBoundsExactly() {
  let storage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 64)
  defer { storage.deallocate() }
  guard var space = ContextIDSpace(bits: storage, capacity: 128) else {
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
  #expect(!outOfRange)
  let zeroSpace = ContextIDSpace(bits: storage, capacity: 0)
  if case .some = zeroSpace { Issue.record("zero capacity accepted") }
  var ids: [UInt16] = []
  guard var small = ContextIDSpace(bits: storage, capacity: 4) else { return }
  while let id = small.allocate() { ids.append(id) }
  #expect(ids == [0, 1, 2, 3])

  // A 16-bit aarch64/rv64 ASID space has 65,536 identities, one more than
  // UInt16.max; the space capacity therefore cannot itself be a UInt16.
  let wideStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1024)
  defer { wideStorage.deallocate() }
  guard var wide = ContextIDSpace(bits: wideStorage, capacity: 65536) else {
    Issue.record("16-bit identity space rejected")
    return
  }
  var seen = 0
  var last: UInt16?
  while let id = wide.allocate() {
    seen += 1
    last = id
  }
  #expect(seen == 65536)
  #expect(last == UInt16.max)
  #expect(wide.activeCount == 65536)
}
