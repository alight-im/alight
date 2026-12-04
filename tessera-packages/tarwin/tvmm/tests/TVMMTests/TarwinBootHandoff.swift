import TarwinBoot
import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private let bootPage: UInt64 = 4096

private func bootWord(_ bytes: [UInt8], _ offset: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<width { value |= UInt64(bytes[offset + index]) << UInt64(index * 8) }
  return value
}

private func bootTemplate(deviceTree: UInt64) -> BootInfo {
  var info = emptyBootInfo()
  info.year = 26
  info.month = 11
  info.week = 1
  info.deviceTree = deviceTree
  info.entropy0 = 0x0123_4567_89ab_cdef
  info.entropy7 = 0xfedc_ba98_7654_3210
  info.kernelVirtual = 0xffff_8000_0010_0000
  info.kernelPhysical = 0x110000
  info.options = 3
  info.slot = 1
  info.security = 1
  return info
}

private struct BootFixture {
  let ram = GuestAperture(base: 0x100000, length: 0x100000)
  let kernel = GuestAperture(base: 0x110000, length: 0x10000)
  let deviceTree = GuestAperture(base: 0x170000, length: bootPage)
  let bootSet = GuestAperture(base: 0x180000, length: 2 * bootPage)
  let handoff = GuestAperture(base: 0x1fc000, length: 4 * bootPage)
  let bootSetBytes: UInt64 = 5000

  var reservations: [PhysicalRegion] {
    [
      PhysicalRegion(base: kernel.base, length: kernel.length, kind: 1, attributes: 0),
      PhysicalRegion(base: deviceTree.base, length: deviceTree.length, kind: 1, attributes: 0),
    ]
  }

  func compose() -> TarwinBootHandoff? {
    TarwinBootComposition.handoff(
      ram: ram, bootSet: bootSet, bootSetBytes: bootSetBytes, handoff: handoff,
      reservations: reservations, template: bootTemplate(deviceTree: deviceTree.base))
  }
}

@Test func tarwinBootHandoffPublishesExactTbibWireFields() {
  let fixture = BootFixture()
  guard let handoff = fixture.compose() else {
    Issue.record("valid direct-boot composition was rejected")
    return
  }
  #expect(handoff.address == fixture.handoff.base)
  #expect(handoff.info.mapAddress == fixture.handoff.base + bootPage)
  #expect(handoff.info.mapCount == 8)
  #expect(handoff.info.bootSet == fixture.bootSet.base)
  #expect(handoff.info.bootSetSize == fixture.bootSetBytes)

  let bytes = handoff.blockBytes()
  #expect(bytes.count == 4096)
  #expect(Array(bytes[0..<4]) == [0x54, 0x42, 0x49, 0x42])
  #expect(bytes[4] == 26)
  #expect(bytes[5] == 11)
  #expect(bytes[6] == 1)
  #expect(bytes[7] == 1)
  #expect(bootWord(bytes, 8, 8) == 4096)
  #expect(bootWord(bytes, 16, 8) == fixture.handoff.base + bootPage)
  #expect(bootWord(bytes, 24, 8) == 8)
  #expect(bootWord(bytes, 32, 8) == 0)
  #expect(bootWord(bytes, 40, 8) == fixture.deviceTree.base)
  #expect(bootWord(bytes, 48, 8) == 0)
  #expect(bootWord(bytes, 80, 8) == fixture.bootSet.base)
  #expect(bootWord(bytes, 88, 8) == fixture.bootSetBytes)
  #expect(bootWord(bytes, 96, 8) == 0x0123_4567_89ab_cdef)
  #expect(bootWord(bytes, 152, 8) == 0xfedc_ba98_7654_3210)
  #expect(bytes[176] == 1)
  #expect(bytes[177] == 1)
  #expect(bootWord(bytes, 178, 2) == 0)
  #expect(bootWord(bytes, 184, 8) == 0xffff_8000_0010_0000)
  #expect(bootWord(bytes, 192, 8) == 0x110000)
  #expect(bootWord(bytes, 200, 8) == 3)
}

