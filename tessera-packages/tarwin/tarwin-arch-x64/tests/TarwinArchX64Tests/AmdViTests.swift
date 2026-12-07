import Testing

@testable import TarwinArchX64

@Test func amdViFeaturesDecodeCapabilitiesAndRejectMalformedEvidence() {
  var raw = UInt64(1) << 6
  raw |= 1 << 1
  raw |= 1 << 2
  raw |= 1 << 4
  raw |= 1 << 7
  raw |= UInt64(1) << 37
  raw |= UInt64(9) << 32
  raw |= UInt64(1) << 48
  raw |= UInt64(1) << 50
  guard let features = X64AmdViFeatures(rawValue: raw) else {
    Issue.record("usable architectural feature evidence was rejected")
    return
  }
  #expect(features.invalidateAll)
  #expect(features.x2APICInterruptRemapping)
  #expect(features.pasidBits == 10)
  #expect(features.usableEnhancedPageRequests)
  #expect(!features.twoLevelPASIDTables)

  #expect(X64AmdViFeatures(rawValue: .max) == nil)
  #expect(X64AmdViFeatures(rawValue: raw & ~(UInt64(1) << 6)) == nil)
  #expect(X64AmdViFeatures(rawValue: raw | 3 << 10) == nil)
  let overwidePASID = (raw & ~(UInt64(31) << 32)) | (UInt64(20) << 32)
  #expect(X64AmdViFeatures(rawValue: overwidePASID) == nil)
}

@Test func amdViFeatureIntersectionNarrowsWidthWithoutInventingShape() {
  let base = (UInt64(1) << 6) | (1 << 4) | (UInt64(1) << 37) | (UInt64(1) << 48)
  guard let wide = X64AmdViFeatures(rawValue: base | UInt64(15) << 32),
    let narrow = X64AmdViFeatures(rawValue: base | UInt64(9) << 32)
  else {
    Issue.record("valid width evidence was rejected")
    return
  }
  guard let intersection = wide.intersected(with: narrow) else {
    Issue.record("identical table shapes failed to intersect")
    return
  }
  #expect(intersection.pasidBits == 10)

  let otherDepth = (narrow.rawValue & ~(UInt64(3) << 10)) | UInt64(1) << 10
  guard let altered = X64AmdViFeatures(rawValue: otherDepth) else {
    Issue.record("valid alternate host depth was rejected")
    return
  }
  #expect(wide.intersected(with: altered) == nil)
}

@Test func amdViExtendedFeatures2DecodeInterruptTableScaleExactly() {
  guard let legacy = X64AmdViExtendedFeatures2(rawValue: 0) else {
    Issue.record("legacy EFR2 evidence was rejected")
    return
  }
  #expect(legacy.interruptTableEntries == 512)
  #expect(legacy.maximumInterruptTableIndexBits == 9)

  guard let large = X64AmdViExtendedFeatures2(rawValue: UInt64(1) << 8) else {
    Issue.record("2K EFR2 evidence was rejected")
    return
  }
  #expect(large.interruptTableEntries == 2048)
  #expect(large.maximumInterruptTableIndexBits == 11)

  let legacyMode = X64AmdViControl(rawValue: 0)
  let largeMode = X64AmdViControl(rawValue: X64AmdViControl.interruptTables2KMode)
  let reservedMode = X64AmdViControl(rawValue: UInt64(2) << 43)
  #expect(legacy.admitsInterruptTableLength(indexBits: 9, control: legacyMode))
  #expect(!legacy.admitsInterruptTableLength(indexBits: 9, control: largeMode))
  #expect(!legacy.admitsInterruptTableLength(indexBits: 8, control: reservedMode))
  #expect(!large.admitsInterruptTableLength(indexBits: 11, control: legacyMode))
  #expect(large.admitsInterruptTableLength(indexBits: 11, control: largeMode))
  #expect(large.admitsInterruptTableLength(indexBits: 9, control: largeMode))
  #expect(legacy.maximumInterruptTableIndexBitsIntersected(with: large) == 9)
  #expect(large.maximumInterruptTableIndexBitsIntersected(with: large) == 11)

  #expect(X64AmdViExtendedFeatures2(rawValue: UInt64(2) << 8) == nil)
  #expect(X64AmdViExtendedFeatures2(rawValue: UInt64(3) << 8) == nil)
  #expect(X64AmdViExtendedFeatures2(rawValue: .max) == nil)
  #expect(X64AmdViRegister.extendedFeatures2 == 0x01a0)
}

