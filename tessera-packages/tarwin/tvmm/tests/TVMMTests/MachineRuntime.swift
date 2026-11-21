import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private final class RuntimeCpu: TvmmCpuBackend, TvmmInitialBootCpuBackend {
  var registers = [UInt64](repeating: 0, count: 32)
  var mmioReads: [(register: Int, width: Int, value: UInt64)] = []
  var mmioWrites: [(width: Int, data: UInt64)] = []
  var portInputs: [(port: UInt16, width: Int, value: UInt64)] = []
  var portOutputs: [(port: UInt16, width: Int, data: UInt64)] = []
  var hypercallReturns: [UInt64] = []
  var starts: [(entry: UInt64, context: UInt64)] = []
  var initialBoots: [(entry: UInt64, state: TarwinBootEntryState)] = []
  var stops = 0
  var failCompletion = false
  var failWrite = false
  var failStop = false
  var failInitialBoot = false

  func integerRegister(_ index: Int) -> UInt64? {
    registers.indices.contains(index) ? registers[index] : nil
  }
  func writeIntegerRegister(_ index: Int, value: UInt64) -> Bool {
    guard registers.indices.contains(index), !failWrite else { return false }
    registers[index] = value
    return true
  }
  func completeMmioRead(register: Int, width: Int, value: UInt64) -> Bool {
    guard !failCompletion else { return false }
    mmioReads.append((register, width, value))
    return true
  }
  func completeMmioWrite(width: Int, data: UInt64) -> Bool {
    guard !failCompletion else { return false }
    mmioWrites.append((width, data))
    return true
  }
  func completePortInput(port: UInt16, width: Int, value: UInt64) -> Bool {
    guard !failCompletion else { return false }
    portInputs.append((port, width, value))
    return true
  }
  func completePortOutput(port: UInt16, width: Int, data: UInt64) -> Bool {
    guard !failCompletion else { return false }
    portOutputs.append((port, width, data))
    return true
  }
  func completeHypercall(returnValue: UInt64) -> Bool {
    guard !failCompletion else { return false }
    hypercallReturns.append(returnValue)
    return true
  }
  func start(entry: UInt64, context: UInt64) -> Bool {
    starts.append((entry, context))
    return true
  }
  func stop() -> Bool {
    guard !failStop else { return false }
    stops += 1
    return true
  }
  func prepareInitialBoot(entry: UInt64, state: TarwinBootEntryState) -> Bool {
    guard !failInitialBoot else { return false }
    initialBoots.append((entry, state))
    return true
  }
}

private final class RuntimeDeviceBackend: VirtioPCIBackend {
  let ram = GuestAperture(base: 0x4000_0000, length: 0x200_0000)
  var master = false
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool { true }
  func reset() -> Bool { true }
  func setBusMaster(_ enabled: Bool) -> Bool {
    master = enabled
    return true
  }
  func kick(queue: Int, layout: SplitQueueLayout) -> Bool { master }
  func readConfig(offset: Int, width: Int) -> UInt64? {
    guard offset + width <= 8 else { return nil }
    return 0x1020_3040_5060_7080 >> (offset * 8)
  }
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool { false }
  func inject(message: UInt64, data: UInt32) -> Bool { true }
  func setINTx(asserted: Bool) {}
}

private func runtimeTopology(
  bootCount: Int = 1, sockets: Int = 1, cores: Int = 2, threads: Int = 2
) -> MachineCpuTopology? {
  guard let host = MachineCpuGeometry(
    sockets: sockets, coresPerSocket: cores, threadsPerCore: threads),
    let topology = MachineCpuTopology(
      architecture: .aarch64, hostCount: sockets * cores * threads,
      hostGeometry: host, hostCommonFeatures: 0xff, geometry: host,
      bootCount: bootCount, selectedFeatures: 0xff)
  else { return nil }
  return topology
}

