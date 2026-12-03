import TarwinPower
import TarwinTime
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
  let deviceBuckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: bucketCount)
  deviceBuckets.initialize(repeating: -1)
  defer { deviceBuckets.deallocate() }
  return slots.withUnsafeMutableBufferPointer { slotBuffer in
    buckets.withUnsafeMutableBufferPointer { bucketBuffer in
      var registry = WakeSourceRegistry(
        slots: slotBuffer, ownerBuckets: bucketBuffer, deviceBuckets: deviceBuckets)!
      return body(&registry)
    }
  }
}

/// Pin the plane, alarm and gate storage exactly as kernel composition does.
/// The arrays are host test backing; validation and the power transition under
/// test are fixed-storage operations.
private func withSystemSleepHarness<Result>(
  nodes: Int, dependencies: [PowerEdge], gate: UnsafePointer<WakeGate>,
  connectedStandbySupported: Bool = false,
  _ body: (inout SystemSleep, inout WakeAlarms) -> Result
) -> Result {
  let edgeCopy = dependencies
  var scratch = [Int](
    repeating: 0, count: suspendScratchCount(nodes: nodes, edges: dependencies.count)!)
  var order = [Int](repeating: 0, count: nodes)
  var alarmSlots = [WakeAlarmSlot](repeating: WakeAlarmSlot(), count: 2)
  return edgeCopy.withUnsafeBufferPointer { edgeBuffer in
    scratch.withUnsafeMutableBufferPointer { scratchBuffer in
      order.withUnsafeMutableBufferPointer { orderBuffer in
        alarmSlots.withUnsafeMutableBufferPointer { alarmBuffer in
          guard var controller = SystemSleep(
            nodes: nodes, dependencies: edgeBuffer, scratch: scratchBuffer,
            order: orderBuffer, gate: gate,
            connectedStandbySupported: connectedStandbySupported),
            var alarms = WakeAlarms(slots: alarmBuffer)
          else { fatalError("conformance power plane must validate") }
          return body(&controller, &alarms)
        }
      }
    }
  }
}

private func withShutdownHarness<Result>(
  nodes: Int, dependencies: [PowerEdge],
  _ body: (inout SystemShutdown) -> Result
) -> Result {
  let edgeCopy = dependencies
  var scratch = [Int](
    repeating: 0, count: suspendScratchCount(nodes: nodes, edges: dependencies.count)!)
  var order = [Int](repeating: 0, count: nodes)
  return edgeCopy.withUnsafeBufferPointer { edgeBuffer in
    scratch.withUnsafeMutableBufferPointer { scratchBuffer in
      order.withUnsafeMutableBufferPointer { orderBuffer in
        guard var controller = SystemShutdown(
          nodes: nodes, dependencies: edgeBuffer, scratch: scratchBuffer,
          order: orderBuffer)
        else { fatalError("conformance shutdown plane must validate") }
        return body(&controller)
      }
    }
  }
}

