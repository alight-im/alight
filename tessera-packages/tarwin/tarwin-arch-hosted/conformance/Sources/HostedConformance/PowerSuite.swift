import Synchronization
import TarwinArchHostedMachine
import TarwinPower
import TarwinPowerHosted
import TarwinTime

#if os(macOS)
  import Darwin
#elseif os(Linux)
  import Glibc
#endif

// The Power suite over the hosted machine (Tarwin.md section 34.1). The
// cycles are not a model of the suspend path: `runSuspendCycles` is the
// production suite in TarwinPower, `SystemSleep` computes the power plane's
// order, the hosted machine really parks its other virtual CPUs, puts memory
// in self-refresh and idles the boot CPU, and the machine's wake alarm or a
// wake-capable line ends the suspend.

/// A three-node device plane shaped as the kernel's power plane is: node 0
/// depends on 1, and 1 on 2. It records violations of the machine state the
/// suspend contract requires rather than trusting the platform's own claim.
private struct HostedConformancePowerPlane: HostedDevicePower {
  let machine: HostedMachine
  var down: [Int] = []
  var violations = 0
  var suspends = 0
  var resumes = 0

  mutating func suspendDevice(_ node: Int) -> Bool {
    if machine.suspendPhase != .running || down.contains(node) { violations += 1 }
    down.append(node)
    suspends += 1
    return true
  }

  mutating func resumeDevice(_ node: Int) -> Bool {
    if machine.suspendPhase != .running || down.last != node { violations += 1 }
    down.removeAll { $0 == node }
    resumes += 1
    return true
  }
}

private func powerBehaviorOutcome(
  _ behavior: String, _ holds: Bool, rows: [String], pass: String, fail: String
) -> HostedCaseOutcome {
  let row = "power-behavior\t\(behavior)\t\(holds ? "completed-passed" : "completed-failed")"
  return holds ? .passed(pass, rows: rows + [row]) : .failed(fail, rows: rows + [row])
}

/// Runs the production suspend-cycle suite on the machine the case owns. The
/// suspending caller is already CPU 0 (the runner entered it); CPUs 1... are
/// host threads doing counted work, so a cycle proves real parking and
/// resumption rather than only state-machine bookkeeping.
private func runHostedSuspendCycles(
  on machine: HostedMachine, mode: SleepMode, cycles: UInt64
) -> (
  tally: SuspendCycleTally, violations: Int, devicesBalanced: Bool, machineRunning: Bool,
  stateRunning: Bool, transitions: Int, wakeInterrupts: Int
)? {
  let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
  gate.initialize(to: WakeGate())
  defer {
    gate.deinitialize(count: 1)
    gate.deallocate()
  }
  guard let wake = HostedWakeSources(machine: machine, gate: UnsafePointer(gate), lines: [0])
  else { return nil }

  let wakeInterruptCount = Atomic<UInt64>(0)
  machine.setInterruptHandler { interrupt in
    wake.interrupt(interrupt)
    if interrupt.source == .wakeAlarm { wakeInterruptCount.wrappingAdd(1, ordering: .relaxed) }
    if case .line(let line) = interrupt.source {
      _ = machine.completeLine(line, sequence: interrupt.sequence)
    }
  }
  guard machine.enableLine(0, target: 0) else { return nil }

  let done = Atomic<UInt64>(0)
  let work = Atomic<UInt64>(0)
  var threads: [HostedCPUThread] = []
  defer {
    done.wrappingAdd(1, ordering: .relaxed)
    for thread in threads { thread.join() }
  }
  for cpu in 1..<machine.cpuCount {
    let thread = machine.start(cpu: cpu, {
      machine.restoreInterrupts(0)
      while done.load(ordering: .relaxed) == 0 {
        work.wrappingAdd(1, ordering: .relaxed)
        usleep(100)
        machine.pollInterrupts()
      }
    })
    guard let thread else { return nil }
    threads.append(thread)
  }

  let dependencies = [
    PowerEdge(dependent: 0, provider: 1),
    PowerEdge(dependent: 1, provider: 2),
  ]
  guard let scratchCount = suspendScratchCount(nodes: 3, edges: 2) else { return nil }
  var scratch = [Int](repeating: 0, count: scratchCount)
  var order = [Int](repeating: 0, count: 3)
  var alarmSlots = [WakeAlarmSlot](repeating: WakeAlarmSlot(), count: 8)
  var lockSlots = [WakeLockSlot](repeating: WakeLockSlot(), count: 8)
  var buckets = [Int](repeating: -1, count: 8)

  var outcome: (
    tally: SuspendCycleTally, violations: Int, devicesBalanced: Bool, machineRunning: Bool,
    stateRunning: Bool, transitions: Int, wakeInterrupts: Int
  )?
  dependencies.withUnsafeBufferPointer { edges in
    scratch.withUnsafeMutableBufferPointer { scratch in
      order.withUnsafeMutableBufferPointer { order in
        alarmSlots.withUnsafeMutableBufferPointer { alarmSlots in
          lockSlots.withUnsafeMutableBufferPointer { lockSlots in
            buckets.withUnsafeMutableBufferPointer { buckets in
              guard
                var sleep = SystemSleep(
                  nodes: 3, dependencies: edges, scratch: scratch, order: order,
                  gate: UnsafePointer(gate), connectedStandbySupported: true),
                var alarms = WakeAlarms(slots: alarmSlots),
                var locks = WakeLocks(slots: lockSlots, deviceBuckets: buckets),
                let plan = SuspendCyclePlan(
                  mode: mode, cycles: cycles, sleepInterval: 300_000, tolerance: 0,
                  resumeBound: 5_000_000_000, recoveryAttempts: 3)
              else { return }
              var platform = HostedSuspendPlatform(
                wake: wake, gate: UnsafePointer(gate),
                devices: HostedConformancePowerPlane(machine: machine),
                parkBound: 20_000_000_000)
              machine.restoreInterrupts(0)
              var state = SystemPowerStateMachine(
                bootNow: platform.bootNow(),
                standby: StandbyPolicy(maintenanceBudget: 1_000_000_000, spuriousLimit: 2))
              var transitions = 0
              let tally = runSuspendCycles(
                plan, sleep: &sleep, locks: &locks, alarms: &alarms, state: &state,
                platform: &platform, process: 9, port: 4
              ) { event in
                let sleepingState: SystemPowerState =
                  mode == .connectedStandby ? .connectedStandby : .suspendToIdle
                if event.to == sleepingState { transitions += 1 }
              }
              outcome = (
                tally, platform.devices.violations,
                platform.devices.suspends == platform.devices.resumes
                  && platform.devices.down.isEmpty,
                machine.suspendPhase == .running && machine.parkedCPUCount == 0,
                state.state == .running, transitions,
                Int(wakeInterruptCount.load(ordering: .relaxed))
              )
            }
          }
        }
      }
    }
  }
  return outcome
}

