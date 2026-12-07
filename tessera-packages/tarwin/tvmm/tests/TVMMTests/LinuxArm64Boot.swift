import Foundation
import Testing

@testable import TVMM

// Linux aarch64 direct boot is behavior, not header restatement: the composed
// bytes must land exactly where the boot protocol enters them, the firmware
// tree must carry usable initrd evidence, and malformed or nonfitting inputs
// must produce no partial machine image.

private func linuxArm64TestFirmware(ramBytes: UInt64 = 0x1000_0000) -> ArmMachineFirmware? {
  guard let geometry = MachineCpuGeometry(sockets: 1, coresPerSocket: 2, threadsPerCore: 1),
    let topology = MachineCpuTopology(
      architecture: .aarch64, hostCount: 512, hostGeometry: geometry, hostCommonFeatures: 0,
      geometry: geometry, bootCount: 1, selectedFeatures: 0)
  else { return nil }
  return ArmMachineFirmware(
    ram: GuestAperture(base: 0x4000_0000, length: ramBytes),
    topology: topology,
    ecam: GuestAperture(base: 0x1000_0000, length: 0x100000),
    pciMemory: GuestAperture(base: 0x2000_0000, length: 0x1000_0000),
    gicDistributor: GuestAperture(base: 0x0800_0000, length: 0x10000),
    gicRedistributor: GuestAperture(base: 0x080a_0000, length: 0x40000),
    its: GuestAperture(base: 0x0810_0000, length: 0x20000),
    pciInterruptBase: 32)
}

private func linuxArm64KernelFixture(bytes: Int = 8192, imageBytes: UInt64 = 0x6000) -> [UInt8] {
  var kernel = [UInt8](repeating: 0x5a, count: bytes)
  func put(_ value: UInt64, at offset: Int, width: Int = 8) {
    for index in 0..<width {
      kernel[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8))
    }
  }
  put(0x80000, at: 8)
  put(imageBytes, at: 16)
  put(0, at: 24)
  kernel[0x38] = 0x41
  kernel[0x39] = 0x52
  kernel[0x3a] = 0x4d
  kernel[0x3b] = 0x64
  return kernel
}

private func linuxArm64Contains(_ bytes: [UInt8], _ needle: [UInt8]) -> Bool {
  guard !needle.isEmpty, needle.count <= bytes.count else { return false }
  for index in 0...(bytes.count - needle.count)
  where Array(bytes[index..<(index + needle.count)]) == needle {
    return true
  }
  return false
}

private func linuxArm64BE64(_ value: UInt64) -> [UInt8] {
  (0..<8).map { UInt8(truncatingIfNeeded: value >> ((7 - $0) * 8)) }
}

private struct LinuxArm64BootTestFailure: Error {}

@Test func linuxArm64BootComposesOneDisjointProtocolImage() throws {
  let firmware = try #require(linuxArm64TestFirmware())
  let kernelBytes = linuxArm64KernelFixture()
  let kernel = try #require(TvmmLinuxArm64Image(image: kernelBytes))
  let initrd = [UInt8](repeating: 0xa5, count: 5000)
  let command = [UInt8]("console=hvc0 root=/dev/ram0 panic=-1".utf8)
  let boot = try #require(
    TvmmLinuxArm64Boot.compose(
      image: kernel, initrd: initrd, commandLine: command, firmware: firmware))

  let low = firmware.ram.extents[0]
  #expect(boot.kernel.base >= low.base)
  #expect(boot.kernel.base % 4096 == 0)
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
  #expect(boot.entryState == .aarch64(x0: boot.deviceTree.base))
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
  #expect(linuxArm64Contains(tree, command))
  #expect(linuxArm64Contains(tree, [UInt8]("linux,initrd-start".utf8)))
  if let initrdAperture = boot.initrd {
    #expect(linuxArm64Contains(tree, linuxArm64BE64(initrdAperture.base)))
    #expect(linuxArm64Contains(tree, linuxArm64BE64(initrdAperture.base + UInt64(initrd.count))))
  }
}

@Test func linuxArm64BootRefusesMalformedOrNonfittingInputBeforeComposition() throws {
  let firmware = try #require(linuxArm64TestFirmware())
  let good = linuxArm64KernelFixture()
  #expect(TvmmLinuxArm64Image(image: []) == nil)
  #expect(TvmmLinuxArm64Image(image: [UInt8](repeating: 0, count: 4096)) == nil)
  var bigEndian = good
  bigEndian[24] = 1
  #expect(TvmmLinuxArm64Image(image: bigEndian) == nil)
  var undersized = good
  for index in 0..<8 {
    undersized[16 + index] = UInt8(truncatingIfNeeded: UInt64(4096) >> (index * 8))
  }
  #expect(TvmmLinuxArm64Image(image: undersized) == nil)

  let image = try #require(TvmmLinuxArm64Image(image: good))
  #expect(
    TvmmLinuxArm64Boot.compose(
      image: image, initrd: [], commandLine: [0], firmware: firmware) == nil)
  guard let narrow = linuxArm64TestFirmware(ramBytes: 4 << 20) else {
    throw LinuxArm64BootTestFailure()
  }
  #expect(
    TvmmLinuxArm64Boot.compose(
      image: image, initrd: [UInt8](repeating: 1, count: 4 << 20),
      commandLine: [], firmware: narrow) == nil)
  guard let small = linuxArm64TestFirmware(ramBytes: 0x80000) else {
    throw LinuxArm64BootTestFailure()
  }
  #expect(TvmmLinuxArm64Boot.compose(image: image, initrd: [], commandLine: [], firmware: small) == nil)
}

@Test func linuxArm64BootCompositionCostDoesNotGrowWithGuestMemory() throws {
  let image = try #require(TvmmLinuxArm64Image(image: linuxArm64KernelFixture()))
  let clock = ContinuousClock()
  func cost(_ ramBytes: UInt64) throws -> Duration {
    guard let firmware = linuxArm64TestFirmware(ramBytes: ramBytes)
    else { throw LinuxArm64BootTestFailure() }
    var best = Duration.seconds(1000)
    for _ in 0..<20 {
      let start = clock.now
      _ = try #require(
        TvmmLinuxArm64Boot.compose(
          image: image, initrd: [1, 2, 3], commandLine: [UInt8]("quiet".utf8),
          firmware: firmware))
      best = min(best, clock.now - start)
    }
    return best
  }
  let small = try cost(64 << 20)
  let large = try cost(3 << 30)
  print("linux aarch64 boot composition: \(small) at 64 MiB, \(large) at 3 GiB")
  #expect(large < small * 4 + .milliseconds(1))
}
