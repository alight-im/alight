import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func psciTopology(bootCount: Int = 1) -> MachineCpuTopology? {
  guard let host = MachineCpuGeometry(sockets: 1, coresPerSocket: 2, threadsPerCore: 2),
    let topology = MachineCpuTopology(
      architecture: .aarch64, hostCount: 4, hostGeometry: host,
      hostCommonFeatures: 0xff, geometry: host, bootCount: bootCount,
      selectedFeatures: 0xff)
  else { return nil }
  return topology
}

private func psciMachine(bootCount: Int = 1) -> ArmPsciMachine? {
  guard let topology = psciTopology(bootCount: bootCount) else { return nil }
  return ArmPsciMachine(
    topology: topology,
    executable: [GuestAperture(base: 0x4000_0000, length: 0x20_0000)])
}

private func psciError(_ magnitude: Int32) -> UInt64 {
  UInt64(bitPattern: Int64(-Int64(magnitude)))
}

private func psciNoAction(
  _ machine: inout ArmPsciMachine, function: UInt32, cpu: Int = 0,
  argument1: UInt64 = 0, argument2: UInt64 = 0, argument3: UInt64 = 0
) -> ArmPsciReply {
  machine.call(
    function: function, cpu: cpu, argument1: argument1, argument2: argument2,
    argument3: argument3,
    startCpu: { _, _, _ in true }, stopCpu: { _ in true }, acceptSystem: { _, _ in true })
}

@Test func psciColdMachinePublishesOnlyBootCpusAndHotplugOwnsOffState() throws {
  var machine = try #require(psciMachine(bootCount: 2))
  #expect(machine.cpuIsPresent(0) && machine.cpuIsPoweredOn(0))
  #expect(machine.cpuIsPresent(1) && machine.cpuIsPoweredOn(1))
  #expect(!machine.cpuIsPresent(2) && !machine.cpuIsPoweredOn(2))
  let republishBoot = machine.publishCpu(1)
  #expect(!republishBoot)
  let publishHotplug = machine.publishCpu(2)
  #expect(publishHotplug)
  #expect(machine.cpuIsPresent(2) && !machine.cpuIsPoweredOn(2))
  let republishHotplug = machine.publishCpu(2)
  #expect(!republishHotplug)
  let withdrawBoot = machine.withdrawCpu(0)
  let withdrawPowered = machine.withdrawCpu(1)
  #expect(!withdrawBoot)
  #expect(!withdrawPowered)
  let withdrawHotplug = machine.withdrawCpu(2)
  #expect(withdrawHotplug)
  #expect(!machine.cpuIsPresent(2))
}

@Test func psciVersionAndFeaturesTellTheExactImplementedContract() throws {
  var machine = try #require(psciMachine())
  #expect(psciNoAction(&machine, function: 0x8400_0000) == .return(0x0001_0001))

  for function in [
    0x8400_0000, 0x8400_0002, 0x8400_0003, 0xc400_0003,
    0x8400_0004, 0xc400_0004, 0x8400_0006, 0x8400_0008,
    0x8400_0009, 0x8400_000a, 0x8400_0012, 0xc400_0012,
  ] {
    #expect(
      psciNoAction(&machine, function: 0x8400_000a, argument1: UInt64(function))
        == .return(0))
  }
  for unsupported in [UInt64(0x8400_0001), 0xc400_0001, 0x8400_000b, 0x8400_0013] {
    #expect(
      psciNoAction(&machine, function: 0x8400_000a, argument1: unsupported)
        == .return(psciError(1)))
  }
}

@Test func psciCpuOnStartsOnlyAnOffPresentCpuAtAValidEntry() throws {
  var machine = try #require(psciMachine())
  let publishedHotplug = machine.publishCpu(3)
  #expect(publishedHotplug)
  var starts: [(Int, UInt64, UInt64)] = []
  let reply = machine.call(
    function: 0xc400_0003, cpu: 0,
    argument1: 0x101, argument2: 0x4000_1000, argument3: 0xfeed,
    startCpu: { index, entry, context in
      starts.append((index, entry, context))
      return true
    }, stopCpu: { _ in true }, acceptSystem: { _, _ in true })
  #expect(reply == .return(0))
  #expect(starts.count == 1)
  #expect(starts[0].0 == 3 && starts[0].1 == 0x4000_1000 && starts[0].2 == 0xfeed)
  #expect(machine.cpuIsPoweredOn(3))

  var againStarts = 0
  let again = machine.call(
    function: 0xc400_0003, cpu: 0,
    argument1: 0x101, argument2: 0x4000_1000, argument3: 0,
    startCpu: { _, _, _ in againStarts += 1; return true },
    stopCpu: { _ in true }, acceptSystem: { _, _ in true })
  #expect(again == .return(psciError(4)))
  #expect(againStarts == 0)
}

