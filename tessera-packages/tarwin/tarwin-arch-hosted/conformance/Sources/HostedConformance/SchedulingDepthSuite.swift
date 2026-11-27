import TarwinSched

// The scheduling suite's propagation, work-interval, placement and
// preemption-budget cases (Tarwin.md section 34.1, third row). Each body
// still runs on a freshly booted hosted virtual CPU through `context.onCPU`:
// these mechanisms are the scheduler package's portable production policy,
// and executing them there keeps the evidence contract uniform with the
// machine-backed selection cases in SchedulingSuite.swift.

private func depthRow(
  _ rows: inout [String], _ failures: inout [String], _ behavior: String,
  _ passed: Bool, _ detail: String
) {
  rows.append("sched-behavior\t\(behavior)\t\(passed ? "completed-passed" : "completed-failed")")
  if !passed { failures.append("\(behavior):\(detail)") }
}

private func depthOutcome(_ failures: [String], rows: [String], machineFaults: UInt64) -> HostedCaseOutcome {
  var all = failures
  if machineFaults != 0 { all.append("machine-frame-faults:\(machineFaults)") }
  if all.isEmpty { return .passed("every behavior held", rows: rows) }
  return .failed(all.joined(separator: ","), rows: rows)
}

private func propagationStorage(
  _ count: Int
) -> (
  edges: UnsafeMutableBufferPointer<WaitPropagationSlot>,
  waiterIndex: UnsafeMutableBufferPointer<Int>,
  ownerIndex: UnsafeMutableBufferPointer<Int>
) {
  let storage = UnsafeMutableBufferPointer<WaitPropagationSlot>.allocate(capacity: count)
  storage.initialize(repeating: WaitPropagationSlot())
  let waiterIndex = UnsafeMutableBufferPointer<Int>.allocate(capacity: count)
  waiterIndex.initialize(repeating: -1)
  let ownerIndex = UnsafeMutableBufferPointer<Int>.allocate(capacity: count)
  ownerIndex.initialize(repeating: -1)
  return (storage, waiterIndex, ownerIndex)
}

private func releasePropagationStorage(
  _ storage: (
    edges: UnsafeMutableBufferPointer<WaitPropagationSlot>,
    waiterIndex: UnsafeMutableBufferPointer<Int>,
    ownerIndex: UnsafeMutableBufferPointer<Int>
  )
) {
  storage.edges.deinitialize()
  storage.edges.deallocate()
  storage.waiterIndex.deinitialize()
  storage.waiterIndex.deallocate()
  storage.ownerIndex.deinitialize()
  storage.ownerIndex.deallocate()
}

