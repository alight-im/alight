import Synchronization
import TarwinArchHostedMachine
import TarwinCounters
import TarwinCountersHosted
import Testing

/// One sample as the sink received it.
struct Taken: Equatable, Sendable {
  let cpu: Int
  let token: UInt64
  let precise: PreciseSample?
}

final class Samples: Sendable {
  private let items = Mutex<[Taken]>([])
  func append(_ item: Taken) { items.withLock { $0.append(item) } }
  var values: [Taken] { items.withLock { $0 } }
}

/// A hosted machine whose CPUs have `counters`, with the counters composed
/// on it the way a hosted kernel does: the profiling interrupt goes to
/// `HostedCounters.interrupt`.
struct Rig {
  let machine: HostedMachine
  let counters: HostedCounters
  let samples = Samples()

  init(
    cpus: Int = 1, counters described: [HostedCounterDescription],
    overflowInterrupt: Bool = true, profiling: HostedProfilingDescription? = nil,
    capacity: UInt64 = 64
  ) throws {
    let machine = try #require(HostedMachine(cpuCount: cpus))
    let unit = try #require(
      HostedPerformanceUnitDescription(
        counters: described, overflowInterrupt: overflowInterrupt, profiling: profiling))
    #expect(machine.installPerformanceUnit(unit, cpus: 0..<cpus))
    let samples = self.samples
    let counters = try #require(
      HostedCounters(machine: machine, capacity: capacity) { cpu, token, precise in
        samples.append(Taken(cpu: cpu, token: token, precise: precise))
      })
    machine.setInterruptHandler { interrupt in
      if interrupt.source == .performance { counters.interrupt() }
    }
    self.machine = machine
    self.counters = counters
  }
}

func counter(_ width: UInt8, _ events: HostedPerformanceEventSet = .all) throws -> HostedCounterDescription {
  try #require(HostedCounterDescription(width: width, events: events))
}

func selection(
  _ event: CounterEvent, raw: UInt64 = 0, user: Bool = true, kernel: Bool = false,
  period: UInt64 = 0
) throws -> CounterSelection {
  try #require(
    CounterSelection(event: event, raw: raw, user: user, kernel: kernel, period: period))
}
