import Synchronization
import TarwinArchHostedMachine
import TarwinArchHostedTime
import TarwinTime

#if os(macOS)
  import Darwin
#elseif os(Linux)
  import Glibc
#endif

// Tarwin as a guest (section 23.7) through the production tarwin-time
// paravirtual implementation and the hosted-time port. These are not host
// unit tests of record decoding: detection evidence comes from the machine's
// installed hypervisor, guest time is advanced and paused by the machine's
// hypervisor side, steal time is created by taking a real virtual CPU away,
// and the encoded kick/yield hypercalls execute the machine operation they
// name.

private func hostedHypervisorOutcome(
  behavior: String, passed: Bool, rows: [String], pass: String, failures: [String]
) -> HostedCaseOutcome {
  let evidence = rows + [
    "hypervisor-behavior\t\(behavior)\t\(passed ? "completed-passed" : "completed-failed")"
  ]
  return passed
    ? .passed(pass, rows: evidence)
    : .failed(failures.joined(separator: ","), rows: evidence)
}

private func hostedHypervisorWait(_ condition: () -> Bool) -> Bool {
  for _ in 0..<10_000 where !condition() { usleep(50) }
  return condition()
}

/// `hv.guest.detect`: bare metal has no positive paravirtual evidence, the
/// hosted hypervisor's exact signature and feature offer become production
/// x64, SMCCC and SBI detection results, and feature absence remains absence
/// rather than a speculative probe.
func makeHypervisorGuestDetectCase() -> HostedCase {
  HostedCase(
    key: "hv.guest.detect", suite: HostedSuiteName.hypervisor,
    title: "paravirtual hypervisor detection",
    cpuCount: 2
  ) { context in
    let machine = context.machine
    var rows: [String] = []
    var failures: [String] = []

    let bareAbsent = machine.detectHostedParavirtualHypervisorX64() == nil
      && machine.detectHostedParavirtualHypervisorArm() == nil
      && machine.detectHostedParavirtualHypervisorRv64() == nil
    let invalidRefused = !machine.installHypervisor(HostedHypervisor(signature: ""))
      && !machine.installHypervisor(HostedHypervisor(signature: "ThirteenBytes"))
      && !machine.installHypervisor(HostedHypervisor(signature: "héllo"))
    let installed = machine.installHypervisor(
      HostedHypervisor(signature: "TarwinTarwin", features: .all))

    var detectionExact = false
    var mutationRefused = false
    var facilityPresent = false
    if installed {
      let result = machine.run(cpu: 0) {
        let x64 = machine.detectHostedParavirtualHypervisorX64()
        let arm = machine.detectHostedParavirtualHypervisorArm()
        let rv64 = machine.detectHostedParavirtualHypervisorRv64()
        return (
          x64?.tarwin == true && x64?.clock == true && x64?.stealTime == true
            && x64?.kick == true && x64?.yield == true && x64?.stableClock == true
            && arm?.tarwin == true && arm?.stealTime == true && arm?.kick == true
            && arm?.yield == true && rv64?.tarwin == true && rv64?.stealTime == true
            && rv64?.kick == true && rv64?.yield == true,
          !machine.installHypervisor(nil),
          machine.readHostedParavirtualClock() != nil
        )
      }
      if let result {
        detectionExact = result.0
        mutationRefused = result.1
        facilityPresent = result.2
      }
    }

    // A partial offer is detected as exactly that offer through the same
    // production x64 evidence path rather than being widened to `.all`.
    var partialExact = false
    if let partialMachine = HostedMachine(cpuCount: 1, counter: .manual(start: 1_000)),
      partialMachine.installHypervisor(
        HostedHypervisor(signature: "KVMKVMKVM", features: [.stealTime])),
      let partial = partialMachine.detectHostedParavirtualHypervisorX64()
    {
      partialExact = !partial.tarwin && !partial.clock && partial.stealTime && !partial.kick
        && !partial.yield
    }

    let passed = bareAbsent && invalidRefused && installed && detectionExact && mutationRefused
      && facilityPresent && partialExact && machine.frameFaultCount == 0
    if !bareAbsent { failures.append("bare-metal-evidence") }
    if !invalidRefused { failures.append("invalid-hypervisor-admitted") }
    if !installed { failures.append("install") }
    if !detectionExact { failures.append("detection") }
    if !mutationRefused { failures.append("online-platform-mutation") }
    if !facilityPresent { failures.append("offered-facility-absent") }
    if !partialExact { failures.append("partial-feature-detection") }
    rows.append("bare-metal\t\(bareAbsent ? "absent" : "positive-evidence")")
    rows.append("detection-architectures\t3")
    rows.append("partial-feature\t\(partialExact ? "exact" : "widened")")
    return hostedHypervisorOutcome(
      behavior: "guest-detect", passed: passed, rows: rows,
      pass: "production detection read the exact hosted hypervisor evidence",
      failures: failures)
  }
}

