import TarwinPower
import Testing

// §34.1 power suite: wake locks/sources and thermal policy mechanism pins.
// The 10,000-cycle suspend/resume requirement remains physical lab evidence;
// these host tests do not become that evidence.

private func withWakeLocks<Result>(
  _ capacity: Int, _ body: (inout WakeLocks) -> Result
) -> Result {
  var slots = [WakeLockSlot](repeating: WakeLockSlot(), count: capacity)
  var bucketCount = 1
  while bucketCount < capacity { bucketCount <<= 1 }
  var buckets = [Int](repeating: -1, count: bucketCount)
  return slots.withUnsafeMutableBufferPointer { slotBuffer in
    buckets.withUnsafeMutableBufferPointer { bucketBuffer in
      var locks = WakeLocks(slots: slotBuffer, deviceBuckets: bucketBuffer)!
      return body(&locks)
    }
  }
}

private func withWakeSources<Result>(
  _ capacity: Int, _ body: (inout WakeSourceRegistry) -> Result
) -> Result {
  var slots = [WakeSourceSlot](repeating: WakeSourceSlot(), count: capacity)
  var bucketCount = 1
  while bucketCount < capacity { bucketCount <<= 1 }
  var buckets = [Int](repeating: -1, count: bucketCount)
  return slots.withUnsafeMutableBufferPointer { slotBuffer in
    buckets.withUnsafeMutableBufferPointer { bucketBuffer in
      var registry = WakeSourceRegistry(slots: slotBuffer, ownerBuckets: bucketBuffer)!
      return body(&registry)
    }
  }
}

@Test func thermalBandsUseExactThresholdsAndFailClosed() {
  let fair = ThermalZone(millidegrees: 40_000, fair: 40_000, serious: 70_000, critical: 90_000)
  #expect(thermalBand([fair]) == .fair)
  #expect(
    thermalBand([
      ThermalZone(millidegrees: 69_999, fair: 40_000, serious: 70_000, critical: 90_000)
    ]) == .fair)
  #expect(
    thermalBand([
      ThermalZone(millidegrees: 70_000, fair: 40_000, serious: 70_000, critical: 90_000)
    ]) == .serious)
  #expect(
    thermalBand([
      ThermalZone(millidegrees: 90_000, fair: 40_000, serious: 70_000, critical: 90_000)
    ]) == .critical)
  // Malformed board thresholds can never select a cooler policy.
  #expect(
    thermalBand([
      ThermalZone(millidegrees: 0, fair: 70_000, serious: 40_000, critical: 90_000)
    ]) == .critical)
  // The highest zone wins; skin input is neither ignored nor able to mask a
  // hotter internal sensor.
  #expect(
    thermalBand(
      [ThermalZone(millidegrees: 0, fair: 40_000, serious: 70_000, critical: 90_000)],
      skin: ThermalZone(millidegrees: 70_000, fair: 40_000, serious: 70_000, critical: 90_000))
      == .serious)
  #expect(
    thermalBand(
      [ThermalZone(millidegrees: 90_000, fair: 40_000, serious: 70_000, critical: 90_000)],
      skin: ThermalZone(millidegrees: 0, fair: 40_000, serious: 70_000, critical: 90_000))
      == .critical)
}

