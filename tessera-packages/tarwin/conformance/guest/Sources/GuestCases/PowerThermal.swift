import GuestPlatform
import GuestSuite
import TarwinPower
import TarwinSched

// `power.thermal`: the thermal policy of §26.4 as the kernel applies it.
// Thermal zones, with thresholds from firmware trip points and from a sensor
// driver, take samples stamped with this machine's Boot clock; the worst
// zone decides the thermal state; the state caps the cluster's frequency
// first, then restricts Background and Utility, then caps UserInitiated,
// and never restricts UserInteractive or Deadline. Each restriction is
// observed where it is enforced: on the frequency the governor programs and
// offers to the scheduler's frequency selection, and on the service a run
// queue gives threads of each class under the caps.
//
// The emulated machines have no temperature sensor and no frequency
// actuator. The temperatures are the case's own and the actuator records
// what it was told; staleness is real, measured on the machine's clock.

private let millisecond: UInt64 = 1_000_000
private let second: UInt64 = 1_000_000_000

/// One simulated processor's architecture boundary: it only checks that
/// every switch saved the frame that was live and restored over none.
private struct ThermalMachine: SchedulerMachine {
  var live: UInt64 = 0
  var consistent = true
  mutating func save(thread: UInt64) {
    if live != thread { consistent = false }
    live = 0
  }
  mutating func restore(thread: UInt64) {
    if live != 0 { consistent = false }
    live = thread
  }
  mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func enterIdle() { if live != 0 { consistent = false } }
  mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

private typealias ThermalHeart = SchedulerHeart<ThermalMachine>

/// Advances the case clock to `end`, dispatching at every instant the run
/// queue asks its one-shot timer for.
private func run(_ heart: inout ThermalHeart, from start: UInt64, to end: UInt64) {
  var now = start
  while now < end {
    var next = end
    if let event = heart.nextSliceEnd(now: now), event < next {
      next = event > now ? event : now &+ 1
    }
    now = next
    heart.dispatch(now: now)
  }
}

/// The classes a thread can run in, in the order §26.4 restricts them, and
/// the deadline class last.
private let classes: [UInt8] = [
  SchedClass.background, SchedClass.utility, SchedClass.normal, SchedClass.initiated,
  SchedClass.interactive, SchedClass.deadline,
]

private func join(_ heart: inout ThermalHeart, _ id: UInt64, _ qos: UInt8) -> Bool {
  if qos == SchedClass.deadline {
    return heart.createDeadline(
      id: id, budget: 3 &* millisecond, period: 10 &* millisecond, deadline: 10 &* millisecond,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true)
  }
  return heart.create(id: id, qos: qos)
}

/// Service one always-runnable thread of `qos`, alone on a processor,
/// receives over `span` under `policy`. Nil when the scheduler refused it or
/// broke its machine's invariants.
private func serviceAlone(_ qos: UInt8, _ policy: ThermalThrottlePolicy, span: UInt64) -> UInt64? {
  let start = millisecond
  var heart = ThermalHeart(now: 0, identity: 1, machine: ThermalMachine())
  guard join(&heart, 1, qos) else { return nil }
  heart.applyThermalThrottlePolicy(policy, now: start)
  guard heart.wake(1, now: start) != nil else { return nil }
  run(&heart, from: start, to: start &+ span)
  guard heart.machine.consistent else { return nil }
  return heart.serviceTime(1, now: start &+ span)
}

/// Service each class receives when a thread of every class is runnable on
/// one processor for `span` under `policy`, indexed as `classes`.
private func serviceTogether(_ policy: ThermalThrottlePolicy, span: UInt64) -> [UInt64]? {
  let start = millisecond
  var heart = ThermalHeart(now: 0, identity: 1, machine: ThermalMachine())
  var id: UInt64 = 1
  for qos in classes {
    guard join(&heart, id, qos) else { return nil }
    id &+= 1
  }
  heart.applyThermalThrottlePolicy(policy, now: start)
  id = 1
  while id <= UInt64(classes.count) {
    guard heart.wake(id, now: start) != nil else { return nil }
    id &+= 1
  }
  run(&heart, from: start, to: start &+ span)
  guard heart.machine.consistent else { return nil }
  var service: [UInt64] = []
  id = 1
  while id <= UInt64(classes.count) {
    service.append(heart.serviceTime(id, now: start &+ span) ?? 0)
    id &+= 1
  }
  return service
}

/// The thermal state as the number the capture carries.
private func ordinal(_ band: ThermalBand) -> UInt64 {
  switch band {
  case .nominal: 0
  case .fair: 1
  case .serious: 2
  case .critical: 3
  }
}

private func thermalPolicy(_ context: inout CaseContext) {
  guard guestLowPowerPrepare() else {
    context.fail("the machine has no Boot clock to stamp thermal samples with")
    return
  }
  // Board data of the case's cluster: its frequency ceiling per thermal
  // state, and what the restricted classes may use of each window.
  let window = 100 &* millisecond
  let lowAllowance = 10 &* millisecond
  let initiatedAllowance = 50 &* millisecond
  guard
    let limits = ClusterThermalLimits(
      nominalHz: 2_400_000_000, fairHz: 1_800_000_000, seriousHz: 1_200_000_000,
      criticalHz: 600_000_000, windowNs: window, utilityBackgroundNs: lowAllowance,
      userInitiatedNs: initiatedAllowance),
    let margins = ThermalTripMargins(seriousBelowCritical: 10_000, fairBelowSerious: 10_000),
    let freshFor = thermalFreshnessWindow(pollingMilliseconds: 100, missedPolls: 2),
    let passive = ThermalTrip(kind: .passive, millidegrees: 70_000),
    let hot = ThermalTrip(kind: .hot, millidegrees: 85_000),
    // 368.2 K, as an ACPI table states a trip.
    let critical = ThermalTrip(kind: .critical, deciKelvin: 3_682),
    let fan = ThermalTrip(kind: .active, millidegrees: 50_000)
  else {
    context.fail("the board's thermal data was refused")
    return
  }

  let slots = UnsafeMutableBufferPointer<ThermalZoneSlot>.allocate(capacity: 8)
  slots.initialize(repeating: ThermalZoneSlot())
  let buckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: 8)
  buckets.initialize(repeating: -1)
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  defer {
    slots.deinitialize()
    slots.deallocate()
    buckets.deallocate()
    page.deallocate()
  }
  guard var zones = ThermalZones(slots: slots, ownerBuckets: buckets),
    var published = PowerPageWriter(initializing: page)
  else {
    context.fail("the thermal zone registry or the power page refused its storage")
    return
  }

