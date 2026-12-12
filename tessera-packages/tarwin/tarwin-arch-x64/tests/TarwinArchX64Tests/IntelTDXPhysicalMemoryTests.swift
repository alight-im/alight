import Testing

@testable import TarwinArchX64

private func physicalMemoryKeyEvidence() -> X64IntelTDXHostKeyIDEvidence? {
  X64IntelTDXHostKeyIDEvidence(
    activationMSR: 3 | UInt64(4) << 32,
    partitioningMSR: 2 | UInt64(4) << 32,
    hostAddressBits: 48)
}

private func dynamicPAMTCapabilities(dynamicBits: UInt8? = 2) -> X64TDXTDMRCapabilities? {
  X64TDXTDMRCapabilities(
    maximumTDMRs: 16,
    maximumReservedAreasPerTDMR: 8,
    pamt4KEntryBytes: 16,
    pamt2MEntryBytes: 16,
    pamt1GEntryBytes: 16,
    dynamicPAMTPageBitmapEntryBits: dynamicBits)
}

@Suite("Intel TDX physical memory and dynamic PAMT operands")
struct IntelTDXPhysicalMemoryTests {
  @Test("Private KeyIDs are exactly the TDX partition")
  func privateKeyIDsAreExact() throws {
    let evidence = try #require(physicalMemoryKeyEvidence())
    let partition = evidence.partition

    #expect(partition.tdxGlobalKeyID == 3)
    #expect(partition.tdxGuestKeyIDs == 4..<7)
    #expect(!x64TDXKeyIDIsPrivate(0, partition: partition))
    #expect(!x64TDXKeyIDIsPrivate(1, partition: partition))
    #expect(!x64TDXKeyIDIsPrivate(2, partition: partition))
    #expect(x64TDXKeyIDIsPrivate(3, partition: partition))
    #expect(x64TDXKeyIDIsPrivate(4, partition: partition))
    #expect(x64TDXKeyIDIsPrivate(6, partition: partition))
    #expect(!x64TDXKeyIDIsPrivate(7, partition: partition))
    #expect(!x64TDXKeyIDIsPrivate(15, partition: partition))
  }

