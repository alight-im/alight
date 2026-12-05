import TarwinBoot
import Testing

private struct HandoffFixture {
  var info: BootInfo
  var block: [UInt8]
  var map: [UInt8]
  var blockAddress: UInt64
  var mapAddress: UInt64
}

private func splitHandoffRegions(bootSetSecondLength: UInt64 = 0x1000) -> [PhysicalRegion] {
  [
    PhysicalRegion(base: 0x10000, length: 0x800, kind: 8, attributes: 0),
    PhysicalRegion(base: 0x10800, length: 0x800, kind: 8, attributes: 0),
    PhysicalRegion(base: 0x12000, length: 0x40, kind: 8, attributes: 0),
    PhysicalRegion(base: 0x12040, length: 0x200, kind: 8, attributes: 0),
    PhysicalRegion(base: 0x20000, length: 0x1000, kind: 7, attributes: 0),
    PhysicalRegion(base: 0x21000, length: bootSetSecondLength, kind: 7, attributes: 0),
    PhysicalRegion(base: 0x30000, length: 0x800, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x30800, length: 0x800, kind: 5, attributes: 0),
    PhysicalRegion(base: 0x40000, length: 0x800, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x40800, length: 0x800, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x50000, length: 0x1000, kind: 1, attributes: 0),
  ]
}

private func serializedHandoffMap(_ regions: [PhysicalRegion]) -> [UInt8] {
  var bytes: [UInt8] = []
  bytes.reserveCapacity(regions.count * 32)
  for region in regions {
    for offset in 0..<32 { bytes.append(regionByte(region, offset: UInt64(offset))) }
  }
  return bytes
}

private func handoffFixture(
  regions: [PhysicalRegion], configure: (inout BootInfo) -> Void = { _ in }
) -> HandoffFixture {
  var info = emptyBootInfo()
  info.year = 26
  info.month = 11
  info.week = 1
  info.mapAddress = 0x12000
  info.mapCount = UInt64(regions.count)
  info.deviceTree = 0x50000
  info.bootSet = 0x20000
  info.bootSetSize = 0x1800
  info.logAddress = 0x30000
  info.logSize = 0x1000
  info.kernelVirtual = 0xffff_8000_0000_4000
  info.kernelPhysical = 0x40000
  info.slot = 1
  info.security = 1
  configure(&info)
  let block = (0..<4096).map { bootInfoByte(info, offset: UInt64($0)) }
  return HandoffFixture(
    info: info, block: block, map: serializedHandoffMap(regions),
    blockAddress: 0x10000, mapAddress: info.mapAddress)
}

private func admitFixture(
  _ fixture: HandoffFixture
) -> Result<BootInfo, HandoffAdmissionFailure> {
  fixture.block.withUnsafeBytes { block in
    fixture.map.withUnsafeBytes { map in
      admitHandoffOwnership(block: block, at: fixture.blockAddress, map: map, at: fixture.mapAddress)
    }
  }
}

private func admissionFailure(_ fixture: HandoffFixture) -> HandoffAdmissionFailure? {
  if case .failure(let failure) = admitFixture(fixture) { return failure }
  return nil
}

@Test func handoffOwnershipCoverageMayBeSplitAtMemoryMapBoundaries() {
  let fixture = handoffFixture(regions: splitHandoffRegions())
  let admitted = fixture.block.withUnsafeBytes { block in
    fixture.map.withUnsafeBytes { map in
      readHandoff(block: block, at: fixture.blockAddress, map: map, at: fixture.mapAddress)
    }
  }
  #expect(admitted?.bootSetSize == fixture.info.bootSetSize)
}

@Test func splitCoverageMissingOneByteNamesTheUncoveredBootSet() {
  let fixture = handoffFixture(regions: splitHandoffRegions(bootSetSecondLength: 0x7ff))
  #expect(admissionFailure(fixture) == .uncoveredBootSet)
}

@Test func malformedReservedHandoffByteNamesItsExactOffset() {
  var fixture = handoffFixture(regions: splitHandoffRegions())
  fixture.block[223] = 1
  #expect(admissionFailure(fixture) == .malformedBootInformation(byteOffset: 223))
}

@Test func producerOutsideTheApprovedTrainWindowIsNamedExactly() throws {
  let fixture = handoffFixture(regions: splitHandoffRegions()) { info in
    info.year = 25
    info.month = 12
    info.week = 5
  }
  let current = try #require(TarwinTrainVersion(year: 26, month: 11, week: 1))
  let history = [current]
  let failure: HandoffAdmissionFailure? = fixture.block.withUnsafeBytes { block in
    fixture.map.withUnsafeBytes { map in
      history.withUnsafeBufferPointer { trains in
        if case .failure(let failure) = admitHandoff(
          block: block, at: fixture.blockAddress, map: map, at: fixture.mapAddress,
          currentTrain: current, trainHistory: trains)
        { return failure }
        return nil
      }
    }
  }
  #expect(failure == .producerTrainOutsideWindow)
}

@Test func overlappingBlockAndMapExtentsAreNamedExactly() {
  let fixture = handoffFixture(regions: splitHandoffRegions()) { info in
    info.mapAddress = 0x10800
  }
  #expect(admissionFailure(fixture) == .bootInformationOverlapsMemoryMap)
}