/// `hv.guest.pv-clock`: the machine's pause-aware guest clock is converted
/// through production fixed-point scaling, never counts a whole-machine
/// pause and remains stable evidence across the machine's virtual CPUs.
func makeHypervisorGuestPvClockCase() -> HostedCase {
  HostedCase(
    key: "hv.guest.pv-clock", suite: HostedSuiteName.hypervisor,
    title: "paravirtual clock guest time",
    cpuCount: 1
  ) { context in
    let machine = context.machine
    var rows: [String] = []
    var failures: [String] = []
    guard machine.installHypervisor(HostedHypervisor(signature: "TarwinTarwin"))
    else {
      return .failed(
        "the machine refused its hypervisor",
        rows: ["hypervisor-behavior\tguest-pv-clock\tcompleted-failed"])
    }

    let initial = machine.run(cpu: 0) { machine.readHostedParavirtualClock() }.flatMap { $0 }
    let initialExact = initial?.nanoseconds == 1_000 && initial?.sample.stable == true
      && initial?.guestWasPaused == false
    machine.advanceCounter(by: 7)
    let uninterruptedScaleExact = initial.map {
      paravirtualClockNanoseconds($0.sample, counter: machine.counter()) == 1_007
    } ?? false

    let paused = machine.pauseGuest()
    machine.advanceCounter(by: 500)
    let resumed = machine.resumeGuest()
    let atResume = machine.run(cpu: 0) { machine.readHostedParavirtualClock() }.flatMap { $0 }
    machine.advanceCounter(by: 20)
    let later = machine.run(cpu: 0) {
      let clock = machine.readHostedParavirtualClock()
      return (clock, machine.acknowledgeGuestPause(), machine.readHostedParavirtualClock()?.guestWasPaused)
    }

    let pauseExcluded = atResume?.nanoseconds == 1_007 && atResume?.guestWasPaused == true
    let productionScaleExact = uninterruptedScaleExact && later?.0?.nanoseconds == 1_027
    let acknowledgementExact = later?.1 == true && later?.2 == false
    let monotonic = productionScaleExact
      && (later?.0?.nanoseconds ?? 0) >= (atResume?.nanoseconds ?? .max)

    let passed = initialExact && paused && resumed && pauseExcluded && productionScaleExact
      && acknowledgementExact && monotonic && machine.frameFaultCount == 0
    if !initialExact { failures.append("initial-sample") }
    if !paused || !resumed { failures.append("pause-control") }
    if !pauseExcluded { failures.append("pause-counted") }
    if !productionScaleExact { failures.append("fixed-point-conversion") }
    if !acknowledgementExact { failures.append("pause-acknowledgement") }
    if !monotonic { failures.append("monotonic") }
    rows.append("pause-excluded\t\(pauseExcluded ? "exact" : "wrong")")
    rows.append("stable-counter\t\(initial?.sample.stable == true ? "reported" : "absent")")
    rows.append("acknowledgement\t\(acknowledgementExact ? "once" : "wrong")")
    return hostedHypervisorOutcome(
      behavior: "guest-pv-clock", passed: passed, rows: rows,
      pass: "production fixed-point guest time excluded the machine pause exactly",
      failures: failures)
  }
}

