import TarwinFirmware
import TarwinPowerACPI
import XCTest

private struct DecodedPowerSources {
  var counts: AcpiPowerSourceTables
  var sources: [AcpiPowerSource]
  var bytes: [UInt8]
  var consumers: [AcpiNodeID]
  var redundancy: [AcpiNodeID]
}

private func decodePowerSources(
  _ acpi: inout Firmware, sourceCapacity: Int = 16, byteCapacity: Int = 4_096,
  referenceCapacity: Int = 64
) -> Result<DecodedPowerSources, AcpiPowerSourceFailure> {
  let sources = UnsafeMutableBufferPointer<AcpiPowerSource>.allocate(capacity: sourceCapacity)
  let bytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: byteCapacity)
  let consumers = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: referenceCapacity)
  let redundancy = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: referenceCapacity)
  defer {
    sources.deallocate()
    bytes.deallocate()
    consumers.deallocate()
    redundancy.deallocate()
  }
  return acpiPowerSources(
    &acpi, sources: sources, stringBytes: bytes, consumers: consumers, redundancy: redundancy
  ).map {
    DecodedPowerSources(
      counts: $0, sources: Array(sources[0..<$0.sourceCount]),
      bytes: Array(bytes[0..<$0.stringByteCount]),
      consumers: Array(consumers[0..<$0.consumerReferenceCount]),
      redundancy: Array(redundancy[0..<$0.redundancyReferenceCount]))
  }
}

private func powerSourceMethod(online: UInt32 = 1) -> [UInt8] {
  wakeMethod0("_PSR", returning: wakeInteger(online))
}

private func powerSourceInformation(
  state: UInt32 = 1, output: UInt32 = 180_000, input: UInt32 = 230_000,
  model: String = "PSU-180", serial: String = "PS-44", oem: String = "Tarwin"
) -> [UInt8] {
  wakeName(
    "_PIF",
    wakePackage([
      wakeInteger(state), wakeInteger(output), wakeInteger(input), wakeString(model),
      wakeString(serial), wakeString(oem),
    ]))
}

private func validPowerSourceTable() -> [UInt8] {
  let lcd = wakeRootReference(["_SB_", "LCD0"])
  let psu0 = wakeRootReference(["_SB_", "PSU0"])
  let psu1 = wakeRootReference(["_SB_", "PSU1"])
  return wakeDefinitionBlock(
    wakeDevice("LCD0", [])
      + wakeDevice(
        "PSU0",
        powerSourceMethod() + powerSourceInformation()
          + wakeName("_PCL", wakePackage([lcd]))
          + wakeName("_PRL", wakePackage([psu1])))
      + wakeDevice(
        "PSU1",
        powerSourceMethod(online: 0) + powerSourceInformation(state: 1, model: "PSU-181")
          + wakeName("_PRL", wakePackage([psu0]))))
}

private func runtimePowerSourceTable() -> [UInt8] {
  var body = powerSourceMethod() + powerSourceInformation()
  body += wakeMethod0(
    "_PCS",
    returning: wakePackage([wakeInteger(1), wakeInteger(0), wakeInteger(0xffff_ffff)]))
  body += wakeName("PSRV", wakeInteger(0xaaaa_2001))
  body += wakeName("PSTY", wakeInteger(0xaaaa_2002))
  body += wakeName("PSVA", wakeInteger(0xaaaa_2003))
  body += wakeMethod(
    "_PST", argumentCount: 3,
    body: wakeStoreArgument(0, to: "PSRV") + wakeStoreArgument(1, to: "PSTY")
      + wakeStoreArgument(2, to: "PSVA") + wakeReturn(wakeInteger(4)))
  return wakeDefinitionBlock(wakeDevice("PSU0", body))
}

private func sourceSlice(_ bytes: [UInt8], _ start: Int, _ count: Int) -> String {
  String(decoding: bytes[start..<(start + count)], as: UTF8.self)
}

