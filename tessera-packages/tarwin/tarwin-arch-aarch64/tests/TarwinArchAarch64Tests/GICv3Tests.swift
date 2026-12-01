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
  #expect(armGICInterruptClass(8192) == .lpi)
  #expect(armGICInterruptClass(0x00ff_ffff) == .lpi)
  #expect(armGICInterruptClass(0x0100_0000) == nil)
  #expect(armGICIsSpecialID(1023))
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
}

@Test func gicIndexedAndConfigurationFieldsAreExact() {
  let bit63 = armGICIndexedBit(63)
  #expect(bit63?.word == 1)
  #expect(bit63?.mask == 0x8000_0000)
  let enable = armGICIndexedOffset(base: .enableSet, id: 63)
  #expect(enable?.offset == 0x104)
  #expect(enable?.mask == 0x8000_0000)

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

  let pend = armGICRPendingBase(physical: 0x1234_0000, passZero: true)
  #expect(pend != nil)
  #expect(pend! & (1 << 62) != 0)
  #expect(pend! & 0x000f_ffff_ffff_0000 == 0x1234_0000)
  #expect(armGICRPendingBase(physical: 0x1234_8000, passZero: true) == nil)

  #expect(ArmGICLPIProperty.value(priority: 0xa0, enabled: true) == 0xa3)
  #expect(ArmGICLPIProperty.value(priority: 0xa1, enabled: true) == nil)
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
  #expect(table! & 0x0000_ffff_ffff_0000 == 0x4000_0000)
  #expect((table! >> 8) & 3 == ArmGICPageSize.page16K.rawValue)
  #expect(table! & 0xff == 7)
  #expect(armGICITSTableBase(
    type: .device, physical: 0x4000_2000, entrySize: 16, pages: 8, pageSize: .page16K) == nil)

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