  // The frequency points the scheduler chooses among, and the actuator.
  let points = [
    FrequencyPoint(hz: 600_000_000, capacity: 250_000_000, energy: 10),
    FrequencyPoint(hz: 1_200_000_000, capacity: 500_000_000, energy: 25),
    FrequencyPoint(hz: 1_800_000_000, capacity: 750_000_000, energy: 45),
    FrequencyPoint(hz: 2_400_000_000, capacity: 1_000_000_000, energy: 80),
  ]
  var programmed: UInt64 = 0
  var actuatorWorks = true
  var governor = ClusterGovernor(limits: limits, now: guestBootNanoseconds())
  var notified: UInt64 = 0

  /// Evaluates the zones now, programs the cluster and publishes the state.
  /// Returns what a reader of the power page then sees.
  func settle(handheld: Bool) -> (evaluation: ThermalZoneEvaluation, seen: PowerSample?) {
    let now = guestBootNanoseconds()
    let evaluation = zones.evaluate(now: now, handheld: handheld)
    _ = governor.refresh(evaluation: evaluation) { hz in
      guard actuatorWorks else { return false }
      programmed = hz
      return true
    }
    if let sample = PowerSample(
      percent: .max, state: 0, external: 0, thermal: governor.band, lowPower: false,
      timeToEmpty: 0, timeToFull: 0, drawMilliwatts: 0, cpuThrottle: governor.throttlePercent,
      gpuThrottle: 0, updated: now)
    {
      _ = published.publish(sample) { notified &+= 1 }
    }
    return (evaluation, readPowerPage(UnsafeRawBufferPointer(page)))
  }

  /// The highest frequency the scheduler may select at full demand.
  func selected() -> UInt64 {
    points.withUnsafeBufferPointer { points in
      guard
        let index = selectFrequency(
          points, demandPpb: 1_000_000_000, thermalCeilingHz: governor.maximumHz)
      else { return 0 }
      return points[index].hz
    }
  }

