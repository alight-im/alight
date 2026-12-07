import TarwinArchAarch64
import Testing

/// Every representable HDBSS structure size round-trips with a monotonically
/// doubling byte extent; every reserved SZ encoding remains malformed.
@Test func hdbssStructureSizesCoverTheCompleteArchitecturalEncodingSpace() {
  var encodedBytes: [UInt64] = []
  for encoding in UInt64(0)...UInt64(15) {
    if let size = ArmHDBSStructureSize(encoding: encoding) {
      encodedBytes.append(size.bytes)
    }
  }
  #expect(encodedBytes == [
    4096, 8192, 16384, 32768, 65536, 131072, 262144, 524288, 1048576, 2097152,
  ])
}

/// BADDR validation is exact across representable sizes: the complete pinned
/// extent must fit in the selected physical-address width, and decoding
/// reconstructs the same architectural description rather than another size
/// or base.
@Test func hdbssBaseRegisterRoundTripsEverySizeAndRejectsPartialExtents() throws {
  for size in ArmHDBSStructureSize.allCases {
    let base: UInt64 = 0x20_0000_0000 - size.bytes
    let register = try #require(
      ArmHDBSSBaseRegister(
        physicalBase: base, size: size, physicalAddressBits: 48))
    let decoded = try #require(
      ArmHDBSSBaseRegister(rawValue: register.rawValue, physicalAddressBits: 48))
    #expect(decoded == register)

    // The final byte decides validity, not merely an aligned first byte.
    let narrow: UInt8 = 36
    let narrowLimit = UInt64(1) << UInt64(narrow)
    let narrowBase = narrowLimit - size.bytes
    #expect(
      ArmHDBSSBaseRegister(
        physicalBase: narrowBase, size: size, physicalAddressBits: narrow) != nil)
    #expect(
      ArmHDBSSBaseRegister(
        physicalBase: narrowBase + 4096, size: size, physicalAddressBits: narrow) == nil)
  }
}

/// HDBSSBR_EL2 reserved fields are evidence of foreign or corrupt state. The
/// decoder refuses them rather than extracting BADDR through a permissive
/// mask.
@Test func hdbssBaseDecoderRejectsReservedStateExactly() throws {
  let valid = try #require(
    ArmHDBSSBaseRegister(
      physicalBase: 0x40_0000, size: .bytes64KiB, physicalAddressBits: 40))
  #expect(ArmHDBSSBaseRegister(rawValue: valid.rawValue | (UInt64(1) << 56), physicalAddressBits: 40) == nil)
  #expect(ArmHDBSSBaseRegister(rawValue: valid.rawValue | (UInt64(1) << 4), physicalAddressBits: 40) == nil)
  for encoding in UInt64(10)...UInt64(15) {
    let malformed = (valid.rawValue & ~UInt64(0xf)) | encoding
    #expect(ArmHDBSSBaseRegister(rawValue: malformed, physicalAddressBits: 40) == nil)
  }
  #expect(ArmHDBSSBaseRegister(physicalBase: valid.physicalBase | 1, size: .bytes64KiB, physicalAddressBits: 40) == nil)
  #expect(ArmHDBSSBaseRegister(physicalBase: valid.physicalBase + 4096, size: .bytes64KiB, physicalAddressBits: 40) == nil)
}

/// HDBSSPROD_EL2 producer state is exact nineteen-bit INDEX evidence paired
/// with the architectural FSC classes. Construction and decode agree at both
/// ends of the representable interval.
@Test func hdbssProducerRoundTripsArchitecturalFaultEvidence() throws {
  for status in [ArmHDBSSProducerFaultStatus.ok, .externalAbort, .granuleProtectionFault] {
    for index in [UInt32(0), UInt32(1), UInt32(0x7fffe), UInt32(0x7ffff)] {
      let register = try #require(ArmHDBSSProducerRegister(index: index, faultStatus: status))
      let decoded = try #require(ArmHDBSSProducerRegister(rawValue: register.rawValue))
      #expect(decoded == register)
      #expect(armHDBSSProducerIsFaulted(register) == (status != .ok))
    }
  }
  #expect(ArmHDBSSProducerRegister(index: 0x80000) == nil)
}

