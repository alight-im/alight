import TarwinSched
import Testing

// Section 34 scheduling conformance pins for QoS propagation and donation
// (sections 12.2.3 and 12.5), heterogeneous placement (section 12.6) and work
// intervals (section 12.4). Hosted mechanism pins only: they do not measure
// the section 12.11 targets and do not replace the native sched.* acceptance
// cases. The propagation graph and work interval are noncopyable kernel
// types, so each scenario runs inside a helper that reports copyable
// outcomes; the expectations below pin the spec-visible results.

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

private struct ChannelOutcome: Equatable {
  var raises: [Bool] = []
  var ends: [Bool] = []
}

// Section 12.2.3: a thread waiting on work done by another raises that work
// to its own class until the wait ends, through each named channel.
private func channelScenario() -> ChannelOutcome {
  let storage = propagationStorage(8)
  defer { releasePropagationStorage(storage) }
  var graph = WaitPropagation(
    storage: storage.edges, waiterIndex: storage.waiterIndex, ownerIndex: storage.ownerIndex)
  var outcome = ChannelOutcome()
  for channel in [WaitPropagationChannel.ipc, .mutex, .waitOnAddress, .portCompletion] {
    let raised = graph.begin(
      channel, waiter: 10, owner: 20,
      waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal)
    outcome.raises.append(raised == SchedClass.interactive)
    outcome.raises.append(
      graph.propagatedClass(for: 20, baseClass: SchedClass.normal) == SchedClass.interactive)
    outcome.ends.append(graph.end(channel, waiter: 10, owner: 20))
    outcome.ends.append(
      graph.propagatedClass(for: 20, baseClass: SchedClass.normal) == SchedClass.normal)
  }
  return outcome
}

@Test func qosPropagationRaisesOwnersThroughEveryChannelAndEndsWithTheWait() {
  let outcome = channelScenario()
  #expect(outcome.raises == [Bool](repeating: true, count: 8))
  #expect(outcome.ends == [Bool](repeating: true, count: 8))
}

private struct ChainOutcome: Equatable {
  var lowerNeverLowers = false
  var chainReachesTransitiveOwner = false
  var transitiveQuerySeesInteractive = false
  var firstHopEndDropsToWaiterClass = false
  var cleanup = false
}

private func chainScenario() -> ChainOutcome {
  let storage = propagationStorage(8)
  defer { releasePropagationStorage(storage) }
  var graph = WaitPropagation(
    storage: storage.edges, waiterIndex: storage.waiterIndex, ownerIndex: storage.ownerIndex)
  var outcome = ChainOutcome()

  // A lower-class waiter never lowers the owner's base class.
  let unchanged = graph.begin(
    .mutex, waiter: 30, owner: 40,
    waiterClass: SchedClass.utility, ownerClass: SchedClass.interactive)
  outcome.lowerNeverLowers = unchanged == SchedClass.interactive
    && graph.end(.mutex, waiter: 30, owner: 40)

  // Transitive chain: thread 1 (interactive) waits on 2, 2 waits on 3. The
  // donation reaches 3 even though 3 never sees the interactive waiter.
  _ = graph.begin(
    .ipc, waiter: 1, owner: 2, waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal)
  let chain = graph.begin(
    .ipc, waiter: 2, owner: 3, waiterClass: SchedClass.normal, ownerClass: SchedClass.utility)
  outcome.chainReachesTransitiveOwner = chain == SchedClass.interactive
  outcome.transitiveQuerySeesInteractive =
    graph.propagatedClass(for: 3, baseClass: SchedClass.utility) == SchedClass.interactive
  // Ending the first hop ends the transitive donation: only the direct
  // waiter's own class remains.
  if graph.end(.ipc, waiter: 1, owner: 2) {
    outcome.firstHopEndDropsToWaiterClass =
      graph.propagatedClass(for: 3, baseClass: SchedClass.utility) == SchedClass.normal
  }
  outcome.cleanup = graph.end(.ipc, waiter: 2, owner: 3)
  return outcome
}

