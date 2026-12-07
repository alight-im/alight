import TarwinBoot
import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private final class DirectBootMemory: TvmmBootMemoryWriter {
  var bytes: [UInt64: UInt8] = [:]
  var operations = 0
  var failOnOperation: Int?

  private func commit() -> Bool {
    operations += 1
    return failOnOperation != operations
  }

  func writeZeroes(guestAddress: UInt64, length: UInt64) -> Bool {
    guard commit() else { return false }
    for offset in 0..<length { bytes[guestAddress + offset] = 0 }
    return true
  }

  func writeBytes(guestAddress: UInt64, bytes: [UInt8]) -> Bool {
    guard commit() else { return false }
    for (index, byte) in bytes.enumerated() {
      self.bytes[guestAddress + UInt64(index)] = byte
    }
    return true
  }

  func slice(_ address: UInt64, count: Int) -> [UInt8] {
    (0..<count).map { bytes[address + UInt64($0)] ?? 0 }
  }
}

private func directBootTemplate() -> BootInfo {
  var info = emptyBootInfo()
  info.year = 26
  info.month = 11
  info.week = 1
  info.entropy0 = 0x0123_4567_89ab_cdef
  info.entropy7 = 0xfedc_ba98_7654_3210
  info.kernelVirtual = 0xffff_8000_0100_0000
  info.kernelPhysical = 1  // overwritten from machine-owned placement
  info.deviceTree = 1  // overwritten from machine-owned placement
  info.options = 3
  info.slot = 1
  info.security = 1
  return info
}

private func directBootTree() -> [UInt8] {
  flattenedDeviceTree(
    root: FdtNode(
      name: "",
      properties: [
        FdtProperty(name: "compatible", value: fdtString("tessera,tvmm")),
        FdtProperty(name: "#address-cells", value: fdtCells([2])),
        FdtProperty(name: "#size-cells", value: fdtCells([2])),
      ])) ?? []
}

private final class DirectBootCountingMemory: TvmmBootMemoryWriter {
  var operations = 0
  func writeZeroes(guestAddress: UInt64, length: UInt64) -> Bool {
    operations += 1
    return true
  }
  func writeBytes(guestAddress: UInt64, bytes: [UInt8]) -> Bool {
    operations += 1
    return true
  }
}

private struct DirectBootFixture {
  let page: UInt64 = 4096
  let ram = GuestAperture(base: 0x100000, length: 0x100000)
  let kernel = GuestAperture(base: 0x110000, length: 0x10000)
  let deviceTree = GuestAperture(base: 0x170000, length: 0x1000)
  let bootSet = GuestAperture(base: 0x180000, length: 0x2000)
  let handoff = GuestAperture(base: 0x1fc000, length: 0x4000)
  let tree = directBootTree()
  let kernelBytes = [UInt8](repeating: 0x5a, count: 0x1800)
  let bootSetBytes = [UInt8](repeating: 0xa5, count: 5000)

  func image(
    architecture: TarwinBootArchitecture = .aarch64,
    kernel: GuestAperture? = nil,
    deviceTree: GuestAperture? = nil,
    tree: [UInt8]? = nil,
    hart: UInt64 = 0,
    template: BootInfo? = nil,
    entryTables: GuestAperture? = nil,
    eventLog: GuestAperture? = nil,
    eventLogBytes: [UInt8] = [],
    firmware: TvmmBootFirmwareTables = .deviceTree
  ) -> TvmmDeviceTreeBootImage {
    TvmmDeviceTreeBootImage(
      architecture: architecture,
      ram: ram,
      kernel: kernel ?? self.kernel,
      kernelBytes: kernelBytes,
      kernelEntry: (kernel ?? self.kernel).base + 0x140,
      deviceTree: deviceTree ?? self.deviceTree,
      deviceTreeBytes: tree ?? self.tree,
      bootSet: bootSet,
      bootSetBytes: bootSetBytes,
      handoff: handoff,
      entryTables: entryTables,
      eventLog: eventLog, eventLogBytes: eventLogBytes,
      template: template ?? directBootTemplate(),
      hart: hart,
      firmware: firmware)
  }
}

private func installError(_ result: TvmmDirectBootInstallResult) -> TvmmDirectBootInstallError? {
  if case .refused(let error) = result { return error }
  return nil
}

