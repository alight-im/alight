import TarwinFirmware
import TarwinPower
import TarwinPowerACPI
import XCTest

private func dependency(
  _ cStateIndex: UInt32, _ domain: UInt32,
  _ coordination: AcpiPerformanceCoordination = .softwareAll, processors: UInt32 = 2
) -> AcpiIdleDependencyEntry {
  AcpiIdleDependencyEntry(
    cStateIndex: cStateIndex, domain: domain,
    coordination: coordination, processorCount: processors)
}

private func row(_ start: Int, _ count: Int) -> AcpiIdleDependency {
  AcpiIdleDependency(
    node: AcpiNodeID(index: Int32(start + 1), generation: 1),
    dependencyStart: start, dependencyCount: count)
}

final class AcpiIdleDependencyBindingTests: XCTestCase {
  private func withBinding<R>(
    cpus: [AcpiIdleDependency], dependencies: [AcpiIdleDependencyEntry],
    ranges: [CPUIdleRange], origins: [AcpiIdleStateOrigin],
    _ body: (borrowing AcpiIdleDependencyBinding) -> R
  ) -> R? {
    cpus.withUnsafeBufferPointer { cpuBuffer in
      dependencies.withUnsafeBufferPointer { dependencyBuffer in
        ranges.withUnsafeBufferPointer { rangeBuffer in
          origins.withUnsafeBufferPointer { originBuffer in
            guard
              let binding = AcpiIdleDependencyBinding(
                cpus: cpuBuffer, dependencies: dependencyBuffer,
                idleRanges: rangeBuffer, stateOrigins: originBuffer)
            else { return nil }
            return body(binding)
          }
        }
      }
    }
  }

  private var fixture: (
    cpus: [AcpiIdleDependency], dependencies: [AcpiIdleDependencyEntry],
    ranges: [CPUIdleRange], origins: [AcpiIdleStateOrigin]
  ) {
    (
      cpus: [row(0, 3), row(3, 1)],
      dependencies: [
        dependency(2, 5), dependency(2, 7, .hardwareAll, processors: 1),
        dependency(1, 9, .softwareAny), dependency(0, 5),
      ],
      ranges: [CPUIdleRange(start: 0, count: 3)!, CPUIdleRange(start: 3, count: 2)!],
      origins: [
        .architecturalWait, .cState(0), .cState(2),
        .architecturalWait, .cState(0),
      ]
    )
  }

  func testRawCStateIndexesAreJoinedThroughFilteredStateOrigins() {
    let fixture = self.fixture
    let result = withBinding(
      cpus: fixture.cpus, dependencies: fixture.dependencies,
      ranges: fixture.ranges, origins: fixture.origins
    ) { binding -> Bool in
      XCTAssertEqual(binding.cpuCount, 2)
      XCTAssertEqual(binding.stateCount(cpu: 0), 3)
      XCTAssertEqual(binding.stateCount(cpu: 1), 2)
      XCTAssertEqual(binding.stateCount(cpu: 2), 0)
      XCTAssertEqual(binding.stateIndex(cpu: 0, cStateIndex: 2), 2)
      XCTAssertEqual(binding.stateIndex(cpu: 0, cStateIndex: 0), 1)
      // Raw `_CST` entry one did not survive platform filtering, so it has no
      // enterable idle-table index.
      XCTAssertNil(binding.stateIndex(cpu: 0, cStateIndex: 1))
      XCTAssertNil(binding.stateIndex(cpu: 4, cStateIndex: 2))
      return true
    }
    XCTAssertEqual(result, true)
  }

  func testEnterableStatesExposeTheirDependenciesInFirmwareOrder() {
    let fixture = self.fixture
    let result = withBinding(
      cpus: fixture.cpus, dependencies: fixture.dependencies,
      ranges: fixture.ranges, origins: fixture.origins
    ) { binding -> Bool in
      XCTAssertEqual(binding.dependencyCount(cpu: 0, stateIndex: 2), 2)
      XCTAssertEqual(binding.dependency(cpu: 0, stateIndex: 2, at: 0)?.domain, 5)
      XCTAssertEqual(binding.dependency(cpu: 0, stateIndex: 2, at: 1)?.domain, 7)
      XCTAssertNil(binding.dependency(cpu: 0, stateIndex: 2, at: 2))
      XCTAssertTrue(binding.isCoordinated(cpu: 0, stateIndex: 2))
      XCTAssertEqual(binding.dependency(cpu: 1, stateIndex: 1, at: 0)?.domain, 5)
      return true
    }
    XCTAssertEqual(result, true)
  }