@Test func thermalGovernorProgramsExactCeilingAndThrottlesOnlyLowClasses() {
  let maybeLimits = ClusterThermalLimits(
    nominalHz: 4_000, fairHz: 3_000, seriousHz: 2_000, criticalHz: 1_000,
    windowNs: 100, utilityBackgroundNs: 10, userInitiatedNs: 20)
  #expect(maybeLimits != nil)
  guard let limits = maybeLimits else { return }
  #expect(
    ClusterThermalLimits(
      nominalHz: 1_000, fairHz: 2_000, seriousHz: 2_000, criticalHz: 1_000,
      windowNs: 100, utilityBackgroundNs: 10, userInitiatedNs: 20) == nil)
  #expect(
    ClusterThermalLimits(
      nominalHz: 4_000, fairHz: 3_000, seriousHz: 2_000, criticalHz: 1_000,
      windowNs: 100, utilityBackgroundNs: 101, userInitiatedNs: 20) == nil)
  #expect(
    ClusterThermalLimits(
      nominalHz: 4_000, fairHz: 3_000, seriousHz: 2_000, criticalHz: 1_000,
      windowNs: 100, utilityBackgroundNs: 10, userInitiatedNs: 101) == nil)

  var governor = ClusterGovernor(limits: limits, now: 0)
  let cool = [ThermalZone(millidegrees: 0, fair: 40_000, serious: 70_000, critical: 90_000)]
  var programmed: [UInt64] = []
  let nominalProgrammed = governor.refresh(zones: cool, skin: nil, handheld: false, fresh: true) {
    programmed.append($0)
    return true
  }
  #expect(nominalProgrammed)
  #expect(programmed == [4_000])
  #expect(governor.maximumHz == 4_000)

  // Missing required skin telemetry fails closed at the critical ceiling; if
  // programming itself fails the governor exposes no frequency and admits no slice.
  programmed.removeAll()
  let criticalProgrammed = governor.refresh(zones: cool, skin: nil, handheld: true, fresh: true) {
    programmed.append($0)
    return true
  }
  #expect(criticalProgrammed)
  #expect(programmed == [1_000])
  #expect(governor.band == ThermalBand.critical)
  #expect(governor.maximumHz == 1_000)
  let staleRefreshFailed = governor.refresh(zones: cool, skin: nil, handheld: false, fresh: false) { _ in false }
  let unprogrammedInteractive = governor.reserve(.interactive, now: 0, wanted: 10)
  #expect(!staleRefreshFailed)
  #expect(governor.maximumHz == 0)
  #expect(unprogrammedInteractive == 0)

  // Reprogram successfully. Critical thermal policy does not throttle
  // interactive/deadline work by QoS quota, but utility/background exhaust
  // their conservative reservation exactly and UserInitiated has its own cap.
  let criticalRefresh = governor.refresh(zones: cool, skin: nil, handheld: true, fresh: true) { _ in true }
  let interactiveSlice = governor.reserve(.interactive, now: 0, wanted: 50)
  let backgroundSlice = governor.reserve(.background, now: 0, wanted: 15)
  let utilitySlice = governor.reserve(.utility, now: 0, wanted: 15)
  let initiatedSlice = governor.reserve(.initiated, now: 0, wanted: 25)
  let standardSlice = governor.reserve(.standard, now: 0, wanted: 15)
  let deadlineSlice = governor.reserve(.deadline, now: 1, wanted: 200)
  #expect(criticalRefresh)
  #expect(interactiveSlice == 50)
  #expect(backgroundSlice == 10)
  #expect(utilitySlice == 0)
  #expect(initiatedSlice == 20)
  #expect(standardSlice == 15)
  #expect(deadlineSlice == 99)
}

@Test func wakeLocksRequireAuthorityAttributionAndFinalClose() {
  withWakeLocks(2) { locks in
    let unauthorized = locks.acquire(7, .system, false, kind: .cpu, deadline: 100)
    let first = locks.acquire(7, .system, true, kind: .cpu, deadline: 100)
    let second = locks.acquire(8, .device(4), true, kind: .network, deadline: nil)
    let beyondLimit = locks.acquire(9, .system, true, kind: .cpu, deadline: 100)
    #expect(unauthorized == 0)
    #expect(first == 1)
    #expect(second == 2)
    #expect(beyondLimit == 0)

    let systemHeld = locks.preventsSleep(.system)
    let deviceFourHeld = locks.preventsSleep(.device(4))
    let deviceFiveHeldBySystem = locks.preventsSleep(.device(5))
    let firstProcess = locks.holder(id: first)?.process
    let secondProcess = locks.holder(id: second)?.process
    #expect(systemHeld)
    #expect(deviceFourHeld)
    // A system-wide lock keeps every subsystem awake as part of the system.
    #expect(deviceFiveHeldBySystem)
    #expect(firstProcess == 7)
    #expect(secondProcess == 8)

    // This fixed table implements object final close, not handle ownership:
    // the object layer has already authenticated and counted references when
    // it calls release. Once the system lock closes, the device lock remains
    // exact to its own subsystem rather than becoming system-wide authority.
    let firstReleased = locks.release(first)
    let repeatRelease = locks.release(first)
    let systemHeldAfterClose = locks.preventsSleep(.system)
    let systemSleepPreventedAfterClose = locks.preventsSystemSleep()
    let deviceFourHeldAfterClose = locks.preventsSleep(.device(4))
    let deviceFiveHeldAfterClose = locks.preventsSleep(.device(5))
    #expect(firstReleased)
    #expect(!repeatRelease)
    #expect(!systemHeldAfterClose)
    #expect(!systemSleepPreventedAfterClose)
    #expect(deviceFourHeldAfterClose)
    #expect(!deviceFiveHeldAfterClose)
    let secondReleased = locks.release(second)
    let deviceFourHeldAfterFinalClose = locks.preventsSleep(.device(4))
    #expect(secondReleased)
    #expect(!deviceFourHeldAfterFinalClose)
  }
}

