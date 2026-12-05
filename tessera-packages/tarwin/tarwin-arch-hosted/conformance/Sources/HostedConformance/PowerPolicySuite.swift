import TarwinPower
import TarwinSched

// Wake-source and thermal-policy cases of the Power suite. These mechanisms
// are fixed-capacity kernel state machines rather than whole-machine suspend
// interactions: the case supplies pinned storage on a hosted CPU and judges
// the production implementation's exact ownership, rollback, generation and
// fail-closed behavior.

private func withWakeSources<R>(
  _ capacity: Int, _ body: (inout WakeSourceRegistry) -> R
) -> R? {
  var slots = [WakeSourceSlot](repeating: WakeSourceSlot(), count: capacity)
  var bucketCount = 1
  while bucketCount < capacity { bucketCount <<= 1 }
  var ownerBuckets = [Int](repeating: -1, count: bucketCount)
  let deviceBuckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: bucketCount)
  deviceBuckets.initialize(repeating: -1)
  defer {
    deviceBuckets.deinitialize()
    deviceBuckets.deallocate()
  }
  var result: R?
  slots.withUnsafeMutableBufferPointer { slots in
    ownerBuckets.withUnsafeMutableBufferPointer { owners in
      if var registry = WakeSourceRegistry(
        slots: slots, ownerBuckets: owners, deviceBuckets: deviceBuckets)
      {
        result = body(&registry)
      }
    }
  }
  return result
}

/// Registration attribution, exact network-pattern matching, owner authority,
/// generation recycling and process teardown.
private func wakeSourceRegistrationHolds() -> Bool {
  withWakeSources(4) { registry in
    guard let filter = WakePattern(offset: 1, data: [0xa0], mask: [0xf0]) else { return false }
    let timer = registry.register(owner: 7, device: 0, kind: .timer, pattern: nil)
    guard timer != 0,
      registry.activate(id: timer)
        == WakeEvent(source: timer, owner: 7, device: 0, cause: .timer),
      registry.activate(id: timer, packet: [0]) == nil,
      registry.register(owner: 8, device: 3, kind: .networkPattern, pattern: nil) == 0
    else { return false }

    let network = registry.register(owner: 8, device: 3, kind: .networkPattern, pattern: filter)
    guard network != 0,
      registry.register(owner: 9, device: 4, kind: .interrupt, pattern: filter) == 0,
      registry.activate(id: network, packet: [0, 0xb0]) == nil,
      registry.activate(id: network, packet: [0, 0xaf])
        == WakeEvent(source: network, owner: 8, device: 3, cause: .networkPattern),
      registry.setEnabled(owner: 8, id: network, enabled: false),
      registry.activate(id: network, packet: [0, 0xaf]) == nil,
      !registry.unregister(owner: 7, id: network),
      registry.unregister(owner: 8, id: network),
      registry.source(id: network) == nil
    else { return false }

    let replacement = registry.register(owner: 9, device: 4, kind: .interrupt, pattern: nil)
    guard replacement != 0, replacement != network,
      registry.activate(id: network) == nil,
      !registry.setEnabled(owner: 8, id: network, enabled: true),
      !registry.unregister(owner: 8, id: network)
    else { return false }
    registry.dropProcess(7)
    return registry.activate(id: timer) == nil && registry.count == 1
  } ?? false
}

/// Sleep arming skips disabled sources and a platform refusal rolls back the
/// already armed prefix in reverse order, leaving ownership operations
/// immediately available again.
private func wakeSleepArmingRollbackHolds() -> Bool {
  withWakeSources(4) { registry in
    let first = registry.register(owner: 1, device: 2, kind: .interrupt, pattern: nil)
    let disabled = registry.register(owner: 2, device: 3, kind: .interrupt, pattern: nil)
    let third = registry.register(owner: 3, device: 4, kind: .interrupt, pattern: nil)
    guard first != 0, disabled != 0, third != 0,
      registry.setEnabled(owner: 2, id: disabled, enabled: false)
    else { return false }
    var scratchStorage = [UInt64](repeating: 0, count: registry.count)
    return scratchStorage.withUnsafeMutableBufferPointer { scratch in
      var armed: [UInt64] = []
      var rolledBack: [UInt64] = []
      let completed = registry.armForSleep(
        token: 41, scratch: scratch,
        arm: { source, token in
          guard token == 41 else { return false }
          armed.append(source.id)
          return source.id != third
        },
        disarm: { source, token in
          if token == 41 { rolledBack.append(source.id) }
        })
      return !completed && armed == [first, third] && rolledBack == [first]
        && !registry.isArmed(id: first) && !registry.isArmed(id: third)
        && registry.unregister(owner: 1, id: first)
    }
  } ?? false
}

