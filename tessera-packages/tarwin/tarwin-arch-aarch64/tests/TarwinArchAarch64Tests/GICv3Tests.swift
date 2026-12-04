import Testing
@testable import TarwinArchAarch64

@Test func gicInterruptIDClassificationUsesArchitecturalRanges() {
  #expect(armGICInterruptClass(0) == .sgi)
  #expect(armGICInterruptClass(15) == .sgi)
  #expect(armGICInterruptClass(16) == .ppi)
  #expect(armGICInterruptClass(31) == .ppi)
  #expect(armGICInterruptClass(32) == .spi)
  #expect(armGICInterruptClass(1019) == .spi)
  #expect(armGICInterruptClass(1023) == nil)
  #expect(armGICInterruptClass(1056) == .extendedPPI)
  #expect(armGICInterruptClass(4096) == .extendedSPI)
  #expect(armGICInterruptClass(5119) == .extendedSPI)
  #expect(armGICInterruptClass(5120) == nil)
  #expect(armGICInterruptClass(6143) == nil)
  #expect(armGICInterruptClass(8192) == .lpi)
  #expect(armGICInterruptClass(0x00ff_ffff) == .lpi)
  #expect(armGICInterruptClass(0x0100_0000) == nil)
  #expect(armGICIsSpecialID(1020))
  #expect(armGICIsSpecialID(1023))
  #expect(!armGICIsSpecialID(1024))
  #expect(!armGICIsSpecialID(1027))

  #expect(armGICAcknowledgedGroup1Interrupt(26) == 26)
  #expect(armGICAcknowledgedGroup1Interrupt(8192) == 8192)
  #expect(armGICAcknowledgedGroup1Interrupt(0x00ff_ffff) == 0x00ff_ffff)
  #expect(armGICAcknowledgedGroup1Interrupt(1023) == nil)
  #expect(armGICAcknowledgedGroup1Interrupt(1020) == nil)
  #expect(armGICAcknowledgedGroup1Interrupt(1024) == nil)
  #expect(armGICAcknowledgedGroup1Interrupt(0x0100_0000) == nil)
  #expect(armGICAcknowledgedGroup1Interrupt(UInt64(1) << 32) == nil)

  #expect(armGICCPUInterfaceSeparateDeactivationWrite(current: 0) == 2)
  #expect(armGICCPUInterfaceSeparateDeactivationWrite(current: 0xffff_ffff_ffff_fffd) == 0xffff_ffff_ffff_ffff)
  #expect(armGICCPUInterfaceUsesSeparateDeactivation(2))
  #expect(!armGICCPUInterfaceUsesSeparateDeactivation(0xffff_ffff_ffff_fffd))
}

@Test func gicDistributorTyperDecodesCapabilitiesAndLines() {
  let typer = ArmGICDistributorTyper(rawValue:
    (1 << 26) | (1 << 17) | (1 << 16) | (1 << 8) | (15 << 19) | (3 << 27) | 4)
  #expect(typer.rangeSelectorSupport)
  #expect(typer.supportsLPIs)
  #expect(typer.supportsMessageBasedInterrupts)
  #expect(typer.supportsExtendedSPIs)
  #expect(typer.interruptIDBits == 16)
  #expect(typer.spiCount == 160)
  #expect(typer.extendedSPICount == 128)
  #expect(ArmGICDistributorTyper(rawValue: 0).extendedSPICount == 0)
}

@Test func gicDistributorControlUsesNonSecureArchitecturalBits() {
  // In the non-secure GICD_CTLR view ARE_NS is bit 4. Bits 1 and 0 are the
  // two architectural Group-1 enable controls; Tarwin programs both because
  // affinity-routed non-secure Group 1 is the only group it uses.
  #expect(ArmGICDistributorControl.affinityRoutingNonSecure == 0x10)
  #expect(ArmGICDistributorControl.enableGroup1Affinity == 0x2)
  #expect(ArmGICDistributorControl.enableGroup1 == 0x1)
  #expect(ArmGICDistributorControl.tarwinBase == 0x13)
}

