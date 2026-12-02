import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitStatusTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func insert(
    _ registry: inout DeviceKitRegistry, id: UInt64, provider: UInt64 = 0
  ) {
    XCTAssertNil(
      registry.insert(
        id: id, stableID: StableNodeID(high: 0, low: id), name: "node-\(id)",
        provider: provider, properties: ["pci.vendor": .u64(0x10ec)]))
  }

  private func binding(process: UInt64, version: String) -> DriverBinding {
    DriverBinding(
      process: process, packageDigest: 0xd16e57, version: version,
      driverAPI: DriverAPIVersion(year: 26, month: 11)!)
  }

  func testStatusProjectsEveryLiveNodeInBootOrderWithExactDriverAndRestartFacts() {
    var registry = DeviceKitRegistry()!
    insert(&registry, id: 9)
    insert(&registry, id: 2)
    insert(&registry, id: 7, provider: 2)
    XCTAssertNil(registry.transition(2, to: .matching))
    XCTAssertNil(registry.transition(2, to: .starting))
    XCTAssertNil(registry.transition(2, to: .running))
    XCTAssertNil(registry.setPowerState(2, state: .standby))
    XCTAssertNil(registry.bindDriver(2, driver: binding(process: 44, version: "1.2.3")))

    let rows = registry.status(restartCounts: [2: 3, 99: 8])
    XCTAssertEqual(rows.map(\.node.id), [2, 7, 9])
    XCTAssertEqual(rows.map(\.restartCount), [3, 0, 0])
    XCTAssertEqual(rows[0].node.state, .running)
    XCTAssertEqual(rows[0].node.powerState, .standby)
    XCTAssertEqual(rows[0].node.driver?.process, 44)
    XCTAssertEqual(rows[0].node.driver?.version, "1.2.3")
    XCTAssertEqual(rows[0].node.driver?.driverAPI, DriverAPIVersion(year: 26, month: 11))
    XCTAssertEqual(rows[0].node.properties["pci.vendor"], .u64(0x10ec))
  }

  func testStatusCountIsTheSupervisorsCandidateLocalRestartOrdinal() {
    var registry = DeviceKitRegistry()!
    insert(&registry, id: 1)
    let api = DriverAPIVersion(year: 26, month: 11)!
    let candidate = MatchCandidate(
      package: "pkg", driver: "driver",
      dictionary: MatchDictionary(forms: [("pci.vendor", .scalar(.u64(0x10ec)))], score: 10)!,
      driverAPI: api)
    var supervisor = NodeSupervisor(
      node: 1, stableID: StableNodeID(high: 0, low: 1), candidates: [candidate])
    _ = supervisor.candidateAvailable()
    _ = supervisor.probeAccepted()
    _ = supervisor.started()
    _ = supervisor.driverFailed(at: 10, cause: .crash)
    XCTAssertEqual(supervisor.restartOrdinal, 1)
    XCTAssertEqual(registry.status(restartCounts: [1: supervisor.restartOrdinal]).first?.restartCount, 1)
  }

  func testStatusIsASnapshotAndRemovedNodesAreAbsent() {
    var registry = DeviceKitRegistry()!
    insert(&registry, id: 1)
    insert(&registry, id: 2, provider: 1)
    insert(&registry, id: 3, provider: 2)
    let before = registry.status(restartCounts: [2: 1])
    XCTAssertEqual(before.map(\.node.id), [1, 2, 3])

    registry.removeSubtree(root: 2)
    XCTAssertEqual(registry.status(restartCounts: [2: 1]).map(\.node.id), [1])
    // The earlier snapshot remains immutable evidence of what the command saw.
    XCTAssertEqual(before.map(\.node.id), [1, 2, 3])
    XCTAssertEqual(before[1].restartCount, 1)
  }

  func testStatusBenchmarkAtRegistryScale() {
    func populated(_ count: UInt64) -> DeviceKitRegistry {
      var registry = DeviceKitRegistry(nodeLimit: 4096)!
      for id in UInt64(1)...count { insert(&registry, id: id) }
      return registry
    }
    func measure(_ registry: DeviceKitRegistry, iterations: Int) -> UInt64 {
      var rows = 0
      let counts = Dictionary(uniqueKeysWithValues: (1...UInt64(4096)).map { ($0, UInt32($0 & 3)) })
      let start = Self.nanoseconds()
      for _ in 0..<iterations { rows += registry.status(restartCounts: counts).count }
      let end = Self.nanoseconds()
      XCTAssertEqual(rows, iterations * registry.status().count)
      return end - start
    }

    let iterations = 128
    let small = measure(populated(512), iterations: iterations)
    let large = measure(populated(4096), iterations: iterations)
    print("devicekit status benchmark: \(small) ns small, \(large) ns large for \(iterations) snapshots")
  }
}
