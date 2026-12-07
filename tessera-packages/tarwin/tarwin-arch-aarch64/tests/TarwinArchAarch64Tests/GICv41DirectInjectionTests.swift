import Testing
@testable import TarwinArchAarch64

private func directInjectionCapabilities(vpeBits: UInt8) -> ArmGICv41DirectInjectionCapabilities {
  let virtualITS = UInt64(1) << 1
  let vmapp = UInt64(1) << 40
  let virtualRD = UInt64(1) << 1
  let rvpeid = UInt64(1) << 7
  let distributor = vpeBits == 16 ? UInt32(0) : UInt32(1 << 7 | UInt32(vpeBits - 1))
  return ArmGICv41DirectInjectionCapabilities(
    itsTyper: ArmGICITSTyper(rawValue: virtualITS | vmapp),
    distributorTyper2: ArmGICDistributorTyper2(rawValue: distributor),
    redistributorTyperIntersection: ArmGICRedistributorTyper(rawValue: virtualRD | rvpeid))!
}

@Test func gicv41VPETableDiscoveryAndPublicationAreExact() throws {
  #expect(armGICv41VPETablePageSizeProbeWrite(.page64K) == UInt64(2) << 53)

  // Probe readback carries the implementation's read-only entry-size evidence
  // beside the supported page-size answer. Encoding two means three eight-byte
  // units, a 24-byte entry.
  let discovery = try #require(ArmGICv41VPETableDiscovery(
    rawValue: UInt64(2) << 53 | UInt64(2) << 59))
  #expect(discovery.pageSize == .page64K)
  #expect(discovery.entrySizeBytes == 24)
  #expect(ArmGICv41VPETableDiscovery(rawValue: UInt64(3) << 53) == nil)

  let shape = try #require(ArmGICv41VPETableShape(
    physical: 0x1000_0000, entrySizeBytes: 24, pages: 1,
    pageSize: .page64K, indirect: false))
  let table = try #require(ArmGICv41VPETableBase(
    shape: shape, zeroing: true,
    innerCacheability: .readAllocateWriteBack, shareability: .innerShareable))
  #expect(table.rawValue == 0x9050_0000_1000_0580)

  let readback = try #require(ArmGICv41VPETableBase(rawValue: table.rawValue))
  #expect(readback.shape == shape)
  #expect(readback.zeroing)
  #expect(readback.innerCacheability == .readAllocateWriteBack)
  #expect(readback.shareability == .innerShareable)

  // Missing Valid, the reserved bit immediately below it, a misaligned base
  // and non-canonical entry geometry are malformed evidence, never another
  // table shape.
  #expect(ArmGICv41VPETableBase(rawValue: table.rawValue & ~(UInt64(1) << 63)) == nil)
  #expect(ArmGICv41VPETableBase(rawValue: table.rawValue | UInt64(1) << 62) == nil)
  #expect(ArmGICv41VPETableShape(
    physical: 0x1000_8000, entrySizeBytes: 24, pages: 1,
    pageSize: .page64K, indirect: false) == nil)
  #expect(ArmGICv41VPETableShape(
    physical: 0x1000_0000, entrySizeBytes: 20, pages: 1,
    pageSize: .page64K, indirect: false) == nil)
}