private struct RuntimeFixture {
  let ram = GuestAperture(base: 0x4000_0000, length: 0x200_0000)
  let ecam = GuestAperture(base: 0x1000_0000, length: 1 << 20)
  let pci = GuestAperture(base: 0xc000_0000, length: 1 << 24)
  let slot = 3
  let deviceBackend = RuntimeDeviceBackend()
  let bridge: VirtioPCIBridge
  let function: VirtioPCIFunction
  let cpus: [RuntimeCpu]
  let runtime: TvmmMachineRuntime

  init(bootCount: Int = 1) throws {
    bridge = try #require(VirtioPCIBridge(aperture: pci))
    function = try #require(
      VirtioPCIFunction(
        device: 2, classCode: 0x010000, features: 1 << 32,
        queues: [8], vectors: 1, configLength: 8, backend: deviceBackend))
    try #require(bridge.install(function, slot: slot))
    cpus = (0..<bootCount).map { _ in RuntimeCpu() }
    let topology = try #require(runtimeTopology(bootCount: bootCount))
    runtime = try #require(
      TvmmMachineRuntime(
        topology: topology, ram: ram, ecam: ecam, pciMemory: pci,
        executable: [ram], bridge: bridge, bootCpus: cpus))
  }

  var ecamBase: UInt64 { ecam.base + UInt64(slot << 15) }

  func enableDevice() throws {
    try #require(
      bridge.configWrite(offset: UInt64(slot << 15) + 16, width: 4, value: pci.base))
    try #require(bridge.configWrite(offset: UInt64(slot << 15) + 4, width: 2, value: 2))
  }
}

private func mmioExit(
  address: UInt64, width: UInt64, write: Bool, data: UInt64 = 0, register: UInt64 = 5
) -> TvmmCpuExit? {
  TvmmCpuExit(
    reason: .mmio, address: address, width: width, write: write,
    data: data, registerIndex: register)
}

private func hypercallExit() -> TvmmCpuExit? {
  TvmmHypercallExit(kind: .hvc, immediate: 0, aarch32: false).flatMap {
    TvmmCpuExit(
      reason: .hypercall, address: 0, width: 0, write: false,
      data: 0, registerIndex: 0, hypercall: $0)
  }
}

@Test func runtimeDecodesEcamAndDeviceBarAndCompletesTheTrappedLoad() throws {
  let fixture = try RuntimeFixture()
  try fixture.enableDevice()
  let cpu = fixture.cpus[0]

  let config = try #require(mmioExit(address: fixture.ecamBase, width: 4, write: false))
  #expect(fixture.runtime.service(exit: config, cpuIndex: 0) == .resume)
  #expect(cpu.mmioReads.count == 1)
  #expect(cpu.mmioReads[0].register == 5)
  #expect(cpu.mmioReads[0].width == 4)
  #expect(cpu.mmioReads[0].value == 0x1042_1af4)

  let device = try #require(
    mmioExit(address: fixture.pci.base + 256, width: 4, write: false, register: 9))
  #expect(fixture.runtime.service(exit: device, cpuIndex: 0) == .resume)
  #expect(cpu.mmioReads.count == 2)
  #expect(cpu.mmioReads[1].register == 9)
  #expect(cpu.mmioReads[1].value == 0x5060_7080)
}

