import TarwinSched
import Testing

// Central section 34 scheduling conformance pins for implemented portable
// scheduler policy. They do not measure section 12.11 latency targets and do
// not replace the native sched.* acceptance cases.

private func key(
  _ qos: UInt8, ready: UInt64 = 0, start: UInt64 = 0, deadline: UInt64 = 0,
  classTime: UInt64 = 0, absolute: UInt64 = .max, budget: UInt64 = 1, thread: UInt64 = 1
) -> DispatchKey {
  DispatchKey(
    qos: qos, readySince: ready, virtualStart: start, virtualDeadline: deadline,
    classVirtualTime: classTime, absoluteDeadline: absolute, remainingBudget: budget,
    threadId: thread)
}

@Test func eevdfSlicePriorityAndStarvationBoundsAreSpecExact() {
  #expect(virtualSlice(1_000_000, 0) == 1_000_000)
  #expect(virtualSlice(20_000_000, 0) == 20_000_000)
  #expect(virtualSlice(999_999, 0) == 0)
  #expect(virtualSlice(20_000_001, 0) == 0)
  #expect(virtualSlice(3_000_000, -16) == 51_000_000)
  #expect(virtualSlice(3_000_000, 15) == 1_593_750)
  #expect(virtualSlice(3_000_000, -17) == 0)
  #expect(virtualSlice(3_000_000, 16) == 0)

  let normal = key(SchedClass.normal, ready: 1_000)
  #expect(normal.starvationWait(1_000 + 100_000_000) == 0)
  #expect(normal.starvationWait(1_000 + 100_000_001) == 1)
  let utility = key(SchedClass.utility, ready: 1_000)
  #expect(utility.starvationWait(1_000 + 250_000_000) == 0)
  #expect(utility.starvationWait(1_000 + 250_000_001) == 1)
  let background = key(SchedClass.background, ready: 1_000)
  #expect(background.starvationWait(1_000 + 1_000_000_000) == 0)
  #expect(background.starvationWait(1_000 + 1_000_000_001) == 1)
  #expect(key(SchedClass.interactive, ready: 0).starvationWait(.max) == 0)
}

@Test func deadlineAdmissionBudgetAndFallbackAreSpecExact() {
  #expect(reservationPpb(1, 2, 2) == 500_000_000)
  #expect(reservationPpb(1, 3, 3) == 333_333_334)
  #expect(reservationPpb(1, 1, 1) == 1_000_000_000)
  #expect(reservationPpb(0, 1, 1) == 0)
  #expect(reservationPpb(2, 2, 1) == 0)
  #expect(reservationPpb(1, 2, 1) == 500_000_000)
  // The relative deadline is independent ordering evidence: section 12.3
  // does not impose the constrained-deadline shortcut deadline <= period.
  // Utilization remains budget/period even when the deadline crosses later
  // releases, while a budget that cannot fit in one period is impossible.
  #expect(reservationPpb(1, 2, 3) == 500_000_000)
  #expect(reservationPpb(3, 2, 4) == 0)
  // One full core is 1e9 ppb; admission stops at exactly 90 percent.
  #expect(canAdmit(900_000_000, 0, 1_000_000_000, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
  #expect(!canAdmit(900_000_001, 0, 1_000_000_000, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
  #expect(!canAdmit(1, 0, 1_000_000_000, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: false))
  #expect(canAdmit(400_000_000, 500_000_000, 1_000_000_000, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
  #expect(!canAdmit(400_000_001, 500_000_000, 1_000_000_000, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
  #expect(!canAdmit(600_000_000, 0, 1_000_000_000, jobUsedPpb: 500_000_000, jobLimitPpb: 1_000_000_000, entitled: true))

  #expect(key(SchedClass.deadline, budget: 1).effective() == SchedClass.deadline)
  #expect(key(SchedClass.deadline, budget: 0).effective() == SchedClass.interactive)
  #expect(key(SchedClass.utility, budget: 0).effective() == SchedClass.utility)
}

@Test func dispatchOrderingIsDeadlineThenStarvationThenClassThenEevdf() {
  let now: UInt64 = 1_000_000_000
  let deadline = key(SchedClass.deadline, absolute: 100, thread: 9)
  let interactive = key(SchedClass.interactive, thread: 1)
  #expect(dispatchBefore(deadline, interactive, now))
  #expect(!dispatchBefore(interactive, deadline, now))
  let early = key(SchedClass.deadline, absolute: 100, thread: 9)
  let late = key(SchedClass.deadline, absolute: 101, thread: 1)
  #expect(dispatchBefore(early, late, now))

  let starvingNormal = key(SchedClass.normal, ready: 0, thread: 8)
  let newerInteractive = key(SchedClass.interactive, ready: now, thread: 1)
  #expect(dispatchBefore(starvingNormal, newerInteractive, now))

  let eligible = key(SchedClass.normal, start: 10, deadline: 100, classTime: 10, thread: 2)
  let ineligible = key(SchedClass.normal, start: 11, deadline: 50, classTime: 10, thread: 1)
  #expect(dispatchBefore(eligible, ineligible, now))
  let lowerVirtualDeadline = key(SchedClass.normal, start: 10, deadline: 99, classTime: 10, thread: 3)
  #expect(dispatchBefore(lowerVirtualDeadline, eligible, now))
}

@Test func lazyExtendedVectorStateTrapsOnceAndMigratesAsAMask() {
  #expect(ExtendedVectorUnit.sve.bit == 1)
  #expect(ExtendedVectorUnit.sme.bit == 2)
  #expect(ExtendedVectorUnit.amx.bit == 4)
  var state = LazyExtendedVectorState()
  #expect(state.saveMask == 0)
  let firstSve = state.noteFirstUse(.sve)
  let secondSve = state.noteFirstUse(.sve)
  let firstAmx = state.noteFirstUse(.amx)
  let secondAmx = state.noteFirstUse(.amx)
  #expect(firstSve)
  #expect(!secondSve)
  #expect(firstAmx)
  #expect(!secondAmx)
  #expect(state.saveMask == 5)
  #expect(state.uses(.sve))
  #expect(!state.uses(.sme))
  #expect(state.uses(.amx))
  let migrated = state
  #expect(migrated.saveMask == 5)
}
