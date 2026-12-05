import TarwinBoot
import Testing

private let testRangeBase = UInt64(0xffff_8000_0000_0000)

private func plannedLayout(
  usableBytes: UInt64 = UInt64(1) << 30,
  rangeBytes: UInt64 = UInt64(128) << 20,
  pageSize: UInt64 = 4096
) -> KernelHeapLayout? {
  if case .success(let layout) = KernelHeapLayout.plan(
    usableMemoryBytes: usableBytes,
    allocatorRangeBase: testRangeBase,
    allocatorRangeLength: rangeBytes,
    pageSize: pageSize)
  {
    return layout
  }
  return nil
}

private func orderOutcome(
  _ result: Result<Void, KernelHeapEstablishmentFailure>
) -> KernelHeapEstablishmentFailure? {
  if case .failure(let failure) = result { return failure }
  return nil
}

@Test func heapLayoutPlacesGuardedMetadataBeforeTheHeapExtent() throws {
  let layout = try #require(plannedLayout())
  let page = layout.pageSize

  #expect(
    layout.heapObjectPage.length == page
      && layout.largePortPage.length == page
      && layout.heapObjectPage.end + page == layout.largePortPage.base
      && layout.largePortPage.end + page == layout.heapExtent.base
      && layout.heapExtent.end <= layout.allocatorRange.end
      && layout.allocatorRange.base == testRangeBase)
}

@Test func heapExtentPolicyFollowsUsableMemoryWithinTheBootBounds() throws {
  let page = UInt64(4096)
  let growing = try #require(plannedLayout(usableBytes: UInt64(128) << 20))
  let larger = try #require(plannedLayout(usableBytes: UInt64(1) << 30))

  #expect(
    larger.heapExtent.length > growing.heapExtent.length
      && growing.heapExtent.length % page == 0
      && larger.heapExtent.length % page == 0)
}

@Test func heapLayoutRefusesAShortAllocatorRangeWithExactEvidence() {
  let failure: KernelHeapLayoutFailure? = if case .failure(let failure) = KernelHeapLayout.plan(
    usableMemoryBytes: UInt64(1) << 30,
    allocatorRangeBase: testRangeBase,
    allocatorRangeLength: UInt64(4) << 20,
    pageSize: 4096)
  {
    failure
  } else {
    nil
  }

  let exactCapacityEvidence: Bool
  if case .allocatorRangeTooSmall(let required, let provided)? = failure {
    exactCapacityEvidence = required > provided
  } else {
    exactCapacityEvidence = false
  }
  #expect(exactCapacityEvidence)
}

@Test func heapLayoutRefusesAnUnrandomizedLowHalfRange() {
  let failure: KernelHeapLayoutFailure? = if case .failure(let failure) = KernelHeapLayout.plan(
    usableMemoryBytes: UInt64(1) << 30,
    allocatorRangeBase: UInt64(16) << 20,
    allocatorRangeLength: UInt64(128) << 20,
    pageSize: 4096)
  {
    failure
  } else {
    nil
  }

  #expect(failure == .invalidAllocatorRangeBase(UInt64(16) << 20))
}

@Test func deviceMappingsDescendWithAGuardAndNeverCrossTheHeap() throws {
  let layout = try #require(plannedLayout(usableBytes: UInt64(64) << 20, rangeBytes: UInt64(16) << 20))
  var planner = BootDeviceMappingPlanner(layout: layout)
  let page = layout.pageSize
  let first = try #require(try? planner.place(length: 2 * page).get())
  let second = try #require(try? planner.place(length: page).get())

  #expect(
    first.end == layout.allocatorRange.end
      && second.end + page == first.base
      && second.base >= layout.heapExtent.end + page)
}

@Test func deviceMappingKeepsOneUnmappedPageBeneathTheLowestMapping() throws {
  let layout = try #require(plannedLayout(usableBytes: UInt64(64) << 20, rangeBytes: UInt64(8) << 20))
  var planner = BootDeviceMappingPlanner(layout: layout)
  let page = layout.pageSize
  let spaceAboveHeap = layout.allocatorRange.end - layout.heapExtent.end

  // A mapping of exactly the space above the heap would sit its base on the
  // heap end: no unmapped page beneath it, and none above the heap either.
  let adjacent: BootDeviceMappingFailure? = if case .failure(let failure) = planner.place(
    length: spaceAboveHeap)
  {
    failure
  } else {
    nil
  }
  #expect(adjacent == .allocatorRangeExhausted(
    requiredBytes: spaceAboveHeap, availableBytes: spaceAboveHeap - page))

  // The largest admissible mapping leaves exactly one unmapped page between
  // its base and the heap end.
  var secondPlanner = BootDeviceMappingPlanner(layout: layout)
  let placed = try #require(try? secondPlanner.place(length: spaceAboveHeap - page).get())
  #expect(placed.base == layout.heapExtent.end + page)
}

