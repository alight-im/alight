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
  func prepareInitialBoot(
    entry: UInt64, state: TarwinBootEntryState, system: TvmmX64SystemState?
  ) -> Bool {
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
  let tpmWindow: TvmmTpmWindow?
  let runtime: TvmmMachineRuntime

  init(bootCount: Int = 1, tpm: TvmmTpmWindow? = nil) throws {
    bridge = try #require(VirtioPCIBridge(aperture: pci))
    function = try #require(
      VirtioPCIFunction(
        device: 2, classCode: 0x010000, features: 1 << 32,
        queues: [8], vectors: 1, configLength: 8, backend: deviceBackend))
    try #require(bridge.install(function, slot: slot))
    cpus = (0..<bootCount).map { _ in RuntimeCpu() }
    tpmWindow = tpm
    let topology = try #require(runtimeTopology(bootCount: bootCount))
    runtime = try #require(
      TvmmMachineRuntime(
        topology: topology, ram: ram, ecam: ecam, pciMemory: pci,
        executable: [ram], bridge: bridge, bootCpus: cpus, tpm: tpm))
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

private func tpmWindowTransact(_ window: TvmmTpmWindow, _ packet: [UInt8]) -> [UInt8] {
  window.write(offset: 0, width: 1, value: 0x02)
  window.write(offset: 0x18, width: 1, value: 0x40)
  for byte in packet { window.write(offset: 0x24, width: 1, value: UInt64(byte)) }
  window.write(offset: 0x18, width: 1, value: 0x20)
  var response: [UInt8] = []
  while window.read(offset: 0x18, width: 1) & 0x10 != 0 {
    response.append(UInt8(window.read(offset: 0x24, width: 1)))
  }
  window.write(offset: 0x18, width: 1, value: 0x40)
  window.write(offset: 0, width: 1, value: 0x20)
  return response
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

@Test func runtimePowerControlStoppedStateRestoresThroughItsArchitectureDeviceNumber() throws {
  let fixture = try RuntimeFixture()
  #expect(fixture.runtime.installCpu(index: 3, backend: RuntimeCpu()))
  let payload = try #require(fixture.runtime.processorPowerControlStoppedState())
  #expect(payload.device == ArmPsciMachine.snapshotDevice)

  let restoredFixture = try RuntimeFixture()
  #expect(restoredFixture.runtime.psci?.cpuIsPresent(3) == false)
  #expect(
    !restoredFixture.runtime.restoreProcessorPowerControlStoppedState(
      device: RvSbiMachine.snapshotDevice, state: payload.state))
  #expect(restoredFixture.runtime.psci?.cpuIsPresent(3) == false)
  #expect(
    restoredFixture.runtime.restoreProcessorPowerControlStoppedState(
      device: payload.device, state: payload.state))
  #expect(restoredFixture.runtime.psci?.cpuIsPresent(3) == true)
  #expect(restoredFixture.runtime.psci?.cpuIsPoweredOn(3) == false)
  #expect(restoredFixture.runtime.processorPowerControlStoppedState()?.state == payload.state)

  let before = restoredFixture.runtime.processorPowerControlStoppedState()?.state
  #expect(
    !restoredFixture.runtime.restoreProcessorPowerControlStoppedState(
      device: payload.device, state: Array(payload.state.dropLast())))
  #expect(restoredFixture.runtime.processorPowerControlStoppedState()?.state == before)
}

@Test func runtimePsciUnknownFunctionReturnsNotSupportedInArchitecturalX0() throws {
  let fixture = try RuntimeFixture()
  let cpu = fixture.cpus[0]
  cpu.registers[0] = 0x8400_0013
  let call = try #require(hypercallExit())
  #expect(fixture.runtime.service(exit: call, cpuIndex: 0) == .resume)
  #expect(cpu.hypercallReturns == [UInt64(bitPattern: -1)])
}