@Test func gicRoutingAndRegisterOffsetsUseInterruptIDIndexing() {
  let affinity = ArmGICAffinity(mpidr: 1 | 2 << 8 | 3 << 16 | 4 << 32 | 1 << 31)
  #expect(affinity.aff0 == 1)
  #expect(affinity.aff1 == 2)
  #expect(affinity.aff2 == 3)
  #expect(affinity.aff3 == 4)
  #expect(armGICRouterValue(affinity, mode: .oneTarget) == 0x0000_0004_0003_0201)
  #expect(armGICRouterValue(affinity, mode: .anyTarget) == 0x0000_0004_8003_0201)

  // Linux and the GIC memory map index IROUTER by architectural interrupt ID;
  // the first SPI (ID 32) is at 0x6100, leaving the SGIs/PPIs' slots unused.
  #expect(armGICRouterOffset(forSPI: 32) == 0x6100)
  #expect(armGICRouterOffset(forSPI: 1019) == 0x6000 + 1019 * 8)
  #expect(armGICRouterOffset(forSPI: 31) == nil)
  #expect(armGICExtendedRouterOffset(forExtendedSPI: 4096) == 0x8000)
  #expect(armGICPriorityOffset(for: 32) == 0x420)
  #expect(armGICPriorityOffset(for: 4096) == 0x2000)
  #expect(armGICDistributorPriorityOffset(for: 32) == 0x420)
  #expect(armGICDistributorPriorityOffset(for: 4096) == 0x2000)
  #expect(armGICDistributorPriorityOffset(for: 0) == nil)
  #expect(armGICDistributorPriorityOffset(for: 16) == nil)
  #expect(armGICDistributorPriorityOffset(for: 1056) == nil)
}

@Test func gicIndexedAndConfigurationFieldsAreExact() {
  let bit63 = armGICIndexedBit(63)
  #expect(bit63?.word == 1)
  #expect(bit63?.mask == 0x8000_0000)
  let enable = armGICIndexedOffset(base: .enableSet, id: 63)
  #expect(enable?.offset == 0x104)
  #expect(enable?.mask == 0x8000_0000)

  // Extended SPI enable registers are zero-based. In particular indices
  // 1020...1023 (IDs 5116...5119) are valid even though those same numbers
  // are special/reserved architectural INTIDs outside the extended range.
  #expect(armGICEnableOffset(for: 4096, enabled: true)?.offset == 0x1200)
  #expect(armGICEnableOffset(for: 4096, enabled: true)?.mask == 1)
  #expect(armGICEnableOffset(for: 5116, enabled: true)?.offset == 0x1200 + 31 * 4)
  #expect(armGICEnableOffset(for: 5116, enabled: true)?.mask == 1 << 28)
  #expect(armGICEnableOffset(for: 5119, enabled: false)?.offset == 0x1400 + 31 * 4)
  #expect(armGICEnableOffset(for: 5119, enabled: false)?.mask == 0x8000_0000)
  #expect(armGICEnableOffset(for: 5120, enabled: true) == nil)
  #expect(armGICEnableOffset(for: 8192, enabled: true) == nil)
  #expect(armGICZeroBasedIndexedBit(1023).word == 31)
  #expect(armGICZeroBasedIndexedBit(1023).mask == 0x8000_0000)

  #expect(armGICConfigurationWrite(current: 0xffff_ffff, indexInWord: 2, trigger: .level) == 0xffff_ffcf)
  #expect(armGICConfigurationWrite(current: 0, indexInWord: 2, trigger: .edge) == 0x20)
  #expect(armGICConfigurationWrite(current: 0, indexInWord: 16, trigger: .edge) == nil)
}