@Test func runtimePciHoleHasBusSemanticsButUnmappedMmioFailsClosed() throws {
  let fixture = try RuntimeFixture()
  try fixture.enableDevice()
  let cpu = fixture.cpus[0]
  let hole = fixture.pci.base + 0x20_0000

  let read = try #require(mmioExit(address: hole, width: 4, write: false, register: 7))
  #expect(fixture.runtime.service(exit: read, cpuIndex: 0) == .resume)
  #expect(cpu.mmioReads.last?.value == 0xffff_ffff)

  let write = try #require(mmioExit(address: hole, width: 2, write: true, data: 0xbeef))
  #expect(fixture.runtime.service(exit: write, cpuIndex: 0) == .resume)
  #expect(cpu.mmioWrites.last?.width == 2)
  #expect(cpu.mmioWrites.last?.data == 0xbeef)

  let outside = try #require(mmioExit(address: 0x5000_0000, width: 4, write: false))
  #expect(
    fixture.runtime.service(exit: outside, cpuIndex: 0)
      == .fault(.unmappedMmio(address: 0x5000_0000, width: 4, write: false)))

  let misaligned = try #require(mmioExit(address: hole + 1, width: 4, write: false))
  #expect(
    fixture.runtime.service(exit: misaligned, cpuIndex: 0)
      == .fault(.invalidMmioAccess(address: hole + 1, width: 4)))
}

@Test func runtimeRefusesAmbiguousOverlappingBarDecode() throws {
  let fixture = try RuntimeFixture()
  try fixture.enableDevice()
  let otherBackend = RuntimeDeviceBackend()
  let other = try #require(
    VirtioPCIFunction(
      device: 2, classCode: 0x010000, features: 1 << 32,
      queues: [8], vectors: 1, configLength: 8, backend: otherBackend))
  #expect(fixture.bridge.install(other, slot: 4))
  let otherEcam = UInt64(4 << 15)
  #expect(fixture.bridge.configWrite(offset: otherEcam + 16, width: 4, value: fixture.pci.base))
  #expect(fixture.bridge.configWrite(offset: otherEcam + 4, width: 2, value: 2))

  let access = try #require(
    mmioExit(address: fixture.pci.base + 256, width: 4, write: false))
  #expect(
    fixture.runtime.service(exit: access, cpuIndex: 0)
      == .fault(.ambiguousMmio(address: fixture.pci.base + 256, width: 4)))
  #expect(fixture.cpus[0].mmioReads.isEmpty)
}

@Test func runtimeFailureToCompleteAfterDeviceServiceIsTerminalNotRetryable() throws {
  let fixture = try RuntimeFixture()
  try fixture.enableDevice()
  fixture.cpus[0].failCompletion = true
  let read = try #require(
    mmioExit(address: fixture.pci.base + 256, width: 4, write: false))
  #expect(fixture.runtime.service(exit: read, cpuIndex: 0) == .fault(.completionFailure))
}

@Test func runtimePsciCpuOnAndOffUseExactBackendOwnership() throws {
  let fixture = try RuntimeFixture()
  let hotplug = RuntimeCpu()
  #expect(fixture.runtime.installCpu(index: 3, backend: hotplug))
  #expect(fixture.runtime.psci?.cpuIsPresent(3) == true)

  let boot = fixture.cpus[0]
  boot.registers[0] = 0xc400_0003
  boot.registers[1] = 0x101
  boot.registers[2] = 0x4000_1000
  boot.registers[3] = 0xfeed
  let on = try #require(hypercallExit())
  #expect(fixture.runtime.service(exit: on, cpuIndex: 0) == .resume)
  #expect(hotplug.starts.count == 1)
  #expect(hotplug.starts[0].entry == 0x4000_1000)
  #expect(hotplug.starts[0].context == 0xfeed)
  #expect(boot.hypercallReturns == [0])
  #expect(fixture.runtime.psci?.cpuIsPoweredOn(3) == true)

  hotplug.registers[0] = 0x8400_0002
  #expect(fixture.runtime.service(exit: on, cpuIndex: 3) == .stoppedCpu(3))
  #expect(hotplug.stops == 1)
  #expect(hotplug.hypercallReturns.isEmpty)
  #expect(fixture.runtime.psci?.cpuIsPoweredOn(3) == false)
}

@Test func runtimePsciUnknownFunctionReturnsNotSupportedInArchitecturalX0() throws {
  let fixture = try RuntimeFixture()
  let cpu = fixture.cpus[0]
  cpu.registers[0] = 0x8400_0013
  let call = try #require(hypercallExit())
  #expect(fixture.runtime.service(exit: call, cpuIndex: 0) == .resume)
  #expect(cpu.hypercallReturns == [UInt64(bitPattern: -1)])
}