/// A machine reset is the TPM's architectural `_TPM_Init` boundary too: the
/// reset completion path resets the machine-owned TPM function, detaches its
/// transport and permits a fresh Startup instead of continuing the pre-reset
/// boot evidence.
@Test func runtimeMachineResetResetsTheTpmWithTheControlPlane() throws {
  final class Entropy: VirtualTPMEntropySource {
    func randomBytes(_ count: Int) -> [UInt8]? { [UInt8](repeating: 0, count: count) }
  }
  final class Clock: VirtualTPMClockSource {
    func monotonicNanoseconds() -> UInt64 { 0 }
  }
  func startup() -> [UInt8] {
    [0x80, 0x01, 0, 0, 0, 12, 0, 0, 0x01, 0x44, 0, 0]
  }
  let model = try #require(
    VirtualTPM(entropy: Entropy(), clock: Clock(), platformAuthorization: [], indexes: []))
  let window = TvmmTpmWindow(tpm: model)
  let fixture = try RuntimeFixture(tpm: window)
  #expect(tpmWindowTransact(window, startup()) == [0x80, 0x01, 0, 0, 0, 10, 0, 0, 0, 0])
  #expect(tpmWindowTransact(window, startup()) != [0x80, 0x01, 0, 0, 0, 10, 0, 0, 0, 0])

  let cpu = fixture.cpus[0]
  cpu.registers[0] = 0x8400_0009
  let call = try #require(hypercallExit())
  #expect(fixture.runtime.service(exit: call, cpuIndex: 0) == .reset(type: 0, cookie: 0))
  fixture.runtime.controlPlaneDidReset()
  #expect(tpmWindowTransact(window, startup()) == [0x80, 0x01, 0, 0, 0, 10, 0, 0, 0, 0])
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
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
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

/// VM-061: a machine with a TPM answers accesses to the TPM's window from
/// it; one without has nothing there, and a TPM whose window would lie in
/// the machine's RAM is not a machine.
@Test func runtimeAnswersTheTpmWindowFromTheMachinesTpm() throws {
  final class NoEntropy: VirtualTPMEntropySource {
    func randomBytes(_ count: Int) -> [UInt8]? { nil }
  }
  final class Clock: VirtualTPMClockSource {
    func monotonicNanoseconds() -> UInt64 { 0 }
  }
  let topology = try #require(runtimeTopology())
  let ram = GuestAperture(base: 0x4000_0000, length: 0x200_0000)
  let ecam = GuestAperture(base: 0x1000_0000, length: 1 << 20)
  let pci = GuestAperture(base: 0xc000_0000, length: 1 << 24)
  let model = try #require(
    VirtualTPM(entropy: NoEntropy(), clock: Clock(), platformAuthorization: [], indexes: []))
  func runtime(ram: GuestAperture, tpm: Bool, cpu: RuntimeCpu) throws -> TvmmMachineRuntime? {
    TvmmMachineRuntime(
      topology: topology, ram: ram, ecam: ecam, pciMemory: pci, executable: [ram],
      bridge: try #require(VirtioPCIBridge(aperture: pci)), bootCpus: [cpu],
      tpm: tpm ? TvmmTpmWindow(tpm: model) : nil)
  }
  let base = TvmmTpmWindow.aperture.base
  let cpu = RuntimeCpu()
  let with = try #require(try runtime(ram: ram, tpm: true, cpu: cpu))
  // The locality is taken by a write and seen taken by a read.
  let take = try #require(mmioExit(address: base, width: 1, write: true, data: 0x02))
  let access = try #require(mmioExit(address: base, width: 1, write: false, register: 4))
  #expect(with.service(exit: access, cpuIndex: 0) == .resume)
  #expect(with.service(exit: take, cpuIndex: 0) == .resume)
  #expect(with.service(exit: access, cpuIndex: 0) == .resume)
  #expect(cpu.mmioReads.count == 2 && cpu.mmioReads[0].register == 4)
  #expect(cpu.mmioReads[0].value & 0x20 == 0 && cpu.mmioReads[1].value & 0x20 != 0)
  // The same bytes through the window itself.
  #expect(with.tpm?.read(offset: 0, width: 1) == cpu.mmioReads[1].value)

  let bare = RuntimeCpu()
  let without = try #require(try runtime(ram: ram, tpm: false, cpu: bare))
  #expect(
    without.service(exit: access, cpuIndex: 0)
      == .fault(.unmappedMmio(address: base, width: 1, write: false)))
  #expect(
    without.service(exit: take, cpuIndex: 0)
      == .fault(.unmappedMmio(address: base, width: 1, write: true)))

  let over = GuestAperture(base: base - 0x1000, length: 0x10_0000)
  #expect(try runtime(ram: over, tpm: true, cpu: RuntimeCpu()) == nil)
  #expect(try runtime(ram: over, tpm: false, cpu: RuntimeCpu()) != nil)
}

