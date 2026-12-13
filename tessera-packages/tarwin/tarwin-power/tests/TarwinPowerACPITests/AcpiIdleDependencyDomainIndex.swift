import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func domainIndexDependency(
  _ cStateIndex: UInt32, _ domain: UInt32,
  _ coordination: AcpiPerformanceCoordination = .softwareAll, processors: UInt32 = 2
) -> AcpiIdleDependencyEntry {
  AcpiIdleDependencyEntry(
    cStateIndex: cStateIndex, domain: domain,
    coordination: coordination, processorCount: processors)
}

private func domainIndexRow(_ start: Int, _ count: Int) -> AcpiIdleDependency {
  AcpiIdleDependency(
    node: AcpiNodeID(index: Int32(start + 1), generation: 1),
    dependencyStart: start, dependencyCount: count)
}

private func withDomainIndex<R>(
  cpus: [AcpiIdleDependency], dependencies: [AcpiIdleDependencyEntry],
  domainCapacity: Int, membershipCapacity: Int,
  _ body: (Result<AcpiIdleDependencyDomainIndex, AcpiIdleDependencyDomainIndexFailure>) -> R
) -> R {
  cpus.withUnsafeBufferPointer { cpuBuffer in
    dependencies.withUnsafeBufferPointer { dependencyBuffer in
      let domains = UnsafeMutableBufferPointer<AcpiIdleDependencyDomain>.allocate(
        capacity: domainCapacity)
      let members = UnsafeMutableBufferPointer<Int32>.allocate(capacity: membershipCapacity)
      defer {
        domains.deallocate()
        members.deallocate()
      }
      return body(
        AcpiIdleDependencyDomainIndex.make(
          cpus: cpuBuffer, dependencies: dependencyBuffer,
          domains: domains, kernelCPUs: members))
    }
  }
}

final class AcpiIdleDependencyDomainIndexTests: XCTestCase {
  private var membershipFixture: (
    cpus: [AcpiIdleDependency], dependencies: [AcpiIdleDependencyEntry]
  ) {
    (
      cpus: [domainIndexRow(0, 3), domainIndexRow(3, 2), domainIndexRow(5, 1), domainIndexRow(6, 1)],
      dependencies: [
        domainIndexDependency(2, 5, processors: 3),
        domainIndexDependency(1, 4, .softwareAny),
        domainIndexDependency(2, 5, processors: 3),
        domainIndexDependency(2, 5, processors: 3),
        domainIndexDependency(1, 4, .softwareAny),
        domainIndexDependency(2, 5, processors: 3),
        domainIndexDependency(1, 5, .hardwareAll, processors: 1),
      ]
    )
  }

  func testDomainsGroupKernelMembersWithoutScanningDecoderRows() {
    let fixture = membershipFixture
    let answer = withDomainIndex(
      cpus: fixture.cpus, dependencies: fixture.dependencies,
      domainCapacity: 4, membershipCapacity: 8
    ) { result -> Bool in
      guard case .success(let index) = result else {
        XCTFail("domain index refused valid rows")
        return false
      }
      XCTAssertEqual(index.domainCount, 3)
      XCTAssertEqual(index.membershipCount, 6)

      guard let shared = index.domain(cStateIndex: 2, domain: 5) else {
        XCTFail("shared domain missing")
        return false
      }
      XCTAssertEqual(shared.coordination, .softwareAll)
      XCTAssertEqual(shared.processorCount, 3)
      XCTAssertEqual(shared.kernelCPUCount, 3)
      var members: [Int] = []
      index.forEachKernelCPU(cStateIndex: 2, domain: 5) { members.append($0) }
      XCTAssertEqual(members, [0, 1, 2])
      XCTAssertTrue(index.containsKernelCPU(2, cStateIndex: 2, domain: 5))
      XCTAssertFalse(index.containsKernelCPU(3, cStateIndex: 2, domain: 5))

      XCTAssertEqual(index.kernelCPUCount(cStateIndex: 1, domain: 4), 2)
      XCTAssertEqual(index.kernelCPU(cStateIndex: 1, domain: 4, at: 0), 0)
      XCTAssertEqual(index.kernelCPU(cStateIndex: 1, domain: 4, at: 1), 1)
      XCTAssertNil(index.kernelCPU(cStateIndex: 1, domain: 4, at: 2))
      XCTAssertEqual(index.domain(cStateIndex: 1, domain: 4)?.coordination, .softwareAny)

      // Domain number five means another domain under C-state one.
      XCTAssertEqual(index.kernelCPUCount(cStateIndex: 1, domain: 5), 1)
      XCTAssertEqual(index.kernelCPU(cStateIndex: 1, domain: 5, at: 0), 3)
      XCTAssertEqual(index.domain(cStateIndex: 1, domain: 5)?.coordination, .hardwareAll)
      XCTAssertNil(index.domain(cStateIndex: 3, domain: 5))
      return true
    }
    XCTAssertTrue(answer)
  }

