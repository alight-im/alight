import TarwinArchRv64
import Testing

private func remappingCapabilities(extra: UInt64 = 0) -> UInt64 {
  UInt64(0x10)
    | UInt64(1) << 9 | UInt64(1) << 10 | UInt64(1) << 11
    | UInt64(1) << 15
    | UInt64(1) << 17 | UInt64(1) << 18 | UInt64(1) << 19
    | UInt64(1) << 22 | UInt64(1) << 24 | UInt64(1) << 25 | UInt64(1) << 26
    | UInt64(56) << 32
    | UInt64(1) << 38 | UInt64(1) << 39 | UInt64(1) << 40
    | extra
}

private func msiAddress(pattern: UInt64, lowBit: UInt64, bitTwo: UInt64) -> UInt64 {
  (pattern | lowBit | (bitTwo << 2)) << 12
}

@Test func flatMSIWindowUsesArchitecturalExtractionAndExactWidthEvidence() throws {
  let capabilities = try #require(RvIOMMUCapabilities(rawValue: remappingCapabilities()))
  // Mask bits zero and two. Their extracted positions are dense: bit zero
  // feeds index bit zero and bit two feeds index bit one. Pattern bit zero
  // underneath the variable mask must remain canonical zero.
  let pattern: UInt64 = 0x1200
  let window = try #require(RvIOMMUFlatMSIWindow(
    mask: 0b101, pattern: pattern, capabilities: capabilities))
  let fileThree = msiAddress(pattern: pattern, lowBit: 1, bitTwo: 1)
  #expect(window.matches(guestPhysicalAddress: fileThree + 0xabc, capabilities: capabilities))
  #expect(window.entryIndex(guestPhysicalAddress: fileThree, capabilities: capabilities) == 3)
  #expect(window.entryIndex(
    guestPhysicalAddress: msiAddress(pattern: pattern + 0x10, lowBit: 1, bitTwo: 1),
    capabilities: capabilities) == nil)
  #expect(window.entryIndex(
    guestPhysicalAddress: fileThree | (UInt64(1) << (12 + 38)),
    capabilities: capabilities) == nil)

  #expect(RvIOMMUFlatMSIWindow(
    mask: 0b101, pattern: pattern | 1, capabilities: capabilities) == nil)
  #expect(RvIOMMUFlatMSIWindow(
    mask: UInt64(1) << 47, pattern: 0, capabilities: capabilities) == nil)
  #expect(RvIOMMUFlatMSIWindow(
    mask: 0x3ff, pattern: 0, capabilities: capabilities) == nil)
  let withoutFlat = try #require(RvIOMMUCapabilities(
    rawValue: remappingCapabilities() & ~(UInt64(1) << 22)))
  #expect(RvIOMMUFlatMSIWindow(mask: 1, pattern: 0, capabilities: withoutFlat) == nil)
}

@Test func denseTableRootAlignmentPreventsIndexAliasingAtScale() throws {
  let capabilities = try #require(RvIOMMUCapabilities(rawValue: remappingCapabilities()))
  let window = try #require(RvIOMMUFlatMSIWindow(
    mask: 0x1ff, pattern: 0, capabilities: capabilities))
  #expect(window.entryCount == RvIOMMUFlatMSIWindow.maximumEntries)
  #expect(window.pinnedBytes == 8192)
  #expect(!window.validTableRoot(0x1000, capabilities: capabilities))
  #expect(window.validTableRoot(0x2000, capabilities: capabilities))

  // Every dense index is produced in constant time by extraction. The scan
  // here is test evidence, not production lookup behavior: no table operation
  // scans entries to answer an MSI address.
  var seen = InlineArray<8, UInt64>(repeating: 0)
  var index: UInt64 = 0
  while index < 512 {
    let address = index << 12
    let extracted = try #require(window.entryIndex(
      guestPhysicalAddress: address, capabilities: capabilities))
    let bit = UInt64(1) << (UInt64(extracted) & 63)
    let bank = Int(extracted / 64)
    #expect(seen[bank] & bit == 0)
    seen[bank] |= bit
    index += 1
  }
  for bank in 0..<8 { #expect(seen[bank] == UInt64.max) }
}

