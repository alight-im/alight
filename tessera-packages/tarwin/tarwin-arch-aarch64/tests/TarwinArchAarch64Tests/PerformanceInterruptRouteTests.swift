import Testing

@testable import TarwinArchAarch64

/// A PMU model for shared-line routing tests. It implements exact ownership
/// registers and architectural set/clear behavior so the test observes the
/// bits consumed and restarted rather than the route's implementation detail.
private struct RouteCounterMachine: ArmPerformanceCounterMachine, ArmPerformanceCycleCounterMachine {
  var debugFeature0: UInt64 = UInt64(4) << 8
  var control: UInt64
  var support0: UInt64 = (UInt64(1) << ArmPMU.cpuCyclesEvent) | (UInt64(1) << 0x08)
  var support1: UInt64 = 1
  var userEnable: UInt64 = 0
  var counters: [UInt64]
  var eventTypes: [UInt64]
  var cycleCounter: UInt64 = 0
  var cycleCounterFilter: UInt64 = 0
  var counterEnable: UInt64 = 0
  var interruptEnable: UInt64 = 0
  var overflowStatus: UInt64 = 0
  var overflowReads = 0

  init(counterCount: UInt8 = 6) {
    control = UInt64(counterCount) << 11
    counters = [UInt64](repeating: 0, count: Int(counterCount))
    eventTypes = [UInt64](repeating: 0, count: Int(counterCount))
  }

  mutating func readDebugFeature0() -> UInt64 { debugFeature0 }
  mutating func readControl() -> UInt64 { control }
  mutating func writeControl(_ value: UInt64) {
    control = (control & (0x1f << 11))
      | (value & (ArmPMU.controlEnable | ArmPMU.controlLongCycleCounter | ArmPMU.controlLongEventCounters))
  }
  mutating func readCommonEventSupport0() -> UInt64 { support0 }
  mutating func readCommonEventSupport1() -> UInt64 { support1 }
  mutating func readUserEnable() -> UInt64 { userEnable }
  mutating func writeUserEnable(_ value: UInt64) { userEnable = value }
  mutating func readEventCounter(_ index: UInt8) -> UInt64 {
    index < counters.count ? counters[Int(index)] : 0
  }
  mutating func writeEventCounter(_ index: UInt8, _ value: UInt64) {
    guard index < counters.count else { return }
    counters[Int(index)] = control & ArmPMU.controlLongEventCounters != 0 ? value : value & ArmPMU.counterMask
  }
  mutating func readEventType(_ index: UInt8) -> UInt64 {
    index < eventTypes.count ? eventTypes[Int(index)] : 0
  }
  mutating func writeEventType(_ index: UInt8, _ value: UInt64) {
    guard index < eventTypes.count else { return }
    eventTypes[Int(index)] = value
  }
  mutating func readCounterEnable() -> UInt64 { counterEnable }
  mutating func writeCounterEnableSet(_ bits: UInt64) { counterEnable |= bits }
  mutating func writeCounterEnableClear(_ bits: UInt64) { counterEnable &= ~bits }
  mutating func readInterruptEnable() -> UInt64 { interruptEnable }
  mutating func writeInterruptEnableSet(_ bits: UInt64) { interruptEnable |= bits }
  mutating func writeInterruptEnableClear(_ bits: UInt64) { interruptEnable &= ~bits }
  mutating func readOverflowStatus() -> UInt64 {
    overflowReads += 1
    return overflowStatus
  }
  mutating func writeOverflowClear(_ bits: UInt64) { overflowStatus &= ~bits }
  mutating func readCycleCounter() -> UInt64 { cycleCounter }
  mutating func writeCycleCounter(_ value: UInt64) { cycleCounter = value }
  mutating func readCycleCounterFilter() -> UInt64 { cycleCounterFilter }
  mutating func writeCycleCounterFilter(_ value: UInt64) { cycleCounterFilter = value }
}

private func makeRoute(
  allocation: inout ArmGICPrivateInterruptAllocation
) throws -> ArmPerformanceCounterInterruptRoute {
  let space = try #require(ArmGICPrioritySpace(implementedBits: 5))
  let policy = try #require(armGICTarwinPseudoNMIPolicy(space: space))
  return try #require(ArmPerformanceCounterInterruptRoute(
    firmware: ArmFirmwareInterrupt(interruptID: 23, edgeTriggered: false, activeLow: false),
    redistributorTyper: ArmGICRedistributorTyper(rawValue: UInt64(2) << 27),
    prioritySpace: space,
    pseudoNMIPolicy: policy,
    allocation: &allocation))
}