private func withThermalZones<Result>(
  _ capacity: Int, _ body: (inout ThermalZones) -> Result
) -> Result {
  var slots = [ThermalZoneSlot](repeating: ThermalZoneSlot(), count: capacity)
  var bucketCount = 1
  while bucketCount < capacity { bucketCount <<= 1 }
  var buckets = [Int](repeating: -1, count: bucketCount)
  return slots.withUnsafeMutableBufferPointer { slotBuffer in
    buckets.withUnsafeMutableBufferPointer { bucketBuffer in
      var zones = ThermalZones(slots: slotBuffer, ownerBuckets: bucketBuffer)!
      return body(&zones)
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

  // An evaluation crossing the governor input boundary carries its validity
  // with it. A composed incomplete evaluation cannot launder missing input
  // into a cool band merely because its band field says Nominal.
  programmed.removeAll()
  let inconsistent = ThermalZoneEvaluation(
    band: .nominal, zoneCount: 1, skinZoneCount: 0, staleCount: 0, complete: false)
  let incompleteProgrammed = governor.refresh(evaluation: inconsistent) {
    programmed.append($0)
    return true
  }
  #expect(incompleteProgrammed)
  #expect(programmed == [1_000])
  #expect(governor.band == .critical)
  #expect(governor.maximumHz == 1_000)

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

@Test func thermalEscalationCountsUncappedUseAgainstLaterClassCaps() {
  guard let limits = ClusterThermalLimits(
    nominalHz: 4_000, fairHz: 3_000, seriousHz: 2_000, criticalHz: 1_000,
    windowNs: 100, utilityBackgroundNs: 10, userInitiatedNs: 20)
  else {
    Issue.record("thermal conformance limits were rejected")
    return
  }
  func zone(_ millidegrees: Int) -> ThermalZone {
    ThermalZone(millidegrees: millidegrees, fair: 40_000, serious: 70_000, critical: 90_000)
  }
  var governor = ClusterGovernor(limits: limits, now: 0)
  let nominalReady = governor.refresh(zones: [zone(0)], skin: nil, handheld: false, fresh: true) {
    $0 == 4_000
  }
  let earlyBackground = governor.reserve(.background, now: 0, wanted: 15)
  let earlyInitiated = governor.reserve(.initiated, now: 0, wanted: 25)
  let seriousReady = governor.refresh(zones: [zone(70_000)], skin: nil, handheld: false, fresh: true) {
    $0 == 2_000
  }
  let escalatedUtility = governor.reserve(.utility, now: 1, wanted: 1)
  let seriousInitiated = governor.reserve(.initiated, now: 1, wanted: 5)
  let criticalReady = governor.refresh(zones: [zone(90_000)], skin: nil, handheld: false, fresh: true) {
    $0 == 1_000
  }
  let escalatedInitiated = governor.reserve(.initiated, now: 2, wanted: 1)
  let protectedInteractive = governor.reserve(.interactive, now: 2, wanted: 1)

  #expect(nominalReady)
  #expect(earlyBackground == 15)
  #expect(earlyInitiated == 25)
  #expect(seriousReady)
  // Fifteen CPU-ns already exceeded the ten CPU-ns low-class allowance before
  // Serious began. The excess becomes zero remaining allowance, never an
  // unsigned trap or a fresh budget.
  #expect(escalatedUtility == 0)
  #expect(seriousInitiated == 5)
  #expect(criticalReady)
  #expect(escalatedInitiated == 0)
  #expect(protectedInteractive == 1)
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

@Test func armedWakeSourceSurvivesSuspendProcessTeardownUntilDisarm() {
  let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
  gate.initialize(to: WakeGate())
  defer {
    gate.deinitialize(count: 1)
    gate.deallocate()
  }

  withWakeSources(2) { registry in
    let interrupt = registry.register(owner: 7, device: 3, kind: .interrupt, pattern: nil)
    #expect(interrupt != 0)
    var scratchStorage = [UInt64](repeating: 0, count: registry.count)
    scratchStorage.withUnsafeMutableBufferPointer { wakeScratch in
      withWakeLocks(0) { locks in
        withSystemSleepHarness(
          nodes: 1, dependencies: [], gate: UnsafePointer(gate)
        ) { controller, alarms in
          let admission = controller.admit(
            .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 0,
            expired: { _ in Issue.record("unexpected wake-lock expiry") })
          guard case .admitted(let token) = admission else {
            Issue.record("suspend-to-idle was not admitted")
            return
          }

          var platformArmed: [UInt64] = []
          var platformDisarmed: [UInt64] = []
          let result = controller.suspendWithPlatform(
            token,
            arm: { _, armedToken in
              registry.armForSleep(
                token: armedToken, scratch: wakeScratch,
                arm: { source, _ in
                  platformArmed.append(source.id)
                  return true
                },
                disarm: { source, _ in platformDisarmed.append(source.id) })
            },
            sleep: { _ in true },
            resume: { _ in true },
            disarmAndDrain: { drainedToken in
              registry.disarmForSleep(token: drainedToken) { source, _ in
                platformDisarmed.append(source.id)
                return true
              }
            },
            parkSecondaryCPUs: { _, _ in true },
            prepareMemorySelfRefresh: { true },
            parkBootCPU: { _, parkedToken, wakePlan in
              #expect(wakePlan == .none)
              // Teardown is mandatory even while the machine depends on this
              // source for wake. The registration must remain validatable
              // until the platform disarm completes after resume.
              registry.dropProcess(7)
              #expect(registry.activate(id: interrupt)?.cause == .interrupt)
              #expect(gate.pointee.signal(parkedToken, cause: .interrupt) {})
            },
            finishMemorySelfRefresh: {},
            resumeSecondaryCPUs: {})

          #expect(result == .finished(.wake(.interrupt)))
          #expect(platformArmed == [interrupt])
          #expect(platformDisarmed == [interrupt])
          // Successful disarm completes the deferred teardown; no stale source
          // can produce a later wake and the slot generation can safely recycle.
          #expect(registry.source(id: interrupt) == nil)
          #expect(registry.activate(id: interrupt) == nil)
        }
      }
    }
  }
}

@Test func connectedStandbyRequiresPeriodicWakeAndResumesInReverseDependencyOrder() {
  let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
  gate.initialize(to: WakeGate())
  defer {
    gate.deinitialize(count: 1)
    gate.deallocate()
  }

  withWakeLocks(0) { locks in
    withSystemSleepHarness(
      nodes: 3,
      dependencies: [
        PowerEdge(dependent: 0, provider: 1),
        PowerEdge(dependent: 1, provider: 2),
      ],
      gate: UnsafePointer(gate), connectedStandbySupported: true
    ) { controller, alarms in
      #expect(
        controller.admit(
          .connectedStandby, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 0,
          expired: { _ in Issue.record("unexpected wake-lock expiry") }) == .unsupported)

      let maintenance = alarms.schedulePeriodic(
        process: 11, port: 22, key: 33, deadline: 100, tolerance: 0, period: 100)
      #expect(maintenance != 0)
      let admission = controller.admit(
        .connectedStandby, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, maintenanceWake: maintenance,
        now: 0, expired: { _ in Issue.record("unexpected wake-lock expiry") })
      guard case .admitted(let token) = admission else {
        Issue.record("connected standby was not admitted with a live periodic maintenance wake")
        return
      }

      var armedModes: [SleepMode] = []
      var suspended: [Int] = []
      var resumed: [Int] = []
      let result = controller.suspend(
        token,
        arm: { mode, armedToken in
          armedModes.append(mode)
          #expect(armedToken == token)
          return true
        },
        sleep: { device in
          suspended.append(device)
          return true
        },
        park: { mode, parkedToken, wakePlan in
          #expect(mode == .connectedStandby)
          #expect(wakePlan == .atBoot(100))
          let armed = gate.pointee.armed(parkedToken)
          #expect(armed)
          let signaled = gate.pointee.signal(parkedToken, cause: .timer) {}
          #expect(signaled)
        },
        resume: { device in
          resumed.append(device)
          return true
        },
        disarmAndDrain: { drainedToken in
          #expect(drainedToken == token)
          return true
        })

      #expect(result == .finished(.wake(.timer)))
      #expect(armedModes == [.connectedStandby])
      // Dependents suspend before providers; providers resume before dependents.
      #expect(suspended == [0, 1, 2])
      #expect(resumed == [2, 1, 0])
    }
  }
}

@Test func suspendPlatformOrdersSecondaryMemoryAndBootCPUBeforeDeviceResume() {
  let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
  gate.initialize(to: WakeGate())
  defer {
    gate.deinitialize(count: 1)
    gate.deallocate()
  }

  withWakeLocks(0) { locks in
    withSystemSleepHarness(
      nodes: 2,
      dependencies: [PowerEdge(dependent: 0, provider: 1)],
      gate: UnsafePointer(gate)
    ) { controller, alarms in
      let admission = controller.admit(
        .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 0,
        expired: { _ in Issue.record("unexpected wake-lock expiry") })
      guard case .admitted(let token) = admission else {
        Issue.record("suspend-to-idle was not admitted")
        return
      }

      var trace: [String] = []
      let result = controller.suspendWithPlatform(
        token,
        arm: { _, _ in
          trace.append("arm")
          return true
        },
        sleep: { device in
          trace.append("down\(device)")
          return true
        },
        resume: { device in
          trace.append("up\(device)")
          return true
        },
        disarmAndDrain: { _ in
          trace.append("drain")
          return true
        },
        parkSecondaryCPUs: { _, _ in
          trace.append("secondary-down")
          return true
        },
        prepareMemorySelfRefresh: {
          trace.append("memory-prepare")
          return true
        },
        parkBootCPU: { _, armedToken, wakePlan in
          trace.append("boot-idle")
          #expect(wakePlan == .none)
          #expect(gate.pointee.signal(armedToken, cause: .timer) {})
        },
        finishMemorySelfRefresh: { trace.append("memory-finish") },
        resumeSecondaryCPUs: { trace.append("secondary-up") })

      #expect(result == .finished(.wake(.timer)))
      // Devices are low-power first and resume last. While they are down the
      // platform order is secondary CPUs, memory self-refresh, boot-CPU deep
      // idle, then the exact reverse before the provider/dependent chain.
      #expect(
        trace == [
          "arm", "down0", "down1", "secondary-down", "memory-prepare", "boot-idle",
          "memory-finish", "secondary-up", "up1", "up0", "drain",
        ])
    }
  }
}

@Test func suspendAdmissionHonorsWakeLocksAndExpiry() {
  let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
  gate.initialize(to: WakeGate())
  defer {
    gate.deinitialize(count: 1)
    gate.deallocate()
  }

  withWakeLocks(1) { locks in
    withSystemSleepHarness(nodes: 0, dependencies: [], gate: UnsafePointer(gate)) {
      controller, alarms in
      let lock = locks.acquire(42, .system, true, kind: .cpu, deadline: 10)
      #expect(lock != 0)
      #expect(
        controller.admit(
          .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 0,
          expired: { _ in Issue.record("wake lock expired too early") }) == .blocked)

      var expired: [WakeHolder] = []
      let admission = controller.admit(
        .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 10,
        expired: { expired.append($0) })
      guard case .admitted = admission else {
        Issue.record("an expired wake lock still blocked suspend-to-idle")
        return
      }
      #expect(
        expired == [
          WakeHolder(process: 42, id: lock, scope: .system, kind: .cpu, deadline: 10)
        ])
      #expect(locks.state(id: lock) == .expired)
    }
  }
}