  func testEmptyDependencyEvidenceBuildsAnEmptyIndex() {
    let answer = withDomainIndex(
      cpus: [domainIndexRow(0, 0), domainIndexRow(0, 0)], dependencies: [],
      domainCapacity: 0, membershipCapacity: 0
    ) { result -> Bool in
      guard case .success(let index) = result else {
        XCTFail("empty dependency evidence refused")
        return false
      }
      XCTAssertEqual(index.domainCount, 0)
      XCTAssertEqual(index.membershipCount, 0)
      XCTAssertNil(index.domain(cStateIndex: 1, domain: 1))
      return true
    }
    XCTAssertTrue(answer)
  }

  func testMalformedSlicesAndZeroWidthsAreRefused() {
    let valid = [domainIndexDependency(1, 1)]
    for cpus in [
      [domainIndexRow(-1, 1)],
      [domainIndexRow(0, 2)],
      [domainIndexRow(1, 1), domainIndexRow(0, 1)],
      [domainIndexRow(0, 1), domainIndexRow(0, 1)],
    ] {
      let answer = withDomainIndex(
        cpus: cpus, dependencies: valid, domainCapacity: 1, membershipCapacity: 1
      ) { result -> AcpiIdleDependencyDomainIndexFailure? in
        guard case .failure(let failure) = result else { return nil }
        return failure
      }
      XCTAssertEqual(answer, .malformedInput)
    }

    let zeroWidth = withDomainIndex(
      cpus: [domainIndexRow(0, 1)],
      dependencies: [domainIndexDependency(1, 1, processors: 0)],
      domainCapacity: 1, membershipCapacity: 1
    ) { result -> AcpiIdleDependencyDomainIndexFailure? in
      guard case .failure(let failure) = result else { return nil }
      return failure
    }
    XCTAssertEqual(zeroWidth, .malformedInput)
  }

  func testInconsistentDomainsAndOverflowingMembershipAreRefused() {
    let first = domainIndexDependency(1, 7, .softwareAll, processors: 2)
    for second in [
      domainIndexDependency(1, 7, .softwareAny, processors: 2),
      domainIndexDependency(1, 7, .softwareAll, processors: 3),
    ] {
      let answer = withDomainIndex(
        cpus: [domainIndexRow(0, 1), domainIndexRow(1, 1)], dependencies: [first, second],
        domainCapacity: 1, membershipCapacity: 2
      ) { result -> AcpiIdleDependencyDomainIndexFailure? in
        guard case .failure(let failure) = result else { return nil }
        return failure
      }
      XCTAssertEqual(answer, .inconsistentDomain)
    }

    let overflowing = withDomainIndex(
      cpus: [domainIndexRow(0, 1), domainIndexRow(1, 1), domainIndexRow(2, 1)],
      dependencies: [first, first, first],
      domainCapacity: 1, membershipCapacity: 3
    ) { result -> AcpiIdleDependencyDomainIndexFailure? in
      guard case .failure(let failure) = result else { return nil }
      return failure
    }
    XCTAssertEqual(overflowing, .inconsistentDomain)
  }