@Test func amdViRingOffsetsAdvanceWrapAndRejectMalformedImages() {
  guard let ring = X64AmdViRingBase(physical: 0x20_0000, lengthCode: 8) else {
    Issue.record("valid one-page command ring was rejected")
    return
  }
  #expect(ring.entries == 256)
  #expect(ring.offset(0) == 0)
  #expect(ring.offset(4080) == 4080)
  #expect(ring.offset(4096) == nil)
  #expect(ring.offset(8) == nil)
  #expect(ring.offset(.max) == nil)
  #expect(ring.advancedOffset(4080) == 0)
  #expect(ring.advancedOffset(16, entries: 255) == 0)
  #expect(ring.advancedOffset(0, entries: 257) == nil)

  #expect(X64AmdViRingBase(physical: 0, lengthCode: 8) == nil)
  #expect(X64AmdViRingBase(physical: 0x20_0001, lengthCode: 8) == nil)
  #expect(X64AmdViRingBase(physical: 0x20_0000, lengthCode: 7) == nil)
}

@Test func amdViCommandsValidateAddressAndPASIDShapes() {
  #expect(X64AmdViCommand.deviceTableEntry(device: 0x123).kind == .invalidateDeviceTableEntry)
  #expect(X64AmdViCommand.interruptTable(device: 7).kind == .invalidateInterruptTable)
  #expect(X64AmdViCommand.invalidateAll.kind == .invalidateIOMMUAll)

  let page = X64AmdViCommand.hostPage(domain: 4, address: 0x1000)
  #expect(page?.kind == .invalidateIOMMUPages)
  #expect(X64AmdViCommand.hostPage(domain: 4, address: 1) == nil)

  #expect(X64AmdViCommand.guestPage(domain: 4, pasid: 3, address: 0x2000, includeTables: true) != nil)
  #expect(X64AmdViCommand.guestPage(domain: 4, pasid: 1 << 20, address: 0x2000, includeTables: false) == nil)
  #expect(X64AmdViCommand.guestAll(domain: 4, pasid: 0xfffff) != nil)
  #expect(X64AmdViCommand.guestAll(domain: 4, pasid: 1 << 20) == nil)

  let device = X64AmdViCommand.deviceCache(device: 9, atsQueueDepth: 7, address: 0x8000, span: 1)
  #expect(device?.kind == .invalidateDeviceCache)
  #expect(X64AmdViCommand.deviceCache(device: 9, atsQueueDepth: 7, address: 0x9000, span: 1) == nil)
  #expect(X64AmdViCommand.deviceCache(device: 9, atsQueueDepth: 7, address: 0, span: 52) != nil)
  #expect(X64AmdViCommand.deviceCache(device: 9, atsQueueDepth: 7, address: 0x1000, span: 52) == nil)
  #expect(X64AmdViCommand.deviceCache(device: 9, atsQueueDepth: 7, pasid: 1, address: 0, span: 52) != nil)
  #expect(X64AmdViCommand.deviceCache(device: 9, atsQueueDepth: 7, pasid: 0, address: 0, span: 52) == nil)
}

@Test func amdViCompletionWaitRequiresAlignedPinnedStructureShape() {
  #expect(X64AmdViCommand.completionWait(store: 77, at: 0x30_0000) != nil)
  #expect(X64AmdViCommand.completionWait(store: 77, at: 0x30_0004) == nil)
  #expect(X64AmdViCommand.completionWait(store: 77, at: 0x30_0001) == nil)
  #expect(X64AmdViCommand.completionWait(store: 77, at: 0) == nil)
  let finalStore = (UInt64(1) << 52) - 8
  #expect(X64AmdViCommand.completionWait(store: 77, at: finalStore) != nil)
  #expect(X64AmdViCommand.completionWait(store: 77, at: finalStore + 8) == nil)
  guard let interrupting = X64AmdViCommand.completionWait(store: 77, at: 0x30_0000, interrupt: true),
    let plain = X64AmdViCommand.completionWait(store: 77, at: 0x30_0000)
  else { return }
  #expect(interrupting.low & 3 == 3)
  #expect(plain.low & 3 == 1)
}

