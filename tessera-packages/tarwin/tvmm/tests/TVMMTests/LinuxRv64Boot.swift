import Foundation
import Testing

@testable import TVMM

// Linux rv64 direct boot is behavior against the architecture's boot
// protocol: the kernel lands where its header names on a PMD boundary, the
// device tree carries exact initrd evidence, a0/a1 are the ordered-boot
// arguments, and malformed or nonfitting input composes no partial machine.

private func linuxRv64Topology(cores: Int = 2) -> MachineCpuTopology? {
  guard let geometry = MachineCpuGeometry(sockets: 1, coresPerSocket: cores, threadsPerCore: 1)
  else { return nil }
  return MachineCpuTopology(
    architecture: .rv64, hostCount: 512, hostGeometry: geometry, hostCommonFeatures: 0,
    geometry: geometry, bootCount: 1, selectedFeatures: 0)
}

private func linuxRv64ISA() -> Rv64MachineFirmwareISA? {
  Rv64MachineFirmwareISA(
    isa: "rv64imafdc_zicsr",
    extensions: ["i", "m", "a", "f", "d", "c", "zicsr", "zicntr", "sstc", "ssaia"])
}

private func linuxRv64TestFirmware(
  ramBytes: UInt64 = 0x1000_0000, ramBase: UInt64 = 0x8000_0000
) -> Rv64MachineFirmware? {
  guard let topology = linuxRv64Topology(), let isa = linuxRv64ISA(),
    let aia = Rv64MachineAiaGeometry(aplicSourceCount: 96, imsicIdentityCount: 255)
  else { return nil }
  return Rv64MachineFirmware(
    ram: GuestAperture(base: ramBase, length: ramBytes),
    topology: topology, isa: isa, mmuMode: .sv48, timebaseFrequency: 10_000_000,
    ecam: GuestAperture(base: 0x3000_0000, length: 0x100000),
    pciMemory: GuestAperture(base: 0x4000_0000, length: 0x1000_0000),
    aplic: GuestAperture(base: 0x0d00_0000, length: 0x8000),
    imsic: GuestAperture(base: 0x2800_0000, length: 0x2000),
    aia: aia, pciInterruptBase: 16, bootArguments: "firmware-bootargs")
}

private func linuxRv64KernelFixture(
  bytes: Int = 8192, imageBytes: UInt64 = 0x6000, textOffset: UInt64 = 0x200000
) -> [UInt8] {
  var kernel = [UInt8](repeating: 0x5a, count: bytes)
  func put(_ value: UInt64, at offset: Int, width: Int = 8) {
    for index in 0..<width {
      kernel[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8))
    }
  }
  put(textOffset, at: 8)
  put(imageBytes, at: 16)
  put(0, at: 24)
  put(2, at: 32, width: 4)  // header major 0, minor 2
  kernel[0x38] = 0x52
  kernel[0x39] = 0x53
  kernel[0x3a] = 0x43
  kernel[0x3b] = 0x05
  return kernel
}

private func linuxRv64Contains(_ bytes: [UInt8], _ needle: [UInt8]) -> Bool {
  guard !needle.isEmpty, needle.count <= bytes.count else { return false }
  for index in 0...(bytes.count - needle.count)
  where Array(bytes[index..<(index + needle.count)]) == needle {
    return true
  }
  return false
}

private func linuxRv64Occurrences(_ bytes: [UInt8], of needle: [UInt8]) -> Int {
  guard !needle.isEmpty, needle.count <= bytes.count else { return 0 }
  var count = 0
  for index in 0...(bytes.count - needle.count)
  where Array(bytes[index..<(index + needle.count)]) == needle {
    count += 1
  }
  return count
}

private func linuxRv64BE64(_ value: UInt64) -> [UInt8] {
  (0..<8).map { UInt8(truncatingIfNeeded: value >> ((7 - $0) * 8)) }
}

private struct LinuxRv64BootTestFailure: Error {}