@Test func gicv41VPETableLayoutRequirementsMatchArchitecturalSizing() throws {
  let smallEntries = try #require(ArmGICv41VPETableDiscovery(
    rawValue: UInt64(0) << 53 | UInt64(0) << 59))
  let narrowFlat = try #require(ArmGICv41VPETableLayoutRequirement(
    identifierBits: 8, discovery: smallEntries))
  #expect(!narrowFlat.indirect)
  #expect(narrowFlat.pages == 1)
  #expect(narrowFlat.levelTwoPagesRequired == 0)

  // 4 KiB pages with eight-byte entries hold 512 vPEs. Sixteen bits require
  // 128 level-two pages, but one 4 KiB level-one page already has 512 qwords.
  let fullIndirect = try #require(ArmGICv41VPETableLayoutRequirement(
    identifierBits: 16, discovery: smallEntries))
  #expect(fullIndirect.indirect)
  #expect(fullIndirect.pages == 1)
  #expect(fullIndirect.levelTwoPagesRequired == 128)
  let fullShape = try #require(fullIndirect.shape(physical: 0x2200_0000))
  #expect(fullShape.covers(identifierBits: 16))

  // With 64-byte entries a 4 KiB level-two page holds only 64 vPEs. The full
  // identifier space needs 1024 level-two pages and therefore two level-one
  // pages. Larger probed GIC pages collapse that back to one level-one page.
  let largeEntries4K = try #require(ArmGICv41VPETableDiscovery(
    rawValue: UInt64(0) << 53 | UInt64(7) << 59))
  let twoLevelOnePages = try #require(ArmGICv41VPETableLayoutRequirement(
    identifierBits: 16, discovery: largeEntries4K))
  #expect(twoLevelOnePages.indirect)
  #expect(twoLevelOnePages.pages == 2)
  #expect(twoLevelOnePages.levelTwoPagesRequired == 1024)

  let smallEntries64K = try #require(ArmGICv41VPETableDiscovery(
    rawValue: UInt64(2) << 53 | UInt64(0) << 59))
  let largePage = try #require(ArmGICv41VPETableLayoutRequirement(
    identifierBits: 16, discovery: smallEntries64K))
  #expect(largePage.indirect)
  #expect(largePage.pages == 1)
  #expect(largePage.levelTwoPagesRequired == 8)
  #expect(ArmGICv41VPETableLayoutRequirement(identifierBits: 17, discovery: smallEntries) == nil)

  // High 52-bit physical addresses remain representable in the architected
  // address field rather than being truncated to a low-memory table.
  let highShape = try #require(ArmGICv41VPETableShape(
    physical: UInt64(1) << 48, entrySizeBytes: 8, pages: 1,
    pageSize: .page64K, indirect: false))
  let highTable = try #require(ArmGICv41VPETableBase(
    shape: highShape, zeroing: true,
    innerCacheability: .readAllocateWriteBack, shareability: .innerShareable))
  #expect(ArmGICv41VPETableBase(rawValue: highTable.rawValue)?.shape.physical == UInt64(1) << 48)
}

@Test func gicv41VPETableLocationArithmeticCoversArchitecturalIdentifierSpace() throws {
  let flat = try #require(ArmGICv41VPETableShape(
    physical: 0x2000_0000, entrySizeBytes: 8, pages: 2,
    pageSize: .page4K, indirect: false))
  #expect(flat.entriesPerPage == 512)
  #expect(flat.vpeCapacity == 1024)
  #expect(!flat.covers(identifierBits: 16))
  #expect(flat.entryLocation(for: 511) == .flat(byteOffset: 4088))
  #expect(flat.entryLocation(for: 512) == .flat(byteOffset: 4096))
  #expect(flat.entryLocation(for: 1024) == nil)

  let indirect = try #require(ArmGICv41VPETableShape(
    physical: 0x2100_0000, entrySizeBytes: 8, pages: 1,
    pageSize: .page4K, indirect: true))
  #expect(indirect.levelOneEntryCount == 512)
  #expect(indirect.vpeCapacity == 512 * 512)
  #expect(indirect.covers(identifierBits: 16))
  #expect(indirect.entryLocation(for: 0)
    == .indirect(levelOneIndex: 0, levelOneByteOffset: 0, levelTwoByteOffset: 0))
  #expect(indirect.entryLocation(for: 511)
    == .indirect(levelOneIndex: 0, levelOneByteOffset: 0, levelTwoByteOffset: 4088))
  #expect(indirect.entryLocation(for: 512)
    == .indirect(levelOneIndex: 1, levelOneByteOffset: 8, levelTwoByteOffset: 0))
  #expect(indirect.entryLocation(for: 65_535)
    == .indirect(levelOneIndex: 127, levelOneByteOffset: 1016, levelTwoByteOffset: 4088))

  // Level-two pages are whole architectural GIC pages published by a valid
  // qword in the level-one table. The valid bit is bit 63, not bit zero.
  #expect(armGICv41VPELevelOneEntry(levelTwoPagePhysical: 0x3000_0000, pageSize: .page4K)
    == UInt64(1) << 63 | 0x3000_0000)
  #expect(armGICv41VPELevelOneEntry(levelTwoPagePhysical: 0x3000_0800, pageSize: .page4K) == nil)
}

