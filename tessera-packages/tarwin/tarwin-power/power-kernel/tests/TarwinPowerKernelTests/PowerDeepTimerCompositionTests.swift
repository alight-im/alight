import TarwinPower
import TarwinPowerKernel
import TarwinTime
import TarwinTimeDeep
import XCTest

private struct CompositionHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64?
  var programs = 0
  var cancels = 0
  var refuses = false

  mutating func readCounter() -> UInt64 { counter }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    guard !refuses else { return false }
    programmed = counter
    programs += 1
    return true
  }

  mutating func cancelDeadline() {
    programmed = nil
    cancels += 1
  }
}


/// Pinned lane, router, hardware and power/thermal spaces arranged exactly as
/// a composition arranges them. The host machine's deadline hooks route
/// through the router, so tests exercise the reentrant announcements made by
/// the real spaces rather than a mock of them.
private final class RoutedDeadlineRig: @unchecked Sendable {
  private var monotonicSlots: UnsafeMutableBufferPointer<TimerSlot>
  private var bootSlots: UnsafeMutableBufferPointer<TimerSlot>
  private var centerSlots: UnsafeMutableBufferPointer<DeepDeadlineSlot>
  let lane: UnsafeMutablePointer<DeepTimerLane>
  let router: UnsafeMutablePointer<KernelPowerDeadlineRouter>
  let hardware: UnsafeMutablePointer<CompositionHardware>
  let clock: SystemClocks
  let host: Host

  init(centerSlots count: Int = 8) {
    let monotonicStorage: UnsafeMutableBufferPointer<TimerSlot> = .allocate(capacity: 8)
    let bootStorage: UnsafeMutableBufferPointer<TimerSlot> = .allocate(capacity: 8)
    let centerStorage: UnsafeMutableBufferPointer<DeepDeadlineSlot> = .allocate(capacity: count)
    for index in 0..<8 {
      monotonicStorage.initializeElement(at: index, to: TimerSlot())
      bootStorage.initializeElement(at: index, to: TimerSlot())
    }
    for index in 0..<count {
      centerStorage.initializeElement(at: index, to: DeepDeadlineSlot())
    }
    let lanePointer: UnsafeMutablePointer<DeepTimerLane> = .allocate(capacity: 1)
    let routerPointer: UnsafeMutablePointer<KernelPowerDeadlineRouter> = .allocate(capacity: 1)
    let hardwarePointer: UnsafeMutablePointer<CompositionHardware> = .allocate(capacity: 1)
    guard
      let identities = DeepTimerLaneIdentities(monotonicQueue: 51, bootQueue: 52, center: 53),
      let madeLane = DeepTimerLane(
        monotonicStorage: monotonicStorage, bootStorage: bootStorage,
        centerStorage: centerStorage, identities: identities, wakesSystem: true),
      let wiredClock = SystemClocks(frequency: 1_000_000_000, counter: 0)
    else { preconditionFailure("valid deadline router test storage was refused") }
    lanePointer.initialize(to: consume madeLane)
    guard
      let madeRouter = KernelPowerDeadlineRouter(
        lane: &lanePointer.pointee, serviceToken: 91, thermalPollToken: 92)
    else { preconditionFailure("valid power deadline tokens were refused") }
    routerPointer.initialize(to: consume madeRouter)
    hardwarePointer.initialize(to: CompositionHardware())

    monotonicSlots = monotonicStorage
    bootSlots = bootStorage
    centerSlots = centerStorage
    lane = lanePointer
    router = routerPointer
    hardware = hardwarePointer
    clock = wiredClock
    host = Host()

    host.powerDeadlineHandler = { deadline in
      _ = routerPointer.pointee.powerServiceDeadlineChanged(
        lane: &lanePointer.pointee, deadline: deadline,
        clock: wiredClock, hardware: &hardwarePointer.pointee)
    }
    host.thermalPollDeadlineHandler = { deadline in
      _ = routerPointer.pointee.thermalPollDeadlineChanged(
        lane: &lanePointer.pointee, deadline: deadline,
        clock: wiredClock, hardware: &hardwarePointer.pointee)
    }
  }