/// `sched.inheritance-donation`: QoS donation reaches the owner through
/// every wait channel, never lowers a higher-class owner, propagates
/// transitively, ends exactly with the wait, follows reclassification and
/// refuses malformed edges rather than silently dropping them.
func makeInheritanceDonationCase() -> HostedCase {
  HostedCase(
    key: "sched.inheritance-donation", suite: HostedSuiteName.scheduling,
    title: "priority inheritance and QoS donation"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var rows: [String] = []
      var failures: [String] = []
      func check(_ behavior: String, _ passed: Bool, _ detail: String) {
        depthRow(&rows, &failures, behavior, passed, detail)
      }

      do {
        let storage = propagationStorage(8)
        defer { releasePropagationStorage(storage) }
        var graph = WaitPropagation(
          storage: storage.edges, waiterIndex: storage.waiterIndex,
          ownerIndex: storage.ownerIndex)
        var everyChannel = true
        for channel in [WaitPropagationChannel.ipc, .mutex, .waitOnAddress, .portCompletion] {
          let raised = graph.begin(
            channel, waiter: 10, owner: 20,
            waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal)
          let donated = graph.propagatedClass(for: 20, baseClass: SchedClass.normal)
          let ended = graph.end(channel, waiter: 10, owner: 20)
          let restored = graph.propagatedClass(for: 20, baseClass: SchedClass.normal)
          everyChannel = everyChannel && raised == SchedClass.interactive
            && donated == SchedClass.interactive && ended && restored == SchedClass.normal
        }
        check("donation-through-every-channel", everyChannel, "a channel did not raise and restore")
      }

      do {
        let storage = propagationStorage(8)
        defer { releasePropagationStorage(storage) }
        var graph = WaitPropagation(
          storage: storage.edges, waiterIndex: storage.waiterIndex,
          ownerIndex: storage.ownerIndex)
        let unchanged = graph.begin(
          .mutex, waiter: 30, owner: 40,
          waiterClass: SchedClass.utility, ownerClass: SchedClass.interactive)
        let lowerNeverLowers = unchanged == SchedClass.interactive
          && graph.end(.mutex, waiter: 30, owner: 40)
        _ = graph.begin(
          .ipc, waiter: 1, owner: 2,
          waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal)
        let chain = graph.begin(
          .ipc, waiter: 2, owner: 3,
          waiterClass: SchedClass.normal, ownerClass: SchedClass.utility)
        let transitive = chain == SchedClass.interactive
          && graph.propagatedClass(for: 3, baseClass: SchedClass.utility) == SchedClass.interactive
        let firstHopEnded = graph.end(.ipc, waiter: 1, owner: 2)
        let dropsToDirectWaiter = firstHopEnded
          && graph.propagatedClass(for: 3, baseClass: SchedClass.utility) == SchedClass.normal
        let cleanup = graph.end(.ipc, waiter: 2, owner: 3)
        check(
          "donation-transitive-and-exactly-ended",
          lowerNeverLowers && transitive && dropsToDirectWaiter && cleanup,
          "transitive donation wrong")
      }

      do {
        let storage = propagationStorage(2)
        defer { releasePropagationStorage(storage) }
        var graph = WaitPropagation(
          storage: storage.edges, waiterIndex: storage.waiterIndex,
          ownerIndex: storage.ownerIndex)
        let invalidRefused = [
          graph.begin(.ipc, waiter: 5, owner: 5, waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal) == nil,
          graph.begin(.ipc, waiter: 0, owner: 5, waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal) == nil,
          graph.begin(.ipc, waiter: 5, owner: 0, waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal) == nil,
          graph.begin(.ipc, waiter: 5, owner: 6, waiterClass: SchedClass.idle, ownerClass: SchedClass.normal) == nil,
          graph.begin(.ipc, waiter: 5, owner: 6, waiterClass: SchedClass.deadline, ownerClass: SchedClass.normal) == nil,
          graph.begin(.ipc, waiter: 5, owner: 6, waiterClass: SchedClass.interactive, ownerClass: SchedClass.deadline) == nil,
        ].allSatisfy { $0 }
        _ = graph.begin(.mutex, waiter: 7, owner: 8, waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal)
        _ = graph.begin(.ipc, waiter: 7, owner: 9, waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal)
        let replacementExact = graph.propagatedClass(for: 8, baseClass: SchedClass.normal) == SchedClass.normal
          && graph.propagatedClass(for: 9, baseClass: SchedClass.normal) == SchedClass.interactive
        _ = graph.begin(.ipc, waiter: 11, owner: 12, waiterClass: SchedClass.initiated, ownerClass: SchedClass.normal)
        let fullRefuses = graph.begin(
          .ipc, waiter: 13, owner: 14,
          waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal) == nil
        let reclassifies = graph.reclassify(waiter: 7, to: SchedClass.utility)
          && graph.propagatedClass(for: 9, baseClass: SchedClass.normal) == SchedClass.normal
          && graph.reclassify(waiter: 7, to: SchedClass.interactive)
          && graph.propagatedClass(for: 9, baseClass: SchedClass.normal) == SchedClass.interactive
          && !graph.reclassify(waiter: 7, to: SchedClass.deadline)
        let channelExact = !graph.end(.mutex, waiter: 7, owner: 9)
          && graph.end(.ipc, waiter: 7, owner: 9)
        check(
          "donation-edges-validated", invalidRefused && replacementExact && fullRefuses
            && reclassifies && channelExact,
          "edge validation or reclassification wrong")
      }

      return depthOutcome(failures, rows: rows, machineFaults: context.machine.frameFaultCount)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}

private func intervalStorage(_ count: Int) -> UnsafeMutableBufferPointer<UInt64> {
  let storage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: count)
  storage.initialize(repeating: 0)
  return storage
}

private func releaseIntervalStorage(_ storage: UnsafeMutableBufferPointer<UInt64>) {
  storage.deinitialize()
  storage.deallocate()
}

private func isNilInterval(_ interval: consuming WorkInterval?) -> Bool {
  switch interval {
  case .none: return true
  case .some: return false
  }
}