@Test func runtimePsciShutdownLatchesUntilTheOwnerCompletesMachineReset() throws {
  let fixture = try RuntimeFixture()
  let cpu = fixture.cpus[0]
  cpu.registers[0] = 0x8400_0009
  let call = try #require(hypercallExit())
  #expect(fixture.runtime.service(exit: call, cpuIndex: 0) == .reset(type: 0, cookie: 0))
  #expect(cpu.registers[0] == UInt64(bitPattern: -6))
  #expect(cpu.hypercallReturns.isEmpty)

  cpu.registers[0] = 0x8400_0000
  #expect(fixture.runtime.service(exit: call, cpuIndex: 0) == .reset(type: 0, cookie: 0))
  fixture.runtime.controlPlaneDidReset()
  #expect(fixture.runtime.service(exit: call, cpuIndex: 0) == .resume)
  #expect(cpu.hypercallReturns == [0x0001_0001])
}

@Test func runtimePsciSystemAcceptancePreparesErroneousResumeBeforeCommit() throws {
  let fixture = try RuntimeFixture()
  let cpu = fixture.cpus[0]
  cpu.registers[0] = 0x8400_0008
  cpu.failWrite = true
  let call = try #require(hypercallExit())
  #expect(fixture.runtime.service(exit: call, cpuIndex: 0) == .resume)
  #expect(cpu.hypercallReturns == [UInt64(bitPattern: -6)])
  #expect(fixture.runtime.psci?.terminalEvent == nil)

  cpu.failWrite = false
  cpu.hypercallReturns.removeAll()
  #expect(fixture.runtime.service(exit: call, cpuIndex: 0) == .shutdown)
  #expect(cpu.registers[0] == UInt64(bitPattern: -6))
  #expect(fixture.runtime.psci?.terminalEvent == .shutdown)
}

@Test func runtimeScalarPortHolesUseX86BusSemanticsAndStringIOStaysUnsupported() throws {
  let fixture = try RuntimeFixture()
  let cpu = fixture.cpus[0]
  let inputInfo = try #require(
    TvmmPortIOExit(
      port: 0x80, width: 1, input: true, string: false, repeated: false,
      immediatePort: true, count: 1, memoryAddress: 0, data: 0))
  let input = try #require(
    TvmmCpuExit(
      reason: .portIo, address: 0x80, width: 1, write: false, data: 0,
      registerIndex: 0, portIO: inputInfo))
  #expect(fixture.runtime.service(exit: input, cpuIndex: 0) == .resume)
  #expect(cpu.portInputs.count == 1)
  #expect(cpu.portInputs[0].value == 0xff)

  let outputInfo = try #require(
    TvmmPortIOExit(
      port: 0x3f8, width: 4, input: false, string: false, repeated: true,
      immediatePort: false, count: 1, memoryAddress: 0, data: 0x1122_3344))
  let output = try #require(
    TvmmCpuExit(
      reason: .portIo, address: 0x3f8, width: 4, write: true, data: 0x1122_3344,
      registerIndex: 0, portIO: outputInfo))
  #expect(fixture.runtime.service(exit: output, cpuIndex: 0) == .resume)
  #expect(cpu.portOutputs.count == 1)
  #expect(cpu.portOutputs[0].data == 0x1122_3344)

  let stringInfo = try #require(
    TvmmPortIOExit(
      port: 0x300, width: 4, input: true, string: true, repeated: true,
      immediatePort: false, count: 2, memoryAddress: 0x4000_8000, data: 0))
  let string = try #require(
    TvmmCpuExit(
      reason: .portIo, address: 0x300, width: 4, write: false, data: 0,
      registerIndex: 0, portIO: stringInfo))
  #expect(
    fixture.runtime.service(exit: string, cpuIndex: 0)
      == .fault(.unsupportedPortIO(port: 0x300, string: true)))
}