@Test func installationPublishesMRIFInformationBeforeValidPTEAndInvalidatesExactPage() throws {
  let capabilities = try #require(RvIOMMUCapabilities(
    rawValue: remappingCapabilities(extra: UInt64(1) << 23)))
  let pattern: UInt64 = 0x2200
  let window = try #require(RvIOMMUFlatMSIWindow(
    mask: 0b101, pattern: pattern, capabilities: capabilities))
  var table = try #require(RvIOMMUFlatMSIRemappingTable(
    window: window, physicalRoot: 0x2000_0000, capabilities: capabilities))
  let address = msiAddress(pattern: pattern, lowBit: 1, bitTwo: 0)
  let entry = try #require(RvIOMMUMSITableEntry.memoryResidentInterruptFile(
    mrifPhysical: 0x3200_0000, noticePhysical: 0x3100_0000,
    noticeIdentity: 0x45, capabilities: capabilities))
  let edit = try #require(table.installation(
    entry: entry, atMSIAddress: address, guestSoftContextID: 0x31,
    capabilities: capabilities))
  #expect(edit.writeCount == 2)
  #expect(edit.writes[0]?.byteOffset == 8)
  #expect(edit.writes[0]?.value == entry.mrifInfo)
  #expect(edit.writes[1]?.byteOffset == 0)
  #expect(edit.writes[1]?.value == entry.pte)
  #expect(edit.invalidation.dword0 & 0x3ff == 0x81)
  #expect((edit.invalidation.dword0 >> 33) & 1 == 1)
  #expect((edit.invalidation.dword0 >> 44) & 0xffff == UInt64(0x31))
  #expect(edit.invalidation.dword1 == address >> 2)

  #expect(edit.applyMemoryWrites(to: &table))
  let index = try #require(window.entryIndex(
    guestPhysicalAddress: address, capabilities: capabilities))
  #expect(table.isLive(index))
  #expect(table.entry(index)?.pte == entry.pte)
  #expect(table.entry(index)?.mrifInfo == entry.mrifInfo)
  var divergent = table
  #expect(divergent.writeArchitecturalWord(try #require(RvIOMMUFlatMSITableWrite(
    entryIndex: index, byteOffset: 8, value: entry.mrifInfo ^ 1))))
  #expect(divergent != table)
  #expect(table.installation(
    entry: entry, atMSIAddress: address, guestSoftContextID: 0x31,
    capabilities: capabilities) == nil)
}

@Test func replacementNeverPublishesAValidPTEBeforeItsMRIFInformation() throws {
  let capabilities = try #require(RvIOMMUCapabilities(
    rawValue: remappingCapabilities(extra: UInt64(1) << 23)))
  let pattern: UInt64 = 0x2400
  let window = try #require(RvIOMMUFlatMSIWindow(
    mask: 1, pattern: pattern, capabilities: capabilities))
  var table = try #require(RvIOMMUFlatMSIRemappingTable(
    window: window, physicalRoot: 0x2100_0000, capabilities: capabilities))
  let address = msiAddress(pattern: pattern, lowBit: 1, bitTwo: 0)
  let first = try #require(RvIOMMUMSITableEntry.memoryResidentInterruptFile(
    mrifPhysical: 0x3300_0000, noticePhysical: 0x3400_0000,
    noticeIdentity: 5, capabilities: capabilities))
  let install = try #require(table.installation(
    entry: first, atMSIAddress: address, guestSoftContextID: 2,
    capabilities: capabilities))
  #expect(install.applyMemoryWrites(to: &table))

  let second = try #require(RvIOMMUMSITableEntry.memoryResidentInterruptFile(
    mrifPhysical: 0x3500_0000, noticePhysical: 0x3600_0000,
    noticeIdentity: 9, capabilities: capabilities))
  let edit = try #require(table.replacement(
    entry: second, atMSIAddress: address, guestSoftContextID: 2,
    capabilities: capabilities))
  #expect(edit.writeCount == 3)
  #expect(edit.writes[0]?.byteOffset == 0)
  #expect(edit.writes[0]?.value == 0)
  #expect(edit.writes[1]?.byteOffset == 8)
  #expect(edit.writes[1]?.value == second.mrifInfo)
  #expect(edit.writes[2]?.byteOffset == 0)
  #expect(edit.writes[2]?.value == second.pte)
  #expect(edit.applyMemoryWrites(to: &table))
  let index = try #require(window.entryIndex(
    guestPhysicalAddress: address, capabilities: capabilities))
  #expect(table.entry(index)?.pte == second.pte)
  #expect(table.entry(index)?.mrifInfo == second.mrifInfo)

  let retire = try #require(table.retirement(
    atMSIAddress: address, guestSoftContextID: 2, capabilities: capabilities))
  #expect(retire.writeCount == 2)
  #expect(retire.writes[0]?.byteOffset == 0)
  #expect(retire.writes[0]?.value == 0)
  #expect(retire.writes[1]?.byteOffset == 8)
  #expect(retire.applyMemoryWrites(to: &table))
  #expect(!table.isLive(index))
  #expect(table.entry(index) == nil)
  #expect(table.retirement(
    atMSIAddress: address, guestSoftContextID: 2, capabilities: capabilities) == nil)
  #expect(table.drainProcessedWrites() != nil)
}

