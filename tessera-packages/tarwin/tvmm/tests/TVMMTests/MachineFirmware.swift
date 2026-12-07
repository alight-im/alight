import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func machineCells(_ bytes: [UInt8]) -> [UInt32] {
  guard bytes.count % 4 == 0 else { return [] }
  var result: [UInt32] = []
  for offset in stride(from: 0, to: bytes.count, by: 4) {
    result.append(
      UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
        | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3]))
  }
  return result
}

private func machineProperty(_ node: FdtNode, _ name: String) -> [UInt8]? {
  node.properties.first { $0.name == name }?.value
}

private func machineChild(_ node: FdtNode, _ name: String) -> FdtNode? {
  node.children.first { $0.name == name }
}

private func machineTopology(
  architecture: MachineCpuArchitecture = .aarch64,
  sockets: Int = 1,
  cores: Int = 2,
  threads: Int = 1,
  bootCount: Int = 1
) -> MachineCpuTopology? {
  guard let host = MachineCpuGeometry(
    sockets: sockets, coresPerSocket: cores, threadsPerCore: threads)
  else { return nil }
  return MachineCpuTopology(
    architecture: architecture, hostCount: 512, hostGeometry: host,
    hostCommonFeatures: 0, geometry: host, bootCount: bootCount,
    selectedFeatures: 0)
}

private struct MachineFirmwareFixture {
  let ram = GuestAperture(base: 0x40000000, length: 0x10000000)
  let ecam = GuestAperture(base: 0x10000000, length: 0x100000)
  let pciMemory = GuestAperture(base: 0x20000000, length: 0x10000000)
  let distributor = GuestAperture(base: 0x08000000, length: 0x10000)
  let redistributor = GuestAperture(base: 0x080a0000, length: 0x40000)
  let its = GuestAperture(base: 0x08100000, length: 0x20000)
  let interruptBase: UInt32 = 32
  let topology: MachineCpuTopology

  init?(topology: MachineCpuTopology) {
    guard topology.maximumCount == 2 else { return nil }
    self.topology = topology
  }

  func firmware(bootArguments: String? = nil) -> ArmMachineFirmware? {
    ArmMachineFirmware(
      ram: ram, topology: topology, ecam: ecam, pciMemory: pciMemory,
      gicDistributor: distributor, gicRedistributor: redistributor, its: its,
      pciInterruptBase: interruptBase, bootArguments: bootArguments)
  }
}

private func machineFixture() -> MachineFirmwareFixture? {
  guard let topology = machineTopology() else { return nil }
  return MachineFirmwareFixture(topology: topology)
}

@Test func armMachineFirmwareComposesOneCoherentLinuxBootTree() {
  guard let fixture = machineFixture(),
    let firmware = fixture.firmware(bootArguments: "console=ttyAMA0")
  else {
    Issue.record("valid machine firmware composition was rejected")
    return
  }
  let root = firmware.root
  #expect(firmware.ram == fixture.ram)
  #expect(firmware.machineReservations == [
    fixture.ecam, fixture.pciMemory, fixture.distributor, fixture.redistributor, fixture.its,
  ])
  #expect(machineProperty(root, "compatible") == fdtString("tessera,tvmm"))
  #expect(machineCells(machineProperty(root, "interrupt-parent") ?? []) == [1])

  guard let memory = machineChild(root, "memory@40000000"),
    let cpus = machineChild(root, "cpus"),
    let gic = machineChild(root, "interrupt-controller@8000000"),
    let psci = machineChild(root, "psci"),
    let pci = machineChild(root, "pcie@10000000"),
    let timer = machineChild(root, "timer"),
    let chosen = machineChild(root, "chosen")
  else {
    Issue.record("machine firmware omitted a required node")
    return
  }

  #expect(machineCells(machineProperty(memory, "reg") ?? []) == [
    0, 0x40000000, 0, 0x10000000,
  ])
  #expect(cpus.children.count == 2)
  #expect(cpus.children[0].name == "cpu@0")
  #expect(cpus.children[1].name == "cpu@100")
  #expect(machineCells(machineProperty(cpus.children[1], "reg") ?? []) == [0, 0x100])
  #expect(machineProperty(cpus.children[1], "enable-method") == fdtString("psci"))
  #expect(machineProperty(gic, "compatible") == fdtString("arm,gic-v3"))
  #expect(machineProperty(psci, "method") == fdtString("hvc"))
  #expect(machineCells(machineProperty(pci, "msi-map") ?? []) == [0, 2, 0, 0x100])
  #expect(machineCells(machineProperty(timer, "interrupts") ?? []) == [
    1, 13, 4, 1, 14, 4, 1, 11, 4, 1, 10, 4,
  ])
  #expect(machineProperty(timer, "always-on") == [])
  #expect(machineProperty(chosen, "bootargs") == fdtString("console=ttyAMA0"))

  guard let blob = firmware.flattened() else {
    Issue.record("coherent machine firmware did not serialize")
    return
  }
  #expect(blob.count > 4096)
  #expect(Array(blob[0..<4]) == [0xd0, 0x0d, 0xfe, 0xed])
  #expect(machineCells(Array(blob[28..<32])) == [0])
}