@Test func runtimeAdmitsOnlyCoherentMachineAperturesAndDistinctBootBackends() throws {
  let fixture = try RuntimeFixture()
  let topology = try #require(runtimeTopology())
  let badEcam = GuestAperture(base: fixture.ecam.base, length: 4096)
  #expect(
    TvmmMachineRuntime(
      topology: topology, ram: fixture.ram, ecam: badEcam, pciMemory: fixture.pci,
      executable: [fixture.ram], bridge: fixture.bridge, bootCpus: fixture.cpus) == nil)
  let duplicateTopology = try #require(runtimeTopology(bootCount: 2))
  #expect(
    TvmmMachineRuntime(
      topology: duplicateTopology, ram: fixture.ram, ecam: fixture.ecam,
      pciMemory: fixture.pci, executable: [fixture.ram], bridge: fixture.bridge,
      bootCpus: [fixture.cpus[0], fixture.cpus[0]]) == nil)

  let overlapping = GuestAperture(base: fixture.pci.base, length: 4096)
  #expect(
    TvmmMachineRuntime(
      topology: topology, ram: overlapping, ecam: fixture.ecam, pciMemory: fixture.pci,
      executable: [fixture.ram], bridge: fixture.bridge, bootCpus: fixture.cpus) == nil)
}

private func runtimeNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}


@Test func runtimeProgramsInitialBootOnlyWithArchitectureMatchedState() throws {
  let fixture = try RuntimeFixture()
  let boot = fixture.cpus[0]
  #expect(fixture.runtime.prepareInitialBoot(entry: 0x410000, state: .aarch64(x0: 0x1fc000)))
  #expect(boot.initialBoots.count == 1)
  #expect(boot.initialBoots[0].entry == 0x410000)
  #expect(boot.initialBoots[0].state == .aarch64(x0: 0x1fc000))

  #expect(!fixture.runtime.prepareInitialBoot(entry: 0x410000, state: .x64(rdi: 0x1fc000)))
  #expect(boot.initialBoots.count == 1)
  boot.failInitialBoot = true
  #expect(!fixture.runtime.prepareInitialBoot(entry: 0x410000, state: .aarch64(x0: 0x1fc000)))
  #expect(boot.initialBoots.count == 1)
}

@Test func runtimeMmioDispatchCostStaysConstantAtTheMachineCpuLimit() throws {
  let boot = RuntimeCpu()
  let topology = try #require(
    runtimeTopology(bootCount: 1, sockets: 512, cores: 1, threads: 1))
  let ram = GuestAperture(base: 0x4000_0000, length: 0x200_0000)
  let ecam = GuestAperture(base: 0x1000_0000, length: 1 << 20)
  let pci = GuestAperture(base: 0xc000_0000, length: 1 << 24)
  let bridge = try #require(VirtioPCIBridge(aperture: pci))
  let runtime = try #require(
    TvmmMachineRuntime(
      topology: topology, ram: ram, ecam: ecam, pciMemory: pci,
      executable: [ram], bridge: bridge, bootCpus: [boot]))
  let hole = try #require(
    mmioExit(address: pci.base + 0x20_0000, width: 4, write: false, register: 3))

  var times: [UInt64] = []
  var checksum: UInt64 = 0
  let batch = 200
  var start = runtimeNanoseconds()
  for iteration in 0..<2_000 {
    if runtime.service(exit: hole, cpuIndex: 0) == .resume { checksum &+= 1 }
    if (iteration + 1) % batch == 0 {
      let end = runtimeNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  #expect(checksum == 2_000)
  let half = times.count / 2
  let early = times[..<half].sorted()[half / 2]
  let late = times[half...].sorted()[half / 2]
  print("machine runtime mmio batch times (ns per \(batch)): \(times)")
  #expect(late <= max(early * 2, 250_000))
}