@Test func guestDeviceContextPublishesFlatMSIRemappingAndRejectsBareSecondStage() throws {
  let capabilities = try #require(RvIOMMUCapabilities(rawValue: remappingCapabilities()))
  let pattern: UInt64 = 0x2800
  let window = try #require(RvIOMMUFlatMSIWindow(
    mask: 0b101, pattern: pattern, capabilities: capabilities))
  let table = try #require(RvIOMMUFlatMSIRemappingTable(
    window: window, physicalRoot: 0x2200_0000, capabilities: capabilities))
  let control = try #require(RvIOMMUTranslationControl(enableATS: true))
  let context = try #require(RvIOMMUDeviceContext.guestDomainWithFlatMSIRemapping(
    firstStageMode: .sv48, firstStageRoot: 0x2300_0000,
    secondStageMode: .sv48x4, secondStageRoot: 0x2400_0000,
    guestSoftContextID: 0x44, processSoftContextID: 0x123,
    control: control, table: table, capabilities: capabilities))
  #expect(context.msiTablePointer >> 60 == RvIOMMUMSITableMode.flat.rawValue)
  #expect((context.msiTablePointer & ((UInt64(1) << 44) - 1)) << 12 == table.physicalRoot)
  #expect(context.msiAddressMask == window.mask)
  #expect(context.msiAddressPattern == window.pattern)
  #expect(context.words[1] >> 60 == RvIOMMUSecondStageMode.sv48x4.rawValue)
  #expect((context.words[1] >> 44) & 0xffff == UInt64(0x44))

  #expect(RvIOMMUDeviceContext.guestDomainWithFlatMSIRemapping(
    firstStageMode: .sv48, firstStageRoot: 0x2300_0000,
    secondStageMode: .bare, secondStageRoot: 0,
    guestSoftContextID: 0x44, processSoftContextID: 0x123,
    control: control, table: table, capabilities: capabilities) == nil)

  let host = try #require(RvIOMMUDeviceContext.hostDomainWithFlatMSIRemapping(
    firstStageMode: .sv48, firstStageRoot: 0x2500_0000,
    secondStageMode: .sv48x4, secondStageRoot: 0x2600_0000,
    guestSoftContextID: 0x45, processSoftContextID: 0x124,
    control: control, table: table, capabilities: capabilities))
  #expect(host.msiAddressMask == window.mask)
  #expect(host.msiTablePointer == context.msiTablePointer)
  #expect(host.words[1] >> 60 == RvIOMMUSecondStageMode.sv48x4.rawValue)

  let processControl = try #require(RvIOMMUTranslationControl(processDirectory: true))
  #expect(RvIOMMUDeviceContext.hostDomainWithFlatMSIRemapping(
    firstStageMode: .sv48, firstStageRoot: 0x2500_0000,
    secondStageMode: .sv48x4, secondStageRoot: 0x2600_0000,
    guestSoftContextID: 0x45, processSoftContextID: 0x124,
    control: processControl, table: table, capabilities: capabilities) == nil)
}