@Test func directBootInstallsExactImagesHandoffAndEntryArguments() {
  let fixture = DirectBootFixture()
  let memory = DirectBootMemory()
  let result = TvmmDirectBootInstaller.install(fixture.image(), writer: memory)
  guard case .installed(let install) = result else {
    Issue.record("valid direct-boot image was refused")
    return
  }

  #expect(install.kernelEntry == fixture.kernel.base + 0x140)
  #expect(install.handoff.info.kernelPhysical == fixture.kernel.base)
  #expect(install.handoff.info.deviceTree == fixture.deviceTree.base)
  #expect(install.entryState == .aarch64(x0: fixture.handoff.base))
  #expect(memory.slice(fixture.kernel.base, count: fixture.kernelBytes.count) == fixture.kernelBytes)
  #expect(memory.slice(fixture.deviceTree.base, count: fixture.tree.count) == fixture.tree)
  #expect(memory.slice(fixture.bootSet.base, count: fixture.bootSetBytes.count) == fixture.bootSetBytes)
  #expect(memory.slice(fixture.handoff.base, count: 4096) == install.handoff.blockBytes())
  #expect(
    memory.slice(fixture.handoff.base + 4096, count: install.handoff.mapBytes().count)
      == install.handoff.mapBytes())

  // Machine-owned padding is part of the loaded reservation and handoff
  // extents. It is zero, never stale host or prior-guest bytes.
  #expect(memory.bytes[fixture.kernel.base + fixture.kernel.length - 1] == 0)
  #expect(memory.bytes[fixture.deviceTree.base + fixture.deviceTree.length - 1] == 0)
  #expect(memory.bytes[fixture.bootSet.base + fixture.bootSet.length - 1] == 0)
  #expect(memory.bytes[fixture.handoff.base + fixture.handoff.length - 1] == 0)
}

@Test func directBootRejectsOverlapsAndMalformedInputsBeforeAnyWrite() {
  let fixture = DirectBootFixture()
  let overlapMemory = DirectBootMemory()
  let overlap = fixture.image(deviceTree: fixture.kernel)
  #expect(
    installError(TvmmDirectBootInstaller.install(overlap, writer: overlapMemory))
      == .invalidBootComposition)
  #expect(overlapMemory.operations == 0)

  var malformed = fixture.tree
  malformed[0] ^= 1
  let malformedMemory = DirectBootMemory()
  #expect(
    installError(TvmmDirectBootInstaller.install(
      fixture.image(tree: malformed), writer: malformedMemory)) == .invalidDeviceTree)
  #expect(malformedMemory.operations == 0)

  var acpi = directBootTemplate()
  acpi.rsdp = 0x190000
  let acpiMemory = DirectBootMemory()
  #expect(
    installError(TvmmDirectBootInstaller.install(
      fixture.image(template: acpi), writer: acpiMemory)) == .unsupportedFirmwareTables)
  #expect(acpiMemory.operations == 0)

  let hartMemory = DirectBootMemory()
  #expect(
    installError(TvmmDirectBootInstaller.install(
      fixture.image(hart: 1), writer: hartMemory)) == .hartNotRepresentable)
  #expect(hartMemory.operations == 0)

  // On aarch64 a 4 KiB-aligned but not 16 KiB-aligned base cannot hold the
  // image's PT_LOAD alignment even though it is valid for the memory map.
  let misalignedKernel = GuestAperture(
    base: fixture.kernel.base + 4096, length: fixture.kernel.length)
  let placementMemory = DirectBootMemory()
  #expect(
    installError(TvmmDirectBootInstaller.install(
      fixture.image(kernel: misalignedKernel), writer: placementMemory))
      == .invalidKernelEntry)
  #expect(placementMemory.operations == 0)
}

@Test func directBootMemoryFailureRefusesEntryRatherThanRetryingPartialImage() {
  let fixture = DirectBootFixture()
  let memory = DirectBootMemory()
  memory.failOnOperation = 6
  #expect(
    installError(TvmmDirectBootInstaller.install(fixture.image(), writer: memory))
      == .memoryWriteFailed)
  #expect(memory.operations == 6)
}

@Test func directBootRv64PublishesHartAndHandoffArguments() {
  let fixture = DirectBootFixture()
  let memory = DirectBootMemory()
  let result = TvmmDirectBootInstaller.install(
    fixture.image(architecture: .rv64, hart: 7), writer: memory)
  guard case .installed(let install) = result else {
    Issue.record("valid rv64 direct-boot image was refused")
    return
  }
  #expect(install.entryState == .rv64(a0: 7, a1: fixture.handoff.base))
}