@Test func qosPropagationNeverLowersAndPropagatesTransitively() {
  let outcome = chainScenario()
  #expect(outcome.lowerNeverLowers)
  #expect(outcome.chainReachesTransitiveOwner)
  #expect(outcome.transitiveQuerySeesInteractive)
  #expect(outcome.firstHopEndDropsToWaiterClass)
  #expect(outcome.cleanup)
}

private struct EdgeOutcome: Equatable {
  var invalidEdgesRefused: [Bool] = []
  var replacementLeavesOldOwnerUnraised = false
  var replacementRaisesNewOwner = false
  var fullTableRefusesNewWaiter = false
  var reclassifyCarries = false
  var reclassifyRejectsNonQos = false
  var wrongChannelDoesNotEnd = false
  var rightChannelEnds = false
}

private func edgeScenario() -> EdgeOutcome {
  let storage = propagationStorage(2)
  defer { releasePropagationStorage(storage) }
  var graph = WaitPropagation(
    storage: storage.edges, waiterIndex: storage.waiterIndex, ownerIndex: storage.ownerIndex)
  var outcome = EdgeOutcome()

  // Self-waits, zero identities and non-QoS classes are not propagatable:
  // the graph carries QoS classes only, never idle or the deadline class
  // (deadline donation uses the synchronous-IPC scheduling context instead).
  outcome.invalidEdgesRefused = [
    graph.begin(.ipc, waiter: 5, owner: 5, waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal) == nil,
    graph.begin(.ipc, waiter: 0, owner: 5, waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal) == nil,
    graph.begin(.ipc, waiter: 5, owner: 0, waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal) == nil,
    graph.begin(.ipc, waiter: 5, owner: 6, waiterClass: SchedClass.idle, ownerClass: SchedClass.normal) == nil,
    graph.begin(.ipc, waiter: 5, owner: 6, waiterClass: SchedClass.deadline, ownerClass: SchedClass.normal) == nil,
    graph.begin(.ipc, waiter: 5, owner: 6, waiterClass: SchedClass.interactive, ownerClass: SchedClass.deadline) == nil,
  ]

  // One thread is in at most one wait at a time: beginning a new wait
  // replaces the previous edge instead of donating twice.
  _ = graph.begin(.mutex, waiter: 7, owner: 8, waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal)
  _ = graph.begin(.ipc, waiter: 7, owner: 9, waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal)
  outcome.replacementLeavesOldOwnerUnraised =
    graph.propagatedClass(for: 8, baseClass: SchedClass.normal) == SchedClass.normal
  outcome.replacementRaisesNewOwner =
    graph.propagatedClass(for: 9, baseClass: SchedClass.normal) == SchedClass.interactive

  // A full table refuses new waiters rather than dropping an existing edge.
  _ = graph.begin(.ipc, waiter: 11, owner: 12, waiterClass: SchedClass.initiated, ownerClass: SchedClass.normal)
  outcome.fullTableRefusesNewWaiter =
    graph.begin(.ipc, waiter: 13, owner: 14, waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal) == nil

  // Reclassification of a live waiter carries into the donation in both
  // directions: raising the waiter to interactive raises the owner, and
  // dropping the waiter below the owner's own class retires the donation
  // entirely, since a lower-priority waiter never lowers the owner.
  outcome.reclassifyCarries = graph.reclassify(waiter: 7, to: SchedClass.utility)
    && graph.propagatedClass(for: 9, baseClass: SchedClass.normal) == SchedClass.normal
    && graph.reclassify(waiter: 7, to: SchedClass.interactive)
    && graph.propagatedClass(for: 9, baseClass: SchedClass.normal) == SchedClass.interactive
  outcome.reclassifyRejectsNonQos = !graph.reclassify(waiter: 7, to: SchedClass.deadline)
  outcome.wrongChannelDoesNotEnd = !graph.end(.mutex, waiter: 7, owner: 9)
  outcome.rightChannelEnds = graph.end(.ipc, waiter: 7, owner: 9)
  return outcome
}