@Test func firmwareTableAlignmentIsStructuralEvidence() {
  let fixture = handoffFixture(regions: splitHandoffRegions()) { info in
    info.deviceTree += 1
  }
  #expect(admissionFailure(fixture) == .malformedFirmwareTable)
}

@Test func firmwareTableStructuralPrefixNeedsCompleteReadableBacking() {
  let truncated = handoffFixture(regions: splitHandoffRegions()) { info in
    info.deviceTree = 0x50ff8
  }
  #expect(admissionFailure(truncated) == .uncoveredFirmwareTable)

  var unusable = splitHandoffRegions()
  unusable[10] = PhysicalRegion(base: 0x50000, length: 0x1000, kind: 10, attributes: 0)
  #expect(admissionFailure(handoffFixture(regions: unusable)) == .uncoveredFirmwareTable)

  var runtimeCode = splitHandoffRegions()
  runtimeCode[10] = PhysicalRegion(base: 0x50000, length: 0x1000, kind: 2, attributes: 0)
  #expect(admissionFailure(handoffFixture(regions: runtimeCode)) == .uncoveredFirmwareTable)

  var readProtected = splitHandoffRegions()
  readProtected[10] = PhysicalRegion(base: 0x50000, length: 0x1000, kind: 3, attributes: 0x2000)
  #expect(admissionFailure(handoffFixture(regions: readProtected)) == .uncoveredFirmwareTable)

  var runtimeData = splitHandoffRegions()
  runtimeData[10] = PhysicalRegion(base: 0x50000, length: 0x1000, kind: 3, attributes: 0)
  #expect(admissionFailure(handoffFixture(regions: runtimeData)) == nil)
}

@Test func firmwareTableBackingMayBeSplitAtMemoryMapBoundaries() {
  var regions = splitHandoffRegions()
  regions.remove(at: 10)
  regions.append(PhysicalRegion(base: 0x50000, length: 0x20, kind: 1, attributes: 0))
  regions.append(PhysicalRegion(base: 0x50020, length: 0x20, kind: 4, attributes: 0))
  #expect(admissionFailure(handoffFixture(regions: regions)) == nil)
}

@Test func firmwareTableInUsableMemoryIsExactEvidence() {
  var regions = splitHandoffRegions()
  regions[10] = PhysicalRegion(base: 0x50000, length: 0x1000, kind: 0, attributes: 0)
  #expect(admissionFailure(handoffFixture(regions: regions)) == .firmwareTableInUsableMemory)
}

@Test func firmwareTableAndEventLogObjectsCannotOverlap() {
  let fixture = handoffFixture(regions: splitHandoffRegions()) { info in
    info.deviceTree = 0x30008
  }
  #expect(admissionFailure(fixture) == .overlappingHandoffExtents)
}

@Test func panicRecordNamesTheExactRegionBase() {
  var regions = splitHandoffRegions()
  regions.append(PhysicalRegion(base: 0x60000, length: 0x1000, kind: 9, attributes: 0))
  let valid = handoffFixture(regions: regions) { info in
    info.panicRecord = 0x60000
  }
  #expect(admissionFailure(valid) == nil)

  let interior = handoffFixture(regions: regions) { info in
    info.panicRecord = 0x60008
  }
  #expect(admissionFailure(interior) == .uncoveredPanicRecord)
}

@Test func theWholePanicRecordExtentCannotOverlapAnotherObject() {
  var regions = splitHandoffRegions()
  regions.append(PhysicalRegion(base: 0x60000, length: 0x1000, kind: 9, attributes: 0))
  let fixture = handoffFixture(regions: regions) { info in
    info.panicRecord = 0x60000
    info.framebuffer = 0x60008
    info.width = 2
    info.height = 2
    info.stride = 2
    info.format = 0
  }
  #expect(admissionFailure(fixture) == .overlappingHandoffExtents)
}

@Test func malformedFramebufferDescriptionIsExactEvidence() {
  let fixture = handoffFixture(regions: splitHandoffRegions()) { info in
    info.width = 2
  }
  #expect(admissionFailure(fixture) == .malformedFramebuffer)
}

@Test func byteLevelAdmissionLeavesDeepOwnershipEvidenceToItsCheckedForm() {
  let fixture = handoffFixture(regions: splitHandoffRegions()) { info in
    info.width = 2
  }
  let admitted = fixture.block.withUnsafeBytes { block in
    fixture.map.withUnsafeBytes { map in
      readHandoff(block: block, at: fixture.blockAddress, map: map, at: fixture.mapAddress)
    }
  }
  #expect(admitted != nil && admissionFailure(fixture) == .malformedFramebuffer)
}

@Test func framebufferInUsableMemoryIsExactEvidence() {
  var regions = splitHandoffRegions()
  regions.append(PhysicalRegion(base: 0x60000, length: 0x1000, kind: 0, attributes: 0))
  let fixture = handoffFixture(regions: regions) { info in
    info.framebuffer = 0x60000
    info.width = 2
    info.height = 2
    info.stride = 2
    info.format = 0
  }
  #expect(admissionFailure(fixture) == .framebufferInUsableMemory)
}
