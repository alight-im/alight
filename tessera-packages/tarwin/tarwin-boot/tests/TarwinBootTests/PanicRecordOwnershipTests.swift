import TarwinBoot
import Testing

private struct PanicRecordFixture {
  var info: BootInfo
  var block: [UInt8]
  var map: [UInt8]
  let blockAddress: UInt64
  let mapAddress: UInt64
  let panicIndex: Int?
}

private func panicRecordFixture(
  includePanic: Bool = true, extraUnusableDescriptors: Int = 0
) -> PanicRecordFixture {
  var regions = [
    PhysicalRegion(base: 0x10000, length: 0x1000, kind: 8, attributes: 0),
    PhysicalRegion(base: 0x12000, length: 0x1000, kind: 8, attributes: 0),
    PhysicalRegion(base: 0x20000, length: 0x100, kind: 7, attributes: 0),
    PhysicalRegion(base: 0x30000, length: 0x1000, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x40000, length: 0x1000, kind: 1, attributes: 0),
  ]
  if includePanic {
    regions.append(PhysicalRegion(base: 0x50000, length: 0x1800, kind: 9, attributes: 0x10))
  }
  regions.append(PhysicalRegion(base: 0x60000, length: 0x1000, kind: 0, attributes: 0))
  for index in 0..<extraUnusableDescriptors {
    regions.append(
      PhysicalRegion(
        base: 0x70000 + UInt64(index) * 0x1000, length: 0x1000, kind: 10, attributes: 0))
  }
  regions.sort { $0.base < $1.base }
  // The kind-8 handoff allocation backing the serialized map is larger than
  // the stream itself, exactly as firmware page allocations are. It must at
  // least cover every descriptor this fixture appends, while remaining below
  // the boot-set extent at 0x20000 for the scale fixtures used here.
  let serializedMapBytes = UInt64(regions.count) * 32
  let mapBackingLength = max(0x1000, (serializedMapBytes + 0xfff) & ~0xfff)
  regions[1] = PhysicalRegion(base: 0x12000, length: mapBackingLength, kind: 8, attributes: 0)

  var info = emptyBootInfo()
  info.year = 26
  info.month = 11
  info.week = 1
  info.mapAddress = 0x12000
  info.mapCount = UInt64(regions.count)
  info.deviceTree = 0x40000
  info.bootSet = 0x20000
  info.bootSetSize = 0x100
  info.kernelVirtual = 0xffff_8000_0000_4000
  info.kernelPhysical = 0x30000
  info.slot = 1
  info.security = 1
  info.entropy0 = 0x9e37_79b9_7f4a_7c15
  info.panicRecord = includePanic ? 0x50000 : 0

  var map: [UInt8] = []
  for region in regions {
    for offset in 0..<32 { map.append(regionByte(region, offset: UInt64(offset))) }
  }
  return PanicRecordFixture(
    info: info,
    block: (0..<4096).map { bootInfoByte(info, offset: UInt64($0)) },
    map: map,
    blockAddress: 0x10000,
    mapAddress: 0x12000,
    panicIndex: includePanic ? regions.firstIndex { $0.kind == 9 } : nil)
}

private func admitPanicFixture(
  _ fixture: PanicRecordFixture, into composition: inout EarlyBootComposition
) -> EarlyBootCompositionFailure? {
  let trainHistory = [TarwinTrainVersion.current]
  return trainHistory.withUnsafeBufferPointer { history in
    fixture.block.withUnsafeBytes { block in
      fixture.map.withUnsafeBytes { map in
        if case .failure(let failure) = composition.admitHandoff(
          block: block, at: fixture.blockAddress,
          map: map, at: fixture.mapAddress,
          currentTrain: .current, trainHistory: history)
        { return failure }
        return nil
      }
    }
  }
}

private func admitPanicRecord(
  _ fixture: PanicRecordFixture, into composition: inout EarlyBootComposition,
  mapByteCount: Int? = nil, mapAddress: UInt64? = nil
) -> Result<PanicRecordExtent?, EarlyBootCompositionFailure> {
  fixture.map.withUnsafeBytes { map in
    let bytes = UnsafeRawBufferPointer(
      start: map.baseAddress, count: mapByteCount ?? map.count)
    return composition.admitPanicRecord(map: bytes, at: mapAddress ?? fixture.mapAddress)
  }
}

private func writeMapWord(_ map: inout [UInt8], entry: Int, wordOffset: Int, value: UInt64) {
  let base = entry * 32 + wordOffset
  for byte in 0..<8 {
    map[base + byte] = UInt8((value >> UInt64(byte * 8)) & 0xff)
  }
}

@Test func positivePanicRecordAdmissionBindsTheExactOwningExtent() {
  let fixture = panicRecordFixture()
  var composition = EarlyBootComposition()
  #expect(admitPanicFixture(fixture, into: &composition) == nil)

  let result = admitPanicRecord(fixture, into: &composition)
  guard case .success(let extent?) = result else {
    Issue.record("panic-record admission did not produce the positive extent")
    return
  }
  #expect(extent.base == 0x50000)
  #expect(extent.length == 0x1800)
  #expect(extent.attributes == 0x10)
  #expect(extent.end == 0x51800)
  #expect(extent.contains(0x50000))
  #expect(extent.contains(0x517ff))
  #expect(!extent.contains(0x51800))
  #expect(composition.panicRecordEvidenceAdmitted)
  #expect(composition.panicRecordExtent == extent)
}