@Test func gicRedistributorEncodingUsesArchitecturalBits() {
  #expect(ArmGICRedistributorWaker.processorSleep == 2)
  #expect(ArmGICRedistributorWaker.childrenAsleep == 4)
  #expect(ArmGICRedistributorWaker.wakeWrite(current: 0xffff) == 0xfffd)
  #expect(ArmGICRedistributorWaker.sleepWrite(current: 0xfffd) == 0xffff)
  #expect(!ArmGICRedistributorWaker.isAwake(4))
  #expect(ArmGICRedistributorWaker.isAwake(0))

  let prop = armGICRPropertiesBase(physical: 0x1234_5000, idBits: 16)
  #expect(prop != nil)
  #expect(prop! & 0x000f_ffff_ffff_f000 == 0x1234_5000)
  #expect(prop! & 0x1f == 15)
  #expect((prop! >> 7) & 7 == ArmGICCacheability.readWriteAllocateWriteBack.rawValue)
  #expect((prop! >> 56) & 7 == ArmGICCacheability.readWriteAllocateWriteBack.rawValue)
  #expect((prop! >> 10) & 3 == ArmGICShareability.innerShareable.rawValue)
  #expect(armGICRPropertiesBase(physical: 0x1234_5800, idBits: 16) == nil)
  #expect(armGICRPropertiesBase(physical: 0x1234_5000, idBits: 0) == nil)
  #expect(armGICRPropertiesBase(physical: 0x1234_5000, idBits: 13) == nil)
  #expect(armGICRPropertiesBase(physical: 0x1234_5000, idBits: 33) == nil)

  let pend = armGICRPendingBase(physical: 0x1234_0000, passZero: true)
  #expect(pend != nil)
  #expect(pend! & (1 << 62) != 0)
  #expect(pend! & 0x000f_ffff_ffff_0000 == 0x1234_0000)
  #expect(armGICRPendingBase(physical: 0x1234_8000, passZero: true) == nil)

  #expect(ArmGICLPIProperty.value(priority: 0xa0, enabled: true) == 0xa3)
  #expect(ArmGICLPIProperty.value(priority: 0xa4, enabled: true) == 0xa7)
  #expect(ArmGICLPIProperty.value(priority: 0xa4, enabled: false) == 0xa6)
  #expect(ArmGICLPIProperty.value(priority: 0xa1, enabled: true) == nil)
  #expect(ArmGICLPIProperty.value(priority: 0xa2, enabled: true) == nil)
  #expect(ArmGICLPIProperty.value(priority: 0xa3, enabled: true) == nil)
}

@Test func lpiConfigurationTableMasksExactIDsAndPreservesPriority() throws {
  #expect(armGICLPIConfigurationMinimumBytes(interruptIDBits: 14) == 8192)
  #expect(armGICLPIConfigurationMinimumBytes(interruptIDBits: 15) == 24_576)
  #expect(armGICLPIConfigurationMinimumBytes(interruptIDBits: 13) == nil)
  #expect(armGICLPIConfigurationMinimumBytes(interruptIDBits: 33) == nil)

  #expect(armGICLPIConfigurationOffset(interrupt: 8192, interruptIDBits: 14) == 0)
  #expect(armGICLPIConfigurationOffset(interrupt: 16_383, interruptIDBits: 14) == 8191)
  #expect(armGICLPIConfigurationOffset(interrupt: 16_384, interruptIDBits: 14) == nil)
  #expect(armGICLPIConfigurationOffset(interrupt: 16_384, interruptIDBits: 15) == 8192)
  #expect(armGICLPIConfigurationOffset(interrupt: 1023, interruptIDBits: 14) == nil)
  #expect(armGICLPIConfigurationOffset(interrupt: 5119, interruptIDBits: 14) == nil)
  #expect(armGICLPIConfigurationOffset(interrupt: 8192, interruptIDBits: 13) == nil)

  var backing = [UInt8](repeating: 0xa2, count: 8192)
  backing.withUnsafeMutableBufferPointer { bytes in
    guard var table = ArmGICLPIConfigurationTable(bytes: bytes, interruptIDBits: 14) else {
      Issue.record("valid LPI configuration table rejected")
      return
    }
    let initial = table.read(8192)
    let firstWrite = table.write(8192, priority: 0xa0, enabled: true)
    let enabledByte = table.read(8192)
    let maskedByte = table.setEnabled(8192, enabled: false)
    let maskedReadback = table.read(8192)
    let unmaskedByte = table.setEnabled(8192, enabled: true)
    let unmaskedReadback = table.read(8192)
    let lastWrite = table.write(16_383, priority: 0x24, enabled: false)
    let lastEnabledByte = table.setEnabled(16_383, enabled: true)
    let lastReadback = table.read(16_383)
    let firstAddress = table.memoryAddress(for: 8192)
    let lastAddress = table.memoryAddress(for: 16_383)
    let outsideRead = table.read(16_384)
    let outsideMask = table.setEnabled(16_384, enabled: true)
    let overlappingPriorityWrite = table.write(8192, priority: 0xa1, enabled: true)

    #expect(initial == 0xa2)
    #expect(firstWrite)
    #expect(enabledByte == 0xa3)
    #expect(maskedByte == 0xa2)
    #expect(maskedReadback == 0xa2)
    #expect(unmaskedByte == 0xa3)
    #expect(unmaskedReadback == 0xa3)
    #expect(lastWrite)
    #expect(lastEnabledByte == 0x27)
    #expect(lastReadback == 0x27)
    #expect(firstAddress != nil)
    #expect(lastAddress == firstAddress! + 8191)
    #expect(outsideRead == nil)
    #expect(outsideMask == nil)
    #expect(!overlappingPriorityWrite)
  }

  var short = [UInt8](repeating: 0, count: 8191)
  short.withUnsafeMutableBufferPointer { bytes in
    if case .some = ArmGICLPIConfigurationTable(bytes: bytes, interruptIDBits: 14) {
      Issue.record("short LPI configuration table accepted")
    }
  }
}