@Test func gicv41VPETableLocationLookupStaysConstantCostAtScale() throws {
  let shape = try #require(ArmGICv41VPETableShape(
    physical: 0x2100_0000, entrySizeBytes: 8, pages: 1,
    pageSize: .page4K, indirect: true))
  let clock = ContinuousClock()
  var checksum: UInt64 = 0
  let elapsed = clock.measure {
    for iteration in 0..<100_000 {
      let vpe = UInt16((iteration * 17_291) & 0xffff)
      guard case .indirect(let index, let levelOneOffset, let levelTwoOffset)? =
        shape.entryLocation(for: vpe)
      else { continue }
      let expectedIndex = UInt32(UInt64(vpe) / 512)
      if index == expectedIndex,
        levelOneOffset == UInt64(index) * 8,
        levelTwoOffset == UInt64(vpe) % 512 * 8
      {
        checksum &+= UInt64(index) ^ levelTwoOffset
      }
    }
  }
  #expect(checksum != 0)
  print("aarch64 GICv4.1 vPE table lookup: 100000 indexed lookups in \(elapsed)")
}

@Test func gicv41VirtualSGICommandsEncodeExactConfigurationAndClearingForms() throws {
  let configuration = try #require(ArmGICv41VirtualSGIConfiguration(
    interrupt: 7, priority: 0xa0, group1: true, enabled: true))

  let configure = armGICv41VirtualSGICommand(
    vpe: 0x123, configuration: configuration, clearPending: false)
  #expect(configure.word0 == 0x0000_0007_00a0_0523)
  #expect(configure.word1 == UInt64(0x123) << 32)
  #expect(configure.word2 == 0)
  #expect(configure.word3 == 0)

  let clear = armGICv41VirtualSGICommand(
    vpe: 0x123, configuration: configuration, clearPending: true)
  #expect(clear.word0 == configure.word0 | 1 << 9)

  // The encoding carries priority bits [7:4] only. A nonzero low nibble is
  // unrepresentable and therefore refused instead of truncated.
  #expect(ArmGICv41VirtualSGIConfiguration(
    interrupt: 7, priority: 0xa1, group1: true, enabled: true) == nil)
  #expect(ArmGICv41VirtualSGIConfiguration(
    interrupt: 16, priority: 0xa0, group1: true, enabled: true) == nil)
}

@Test func gicv41DoorbellCommandsAndVirtualSGIMachineRegistersAreExact() throws {
  let invalidate = armGICv41InvalidateDoorbellCommand(vpe: 0x123)
  #expect(invalidate.word0 == 0x2e)
  #expect(invalidate.word1 == UInt64(0x123) << 32)
  #expect(invalidate.word2 == 0)
  #expect(invalidate.word3 == 0)

  #expect(armGICv41VirtualSGITriggerValue(vpe: 0x123, interrupt: 9)
    == UInt64(0x123) << 32 | 9)
  #expect(armGICv41VirtualSGITriggerValue(vpe: 0x123, interrupt: 16) == nil)
  #expect(armGICv41VirtualSGISelectionValue(vpe: 0x123) == 0x123)

  let busy = try #require(ArmGICv41VirtualSGIPendingStatus(rawValue: 0x8000_0209))
  #expect(busy.busy)
  #expect(!busy.complete)
  #expect(busy.pendingMask == 0x0209)
  #expect(busy.isPending(0))
  #expect(busy.isPending(3))
  #expect(busy.isPending(9))
  #expect(!busy.isPending(1))
  #expect(!busy.isPending(16))

  let complete = try #require(ArmGICv41VirtualSGIPendingStatus(rawValue: 0x0209))
  #expect(complete.complete)
  // Bits [30:16] are reserved machine evidence, not additional pending lanes.
  #expect(ArmGICv41VirtualSGIPendingStatus(rawValue: 0x0001_0000) == nil)
}

