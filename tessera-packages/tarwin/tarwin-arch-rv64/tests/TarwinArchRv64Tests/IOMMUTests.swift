import TarwinArchRv64
import Testing

private func iommuCapabilities(
  pas: UInt8 = 56,
  sv57: Bool = true,
  secondStage: Bool = true,
  msiFlat: Bool = true,
  ats: Bool = true,
  extra: UInt64 = 0
) -> UInt64 {
  var value = UInt64(0x10)
    | UInt64(1) << 9 | UInt64(1) << 10
    | UInt64(1) << 15
    | UInt64(pas) << 32
    | extra
  if sv57 { value |= UInt64(1) << 11 }
  if secondStage { value |= UInt64(1) << 17 | UInt64(1) << 18 }
  if msiFlat { value |= UInt64(1) << 22 }
  if ats { value |= UInt64(1) << 24 | UInt64(1) << 25 | UInt64(1) << 26 }
  return value
}

@Test func iommuCapabilitiesAdmitExactRv64EvidenceAndRejectMalformedFields() throws {
  let capabilities = try #require(RvIOMMUCapabilities(rawValue: iommuCapabilities()))
  #expect(capabilities.physicalAddressBits == 56)
  #expect(capabilities.interruptGeneration == .msi)
  #expect(capabilities.admitsTarwinHostDomains)
  #expect(capabilities.admitsTarwinDeviceAssignment)

  #expect(RvIOMMUCapabilities(rawValue: iommuCapabilities() | UInt64(1) << 12) == nil)
  #expect(RvIOMMUCapabilities(rawValue: iommuCapabilities() | UInt64(1) << 20) == nil)
  #expect(RvIOMMUCapabilities(rawValue: iommuCapabilities(pas: 31)) == nil)
  #expect(RvIOMMUCapabilities(rawValue: iommuCapabilities(extra: UInt64(3) << 28)) == nil)
  // Sv48 without its required Sv39 implementation bit is contradictory
  // architectural evidence, not a narrower unit.
  #expect(RvIOMMUCapabilities(rawValue: (iommuCapabilities() & ~(UInt64(1) << 9))) == nil)
  #expect(RvIOMMUCapabilities(rawValue: iommuCapabilities(sv57: false) & ~(UInt64(1) << 10)) != nil)
}

@Test func deviceDirectoryGeometryAndPointerRespectFormatDepthAndPAS() throws {
  #expect(rvIOMMUDeviceIDWidth(levels: 1, format: .base) == 7)
  #expect(rvIOMMUDeviceIDWidth(levels: 3, format: .base) == 24)
  #expect(rvIOMMUDeviceIDWidth(levels: 1, format: .extended) == 6)
  #expect(rvIOMMUDeviceIDWidth(levels: 3, format: .extended) == 24)

  let path = try #require(RvIOMMUDeviceIDPath(
    deviceID: 0x2a5f, levels: 3, format: .extended))
  #expect(path.indices[0] == 0x1f)
  #expect(path.indices[1] == 0xa9)
  #expect(path.indices[2] == 0)
  #expect(path.rootIndex == 0)
  #expect(RvIOMMUDeviceIDPath(deviceID: 1 << 24, levels: 3, format: .extended) == nil)

  let capabilities = try #require(RvIOMMUCapabilities(rawValue: iommuCapabilities()))
  let root: UInt64 = 0x8020_0000
  let encoded = try #require(rvIOMMUDeviceDirectoryPointer(
    mode: .threeLevel, physicalRoot: root, capabilities: capabilities))
  #expect(encoded & 0xf == RvIOMMUDeviceDirectoryMode.threeLevel.rawValue)
  #expect((encoded >> 10) << 12 == root)
  #expect(rvIOMMUDeviceDirectoryPointer(
    mode: .oneLevel, physicalRoot: root + 1, capabilities: capabilities) == nil)
  #expect(rvIOMMUDeviceDirectoryPointer(
    mode: .bare, physicalRoot: root, capabilities: capabilities) == nil)
  #expect(rvIOMMUDeviceDirectoryTransitionValid(from: .oneLevel, to: .twoLevel) == false)
  #expect(rvIOMMUDeviceDirectoryTransitionValid(from: .oneLevel, to: .off))
  #expect(rvIOMMUDeviceDirectoryTransitionValid(from: .off, to: .twoLevel))
}