@Test func amdViEventDecodesPASIDDirectionAndInterruptEvidence() {
  var first = UInt64(X64AmdViEventCode.translationFault.rawValue) << 60
  first |= UInt64(0x1234)
  first |= UInt64(0x89ab) << 32
  first |= UInt64(0xc) << 16
  first |= UInt64(1) << 57
  first |= UInt64(1) << 51
  first |= UInt64(1) << 53
  let event = X64AmdViEvent(first: first, address: 0x44_4000)
  #expect(event.eventCode == .translationFault)
  #expect(event.device == 0x1234)
  #expect(event.pasid == 0xc89ab)
  #expect(event.write)
  #expect(event.interrupt)
  #expect(event.rawAddress == 0x44_4000)

  let plain = X64AmdViEvent(first: UInt64(8) << 60, address: 0)
  #expect(plain.eventCode == .invalidDeviceRequest)
  #expect(plain.pasid == nil)
  #expect(!plain.write)
}

@Test func amdViHostPageTableEntriesValidateExactWrittenShapes() {
  let table = UInt64(0x80_0000)
  guard let link = X64AmdViHostPageTableEntry.link(to: table, nextLevel: 2) else {
    Issue.record("valid table link was rejected")
    return
  }
  #expect(link.validLink(nextLevel: 2))
  #expect(!link.validLink(nextLevel: 1))
  #expect(X64AmdViHostPageTableEntry.link(to: table | 1, nextLevel: 2) == nil)
  #expect(X64AmdViHostPageTableEntry.link(to: table, nextLevel: 3) == nil)

  guard let readOnly = X64AmdViHostPageTableEntry.leaf(
    frame: table, deviceRead: true, deviceWrite: false)
  else {
    Issue.record("valid read-only device leaf was rejected")
    return
  }
  #expect(readOnly.validLeaf())
  #expect(readOnly.permitsDeviceRead)
  #expect(!readOnly.permitsDeviceWrite)
  #expect(X64AmdViHostPageTableEntry(rawValue: readOnly.rawValue | (1 << 7)).validLeaf() == false)
  #expect(X64AmdViHostPageTableEntry.leaf(frame: table, deviceRead: false, deviceWrite: false) == nil)

  guard let detached = X64AmdViHostPageTableEntry.detached(frame: table) else {
    Issue.record("valid quarantine frame was rejected")
    return
  }
  #expect(!detached.isPresent)
  #expect(detached.rawValue != 0)
}

@Test func amdViHostDeviceBindingRoundTripsOnlyExactShape() {
  let root = UInt64(0x90_0000)
  guard let binding = X64AmdViHostDeviceBinding(
    domain: 7, root: root, addressTranslationCache: true)
  else {
    Issue.record("valid host binding was rejected")
    return
  }
  #expect(
    x64AmdViHostDeviceBindingMatches(
      translation: binding.translation, control: binding.control, domain: 7, root: root,
      addressTranslationCache: true))
  #expect(
    !x64AmdViHostDeviceBindingMatches(
      translation: binding.translation, control: binding.control, domain: 7, root: root,
      addressTranslationCache: false))
  #expect(X64AmdViHostDeviceBinding(domain: 0, root: root, addressTranslationCache: true) == nil)
  #expect(X64AmdViHostDeviceBinding(domain: 7, root: root | 1, addressTranslationCache: true) == nil)

  guard let interrupt = X64AmdViInterruptControl.tableBinding(table: 0xa0_0000, indexBits: 8),
    let complete = X64AmdViHostDeviceTableEntry(binding: binding, interruptControl: interrupt)
  else {
    Issue.record("valid complete host device-table entry was rejected")
    return
  }
  #expect(complete.word0 == binding.translation)
  #expect(complete.word1 == binding.control)
  #expect(complete.word2 == interrupt)
  #expect(complete.word3 == 0)
  #expect(
    X64AmdViHostDeviceTableEntry(
      word0: complete.word0, word1: complete.word1, word2: complete.word2, word3: 0) == complete)
  #expect(
    X64AmdViHostDeviceTableEntry(
      word0: X64AmdViHostDeviceTableEntry.blocked.word0,
      word1: X64AmdViHostDeviceTableEntry.blocked.word1,
      word2: X64AmdViHostDeviceTableEntry.blocked.word2,
      word3: 0) == X64AmdViHostDeviceTableEntry.blocked)
  #expect(
    X64AmdViHostDeviceTableEntry(
      word0: complete.word0, word1: complete.word1, word2: complete.word2, word3: 1) == nil)
  #expect(
    X64AmdViHostDeviceTableEntry(
      word0: complete.word0, word1: complete.word1, word2: complete.word2 | (1 << 5), word3: 0) == nil)
}

