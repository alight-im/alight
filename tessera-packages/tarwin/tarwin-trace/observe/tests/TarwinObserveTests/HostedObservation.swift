import TarwinArchHostedMachine
import TarwinCountersHosted
import TarwinObserveHosted
import TarwinProbe
import TarwinTrace
import Testing

@Test func theHostedObservationComposesDispatcherHooksAndTraceRings() throws {
  let machine = try #require(HostedMachine(cpuCount: 2, counter: .manual(start: 20_000)))
  let counter = try #require(HostedCounterDescription(width: 48, events: .all))
  let unit = try #require(HostedPerformanceUnitDescription(counters: [counter, counter]))
  #expect(machine.installPerformanceUnit(unit, cpus: 0..<2))
  let counters = try #require(HostedCounters(machine: machine, capacity: 16) { _, _, _ in })
  let bootCounter = machine.counter()

  let monotonic: @Sendable () -> UInt64? = { machine.readCounter().map { $0 - bootCounter } }
  let observation = try #require(
    HostedObservation(
      machine: machine, counters: counters, ringCapacity: 64, additionalPoints: 1,
      monotonic: monotonic))

  // The six kernel-wide points are distinct and registered before startup
  // points; the one reserved additional point holds exactly one tracepoint.
  let kernelHooks = [
    observation.hooks.scheduler, observation.hooks.systemCallEntry,
    observation.hooks.systemCallExit, observation.hooks.block, observation.hooks.file,
    observation.hooks.audit,
  ]
  #expect(Set(kernelHooks).count == 6)
  #expect(kernelHooks.allSatisfy { $0 != 0 })
  let tracepoint = try #require(observation.registerPoint(.tracepoint))
  #expect(observation.point(tracepoint)?.pointee.hook == .tracepoint)
  #expect(observation.registerPoint(.tracepoint) == nil)

  // The dispatcher is the pinned object the platform enters through, quiescent
  // outside a hit and answering no trap recovery for arbitrary kernel text.
  #expect(observation.dispatcher.pointee.currentFrame(cpu: 0) == nil)
  #expect(observation.dispatcher.pointee.trapResume(programCounter: 1, cpu: 1) == nil)

  // A ring of each CPU is independently mappable service memory.
  let ringZero = try #require(observation.ringRegion(cpu: 0))
  let ringOne = try #require(observation.ringRegion(cpu: 1))
  #expect(ringZero.baseAddress != ringOne.baseAddress)
  let view = try #require(KernelTraceRingView(mapping: ringOne))
  #expect(view.cpu == 1)
  #expect(view.head() == 0)
  #expect(observation.ringRegion(cpu: 2) == nil)
  #expect(observation.setUnattended(true))

  machine.run(cpu: 1) {
    #expect(counters.armInstructionMeter())
    let tracing = observation.observer.trace.gate.set(.contextSwitch, enabled: true)
    #expect(tracing)
    observation.observer.contextSwitch(cpu: 1, previous: 7, next: 9, at: 12_345)
  }

  #expect(view.head() == 1)
  let record = try #require(parseKernelTraceRecord { view.copyByte(0, $0) ?? 0xFF })
  #expect(record.monotonicNanos == 12_345)
  #expect(KernelEvent(record) == .contextSwitch(previousThread: 7, nextThread: 9))

  // Construction refuses geometry the rings themselves refuse rather than
  // publishing a partial observer.
  #expect(
    HostedObservation(
      machine: machine, counters: counters, ringCapacity: 48,
      monotonic: { machine.readCounter() }) == nil)
}