@Test func queueGeometryAndRingPositionsModelCircularFullEmptyAndWrap() throws {
  let capabilities = try #require(RvIOMMUCapabilities(rawValue: iommuCapabilities()))
  let geometry = try #require(RvIOMMUQueueGeometry(
    log2SizeMinusOne: 3, kind: .command, physicalAddressBits: 56))
  #expect(geometry.entryCount == 16)
  #expect(geometry.byteCount == 256)
  let base = try #require(geometry.baseRegister(physical: 0x8040_0000, capabilities: capabilities))
  #expect(base & 0x1f == 3)
  #expect(((base >> 10) & ((UInt64(1) << 44) - 1)) << 12 == 0x8040_0000)

  var ring = try #require(RvIOMMURingPositions(capacity: 8))
  #expect(ring.empty)
  #expect(ring.free == 7)
  let reservation = try #require(ring.reserving(count: 7))
  #expect(reservation.firstIndex == 0)
  let uncommitted = try #require(ring.reserving(count: 1))
  #expect(uncommitted.firstIndex == 0)
  let publishedReservation = ring.publish(newTail: reservation.newTail)
  #expect(publishedReservation)
  #expect(ring.occupied == 7)
  #expect(ring.reserving(count: 1) == nil)
  let overconsumed = ring.consume(count: 8)
  #expect(!overconsumed)
  let consumed = ring.consume(count: 6)
  #expect(consumed)
  let wrapped = try #require(ring.reserving(count: 5))
  #expect(wrapped.firstIndex == 7)
  #expect(wrapped.newTail == 4)
  let invalidPublish = ring.publish(newTail: 6)
  #expect(invalidPublish == false)
  let publishedWrapped = ring.publish(newTail: wrapped.newTail)
  #expect(publishedWrapped)
  #expect(ring.occupied == 6)
}

@Test func invalidationAndFenceCommandsEncodeExactScopesAndOrdering() throws {
  let invalid = try #require(RvIOMMUCommand.iotinvalVMA(
    guestSoftContextID: 0x1234, processSoftContextID: 0x54321,
    address: 0x8020_1000, guestValid: true, processValid: true, addressValid: true))
  #expect(invalid.dword0 & 0x7f == 1)
  #expect(invalid.dword0 & (UInt64(1) << 10) != 0)
  #expect((invalid.dword0 >> 12) & 0xfffff == 0x54321)
  #expect(invalid.dword0 & (UInt64(1) << 32) != 0)
  #expect(invalid.dword0 & (UInt64(1) << 33) != 0)
  #expect((invalid.dword0 >> 44) & 0xffff == 0x1234)
  #expect(invalid.dword1 << 2 == 0x8020_1000)
  #expect(RvIOMMUCommand.iotinvalVMA(guestSoftContextID: 3) == nil)
  #expect(RvIOMMUCommand.iotinvalVMA(address: 1, addressValid: true) == nil)

  let fence = try #require(RvIOMMUCommand.iofence(
    orderReads: true, orderWrites: true, data: 0xfeed_beef,
    address: 0x9000_0004, addressValid: true))
  #expect(fence.dword0 & 0x7f == 2)
  #expect(fence.dword0 & (UInt64(1) << 10) != 0)
  #expect(fence.dword0 & (UInt64(1) << 12) != 0)
  #expect(fence.dword0 & (UInt64(1) << 13) != 0)
  #expect(UInt32(fence.dword0 >> 32) == 0xfeed_beef)
  #expect(fence.dword1 << 2 == 0x9000_0004)
  #expect(RvIOMMUCommand.iofence(address: 0x9000_0002, addressValid: true) == nil)
  #expect(RvIOMMUCommand.iofence(data: 1) == nil)
}

@Test func deviceDirectoryCommandsNeverInventAmbiguousScopes() throws {
  let all = try #require(RvIOMMUCommand.invalidateDeviceDirectory())
  #expect(all.dword0 & 0x7f == 3)
  #expect(all.dword0 & (UInt64(1) << 33) == 0)

  let device = try #require(RvIOMMUCommand.invalidateDeviceDirectory(
    deviceID: 0xab_cdef, deviceValid: true))
  #expect((device.dword0 >> 40) & 0xff_ffff == 0xab_cdef)
  #expect(RvIOMMUCommand.invalidateDeviceDirectory(deviceID: 1) == nil)
  #expect(RvIOMMUCommand.invalidateDeviceDirectory(deviceID: 1 << 24, deviceValid: true) == nil)

  let process = try #require(RvIOMMUCommand.invalidateProcessDirectory(
    deviceID: 0x123, processID: 0x45678))
  #expect(process.dword0 & 0x3ff == 3 | (UInt64(1) << 7))
  #expect((process.dword0 >> 12) & 0xfffff == 0x45678)
  #expect(RvIOMMUCommand.invalidateProcessDirectory(deviceID: 1 << 24, processID: 0) == nil)
}

@Test func msiMaskPatternRecognitionAndInterruptFilePackingAreParallelExact() {
  let mask: UInt64 = 0b1011
  let pattern: UInt64 = 0x4000
  let matched = (UInt64(0x4000) | 0b1001) << 12
  #expect(rvIOMMUMSIAddressMatches(
    guestPhysicalAddress: matched + 4095, mask: mask, pattern: pattern))
  #expect(!rvIOMMUMSIAddressMatches(
    guestPhysicalAddress: (UInt64(0x8000) | 0b1001) << 12, mask: mask, pattern: pattern))
  #expect(rvIOMMUMSIInterruptFileNumber(guestPhysicalAddress: matched, mask: mask) == 0b0101)
}