@Test func amdViInterruptControlAndTargetsRejectAmbiguousShapes() {
  let table = UInt64(0xa0_0000)
  guard let binding = X64AmdViInterruptControl.tableBinding(table: table, indexBits: 8) else {
    Issue.record("valid interrupt table binding was rejected")
    return
  }
  guard let decoded = X64AmdViInterruptControl.decodeTableBinding(binding) else {
    Issue.record("encoded interrupt table binding did not decode")
    return
  }
  #expect(decoded.table == table)
  #expect(decoded.indexBits == 8)
  #expect(X64AmdViInterruptControl.decodeTableBinding(binding | (1 << 5)) == nil)
  #expect(X64AmdViInterruptControl.tableBinding(table: table, indexBits: 10) == nil)
  guard let largeBinding = X64AmdViInterruptControl.tableBinding(
    table: table, indexBits: 11, maximumIndexBits: 11)
  else {
    Issue.record("valid 2K interrupt-table binding was rejected")
    return
  }
  guard let largeDecoded = X64AmdViInterruptControl.decodeTableBinding(
    largeBinding, maximumIndexBits: 11)
  else {
    Issue.record("2K interrupt-table binding did not decode")
    return
  }
  #expect(largeDecoded.table == table)
  #expect(largeDecoded.indexBits == 11)
  #expect(X64AmdViInterruptControl.decodeTableBinding(largeBinding) == nil)
  #expect(
    X64AmdViInterruptControl.tableBinding(
      table: table, indexBits: 12, maximumIndexBits: 11) == nil)

  guard let target = X64AmdViInterruptTarget(vector: 0x40, destination: 0x123_4567) else {
    Issue.record("valid x2APIC interrupt target was rejected")
    return
  }
  guard let roundTrip = X64AmdViInterruptTarget(low: target.low, high: target.high) else {
    Issue.record("encoded target did not decode")
    return
  }
  #expect(roundTrip == target)
  #expect(X64AmdViInterruptTarget(vector: 31, destination: 1) == nil)
  #expect(X64AmdViInterruptTarget(low: target.low | 2, high: target.high) == nil)
}