private func makeSuspendCycleCase(
  key: String, title: String, behavior: String, mode: SleepMode, cycles: UInt64
) -> HostedCase {
  HostedCase(
    key: key, suite: HostedSuiteName.power, title: title,
    cpuCount: 4, lineCount: 2, counter: .host
  ) { context in
    guard
      let result = context.onCPU(0, {
        runHostedSuspendCycles(on: context.machine, mode: mode, cycles: cycles)
      })
    else { return .notVerified("the machine refused the cpu entry") }
    guard let result else {
      return .notVerified("the hosted suspend platform refused its geometry")
    }
    // Transition and interrupt counts are evidence, not pass criteria: the
    // production cycle runner already judges every cycle's exit cause, clock,
    // device balance and recovery, and connected standby legitimately makes
    // additional maintenance transitions inside one counted cycle.
    let holds = result.tally.successful == cycles && result.tally.failed == 0
      && !result.tally.aborted && result.violations == 0 && result.devicesBalanced
      && result.machineRunning && result.stateRunning
    let rows = [
      "successful-cycles\t\(result.tally.successful)",
      "failed-cycles\t\(result.tally.failed)",
      "worst-resume-latency\t\(result.tally.worstResumeLatency)",
      "device-violations\t\(result.violations)",
      "sleep-transitions\t\(result.transitions)",
      "wake-interrupts\t\(result.wakeInterrupts)",
    ]
    return powerBehaviorOutcome(
      behavior, holds, rows: rows,
      pass: "the production suspend-cycle suite completed over the hosted machine",
      fail: "suspend admission, device ordering, parking, wake or recovery behavior was wrong")
  }
}

func makePower10000CyclesCase() -> HostedCase {
  makeSuspendCycleCase(
    key: "power.10000-cycles",
    title: "ten thousand suspend-resume cycles on one reference machine",
    behavior: "10000-suspend-resume-cycles", mode: .suspendToIdle, cycles: 10_000)
}

func makePowerConnectedStandbyCase() -> HostedCase {
  makeSuspendCycleCase(
    key: "power.connected-standby",
    title: "connected-standby admission, maintenance wake and exit",
    behavior: "connected-standby", mode: .connectedStandby, cycles: 40)
}

/// The power cases in catalog order.
func powerCases() -> [HostedCase] {
  [
    makePower10000CyclesCase(),
    makePowerConnectedStandbyCase(),
    makePowerWakeCase(),
    makePowerThermalCase(),
    makeHostedIdleEntryCase(),
    makeHostedFrequencyActuationCase(),
  ]
}
