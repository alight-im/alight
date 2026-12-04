import TarwinArchHostedMachine
import TarwinCounters

// §28.3 for a whole hosted machine: the session table and one
// `CpuCounters` per CPU. Each entry point runs on the calling CPU with
// ordinary interrupts masked, as `CpuCounters` requires; a CPU's counter
// set is touched by no other host thread.

/// One CPU's counter set. Only the host thread executing for the CPU
/// reads or writes it.
final class HostedCpuCounterSet {
  var counters: CpuCounters<HostedCounterUnit>
  /// A method of `counters` is running on the CPU.
  var active = false

  init(machine: HostedMachine, sessions: CounterSessions) {
    counters = CpuCounters(hardware: HostedCounterUnit(machine: machine), sessions: sessions)
  }
}

/// The performance counters of a hosted machine.
///
/// The composing kernel calls `switched` at each context switch, `tick`
/// from its timer tick and `interrupt` from the machine's interrupt
/// handler for `HostedInterruptSource.performance`, each on the CPU
/// concerned. `start`, `read` and `stop` are the session calls of the
/// thread running on the calling CPU.
public final class HostedCounters: @unchecked Sendable {
  public typealias SampleSink = @Sendable (_ cpu: Int, _ token: UInt64, _ precise: PreciseSample?) -> Void

  public let machine: HostedMachine
  public let sessions: CounterSessions
  private let region: UnsafeMutableRawBufferPointer
  private let sets: [HostedCpuCounterSet]
  private let sink: SampleSink

  /// Nil when `capacity` is not one the session table takes. `sample` is
  /// called on the sampled CPU, inside its profiling interrupt, once for
  /// every sample of a session with a period.
  public init?(machine: HostedMachine, capacity: UInt64, sample: @escaping SampleSink) {
    guard let bytes = CounterSessions.regionBytes(capacity: capacity), bytes <= UInt64(Int.max)
    else { return nil }
    let region = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 64)
    guard let sessions = CounterSessions(region: region, capacity: capacity) else {
      region.deallocate()
      return nil
    }
    self.machine = machine
    self.region = region
    self.sessions = sessions
    sink = sample
    sets = (0..<machine.cpuCount).map { _ in HostedCpuCounterSet(machine: machine, sessions: sessions) }
  }

  deinit { region.deallocate() }

  /// Runs `body` on the calling CPU's counters with ordinary interrupts
  /// masked. The profiling interrupt is non-maskable, but the hosted CPU
  /// takes interrupts only at its delivery points and `body` has none, so
  /// the interrupt never finds the counters held; one pending is delivered
  /// when the mask is restored. Nil on a thread that executes for no CPU
  /// and for a sample sink calling back into the counters.
  private func onCurrent<R>(_ body: (inout CpuCounters<HostedCounterUnit>) -> R) -> R? {
    guard let cpu = machine.currentCPU else { return nil }
    let set = sets[cpu]
    guard !set.active else { return nil }
    let mask = machine.maskInterrupts()
    set.active = true
    let result = body(&set.counters)
    set.active = false
    machine.restoreInterrupts(mask)
    return result
  }

  /// The context switch on the calling CPU: `thread` of `process` runs
  /// there from now on (zero and zero for the idle thread).
  public func switched(thread: UInt64, process: UInt64) {
    _ = onCurrent { $0.switched(thread: thread, process: process) }
  }

  /// The calling CPU's timer tick.
  public func tick() { _ = onCurrent { $0.reap() } }

  /// The calling CPU's profiling interrupt.
  public func interrupt() {
    guard let cpu = machine.currentCPU else { return }
    let set = sets[cpu]
    guard !set.active else { return }
    set.active = true
    set.counters.overflow { token, precise in sink(cpu, token, precise) }
    set.active = false
  }

  /// Run `body` on the calling CPU's counters, exactly the
  /// `CounterCallMachine.withCpuCounters` hook of the session call layer.
  /// A performance-session call reaches here only while a hosted CPU runs
  /// the calling thread; use outside that invariant, or re-entrantly from
  /// work the counters already run, is a composition error.
  public func withCpuCounters<R>(_ body: (inout CpuCounters<HostedCounterUnit>) -> R) -> R {
    guard let result = onCurrent(body) else {
      preconditionFailure("performance counters were used outside their owning hosted CPU")
    }
    return result
  }

  /// Make every other online CPU reap its counters, exactly the
  /// `CounterCallMachine.reapCountersElsewhere` hook. Offline, stopped and
  /// parked CPUs execute nothing the counters could hold, as the hosted
  /// machine's remote-call rule already states.
  public func reapCountersElsewhere() {
    guard let current = machine.currentCPU else {
      preconditionFailure("counter reaping was requested outside a hosted CPU")
    }
    machine.remoteCall(on: (0..<machine.cpuCount).filter { $0 != current }, wait: true) { [self] _ in
      tick()
    }
  }

  /// Claim this CPU's probe instruction meter (§27.2 rule 2, OB-093).
  /// The composing kernel calls it once when the CPU's counters are started;
  /// false means the unit has no spare instructions counter and no probe may
  /// be attached on this machine.
  @discardableResult
  public func armInstructionMeter() -> Bool {
    onCurrent { $0.armInstructionMeter() } ?? false
  }

  /// Whether the calling CPU's probe instruction meter is armed.
  public var hasInstructionMeter: Bool { onCurrent { $0.hasInstructionMeter } ?? false }

  /// The calling CPU's widened retired-kernel-instruction count, for an
  /// observation platform's `retiredInstructions`.
  public func readInstructionMeter() -> UInt64 {
    onCurrent { $0.readInstructionMeter() } ?? 0
  }

  /// Starts a session; zero when it cannot be started. A system session
  /// counts on the other CPUs from their next tick or switch.
  public func start(_ scope: CounterTargetScope, target: UInt64, _ selection: CounterSelection) -> UInt64 {
    onCurrent { $0.start(scope, target: target, selection) } ?? 0
  }

  /// The session's count so far, up to date for the calling CPU.
  public func read(_ token: UInt64) -> UInt64? { onCurrent { $0.read(token) } ?? nil }

  /// Stops a session and returns its total. The CPUs still counting for
  /// it are told with a remote call and waited for; the calling CPU's
  /// counters are not held during the wait, so two CPUs stopping sessions
  /// at once serve each other's calls. Nil when the token names no
  /// session, or when a CPU that could not run the call (offline, stopped
  /// or parked) still holds a counter: a later `stop` finishes it.
  public func stop(_ token: UInt64) -> UInt64? {
    guard machine.currentCPU != nil else { return nil }
    return withCpuCounters { cpu in
      cpu.stop(token, elsewhere: { reapCountersElsewhere() })
    }
  }

  /// Counters of the calling CPU holding a session now.
  public var scheduledCount: UInt64 { onCurrent { $0.scheduledCount } ?? 0 }

  /// Samples the calling CPU's profiling extension could not record.
  public var lostSamples: UInt64 { onCurrent { $0.hardware.lostSamples } ?? 0 }
}