  // Zones: one from a firmware trip table, one from a sensor driver, and a
  // skin zone that counts on handheld hardware only.
  let firmware: UInt64 = 1
  let driver: UInt64 = 2
  let trips = [fan, passive, hot, critical]
  let board = trips.withUnsafeBufferPointer {
    zones.registerFirmwareZone(
      owner: firmware, role: .platform, trips: $0, margins: margins, staleAfter: freshFor)
  }
  let sensor = zones.register(
    owner: driver, origin: .sensorDriver, role: .platform, fair: 60_000, serious: 75_000,
    critical: 90_000, staleAfter: freshFor)
  var skin = zones.register(
    owner: driver, origin: .sensorDriver, role: .skin, fair: 40_000, serious: 44_000,
    critical: 48_000, staleAfter: freshFor)
  context.expect(board != 0 && sensor != 0 && skin != 0, "the three zones register")
  let boardZone = zones.zone(id: board)
  context.expect(
    boardZone?.origin == .firmwareTable && boardZone?.fair == 70_000
      && boardZone?.serious == 85_000 && boardZone?.critical == 95_050,
    "the firmware zone's thresholds are its passive, hot and critical trips")
  context.expect(
    zones.register(
      owner: driver, origin: .sensorDriver, role: .platform, fair: 80_000, serious: 70_000,
      critical: 90_000, staleAfter: freshFor) == 0,
    "thresholds out of order are refused")

  // No sample yet: the policy fails closed.
  var state = settle(handheld: false)
  context.expect(
    !state.evaluation.complete && governor.band == .critical && programmed == limits.critical,
    "zones with no sample are Critical, at the lowest frequency ceiling")

  /// Samples the three zones now.
  func sample(board boardTemperature: Int, sensor sensorTemperature: Int, skin skinTemperature: Int)
    -> Bool
  {
    let now = guestBootNanoseconds()
    var recorded =
      zones.record(owner: firmware, id: board, millidegrees: boardTemperature, now: now)
      && zones.record(owner: driver, id: sensor, millidegrees: sensorTemperature, now: now)
    if skin != 0 {
      recorded =
        zones.record(owner: driver, id: skin, millidegrees: skinTemperature, now: now) && recorded
    }
    return recorded
  }

  // The machine heats up and cools down: the worst zone decides each state.
  // Temperatures: board, sensor; the state expected of them.
  let trajectory: [(board: Int, sensor: Int, band: ThermalBand)] = [
    (45_000, 40_000, .nominal),
    (72_000, 40_000, .fair),
    (72_000, 78_000, .serious),
    (96_000, 78_000, .critical),
    (72_000, 78_000, .serious),
    (45_000, 62_000, .fair),
    (45_000, 40_000, .nominal),
  ]
  var followed = true
  var seenOnPage = true
  var ceilingHeld = true
  var ceilings = InlineArray<4, UInt64>(repeating: 0)
  var throttles = InlineArray<4, UInt64>(repeating: 0)
  for step in trajectory {
    guard sample(board: step.board, sensor: step.sensor, skin: 30_000) else {
      followed = false
      continue
    }
    state = settle(handheld: false)
    if state.evaluation.band != step.band || !state.evaluation.complete
      || governor.band != step.band || state.evaluation.zoneCount != 2
    {
      followed = false
    }
    if state.seen?.thermal != step.band || state.seen?.cpuThrottle != governor.throttlePercent {
      seenOnPage = false
    }
    // What the actuator was told is the ceiling, and selection obeys it.
    if programmed != governor.maximumHz || selected() != governor.maximumHz { ceilingHeld = false }
    ceilings[Int(ordinal(step.band))] = governor.maximumHz
    throttles[Int(ordinal(step.band))] = UInt64(governor.throttlePercent)
  }
  context.expect(followed, "the thermal state followed the worst zone up and back down")
  context.expect(seenOnPage, "each state and its CPU throttle were published on the power page")
  context.expect(
    ceilingHeld, "the programmed ceiling bounds the frequency the scheduler selects at full demand")
  context.capture.note("nominal-ceiling-hz", ceilings[0])
  context.capture.note("fair-ceiling-hz", ceilings[1])
  context.capture.note("serious-ceiling-hz", ceilings[2])
  context.capture.note("critical-ceiling-hz", ceilings[3])
  context.capture.note("critical-cpu-throttle-percent", throttles[3])