@Test func positivePanicRecordAdmissionIsExactOnce() {
  let fixture = panicRecordFixture()
  var composition = EarlyBootComposition()
  #expect(admitPanicFixture(fixture, into: &composition) == nil)
  #expect(admitPanicRecord(fixture, into: &composition) != .failure(.panicRecordAlreadyAdmitted))

  #expect(admitPanicRecord(fixture, into: &composition) == .failure(.panicRecordAlreadyAdmitted))
  #expect(composition.panicRecordExtent?.base == 0x50000)
}

@Test func absentPanicRecordIsAPositiveNegativeAnswerAndExactOnce() {
  let fixture = panicRecordFixture(includePanic: false)
  var composition = EarlyBootComposition()
  #expect(admitPanicFixture(fixture, into: &composition) == nil)

  #expect(admitPanicRecord(fixture, into: &composition) == .success(nil))
  #expect(composition.panicRecordEvidenceAdmitted)
  #expect(composition.panicRecordExtent == nil)
  #expect(admitPanicRecord(fixture, into: &composition) == .failure(.panicRecordAlreadyAdmitted))
}

@Test func panicRecordAdmissionRequiresTheAdmittedMapAddressBeforeConsuming() {
  let fixture = panicRecordFixture()
  var composition = EarlyBootComposition()
  #expect(admitPanicFixture(fixture, into: &composition) == nil)

  #expect(
    admitPanicRecord(fixture, into: &composition, mapAddress: fixture.mapAddress + 32)
      == .failure(
        .memoryMapAddressMismatch(admitted: fixture.mapAddress, presented: fixture.mapAddress + 32)))
  #expect(!composition.panicRecordEvidenceAdmitted)
  #expect(admitPanicRecord(fixture, into: &composition) != .failure(.panicRecordAlreadyAdmitted))
  #expect(composition.panicRecordEvidenceAdmitted)
}

@Test func panicRecordAdmissionRequiresTheHandoff() {
  var composition = EarlyBootComposition()
  let fixture = panicRecordFixture()
  #expect(
    admitPanicRecord(fixture, into: &composition) == .failure(.ordering(.handoffNotAdmitted)))
  #expect(!composition.panicRecordEvidenceAdmitted)
}

@Test func missingOwningDescriptorIsMutationEvidenceAndConsumesNothing() {
  var fixture = panicRecordFixture()
  var composition = EarlyBootComposition()
  #expect(admitPanicFixture(fixture, into: &composition) == nil)
  guard let panicIndex = fixture.panicIndex else {
    Issue.record("fixture lost its panic-record descriptor")
    return
  }

  writeMapWord(&fixture.map, entry: panicIndex, wordOffset: 16, value: 1)
  #expect(
    admitPanicRecord(fixture, into: &composition)
      == .failure(.panicRecordOwnership(.panicRecordRegionAbsent(base: 0x50000))))
  #expect(!composition.panicRecordEvidenceAdmitted)

  writeMapWord(&fixture.map, entry: panicIndex, wordOffset: 16, value: 9 | (UInt64(0x10) << 32))
  #expect(admitPanicRecord(fixture, into: &composition) != .failure(.panicRecordAlreadyAdmitted))
  #expect(composition.panicRecordEvidenceAdmitted)
}

@Test func malformedTrailingMapMutationIsNotHiddenByAnEarlierMatch() {
  var fixture = panicRecordFixture()
  var composition = EarlyBootComposition()
  #expect(admitPanicFixture(fixture, into: &composition) == nil)
  let trailingIndex = fixture.map.count / 32 - 1
  writeMapWord(&fixture.map, entry: trailingIndex, wordOffset: 24, value: 1)

  #expect(
    admitPanicRecord(fixture, into: &composition)
      == .failure(.panicRecordOwnership(.malformedMemoryMap(entryIndex: trailingIndex))))
  #expect(!composition.panicRecordEvidenceAdmitted)
}

@Test func truncatedPinnedMapBytesAreSubstitutionEvidenceAndConsumeNothing() {
  let fixture = panicRecordFixture()
  var composition = EarlyBootComposition()
  #expect(admitPanicFixture(fixture, into: &composition) == nil)
  let provided = fixture.map.count - 32

  #expect(
    admitPanicRecord(fixture, into: &composition, mapByteCount: provided)
      == .failure(
        .panicRecordOwnership(
          .memoryMapTruncated(
            requiredBytes: UInt64(fixture.map.count), providedBytes: UInt64(provided)))))
  #expect(!composition.panicRecordEvidenceAdmitted)
}

@Test func interiorOwningBaseIsNotRecordEvidence() {
  var fixture = panicRecordFixture()
  var composition = EarlyBootComposition()
  #expect(admitPanicFixture(fixture, into: &composition) == nil)
  guard let panicIndex = fixture.panicIndex else {
    Issue.record("fixture lost its panic-record descriptor")
    return
  }

  writeMapWord(&fixture.map, entry: panicIndex, wordOffset: 0, value: 0x50008)
  #expect(
    admitPanicRecord(fixture, into: &composition)
      == .failure(.panicRecordOwnership(.panicRecordRegionAbsent(base: 0x50000))))
  #expect(!composition.panicRecordEvidenceAdmitted)
}

@Test func panicRecordAdmissionWalksLargeImmutableMapsInOnePass() {
  let fixture = panicRecordFixture(extraUnusableDescriptors: 1024)
  var composition = EarlyBootComposition()
  #expect(admitPanicFixture(fixture, into: &composition) == nil)

  let result = admitPanicRecord(fixture, into: &composition)
  guard case .success(let extent?) = result else {
    Issue.record("large-map panic-record admission did not produce the positive extent")
    return
  }
  #expect(extent.base == 0x50000)
  #expect(extent.length == 0x1800)
  #expect(composition.panicRecordExtent == extent)
}
