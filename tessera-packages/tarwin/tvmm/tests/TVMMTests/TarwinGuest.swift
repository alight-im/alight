import Foundation
import TarwinBoot
import Testing

@testable import TVMM
@testable import TVMMTarwin

#if os(Linux) && arch(x86_64)
  @testable import TVMMLinux
#endif

// A Tessera guest: the Tarwin kernel placed by tarboot's loader and entered
// through the §6.6 x64 state. The tests that need a kernel take a composed
// x64 kernel image from TVMM_TARWIN_KERNEL (tarwin-kernel-x64.img of
// tessera/build/tarwin-kernel) and its unstripped link from
// TVMM_TARWIN_KERNEL_SYMBOLS (tarwin-kernel-x64.elf).

private let tarwinKernelPath = ProcessInfo.processInfo.environment["TVMM_TARWIN_KERNEL"]
private let tarwinSymbolsPath = ProcessInfo.processInfo.environment["TVMM_TARWIN_KERNEL_SYMBOLS"]
private let tarwinRv64KernelPath = ProcessInfo.processInfo.environment["TVMM_TARWIN_KERNEL_RV64"]
private let tarwinAarch64KernelPath = ProcessInfo.processInfo.environment["TVMM_TARWIN_KERNEL_AARCH64"]

private func tarwinKernel() throws -> [UInt8] {
  [UInt8](try Data(contentsOf: URL(fileURLWithPath: try #require(tarwinKernelPath))))
}

private func tarwinRv64Kernel() throws -> [UInt8] {
  [UInt8](try Data(contentsOf: URL(fileURLWithPath: try #require(tarwinRv64KernelPath))))
}

private func tarwinAarch64Kernel() throws -> [UInt8] {
  [UInt8](try Data(contentsOf: URL(fileURLWithPath: try #require(tarwinAarch64KernelPath))))
}

private func tarwinAarch64Firmware(ramBytes: UInt64 = 0x1000_0000) -> ArmMachineFirmware? {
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

private func tarwinRv64Firmware() -> Rv64MachineFirmware? {
  guard let geometry = MachineCpuGeometry(sockets: 1, coresPerSocket: 2, threadsPerCore: 1),
    let topology = MachineCpuTopology(
      architecture: .rv64, hostCount: 512, hostGeometry: geometry, hostCommonFeatures: 0,
      geometry: geometry, bootCount: 1, selectedFeatures: 0),
    let isa = Rv64MachineFirmwareISA(
      isa: "rv64imafdc_zicsr",
      extensions: ["i", "m", "a", "f", "d", "c", "zicsr", "zicntr", "sstc", "ssaia"]),
    let aia = Rv64MachineAiaGeometry(aplicSourceCount: 96, imsicIdentityCount: 255)
  else { return nil }
  return Rv64MachineFirmware(
    ram: GuestAperture(base: 0x8000_0000, length: 0x0800_0000),
    topology: topology, isa: isa, mmuMode: .sv48, timebaseFrequency: 10_000_000,
    ecam: GuestAperture(base: 0x3000_0000, length: 0x100000),
    pciMemory: GuestAperture(base: 0x4000_0000, length: 0x1000_0000),
    aplic: GuestAperture(base: 0x0d00_0000, length: 0x8000),
    imsic: GuestAperture(base: 0x2800_0000, length: 0x2000),
    aia: aia, pciInterruptBase: 16)
}

private func tarwinEntropy(virtual: UInt64 = 5, physical: UInt64 = 9) -> TvmmTarwinBootEntropy {
  TvmmTarwinBootEntropy(
    seed: (1...8).map { UInt64($0) &* 0x0101_0101_0101_0101 }, virtualDraw: virtual,
    physicalDraw: physical)!
}

private func tarwinAcpi(cpus: Int = 1, bootSet: [UInt8] = [1]) throws -> [UInt8] {
  let host = try #require(MachineCpuGeometry(sockets: 1, coresPerSocket: 8, threadsPerCore: 1))
  let guest = try #require(
    MachineCpuGeometry(sockets: 1, coresPerSocket: cpus, threadsPerCore: 1))
  let topology = try #require(
    MachineCpuTopology(
      architecture: .x64, hostCount: 8, hostGeometry: host, hostCommonFeatures: 0,
      geometry: guest, bootCount: 1, selectedFeatures: 0))
  let power = try #require(TvmmX64PowerControl(sleepControlPort: 0x600, resetPort: 0x604))
  let logBytes = try #require(TvmmTarwinBootMeasurements.tcgEventLogByteCount(bootSet: bootSet))
  return try #require(
    TvmmX64Acpi.compose(
      base: TvmmTarwinX64Boot.firmwareTables.base,
      capacity: TvmmTarwinX64Boot.firmwareTables.length / 2, topology: topology,
      ecam: GuestAperture(base: 0xe000_0000, length: 1 << 20),
      pciMemory: GuestAperture(base: 0xe010_0000, length: 0x0ff0_0000), power: power,
      tpm: TvmmTpmWindow.aperture,
      tpmEventLog: GuestAperture(
        base: TvmmTarwinX64Boot.eventLog.base, length: UInt64(logBytes)))
  ).bytes
}

private struct TarwinGuestTestFailure: Error {}

private final class SparseBootMemory: TvmmBootMemoryWriter {
  var written: UInt64 = 0
  func writeZeroes(guestAddress: UInt64, length: UInt64) -> Bool {
    written += length
    return true
  }
  func writeBytes(guestAddress: UInt64, bytes: [UInt8]) -> Bool {
    written += UInt64(bytes.count)
    return true
  }
}

@Test func tarwinGuestRefusesAnImageTheLoaderDoesNotAccept() throws {
  let ram = GuestAperture(base: 0, length: 128 << 20)
  let acpi = try tarwinAcpi()
  var elfLike = [UInt8](repeating: 0, count: 4096)
  elfLike[0..<4] = [0x7f, 0x45, 0x4c, 0x46]
  for kernel in [[], [UInt8](repeating: 0x90, count: 8192), elfLike] {
    #expect(TvmmTarwinKernelLoader.extent(file: kernel, architecture: .x64) == nil)
    #expect(
      TvmmTarwinX64Boot.compose(
        kernel: kernel, bootSet: [1], acpi: acpi, ram: ram, reserved: [],
        entropy: tarwinEntropy()) == nil)
  }
  #expect(TvmmTarwinBootEntropy(seed: [1, 2, 3], virtualDraw: 0, physicalDraw: 0) == nil)

  let rvFirmware = try #require(tarwinRv64Firmware())
  #expect(
    TvmmTarwinRv64Boot.compose(
      kernel: [], bootSet: [1], firmware: rvFirmware, entropy: tarwinEntropy()) == nil)
  #expect(
    TvmmTarwinRv64Boot.compose(
      kernel: [UInt8](repeating: 0x90, count: 8192), bootSet: [1], firmware: rvFirmware,
      entropy: tarwinEntropy()) == nil)

  let armFirmware = try #require(tarwinAarch64Firmware())
  #expect(
    TvmmTarwinAarch64Boot.compose(
      kernel: [], bootSet: [1], firmware: armFirmware, entropy: tarwinEntropy()) == nil)
  #expect(
    TvmmTarwinAarch64Boot.compose(
      kernel: [UInt8](repeating: 0x90, count: 8192), bootSet: [1], firmware: armFirmware,
      entropy: tarwinEntropy()) == nil)
}

@Test(.enabled(if: tarwinAarch64KernelPath != nil))
func tarwinAarch64GuestPlacementInstallsOneMeasuredFirmwareBoot() throws {
  let kernel = try tarwinAarch64Kernel()
  let firmware = try #require(tarwinAarch64Firmware())
  let bootSet = [UInt8](repeating: 0x5a, count: 3 * 4096 + 17)
  var bases = Set<UInt64>()
  for draw in 0..<16 as Range<UInt64> {
    let composed = try #require(
      TvmmTarwinAarch64Boot.compose(
        kernel: kernel, bootSet: bootSet, firmware: firmware,
        entropy: tarwinEntropy(virtual: draw, physical: draw &* 0x9e37_79b9_7f4a_7c15)))
    let image = composed.image
    #expect(image.handoff.base == firmware.ram.base)
    #expect(image.bootSet.base == image.handoff.base + image.handoff.length)
    let eventLog = try #require(image.eventLog)
    #expect(eventLog.base == image.bootSet.base + image.bootSet.length)
    #expect(image.kernel.base % 16_384 == 0)
    #expect(image.kernel.base >= eventLog.base + eventLog.length)
    #expect(image.kernel.base + image.kernel.length <= image.deviceTree.base)
    #expect(image.deviceTree.base + image.deviceTree.length == firmware.ram.base + firmware.ram.length)
    bases.insert(image.kernel.base)

    let memory = SparseBootMemory()
    guard case .installed(let installed) = TvmmDirectBootInstaller.install(image, writer: memory)
    else {
      Issue.record("a composed aarch64 Tessera guest image was refused")
      return
    }
    let info = installed.handoff.info
    #expect(validBootInfo(info))
    #expect(info.deviceTree == image.deviceTree.base)
    #expect(info.rsdp == 0)
    #expect(info.logAddress == eventLog.base)
    #expect(info.logSize == UInt64(composed.eventLog.count))
    #expect(info.kernelPhysical == image.kernel.base)
    #expect(info.kernelVirtual == composed.kernel.virtualBase)
    #expect(installed.entryState == .aarch64(x0: installed.handoff.address))
    for window in firmware.machineReservations {
      #expect(
        installed.handoff.regions.contains {
          $0.base == window.base && $0.length == window.length && $0.kind == 1
        })
    }
  }
  #expect(bases.count > 8)
}

