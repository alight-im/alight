import Testing

@testable import TarwinArchAarch64

private final class RecordBytes: ArmStatisticalProfilingRecordByteSource {
  var bytes: [UInt8]
  var reads = 0

  init(_ bytes: [UInt8]) { self.bytes = bytes }

  func byte(at offset: UInt64) -> UInt8? {
    guard let index = Int(exactly: offset), index < bytes.count else { return nil }
    reads += 1
    return bytes[index]
  }
}

private func appendPayload(_ value: UInt64, bytes: Int, to stream: inout [UInt8]) {
  var index = 0
  while index < bytes {
    stream.append(UInt8(truncatingIfNeeded: value >> (index * 8)))
    index += 1
  }
}

private func makePacket(
  _ kind: ArmStatisticalProfilingPacketKind,
  header: UInt8,
  payload: UInt64 = 0,
  payloadBytes: Int
) -> [UInt8] {
  var stream = [header]
  appendPayload(payload, bytes: payloadBytes, to: &stream)
  return stream
}

@Suite("Arm statistical-profiling record decoding")
struct StatisticalProfilingRecordTests {
  @Test("packet framing decodes the architectural classes in order")
  func packetFramingDecodesArchitecturalClasses() {
    var bytes: [UInt8] = []
    bytes += makePacket(.timestamp, header: 0x71, payload: 0x0102_0304_0506_0708, payloadBytes: 8)
    bytes += makePacket(.events, header: 0x52, payload: 0x0001_0000_0000_0085, payloadBytes: 2)
    bytes += makePacket(.context, header: 0x65, payload: 0x4433_2211, payloadBytes: 4)
    bytes += makePacket(.operationType, header: 0x4a, payload: 0x0b, payloadBytes: 1)
    bytes += makePacket(.address, header: 0xb0, payload: 0xc012_3456_789a_bcde, payloadBytes: 8)
    bytes += makePacket(.counter, header: 0x99, payload: 0x1234, payloadBytes: 2)
    bytes += makePacket(.dataSource, header: 0x43, payload: 0x5a, payloadBytes: 1)
    bytes.append(1)

    let source = RecordBytes(bytes)
    var cursor = ArmStatisticalProfilingRecordCursor(
      source: source, length: UInt64(bytes.count), bufferAddress: 0x1000)

    let timestamp = cursor.nextPacket()
    #expect(timestamp.packet?.kind == .timestamp)
    #expect(timestamp.packet?.payload == 0x0102_0304_0506_0708)
    #expect(timestamp.packet?.byteCount == 9)

    let events = cursor.nextPacket()
    #expect(events.packet?.kind == .events)
    #expect(events.packet?.index == 0)
    #expect(events.packet?.payload == 0x85)
    #expect(events.packet?.byteCount == 3)

    let context = cursor.nextPacket()
    #expect(context.packet?.kind == .context)
    #expect(context.packet?.index == 1)
    #expect(context.packet?.payload == 0x4433_2211)
    #expect(context.packet?.byteCount == 5)
    if let contextPacket = context.packet {
      let contextEvidence = ArmStatisticalProfilingContext(packet: contextPacket)
      #expect(contextEvidence.exceptionLevel == 2)
      #expect(contextEvidence.value == 0x4433_2211)
    }

    let operation = cursor.nextPacket()
    #expect(operation.packet?.kind == .operationType)
    #expect(operation.packet?.index == 2)
    #expect(operation.packet?.byteCount == 2)

    let address = cursor.nextPacket()
    #expect(address.packet?.kind == .address)
    #expect(address.packet?.index == 0)
    #expect(address.packet?.byteCount == 9)

    let counter = cursor.nextPacket()
    #expect(counter.packet?.kind == .counter)
    #expect(counter.packet?.index == 1)
    #expect(counter.packet?.payload == 0x1234)
    #expect(counter.packet?.byteCount == 3)

    let dataSource = cursor.nextPacket()
    #expect(dataSource.packet?.kind == .dataSource)
    #expect(dataSource.packet?.payload == 0x5a)

    let end = cursor.nextPacket()
    #expect(end.packet?.kind == .end)
    #expect(end.packet.map(armStatisticalProfilingPacketEndsRecord) == true)
    #expect(cursor.offset == UInt64(bytes.count))
    #expect(cursor.nextPacket().status == .incomplete)
  }

