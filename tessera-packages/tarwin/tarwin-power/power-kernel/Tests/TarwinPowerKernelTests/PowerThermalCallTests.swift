import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinObject
import TarwinPower
import TarwinPowerKernel
import TarwinSyscall
import TarwinThermal
import XCTest

/// The thermal calls of the power service (Tarwin §26.4, decision PW-111)
/// through the real handle tables and resource directory.
final class PowerThermalCallTests: XCTestCase {
  private func signed(_ value: Int) -> UInt64 { UInt64(bitPattern: Int64(value)) }

  private func register(
    _ service: inout Service, role: UInt64 = 0, fair: Int = 60_000, serious: Int = 80_000,
    critical: Int = 95_000, staleAfter: UInt64 = 1_000, handle: UInt64? = nil
  ) -> CallResult {
    service.calls.call(
      TarwinCall.powerRegisterThermalZone,
      [handle ?? service.power, role, signed(fair), signed(serious), signed(critical), staleAfter])
  }
  private func sample(
    _ service: inout Service, _ zone: UInt64, _ millidegrees: Int, handle: UInt64? = nil
  ) -> UInt64 {
    service.calls.call(
      TarwinCall.powerRecordThermalSample, [handle ?? service.power, zone, signed(millidegrees)]
    ).status
  }
  private func remove(_ service: inout Service, _ zone: UInt64, handle: UInt64? = nil) -> UInt64 {
    service.calls.call(TarwinCall.powerRemoveThermalZone, [handle ?? service.power, zone]).status
  }
  /// `Power.thermalState`, unpacked.
  private func state(_ service: inout Service, handle: UInt64? = nil)
    -> (status: UInt64, band: UInt64, complete: Bool, stale: UInt64, zones: UInt64, at: UInt64)
  {
    let result = service.calls.call(TarwinCall.powerThermalState, [handle ?? service.power])
    let word = result.first
    return (
      result.status, word & 0xff, word & 0x100 != 0, word >> 16 & 0xffff, word >> 32,
      result.second
    )
  }
  /// The kernel's thermal poll at the host's Boot time, with the same answer
  /// applied to the host's frequency clusters as the composition does.
  private func poll(_ host: Host) -> ThermalZoneEvaluation {
    host.thermal.pointee.evaluateAndApply(now: host.read { $0.boot }, machine: host.machine)
  }

  private func firmwareTrips() -> [ThermalTrip] {
    [
      ThermalTrip(kind: .passive, millidegrees: 60_000)!,
      ThermalTrip(kind: .hot, millidegrees: 80_000)!,
      ThermalTrip(kind: .critical, millidegrees: 95_000)!,
    ]
  }

  private func firmwareMargins() -> ThermalTripMargins {
    ThermalTripMargins(seriousBelowCritical: 5_000, fairBelowSerious: 5_000)!
  }

  private func registerFirmware(_ host: Host, firstDue: UInt64, pollingMilliseconds: UInt32 = 100)
    -> (zone: UInt64, owner: UInt64)
  {
    let owner = UInt64.max
    let trips = firmwareTrips()
    let zone = trips.withUnsafeBufferPointer {
      host.thermal.pointee.registerFirmwareZone(
        owner: owner, role: .platform, trips: $0, margins: firmwareMargins(),
        pollingMilliseconds: pollingMilliseconds, missedPolls: 2, firstDue: firstDue,
        machine: host.machine)
    }
    return (zone, owner)
  }