@Test func tarwinBootSerializedHandoffPassesTheKernelReader() {
  let fixture = BootFixture()
  guard let handoff = fixture.compose() else {
    Issue.record("valid direct-boot composition was rejected")
    return
  }
  let block = handoff.blockBytes()
  let map = handoff.mapBytes()
  let decoded = block.withUnsafeBytes { blockBytes in
    map.withUnsafeBytes { mapBytes in
      TarwinBoot.readHandoff(
        block: blockBytes, at: handoff.address, map: mapBytes, at: handoff.info.mapAddress)
    }
  }
  #expect(decoded != nil)
  #expect(decoded?.bootSet == fixture.bootSet.base)
  #expect(decoded?.bootSetSize == fixture.bootSetBytes)
  #expect(decoded?.deviceTree == fixture.deviceTree.base)
  #expect(decoded?.mapCount == handoff.info.mapCount)
}

@Test func tarwinBootMemoryMapPublishesSortedExactTypedFragments() {
  let fixture = BootFixture()
  guard let handoff = fixture.compose() else {
    Issue.record("valid direct-boot composition was rejected")
    return
  }
  #expect(handoff.regions.map(\.kind) == [0, 1, 0, 1, 0, 7, 0, 8])
  #expect(handoff.regions.map(\.base) == [
    fixture.ram.base,
    fixture.kernel.base,
    fixture.kernel.base + fixture.kernel.length,
    fixture.deviceTree.base,
    fixture.deviceTree.base + bootPage,
    fixture.bootSet.base,
    fixture.bootSet.base + 2 * bootPage,
    fixture.handoff.base,
  ])
  #expect(handoff.regions[0].length == 0x10000)
  #expect(handoff.regions[2].length == 0x50000)
  #expect(handoff.regions[4].length == 0xf000)
  #expect(handoff.regions[6].length == 0x7a000)

  let bytes = handoff.mapBytes()
  #expect(bytes.count == 8 * 32)
  for index in 0..<8 {
    let region = handoff.regions[index]
    let offset = index * 32
    #expect(bootWord(bytes, offset, 8) == region.base)
    #expect(bootWord(bytes, offset + 8, 8) == region.length)
    #expect(bootWord(bytes, offset + 16, 4) == UInt64(region.kind))
    #expect(bootWord(bytes, offset + 20, 4) == UInt64(region.attributes))
    #expect(bootWord(bytes, offset + 24, 8) == 0)
  }
}

/// RAM with a gap (VM-055): the map has usable memory on both sides of the
/// gap, none in it, and a reservation that lies in the gap as it was given.
@Test func tarwinBootMemoryMapLeavesTheGapOfRamOut() throws {
  let fixture = BootFixture()
  let gap = GuestAperture(base: 0x200000, length: 0x100000)
  let ram = try #require(GuestAperture(base: 0x100000, length: 0x300000, gap: gap))
  let window = PhysicalRegion(base: gap.base + bootPage, length: bootPage, kind: 1, attributes: 0)
  let regions = try #require(
    TarwinBootComposition.memoryMap(
      ram: ram, bootSet: fixture.bootSet, handoff: fixture.handoff,
      reservations: fixture.reservations + [window]))
  var usable: UInt64 = 0
  for region in regions where region.kind == 0 {
    #expect(region.base + region.length <= gap.base || region.base >= gap.base + gap.length)
    usable += region.length
  }
  let claimed =
    fixture.kernel.length + fixture.deviceTree.length + fixture.bootSet.length
    + fixture.handoff.length
  #expect(usable == ram.size - claimed)
  #expect(regions.contains { $0.base == window.base && $0.length == window.length && $0.kind == 1 })
  #expect(regions.last?.base == gap.base + gap.length)

  // Nothing of the boot can be placed in the gap or across its edge.
  for base in [gap.base, gap.base - bootPage] {
    #expect(
      TarwinBootComposition.memoryMap(
        ram: ram, bootSet: GuestAperture(base: base, length: 2 * bootPage),
        handoff: fixture.handoff, reservations: fixture.reservations) == nil)
  }
}