@Test func psciCpuOnRejectsAbsentInvalidAndUnacceptedStartsWithoutStateChange() throws {
  var machine = try #require(psciMachine())
  let publishedHotplug = machine.publishCpu(3)
  #expect(publishedHotplug)
  var starts = 0
  func start(_: Int, _: UInt64, _: UInt64) -> Bool {
    starts += 1
    return true
  }
  // Index 3 has core 1/thread 1 in the rectangular fixture. An absent valid
  // CPU or malformed affinity is INVALID_PARAMETERS; an invalid entry point is
  // the architecturally distinct INVALID_ADDRESS. Neither reaches the backend.
  let invalid: [(affinity: UInt64, entry: UInt64, error: Int32)] = [
    (0x100, 0x4000_1000, 2),  // valid shape, but CPU 2 is absent
    (0x101 | (1 << 24), 0x4000_1000, 2),  // an MPIDR control bit is not affinity
    (0x101, 0x4000_1002, 9),  // instruction alignment violation
    (0x101, 0x4060_0000, 9),  // outside executable RAM
  ]
  for (affinity, entry, error) in invalid {
    let reply = machine.call(
      function: 0xc400_0003, cpu: 0,
      argument1: affinity, argument2: entry, argument3: 0,
      startCpu: start, stopCpu: { _ in true }, acceptSystem: { _, _ in true })
    #expect(reply == .return(psciError(error)))
  }
  #expect(starts == 0)
  #expect(!machine.cpuIsPoweredOn(3))

  let refused = machine.call(
    function: 0xc400_0003, cpu: 0,
    argument1: 0x101, argument2: 0x4000_1000, argument3: 0,
    startCpu: { _, _, _ in
      starts += 1
      return false
    }, stopCpu: { _ in true }, acceptSystem: { _, _ in true })
  #expect(refused == .return(psciError(6)))
  #expect(starts == 1)
  #expect(!machine.cpuIsPoweredOn(3))
}

@Test func psci32BitCpuOnNarrowsOperandsBeforeValidation() throws {
  var machine = try #require(psciMachine())
  let publishedHotplug = machine.publishCpu(3)
  #expect(publishedHotplug)
  var observed: (Int, UInt64, UInt64)?
  let reply = machine.call(
    function: 0x8400_0003, cpu: 0,
    argument1: 0xffff_0000_0000_0101,
    argument2: 0xffff_0000_4000_1000,
    argument3: 0xffff_0000_0000_beef,
    startCpu: { index, entry, context in
      observed = (index, entry, context)
      return true
    }, stopCpu: { _ in true }, acceptSystem: { _, _ in true })
  #expect(reply == .return(0))
  #expect(observed?.0 == 3)
  #expect(observed?.1 == 0x4000_1000)
  #expect(observed?.2 == 0xbeef)
}

@Test func psciCpuOffIsAtomicWithBackendAcceptance() throws {
  var machine = try #require(psciMachine(bootCount: 2))
  var stops = 0
  let refused = machine.call(
    function: 0x8400_0002, cpu: 1, argument1: 0, argument2: 0, argument3: 0,
    startCpu: { _, _, _ in true },
    stopCpu: { index in
      stops += 1
      #expect(index == 1)
      return false
    }, acceptSystem: { _, _ in true })
  #expect(refused == .return(psciError(6)))
  #expect(machine.cpuIsPoweredOn(1))

  let accepted = machine.call(
    function: 0x8400_0002, cpu: 1, argument1: 0, argument2: 0, argument3: 0,
    startCpu: { _, _, _ in true },
    stopCpu: { index in
      stops += 1
      return index == 1
    }, acceptSystem: { _, _ in true })
  #expect(accepted == .cpuPoweredOff(1))
  #expect(stops == 2)
  #expect(!machine.cpuIsPoweredOn(1))

  // A stopped vCPU cannot issue another architectural PSCI call through this
  // control plane even if the host erroneously presents one.
  let impossible = psciNoAction(&machine, function: 0x8400_0000, cpu: 1)
  #expect(impossible == .return(psciError(6)))
}

