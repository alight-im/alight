import TarwinFirmware
import TarwinPower
@testable import TarwinPowerACPI
import XCTest

private struct BuiltAcpiClusters {
  var counts: AcpiFrequencyClusterTables
  var clusters: [FrequencyClusterDescription]
  var cpuClusters: [UInt32]
  var controlPoints: [FrequencyControlPoint]
}

/// Run the fixed-output conversion and copy its initialized prefixes out
/// before the pinned storage is released.
private func buildAcpiClusters(
  cpus: [AcpiCPUPerformance], states: [AcpiPerformanceState], controlCapacity: Int? = nil
) -> BuiltAcpiClusters? {
  let clusters = UnsafeMutableBufferPointer<FrequencyClusterDescription>.allocate(
    capacity: max(1, cpus.count))
  let cpuClusters = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: max(1, cpus.count))
  let controls = UnsafeMutableBufferPointer<FrequencyControlPoint>.allocate(
    capacity: max(1, controlCapacity ?? states.count))
  defer {
    clusters.deallocate()
    cpuClusters.deallocate()
    controls.deallocate()
  }
  return cpus.withUnsafeBufferPointer { cpus in
    states.withUnsafeBufferPointer { states in
      acpiFrequencyClusters(
        cpus: cpus, states: states, into: clusters, cpuClusters: cpuClusters,
        controlPoints: controls
      ).map {
        BuiltAcpiClusters(
          counts: $0, clusters: Array(clusters[0..<$0.clusterCount]),
          cpuClusters: Array(cpuClusters[0..<cpus.count]),
          controlPoints: Array(controls[0..<$0.controlPointCount]))
      }
    }
  }
}

private func acpiCPU(
  _ cpu: AcpiCPUPerformance, stateStart: Int? = nil, stateCount: Int? = nil,
  maximumFrequencyHz: UInt64? = nil, domain: AcpiPerformanceDomain?? = nil
) -> AcpiCPUPerformance {
  AcpiCPUPerformance(
    node: cpu.node, stateStart: stateStart ?? cpu.stateStart,
    stateCount: stateCount ?? cpu.stateCount,
    maximumFrequencyHz: maximumFrequencyHz ?? cpu.maximumFrequencyHz,
    control: cpu.control, status: cpu.status, hasLimit: cpu.hasLimit,
    domain: domain ?? cpu.domain, collaborative: cpu.collaborative)
}