/// Composing an aarch64 guest costs in the kernel image and firmware tree,
/// not in the guest's memory size. The placement arithmetic itself is fixed
/// width; this test keeps it that way as memory shapes grow.
@Test(.enabled(if: tarwinAarch64KernelPath != nil))
func tarwinAarch64GuestCompositionCostDoesNotGrowWithGuestMemory() throws {
  let kernel = try tarwinAarch64Kernel()
  let clock = ContinuousClock()
  func cost(_ ramBytes: UInt64) throws -> Duration {
    guard let firmware = tarwinAarch64Firmware(ramBytes: ramBytes)
    else { throw TarwinGuestTestFailure() }
    var best = Duration.seconds(1000)
    for round in 0..<20 as Range<UInt64> {
      let start = clock.now
      _ = try #require(
        TvmmTarwinAarch64Boot.compose(
          kernel: kernel, bootSet: [1, 2, 3], firmware: firmware,
          entropy: tarwinEntropy(virtual: round, physical: round &* 77)))
      best = min(best, clock.now - start)
    }
    return best
  }
  let small = try cost(64 << 20)
  let large = try cost(3 << 30)
  print("tarwin aarch64 guest composition: \(small) at 64 MiB, \(large) at 3 GiB")
  #expect(large < small * 4 + .milliseconds(1))
}