@Test func overdueWakeTimerIsAWakeSourceAtSuspendAdmission() {
  let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
  gate.initialize(to: WakeGate())
  defer {
    gate.deinitialize(count: 1)
    gate.deallocate()
  }

  withWakeLocks(0) { locks in
    withSystemSleepHarness(nodes: 0, dependencies: [], gate: UnsafePointer(gate)) {
      controller, alarms in
      let wake = alarms.schedule(process: 9, port: 8, key: 7, deadline: 10, tolerance: 4)
      #expect(wake != 0)

      // Inside the post-deadline tolerance window the platform can still
      // program the window end as the low-power wake, so admission remains
      // possible. Finish that probe cycle before testing the overdue edge.
      let slackAdmission = controller.admit(
        .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 12,
        expired: { _ in Issue.record("unexpected wake-lock expiry") })
      guard case .admitted(let slackToken) = slackAdmission else {
        Issue.record("a wake timer inside its tolerance window blocked suspend-to-idle")
        return
      }
      #expect(
        controller.suspend(
          slackToken,
          arm: { _, _ in false },
          sleep: { _ in false },
          park: { _, _, _ in Issue.record("a failed arming probe unexpectedly parked") },
          resume: { _ in false },
          disarmAndDrain: { _ in true }) == .finished(.armingFailed))

      #expect(
        controller.admit(
          .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 14,
          expired: { _ in Issue.record("unexpected wake-lock expiry") }) == .blocked)
      #expect(alarms.takeDue(now: 14)?.id == wake)
      let drainedAdmission = controller.admit(
        .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 14,
        expired: { _ in Issue.record("unexpected wake-lock expiry") })
      guard case .admitted = drainedAdmission else {
        Issue.record("a drained wake timer still blocked suspend-to-idle")
        return
      }
    }
  }
}

