import Foundation
import Synchronization
import TarwinPower
import TarwinPowerKernel
import TarwinThermal
import XCTest

/// A synchronous register file standing behind the real actuator. The tests
/// exercise the production request, pending-convergence and refusal state;
/// only the machine register and CPU prompt are models.
private final class RegisterPort: PerformanceRequestPort, @unchecked Sendable {
  let registers: UnsafeMutablePointer<Atomic<UInt64>>
  let count: Int
  var refusing: Set<Int> = []

  init(cpuCount: Int) {
    registers = .allocate(capacity: cpuCount)
    for cpu in 0..<cpuCount { (registers + cpu).initialize(to: Atomic(0)) }
    count = cpuCount
  }

  deinit {
    registers.deinitialize(count: count)
    registers.deallocate()
  }

  func request(_ control: UInt64, cpu: Int) -> Bool {
    guard !refusing.contains(cpu) else { return false }
    registers[cpu].store(control, ordering: .sequentiallyConsistent)
    return true
  }

  func value(_ cpu: Int) -> UInt64 { registers[cpu].load(ordering: .sequentiallyConsistent) }
}

private final class PromptCPUs: FrequencyActuatorCPUs, @unchecked Sendable {
  var current = 0
  func currentCPU() -> Int { current }
  func prompt(cpu: Int) -> Bool { true }
}

private struct RecordingObserver: FrequencyWriteObserver {
  private(set) var cpus: [Int] = []
  private(set) var frequencies: [UInt64] = []

  mutating func frequencyWriteAccepted(cpu: Int, hz: UInt64) {
    cpus.append(cpu)
    frequencies.append(hz)
  }
}

/// Governors stand in pinned storage exactly as a kernel composition keeps
/// them. The access is the scheduler boundary: in a kernel this is where
/// the cluster's dispatch lock is taken.
private final class GovernorAccess: KernelFrequencyClusterAccess {
  let governors: UnsafeMutableBufferPointer<ClusterGovernor>
  private(set) var enforcements: [UInt32: ThermalPressureDecision] = [:]

  init(governors: UnsafeMutableBufferPointer<ClusterGovernor>) {
    self.governors = governors
  }

  func withGovernor<R>(cluster: UInt32, _ body: (inout ClusterGovernor) -> R) -> R? {
    guard let index = Int(exactly: cluster), index < governors.count else { return nil }
    return body(&governors[index])
  }

  func enforceThermalDecision(cluster: UInt32, decision: ThermalPressureDecision) {
    enforcements[cluster] = decision
  }
}

private final class FrequencyFixture {
  typealias Actuator = ClusterFrequencyActuator<RegisterPort, PromptCPUs>
  typealias Composition = KernelFrequencyComposition<RegisterPort, PromptCPUs, GovernorAccess>

  static let points: [(hz: UInt64, control: UInt64)] = [
    (500_000_000, 5), (1_000_000_000, 10), (1_500_000_000, 15), (2_000_000_000, 20),
  ]
  static var limits: ClusterThermalLimits {
    ClusterThermalLimits(
      nominalHz: 2_000_000_000, fairHz: 1_700_000_000, seriousHz: 1_000_000_000,
      criticalHz: 500_000_000, windowNs: 1_000_000, utilityBackgroundNs: 200_000,
      userInitiatedNs: 500_000)!
  }

  let memory: UnsafeMutableRawBufferPointer
  let clusters: UnsafeMutableBufferPointer<FrequencyClusterDescription>
  let cpuClusters: UnsafeMutableBufferPointer<UInt32>
  let points: UnsafeMutableBufferPointer<FrequencyControlPoint>
  let governors: UnsafeMutableBufferPointer<ClusterGovernor>
  let actuatorPointer: UnsafeMutablePointer<Actuator>
  let port: RegisterPort
  let cpus: PromptCPUs
  let access: GovernorAccess
  let composition: Composition

