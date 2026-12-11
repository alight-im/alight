@testable import TarwinPowerFirmware
import KCore
import TarwinPower
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func table(start: Int, count: Int, shared: Bool) -> DeviceTreeOperatingTable {
  var table = DeviceTreeOperatingTable()
  table.start = start
  table.count = count
  table.sharedClock = shared
  return table
}

private func cpu(table: Int, start: Int, count: Int) -> DeviceTreeCPUOperatingPoints {
  var cpu = DeviceTreeCPUOperatingPoints()
  cpu.table = table
  cpu.pointStart = start
  cpu.pointCount = count
  return cpu
}

private func point(_ hz: UInt64, level: UInt32?, latency: UInt32 = 1_000)
  -> DeviceTreeOperatingPoint
{
  var point = DeviceTreeOperatingPoint()
  point.frequencyHz = hz
  point.performanceLevel = level
  point.transitionLatencyNS = latency
  return point
}

private struct HardwareCells: ByteSource {
  let words: [UInt32]

  func byteCount() -> UInt64 { UInt64(words.count * 4) }

  func byteAt(_ offset: UInt64) -> UInt8 {
    let index = Int(offset / 4)
    let shift = UInt32(24 - Int(offset % 4) * 8)
    return UInt8((words[index] >> shift) & 0xff)
  }
}

private func point(
  _ hz: UInt64, level: UInt32?, hardwareCellIndex: Int, hardwareCellCount: Int = 2,
  latency: UInt32 = 1_000
) -> DeviceTreeOperatingPoint {
  var point = point(hz, level: level, latency: latency)
  point.supportedHardwareOffset = UInt64(hardwareCellIndex * 4)
  point.supportedHardwareCount = UInt32(hardwareCellCount)
  return point
}

private struct BuiltClusters {
  var counts: DeviceTreeFrequencyClusterTables
  var clusters: [FrequencyClusterDescription]
  var cpuClusters: [UInt32]
  var controlPoints: [FrequencyControlPoint]
}

/// Run the fixed-storage conversion and copy its initialized prefixes out
/// before the pinned storage is released.
private func build(
  tables: [DeviceTreeOperatingTable], cpus: [DeviceTreeCPUOperatingPoints],
  points: [DeviceTreeOperatingPoint], controlCapacity: Int? = nil
) -> BuiltClusters? {
  let clusters = UnsafeMutableBufferPointer<FrequencyClusterDescription>.allocate(
    capacity: max(1, cpus.count))
  let cpuClusters = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: max(1, cpus.count))
  let controls = UnsafeMutableBufferPointer<FrequencyControlPoint>.allocate(
    capacity: max(1, controlCapacity ?? points.count))
  let tableClusters = UnsafeMutableBufferPointer<Int>.allocate(capacity: max(1, tables.count))
  let controlStarts = UnsafeMutableBufferPointer<Int>.allocate(capacity: max(1, tables.count))
  tableClusters.initialize(repeating: 0)
  controlStarts.initialize(repeating: 0)
  defer {
    clusters.deallocate()
    cpuClusters.deallocate()
    controls.deallocate()
    tableClusters.deallocate()
    controlStarts.deallocate()
  }
  return tables.withUnsafeBufferPointer { tables in
    cpus.withUnsafeBufferPointer { cpus in
      points.withUnsafeBufferPointer { points in
        deviceTreeFrequencyClusters(
          tables: tables, cpus: cpus, operatingPoints: points,
          into: clusters, cpuClusters: cpuClusters, controlPoints: controls,
          scratchClusters: tableClusters, scratchControlStarts: controlStarts
        ).map {
          BuiltClusters(
            counts: $0, clusters: Array(clusters[0..<$0.clusterCount]),
            cpuClusters: Array(cpuClusters[0..<cpus.count]),
            controlPoints: Array(controls[0..<$0.controlPointCount]))
        }
      }
    }
  }
}

