import TarwinArchRv64
import Testing

private func withCoveRegions(
  capacity: Int = 1024,
  guestPhysicalBits: UInt8 = 48,
  _ body: (inout RvCoveMemoryRegionTable) throws -> Void
) rethrows {
  let backing = UnsafeMutableRawBufferPointer.allocate(
    byteCount: capacity * 5 * 8, alignment: 8)
  defer { backing.deallocate() }
  let words = backing.bindMemory(to: UInt64.self)
  guard var table = RvCoveMemoryRegionTable(
    backing: words, guestPhysicalBits: guestPhysicalBits)
  else {
    Issue.record("region table construction")
    return
  }
  try body(&table)
}

private struct CoveTransportCall {
  let extensionID: UInt32
  let functionID: UInt32
  let arguments: RvCoveArguments
}

private struct CoveFakeTransport: RvCoveTransport {
  var calls: [CoveTransportCall] = []
  var probeResult = true
  var result = RvSBIReturn(error: 0, value: 0)

  mutating func probeExtension(_ extensionID: UInt32) -> Bool { probeResult }

  mutating func call(
    extensionID: UInt32, functionID: UInt32, arguments: RvCoveArguments
  ) -> RvSBIReturn {
    calls.append(CoveTransportCall(
      extensionID: extensionID, functionID: functionID, arguments: arguments))
    return result
  }
}

@Test func coveFunctionSelectorsRoundTripEveryDomainAndAllocatedNamespace() {
  var checked = 0
  for domain in UInt8(0)..<64 {
    var function: UInt32 = 0
    while function <= RvCoveSBI.maximumIOFunction {
      let packed = RvCoveSBI.functionID(function, domain: domain)
      #expect(packed != nil)
      if let packed, let decoded = RvCoveSBI.decodeFunctionID(packed) {
        #expect(decoded.function == function)
        #expect(decoded.domain == domain)
        checked += 1
      }
      function += 1
    }
  }
  #expect(checked == 64 * 1088)
  #expect(RvCoveSBI.functionID(1088, domain: 0) == nil)
  #expect(RvCoveSBI.functionID(0, domain: 64) == nil)
  #expect(RvCoveSBI.decodeFunctionID(1 << 16) == nil)
  #expect(RvCoveSBI.decodeFunctionID(1088) == nil)
  #expect(RvCoveSBI.isBaseFunction(1023))
  #expect(!RvCoveSBI.isBaseFunction(1024))
}

@Test func coveActiveDomainsRequireTheHostingDomain() {
  #expect(RvCoveActiveDomains(bitmap: 0) == nil)
  #expect(RvCoveActiveDomains(bitmap: 2) == nil)
  guard let domains = RvCoveActiveDomains(bitmap: 1 | 1 << 9 | 1 << 63) else {
    Issue.record("active domains")
    return
  }
  #expect(domains.count == 3)
  #expect(domains.contains(domain: 0))
  #expect(domains.contains(domain: 9))
  #expect(domains.contains(domain: 63))
  #expect(!domains.contains(domain: 8))
  #expect(domains.functionID(15, domain: 9) == (UInt32(9) << 26) | 15)
  #expect(domains.functionID(15, domain: 8) == nil)
}

@Test func coveTSMInfoSerializationRoundTripsAndRejectsMalformedEvidence() {
  guard let ready = RvCoveTSMInfo(
    state: .ready, implementation: 2, version: 0x1_0003,
    capabilities: [.singleStepPromotion, .remoteAttestation, .advancedInterruptArchitecture],
    tvmStatePages: 4, maximumVCPUs: 128, vcpuStatePages: 2)
  else {
    Issue.record("ready info")
    return
  }
  let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 48, alignment: 8)
  defer { output.deallocate() }
  #expect(unsafe rvCoveSerializeTSMInfo(ready, into: output))
  #expect(rvCoveTSMInfo(from: UnsafeRawBufferPointer(output)) == ready)

  output[RvCoveTSMInfoLayout.padding] = 1
  #expect(rvCoveTSMInfo(from: UnsafeRawBufferPointer(output)) == nil)
  output[RvCoveTSMInfoLayout.padding] = 0
  output[RvCoveTSMInfoLayout.capabilities + 7] = 0x80
  #expect(rvCoveTSMInfo(from: UnsafeRawBufferPointer(output)) == nil)

  #expect(RvCoveTSMInfo(
    state: .loaded, implementation: 1, version: 0, capabilities: [],
    tvmStatePages: 0, maximumVCPUs: 0, vcpuStatePages: 0) == nil)
  #expect(RvCoveTSMInfo(
    state: .loaded, implementation: 0, version: 0, capabilities: [],
    tvmStatePages: 0, maximumVCPUs: 0, vcpuStatePages: 0) != nil)
  #expect(RvCoveTSMInfo(
    state: .ready, implementation: 0, version: 0,
    capabilities: RvCoveTSMCapabilities(rawValue: 1 << 6),
    tvmStatePages: 0, maximumVCPUs: 1, vcpuStatePages: 0) == nil)
  #expect(RvCoveTSMInfo(
    state: .ready, implementation: 3, version: 0, capabilities: [],
    tvmStatePages: 0, maximumVCPUs: 1, vcpuStatePages: 0) == nil)
  #expect(ready.supportsVirtualMachines)
}