@Test func ordinaryWakeMarkedTimerPlanIsPartOfSuspendAdmission() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  var timerSlots = [TimerSlot](repeating: TimerSlot(), count: 1)
  try timerSlots.withUnsafeMutableBufferPointer { storage in
    guard var timers = OneShotTimers(
      storage: storage, identity: 71, domain: .boot, wakesSystem: true)
    else {
      Issue.record("wake-capable timer queue rejected fixed storage")
      return
    }
    let start = try #require(clock.read(counter: 0))
    #expect(
      timers.arm(
        deadline: 100, at: start, tolerance: .strict, cookie: 55, wakeSource: true) != nil)
    let dueTime = try #require(clock.read(counter: 100))
    let duePlan = timers.nextWake(clock: clock, counter: 100, preparingSleep: true)
    #expect(duePlan == .atBoot(100))

    let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
    gate.initialize(to: WakeGate())
    defer {
      gate.deinitialize(count: 1)
      gate.deallocate()
    }
    withWakeLocks(0) { locks in
      withSystemSleepHarness(nodes: 0, dependencies: [], gate: UnsafePointer(gate)) {
        controller, alarms in
        // A wake-marked ordinary timer whose latest wake instant has arrived
        // is already a wake source. System sleep must drain it before entry,
        // exactly as for a Power.scheduleWake alarm.
        #expect(
          controller.admit(
            .suspendToIdle, locks: &locks, alarms: alarms, timerWake: duePlan, timerSleepAdmission: .admissible,
            now: dueTime.boot,
            expired: { _ in Issue.record("unexpected wake-lock expiry") }) == .blocked)
        #expect(timers.takeDue(at: dueTime) == 55)
        let drainedPlan = timers.nextWake(clock: clock, counter: 100, preparingSleep: true)
        #expect(drainedPlan == .none)
        #expect(
          timers.arm(
            deadline: 150, at: dueTime, tolerance: .strict, cookie: 56, wakeSource: true) != nil)
        let futurePlan = timers.nextWake(clock: clock, counter: 100, preparingSleep: true)
        #expect(futurePlan == .atBoot(150))
        guard case .admitted(let token) = controller.admit(
          .suspendToIdle, locks: &locks, alarms: alarms, timerWake: futurePlan, timerSleepAdmission: .admissible,
          now: dueTime.boot,
          expired: { _ in Issue.record("unexpected wake-lock expiry") })
        else {
          Issue.record("a drained ordinary wake timer still blocked suspend-to-idle")
          return
        }
        var programmed: TimerWakePlan?
        #expect(
          controller.suspend(
            token,
            arm: { _, _ in true },
            sleep: { _ in false },
            park: { _, _, wakePlan in programmed = wakePlan },
            resume: { _ in true },
            disarmAndDrain: { _ in true }) == .finished(.platformReturned))
        // The platform receives the exact ordinary-timer wake instant admission
        // validated, not a recomputed or independently supplied plan.
        #expect(programmed == .atBoot(150))
      }
    }
  }
}