/// Run the hardware-variant conversion over a synthetic cell blob.
private func buildSupported(
  tree: HardwareCells, masks: [UInt32], levels: Int = 2,
  tables: [DeviceTreeOperatingTable], cpus: [DeviceTreeCPUOperatingPoints],
  points: [DeviceTreeOperatingPoint], controlCapacity: Int? = nil
) -> BuiltClusters? {
  let clusters = UnsafeMutableBufferPointer<FrequencyClusterDescription>.allocate(
    capacity: max(1, cpus.count))
  let cpuClusters = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: max(1, cpus.count))
  let controls = UnsafeMutableBufferPointer<FrequencyControlPoint>.allocate(
    capacity: controlCapacity ?? points.count)
  let tableClusters = UnsafeMutableBufferPointer<Int>.allocate(capacity: max(1, tables.count))
  let controlStarts = UnsafeMutableBufferPointer<Int>.allocate(capacity: max(1, tables.count))
  let controlCounts = UnsafeMutableBufferPointer<Int>.allocate(capacity: max(1, tables.count))
  tableClusters.initialize(repeating: 0)
  controlStarts.initialize(repeating: 0)
  controlCounts.initialize(repeating: 0)
  defer {
    clusters.deallocate()
    cpuClusters.deallocate()
    controls.deallocate()
    tableClusters.deallocate()
    controlStarts.deallocate()
    controlCounts.deallocate()
  }
  return masks.withUnsafeBufferPointer { masks in
    tables.withUnsafeBufferPointer { tables in
      cpus.withUnsafeBufferPointer { cpus in
        points.withUnsafeBufferPointer { points in
          deviceTreeSupportedFrequencyClusters(
            tree, tables: tables, cpus: cpus, operatingPoints: points,
            hardwareMasks: masks, hardwareLevels: levels,
            into: clusters, cpuClusters: cpuClusters, controlPoints: controls,
            scratchClusters: tableClusters, scratchControlStarts: controlStarts,
            scratchControlCounts: controlCounts
          ).map {
            BuiltClusters(
              counts: $0, clusters: Array(clusters[0..<$0.clusterCount]),
              cpuClusters: Array(cpuClusters[0..<cpus.count]),
              controlPoints: Array(controls[0..<$0.controlPointCount]))
          }
        }
      }
    }
  }
}

private struct Port: PerformanceRequestPort {
  func request(_ control: UInt64, cpu: Int) -> Bool { true }
}

private struct Machine: FrequencyActuatorCPUs {
  func currentCPU() -> Int { 0 }
  func prompt(cpu: Int) -> Bool { true }
}

private typealias Actuator = ClusterFrequencyActuator<Port, Machine>

final class DeviceTreeFrequencyClusterTests: XCTestCase {
  func testSharedTablesBecomeOneClusterPerTable() throws {
    let tables = [table(start: 0, count: 2, shared: true), table(start: 2, count: 2, shared: true)]
    let cpus = [
      cpu(table: 0, start: 0, count: 2), cpu(table: 0, start: 0, count: 2),
      cpu(table: 1, start: 2, count: 2), cpu(table: -1, start: 0, count: 0),
    ]
    let points = [
      point(100_000_000, level: 5, latency: 10), point(200_000_000, level: 9, latency: 20),
      point(300_000_000, level: 0x20, latency: 30), point(400_000_000, level: 0x21, latency: 40),
    ]
    let built = try XCTUnwrap(build(tables: tables, cpus: cpus, points: points))
    XCTAssertEqual(built.counts.clusterCount, 2)
    XCTAssertEqual(built.counts.controlPointCount, 4)
    XCTAssertEqual(built.cpuClusters, [0, 0, 1, .max])
    XCTAssertEqual(built.clusters.map(\.coordination), [.everyCPU, .everyCPU])
    XCTAssertEqual(built.clusters.map(\.pointStart), [0, 2])
    XCTAssertEqual(built.controlPoints.map(\.control), [5, 9, 0x20, 0x21])
    XCTAssertEqual(built.controlPoints.map(\.transitionNanoseconds), [10, 20, 30, 40])

    let byteCount = try XCTUnwrap(
      Actuator.byteCount(clusterCount: built.clusters.count, cpuCount: built.cpuClusters.count))
    built.clusters.withUnsafeBufferPointer { clusters in
      built.cpuClusters.withUnsafeBufferPointer { cpuClusters in
        built.controlPoints.withUnsafeBufferPointer { points in
          XCTAssertNil(
            Actuator.failure(
              memoryBytes: byteCount, aligned: true, clusters: clusters,
              cpuClusters: cpuClusters, points: points))
        }
      }
    }
  }

  func testAnUnsharedTableGivesEveryCPUItsOwnClusterOverOnePointCopy() throws {
    let tables = [table(start: 0, count: 2, shared: false)]
    let cpus = [cpu(table: 0, start: 0, count: 2), cpu(table: 0, start: 0, count: 2)]
    let points = [point(100_000_000, level: 5), point(200_000_000, level: 9)]
    let built = try XCTUnwrap(build(tables: tables, cpus: cpus, points: points))
    XCTAssertEqual(built.cpuClusters, [0, 1])
    XCTAssertEqual(built.clusters.map(\.coordination), [.everyCPU, .everyCPU])
    XCTAssertEqual(built.clusters.map(\.pointStart), [0, 0])
    XCTAssertEqual(built.counts.controlPointCount, 2)
  }

  func testATableWithAMissingLevelLeavesItsCPUsUndriven() throws {
    let tables = [table(start: 0, count: 2, shared: true), table(start: 2, count: 1, shared: true)]
    let cpus = [cpu(table: 0, start: 0, count: 2), cpu(table: 1, start: 2, count: 1)]
    let points = [
      point(100_000_000, level: 5), point(200_000_000, level: nil),
      point(300_000_000, level: 7),
    ]
    let built = try XCTUnwrap(build(tables: tables, cpus: cpus, points: points))
    XCTAssertEqual(built.cpuClusters, [.max, 0])
    XCTAssertEqual(built.counts.clusterCount, 1)
    XCTAssertEqual(built.counts.controlPointCount, 1)
    XCTAssertEqual(built.controlPoints.map(\.control), [7])
  }

