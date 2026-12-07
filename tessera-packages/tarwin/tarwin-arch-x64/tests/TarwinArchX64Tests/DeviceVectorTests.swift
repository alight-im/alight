import TarwinArchX64
import Testing

@Test func deviceVectorSpaceKeepsDevicesBelowKernelIPIs() {
  #expect(X64DeviceVectorSpace.count == 220)
  #expect(X64DeviceVectorSpace.validDeviceVector(32))
  #expect(X64DeviceVectorSpace.validDeviceVector(0xfb))
  #expect(!X64DeviceVectorSpace.validDeviceVector(31))
  #expect(!X64DeviceVectorSpace.validDeviceVector(X64KernelIPI.firstVector))
  #expect(X64DeviceVectorSpace.validSpuriousVector(0xfe))
  #expect(X64DeviceVectorSpace.validSpuriousVector(0xff))
  #expect(!X64DeviceVectorSpace.validSpuriousVector(0xfd))
}

@Test func vectorRunsValidateTheirExactArchitecturalRange() {
  #expect(X64DeviceVectorRun(firstVector: 32, count: 1) != nil)
  #expect(X64DeviceVectorRun(firstVector: 0xfb, count: 1) != nil)
  #expect(X64DeviceVectorRun(firstVector: 32, count: 220) != nil)
  #expect(X64DeviceVectorRun(firstVector: 31, count: 1) == nil)
  #expect(X64DeviceVectorRun(firstVector: 0xfc, count: 1) == nil)
  #expect(X64DeviceVectorRun(firstVector: 0xfb, count: 2) == nil)
  #expect(X64DeviceVectorRun(firstVector: 32, count: 0) == nil)
  guard let run = X64DeviceVectorRun(firstVector: 0xfa, count: 2) else {
    Issue.record("valid top device run rejected")
    return
  }
  #expect(run.endVectorExclusive == UInt32(X64KernelIPI.firstVector))
  #expect(run.contains(0xfa) && run.contains(0xfb) && !run.contains(0xfc))
}

@Test func allocationIsLowestContiguousAndCollisionFree() {
  var allocator = X64DeviceVectorAllocator()
  guard let first = allocator.allocate(count: 3),
    let second = allocator.allocate(count: 1)
  else {
    Issue.record("initial vector allocations failed")
    return
  }
  #expect(first.firstVector == 32 && first.count == 3)
  #expect(second.firstVector == 35 && second.count == 1)
  #expect(allocator.isAllocated(32) && allocator.isAllocated(34) && allocator.isAllocated(35))
  #expect(!allocator.isAllocated(36) && !allocator.isAllocated(31) && !allocator.isAllocated(0xfc))

  // A request crossing either live run cannot use that memory, but the first
  // sufficiently large hole after both runs remains available.
  let invalidAlignment = allocator.allocate(count: 4, alignment: 0)
  let nonPowerAlignment = allocator.allocate(count: 4, alignment: 3)
  let third = allocator.allocate(count: 4)
  #expect(invalidAlignment == nil)
  #expect(nonPowerAlignment == nil)
  #expect(third?.firstVector == 36)
  #expect(allocator.allocatedCount == 8)
}

@Test func releaseRequiresTheExactOwnedRunAndNeverPartiallyClears() {
  var allocator = X64DeviceVectorAllocator()
  guard let run = allocator.allocate(count: 4) else {
    Issue.record("initial vector allocation failed")
    return
  }
  let partialRelease = allocator.release(X64DeviceVectorRun(firstVector: run.firstVector, count: 2)!)
  #expect(!partialRelease)
  #expect(allocator.allocatedCount == 4)
  #expect(allocator.isAllocated(32) && allocator.isAllocated(35))
  let exactRelease = allocator.release(run)
  #expect(exactRelease)
  #expect(allocator.allocatedCount == 0)
  #expect(!allocator.isAllocated(32) && !allocator.isAllocated(35))
  // A double release is exact misuse evidence, not a second successful free.
  let doubleRelease = allocator.release(run)
  #expect(!doubleRelease)
}

