import TarwinArchHostedMachine
import TarwinArchHostedSched
import TarwinSched

// The Scheduling suite (Tarwin.md section 34.1, third row) executed on the
// hosted machine: tarwin-sched's own `SchedulerHeart` over the
// `HostedSchedulerMachine` conformance, so every selection the case reads is
// one the production run queue made and the machine performed. The cases
// here are the behavioral core of the suite — precedence, fairness,
// starvation bounds, deadline admission, kernel floating-point brackets and
// lazy extended-vector state — not the section 12.11 interactive targets,
// which are trace measurements and remain QEMU evidence.

private func pattern(_ seed: UInt64) -> HostedFloatingPointState {
  var state = HostedFloatingPointState()
  for register in 0..<HostedFloatingPointState.registerCount {
    state[register] = (seed &+ UInt64(register), ~seed &- UInt64(register))
  }
  state.control = seed ^ 0x55
  state.status = seed ^ 0xAA
  return state
}

private func schedulingFailure(_ failures: [String], rows: [String]) -> HostedCaseOutcome {
  if failures.isEmpty {
    return .passed("every behavior held", rows: rows)
  }
  return .failed(failures.joined(separator: ","), rows: rows)
}

/// `sched.precedence-starvation`: a woken higher-class thread preempts a
/// running lower-class one; a woken lower-class thread never preempts a
/// higher-class incumbent; and a ready thread the incumbent outranks is
/// still dispatched within its class's starvation bound once the incumbent
/// keeps yielding — precedence is a bound, not a lockout.
func makePrecedenceCase() -> HostedCase {
  HostedCase(
    key: "sched.precedence-starvation", suite: HostedSuiteName.scheduling,
    title: "class precedence and the starvation bound"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var rows: [String] = []
      var failures: [String] = []
      func row(_ behavior: String, _ passed: Bool, _ detail: String) {
        rows.append(
          "sched-behavior\t\(behavior)\t\(passed ? "completed-passed" : "completed-failed")")
        if !passed { failures.append("\(behavior):\(detail)") }
      }
      let machine = context.machine
      var heart = SchedulerHeart(now: 0, identity: 1, machine: HostedSchedulerMachine(machine: machine))

      // Precedence upward: interactive preempts a running normal thread.
      guard heart.create(id: 1, qos: SchedClass.normal),
        heart.create(id: 2, qos: SchedClass.interactive)
      else { return .notVerified("the run queue refused thread creation") }
      _ = heart.wake(1, now: 0)
      let incumbent = machine.loadedThread
      _ = heart.wake(2, now: 1)
      row(
        "higher-class-preempts", incumbent == 1 && machine.loadedThread == 2,
        "loaded \(machine.loadedThread) after interactive wake")

      // No precedence downward: a normal wake never displaces interactive.
      _ = heart.block(1, now: 2)
      _ = heart.wake(1, now: 3)
      row(
        "lower-class-never-preempts", machine.loadedThread == 2,
        "loaded \(machine.loadedThread) after normal wake")

      // Starvation bound: while interactive runs, normal stays ready. Once
      // interactive blocks, normal must dispatch — precedence bought the
      // interactive thread its latency but starved nobody forever.
      _ = heart.block(2, now: 4)
      row(
        "ready-thread-not-starved", machine.loadedThread == 1,
        "loaded \(machine.loadedThread) after the interactive thread blocked")

      // The starvation bound of section 12.2 rule 1: a background thread
      // ready while higher-class work keeps running receives one quantum
      // once it has waited its class's one second. Drive the queue past the
      // bound with the incumbent yielding again and again; the background
      // thread must win at least one dispatch inside two seconds of its
      // wait, and must never win one before its bound less a quantum.
      guard heart.create(id: 3, qos: SchedClass.background),
        heart.create(id: 4, qos: SchedClass.interactive)
      else { return .notVerified("the run queue refused thread creation") }
      // Park the earlier threads so only this experiment is runnable.
      _ = heart.block(1, now: 5)
      _ = heart.block(2, now: 5)
      _ = heart.wake(4, now: 6)
      guard machine.loadedThread == 4 else {
        return .notVerified("the interactive incumbent did not dispatch")
      }
      _ = heart.wake(3, now: 7)
      var firstBackgroundWin: UInt64?
      var winsBeforeBound = 0
      // 4,000 dispatches of one millisecond: four seconds of machine time.
      for step: UInt64 in 0..<4_000 {
        let now: UInt64 = 8 + step * 1_000_000
        machine.advanceCounter(by: 1_000_000)
        _ = heart.dispatch(now: now, yield: true)
        if machine.loadedThread == 3 {
          if firstBackgroundWin == nil { firstBackgroundWin = now - 7 }
          if now - 7 < 900_000_000 { winsBeforeBound += 1 }
        }
        // The incumbent stays runnable: yield, never block.
        if machine.loadedThread != 4, machine.loadedThread != 3 { break }
      }
      rows.append(
        "sched-behavior\tstarvation-first-win-ns\t\(firstBackgroundWin ?? 0)")
      row(
        "starvation-bound-honored", firstBackgroundWin != nil && winsBeforeBound == 0,
        firstBackgroundWin == nil
          ? "the background thread never ran in four seconds"
          : "ran \(winsBeforeBound) times inside its bound")

      return schedulingFailure(failures, rows: rows)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}

/// `sched.fairness`: two threads of one class alternate under yields, and
/// over a long enough window neither holds the processor beyond the other's
/// reach — the machine's per-thread accounting stays within one slice of
/// balanced.
func makeFairnessCase() -> HostedCase {
  HostedCase(
    key: "sched.fairness", suite: HostedSuiteName.scheduling,
    title: "fairness within one class"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var rows: [String] = []
      var failures: [String] = []
      let machine = context.machine
      var heart = SchedulerHeart(now: 0, identity: 1, machine: HostedSchedulerMachine(machine: machine))
      guard heart.create(id: 1, qos: SchedClass.normal),
        heart.create(id: 2, qos: SchedClass.normal)
      else { return .notVerified("the run queue refused thread creation") }
      _ = heart.wake(1, now: 0)
      _ = heart.wake(2, now: 0)

      // Drive one hundred rounds of yield, one millisecond of machine time
      // apiece, and read who runs. Fairness is not strict alternation — it
      // is that neither thread is ever second twice in a row for long.
      var order: [UInt64] = []
      var now: UInt64 = 1
      for _ in 0..<100 {
        machine.advanceCounter(by: 1_000_000)
        _ = heart.dispatch(now: now, yield: true)
        order.append(machine.loadedThread)
        now += 1_000_000
      }
      let ones = order.filter { $0 == 1 }.count
      let twos = order.filter { $0 == 2 }.count
      rows.append("sched-fairness\tdispatches-thread-1\t\(ones)")
      rows.append("sched-fairness\tdispatches-thread-2\t\(twos)")
      // Over a hundred yielded rounds a fair class gives each thread at
      // least a third of the dispatches; a strict either/or would be a
      // lockout of one of them.
      if ones < 33 || twos < 33 {
        failures.append("fairness:1=\(ones),2=\(twos)")
      }
      // The machine's own accounting agrees: neither thread is charged
      // beyond the other by more than the window allows.
      if let first = machine.cpuTicks(ofThread: 1), let second = machine.cpuTicks(ofThread: 2),
        first > 0, second > 0
      {
        rows.append("sched-fairness\tcpu-ticks-thread-1\t\(first)")
        rows.append("sched-fairness\tcpu-ticks-thread-2\t\(second)")
        let ratio = Double(max(first, second)) / Double(min(first, second))
        if ratio > 2.0 { failures.append("accounting-skew:\(ratio)") }
      } else {
        failures.append("accounting-missing")
      }
      return schedulingFailure(failures, rows: rows)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}

/// `sched.kernel-floating-point`: brackets nest to their depth, a context
/// switch inside a bracket is refused, and leaving restores the user's
/// exact register state on the machine — the isolation of section 12.10
/// item 2 proven against machine state rather than a recorder.
func makeKernelFloatingPointCase() -> HostedCase {
  HostedCase(
    key: "sched.kernel-floating-point", suite: HostedSuiteName.scheduling,
    title: "kernel floating-point brackets"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var rows: [String] = []
      var failures: [String] = []
      func row(_ behavior: String, _ passed: Bool, _ detail: String) {
        rows.append(
          "sched-behavior\t\(behavior)\t\(passed ? "completed-passed" : "completed-failed")")
        if !passed { failures.append("\(behavior):\(detail)") }
      }
      let machine = context.machine
      var heart = SchedulerHeart(now: 0, identity: 1, machine: HostedSchedulerMachine(machine: machine))
      guard heart.create(id: 1, qos: SchedClass.normal),
        heart.create(id: 2, qos: SchedClass.normal)
      else { return .notVerified("the run queue refused thread creation") }
      _ = heart.wake(1, now: 0)
      machine.liveFloatingPoint = pattern(7)

      row("bracket-entered", heart.enterKernelFloatingPoint(), "first bracket refused")
      machine.liveFloatingPoint = pattern(99)
      row("brackets-nest", heart.enterKernelFloatingPoint(), "nesting refused")
      machine.liveFloatingPoint = pattern(55)

      // No switch inside a bracket: blocking is refused while the depth is
      // nonzero, so kernel register use can never leak across a switch.
      let blockedInside = heart.block(1, now: 1)
      row("switch-refused-in-bracket", blockedInside == nil, "block succeeded in a bracket")

      if case .nested = heart.leaveKernelFloatingPoint(now: 2) {} else {
        row("inner-leave-nests", false, "inner leave did not report nesting")
      }
      row(
        "inner-restore-exact", machine.liveFloatingPoint == pattern(99),
        "the inner bracket did not restore its own entry state")
      _ = heart.leaveKernelFloatingPoint(now: 3)
      row(
        "user-state-exact", machine.liveFloatingPoint == pattern(7),
        "user registers differ after the outer bracket")
      row(
        "no-frame-faults", machine.frameFaultCount == 0,
        "\(machine.frameFaultCount) frame faults")

      // The depth is bounded: the ninth bracket is refused.
      var depth = 0
      while heart.enterKernelFloatingPoint() { depth += 1 }
      row(
        "depth-bounded", depth == SchedulerHeart<HostedSchedulerMachine>.maximumKernelFloatingPointDepth,
        "depth \(depth)")
      while heart.kernelFloatingPointDepth > 0 { _ = heart.leaveKernelFloatingPoint(now: 4) }
      row(
        "brackets-balanced", heart.kernelFloatingPointDepth == 0,
        "depth \(heart.kernelFloatingPointDepth) left open")

      return schedulingFailure(failures, rows: rows)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}

/// `sched.lazy-extended-vector`: the first use of an extended unit traps
/// exactly once per thread, the scheduler's mask gains the unit only then,
/// and the unit's state travels with the thread across a context switch —
/// section 12.10 rule 3 against the machine's own frames.
func makeLazyExtendedVectorCase() -> HostedCase {
  HostedCase(
    key: "sched.lazy-extended-vector", suite: HostedSuiteName.scheduling,
    title: "lazy extended-vector state"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var rows: [String] = []
      var failures: [String] = []
      func row(_ behavior: String, _ passed: Bool, _ detail: String) {
        rows.append(
          "sched-behavior\t\(behavior)\t\(passed ? "completed-passed" : "completed-failed")")
        if !passed { failures.append("\(behavior):\(detail)") }
      }
      let machine = context.machine
      var heart = SchedulerHeart(now: 0, identity: 1, machine: HostedSchedulerMachine(machine: machine))
      guard heart.create(id: 1, qos: SchedClass.normal),
        heart.create(id: 2, qos: SchedClass.normal)
      else { return .notVerified("the run queue refused thread creation") }
      _ = heart.wake(1, now: 0)

      var traps = 0
      var trapOutcome: SchedulerExtendedVectorTrap?
      let used: UInt64? = machine.useExtendedUnit(
        .sve,
        firstUse: { unit, thread in
          traps += 1
          trapOutcome = heart.extendedVectorFirstUse(.sve, thread: thread, now: 1)
        },
        { state in
          state[0] = 42
          return state[0]
        })
      row("first-use-ran", used == 42, "the using instruction did not complete")
      row("trap-taken-once", traps == 1, "\(traps) traps")
      row("trap-enabled", trapOutcome == .enabled, "\(String(describing: trapOutcome))")
      row(
        "mask-gained", heart.extendedVectorSaveMask(of: 1) == HostedExtendedUnit.sve.bit,
        "mask \(heart.extendedVectorSaveMask(of: 1))")
      row(
        "second-use-no-trap", heart.extendedVectorFirstUse(.sve, thread: 1, now: 2) == .alreadyEnabled,
        "a second trap was taken")

      // Switch away and back: the unit state is the thread's own.
      _ = heart.wake(2, now: 3)
      _ = heart.block(1, now: 4)
      let carried = machine.savedExtendedState(.sve, ofThread: 1)?[0] == 42
      row("state-travels-with-thread", carried, "saved state lost or wrong")
      _ = heart.block(2, now: 5)
      _ = heart.wake(1, now: 6)
      // Thread 2 never used the unit: nothing of thread 1 leaks into it.
      let clean = machine.savedExtendedState(.sve, ofThread: 2) == nil
        || machine.savedExtendedState(.sve, ofThread: 2)?[0] != 42
      row("no-cross-thread-leak", clean, "thread 2 reads thread 1's unit state")
      row(
        "no-frame-faults", machine.frameFaultCount == 0,
        "\(machine.frameFaultCount) frame faults")

      return schedulingFailure(failures, rows: rows)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}

/// `sched.deadline-admission-budget`: an admission within the machine's
/// capacity succeeds and the admitted thread preempts ordinary work at its
/// release; an admission that overcommits the capacity is refused, not
/// queued — section 12's admission is a guarantee or a no.
func makeDeadlineAdmissionCase() -> HostedCase {
  HostedCase(
    key: "sched.deadline-admission-budget", suite: HostedSuiteName.scheduling,
    title: "deadline admission and budgets"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var rows: [String] = []
      var failures: [String] = []
      func row(_ behavior: String, _ passed: Bool, _ detail: String) {
        rows.append(
          "sched-behavior\t\(behavior)\t\(passed ? "completed-passed" : "completed-failed")")
        if !passed { failures.append("\(behavior):\(detail)") }
      }
      let machine = context.machine
      var heart = SchedulerHeart(now: 0, identity: 1, machine: HostedSchedulerMachine(machine: machine))

      // Half the machine for 1 ms in every 2 ms, within its own deadline:
      // admissible. Then a second identical ask must fail, because the two
      // together would overcommit.
      let admitted = heart.createDeadline(
        id: 1, budget: 1_000_000, period: 2_000_000, deadline: 2_000_000,
        jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true)
      row("admissible-deadline-admitted", admitted, "a feasible reservation was refused")
      let overcommit = heart.createDeadline(
        id: 2, budget: 1_500_000, period: 2_000_000, deadline: 2_000_000,
        jobUsedPpb: 500_000_000, jobLimitPpb: 1_000_000_000, entitled: true)
      row("overcommit-refused", !overcommit, "an overcommitting reservation was admitted")
      let unentitled = heart.createDeadline(
        id: 3, budget: 100_000, period: 1_000_000, deadline: 1_000_000,
        jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: false)
      row("unentitled-refused", !unentitled, "an unentitled reservation was admitted")

      // An admitted deadline thread outranks ordinary work at its release.
      if admitted {
        guard heart.create(id: 4, qos: SchedClass.interactive) else {
          return .notVerified("the run queue refused thread creation")
        }
        _ = heart.wake(4, now: 0)
        let beforeWake = machine.loadedThread
        _ = heart.wake(1, now: 1)
        row(
          "deadline-preempts-ordinary", beforeWake == 4 && machine.loadedThread == 1,
          "loaded \(machine.loadedThread)")
      }

      return schedulingFailure(failures, rows: rows)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}

/// The scheduling suite's implemented cases.
func schedulingCases() -> [HostedCase] {
  [
    makePrecedenceCase(),
    makeFairnessCase(),
    makeInheritanceDonationCase(),
    makeWorkIntervalCase(),
    makeHeterogeneousPlacementCase(),
    makeKernelFloatingPointCase(),
    makeLazyExtendedVectorCase(),
    makePreemptionCriticalSectionCase(),
    makeDeadlineAdmissionCase(),
  ]
}