  @Test("truncated packets are retained and unknown headers do not resynchronize")
  func malformedAndIncompleteInputBehavior() {
    var timestamp = makePacket(.timestamp, header: 0x71, payload: 0x1122_3344_5566_7788, payloadBytes: 8)
    timestamp.removeLast()
    var cursor = ArmStatisticalProfilingRecordCursor(
      source: RecordBytes(timestamp), length: UInt64(timestamp.count), bufferAddress: 0)
    #expect(cursor.nextPacket().status == .incomplete)
    #expect(cursor.offset == 0)

    var malformed = ArmStatisticalProfilingRecordCursor(
      source: RecordBytes([0xff, 1]), length: 2, bufferAddress: 0)
    #expect(malformed.nextPacket().status == .malformed)
    #expect(malformed.offset == 0)

    var loneExtended = ArmStatisticalProfilingRecordCursor(
      source: RecordBytes([0x20]), length: 1, bufferAddress: 0)
    #expect(loneExtended.nextPacket().status == .malformed)
  }

  @Test("extended headers preserve indices beyond the short three-bit space")
  func extendedAddressIndex() {
    var bytes: [UInt8] = [0x21, 0xb1]
    appendPayload(0x8899_aabb_ccdd_eeff, bytes: 8, to: &bytes)
    var cursor = ArmStatisticalProfilingRecordCursor(
      source: RecordBytes(bytes), length: UInt64(bytes.count), bufferAddress: 0)
    let decoded = cursor.nextPacket()
    #expect(decoded.status == .packet)
    #expect(decoded.packet?.kind == .address)
    #expect(decoded.packet?.index == 9)
    #expect(decoded.packet?.extendedHeader == true)
    #expect(decoded.packet?.byteCount == 10)
    if let packet = decoded.packet {
      #expect(ArmStatisticalProfilingAddress(packet: packet).kind == .unknown)
    }
    #expect(cursor.offset == UInt64(bytes.count))
  }

  @Test("alignment packets use the original profiling-buffer address")
  func alignmentUsesOriginalBufferAddress() {
    var bytes: [UInt8] = [0x23, 0]
    while bytes.count < 20 { bytes.append(0) }

    var original = ArmStatisticalProfilingRecordCursor(
      source: RecordBytes(bytes), length: UInt64(bytes.count), bufferAddress: 0x1003)
    let packetAtOriginalAddress = original.nextPacket().packet
    #expect(packetAtOriginalAddress?.kind == .pad)
    #expect(packetAtOriginalAddress?.payload == 0)
    #expect(packetAtOriginalAddress?.byteCount == 13)
    #expect(original.offset == 13)

    var copiedAssumption = ArmStatisticalProfilingRecordCursor(
      source: RecordBytes(bytes), length: UInt64(bytes.count), bufferAddress: 0x1000)
    #expect(copiedAssumption.nextPacket().packet?.byteCount == 16)
  }

  @Test("address packets decode addresses and architectural metadata")
  func addressSemantics() throws {
    let instructionPayload = UInt64(0x0012_3456_789a_bcde) | (UInt64(1) << 63) | (UInt64(2) << 61)
    var instructionBytes = makePacket(
      .address, header: 0xb0, payload: instructionPayload, payloadBytes: 8)
    var cursor = ArmStatisticalProfilingRecordCursor(
      source: RecordBytes(instructionBytes), length: UInt64(instructionBytes.count), bufferAddress: 0)
    let decoded = cursor.nextPacket()
    let packet = try #require(decoded.packet)
    let instruction = ArmStatisticalProfilingAddress(packet: packet)
    #expect(instruction.kind == .instruction)
    #expect(instruction.address == 0x0012_3456_789a_bcde)
    #expect(instruction.nonSecure == true)
    #expect(instruction.exceptionLevel == 2)

    let physicalPayload = UInt64(0x0000_00ab_cdef_0000) | (UInt64(1) << 63) | (UInt64(1) << 62) | (UInt64(5) << 56)
    var physicalBytes = makePacket(
      .address, header: 0xb3, payload: physicalPayload, payloadBytes: 8)
    var physicalCursor = ArmStatisticalProfilingRecordCursor(
      source: RecordBytes(physicalBytes), length: UInt64(physicalBytes.count), bufferAddress: 0)
    let physicalPacket = try #require(physicalCursor.nextPacket().packet)
    let physical = ArmStatisticalProfilingAddress(packet: physicalPacket)
    #expect(physical.kind == .dataPhysical)
    #expect(physical.address == 0x0000_00ab_cdef_0000)
    #expect(physical.nonSecure == true)
    #expect(physical.cacheableHome == true)
    #expect(physical.pageAttributes == 5)

    let previousPayload = UInt64(0x0000_0000_0000_8200) | (UInt64(1) << 61)
    let previousBytes = makePacket(
      .address, header: 0xb4, payload: previousPayload, payloadBytes: 8)
    var previousCursor = ArmStatisticalProfilingRecordCursor(
      source: RecordBytes(previousBytes), length: UInt64(previousBytes.count), bufferAddress: 0)
    let previousPacket = try #require(previousCursor.nextPacket().packet)
    let previous = ArmStatisticalProfilingAddress(packet: previousPacket)
    #expect(previous.kind == .previousBranchTarget)
    #expect(previous.address == 0x8200)
    #expect(previous.exceptionLevel == 1)
    #expect(previous.nonSecure == false)
  }