@Test func monotonicWakeMarkedTimerRefusalIsPartOfSuspendAdmission() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  var timerSlots = [TimerSlot](repeating: TimerSlot(), count: 1)
  try timerSlots.withUnsafeMutableBufferPointer { storage in
    guard var timers = OneShotTimers(
      storage: storage, identity: 72, domain: .monotonic, wakesSystem: true)
    else {
      Issue.record("wake-capable monotonic timer queue rejected fixed storage")
      return
    }
    let start = try #require(clock.read(counter: 0))
    guard
      let key = timers.arm(
        deadline: 100, at: start, tolerance: .strict, cookie: 56, wakeSource: true)
    else {
      Issue.record("monotonic wake timer rejected arming")
      return
    }
    // A Monotonic wake source cannot be carried by the independent low-power
    // alarm because that clock stops for exactly the sleep interval. It is a
    // temporary inhibitor, not a programmable Boot wake instant.
    #expect(timers.nextWake(clock: clock, counter: 0, preparingSleep: true) == .none)
    #expect(timers.systemSleepAdmission == .refuseMonotonicWakeSource)

    let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
    gate.initialize(to: WakeGate())
    defer {
      gate.deinitialize(count: 1)
      gate.deallocate()
    }
    withWakeLocks(0) { locks in
      withSystemSleepHarness(nodes: 0, dependencies: [], gate: UnsafePointer(gate)) {
        controller, alarms in
        #expect(
          controller.admit(
            .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none,
            timerSleepAdmission: timers.systemSleepAdmission,
            now: start.boot,
            expired: { _ in Issue.record("unexpected wake-lock expiry") }) == .blocked)
        if !timers.setWakeSource(key, false) {
          Issue.record("monotonic wake timer rejected wake-source removal")
          return
        }
        #expect(timers.systemSleepAdmission == .admissible)
        guard case .admitted = controller.admit(
          .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none,
          timerSleepAdmission: timers.systemSleepAdmission,
          now: start.boot,
          expired: { _ in Issue.record("unexpected wake-lock expiry") })
        else {
          Issue.record("an unmarked monotonic timer still blocked suspend-to-idle")
          return
        }
      }
    }
  }
}

@Test func powerOffUsesDependencyOrderAndDeviceRefusalRollsBackBeforePlatform() {
  let dependencies = [
    PowerEdge(dependent: 0, provider: 1),
    PowerEdge(dependent: 1, provider: 2),
  ]

  withShutdownHarness(nodes: 3, dependencies: dependencies) { shutdown in
    var suspended: [Int] = []
    var platformCalls: [ShutdownKind] = []
    let result = shutdown.shutdown(
      .powerOff,
      sleep: { device in
        suspended.append(device)
        return true
      },
      platform: { kind in
        platformCalls.append(kind)
        return true
      },
      resume: { _ in
        Issue.record("successful power-off unexpectedly resumed a device")
        return false
      })
    #expect(result == .finished(.accepted(.powerOff)))
    #expect(suspended == [0, 1, 2])
    #expect(platformCalls == [.powerOff])
  }

  withShutdownHarness(nodes: 3, dependencies: dependencies) { shutdown in
    var trace: [String] = []
    var platformCalls = 0
    let result = shutdown.shutdown(
      .restart,
      sleep: { device in
        trace.append("down\(device)")
        return device != 1
      },
      platform: { _ in
        platformCalls += 1
        return true
      },
      resume: { device in
        trace.append("up\(device)")
        return true
      })
    #expect(result == .finished(.deviceRefused))
    #expect(trace == ["down0", "down1", "up0"])
    #expect(platformCalls == 0)
  }
}