// MARK: - Native hypervisor backend

/// The kernel's side of the §23.3 vCPU contract, as far as a VMM can observe
/// it: three register sets, a scripted sequence of exits, and the completion
/// rules (a pending load must be supplied before the next run; rewriting the
/// program state abandons it).
private final class ModelHypervisor: TvmmHypervisorPort {
  var integers = [UInt64](repeating: 0, count: 32)
  var program: [UInt64] = [0, 0]
  var pendingLoad = false
  var suppliedLoad: UInt64?
  var loadsDelivered: [UInt64] = []
  var script: [[UInt64]] = []
  var runs = 0
  var exitRequested = false
  var calls: [String] = []
  var failSet: UInt64?
  var integerCount = 32
  /// Architecture context sets 4...7 when a stopped-state test models them.
  var context: [UInt64: [UInt64]] = [:]
  /// Nil means selector seven is not offered. A non-nil value is the exact
  /// machine-fixed count the model reports through the probe.
  var vectorCount: Int?
  var vectorProbe: TvmmVectorRegisterSetProbe?
  var failVectorRead = false

  func registers(cpu: UInt64, set: UInt64, into words: UnsafeMutableBufferPointer<UInt64>)
    -> Bool
  {
    calls.append("get\(set)")
    if set == 0 {
      guard words.count == integerCount else { return false }
      for i in words.indices { words[i] = integers[i] }
      return true
    }
    if set == 1 {
      guard words.count == program.count else { return false }
      for i in words.indices { words[i] = program[i] }
      return true
    }
    guard set != 7 || !failVectorRead, let state = context[set], words.count == state.count
    else { return false }
    for i in words.indices { words[i] = state[i] }
    return true
  }

  func setRegisters(cpu: UInt64, set: UInt64, from words: UnsafeBufferPointer<UInt64>) -> Bool {
    calls.append("set\(set)")
    if failSet == set { return false }
    switch set {
    case 0:
      guard words.count == integerCount else { return false }
      integers = Array(words)
    case 1:
      guard words.count == 2 else { return false }
      program = Array(words)
      pendingLoad = false
      suppliedLoad = nil
    case 2:
      guard words.count == 1, pendingLoad else { return false }
      suppliedLoad = words[0]
    default:
      guard let state = context[set], words.count == state.count else { return false }
      context[set] = Array(words)
    }
    return true
  }

  func vectorRegisterSetWordCount(
    cpu: UInt64, architecture: MachineCpuArchitecture
  ) -> TvmmVectorRegisterSetProbe {
    if let vectorProbe { return vectorProbe }
    if let vectorCount { return .count(vectorCount) }
    return .unsupported
  }

  func run(cpu: UInt64, exit words: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    calls.append("run")
    if pendingLoad {
      guard let value = suppliedLoad else { return false }
      loadsDelivered.append(value)
      pendingLoad = false
      suppliedLoad = nil
    }
    guard runs < script.count, words.count == 12 else { return false }
    var record = script[runs]
    runs += 1
    if exitRequested {
      exitRequested = false
      record = [10] + [UInt64](repeating: 0, count: 11)
    }
    for i in words.indices { words[i] = record[i] }
    // Reads owe the guest a value: MMIO, system register, scalar port input.
    pendingLoad =
      (record[0] == 1 || record[0] == 4) && record[3] == 0
      || record[0] == 2 && record[7] & (1 << 8) != 0 && record[7] & (1 << 9) == 0
    return true
  }

  func requestExit(cpu: UInt64) -> Bool {
    exitRequested = true
    return true
  }
}

private func wire(
  _ reason: UInt64, address: UInt64 = 0, width: UInt64 = 0, write: Bool = false,
  data: UInt64 = 0, register: UInt64 = 0, hypercall: UInt64 = 0
) -> [UInt64] {
  [reason, address, width, write ? 1 : 0, data, register, 0, 0, 0, 0, 0, hypercall]
}