@Test(.enabled(if: tarwinRv64KernelPath != nil))
func tarwinRv64GuestPlacementInstallsOneMeasuredFirmwareBoot() throws {
  let kernel = try tarwinRv64Kernel()
  let firmware = try #require(tarwinRv64Firmware())
  let bootSet = [UInt8](repeating: 0x5a, count: 3 * 4096 + 17)
  var bases = Set<UInt64>()
  for draw in 0..<16 as Range<UInt64> {
    let composed = try #require(
      TvmmTarwinRv64Boot.compose(
        kernel: kernel, bootSet: bootSet, firmware: firmware,
        entropy: tarwinEntropy(virtual: draw, physical: draw &* 0x9e37_79b9_7f4a_7c15)))
    let image = composed.image
    #expect(image.handoff.base == firmware.ram.base)
    #expect(image.bootSet.base == image.handoff.base + image.handoff.length)
    let eventLog = try #require(image.eventLog)
    #expect(eventLog.base == image.bootSet.base + image.bootSet.length)
    #expect(image.kernel.base % 4096 == 0)
    #expect(image.kernel.base >= eventLog.base + eventLog.length)
    #expect(image.kernel.base + image.kernel.length <= image.deviceTree.base)
    #expect(image.deviceTree.base + image.deviceTree.length == firmware.ram.base + firmware.ram.length)
    bases.insert(image.kernel.base)

    let memory = SparseBootMemory()
    guard case .installed(let installed) = TvmmDirectBootInstaller.install(image, writer: memory)
    else {
      Issue.record("a composed rv64 Tessera guest image was refused")
      return
    }
    let info = installed.handoff.info
    #expect(validBootInfo(info))
    #expect(info.deviceTree == image.deviceTree.base)
    #expect(info.rsdp == 0)
    #expect(info.logAddress == eventLog.base)
    #expect(info.logSize == UInt64(composed.eventLog.count))
    #expect(info.kernelPhysical == image.kernel.base)
    #expect(info.kernelVirtual == composed.kernel.virtualBase)
    #expect(installed.entryState == .rv64(a0: 0, a1: installed.handoff.address))
    for window in firmware.machineReservations {
      #expect(
        installed.handoff.regions.contains {
          $0.base == window.base && $0.length == window.length && $0.kind == 1
        })
    }
  }
  #expect(bases.count > 8)
}