@Test func energyAccountingChargesCpuFrequencyAndDriverReportsToProcess() {
  var accountSlots = [EnergyAccountSlot](repeating: EnergyAccountSlot(), count: 1)
  var cpuSlots = [EnergyCPUSlot](repeating: EnergyCPUSlot(), count: 1)
  var counterSlots = [EnergyCounterSlot](repeating: EnergyCounterSlot(), count: 1)
  accountSlots.withUnsafeMutableBufferPointer { accounts in
    cpuSlots.withUnsafeMutableBufferPointer { cpus in
      counterSlots.withUnsafeMutableBufferPointer { counters in
        guard var ledger = EnergyLedger(
          id: 1, accounts: accounts, cpus: cpus, counters: counters)
        else {
          Issue.record("energy ledger rejected fixed storage")
          return
        }
        guard let process = ledger.openProcess(at: 0) else {
          Issue.record("energy ledger rejected a process account")
          return
        }
        let started = ledger.switchCPU(0, at: 0, to: process, frequencyHz: 1_000_000_000) {
          _, _ in 1_000_000
        }
        #expect(started)
        // Zero hertz is the idle sentinel, not a frequency at which a process
        // can run; malformed dispatch evidence is rejected before accounting
        // state changes.
        #expect(!ledger.switchCPU(0, at: 0, to: process, frequencyHz: 0) { _, _ in nil })
        guard let gpu = ledger.bindCounter(at: 0, for: process, source: .gpu, baseline: 100)
        else {
          Issue.record("energy ledger rejected a per-context GPU counter")
          return
        }
        let reported = ledger.report(gpu, sequence: 1, cumulative: 150)
        #expect(reported)
        // Battery usage reporting enumerates open process accounts without
        // scanning capacity or closed history, and every row is settled at the
        // same Boot-time instant before the power service publishes it.
        var reportRows: [EnergyAccountReport] = []
        let scan = ledger.sampleActiveAccounts(at: 500_000_000) { reportRows.append($0) }
        #expect(scan.activeAccounts == 1)
        #expect(scan.sampledAccounts == 1)
        #expect(scan.unavailableAccounts == 0)
        #expect(reportRows.count == 1)
        #expect(reportRows.first?.processSlot == 0)
        #expect(reportRows.first?.usage.runtimeNs == 500_000_000)
        #expect(reportRows.first?.usage.cpu.microjoules == 500_000)
        #expect(reportRows.first?.usage.gpu == 50)
        let finished = ledger.finish(gpu, sequence: 2, cumulative: 175)
        #expect(finished)
        let idled = ledger.switchCPU(0, at: 1_000_000_000, to: nil, frequencyHz: 0) { _, _ in
          nil
        }
        #expect(idled)
        guard let usage = ledger.close(process) else {
          Issue.record("energy account did not close after CPU and driver activity ended")
          return
        }
        // One second at 1,000,000 microwatts is 1,000,000 microjoules;
        // the ordered cumulative GPU reports contribute exactly 75 more.
        #expect(usage.runtimeNs == 1_000_000_000)
        #expect(usage.cpu.microjoules == 1_000_000)
        #expect(usage.gpu == 75)
        #expect(usage.microjoules == 1_000_075)
      }
    }
  }
}

@Test func cpuEnergyModelSuppliesExactFrequencyPowerToAccounting() {
  guard let slow = CPUEnergyPoint(frequencyHz: 100, powerMicrowatts: 4),
    let fast = CPUEnergyPoint(frequencyHz: 200, powerMicrowatts: 12),
    let range = CPUEnergyRange(start: 0, count: 2)
  else {
    Issue.record("conformance energy model construction failed")
    return
  }
  let points = [slow, fast]
  let ranges = [range]
  points.withUnsafeBufferPointer { pointBuffer in
    ranges.withUnsafeBufferPointer { rangeBuffer in
      guard let models = CPUEnergyModelSet(points: pointBuffer, ranges: rangeBuffer) else {
        Issue.record("valid CPU energy model was rejected")
        return
      }
      var accountSlots = [EnergyAccountSlot](repeating: EnergyAccountSlot(), count: 1)
      var cpuSlots = [EnergyCPUSlot](repeating: EnergyCPUSlot(), count: 1)
      var counterSlots = [EnergyCounterSlot](repeating: EnergyCounterSlot(), count: 0)
      accountSlots.withUnsafeMutableBufferPointer { accounts in
        cpuSlots.withUnsafeMutableBufferPointer { cpus in
          counterSlots.withUnsafeMutableBufferPointer { counters in
            guard var ledger = EnergyLedger(
              id: 2, accounts: accounts, cpus: cpus, counters: counters),
              let process = ledger.openProcess(at: 0)
            else {
              Issue.record("energy ledger rejected fixed storage or a process")
              return
            }
            let started = ledger.switchCPU(
              0, at: 0, to: process, frequencyHz: 200, energyModels: models)
            // A frequency absent from the certified table is not interpolated
            // or charged at a neighbor's rate; its time is explicitly unmodelled.
            let unmodelled = ledger.switchCPU(
              0, at: 1_000_000_000, to: process, frequencyHz: 150, energyModels: models)
            let idled = ledger.switchCPU(
              0, at: 2_000_000_000, to: nil, frequencyHz: 0, energyModels: models)
            #expect(started)
            #expect(unmodelled)
            #expect(idled)
            guard let usage = ledger.close(process) else {
              Issue.record("energy account did not close after the CPU idled")
              return
            }
            #expect(usage.cpu.microjoules == 12)
            #expect(usage.unmodelledNs == 1_000_000_000)
          }
        }
      }
    }
  }
}