@Test func covePageGeometryIsExactAndFailClosed() {
  #expect(rvCovePageRunBytes(type: .page4K, count: 1) == 4096)
  #expect(rvCovePageRunBytes(type: .page2M, count: 3) == 3 << 21)
  #expect(rvCovePageRunBytes(type: .page512G, count: 1) == UInt64(1) << 39)
  #expect(rvCovePageRunBytes(type: .page4K, count: 0) == nil)
  #expect(rvCovePageRunBytes(type: .page512G, count: 1 << 25) == nil)

  #expect(rvCovePageRangeValid(base: 0x1000, length: 0x2000, addressBits: 48))
  #expect(!rvCovePageRangeValid(base: 0x1001, length: 0x1000, addressBits: 48))
  #expect(!rvCovePageRangeValid(base: 0x1000, length: 0, addressBits: 48))
  #expect(!rvCovePageRangeValid(
    base: (UInt64(1) << 48) - 4096, length: 8192, addressBits: 48))
  #expect(rvCovePageRangeValid(
    base: (UInt64(1) << 48) - 4096, length: 4096, addressBits: 48))
  #expect(!rvCovePageRangeValid(base: .max - 4095, length: 8192, addressBits: 64))

  #expect(rvCoveHostPageRunValid(base: 0x2000, pages: 2, hostPhysicalBits: 56))
  #expect(!rvCoveHostPageRunValid(base: 0x2000, pages: 0, hostPhysicalBits: 56))
  #expect(rvCoveFinalizeOperandsValid(entryPC: 0x8020_0002, identityAddress: 0))
  #expect(!rvCoveFinalizeOperandsValid(entryPC: 0x8020_0001, identityAddress: 0))
  #expect(rvCoveFinalizeOperandsValid(entryPC: 0x8020_0002, identityAddress: 0x40))
  #expect(!rvCoveFinalizeOperandsValid(entryPC: 0x8020_0002, identityAddress: 0x20))
  #expect(rvCovePromotionOperandsValid(
    fdtAddress: 0x8000_0008, attestationPayloadAddress: 0,
    entryPC: 0x8020_0000, identityAddress: 0))
  #expect(!rvCovePromotionOperandsValid(
    fdtAddress: 0x8000_0001, attestationPayloadAddress: 0,
    entryPC: 0x8020_0000, identityAddress: 0))
}

@Test func coveRegionTreeMaintainsOrderingContainmentAndLogarithmicShape() {
  withCoveRegions(capacity: 1024) { table in
    // Ascending insertion is the degenerate order that would make an
    // unbalanced tree linear. The AVL contract keeps height logarithmic while
    // preserving exact non-overlap and containment behavior.
    for index in 0..<512 {
      let base = UInt64(index) * 8192 + 0x1_0000_0000
      let inserted = table.insert(base: base, length: 4096)
      #expect(inserted)
    }
    #expect(table.count == 512)
    #expect(table.height <= 10)
    #expect(table.hasValidOrdering())
    for index in [0, 1, 255, 511] {
      let base = UInt64(index) * 8192 + 0x1_0000_0000
      #expect(table.containsRange(base: base, end: base + 4096))
      #expect(!table.containsRange(base: base, end: base + 8192))
      #expect(table.overlaps(base: base + 2048, end: base + 4096 + 2048))
    }
    let before = table.count
    let overlapRefused = !table.insert(base: 0x1_0000_0000 + 2048, length: 4096)
    #expect(overlapRefused)
    #expect(table.count == before)
    #expect(table.hasValidOrdering())
  }
}