  @Test("counter and event packets preserve raw evidence while exposing architectural meanings")
  func counterAndEventSemantics() throws {
    var counterBytes = makePacket(.counter, header: 0x9a, payload: 0xabcd, payloadBytes: 2)
    var counterCursor = ArmStatisticalProfilingRecordCursor(
      source: RecordBytes(counterBytes), length: UInt64(counterBytes.count), bufferAddress: 0)
    let counterPacket = try #require(counterCursor.nextPacket().packet)
    let latency = ArmStatisticalProfilingLatency(packet: counterPacket)
    #expect(latency.kind == .translation)
    #expect(latency.value == 0xabcd)
    #expect(latency.rawPayload == 0xabcd)

    let eventPayload = ArmStatisticalProfilingEvents.retired.rawValue
      | ArmStatisticalProfilingEvents.mispredicted.rawValue
      | ArmStatisticalProfilingEvents.level2DataMiss.rawValue
      | (UInt64(1) << 40)
    var eventBytes = makePacket(.events, header: 0x72, payload: eventPayload, payloadBytes: 8)
    var eventCursor = ArmStatisticalProfilingRecordCursor(
      source: RecordBytes(eventBytes), length: UInt64(eventBytes.count), bufferAddress: 0)
    let eventPacket = try #require(eventCursor.nextPacket().packet)
    let events = ArmStatisticalProfilingEvents(rawValue: eventPacket.payload)
    #expect(events.contains(.retired))
    #expect(events.contains(.mispredicted))
    #expect(events.contains(.level2DataMiss))
    #expect(events.implementationDefinedBits == UInt64(1) << 40)
  }

  @Test("operation packets classify branches, memory operations and vector operations")
  func operationSemantics() throws {
    func operation(index: UInt8, payload: UInt64) throws -> ArmStatisticalProfilingOperation {
      let bytes = makePacket(.operationType, header: 0x48 | index, payload: payload, payloadBytes: 1)
      var cursor = ArmStatisticalProfilingRecordCursor(
        source: RecordBytes(bytes), length: UInt64(bytes.count), bufferAddress: 0)
      let packet = try #require(cursor.nextPacket().packet)
      return ArmStatisticalProfilingOperation(packet: packet)
    }

    let branch = try operation(index: 2, payload: 0x0b)
    #expect(branch.operationClass == .branchOrExceptionReturn)
    #expect(branch.isConditional == true)
    #expect(branch.isIndirectBranch == true)
    #expect(branch.callReturnKind == .branchWithLink)
    #expect(branch.isStore == nil)

    let gcs = try operation(index: 1, payload: 0x41)
    #expect(gcs.operationClass == .loadStoreAtomic)
    #expect(gcs.subclass == .guardedControlStack)
    #expect(gcs.isStore == true)
    #expect(gcs.isGuardedControlStackCommon == false)
    #expect(gcs.isAtomic == nil)

    let memorySet = try operation(index: 1, payload: 0x25)
    #expect(memorySet.subclass == .memorySet)

    let vectorLoad = try operation(index: 1, payload: 0x98)
    #expect(vectorLoad.subclass == .sveOrSMERegister)
    #expect(vectorLoad.effectiveVectorLength == 64)
    #expect(vectorLoad.isScatterGather == true)
    #expect(vectorLoad.isPredicated == false)

    let sveOther = try operation(index: 0, payload: 0x18)
    #expect(sveOther.operationClass == .other)
    #expect(sveOther.subclass == .sveOther)
    #expect(sveOther.effectiveVectorLength == 64)

    let smeOther = try operation(index: 0, payload: 0x88)
    #expect(smeOther.subclass == .smeOther)
    #expect(smeOther.effectiveTileSize == 128)
    #expect(smeOther.isFloatingPoint == false)
  }