  func testInconsistentEvidenceAndSmallStorageRefuseBeforeWriting() throws {
    let tables = [table(start: 0, count: 2, shared: true)]
    let cpus = [cpu(table: 0, start: 1, count: 2)]
    let points = [point(100_000_000, level: 5), point(200_000_000, level: 9)]
    XCTAssertNil(build(tables: tables, cpus: cpus, points: points))

    let ascending = [cpu(table: 0, start: 0, count: 2)]
    XCTAssertNil(build(tables: tables, cpus: ascending, points: points, controlCapacity: 1))
    let unordered = [point(200_000_000, level: 9), point(100_000_000, level: 5)]
    XCTAssertNil(build(tables: tables, cpus: ascending, points: unordered))
  }

  func testSupportedHardwareClustersDropUnsupportedPoints() throws {
    let tables = [table(start: 0, count: 3, shared: true)]
    let cpus = [cpu(table: 0, start: 0, count: 3), cpu(table: 0, start: 0, count: 3)]
    let points = [
      point(100_000_000, level: 5, hardwareCellIndex: 0, latency: 10),
      point(200_000_000, level: nil, hardwareCellIndex: 2, latency: 20),
      point(300_000_000, level: 7, latency: 30),
    ]
    let tree = HardwareCells(words: [1, 1, 2, 1])
    let built = try XCTUnwrap(
      buildSupported(
        tree: tree, masks: [1, 1], tables: tables, cpus: cpus, points: points))
    XCTAssertEqual(built.cpuClusters, [0, 0])
    XCTAssertEqual(built.counts.clusterCount, 1)
    XCTAssertEqual(built.counts.controlPointCount, 2)
    XCTAssertEqual(built.clusters.map(\.pointCount), [2])
    XCTAssertEqual(built.controlPoints.map(\.hz), [100_000_000, 300_000_000])
    XCTAssertEqual(built.controlPoints.map(\.control), [5, 7])
    XCTAssertEqual(built.controlPoints.map(\.transitionNanoseconds), [10, 30])
  }

  func testSupportedHardwareMissingLevelOrEveryPointLeavesCPUsUndriven() throws {
    let shared = [table(start: 0, count: 2, shared: true)]
    let both = [cpu(table: 0, start: 0, count: 2), cpu(table: 0, start: 0, count: 2)]
    let tree = HardwareCells(words: [1, 1, 2, 1])

    let missing = [
      point(100_000_000, level: nil, hardwareCellIndex: 0),
      point(200_000_000, level: 7),
    ]
    let missingBuilt = try XCTUnwrap(
      buildSupported(tree: tree, masks: [1, 1], tables: shared, cpus: both, points: missing))
    XCTAssertEqual(missingBuilt.cpuClusters, [.max, .max])
    XCTAssertEqual(missingBuilt.counts.controlPointCount, 0)

    let unsupported = [
      point(100_000_000, level: 5, hardwareCellIndex: 0),
      point(200_000_000, level: 7, hardwareCellIndex: 2),
    ]
    let unsupportedBuilt = try XCTUnwrap(
      buildSupported(tree: tree, masks: [2, 2], tables: shared, cpus: both, points: unsupported))
    XCTAssertEqual(unsupportedBuilt.cpuClusters, [.max, .max])
    XCTAssertEqual(unsupportedBuilt.counts.clusterCount, 0)
  }

  func testSupportedHardwareFormationRefusesMalformedMasksAndSmallStorage() {
    let tables = [table(start: 0, count: 1, shared: true)]
    let cpus = [cpu(table: 0, start: 0, count: 1)]
    let points = [point(100_000_000, level: 5, hardwareCellIndex: 0)]
    let tree = HardwareCells(words: [1, 1])
    XCTAssertNil(
      buildSupported(
        tree: tree, masks: [1], tables: tables, cpus: cpus, points: points))
    XCTAssertNil(
      buildSupported(
        tree: tree, masks: [1, 1], tables: tables, cpus: cpus, points: points,
        controlCapacity: 0))
  }

  /// Forming clusters costs each CPU, table and copied point once: a machine
  /// of one-point independent clusters stays level per CPU as it grows.
  func testClusterFormationScalesWithCPUsNotWithCPUsSquared() throws {
    func nanosecondsPerCPU(_ count: Int) throws -> Double {
      let tables = (0..<count).map { table(start: $0, count: 1, shared: false) }
      let cpus = (0..<count).map { cpu(table: $0, start: $0, count: 1) }
      let points = (0..<count).map {
        point(UInt64($0 + 1) * 1_000_000, level: UInt32($0 + 1))
      }
      var best = Double.infinity
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let built = build(tables: tables, cpus: cpus, points: points)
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
    print("devicetree frequency clusters: \(small) ns/CPU at 64, \(large) ns/CPU at 4,096")
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}