@Test func coveRegionTreeMatchesAParityModelAcrossDeterministicInterleaving() {
  withCoveRegions(capacity: 256) { table in
    var occupied = Array(repeating: false, count: 256)
    var state: UInt64 = 0x243f_6a88_85a3_08d3
    var inserted = 0
    for _ in 0..<512 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      let slot = Int((state >> 32) & 255)
      let base = UInt64(slot) * 8192 + 0x2_0000_0000
      let insertion = table.insert(base: base, length: 4096)
      #expect(insertion != occupied[slot])
      if insertion {
        occupied[slot] = true
        inserted += 1
      }
      #expect(table.hasValidOrdering())
    }
    #expect(table.count == inserted)
    for slot in 0..<256 {
      let base = UInt64(slot) * 8192 + 0x2_0000_0000
      #expect(table.containsRange(base: base, end: base + 4096) == occupied[slot])
    }
  }
}

@Test func coveConversionSequenceTracksEveryLogicalProcessorExactly() {
  var conversion = RvCovePageConversion()
  let prematureGlobal = conversion.initiateGlobalFence(processor: 0, onlineProcessors: 4)
  let prematureLocal = conversion.completeLocalFence(processor: 1)
  let firstBegin = conversion.begin(base: 0x4000, pages: 2, hostPhysicalBits: 56)
  let secondBegin = conversion.begin(base: 0x8000, pages: 3, hostPhysicalBits: 56)
  #expect(!prematureGlobal)
  #expect(!prematureLocal)
  #expect(firstBegin)
  #expect(secondBegin)
  #expect(conversion.convertedRuns == 2)
  #expect(conversion.convertedPages == 5)
  let invalidInitiator = conversion.initiateGlobalFence(processor: 4, onlineProcessors: 4)
  let validInitiator = conversion.initiateGlobalFence(processor: 0, onlineProcessors: 4)
  #expect(!invalidInitiator)
  #expect(validInitiator)
  #expect(conversion.remainingLocalFences == 3)
  #expect(conversion.owesLocalFence(1))
  #expect(!conversion.owesLocalFence(0))
  let fencedBegin = conversion.begin(base: 0xc000, pages: 1, hostPhysicalBits: 56)
  let duplicateInitiatorFence = conversion.completeLocalFence(processor: 0)
  let invalidProcessorFence = conversion.completeLocalFence(processor: 4)
  let processorTwoFence = conversion.completeLocalFence(processor: 2)
  let duplicateProcessorTwoFence = conversion.completeLocalFence(processor: 2)
  let processorOneFence = conversion.completeLocalFence(processor: 1)
  #expect(!fencedBegin)
  #expect(!duplicateInitiatorFence)
  #expect(!invalidProcessorFence)
  #expect(processorTwoFence)
  #expect(!duplicateProcessorTwoFence)
  #expect(processorOneFence)
  #expect(conversion.phase == .awaitingLocalFences)
  let processorThreeFence = conversion.completeLocalFence(processor: 3)
  #expect(processorThreeFence)
  #expect(conversion.phase == .complete)
  #expect(conversion.hasConsistentFenceEvidence())
  let nextBatch = conversion.begin(base: 0xc000, pages: 1, hostPhysicalBits: 56)
  #expect(nextBatch)
  #expect(conversion.convertedRuns == 1)
  #expect(conversion.convertedPages == 1)
}

@Test func coveConversionEvidenceCoversTheArchitectureProcessorLimit() {
  var conversion = RvCovePageConversion()
  let begin = conversion.begin(base: 0x4000, pages: 1, hostPhysicalBits: 56)
  let initiate = conversion.initiateGlobalFence(
    processor: 4095, onlineProcessors: RvLogicalProcessor.limit)
  #expect(begin)
  #expect(initiate)
  #expect(conversion.remainingLocalFences == RvLogicalProcessor.limit - 1)
  #expect(conversion.hasConsistentFenceEvidence())
  #expect(!conversion.owesLocalFence(4095))
  #expect(conversion.owesLocalFence(0))
  #expect(conversion.owesLocalFence(2048))
  let fence = conversion.completeLocalFence(processor: 2048)
  let duplicateFence = conversion.completeLocalFence(processor: 2048)
  #expect(fence)
  #expect(conversion.remainingLocalFences == RvLogicalProcessor.limit - 2)
  #expect(!duplicateFence)
  #expect(conversion.hasConsistentFenceEvidence())

  var uniprocessor = RvCovePageConversion()
  let uniprocessorBegin = uniprocessor.begin(base: 0x4000, pages: 1, hostPhysicalBits: 56)
  let uniprocessorInitiate = uniprocessor.initiateGlobalFence(processor: 0, onlineProcessors: 1)
  #expect(uniprocessorBegin)
  #expect(uniprocessorInitiate)
  #expect(uniprocessor.phase == .complete)
  #expect(uniprocessor.remainingLocalFences == 0)
}