@Test func psciAffinityInfoUsesArchitecturalAffinityLevels() throws {
  var machine = try #require(psciMachine(bootCount: 2))
  let publishedHotplug = machine.publishCpu(3)
  #expect(publishedHotplug)
  // CPU 0 is thread 0/core 0; CPU 1 is thread 1/core 0. At affinity level 1
  // either thread makes the core visible as ON.
  #expect(
    psciNoAction(&machine, function: 0xc400_0004, argument1: 0, argument2: 1)
      == .return(0))
  // The exact off CPU 3 (core 1/thread 1) is present but OFF at level zero.
  #expect(
    psciNoAction(&machine, function: 0xc400_0004, argument1: 0x101, argument2: 0)
      == .return(1))
  // No CPU exists in core 2.
  #expect(
    psciNoAction(&machine, function: 0xc400_0004, argument1: 0x200, argument2: 0)
      == .return(psciError(2)))
  // A control bit is not an affinity bit, and level four is outside PSCI.
  #expect(
    psciNoAction(&machine, function: 0xc400_0004, argument1: 1 << 24, argument2: 0)
      == .return(psciError(2)))
  #expect(
    psciNoAction(&machine, function: 0xc400_0004, argument1: 0, argument2: 4)
      == .return(psciError(2)))
}

@Test func psciSystemTransitionsAreAtomicAndTerminal() throws {
  var machine = try #require(psciMachine())
  var events: [ArmPsciSystemEvent] = []
  let refused = machine.call(
    function: 0x8400_0008, cpu: 0, argument1: 0, argument2: 0, argument3: 0,
    startCpu: { _, _, _ in true }, stopCpu: { _ in true },
    acceptSystem: { _, _ in false })
  #expect(refused == .return(psciError(6)))
  #expect(machine.terminalEvent == nil)

  let accepted = machine.call(
    function: 0x8400_0008, cpu: 0, argument1: 0, argument2: 0, argument3: 0,
    startCpu: { _, _, _ in true }, stopCpu: { _ in true },
    acceptSystem: { event, _ in
      events.append(event)
      return true
    })
  #expect(accepted == .terminal(.shutdown, erroneousResumeValue: psciError(6)))
  #expect(events == [.shutdown])
  #expect(machine.terminalEvent == .shutdown)
  #expect(psciNoAction(&machine, function: 0x8400_0000) == .return(psciError(6)))
}

@Test func psciReset2ValidatesTypeAndCarriesTheOpaqueCookie() throws {
  var machine = try #require(psciMachine())
  let reserved = machine.call(
    function: 0xc400_0012, cpu: 0, argument1: 1, argument2: 0x1234, argument3: 0,
    startCpu: { _, _, _ in true }, stopCpu: { _ in true }, acceptSystem: { _, _ in true })
  #expect(reserved == .return(psciError(2)))
  #expect(machine.terminalEvent == nil)

  var observed: ArmPsciSystemEvent?
  let vendor = machine.call(
    function: 0xc400_0012, cpu: 0, argument1: 0x8000_0007, argument2: 0x1234_5678,
    argument3: 0,
    startCpu: { _, _, _ in true }, stopCpu: { _ in true },
    acceptSystem: { event, _ in
      observed = event
      return true
    })
  let expected = ArmPsciSystemEvent.systemReset2(type: 0x8000_0007, cookie: 0x1234_5678)
  #expect(vendor == .terminal(expected, erroneousResumeValue: psciError(6)))
  #expect(observed == expected)
}

@Test func psciUnsupportedSuspendDoesNotInventPowerSemantics() throws {
  var machine = try #require(psciMachine())
  var actions = 0
  let reply = machine.call(
    function: 0xc400_0001, cpu: 0,
    argument1: 0, argument2: 0x4000_1000, argument3: 0,
    startCpu: { _, _, _ in actions += 1; return true },
    stopCpu: { _ in actions += 1; return true },
    acceptSystem: { _, _ in actions += 1; return true })
  #expect(reply == .return(psciError(1)))
  #expect(actions == 0)
  #expect(machine.cpuIsPoweredOn(0))
}

@Test func psciFirmwareNodePublishesHvcAndBackwardCompatibleBinding() {
  let node = armPsciFirmwareNode()
  #expect(node.name == "psci")
  #expect(node.properties.count == 2)
  #expect(node.properties[0].name == "compatible")
  #expect(node.properties[0].value == fdtStringList(["arm,psci-1.0", "arm,psci-0.2", "arm,psci"]))
  #expect(node.properties[1].name == "method")
  #expect(node.properties[1].value == fdtString("hvc"))
}