@Test func interruptCauseVectorsRoundTripOnlyArchitecturalNibbles() throws {
  let vectors = try #require(RvIOMMUInterruptCauseVectors(
    command: 1, fault: 2, performanceMonitor: 3, pageRequest: 4))
  let decoded = try #require(RvIOMMUInterruptCauseVectors(registerValue: vectors.registerValue))
  #expect(decoded == vectors)
  #expect(RvIOMMUInterruptCauseVectors(
    command: 16, fault: 0, performanceMonitor: 0, pageRequest: 0) == nil)
  #expect(RvIOMMUInterruptCauseVectors(registerValue: UInt64(1) << 16) == nil)
}

@Test func largeQueuesUseNaturalMemoryAlignmentAndFaultRecordsRoundTrip() throws {
  let capabilities = try #require(RvIOMMUCapabilities(rawValue: iommuCapabilities()))
  let geometry = try #require(RvIOMMUQueueGeometry(
    log2SizeMinusOne: 8, kind: .fault, physicalAddressBits: 56))
  #expect(geometry.byteCount == 16_384)
  #expect(geometry.baseRegister(physical: 0x8040_1000, capabilities: capabilities) == nil)
  #expect(geometry.baseRegister(physical: 0x8040_0000, capabilities: capabilities) != nil)

  let header = UInt64(259) | UInt64(0x12345) << 12 | UInt64(1) << 32
    | UInt64(6) << 34 | UInt64(0xabc) << 40
  let record = try #require(RvIOMMUFaultRecord(
    header: header, reserved: 0, iotval: 0x8000_1000, iotval2: 0x44))
  #expect(record.cause == 259)
  #expect(record.processID == 0x12345)
  #expect(record.processValid)
  #expect(record.transactionType == .translatedRead)
  #expect(record.deviceID == 0xabc)
  #expect(record.header == header)
  #expect(RvIOMMUFaultRecord(header: header, reserved: 1, iotval: 0, iotval2: 0) == nil)
}

@Test func atsPageGroupResponseEncodesOnlyArchitecturalPayloadFields() throws {
  let command = try #require(RvIOMMUCommand.atsPageGroupResponse(
    requesterID: 0x1234, processID: 0x4567, processValid: true,
    segment: 0x9a, segmentValid: true, pageRequestGroupIndex: 0x1ab,
    responseCode: 3, destinationID: 0xbabe))
  #expect(command.dword0 & 0x3ff == 4 | (UInt64(1) << 7))
  #expect((command.dword0 >> 12) & 0xfffff == 0x4567)
  #expect((command.dword0 >> 40) & 0xffff == 0x1234)
  #expect((command.dword0 >> 56) & 0xff == 0x9a)
  #expect((command.dword1 >> 32) & 0x1ff == 0x1ab)
  #expect((command.dword1 >> 44) & 0xf == 3)
  #expect(command.dword1 >> 48 == 0xbabe)
  #expect(RvIOMMUCommand.atsPageGroupResponse(
    requesterID: 0, pageRequestGroupIndex: 512, responseCode: 0,
    destinationID: 0) == nil)
  #expect(RvIOMMUCommand.atsPageGroupResponse(
    requesterID: 0, pageRequestGroupIndex: 0, responseCode: 16,
    destinationID: 0) == nil)
}

@Test func msiTableEntriesEncodeBasicAndMRIFRemappingExactly() throws {
  let capabilities = try #require(RvIOMMUCapabilities(
    rawValue: iommuCapabilities(extra: UInt64(1) << 23)))
  let basic = try #require(RvIOMMUMSITableEntry.basic(
    interruptFilePhysical: 0x2400_0000, capabilities: capabilities))
  #expect(basic.pte & 0x7 == 1 | (UInt64(3) << 1))
  #expect(basic.basicInterruptFilePhysical == 0x2400_0000)
  #expect(basic.mrifInfo == 0)
  let decodedBasic = try #require(RvIOMMUMSITableEntry(
    words: basic.words, capabilities: capabilities))
  #expect(decodedBasic == basic)

  let mrif = try #require(RvIOMMUMSITableEntry.memoryResidentInterruptFile(
    mrifPhysical: 0x9000_0200, noticePhysical: 0x2400_1000,
    noticeIdentity: 0x5a5, capabilities: capabilities))
  let identity = mrif.noticeIdentity
  #expect(identity == 0x5a5)
  let decodedMRIF = try #require(RvIOMMUMSITableEntry(
    words: mrif.words, capabilities: capabilities))
  #expect(decodedMRIF == mrif)
  var custom = basic.words
  custom.0 |= UInt64(1) << 63
  #expect(RvIOMMUMSITableEntry(words: custom, capabilities: capabilities) == nil)
  var reserved = basic.words
  reserved.0 |= 8
  #expect(RvIOMMUMSITableEntry(words: reserved, capabilities: capabilities) == nil)
  #expect(RvIOMMUMSITableEntry.basic(
    interruptFilePhysical: 0x2400_0001, capabilities: capabilities) == nil)
}