/// `hv.guest.steal-time`: taking a working virtual CPU away creates no
/// published charge while the preemption is still open, publication is exact
/// when the CPU runs again, lane evidence carries the preempted bit and the
/// production accrual charges that stolen part to no thread.
func makeHypervisorGuestStealTimeCase() -> HostedCase {
  HostedCase(
    key: "hv.guest.steal-time", suite: HostedSuiteName.hypervisor,
    title: "steal time publication and accounting",
    cpuCount: 2
  ) { context in
    let machine = context.machine
    var rows: [String] = []
    var failures: [String] = []
    guard machine.installHypervisor(HostedHypervisor(signature: "TarwinTarwin"))
    else {
      return .failed(
        "the machine refused its hypervisor",
        rows: ["hypervisor-behavior\tguest-steal-time\tcompleted-failed"])
    }

    let done = Atomic<UInt64>(0)
    let enabled = Atomic<UInt64>(0)
    let thread = machine.start(cpu: 1) {
      machine.enableStealTime()
      machine.restoreInterrupts(0)
      enabled.store(1, ordering: .releasing)
      while done.load(ordering: .acquiring) == 0 {
        machine.pollInterrupts()
        usleep(50)
      }
    }
    guard let thread else { return .notVerified("the machine refused the worker cpu") }
    let workerOnline = hostedHypervisorWait { enabled.load(ordering: .acquiring) != 0 }

    let preempted = workerOnline && machine.hypervisorPreempt(cpu: 1)
      && machine.awaitHypervisorHold(cpu: 1, withinHostNanos: 5_000_000_000)
    machine.advanceCounter(by: 500)
    let openEvidence = machine.hostedParavirtualStealEvidence(cpu: 1)
    let openExact = openEvidence?.sample.stolen == 0 && openEvidence?.preemption == .preempted
      && machine.isPreempted(cpu: 1) == true

    let scheduled = machine.hypervisorSchedule(cpu: 1)
    if !scheduled {
      _ = machine.reset(.warm)
      _ = machine.powerOff()
    }
    let published = machine.hostedParavirtualStealEvidence(cpu: 1)
    let preemptionEnded = machine.isPreempted(cpu: 1) == false
    done.store(1, ordering: .releasing)
    thread.join()
    let publicationExact = published?.sample.stolen == 500 && published?.preemption == .running
      && preemptionEnded

    var accountingExact = false
    if let stolen = published?.sample.stolen {
      var accrual = StealTimeAccrual(stolen: 0)
      let first = accrual.account(elapsed: 1_000, stolen: stolen)
      let second = accrual.account(elapsed: 100, stolen: stolen)
      accountingExact = first.ran + first.stolen == 1_000 && first.stolen == 500
        && second.ran == 100 && second.stolen == 0
    }

    let passed = workerOnline && preempted && openExact && scheduled && publicationExact
      && accountingExact && machine.frameFaultCount == 0
    if !workerOnline { failures.append("worker-online") }
    if !preempted { failures.append("preemption") }
    if !openExact { failures.append("open-preemption-published") }
    if !scheduled { failures.append("schedule") }
    if !publicationExact { failures.append("publication") }
    if !accountingExact { failures.append("accrual") }
    rows.append("open-preemption\t\(openExact ? "unpublished" : "wrong")")
    rows.append("lane-preemption\t\(published?.preemption == .running ? "ended" : "wrong")")
    rows.append("accrual\t\(accountingExact ? "no-thread" : "wrong")")
    return hostedHypervisorOutcome(
      behavior: "guest-steal-time", passed: passed, rows: rows,
      pass: "steal time published exactly and production accrual charged it to no thread",
      failures: failures)
  }
}