/// Producer reserved fields and reserved FSC encodings fail closed. This is
/// machine-state evidence, so undefined encodings are never normalized into
/// `.ok` or either named fault class.
@Test func hdbssProducerDecoderRejectsReservedFaultAndIndexState() throws {
  let valid = try #require(ArmHDBSSProducerRegister(index: 123))
  #expect(ArmHDBSSProducerRegister(rawValue: valid.rawValue | (UInt64(1) << 32)) == nil)
  for bit in UInt64(19)...UInt64(25) {
    #expect(ArmHDBSSProducerRegister(rawValue: valid.rawValue | (UInt64(1) << bit)) == nil)
  }
  for encoding in UInt64(0)...UInt64(63) where ArmHDBSSProducerFaultStatus(encoding: encoding) == nil {
    let malformed = (valid.rawValue & ~(UInt64(0x3f) << 26)) | (encoding << 26)
    #expect(ArmHDBSSProducerRegister(rawValue: malformed) == nil)
  }
}

/// HDBSS use in VTCR_EL2 requires exact structure feature evidence and the
/// architecturally required HA/HD control state. The bit round-trips only as
/// an effective combination, never as inert structure-only state.
@Test func stage2ControlCarriesHDBSSOnlyWithExactMachineEvidence() throws {
  let features = ArmOptionalProcessorFeatures([
    .hardwareAccessFlag, .hardwareDirtyState, .hardwareDirtyBitmap,
  ])
  let control = try #require(
    ArmStage2TranslationControl(
      inputAddressBits: 36, outputAddressBits: 40, vmidBits: 8,
      format: .bits48, hardwareAccessFlag: true, hardwareDirtyState: true,
      hardwareDirtyTrackingStructure: true, optionalFeatures: features))
  #expect(control.hardwareDirtyTrackingStructure)
  #expect(control.rawValue & armStage2HDBSSControlBit != 0)
  #expect(ArmStage2TranslationControl(rawValue: control.rawValue) == control)

  #expect(
    ArmStage2TranslationControl(
      inputAddressBits: 36, outputAddressBits: 40, vmidBits: 8,
      format: .bits48, hardwareAccessFlag: true, hardwareDirtyState: true,
      hardwareDirtyTrackingStructure: true, optionalFeatures: []) == nil)
  // Even with structure feature evidence, the architecture makes HDBSS
  // ineffective unless both HA and HD are enabled; Tarwin never publishes a
  // bit that hardware will treat as zero.
  #expect(
    ArmStage2TranslationControl(
      inputAddressBits: 36, outputAddressBits: 40, vmidBits: 8,
      format: .bits48, hardwareAccessFlag: false, hardwareDirtyState: true,
      hardwareDirtyTrackingStructure: true, optionalFeatures: features) == nil)
  #expect(
    ArmStage2TranslationControl(
      inputAddressBits: 36, outputAddressBits: 40, vmidBits: 8,
      format: .bits48, hardwareAccessFlag: true, hardwareDirtyState: false,
      hardwareDirtyTrackingStructure: true, optionalFeatures: features) == nil)
  #expect(
    ArmStage2TranslationControl(
      inputAddressBits: 36, outputAddressBits: 40, vmidBits: 8,
      format: .bits48, hardwareAccessFlag: true, hardwareDirtyState: false,
      hardwareDirtyTrackingStructure: false, optionalFeatures: features) != nil)
}

/// HDBSS entries are exact eight-byte architectural records: IPA, signed
/// translation-table walk level and Valid. Zero is the invalid-entry shape,
/// while malformed or reserved nonzero state never becomes partial evidence.
@Test func hdbssEntriesRoundTripExactDirtyLeafEvidence() throws {
  for extent in [ArmHDBSSDirtyExtent.page16KiB, .block32MiB, .block64GiB] {
    let ipa = extent.alignment * 3
    let entry = try #require(
      ArmHDBSSEntry(ipa: ipa, extent: extent, physicalAddressBits: 48))
    #expect(entry.rawValue & 1 == 1)
    #expect(ArmHDBSSEntry(rawValue: entry.rawValue, physicalAddressBits: 48) == entry)
    #expect(ArmHDBSSEntry(ipa: ipa + 4096, extent: extent, physicalAddressBits: 48) == nil)
  }
  let valid = try #require(
    ArmHDBSSEntry(ipa: 1 << 14, extent: .page16KiB, physicalAddressBits: 40))
  #expect(ArmHDBSSEntry(rawValue: 0, physicalAddressBits: 40) == nil)
  #expect(ArmHDBSSEntry(rawValue: valid.rawValue | (1 << 11), physicalAddressBits: 40) == nil)
  #expect(ArmHDBSSEntry(rawValue: valid.rawValue | (1 << 4), physicalAddressBits: 40) == nil)
  #expect(ArmHDBSSEntry(rawValue: valid.rawValue, physicalAddressBits: 14) == nil)
}