@Test func amdViInterruptMessagesAndEntriesRespectPositionOwnership() {
  #expect(X64AmdViInterruptMessage(index: 0, messageCount: 32, tableEntries: 32) != nil)
  #expect(X64AmdViInterruptMessage(index: 5, messageCount: 4, tableEntries: 64) == nil)
  #expect(X64AmdViInterruptMessage(index: 4, messageCount: 4, tableEntries: 64) != nil)
  #expect(X64AmdViInterruptMessage(index: 30, messageCount: 4, tableEntries: 32) == nil)
  #expect(X64AmdViInterruptMessage(index: 0, tableEntries: 3) == nil)
  #expect(X64AmdViInterruptMessage(index: 1024, tableEntries: 2048) == nil)
  guard let largeMessage = X64AmdViInterruptMessage(
    index: 1024, tableEntries: 2048, largeTableMode: true)
  else {
    Issue.record("valid 2K interrupt position message was rejected")
    return
  }
  #expect(largeMessage.data == 1024)
  #expect(largeMessage.address & 4 != 0)
  guard let legacyMessage = X64AmdViInterruptMessage(index: 4, tableEntries: 64) else {
    Issue.record("valid legacy interrupt position message was rejected")
    return
  }
  #expect(legacyMessage.address & 4 == 0)

  guard let target = X64AmdViInterruptTarget(vector: 0x44, destination: 0x0102_0304) else {
    Issue.record("valid target was rejected")
    return
  }
  let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 512, alignment: 16)
  defer { bytes.deallocate() }
  bytes.initializeMemory(as: UInt8.self, repeating: 0)
  #expect(x64WriteAmdViInterruptEntry(into: bytes, target: target, index: 2, capacity: 32))
  let low = bytes.baseAddress!.load(fromByteOffset: 32, as: UInt64.self)
  let high = bytes.baseAddress!.load(fromByteOffset: 40, as: UInt64.self)
  #expect(X64AmdViInterruptTarget(low: low, high: high) == target)
  #expect(!x64WriteAmdViInterruptEntry(into: bytes, target: target, index: 32, capacity: 32))
  #expect(
    !x64WriteAmdViInterruptEntry(
      into: bytes, target: target, index: 32, capacity: 32, maximumEntries: 1024))

  let largeBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 2048 * 16, alignment: 16)
  defer { largeBytes.deallocate() }
  largeBytes.initializeMemory(as: UInt8.self, repeating: 0)
  #expect(
    x64WriteAmdViInterruptEntry(
      into: largeBytes, target: target, index: 1024, capacity: 2048, maximumEntries: 2048))
  #expect(
    !x64WriteAmdViInterruptEntry(
      into: largeBytes, target: target, index: 1025, capacity: 2048))
}

