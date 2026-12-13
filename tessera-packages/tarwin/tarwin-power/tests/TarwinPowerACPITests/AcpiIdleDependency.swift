import TarwinFirmware
import TarwinPower
import TarwinPowerACPI
import XCTest

// `_CSD` fixtures over the wake* AML helpers of AcpiDeviceWake.swift. Every
// nonempty dependency object is paired with the `_CST` state list its indexes
// name, exactly as ACPI correlates the two objects.

private func wakeBuffer(_ bytes: [UInt8]) -> [UInt8] {
  [0x11] + wakePackageLength(wakeInteger(UInt32(bytes.count)) + bytes)
}

private func registerBuffer(space: UInt8, bitWidth: UInt8, bitOffset: UInt8, address: UInt64)
  -> [UInt8]
{
  var bytes = [0x82, 0x0c, 0x00, space, bitWidth, bitOffset, 1]
  for byte in 0..<8 { bytes.append(UInt8(address >> (8 * byte) & 0xff)) }
  bytes += [0x79, 0x00]
  return wakeBuffer(bytes)
}

private func wakeInteger64(_ value: UInt64) -> [UInt8] {
  if value <= UInt64(UInt32.max) { return wakeInteger(UInt32(value)) }
  return [0x0e] + (0..<8).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
}

private func cstObject(
  stateCount: Int = 3, latencies: [UInt32]? = nil, powers: [UInt64]? = nil,
  addresses: [UInt64]? = nil
) -> [UInt8] {
  var states: [[UInt8]] = [wakeInteger(UInt32(stateCount))]
  for index in 0..<stateCount {
    states.append(
      wakePackage([
        registerBuffer(
          space: 0x7f, bitWidth: 1, bitOffset: UInt8(index),
            address: addresses?[index] ?? UInt64(index)),
        wakeInteger(UInt32(index % 3 + 1)), wakeInteger(latencies?[index] ?? UInt32(10 + index)),
        wakeInteger64(powers?[index] ?? UInt64(100 + index)),
      ]))
  }
  return wakeName("_CST", wakePackage(states))
}

private func csdEntry(
  count: UInt32 = 6, revision: UInt32 = 0, domain: UInt32, coordination: UInt32,
  processors: UInt32, index: UInt32
) -> [UInt8] {
  wakePackage([
    wakeInteger(count), wakeInteger(revision), wakeInteger(domain),
    wakeInteger(coordination), wakeInteger(processors), wakeInteger(index),
  ])
}

private func csdPackage(_ entries: [[UInt8]]) -> [UInt8] {
  wakeName("_CSD", wakePackage(entries))
}

private func csdProcessor(
  _ name: String, uid: UInt32, csd: [UInt8], cst: [UInt8]? = nil
) -> [UInt8] {
  wakeDevice(
    name,
    wakeName("_HID", [0x0d] + Array("ACPI0007".utf8) + [0])
      + wakeName("_UID", wakeInteger(uid))
      + (cst ?? cstObject())
      + csd)
}

private struct DecodedDependencies {
  var tables: AcpiIdleDependencyTables
  var cpus: [AcpiIdleDependency]
  var entries: [AcpiIdleDependencyEntry]

  func entries(of cpu: Int) -> [AcpiIdleDependencyEntry] {
    let row = cpus[cpu]
    return Array(entries[row.dependencyStart..<(row.dependencyStart + row.dependencyCount)])
  }
}

private func decodeDependencies(
  _ acpi: inout Firmware, uids: [UInt64], cpuCapacity: Int? = nil,
  dependencyCapacity: Int = 128
) -> Result<DecodedDependencies, AcpiIdleDependencyFailure> {
  let cpus = UnsafeMutableBufferPointer<AcpiIdleDependency>.allocate(
    capacity: cpuCapacity ?? max(uids.count, 1))
  let entryStorage = UnsafeMutableBufferPointer<AcpiIdleDependencyEntry>.allocate(
    capacity: max(dependencyCapacity, 1))
  let entries = UnsafeMutableBufferPointer(
    start: entryStorage.baseAddress, count: dependencyCapacity)
  defer {
    cpus.deallocate()
    entryStorage.deallocate()
  }
  return acpiIdleDependencyDomains(
    &acpi, processorUIDs: uids, cpus: cpus, dependencies: entries
  ).map { tables in
    DecodedDependencies(
      tables: tables, cpus: Array(cpus[0..<tables.cpuCount]),
      entries: Array(entries[0..<tables.dependencyCount]))
  }
}