@Test func qosPropagationRejectsInvalidEdgesAndReclassifiesLiveWaits() {
  let outcome = edgeScenario()
  #expect(outcome.invalidEdgesRefused == [Bool](repeating: true, count: 6))
  #expect(outcome.replacementLeavesOldOwnerUnraised)
  #expect(outcome.replacementRaisesNewOwner)
  #expect(outcome.fullTableRefusesNewWaiter)
  #expect(outcome.reclassifyCarries)
  #expect(outcome.reclassifyRejectsNonQos)
  #expect(outcome.wrongChannelDoesNotEnd)
  #expect(outcome.rightChannelEnds)
}

private func offer(
  online: Bool = true, features: UInt64 = 0b1111, capacity: UInt32 = 1000,
  energy: UInt32 = 100, load: UInt32 = 0, efficiency: Bool = false, idle: Bool = false,
  thermalHeadroom: Bool = true, runningSiblingJob: UInt64 = 0, isolatedSiblings: Bool = false
) -> CpuOffer {
  CpuOffer(
    online: online, features: features, capacity: capacity, energy: energy, load: load,
    efficiency: efficiency, idle: idle, thermalHeadroom: thermalHeadroom,
    runningSiblingJob: runningSiblingJob, isolatedSiblings: isolatedSiblings)
}

@Test func placementConfinesBackgroundAndUtilityToEfficiencyCores() {
  let performance = offer(efficiency: false)
  let efficiency = offer(efficiency: true)

  // Section 12.6.2: on systems that have efficiency cores, Background runs
  // only on them.
  #expect(!cpuEligible(performance, 0, 1, SchedClass.background, 1, true))
  #expect(cpuEligible(efficiency, 0, 1, SchedClass.background, 1, true))
  // Without efficiency cores in the system, background placement is not
  // restricted away from the performance-only machine.
  #expect(cpuEligible(performance, 0, 1, SchedClass.background, 1, false))

  // Utility uses performance cores only when those are idle and thermal
  // headroom exists.
  let busyPerformance = offer(efficiency: false, idle: false, thermalHeadroom: true)
  let hotIdlePerformance = offer(efficiency: false, idle: true, thermalHeadroom: false)
  let coolIdlePerformance = offer(efficiency: false, idle: true, thermalHeadroom: true)
  #expect(!cpuEligible(busyPerformance, 0, 1, SchedClass.utility, 1, true))
  #expect(!cpuEligible(hotIdlePerformance, 0, 1, SchedClass.utility, 1, true))
  #expect(cpuEligible(coolIdlePerformance, 0, 1, SchedClass.utility, 1, true))

  // Interactive, initiated, normal and deadline work is never confined away
  // from performance cores by these rules.
  for qos in [SchedClass.interactive, SchedClass.initiated, SchedClass.normal, SchedClass.deadline] {
    #expect(cpuEligible(busyPerformance, 0, 1, qos, 1, true))
  }
}

@Test func placementRequiresEveryIsaFeatureAndIsolatesVulnerableSiblings() {
  // Section 12.6.3: a thread runs only on CPUs that have every ISA feature
  // its process's images were built for.
  let partial = offer(features: 0b0111)
  #expect(!cpuEligible(partial, 0b1000, 1, SchedClass.normal, 1, false))
  #expect(cpuEligible(partial, 0b0100, 1, SchedClass.normal, 1, false))

  // On vulnerable SMT cores a non-idle sibling must share the job
  // (the section 25.8 sibling rule as a placement input); the same job and a
  // genuinely idle sibling remain placeable.
  let foreignSibling = offer(runningSiblingJob: 99, isolatedSiblings: true)
  let sameJobSibling = offer(runningSiblingJob: 7, isolatedSiblings: true)
  let idleSibling = offer(runningSiblingJob: 0, isolatedSiblings: true)
  #expect(!cpuEligible(foreignSibling, 0, 7, SchedClass.normal, 1, false))
  #expect(cpuEligible(sameJobSibling, 0, 7, SchedClass.normal, 1, false))
  #expect(cpuEligible(idleSibling, 0, 7, SchedClass.normal, 1, false))
  let unisolated = offer(runningSiblingJob: 99, isolatedSiblings: false)
  #expect(cpuEligible(unisolated, 0, 7, SchedClass.normal, 1, false))

  // Offline CPUs and demands beyond capacity are never eligible.
  #expect(!cpuEligible(offer(online: false), 0, 1, SchedClass.normal, 1, false))
  #expect(!cpuEligible(offer(capacity: 100), 0, 1, SchedClass.normal, 101, false))
  #expect(cpuEligible(offer(capacity: 100), 0, 1, SchedClass.normal, 100, false))
}