/// An armed wake remains attributable across mandatory process teardown until
/// the platform is successfully disarmed; a failed disarm is retried rather
/// than losing track of armed hardware.
private func wakeArmedTeardownHolds() -> Bool {
  withWakeSources(3) { registry in
    let victim = registry.register(owner: 7, device: 2, kind: .interrupt, pattern: nil)
    let quiet = registry.register(owner: 8, device: 3, kind: .interrupt, pattern: nil)
    guard victim != 0, quiet != 0,
      registry.setEnabled(owner: 8, id: quiet, enabled: false)
    else { return false }
    var scratchStorage = [UInt64](repeating: 0, count: registry.count)
    let armed = scratchStorage.withUnsafeMutableBufferPointer { scratch in
      registry.armForSleep(token: 73, scratch: scratch, arm: { _, _ in true }, disarm: { _, _ in })
    }
    guard armed,
      !registry.unregister(owner: 7, id: victim),
      !registry.setEnabled(owner: 7, id: victim, enabled: false)
    else { return false }
    registry.dropProcess(7)
    guard registry.activate(id: victim)
      == WakeEvent(source: victim, owner: 7, device: 2, cause: .interrupt)
    else { return false }

    var failedOnce = false
    var disarmCalls = 0
    let incomplete = registry.disarmForSleep(token: 73) { _, _ in
      disarmCalls += 1
      if !failedOnce {
        failedOnce = true
        return false
      }
      return true
    }
    guard !incomplete, registry.source(id: victim) != nil,
      registry.disarmForSleep(token: 73) { _, _ in true },
      registry.source(id: victim) == nil,
      registry.activate(id: victim) == nil,
      registry.source(id: quiet) != nil
    else { return false }
    return disarmCalls == 1
  } ?? false
}

func makePowerWakeCase() -> HostedCase {
  HostedCase(
    key: "power.wake", suite: HostedSuiteName.power,
    title: "wake-source ownership, pattern validation, arming and teardown"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      let registration = wakeSourceRegistrationHolds()
      let rollback = wakeSleepArmingRollbackHolds()
      let teardown = wakeArmedTeardownHolds()
      let rows = [
        "wake-behavior\tregistration-patterns-generations\t\(registration ? "completed-passed" : "completed-failed")",
        "wake-behavior\tsleep-arming-rollback\t\(rollback ? "completed-passed" : "completed-failed")",
        "wake-behavior\tarmed-process-teardown\t\(teardown ? "completed-passed" : "completed-failed")",
      ]
      let holds = registration && rollback && teardown
      let row = "power-behavior\twake-sources\t\(holds ? "completed-passed" : "completed-failed")"
      if holds {
        return .passed(
          "wake-source ownership, packet validation, rollback and deferred teardown held",
          rows: rows + [row])
      }
      var failures: [String] = []
      if !registration { failures.append("registration-patterns-generations") }
      if !rollback { failures.append("sleep-arming-rollback") }
      if !teardown { failures.append("armed-process-teardown") }
      return .failed(failures.joined(separator: ","), rows: rows + [row])
    }) else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}