@Test func directBootEventLogIsMachineOwnedMeasuredBootEvidence() {
  let fixture = DirectBootFixture()
  let log = GuestAperture(base: 0x190000, length: 4096)
  let logBytes: [UInt8] = [0x54, 0x43, 0x47, 0, 1, 2, 3]
  let memory = DirectBootMemory()
  let result = TvmmDirectBootInstaller.install(
    fixture.image(eventLog: log, eventLogBytes: logBytes), writer: memory)
  guard case .installed(let install) = result else {
    Issue.record("valid event-log direct-boot image was refused")
    return
  }
  #expect(install.handoff.info.logAddress == log.base)
  #expect(install.handoff.info.logSize == UInt64(logBytes.count))
  #expect(memory.slice(log.base, count: logBytes.count) == logBytes)
  #expect(memory.bytes[log.base + 4095] == 0)
  #expect(
    install.handoff.regions.contains {
      $0.base == log.base && $0.length == log.length && $0.kind == 1
    })

  let missingMemory = DirectBootMemory()
  #expect(
    installError(TvmmDirectBootInstaller.install(
      fixture.image(eventLogBytes: logBytes), writer: missingMemory)) == .invalidEventLog)
  #expect(missingMemory.operations == 0)

  var conflicting = directBootTemplate()
  conflicting.logAddress = 0x195000
  conflicting.logSize = 4
  let conflictMemory = DirectBootMemory()
  #expect(
    installError(TvmmDirectBootInstaller.install(
      fixture.image(template: conflicting, eventLog: log, eventLogBytes: logBytes),
      writer: conflictMemory)) == .invalidEventLog)
  #expect(conflictMemory.operations == 0)
}

/// Translate `address` the way a long-mode processor would, reading the
/// four-level tables out of guest memory. Nil is a page fault.
private func directBootTranslate(_ memory: DirectBootMemory, root: UInt64, _ address: UInt64)
  -> UInt64?
{
  func entry(_ table: UInt64, _ index: UInt64) -> UInt64 {
    memory.slice(table + index * 8, count: 8).reversed().reduce(0) { $0 << 8 | UInt64($1) }
  }
  var table = root
  for level in 0..<4 {
    let shift = UInt64(39 - 9 * level)
    let value = entry(table, address >> shift & 511)
    guard value & 1 != 0 else { return nil }
    let frame = value & 0x000f_ffff_ffff_f000
    if level == 3 || (level == 2 && value & 0x80 != 0) {
      let mask = (UInt64(1) << shift) - 1
      return (frame & ~mask) | (address & mask)
    }
    guard value & 0x80 == 0 else { return nil }
    table = frame
  }
  return nil
}

@Test func directBootX64EntersLongModeOnAnExactIdentityMapOfWhatItLoaded() throws {
  let fixture = DirectBootFixture()
  let tables = GuestAperture(base: 0x1a0000, length: 0x8000)
  let memory = DirectBootMemory()
  let result = TvmmDirectBootInstaller.install(
    fixture.image(architecture: .x64, entryTables: tables), writer: memory)
  guard case .installed(let install) = result else {
    Issue.record("valid x64 direct-boot image was refused")
    return
  }
  #expect(install.entryState == .x64(rdi: fixture.handoff.base))
  let system = try #require(install.system).words

  // Long mode with paging on, and the root table inside the machine-owned
  // extent the memory map withholds from the kernel's allocator.
  #expect(system[0] & 1 != 0 && system[0] >> 31 & 1 != 0)
  #expect(system[2] >> 5 & 1 != 0 && system[3] >> 8 & 1 != 0 && system[3] >> 10 & 1 != 0)
  // SSE is usable at entry, as after firmware: the kernel's first code uses it.
  #expect(system[2] >> 9 & 1 != 0 && system[2] >> 10 & 1 != 0 && system[0] >> 2 & 1 == 0)
  let root = system[1]
  #expect(containsSpan(tables, root, 4096))
  #expect(
    install.handoff.regions.contains {
      $0.kind == 1 && $0.base == tables.base && $0.length == tables.length
    })

  // Every loaded byte, the boot information block and the tables translate
  // to themselves; the pages around them and unrelated RAM do not translate.
  let mapped = [fixture.kernel, fixture.deviceTree, fixture.bootSet, fixture.handoff, tables]
  for extent in mapped {
    for address in stride(from: extent.base, to: extent.base + extent.length, by: 4096) {
      #expect(directBootTranslate(memory, root: root, address + 0x123) == address + 0x123)
    }
    #expect(directBootTranslate(memory, root: root, extent.base - 1) == nil)
    #expect(directBootTranslate(memory, root: root, extent.base + extent.length) == nil)
  }
  #expect(directBootTranslate(memory, root: root, 0) == nil)
  #expect(directBootTranslate(memory, root: root, fixture.ram.base) == nil)
  #expect(directBootTranslate(memory, root: root, 0xffff_8000_0000_0000) == nil)

  // The cached code segment is 64-bit, and the descriptor the table holds
  // for its selector is the same segment, inside the table's limit.
  let code = system[8]
  #expect(code >> 25 & 1 != 0)
  let selector = code & 0xfff8
  #expect(selector != 0 && selector + 7 <= system[5])
  let descriptor = memory.slice(system[4] + selector, count: 8)
  #expect(descriptor[5] & 0x80 != 0 && descriptor[5] & 0x18 == 0x18 && descriptor[6] & 0x20 != 0)
  let data = system[8 + 5 * 2] & 0xfff8
  let stack = memory.slice(system[4] + data, count: 8)
  #expect(data + 7 <= system[5] && stack[5] & 0x98 == 0x90 && stack[5] & 2 != 0)
}