/// The producer full boundary is exact fixed arithmetic in entries, not bytes
/// or an allocation policy. Reaching it means no further dirty-state update
/// may be appended.
@Test func hdbssProducerFullnessUsesExactEightByteEntryCapacity() throws {
  for size in ArmHDBSStructureSize.allCases {
    let beforeFull = try #require(ArmHDBSSProducerRegister(index: size.entryCount - 1))
    let full = try #require(ArmHDBSSProducerRegister(index: size.entryCount))
    #expect(!armHDBSSProducerIsFull(beforeFull, size: size))
    #expect(armHDBSSProducerIsFull(full, size: size))
  }
}

/// ESR_ELx.ISS2 bit 11 is exact HDBSS fault evidence and is independent of
/// the other data-abort syndrome fields.
@Test func dataAbortSyndromeReportsHDBSSFaultEvidenceExactly() {
  let syndrome = ArmDataAbortSyndrome(syndrome: 0, syndrome2: 1 << 11)
  #expect(syndrome.hdbssFault)
  #expect(!syndrome.tagAccess && !syndrome.dirtyBit)
}

/// A consumed producer generation is exactly the entries below INDEX, in
/// order. Memory beyond INDEX is not interpreted even when it contains a
/// valid-looking record, because it belongs to a later hardware generation.
@Test func hdbssConsumptionDeliversExactlyTheProducerGenerationInOrder() throws {
  let size = ArmHDBSStructureSize.bytes4KiB
  let entries = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: Int(size.entryCount))
  entries.initialize(repeating: 0)
  defer {
    entries.deinitialize()
    entries.deallocate()
  }
  guard case .some(let structure) = ArmHDBSSTrackingStructure(entries: entries, size: size) else {
    Issue.record("failed to pin architectural HDBSS structure")
    return
  }

  let first = try #require(
    ArmHDBSSEntry(ipa: 0x4000, extent: .page16KiB, physicalAddressBits: 48))
  let second = try #require(
    ArmHDBSSEntry(ipa: 3 << 25, extent: .block32MiB, physicalAddressBits: 48))
  entries[0] = first.rawValue
  entries[1] = second.rawValue
  entries[2] = first.rawValue

  var observed: [ArmHDBSSEntry] = []
  let producer = try #require(ArmHDBSSProducerRegister(index: 2))
  let outcome = structure.consume(producer: producer, physicalAddressBits: 48) {
    observed.append($0)
  }
  #expect(outcome == .complete(entries: 2, full: false))
  #expect(observed == [first, second])

  let fullProducer = try #require(ArmHDBSSProducerRegister(index: size.entryCount))
  let fullOutcome = structure.consume(producer: fullProducer, physicalAddressBits: 48) { _ in }
  #expect(fullOutcome == .corruptEntry(index: 3))
}

/// Corruption stops the scan at the first loss boundary and never becomes a
/// falsely complete generation. Valid records already delivered remain visible
/// through the consumption callback because dirty evidence is idempotent but
/// incomplete.
@Test func hdbssConsumptionFailsClosedAtMalformedEntriesAndProducerState() throws {
  let size = ArmHDBSStructureSize.bytes4KiB
  let entries = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: Int(size.entryCount))
  entries.initialize(repeating: 0)
  defer {
    entries.deinitialize()
    entries.deallocate()
  }
  guard case .some(let structure) = ArmHDBSSTrackingStructure(entries: entries, size: size) else {
    Issue.record("failed to pin architectural HDBSS structure")
    return
  }
  let valid = try #require(
    ArmHDBSSEntry(ipa: 0x4000, extent: .page16KiB, physicalAddressBits: 40))
  entries[0] = valid.rawValue
  entries[1] = valid.rawValue | (UInt64(1) << 4)

  let producer = try #require(ArmHDBSSProducerRegister(index: 3))
  var delivered: UInt32 = 0
  let corrupt = structure.consume(producer: producer, physicalAddressBits: 40) { _ in
    delivered += 1
  }
  #expect(corrupt == .corruptEntry(index: 1))
  #expect(delivered == 1)

  let beyond = try #require(ArmHDBSSProducerRegister(index: size.entryCount + 1))
  #expect(
    structure.consume(producer: beyond, physicalAddressBits: 40) { _ in }
      == .producerBeyondCapacity(index: size.entryCount + 1, capacity: size.entryCount))
  for fault in [ArmHDBSSProducerFaultStatus.externalAbort, .granuleProtectionFault] {
    let faulted = try #require(ArmHDBSSProducerRegister(index: 0, faultStatus: fault))
    #expect(
      structure.consume(producer: faulted, physicalAddressBits: 40) { _ in }
        == .faulted(fault))
  }

  entries[1] = valid.rawValue
  var completeCount: UInt32 = 0
  let complete = structure.consume(producer: producer, physicalAddressBits: 40) { _ in
    completeCount += 1
  }
  // Entry two is still zero: INDEX three names three occupied entries and an
  // empty hole is loss, not a valid sparse record format.
  #expect(complete == .corruptEntry(index: 2))
  #expect(completeCount == 2)
}