  deinit {
    hardware.deinitialize(count: 1)
    hardware.deallocate()
    router.deinitialize(count: 1)
    router.deallocate()
    lane.deinitialize(count: 1)
    lane.deallocate()
    centerSlots.deallocate()
    bootSlots.deallocate()
    monotonicSlots.deallocate()
  }

  func beginInterrupt() -> DeepTimerInterruptBatch {
    var output = Array(
      repeating: DeepTimerExpiration(
        domain: .boot,
        expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
      count: 1)
    let batch = output.withUnsafeMutableBufferPointer { buffer in
      unsafe lane.pointee.beginComparatorInterrupt(
        clock: clock, hardware: &hardware.pointee, into: buffer)
    }
    // The architectural comparator is one-shot: taking its interrupt has
    // already disarmed the last compare word even though the test double keeps
    // that word as evidence of what was programmed.
    hardware.pointee.programmed = nil
    return batch
  }

  func drain(_ batch: DeepTimerInterruptBatch) -> KernelPowerDeadlineDrain? {
    router.pointee.drainComparatorDeadline(
      batch.deadline,
      power: UnsafePointer(host.power), thermalPoll: UnsafePointer(host.thermal),
      machine: host.machine)
  }

  func finish() -> DeepTicklessUpdate {
    lane.pointee.finishComparatorInterrupt(clock: clock, hardware: &hardware.pointee)
  }
}

final class PowerDeepTimerCompositionTests: XCTestCase {
  private func withLane<Result>(
    centerSlots count: Int = 8,
    _ body: (inout DeepTimerLane) throws -> Result
  ) throws -> Result {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 8)
    var bootSlots = Array(repeating: TimerSlot(), count: 8)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: count)
    return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          guard
            let identities = DeepTimerLaneIdentities(
              monotonicQueue: 51, bootQueue: 52, center: 53),
            var lane = DeepTimerLane(
              monotonicStorage: monotonicStorage, bootStorage: bootStorage,
              centerStorage: centerStorage, identities: identities, wakesSystem: true)
          else {
            XCTFail("lane refused valid fixed storage")
            throw XCTSkip("lane construction failed")
          }
          return try body(&lane)
        }
      }
    }
  }

  func testRegistrationAndProgrammingKeepThePowerDeadlineOnBoot() throws {
    try withLane { lane in
      let power = try XCTUnwrap(registerKernelPowerDeadlineSource(lane: &lane, token: 91))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertEqual(lane.deadlineSourceDomain(power), .boot)
      XCTAssertEqual(
        programKernelPowerDeadline(
          lane: &lane, source: power, deadline: 700, clock: clock, hardware: &hardware),
        .armed(counter: 700, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 700)

      let now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertEqual(
        lane.nextDeadline(at: now),
        DeepNextDeadline(source: power, domain: .boot, windowEnd: 700, boot: 700, due: false))
    }
  }

  func testIndependentPowerAndThermalSourcesShareOneComparatorInDeadlineOrder() throws {
    try withLane { lane in
      let service = try XCTUnwrap(registerKernelPowerDeadlineSource(lane: &lane, token: 91))
      let thermal = try XCTUnwrap(registerKernelPowerDeadlineSource(lane: &lane, token: 92))
      XCTAssertNotEqual(service, thermal)
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertEqual(
        programKernelPowerDeadline(
          lane: &lane, source: service, deadline: 900, clock: clock, hardware: &hardware),
        .armed(counter: 900, changed: true, uncertain: false))
      XCTAssertEqual(
        programKernelPowerDeadline(
          lane: &lane, source: thermal, deadline: 400, clock: clock, hardware: &hardware),
        .armed(counter: 400, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 400)

      XCTAssertEqual(
        programKernelPowerDeadline(
          lane: &lane, source: thermal, deadline: .max, clock: clock, hardware: &hardware),
        .armed(counter: 900, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 900)
      XCTAssertEqual(
        programKernelPowerDeadline(
          lane: &lane, source: service, deadline: .max, clock: clock, hardware: &hardware),
        .idle(cancelled: true, uncertain: false))
      XCTAssertNil(hardware.programmed)
    }
  }

  func testPublicationOnlyDefersTheComparatorWriteInsideASplitInterrupt() throws {
    try withLane { lane in
      let power = try XCTUnwrap(registerKernelPowerDeadlineSource(lane: &lane, token: 91))
      let other = try XCTUnwrap(lane.registerDeadlineSource(token: 92, domain: .boot))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertTrue(lane.publishDeadlineSource(other, publication: .windowEnd(500)))
      XCTAssertEqual(
        programKernelPowerDeadline(
          lane: &lane, source: power, deadline: 100, clock: clock, hardware: &hardware),
        .armed(counter: 100, changed: true, uncertain: false))
      hardware.counter = 150

      var output = Array(
        repeating: DeepTimerExpiration(
          domain: .boot,
          expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
        count: 1)
      let batch = output.withUnsafeMutableBufferPointer { buffer in
        unsafe lane.beginComparatorInterrupt(clock: clock, hardware: &hardware, into: buffer)
      }
      XCTAssertEqual(batch.deadline?.source, power)
      XCTAssertEqual(batch.deadline?.due, true)

      let programs = hardware.programs
      XCTAssertTrue(publishKernelPowerDeadline(lane: &lane, source: power, deadline: .max))
      XCTAssertEqual(hardware.programs, programs, "the middle of a split interrupt only republishes")
      XCTAssertEqual(
        lane.finishComparatorInterrupt(clock: clock, hardware: &hardware),
        .armed(counter: 500, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programs, programs + 1)
      XCTAssertEqual(hardware.programmed, 500)
    }
  }

  func testWrongOrReusedRegistrationsFailClosedWithoutTouchingHardware() throws {
    try withLane { lane in
      let wrong = try XCTUnwrap(lane.registerDeadlineSource(token: 90, domain: .monotonic))
      let power = try XCTUnwrap(registerKernelPowerDeadlineSource(lane: &lane, token: 91))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertFalse(publishKernelPowerDeadline(lane: &lane, source: wrong, deadline: 100))
      XCTAssertNil(
        programKernelPowerDeadline(
          lane: &lane, source: wrong, deadline: 100, clock: clock, hardware: &hardware))
      XCTAssertNil(hardware.programmed)

      XCTAssertTrue(lane.unregisterDeadlineSource(power))
      XCTAssertFalse(publishKernelPowerDeadline(lane: &lane, source: power, deadline: 100))
      XCTAssertNil(
        programKernelPowerDeadline(
          lane: &lane, source: power, deadline: 100, clock: clock, hardware: &hardware))
      XCTAssertNil(hardware.programmed)
    }
  }

  func testDueAndRefusedProgrammingAreReportedRatherThanDropped() throws {
    try withLane { lane in
      let power = try XCTUnwrap(registerKernelPowerDeadlineSource(lane: &lane, token: 91))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware(counter: 200)

      XCTAssertEqual(
        programKernelPowerDeadline(
          lane: &lane, source: power, deadline: 100, clock: clock, hardware: &hardware),
        .fireNow)
      XCTAssertNil(hardware.programmed)

      hardware.counter = 0
      hardware.refuses = true
      XCTAssertEqual(
        programKernelPowerDeadline(
          lane: &lane, source: power, deadline: 300, clock: clock, hardware: &hardware),
        .programmingRefused(counter: 300))
      XCTAssertNil(hardware.programmed)
    }
  }

  /// Republishing one power source beside a full fixed center repairs indexed
  /// heaps only; it never scans the lock, alarm or sensor tables behind the
  /// deadline the power space already coalesced.
  func testDeepPowerPublicationBenchmarkBesideCenterSources() throws {
    try withLane(centerSlots: 64) { lane in
      let power = try XCTUnwrap(registerKernelPowerDeadlineSource(lane: &lane, token: 91))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()
      for token in UInt64(100)..<UInt64(160) {
        let domain: DeepDeadlineDomain = token & 1 == 0 ? .monotonic : .boot
        let source = try XCTUnwrap(lane.registerDeadlineSource(token: token, domain: domain))
        XCTAssertTrue(lane.publishDeadlineSource(source, publication: .windowEnd(10_000 + token)))
      }

      withUnsafeMutablePointer(to: &lane) { lanePointer in
        measure {
          for iteration in UInt64(0)..<UInt64(1_024) {
            guard
              case .armed(counter: 10_100, changed: _, uncertain: false)? = programKernelPowerDeadline(
                lane: &lanePointer.pointee, source: power, deadline: 20_000 + iteration,
                clock: clock, hardware: &hardware)
            else {
              XCTFail("a full center stopped the power publication reaching the comparator")
              return
            }
          }
        }
      }
    }
  }

  func testRouterRequiresDistinctNonzeroOwnerTokens() throws {
    try withLane(centerSlots: 3) { lane in
      if case .some = KernelPowerDeadlineRouter(lane: &lane, serviceToken: 91, thermalPollToken: 91)
      {
        XCTFail("equal owner tokens made a router")
      }
      if case .some = KernelPowerDeadlineRouter(lane: &lane, serviceToken: 0, thermalPollToken: 92)
      {
        XCTFail("a zero owner token made a router")
      }
      if case .some = KernelPowerDeadlineRouter(lane: &lane, serviceToken: 91, thermalPollToken: 92)
      {
        XCTFail("a full center made only half a router and kept it")
      }
      XCTAssertNotNil(
        lane.registerDeadlineSource(token: 93, domain: .boot),
        "the refused router rolled its first registration back")
    }
  }

  func testRoutedPowerServiceDrainDeliversAWakeAndDefersTheComparatorWrite() throws {
    let rig = RoutedDeadlineRig()
    var client = Client(rig.host)
    let port = rig.host.port(packets: 2)
    let name = client.install(port)
    let now = rig.host.read { $0.boot }
    XCTAssertEqual(client.schedule(deadline: now + 500, port: name, key: 77), 0)
    XCTAssertEqual(rig.hardware.pointee.programmed, now + 500)

    rig.host.read { $0.boot = now + 500 }
    rig.hardware.pointee.counter = now + 500
    let batch = rig.beginInterrupt()
    XCTAssertEqual(batch.deadline?.source, rig.router.pointee.serviceSource)
    XCTAssertEqual(batch.deadline?.due, true)
    let programs = rig.hardware.pointee.programs

    guard case .powerService(more: false)? = rig.drain(batch) else {
      return XCTFail("the power-service root did not drain the power space")
    }
    XCTAssertEqual(
      rig.hardware.pointee.programs, programs,
      "the deadline announced inside the split drain only republished")
    _ = rig.finish()
    XCTAssertNil(rig.hardware.pointee.programmed)
    XCTAssertEqual(rig.host.take(port)?.key, 77)
    XCTAssertEqual(rig.host.read { $0.resumed.first?.deadline }, now + 500)
  }

  func testRoutedThermalDrainReadsFirmwareAndDefersTheComparatorWrite() throws {
    let rig = RoutedDeadlineRig()
    let start = rig.host.read { $0.boot }
    let firstDue = start + 200
    let trips = [
      ThermalTrip(kind: .passive, millidegrees: 60_000)!,
      ThermalTrip(kind: .hot, millidegrees: 80_000)!,
      ThermalTrip(kind: .critical, millidegrees: 95_000)!,
    ]
    let zone = trips.withUnsafeBufferPointer {
      rig.host.thermal.pointee.registerFirmwareZone(
        owner: UInt64.max, role: .platform, trips: $0,
        margins: ThermalTripMargins(seriousBelowCritical: 5_000, fairBelowSerious: 5_000)!,
        pollingMilliseconds: 100, missedPolls: 2, firstDue: firstDue,
        machine: rig.host.machine)
    }
    XCTAssertNotEqual(zone, 0)
    XCTAssertEqual(rig.hardware.pointee.programmed, firstDue)
    rig.host.firmwareTemperature = 30_000

    rig.host.read { $0.boot = firstDue }
    rig.hardware.pointee.counter = firstDue
    let batch = rig.beginInterrupt()
    XCTAssertEqual(batch.deadline?.source, rig.router.pointee.thermalPollSource)
    XCTAssertEqual(batch.deadline?.due, true)
    let programs = rig.hardware.pointee.programs

    guard case .thermalPoll(let outcome)? = rig.drain(batch) else {
      return XCTFail("the thermal-poll root did not drain the thermal space")
    }
    XCTAssertEqual(outcome.batch.expirations, 1)
    XCTAssertEqual(rig.host.read { $0.firmwareSensorReads.map(\.zone) }, [zone])
    XCTAssertEqual(
      rig.hardware.pointee.programs, programs,
      "the poll's moved deadline only republished inside the split drain")
    _ = rig.finish()
    XCTAssertEqual(rig.hardware.pointee.programmed, outcome.nextDue)
  }


  func testAWithdrawnRouterRegistrationRefusesWithoutTouchingHardware() throws {
    let rig = RoutedDeadlineRig()
    XCTAssertTrue(rig.lane.pointee.unregisterDeadlineSource(rig.router.pointee.serviceSource))
    let programs = rig.hardware.pointee.programs

    XCTAssertEqual(
      rig.router.pointee.powerServiceDeadlineChanged(
        lane: &rig.lane.pointee, deadline: 500,
        clock: rig.clock, hardware: &rig.hardware.pointee),
      .refused)
    XCTAssertEqual(rig.hardware.pointee.programs, programs)
    XCTAssertNil(rig.hardware.pointee.programmed)
  }

  func testAnUnrelatedComparatorRootDrainsNoPowerOwner() throws {
    let rig = RoutedDeadlineRig()
    let other = try XCTUnwrap(
      rig.lane.pointee.registerDeadlineSource(token: 93, domain: .boot))
    XCTAssertTrue(rig.lane.pointee.publishDeadlineSource(other, publication: .windowEnd(100)))
    rig.hardware.pointee.counter = 200
    let batch = rig.beginInterrupt()
    XCTAssertEqual(batch.deadline?.source, other)

    XCTAssertNil(rig.drain(batch))
    XCTAssertTrue(rig.host.read { $0.resumed.isEmpty })
    XCTAssertTrue(rig.host.read { $0.firmwareSensorReads.isEmpty })
  }

  /// Routing one thermal deadline drains the pinned poll table and republishes
  /// through indexed center heaps beside a full 4,096-source center; it never
  /// scans zone, lock or unrelated deadline capacity.
  func testRoutedThermalDrainBenchmarkBesideAFullCenter() throws {
    let rig = RoutedDeadlineRig(centerSlots: 4_096)
    for token in UInt64(200)..<UInt64(200 + 4_092) {
      let source = try XCTUnwrap(
        rig.lane.pointee.registerDeadlineSource(token: token, domain: .boot))
      XCTAssertTrue(
        rig.lane.pointee.publishDeadlineSource(
          source, publication: .windowEnd(1_000_000_000_000 + token)))
    }
    let start = rig.host.read { $0.boot }
    let firstDue = start + 200
    let trips = [
      ThermalTrip(kind: .passive, millidegrees: 60_000)!,
      ThermalTrip(kind: .hot, millidegrees: 80_000)!,
      ThermalTrip(kind: .critical, millidegrees: 95_000)!,
    ]
    let zone = trips.withUnsafeBufferPointer {
      rig.host.thermal.pointee.registerFirmwareZone(
        owner: UInt64.max, role: .platform, trips: $0,
        margins: ThermalTripMargins(seriousBelowCritical: 5_000, fairBelowSerious: 5_000)!,
        pollingMilliseconds: 100, missedPolls: 2, firstDue: firstDue,
        machine: rig.host.machine)
    }
    XCTAssertNotEqual(zone, 0)
    rig.host.firmwareTemperature = 30_000
    rig.host.read { $0.boot = firstDue }
    rig.hardware.pointee.counter = firstDue

    measure {
      for _ in 0..<32 {
        let batch = rig.beginInterrupt()
        guard case .thermalPoll(let outcome)? = rig.drain(batch), let nextDue = outcome.nextDue
        else {
          XCTFail("a full center stopped the routed thermal poll")
          return
        }
        _ = rig.finish()
        rig.host.read { $0.boot = nextDue }
        rig.hardware.pointee.counter = nextDue
      }
    }
  }


}