@Test(.enabled(if: tarwinKernelPath != nil))
func tarwinGuestPlacementKeepsTheKernelInRamClearOfEveryOtherExtent() throws {
  let kernel = try tarwinKernel()
  let bootSet = [UInt8](repeating: 0x5a, count: 3 * 4096 + 17)
  let acpi = try tarwinAcpi(bootSet: bootSet)
  let ram = GuestAperture(base: 0, length: 96 << 20)
  var bases = Set<UInt64>()
  var positions = Set<UInt64>()
  for draw in 0..<64 as Range<UInt64> {
    let physicalDraw = draw &* 0x9e37_79b9_7f4a_7c15
    let composed = try #require(
      TvmmTarwinX64Boot.compose(
        kernel: kernel, bootSet: bootSet, acpi: acpi, ram: ram,
        reserved: [GuestAperture(base: 0xe000_0000, length: 1 << 20)],
        entropy: tarwinEntropy(virtual: draw, physical: physicalDraw)))
    let image = composed.image
    #expect(image.kernel.base % 4096 == 0)
    #expect(image.kernel.base >= image.bootSet.base + image.bootSet.length)
    #expect(image.kernel.base + image.kernel.length <= ram.length)
    #expect(image.kernelEntry >= image.kernel.base)
    #expect(image.kernelEntry < image.kernel.base + image.kernel.length)
    bases.insert(image.kernel.base)
    positions.insert(composed.kernel.virtualBase)

    // The installer accepts it and publishes what §6.6 and A.1 name.
    let memory = SparseBootMemory()
    guard case .installed(let installed) = TvmmDirectBootInstaller.install(image, writer: memory)
    else {
      Issue.record("a composed Tessera guest image was refused")
      return
    }
    let info = installed.handoff.info
    #expect(validBootInfo(info))
    #expect(info.rsdp == TvmmTarwinX64Boot.firmwareTables.base && info.deviceTree == 0)
    #expect(info.logAddress == TvmmTarwinX64Boot.eventLog.base)
    #expect(info.logSize == UInt64(composed.eventLog.count))
    let logOffset = Int(TvmmTarwinX64Boot.eventLog.base - TvmmTarwinX64Boot.firmwareTables.base)
    #expect(
      Array(image.deviceTreeBytes[logOffset..<logOffset + composed.eventLog.count])
        == composed.eventLog)
    #expect(info.kernelPhysical == image.kernel.base)
    #expect(info.kernelVirtual == composed.kernel.virtualBase)
    #expect(installed.entryState == .x64(rdi: installed.handoff.address))
    #expect(installed.system != nil)
  }
  // Different draws give different placements.
  #expect(bases.count > 32 && positions.count == 64)

  // The relocated image depends on where it is placed, and a memory too
  // small for the kernel above the boot set is refused.
  let a = try #require(
    TvmmTarwinKernelLoader.load(file: kernel, architecture: .x64, physicalBase: 0x20_0000, positionIndex: 1))
  let b = try #require(
    TvmmTarwinKernelLoader.load(file: kernel, architecture: .x64, physicalBase: 0x20_0000, positionIndex: 2))
  #expect(a.bytes.count == b.bytes.count && a.virtualBase != b.virtualBase)
  #expect(
    TvmmTarwinX64Boot.compose(
      kernel: kernel, bootSet: bootSet, acpi: acpi,
      ram: GuestAperture(base: 0, length: 0x15_0000), reserved: [], entropy: tarwinEntropy())
      == nil)
}