@Test func redistributorTyperDecodesDirectLPIEvidenceExactly() {
  let plain = ArmGICRedistributorTyper(rawValue: 0)
  #expect(!plain.supportsPhysicalLPIs)
  #expect(!plain.supportsDirectLPIInvalidationBit)
  #expect(plain.privatePeripheralInterruptCount == 16)

  let rich = ArmGICRedistributorTyper(
    rawValue: 1 | 1 << 1 | 1 << 3 | 1 << 4 | 1 << 7 | UInt64(0x1234) << 8 | 2 << 24 | 2 << 27)
  #expect(rich.supportsPhysicalLPIs)
  #expect(rich.supportsVirtualLPIs)
  #expect(rich.supportsDirectLPIInvalidationBit)
  #expect(rich.isLastRedistributor)
  #expect(rich.reportsRVPEID)
  #expect(rich.cpuNumber == 0x1234)
  #expect(rich.commonLPIAffinity == 2)
  #expect(rich.privatePeripheralInterruptCount == 80)
  #expect(ArmGICRedistributorTyper(rawValue: 3 << 27).privatePeripheralInterruptCount == nil)

  // The PPInum encoding bounds which architectural extended-PPI INTIDs have
  // register state. Encoding 1 adds the first thirty-two extended PPIs and
  // encoding 2 the whole sixty-four-ID range; reserved evidence fails closed.
  let noExtended = ArmGICRedistributorTyper(rawValue: 0)
  let halfExtended = ArmGICRedistributorTyper(rawValue: 1 << 27)
  let allExtended = ArmGICRedistributorTyper(rawValue: 2 << 27)
  let reservedExtended = ArmGICRedistributorTyper(rawValue: 3 << 27)
  #expect(armGICPrivateInterruptImplemented(0, typer: noExtended))
  #expect(armGICPrivateInterruptImplemented(31, typer: noExtended))
  #expect(!armGICPrivateInterruptImplemented(1056, typer: noExtended))
  #expect(armGICPrivateInterruptImplemented(1087, typer: halfExtended))
  #expect(!armGICPrivateInterruptImplemented(1088, typer: halfExtended))
  #expect(armGICPrivateInterruptImplemented(1119, typer: allExtended))
  #expect(!armGICPrivateInterruptImplemented(16, typer: reservedExtended))
  #expect(!armGICPrivateInterruptImplemented(32, typer: allExtended))
  #expect(!armGICPrivateInterruptImplemented(8192, typer: allExtended))

  // Private register files are contiguous across SGIs, ordinary PPIs and
  // extended PPIs: the first extended PPI is bit 0 of word 1 and the last is
  // bit 31 of word 2. IDs that are not private have no such bit.
  #expect(armGICPrivateRegisterBit(0)?.word == 0)
  #expect(armGICPrivateRegisterBit(31)?.mask == 0x8000_0000)
  #expect(armGICPrivateRegisterBit(1056)?.word == 1)
  #expect(armGICPrivateRegisterBit(1056)?.mask == 1)
  #expect(armGICPrivateRegisterBit(1119)?.word == 2)
  #expect(armGICPrivateRegisterBit(1119)?.mask == 0x8000_0000)
  #expect(armGICPrivateRegisterBit(32) == nil)
  #expect(armGICPrivateRegisterBit(4096) == nil)

  #expect(armGICSupportsDirectLPIInvalidation(typer: rich, control: 0))
  let irOnly = ArmGICRedistributorTyper(rawValue: 0)
  #expect(
    armGICSupportsDirectLPIInvalidation(
      typer: irOnly, control: ArmGICRedistributorControl.implementationDefinedResponse))
  #expect(!armGICSupportsDirectLPIInvalidation(typer: irOnly, control: 0))
  #expect(armGICSupportsDirectLPIInvalidation(typer: ArmGICRedistributorTyper(rawValue: 1 << 7), control: 0))
}