@Test func thermalZoneRegistryUsesProvenanceFreshnessAndHandheldSkin() {
  withThermalZones(4) { zones in
    let firmwarePlatform = zones.register(
      owner: 10, origin: .firmwareTable, role: .platform,
      fair: 40_000, serious: 70_000, critical: 90_000, staleAfter: 10)
    let sensorSkin = zones.register(
      owner: 20, origin: .sensorDriver, role: .skin,
      fair: 35_000, serious: 60_000, critical: 80_000, staleAfter: 10)
    #expect(firmwarePlatform != 0)
    #expect(sensorSkin != 0)
    #expect(zones.zone(id: firmwarePlatform)?.origin == .firmwareTable)
    #expect(zones.zone(id: sensorSkin)?.origin == .sensorDriver)

    let wrongOwnerRejected = zones.record(
      owner: 10, id: sensorSkin, millidegrees: 60_000, now: 100)
    #expect(!wrongOwnerRejected)
    let platformRecorded = zones.record(
      owner: 10, id: firmwarePlatform, millidegrees: 50_000, now: 100)
    let skinRecorded = zones.record(
      owner: 20, id: sensorSkin, millidegrees: 60_000, now: 100)
    #expect(platformRecorded)
    #expect(skinRecorded)

    // On handheld hardware the skin zone is part of policy even when docked;
    // its Serious threshold wins over the platform zone's Fair input.
    let handheld = zones.evaluate(now: 100, handheld: true)
    #expect(handheld.band == .serious)
    #expect(handheld.zoneCount == 2)
    #expect(handheld.skinZoneCount == 1)
    #expect(handheld.complete)

    // The same skin zone is not a constraint of non-handheld hardware, while
    // the firmware-table platform zone remains authoritative there.
    let desktop = zones.evaluate(now: 100, handheld: false)
    #expect(desktop.band == .fair)
    #expect(desktop.zoneCount == 1)
    #expect(desktop.skinZoneCount == 0)
    #expect(desktop.complete)

    // Boot-time freshness is enforced exactly: once every applicable sample is
    // older than its registered window, policy fails closed rather than using
    // stale sensor input.
    let stale = zones.evaluate(now: 111, handheld: true)
    #expect(stale.band == .critical)
    #expect(stale.staleCount == 2)
    #expect(!stale.complete)

    // A handheld without any live skin zone is also incomplete and Critical.
    let skinRemoved = zones.remove(owner: 20, id: sensorSkin)
    #expect(skinRemoved)
    let missingSkin = zones.evaluate(now: 100, handheld: true)
    #expect(missingSkin.band == .critical)
    #expect(missingSkin.skinZoneCount == 0)
    #expect(!missingSkin.complete)
  }
}

@Test func powerPagePublishesThermalStateAtLibTesseraOffsetsBeforeNotification() {
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { page.deallocate() }
  guard var writer = PowerPageWriter(initializing: page) else {
    Issue.record("power page writer rejected an aligned page")
    return
  }
  guard let sample = PowerSample(
    percent: 72, state: 2, external: 1, thermal: .critical, lowPower: true,
    timeToEmpty: 0, timeToFull: 1_234_567, drawMilliwatts: 3_456,
    cpuThrottle: 25, gpuThrottle: 7, updated: 101)
  else {
    Issue.record("valid power sample rejected")
    return
  }

  var notified = 0
  var visibleWhenNotified: PowerSample?
  let published = writer.publish(sample) {
    notified += 1
    visibleWhenNotified = readPowerPage(UnsafeRawBufferPointer(page))
  }
  #expect(published)
  #expect(notified == 1)
  #expect(visibleWhenNotified == sample)
  #expect(readPowerPage(UnsafeRawBufferPointer(page)) == sample)

  // Decode the existing LibTessera §18.1 ABI independently. In particular,
  // thermalLevel is the u32 at byte 12 and updated is the Boot-time instant at
  // byte 56; byte 64 carries this implementation's refresh sequence.
  func word(_ at: Int, _ width: Int) -> UInt64 {
    (0..<width).reduce(0) { $0 | UInt64(page[at + $1]) << ($1 * 8) }
  }
  #expect(word(0, 4) == 72)
  #expect(word(4, 4) == 2)
  #expect(word(8, 4) == 1)
  #expect(word(12, 4) == 3)
  #expect(word(16, 8) == 1)
  #expect(word(24, 8) == 0)
  #expect(word(32, 8) == 1_234_567)
  #expect(word(40, 4) == 3_456)
  #expect(word(44, 4) == 25)
  #expect(word(48, 4) == 7)
  #expect(word(52, 4) == 0)
  #expect(word(56, 8) == 101)
  #expect(word(64, 8) == 2)
  #expect(page[72...].allSatisfy { $0 == 0 })
}

/// The kernel pieces the power calls reach, as small as these tests need:
/// one process with the wake-lock entitlement and one port.
private struct CallHost: PowerCallHost {
  var now: UInt64 = 0
  var entitled: UInt64 = 0
  var completions: [UInt64] = []
  var installed: [UInt64: UInt64] = [:]
  var audited: [WakeHolder] = []
  var ended: [(holder: WakeHolder, state: WakeLockState)] = []