final class AcpiPowerSourceTests: XCTestCase {
  func testPowerSourcesDecodeExactStaticTopologyAndRuntimeState() throws {
    var acpi = loaded(validPowerSourceTable())
    let decoded = try decodePowerSources(&acpi).get()

    XCTAssertEqual(decoded.counts.sourceCount, 2)
    XCTAssertEqual(decoded.counts.consumerReferenceCount, 1)
    XCTAssertEqual(decoded.counts.redundancyReferenceCount, 2)
    XCTAssertEqual(decoded.sources[0].stateBits, 1)
    XCTAssertTrue(decoded.sources[0].redundant)
    XCTAssertFalse(decoded.sources[0].sharedAcrossMachines)
    XCTAssertEqual(decoded.sources[0].maximumOutputMilliwatts, 180_000)
    XCTAssertEqual(decoded.sources[0].maximumInputMilliwatts, 230_000)
    XCTAssertEqual(decoded.sources[0].consumerStart, 0)
    XCTAssertEqual(decoded.sources[0].consumerCount, 1)
    XCTAssertEqual(decoded.sources[0].redundancyStart, 0)
    XCTAssertEqual(decoded.sources[0].redundancyCount, 1)
    XCTAssertEqual(
      sourceSlice(decoded.bytes, decoded.sources[0].modelStart, decoded.sources[0].modelCount),
      "PSU-180")
    XCTAssertEqual(
      decoded.consumers.map { String(decoding: acpi.path(of: $0) ?? [], as: UTF8.self) },
      ["\\_SB_.LCD0"])
    XCTAssertEqual(
      decoded.redundancy.map { String(decoding: acpi.path(of: $0) ?? [], as: UTF8.self) },
      ["\\_SB_.PSU1", "\\_SB_.PSU0"])
    XCTAssertTrue(try acpiPowerSourceOnline(&acpi, powerSource: decoded.sources[0].node).get())
    XCTAssertFalse(try acpiPowerSourceOnline(&acpi, powerSource: decoded.sources[1].node).get())
  }

  func testPowerSourceWithoutInformationHasEmptyOptionalEvidence() throws {
    let table = wakeDefinitionBlock(wakeDevice("PSU0", powerSourceMethod()))
    var acpi = loaded(table)
    let decoded = try decodePowerSources(&acpi).get()
    XCTAssertEqual(decoded.counts.sourceCount, 1)
    XCTAssertNil(decoded.sources[0].maximumOutputMilliwatts)
    XCTAssertEqual(decoded.sources[0].modelCount, 0)
    XCTAssertEqual(decoded.sources[0].consumerCount, 0)
    XCTAssertEqual(decoded.sources[0].redundancyCount, 0)
  }

  private func objectInteger(_ acpi: inout Firmware, _ path: String) -> UInt64? {
    guard let node = acpi.lookup(Array(path.utf8)),
      case .success(.integer(let value)) = acpi.evaluate(node)
    else { return nil }
    return value
  }