@Test func psciStoppedStateCarriesPresencePowerAndTerminalTransitionExactly() throws {
  var machine = try #require(psciMachine())
  let published2 = machine.publishCpu(2)
  let published3 = machine.publishCpu(3)
  #expect(published2)
  #expect(published3)
  let started = machine.call(
    function: 0xc400_0003, cpu: 0, argument1: 0x100, argument2: 0x4000_1000,
    argument3: 0x33,
    startCpu: { _, _, _ in true }, stopCpu: { _ in true }, acceptSystem: { _, _ in true })
  #expect(started == .return(0))
  let expectedEvent = ArmPsciSystemEvent.systemReset2(type: 0x8000_0007, cookie: 0x1234_5678)
  let terminal = machine.call(
    function: 0xc400_0012, cpu: 0, argument1: 0x8000_0007, argument2: 0x1234_5678,
    argument3: 0,
    startCpu: { _, _, _ in true }, stopCpu: { _ in true }, acceptSystem: { _, _ in true })
  #expect(terminal == .terminal(expectedEvent, erroneousResumeValue: psciError(6)))

  let state = machine.stoppedState()
  var restored = try #require(psciMachine())
  let restoredState = restored.restoreStoppedState(state)
  #expect(restoredState)
  #expect(restored.present == machine.present)
  #expect(restored.poweredOn == machine.poweredOn)
  #expect(restored.terminalEvent == expectedEvent)
  // The bytes are canonical: the restored machine produces the same record,
  // not merely an equivalent interpretation of it.
  #expect(restored.stoppedState() == state)

  for mutation in [
    Array(state.dropLast()),
    state + [0],
    { var copy = state; copy[0] = 2; return copy }(),
    { var copy = state; copy[5] = 9; return copy }(),
    { var copy = state; copy[18] &= 0xfe; return copy }(),
  ] {
    var refused = try #require(psciMachine())
    let before = refused.stoppedState()
    let refusedRestore = refused.restoreStoppedState(mutation)
    #expect(!refusedRestore)
    #expect(refused.stoppedState() == before)
  }
}

@Test func psciStoppedStateRoundTripCostDoesNotGrowWithHistory() throws {
  let host = try #require(MachineCpuGeometry(sockets: 2, coresPerSocket: 256, threadsPerCore: 1))
  let topology = try #require(
    MachineCpuTopology(
      architecture: .aarch64, hostCount: 512, hostGeometry: host,
      hostCommonFeatures: 0xff, geometry: host, bootCount: 1, selectedFeatures: 0xff))
  var machine = try #require(
    ArmPsciMachine(
      topology: topology, executable: [GuestAperture(base: 0x4000_0000, length: 4096)]))
  let publishedLimit = machine.publishCpu(511)
  #expect(publishedLimit)
  let state = machine.stoppedState()

  var times: [UInt64] = []
  var checksum = 0
  let batch = 100
  var start = psciNanoseconds()
  for iteration in 0..<1_000 {
    var copy = machine
    if copy.restoreStoppedState(state), copy.stoppedState() == state { checksum += 1 }
    if (iteration + 1) % batch == 0 {
      let end = psciNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  #expect(checksum == 1_000)
  print("psci stopped-state round-trip batch times (ns per \(batch)): \(times)")
  let half = times.count / 2
  let early = times[..<half].min() ?? .max
  let late = times[half...].min() ?? .max
  #expect(late <= max(early * 2, 2_000_000))
}

private func psciNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

@Test func psciHotPathCostStaysConstantAtTheMachineCpuLimit() throws {
  var machine = try #require(psciMachine())
  let publishedHotplug = machine.publishCpu(3)
  #expect(publishedHotplug)
  var times: [UInt64] = []
  var checksum: UInt64 = 0
  let batch = 200
  var start = psciNanoseconds()
  for iteration in 0..<2_000 {
    if case .return(let value) = psciNoAction(
      &machine, function: 0xc400_0004, argument1: 0x101, argument2: 0)
    {
      checksum &+= value
    }
    if (iteration + 1) % batch == 0 {
      let end = psciNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  #expect(checksum != 0)
  let half = times.count / 2
  let early = times[..<half].sorted()[half / 2]
  let late = times[half...].sorted()[half / 2]
  print("psci affinity-query batch times (ns per \(batch)): \(times)")
  #expect(late <= max(early * 2, 250_000))
}