@Test func tarwinBootCompositionRejectsOverlapInsteadOfChoosingPriority() {
  let fixture = BootFixture()
  let overlapping = PhysicalRegion(
    base: fixture.bootSet.base + bootPage, length: bootPage, kind: 1, attributes: 0)
  #expect(
    TarwinBootComposition.memoryMap(
      ram: fixture.ram, bootSet: fixture.bootSet, handoff: fixture.handoff,
      reservations: fixture.reservations + [overlapping]) == nil)

  let outside = PhysicalRegion(base: 0x300000, length: bootPage, kind: 10, attributes: 0)
  let unordered = [outside] + fixture.reservations
  guard let regions = TarwinBootComposition.memoryMap(
    ram: fixture.ram, bootSet: fixture.bootSet, handoff: fixture.handoff,
    reservations: unordered)
  else {
    Issue.record("disjoint unordered reservations were rejected")
    return
  }
  #expect(regions.map(\.kind) == [0, 1, 0, 1, 0, 7, 0, 8, 10])
  #expect(regions.last?.base == outside.base)
}

@Test func tarwinBootHandoffValidationMirrorsTheKernelReaderCoverage() {
  let fixture = BootFixture()
  guard let valid = fixture.compose() else {
    Issue.record("valid direct-boot composition was rejected")
    return
  }

  var wrongKind = valid.regions
  wrongKind[7] = PhysicalRegion(
    base: wrongKind[7].base, length: wrongKind[7].length, kind: 1,
    attributes: wrongKind[7].attributes)
  #expect(TarwinBootHandoff(address: valid.address, info: valid.info, regions: wrongKind) == nil)

  var wrongCount = valid.info
  wrongCount.mapCount += 1
  #expect(TarwinBootHandoff(address: valid.address, info: wrongCount, regions: valid.regions) == nil)

  var overlapping = valid.regions
  overlapping[6] = PhysicalRegion(
    base: overlapping[6].base, length: overlapping[6].length + bootPage, kind: 0, attributes: 0)
  #expect(TarwinBootHandoff(address: valid.address, info: valid.info, regions: overlapping) == nil)

  var noFirmware = valid.info
  noFirmware.deviceTree = 0
  noFirmware.rsdp = 0
  #expect(TarwinBootHandoff(address: valid.address, info: noFirmware, regions: valid.regions) == nil)

  var kernelUsable = valid.regions
  kernelUsable[1] = PhysicalRegion(
    base: kernelUsable[1].base, length: kernelUsable[1].length, kind: 0,
    attributes: kernelUsable[1].attributes)
  #expect(TarwinBootHandoff(address: valid.address, info: valid.info, regions: kernelUsable) == nil)

  let withoutKernel = fixture.reservations.filter { $0.base != fixture.kernel.base }
  #expect(
    TarwinBootComposition.handoff(
      ram: fixture.ram, bootSet: fixture.bootSet, bootSetBytes: fixture.bootSetBytes,
      handoff: fixture.handoff, reservations: withoutKernel,
      template: bootTemplate(deviceTree: fixture.deviceTree.base)) == nil)
}

@Test func tarwinBootEventLogMustRemainInFirmwareReclaimableOrReservedMemory() {
  let fixture = BootFixture()
  var template = bootTemplate(deviceTree: fixture.deviceTree.base)
  template.logAddress = fixture.bootSet.base
  template.logSize = 16
  #expect(
    TarwinBootComposition.handoff(
      ram: fixture.ram, bootSet: fixture.bootSet, bootSetBytes: fixture.bootSetBytes,
      handoff: fixture.handoff, reservations: fixture.reservations, template: template) == nil)

  let log = PhysicalRegion(base: 0x160000, length: bootPage, kind: 4, attributes: 0)
  template.logAddress = log.base + 32
  guard let handoff = TarwinBootComposition.handoff(
    ram: fixture.ram, bootSet: fixture.bootSet, bootSetBytes: fixture.bootSetBytes,
    handoff: fixture.handoff, reservations: fixture.reservations + [log], template: template)
  else {
    Issue.record("covered event-log composition was rejected")
    return
  }
  #expect(handoff.info.logAddress == log.base + 32)
  #expect(handoff.regions.contains { $0.kind == 4 && $0.base == log.base })
}