@Test func directBootX64RefusesMissingSmallOrUnmappableEntryTablesBeforeAnyWrite() {
  let fixture = DirectBootFixture()
  let tables = GuestAperture(base: 0x1a0000, length: 0x8000)
  func refusal(_ image: TvmmDeviceTreeBootImage) -> TvmmDirectBootInstallError? {
    let memory = DirectBootMemory()
    let error = installError(TvmmDirectBootInstaller.install(image, writer: memory))
    #expect(memory.operations == 0)
    return error
  }
  // x64 cannot enter without its map; the others enter with translation off.
  #expect(refusal(fixture.image(architecture: .x64)) == .entryTablesMismatch)
  #expect(refusal(fixture.image(entryTables: tables)) == .entryTablesMismatch)
  // Too small for the map, and overlapping something already placed.
  #expect(
    refusal(
      fixture.image(
        architecture: .x64, entryTables: GuestAperture(base: 0x1a0000, length: 0x2000)))
      == .entryTablesUnusable)
  #expect(
    refusal(
      fixture.image(
        architecture: .x64, entryTables: GuestAperture(base: 0x17c000, length: 0x8000)))
      == .invalidBootComposition)
  #expect(
    refusal(
      fixture.image(
        architecture: .x64, entryTables: GuestAperture(base: 0x300000, length: 0x8000)))
      == .imageOutsideRam)
}