@Test func armMachineFirmwarePublishesEveryHotplugCapabilityCpu() {
  guard let topology = machineTopology(sockets: 1, cores: 1, threads: 2, bootCount: 1),
    topology.maximumCount == 2,
    let fixture = MachineFirmwareFixture(topology: topology),
    let firmware = fixture.firmware()
  else {
    Issue.record("valid two-thread topology was rejected")
    return
  }
  guard let cpus = machineChild(firmware.root, "cpus") else {
    Issue.record("machine firmware omitted cpus")
    return
  }
  #expect(cpus.children.map(\.name) == ["cpu@0", "cpu@1"])
  #expect(machineCells(machineProperty(cpus.children[1], "reg") ?? []) == [0, 1])
}

@Test func armMachineFirmwareRejectsIncoherentCompositionBeforePublication() {
  guard let fixture = machineFixture() else {
    Issue.record("valid fixture was rejected")
    return
  }
  func copy(
    ram: GuestAperture? = nil,
    ecam: GuestAperture? = nil,
    pciMemory: GuestAperture? = nil,
    redistributor: GuestAperture? = nil,
    interruptBase: UInt32? = nil,
    topology: MachineCpuTopology? = nil
  ) -> ArmMachineFirmware? {
    ArmMachineFirmware(
      ram: ram ?? fixture.ram,
      topology: topology ?? fixture.topology,
      ecam: ecam ?? fixture.ecam,
      pciMemory: pciMemory ?? fixture.pciMemory,
      gicDistributor: fixture.distributor,
      gicRedistributor: redistributor ?? fixture.redistributor,
      its: fixture.its,
      pciInterruptBase: interruptBase ?? fixture.interruptBase)
  }

  #expect(copy(ram: GuestAperture(base: fixture.pciMemory.base, length: fixture.ram.length)) == nil)
  #expect(copy(ecam: GuestAperture(base: fixture.pciMemory.base, length: fixture.ecam.length)) == nil)
  #expect(copy(redistributor: GuestAperture(
    base: fixture.redistributor.base, length: fixture.redistributor.length / 2)) == nil)
  #expect(copy(interruptBase: 31) == nil)
  #expect(fixture.firmware(bootArguments: "bad\u{0}argument") == nil)

  guard let x64 = machineTopology(architecture: .x64) else {
    Issue.record("valid x64 topology fixture was rejected")
    return
  }
  #expect(copy(topology: x64) == nil)
}

@Test func armMachineFirmwareFlatteningCarriesOnlyDisjointReservations() {
  guard let fixture = machineFixture(), let firmware = fixture.firmware() else {
    Issue.record("valid machine firmware composition was rejected")
    return
  }
  let reservations = [
    FdtMemoryReservation(base: 0x42000000, length: 0x1000),
    FdtMemoryReservation(base: 0x41000000, length: 0x2000),
  ]
  #expect(firmware.flattened(memoryReservations: reservations) != nil)
  #expect(
    firmware.flattened(memoryReservations: [
      FdtMemoryReservation(base: 0x41000000, length: 0x2000),
      FdtMemoryReservation(base: 0x41001000, length: 0x1000),
    ]) == nil)
}

private func machineFirmwareNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Firmware composition is a pure bounded transformation of one machine
/// description. Repeating it must not retain or scan prior compositions; cost
/// is proportional only to the fixed CPU/node output being constructed.
@Test func armMachineFirmwareCompositionCostDoesNotGrowWithHistory() {
  guard let fixture = machineFixture() else {
    Issue.record("valid fixture was rejected")
    return
  }
  let iterations = 1_000
  let batch = 100
  var times: [UInt64] = []
  var checksum = 0
  var start = machineFirmwareNanoseconds()
  for iteration in 0..<iterations {
    if let firmware = fixture.firmware() {
      checksum += firmware.root.children.count
    }
    if (iteration + 1) % batch == 0 {
      let now = machineFirmwareNanoseconds()
      times.append(now - start)
      start = now
    }
  }
  #expect(checksum != 0)
  #expect(times.count == iterations / batch)
  let half = times.count / 2
  let early = times[..<half].sorted()[half / 2]
  let late = times[half...].sorted()[half / 2]
  print("arm machine firmware composition batch times (ns per \(batch)): \(times)")
  #expect(late <= max(early * 2, 20_000_000))
}
