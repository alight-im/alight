import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private final class SbiCpu: TvmmCpuBackend {
  var registers = [UInt64](repeating: 0, count: 32)
  var hypercallReturns: [UInt64] = []
  var starts: [(entry: UInt64, context: UInt64)] = []
  var stops = 0
  var failStart = false
  var failStop = false
  var failWrite = false
  var failCompletion = false
  var countOnly = false

  func integerRegister(_ index: Int) -> UInt64? {
    registers.indices.contains(index) ? registers[index] : nil
  }
  func writeIntegerRegister(_ index: Int, value: UInt64) -> Bool {
    guard registers.indices.contains(index), index != 0, !failWrite else { return false }
    registers[index] = value
    return true
  }
  func completeMmioRead(register: Int, width: Int, value: UInt64) -> Bool { false }
  func completeMmioWrite(width: Int, data: UInt64) -> Bool { false }
  func completePortInput(port: UInt16, width: Int, value: UInt64) -> Bool { false }
  func completePortOutput(port: UInt16, width: Int, data: UInt64) -> Bool { false }
  func completeHypercall(returnValue: UInt64) -> Bool {
    guard !failCompletion else { return false }
    // The rv64 native backend publishes the error word in a0 (x10).
    registers[10] = returnValue
    if !countOnly { hypercallReturns.append(returnValue) }
    return true
  }
  func start(entry: UInt64, context: UInt64) -> Bool {
    guard !failStart else { return false }
    starts.append((entry, context))
    return true
  }
  func stop() -> Bool {
    guard !failStop else { return false }
    stops += 1
    return true
  }
}

private struct SbiFixture {
  let ram = GuestAperture(base: 0x8000_0000, length: 0x80_0000)
  let ecam = GuestAperture(base: 0x1000_0000, length: 1 << 20)
  let pci = GuestAperture(base: 0xc000_0000, length: 1 << 24)
  let cpus: [SbiCpu]
  let runtime: TvmmMachineRuntime

  init(bootCount: Int = 2, maximum: Int = 2) throws {
    let geometry = try #require(
      MachineCpuGeometry(sockets: 1, coresPerSocket: maximum, threadsPerCore: 1))
    let hostGeometry = try #require(
      MachineCpuGeometry(sockets: 1, coresPerSocket: maximum, threadsPerCore: 1))
    let topology = try #require(
      MachineCpuTopology(
        architecture: .rv64, hostCount: maximum, hostGeometry: hostGeometry,
        hostCommonFeatures: 0xff, geometry: geometry, bootCount: bootCount,
        selectedFeatures: 0xff))
    cpus = (0..<bootCount).map { _ in SbiCpu() }
    let bridge = try #require(VirtioPCIBridge(aperture: pci))
    runtime = try #require(
      TvmmMachineRuntime(
        topology: topology, ram: ram, ecam: ecam, pciMemory: pci,
        executable: [ram], bridge: bridge, bootCpus: cpus))
  }
}

private func sbiExit() throws -> TvmmCpuExit {
  let hypercall = try #require(TvmmHypercallExit(kind: .sbiEcall, immediate: 0, aarch32: false))
  return try #require(
    TvmmCpuExit(
      reason: .hypercall, address: 0, width: 0, write: false, data: 0,
      registerIndex: 0, hypercall: hypercall))
}

private func sbiError(_ magnitude: Int64) -> UInt64 {
  UInt64(bitPattern: -magnitude)
}

private func call(
  _ cpu: SbiCpu, extensionID: UInt64, functionID: UInt64,
  _ a0: UInt64 = 0, _ a1: UInt64 = 0, _ a2: UInt64 = 0
) {
  cpu.registers[17] = extensionID
  cpu.registers[16] = functionID
  cpu.registers[10] = a0
  cpu.registers[11] = a1
  cpu.registers[12] = a2
  cpu.registers[13] = 0
  cpu.registers[14] = 0
  cpu.registers[15] = 0
}

