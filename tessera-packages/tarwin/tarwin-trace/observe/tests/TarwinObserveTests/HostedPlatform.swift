import TarwinArchHostedMachine
import TarwinCountersHosted
import TarwinObserveHosted
import TarwinProbeEntries
import Testing

@Test func theHostedObservationPlatformReadsTheMachineClockAndProbeMeter() throws {
  let machine = try #require(HostedMachine(cpuCount: 2, counter: .manual(start: 10_000)))
  let counter = try #require(HostedCounterDescription(width: 48, events: .all))
  let unit = try #require(HostedPerformanceUnitDescription(counters: [counter, counter]))
  #expect(machine.installPerformanceUnit(unit, cpus: 0..<2))
  let counters = try #require(HostedCounters(machine: machine, capacity: 16) { _, _, _ in })

  let dispatcherBytes = try #require(ProbeDispatcher.storageBytes(cpus: 2))
  let dispatcherStorage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(dispatcherBytes), alignment: 16)
  let dispatcherMemory = UnsafeMutablePointer<ProbeDispatcher>.allocate(capacity: 1)
  defer {
    dispatcherStorage.deallocate()
    dispatcherMemory.deallocate()
  }
  guard let dispatcher = ProbeDispatcher(storage: dispatcherStorage, cpus: 2) else {
    struct MissingDispatcher: Error {}
    throw MissingDispatcher()
  }
  dispatcherMemory.initialize(to: dispatcher)

  let bootCounter = machine.counter()
  let platform = HostedObserverPlatform(
    machine: machine, counters: counters, dispatcher: UnsafePointer(dispatcherMemory),
    monotonic: { machine.readCounter().map { $0 - bootCounter } })

  machine.run(cpu: 1) {
    #expect(platform.probeCPU() == 1)
    let first = platform.monotonicNanos()
    #expect(machine.advanceCounter(by: 250))
    #expect(platform.monotonicNanos() - first == 250)

    machine.execute(HostedExecution(instructions: 900), origin: .kernel)
    #expect(platform.retiredInstructions() == 0, "nothing counts before the boot claim")
    #expect(counters.armInstructionMeter())
    let armed = platform.retiredInstructions()
    machine.execute(HostedExecution(instructions: 700), origin: .user)
    #expect(platform.retiredInstructions() == armed)
    machine.execute(HostedExecution(instructions: 400), origin: .kernel)
    #expect(platform.retiredInstructions() - armed == 400)
  }

  // The meter is per CPU: CPU zero has no boot claim because this run never made one there.
  machine.run(cpu: 0) {
    #expect(platform.probeCPU() == 0)
    #expect(platform.retiredInstructions() == 0)
  }
}