final class AcpiIdleDependencyTests: XCTestCase {
  func testMultiEntryObjectsDecodeIntoExactPerCPUSlices() throws {
    let first = csdEntry(domain: 3, coordination: 0xfc, processors: 2, index: 1)
    let second = csdEntry(domain: 4, coordination: 0xfd, processors: 2, index: 2)
    let object = csdPackage([first, second])
    var acpi = loaded(
      wakeDefinitionBlock(
        csdProcessor("CP00", uid: 0, csd: object)
          + csdProcessor("CP01", uid: 1, csd: object)))
    let decoded = try decodeDependencies(&acpi, uids: [0, 1]).get()
    XCTAssertEqual(decoded.tables, AcpiIdleDependencyTables(cpuCount: 2, dependencyCount: 4))
    XCTAssertEqual(decoded.cpus[0].dependencyStart, 0)
    XCTAssertEqual(decoded.cpus[0].dependencyCount, 2)
    XCTAssertEqual(decoded.cpus[1].dependencyStart, 2)
    XCTAssertEqual(decoded.cpus[1].dependencyCount, 2)
    XCTAssertEqual(
      decoded.entries(of: 0),
      [
        AcpiIdleDependencyEntry(
          cStateIndex: 1, domain: 3, coordination: .softwareAll, processorCount: 2),
        AcpiIdleDependencyEntry(
          cStateIndex: 2, domain: 4, coordination: .softwareAny, processorCount: 2),
      ])
    XCTAssertEqual(decoded.entries(of: 1), decoded.entries(of: 0))
    XCTAssertNotEqual(decoded.cpus[0].node, decoded.cpus[1].node)
  }

  func testOneCStateMayBelongToSeveralDomains() throws {
    let object = csdPackage([
      csdEntry(domain: 1, coordination: 0xfc, processors: 1, index: 1),
      csdEntry(domain: 2, coordination: 0xfd, processors: 1, index: 1),
    ])
    var acpi = loaded(wakeDefinitionBlock(csdProcessor("CP00", uid: 0, csd: object)))
    let decoded = try decodeDependencies(&acpi, uids: [0]).get()
    XCTAssertEqual(decoded.entries(of: 0).map(\.domain), [1, 2])
    XCTAssertEqual(decoded.entries(of: 0).map(\.cStateIndex), [1, 1])
  }

  func testDomainNumbersAreScopedByCStateIndex() throws {
    // Domain 7 of C-state 1 and domain 7 of C-state 2 are different
    // dependency statements, so different coordination is not contradictory.
    let object = csdPackage([
      csdEntry(domain: 7, coordination: 0xfc, processors: 1, index: 1),
      csdEntry(domain: 7, coordination: 0xfd, processors: 1, index: 2),
    ])
    var acpi = loaded(wakeDefinitionBlock(csdProcessor("CP00", uid: 0, csd: object)))
    let decoded = try decodeDependencies(&acpi, uids: [0]).get()
    XCTAssertEqual(decoded.entries(of: 0).map(\.coordination), [.softwareAll, .softwareAny])
  }

  func testAProcessorWithoutCsdIsIndependent() throws {
    var acpi = loaded(
      wakeDefinitionBlock(
        csdProcessor(
          "CP00", uid: 0,
          csd: csdPackage([csdEntry(domain: 1, coordination: 0xfe, processors: 2, index: 1)]))
          + csdProcessor("CP01", uid: 1, csd: [])))
    let decoded = try decodeDependencies(&acpi, uids: [0, 1]).get()
    XCTAssertEqual(decoded.entries(of: 0).map(\.coordination), [.hardwareAll])
    XCTAssertEqual(decoded.entries(of: 1), [])
  }

  func testAnEmptyCsdNeedsNoCstAndNamesNoDependencies() throws {
    let empty = csdPackage([])
    var acpi = loaded(
      wakeDefinitionBlock(csdProcessor("CP00", uid: 0, csd: empty, cst: [])))
    let decoded = try decodeDependencies(&acpi, uids: [0]).get()
    XCTAssertEqual(decoded.tables.dependencyCount, 0)
    XCTAssertEqual(decoded.entries(of: 0), [])
  }