@Test func sbiBaseReturnsPairsAndProbesOnlyImplementedExtensions() throws {
  let fixture = try SbiFixture()
  let cpu = fixture.cpus[0]
  let exit = try sbiExit()

  call(cpu, extensionID: 0x10, functionID: 3, 0x4853_4d)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .resume)
  #expect(cpu.hypercallReturns == [0])
  #expect(cpu.registers[10] == 0 && cpu.registers[11] == 1)

  call(cpu, extensionID: 0x10, functionID: 3, 0x5352_5354)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .resume)
  #expect(cpu.registers[10] == 0 && cpu.registers[11] == 1)

  call(cpu, extensionID: 0x10, functionID: 3, 0x5449_4d45)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .resume)
  #expect(cpu.registers[10] == 0 && cpu.registers[11] == 0)

  call(cpu, extensionID: 0x10, functionID: 0)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .resume)
  #expect(cpu.registers[10] == 0)
  #expect(cpu.registers[11] >> 24 == 2 && cpu.registers[11] & 0x8000_0000 == 0)

  call(cpu, extensionID: 0x1234, functionID: 0)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .resume)
  #expect(cpu.hypercallReturns.last == sbiError(2))
  #expect(cpu.registers[11] == 0)
}

@Test func sbiHartStopStatusAndStartUseExactBackendOwnership() throws {
  let fixture = try SbiFixture()
  let boot = fixture.cpus[0]
  let second = fixture.cpus[1]
  let exit = try sbiExit()

  // A secondary boot hart is present but stopped until the supervisor uses
  // HSM, matching the rv64 boot contract.
  #expect(fixture.runtime.rvSbi?.hartIsPresent(1) == true)
  #expect(fixture.runtime.rvSbi?.hartIsStarted(1) == false)
  call(boot, extensionID: 0x4853_4d, functionID: 2, 1)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .resume)
  #expect(boot.hypercallReturns.last == 0 && boot.registers[11] == 1)

  let entry = fixture.ram.base + 0x2000
  call(boot, extensionID: 0x4853_4d, functionID: 0, 1, entry, 0xfeed)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .resume)
  #expect(second.starts.count == 1)
  #expect(second.starts[0].entry == entry && second.starts[0].context == 0xfeed)
  #expect(boot.hypercallReturns.last == 0)
  #expect(fixture.runtime.rvSbi?.hartIsStarted(1) == true)

  // A second start of the running hart is ALREADY_STARTED and commits nothing.
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .resume)
  #expect(boot.hypercallReturns.last == sbiError(7))
  #expect(second.starts.count == 1)

  call(second, extensionID: 0x4853_4d, functionID: 1)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 1) == .stoppedCpu(1))
  #expect(second.stops == 1 && second.hypercallReturns.isEmpty)
  #expect(fixture.runtime.rvSbi?.hartIsStarted(1) == false)

  call(boot, extensionID: 0x4853_4d, functionID: 2, 1)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .resume)
  #expect(boot.hypercallReturns.last == 0 && boot.registers[11] == 1)
}

@Test func sbiHartStartAndStopRefusalsCommitNothing() throws {
  let fixture = try SbiFixture()
  let boot = fixture.cpus[0]
  let second = fixture.cpus[1]
  let exit = try sbiExit()

  // Bring the secondary hart up first; only a started hart can make a call.
  call(boot, extensionID: 0x4853_4d, functionID: 0, 1, fixture.ram.base + 0x1000, 0)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .resume)
  #expect(second.starts.count == 1 && fixture.runtime.rvSbi?.hartIsStarted(1) == true)

  // A backend refusal to stop leaves the caller started and resumes it with
  // SBI_ERR_FAILED; no terminal CPU-off action is emitted.
  second.failStop = true
  call(second, extensionID: 0x4853_4d, functionID: 1)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 1) == .resume)
  #expect(second.hypercallReturns.last == sbiError(1))
  #expect(second.stops == 0 && fixture.runtime.rvSbi?.hartIsStarted(1) == true)
  second.failStop = false
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 1) == .stoppedCpu(1))

  // Outside executable memory, odd addresses and backend start failure are
  // all refused before the hart's state changes.
  for entry in [UInt64(0x7000_0000), fixture.ram.base + 1] {
    call(boot, extensionID: 0x4853_4d, functionID: 0, 1, entry, 0)
    #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .resume)
    #expect(boot.hypercallReturns.last == sbiError(5))
  }
  second.failStart = true
  call(boot, extensionID: 0x4853_4d, functionID: 0, 1, fixture.ram.base + 0x1000, 0)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .resume)
  #expect(boot.hypercallReturns.last == sbiError(1))
  #expect(second.starts.count == 1 && fixture.runtime.rvSbi?.hartIsStarted(1) == false)

  // An unknown hart is invalid rather than aliased through a bit mask.
  call(boot, extensionID: 0x4853_4d, functionID: 0, 99, fixture.ram.base + 0x1000, 0)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .resume)
  #expect(boot.hypercallReturns.last == sbiError(3))
}