@Test func coveHostInterfaceValidatesBeforeFirmwareAndPacksDomainExactly() {
  guard let domains = RvCoveActiveDomains(bitmap: 1 | 1 << 5),
    let interface = RvCoveHostInterface(domain: 5, activeDomains: domains)
  else {
    Issue.record("interface")
    return
  }
  #expect(RvCoveHostInterface(domain: 4, activeDomains: domains) == nil)
  var machine = CoveFakeTransport()
  var conversion = RvCovePageConversion()
  let answer = interface.convertPages(
    base: 0x2000, pages: 2, hostPhysicalBits: 56,
    conversion: &conversion, machine: &machine)
  #expect(answer?.succeeded == true)
  #expect(machine.calls.count == 1)
  #expect(machine.calls[0].extensionID == RvCoveSBI.hostExtension)
  #expect(machine.calls[0].functionID == (UInt32(5) << 26) | RvCoveHostFunction.convertPages)
  #expect(machine.calls[0].arguments.a0 == 0x2000)
  #expect(machine.calls[0].arguments.a1 == 2)
  #expect(machine.calls[0].arguments.a2 == 0)

  #expect(interface.convertPages(
    base: 0x2001, pages: 2, hostPhysicalBits: 56,
    conversion: &conversion, machine: &machine) == nil)
  #expect(machine.calls.count == 1)
  #expect(interface.initiateGlobalFence(
    processor: 0, onlineProcessors: 2, conversion: &conversion,
    machine: &machine)?.succeeded == true)
  #expect(interface.completeLocalFence(
    processor: 0, conversion: &conversion, machine: &machine) == nil)
  #expect(interface.completeLocalFence(
    processor: 1, conversion: &conversion, machine: &machine)?.succeeded == true)
  #expect(conversion.phase == .complete)

  machine.result = RvSBIReturn(error: 0, value: 1 | 1 << 5)
  #expect(RvCoveHostInterface.activeDomains(machine: &machine) != nil)
  machine.result = RvSBIReturn(error: 0, value: 1 << 5)
  #expect(RvCoveHostInterface.activeDomains(machine: &machine) == nil)
}


@Test func coveTVMCreateParametersValidateRequiredStateExtentAndDisjointness() {
  #expect(RvCoveCreateParameters(
    pageDirectoryAddress: 0x40_0000, stateAddress: 0x20_0000,
    hostPhysicalBits: 56, requiredStatePages: 2) != nil)
  #expect(RvCoveCreateParameters(
    pageDirectoryAddress: 0x40_0000, stateAddress: 0x20_0000,
    hostPhysicalBits: 56, requiredStatePages: 2)?.statePages == 2)
  // Two pages from this aligned base cross into the 16 KiB-aligned directory.
  #expect(RvCoveCreateParameters(
    pageDirectoryAddress: 0x20_4000, stateAddress: 0x20_3000,
    hostPhysicalBits: 56, requiredStatePages: 2) == nil)
  #expect(RvCoveCreateParameters(
    pageDirectoryAddress: 0x40_0000, stateAddress: 0x20_0001,
    hostPhysicalBits: 56, requiredStatePages: 1) == nil)
  #expect(RvCoveCreateParameters(
    pageDirectoryAddress: 0x40_0000, stateAddress: 0,
    hostPhysicalBits: 56, requiredStatePages: 0) != nil)
  #expect(RvCoveCreateParameters(
    pageDirectoryAddress: 0x40_0000, stateAddress: 0x20_0000,
    hostPhysicalBits: 56, requiredStatePages: 0) == nil)
}

