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
    template: BootInfo? = nil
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
      template: template ?? directBootTemplate(),
      hart: hart)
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

private func directBootNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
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