  func testIndependentAndDroppedStatesHaveNoEnterableDependency() {
    let fixture = self.fixture
    let result = withBinding(
      cpus: fixture.cpus, dependencies: fixture.dependencies,
      ranges: fixture.ranges, origins: fixture.origins
    ) { binding -> Bool in
      XCTAssertFalse(binding.isCoordinated(cpu: 0, stateIndex: 0))
      XCTAssertFalse(binding.isCoordinated(cpu: 0, stateIndex: 1))
      XCTAssertEqual(binding.dependencyCount(cpu: 0, stateIndex: 3), 0)
      // Even though raw entry one was dropped and is therefore inert for
      // entry selection, its exact evidence remains queryable by raw index.
      var dropped: [UInt32] = []
      binding.forEachDependency(cpu: 0, cStateIndex: 1) { dropped.append($0.domain) }
      XCTAssertEqual(dropped, [9])
      return true
    }
    XCTAssertEqual(result, true)
  }

  func testLpiAndSyntheticArchitecturalStatesAreNeverCStateDependencies() {
    let result = withBinding(
      cpus: [row(0, 1)], dependencies: [dependency(0, 4)],
      ranges: [CPUIdleRange(start: 0, count: 3)!],
      origins: [.architecturalWait, .lowPowerIdle, .lowPowerIdle]
    ) { binding -> Bool in
      for state in 0..<3 {
        XCTAssertFalse(binding.isCoordinated(cpu: 0, stateIndex: state))
      }
      XCTAssertNil(binding.stateIndex(cpu: 0, cStateIndex: 0))
      return true
    }
    XCTAssertEqual(result, true)
  }

  /// A state query touches only that CPU's dependency row and state slice.
  /// Adding unrelated CPUs does not make the lookup scan the machine.
  func testAStateQueryDoesNotScanUnrelatedCPUs() throws {
    func tables(_ cpuCount: Int) -> (
      cpus: [AcpiIdleDependency], dependencies: [AcpiIdleDependencyEntry],
      ranges: [CPUIdleRange], origins: [AcpiIdleStateOrigin]
    ) {
      var cpus: [AcpiIdleDependency] = []
      var dependencies: [AcpiIdleDependencyEntry] = []
      var ranges: [CPUIdleRange] = []
      var origins: [AcpiIdleStateOrigin] = []
      for cpu in 0..<cpuCount {
        cpus.append(row(cpu, 1))
        dependencies.append(dependency(1, UInt32(cpu)))
        ranges.append(CPUIdleRange(start: cpu * 2, count: 2)!)
        origins += [.architecturalWait, .cState(1)]
      }
      return (cpus, dependencies, ranges, origins)
    }
    func nanosecondsPerQuery(_ cpuCount: Int) -> Double {
      let table = tables(cpuCount)
      let measured = withBinding(
        cpus: table.cpus, dependencies: table.dependencies,
        ranges: table.ranges, origins: table.origins
      ) { binding in
        var best = Double.infinity
        for _ in 0..<3 {
          var start = timespec()
          var end = timespec()
          var total = 0
          clock_gettime(CLOCK_MONOTONIC, &start)
          for _ in 0..<20_000 { total += binding.dependencyCount(cpu: cpuCount - 1, stateIndex: 1) }
          clock_gettime(CLOCK_MONOTONIC, &end)
          XCTAssertEqual(total, 20_000)
          best = min(
            best,
            (Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec))
              / 20_000)
        }
        return best
      }
      guard let measured else {
        XCTFail("generated binding refused")
        return Double.infinity
      }
      return measured
    }
    let small = nanosecondsPerQuery(64)
    let large = nanosecondsPerQuery(4_096)
    print("ACPI idle dependency binding: \(small) ns/query at 64 CPUs, \(large) at 4,096")
    XCTAssertLessThan(large, max(small, 2) * 8)
  }

  func testInconsistentSlicesDoNotBind() {
    let fixture = self.fixture
    XCTAssertNil(
      withBinding(
        cpus: [], dependencies: [], ranges: [], origins: []
      ) { _ in true })
    XCTAssertNil(
      withBinding(
        cpus: fixture.cpus, dependencies: fixture.dependencies,
        ranges: [fixture.ranges[0]], origins: fixture.origins
      ) { _ in true })
    XCTAssertNil(
      withBinding(
        cpus: [row(3, 2)], dependencies: fixture.dependencies,
        ranges: [fixture.ranges[0]], origins: fixture.origins
      ) { _ in true })
    XCTAssertNil(
      withBinding(
        cpus: [row(0, 0)], dependencies: [],
        ranges: [CPUIdleRange(start: 3, count: 3)!], origins: fixture.origins
      ) { _ in true })
  }
}
