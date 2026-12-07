import Synchronization
import TarwinArchHostedMachine
import TarwinPowerHosted

#if os(macOS)
  import Darwin
#elseif os(Linux)
  import Glibc
#endif

// Supplemental hosted frequency-actuation evidence. Tarwin.md sections 12.7
// and 26.4 make a scheduler request hardware behavior: the write reaches the
// request register of the CPU or cluster, the effective-frequency answer is
// the machine's transition, and a coordinated cluster converges through the
// reschedule/apply path rather than a fictitious machine-wide store. The
// `hosted.` key keeps the row outside acceptance while making registry drift
// visible. tarwin-power owns the actuator policy; the hosted machine owns the
// registers and frequency transitions.

private let frequencyValidationCounterStart: UInt64 = 1_000
private let frequencyValidationTransition: UInt64 = 100
private let frequencyValidationRemoteDelay: UInt64 = 700

/// Install two small but distinct hardware shapes: one shared cluster
/// register and one cluster in which every CPU owns a vote. Control values
/// deliberately do not follow frequency order, so a pass cannot be produced
/// by copying a point index into a register.
private func installFrequencyValidationGeometry(_ machine: HostedMachine) -> Bool {
  guard machine.cpuCount == 4,
    let slow = HostedOperatingPoint(hz: 1_000, capacity: 100, powerMicrowatts: 1_000),
    let middle = HostedOperatingPoint(hz: 2_000, capacity: 200, powerMicrowatts: 2_000),
    let fast = HostedOperatingPoint(hz: 3_000, capacity: 300, powerMicrowatts: 3_000)
  else { return false }
  let points = [slow, middle, fast]
  guard machine.installClusters([
    HostedClusterDescription(
      cpus: 0..<2, points: points,
      transitionLatency: frequencyValidationTransition, bootPoint: 2),
    HostedClusterDescription(
      cpus: 2..<4, points: points,
      transitionLatency: frequencyValidationTransition, bootPoint: 2),
  ]) else { return false }
  return machine.installPerformanceControls([
    HostedPerformanceControlDescription(
      cluster: 0, controls: [10, 20, 30], coordination: .anyCPU),
    HostedPerformanceControlDescription(
      cluster: 1, controls: [70, 50, 90], coordination: .everyCPU),
  ])
}

private func frequencyVerdict(_ holds: Bool) -> String {
  holds ? "completed-passed" : "completed-failed"
}

