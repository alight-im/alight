import TarwinSched
import Testing

// §12.9 conformance pins for the portable preemption-budget monitor. These
// exercise the exact boundary and nesting behavior; native tracing evidence
// remains the `sched.preemption-critical-section` acceptance case.
@Test func preemptionCriticalSectionAcceptsExactlyTwentyMicrosecondsOnly() {
  let section = PreemptionCriticalSection(kind: .spinlock, enteredAt: 1_000)
  #expect(section.status(exitedAt: 21_000) == .withinBudget)
  #expect(section.status(exitedAt: 21_001) == .exceeded)
  #expect(section.status(exitedAt: 999) == .nonMonotonicClock)
}

@Test func nestedPreemptionDisabledIntervalsAreOneOutermostCriticalSection() {
  var monitor = PreemptionBudgetMonitor()
  let enteredPerCPU = monitor.enter(.perCPU, at: 100)
  let enteredSpinlock = monitor.enter(.spinlock, at: 110)
  let innerExit = monitor.exit(.spinlock, at: 20_000)
  let outerExit = monitor.exit(.perCPU, at: 20_100)
  #expect(enteredPerCPU)
  #expect(enteredSpinlock)
  #expect(innerExit == .stillDisabled)
  #expect(outerExit == .closed(.withinBudget))

  let enteredAgain = monitor.enter(.spinlock, at: 1_000)
  let exceededExit = monitor.exit(.spinlock, at: 21_001)
  let unmatchedExit = monitor.exit(.perCPU, at: 21_001)
  #expect(enteredAgain)
  #expect(exceededExit == .closed(.exceeded))
  #expect(unmatchedExit == .invalid)
}

@Test func nonMonotonicPreemptionClockPermanentlyClosesTheMonitor() {
  var monitor = PreemptionBudgetMonitor()
  let entered = monitor.enter(.perCPU, at: 100)
  let exit = monitor.exit(.perCPU, at: 99)
  let enteredAfterClockFailure = monitor.enter(.perCPU, at: 100)
  #expect(entered)
  #expect(exit == .closed(.nonMonotonicClock))
  #expect(!enteredAfterClockFailure)
}