@Test func itsRegisterEncodingsPlaceEveryFieldArchitecturally() {
  let commandBase = armGICITSCommandBase(physical: 0x2000_0000, pages: 16)
  #expect(commandBase != nil)
  #expect(commandBase! & (1 << 63) != 0)
  #expect(commandBase! & 0x000f_ffff_ffff_f000 == 0x2000_0000)
  #expect(commandBase! & 0xff == 15)
  #expect((commandBase! >> 59) & 7 == ArmGICCacheability.readWriteAllocateWriteBack.rawValue)
  #expect((commandBase! >> 53) & 7 == ArmGICCacheability.readWriteAllocateWriteBack.rawValue)
  #expect((commandBase! >> 10) & 3 == ArmGICShareability.innerShareable.rawValue)
  #expect(armGICITSCommandBase(physical: 0x2000_0800, pages: 16) == nil)

  let table = armGICITSTableBase(
    type: .device, physical: 0x4000_0000, entrySize: 16, pages: 8, pageSize: .page16K)
  #expect(table != nil)
  #expect(table! & (1 << 63) != 0)
  #expect((table! >> 56) & 7 == ArmGICITSTableType.device.rawValue)
  #expect((table! >> 48) & 0x1f == 15)
  #expect(table! & 0x0000_ffff_ffff_f000 == 0x4000_0000)
  #expect((table! >> 8) & 3 == ArmGICPageSize.page16K.rawValue)
  #expect(table! & 0xff == 7)
  #expect(armGICITSTableBase(
    type: .device, physical: 0x4000_2000, entrySize: 16, pages: 8, pageSize: .page16K) == nil)

  // Four- and sixteen-KiB table pages encode low address bits [15:12] in
  // place. The older direct-mask form must not discard them.
  let smallPageTable = armGICITSTableBase(
    type: .device, physical: 0x4000_5000, entrySize: 16, pages: 8, pageSize: .page4K)
  #expect(smallPageTable != nil)
  #expect(smallPageTable! & 0x0000_ffff_ffff_f000 == 0x4000_5000)

  // Sixty-four-KiB tables are the only form carrying PA bits [51:48]; those
  // bits live in register bits [15:12]. The count field accepts 256 pages.
  let widePhysical = UInt64(0x0008_0000_0001_0000)
  let wideTable = armGICITSTableBase(
    type: .device, physical: widePhysical, entrySize: 16, pages: 256, pageSize: .page64K)
  #expect(wideTable != nil)
  #expect(wideTable! & 0x0000_ffff_ffff_0000 == widePhysical & 0x0000_ffff_ffff_0000)
  #expect(wideTable! & 0xf000 == 0x8000)
  #expect(wideTable! & 0xff == 0xff)
  #expect(armGICITSTableBase(
    type: .device, physical: widePhysical, entrySize: 16, pages: 256, pageSize: .page4K) == nil)
  #expect(armGICITSTableBase(
    type: .device, physical: 0x4000_0000, entrySize: 16, pages: 257, pageSize: .page16K) == nil)
  #expect(armGICITSCommandBase(physical: 0x2000_0000, pages: 256)! & 0xff == 0xff)
  #expect(armGICITSCommandBase(physical: 0x2000_0000, pages: 257) == nil)

  let typer = ArmGICITSTyper(rawValue: 3 | (15 << 4) | (13 << 8) | (17 << 13) | 1 << 19 | 44 << 24)
  #expect(typer.supportsPhysicalLPIs)
  #expect(typer.supportsVirtualLPIs)
  #expect(typer.ittEntrySize == 16)
  #expect(typer.interruptIDBits == 14)
  #expect(typer.deviceIDBits == 18)
  #expect(typer.targetsArePhysicalAddresses)
  #expect(typer.hardwareCollectionCount == 44)
}

