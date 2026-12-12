import Testing
import TarwinArchRv64

private func vmidAllocator(_ bits: UInt8) -> Rv64VMIDAllocator {
  guard let allocator = Rv64VMIDAllocator(vmidBits: bits) else {
    preconditionFailure("test allocator shape must be valid")
  }
  return allocator
}

@Test func vmidAllocatorRefusesMachinesWithoutANonzeroVMID() {
  #expect(Rv64VMIDAllocator(vmidBits: 0) == nil)
}

@Test func vmidZeroIsReservedAndNarrowWidthIsExact() {
  var allocator = vmidAllocator(1)
  #expect(allocator.allocate() == 1)
}

@Test func vmidAllocationEndsAtTheImplementedWidth() {
  var allocator = vmidAllocator(1)
  _ = allocator.allocate()
  #expect(allocator.allocate() == nil)
}

@Test func vmidRetirementDoesNotReleaseBeforeCompletion() {
  var allocator = vmidAllocator(2)
  let vmid = allocator.allocate()
  let retirement = vmid.flatMap { allocator.beginRetirement(of: $0, cachedHarts: Rv64HartBitmap()) }
  #expect(retirement != nil && allocator.allocate() != vmid)
}

@Test func vmidCompletesExactlyOnceWhenNoHartCachedIt() {
  var allocator = vmidAllocator(2)
  guard let vmid = allocator.allocate(),
    let retirement = allocator.beginRetirement(of: vmid, cachedHarts: Rv64HartBitmap())
  else {
    Issue.record("vmid allocation or retirement refused")
    return
  }
  let completed = allocator.completeRetirement(retirement)
    && !allocator.completeRetirement(retirement)
  #expect(completed)
}

@Test func vmidRetirementOperandsNameEveryGuestAddressOfOnlyThatVMID() {
  var allocator = vmidAllocator(1)
  guard let vmid = allocator.allocate(),
    let retirement = allocator.beginRetirement(of: vmid, cachedHarts: Rv64HartBitmap())
  else {
    Issue.record("vmid retirement refused")
    return
  }
  #expect(retirement.allGuestAddressOperands == (0, 1))
}

@Test func vmidRetirementProducesTheScopedWholeAddressSpaceShootdown() {
  var allocator = vmidAllocator(1)
  guard let vmid = allocator.allocate(),
    let retirement = allocator.beginRetirement(of: vmid, cachedHarts: Rv64HartBitmap())
  else {
    Issue.record("vmid retirement refused")
    return
  }
  let local = retirement.shootdown(mode: .sv57x4).map(rv64GuestLocalInvalidation)
  #expect(local?.wholeGuestAddressSpace == true && local?.rs2 == 1)
}

@Test func vmidOwnershipStatesDistinguishWidthZeroLiveAndRetiring() {
  var allocator = vmidAllocator(2)
  guard let vmid = allocator.allocate() else {
    Issue.record("vmid allocation refused")
    return
  }
  let before = allocator.state(of: vmid)
  _ = allocator.beginRetirement(of: vmid, cachedHarts: Rv64HartBitmap())
  #expect(
    before == .allocated
      && allocator.state(of: 0) == .unavailable
      && allocator.state(of: 4) == .unavailable
      && allocator.state(of: vmid) == .retiring)
}

@Test func vmidAllocatorCoversTheWholeArchitecturalPopulationExactlyOnce() {
  var allocator = vmidAllocator(14)
  var seen = InlineArray<256, UInt64>(repeating: 0)
  var count = 0
  var distinct = true
  while let vmid = allocator.allocate() {
    let word = Int(vmid) / 64
    let bit = UInt64(1) << UInt64(vmid & 63)
    if seen[word] & bit != 0 { distinct = false }
    seen[word] |= bit
    count += 1
  }
  #expect(count == Int(allocator.capacity) && distinct && seen[0] & 1 == 0)
}

@Test func hartBitmapAdmitsOnlyTheDenseLogicalProcessorNamespace() {
  var bitmap = Rv64HartBitmap()
  let valid = bitmap.insert(RvLogicalProcessor.limit - 1) && !bitmap.insert(RvLogicalProcessor.limit)
    && bitmap.contains(RvLogicalProcessor.limit - 1) && !bitmap.contains(RvLogicalProcessor.limit)
  #expect(valid)
}