  func testEveryCoordinationKindDecodes() throws {
    func object(_ domain: UInt32, _ coordination: UInt32) -> [UInt8] {
      csdPackage([csdEntry(domain: domain, coordination: coordination, processors: 1, index: 1)])
    }
    var acpi = loaded(
      wakeDefinitionBlock(
        csdProcessor("CP00", uid: 0, csd: object(0, 0xfc))
          + csdProcessor("CP01", uid: 1, csd: object(1, 0xfd))
          + csdProcessor("CP02", uid: 2, csd: object(2, 0xfe))))
    let decoded = try decodeDependencies(&acpi, uids: [0, 1, 2]).get()
    XCTAssertEqual(
      decoded.cpus.indices.map { decoded.entries(of: $0).first?.coordination },
      [.softwareAll, .softwareAny, .hardwareAll])
  }

  func testMalformedDependencyShapesRefuseTheWholeRead() {
    // Wrong entry count, a nonzero revision, an unknown coordination type, a
    // zero processor count, an index with no `_CST` state and a non-package
    // row are each malformed.
    for csd in [
      csdPackage([csdEntry(count: 5, domain: 1, coordination: 0xfc, processors: 2, index: 1)]),
      csdPackage([csdEntry(revision: 1, domain: 1, coordination: 0xfc, processors: 2, index: 1)]),
      csdPackage([csdEntry(domain: 1, coordination: 0xfb, processors: 2, index: 1)]),
      csdPackage([csdEntry(domain: 1, coordination: 0xfc, processors: 0, index: 1)]),
      csdPackage([csdEntry(domain: 1, coordination: 0xfc, processors: 2, index: 3)]),
      csdPackage([wakeInteger(0)]),
    ] {
      var acpi = loaded(wakeDefinitionBlock(csdProcessor("CP00", uid: 0, csd: csd)))
      XCTAssertEqual(decodeDependencies(&acpi, uids: [0]).failure, .malformedTable)
    }
  }

  func testACstLatencyWiderThanAWordIsMalformed() {
    let dependency = csdPackage([
      csdEntry(domain: 1, coordination: 0xfc, processors: 1, index: 1)
    ])
    var acpi = loaded(
      wakeDefinitionBlock(
        csdProcessor(
          "CP00", uid: 0, csd: dependency,
          cst: cstObject(latencies: [10, 65_536, 12]))))
    XCTAssertEqual(decodeDependencies(&acpi, uids: [0]).failure, .malformedTable)

    let states = UnsafeMutableBufferPointer<CPUIdleState>.allocate(capacity: 4)
    let ranges = UnsafeMutableBufferPointer<CPUIdleRange>.allocate(capacity: 1)
    let origins = UnsafeMutableBufferPointer<AcpiIdleStateOrigin>.allocate(capacity: 4)
    defer {
      states.deallocate()
      ranges.deallocate()
      origins.deallocate()
    }
    guard let platform = AcpiIdlePlatform(
      processor: .arm, timerAlwaysRuns: false, cStateResidencyFactor: 3)
    else {
      XCTFail("fixed platform refused")
      return
    }
    XCTAssertEqual(
      acpiIdleStatesWithOrigins(
        &acpi, platform: platform, processorUIDs: [0],
        states: states, ranges: ranges, stateOrigins: origins
      ).failure, .malformedState)
  }

  func testACstPowerWiderThanADwordIsMalformed() {
    let dependency = csdPackage([
      csdEntry(domain: 1, coordination: 0xfc, processors: 1, index: 1)
    ])
    var acpi = loaded(
      wakeDefinitionBlock(
        csdProcessor(
          "CP00", uid: 0, csd: dependency,
          cst: cstObject(powers: [100, UInt64(UInt32.max) + 1, 102]))))
    XCTAssertEqual(decodeDependencies(&acpi, uids: [0]).failure, .malformedTable)

    let states = UnsafeMutableBufferPointer<CPUIdleState>.allocate(capacity: 4)
    let ranges = UnsafeMutableBufferPointer<CPUIdleRange>.allocate(capacity: 1)
    let origins = UnsafeMutableBufferPointer<AcpiIdleStateOrigin>.allocate(capacity: 4)
    defer {
      states.deallocate()
      ranges.deallocate()
      origins.deallocate()
    }
    guard let platform = AcpiIdlePlatform(
      processor: .arm, timerAlwaysRuns: false, cStateResidencyFactor: 3)
    else {
      XCTFail("fixed platform refused")
      return
    }
    XCTAssertEqual(
      acpiIdleStatesWithOrigins(
        &acpi, platform: platform, processorUIDs: [0],
        states: states, ranges: ranges, stateOrigins: origins
      ).failure, .malformedState)
  }