@Test func tarwinBootEntryArgumentsAreArchitectureExact() {
  let address: UInt64 = 0x1fc000
  #expect(
    tarwinBootEntryState(architecture: .aarch64, handoffAddress: address)
      == .aarch64(x0: address))
  #expect(
    tarwinBootEntryState(architecture: .x64, handoffAddress: address)
      == .x64(rdi: address))
  #expect(
    tarwinBootEntryState(architecture: .rv64, handoffAddress: address, hart: 7)
      == .rv64(a0: 7, a1: address))
}

@Test func tarwinBootCompositionRejectsMisalignedOrEscapingExtents() {
  let fixture = BootFixture()
  let badBootSet = GuestAperture(base: fixture.bootSet.base + 8, length: fixture.bootSet.length)
  #expect(
    TarwinBootComposition.handoff(
      ram: fixture.ram, bootSet: badBootSet, bootSetBytes: fixture.bootSetBytes,
      handoff: fixture.handoff, reservations: fixture.reservations,
      template: bootTemplate(deviceTree: fixture.deviceTree.base)) == nil)

  let escapingHandoff = GuestAperture(base: fixture.handoff.base, length: 8 * bootPage)
  #expect(
    TarwinBootComposition.handoff(
      ram: fixture.ram, bootSet: fixture.bootSet, bootSetBytes: fixture.bootSetBytes,
      handoff: escapingHandoff, reservations: fixture.reservations,
      template: bootTemplate(deviceTree: fixture.deviceTree.base)) == nil)

  #expect(
    TarwinBootComposition.handoff(
      ram: fixture.ram, bootSet: fixture.bootSet, bootSetBytes: fixture.bootSet.length + 1,
      handoff: fixture.handoff, reservations: fixture.reservations,
      template: bootTemplate(deviceTree: fixture.deviceTree.base)) == nil)
}

private func bootNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Composition validates one input descriptor list and must not scan guest
/// memory. Repeating it over the same few extents therefore has constant cost;
/// in particular it is independent of the numeric size or address of RAM.
@Test func tarwinBootCompositionCostDoesNotGrowWithMemorySize() {
  let fixture = BootFixture()
  let iterations = 2_000
  let batch = 200
  var times: [UInt64] = []
  var checksum: UInt64 = 0
  var start = bootNanoseconds()

  for iteration in 0..<iterations {
    let large = iteration >= iterations / 2
    let ram = GuestAperture(
      base: fixture.ram.base,
      length: fixture.ram.length + (large ? UInt64(1) << 32 : 0))
    let end = ram.base + ram.length
    let handoff = GuestAperture(base: end - 4 * bootPage, length: 4 * bootPage)
    let bootSet = GuestAperture(base: end - 6 * bootPage, length: 2 * bootPage)
    let deviceTree = PhysicalRegion(
      base: end - 7 * bootPage, length: bootPage, kind: 1, attributes: 0)
    let result = TarwinBootComposition.memoryMap(
      ram: ram, bootSet: bootSet, handoff: handoff, reservations: [deviceTree])
    checksum &+= UInt64(result?.count ?? 0) &+ (result?.first.map { UInt64($0.kind) } ?? 0)
    if (iteration + 1) % batch == 0 {
      let end = bootNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  #expect(checksum != 0)
  let halves = times.count / 2
  let early = times[..<halves].sorted()[halves / 2]
  let late = times[halves...].sorted()[halves / 2]
  print("direct-boot composition batch times (ns per \(batch)): \(times)")
  #expect(late <= max(early * 2, 250_000))
}