@Test func directBootX64PublishesAcpiTablesByTheirRootPointerAndRefusesBrokenOnes() throws {
  let fixture = DirectBootFixture()
  let extent = GuestAperture(base: 0x130000, length: 0x20000)
  let tables = GuestAperture(base: 0x1a0000, length: 0x8000)
  let host = try #require(MachineCpuGeometry(sockets: 1, coresPerSocket: 8, threadsPerCore: 1))
  let guest = try #require(
    MachineCpuGeometry(sockets: 1, coresPerSocket: 1, threadsPerCore: 1))
  let topology = try #require(
    MachineCpuTopology(
      architecture: .x64, hostCount: 8, hostGeometry: host, hostCommonFeatures: 0,
      geometry: guest, bootCount: 1, selectedFeatures: 0))
  let power = try #require(TvmmX64PowerControl(sleepControlPort: 0x600, resetPort: 0x604))
  let acpi = try #require(
    TvmmX64Acpi.compose(
      base: extent.base, capacity: extent.length, topology: topology,
      ecam: GuestAperture(base: 0xe000_0000, length: 1 << 20),
      pciMemory: GuestAperture(base: 0xe010_0000, length: 0x0ff0_0000), power: power)
  ).bytes
  var template = directBootTemplate()
  template.deviceTree = 0
  func image(
    _ bytes: [UInt8], architecture: TarwinBootArchitecture = .x64, template: BootInfo
  ) -> TvmmDeviceTreeBootImage {
    fixture.image(
      architecture: architecture, deviceTree: extent, tree: bytes, template: template,
      entryTables: architecture == .x64 ? tables : nil, firmware: .acpi)
  }

  let memory = DirectBootMemory()
  guard
    case .installed(let install) = TvmmDirectBootInstaller.install(
      image(acpi, template: template), writer: memory)
  else {
    Issue.record("valid ACPI direct-boot image was refused")
    return
  }
  // The block names the root pointer and no device tree; the tables are in
  // memory where their own addresses say, reclaimable in the memory map
  // and reachable through the entry identity map.
  #expect(install.handoff.info.rsdp == extent.base && install.handoff.info.deviceTree == 0)
  #expect(validBootInfo(install.handoff.info))
  #expect(memory.slice(extent.base, count: acpi.count) == acpi)
  #expect(
    install.handoff.regions.contains {
      $0.kind == 4 && $0.base == extent.base && $0.length == extent.length
    })
  let root = try #require(install.system).words[1]
  #expect(directBootTranslate(memory, root: root, extent.base + 8) == extent.base + 8)

  // A damaged root pointer, a root table outside the extent, tables that
  // are not ACPI, an architecture tvmm describes by device tree and a
  // template that already names a tree are refused before any write.
  var checksum = acpi
  checksum[9] ^= 1
  var extended = acpi
  extended[33] ^= 1
  var outside = acpi
  outside[24..<32] = [0, 0, 0x20, 0, 0, 0, 0, 0]
  outside[32] = 0
  outside[32] = 0 &- outside[0..<36].reduce(UInt8(0), &+)
  var named = template
  named.deviceTree = 0x170000
  let refusals: [(TvmmDeviceTreeBootImage, TvmmDirectBootInstallError)] = [
    (image(checksum, template: template), .invalidRootPointer),
    (image(extended, template: template), .invalidRootPointer),
    (image(outside, template: template), .invalidRootPointer),
    (image(fixture.tree, template: template), .invalidRootPointer),
    (image(Array(acpi[0..<20]), template: template), .invalidRootPointer),
    (image(acpi, architecture: .aarch64, template: template), .unsupportedFirmwareTables),
    (image(acpi, template: named), .unsupportedFirmwareTables),
  ]
  for (candidate, expected) in refusals {
    let untouched = DirectBootMemory()
    let refusal = installError(TvmmDirectBootInstaller.install(candidate, writer: untouched))
    #expect(refusal == expected)
    #expect(untouched.operations == 0)
  }
}

private func directBootNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Installing bytes necessarily costs in the image size, but not in the
/// numeric size of the RAM aperture or in installation history. Repeating the
/// same cold-machine image at low and high RAM addresses proves there is no
/// scan of guest memory or accumulated installer state.
@Test func directBootInstallCostDoesNotGrowWithMemorySizeOrHistory() {
  let baseFixture = DirectBootFixture()
  let batch = 20
  var times: [UInt64] = []
  var checksum: UInt64 = 0
  var start = directBootNanoseconds()

  for iteration in 0..<(batch * 10) {
    let large = iteration >= batch * 5
    let ramLength = baseFixture.ram.length + (large ? UInt64(1) << 20 : 0)
    let ram = GuestAperture(base: baseFixture.ram.base, length: ramLength)
    let end = ram.base + ram.length
    let handoff = GuestAperture(base: end - 4 * baseFixture.page, length: 4 * baseFixture.page)
    let bootSet = GuestAperture(base: end - 6 * baseFixture.page, length: 2 * baseFixture.page)
    let deviceTree = GuestAperture(base: end - 7 * baseFixture.page, length: baseFixture.page)
    let image = TvmmDeviceTreeBootImage(
      architecture: .aarch64,
      ram: ram,
      kernel: baseFixture.kernel,
      kernelBytes: baseFixture.kernelBytes,
      kernelEntry: baseFixture.kernel.base + 0x140,
      deviceTree: deviceTree,
      deviceTreeBytes: baseFixture.tree,
      bootSet: bootSet,
      bootSetBytes: baseFixture.bootSetBytes,
      handoff: handoff,
      template: directBootTemplate())
    let memory = DirectBootCountingMemory()
    if case .installed(let install) = TvmmDirectBootInstaller.install(image, writer: memory) {
      checksum &+= install.handoff.info.mapCount
    }
    if (iteration + 1) % batch == 0 {
      let end = directBootNanoseconds()
      times.append(end - start)
      start = end
    }
  }

  #expect(checksum != 0)
  let half = times.count / 2
  let early = times[..<half].sorted()[half / 2]
  let late = times[half...].sorted()[half / 2]
  print("direct-boot install batch times (ns per \(batch)): \(times)")
  #expect(late <= max(early * 2, 20_000_000))
}