  init?(
    cpuCount: Int = 2, clusterCPUs: [Int] = [0, 1],
    coordination: FrequencyCoordination = .everyCPU
  ) {
    clusters = .allocate(capacity: 1)
    clusters.initializeElement(
      at: 0,
      to: FrequencyClusterDescription(
        pointStart: 0, pointCount: Self.points.count, coordination: coordination))
    cpuClusters = .allocate(capacity: cpuCount)
    cpuClusters.initialize(repeating: Actuator.noCluster)
    for cpu in clusterCPUs {
      guard cpu >= 0, cpu < cpuCount else { return nil }
      cpuClusters[cpu] = 0
    }
    points = .allocate(capacity: Self.points.count)
    for (index, point) in Self.points.enumerated() {
      points.initializeElement(
        at: index,
        to: FrequencyControlPoint(
          hz: point.hz, control: point.control, transitionNanoseconds: 1_000))
    }
    governors = .allocate(capacity: 1)
    var governor = ClusterGovernor(limits: Self.limits, now: 0)
    governors.initializeElement(at: 0, to: governor)

    guard let bytes = Actuator.byteCount(clusterCount: 1, cpuCount: cpuCount) else { return nil }
    memory = .allocate(byteCount: bytes, alignment: 8)
    port = RegisterPort(cpuCount: cpuCount)
    cpus = PromptCPUs()
    guard
      let made = Actuator(
        initializing: memory, clusters: UnsafeBufferPointer(clusters),
        cpuClusters: UnsafeBufferPointer(cpuClusters), points: UnsafeBufferPointer(points),
        remoteDelayNanoseconds: 1_000, port: port, cpus: cpus)
    else { return nil }
    actuatorPointer = .allocate(capacity: 1)
    actuatorPointer.initialize(to: made)
    access = GovernorAccess(governors: governors)
    composition = Composition(actuator: actuatorPointer, access: access)
  }

  deinit {
    memory.deallocate()
    clusters.deallocate()
    cpuClusters.deallocate()
    points.deallocate()
    governors.deallocate()
    actuatorPointer.deinitialize(count: 1)
    actuatorPointer.deallocate()
  }
}

private func evaluation(_ band: ThermalBand) -> ThermalZoneEvaluation {
  ThermalZoneEvaluation(band: band, zoneCount: 1, skinZoneCount: 0, staleCount: 0, complete: true)
}

private func program(
  _ fixture: FrequencyFixture, band: ThermalBand, now: UInt64 = 0
) -> ThermalFrequencyApplication? {
  fixture.composition.programThermalFrequency(
    cluster: 0, evaluation: evaluation(band), now: now
  ) { governor, programMaximum in
    ThermalClusterPressure.program(
      evaluation: evaluation(band), governor: &governor, programMaximum: programMaximum)
  }
}

final class FrequencyCompositionTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  func testPolicyCeilingRoundsDownBeforePolicyAndProgramsTheCertifiedPoint() throws {
    let fixture = try XCTUnwrap(FrequencyFixture())
    XCTAssertNotNil(program(fixture, band: .nominal))
    XCTAssertEqual(fixture.actuatorPointer.pointee.applyPending(cpu: 1), .applied)

    var effective: UInt64?
    let result = fixture.composition.frequencyCeiling(
      cluster: 0, hertz: 1_700_000_000, now: 10
    ) { governor, ceiling, programMaximum in
      effective = ceiling
      return governor.setPolicyCeiling(ceiling, programMaximum: programMaximum)
    }