/// A Tessera guest with RAM on both sides of the device window (VM-055):
/// everything the boot places is below the window, wherever the draws put
/// the kernel, and the memory map the kernel is handed has the RAM above
/// the window as usable memory and nothing in the window but what was
/// reserved there.
@Test(.enabled(if: tarwinKernelPath != nil))
func tarwinGuestWithRamAboveTheDeviceWindowBootsBelowItAndIsToldOfAllItsRam() throws {
  let kernel = try tarwinKernel()
  let bootSet = [UInt8](repeating: 0x5a, count: 3 * 4096 + 17)
  let acpi = try tarwinAcpi(bootSet: bootSet)
  let window = GuestAperture(base: 0xe000_0000, length: 0x2000_0000)
  let above: UInt64 = 1 << 30
  let ram = try #require(
    GuestAperture(base: 0, length: window.base + window.length + above, gap: window))
  let ecam = GuestAperture(base: window.base, length: 1 << 20)
  for draw in 0..<16 as Range<UInt64> {
    let composed = try #require(
      TvmmTarwinX64Boot.compose(
        kernel: kernel, bootSet: bootSet, acpi: acpi, ram: ram, reserved: [ecam],
        entropy: tarwinEntropy(virtual: draw, physical: draw &* 0x9e37_79b9_7f4a_7c15)))
    let image = composed.image
    for extent in [image.kernel, image.bootSet, image.handoff] {
      #expect(extent.base + extent.length <= window.base)
    }
    guard
      case .installed(let installed) = TvmmDirectBootInstaller.install(
        image, writer: SparseBootMemory())
    else {
      Issue.record("a composed Tessera guest image was refused")
      return
    }
    var usableAbove: UInt64 = 0
    for region in installed.handoff.regions {
      let end = region.base + region.length
      if region.kind == 0 {
        #expect(end <= window.base || region.base >= window.base + window.length)
        if region.base >= window.base + window.length { usableAbove += region.length }
      }
      #expect(end <= ram.base + ram.length)
    }
    #expect(usableAbove == above)
  }
}

/// Composing a guest costs in the kernel image's size, not in the guest's
/// memory size.
@Test(.enabled(if: tarwinKernelPath != nil))
func tarwinGuestCompositionCostDoesNotGrowWithGuestMemory() throws {
  let kernel = try tarwinKernel()
  let acpi = try tarwinAcpi()
  let clock = ContinuousClock()
  func cost(_ ramBytes: UInt64) throws -> Duration {
    var best = Duration.seconds(1000)
    for round in 0..<20 as Range<UInt64> {
      let start = clock.now
      _ = try #require(
        TvmmTarwinX64Boot.compose(
          kernel: kernel, bootSet: [1, 2, 3], acpi: acpi,
          ram: GuestAperture(base: 0, length: ramBytes), reserved: [],
          entropy: tarwinEntropy(virtual: round, physical: round &* 77)))
      best = min(best, clock.now - start)
    }
    return best
  }
  let small = try cost(64 << 20)
  let large = try cost(3 << 30)
  print("tarwin guest composition: \(small) at 64 MiB, \(large) at 3 GiB")
  #expect(large < small * 4 + .milliseconds(1))
}