@Test func exitWireDecodesEveryKernelRecordAndRefusesAnythingElse() throws {
  func decode(_ words: [UInt64]) -> TvmmCpuExit? {
    words.withUnsafeBufferPointer { TvmmExitWire.decode($0) }
  }
  let mmio = try #require(decode(wire(1, address: 0x900_0000, width: 4, write: true, data: 7)))
  #expect(mmio.reason == .mmio && mmio.address == 0x900_0000 && mmio.write && mmio.data == 7)

  let hvc = try #require(decode(wire(3, hypercall: 1 | 0x1234 << 8)))
  #expect(hvc.hypercall?.kind == .hvc && hvc.hypercall?.immediate == 0x1234)
  #expect(try #require(decode(wire(3, hypercall: 4))).hypercall?.kind == .sbiEcall)

  var out = wire(2, address: 0x3f8, width: 1, write: true, data: 0x41)
  out[6] = 0x3f8
  out[7] = 1
  out[8] = 1
  out[10] = 0x41
  let port = try #require(decode(out))
  #expect(port.portIO?.port == 0x3f8 && port.portIO?.input == false && port.portIO?.data == 0x41)

  for reason: UInt64 in 5...10 { #expect(decode(wire(reason)) != nil) }

  // Unknown reason, a short record, metadata on the wrong reason, reserved
  // bits, and a port record whose words disagree.
  #expect(decode(wire(0)) == nil && decode(wire(11)) == nil)
  #expect(decode(Array(wire(1).dropLast())) == nil)
  #expect(decode(wire(1, hypercall: 1)) == nil)
  #expect(decode(wire(3, hypercall: 9)) == nil)
  #expect(decode(wire(3, hypercall: 2 | 5 << 8)) == nil)  // VMCALL has no immediate
  var flags = wire(1)
  flags[3] = 2
  #expect(decode(flags) == nil)
  var stray = wire(5)
  stray[8] = 1
  #expect(decode(stray) == nil)
  out[6] = 0x2f8
  #expect(decode(out) == nil)
}

@Test func nativeCpuBootsAndCompletesExitsThroughTheKernelRegisterSets() throws {
  let hv = ModelHypervisor()
  let cpu = TvmmNativeCpu(architecture: .aarch64, handle: 9, index: 0, port: hv)
  // Not started: nothing may enter the guest.
  #expect(cpu.run() == nil && hv.calls.isEmpty)

  hv.integers[5] = 0xffff
  #expect(
    cpu.prepareInitialBoot(entry: 0x4008_0000, state: .aarch64(x0: 0x4800_0000), system: nil))
  #expect(hv.program[0] == 0x4008_0000 && hv.integers[0] == 0x4800_0000)
  // Stale register contents do not leak into a fresh boot.
  #expect(hv.integers[5] == 0)
  // The entry flags select the guest kernel's mode, never the hypervisor's.
  #expect(hv.program[1] & 0xf == 5)
  // A started CPU cannot be started again, and the wrong architecture's
  // handoff is refused.
  #expect(!cpu.start(entry: 0x4100_0000, context: 1))
  let other = TvmmNativeCpu(architecture: .aarch64, handle: 10, index: 1, port: hv)
  #expect(!other.prepareInitialBoot(entry: 0x1000, state: .x64(rdi: 1), system: nil))

  hv.script = [
    wire(1, address: 0x900_0000, width: 4, register: 3),  // MMIO load
    wire(3, hypercall: 1),  // HVC #0
    wire(8),
  ]
  let load = try #require(cpu.run())
  #expect(load.reason == .mmio && !load.write)
  #expect(cpu.completeMmioRead(register: 3, width: 4, value: 0xabcd))
  // The VMM never writes the target register itself: the kernel does.
  #expect(hv.integers[3] == 0)

  let call = try #require(cpu.run())
  #expect(hv.loadsDelivered == [0xabcd] && call.reason == .hypercall)
  #expect(cpu.integerRegister(0) == 0x4800_0000)
  #expect(cpu.completeHypercall(returnValue: 0x55))
  // Not yet visible to the kernel; flushed before the next entry.
  #expect(hv.integers[0] == 0x4800_0000)
  let last = try #require(cpu.run())
  #expect(hv.integers[0] == 0x55 && last.reason == .shutdown)
}