  /// §26.4 rule 1: zones "from sensor drivers" reach the kernel's policy,
  /// and rule 2: the service learns the state the kernel has in force.
  func testASensorDriversSamplesDecideTheStateInForce() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)

    // Before the kernel evaluated anything it does not know: Critical.
    let unknown = state(&service)
    XCTAssertEqual(unknown.status, 0)
    XCTAssertEqual(unknown.band, 3)
    XCTAssertFalse(unknown.complete)
    XCTAssertEqual(unknown.at, 0)

    let made = register(&service)
    XCTAssertEqual(made.status, 0)
    let zone = made.first
    XCTAssertNotEqual(zone, 0)
    // A zone with no sample yet is input the kernel lacks.
    XCTAssertEqual(poll(host).band, .critical)
    let waiting = state(&service)
    XCTAssertFalse(waiting.complete)
    XCTAssertEqual([waiting.band, waiting.stale, waiting.zones], [3, 1, 1])

    // The same thresholds the service registered decide each band.
    for (temperature, band) in [(40_000, 0), (60_000, 1), (85_000, 2), (95_000, 3), (-5_000, 0)] {
      XCTAssertEqual(sample(&service, zone, temperature), 0)
      let evaluation = poll(host)
      let seen = state(&service)
      XCTAssertEqual(seen.band, UInt64(band), "\(temperature)")
      XCTAssertTrue(seen.complete)
      XCTAssertEqual([seen.stale, seen.zones], [0, 1])
      XCTAssertEqual(seen.at, host.read { $0.boot })
      XCTAssertEqual(ThermalStateWord.pack(evaluation) & 0xff, seen.band, "what the governors got")
    }

    // The state is the one in force: a hot sample changes nothing until
    // the kernel's poll has applied it.
    XCTAssertEqual(sample(&service, zone, 99_000), 0)
    XCTAssertEqual(state(&service).band, 0)
    _ = poll(host)
    XCTAssertEqual(state(&service).band, 3)
    XCTAssertTrue(state(&service).complete, "critical because a zone is hot")
  }

  /// §26.4 rule 1's first enforcement step: the same evaluation the kernel
  /// keeps in force programs every cluster governor. If its actuator refuses,
  /// the governor denies new dispatch slices rather than running uncapped.
  func testEvaluationProgramsEveryClusterAndActuatorFailureDeniesDispatch() {
    let host = Host(userWords: 512, clusters: 2)
    let resources = Resources(host)
    var service = Service(host, resources)
    let zone = register(&service).first
    XCTAssertEqual(sample(&service, zone, 30_000), 0)

    XCTAssertEqual(poll(host).band, .nominal)
    for index in 0..<2 {
      XCTAssertEqual(host.read { $0.programmedMaximums[index] }, 2_000_000_000)
      XCTAssertEqual(host.frequencyClusters[index].maximumHz, 2_000_000_000)
    }

    XCTAssertEqual(sample(&service, zone, 85_000), 0)
    XCTAssertEqual(poll(host).band, .serious)
    for index in 0..<2 {
      XCTAssertEqual(host.read { $0.programmedMaximums[index] }, 1_000_000_000)
      XCTAssertEqual(host.frequencyClusters[index].band, .serious)
      XCTAssertEqual(host.frequencyClusters[index].maximumHz, 1_000_000_000)
      let enforcement = host.read { $0.thermalEnforcements[UInt32(index)] }
      XCTAssertEqual(enforcement?.measuredBand, .serious)
      XCTAssertEqual(enforcement?.enforcedBand, .serious)
      XCTAssertEqual(enforcement?.frequencyEnforced, true)
    }
    XCTAssertEqual(
      Array(host.read { $0.thermalSteps }.suffix(5)),
      [.program(0), .program(1), .enforce(0), .enforce(1), .observed],
      "frequency is programmed everywhere before enforcement, and observation follows both")
    let observation = host.read { $0.thermalObservations.last }
    XCTAssertEqual(observation?.evaluation.band, .serious)
    XCTAssertEqual(observation?.at, host.read { $0.boot })
    XCTAssertEqual(observation?.infoPublications, host.read { $0.infoPublications })

    host.refuseFrequencyActuator = true
    XCTAssertEqual(sample(&service, zone, 95_000), 0)
    XCTAssertEqual(poll(host).band, .critical)
    XCTAssertEqual(state(&service).band, 3, "the state in force is still the measured input")
    for index in 0..<2 {
      XCTAssertEqual(host.frequencyClusters[index].band, .critical)
      XCTAssertEqual(host.frequencyClusters[index].maximumHz, 0)
    }

    host.refuseFrequencyActuator = false
    _ = poll(host)
    for index in 0..<2 {
      XCTAssertEqual(host.read { $0.programmedMaximums[index] }, 500_000_000)
      XCTAssertEqual(host.frequencyClusters[index].maximumHz, 500_000_000)
    }
  }

  /// Positive frequency evidence is part of enforcement. When hardware has
  /// accepted a ceiling without evidence that the ceiling is in force, the
  /// scheduler receives the next protection step while the power service
  /// still sees the measured thermal state.
  func testMissingFrequencyEvidenceEscalatesEnforcementWithoutChangingVisibleState() {
    let host = Host(userWords: 512, clusters: 2)
    let resources = Resources(host)
    var service = Service(host, resources)
    let zone = register(&service).first
    XCTAssertEqual(sample(&service, zone, 85_000), 0)
    host.frequencyEnforcementEvidence = false

    XCTAssertEqual(poll(host).band, .serious)
    XCTAssertEqual(state(&service).band, 2, "the visible state remains the measured one")
    let round = host.thermal.pointee.propagationRound
    XCTAssertEqual(round?.visibleBand, .serious)
    XCTAssertEqual(round?.frequencyEnforced, 0)
    XCTAssertEqual(round?.escalated, 2)
    for index in 0..<2 {
      let enforcement = host.read { $0.thermalEnforcements[UInt32(index)] }
      XCTAssertEqual(enforcement?.measuredBand, .serious)
      XCTAssertEqual(enforcement?.enforcedBand, .critical)
      XCTAssertEqual(enforcement?.escalated, true)
      XCTAssertEqual(enforcement?.frequencyEnforced, false)
      XCTAssertEqual(enforcement?.thermalHeadroom, false)
    }

    for index in 0..<2 {
      let refresh = host.thermal.pointee.refreshFrequencyEvidence(
        cluster: UInt32(index), ceilingKept: true, machine: host.machine)
      XCTAssertEqual(refresh?.changed, true)
      XCTAssertEqual(refresh?.decision.measuredBand, .serious)
      let enforcement = host.read { $0.thermalEnforcements[UInt32(index)] }
      XCTAssertEqual(enforcement?.enforcedBand, .serious)
      XCTAssertEqual(enforcement?.frequencyEnforced, true)
    }
    XCTAssertEqual(state(&service).band, 2, "later evidence does not invent a thermal state")
  }

  /// The enforced evaluation revises the existing PowerInfo page rather
  /// than reconstructing it: the thermal fields change, the service's
  /// battery and supply facts survive, and the machine's composition-facing
  /// choice supplies the machine-wide CPU throttle.
  func testEvaluationRevisesThePowerPageAfterEnforcement() {
    let host = Host(userWords: 512, clusters: 2)
    let resources = Resources(host)
    var service = Service(host, resources)
    let zone = register(&service).first
    host.read { $0.boot = 33_000 }
    XCTAssertEqual(sample(&service, zone, 85_000), 0)

    XCTAssertEqual(poll(host).band, .serious)
    let revision = host.thermal.pointee.powerPageRevision
    XCTAssertEqual(revision?.band, .serious)
    XCTAssertEqual(revision?.cpuThrottle, 50)
    XCTAssertEqual(revision?.at, 33_000)
    XCTAssertEqual(revision?.published, true)
    let published = readPowerPage(UnsafeRawBufferPointer(host.page))
    XCTAssertEqual(published?.thermal, .serious)
    XCTAssertEqual(published?.cpuThrottle, 50)
    XCTAssertEqual(published?.percent, 71)
    XCTAssertEqual(published?.state, 1)
    XCTAssertEqual(published?.external, 0)
    XCTAssertEqual(published?.timeToEmpty, 3_600)
    XCTAssertEqual(published?.drawMilliwatts, 4_200)
    XCTAssertEqual(published?.updated, 33_000)
    XCTAssertEqual(host.read { $0.infoPublications }, 1)
  }

  /// The System-channel fan-out carries the same visible state that the
  /// kernel stores and enforces. Publication happens after frequency
  /// programming, delivery happens outside the thermal lock, and transitions
  /// before delivery coalesce because pressure is state rather than a journal.
  func testPressureFanoutPublishesTheEnforcedVisibleStateAndCoalesces() {
    let host = Host(userWords: 512, thermalPressure: 4)
    let resources = Resources(host)
    var service = Service(host, resources)
    let first = host.thermal.pointee.registerThermalPressureSubscriber(
      owner: service.client.koid, subscriber: 101)
    let second = host.thermal.pointee.registerThermalPressureSubscriber(owner: 777, subscriber: 202)
    XCTAssertNotEqual(first, 0)
    XCTAssertNotEqual(second, 0)
    let zone = register(&service).first
    XCTAssertEqual(sample(&service, zone, 30_000), 0)

    XCTAssertEqual(poll(host).band, .nominal)
    let nominal = host.thermal.pointee.pressurePublication
    XCTAssertEqual(nominal?.changed, true)
    XCTAssertEqual(nominal?.newlyPending, 2)
    XCTAssertEqual(nominal?.sequence, 1)
    XCTAssertEqual(host.read { $0.programmedMaximums[0] }, 2_000_000_000)

    XCTAssertEqual(sample(&service, zone, 85_000), 0)
    XCTAssertEqual(poll(host).band, .serious)
    let serious = host.thermal.pointee.pressurePublication
    XCTAssertEqual(serious?.changed, true)
    XCTAssertEqual(serious?.newlyPending, 0, "both subscribers were already pending")
    XCTAssertEqual(serious?.sequence, 2)
    XCTAssertEqual(host.read { $0.programmedMaximums[0] }, 1_000_000_000)

    var notices: [(subscriber: UInt64, notice: ThermalPressureNotice)] = []
    let batch = host.thermal.pointee.drainThermalPressure(limit: 8) { subscriber, notice in
      notices.append((subscriber, notice))
      return .delivered
    }
    XCTAssertEqual(batch?.attempted, 2)
    XCTAssertEqual(batch?.delivered, 2)
    XCTAssertEqual(batch?.coalesced, 2)
    XCTAssertEqual(batch?.remaining, 0)
    XCTAssertEqual(Set(notices.map { $0.subscriber }), [101, 202])
    for (_, notice) in notices {
      XCTAssertEqual(notice.band, .serious)
      XCTAssertEqual(notice.sequence, 2)
      XCTAssertEqual(notice.evaluatedAt, host.read { $0.boot })
      XCTAssertTrue(notice.complete)
    }

    _ = poll(host)
    XCTAssertEqual(host.thermal.pointee.pressurePublication?.changed, false)
    let empty = host.thermal.pointee.drainThermalPressure(limit: 8) { _, _ in .delivered }
    XCTAssertEqual(empty?.attempted, 0)
  }

  /// Pressure subscriptions are fixed-capacity kernel state with exact owner
  /// teardown. A waiting channel is retried without blocking other
  /// subscribers, and a dead owner's subscription never receives a later
  /// drain.
  func testPressureSubscriptionsRetryTeardownAndUnregisterExactly() {
    let host = Host(userWords: 512, thermalPressure: 2)
    let resources = Resources(host)
    var service = Service(host, resources)
    let first = host.thermal.pointee.registerThermalPressureSubscriber(owner: 11, subscriber: 101)
    let second = host.thermal.pointee.registerThermalPressureSubscriber(owner: 22, subscriber: 202)
    XCTAssertNotEqual(first, 0)
    XCTAssertNotEqual(second, 0)
    XCTAssertEqual(
      host.thermal.pointee.registerThermalPressureSubscriber(owner: 33, subscriber: 101), 0,
      "a live subscriber cannot be registered twice")
    let zone = register(&service).first
    XCTAssertEqual(sample(&service, zone, 30_000), 0)
    XCTAssertEqual(poll(host).band, .nominal)

    var offered: [UInt64] = []
    let firstBatch = host.thermal.pointee.drainThermalPressure(limit: 2) { subscriber, _ in
      offered.append(subscriber)
      return subscriber == 101 ? .waiting : .delivered
    }
    XCTAssertEqual(offered, [101, 202])
    XCTAssertEqual(firstBatch?.waiting, 1)
    XCTAssertEqual(firstBatch?.delivered, 1)
    XCTAssertEqual(firstBatch?.remaining, 1)

    host.thermal.pointee.processExited(11, machine: host.machine)
    XCTAssertNil(host.thermal.pointee.thermalPressureSubscription(id: first))
    XCTAssertNotNil(host.thermal.pointee.thermalPressureSubscription(id: second))
    let afterExit = host.thermal.pointee.drainThermalPressure(limit: 2) { subscriber, _ in
      offered.append(subscriber)
      return .delivered
    }
    XCTAssertEqual(afterExit?.attempted, 0, "the dead owner's waiting subscription was retired")
    XCTAssertEqual(offered, [101, 202])

    XCTAssertFalse(host.thermal.pointee.unregisterThermalPressureSubscriber(owner: 11, id: second))
    XCTAssertTrue(host.thermal.pointee.unregisterThermalPressureSubscriber(owner: 22, id: second))
    XCTAssertNil(host.thermal.pointee.thermalPressureSubscription(id: second))
  }

  /// §26.4 rule 1's firmware half: a table polling period reaches the
  /// machine's sensor channel, the sample decides the enforced state, an
  /// unavailable read is not invented input, and age turns it Critical.
  func testFirmwarePollSamplesEvaluateAndProgramClusters() {
    let host = Host(userWords: 512, zones: 4, polls: 2, clusters: 2)
    let start = host.read { $0.boot }
    let registered = registerFirmware(host, firstDue: start)
    let zone = registered.zone
    XCTAssertNotEqual(zone, 0)
    XCTAssertEqual(host.thermal.pointee.nextFirmwarePollDue, start)
    host.read { $0.firmwareTemperatures[zone] = 30_000 }

    let first = host.thermal.pointee.pollFirmwareAndApply(
      now: start, limit: 4, machine: host.machine)
    XCTAssertEqual(
      [first.batch.expirations, first.batch.recorded, first.batch.unavailable, first.batch.dropped],
      [1, 1, 0, 0])
    XCTAssertEqual(first.evaluation.band, .nominal)
    XCTAssertTrue(first.evaluation.complete)
    XCTAssertEqual(first.nextDue, start + 100_000_000)
    XCTAssertEqual(host.read { $0.firmwareSensorReads.first?.zone }, zone)
    XCTAssertEqual(host.read { $0.firmwareSensorReads.first?.owner }, registered.owner)
    XCTAssertEqual(host.read { $0.programmedMaximums[0] }, 2_000_000_000)
    let firstObservation = host.read { $0.thermalObservations.last }
    XCTAssertEqual(firstObservation?.evaluation, first.evaluation)
    XCTAssertEqual(firstObservation?.at, start)

    let secondTime = start + 100_000_000
    host.read { $0.boot = secondTime }
    host.read { $0.firmwareTemperatures[zone] = 85_000 }
    let second = host.thermal.pointee.pollFirmwareAndApply(
      now: secondTime, limit: 4, machine: host.machine)
    XCTAssertEqual(second.batch.recorded, 1)
    XCTAssertEqual(second.evaluation.band, .serious)
    XCTAssertEqual(host.read { $0.programmedMaximums[0] }, 1_000_000_000)

    host.read { _ = $0.firmwareTemperatures.removeValue(forKey: zone) }
    let unavailableTime = start + 200_000_000
    host.read { $0.boot = unavailableTime }
    let unavailable = host.thermal.pointee.pollFirmwareAndApply(
      now: unavailableTime, limit: 4, machine: host.machine)
    XCTAssertEqual(unavailable.batch.unavailable, 1)
    XCTAssertEqual(unavailable.evaluation.band, .serious, "the last fresh sample still counts")

    let staleTime = secondTime + 200_000_000 + 1
    host.read { $0.boot = staleTime }
    let stale = host.thermal.pointee.pollFirmwareAndApply(
      now: staleTime, limit: 4, machine: host.machine)
    XCTAssertEqual(stale.evaluation.band, .critical)
    XCTAssertFalse(stale.evaluation.complete)
    XCTAssertEqual(host.read { $0.programmedMaximums[0] }, 500_000_000)
    XCTAssertEqual(host.read { $0.thermalObservations.count }, 4)
    XCTAssertEqual(host.read { $0.thermalObservations.last?.evaluation }, stale.evaluation)
    XCTAssertEqual(host.read { $0.thermalObservations.last?.at }, staleTime)

    XCTAssertEqual(
      host.thermal.pointee.remove(owner: registered.owner - 1, zone: zone, machine: host.machine),
      .notFound)
    XCTAssertNotNil(host.thermal.pointee.nextFirmwarePollDue, "a wrong owner stops no poll")
    XCTAssertEqual(
      host.thermal.pointee.remove(owner: registered.owner, zone: zone, machine: host.machine),
      .done)
    XCTAssertNil(host.thermal.pointee.nextFirmwarePollDue)
  }

  func testAFullKernelPollTableRollsBackTheFirmwareZone() {
    let host = Host(userWords: 512, zones: 2, polls: 1, clusters: 1)
    let start = host.read { $0.boot }
    let first = registerFirmware(host, firstDue: start)
    XCTAssertNotEqual(first.zone, 0)
    XCTAssertEqual(registerFirmware(host, firstDue: start).zone, 0)
    host.firmwareTemperature = 30_000
    let outcome = host.thermal.pointee.pollFirmwareAndApply(
      now: start, limit: 1, machine: host.machine)
    XCTAssertEqual(outcome.batch.recorded, 1)
    XCTAssertEqual(outcome.evaluation.zoneCount, 1, "the refused second zone was rolled back")
  }

  /// The thermal poll timer is programmed from the announced deadline
  /// exactly: registration announces the first due instant, a later or
  /// rolled-back registration moves nothing, each serviced batch re-announces
  /// the period boundary the entry coalesced to, and removing the last entry
  /// disarms the timer. The composition never reads `nextFirmwarePollDue`
  /// to keep its timer correct.
  func testFirmwarePollDeadlineIsAnnouncedExactlyWhenItMoves() {
    let host = Host(userWords: 512, zones: 4, polls: 3, clusters: 1)
    let start = host.read { $0.boot }
    XCTAssertEqual(host.read { $0.thermalPollDeadlines }, [], "nothing polled before boot registration")

    // A firstDue in the future so a later registration can move the head
    // in either direction: the first registration announces, a later one
    // does not, an earlier one moves the head to its own instant.
    let trips = firmwareTrips()
    func register(_ firstDue: UInt64) -> UInt64 {
      trips.withUnsafeBufferPointer {
        host.thermal.pointee.registerFirmwareZone(
          owner: UInt64.max, role: .platform, trips: $0, margins: firmwareMargins(),
          pollingMilliseconds: 100, missedPolls: 2, firstDue: firstDue,
          machine: host.machine)
      }
    }
    let first = register(start + 100_000_000)
    XCTAssertNotEqual(first, 0)
    XCTAssertEqual(host.read { $0.thermalPollDeadlines }, [start + 100_000_000])
    let latest = register(start + 250_000_000)
    XCTAssertNotEqual(latest, 0)
    let earliest = register(start + 20_000_000)
    XCTAssertNotEqual(earliest, 0)
    XCTAssertEqual(
      host.read { $0.thermalPollDeadlines },
      [start + 100_000_000, start + 20_000_000],
      "only the registration that moved the earliest instant announced")
    XCTAssertEqual(register(start), 0, "the table of three is full")
    XCTAssertEqual(
      host.read { $0.thermalPollDeadlines.count }, 2, "a rolled-back registration announces nothing")

    // Firing at the head instant services only what is due and re-announces
    // the head the batch left behind.
    host.firmwareTemperature = 30_000
    let fired = host.thermal.pointee.pollFirmwareAndApply(
      now: start + 20_000_000, limit: 4, machine: host.machine)
    XCTAssertEqual(fired.batch.expirations, 1)
    XCTAssertEqual(
      host.read { $0.thermalPollDeadlines },
      [start + 100_000_000, start + 20_000_000, start + 100_000_000],
      "the first zone's first read is earliest again")

    // Firing late services every due entry once and coalesces each missed
    // period to its next future boundary; the timer is programmed for the
    // earliest of those boundaries, never a missed instant.
    // first: start+100 boundaries, next future start+400; latest: start+250
    // boundaries, next future start+450; earliest: start+20 boundaries,
    // next future start+420.
    let late = start + 370_000_000
    let coalesced = host.thermal.pointee.pollFirmwareAndApply(now: late, limit: 4, machine: host.machine)
    XCTAssertEqual(coalesced.batch.expirations, 3)
    XCTAssertEqual(coalesced.batch.recorded, 3)
    XCTAssertEqual(coalesced.nextDue, start + 400_000_000)
    XCTAssertEqual(
      host.read { $0.thermalPollDeadlines.last }, start + 400_000_000,
      "the timer is programmed for the coalesced boundary, not a missed one")

    // Removing a zone that is not earliest moves nothing; removing the
    // earliest re-announces the new head; removing the last entry disarms
    // the timer with UInt64.max.
    let beforeRemovals = host.read { $0.thermalPollDeadlines.count }
    XCTAssertEqual(
      host.thermal.pointee.remove(owner: UInt64.max, zone: latest, machine: host.machine), .done)
    XCTAssertEqual(
      host.read { $0.thermalPollDeadlines.count }, beforeRemovals,
      "the head was not the removed zone")
    XCTAssertEqual(
      host.thermal.pointee.remove(owner: UInt64.max, zone: first, machine: host.machine), .done)
    XCTAssertEqual(
      host.read { $0.thermalPollDeadlines.last }, start + 420_000_000,
      "the next earliest entry's boundary is now programmed")
    XCTAssertEqual(
      host.thermal.pointee.remove(owner: UInt64.max, zone: earliest, machine: host.machine), .done)
    XCTAssertEqual(host.read { $0.thermalPollDeadlines.last }, .max, "no poll entry: disarmed")
  }

  /// Owner teardown drops the owner's poll entries and announces the moved
  /// deadline in the same serialization, so the timer never fires for a
  /// zone whose owner is gone.
  func testProcessExitReannouncesThePollDeadline() {
    let host = Host(userWords: 512, zones: 4, polls: 2, clusters: 1)
    let start = host.read { $0.boot }
    let registered = registerFirmware(host, firstDue: start)
    XCTAssertNotEqual(registered.zone, 0)
    XCTAssertEqual(host.read { $0.thermalPollDeadlines }, [start])

    host.thermal.pointee.processExited(registered.owner, machine: host.machine)
    XCTAssertNil(host.thermal.pointee.nextFirmwarePollDue)
    XCTAssertEqual(host.read { $0.thermalPollDeadlines }, [start, .max])

    host.thermal.pointee.processExited(7, machine: host.machine)
    XCTAssertEqual(
      host.read { $0.thermalPollDeadlines.count }, 2, "an owner with no entries announces nothing")
  }

  /// A sample is as old as the Boot clock says: one that outlives its
  /// zone's window is no input.
  func testASampleOlderThanItsWindowIsNotUsed() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    let zone = register(&service, staleAfter: 500).first
    XCTAssertEqual(sample(&service, zone, 30_000), 0)
    host.read { $0.boot += 500 }
    XCTAssertEqual(poll(host).band, .nominal)
    host.read { $0.boot += 1 }
    XCTAssertEqual(poll(host).band, .critical)
    let stale = state(&service)
    XCTAssertFalse(stale.complete)
    XCTAssertEqual(stale.stale, 1)
    // A new sample is stamped with the time it arrives.
    XCTAssertEqual(sample(&service, zone, 30_000), 0)
    host.read { $0.boot += 400 }
    XCTAssertEqual(poll(host).band, .nominal)
  }

  /// §26.4 rule 3: skin zones apply on a handheld and only there.
  func testASkinZoneCountsOnAHandheld() {
    for (form, handheld) in [(MachineForm.handset, true), (.desktop, false)] {
      let host = Host(userWords: 512, form: form)
      let resources = Resources(host)
      var service = Service(host, resources)
      let board = register(&service).first
      XCTAssertEqual(sample(&service, board, 30_000), 0)
      // A handheld with no skin zone is not known to be safe to hold.
      XCTAssertEqual(poll(host).band, handheld ? .critical : .nominal)
      let skin = register(&service, role: 1, fair: 38_000, serious: 42_000, critical: 45_000).first
      XCTAssertEqual(sample(&service, skin, 43_000), 0)
      XCTAssertEqual(poll(host).band, handheld ? .serious : .nominal)
      XCTAssertEqual(state(&service).zones, handheld ? 2 : 1)
    }
  }

  func testARemovedZoneIsNoLongerInputAndItsNameIsDead() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    let cool = register(&service).first
    let hot = register(&service).first
    XCTAssertEqual(sample(&service, cool, 30_000), 0)
    XCTAssertEqual(sample(&service, hot, 90_000), 0)
    XCTAssertEqual(poll(host).band, .serious)
    XCTAssertEqual(remove(&service, hot), 0)
    XCTAssertEqual(poll(host).band, .nominal)
    XCTAssertEqual(state(&service).zones, 1)
    XCTAssertEqual(sample(&service, hot, 20_000), status(20))
    XCTAssertEqual(remove(&service, hot), status(20))
    // The slot is used again under a new name; the old one stays dead.
    let again = register(&service).first
    XCTAssertNotEqual(again, hot)
    XCTAssertEqual(sample(&service, hot, 20_000), status(20))
    XCTAssertEqual(sample(&service, again, 20_000), 0)
  }

  /// A zone belongs to the process that registered it and goes with it.
  func testZonesAreTheirServicesAndGoWhenItExits() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    var successor = Service(host, resources)
    let zone = register(&service).first
    XCTAssertEqual(sample(&service, zone, 30_000), 0)
    // Another holder of the resource cannot speak for that zone.
    XCTAssertEqual(sample(&successor, zone, 99_000), status(20))
    XCTAssertEqual(remove(&successor, zone), status(20))
    XCTAssertEqual(poll(host).band, .nominal)

    let other = register(&successor).first
    XCTAssertEqual(sample(&successor, other, 30_000), 0)
    host.thermal.pointee.processExited(service.client.koid, machine: host.machine)
    XCTAssertEqual(sample(&service, zone, 30_000), status(20))
    XCTAssertEqual(poll(host).zoneCount, 1, "the successor's zone stays")
    XCTAssertEqual(sample(&successor, other, 31_000), 0)
    // With the last zone gone the kernel has no input: Critical.
    host.thermal.pointee.processExited(successor.client.koid, machine: host.machine)
    XCTAssertEqual(poll(host).band, .critical)
    XCTAssertFalse(state(&service).complete)
  }

  /// Firmware's zones and a sensor driver's are one policy input.
  func testFirmwareZonesAndSensorZonesAreEvaluatedTogether() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    let registered = registerFirmware(host, firstDue: 0, pollingMilliseconds: 0)
    let firmware = registered.zone
    XCTAssertNotEqual(firmware, 0)
    let now = host.read { $0.boot }
    XCTAssertEqual(
      host.thermal.pointee.record(
        owner: registered.owner, zone: firmware, millidegrees: 72_000, bootTime: { now }),
      .done)
    let sensor = register(&service).first
    XCTAssertEqual(sample(&service, sensor, 30_000), 0)
    XCTAssertEqual(poll(host).band, .fair, "the hotter of the two")
    XCTAssertEqual(state(&service).zones, 2)
    // The service does not speak for the kernel's zone.
    XCTAssertEqual(sample(&service, firmware, 20_000), status(20))
    XCTAssertEqual(remove(&service, firmware), status(20))
    XCTAssertEqual(sample(&service, sensor, 81_000), 0)
    XCTAssertEqual(poll(host).band, .serious)
  }

  func testAFullTableRefusesAZoneAndKeepsTheOthers() {
    let host = Host(userWords: 512, zones: 3)
    let resources = Resources(host)
    var service = Service(host, resources)
    var zones: [UInt64] = []
    for _ in 0..<3 {
      let made = register(&service)
      XCTAssertEqual(made.status, 0)
      zones.append(made.first)
    }
    XCTAssertEqual(Set(zones).count, 3)
    XCTAssertEqual(register(&service).status, status(30))
    for zone in zones { XCTAssertEqual(sample(&service, zone, 30_000), 0) }
    XCTAssertEqual(poll(host).zoneCount, 3)
    XCTAssertEqual(remove(&service, zones[1]), 0)
    XCTAssertEqual(register(&service).status, 0)
  }

  func testMalformedReportsAreRefusedWithNothingChanged() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    let zone = register(&service).first
    XCTAssertEqual(sample(&service, zone, 30_000), 0)

    // Thresholds that do not rise, a role there is none of, no window, the
    // window of an event channel, a temperature no sensor states.
    XCTAssertEqual(register(&service, fair: 80_000, serious: 80_000).status, status(1))
    XCTAssertEqual(register(&service, serious: 96_000).status, status(1))
    XCTAssertEqual(register(&service, role: 2).status, status(1))
    XCTAssertEqual(register(&service, role: 1 << 32).status, status(1))
    XCTAssertEqual(register(&service, staleAfter: 0).status, status(1))
    XCTAssertEqual(register(&service, staleAfter: .max).status, status(1))
    XCTAssertEqual(register(&service, critical: Int(Int32.max) + 1).status, status(1))
    XCTAssertEqual(sample(&service, zone, Int(Int32.min) - 1), status(1))
    XCTAssertEqual(sample(&service, 0, 30_000), status(1))
    XCTAssertEqual(remove(&service, 0), status(1))
    // The wrong number of words.
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerRecordThermalSample, [service.power, zone]).status,
      status(1))
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerThermalState, [service.power, 0]).status, status(1))

    let evaluation = poll(host)
    XCTAssertEqual(evaluation.zoneCount, 1, "no refused registration made a zone")
    XCTAssertEqual(evaluation.band, .nominal, "no refused sample was recorded")
  }

  /// §9.4: only the holder of the `Power` resource reports and reads.
  func testOnlyTheRegisteredPowerResourceIsAuthority() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    let zone = register(&service).first
    XCTAssertEqual(sample(&service, zone, 30_000), 0)
    _ = poll(host)

    let clock = service.client.install(resources.clock, rights: ResourceDirectory.maximumRights)
    let blind = service.client.install(resources.power, rights: TarwinRights.transfer)
    let memory = service.client.install(host.other(), rights: TarwinRights.inspect)
    for (handle, code) in [(clock, 4), (blind, 4), (memory, 3), (0x7fff_0000, 2)] as [(UInt64, UInt64)] {
      XCTAssertEqual(register(&service, handle: handle).status, status(code))
      XCTAssertEqual(sample(&service, zone, 99_000, handle: handle), status(code))
      XCTAssertEqual(remove(&service, zone, handle: handle), status(code))
      let refused = state(&service, handle: handle)
      XCTAssertEqual(refused.status, status(code))
    }
    let evaluation = poll(host)
    XCTAssertEqual(evaluation.zoneCount, 1)
    XCTAssertEqual(evaluation.band, .nominal, "a refused report changes nothing")
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one sample, one read of the state in force and one
  /// registration with its removal, with `population` zones registered: the
  /// fastest of equal batches.
  private func measure(population: Int) -> (sample: Double, state: Double, zone: Double) {
    let failed = (Double.infinity, Double.infinity, Double.infinity)
    let host = Host(userWords: 512, zones: population + 8)
    host.recording = false
    let resources = Resources(host)
    var service = Service(host, resources)
    var zones: [UInt64] = []
    for _ in 0..<population {
      let made = register(&service)
      guard made.status == 0 else {
        XCTFail("the standing zones could not be registered")
        return failed
      }
      zones.append(made.first)
      _ = sample(&service, made.first, 30_000)
    }
    _ = poll(host)
    let rounds = 2_000
    var best: (UInt64, UInt64, UInt64) = (.max, .max, .max)
    for _ in 0..<12 {
      var start = Self.nanoseconds()
      for round in 0..<rounds {
        let zone = zones[(round &* 7919) % population]
        guard sample(&service, zone, 30_000 + round) == 0 else {
          XCTFail("a sample was refused")
          return failed
        }
      }
      best.0 = min(best.0, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard service.calls.call(TarwinCall.powerThermalState, [service.power]).status == 0 else {
          XCTFail("the state was refused")
          return failed
        }
      }
      best.1 = min(best.1, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        let made = register(&service)
        guard made.status == 0, remove(&service, made.first) == 0 else {
          XCTFail("a zone could not come and go")
          return failed
        }
      }
      best.2 = min(best.2, Self.nanoseconds() - start)
    }
    return (
      Double(best.0) / Double(rounds), Double(best.1) / Double(rounds),
      Double(best.2) / Double(rounds)
    )
  }

  /// Nanoseconds for one evaluation and cluster application with two live
  /// zones in a table of `capacity` slots. Empty fixed capacity and the zones'
  /// update history must stay out of the timer path.
  private func measureEvaluation(capacity: Int) -> Double {
    let host = Host(userWords: 512, zones: capacity, clusters: 2)
    host.recording = false
    let resources = Resources(host)
    var service = Service(host, resources)
    for _ in 0..<2 {
      let zone = register(&service, staleAfter: 100_000).first
      guard zone != 0, sample(&service, zone, 30_000) == 0 else {
        XCTFail("the live zones could not be registered")
        return .infinity
      }
    }
    _ = poll(host)
    let rounds = 2_000
    var best = UInt64.max
    for _ in 0..<10 {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        host.read { $0.boot += 1 }
        let evaluation = host.thermal.pointee.evaluateAndApply(
          now: host.read { $0.boot }, machine: host.machine)
        guard evaluation.zoneCount == 2 else {
          XCTFail("the evaluation lost its live zones")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return Double(best) / Double(rounds)
  }

  func testThermalEvaluationAndApplicationDoesNotSlowDownWithTableCapacity() {
    let small = measureEvaluation(capacity: 16)
    let large = measureEvaluation(capacity: 4096)
    print("thermal evaluation+apply ns/op with capacity 16 and 4096: \(small) \(large)")
    XCTAssertLessThan(large, small * 6 + 2_000)
  }

  /// Nanoseconds for one kernel firmware registration, due sample,
  /// evaluation/application and removal. Empty fixed capacity must stay out
  /// of the timer path.
  private func measureFirmwarePoll(capacity: Int) -> Double {
    let host = Host(userWords: 512, zones: capacity, polls: capacity, clusters: 2)
    host.recording = false
    host.firmwareTemperature = 30_000
    let rounds = 1_000
    var best = UInt64.max
    for _ in 0..<8 {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        let registered = registerFirmware(host, firstDue: 1)
        guard registered.zone != 0 else {
          XCTFail("a firmware zone could not be registered")
          return .infinity
        }
        let outcome = host.thermal.pointee.pollFirmwareAndApply(
          now: host.read { $0.boot }, limit: 1, machine: host.machine)
        guard outcome.batch.recorded == 1, outcome.evaluation.zoneCount == 1,
          host.thermal.pointee.remove(
            owner: registered.owner, zone: registered.zone, machine: host.machine) == .done
        else {
          XCTFail("a firmware poll could not complete and roll back")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return Double(best) / Double(rounds)
  }

  func testFirmwarePollKernelPathDoesNotSlowDownWithTableCapacity() {
    let small = measureFirmwarePoll(capacity: 16)
    let large = measureFirmwarePoll(capacity: 4096)
    print("firmware thermal kernel poll ns/op with capacity 16 and 4096: \(small) \(large)")
    XCTAssertLessThan(large, small * 6 + 2_000)
  }

  func testThermalCallsDoNotSlowDownWithTheNumberOfZones() {
    let small = measure(population: 16)
    let large = measure(population: 4096)
    print(
      "thermal service ns/op with 16 and 4096 zones: sample \(small.sample) \(large.sample), "
        + "state \(small.state) \(large.state), register+remove \(small.zone) \(large.zone)")
    // 256 times the zones; a walk of the table would cost far more.
    XCTAssertLessThan(large.sample, small.sample * 6 + 2_000)
    XCTAssertLessThan(large.state, small.state * 6 + 2_000)
    XCTAssertLessThan(large.zone, small.zone * 6 + 2_000)
  }
}