  @Test("record scans commit only complete END-terminated evidence")
  func recordScanningBehavior() {
    var bytes: [UInt8] = [0, 0]
    bytes += makePacket(.timestamp, header: 0x71, payload: 0x0102_0304_0506_0708, payloadBytes: 8)
    bytes += makePacket(.counter, header: 0x98, payload: 7, payloadBytes: 2)
    bytes.append(1)
    bytes += makePacket(.events, header: 0x42, payload: 2, payloadBytes: 1)
    bytes.append(1)

    var cursor = ArmStatisticalProfilingRecordCursor(
      source: RecordBytes(bytes), length: UInt64(bytes.count), bufferAddress: 0)
    let first = cursor.nextRecord()
    #expect(first.status == .record)
    #expect(first.recordRange == 2..<15)
    #expect(first.packetCount == 3)
    #expect(cursor.offset == 15)

    let second = cursor.nextRecord()
    #expect(second.status == .record)
    #expect(second.recordRange == 15..<18)
    #expect(second.packetCount == 2)
    #expect(cursor.offset == UInt64(bytes.count))

    var truncatedBytes = makePacket(
      .timestamp, header: 0x71, payload: 0x0102_0304_0506_0708, payloadBytes: 8)
    var truncated = ArmStatisticalProfilingRecordCursor(
      source: RecordBytes(truncatedBytes), length: UInt64(truncatedBytes.count), bufferAddress: 0)
    let incomplete = truncated.nextRecord()
    #expect(incomplete.status == .incomplete)
    #expect(incomplete.failingOffset == UInt64(truncatedBytes.count))
    #expect(truncated.offset == 0)

    var malformed = ArmStatisticalProfilingRecordCursor(
      source: RecordBytes([0xff, 1]), length: 2, bufferAddress: 0)
    let bad = malformed.nextRecord()
    #expect(bad.status == .malformed)
    #expect(bad.failingOffset == 0)
    #expect(malformed.offset == 0)
  }

  @Test("record evidence aggregates unique repeated and unknown packet facts without copying")
  func recordEvidenceAggregationBehavior() throws {
    var bytes: [UInt8] = [0, 0]
    bytes += makePacket(.timestamp, header: 0x71, payload: 0x0102_0304_0506_0708, payloadBytes: 8)
    bytes.append(0)
    bytes += makePacket(.events, header: 0x42, payload: ArmStatisticalProfilingEvents.retired.rawValue, payloadBytes: 1)
    bytes += makePacket(.context, header: 0x65, payload: 0x4433_2211, payloadBytes: 4)
    bytes += makePacket(.operationType, header: 0x4a, payload: 0x0b, payloadBytes: 1)
    bytes += makePacket(.address, header: 0xb0, payload: 0x1234_5678, payloadBytes: 8)
    bytes += makePacket(.counter, header: 0x98, payload: 5, payloadBytes: 2)
    bytes += makePacket(.dataSource, header: 0x43, payload: 0x5a, payloadBytes: 1)
    bytes.append(1)

    var cursor = ArmStatisticalProfilingRecordCursor(
      source: RecordBytes(bytes), length: UInt64(bytes.count), bufferAddress: 0)
    let scan = cursor.nextRecordEvidence()
    #expect(scan.status == .record)
    #expect(scan.recordRange == 2..<36)
    #expect(scan.packetCount == 9)
    let evidence = try #require(scan.evidence)
    #expect(evidence.packetCount == 9)
    #expect(evidence.paddingPackets == 1)
    #expect(evidence.timestamp.uniqueValue == 0x0102_0304_0506_0708)
    #expect(evidence.events.uniqueValue?.contains(.retired) == true)
    #expect(evidence.contextEL2.uniqueValue?.value == 0x4433_2211)
    #expect(evidence.operation.uniqueValue?.operationClass == .branchOrExceptionReturn)
    #expect(evidence.uniqueSampledInstructionAddress == 0x1234_5678)
    #expect(evidence.totalLatency.uniqueValue?.value == 5)
    #expect(evidence.dataSource.uniqueValue == 0x5a)
    #expect(evidence.unknownAddressPackets == 0)
    #expect(cursor.offset == 36)

    var repeatedBytes: [UInt8] = []
    repeatedBytes += makePacket(.timestamp, header: 0x71, payload: 1, payloadBytes: 8)
    repeatedBytes += makePacket(.timestamp, header: 0x71, payload: 2, payloadBytes: 8)
    repeatedBytes += makePacket(.address, header: 0xb0, payload: 0x1000, payloadBytes: 8)
    repeatedBytes += makePacket(.address, header: 0xb0, payload: 0x2000, payloadBytes: 8)
    repeatedBytes += makePacket(.context, header: 0x67, payload: 9, payloadBytes: 4)
    repeatedBytes.append(1)
    var repeatedCursor = ArmStatisticalProfilingRecordCursor(
      source: RecordBytes(repeatedBytes), length: UInt64(repeatedBytes.count), bufferAddress: 0)
    let repeated = try #require(repeatedCursor.nextRecordEvidence().evidence)
    #expect(repeated.timestamp.count == 2)
    #expect(repeated.timestamp.first == 1)
    #expect(repeated.timestamp.last == 2)
    #expect(repeated.timestamp.uniqueValue == nil)
    #expect(repeated.instructionAddress.count == 2)
    #expect(repeated.instructionAddress.first?.address == 0x1000)
    #expect(repeated.instructionAddress.last?.address == 0x2000)
    #expect(repeated.uniqueSampledInstructionAddress == nil)
    #expect(repeated.unknownContextPackets == 1)

    var reservedContextBytes = makePacket(.context, header: 0x67, payload: 9, payloadBytes: 4)
    var reservedContextCursor = ArmStatisticalProfilingRecordCursor(
      source: RecordBytes(reservedContextBytes), length: UInt64(reservedContextBytes.count), bufferAddress: 0)
    let reservedContextPacket = try #require(reservedContextCursor.nextPacket().packet)
    #expect(ArmStatisticalProfilingContext(packet: reservedContextPacket).exceptionLevel == nil)

    var truncated = ArmStatisticalProfilingRecordCursor(
      source: RecordBytes([0x71, 1]), length: 2, bufferAddress: 0)
    let incomplete = truncated.nextRecordEvidence()
    #expect(incomplete.status == .incomplete)
    #expect(incomplete.evidence == nil)
    #expect(truncated.offset == 0)
  }