@Test func x64SecondaryCpuEntersTheKernelWithoutAnEntryAndOnlyIt() throws {
  let hv = ModelHypervisor()
  // The first x64 CPU and every CPU of another architecture need an entry
  // from the VMM; the kernel's local APIC starts only x64 secondaries.
  let first = TvmmNativeCpu(architecture: .x64, handle: 1, index: 0, port: hv)
  let arm = TvmmNativeCpu(architecture: .aarch64, handle: 2, index: 1, port: hv)
  #expect(!first.awaitStartup() && !arm.awaitStartup())
  #expect(first.run() == nil && arm.run() == nil && hv.calls.isEmpty)

  let second = TvmmNativeCpu(architecture: .x64, handle: 3, index: 1, port: hv)
  #expect(second.awaitStartup())
  #expect(!second.awaitStartup())
  let program = hv.program
  hv.script = [wire(8)]
  // It enters the kernel, and the VMM wrote it no entry state.
  #expect(second.run()?.reason == .shutdown)
  #expect(hv.program == program)
}

@Test func nativeCpuNeverEntersWithAnUncompletedLoadOrAFailedFlush() throws {
  let hv = ModelHypervisor()
  let cpu = TvmmNativeCpu(architecture: .rv64, handle: 1, index: 2, port: hv)
  #expect(cpu.start(entry: 0x8020_0000, context: 0x8700_0000))
  // rv64 secondary entry: a0 = hart index, a1 = context; VS-mode.
  #expect(hv.integers[10] == 2 && hv.integers[11] == 0x8700_0000 && hv.program[1] == 1 << 8)
  #expect(!cpu.writeIntegerRegister(0, value: 1))  // x0 is hardwired zero
  #expect(cpu.completeHypercall(returnValue: 3) && cpu.integerRegister(10) == 3)

  hv.script = [wire(1, address: 0x1000_0000, width: 1, register: 10), wire(5)]
  hv.failSet = 0
  #expect(cpu.run() == nil && hv.runs == 0)  // the register write-back failed
  hv.failSet = nil
  #expect(cpu.run()?.reason == .mmio)
  // The VMM did not complete the load: the kernel refuses the entry.
  #expect(cpu.run() == nil && hv.runs == 1)

  let stopped = cpu.stop()
  let stoppedTwice = cpu.stop()
  #expect(stopped && !stoppedTwice && cpu.run() == nil)
  // CPU_ON after CPU_OFF abandons the access the CPU was stopped on.
  #expect(cpu.start(entry: 0x8030_0000, context: 0))
  #expect(cpu.run()?.reason == .wait && hv.loadsDelivered.isEmpty)
}

private func nativeContextLayout(
  _ architecture: MachineCpuArchitecture
) -> TvmmNativeContextLayout.Architecture {
  guard let layout = TvmmNativeContextLayout.architecture(architecture) else {
    fatalError("test requires an architecture context layout")
  }
  return layout
}

private func installNativeContext(
  _ hv: ModelHypervisor, _ architecture: MachineCpuArchitecture,
  vectorWords: Int? = nil
) -> TvmmNativeContextLayout.Architecture {
  let layout = nativeContextLayout(architecture)
  hv.integerCount = 32
  hv.integers = (0..<32).map { 0x1000 + UInt64($0) }
  hv.program = [0x4000_0000, 0x3c5]
  hv.context.removeAll()
  for (set, count) in layout.fixedSets where set >= 4 {
    hv.context[set] = (0..<count).map { set << 56 | UInt64($0) }
  }
  if let vectorWords {
    hv.vectorCount = vectorWords
    hv.context[TvmmRegisterSet.vectorUnit] = (0..<vectorWords).map {
      0x7700_0000_0000_0000 | UInt64($0)
    }
  }
  return layout
}

private func nativeRecordVectorCount(_ record: [UInt8]) -> UInt64 {
  guard record.count >= 8 else { return .max }
  return UInt64(record[4]) | UInt64(record[5]) << 8 | UInt64(record[6]) << 16
    | UInt64(record[7]) << 24
}

private func zeroNativeContext(_ hv: ModelHypervisor) {
  for index in hv.integers.indices { hv.integers[index] = 0 }
  hv.program = [0, 0]
  for set in Array(hv.context.keys) {
    guard let count = hv.context[set]?.count else { continue }
    hv.context[set] = [UInt64](repeating: 0, count: count)
  }
}