@Test func amdViSharedBindingPreservesSplitRootAndCompletePagingShape() {
  let root = UInt64(0x000f_ffff_ffff_f000) - 0x1000
  guard let binding = X64AmdViSharedDeviceBinding(
    domain: 9, contextTableRoot: root, addressTranslationCache: true,
    pasidTableLevels: 2, guestPagingDepth: .fiveLevel)
  else {
    Issue.record("valid shared device binding was rejected")
    return
  }
  #expect(binding.contextTableRoot == root)
  #expect(binding.pasidTableLevels == 2)
  #expect(binding.translation & (UInt64(3) << 56) == UInt64(2) << 56)
  #expect(
    x64AmdViSharedDeviceBindingMatches(
      translation: binding.translation, control: binding.control, domain: 9,
      contextTableRoot: root, addressTranslationCache: true,
      pasidTableLevels: 2, guestPagingDepth: .fiveLevel))
  #expect(
    !x64AmdViSharedDeviceBindingMatches(
      translation: binding.translation, control: binding.control, domain: 9,
      contextTableRoot: root, addressTranslationCache: true,
      pasidTableLevels: 1, guestPagingDepth: .fiveLevel))

  let blockedWord = binding.deviceTableWord2(interruptControl: X64AmdViInterruptControl.blocked)
  #expect(blockedWord == X64AmdViInterruptControl.blocked | (UInt64(1) << 54))
  guard let interruptTable = X64AmdViInterruptControl.tableBinding(table: 0xa0_0000, indexBits: 8),
    let combined = binding.deviceTableWord2(interruptControl: interruptTable)
  else {
    Issue.record("valid interrupt table binding could not carry guest paging depth")
    return
  }
  #expect(combined & interruptTable == interruptTable)
  #expect(combined & (UInt64(3) << 54) == UInt64(1) << 54)
  #expect(binding.deviceTableWord2(interruptControl: interruptTable | (UInt64(1) << 54)) == nil)
  #expect(binding.deviceTableWord2(interruptControl: interruptTable | (UInt64(1) << 5)) == nil)
  guard let largeInterruptTable = X64AmdViInterruptControl.tableBinding(
    table: 0xb0_0000, indexBits: 11, maximumIndexBits: 11)
  else {
    Issue.record("valid 2K interrupt binding for shared entry was rejected")
    return
  }
  #expect(binding.deviceTableWord2(interruptControl: largeInterruptTable) == nil)
  #expect(
    binding.deviceTableWord2(
      interruptControl: largeInterruptTable, maximumInterruptIndexBits: 11) != nil)

  guard let complete = X64AmdViSharedDeviceTableEntry(
    binding: binding, interruptControl: interruptTable)
  else {
    Issue.record("valid complete shared device-table entry was rejected")
    return
  }
  #expect(complete.word0 == binding.translation)
  #expect(complete.word1 == binding.control)
  #expect(complete.word2 == combined)
  #expect(complete.word3 == 0)
  #expect(
    X64AmdViSharedDeviceTableEntry(
      word0: complete.word0, word1: complete.word1, word2: complete.word2, word3: 0) == complete)
  #expect(
    X64AmdViSharedDeviceTableEntry(
      word0: complete.word0, word1: complete.word1, word2: complete.word2, word3: 1) == nil)
  #expect(
    X64AmdViSharedDeviceTableEntry(
      word0: complete.word0, word1: complete.word1,
      word2: (complete.word2 & ~(UInt64(3) << 54)) | (UInt64(2) << 54), word3: 0) == nil)
  guard let largeComplete = X64AmdViSharedDeviceTableEntry(
    binding: binding, interruptControl: largeInterruptTable, maximumInterruptIndexBits: 11)
  else {
    Issue.record("valid 2K complete shared entry was rejected")
    return
  }
  #expect(
    X64AmdViSharedDeviceTableEntry(
      word0: largeComplete.word0, word1: largeComplete.word1,
      word2: largeComplete.word2, word3: 0) == nil)
  #expect(
    X64AmdViSharedDeviceTableEntry(
      word0: largeComplete.word0, word1: largeComplete.word1,
      word2: largeComplete.word2, word3: 0, maximumInterruptIndexBits: 11) == largeComplete)

  #expect(
    X64AmdViSharedDeviceBinding(
      domain: 0, contextTableRoot: root, addressTranslationCache: false,
      pasidTableLevels: 0, guestPagingDepth: .fourLevel) == nil)
  #expect(
    X64AmdViSharedDeviceBinding(
      domain: 9, contextTableRoot: root | 1, addressTranslationCache: false,
      pasidTableLevels: 0, guestPagingDepth: .fourLevel) == nil)
  #expect(
    X64AmdViSharedDeviceBinding(
      domain: 9, contextTableRoot: root, addressTranslationCache: false,
      pasidTableLevels: 3, guestPagingDepth: .fourLevel) == nil)
}

@Test func amdViHostAddressSlotsRoundTripAcrossThreeLevels() {
  let address = UInt64(0x123) << 30 | UInt64(0x145) << 21 | UInt64(0x167) << 12
  guard let slots = X64AmdViHostAddressSlots(iova: address) else {
    Issue.record("valid host I/O address was rejected")
    return
  }
  #expect(slots.level3 == 0x123)
  #expect(slots.level2 == 0x145)
  #expect(slots.level1 == 0x167)
  #expect(slots.iova == address)
  #expect(X64AmdViHostAddressSlots(iova: 0) == nil)
  #expect(X64AmdViHostAddressSlots(iova: address | 1) == nil)
  #expect(X64AmdViHostAddressSlots(iova: UInt64(1) << 39) == nil)
}

@Test func amdViFeatureWidthsAndLevelsUseIndependentArchitecturalFields() {
  let base = (UInt64(1) << 6) | (1 << 4) | (UInt64(1) << 37) | (UInt64(1) << 48)
  guard let twoLevel = X64AmdViFeatures(rawValue: base | UInt64(1) << 14) else {
    Issue.record("valid two-level PASID-table evidence was rejected")
    return
  }
  #expect(twoLevel.twoLevelPASIDTables)
  #expect(twoLevel.guestTableLevels == 1)
  #expect(twoLevel.pasidBits == 1)

  guard let threeLevel = X64AmdViFeatures(rawValue: base | UInt64(2) << 14) else {
    Issue.record("valid three-level PASID-table evidence was rejected")
    return
  }
  #expect(threeLevel.guestTableLevels == 2)

  guard let wideGuestInput = X64AmdViFeatures(rawValue: base | UInt64(2) << 12) else {
    Issue.record("valid guest translation-width evidence was rejected")
    return
  }
  #expect(wideGuestInput.guestTranslationSize == 2)
  #expect(wideGuestInput.pasidBits == 0)

  #expect(X64AmdViFeatures(rawValue: base | UInt64(3) << 14) == nil)
}