/// Clearing is explicit recovery/publication behavior. It covers exactly the
/// architectural capacity and therefore does not write rounded tail memory a
/// composition may use for another purpose.
@Test func hdbssClearForPublicationZeroesOnlyArchitecturalEntries() throws {
  let size = ArmHDBSStructureSize.bytes8KiB
  let capacity = Int(size.entryCount)
  let entries = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: capacity + 1)
  entries.initialize(repeating: UInt64.max)
  defer {
    entries.deinitialize()
    entries.deallocate()
  }
  guard case .some(let structure) = ArmHDBSSTrackingStructure(entries: entries, size: size) else {
    Issue.record("failed to pin architectural HDBSS structure")
    return
  }
  let nonzeroBeforeClear = structure.isZeroedForPublication()
  #expect(!nonzeroBeforeClear)
  structure.clearForPublication()
  let zeroedAfterClear = structure.isZeroedForPublication()
  #expect(zeroedAfterClear)
  #expect(entries[0] == 0)
  #expect(entries[capacity - 1] == 0)
  #expect(entries[capacity] == UInt64.max)
  entries[capacity - 1] = 1
  let nonzeroAfterEntryWrite = structure.isZeroedForPublication()
  #expect(!nonzeroAfterEntryWrite)
  entries[capacity - 1] = 0

  let emptyProducer = try #require(ArmHDBSSProducerRegister(index: 0))
  #expect(
    structure.consume(producer: emptyProducer, physicalAddressBits: 48) { _ in }
      == .complete(entries: 0, full: false))

  // A buffer even one entry short cannot describe the architecture's pinned
  // structure, however much byte-rounded memory it appears to offer.
  let short = UnsafeMutableBufferPointer<UInt64>(start: entries.baseAddress, count: capacity - 1)
  let shortRejected: Bool
  if case .none = ArmHDBSSTrackingStructure(entries: short, size: size) {
    shortRejected = true
  } else {
    shortRejected = false
  }
  #expect(shortRejected)
}

/// Consumption is bounded by the largest architectural structure and linear
/// in the producer generation, not by guest uptime, VM count or the number of
/// dirty pages represented by the entries.
@Test func hdbssConsumptionRunsAtMaximumScaleWithFixedBoundedCost() throws {
  let size = ArmHDBSStructureSize.bytes2MiB
  let capacity = Int(size.entryCount)
  let entries = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: capacity)
  entries.initialize(repeating: 0)
  defer {
    entries.deinitialize()
    entries.deallocate()
  }
  guard case .some(let structure) = ArmHDBSSTrackingStructure(entries: entries, size: size) else {
    Issue.record("failed to pin architectural HDBSS structure")
    return
  }
  let entry = try #require(
    ArmHDBSSEntry(ipa: 0x4000, extent: .page16KiB, physicalAddressBits: 48))
  for index in 0..<capacity { entries[index] = entry.rawValue }

  let clearElapsed = ContinuousClock().measure {
    structure.clearForPublication()
  }
  var zeroed = false
  let validateElapsed = ContinuousClock().measure {
    zeroed = structure.isZeroedForPublication()
  }
  #expect(zeroed)
  for index in 0..<capacity { entries[index] = entry.rawValue }

  var checksum: UInt64 = 0
  var count: UInt32 = 0
  let producer = try #require(ArmHDBSSProducerRegister(index: size.entryCount))
  let consumeElapsed = ContinuousClock().measure {
    let outcome = structure.consume(producer: producer, physicalAddressBits: 48) {
      checksum &+= $0.ipa
      count += 1
    }
    #expect(outcome == .complete(entries: size.entryCount, full: true))
  }
  #expect(count == size.entryCount)
  #expect(checksum == UInt64(count) * 0x4000)
  #expect(clearElapsed < .seconds(5))
  #expect(validateElapsed < .seconds(5))
  #expect(consumeElapsed < .seconds(5))
  print(
    "HDBSS maximum structure: clear \(clearElapsed), validate \(validateElapsed), consume \(consumeElapsed) for \(capacity) entries")
}