  @Test("stream decoding cost is linear in packet bytes at scale")
  func streamDecodingAtScale() {
    let packetCount = 20_000
    var bytes: [UInt8] = []
    bytes.reserveCapacity(packetCount * 2)
    var index = 0
    while index < packetCount {
      bytes.append(0)
      bytes.append(1)
      index += 1
    }
    let source = RecordBytes(bytes)
    var cursor = ArmStatisticalProfilingRecordCursor(
      source: source, length: UInt64(bytes.count), bufferAddress: 0)
    var decoded = 0
    var records = 0
    while let packet = cursor.nextPacket().packet {
      decoded += 1
      if armStatisticalProfilingPacketEndsRecord(packet) { records += 1 }
    }
    #expect(decoded == packetCount * 2)
    #expect(records == packetCount)
    #expect(cursor.offset == UInt64(bytes.count))
    #expect(source.reads == bytes.count)

    // Evidence aggregation is likewise one pass over packet bytes. These
    // records carry an instruction-address packet and END terminator, so the
    // fixed-size aggregate has real semantic work to perform for every record.
    var evidenceBytes: [UInt8] = []
    evidenceBytes.reserveCapacity(packetCount * 10)
    index = 0
    while index < packetCount {
      evidenceBytes.append(0xb0)
      var byteIndex = 0
      while byteIndex < 8 {
        evidenceBytes.append(UInt8(truncatingIfNeeded: UInt64(index + 1) >> (byteIndex * 8)))
        byteIndex += 1
      }
      evidenceBytes.append(1)
      index += 1
    }
    let evidenceSource = RecordBytes(evidenceBytes)
    var evidenceCursor = ArmStatisticalProfilingRecordCursor(
      source: evidenceSource, length: UInt64(evidenceBytes.count), bufferAddress: 0)
    var aggregatedRecords = 0
    var aggregatedPackets: UInt64 = 0
    var uniqueInstructionAddresses = 0
    while evidenceCursor.offset < UInt64(evidenceBytes.count) {
      let scan = evidenceCursor.nextRecordEvidence()
      guard scan.status == .record, let evidence = scan.evidence else { break }
      aggregatedRecords += 1
      aggregatedPackets += scan.packetCount
      if evidence.uniqueSampledInstructionAddress != nil { uniqueInstructionAddresses += 1 }
    }
    #expect(aggregatedRecords == packetCount)
    #expect(aggregatedPackets == UInt64(packetCount * 2))
    #expect(uniqueInstructionAddresses == packetCount)
    #expect(evidenceCursor.offset == UInt64(evidenceBytes.count))
    #expect(evidenceSource.reads == evidenceBytes.count)
  }
}