@Test func aarch64NativeStoppedStateRoundTripsFixedContextWithoutScalableVector() throws {
  let hv = ModelHypervisor()
  let layout = installNativeContext(hv, .aarch64)
  let cpu = TvmmNativeCpu(architecture: .aarch64, handle: 40, index: 0, port: hv)
  #expect(cpu.prepareInitialBoot(entry: 0x4008_0000, state: .aarch64(x0: 0x4800_0000), system: nil))

  let record = try #require(cpu.stoppedState())
  let fixedWords = layout.fixedSets.reduce(0) { $0 + $1.words }
  #expect(record.count == 8 + fixedWords * 8)
  #expect(record[0] == 2 && record[1] == 1 && record[2] == 0 && record[3] == 0)
  #expect(nativeRecordVectorCount(record) == 0)

  zeroNativeContext(hv)
  #expect(cpu.restoreStoppedState(record))
  #expect(cpu.stoppedState() == record)
  #expect(cpu.integerRegister(0) == 0x4800_0000)
}

@Test func rv64NativeStoppedStateRoundTripsMachineSizedVectorUnit() throws {
  let hv = ModelHypervisor()
  let probeLayout = nativeContextLayout(.rv64)
  let vectorWords = try #require(probeLayout.vectorWordCounts.first)
  let layout = installNativeContext(hv, .rv64, vectorWords: vectorWords)
  let cpu = TvmmNativeCpu(architecture: .rv64, handle: 41, index: 0, port: hv)
  #expect(cpu.prepareInitialBoot(entry: 0x8020_0000, state: .rv64(a0: 0, a1: 0x8700_0000), system: nil))

  let record = try #require(cpu.stoppedState())
  let fixedWords = layout.fixedSets.reduce(0) { $0 + $1.words }
  #expect(record.count == 8 + (fixedWords + vectorWords) * 8)
  #expect(record[0] == 3 && record[1] == 1)
  #expect(nativeRecordVectorCount(record) == UInt64(vectorWords))

  zeroNativeContext(hv)
  #expect(cpu.restoreStoppedState(record))
  #expect(cpu.stoppedState() == record)
  #expect(cpu.integerRegister(11) == 0x8700_0000)
  #expect(hv.context[TvmmRegisterSet.vectorUnit]?.last == 0x7700_0000_0000_0000 | UInt64(vectorWords - 1))
}

@Test func aarch64NativeStoppedStateRoundTripsOnlyScalableVectorCounts() throws {
  let hv = ModelHypervisor()
  let probeLayout = nativeContextLayout(.aarch64)
  let vectorWords = try #require(probeLayout.vectorWordCounts.first)
  let layout = installNativeContext(hv, .aarch64, vectorWords: vectorWords)
  let cpu = TvmmNativeCpu(architecture: .aarch64, handle: 46, index: 0, port: hv)

  let record = try #require(cpu.stoppedState())
  let fixedWords = layout.fixedSets.reduce(0) { $0 + $1.words }
  #expect(record.count == 8 + (fixedWords + vectorWords) * 8)
  #expect(record[0] == 2 && nativeRecordVectorCount(record) == UInt64(vectorWords))
  zeroNativeContext(hv)
  #expect(cpu.restoreStoppedState(record))
  #expect(cpu.stoppedState() == record)

  // Selector seven is architecture-specific: an rv64 VLEN-derived count is
  // not an aarch64 scalable-vector surface even when both are small.
  let rvOnlyCount = try #require(nativeContextLayout(.rv64).vectorWordCounts.first)
  #expect(!layout.vectorWordCounts.contains(rvOnlyCount))
  hv.vectorProbe = .count(rvOnlyCount)
  #expect(cpu.stoppedState() == nil)
  #expect(!cpu.restoreStoppedState(record))
}