#if os(Linux) && arch(x86_64)
  /// The value of a symbol in a 64-bit little-endian ELF's symbol table.
  private func elfSymbol(_ file: [UInt8], _ name: String) -> UInt64? {
    func word(_ at: Int, _ size: Int) -> UInt64 {
      (0..<size).reduce(UInt64(0)) { $0 | UInt64(file[at + $1]) << ($1 * 8) }
    }
    guard file.count >= 64, Array(file[0..<4]) == [0x7f, 0x45, 0x4c, 0x46] else { return nil }
    let sections = Int(word(40, 8))
    let count = Int(word(60, 2))
    guard Int(word(58, 2)) == 64, sections + count * 64 <= file.count else { return nil }
    for index in 0..<count where word(sections + index * 64 + 4, 4) == 2 {
      let header = sections + index * 64
      let strings = sections + Int(word(header + 40, 4)) * 64
      let stringBase = Int(word(strings + 24, 8))
      let table = Int(word(header + 24, 8))
      let wanted = Array(name.utf8) + [0]
      for at in stride(from: table, to: table + Int(word(header + 32, 8)), by: 24) {
        let text = stringBase + Int(word(at, 4))
        guard text + wanted.count <= file.count else { continue }
        if Array(file[text..<(text + wanted.count)]) == wanted { return word(at + 8, 8) }
      }
    }
    return nil
  }

  private final class Placement: @unchecked Sendable {
    let lock = NSLock()
    var physical: UInt64?
    var end: Result<TvmmMachineEnd, LinuxGuestError>?
  }

  /// The Tarwin kernel boots on tvmm's machine under KVM: entered in the
  /// §6.6 state with tvmm's handoff block and ACPI tables, it admits the
  /// handoff, builds its own translation tables, crosses to its virtual base
  /// and publishes the `virtual` stage in its boot record. Everything up to
  /// there depends on what tvmm handed over; the test requires it, requires
  /// that the guest keeps running without a fault, and reports the last
  /// stage the kernel published within a further interval (`memory` is the
  /// last one the composed kernel has).
  @Test(
    .enabled(if: KvmCallGate() != nil && tarwinKernelPath != nil && tarwinSymbolsPath != nil),
    arguments: [1, 2])
  func tarwinKernelBootsOnTvmmToItsVirtualBase(cpus: Int) throws {
    let kernel = try tarwinKernel()
    let symbols = [UInt8](
      try Data(contentsOf: URL(fileURLWithPath: try #require(tarwinSymbolsPath))))
    let record = try #require(elfSymbol(symbols, "__tarwin_boot_record"))

    let control = HostMachineControl()
    let placement = Placement()
    var configuration = TarwinGuestConfiguration(
      kernel: kernel, bootSet: [UInt8](repeating: 0, count: 4096), memoryBytes: 128 << 20)
    configuration.cpus = cpus
    configuration.control = control
    var sink: [Int32] = [0, 0]
    #expect(pipe(&sink) == 0)
    defer {
      close(sink[0])
      close(sink[1])
    }
    configuration.consoleOutput = sink[1]
    configuration.placed = { physical, _ in
      placement.lock.withLock { placement.physical = physical }
    }
    let ready = configuration
    let started = ContinuousClock.now
    let thread = Thread {
      let end = TarwinGuest.run(ready)
      placement.lock.withLock { placement.end = end }
    }
    thread.start()

    // The boot record's last word is the stage the kernel reached, under
    // the record's mark (tessera/build/tarwin-kernel BootRecord.swift).
    let mark: UInt64 = 0x5441_5257_494e_0000
    var stage: UInt64 = 0
    var reached: Duration?
    while ContinuousClock.now - started < .seconds(30) {
      let (physical, end) = placement.lock.withLock { (placement.physical, placement.end) }
      if let physical, let bytes = control.read(guestAddress: physical + record + 4088, count: 8) {
        stage = bytes.enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << ($1.offset * 8) }
        if stage == mark | 4 { break }
        if stage >= mark | 2, stage <= mark | 4 {
          let now = ContinuousClock.now - started
          if reached == nil { reached = now }
          if let reached, now - reached > .seconds(2) { break }
        }
      }
      if end != nil { break }
      usleep(2000)
    }
    control.stop()
    while !thread.isFinished { usleep(1000) }
    let end = placement.lock.withLock { placement.end }
    #expect(
      stage >= mark | 2 && stage <= mark | 4,
      "the kernel stopped at stage word \(String(stage, radix: 16))")
    // Still running when stopped: no fault ended the machine.
    #expect(end.map { $0 == .success(.stopped) } ?? false)
    if let reached {
      print("tarwin guest (\(cpus) cpu): virtual stage after \(reached), last stage \(stage & 0xffff)")
    }
  }
#endif