  func testPowerSourceRuntimeStatusAndThresholdsPreserveExactDwords() throws {
    var acpi = loaded(runtimePowerSourceTable())
    let source = try XCTUnwrap(acpi.lookup(Array("\\_SB.PSU0".utf8)))

    let status = try acpiPowerSourceCurrentStatus(&acpi, powerSource: source).get()
    XCTAssertTrue(status.outputIsUnavailable)
    XCTAssertEqual(status.currentOutputMilliwatts, 0xffff_ffff)
    XCTAssertEqual(
      try acpiPowerSourceSetStatusThreshold(
        &acpi, powerSource: source, threshold: .currentOutputPower, value: 150_000,
        maximumOutputMilliwatts: 180_000
      ).get(), 4)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.PSU0.PSRV"), 1)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.PSU0.PSTY"), 1)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.PSU0.PSVA"), 150_000)

    XCTAssertEqual(
      acpiPowerSourceSetStatusThreshold(
        &acpi, powerSource: source, threshold: .clearAll, value: 1,
        maximumOutputMilliwatts: 180_000), .failure(.invalidInput))
    XCTAssertEqual(
      acpiPowerSourceSetStatusThreshold(
        &acpi, powerSource: source, threshold: .currentOutputPower, value: 180_001,
        maximumOutputMilliwatts: 180_000), .failure(.invalidInput))
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.PSU0.PSVA"), 150_000)
  }

  func testMalformedPowerSourceShapesAreRefused() throws {
    let missingOnline = wakeDefinitionBlock(wakeDevice("PSU0", powerSourceInformation()))
    var first = loaded(missingOnline)
    XCTAssertEqual(decodePowerSources(&first).failure, .malformedPowerSource)

    let reservedState = wakeDefinitionBlock(
      wakeDevice("PSU0", powerSourceMethod() + powerSourceInformation(state: 4)))
    var second = loaded(reservedState)
    XCTAssertEqual(decodePowerSources(&second).failure, .malformedPowerSource)

    let invalidOnline = wakeDefinitionBlock(wakeDevice("PSU0", powerSourceMethod(online: 2)))
    var third = loaded(invalidOnline)
    let rows = try decodePowerSources(&third).get()
    XCTAssertEqual(
      acpiPowerSourceOnline(&third, powerSource: rows.sources[0].node).failure,
      .malformedPowerSource)
  }

  func testRedundancyMustReferenceAnotherPowerSource() throws {
    let lcd = wakeRootReference(["_SB_", "LCD0"])
    let table = wakeDefinitionBlock(
      wakeDevice("LCD0", [])
        + wakeDevice("PSU0", powerSourceMethod() + wakeName("_PRL", wakePackage([lcd]))))
    var acpi = loaded(table)
    XCTAssertEqual(decodePowerSources(&acpi).failure, .malformedPowerSource)
  }

  func testForwardRelativeRedundancyReferencesResolveWithAmlNameSemantics() throws {
    // The peer is declared after the consumer and the reference is one
    // relative NameSeg, not an absolute dotted path. It remains unresolved
    // when the package is built and must resolve upward in `_SB` afterward.
    let relativePeer = Array("PSU1".utf8)
    let table = wakeDefinitionBlock(
      wakeDevice("PSU0", powerSourceMethod() + wakeName("_PRL", wakePackage([relativePeer])))
        + wakeDevice("PSU1", powerSourceMethod()))
    var acpi = loaded(table)
    let decoded = try decodePowerSources(&acpi).get()
    XCTAssertEqual(decoded.counts.redundancyReferenceCount, 1)
    XCTAssertEqual(
      decoded.redundancy.map { String(decoding: acpi.path(of: $0) ?? [], as: UTF8.self) },
      ["\\_SB_.PSU1"])
  }

  func testCapacityFailureLeavesOutputStorageUntouched() throws {
    var complete = loaded(validPowerSourceTable())
    let decoded = try decodePowerSources(&complete).get()
    var acpi = loaded(validPowerSourceTable())
    let sources = UnsafeMutableBufferPointer<AcpiPowerSource>.allocate(capacity: 1)
    let bytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 2)
    let consumers = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: 1)
    let redundancy = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: 1)
    defer {
      sources.deallocate()
      bytes.deallocate()
      consumers.deallocate()
      redundancy.deallocate()
    }
    sources.initializeElement(at: 0, to: decoded.sources[0])
    bytes.initialize(repeating: 0x44)
    XCTAssertEqual(
      acpiPowerSources(
        &acpi, sources: sources, stringBytes: bytes, consumers: consumers, redundancy: redundancy
      ).failure,
      .capacity)
    XCTAssertEqual(sources[0], decoded.sources[0])
    XCTAssertEqual(Array(bytes[0..<2]), [0x44, 0x44])
  }

  /// Scanning, reference validation and fixed publication are linear in
  /// power-source rows. Table loading is outside the measured region.
  func testDecodeScalesWithPowerSourcesNotWithRowsSquared() throws {
    let digits = Array("0123456789ABCDEF".utf8)
    func table(_ count: Int) -> [UInt8] {
      var objects: [UInt8] = []
      for position in 0..<count {
        let name = String(decoding: [
          UInt8(ascii: "P"), digits[position >> 8 & 0xf], digits[position >> 4 & 0xf],
          digits[position & 0xf],
        ], as: UTF8.self)
        objects += wakeDevice(name, powerSourceMethod() + powerSourceInformation())
      }
      return wakeDefinitionBlock(objects)
    }
    func nanosecondsPerSource(_ count: Int) throws -> Double {
      var acpi = loaded(table(count))
      let sources = UnsafeMutableBufferPointer<AcpiPowerSource>.allocate(capacity: count)
      let bytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: count * 48)
      let consumers = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: 1)
      let redundancy = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: 1)
      defer {
        sources.deallocate()
        bytes.deallocate()
        consumers.deallocate()
        redundancy.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<3 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let tables = try acpiPowerSources(
          &acpi, sources: sources, stringBytes: bytes, consumers: consumers, redundancy: redundancy
        ).get()
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(tables.sourceCount, count)
        let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }
    let small = try nanosecondsPerSource(64)
    let large = try nanosecondsPerSource(1_024)
    print("ACPI power source decode: \(small) ns/row at 64, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 300) * 8)
  }
}