  func testDuplicateCStateRegisterAddressesAreMalformed() {
    let dependency = csdPackage([
      csdEntry(domain: 1, coordination: 0xfc, processors: 1, index: 1)
    ])
    let duplicateStates = cstObject(addresses: [0, 0, 2])
    var acpi = loaded(
      wakeDefinitionBlock(csdProcessor("CP00", uid: 0, csd: dependency, cst: duplicateStates)))
    XCTAssertEqual(decodeDependencies(&acpi, uids: [0]).failure, .malformedTable)

    let states = UnsafeMutableBufferPointer<CPUIdleState>.allocate(capacity: 4)
    let ranges = UnsafeMutableBufferPointer<CPUIdleRange>.allocate(capacity: 1)
    let origins = UnsafeMutableBufferPointer<AcpiIdleStateOrigin>.allocate(capacity: 4)
    defer {
      states.deallocate()
      ranges.deallocate()
      origins.deallocate()
    }
    guard let platform = AcpiIdlePlatform(
      processor: .arm, timerAlwaysRuns: false, cStateResidencyFactor: 3)
    else {
      XCTFail("fixed platform refused")
      return
    }
    XCTAssertEqual(
      acpiIdleStatesWithOrigins(
        &acpi, platform: platform, processorUIDs: [0],
        states: states, ranges: ranges, stateOrigins: origins
      ).failure, .malformedState)
  }

  func testNonemptyCsdWithoutOrWithMalformedCstIsRefused() {
    let dependency = csdPackage([
      csdEntry(domain: 1, coordination: 0xfc, processors: 1, index: 1)
    ])
    var absent = loaded(
      wakeDefinitionBlock(csdProcessor("CP00", uid: 0, csd: dependency, cst: [])))
    XCTAssertEqual(decodeDependencies(&absent, uids: [0]).failure, .malformedTable)

    let badCount = wakeName(
      "_CST",
      wakePackage([
        wakeInteger(2),
        wakePackage([
          registerBuffer(space: 0x7f, bitWidth: 1, bitOffset: 0, address: 0),
          wakeInteger(1), wakeInteger(1), wakeInteger(1),
        ]),
      ]))
    var malformed = loaded(
      wakeDefinitionBlock(csdProcessor("CP00", uid: 0, csd: dependency, cst: badCount)))
    XCTAssertEqual(decodeDependencies(&malformed, uids: [0]).failure, .malformedTable)
  }

  func testDisagreeingDomainMembersAreMalformed() {
    // Two processors name the same C-state domain with different coordination.
    var acpi = loaded(
      wakeDefinitionBlock(
        csdProcessor(
          "CP00", uid: 0,
          csd: csdPackage([csdEntry(domain: 2, coordination: 0xfc, processors: 2, index: 1)]))
          + csdProcessor(
            "CP01", uid: 1,
            csd: csdPackage([csdEntry(domain: 2, coordination: 0xfd, processors: 2, index: 1)]))))
    XCTAssertEqual(decodeDependencies(&acpi, uids: [0, 1]).failure, .malformedTable)

    // The processor count is part of the same domain statement too.
    var counts = loaded(
      wakeDefinitionBlock(
        csdProcessor(
          "CP00", uid: 0,
          csd: csdPackage([csdEntry(domain: 2, coordination: 0xfc, processors: 2, index: 1)]))
          + csdProcessor(
            "CP01", uid: 1,
            csd: csdPackage([csdEntry(domain: 2, coordination: 0xfc, processors: 3, index: 1)]))))
    XCTAssertEqual(decodeDependencies(&counts, uids: [0, 1]).failure, .malformedTable)
  }

  func testDuplicateStatementsRemainEvidenceButCountOneMember() throws {
    let row = csdEntry(domain: 4, coordination: 0xfc, processors: 2, index: 1)
    let object = csdPackage([row, row])
    var acpi = loaded(
      wakeDefinitionBlock(
        csdProcessor("CP00", uid: 0, csd: object)
          + csdProcessor("CP01", uid: 1, csd: object)))
    let decoded = try decodeDependencies(&acpi, uids: [0, 1]).get()
    XCTAssertEqual(decoded.tables.dependencyCount, 4)
    XCTAssertEqual(decoded.entries(of: 0).count, 2)
  }