@Test func coveMeasuredAndZeroPageCallsRespectRegionContainment() {
  withCoveRegions(capacity: 8) { table in
    let regionInserted = table.insert(base: 0x20_0000, length: 0x20_0000)
    #expect(regionInserted)
    guard let domains = RvCoveActiveDomains(bitmap: 1),
      let interface = RvCoveHostInterface(domain: 0, activeDomains: domains)
    else {
      Issue.record("interface")
      return
    }
    var machine = CoveFakeTransport()
    #expect(interface.addMeasuredPages(
      guestID: 7, source: 0x1000_0000, destination: 0x2000_0000,
      type: .page2M, count: 1, guestBase: 0x20_0000,
      hostPhysicalBits: 56, guestPhysicalBits: 48,
      confidentialRegions: table, machine: &machine) != nil)
    #expect(machine.calls.count == 1)
    #expect(machine.calls[0].arguments.a3 == RvCovePageType.page2M.rawValue)
    #expect(machine.calls[0].arguments.a4 == 1)
    #expect(machine.calls[0].arguments.a5 == 0x20_0000)

    // Outside the declared region, overlapping copy extents and misaligned
    // typed operands are all refused before another firmware transition.
    #expect(interface.addMeasuredPages(
      guestID: 7, source: 0x1000_0000, destination: 0x2000_0000,
      type: .page2M, count: 1, guestBase: 0x40_0000,
      hostPhysicalBits: 56, guestPhysicalBits: 48,
      confidentialRegions: table, machine: &machine) == nil)
    #expect(interface.addZeroPages(
      guestID: 7, base: 0x2000_1000, type: .page2M, count: 1,
      guestBase: 0x20_0000, hostPhysicalBits: 56, guestPhysicalBits: 48,
      confidentialRegions: table, machine: &machine) == nil)
    #expect(machine.calls.count == 1)
  }
}

@Test func coveAddMemoryRegionMirrorsOnlySuccessfulFirmwareTransitions() {
  withCoveRegions(capacity: 2) { table in
    guard let domains = RvCoveActiveDomains(bitmap: 1),
      let interface = RvCoveHostInterface(domain: 0, activeDomains: domains)
    else {
      Issue.record("interface")
      return
    }
    var machine = CoveFakeTransport()
    machine.result = RvSBIReturn(error: -1, value: 0)
    #expect(interface.addMemoryRegion(
      guestID: 1, guestBase: 0x20_0000, length: 0x20_0000,
      guestPhysicalBits: 48, confidentialRegions: &table,
      machine: &machine) != nil)
    #expect(table.count == 0)
    #expect(!table.containsRange(base: 0x20_0000, end: 0x40_0000))

    machine.result = RvSBIReturn(error: 0, value: 0)
    #expect(interface.addMemoryRegion(
      guestID: 1, guestBase: 0x20_0000, length: 0x20_0000,
      guestPhysicalBits: 48, confidentialRegions: &table,
      machine: &machine)?.succeeded == true)
    #expect(table.count == 1)
    #expect(table.containsRange(base: 0x20_0000, end: 0x40_0000))
    #expect(interface.addMemoryRegion(
      guestID: 1, guestBase: 0x30_0000, length: 0x10_0000,
      guestPhysicalBits: 48, confidentialRegions: &table,
      machine: &machine) == nil)
    #expect(machine.calls.count == 2)
  }
}

@Test func coveMachineSupportIsTSMEvidenceRatherThanAProcessorFeatureBit() {
  guard let domains = RvCoveActiveDomains(bitmap: 1 | 1 << 3),
    let ready = RvCoveTSMInfo(
      state: .ready, implementation: 2, version: 0,
      capabilities: [.advancedInterruptArchitecture, .singleStepPromotion],
      tvmStatePages: 0, maximumVCPUs: 16, vcpuStatePages: 0)
  else {
    Issue.record("machine evidence inputs")
    return
  }
  guard let support = RvCoveMachineSupport(
    domain: 3, activeDomains: domains, tsmInfo: ready)
  else {
    Issue.record("machine support")
    return
  }
  #expect(support.domain == 3)
  #expect(support.maximumVCPUs == 16)
  #expect(support.advertisesAIA)
  #expect(support.supportsSingleStepPromotion)
  #expect(RvCoveMachineSupport(domain: 2, activeDomains: domains, tsmInfo: ready) == nil)
  if let notReady = RvCoveTSMInfo(
    state: .loaded, implementation: 0, version: 0, capabilities: [],
    tvmStatePages: 0, maximumVCPUs: 0, vcpuStatePages: 0) {
    #expect(RvCoveMachineSupport(domain: 3, activeDomains: domains, tsmInfo: notReady) == nil)
  }
  if let noVCPUs = RvCoveTSMInfo(
    state: .ready, implementation: 2, version: 0, capabilities: [],
    tvmStatePages: 0, maximumVCPUs: 0, vcpuStatePages: 0) {
    #expect(RvCoveMachineSupport(domain: 3, activeDomains: domains, tsmInfo: noVCPUs) == nil)
  }
}