  mutating func bootNow() -> UInt64 { now }
  mutating func holds(_ entitlement: PowerEntitlement, process: UInt64) -> Bool {
    process == entitled
  }
  mutating func isFrontMost(process: UInt64) -> Bool { false }
  mutating func hasAudioOutput(process: UInt64) -> Bool { false }
  mutating func resolvePort(process: UInt64, handle: UInt64) -> PowerPort { .port(handle) }
  mutating func reserveCompletion(port: UInt64) -> Bool { true }
  mutating func cancelCompletion(port: UInt64) {}
  mutating func copyReason(
    process: UInt64, address: UInt64, into: UnsafeMutableBufferPointer<UInt8>
  ) -> Bool { into.count == 0 }
  mutating func installWakeLock(process: UInt64, lock: UInt64) -> UInt64? {
    let handle = UInt64(installed.count + 1)
    installed[handle] = lock
    return handle
  }
  mutating func complete(port: UInt64, key: UInt64, result: UInt64) { completions.append(result) }
  mutating func audit(_ holder: WakeHolder) { audited.append(holder) }
  mutating func wakeLockEnded(_ holder: WakeHolder, state: WakeLockState) {
    ended.append((holder, state))
  }
  mutating func wake(_ alarm: WakeAlarm) {}
}

/// §26.2 with LibTessera §18.2: a lock taken through `WakeLock.acquire` is
/// attributed and audited, keeps the system out of suspend-to-idle, is never
/// unlimited for Cpu, and stops holding power when the system revokes it;
/// a process without the entitlement gets no lock.
@Test func wakeLockCallHoldsTheSystemAwakeUntilItsCapOrRevocation() {
  let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
  gate.initialize(to: WakeGate())
  defer {
    gate.deinitialize(count: 1)
    gate.deallocate()
  }
  let none = WakeLockKindPolicy(scope: .device(1), defaultTimeout: 0, maximumTimeout: 0)!
  let calls = PowerCallBackend(
    policy: WakeLockPolicy(
      cpu: WakeLockKindPolicy(scope: .system, defaultTimeout: 50, maximumTimeout: 100)!,
      display: none, audio: none, network: none)!)

  withWakeLocks(2) { locks in
    withSystemSleepHarness(nodes: 0, dependencies: [], gate: UnsafePointer(gate)) {
      controller, alarms in
      var host = CallHost(entitled: 42)
      func admitted(_ now: UInt64, _ locks: inout WakeLocks, _ host: inout CallHost) -> Bool {
        host.now = now
        calls.expireWakeLocks(locks: &locks, host: &host)
        let admission = controller.admit(
          .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none,
          timerSleepAdmission: .admissible, now: now, expired: { _ in })
        guard case .admitted(let token) = admission else { return false }
        // Finish the cycle so the next admission is judged on the locks.
        guard
          case .finished = controller.suspend(
            token, arm: { _, _ in true }, sleep: { _ in true }, park: { _, _, _ in },
            resume: { _ in true }, disarmAndDrain: { _ in true })
        else {
          Issue.record("an admitted cycle did not finish")
          return false
        }
        return true
      }

      #expect(
        calls.acquireWakeLock(
          process: 9, kind: 0, reasonAddress: 0, reasonLength: 0, timeout: 0, port: 1, key: 0,
          locks: &locks, host: &host) == .notEntitled)
      #expect(host.completions.isEmpty && locks.count == 0)

      // Asking for no timeout still yields a bounded Cpu lock.
      #expect(
        calls.acquireWakeLock(
          process: 42, kind: 0, reasonAddress: 0, reasonLength: 0, timeout: 0, port: 1, key: 0,
          locks: &locks, host: &host) == .ok)
      guard let handle = host.completions.first, let first = host.installed[handle],
        let holder = locks.holder(id: first), let cap = holder.deadline
      else {
        Issue.record("the acquisition completed without a bounded lock")
        return
      }
      #expect(holder.process == 42)
      #expect(host.audited == [holder])
      #expect(!admitted(cap - 1, &locks, &host))
      #expect(admitted(cap, &locks, &host))
      #expect(host.ended.count == 1 && host.ended[0].state == .expired)
      #expect(locks.state(id: first) == .expired)

      // A request beyond the kind's maximum is shortened, not refused, and
      // revocation ends the hold before the cap.
      #expect(
        calls.acquireWakeLock(
          process: 42, kind: 0, reasonAddress: 0, reasonLength: 0, timeout: .max, port: 1,
          key: 0, locks: &locks, host: &host) == .ok)
      guard host.completions.count == 2, let second = host.installed[host.completions[1]],
        let longCap = locks.holder(id: second)?.deadline
      else {
        Issue.record("the second acquisition did not complete")
        return
      }
      #expect(longCap < .max)
      #expect(!admitted(cap + 1, &locks, &host))
      #expect(calls.revokeWakeLock(second, locks: &locks, host: &host))
      #expect(locks.state(id: second) == .revoked)
      #expect(admitted(cap + 1, &locks, &host))
      #expect(!calls.revokeWakeLock(second, locks: &locks, host: &host))
      #expect(host.ended.count == 2 && host.ended[1].state == .revoked)
    }
  }
}