@Test func sharedOverflowRouteServicesEveryOwnerFromOneMaskedSnapshot() throws {
  var allocation = ArmGICPrivateInterruptAllocation()
  let route = try makeRoute(allocation: &allocation)
  var interruptMachine = PrivateMachine()
  #expect(route.installMasked(interruptMachine: &interruptMachine, registerWritePolls: 16))
  #expect(route.publish(interruptMachine: &interruptMachine, registerWritePolls: 16))

  var machine = RouteCounterMachine()
  let watchdogCounter = try #require(ArmHardLockupCounter(
    debugFeature0: machine.debugFeature0,
    control: machine.control,
    commonEventSupport0: machine.support0))
  let hardLockup = try #require(ArmHardLockupSource(counter: watchdogCounter, period: 256))
  #expect(hardLockup.arm(&machine))

  let evidence = armDiscoverPerformanceCounterEvidence(machine: &machine)
  let event = try #require(ArmPerformanceCounterEvent(rawEvent: 0x08, scope: .system))
  let session = try #require(ArmPerformanceCounterSession(
    counterIndex: 0, event: event, mode: .sampling(period: 512), evidence: evidence))
  var router = ArmPerformanceCounterOverflowRouter()
  let sessionInstalled = router.install(session)
  #expect(sessionInstalled)
  let sessionArmed = router.arm(counterIndex: 0, machine: &machine)
  #expect(sessionArmed)

  machine.overflowStatus = watchdogCounter.bit | 1
  machine.overflowReads = 0
  let result = route.serviceShared(
    interruptID: 23,
    hardLockup: hardLockup,
    router: &router,
    performanceMachine: &machine,
    interruptMachine: &interruptMachine,
    registerWritePolls: 16)
  guard case .completed(let service) = result else {
    Issue.record("shared PMU overflow route refused exact ownership")
    return
  }
  #expect(machine.overflowReads == 1)
  #expect(service.pendingBits == watchdogCounter.bit | 1)
  #expect(service.watchdogClaim == .some(.heartbeat))
  #expect(service.counterSummary.restartedBits == 1)
  #expect(service.foreignOverflowBits == 0)
  #expect(machine.overflowStatus == 0)
  #expect(machine.counterEnable & (watchdogCounter.bit | 1) == watchdogCounter.bit | 1)
  #expect(interruptMachine.enabled[0] & (UInt32(1) << 23) != 0)
}

@Test func sharedOverflowRoutePreservesForeignBitsAndRefusesConflictingOwners() throws {
  var allocation = ArmGICPrivateInterruptAllocation()
  let route = try makeRoute(allocation: &allocation)
  var interruptMachine = PrivateMachine()
  var machine = RouteCounterMachine()

  let evidence = armDiscoverPerformanceCounterEvidence(machine: &machine)
  let event = try #require(ArmPerformanceCounterEvent(rawEvent: 0x08, scope: .system))
  let session = try #require(ArmPerformanceCounterSession(
    counterIndex: 0, event: event, mode: .sampling(period: 512), evidence: evidence))
  var router = ArmPerformanceCounterOverflowRouter()
  let sessionInstalled = router.install(session)
  #expect(sessionInstalled)
  let sessionArmed = router.arm(counterIndex: 0, machine: &machine)
  #expect(sessionArmed)

  machine.overflowStatus = 1 | 2 | (UInt64(1) << 31)
  let result = route.serviceShared(
    interruptID: 23,
    hardLockup: nil,
    router: &router,
    performanceMachine: &machine,
    interruptMachine: &interruptMachine,
    registerWritePolls: 16)
  guard case .foreignSource(let service) = result else {
    Issue.record("shared PMU overflow route did not fail closed on unowned-bit evidence")
    return
  }
  #expect(service.foreignOverflowBits == 2 | (UInt64(1) << 31))
  #expect(machine.overflowStatus == 2 | (UInt64(1) << 31))

  let watchdogCounter = try #require(ArmHardLockupCounter(
    debugFeature0: machine.debugFeature0,
    control: machine.control,
    commonEventSupport0: machine.support0))
  var conflictingRouter = ArmPerformanceCounterOverflowRouter()
  let conflicting = try #require(ArmPerformanceCounterSession(
    counterIndex: watchdogCounter.index,
    event: event,
    mode: .sampling(period: 512),
    evidence: evidence))
  let conflictingInstalled = conflictingRouter.install(conflicting)
  #expect(conflictingInstalled)
  let hardLockup = try #require(ArmHardLockupSource(counter: watchdogCounter, period: 256))
  let writeCountBefore = interruptMachine.writeCount
  let overflowBefore = machine.overflowStatus
  #expect(route.serviceShared(
    interruptID: 23,
    hardLockup: hardLockup,
    router: &conflictingRouter,
    performanceMachine: &machine,
    interruptMachine: &interruptMachine,
    registerWritePolls: 16) == .ownershipConflict)
  #expect(interruptMachine.writeCount == writeCountBefore)
  #expect(machine.overflowStatus == overflowBefore)
}