@Test func deviceMappingExhaustionNamesRemainingAllocatorSpace() throws {
  let layout = try #require(plannedLayout(usableBytes: UInt64(64) << 20, rangeBytes: UInt64(8) << 20))
  var planner = BootDeviceMappingPlanner(layout: layout)
  let spaceAboveHeap = layout.allocatorRange.end - layout.heapExtent.end
  let available = spaceAboveHeap - layout.pageSize
  let failure: BootDeviceMappingFailure? = if case .failure(let failure) = planner.place(
    length: available + layout.pageSize)
  {
    failure
  } else {
    nil
  }

  #expect(failure == .allocatorRangeExhausted(
    requiredBytes: available + layout.pageSize, availableBytes: available))
}

@Test func heapEstablishmentRefusesToRunBeforeMachineSecurity() {
  var boot = KernelHeapEstablishment()
  _ = boot.admitHandoff()
  _ = boot.establishMemoryInventory()
  _ = boot.publishProcessorPopulation()
  let failure: KernelHeapEstablishmentFailure? = if case .failure(let failure) = boot.establishHeap(
    usableMemoryBytes: UInt64(1) << 30,
    allocatorRangeBase: testRangeBase,
    allocatorRangeLength: UInt64(128) << 20,
    pageSize: 4096)
  {
    failure
  } else {
    nil
  }

  #expect(failure == .machineSecurityNotActivated && !boot.heapEstablished)
}

@Test func heapEstablishmentAdmitsTheLayoutOnlyAfterTheMachineWideOrder() throws {
  var boot = KernelHeapEstablishment()
  let earlyMemory = orderOutcome(boot.establishMemoryInventory())
  let handoff = orderOutcome(boot.admitHandoff())
  let earlyProcessors = orderOutcome(boot.publishProcessorPopulation())
  let memory = orderOutcome(boot.establishMemoryInventory())
  let earlySecurity = orderOutcome(boot.activateMachineSecurity())
  let processors = orderOutcome(boot.publishProcessorPopulation())
  let security = orderOutcome(boot.activateMachineSecurity())
  let layout = try #require(try? boot.establishHeap(
    usableMemoryBytes: UInt64(1) << 30,
    allocatorRangeBase: testRangeBase,
    allocatorRangeLength: UInt64(128) << 20,
    pageSize: 4096).get())
  let repeatedSecurity = orderOutcome(boot.activateMachineSecurity())
  let repeatedHandoff = orderOutcome(boot.admitHandoff())

  #expect(
    [earlyMemory, handoff, earlyProcessors, memory, earlySecurity, processors, security]
      == [.handoffNotAdmitted, nil, .memoryInventoryNotEstablished, nil,
        .processorPopulationNotPublished, nil, nil]
      && boot.heapEstablished
      && layout.heapExtent.base > layout.largePortPage.base
      && repeatedSecurity == .machineSecurityAlreadyActivated
      && repeatedHandoff == .handoffAlreadyAdmitted)
}

@Test func heapEstablishmentPreservesOrderStateWhenLayoutEvidenceFails() {
  var boot = KernelHeapEstablishment()
  _ = boot.admitHandoff()
  _ = boot.establishMemoryInventory()
  _ = boot.publishProcessorPopulation()
  _ = boot.activateMachineSecurity()
  let failure: KernelHeapEstablishmentFailure? = if case .failure(let failure) = boot.establishHeap(
    usableMemoryBytes: 0,
    allocatorRangeBase: testRangeBase,
    allocatorRangeLength: UInt64(128) << 20,
    pageSize: 4096)
  {
    failure
  } else {
    nil
  }

  #expect(failure == .invalidHeapLayout(.zeroUsableMemory) && !boot.heapEstablished)
}