@Test func wakeSelectionPrefersDemandMeetingLowestEnergyAndRejectsInvalidRequests() {
  var cpus = [
    offer(features: 0b1111, capacity: 500, energy: 300, load: 10),  // cannot meet demand
    offer(features: 0b1111, capacity: 1000, energy: 200, load: 10),  // meets, cheaper
    offer(features: 0b1111, capacity: 1000, energy: 400, load: 10),  // meets, costlier
  ]
  let chosen = cpus.withUnsafeBufferPointer { buffer in
    selectWakeCPU(buffer, required: 0, job: 1, qos: SchedClass.interactive, demand: 800, haveEfficiency: false)
  }
  #expect(chosen == 1)

  // When nothing meets demand the greatest-capacity CPU is the fallback.
  cpus[1] = offer(features: 0b1111, capacity: 600, energy: 200, load: 10)
  cpus[2] = offer(features: 0b1111, capacity: 550, energy: 400, load: 10)
  let fallback = cpus.withUnsafeBufferPointer { buffer in
    selectWakeCPU(buffer, required: 0, job: 1, qos: SchedClass.interactive, demand: 800, haveEfficiency: false)
  }
  #expect(fallback == 1)

  // No valid job or class ever selects.
  let invalid = cpus.withUnsafeBufferPointer { buffer in
    (
      selectWakeCPU(buffer, required: 0, job: 0, qos: SchedClass.normal, demand: 1, haveEfficiency: false),
      selectWakeCPU(buffer, required: 0, job: 1, qos: SchedClass.idle, demand: 1, haveEfficiency: false)
    )
  }
  #expect(invalid.0 == nil)
  #expect(invalid.1 == nil)
}

@Test func operatingPointSelectionRespectsThermalCeilings() {
  let base = offer(features: 0b1111, capacity: 1000, energy: 100)
  let points = [
    OperatingPoint(offer: base, hz: 2_000_000_000, ceilingHz: 1_000_000_000),  // above ceiling
    OperatingPoint(offer: base, hz: 800_000_000, ceilingHz: 1_000_000_000),  // permitted
  ]
  let chosen = points.withUnsafeBufferPointer { buffer in
    selectOperatingPoint(
      buffer, required: 0, job: 1, qos: SchedClass.normal, demand: 1, haveEfficiency: false)
  }
  // Section 12.7.1: frequency is capped by thermal policy, so the point above
  // the ceiling is never selected even though it is faster.
  #expect(chosen == 1)
  let invalid = points.withUnsafeBufferPointer { buffer in
    selectOperatingPoint(
      buffer, required: 0, job: 0, qos: SchedClass.normal, demand: 1, haveEfficiency: false)
  }
  #expect(invalid == nil)
}

private func intervalStorage(
  _ count: Int
) -> UnsafeMutableBufferPointer<UInt64> {
  let storage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: count)
  storage.initialize(repeating: 0)
  return storage
}

private func isNilInterval(_ interval: consuming WorkInterval?) -> Bool {
  switch interval {
  case .none: return true
  case .some: return false
  }
}