@Test func amdViSharedAddressingAdmissionUsesWidthLevelsAndPagingDepthEvidence() {
  let base = (UInt64(1) << 6) | (1 << 4) | (UInt64(1) << 37) | (UInt64(1) << 48)
  guard let fourLevelUnit = X64AmdViFeatures(
    rawValue: base | UInt64(9) << 32 | UInt64(2) << 14)
  else {
    Issue.record("valid shared-addressing feature evidence was rejected")
    return
  }
  #expect(
    fourLevelUnit.admitsSharedAddressing(
      requiredPASIDBits: 10, pasidTableLevels: 2, guestPagingDepth: .fourLevel))
  #expect(
    !fourLevelUnit.admitsSharedAddressing(
      requiredPASIDBits: 10, pasidTableLevels: 0, guestPagingDepth: .fourLevel))
  #expect(
    !fourLevelUnit.admitsSharedAddressing(
      requiredPASIDBits: 11, pasidTableLevels: 2, guestPagingDepth: .fourLevel))
  #expect(
    !fourLevelUnit.admitsSharedAddressing(
      requiredPASIDBits: 10, pasidTableLevels: 2, guestPagingDepth: .fiveLevel))

  guard let fiveLevelUnit = X64AmdViFeatures(
    rawValue: base | UInt64(9) << 32 | UInt64(2) << 14 | UInt64(1) << 12)
  else {
    Issue.record("valid five-level shared-addressing evidence was rejected")
    return
  }
  #expect(
    fiveLevelUnit.admitsSharedAddressing(
      requiredPASIDBits: 10, pasidTableLevels: 2, guestPagingDepth: .fiveLevel))
  #expect(
    fiveLevelUnit.admitsSharedAddressing(
      requiredPASIDBits: 10, pasidTableLevels: 2, guestPagingDepth: .fourLevel))
}

@Test func amdViHostTranslationBuildsWalksAndQuarantinesDetachedFrames() {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 5 * 4096, alignment: 4096)
  defer { backing.deallocate() }
  guard var translation = X64AmdViHostTranslation(
    backing: backing, physical: 0x20_0000)
  else {
    Issue.record("valid AMD-Vi host translation arena was rejected")
    return
  }
  let iova = UInt64(0x123) << 30 | UInt64(0x145) << 21 | UInt64(0x167) << 12
  let frame = UInt64(0x80_0000)
  let inserted = translation.insert(iova: iova, frame: frame, deviceRead: true, deviceWrite: false)
  #expect(inserted)
  let liveState = translation.leafState(iova: iova)
  #expect(liveState == .live(frame: frame, deviceRead: true, deviceWrite: false))
  let duplicate = translation.insert(iova: iova, frame: frame, deviceRead: true, deviceWrite: true)
  #expect(!duplicate)
  let unchangedLiveState = translation.leafState(iova: iova)
  #expect(unchangedLiveState == .live(frame: frame, deviceRead: true, deviceWrite: false))

  let detached = translation.detach(iova: iova)
  #expect(detached == frame)
  let detachedState = translation.leafState(iova: iova)
  #expect(detachedState == .detached(frame: frame))
  let repeatedDetach = translation.detach(iova: iova)
  #expect(repeatedDetach == nil)
  let wrongClear = translation.clearDetached(iova: iova, frame: frame + 4096)
  #expect(wrongClear != true)
  let stillDetachedState = translation.leafState(iova: iova)
  #expect(stillDetachedState == .detached(frame: frame))
  let cleared = translation.clearDetached(iova: iova, frame: frame)
  #expect(cleared == true)
  let vacantState = translation.leafState(iova: iova)
  #expect(vacantState == .vacant)

  let zeroIova = translation.insert(iova: 0, frame: frame, deviceRead: true, deviceWrite: false)
  #expect(!zeroIova)
  let outsideAperture = translation.insert(
    iova: UInt64(1) << 39, frame: frame, deviceRead: true, deviceWrite: false)
  #expect(!outsideAperture)
  let arenaReachable = translation.insert(
    iova: iova, frame: 0x20_0000, deviceRead: true, deviceWrite: false)
  #expect(!arenaReachable)
}

