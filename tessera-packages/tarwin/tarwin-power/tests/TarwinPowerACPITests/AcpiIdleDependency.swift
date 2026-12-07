import TarwinFirmware
import TarwinPowerACPI
import XCTest

// `_CSD` fixtures over the wake* AML helpers of AcpiDeviceWake.swift: one
// scope `\_SB` holding ACPI0007 processor devices whose `_CSD` is the exact
// dependency package the test describes.

private func csdPackage(
  count: UInt32 = 5, revision: UInt32 = 0, domain: UInt32, coordination: UInt32,
  processors: UInt32
) -> [UInt8] {
  wakeName(
    "_CSD",
    wakePackage([
      wakePackage([
        wakeInteger(count), wakeInteger(revision), wakeInteger(domain),
        wakeInteger(coordination), wakeInteger(processors),
      ])
    ]))
}

private func csdProcessor(_ name: String, uid: UInt32, csd: [UInt8]) -> [UInt8] {
  wakeDevice(
    name,
    wakeName("_HID", [0x0d] + Array("ACPI0007".utf8) + [0])
      + wakeName("_UID", wakeInteger(uid))
      + csd)
}

private func decodeDependencies(
  _ acpi: inout Firmware, uids: [UInt64], capacity: Int? = nil
) -> Result<[AcpiIdleDependency], AcpiIdleDependencyFailure> {
  let cpus = UnsafeMutableBufferPointer<AcpiIdleDependency>.allocate(
    capacity: capacity ?? max(uids.count, 1))
  defer { cpus.deallocate() }
  return acpiIdleDependencyDomains(&acpi, processorUIDs: uids, cpus: cpus).map { count in
    Array(cpus[0..<count])
  }
}

final class AcpiIdleDependencyTests: XCTestCase {
  func testProcessorsSharingOneDomainDecodeExactRows() throws {
    let domain = csdPackage(domain: 3, coordination: 0xfc, processors: 2)
    var acpi = loaded(
      wakeDefinitionBlock(csdProcessor("CP00", uid: 0, csd: domain) + csdProcessor("CP01", uid: 1, csd: domain)))
    let rows = try decodeDependencies(&acpi, uids: [0, 1]).get()
    XCTAssertEqual(rows.count, 2)
    XCTAssertEqual(
      rows[0].domain,
      AcpiIdleDependencyDomain(domain: 3, coordination: .softwareAll, processorCount: 2))
    XCTAssertEqual(rows[1].domain, rows[0].domain)
    // The row carries the namespace node, so the composition can join it
    // with the same CPU's idle tables.
    XCTAssertNotEqual(rows[0].node, rows[1].node)
  }

  func testAProcessorWithoutCsdIsIndependent() throws {
    var acpi = loaded(
      wakeDefinitionBlock(
        csdProcessor("CP00", uid: 0, csd: csdPackage(domain: 1, coordination: 0xfe, processors: 2))
          + csdProcessor("CP01", uid: 1, csd: [])))
    let rows = try decodeDependencies(&acpi, uids: [0, 1]).get()
    XCTAssertEqual(rows[0].domain?.coordination, .hardwareAll)
    XCTAssertNil(rows[1].domain)
  }

  func testEveryCoordinationKindDecodes() throws {
    var acpi = loaded(
      wakeDefinitionBlock(
        csdProcessor("CP00", uid: 0, csd: csdPackage(domain: 0, coordination: 0xfc, processors: 1))
          + csdProcessor("CP01", uid: 1, csd: csdPackage(domain: 1, coordination: 0xfd, processors: 1))
          + csdProcessor("CP02", uid: 2, csd: csdPackage(domain: 2, coordination: 0xfe, processors: 1))))
    let rows = try decodeDependencies(&acpi, uids: [0, 1, 2]).get()
    XCTAssertEqual(rows.map { $0.domain?.coordination }, [.softwareAll, .softwareAny, .hardwareAll])
  }

  func testMalformedDependencyShapesRefuseTheWholeRead() {
    // Wrong entry count, a nonzero revision, an unknown coordination type, a
    // zero processor count and a package of two entries are each malformed.
    for csd in [
      csdPackage(count: 4, domain: 1, coordination: 0xfc, processors: 2),
      csdPackage(revision: 1, domain: 1, coordination: 0xfc, processors: 2),
      csdPackage(domain: 1, coordination: 0xfb, processors: 2),
      csdPackage(domain: 1, coordination: 0xfc, processors: 0),
      wakeName(
        "_CSD",
        wakePackage([
          wakePackage([
            wakeInteger(5), wakeInteger(0), wakeInteger(1), wakeInteger(0xfc), wakeInteger(2),
          ]),
          wakePackage([
            wakeInteger(5), wakeInteger(0), wakeInteger(1), wakeInteger(0xfc), wakeInteger(2),
          ]),
        ])),
    ] {
      var acpi = loaded(wakeDefinitionBlock(csdProcessor("CP00", uid: 0, csd: csd)))
      XCTAssertEqual(decodeDependencies(&acpi, uids: [0]).failure, .malformedTable)
    }
  }

  func testDisagreeingDomainMembersAreMalformed() {
    // Two processors name one domain with different coordination.
    var acpi = loaded(
      wakeDefinitionBlock(
        csdProcessor("CP00", uid: 0, csd: csdPackage(domain: 2, coordination: 0xfc, processors: 2))
          + csdProcessor("CP01", uid: 1, csd: csdPackage(domain: 2, coordination: 0xfd, processors: 2))))
    XCTAssertEqual(decodeDependencies(&acpi, uids: [0, 1]).failure, .malformedTable)
  }

  func testMoreKernelProcessorsThanTheDomainHoldsAreMalformed() {
    // Firmware says the domain has two processors; three of the kernel's
    // CPUs declare it.
    let domain = csdPackage(domain: 4, coordination: 0xfc, processors: 2)
    var acpi = loaded(
      wakeDefinitionBlock(
        csdProcessor("CP00", uid: 0, csd: domain) + csdProcessor("CP01", uid: 1, csd: domain)
          + csdProcessor("CP02", uid: 2, csd: domain)))
    XCTAssertEqual(decodeDependencies(&acpi, uids: [0, 1, 2]).failure, .malformedTable)
  }

  func testCapacityAndProcessorFailuresLeaveOutputUntouched() {
    var acpi = loaded(
      wakeDefinitionBlock(
        csdProcessor("CP00", uid: 0, csd: csdPackage(domain: 1, coordination: 0xfc, processors: 1))))
    XCTAssertEqual(decodeDependencies(&acpi, uids: [0], capacity: 0).failure, .capacity)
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
          csd: csdPackage(domain: UInt32(position / 2), coordination: 0xfc, processors: 2))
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
        let rows = try decodeDependencies(&acpi, uids: (0..<count).map { UInt64($0) }).get()
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(rows.count, count)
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