  // The order of §26.4, step by step, on what each state does to service.
  let span = 2 &* second
  let bands: [ThermalBand] = [.nominal, .fair, .serious, .critical]
  var alone: [[UInt64]] = []
  var measuredAll = true
  for band in bands {
    let policy = thermalThrottlePolicy(for: band, limits: limits)
    var row: [UInt64] = []
    for qos in classes {
      if let service = serviceAlone(qos, policy, span: span) {
        row.append(service)
      } else {
        measuredAll = false
        row.append(0)
      }
    }
    alone.append(row)
  }
  context.expect(measuredAll, "a thread of every class ran under every thermal state")
  // The most a restricted class can be given: its allowance in every window
  // the run touches.
  let windows = span / window &+ 1
  let background = 0
  let utility = 1
  let standard = 2
  let initiated = 3
  let interactive = 4
  let deadline = 5
  if measuredAll {
    // First step: Fair lowers the frequency ceiling and restricts no class.
    context.expect(
      ceilings[1] < ceilings[0] && throttles[1] > throttles[0],
      "Fair caps the cluster's frequency below Nominal")
    var unrestricted = true
    for index in 0..<classes.count where alone[0][index] != span || alone[1][index] != span {
      unrestricted = false
    }
    context.expect(unrestricted, "under Nominal and Fair every class has the whole processor")
    // Second step: Serious restricts Background and Utility, nothing above.
    context.expect(ceilings[2] <= ceilings[1], "Serious keeps the frequency capped")
    context.expect(
      alone[2][background] > 0 && alone[2][background] <= windows &* lowAllowance
        && alone[2][utility] > 0 && alone[2][utility] <= windows &* lowAllowance,
      "Serious restricts Background and Utility to their allowance and still runs them")
    context.expect(
      alone[2][standard] == span && alone[2][initiated] == span && alone[2][interactive] == span
        && alone[2][deadline] == span,
      "Serious restricts no class above Utility")
    // Third step: Critical also caps UserInitiated.
    context.expect(ceilings[3] <= ceilings[2], "Critical keeps the frequency capped")
    context.expect(
      alone[3][initiated] > 0 && alone[3][initiated] <= windows &* initiatedAllowance
        && alone[3][initiated] < span,
      "Critical caps UserInitiated to its allowance and still runs it")
    context.expect(
      alone[3][background] <= windows &* lowAllowance
        && alone[3][utility] <= windows &* lowAllowance,
      "Critical keeps Background and Utility restricted")
    // Always: UserInteractive and Deadline are protected.
    context.expect(
      alone[3][interactive] == span && alone[3][deadline] == span,
      "Critical restricts neither UserInteractive nor Deadline")
    context.capture.note("serious background-service-ns", alone[2][background])
    context.capture.note("serious utility-service-ns", alone[2][utility])
    context.capture.note("critical initiated-service-ns", alone[3][initiated])
    context.capture.note("critical interactive-service-ns", alone[3][interactive])
  }
  // With every class competing, the protected classes lose nothing to the
  // policy and the restricted ones give their time up.
  if let cool = serviceTogether(thermalThrottlePolicy(for: .nominal, limits: limits), span: span),
    let heated = serviceTogether(thermalThrottlePolicy(for: .critical, limits: limits), span: span)
  {
    context.expect(
      heated[interactive] >= cool[interactive] && heated[deadline] >= cool[deadline],
      "competing UserInteractive and Deadline threads receive no less service under Critical")
    context.expect(
      heated[background] <= windows &* lowAllowance && heated[utility] <= windows &* lowAllowance
        && heated[initiated] <= windows &* initiatedAllowance,
      "competing restricted classes stay within their allowances under Critical")
    context.capture.note("competing nominal interactive-service-ns", cool[interactive])
    context.capture.note("competing critical interactive-service-ns", heated[interactive])
    context.capture.note("competing nominal background-service-ns", cool[background])
    context.capture.note("competing critical background-service-ns", heated[background])
  } else {
    context.fail("threads of every class could not run together")
  }
  // The governor's own dispatch reservations keep the same order.
  do {
    var cluster = ClusterGovernor(limits: limits, now: 0)
    let evaluation = ThermalZoneEvaluation(
      band: .critical, zoneCount: 1, skinZoneCount: 0, staleCount: 0, complete: true)
    _ = cluster.refresh(evaluation: evaluation) { _ in true }
    let low =
      cluster.reserve(.background, now: 0, wanted: window)
      &+ cluster.reserve(.utility, now: 0, wanted: window)
    let middle = cluster.reserve(.initiated, now: 0, wanted: window)
    let protected = cluster.reserve(.interactive, now: 0, wanted: window)
    context.expect(
      low == lowAllowance && middle == initiatedAllowance && protected == window
        && cluster.reserve(.deadline, now: 0, wanted: window) == window,
      "dispatch reservations give restricted classes their allowance and protected ones the window")
  }