/// The thermal governor's fail-closed actuator, exact band escalation, class
/// allowances and protected interactive/deadline work. The frequencies are a
/// board-certified fixture: conformance judges the relationships the policy
/// requires, not one product's operating points.
private func thermalPolicyHolds() -> Bool {
  guard let limits = ClusterThermalLimits(
    nominalHz: 3_000, fairHz: 2_500, seriousHz: 1_800, criticalHz: 1_000,
    windowNs: 100, utilityBackgroundNs: 20, userInitiatedNs: 45)
  else { return false }
  func zone(_ temperature: Int) -> ThermalZone {
    ThermalZone(millidegrees: temperature, fair: 50, serious: 65, critical: 80)
  }

  var governor = ClusterGovernor(limits: limits, now: 0)
  var programmed: [UInt64] = []
  guard governor.reserve(.deadline, now: 0, wanted: 4) == 0,
    governor.refresh(
      zones: [zone(50)], skin: zone(0), handheld: true, fresh: true,
      programMaximum: {
        programmed.append($0)
        return $0 == 2_500
      }),
    governor.reserve(.background, now: 3, wanted: 12) == 12,
    governor.refresh(
      zones: [zone(20)], skin: zone(65), handheld: true, fresh: true,
      programMaximum: {
        programmed.append($0)
        return $0 == 1_800
      }),
    governor.reserve(.utility, now: 5, wanted: 88) == 8,
    governor.reserve(.background, now: 5, wanted: 88) == 0,
    governor.refresh(
      zones: [zone(20)], skin: zone(90), handheld: true, fresh: true,
      programMaximum: {
        programmed.append($0)
        return $0 == 1_000
      }),
    governor.reserve(.initiated, now: 5, wanted: 80) == 45,
    governor.reserve(.standard, now: 6, wanted: 80) == 80,
    governor.reserve(.interactive, now: 6, wanted: 1_000) == 94,
    governor.reserve(.deadline, now: 2, wanted: 100) == 0,
    governor.reserve(.background, now: 105, wanted: 100) == 20,
    governor.reserve(.initiated, now: 299, wanted: 100) == 1,
    programmed == [2_500, 1_800, 1_000]
  else { return false }

  var escalation = ClusterGovernor(limits: limits, now: 0)
  guard escalation.refresh(
    zones: [zone(20)], skin: nil, handheld: false, fresh: true,
    programMaximum: { $0 == 3_000 }),
    escalation.reserve(.background, now: 0, wanted: 30) == 30,
    escalation.reserve(.initiated, now: 0, wanted: 60) == 60,
    escalation.refresh(
      zones: [zone(66)], skin: nil, handheld: false, fresh: true,
      programMaximum: { $0 == 1_800 }),
    escalation.reserve(.utility, now: 1, wanted: 1) == 0,
    escalation.reserve(.initiated, now: 1, wanted: 5) == 5,
    escalation.refresh(
      zones: [zone(90)], skin: nil, handheld: false, fresh: true,
      programMaximum: { $0 == 1_000 }),
    escalation.reserve(.initiated, now: 2, wanted: 1) == 0,
    escalation.reserve(.interactive, now: 2, wanted: 1) == 1
  else { return false }

  var failClosed = ClusterGovernor(limits: limits, now: 0)
  guard !failClosed.refresh(
    zones: [zone(0)], skin: nil, handheld: true, fresh: true,
    programMaximum: { _ in false }),
    failClosed.maximumHz == 0,
    failClosed.reserve(.interactive, now: 0, wanted: 1) == 0,
    failClosed.refresh(
      zones: [zone(0)], skin: nil, handheld: false, fresh: false,
      programMaximum: { $0 == 1_000 }),
    failClosed.refresh(
      zones: [zone(0)], skin: zone(90), handheld: false, fresh: true,
      programMaximum: { $0 == 3_000 }),
    failClosed.refresh(
      zones: [zone(0)], skin: zone(90), handheld: true, fresh: true,
      programMaximum: { $0 == 1_000 })
  else { return false }

  let incomplete = ThermalZoneEvaluation(
    band: .nominal, zoneCount: 1, skinZoneCount: 0, staleCount: 0, complete: false)
  guard failClosed.refresh(evaluation: incomplete, programMaximum: { $0 == 1_000 }),
    failClosed.band == .critical,
    failClosed.maximumHz == 1_000
  else { return false }

  let serious = thermalThrottlePolicy(for: .serious, limits: limits)
  let critical = thermalThrottlePolicy(for: .critical, limits: limits)
  return thermalBand([zone(20), zone(66)]) == .serious
    && thermalWork(for: SchedClass.background) == .background
    && thermalWork(for: SchedClass.normal) == .standard
    && thermalWork(for: SchedClass.deadline) == .deadline
    && thermalWork(for: 255) == nil
    && serious.isValid
    && serious.capPpb(for: SchedClass.background) != nil
    && serious.capPpb(for: SchedClass.interactive) == nil
    && critical.capPpb(for: SchedClass.initiated) != nil
    && critical.capPpb(for: SchedClass.normal) == critical.capPpb(for: SchedClass.initiated)
    && critical.capPpb(for: SchedClass.deadline) == nil
}

func makePowerThermalCase() -> HostedCase {
  HostedCase(
    key: "power.thermal", suite: HostedSuiteName.power,
    title: "thermal bands, frequency actuation and class-protecting throttles"
  ) { context in
    guard let holds = context.onCPU(0, { thermalPolicyHolds() }) else {
      return .notVerified("the machine refused the cpu entry")
    }
    let row = "power-behavior\tthermal-policy\t\(holds ? "completed-passed" : "completed-failed")"
    return holds
      ? .passed("thermal bands, actuator failure and scheduler class protection held", rows: [row])
      : .failed("thermal policy was wrong", rows: [row])
  }
}