    XCTAssertEqual(result, .applied)
    XCTAssertEqual(effective, 1_500_000_000)
    XCTAssertEqual(fixture.port.value(0), 15)
    XCTAssertEqual(
      fixture.actuatorPointer.pointee.status(cluster: 0)?.requestedHz, 1_500_000_000)
    XCTAssertEqual(fixture.actuatorPointer.pointee.applyPending(cpu: 1), .applied)
    XCTAssertEqual(fixture.port.value(1), 15)
  }

  func testClearingThePolicyCeilingProgramsTheThermalMaximumAgain() throws {
    let fixture = try XCTUnwrap(FrequencyFixture())
    XCTAssertNotNil(program(fixture, band: .nominal))
    XCTAssertEqual(fixture.actuatorPointer.pointee.applyPending(cpu: 1), .applied)

    for hertz in [1_000_000_000, 0] as [UInt64] {
      let result = fixture.composition.frequencyCeiling(
        cluster: 0, hertz: hertz, now: 20
      ) { governor, ceiling, programMaximum in
        governor.setPolicyCeiling(ceiling, programMaximum: programMaximum)
      }
      XCTAssertEqual(result, .applied)
      XCTAssertEqual(fixture.actuatorPointer.pointee.applyPending(cpu: 1), .applied)
    }
    XCTAssertEqual(fixture.port.value(0), 20)
    XCTAssertEqual(fixture.port.value(1), 20)
  }

  func testUnsatisfiableAndUnknownCeilingsDoNotWriteHardware() throws {
    let fixture = try XCTUnwrap(FrequencyFixture())
    XCTAssertNotNil(program(fixture, band: .nominal))

    let unsatisfiable = fixture.composition.frequencyCeiling(
      cluster: 0, hertz: 400_000_000, now: 30
    ) { governor, ceiling, programMaximum in
      governor.setPolicyCeiling(ceiling, programMaximum: programMaximum)
    }
    let unknown = fixture.composition.frequencyCeiling(
      cluster: 8, hertz: 1_000_000_000, now: 30
    ) { governor, ceiling, programMaximum in
      governor.setPolicyCeiling(ceiling, programMaximum: programMaximum)
    }
    let missing = fixture.composition.programThermalFrequency(
      cluster: 8, evaluation: evaluation(.nominal), now: 30
    ) { governor, programMaximum in
      ThermalClusterPressure.program(
        evaluation: evaluation(.nominal), governor: &governor, programMaximum: programMaximum)
    }

    XCTAssertEqual(unsatisfiable, .unsatisfiable)
    XCTAssertEqual(unknown, .noSuchCluster)
    XCTAssertNil(missing)
    XCTAssertEqual(fixture.port.value(0), 20)
  }

  func testThermalFrequencyEvidenceWaitsForConvergenceAndUsesTheRoundedPoint() throws {
    let fixture = try XCTUnwrap(FrequencyFixture())
    let application = try XCTUnwrap(program(fixture, band: .fair, now: 40))

    XCTAssertEqual(application.ceilingHz, 1_700_000_000)
    XCTAssertTrue(application.actuatorAccepted)
    XCTAssertEqual(
      fixture.actuatorPointer.pointee.status(cluster: 0)?.requestedHz, 1_500_000_000)
    XCTAssertFalse(fixture.composition.frequencyKept(cluster: 0, application: application))
    XCTAssertEqual(fixture.actuatorPointer.pointee.applyPending(cpu: 1), .applied)
    XCTAssertTrue(fixture.composition.frequencyKept(cluster: 0, application: application))
  }

  func testARefusedCoordinatedWriteIsNotPositiveFrequencyEvidence() throws {
    let fixture = try XCTUnwrap(FrequencyFixture())
    fixture.port.refusing = [1]
    let application = try XCTUnwrap(program(fixture, band: .nominal, now: 50))

    XCTAssertEqual(fixture.actuatorPointer.pointee.applyPending(cpu: 1), .refused)
    XCTAssertFalse(fixture.composition.frequencyKept(cluster: 0, application: application))

    // A fresh request starts the refusal state cleanly; after every CPU
    // converges on it the same composition accepts the evidence again.
    fixture.port.refusing = []
    let recovery = try XCTUnwrap(program(fixture, band: .fair, now: 60))
    XCTAssertEqual(fixture.actuatorPointer.pointee.applyPending(cpu: 1), .applied)
    XCTAssertTrue(fixture.composition.frequencyKept(cluster: 0, application: recovery))
  }

  func testThermalEnforcementReachesTheSchedulerBoundary() throws {
    let fixture = try XCTUnwrap(FrequencyFixture())
    let application = try XCTUnwrap(program(fixture, band: .serious, now: 70))
    let decision = ThermalClusterPressure.decision(
      for: application, limits: FrequencyFixture.limits, ceilingKept: false)

    fixture.composition.enforceThermal(cluster: 0, decision: decision)

    XCTAssertEqual(fixture.access.enforcements[0], decision)
  }

  func testAcceptedFrequencyWritesReachTheEnergyBoundaryOnTheirOwnCPU() throws {
    let fixture = try XCTUnwrap(FrequencyFixture())
    var cpu0 = RecordingObserver()
    var cpu1 = RecordingObserver()

    let application = fixture.composition.programThermalFrequency(
      cluster: 0, evaluation: evaluation(.nominal), now: 80, observer: &cpu0
    ) { governor, programMaximum in
      ThermalClusterPressure.program(
        evaluation: evaluation(.nominal), governor: &governor, programMaximum: programMaximum)
    }

    XCTAssertNotNil(application)
    XCTAssertEqual(cpu0.cpus, [0])
    XCTAssertEqual(
      cpu0.frequencies, [2_000_000_000],
      "the synchronous write is CPU 0's exact certified-frequency boundary")
    XCTAssertEqual(cpu1.frequencies, [])
    XCTAssertEqual(
      fixture.composition.applyPendingFrequency(cpu: 1, observer: &cpu1), .applied)
    XCTAssertEqual(cpu1.cpus, [1])
    XCTAssertEqual(
      cpu1.frequencies, [2_000_000_000],
      "the remote CPU crosses the boundary only when its register accepts")
    XCTAssertEqual(
      fixture.composition.applyPendingFrequency(cpu: 1, observer: &cpu1), .current)
    XCTAssertEqual(cpu1.frequencies, [2_000_000_000], "already-current hardware is not a frequency change")
  }

  func testRefusedAndRemoteOnlyRequestsDoNotCrossTheCallingCPUsEnergyBoundary() throws {
    let fixture = try XCTUnwrap(FrequencyFixture(cpuCount: 3))
    var caller = RecordingObserver()

    // Start from the nominal thermal maximum so the policy ceiling's own
    // rounded point is the frequency under test rather than the governor's
    // initial conservative thermal cap.
    XCTAssertNotNil(program(fixture, band: .nominal, now: 85))
    XCTAssertEqual(fixture.actuatorPointer.pointee.applyPending(cpu: 1), .applied)
    fixture.port.refusing = [0]
    let refused = fixture.composition.frequencyCeiling(
      cluster: 0, hertz: 1_700_000_000, now: 90, observer: &caller
    ) { governor, ceiling, programMaximum in
      governor.setPolicyCeiling(ceiling, programMaximum: programMaximum)
    }
    XCTAssertEqual(refused, .actuatorRefused)
    XCTAssertEqual(caller.frequencies, [], "a refused register write is not a frequency change")

    fixture.port.refusing = []
    fixture.cpus.current = 2
    let result = fixture.composition.frequencyCeiling(
      cluster: 0, hertz: 1_700_000_000, now: 100, observer: &caller
    ) { governor, ceiling, programMaximum in
      governor.setPolicyCeiling(ceiling, programMaximum: programMaximum)
    }
    XCTAssertEqual(result, .applied)
    XCTAssertEqual(caller.frequencies, [], "an undriven calling CPU only publishes the request")

    var cpu0 = RecordingObserver()
    var cpu1 = RecordingObserver()
    XCTAssertEqual(
      fixture.composition.applyPendingFrequency(cpu: 0, observer: &cpu0), .applied)
    XCTAssertEqual(
      fixture.composition.applyPendingFrequency(cpu: 1, observer: &cpu1), .applied)
    XCTAssertEqual(cpu0.cpus, [0])
    XCTAssertEqual(cpu1.cpus, [1])
    XCTAssertEqual(cpu0.frequencies, [1_500_000_000])
    XCTAssertEqual(cpu1.frequencies, [1_500_000_000])
  }

  func testASharedFrequencyWriteReachesEveryMemberThroughComposition() throws {
    let fixture = try XCTUnwrap(FrequencyFixture(coordination: .anyCPU))
    var cpu0 = RecordingObserver()
    var cpu1 = RecordingObserver()

    let application = fixture.composition.programThermalFrequency(
      cluster: 0, evaluation: evaluation(.nominal), now: 70, observer: &cpu0
    ) { governor, programMaximum in
      ThermalClusterPressure.program(
        evaluation: evaluation(.nominal), governor: &governor, programMaximum: programMaximum)
    }
    let outcome = try XCTUnwrap(application)
    XCTAssertEqual(outcome.ceilingHz, 2_000_000_000)
    XCTAssertTrue(outcome.actuatorAccepted)
    XCTAssertEqual(cpu0.cpus, [0])
    XCTAssertEqual(cpu0.frequencies, [2_000_000_000])
    XCTAssertEqual(fixture.port.value(0), 20)
    XCTAssertEqual(fixture.port.value(1), 0)

    // CPU 1 made no register write: the shared write changed its frequency,
    // and its composition pass is the first point where its own accounting
    // may observe that fact.
    XCTAssertEqual(
      fixture.composition.applyPendingFrequency(cpu: 1, observer: &cpu1), .current)
    XCTAssertEqual(cpu1.cpus, [1])
    XCTAssertEqual(cpu1.frequencies, [2_000_000_000])
    XCTAssertEqual(fixture.port.value(1), 0)
  }

  func testEnergyFrequencyActuatorJoinsSchedulerWritesToTheObserver() throws {
    let fixture = try XCTUnwrap(FrequencyFixture())
    var hardware = EnergyFrequencyActuator(
      actuator: fixture.actuatorPointer.pointee, observer: RecordingObserver())

    XCTAssertNotNil(hardware.requestFrequency(cluster: 0, hz: 1_000_000_000, now: 110))
    XCTAssertEqual(hardware.observer.cpus, [0])
    XCTAssertEqual(hardware.observer.frequencies, [1_000_000_000])
    XCTAssertEqual(fixture.port.value(0), 10)
    XCTAssertEqual(fixture.port.value(1), 0)

    XCTAssertEqual(hardware.applyPending(cpu: 1), .applied)
    XCTAssertEqual(hardware.observer.cpus, [0, 1])
    XCTAssertEqual(hardware.observer.frequencies, [1_000_000_000, 1_000_000_000])
    XCTAssertEqual(fixture.port.value(1), 10)
    XCTAssertEqual(hardware.applyPending(cpu: 1), .current)
    XCTAssertEqual(hardware.observer.cpus, [0, 1])
  }

  func testFirmwareCeilingRoundsDownIndependentlyAndClearsWithoutClearingPolicy() throws {
    let fixture = try XCTUnwrap(FrequencyFixture())
    XCTAssertNotNil(program(fixture, band: .nominal, now: 120))
    XCTAssertEqual(fixture.actuatorPointer.pointee.applyPending(cpu: 1), .applied)

    var firmwareValue: UInt64?
    let firmware = fixture.composition.firmwareFrequencyCeiling(
      cluster: 0, hertz: 1_700_000_000, now: 121
    ) { governor, ceiling, programMaximum in
      firmwareValue = ceiling
      return governor.setFirmwareCeiling(ceiling, programMaximum: programMaximum)
    }
    XCTAssertEqual(firmware, .applied)
    XCTAssertEqual(firmwareValue, 1_700_000_000)
    XCTAssertEqual(fixture.access.governors[0].firmwareCeilingHz, 1_700_000_000)
    XCTAssertEqual(fixture.access.governors[0].maximumHz, 1_700_000_000)
    XCTAssertEqual(fixture.port.value(0), 15, "the hardware is asked for the certified point below the ceiling")

    let policy = fixture.composition.frequencyCeiling(
      cluster: 0, hertz: 1_100_000_000, now: 122
    ) { governor, ceiling, programMaximum in
      governor.setPolicyCeiling(ceiling, programMaximum: programMaximum)
    }
    XCTAssertEqual(policy, .applied)
    XCTAssertEqual(fixture.access.governors[0].policyCeilingHz, 1_000_000_000)
    XCTAssertEqual(fixture.access.governors[0].firmwareCeilingHz, 1_700_000_000)
    XCTAssertEqual(fixture.port.value(0), 10)

    let cleared = fixture.composition.firmwareFrequencyCeiling(
      cluster: 0, hertz: 0, now: 123
    ) { governor, ceiling, programMaximum in
      governor.setFirmwareCeiling(ceiling, programMaximum: programMaximum)
    }
    XCTAssertEqual(cleared, .applied)
    XCTAssertEqual(fixture.access.governors[0].firmwareCeilingHz, 0)
    XCTAssertEqual(fixture.access.governors[0].policyCeilingHz, 1_000_000_000)
    XCTAssertEqual(fixture.port.value(0), 10, "clearing firmware did not clear the service ceiling")
  }

  func testUnsatisfiableFirmwareCeilingIsInstalledFailClosed() throws {
    let fixture = try XCTUnwrap(FrequencyFixture())
    XCTAssertNotNil(program(fixture, band: .nominal, now: 130))
    XCTAssertEqual(fixture.port.value(0), 20)

    let result = fixture.composition.firmwareFrequencyCeiling(
      cluster: 0, hertz: 400_000_000, now: 131
    ) { governor, ceiling, programMaximum in
      governor.setFirmwareCeiling(ceiling, programMaximum: programMaximum)
    }

    XCTAssertEqual(result, .unsatisfiable)
    XCTAssertEqual(fixture.access.governors[0].firmwareCeilingHz, 400_000_000)
    XCTAssertEqual(fixture.access.governors[0].maximumHz, 0)
    XCTAssertEqual(
      fixture.access.governors[0].reserve(.interactive, now: 132, wanted: 1), 0,
      "the scheduler is denied work rather than allowed above firmware's ceiling")
    XCTAssertEqual(fixture.port.value(0), 20, "no uncertified low-frequency write was invented")

    let cleared = fixture.composition.firmwareFrequencyCeiling(
      cluster: 0, hertz: 0, now: 133
    ) { governor, ceiling, programMaximum in
      governor.setFirmwareCeiling(ceiling, programMaximum: programMaximum)
    }
    XCTAssertEqual(cleared, .applied)
    XCTAssertEqual(fixture.access.governors[0].maximumHz, 2_000_000_000)
    XCTAssertEqual(fixture.port.value(0), 20)
  }

  func testInvalidatedFirmwareInputIsNeitherAStaleCeilingNorAClearedOne() throws {
    let fixture = try XCTUnwrap(FrequencyFixture())
    XCTAssertNotNil(program(fixture, band: .nominal, now: 135))
    let installed = fixture.composition.firmwareFrequencyCeiling(
      cluster: 0, hertz: 1_700_000_000, now: 136
    ) { governor, ceiling, programMaximum in
      governor.setFirmwareCeiling(ceiling, programMaximum: programMaximum)
    }
    XCTAssertEqual(installed, .applied)
    XCTAssertEqual(fixture.port.value(0), 15)

    let invalidated = fixture.composition.invalidateFirmwareFrequencyCeiling(
      cluster: 0, now: 137
    ) { governor, programMaximum in
      governor.invalidateFirmwareCeiling(programMaximum: programMaximum)
    }

    XCTAssertEqual(invalidated, .unsatisfiable)
    XCTAssertFalse(fixture.access.governors[0].firmwareCeilingValid)
    XCTAssertEqual(fixture.access.governors[0].firmwareCeilingHz, 1_700_000_000)
    XCTAssertEqual(fixture.access.governors[0].maximumHz, 0)
    XCTAssertEqual(fixture.port.value(0), 15, "invalidation invents no hardware write")

    let validAgain = fixture.composition.firmwareFrequencyCeiling(
      cluster: 0, hertz: 1_000_000_000, now: 138
    ) { governor, ceiling, programMaximum in
      governor.setFirmwareCeiling(ceiling, programMaximum: programMaximum)
    }
    XCTAssertEqual(validAgain, .applied)
    XCTAssertTrue(fixture.access.governors[0].firmwareCeilingValid)
    XCTAssertEqual(fixture.access.governors[0].maximumHz, 1_000_000_000)
    XCTAssertEqual(fixture.port.value(0), 10)
  }

  func testFirmwareCeilingRefusalReportsTheEnergyBoundaryExactly() throws {
    let fixture = try XCTUnwrap(FrequencyFixture())
    XCTAssertNotNil(program(fixture, band: .nominal, now: 139))
    var observer = RecordingObserver()
    fixture.port.refusing = [0]

    let refused = fixture.composition.firmwareFrequencyCeiling(
      cluster: 0, hertz: 1_700_000_000, now: 140, observer: &observer
    ) { governor, ceiling, programMaximum in
      governor.setFirmwareCeiling(ceiling, programMaximum: programMaximum)
    }

    XCTAssertEqual(refused, .actuatorRefused)
    XCTAssertEqual(fixture.access.governors[0].firmwareCeilingHz, 1_700_000_000)
    XCTAssertEqual(fixture.access.governors[0].maximumHz, 0)
    XCTAssertEqual(observer.frequencies, [], "a refused firmware write is not a frequency boundary")

    fixture.port.refusing = []
    let applied = fixture.composition.firmwareFrequencyCeiling(
      cluster: 0, hertz: 1_700_000_000, now: 141, observer: &observer
    ) { governor, ceiling, programMaximum in
      governor.setFirmwareCeiling(ceiling, programMaximum: programMaximum)
    }
    XCTAssertEqual(applied, .applied)
    XCTAssertEqual(observer.cpus, [0])
    XCTAssertEqual(observer.frequencies, [1_500_000_000])
  }

  private func measurePolicyCeiling(cpuCount: Int) -> Double {
    guard let fixture = FrequencyFixture(cpuCount: cpuCount) else {
      XCTFail("the frequency fixture could not be built")
      return .infinity
    }
    XCTAssertNotNil(program(fixture, band: .nominal))
    XCTAssertEqual(fixture.actuatorPointer.pointee.applyPending(cpu: 1), .applied)
    let batches = 8
    let rounds = 400
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for round in 0..<rounds {
        let hertz: UInt64 = round.isMultiple(of: 2) ? 1_700_000_000 : 0
        let result = fixture.composition.frequencyCeiling(
          cluster: 0, hertz: hertz, now: UInt64(round)
        ) { governor, ceiling, programMaximum in
          governor.setPolicyCeiling(ceiling, programMaximum: programMaximum)
        }
        guard result == .applied else {
          XCTFail("the frequency ceiling did not apply")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return Double(best) / Double(rounds)
  }

  func testFrequencyCeilingDoesNotSlowDownWithUndrivenMachineCapacity() {
    let small = measurePolicyCeiling(cpuCount: 16)
    let large = measurePolicyCeiling(cpuCount: 4096)
    print("kernel frequency ceiling ns/op with 16 and 4096 CPUs: \(small) \(large)")
    // The operation visits one cluster and one request word; undriven CPUs
    // elsewhere in the machine must not affect it.
    XCTAssertLessThan(large, small * 6 + 2_000)
  }
}