final class AcpiFrequencyControlTests: XCTestCase {
  func testAProcessorsControlPointsAreItsStatesControlValues() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [0, 3]).get()
    let points = UnsafeMutableBufferPointer<FrequencyControlPoint>.allocate(capacity: 8)
    defer { points.deallocate() }
    let count = decoded.states.withUnsafeBufferPointer {
      acpiFrequencyControlPoints(decoded.cpus[0], states: $0, into: points)
    }
    let states = decoded.states(cpu: 0)
    XCTAssertEqual(count, states.count)
    XCTAssertEqual(points.prefix(states.count).map(\.hz), states.map(\.frequencyHz))
    XCTAssertEqual(points.prefix(states.count).map(\.control), states.map { UInt64($0.control) })
    // The firmware's latency in the scheduler's unit.
    XCTAssertEqual(
      points.prefix(states.count).map(\.transitionNanoseconds),
      states.map { UInt64($0.transitionLatencyUS) * 1_000 })
    // The register the values go to is the processor's own.
    let register = try XCTUnwrap(decoded.cpus[0].control?.performanceRegister)
    XCTAssertEqual(register.space, PerformanceRegister.fixedHardware)
    XCTAssertEqual(register.address, decoded.cpus[0].control?.address)
    XCTAssertEqual(register.merging(points[1].control, into: 0), points[1].control)

    // No room, and a processor with no table.
    XCTAssertNil(
      decoded.states.withUnsafeBufferPointer {
        acpiFrequencyControlPoints(
          decoded.cpus[0], states: $0,
          into: UnsafeMutableBufferPointer(rebasing: points.prefix(states.count - 1)))
      })
    XCTAssertNil(
      decoded.states.withUnsafeBufferPointer {
        acpiFrequencyControlPoints(decoded.cpus[1], states: $0, into: points)
      })
  }

  func testOnlyADomainAnyProcessorMayWriteIsOneWrite() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [0, 4, 5]).get()
    XCTAssertEqual(decoded.cpus[0].domain?.coordination, .softwareAny)
    XCTAssertEqual(acpiFrequencyCoordination(decoded.cpus[0].domain), .anyCPU)
    XCTAssertEqual(decoded.cpus[1].domain?.coordination, .hardwareAll)
    XCTAssertEqual(acpiFrequencyCoordination(decoded.cpus[1].domain), .everyCPU)
    XCTAssertNil(decoded.cpus[2].domain)
    XCTAssertEqual(acpiFrequencyCoordination(nil), .everyCPU)
  }

  func testCollaborativeLevelsComeFromTheStatedFrequencies() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [3, 4, 6]).get()
    let third = try XCTUnwrap(decoded.cpus[0].collaborative)
    let scale = try XCTUnwrap(acpiCollaborativeScale(third))
    // The scale passes through the two points firmware states.
    XCTAssertEqual(
      scale.performance(hz: UInt64(try XCTUnwrap(third.lowestFrequencyMHz.stated)) * 1_000_000),
      third.lowestPerformance.stated)
    XCTAssertEqual(
      scale.performance(hz: UInt64(try XCTUnwrap(third.nominalFrequencyMHz.stated)) * 1_000_000),
      third.nominalPerformance.stated)
    let request = try XCTUnwrap(acpiCollaborativeRequest(third))
    guard case .register(let desired) = third.desiredPerformance else {
      return XCTFail("no desired register")
    }
    XCTAssertEqual(request.desired, desired.performanceRegister)
    guard case .register(let maximum) = third.maximumPerformance else {
      return XCTFail("no maximum register")
    }
    XCTAssertEqual(request.maximum, maximum.performanceRegister)

    // Levels firmware keeps in registers, and a revision that states no
    // frequency: the port has to read them, there is no scale from tables.
    XCTAssertNil(acpiCollaborativeScale(try XCTUnwrap(decoded.cpus[1].collaborative)))
    XCTAssertNil(acpiCollaborativeScale(try XCTUnwrap(decoded.cpus[2].collaborative)))
    XCTAssertNotNil(acpiCollaborativeRequest(try XCTUnwrap(decoded.cpus[1].collaborative)))
  }

  func testFrequencyDomainsBecomeActuatorClustersOverOneCopiedTable() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [0, 1, 6, 7]).get()
    let built = try XCTUnwrap(buildAcpiClusters(cpus: decoded.cpus, states: decoded.states))

    // CPUs 0 and 1 are one SW_ANY domain. CPUs 6 and 7 have the same `_PSS`
    // as data but no domain, so each remains independently controlled.
    XCTAssertEqual(built.cpuClusters, [0, 0, 1, 2])
    XCTAssertEqual(built.counts.clusterCount, 3)
    XCTAssertEqual(built.clusters.map(\.coordination), [.anyCPU, .everyCPU, .everyCPU])
    XCTAssertEqual(built.clusters.map(\.pointStart), [0, 0, 0])
    XCTAssertEqual(built.clusters.map(\.pointCount), [3, 3, 3])

    // The shared table is copied once, in hertz, control values and
    // nanoseconds rather than the firmware's megahertz and microseconds.
    XCTAssertEqual(built.counts.controlPointCount, 3)
    let states = decoded.states(cpu: 0)
    XCTAssertEqual(built.controlPoints.map(\.hz), states.map(\.frequencyHz))
    XCTAssertEqual(built.controlPoints.map(\.control), states.map { UInt64($0.control) })
    XCTAssertEqual(
      built.controlPoints.map(\.transitionNanoseconds),
      states.map { UInt64($0.transitionLatencyUS) * 1_000 })

    let byteCount = try XCTUnwrap(
      ClusterFrequencyActuator<Port, Machine>.byteCount(
        clusterCount: built.clusters.count, cpuCount: built.cpuClusters.count))
    built.clusters.withUnsafeBufferPointer { clusters in
      built.cpuClusters.withUnsafeBufferPointer { cpuClusters in
        built.controlPoints.withUnsafeBufferPointer { points in
          XCTAssertNil(
            ClusterFrequencyActuator<Port, Machine>.failure(
              memoryBytes: byteCount, aligned: true, clusters: clusters,
              cpuClusters: cpuClusters, points: points))
        }
      }
    }
  }

  func testCollaborativeOnlyProcessorsDoNotInventPStateClusters() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [3, 4]).get()
    let built = try XCTUnwrap(buildAcpiClusters(cpus: decoded.cpus, states: decoded.states))
    XCTAssertEqual(built.cpuClusters, [.max, .max])
    XCTAssertEqual(built.counts.clusterCount, 0)
    XCTAssertEqual(built.counts.controlPointCount, 0)
  }

  func testFrequencyClusterFormationRefusesInconsistentInputBeforeWriting() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [0, 2]).get()
    let domain = try XCTUnwrap(decoded.cpus[0].domain)
    let otherTable = acpiCPU(
      decoded.cpus[0], stateStart: decoded.cpus[1].stateStart,
      stateCount: decoded.cpus[1].stateCount,
      maximumFrequencyHz: decoded.cpus[1].maximumFrequencyHz, domain: domain)
    XCTAssertNil(buildAcpiClusters(cpus: [decoded.cpus[0], otherTable], states: decoded.states))

    let wrongMaximum = acpiCPU(
      decoded.cpus[0], maximumFrequencyHz: decoded.cpus[0].maximumFrequencyHz + 1)
    XCTAssertNil(buildAcpiClusters(cpus: [wrongMaximum], states: decoded.states))
    XCTAssertNil(
      buildAcpiClusters(
        cpus: [decoded.cpus[0]], states: decoded.states,
        controlCapacity: decoded.cpus[0].stateCount - 1))
  }

  /// Formation visits every CPU once and copies each distinct state slice
  /// once: independent one-slice machines stay level per CPU as they grow.
  func testFrequencyClusterFormationScalesWithCPUsNotWithCPUsSquared() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [0]).get()
    let independent = acpiCPU(decoded.cpus[0], domain: .some(nil))
    func nanosecondsPerCPU(_ count: Int) throws -> Double {
      let cpus = Array(repeating: independent, count: count)
      var best = Double.infinity
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let built = buildAcpiClusters(cpus: cpus, states: decoded.states)
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(try XCTUnwrap(built).counts.clusterCount, count)
        let elapsed =
          Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }
    let small = try nanosecondsPerCPU(64)
    let large = try nanosecondsPerCPU(4_096)
    print("ACPI frequency clusters: \(small) ns/CPU at 64, \(large) ns/CPU at 4,096")
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}

private struct Port: PerformanceRequestPort {
  func request(_ control: UInt64, cpu: Int) -> Bool { true }
}

private struct Machine: FrequencyActuatorCPUs {
  func currentCPU() -> Int { 0 }
  func prompt(cpu: Int) -> Bool { true }
}