  @Test("Dynamic PAMT evidence requires both feature and metadata width")
  func dynamicPAMTEvidenceIsExact() throws {
    let capabilities = try #require(dynamicPAMTCapabilities())
    let missingWidth = try #require(dynamicPAMTCapabilities(dynamicBits: nil))

    #expect(X64TDXDynamicPAMTEvidence(
      moduleFeatures0: X64TDXModuleFeatures0.dynamicPAMT,
      capabilities: capabilities)?.pageBitmapEntryBits == 2)
    #expect(X64TDXDynamicPAMTEvidence(
      moduleFeatures0: 0,
      capabilities: capabilities) == nil)
    #expect(X64TDXDynamicPAMTEvidence(
      moduleFeatures0: X64TDXModuleFeatures0.dynamicPAMT,
      capabilities: missingWidth) == nil)
  }

  @Test("Dynamic PAMT operands validate exact region backing and output geometry")
  func dynamicPAMTOperandsAreExact() throws {
    let keyEvidence = try #require(physicalMemoryKeyEvidence())
    let capabilities = try #require(dynamicPAMTCapabilities())
    let dynamic = try #require(X64TDXDynamicPAMTEvidence(
      moduleFeatures0: X64TDXModuleFeatures0.dynamicPAMT,
      capabilities: capabilities))
    let dataLimit = UInt64(1) << 44

    let region = try #require(X64TDXDynamicPAMTRegion(
      base: 0x20_0000, geometry: keyEvidence.geometry))
    #expect(region.rcx == 0x20_0001)
    #expect(x64TDXDynamicPAMTRegionBase(
      dataPhysical: 0x20_1000, geometry: keyEvidence.geometry) == 0x20_0000)
    #expect(x64TDXDynamicPAMTRegionBase(
      dataPhysical: 0x3f_ffff, geometry: keyEvidence.geometry) == 0x20_0000)
    #expect(x64TDXDynamicPAMTRegionOperand(
      dataPhysical: 0x20_1000, geometry: keyEvidence.geometry) == 0x20_0001)
    #expect(x64TDXDynamicPAMTRegionBase(
      dataPhysical: dataLimit, geometry: keyEvidence.geometry) == nil)
    #expect(X64TDXDynamicPAMTRegion(
      base: 0x20_1000, geometry: keyEvidence.geometry) == nil)
    #expect(X64TDXDynamicPAMTRegion(
      base: dataLimit, geometry: keyEvidence.geometry) == nil)
    #expect(X64TDXDynamicPAMTRegion(
      base: dataLimit - X64TDXDynamicPAMTRegion.bytes,
      geometry: keyEvidence.geometry) != nil)

    let add = try #require(X64TDXDynamicPAMTAddOperands(
      regionBase: 0x20_0000,
      firstBackingPagePhysical: 0x100_0000,
      secondBackingPagePhysical: 0x100_1000,
      keyIDEvidence: keyEvidence,
      dynamicPAMT: dynamic))
    #expect(add.rcx == 0x20_0001)
    #expect(add.rdx == 0x100_0000)
    #expect(add.r8 == 0x100_1000)
    #expect(X64TDXDynamicPAMTAddOperands(
      regionBase: 0x20_0000,
      firstBackingPagePhysical: 0x100_0000,
      secondBackingPagePhysical: 0x100_0000,
      keyIDEvidence: keyEvidence,
      dynamicPAMT: dynamic) == nil)
    #expect(X64TDXDynamicPAMTAddOperands(
      regionBase: 0x20_0000,
      firstBackingPagePhysical: 0x100_0800,
      secondBackingPagePhysical: 0x100_1000,
      keyIDEvidence: keyEvidence,
      dynamicPAMT: dynamic) == nil)
    #expect(X64TDXDynamicPAMTAddOperands(
      regionBase: 0x20_0000,
      firstBackingPagePhysical: dataLimit - 4096,
      secondBackingPagePhysical: 0x100_1000,
      keyIDEvidence: keyEvidence,
      dynamicPAMT: dynamic) != nil)
    #expect(X64TDXDynamicPAMTAddOperands(
      regionBase: 0x20_0000,
      firstBackingPagePhysical: dataLimit,
      secondBackingPagePhysical: 0x100_1000,
      keyIDEvidence: keyEvidence,
      dynamicPAMT: dynamic) == nil)

    let remove = try #require(X64TDXDynamicPAMTRemoveOperands(
      regionBase: 0x40_0000,
      keyIDEvidence: keyEvidence,
      dynamicPAMT: dynamic))
    #expect(remove.rcx == 0x40_0001)
    #expect(X64TDXDynamicPAMTRemoveOperands(
      regionBase: 0x40_1000,
      keyIDEvidence: keyEvidence,
      dynamicPAMT: dynamic) == nil)

    let output = try #require(X64TDXDynamicPAMTRemoveOutput(
      firstBackingPageRDX: 0x200_0000,
      secondBackingPageR8: 0x200_1000,
      keyIDEvidence: keyEvidence))
    #expect(output.firstBackingPagePhysical == 0x200_0000)
    #expect(output.secondBackingPagePhysical == 0x200_1000)
    #expect(X64TDXDynamicPAMTRemoveOutput(
      firstBackingPageRDX: 0x200_0000,
      secondBackingPageR8: 0x200_0000,
      keyIDEvidence: keyEvidence) == nil)
  }

  @Test("Cache writeback operands encode start and resume exactly")
  func cacheWritebackOperandsAreExact() {
    #expect(X64TDXPhysicalMemoryCacheWritebackOperands(.start).rcx == 0)
    #expect(X64TDXPhysicalMemoryCacheWritebackOperands(.resume).rcx == 1)
  }

  @Test("Dynamic PAMT backing table preserves install and remove lifetime evidence")
  func dynamicPAMTBackingTableTransitionsAreExact() throws {
    let keyEvidence = try #require(physicalMemoryKeyEvidence())
    let geometry = keyEvidence.geometry
    let bytes = try #require(X64TDXDynamicPAMTBackingTable.backingBytes(regionCount: 3))
    #expect(bytes == 12)
    #expect(X64TDXDynamicPAMTBackingTable.backingBytes(regionCount: 0) == nil)

    let short = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes - 4, alignment: 4)
    defer { short.deallocate() }
    #expect(X64TDXDynamicPAMTBackingTable(backing: short, regionCount: 3) == nil)

    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4)
    defer { backing.deallocate() }
    guard var table = X64TDXDynamicPAMTBackingTable(backing: backing, regionCount: 3)
    else {
      Issue.record("valid dynamic-PAMT backing table refused")
      return
    }
    let region = UInt64(0x20_0000)

    #expect(table.consumerCount(dataPhysical: region, geometry: geometry) == 0)
    #expect(table.acquire(dataPhysical: region, geometry: geometry) == .installationRequired)
    #expect(table.consumerCount(dataPhysical: region, geometry: geometry) == 0)
    #expect(table.commitInstallation(dataPhysical: region, geometry: geometry))
    #expect(table.consumerCount(dataPhysical: region, geometry: geometry) == 1)
    #expect(!table.commitInstallation(dataPhysical: region, geometry: geometry))

    #expect(table.acquire(dataPhysical: region, geometry: geometry) == .alreadyBacked)
    #expect(table.consumerCount(dataPhysical: region, geometry: geometry) == 2)
    #expect(table.release(dataPhysical: region, geometry: geometry) == .released)
    #expect(table.consumerCount(dataPhysical: region, geometry: geometry) == 1)
    #expect(table.release(dataPhysical: region, geometry: geometry) == .removalRequired)
    #expect(table.consumerCount(dataPhysical: region, geometry: geometry) == 1)
    #expect(table.commitRemoval(dataPhysical: region, geometry: geometry))
    #expect(table.consumerCount(dataPhysical: region, geometry: geometry) == 0)
    #expect(!table.commitRemoval(dataPhysical: region, geometry: geometry))
    #expect(table.release(dataPhysical: region, geometry: geometry) == nil)
  }

  @Test("Dynamic PAMT backing table maps consumers to containing regions and refuses bad input")
  func dynamicPAMTBackingTableRegionContainmentIsExact() throws {
    let keyEvidence = try #require(physicalMemoryKeyEvidence())
    let geometry = keyEvidence.geometry
    let bytes = try #require(X64TDXDynamicPAMTBackingTable.backingBytes(regionCount: 3))
    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4)
    defer { backing.deallocate() }
    guard var table = X64TDXDynamicPAMTBackingTable(backing: backing, regionCount: 3)
    else {
      Issue.record("valid dynamic-PAMT backing table refused")
      return
    }

    #expect(table.acquire(dataPhysical: 0x20_1000, geometry: geometry) == .installationRequired)
    #expect(table.commitInstallation(dataPhysical: 0x20_0000, geometry: geometry))
    #expect(table.consumerCount(dataPhysical: 0x3f_ffff, geometry: geometry) == 1)
    #expect(table.consumerCount(dataPhysical: 0x40_0000, geometry: geometry) == 0)
    #expect(table.acquire(dataPhysical: 0x80_0000, geometry: geometry) == nil)
    #expect(table.acquire(dataPhysical: UInt64(1) << 44, geometry: geometry) == nil)
    #expect(table.consumerCount(dataPhysical: UInt64(1) << 44, geometry: geometry) == nil)
    #expect(table.release(dataPhysical: 0x80_0000, geometry: geometry) == nil)
    #expect(!table.commitInstallation(dataPhysical: 0x80_0000, geometry: geometry))
    #expect(!table.commitRemoval(dataPhysical: 0x80_0000, geometry: geometry))
  }

  @Test("Cache writeback completion and resumption statuses are exact")
  func cacheWritebackStatusBehaviorIsExact() {
    let success = X64TDXSEAMCallStatus(rawValue: X64TDXSEAMCallStatusValue.success)
    let noKey = X64TDXSEAMCallStatus(
      rawValue: X64TDXSEAMCallStatusValue.noHKIDReadyToWritebackCache)
    let interrupted = X64TDXSEAMCallStatus(
      rawValue: X64TDXSEAMCallStatusValue.interruptedResumable)
    let busy = X64TDXSEAMCallStatus(rawValue: X64TDXSEAMCallStatusValue.operandBusy)

    #expect(x64TDXPhysicalMemoryCacheWritebackComplete(status: success))
    #expect(x64TDXPhysicalMemoryCacheWritebackComplete(status: noKey))
    #expect(!x64TDXPhysicalMemoryCacheWritebackComplete(status: interrupted))
    #expect(!x64TDXPhysicalMemoryCacheWritebackComplete(status: busy))
    #expect(!x64TDXPhysicalMemoryCacheWritebackMustResume(status: success))
    #expect(!x64TDXPhysicalMemoryCacheWritebackMustResume(status: noKey))
    #expect(x64TDXPhysicalMemoryCacheWritebackMustResume(status: interrupted))
    #expect(!x64TDXPhysicalMemoryCacheWritebackMustResume(status: busy))
  }

  @Test("Page writeback operands encode only private keyed aligned pages")
  func pageWritebackOperandsAreExact() throws {
    let evidence = try #require(physicalMemoryKeyEvidence())
    let global = try #require(evidence.partition.tdxGlobalKeyID)
    let page = UInt64(0x80_0000)

    let operands = try #require(X64TDXPhysicalMemoryPageWritebackOperands(
      pageDataPhysical: page,
      keyID: global,
      keyIDEvidence: evidence))
    #expect(operands.dataPhysicalPage == page)
    #expect(operands.keyID == global)
    #expect(operands.rcx == page | UInt64(global) << 44)

    #expect(X64TDXPhysicalMemoryPageWritebackOperands(
      pageDataPhysical: page,
      keyID: 4,
      keyIDEvidence: evidence) != nil)
    #expect(X64TDXPhysicalMemoryPageWritebackOperands(
      pageDataPhysical: page,
      keyID: 2,
      keyIDEvidence: evidence) == nil)
    #expect(X64TDXPhysicalMemoryPageWritebackOperands(
      pageDataPhysical: page,
      keyID: 7,
      keyIDEvidence: evidence) == nil)
    #expect(X64TDXPhysicalMemoryPageWritebackOperands(
      pageDataPhysical: page + 2048,
      keyID: global,
      keyIDEvidence: evidence) == nil)
    #expect(X64TDXPhysicalMemoryPageWritebackOperands(
      pageDataPhysical: UInt64(1) << 44,
      keyID: global,
      keyIDEvidence: evidence) == nil)
  }

  @Test("Physical-memory register images clear unused cells and place exact operands")
  func physicalMemoryRegisterImagesAreExact() throws {
    let keyEvidence = try #require(physicalMemoryKeyEvidence())
    let capabilities = try #require(dynamicPAMTCapabilities())
    let dynamic = try #require(X64TDXDynamicPAMTEvidence(
      moduleFeatures0: X64TDXModuleFeatures0.dynamicPAMT,
      capabilities: capabilities))
    let add = try #require(X64TDXDynamicPAMTAddOperands(
      regionBase: 0x20_0000,
      firstBackingPagePhysical: 0x100_0000,
      secondBackingPagePhysical: 0x100_1000,
      keyIDEvidence: keyEvidence,
      dynamicPAMT: dynamic))

    var cells = Array(repeating: UInt64(0xaa), count: 6)
    #expect(cells.withUnsafeMutableBufferPointer { image in
      x64TDXWriteDynamicPAMTAddRegisterImage(add, into: image)
    })
    #expect(cells[0] == add.rcx)
    #expect(cells[1] == add.rdx)
    #expect(cells[2] == add.r8)
    #expect(cells[3] == 0)
    #expect(cells[4] == 0)
    #expect(cells[5] == 0)

    let remove = try #require(X64TDXDynamicPAMTRemoveOperands(
      regionBase: 0x20_0000,
      keyIDEvidence: keyEvidence,
      dynamicPAMT: dynamic))
    cells = Array(repeating: UInt64(0xaa), count: 6)
    #expect(cells.withUnsafeMutableBufferPointer { image in
      x64TDXWriteDynamicPAMTRemoveRegisterImage(remove, into: image)
    })
    #expect(cells[0] == remove.rcx)
    #expect(cells[1] == 0)
    #expect(cells[2] == 0)

    cells = Array(repeating: UInt64(0xaa), count: 6)
    #expect(cells.withUnsafeMutableBufferPointer { image in
      x64TDXWritePhysicalMemoryCacheWritebackRegisterImage(
        X64TDXPhysicalMemoryCacheWritebackOperands(.resume), into: image)
    })
    #expect(cells[0] == 1)
    #expect(cells[1...5].allSatisfy { $0 == 0 })

    let writeback = try #require(X64TDXPhysicalMemoryPageWritebackOperands(
      pageDataPhysical: 0x80_0000,
      keyID: 3,
      keyIDEvidence: keyEvidence))
    cells = Array(repeating: UInt64(0xaa), count: 6)
    #expect(cells.withUnsafeMutableBufferPointer { image in
      x64TDXWritePhysicalMemoryPageWritebackRegisterImage(writeback, into: image)
    })
    #expect(cells[0] == writeback.rcx)
    #expect(cells[1...5].allSatisfy { $0 == 0 })

    var short = Array(repeating: UInt64(0xaa), count: 5)
    #expect(!short.withUnsafeMutableBufferPointer { image in
      x64TDXWriteDynamicPAMTAddRegisterImage(add, into: image)
    })
    #expect(short.allSatisfy { $0 == 0xaa })
  }
}
