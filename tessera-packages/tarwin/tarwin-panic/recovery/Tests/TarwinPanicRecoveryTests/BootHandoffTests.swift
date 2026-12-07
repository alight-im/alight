import TarwinBoot
import TarwinPanicRecovery
import TarwinUpdate
import Testing

// Behavioral wire tests for the same `admitRecoveryBootHandoff` surface the
// recovery boot-set kernels call. Host memory is only the virtual half of a
// declared direct map; the physical addresses, TBIB bytes and Appendix A
// memory map are the boot-chain input under test.

private final class HandoffMemory {
  let physicalBase: UInt64 = 0x10_0000
  let bytes: UnsafeMutableRawBufferPointer
  let blockAddress: UInt64
  let mapAddress: UInt64
  let bootSetAddress: UInt64
  let kernelAddress: UInt64
  let deviceTreeAddress: UInt64
  var info: BootInfo

  init(producer: TarwinTrainVersion) {
    bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 0x4_0000, alignment: 4096)
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
    blockAddress = physicalBase + 0x1000
    mapAddress = physicalBase + 0x2000
    bootSetAddress = physicalBase + 0x1_0000
    kernelAddress = physicalBase + 0x2_0000
    deviceTreeAddress = physicalBase + 0x3_0000

    var decoded = emptyBootInfo()
    decoded.year = producer.year
    decoded.month = producer.month
    decoded.week = producer.week
    decoded.mapAddress = mapAddress
    decoded.mapCount = 5
    decoded.deviceTree = deviceTreeAddress
    decoded.bootSet = bootSetAddress
    decoded.bootSetSize = 0x4000
    decoded.kernelVirtual = 0xffff_8000_0000_0000
    decoded.kernelPhysical = kernelAddress
    decoded.slot = 2
    info = decoded
    writeInfo()
    writeRegions(Self.regions(
      block: blockAddress, map: mapAddress, bootSet: bootSetAddress,
      kernel: kernelAddress, deviceTree: deviceTreeAddress))
  }

  deinit { bytes.deallocate() }

  private static func regions(
    block: UInt64, map: UInt64, bootSet: UInt64, kernel: UInt64, deviceTree: UInt64
  ) -> [PhysicalRegion] {
    [
      PhysicalRegion(base: block, length: 4096, kind: 8, attributes: 0),
      PhysicalRegion(base: map, length: 5 * 32, kind: 8, attributes: 0),
      PhysicalRegion(base: bootSet, length: 0x4000, kind: 7, attributes: 0),
      PhysicalRegion(base: kernel, length: 4096, kind: 1, attributes: 0),
      PhysicalRegion(base: deviceTree, length: 4096, kind: 1, attributes: 0),
    ]
  }

  private func write(physical: UInt64, offset: Int, byte: UInt8) {
    bytes[Int(physical - physicalBase) + offset] = byte
  }

  func writeInfo() {
    for offset in 0..<4096 {
      write(physical: blockAddress, offset: offset, byte: bootInfoByte(info, offset: UInt64(offset)))
    }
  }

  func writeRegions(_ regions: [PhysicalRegion]) {
    for (index, region) in regions.enumerated() {
      for offset in 0..<32 {
        write(
          physical: mapAddress + UInt64(index * 32), offset: offset,
          byte: regionByte(region, offset: UInt64(offset)))
      }
    }
  }

  func replaceBootSetCoverageWithReservedMemory() {
    var regions = Self.regions(
      block: blockAddress, map: mapAddress, bootSet: bootSetAddress,
      kernel: kernelAddress, deviceTree: deviceTreeAddress)
    regions[2] = PhysicalRegion(base: bootSetAddress, length: 0x4000, kind: 1, attributes: 0)
    writeRegions(regions)
  }

  func direct(physicalBytes: UInt64 = 0x4_0000) -> DirectMapDiagnosticMemory {
    DirectMapDiagnosticMemory(
      physicalBase: physicalBase, physicalBytes: physicalBytes,
      virtualBase: UInt64(UInt(bitPattern: bytes.baseAddress)))!
  }

  func admit(
    window: TrainWindow = runningTrainWindow,
    direct: DirectMapDiagnosticMemory? = nil
  ) -> BootInfo? {
    admitRecoveryBootHandoff(
      physical: blockAddress, memory: direct ?? self.direct(), compatibilityWindow: window)
  }
}

@Suite struct BootHandoffTests {
  @Test func admitsAValidRecoveryHandoffProducedByTheCurrentTrain() {
    let window = runningTrainWindow
    let handoff = HandoffMemory(producer: window.current)
    let admitted = handoff.admit(window: window)
    #expect(admitted != nil)
    #expect(admitted?.slot == 2)
    #expect(admitted?.mapAddress == handoff.mapAddress)
    #expect(admitted?.bootSet == handoff.bootSetAddress)
  }

  @Test func admitsAProducerFromAnEarlierTrainInTheCompatibilityWindow() throws {
    let generated = runningTrainWindow
    let earlier = try #require(TarwinTrainVersion(year: 25, month: 12, week: 5))
    var history = [earlier, generated.current]
    let window = try #require(history.withUnsafeBufferPointer { TrainWindow(history: $0) })
    let handoff = HandoffMemory(producer: earlier)
    #expect(window[0] != window.current)
    #expect(handoff.admit(window: window) != nil)
  }

  @Test func rejectsAProducerOutsideTheGeneratedWindow() throws {
    let window = runningTrainWindow
    let future = try #require(TarwinTrainVersion(year: 99, month: 12, week: 5))
    #expect(!window.contains(future))
    let handoff = HandoffMemory(producer: future)
    #expect(handoff.admit(window: window) == nil)
  }

  @Test func rejectsAHandoffWhoseBootSetIsNotOwnedAsABootSet() {
    let window = runningTrainWindow
    let handoff = HandoffMemory(producer: window.current)
    handoff.replaceBootSetCoverageWithReservedMemory()
    #expect(handoff.admit(window: window) == nil)
  }

  @Test func rejectsPanicRecordEvidenceWithoutPanicRecordOwnership() {
    let window = runningTrainWindow
    let handoff = HandoffMemory(producer: window.current)
    handoff.info.panicRecord = handoff.physicalBase + 0x3_8000
    handoff.writeInfo()
    #expect(handoff.admit(window: window) == nil)
  }

  @Test func rejectsAMemoryMapOutsideTheDeclaredDirectMap() {
    let window = runningTrainWindow
    let handoff = HandoffMemory(producer: window.current)
    let onlyThroughBlock = handoff.direct(physicalBytes: handoff.mapAddress - handoff.physicalBase)
    #expect(handoff.admit(window: window, direct: onlyThroughBlock) == nil)
  }

  @Test func rejectsAnUnrepresentablyLargeMapCountWithoutTrapping() {
    let window = runningTrainWindow
    let handoff = HandoffMemory(producer: window.current)
    handoff.info.mapCount = UInt64(Int.max / 32) + 1
    handoff.writeInfo()
    #expect(handoff.admit(window: window) == nil)
  }

  @Test func rejectsStructurallyCorruptBlockBytesBeforeAdmission() {
    let window = runningTrainWindow
    let handoff = HandoffMemory(producer: window.current)
    // Byte nine is the block capacity's nonzero byte. Making it zero leaves a
    // malformed capacity rather than merely a different valid handoff.
    handoff.bytes[Int(handoff.blockAddress - handoff.physicalBase) + 9] = 0
    #expect(handoff.admit(window: window) == nil)
  }
}