/// `hv.guest.spin-yield`: production spin policy turns positive lane
/// preemption evidence into a directed yield, the encoded yield runs the
/// preempted holder, a production kick hypercall wakes the machine's
/// paravirtual waiter even when it precedes the wait, and invalid machine
/// shape never becomes a hypercall.
func makeHypervisorGuestSpinYieldCase() -> HostedCase {
  HostedCase(
    key: "hv.guest.spin-yield", suite: HostedSuiteName.hypervisor,
    title: "paravirtual spin and yield hints",
    cpuCount: 2
  ) { context in
    let machine = context.machine
    var rows: [String] = []
    var failures: [String] = []
    guard machine.installHypervisor(HostedHypervisor(signature: "TarwinTarwin"))
    else {
      return .failed(
        "the machine refused its hypervisor",
        rows: ["hypervisor-behavior\tguest-spin-yield\tcompleted-failed"])
    }
    guard let presence = machine.detectHostedParavirtualHypervisorX64()
    else {
      return .failed(
        "the hypervisor was not detected",
        rows: ["hypervisor-behavior\tguest-spin-yield\tcompleted-failed"])
    }

    let done = Atomic<UInt64>(0)
    let running = Atomic<UInt64>(0)
    let worker = machine.start(cpu: 1) {
      machine.enableStealTime()
      machine.restoreInterrupts(0)
      running.store(1, ordering: .releasing)
      while done.load(ordering: .acquiring) == 0 {
        machine.pollInterrupts()
        usleep(50)
      }
    }
    guard let worker else { return .notVerified("the machine refused the worker cpu") }
    let workerOnline = hostedHypervisorWait { running.load(ordering: .acquiring) != 0 }
    let preempted = workerOnline && machine.hypervisorPreempt(cpu: 1)
      && machine.awaitHypervisorHold(cpu: 1, withinHostNanos: 5_000_000_000)

    var yieldExact = false
    var invalidExact = false
    if preempted {
      let result = machine.run(cpu: 0) {
        let step = machine.hostedParavirtualSpinStep(
          spins: 0, budget: 10, holderCPU: 1, hypervisor: presence)
        guard case .yield(let cpu) = step, cpu == 1 else {
          return (false, false)
        }
        let yielded = machine.invokeHostedParavirtualHintX64(
          .yield, cpu: 1, hypervisor: presence)
        let invalid = machine.invokeHostedParavirtualHintX64(
          .yield, cpu: 2, hypervisor: presence)
        return (yielded == .completed && machine.isPreempted(cpu: 1) == false,
          invalid == .invalidCPU)
      }
      yieldExact = result?.0 == true
      invalidExact = result?.1 == true
    }
    if machine.isPreempted(cpu: 1) == true { _ = machine.hypervisorSchedule(cpu: 1) }
    done.store(1, ordering: .releasing)
    worker.join()

    let woke = Atomic<UInt64>(0)
    let waiter = machine.start(cpu: 1) {
      machine.waitForKick()
      woke.store(1, ordering: .releasing)
    }
    var kickExact = false
    if let waiter {
      // Whether this reaches the machine before or after the target first
      // waits, the contract remembers one kick and the wait completes.
      let outcome = machine.run(cpu: 0) {
        machine.invokeHostedParavirtualHintX64(.kick, cpu: 1, hypervisor: presence)
      }
      kickExact = outcome == .completed
        && hostedHypervisorWait { woke.load(ordering: .acquiring) != 0 }
      if !kickExact {
        _ = machine.reset(.warm)
        _ = machine.powerOff()
      }
      waiter.join()
    }

    let passed = workerOnline && preempted && yieldExact && invalidExact && kickExact
      && machine.frameFaultCount == 0
    if !workerOnline { failures.append("worker-online") }
    if !preempted { failures.append("preemption") }
    if !yieldExact { failures.append("yield") }
    if !invalidExact { failures.append("invalid-cpu") }
    if !kickExact { failures.append("kick") }
    rows.append("policy-step\t\(yieldExact ? "yield" : "wrong")")
    rows.append("yield-completion\t\(yieldExact ? "completed" : "refused")")
    rows.append("kick-wait\t\(kickExact ? "completed" : "missed")")
    rows.append("invalid-cpu\t\(invalidExact ? "distinct" : "wrong")")
    return hostedHypervisorOutcome(
      behavior: "guest-spin-yield", passed: passed, rows: rows,
      pass: "production spin policy and directed hints actuated the hosted hypervisor",
      failures: failures)
  }
}