@Test func wakePatternMatchesOnlySignificantMaskedBytesInBounds() {
  let maybePattern = WakePattern(offset: 2, data: [0xaa, 0x00], mask: [0xf0, 0x00])
  #expect(maybePattern != nil)
  guard let pattern = maybePattern else { return }
  #expect(pattern.matches([0, 0, 0xa0, 0xff]))
  #expect(pattern.matches([0, 0, 0xaf, 0x00]))
  #expect(!pattern.matches([0, 0, 0xb0, 0xff]))
  #expect(!pattern.matches([0, 0, 0xa0]))
  #expect(WakePattern(offset: -1, data: [1], mask: [1]) == nil)
  // A zero mask is not a wake pattern: it would match every packet and turn
  // network noise into a wake source.
  #expect(WakePattern(offset: 0, data: [0], mask: [0]) == nil)
  #expect(WakePattern(offset: 0, data: [1], mask: []) == nil)
}

@Test func wakeSourcesRequireRegistrationEnabledStateAndExactPattern() {
  withWakeSources(2) { registry in
    let interrupt = registry.register(owner: 7, device: 3, kind: .interrupt, pattern: nil)
    let pattern = WakePattern(offset: 1, data: [0x42], mask: [0xff])
    let network = registry.register(owner: 8, device: 4, kind: .networkPattern, pattern: pattern)
    #expect(interrupt == 1)
    #expect(network == 2)
    let overLimit = registry.register(owner: 9, device: 5, kind: .timer, pattern: nil)
    #expect(overLimit == 0)

    let interruptEvent = registry.activate(id: interrupt)
    let interruptWithPacket = registry.activate(id: interrupt, packet: [0])
    let networkEvent = registry.activate(id: network, packet: [0, 0x42, 0])
    let wrongPacketEvent = registry.activate(id: network, packet: [0, 0x43, 0])
    let networkWithoutPacket = registry.activate(id: network)
    #expect(interruptEvent?.cause == .interrupt)
    #expect(interruptEvent?.owner == 7)
    #expect(interruptWithPacket == nil)
    #expect(networkEvent?.cause == .networkPattern)
    #expect(wrongPacketEvent == nil)
    #expect(networkWithoutPacket == nil)

    // Only the owning process may disable or unregister its source. Disabled
    // sources remain registered but produce no wake event.
    let disableWrongOwner = registry.setEnabled(owner: 7, id: network, enabled: false)
    let disableOwner = registry.setEnabled(owner: 8, id: network, enabled: false)
    let disabledEvent = registry.activate(id: network, packet: [0, 0x42])
    #expect(!disableWrongOwner)
    #expect(disableOwner)
    #expect(disabledEvent == nil)
    let unregisterWrongOwner = registry.unregister(owner: 7, id: network)
    let unregisterOwner = registry.unregister(owner: 8, id: network)
    let unregisteredEvent = registry.activate(id: network, packet: [0, 0x42])
    #expect(!unregisterWrongOwner)
    #expect(unregisterOwner)
    #expect(unregisteredEvent == nil)

    registry.dropProcess(7)
    let droppedInterruptEvent = registry.activate(id: interrupt)
    #expect(droppedInterruptEvent == nil)
  }

  withWakeSources(1) { zeroOwnerRegistry in
    let zeroOwner = zeroOwnerRegistry.register(owner: 0, device: 1, kind: .timer, pattern: nil)
    #expect(zeroOwner == 0)
  }
}