@Test func sbiSystemResetPreservesTypeAndReasonAndLatchesUntilResetCompletes() throws {
  let fixture = try SbiFixture()
  let cpu = fixture.cpus[0]
  let exit = try sbiExit()

  // A hart that was online before reset returns to the stopped state in
  // which secondary boot harts enter the machine; only hart zero is running
  // after the owner completes reset.
  call(cpu, extensionID: 0x4853_4d, functionID: 0, 1, fixture.ram.base + 0x1000, 0)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .resume)
  #expect(fixture.runtime.rvSbi?.hartIsStarted(1) == true)
  cpu.hypercallReturns.removeAll()

  call(cpu, extensionID: 0x5352_5354, functionID: 0, 2, 1)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .reset(type: 2, cookie: 1))
  #expect(cpu.hypercallReturns.isEmpty)
  #expect(fixture.runtime.rvSbi?.terminalEvent == .reset(type: 2, reason: 1))

  // Even a harmless information call cannot continue the pre-reset machine.
  call(cpu, extensionID: 0x10, functionID: 0)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .reset(type: 2, cookie: 1))
  #expect(cpu.hypercallReturns.isEmpty)

  fixture.runtime.controlPlaneDidReset()
  #expect(fixture.runtime.rvSbi?.hartIsStarted(0) == true)
  #expect(fixture.runtime.rvSbi?.hartIsStarted(1) == false)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .resume)
  #expect(cpu.hypercallReturns == [0])
}

@Test func sbiShutdownAndInvalidResetOperandsHaveExactOutcomes() throws {
  let fixture = try SbiFixture()
  let cpu = fixture.cpus[0]
  let exit = try sbiExit()

  for arguments in [(UInt64(3), UInt64(0)), (UInt64(1), UInt64(2)), (UInt64(1) << 32, UInt64(0))] {
    call(cpu, extensionID: 0x5352_5354, functionID: 0, arguments.0, arguments.1)
    #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .resume)
    #expect(cpu.hypercallReturns.last == sbiError(3))
    #expect(fixture.runtime.rvSbi?.terminalEvent == nil)
  }

  call(cpu, extensionID: 0x5352_5354, functionID: 0, 0, 0)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .shutdown)
  #expect(fixture.runtime.rvSbi?.terminalEvent == .shutdown)
}

/// Hot-added rv64 backing becomes visible exactly through HSM: before
/// installation the hart is invalid firmware state; after installation it is
/// present but stopped, and only HART_START enters its backend.
@Test func sbiHotplugInstallPublishesOneStoppedHartWithBackendOwnership() throws {
  let fixture = try SbiFixture(bootCount: 1, maximum: 2)
  let boot = fixture.cpus[0]
  let added = SbiCpu()
  let exit = try sbiExit()

  #expect(fixture.runtime.rvSbi?.hartIsPresent(1) == false)
  call(boot, extensionID: 0x4853_4d, functionID: 2, 1)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .resume)
  #expect(boot.hypercallReturns.last == sbiError(3))

  #expect(fixture.runtime.installCpu(index: 1, backend: added))
  #expect(fixture.runtime.cpuIsInstalled(1))
  #expect(fixture.runtime.rvSbi?.hartIsPresent(1) == true)
  #expect(fixture.runtime.rvSbi?.hartIsStarted(1) == false)
  #expect(!fixture.runtime.installCpu(index: 1, backend: SbiCpu()))
  #expect(!fixture.runtime.installCpu(index: 1, backend: added))

  let entry = fixture.ram.base + 0x3000
  call(boot, extensionID: 0x4853_4d, functionID: 0, 1, entry, 0xbeef)
  #expect(fixture.runtime.service(exit: exit, cpuIndex: 0) == .resume)
  #expect(added.starts.count == 1)
  #expect(added.starts[0].entry == entry && added.starts[0].context == 0xbeef)
  #expect(boot.hypercallReturns.last == 0)
  #expect(fixture.runtime.rvSbi?.hartIsStarted(1) == true)
}