/// Start the CPUs of the per-CPU cluster in polling loops. The machine's
/// interrupt handler is the production actuator's apply path, so a reschedule
/// prompt makes each CPU write only its own register. The explicit stop word
/// and join keep the case's machine ownership exact.
private func runFrequencyValidation(
  _ context: HostedCaseContext
) -> (
  constructed: Bool, refusalUnpublished: Bool, sharedRegister: Bool, transition: Bool,
  remoteConvergence: Bool, coordinatedFrequency: Bool
)? {
  let machine = context.machine
  guard installFrequencyValidationGeometry(machine),
    let actuator = HostedFrequencyActuator(
      machine: machine, remoteDelayNanoseconds: frequencyValidationRemoteDelay)
  else { return nil }

  machine.setInterruptHandler { interrupt in
    if interrupt.source == .reschedule { _ = actuator.applyPending(cpu: interrupt.cpu) }
  }

  let stop = Atomic<UInt64>(0)
  var threads: [HostedCPUThread] = []
  defer {
    stop.wrappingAdd(1, ordering: .relaxed)
    for thread in threads { thread.join() }
  }
  for cpu in 2..<4 {
    let thread = machine.start(cpu: cpu, {
      machine.restoreInterrupts(0)
      while stop.load(ordering: .relaxed) == 0 {
        machine.pollInterrupts()
        usleep(50)
      }
    })
    guard let thread else { return nil }
    threads.append(thread)
  }
  for cpu in 2..<4 {
    var online = false
    for _ in 0..<20_000 where !online {
      online = machine.isOnline(cpu)
      if !online { usleep(50) }
    }
    guard online else { return nil }
  }

  // A write the hardware refuses is not a partially published request: the
  // scheduler gets nil, no register write is taken and the actuator retains
  // no requested frequency. The next pass can retry the same point.
  guard machine.setPerformanceRequestsRefused(true, cpu: 0) else { return nil }
  let refused = context.onCPU(0, {
    let answer = actuator.requestFrequency(cluster: 0, hz: 1_000, now: machine.counter())
    return (
      answer,
      machine.performanceRequestWriteCount(cpu: 0),
      actuator.status(cluster: 0)?.requestedHz,
      machine.refusedPerformanceRequestCount
    )
  })
  guard machine.setPerformanceRequestsRefused(false, cpu: 0), let refused else { return nil }
  let refusalUnpublished = refused.0 == nil && refused.1 == 0 && refused.2 == nil && refused.3 == 1

  guard let shared = context.onCPU(0, {
    let answer = actuator.requestFrequency(cluster: 0, hz: 1_000, now: machine.counter())
    return (
      answer,
      machine.performanceRequest(ofCPU: 0),
      machine.performanceRequest(ofCPU: 1),
      machine.performanceRequestWriteCount(cpu: 0)
    )
  }) else { return nil }
  let sharedRegister = shared.0 == frequencyValidationCounterStart + frequencyValidationTransition
    && shared.1 == 10 && shared.2 == 10 && shared.3 == 1
  guard machine.advanceCounter(by: frequencyValidationTransition) else { return nil }
  let sharedTransition = machine.clusterFrequency(0)?.deliveredHz == 1_000
    && actuator.status(cluster: 0)?.requestedHz == 1_000
    && actuator.status(cluster: 0)?.pendingCPUs == 0

  guard let remoteAnswer = context.onCPU(0, {
    actuator.requestFrequency(cluster: 1, hz: 1_000, now: machine.counter())
  }) else { return nil }
  var converged = false
  for _ in 0..<20_000 where !converged {
    converged = machine.performanceRequest(ofCPU: 2) == 70
      && machine.performanceRequest(ofCPU: 3) == 70
      && actuator.status(cluster: 1)?.pendingCPUs == 0
    if !converged { usleep(50) }
  }
  // The second request is made after the first transition has completed, so
  // its exact effective answer is measured from that machine time rather
  // than the boot counter.
  let remoteBase = frequencyValidationCounterStart + frequencyValidationTransition
  let remoteConvergence = remoteAnswer == remoteBase
    + frequencyValidationTransition + frequencyValidationRemoteDelay
    && converged
    && machine.performanceRequestWriteCount(cpu: 2) == 1
    && machine.performanceRequestWriteCount(cpu: 3) == 1
  guard machine.advanceCounter(by: frequencyValidationTransition) else { return nil }
  let coordinatedFrequency = machine.clusterFrequency(1)?.deliveredHz == 1_000
    && actuator.status(cluster: 1)?.requestedHz == 1_000
    && machine.refusedPerformanceRequestCount == 1
    && machine.foreignPerformanceRequestCount == 0

  return (
    true, refusalUnpublished, sharedRegister, sharedTransition, remoteConvergence,
    coordinatedFrequency)
}

func makeHostedFrequencyActuationCase() -> HostedCase {
  HostedCase(
    key: "hosted.power.frequency-actuation", suite: HostedSuiteName.power,
    title: "production frequency actuation through hosted request registers",
    cpuCount: 4, counter: .manual(start: frequencyValidationCounterStart)
  ) { context in
    guard let observed = runFrequencyValidation(context) else {
      return .notVerified("the hosted frequency composition could not be constructed or entered")
    }
    let rows = [
      "frequency-actuation\trefusal-publishes-no-request\t" + frequencyVerdict(observed.refusalUnpublished),
      "frequency-actuation\tshared-register-write\t" + frequencyVerdict(observed.sharedRegister),
      "frequency-actuation\tmachine-transition-and-status\t" + frequencyVerdict(observed.transition),
      "frequency-actuation\tper-cpu-remote-convergence\t" + frequencyVerdict(observed.remoteConvergence),
      "frequency-actuation\tcoordinated-effective-frequency\t" + frequencyVerdict(observed.coordinatedFrequency),
    ]
    let holds = observed.constructed && observed.refusalUnpublished && observed.sharedRegister
      && observed.transition && observed.remoteConvergence && observed.coordinatedFrequency
    let row = "power-behavior\tfrequency-actuation-production-chain\t" + frequencyVerdict(holds)
    return holds
      ? .passed(
        "the production actuator wrote hosted registers and reached exact machine frequencies",
        rows: rows + [row])
      : .failed(
        "frequency actuation did not match the hosted machine's register or transition evidence",
        rows: rows + [row])
  }
}