  func testMoreKernelProcessorsThanTheDomainHoldsAreMalformed() {
    // Firmware says the domain has two processors; three distinct kernel
    // CPUs declare it.
    let object = csdPackage([csdEntry(domain: 4, coordination: 0xfc, processors: 2, index: 1)])
    var acpi = loaded(
      wakeDefinitionBlock(
        csdProcessor("CP00", uid: 0, csd: object) + csdProcessor("CP01", uid: 1, csd: object)
          + csdProcessor("CP02", uid: 2, csd: object)))
    XCTAssertEqual(decodeDependencies(&acpi, uids: [0, 1, 2]).failure, .malformedTable)
  }

  func testMalformedFirmwareLeavesPinnedOutputsUntouched() {
    let malformed = csdPackage([
      csdEntry(domain: 1, coordination: 0xfc, processors: 1, index: 99)
    ])
    var acpi = loaded(wakeDefinitionBlock(csdProcessor("CP00", uid: 0, csd: malformed)))
    let cpus = UnsafeMutableBufferPointer<AcpiIdleDependency>.allocate(capacity: 1)
    let entries = UnsafeMutableBufferPointer<AcpiIdleDependencyEntry>.allocate(capacity: 1)
    defer {
      cpus.deallocate()
      entries.deallocate()
    }
    let sentinelRow = AcpiIdleDependency(
      node: AcpiNodeID(index: -1, generation: -1), dependencyStart: -1, dependencyCount: -1)
    let sentinelEntry = AcpiIdleDependencyEntry(
      cStateIndex: .max, domain: .max, coordination: .hardwareAll, processorCount: .max)
    cpus.initializeElement(at: 0, to: sentinelRow)
    entries.initializeElement(at: 0, to: sentinelEntry)
    XCTAssertEqual(
      acpiIdleDependencyDomains(
        &acpi, processorUIDs: [0], cpus: cpus, dependencies: entries
      ).failure, .malformedTable)
    XCTAssertEqual(cpus[0], sentinelRow)
    XCTAssertEqual(entries[0], sentinelEntry)
  }

  func testCapacityAndProcessorFailures() {
    let object = csdPackage([csdEntry(domain: 1, coordination: 0xfc, processors: 1, index: 1)])
    var acpi = loaded(wakeDefinitionBlock(csdProcessor("CP00", uid: 0, csd: object)))
    XCTAssertEqual(decodeDependencies(&acpi, uids: [0], cpuCapacity: 0).failure, .capacity)
    XCTAssertEqual(decodeDependencies(&acpi, uids: [0], dependencyCapacity: 0).failure, .capacity)
    // A CPU whose UID no processor object has.
    XCTAssertEqual(decodeDependencies(&acpi, uids: [9]).failure, .processors)
    // An empty machine.
    XCTAssertEqual(decodeDependencies(&acpi, uids: []).failure, .capacity)
  }

  /// The boot read is proportional to the kernel's CPUs, not to some
  /// squared enumeration of them: 512 processors cost about eight times as
  /// long as 64, never sixty-four times.
  func testTheReadScalesWithTheProcessors() throws {
    func block(count: Int) -> [UInt8] {
      let digits = Array("0123456789ABCDEF".utf8)
      var devices: [UInt8] = []
      for position in 0..<count {
        let name = String(decoding: [
          0x43, digits[position >> 8 & 0xf], digits[position >> 4 & 0xf], digits[position & 0xf],
        ], as: UTF8.self)
        devices += csdProcessor(
          name, uid: UInt32(position),
          csd: csdPackage([
            csdEntry(
              domain: UInt32(position / 2), coordination: 0xfc, processors: 2, index: 1)
          ]))
      }
      return wakeDefinitionBlock(devices)
    }
    func nanosecondsPerCPU(_ count: Int) throws -> Double {
      var best = Double.infinity
      for _ in 0..<3 {
        var acpi = loaded(block(count: count))
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let decoded = try decodeDependencies(
          &acpi, uids: (0..<count).map { UInt64($0) }, dependencyCapacity: count
        ).get()
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(decoded.tables.cpuCount, count)
        best = min(
          best,
          (Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec))
            / Double(count))
      }
      return best
    }
    let small = try nanosecondsPerCPU(64)
    let large = try nanosecondsPerCPU(512)
    print("ACPI idle dependencies: \(small) ns/cpu at 64, \(large) at 512")
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}