@Test func sbiStoppedStateCarriesPresenceHsmAndTerminalTransitionExactly() throws {
  let geometry = try #require(MachineCpuGeometry(sockets: 1, coresPerSocket: 4, threadsPerCore: 1))
  let topology = try #require(
    MachineCpuTopology(
      architecture: .rv64, hostCount: 4, hostGeometry: geometry,
      hostCommonFeatures: 0xff, geometry: geometry, bootCount: 1, selectedFeatures: 0xff))
  var machine = try #require(
    RvSbiMachine(topology: topology, executable: [GuestAperture(base: 0x8000_0000, length: 4096)]))
  let published2 = machine.publishHart(2)
  let published3 = machine.publishHart(3)
  #expect(published2)
  #expect(published3)
  let started = machine.call(
    extensionID: 0x4853_4d, functionID: 0, cpu: 0, argument0: 2,
    argument1: 0x8000_0000, argument2: 0x77, argument3: 0, argument4: 0, argument5: 0,
    startHart: { _, _, _ in true }, stopHart: { _ in true })
  #expect(started == .return(error: 0, value: 0))
  let terminal = machine.call(
    extensionID: 0x5352_5354, functionID: 0, cpu: 0, argument0: 2, argument1: 1,
    argument2: 0, argument3: 0, argument4: 0, argument5: 0,
    startHart: { _, _, _ in true }, stopHart: { _ in true })
  #expect(terminal == .terminal(.reset(type: 2, reason: 1)))

  let state = machine.stoppedState()
  var restored = try #require(
    RvSbiMachine(topology: topology, executable: [GuestAperture(base: 0x8000_0000, length: 4096)]))
  let restoredState = restored.restoreStoppedState(state)
  #expect(restoredState)
  #expect(restored.present == machine.present)
  #expect(restored.started == machine.started)
  #expect(restored.terminalEvent == .reset(type: 2, reason: 1))
  // The bytes are canonical: the restored machine produces the same record,
  // not merely an equivalent interpretation of it.
  #expect(restored.stoppedState() == state)

  for mutation in [
    Array(state.dropLast()),
    state + [0],
    { var copy = state; copy[0] = 2; return copy }(),
    { var copy = state; copy[5] = 9; return copy }(),
    { var copy = state; copy[14] &= 0xfe; return copy }(),
  ] {
    var refused = try #require(
      RvSbiMachine(
        topology: topology, executable: [GuestAperture(base: 0x8000_0000, length: 4096)]))
    let before = refused.stoppedState()
    let refusedRestore = refused.restoreStoppedState(mutation)
    #expect(!refusedRestore)
    #expect(refused.stoppedState() == before)
  }
}

@Test func sbiStoppedStateRoundTripCostDoesNotGrowWithHistory() throws {
  let geometry = try #require(MachineCpuGeometry(sockets: 1, coresPerSocket: 512, threadsPerCore: 1))
  let topology = try #require(
    MachineCpuTopology(
      architecture: .rv64, hostCount: 512, hostGeometry: geometry,
      hostCommonFeatures: 0xff, geometry: geometry, bootCount: 1, selectedFeatures: 0xff))
  var machine = try #require(
    RvSbiMachine(
      topology: topology, executable: [GuestAperture(base: 0x8000_0000, length: 4096)]))
  let publishedLimit = machine.publishHart(511)
  #expect(publishedLimit)
  let state = machine.stoppedState()

  var times: [UInt64] = []
  var checksum = 0
  let batch = 100
  var start = sbiNanoseconds()
  for iteration in 0..<1_000 {
    var copy = machine
    if copy.restoreStoppedState(state), copy.stoppedState() == state { checksum += 1 }
    if (iteration + 1) % batch == 0 {
      let end = sbiNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  #expect(checksum == 1_000)
  print("sbi stopped-state round-trip batch times (ns per \(batch)): \(times)")
  let half = times.count / 2
  let early = times[..<half].min() ?? .max
  let late = times[half...].min() ?? .max
  #expect(late <= max(early * 2, 2_000_000))
}

private func sbiNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// VM-071 scale check: HSM status dispatch stays a bounded indexed operation
/// at the machine CPU limit rather than scanning harts or exit history.
@Test func sbiStatusDispatchCostDoesNotGrowAtTheCpuLimit() throws {
  let fixture = try SbiFixture(bootCount: 1, maximum: 512)
  let cpu = fixture.cpus[0]
  cpu.countOnly = true
  let exit = try sbiExit()
  call(cpu, extensionID: 0x4853_4d, functionID: 2, 0)

  var times: [UInt64] = []
  var completed = 0
  let batch = 500
  var start = sbiNanoseconds()
  for iteration in 0..<4_000 {
    if fixture.runtime.service(exit: exit, cpuIndex: 0) == .resume { completed += 1 }
    if (iteration + 1) % batch == 0 {
      let end = sbiNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  #expect(completed == 4_000)
  print("rv64 SBI status dispatch batch times (ns per \(batch)): \(times)")
  let half = times.count / 2
  let early = times[..<half].min() ?? .max
  let late = times[half...].min() ?? .max
  #expect(late <= max(early * 2, 1_000_000))
}