@Test func nativeStoppedStateRefusesWrongArchitectureAndVectorShape() throws {
  let rvHv = ModelHypervisor()
  let rvLayout = nativeContextLayout(.rv64)
  let vectorWords = try #require(rvLayout.vectorWordCounts.first)
  _ = installNativeContext(rvHv, .rv64, vectorWords: vectorWords)
  let rv = TvmmNativeCpu(architecture: .rv64, handle: 42, index: 0, port: rvHv)
  let rvRecord = try #require(rv.stoppedState())

  let armHv = ModelHypervisor()
  _ = installNativeContext(armHv, .aarch64)
  let arm = TvmmNativeCpu(architecture: .aarch64, handle: 43, index: 0, port: armHv)
  let armRecord = try #require(arm.stoppedState())
  #expect(!arm.restoreStoppedState(rvRecord))
  #expect(!rv.restoreStoppedState(armRecord))

  // Reserved header bytes, impossible vector counts, trailing bytes and a
  // machine whose vector evidence differs are all foreign shapes.
  var reserved = rvRecord
  reserved[2] = 1
  #expect(!rv.restoreStoppedState(reserved))
  var flag = rvRecord
  flag[1] = 2
  #expect(!rv.restoreStoppedState(flag))
  var count = rvRecord
  count[4] = 1
  #expect(!rv.restoreStoppedState(count))
  #expect(!rv.restoreStoppedState(rvRecord + [0]))
  #expect(!rv.restoreStoppedState(Array(rvRecord.dropLast())))

  let wider = try #require(rvLayout.vectorWordCounts.dropFirst().first)
  rvHv.vectorCount = wider
  rvHv.context[TvmmRegisterSet.vectorUnit] = [UInt64](repeating: 0, count: wider)
  #expect(!rv.restoreStoppedState(rvRecord))
  rvHv.vectorCount = nil
  rvHv.context[TvmmRegisterSet.vectorUnit] = [UInt64](repeating: 0, count: vectorWords)
  #expect(!rv.restoreStoppedState(rvRecord))
}

@Test func nativeStoppedStateFailsClosedWhenVectorEvidenceOrDataIsUnavailable() {
  let hv = ModelHypervisor()
  let layout = installNativeContext(hv, .rv64, vectorWords: 68)
  let cpu = TvmmNativeCpu(architecture: .rv64, handle: 44, index: 0, port: hv)
  #expect(layout.vectorWordCounts.contains(68))

  hv.vectorProbe = .unavailable
  #expect(cpu.stoppedState() == nil)

  hv.vectorProbe = nil
  hv.failVectorRead = true
  #expect(cpu.stoppedState() == nil)
  hv.failVectorRead = false
  #expect(cpu.stoppedState() != nil)

  hv.vectorProbe = .count(4)
  #expect(cpu.stoppedState() == nil)

  // rv64.base includes RVV: a backing without selector seven cannot produce
  // a complete rv64 stopped state at all.
  hv.vectorProbe = .unsupported
  #expect(cpu.stoppedState() == nil)

  // Restore proves the machine shape before moving any register state: even
  // a well-formed record is refused while the evidence cannot be established.
  hv.vectorProbe = nil
  guard let record = cpu.stoppedState() else { fatalError("test capture must exist") }
  hv.vectorProbe = .unavailable
  #expect(!cpu.restoreStoppedState(record))
}

@Test func x64NativeStoppedStateKeepsRevisionOneWireFormat() throws {
  let hv = ModelHypervisor()
  hv.integerCount = 16
  hv.integers = (0..<16).map { 0x2000 + UInt64($0) }
  hv.program = [0xffff_8000, 2]
  hv.context = [
    TvmmRegisterSet.system: (0..<24).map { 0x3000 + UInt64($0) },
    TvmmRegisterSet.interruptController: (0..<36).map { 0x5000 + UInt64($0) },
    TvmmRegisterSet.vector: (0..<512).map { 0x6000 + UInt64($0) },
    TvmmRegisterSet.extended: (0..<24).map { 0x4000 + UInt64($0) },
  ]
  let cpu = TvmmNativeCpu(architecture: .x64, handle: 45, index: 0, port: hv)
  let record = try #require(cpu.stoppedState())
  #expect(record.count == 2 + (24 + 16 + 2 + 36 + 512 + 24) * 8)
  #expect(record[0] == 1 && record[1] == 0)
  #expect(record[2] == 0)

  zeroNativeContext(hv)
  #expect(cpu.restoreStoppedState(record))
  #expect(cpu.stoppedState() == record)
}