@Test func sharedOverflowRouteRejectsForeignInterruptAndReportsCompletionFailure() throws {
  var allocation = ArmGICPrivateInterruptAllocation()
  let route = try makeRoute(allocation: &allocation)
  var interruptMachine = PrivateMachine()
  var machine = RouteCounterMachine()
  var router = ArmPerformanceCounterOverflowRouter()

  let writeCountBefore = interruptMachine.writeCount
  #expect(route.serviceShared(
    interruptID: 24,
    hardLockup: nil,
    router: &router,
    performanceMachine: &machine,
    interruptMachine: &interruptMachine,
    registerWritePolls: 16) == .foreignInterrupt)
  #expect(interruptMachine.writeCount == writeCountBefore)

  // A mask write can only be proved failed when delivery was enabled: masking
  // an already-masked line is exact success, not missing ownership evidence.
  interruptMachine.enabled[0] |= UInt32(1) << 23
  interruptMachine.dropsWrites = true
  #expect(route.serviceShared(
    interruptID: 23,
    hardLockup: nil,
    router: &router,
    performanceMachine: &machine,
    interruptMachine: &interruptMachine,
    registerWritePolls: 16) == .maskFailed)

  interruptMachine.enabled[0] &= ~(UInt32(1) << 23)
  interruptMachine.dropsWrites = false
  #expect(route.installMasked(interruptMachine: &interruptMachine, registerWritePolls: 16))
  machine.overflowStatus = 0
  interruptMachine.dropWritesAfterCount = interruptMachine.writeCount + 1
  interruptMachine.enabled[0] |= UInt32(1) << 23
  let result = route.serviceShared(
    interruptID: 23,
    hardLockup: nil,
    router: &router,
    performanceMachine: &machine,
    interruptMachine: &interruptMachine,
    registerWritePolls: 16)
  guard case .completionFailed(let service) = result else {
    Issue.record("a failed redistributor completion was hidden")
    return
  }
  #expect(service.pendingBits == 0)
}

@Test func sharedOverflowRouteAttributesArchitectedCycleCounterBit31() throws {
  var allocation = ArmGICPrivateInterruptAllocation()
  let route = try makeRoute(allocation: &allocation)
  var interruptMachine = PrivateMachine()
  #expect(route.installMasked(interruptMachine: &interruptMachine, registerWritePolls: 16))
  #expect(route.publish(interruptMachine: &interruptMachine, registerWritePolls: 16))

  var machine = RouteCounterMachine()
  let evidence = armDiscoverPerformanceCounterEvidence(machine: &machine)
  let cycle = try #require(ArmPerformanceCycleCounterSession(
    scope: .system, mode: .sampling(period: 256), evidence: evidence))
  var router = ArmPerformanceCounterOverflowRouter()
  let cycleInstalled = router.installCycleCounter(cycle)
  #expect(cycleInstalled)
  let cycleArmed = router.armCycleCounter(machine: &machine)
  #expect(cycleArmed)

  machine.overflowStatus = ArmPMU.cycleCounterBit
  machine.overflowReads = 0
  let result = route.serviceSharedWithCycleCounter(
    interruptID: 23,
    hardLockup: nil,
    router: &router,
    performanceMachine: &machine,
    interruptMachine: &interruptMachine,
    registerWritePolls: 16)
  guard case .completed(let service) = result else {
    Issue.record("shared PMU overflow route refused exact cycle-counter ownership")
    return
  }
  #expect(machine.overflowReads == 1)
  #expect(service.pendingBits == ArmPMU.cycleCounterBit)
  #expect(service.counterSummary.restartedBits == ArmPMU.cycleCounterBit)
  #expect(service.counterSummary.unownedOverflowBits == 0)
  #expect(service.foreignOverflowBits == 0)
  #expect(machine.overflowStatus == 0)
  #expect(interruptMachine.enabled[0] & (UInt32(1) << 23) != 0)

  machine.overflowStatus = ArmPMU.cycleCounterBit
  let stoppedCycle = router.stopCycleCounter(machine: &machine)
  #expect(stoppedCycle != nil)
  guard case .removed = router.removeStoppedCycleCounter() else {
    Issue.record("stopped cycle owner remained registered")
    return
  }
  let foreign = route.serviceSharedWithCycleCounter(
    interruptID: 23,
    hardLockup: nil,
    router: &router,
    performanceMachine: &machine,
    interruptMachine: &interruptMachine,
    registerWritePolls: 16)
  guard case .foreignSource(let unowned) = foreign else {
    Issue.record("an unowned cycle-counter overflow was silently consumed")
    return
  }
  #expect(unowned.foreignOverflowBits == ArmPMU.cycleCounterBit)
  #expect(machine.overflowStatus & ArmPMU.cycleCounterBit != 0)
}
