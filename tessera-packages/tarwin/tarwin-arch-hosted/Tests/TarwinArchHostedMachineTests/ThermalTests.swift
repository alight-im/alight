import Foundation
import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// The members of `ThermalTrip` in tarwin-power that a composition fills
/// from a hosted trip, restated so the port proves the shape without
/// importing them.
protocol ThermalTripShape {
  associatedtype Kind: RawRepresentable where Kind.RawValue == UInt8
  var kind: Kind { get }
  var millidegrees: Int { get }
}

extension HostedThermalTrip: ThermalTripShape {}

private let start: UInt64 = 1_000_000
/// One second of counter ticks: the zones' time constant.
private let second: UInt64 = 1_000_000_000

final class ThermalTests: XCTestCase {
  private func waitUntil(_ condition: () -> Bool) {
    while !condition() { usleep(100) }
  }

  /// Two efficiency CPUs at 0.5 W or 1 W each, two performance CPUs at
  /// 2 W or 4 W each. Zone 0 senses the performance cluster, zone 1 the
  /// efficiency cluster, zone 2 (skin) both.
  private func machine(
    shutdown: Int? = nil, latency: UInt64 = 0, domain: HostedResetDomain? = nil
  ) throws -> HostedMachine {
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 4, counter: .manual(start: start), resetDomain: domain))
    let little = [
      try XCTUnwrap(HostedOperatingPoint(hz: 1_000, capacity: 100, powerMicrowatts: 500_000)),
      try XCTUnwrap(HostedOperatingPoint(hz: 2_000, capacity: 200, powerMicrowatts: 1_000_000)),
    ]
    let big = [
      try XCTUnwrap(HostedOperatingPoint(hz: 1_500, capacity: 400, powerMicrowatts: 2_000_000)),
      try XCTUnwrap(HostedOperatingPoint(hz: 3_000, capacity: 800, powerMicrowatts: 4_000_000)),
    ]
    XCTAssertTrue(machine.installClusters([
      HostedClusterDescription(cpus: 0..<2, points: little, transitionLatency: latency, bootPoint: 1),
      HostedClusterDescription(cpus: 2..<4, points: big, transitionLatency: latency, bootPoint: 1),
    ]))
    XCTAssertTrue(machine.installThermalZones([
      HostedThermalZoneDescription(
        ambientMillidegrees: 30_000, sources: [HostedHeatSource(cluster: 1, millidegreesPerWatt: 10_000)],
        timeConstant: second,
        trips: [
          HostedThermalTrip(kind: .passive, millidegrees: 70_000),
          HostedThermalTrip(kind: .critical, millidegrees: 100_000),
        ], shutdownMillidegrees: shutdown),
      HostedThermalZoneDescription(
        ambientMillidegrees: 30_000, sources: [HostedHeatSource(cluster: 0, millidegreesPerWatt: 10_000)],
        timeConstant: 0),
      HostedThermalZoneDescription(
        role: .skin, ambientMillidegrees: 25_000,
        sources: [
          HostedHeatSource(cluster: 0, millidegreesPerWatt: 2_000),
          HostedHeatSource(cluster: 1, millidegreesPerWatt: 1_000),
        ], timeConstant: 4 * second),
    ]))
    return machine
  }

  /// Runs `cpus` on threads of their own, executing and taking what is
  /// delivered to them until the returned flag is set.
  private func spin(_ machine: HostedMachine, cpus: Range<Int>) throws -> (Flag, [HostedCPUThread]) {
    let done = Flag()
    let threads = try cpus.map { cpu in
      try XCTUnwrap(machine.start(cpu: cpu) {
        while !done.isSet {
          machine.pollInterrupts()
          usleep(50)
        }
      })
    }
    return (done, threads)
  }

  private func finish(_ running: (Flag, [HostedCPUThread])) {
    running.0.set()
    for thread in running.1 { thread.join() }
  }

  func testZonesAreDescribedOnceAfterTheClustersAndOnlyWhenWellFormed() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: start)))
    let good = HostedThermalZoneDescription(
      ambientMillidegrees: 20_000, sources: [HostedHeatSource(cluster: 0, millidegreesPerWatt: 1)],
      timeConstant: 10)
    XCTAssertFalse(machine.installThermalZones([good]), "no clusters yet")
    XCTAssertNil(machine.clusterPower(0))
    XCTAssertNil(machine.clusterEnergyMicrojoules(0))
    let point = try XCTUnwrap(HostedOperatingPoint(hz: 1, capacity: 1, powerMicrowatts: 1))
    XCTAssertTrue(machine.installClusters([HostedClusterDescription(cpus: 0..<2, points: [point])]))

    func refused(_ zone: HostedThermalZoneDescription, _ why: String) {
      XCTAssertFalse(machine.installThermalZones([zone]), why)
      XCTAssertEqual(machine.thermalZoneCount, 0, why)
      XCTAssertNil(machine.temperature(zone: 0), why)
    }
    XCTAssertFalse(machine.installThermalZones([]), "no zones")
    XCTAssertFalse(
      machine.installThermalZones([HostedThermalZoneDescription](
        repeating: good, count: HostedMachine.maximumThermalZoneCount + 1)), "too many zones")
    refused(HostedThermalZoneDescription(ambientMillidegrees: 0, sources: [], timeConstant: 1), "no source")
    refused(
      HostedThermalZoneDescription(
        ambientMillidegrees: 0, sources: [HostedHeatSource(cluster: 1, millidegreesPerWatt: 1)],
        timeConstant: 1), "no such cluster")
    refused(
      HostedThermalZoneDescription(
        ambientMillidegrees: 0, sources: [good.sources[0], good.sources[0]], timeConstant: 1),
      "a cluster twice")
    refused(
      HostedThermalZoneDescription(ambientMillidegrees: -300_000, sources: good.sources, timeConstant: 1),
      "colder than absolute zero")
    refused(
      HostedThermalZoneDescription(
        ambientMillidegrees: 0, sources: good.sources, timeConstant: 1,
        trips: [HostedThermalTrip(kind: .hot, millidegrees: -300_000)]), "an impossible trip")
    refused(
      HostedThermalZoneDescription(
        ambientMillidegrees: 0, sources: good.sources, timeConstant: 1,
        trips: [HostedThermalTrip](
          repeating: HostedThermalTrip(kind: .hot, millidegrees: 1),
          count: HostedMachine.maximumThermalTripCount + 1)), "too many trips")
    refused(
      HostedThermalZoneDescription(
        ambientMillidegrees: 40_000, sources: good.sources, timeConstant: 1, shutdownMillidegrees: 40_000),
      "shut down at ambient")

    XCTAssertTrue(machine.installThermalZones([good]))
    XCTAssertEqual(machine.thermalZoneCount, 1)
    XCTAssertEqual(machine.thermalZone(0), good)
    XCTAssertNil(machine.thermalZone(1))
    XCTAssertNil(machine.temperature(zone: 1))
    XCTAssertFalse(machine.installThermalZones([good]), "only once")
  }

  func testOnlyACPUThatExecutesDrawsPower() throws {
    let machine = try machine()
    XCTAssertEqual(machine.clusterPower(1), 0, "nothing is online")
    XCTAssertEqual(machine.clusterDrawingCPUCount(1), 0)

    let one = try spin(machine, cpus: 2..<3)
    XCTAssertEqual(machine.clusterPower(1), 4_000_000)
    XCTAssertEqual(machine.clusterPower(0), 0, "the other cluster's CPUs are offline")
    let both = try spin(machine, cpus: 3..<4)
    XCTAssertEqual(machine.clusterPower(1), 8_000_000)
    // The cluster's point is what each of them draws.
    machine.requestFrequency(cluster: 1, hz: 1_500)
    XCTAssertEqual(machine.clusterPower(1), 4_000_000)
    finish(both)
    XCTAssertEqual(machine.clusterPower(1), 2_000_000)
    finish(one)
    XCTAssertEqual(machine.clusterPower(1), 0)

    // A CPU that waits draws nothing until something wakes it.
    let woken = Flag()
    let leave = Flag()
    let waiter = try XCTUnwrap(machine.start(cpu: 0) {
      machine.waitForInterrupt()
      woken.set()
      while !leave.isSet { usleep(50) }
    })
    waitUntil { machine.clusterDrawingCPUCount(0) == 0 }
    XCTAssertEqual(machine.clusterPower(0), 0)
    XCTAssertFalse(woken.isSet)
    machine.sendReschedule(to: 0)
    waitUntil { woken.isSet }
    XCTAssertEqual(machine.clusterPower(0), 1_000_000)
    leave.set()
    waiter.join()

    // So does one in an idle state, until it has come out of it.
    let idle = try XCTUnwrap(HostedIdleState(
      entryLatency: 0, wakeLatency: 100, minResidency: 0, localTimerStops: false, losesContext: false))
    XCTAssertTrue(machine.installIdleStates([.architectural, idle], cpus: 1..<2))
    let out = Flag()
    let sleeper = try XCTUnwrap(machine.start(cpu: 1) {
      _ = machine.enterIdleState(1)
      out.set()
    })
    waitUntil { machine.currentIdleState(cpu: 1) == 1 }
    XCTAssertEqual(machine.clusterPower(0), 0)
    machine.sendReschedule(to: 1)
    usleep(5_000)
    XCTAssertEqual(machine.clusterPower(0), 0, "still coming out of the state")
    XCTAssertFalse(out.isSet)
    machine.advanceCounter(by: 100)
    sleeper.join()
  }

  func testCPUsAlreadyRunningWhenTheClustersAreDescribedAreCounted() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: start)))
    let done = Flag()
    let thread = try XCTUnwrap(machine.start(cpu: 1) { while !done.isSet { usleep(50) } })
    let point = try XCTUnwrap(HostedOperatingPoint(hz: 1, capacity: 1, powerMicrowatts: 7))
    XCTAssertTrue(machine.installClusters([HostedClusterDescription(cpus: 0..<2, points: [point])]))
    XCTAssertEqual(machine.clusterDrawingCPUCount(0), 1)
    XCTAssertEqual(machine.clusterPower(0), 7)
    done.set()
    thread.join()
    XCTAssertEqual(machine.clusterPower(0), 0)
  }

  /// Section 26.5: the meter is what the kernel's estimate, the energy
  /// model's power at each point times the run time at it, must add up to.
  func testTheEnergyMeterIsThePowerOfEachPointOverTheTimeRunAtIt() throws {
    let machine = try machine(latency: second / 2)
    XCTAssertEqual(machine.clusterEnergyMicrojoules(1), 0)
    machine.advanceCounter(by: second)
    XCTAssertEqual(machine.clusterEnergyMicrojoules(1), 0, "nothing ran")

    let running = try spin(machine, cpus: 2..<4)
    let points = try XCTUnwrap(machine.operatingPoints(cluster: 1))
    let before = try XCTUnwrap(machine.operatingPointResidency(cluster: 1))
    machine.advanceCounter(by: second)
    // The change takes half a second: the old point is paid for until then.
    machine.requestFrequency(cluster: 1, hz: 1_500)
    machine.advanceCounter(by: 2 * second)
    let after = try XCTUnwrap(machine.operatingPointResidency(cluster: 1))
    var femtojoules: UInt64 = 0
    for point in points.indices {
      femtojoules += (after[point] - before[point]) * UInt64(points[point].powerMicrowatts) * 2
    }
    XCTAssertEqual(machine.clusterEnergyMicrojoules(1), femtojoules / 1_000_000_000)
    XCTAssertEqual(after[1] - before[1], second + second / 2)
    XCTAssertEqual(machine.clusterEnergyMicrojoules(0), 0, "the other cluster ran nothing")

    // Reading the meter, or anything else, does not move it.
    let reading = machine.clusterEnergyMicrojoules(1)
    _ = machine.temperature(zone: 0)
    _ = machine.clusterFrequency(1)
    XCTAssertEqual(machine.clusterEnergyMicrojoules(1), reading)
    finish(running)
    machine.advanceCounter(by: second)
    XCTAssertEqual(machine.clusterEnergyMicrojoules(1), reading, "nor does time with nothing running")
  }

  func testAZoneWarmsTowardsWhatItsClustersPowerSettlesAt() throws {
    let machine = try machine()
    XCTAssertEqual(machine.temperature(zone: 0), 30_000, "ambient with nothing running")
    machine.advanceCounter(by: 10 * second)
    XCTAssertEqual(machine.temperature(zone: 0), 30_000)

    let running = try spin(machine, cpus: 2..<4)
    defer { finish(running) }
    // 8 W at 10 degrees a watt.
    XCTAssertEqual(machine.settledTemperature(zone: 0), 110_000)
    XCTAssertEqual(machine.temperature(zone: 0), 30_000, "heat takes time")
    var last = 30_000
    for _ in 0..<10 {
      machine.advanceCounter(by: second / 10)
      let now = try XCTUnwrap(machine.temperature(zone: 0))
      XCTAssertGreaterThan(now, last)
      XCTAssertLessThan(now, 110_000)
      last = now
    }
    // One time constant covers all but 1/e of the way.
    let covered = Double(last - 30_000) / 80_000
    XCTAssertEqual(covered, 1 - exp(-1), accuracy: 0.001)
    machine.advanceCounter(by: 30 * second)
    XCTAssertEqual(machine.temperature(zone: 0), 110_000, "settled")
    machine.advanceCounter(by: 30 * second)
    XCTAssertEqual(machine.temperature(zone: 0), 110_000)
  }

  func testWhatASensorReadsDoesNotDependOnWhenItWasReadBefore() throws {
    let watched = try machine()
    let unwatched = try machine()
    let first = try spin(watched, cpus: 2..<4)
    let second2 = try spin(unwatched, cpus: 2..<4)
    defer {
      finish(first)
      finish(second2)
    }
    for step in 0..<50 {
      watched.advanceCounter(by: second / 20)
      _ = watched.temperature(zone: 0)
      _ = watched.temperature(zone: 2)
      _ = watched.clusterFrequency(1)
      if step == 20 {
        watched.requestFrequency(cluster: 1, hz: 1_500)
        unwatched.advanceCounter(by: 21 * (second / 20))
        unwatched.requestFrequency(cluster: 1, hz: 1_500)
      }
    }
    unwatched.advanceCounter(by: 29 * (second / 20))
    XCTAssertEqual(watched.counter(), unwatched.counter())
    XCTAssertEqual(watched.temperature(zone: 0), unwatched.temperature(zone: 0))
    XCTAssertEqual(watched.temperature(zone: 2), unwatched.temperature(zone: 2))
  }

  /// Section 26.4 rule 1: what the policy does about heat is felt by the
  /// sensor. A frequency cap cools the zone to what the lower point
  /// settles at, and CPUs left idle cool it to ambient.
  func testCappingTheFrequencyAndIdlingCoolAZone() throws {
    let machine = try machine(latency: second / 4)
    let running = try spin(machine, cpus: 2..<4)
    machine.advanceCounter(by: 30 * second)
    XCTAssertEqual(machine.temperature(zone: 0), 110_000)

    machine.requestFrequency(cluster: 1, hz: 1_500)
    machine.advanceCounter(by: second / 4 - 1)
    XCTAssertEqual(machine.temperature(zone: 0), 110_000, "the change has not happened yet")
    machine.advanceCounter(by: 1)
    XCTAssertEqual(machine.settledTemperature(zone: 0), 70_000)
    var last = 110_000
    for _ in 0..<5 {
      machine.advanceCounter(by: second)
      let now = try XCTUnwrap(machine.temperature(zone: 0))
      XCTAssertLessThan(now, last)
      XCTAssertGreaterThan(now, 70_000)
      last = now
    }
    machine.advanceCounter(by: 30 * second)
    XCTAssertEqual(machine.temperature(zone: 0), 70_000)

    // The hardware holding the cluster back is felt the same way, at once.
    machine.requestFrequency(cluster: 1, hz: 3_000)
    machine.advanceCounter(by: 30 * second)
    XCTAssertEqual(machine.temperature(zone: 0), 110_000)
    machine.imposeFrequencyLimit(cluster: 1, hz: 1_500)
    XCTAssertEqual(machine.settledTemperature(zone: 0), 70_000)
    machine.advanceCounter(by: 30 * second)
    XCTAssertEqual(machine.temperature(zone: 0), 70_000)

    finish(running)
    XCTAssertEqual(machine.settledTemperature(zone: 0), 30_000)
    machine.advanceCounter(by: second)
    let cooling = try XCTUnwrap(machine.temperature(zone: 0))
    XCTAssertLessThan(cooling, 70_000)
    XCTAssertGreaterThan(cooling, 30_000)
    machine.advanceCounter(by: 30 * second)
    XCTAssertEqual(machine.temperature(zone: 0), 30_000)
  }

  func testAZoneSensesEachOfItsClustersAndOnlyThose() throws {
    let machine = try machine()
    let little = try spin(machine, cpus: 0..<2)
    // Zone 1 has no delay: 2 W at 10 degrees a watt, at once.
    XCTAssertEqual(machine.temperature(zone: 1), 50_000)
    machine.advanceCounter(by: 100 * second)
    XCTAssertEqual(machine.temperature(zone: 0), 30_000, "not its cluster")
    XCTAssertEqual(machine.temperature(zone: 2), 25_000 + 4_000, "2 W at 2 degrees a watt")

    let big = try spin(machine, cpus: 2..<4)
    machine.advanceCounter(by: 100 * second)
    XCTAssertEqual(machine.temperature(zone: 2), 25_000 + 4_000 + 8_000, "and 8 W at one degree a watt")
    finish(little)
    XCTAssertEqual(machine.temperature(zone: 1), 30_000)
    machine.advanceCounter(by: 100 * second)
    XCTAssertEqual(machine.temperature(zone: 2), 25_000 + 8_000)
    finish(big)

    // The surroundings move a zone's reading by as much.
    XCTAssertTrue(machine.setAmbientTemperature(zone: 2, millidegrees: 40_000))
    machine.advanceCounter(by: 100 * second)
    XCTAssertEqual(machine.temperature(zone: 2), 40_000)
    XCTAssertEqual(machine.temperature(zone: 1), 30_000, "one zone's surroundings")
    XCTAssertFalse(machine.setAmbientTemperature(zone: 3, millidegrees: 0))
    XCTAssertFalse(machine.setAmbientTemperature(zone: 2, millidegrees: -300_000))
  }

  /// "For as long as the hardware's limits allow": a kernel that lets a
  /// zone reach its shutdown temperature loses the machine, and with a
  /// cold reset everything in memory.
  func testAZoneThatReachesItsShutdownTemperatureTakesThePowerAway() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 64))
    let machine = try machine(shutdown: 105_000, domain: domain)
    domain.reservedRegion.storeBytes(of: 0xAB, toByteOffset: 0, as: UInt8.self)
    let running = try spin(machine, cpus: 2..<4)
    machine.advanceCounter(by: 2 * second)
    let warm = try XCTUnwrap(machine.temperature(zone: 0))
    XCTAssertLessThan(warm, 105_000)
    XCTAssertEqual(machine.thermalShutdownCount, 0)
    XCTAssertFalse(machine.isReset)

    machine.advanceCounter(by: 10 * second)
    XCTAssertEqual(machine.thermalShutdownCount, 1)
    XCTAssertTrue(machine.isReset)
    let record = try XCTUnwrap(domain.takeResetIndication())
    XCTAssertEqual(record.cause, .thermal)
    XCTAssertEqual(record.kind, .cold)
    XCTAssertEqual(record.counter, machine.counter())
    XCTAssertEqual(domain.reservedRegion.load(fromByteOffset: 0, as: UInt8.self), 0)
    // The CPUs halt, and a machine that is over is not shut down again.
    waitUntil { machine.isStopped(2) && machine.isStopped(3) }
    XCTAssertEqual(machine.clusterPower(1), 0)
    _ = machine.temperature(zone: 0)
    XCTAssertEqual(machine.thermalShutdownCount, 1)
    XCTAssertEqual(domain.resetCount, 1)
    running.0.set()
    machine.powerOff()
    for thread in running.1 { thread.join() }
  }

  func testAKernelThatCapsTheFrequencyInTimeKeepsTheMachine() throws {
    let machine = try machine(shutdown: 105_000)
    let running = try spin(machine, cpus: 2..<4)
    defer { finish(running) }
    let passive = try XCTUnwrap(machine.thermalZone(0)?.trips.first { $0.kind == .passive }).millidegrees
    var peak = 0
    // The kernel polls the zone and throttles from its passive trip.
    for _ in 0..<600 {
      machine.advanceCounter(by: second / 10)
      let now = try XCTUnwrap(machine.temperature(zone: 0))
      peak = max(peak, now)
      machine.requestFrequency(cluster: 1, hz: now >= passive ? 1_500 : 3_000)
    }
    XCTAssertGreaterThanOrEqual(peak, passive, "it did get warm")
    XCTAssertLessThan(peak, 105_000)
    XCTAssertEqual(machine.thermalShutdownCount, 0)
    XCTAssertFalse(machine.isReset)
  }
}