  // Skin temperature: a target on handheld hardware, docked or not, and no
  // input at all on hardware that is not held.
  context.expect(sample(board: 45_000, sensor: 40_000, skin: 45_000), "a warm skin sample records")
  state = settle(handheld: false)
  context.expect(
    state.evaluation.band == .nominal && state.evaluation.skinZoneCount == 0,
    "a warm skin zone does not throttle hardware that is not handheld")
  state = settle(handheld: true)
  context.expect(
    state.evaluation.band == .serious && state.evaluation.skinZoneCount == 1
      && state.seen?.thermal == .serious && programmed == limits.serious,
    "on handheld hardware the skin zone's target decides the state")
  context.expect(sample(board: 45_000, sensor: 40_000, skin: 30_000), "a cool skin sample records")
  state = settle(handheld: true)
  context.expect(state.evaluation.band == .nominal, "a cool skin lets handheld hardware run Nominal")
  context.expect(zones.remove(owner: driver, id: skin), "the skin zone's driver removes it")
  skin = 0
  state = settle(handheld: true)
  context.expect(
    !state.evaluation.complete && governor.band == .critical,
    "handheld hardware with no skin zone is Critical")
  state = settle(handheld: false)
  context.expect(state.evaluation.band == .nominal, "the same zones are complete when not handheld")

  // Fail closed. A sample older than its zone's freshness window is no
  // sample: the machine's clock runs past it here.
  context.expect(
    !zones.record(owner: driver, id: board, millidegrees: 20_000, now: guestBootNanoseconds()),
    "a zone takes samples from its owner only")
  let sampled = zones.zone(id: sensor)?.sampledAt ?? 0
  context.expect(
    !zones.record(owner: driver, id: sensor, millidegrees: 20_000, now: sampled &- 1),
    "a sample older than the zone's last is refused")
  while guestBootNanoseconds() <= sampled &+ freshFor { guestRelax() }
  state = settle(handheld: false)
  context.expect(
    !state.evaluation.complete && state.evaluation.staleCount == 2 && governor.band == .critical
      && programmed == limits.critical && state.seen?.thermal == .critical,
    "zones whose samples went stale are Critical")
  context.capture.note("stale-after-ns", freshFor)
  context.expect(sample(board: 45_000, sensor: 40_000, skin: 0), "fresh samples record")
  state = settle(handheld: false)
  context.expect(state.evaluation.band == .nominal, "fresh samples restore Nominal")
  // An actuator that cannot be programmed leaves nothing to dispatch at.
  actuatorWorks = false
  state = settle(handheld: false)
  context.expect(
    governor.maximumHz == 0 && state.seen?.cpuThrottle == 100
      && governor.reserve(.interactive, now: guestBootNanoseconds(), wanted: millisecond) == 0
      && selected() == 0,
    "a frequency cap that could not be programmed admits no dispatch and reports full throttle")
  actuatorWorks = true
  state = settle(handheld: false)
  context.expect(
    governor.maximumHz == limits.nominal && state.seen?.cpuThrottle == 0,
    "a working actuator restores the Nominal ceiling")
  // A sensor driver that dies takes its zones with it.
  zones.dropOwner(driver)
  state = settle(handheld: false)
  context.expect(
    zones.count == 1 && state.evaluation.zoneCount == 1 && state.evaluation.band == .nominal,
    "a dead driver's zone is gone and the firmware zone still decides")
  context.capture.note("power-page-notifications", notified)
  context.capture.note("temperature-sensors", 0)
  context.capture.note("frequency-actuators", 0)
  context.completeBehavior()
}

func powerThermalCases() -> [GuestCase] {
  [GuestCase("power.thermal") { context in
      measuredCaseBehavior(
        &context, rowKind: "power-behavior", health: "tarwin-power-health",
        behavior: "thermal-policy", thermalPolicy)
    }]
}