@Test func linuxRv64BootComposesOneDisjointProtocolImage() throws {
  let firmware = try #require(linuxRv64TestFirmware())
  let kernelBytes = linuxRv64KernelFixture()
  let kernel = try #require(TvmmLinuxRv64Image(image: kernelBytes))
  let initrd = [UInt8](repeating: 0xa5, count: 5000)
  let command = [UInt8]("console=hvc0 root=/dev/ram0 panic=-1".utf8)
  let boot = try #require(
    TvmmLinuxRv64Boot.compose(
      image: kernel, initrd: initrd, commandLine: command, firmware: firmware))

  let low = firmware.ram.extents[0]
  #expect(boot.kernel.base == low.base + kernel.textOffset)
  #expect(boot.kernel.base % (2 << 20) == 0)
  #expect(boot.entry == boot.kernel.base)
  #expect(boot.deviceTree.base % 8 == 0)
  #expect(boot.deviceTree.base + boot.deviceTree.length <= low.base + low.length)
  #expect(boot.kernel.base + boot.kernel.length <= (boot.initrd?.base ?? boot.deviceTree.base))
  if let initrdAperture = boot.initrd {
    #expect(initrdAperture.base % 4096 == 0)
    #expect(initrdAperture.base + initrdAperture.length <= boot.deviceTree.base)
  } else {
    Issue.record("the composed boot lost its initrd")
  }
  #expect(boot.entryState == .rv64(a0: 0, a1: boot.deviceTree.base))
  #expect(boot.machineReservations == firmware.machineReservations)

  var memory: [UInt64: UInt8] = [:]
  for write in boot.writes {
    for (index, byte) in write.bytes.enumerated() {
      memory[write.address + UInt64(index)] = byte
    }
  }
  func bytes(at address: UInt64, count: Int) -> [UInt8] {
    (0..<count).map { memory[address + UInt64($0)] ?? 0 }
  }
  #expect(bytes(at: boot.kernel.base, count: kernelBytes.count) == kernelBytes)
  if let initrdAperture = boot.initrd {
    #expect(bytes(at: initrdAperture.base, count: initrd.count) == initrd)
  }
  let tree = bytes(at: boot.deviceTree.base, count: Int(boot.deviceTree.length))
  #expect(tree == boot.deviceTreeBytes)
  #expect(Array(tree[0..<4]) == [0xd0, 0x0d, 0xfe, 0xed])
  #expect(linuxRv64Contains(tree, command))
  #expect(linuxRv64Contains(tree, [UInt8]("linux,initrd-start".utf8)))
  // The firmware's placeholder bootargs are replaced rather than duplicated:
  // the guest must see exactly one command-line authority.
  #expect(linuxRv64Occurrences(tree, of: [UInt8]("bootargs".utf8)) == 1)
  #expect(!linuxRv64Contains(tree, [UInt8]("firmware-bootargs".utf8)))
  if let initrdAperture = boot.initrd {
    #expect(linuxRv64Contains(tree, linuxRv64BE64(initrdAperture.base)))
    #expect(linuxRv64Contains(tree, linuxRv64BE64(initrdAperture.base + UInt64(initrd.count))))
  }
}

@Test func linuxRv64BootWithoutInitrdOmitsItsChosenCells() throws {
  let firmware = try #require(linuxRv64TestFirmware())
  let image = try #require(TvmmLinuxRv64Image(image: linuxRv64KernelFixture()))
  let boot = try #require(
    TvmmLinuxRv64Boot.compose(
      image: image, initrd: [], commandLine: [UInt8]("quiet".utf8), firmware: firmware))
  #expect(boot.initrd == nil)
  #expect(!linuxRv64Contains(boot.deviceTreeBytes, [UInt8]("linux,initrd-start".utf8)))
  #expect(!linuxRv64Contains(boot.deviceTreeBytes, [UInt8]("linux,initrd-end".utf8)))
}

@Test func linuxRv64BootRefusesMalformedOrNonfittingInputBeforeComposition() throws {
  let firmware = try #require(linuxRv64TestFirmware())
  let good = linuxRv64KernelFixture()
  #expect(TvmmLinuxRv64Image(image: []) == nil)
  #expect(TvmmLinuxRv64Image(image: [UInt8](repeating: 0, count: 4096)) == nil)
  var bigEndian = good
  bigEndian[24] = 1
  #expect(TvmmLinuxRv64Image(image: bigEndian) == nil)
  var futureMajor = good
  futureMajor[34] = 1  // version's big-endian major byte in little-endian storage
  #expect(TvmmLinuxRv64Image(image: futureMajor) == nil)
  var undersized = good
  for index in 0..<8 {
    undersized[16 + index] = UInt8(truncatingIfNeeded: UInt64(4096) >> (index * 8))
  }
  #expect(TvmmLinuxRv64Image(image: undersized) == nil)

  let image = try #require(TvmmLinuxRv64Image(image: good))
  #expect(
    TvmmLinuxRv64Boot.compose(
      image: image, initrd: [], commandLine: [0], firmware: firmware) == nil)
  guard let narrow = linuxRv64TestFirmware(ramBytes: 4 << 20) else {
    throw LinuxRv64BootTestFailure()
  }
  #expect(
    TvmmLinuxRv64Boot.compose(
      image: image, initrd: [UInt8](repeating: 1, count: 4 << 20),
      commandLine: [], firmware: narrow) == nil)
  guard let unaligned = linuxRv64TestFirmware(ramBase: 0x8000_1000) else {
    throw LinuxRv64BootTestFailure()
  }
  #expect(
    TvmmLinuxRv64Boot.compose(image: image, initrd: [], commandLine: [], firmware: unaligned) == nil)

  let unalignedOffset = try #require(
    TvmmLinuxRv64Image(image: linuxRv64KernelFixture(textOffset: 0x201000)))
  #expect(
    TvmmLinuxRv64Boot.compose(
      image: unalignedOffset, initrd: [], commandLine: [], firmware: firmware) == nil)
}

@Test func linuxRv64BootCompositionCostDoesNotGrowWithGuestMemory() throws {
  let image = try #require(TvmmLinuxRv64Image(image: linuxRv64KernelFixture()))
  let clock = ContinuousClock()
  func cost(_ ramBytes: UInt64) throws -> Duration {
    guard let firmware = linuxRv64TestFirmware(ramBytes: ramBytes)
    else { throw LinuxRv64BootTestFailure() }
    var best = Duration.seconds(1000)
    for _ in 0..<20 {
      let start = clock.now
      _ = try #require(
        TvmmLinuxRv64Boot.compose(
          image: image, initrd: [1, 2, 3], commandLine: [UInt8]("quiet".utf8),
          firmware: firmware))
      best = min(best, clock.now - start)
    }
    return best
  }
  let small = try cost(64 << 20)
  let large = try cost(3 << 30)
  print("linux rv64 boot composition: \(small) at 64 MiB, \(large) at 3 GiB")
  #expect(large < small * 4 + .milliseconds(1))
}