@Test func cpuLoopRunsARealMachineOverTheNativeBackend() throws {
  let hv = ModelHypervisor()
  let native = TvmmNativeCpu(architecture: .aarch64, handle: 4, index: 0, port: hv)
  let fixture = try RuntimeFixture()
  let bridge = fixture.bridge
  let topology = try #require(runtimeTopology(bootCount: 1))
  let runtime = try #require(
    TvmmMachineRuntime(
      topology: topology, ram: fixture.ram, ecam: fixture.ecam, pciMemory: fixture.pci,
      executable: [fixture.ram], bridge: bridge, bootCpus: [native]))
  #expect(runtime.prepareInitialBoot(entry: fixture.ram.base, state: .aarch64(x0: 0)))

  // The guest reads the virtio function's vendor/device ID from ECAM, idles,
  // is woken, asks PSCI for its version, and powers the system off.
  hv.script = [
    wire(1, address: fixture.ecamBase, width: 4, register: 7),
    wire(5),
    wire(3, hypercall: 1),
    wire(3, hypercall: 1),
  ]
  var parks = 0
  var serviced: [TvmmCpuExitReason] = []
  let end = tvmmRunCpu(
    native,
    service: { exit, index in
      serviced.append(exit.reason)
      if exit.reason == .hypercall {
        // PSCI_VERSION first, SYSTEM_OFF second.
        _ = native.writeIntegerRegister(
          0, value: serviced.filter { $0 == .hypercall }.count == 1 ? 0x8400_0000 : 0x8400_0008)
      }
      return runtime.service(exit: exit, cpuIndex: index)
    },
    wait: {
      parks += 1
      return true
    })
  #expect(end == .action(.shutdown))
  #expect(serviced == [.mmio, .wait, .hypercall, .hypercall] && parks == 1)
  // The ECAM read reached the kernel as the completion value: virtio vendor.
  #expect(hv.loadsDelivered.count == 1 && hv.loadsDelivered[0] & 0xffff == 0x1af4)
  // PSCI_VERSION's reply was flushed into x0 before the following entry.
  #expect(hv.runs == 4)
}

@Test func cpuLoopStopsOnCancelParkRefusalAndHypervisorFailure() throws {
  func loop(_ hv: ModelHypervisor, wait: Bool = true) -> TvmmCpuLoopEnd {
    let cpu = TvmmNativeCpu(architecture: .aarch64, handle: 1, index: 3, port: hv)
    _ = cpu.start(entry: 0x4000_0000, context: 0)
    return tvmmRunCpu(
      cpu,
      service: { exit, index in
        switch exit.reason {
        case .wait: return .park
        case .canceled: return .canceled(index)
        default: return .resume
        }
      }, wait: { wait })
  }
  let canceled = ModelHypervisor()
  canceled.script = [wire(1, address: 0, width: 4, write: true), wire(5)]
  canceled.exitRequested = true
  #expect(loop(canceled) == .action(.canceled(3)) && canceled.runs == 1)

  let stopping = ModelHypervisor()
  stopping.script = [wire(5), wire(5)]
  #expect(loop(stopping, wait: false) == .stopped && stopping.runs == 1)

  let broken = ModelHypervisor()
  broken.script = [wire(42)]
  #expect(loop(broken) == .hypervisorFailure)
}

/// The run loop's per-exit cost on the VMM side (decode, service hop,
/// completion, register flush) does not grow with the exits already taken.
@Test func nativeExitRoundTripCostDoesNotGrowAtScale() throws {
  func now() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }
  let hv = ModelHypervisor()
  let cpu = TvmmNativeCpu(architecture: .aarch64, handle: 1, index: 0, port: hv)
  #expect(cpu.start(entry: 0x4000_0000, context: 0))
  let batch = 5_000
  var times: [UInt64] = []
  var completed = 0
  for _ in 0..<10 {
    hv.script = (0..<batch).map { i in
      i & 1 == 0 ? wire(1, address: 0x900_0000, width: 4, register: 1) : wire(3, hypercall: 1)
    }
    hv.runs = 0
    hv.calls.removeAll(keepingCapacity: true)
    hv.loadsDelivered.removeAll(keepingCapacity: true)
    let start = now()
    for _ in 0..<batch {
      guard let exit = cpu.run() else { break }
      if exit.reason == .mmio {
        if cpu.completeMmioRead(register: 1, width: 4, value: 5) { completed += 1 }
      } else if cpu.completeHypercall(returnValue: 0) {
        completed += 1
      }
    }
    times.append(now() - start)
  }
  print("native exit round trip batch times (ns per \(batch)): \(times)")
  #expect(completed == 10 * batch)
  let early = times[..<5].sorted()[2]
  let late = times[5...].sorted()[2]
  #expect(late <= max(early * 2, 5_000_000))
}