@Test func amdViHostTranslationCrossesTableIndexesWithoutScanningOrAliasing() {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
  defer { backing.deallocate() }
  guard var translation = X64AmdViHostTranslation(
    backing: backing, physical: 0x40_0000)
  else {
    Issue.record("valid AMD-Vi host translation arena was rejected")
    return
  }
  let addresses: [UInt64] = [
    0x1000,
    1 << 21,
    1 << 30,
    (UInt64(1) << 39) - 4096,
  ]
  for (offset, iova) in addresses.enumerated() {
    let frame = UInt64(0x100_0000 + offset * 4096)
    let inserted = translation.insert(iova: iova, frame: frame, deviceRead: true, deviceWrite: true)
    #expect(inserted)
  }
  for (offset, iova) in addresses.enumerated() {
    let frame = UInt64(0x100_0000 + offset * 4096)
    let state = translation.leafState(iova: iova)
    #expect(state == .live(frame: frame, deviceRead: true, deviceWrite: true))
  }
  let emptyState = translation.leafState(iova: 0x2000)
  #expect(emptyState == .vacant)
}

@Test func amdViTranslationOperationCostIsFlatAcrossPopulation() {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
  defer { backing.deallocate() }
  guard var translation = X64AmdViHostTranslation(
    backing: backing, physical: 0x40_0000)
  else {
    Issue.record("valid AMD-Vi host translation arena was rejected")
    return
  }
  // One densely populated leaf table: entries 0...255 of one second-level
  // region stay live for the whole measurement, so a scan of populated
  // siblings would cost more in the late phase than in the early one.
  // 257 slots remain vacant in the same table for the measured rounds.
  let frame = UInt64(0x100_0000)
  let clock = ContinuousClock()
  func roundCost(_ measuredIova: UInt64, rounds: Int) -> Duration {
    clock.measure {
      for _ in 0..<rounds {
        guard translation.insert(iova: measuredIova, frame: frame, deviceRead: true, deviceWrite: true)
        else {
          Issue.record("insert round failed")
          return
        }
        guard case .live = translation.leafState(iova: measuredIova) else {
          Issue.record("inserted leaf was not live")
          return
        }
        guard translation.detach(iova: measuredIova) == frame else {
          Issue.record("detach round failed")
          return
        }
        guard translation.clearDetached(iova: measuredIova, frame: frame) == true else {
          Issue.record("clear round failed")
          return
        }
      }
    }
  }
  // Slot 300 is the measured cell; slots 1...299 of the same 512-entry leaf
  // table are the resident population. IOVA zero is architecturally refused,
  // so the population starts at slot one.
  let measuredIova = UInt64(300) << 12
  let early = roundCost(measuredIova, rounds: 2_000)
  // Populate more than half of the measured leaf table's 512 slots around the
  // measured slot, then drive enough intervening operations that any cost
  // proportional to population or history is visible in the late measurement.
  for slot in UInt64(1)..<UInt64(300) {
    let residentFrame = frame + (slot + 1) * 4096
    guard translation.insert(
      iova: slot << 12, frame: residentFrame, deviceRead: true, deviceWrite: false)
    else {
      Issue.record("resident population insert failed")
      return
    }
  }
  _ = roundCost(measuredIova, rounds: 100_000)
  let late = roundCost(measuredIova, rounds: 2_000)
  print(
    "x64 AMD-Vi translation round: \(early / 2_000) empty, \(late / 2_000) with 299 resident siblings after 100,000 intervening operations"
  )
  #expect(late < early * 8 + .milliseconds(5))
}