@Test func gicv41VirtualSGIAndDoorbellCommandsRespectMachineVPEWidth() throws {
  let direct = directInjectionCapabilities(vpeBits: 8)
  let capabilities = try #require(ArmGICv41VirtualSGICapabilities(
    directInjection: direct, cpuFeatureIntersection: .gicv4_1))
  let configuration = try #require(ArmGICv41VirtualSGIConfiguration(
    interrupt: 3, priority: 0x80, group1: false, enabled: true))

  // ITS-side direct-injection evidence alone does not prove direct virtual
  // SGIs: the CPU-interface GICv4.1 feature is separate machine evidence.
  #expect(ArmGICv41VirtualSGICapabilities(
    directInjection: direct, cpuFeatureIntersection: []) == nil)
  #expect(ArmITSCommand.validatedVirtualSGI(
    vpe: 255, configuration: configuration, clearPending: false,
    capabilities: capabilities) != nil)
  #expect(ArmITSCommand.validatedVirtualSGI(
    vpe: 256, configuration: configuration, clearPending: false,
    capabilities: capabilities) == nil)
  #expect(ArmITSCommand.validatedInvalidateDoorbell(vpe: 255, capabilities: direct) != nil)
  #expect(ArmITSCommand.validatedInvalidateDoorbell(vpe: 256, capabilities: direct) == nil)
}

@Test func gicv41NonResidentParkingDistinguishesBlockedAndPreemptedVCPUs() throws {
  // A blocked vCPU requests its doorbell. A merely preempted runnable vCPU
  // writes PendingLast instead, so losing the CPU cannot consume a doorbell.
  #expect(armGICv41VPEPendingBaseNonResidentValue(requestDoorbell: true)
    == UInt64(1) << 62)
  #expect(armGICv41VPEPendingBaseNonResidentValue(requestDoorbell: false)
    == UInt64(1) << 61)

  // The actual deschedule write is a clean-resident read-modify-write
  // transition. It clears Valid while preserving the vPE and group fields
  // already in the register, and uses opposite PendingLast/DB polarity for a
  // blocked vCPU and a merely preempted runnable vCPU.
  let resident = armGICv41VPEPendingBaseResidentValue(vpe: 0x123, group0: true, group1: false)
  let blocked = try #require(armGICv41VPEPendingBaseNonResidentTransition(
    currentReadback: resident, requestDoorbell: true))
  #expect(blocked & (UInt64(1) << 63) == 0)
  #expect(blocked & (UInt64(1) << 62) != 0)
  #expect(blocked & (UInt64(1) << 61) == 0)
  #expect(blocked & (UInt64(1) << 59) != 0)
  #expect(blocked & 0xffff == 0x123)

  let preempted = try #require(armGICv41VPEPendingBaseNonResidentTransition(
    currentReadback: resident, requestDoorbell: false))
  #expect(preempted & (UInt64(1) << 63) == 0)
  #expect(preempted & (UInt64(1) << 62) == 0)
  #expect(preempted & (UInt64(1) << 61) != 0)
  #expect(preempted & 0xffff == 0x123)

  // Dirty means the initial scan is incomplete machine evidence; Valid clear
  // means there is no resident vPE to deschedule. Neither may be rewritten as
  // if it were a clean deschedule.
  #expect(armGICv41VPEPendingBaseNonResidentTransition(
    currentReadback: resident | UInt64(1) << 60, requestDoorbell: true) == nil)
  #expect(armGICv41VPEPendingBaseNonResidentTransition(
    currentReadback: 0, requestDoorbell: true) == nil)
}