/// `sched.work-interval`: membership and control are owner-only, charges
/// bind exactly one live epoch inside the window, completion retires the
/// epoch, history drives boost only when the deadline is at risk, and charge
/// units scale with heterogeneous CPU capacity.
func makeWorkIntervalCase() -> HostedCase {
  HostedCase(
    key: "sched.work-interval", suite: HostedSuiteName.scheduling,
    title: "work intervals, accounting and boost"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var rows: [String] = []
      var failures: [String] = []
      func check(_ behavior: String, _ passed: Bool, _ detail: String) {
        depthRow(&rows, &failures, behavior, passed, detail)
      }

      let probeMembers = intervalStorage(4)
      let empty = intervalStorage(0)
      let invalidConstruction = isNilInterval(WorkInterval(owner: 0, referenceCapacity: 100, members: probeMembers))
        && isNilInterval(WorkInterval(owner: 1, referenceCapacity: 0, members: probeMembers))
        && isNilInterval(WorkInterval(owner: 1, referenceCapacity: 100, members: empty))
      releaseIntervalStorage(probeMembers)
      empty.deallocate()
      check("invalid-construction-refused", invalidConstruction, "a malformed interval constructed")

      do {
        let members = intervalStorage(2)
        defer { releaseIntervalStorage(members) }
        guard var interval = WorkInterval(owner: 1, referenceCapacity: 100, members: members) else {
          return .notVerified("a valid work interval refused construction")
        }
        let membership = interval.join(2, by: 1)
          && !interval.join(2, by: 1)
          && !interval.join(3, by: 99)
          && interval.join(3, by: 1)
          && !interval.join(4, by: 1)
        let control = interval.begin(by: 99, start: 1000, deadline: 2000) == nil
          && interval.begin(by: 1, start: 1000, deadline: 1000) == nil
          && interval.begin(by: 1, start: 1000, deadline: 2000) == 1
          && interval.begin(by: 1, start: 1500, deadline: 2500) == nil
        let charges = !interval.charge(2, epoch: 0, from: 1000, to: 1100, capacity: 100)
          && !interval.charge(99, epoch: 1, from: 1000, to: 1100, capacity: 100)
          && !interval.charge(2, epoch: 1, from: 999, to: 1100, capacity: 100)
          && !interval.charge(2, epoch: 1, from: 1000, to: 1100, capacity: 0)
          && interval.charge(2, epoch: 1, from: 1000, to: 1100, capacity: 100)
        let completion = !interval.complete(by: 99, epoch: 1, now: 1100)
          && !interval.complete(by: 1, epoch: 2, now: 1100)
          && interval.complete(by: 1, epoch: 1, now: 1100)
        let leaving = interval.leave(3) && !interval.leave(3)
        let nextEpoch = interval.begin(by: 1, start: 2000, deadline: 3000) == 2
        let staleRefused = !interval.charge(3, epoch: 2, from: 2000, to: 2100, capacity: 100)
        let finalCompletion = interval.complete(by: 1, epoch: 2, now: 2100)
        check(
          "ownership-membership-and-epochs",
          membership && control && charges && completion && leaving && nextEpoch
            && staleRefused && finalCompletion,
          "ownership, membership or epoch binding wrong")
      }

      do {
        let members = intervalStorage(2)
        defer { releaseIntervalStorage(members) }
        guard var interval = WorkInterval(owner: 1, referenceCapacity: 100, members: members),
          interval.join(2, by: 1), interval.begin(by: 1, start: 1000, deadline: 2000) == 1
        else { return .notVerified("a valid work-interval history refused construction") }
        let noHistory = !interval.boostNeeded(2, now: 1999)
        guard interval.charge(2, epoch: 1, from: 1000, to: 1100, capacity: 100),
          interval.complete(by: 1, epoch: 1, now: 1100),
          interval.begin(by: 1, start: 2000, deadline: 3000) == 2
        else { return .notVerified("the interval refused its first epoch") }
        let boostWindow = noHistory
          && !interval.boostNeeded(2, now: 2000)
          && !interval.boostNeeded(2, now: 2850)
          && interval.boostNeeded(2, now: 2900)
          && interval.boostNeeded(2, now: 2901)
          && interval.boostNeeded(2, now: 3100)
        guard interval.charge(2, epoch: 2, from: 2000, to: 2100, capacity: 100) else {
          return .notVerified("the interval refused its second charge")
        }
        let chargedRetires = !interval.boostNeeded(2, now: 3100)
        guard interval.complete(by: 1, epoch: 2, now: 2100),
          interval.begin(by: 1, start: 3000, deadline: 4000) == 3,
          interval.charge(2, epoch: 3, from: 3000, to: 3050, capacity: 200)
        else { return .notVerified("the interval refused its capacity-scaled epoch") }
        let capacityScales = !interval.boostNeeded(2, now: 4100)
          && interval.complete(by: 1, epoch: 3, now: 3050)
        let nonMemberZero = interval.demand(99, now: 3050) == 0
          && interval.frequencyDemandPpb(99, now: 3050) == 0
        check(
          "history-drives-deadline-boost",
          boostWindow && chargedRetires && capacityScales && nonMemberZero,
          "estimate, boost or capacity scaling wrong")
      }

      return depthOutcome(failures, rows: rows, machineFaults: context.machine.frameFaultCount)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}

private func offer(
  online: Bool = true, features: UInt64 = 0b1111, capacity: UInt32 = 1000,
  energy: UInt32 = 100, load: UInt32 = 0, efficiency: Bool = false,
  idle: Bool = false, thermalHeadroom: Bool = true,
  runningSiblingJob: UInt64 = 0, isolatedSiblings: Bool = false
) -> CpuOffer {
  CpuOffer(
    online: online, features: features, capacity: capacity, energy: energy, load: load,
    efficiency: efficiency, idle: idle, thermalHeadroom: thermalHeadroom,
    runningSiblingJob: runningSiblingJob, isolatedSiblings: isolatedSiblings)
}

/// `sched.heterogeneous-placement`: background confinement, utility's
/// idle-and-cool performance-core exception, exact ISA-feature filtering,
/// vulnerable-sibling job isolation, capacity demand, least-energy wake
/// selection and thermal frequency ceilings.
func makeHeterogeneousPlacementCase() -> HostedCase {
  HostedCase(
    key: "sched.heterogeneous-placement", suite: HostedSuiteName.scheduling,
    title: "heterogeneous and energy-aware placement", cpuCount: 2
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var rows: [String] = []
      var failures: [String] = []
      func check(_ behavior: String, _ passed: Bool, _ detail: String) {
        depthRow(&rows, &failures, behavior, passed, detail)
      }

      let performance = offer(efficiency: false)
      let efficiency = offer(efficiency: true)
      let classConfinement = !cpuEligible(performance, 0, 1, SchedClass.background, 1, true)
        && cpuEligible(efficiency, 0, 1, SchedClass.background, 1, true)
        && cpuEligible(performance, 0, 1, SchedClass.background, 1, false)
        && !cpuEligible(offer(efficiency: false, idle: false), 0, 1, SchedClass.utility, 1, true)
        && !cpuEligible(offer(efficiency: false, idle: true, thermalHeadroom: false), 0, 1, SchedClass.utility, 1, true)
        && cpuEligible(offer(efficiency: false, idle: true, thermalHeadroom: true), 0, 1, SchedClass.utility, 1, true)
      let unconfined = [SchedClass.interactive, SchedClass.initiated, SchedClass.normal, SchedClass.deadline]
        .allSatisfy { cpuEligible(offer(efficiency: false, idle: false), 0, 1, $0, 1, true) }
      check("class-confinement-exact", classConfinement && unconfined, "a class was misplaced")

      let featureAndSibling = !cpuEligible(offer(features: 0b0111), 0b1000, 1, SchedClass.normal, 1, false)
        && cpuEligible(offer(features: 0b0111), 0b0100, 1, SchedClass.normal, 1, false)
        && !cpuEligible(offer(runningSiblingJob: 99, isolatedSiblings: true), 0, 7, SchedClass.normal, 1, false)
        && cpuEligible(offer(runningSiblingJob: 7, isolatedSiblings: true), 0, 7, SchedClass.normal, 1, false)
        && cpuEligible(offer(runningSiblingJob: 0, isolatedSiblings: true), 0, 7, SchedClass.normal, 1, false)
        && cpuEligible(offer(runningSiblingJob: 99, isolatedSiblings: false), 0, 7, SchedClass.normal, 1, false)
        && !cpuEligible(offer(online: false), 0, 1, SchedClass.normal, 1, false)
        && !cpuEligible(offer(capacity: 100), 0, 1, SchedClass.normal, 101, false)
        && cpuEligible(offer(capacity: 100), 0, 1, SchedClass.normal, 100, false)
      check("features-demand-and-sibling-isolation", featureAndSibling, "eligibility filtering wrong")

      var cpus = [
        offer(features: 0b1111, capacity: 500, energy: 300, load: 10),
        offer(features: 0b1111, capacity: 1000, energy: 200, load: 10),
        offer(features: 0b1111, capacity: 1000, energy: 400, load: 10),
      ]
      let chosen = cpus.withUnsafeBufferPointer {
        selectWakeCPU($0, required: 0, job: 1, qos: SchedClass.interactive, demand: 800, haveEfficiency: false)
      }
      cpus[1] = offer(features: 0b1111, capacity: 600, energy: 200, load: 10)
      cpus[2] = offer(features: 0b1111, capacity: 550, energy: 400, load: 10)
      let fallbackAndInvalid = cpus.withUnsafeBufferPointer {
        (
          selectWakeCPU($0, required: 0, job: 1, qos: SchedClass.interactive, demand: 800, haveEfficiency: false),
          selectWakeCPU($0, required: 0, job: 0, qos: SchedClass.normal, demand: 1, haveEfficiency: false),
          selectWakeCPU($0, required: 0, job: 1, qos: SchedClass.idle, demand: 1, haveEfficiency: false)
        )
      }
      check(
        "wake-selection-energy-and-fallback",
        chosen == 1 && fallbackAndInvalid.0 == 1 && fallbackAndInvalid.1 == nil
          && fallbackAndInvalid.2 == nil,
        "wake choice wrong")

      let base = offer(features: 0b1111, capacity: 1000, energy: 100)
      let points = [
        OperatingPoint(offer: base, hz: 2_000_000_000, ceilingHz: 1_000_000_000),
        OperatingPoint(offer: base, hz: 800_000_000, ceilingHz: 1_000_000_000),
      ]
      let point = points.withUnsafeBufferPointer {
        selectOperatingPoint($0, required: 0, job: 1, qos: SchedClass.normal, demand: 1, haveEfficiency: false)
      }
      let invalidPoint = points.withUnsafeBufferPointer {
        selectOperatingPoint($0, required: 0, job: 0, qos: SchedClass.normal, demand: 1, haveEfficiency: false)
      }
      check(
        "thermal-ceiling-frequency-selection", point == 1 && invalidPoint == nil,
        "an above-ceiling or invalid point selected")

      return depthOutcome(failures, rows: rows, machineFaults: context.machine.frameFaultCount)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}

/// `sched.preemption-critical-section`: exactly 20 microseconds is within
/// budget, one nanosecond beyond is not, nesting forms one outermost window,
/// unmatched exits are invalid and a backwards clock closes the monitor for
/// good.
func makePreemptionCriticalSectionCase() -> HostedCase {
  HostedCase(
    key: "sched.preemption-critical-section", suite: HostedSuiteName.scheduling,
    title: "preemption-off critical-section budget"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var rows: [String] = []
      var failures: [String] = []
      func check(_ behavior: String, _ passed: Bool, _ detail: String) {
        depthRow(&rows, &failures, behavior, passed, detail)
      }

      let section = PreemptionCriticalSection(kind: .spinlock, enteredAt: 1_000)
      check(
        "twenty-microsecond-boundary-exact",
        section.status(exitedAt: 21_000) == .withinBudget
          && section.status(exitedAt: 21_001) == .exceeded
          && section.status(exitedAt: 999) == .nonMonotonicClock,
        "the budget boundary is wrong")

      var monitor = PreemptionBudgetMonitor()
      let nesting = monitor.enter(.perCPU, at: 100)
        && monitor.enter(.spinlock, at: 110)
        && monitor.exit(.spinlock, at: 20_000) == .stillDisabled
        && monitor.exit(.perCPU, at: 20_100) == .closed(.withinBudget)
      check("nested-windows-are-one-outermost-section", nesting, "nesting closed early or late")

      var second = PreemptionBudgetMonitor()
      let excessAndMismatch = second.enter(.spinlock, at: 1_000)
        && second.exit(.spinlock, at: 21_001) == .closed(.exceeded)
        && second.exit(.perCPU, at: 21_001) == .invalid
      check("excess-and-unmatched-exit-exact", excessAndMismatch, "excess or unmatched exit wrong")

      var clockFailure = PreemptionBudgetMonitor()
      let permanentFailure = clockFailure.enter(.perCPU, at: 100)
        && clockFailure.exit(.perCPU, at: 99) == .closed(.nonMonotonicClock)
        && !clockFailure.enter(.perCPU, at: 100)
      check("backwards-clock-permanently-closes-monitor", permanentFailure, "monitor reopened")

      return depthOutcome(failures, rows: rows, machineFaults: context.machine.frameFaultCount)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}