@Test func vmidRetirementCannotCompleteWhileAHartFenceIsPending() {
  var allocator = vmidAllocator(1)
  var harts = Rv64HartBitmap()
  _ = harts.insert(2)
  guard let vmid = allocator.allocate(),
    let retirement = allocator.beginRetirement(of: vmid, cachedHarts: harts)
  else {
    Issue.record("vmid retirement refused")
    return
  }
  #expect(!allocator.completeRetirement(retirement) && retirement.isPending(2))
}

@Test func vmidRetirementConsumesExactFenceEvidenceOncePerHart() {
  var allocator = vmidAllocator(1)
  var harts = Rv64HartBitmap()
  _ = harts.insert(2)
  guard let vmid = allocator.allocate(),
    var retirement = allocator.beginRetirement(of: vmid, cachedHarts: harts),
    let shootdown = retirement.shootdown(mode: .sv48x4)
  else {
    Issue.record("vmid retirement setup refused")
    return
  }
  let evidence = rv64GuestLocalInvalidation(shootdown)
  let consumed = retirement.recordFenceCompletion(on: 2, evidence: evidence)
    && !retirement.recordFenceCompletion(on: 2, evidence: evidence)
    && retirement.invalidationComplete
    && allocator.completeRetirement(retirement)
  #expect(consumed)
}

@Test func vmidRetirementRejectsEvidenceForAnotherVMIDOrPage() {
  var allocator = vmidAllocator(2)
  var harts = Rv64HartBitmap()
  _ = harts.insert(1)
  guard let vmid = allocator.allocate(),
    var retirement = allocator.beginRetirement(of: vmid, cachedHarts: harts),
    retirement.shootdown(mode: .sv48x4) != nil,
    let wrong = Rv64GuestShootdown(.guestAddressSpace(vmid: vmid == 1 ? 2 : 1), mode: .sv48x4),
    let page = Rv64GuestShootdown(.page(guestPhysical: 4096, vmid: vmid), mode: .sv48x4)
  else {
    Issue.record("vmid evidence setup refused")
    return
  }
  let valid = !retirement.recordFenceCompletion(
    on: 1, evidence: rv64GuestLocalInvalidation(wrong))
    && !retirement.recordFenceCompletion(
      on: 1, evidence: rv64GuestLocalInvalidation(page))
    && retirement.isPending(1)
    && !allocator.completeRetirement(retirement)
  #expect(valid)
}

@Test func hartBitmapCoversTheWholeLogicalProcessorCeiling() {
  let bitmap = Rv64HartBitmap(contiguousHartCount: RvLogicalProcessor.limit)
  #expect(bitmap?.count == Int(RvLogicalProcessor.limit) && bitmap?.contains(RvLogicalProcessor.limit - 1) == true)
  #expect(Rv64HartBitmap(contiguousHartCount: RvLogicalProcessor.limit + 1) == nil)
}

@Test func vmidRetirementTracksEveryLogicalHartAtMachineScale() {
  var allocator = vmidAllocator(1)
  guard let harts = Rv64HartBitmap(contiguousHartCount: RvLogicalProcessor.limit),
    let vmid = allocator.allocate(),
    var retirement = allocator.beginRetirement(of: vmid, cachedHarts: harts),
    let shootdown = retirement.shootdown(mode: .sv48x4)
  else {
    Issue.record("machine-scale retirement setup refused")
    return
  }
  let evidence = rv64GuestLocalInvalidation(shootdown)
  var consumed = 0
  for processor in 0..<RvLogicalProcessor.limit {
    if retirement.recordFenceCompletion(on: processor, evidence: evidence) {
      consumed += 1
    }
  }
  #expect(
    consumed == Int(RvLogicalProcessor.limit)
      && retirement.invalidationComplete
      && allocator.completeRetirement(retirement))
}

@Test func vmidRetirementRejectsAPendingShootdownRecord() {
  var allocator = vmidAllocator(1)
  var harts = Rv64HartBitmap()
  _ = harts.insert(2)
  guard let vmid = allocator.allocate(),
    var retirement = allocator.beginRetirement(of: vmid, cachedHarts: harts),
    let shootdown = retirement.shootdown(mode: .sv48x4)
  else {
    Issue.record("vmid record-retirement setup refused")
    return
  }
  let record = Rv64GuestShootdownRecord(shootdown)
  let consumed = retirement.recordFenceCompletion(on: 2, record: record)
  #expect(!consumed && retirement.isPending(2) && !allocator.completeRetirement(retirement))
}