@Test func workIntervalRejectsInvalidConstruction() {
  let probeMembers = intervalStorage(4)
  defer {
    probeMembers.deinitialize()
    probeMembers.deallocate()
  }
  let empty = intervalStorage(0)
  defer { empty.deallocate() }
  let zeroOwner = isNilInterval(WorkInterval(owner: 0, referenceCapacity: 100, members: probeMembers))
  let zeroCapacity = isNilInterval(WorkInterval(owner: 1, referenceCapacity: 0, members: probeMembers))
  let noStorage = isNilInterval(WorkInterval(owner: 1, referenceCapacity: 100, members: empty))
  #expect(zeroOwner)
  #expect(zeroCapacity)
  #expect(noStorage)
}

private struct OwnershipOutcome: Equatable {
  var membership: [Bool] = []
  var intervalControl: [Bool] = []
  var charges: [Bool] = []
  var completions: [Bool] = []
  var leaves: [Bool] = []
  var staleChargeRefused = false
  var finalCompletion = false
}

private func ownershipScenario() -> OwnershipOutcome {
  let members = intervalStorage(2)
  defer {
    members.deinitialize()
    members.deallocate()
  }
  var outcome = OwnershipOutcome()
  guard var interval = WorkInterval(owner: 1, referenceCapacity: 100, members: members) else {
    return outcome
  }

  // Section 12.4: the owner declares the intervals; membership and interval
  // control are owner-only operations.
  outcome.membership = [
    interval.join(2, by: 1),
    !interval.join(2, by: 1),  // duplicate membership
    !interval.join(3, by: 99),  // not the owner
    interval.join(3, by: 1),
    !interval.join(4, by: 1),  // membership capacity is fixed
  ]

  // A deadline after its start, in order, for a not-active interval.
  outcome.intervalControl.append(interval.begin(by: 99, start: 1000, deadline: 2000) == nil)
  outcome.intervalControl.append(interval.begin(by: 1, start: 1000, deadline: 1000) == nil)
  let first = interval.begin(by: 1, start: 1000, deadline: 2000)
  outcome.intervalControl.append(first == 1)
  outcome.intervalControl.append(interval.begin(by: 1, start: 1500, deadline: 2500) == nil)

  // Charges bind exactly one live epoch, one member and the interval window.
  outcome.charges = [
    !interval.charge(2, epoch: 0, from: 1000, to: 1100, capacity: 100),
    !interval.charge(99, epoch: 1, from: 1000, to: 1100, capacity: 100),
    !interval.charge(2, epoch: 1, from: 999, to: 1100, capacity: 100),
    !interval.charge(2, epoch: 1, from: 1000, to: 1100, capacity: 0),
    interval.charge(2, epoch: 1, from: 1000, to: 1100, capacity: 100),
  ]

  // Completion is owner-only and epoch-bound; a stale epoch cannot complete.
  outcome.completions = [
    !interval.complete(by: 99, epoch: 1, now: 1100),
    !interval.complete(by: 1, epoch: 2, now: 1100),
    interval.complete(by: 1, epoch: 1, now: 1100),
  ]

  // Leaving drops membership: later charges for that thread are refused.
  outcome.leaves = [interval.leave(3), !interval.leave(3)]
  outcome.intervalControl.append(interval.begin(by: 1, start: 2000, deadline: 3000) == 2)
  outcome.staleChargeRefused = !interval.charge(3, epoch: 2, from: 2000, to: 2100, capacity: 100)
  outcome.finalCompletion = interval.complete(by: 1, epoch: 2, now: 2100)
  return outcome
}

@Test func workIntervalOwnershipMembershipAndEpochsAreExact() {
  let outcome = ownershipScenario()
  #expect(outcome.membership == [Bool](repeating: true, count: 5))
  #expect(outcome.intervalControl == [Bool](repeating: true, count: 5))
  #expect(outcome.charges == [Bool](repeating: true, count: 5))
  #expect(outcome.completions == [Bool](repeating: true, count: 3))
  #expect(outcome.leaves == [Bool](repeating: true, count: 2))
  #expect(outcome.staleChargeRefused)
  #expect(outcome.finalCompletion)
}