@Test func itsCommandEncodingMatchesTheArchitectureQueueFormat() {
  let mapd = armITSMapDeviceCommand(
    device: 0xdead_beef, interruptTranslationTablePhysical: 0x1234_5600,
    entriesLog2: 5, valid: true)
  #expect(mapd == ArmITSCommand(
    word0: 0xdead_beef_0000_0008,
    word1: 4,
    word2: 0x8000_0000_1234_5600,
    word3: 0))
  #expect(armITSMapDeviceCommand(
    device: 1, interruptTranslationTablePhysical: 0x1234_5680,
    entriesLog2: 5, valid: true) == nil)
  #expect(armITSMapDeviceCommand(
    device: 1, interruptTranslationTablePhysical: 0x1234_5600,
    entriesLog2: 0, valid: true) == nil)
  #expect(armITSMapDeviceCommand(
    device: 1, interruptTranslationTablePhysical: 0x1234_5600,
    entriesLog2: 32, valid: true)?.word1 == 31)
  #expect(armITSMapDeviceCommand(
    device: 1, interruptTranslationTablePhysical: 0x1234_5600,
    entriesLog2: 33, valid: true) == nil)

  let mapc = armITSMapCollectionCommand(collection: 7, targetRedistributor: 0x080a_0000, valid: true)
  #expect(mapc == ArmITSCommand(
    word0: 0x09,
    word1: 0,
    word2: 0x8000_0000_080a_0007,
    word3: 0))
  #expect(armITSMapCollectionCommand(collection: 7, targetRedistributor: 0x080a_8000, valid: true) == nil)

  let mapti = armITSMapEventCommand(device: 1, event: 9, physicalInterrupt: 8193, collection: 3)
  #expect(mapti == ArmITSCommand(
    word0: 0x0000_0001_0000_000a,
    word1: 0x0000_2001_0000_0009,
    word2: 3,
    word3: 0))
  #expect(armITSMapEventCommand(device: 1, event: 9, physicalInterrupt: 1023, collection: 3) == nil)

  #expect(armITSDiscardCommand(device: 2, event: 4) == ArmITSCommand(
    word0: 0x0000_0002_0000_000f, word1: 4, word2: 0, word3: 0))
  #expect(armITSInvalidateAllCommand(collection: 5) == ArmITSCommand(
    word0: 0x0d, word1: 0, word2: 5, word3: 0))
  #expect(armITSSynchronizeCommand(targetRedistributor: 0x080a_0000) == ArmITSCommand(
    word0: 0x05, word1: 0, word2: 0x0000_0000_080a_0000, word3: 0))
  #expect(armITSSynchronizeCommand(targetRedistributor: 0x080a_8000) == nil)
}

@Test func sgiOperandsEncodeIPIRoutingExactlyAndFailClosed() {
  let clustered = ArmGICAffinity(aff0: 0x2f, aff1: 0x11, aff2: 0x22, aff3: 0x33)
  #expect(
    armGICSGI1RTargetListValue(
      interrupt: 9, affinity: clustered!, targetList: 0x8000,
      rangeSelectorsSupported: true) == 0x0033_2022_0911_8000)
  #expect(
    armGICSGI1RSingleTargetValue(
      interrupt: 9, affinity: clustered!, rangeSelectorsSupported: true) == 0x0033_2022_0911_8000)
  #expect(
    armGICSGI1RSingleTargetValue(
      interrupt: 9, affinity: clustered!, rangeSelectorsSupported: false) == nil)
  #expect(
    armGICSGI1RTargetListValue(
      interrupt: 9, affinity: clustered!, targetList: 0,
      rangeSelectorsSupported: true) == nil)
  #expect(
    armGICSGI1RSingleTargetValue(
      interrupt: 16, affinity: clustered!, rangeSelectorsSupported: true) == nil)

  let baseRange = ArmGICAffinity(aff0: 5, aff1: 2, aff2: 3, aff3: 4)
  #expect(
    armGICSGI1RSingleTargetValue(
      interrupt: 7, affinity: baseRange!, rangeSelectorsSupported: false) == 0x0004_0003_0702_0020)
  #expect(armGICSGI1RBroadcastValue(interrupt: 15) == 0x0000_0100_0f00_0000)
  #expect(armGICSGI1RBroadcastValue(interrupt: 16) == nil)
}