  func testCapacityFailureLeavesPinnedOutputsUntouched() {
    let fixture = membershipFixture
    fixture.cpus.withUnsafeBufferPointer { cpuBuffer in
      fixture.dependencies.withUnsafeBufferPointer { dependencyBuffer in
        let domains = UnsafeMutableBufferPointer<AcpiIdleDependencyDomain>.allocate(capacity: 1)
        let members = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 1)
        defer {
          domains.deallocate()
          members.deallocate()
        }
        let sentinel = AcpiIdleDependencyDomain(
          cStateIndex: .max, domain: .max, coordination: .hardwareAll, processorCount: .max,
          kernelCPUStart: -1, kernelCPUCount: -1)
        domains.initializeElement(at: 0, to: sentinel)
        members.initializeElement(at: 0, to: -1)
        XCTAssertEqual(
          AcpiIdleDependencyDomainIndex.make(
            cpus: cpuBuffer, dependencies: dependencyBuffer,
            domains: domains, kernelCPUs: members
          ).failure, .capacity)
        XCTAssertEqual(domains[0], sentinel)
        XCTAssertEqual(members[0], -1)
      }
    }
  }

  /// Cold construction is linear in dependency statements rather than a
  /// cross-product of CPUs and domains: eight times the statements costs no
  /// more than about eight times as much per statement.
  func testConstructionScalesWithDependencyStatements() throws {
    func tables(_ cpuCount: Int) -> (
      cpus: [AcpiIdleDependency], dependencies: [AcpiIdleDependencyEntry]
    ) {
      var cpus: [AcpiIdleDependency] = []
      var dependencies: [AcpiIdleDependencyEntry] = []
      for cpu in 0..<cpuCount {
        cpus.append(domainIndexRow(cpu, 1))
        dependencies.append(domainIndexDependency(1, UInt32(cpu / 2), processors: 2))
      }
      return (cpus, dependencies)
    }
    func nanosecondsPerDependency(_ cpuCount: Int) throws -> Double {
      let table = tables(cpuCount)
      return table.cpus.withUnsafeBufferPointer { cpuBuffer in
        table.dependencies.withUnsafeBufferPointer { dependencyBuffer in
          let domains = UnsafeMutableBufferPointer<AcpiIdleDependencyDomain>.allocate(
            capacity: cpuCount / 2 + 1)
          let members = UnsafeMutableBufferPointer<Int32>.allocate(capacity: cpuCount)
          defer {
            domains.deallocate()
            members.deallocate()
          }
          var best = Double.infinity
          for _ in 0..<4 {
            var start = timespec()
            var end = timespec()
            clock_gettime(CLOCK_MONOTONIC, &start)
            let result = AcpiIdleDependencyDomainIndex.make(
              cpus: cpuBuffer, dependencies: dependencyBuffer,
              domains: domains, kernelCPUs: members)
            clock_gettime(CLOCK_MONOTONIC, &end)
            guard case .success(let index) = result else {
              XCTFail("generated domain index refused")
              return Double.infinity
            }
            XCTAssertEqual(index.membershipCount, cpuCount)
            best = min(
              best,
              (Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec))
                / Double(cpuCount))
          }
          return best
        }
      }
    }
    let small = try nanosecondsPerDependency(128)
    let large = try nanosecondsPerDependency(1_024)
    print("ACPI idle domain construction: \(small) ns/dependency at 128, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 200) * 8)
  }

  /// Membership lookup is a binary search in normalized domains and members:
  /// adding unrelated CPUs must not multiply its cost.
  func testMembershipLookupDoesNotScanUnrelatedCPUs() throws {
    func tables(_ cpuCount: Int) -> (
      cpus: [AcpiIdleDependency], dependencies: [AcpiIdleDependencyEntry]
    ) {
      var cpus: [AcpiIdleDependency] = []
      var dependencies: [AcpiIdleDependencyEntry] = []
      for cpu in 0..<cpuCount {
        cpus.append(domainIndexRow(cpu, 1))
        dependencies.append(
          domainIndexDependency(1, UInt32(cpu / 2), processors: 2))
      }
      return (cpus, dependencies)
    }
    func nanosecondsPerLookup(_ cpuCount: Int) throws -> Double {
      let table = tables(cpuCount)
      return withDomainIndex(
        cpus: table.cpus, dependencies: table.dependencies,
        domainCapacity: cpuCount / 2 + 1, membershipCapacity: cpuCount
      ) { result -> Double in
        guard case .success(let index) = result else {
          XCTFail("generated domain index refused")
          return Double.infinity
        }
        var best = Double.infinity
        for _ in 0..<3 {
          var start = timespec()
          var end = timespec()
          var total = 0
          let cpu = cpuCount - 1
          let domain = UInt32(cpu / 2)
          clock_gettime(CLOCK_MONOTONIC, &start)
          for _ in 0..<20_000 {
            if index.containsKernelCPU(cpu, cStateIndex: 1, domain: domain) { total += 1 }
          }
          clock_gettime(CLOCK_MONOTONIC, &end)
          XCTAssertEqual(total, 20_000)
          best = min(
            best,
            (Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec))
              / 20_000)
        }
        return best
      }
    }
    let small = try nanosecondsPerLookup(64)
    let large = try nanosecondsPerLookup(4_096)
    print("ACPI idle domain index: \(small) ns/lookup at 64 CPUs, \(large) at 4,096")
    XCTAssertLessThan(large, max(small, 2) * 8)
  }
}