private struct BoostOutcome: Equatable {
  var noBoostBeforeHistory = false
  var ampleWindowDoesNotBoost = false
  var marginalWindowDoesNotBoost = false
  var exactRiskBoosts = false
  var tighterWindowBoosts = false
  var pastDeadlineStillBoosts = false
  var chargedEstimateRetiresBoost = false
  var fasterCpuChargesProportionally = false
  var nonMemberDemandIsZero = false
}

private func boostScenario() -> BoostOutcome {
  let members = intervalStorage(2)
  defer {
    members.deinitialize()
    members.deallocate()
  }
  var outcome = BoostOutcome()
  guard var interval = WorkInterval(owner: 1, referenceCapacity: 100, members: members) else {
    return outcome
  }
  guard interval.join(2, by: 1), interval.begin(by: 1, start: 1000, deadline: 2000) == 1 else {
    return outcome
  }

  // Before any completion history exists there is no estimate and no boost.
  outcome.noBoostBeforeHistory = !interval.boostNeeded(2, now: 1999)
  guard interval.charge(2, epoch: 1, from: 1000, to: 1100, capacity: 100),
    interval.complete(by: 1, epoch: 1, now: 1100),
    interval.begin(by: 1, start: 2000, deadline: 3000) == 2
  else { return outcome }

  // The estimate is now 100 reference units. A fresh 1000-unit window with
  // nothing charged is not at risk; the same estimate inside a window too
  // small for it must boost the group (section 12.4).
  outcome.ampleWindowDoesNotBoost = !interval.boostNeeded(2, now: 2000)
  outcome.marginalWindowDoesNotBoost = !interval.boostNeeded(2, now: 2850)
  // Exactly at risk: 100 units of estimated work left in a 100-unit window.
  outcome.exactRiskBoosts = interval.boostNeeded(2, now: 2900)
  outcome.tighterWindowBoosts = interval.boostNeeded(2, now: 2901)
  // Once the window has passed without completion the boost must not stop:
  // stranding a missed frame in a low class cannot help it finish.
  outcome.pastDeadlineStillBoosts = interval.boostNeeded(2, now: 3100)

  // Charging the full estimate retires the boost even past the deadline.
  guard interval.charge(2, epoch: 2, from: 2000, to: 2100, capacity: 100) else { return outcome }
  outcome.chargedEstimateRetiresBoost = !interval.boostNeeded(2, now: 3100)

  // Charging on a CPU faster than the reference charges proportionally more
  // reference units, keeping the estimate comparable across heterogeneous
  // cores (section 12.6 capacities).
  guard interval.complete(by: 1, epoch: 2, now: 2100),
    interval.begin(by: 1, start: 3000, deadline: 4000) == 3,
    interval.charge(2, epoch: 3, from: 3000, to: 3050, capacity: 200)
  else { return outcome }
  // 50 ticks at twice the reference capacity are the whole 100-unit estimate.
  outcome.fasterCpuChargesProportionally = !interval.boostNeeded(2, now: 4100)
    && interval.complete(by: 1, epoch: 3, now: 3050)

  // Demand is zero for non-members and inactive intervals.
  outcome.nonMemberDemandIsZero = interval.demand(99, now: 3050) == 0
    && interval.frequencyDemandPpb(99, now: 3050) == 0
  return outcome
}

@Test func workIntervalHistoryDrivesBoostOnlyWhenTheDeadlineIsAtRisk() {
  let outcome = boostScenario()
  #expect(outcome.noBoostBeforeHistory)
  #expect(outcome.ampleWindowDoesNotBoost)
  #expect(outcome.marginalWindowDoesNotBoost)
  #expect(outcome.exactRiskBoosts)
  #expect(outcome.tighterWindowBoosts)
  #expect(outcome.pastDeadlineStillBoosts)
  #expect(outcome.chargedEstimateRetiresBoost)
  #expect(outcome.fasterCpuChargesProportionally)
  #expect(outcome.nonMemberDemandIsZero)
}