@Test func releasedVectorsAreReusableOnlyAfterTheirWholeRunLeaves() {
  var allocator = X64DeviceVectorAllocator()
  guard let first = allocator.allocate(count: 4),
    let second = allocator.allocate(count: 4)
  else {
    Issue.record("initial vector allocations failed")
    return
  }
  #expect(first.firstVector == 32 && second.firstVector == 36)
  let combinedRelease = allocator.release(X64DeviceVectorRun(firstVector: 32, count: 8)!)
  #expect(!combinedRelease)
  #expect(allocator.allocatedCount == 8)
  let firstRelease = allocator.release(first)
  #expect(firstRelease)
  guard let again = allocator.allocate(count: 4) else {
    Issue.record("released vector run was not reusable")
    return
  }
  #expect(again == first)
  // The still-owned second run remains excluded from later allocations.
  let later = allocator.allocate(count: 8)
  #expect(later?.firstVector == 40)
}

@Test func explicitAlignmentAppliesToArchitecturalVectorNumbers() {
  var allocator = X64DeviceVectorAllocator()
  let run = allocator.allocate(count: 64, alignment: 64)
  #expect(run?.firstVector == 64)
  #expect(run.map { UInt32($0.firstVector) % 64 == 0 } == true)
}

@Test func msiRunsUseArchitecturalPowerOfTwoShapeAndAlignment() {
  var allocator = X64DeviceVectorAllocator()
  let zeroMessages = allocator.allocateMSI(messageCount: 0)
  let threeMessages = allocator.allocateMSI(messageCount: 3)
  let sixtyFourMessages = allocator.allocateMSI(messageCount: 64)
  #expect(zeroMessages == nil)
  #expect(threeMessages == nil)
  #expect(sixtyFourMessages == nil)
  guard let single = allocator.allocateMSI(messageCount: 1),
    let pair = allocator.allocateMSI(messageCount: 2),
    let quad = allocator.allocateMSI(messageCount: 4)
  else {
    Issue.record("valid MSI allocations failed")
    return
  }
  #expect(single.firstVector == 32)
  #expect(pair.firstVector == 34)
  #expect(quad.firstVector == 36)
  #expect((UInt32(pair.firstVector) - 32) % 2 == 0)
  #expect((UInt32(quad.firstVector) - 32) % 4 == 0)
}

@Test func allocatorExhaustsAtTheExactDeviceVectorBoundary() {
  var allocator = X64DeviceVectorAllocator()
  guard let whole = allocator.allocate(count: X64DeviceVectorSpace.count) else {
    Issue.record("the complete device vector space was not allocatable")
    return
  }
  #expect(whole.firstVector == 32)
  #expect(whole.endVectorExclusive == UInt32(X64KernelIPI.firstVector))
  #expect(allocator.allocatedCount == X64DeviceVectorSpace.count)
  let exhausted = allocator.allocate(count: 1)
  #expect(exhausted == nil)
  let wholeRelease = allocator.release(whole)
  #expect(wholeRelease)
  let wholeAgain = allocator.allocate(count: X64DeviceVectorSpace.count)
  #expect(wholeAgain == whole)
}

@Test func fragmentedAllocationStaysInsideTheFixedSpace() {
  var allocator = X64DeviceVectorAllocator()
  var runs: [X64DeviceVectorRun] = []
  while let run = allocator.allocate(count: 2) {
    runs.append(run)
  }
  #expect(runs.count == 110)
  #expect(allocator.allocatedCount == 220)
  for index in stride(from: 0, to: runs.count, by: 2) {
    let released = allocator.release(runs[index])
    #expect(released)
  }
  #expect(allocator.allocatedCount == 110)
  let fragmentPair = allocator.allocate(count: 2)
  let impossibleWhole = allocator.allocate(count: 220)
  #expect(fragmentPair != nil)
  #expect(impossibleWhole == nil)
}

@Test func vectorAllocationCostDoesNotGrowWithAllocationHistory() {
  var allocator = X64DeviceVectorAllocator()
  let clock = ContinuousClock()
  func rounds(_ count: Int) -> Duration {
    clock.measure {
      for _ in 0..<count {
        guard let run = allocator.allocateMSI(messageCount: 4) else {
          Issue.record("MSI allocation failed")
          return
        }
        guard allocator.release(run) else {
          Issue.record("MSI release failed")
          return
        }
      }
    }
  }
  let early = rounds(2_000)
  _ = rounds(125_000)
  let late = rounds(2_000)
  print("x64 device-vector allocate/release: \(early / 2_000) early, \(late / 2_000) after 250,000 intervening operations")
  #expect(late < early * 8 + .milliseconds(5))
}
