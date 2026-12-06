import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func pkgBytes(_ body: [UInt8]) -> [UInt8] {
  if body.count + 1 < 64 { return [UInt8(body.count + 1)] + body }
  for extra in 1...3 {
    let length = body.count + 1 + extra
    guard length < 1 << (4 + 8 * extra) else { continue }
    var lead = [UInt8(extra << 6 | length & 0xf)]
    for byte in 0..<extra { lead.append(UInt8(length >> (4 + 8 * byte) & 0xff)) }
    return lead + body
  }
  fatalError("package too large")
}

private func integer(_ value: UInt32) -> [UInt8] {
  if value == 0 { return [0x00] }
  if value == 1 { return [0x01] }
  if value < 256 { return [0x0a, UInt8(value)] }
  if value < 65_536 { return [0x0b, UInt8(value & 0xff), UInt8(value >> 8 & 0xff)] }
  return [0x0c] + (0..<4).map { UInt8(value >> (8 * $0) & 0xff) }
}

private func name(_ name: String, _ object: [UInt8]) -> [UInt8] {
  [0x08] + Array(name.utf8) + object
}

private func package(_ elements: [[UInt8]]) -> [UInt8] {
  [0x12] + pkgBytes([UInt8(elements.count)] + elements.flatMap { $0 })
}

private func namedPackage(_ objectName: String, _ elements: [[UInt8]]) -> [UInt8] {
  name(objectName, package(elements))
}

private func device(_ name: String, _ body: [UInt8] = []) -> [UInt8] {
  [0x5b, 0x82] + pkgBytes(Array(name.utf8) + body)
}

private func thermalZone(_ body: [UInt8]) -> [UInt8] {
  [0x5b, 0x85] + pkgBytes(Array("TZ00".utf8) + body)
}

private func table(scopeObjects: [UInt8]) -> [UInt8] {
  let scope = [0x10] + pkgBytes([0x5c] + Array("_SB_".utf8) + scopeObjects)
  var result = Array("SSDT".utf8)
  let length = UInt32(36 + scope.count)
  result += (0..<4).map { UInt8(length >> (8 * $0) & 0xff) }
  result += [2, 0] + Array("TARWIN".utf8) + Array("COOLTEST".utf8) + [1, 0, 0, 0]
  result += Array("TWIN".utf8) + [1, 0, 0, 0]
  result += scope
  result[9] = 0 &- result.reduce(0, &+)
  return result
}

private func coolingTable(
  omitAC0: Bool = false, orphanActiveList: Bool = false, omitTC1: Bool = false, badList: Bool = false,
  relationships: Bool = false, badTRTReserved: Bool = false, badARTWeight: Bool = false,
  zoneFirst: Bool = false, relationshipRows: Int = 1
) -> [UInt8] {
  var zone = name("_TMP", integer(3_000)) + name("_CRT", integer(3_800))
    + name("_PSV", integer(3_500)) + name("_TC2", integer(2))
    + name("_TSP", integer(10)) + name("_TFP", integer(250))
  if !omitTC1 { zone += name("_TC1", integer(1)) }
  if !omitAC0 { zone += name("_AC0", integer(3_400)) }
  if !orphanActiveList { zone += name("_AC1", integer(3_300)) }
  zone += namedPackage("_PSL", badList ? [integer(0), Array("PR01".utf8)] : [Array("PR00".utf8), Array("PR01".utf8)])
  zone += namedPackage("_TZD", [Array("FAN0".utf8), Array("PR00".utf8)])
  if !omitAC0 { zone += namedPackage("_AL0", [Array("FAN0".utf8)]) }
  zone += namedPackage("_AL1", [Array("FAN1".utf8)])
  if relationships {
    var artRows = [integer(0)]
    var trtRows: [[UInt8]] = []
    for row in 0..<relationshipRows {
      let fan = row % 2 == 0 ? "FAN0" : "FAN1"
      let processor = row % 2 == 0 ? "PR00" : "PR01"
      artRows.append(
        package(
          [Array(fan.utf8), Array(processor.utf8), integer(badARTWeight && row == 0 ? 101 : 100)]
            + [90, 80, 70, 60, 50, 40, 30, 20, 10, UInt32.max].map { integer(UInt32($0)) }))
      let reserved = badTRTReserved && row == 0 ? integer(1) : integer(0)
      trtRows.append(
        package([
          Array(processor.utf8), Array(fan.utf8), integer(12), integer(20),
          reserved, integer(0), integer(0), integer(0),
        ]))
    }
    zone += namedPackage("_ART", artRows)
    zone += namedPackage("_TRT", trtRows)
  }
  zone += [0x14] + pkgBytes(Array("_SCP".utf8) + [0x03, 0xa4, 0x00])
  let devices = device("PR00") + device("PR01") + device("FAN0") + device("FAN1")
  let zoneObject = thermalZone(zone)
  return table(scopeObjects: zoneFirst ? zoneObject + devices : devices + zoneObject)
}


private func decodeCooling(_ acpi: inout Firmware, zone: AcpiNodeID, referenceCapacity: Int = 16, listCapacity: Int = 4)
  -> Result<(AcpiThermalCooling, [AcpiNodeID], [AcpiActiveCoolingList]), AcpiThermalFailure>
{
  let references = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: referenceCapacity)
  let lists = UnsafeMutableBufferPointer<AcpiActiveCoolingList>.allocate(capacity: listCapacity)
  defer {
    references.deallocate()
    lists.deallocate()
  }
  return acpiThermalCooling(&acpi, zone: zone, references: references, activeLists: lists).map {
    ($0, Array(references[0..<$0.referenceCount]), Array(lists[0..<$0.activeListCount]))
  }
}

final class AcpiThermalCoolingTests: XCTestCase {
  func testLegacyCoolingEvidenceKeepsFirmwareOrderAndUnits() throws {
    var acpi = loaded(coolingTable())
    let zone = try XCTUnwrap(acpi.lookup(Array("\\_SB.TZ00".utf8)))
    let decoded = try decodeCooling(&acpi, zone: zone).get()
    XCTAssertEqual(decoded.0.passive.thermalConstant1, 1)
    XCTAssertEqual(decoded.0.passive.thermalConstant2, 2)
    XCTAssertEqual(decoded.0.passive.samplingMilliseconds, 1_000)
    XCTAssertEqual(decoded.0.passive.fastSamplingMilliseconds, 250)
    XCTAssertEqual(decoded.0.passive.effectiveSamplingMilliseconds, 250)
    XCTAssertEqual(decoded.0.passiveProcessorCount, 2)
    XCTAssertEqual(decoded.0.zoneDeviceCount, 2)
    XCTAssertEqual(decoded.0.activeListCount, 2)
    XCTAssertEqual(decoded.1.map { String(decoding: acpi.path(of: $0) ?? [], as: UTF8.self) }, [
      "\\_SB_.PR00", "\\_SB_.PR01", "\\_SB_.FAN0", "\\_SB_.PR00", "\\_SB_.FAN0", "\\_SB_.FAN1",
    ])
    XCTAssertEqual(decoded.2.map(\.tripIndex), [0, 1])
    XCTAssertEqual(decoded.2.map(\.deviceCount), [1, 1])
    XCTAssertEqual(decoded.2[0].deviceStart, 4)
    XCTAssertEqual(decoded.2[1].deviceStart, 5)
  }

  func testForwardPackageReferencesResolveWhenCoolingIsRead() throws {
    var acpi = loaded(coolingTable(zoneFirst: true))
    let zone = try XCTUnwrap(acpi.lookup(Array("\\_SB.TZ00".utf8)))
    let decoded = try decodeCooling(&acpi, zone: zone).get()
    XCTAssertEqual(decoded.0.referenceCount, 6)
    XCTAssertEqual(decoded.1.map { String(decoding: acpi.path(of: $0) ?? [], as: UTF8.self) }[0], "\\_SB_.PR00")
  }

  func testMalformedAndUndersizedCoolingInputFailsBeforeOutput() {
    var noTrip = loaded(coolingTable(omitAC0: true, orphanActiveList: true))
    let badZone = noTrip.lookup(Array("\\_SB.TZ00".utf8))!
    XCTAssertEqual(decodeCooling(&noTrip, zone: badZone).failure, .malformedZone)
    var halfCoefficients = loaded(coolingTable(omitTC1: true))
    let coefficientZone = halfCoefficients.lookup(Array("\\_SB.TZ00".utf8))!
    XCTAssertEqual(decodeCooling(&halfCoefficients, zone: coefficientZone).failure, .malformedZone)
    var badReference = loaded(coolingTable(badList: true))
    let listZone = badReference.lookup(Array("\\_SB.TZ00".utf8))!
    XCTAssertEqual(decodeCooling(&badReference, zone: listZone).failure, .malformedZone)
    var acpi = loaded(coolingTable())
    let zone = acpi.lookup(Array("\\_SB.TZ00".utf8))!
    XCTAssertEqual(decodeCooling(&acpi, zone: zone, referenceCapacity: 5).failure, .capacity)
    XCTAssertEqual(decodeCooling(&acpi, zone: zone, listCapacity: 1).failure, .capacity)
  }

  func testRelationshipTablesDecodeAndArtSuppressesLegacyActiveLists() throws {
    var acpi = loaded(coolingTable(relationships: true))
    let zone = try XCTUnwrap(acpi.lookup(Array("\\_SB.TZ00".utf8)))
    let cooling = try decodeCooling(&acpi, zone: zone).get()
    XCTAssertTrue(cooling.0.hasActiveRelationshipTable)
    XCTAssertEqual(cooling.0.activeListCount, 0)
    XCTAssertEqual(cooling.0.referenceCount, 4)

    let rows = UnsafeMutableBufferPointer<AcpiActiveRelationship>.allocate(capacity: 2)
    let levels = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 20)
    let thermalRows = UnsafeMutableBufferPointer<AcpiThermalRelationship>.allocate(capacity: 2)
    defer {
      rows.deallocate()
      levels.deallocate()
      thermalRows.deallocate()
    }
    let rowCount = try acpiActiveRelationships(&acpi, zone: zone, relationships: rows, levels: levels).get()
    XCTAssertEqual(rowCount, 1)
    XCTAssertEqual(rows[0].weight, 100)
    XCTAssertEqual(rows[0].levelStart, 0)
    XCTAssertEqual(Array(levels[0..<10]), [90, 80, 70, 60, 50, 40, 30, 20, 10, UInt32.max])
    XCTAssertEqual(String(decoding: acpi.path(of: rows[0].sourceDevice) ?? [], as: UTF8.self), "\\_SB_.FAN0")
    XCTAssertEqual(String(decoding: acpi.path(of: rows[0].targetDevice) ?? [], as: UTF8.self), "\\_SB_.PR00")

    let thermalCount = try acpiThermalRelationships(&acpi, zone: zone, relationships: thermalRows).get()
    XCTAssertEqual(thermalCount, 1)
    XCTAssertEqual(thermalRows[0].influenceDeciKelvinPerWatt, 12)
    XCTAssertEqual(thermalRows[0].samplingMilliseconds, 2_000)
    XCTAssertEqual(String(decoding: acpi.path(of: thermalRows[0].sourceDevice) ?? [], as: UTF8.self), "\\_SB_.PR00")
  }

  func testRelationshipMalformedInputAndCapacityFailClosed() {
    var bad = loaded(coolingTable(relationships: true, badTRTReserved: true))
    let badZone = bad.lookup(Array("\\_SB.TZ00".utf8))!
    let thermalRows = UnsafeMutableBufferPointer<AcpiThermalRelationship>.allocate(capacity: 1)
    defer { thermalRows.deallocate() }
    XCTAssertEqual(acpiThermalRelationships(&bad, zone: badZone, relationships: thermalRows).failure, .malformedZone)

    var acpi = loaded(coolingTable(relationships: true))
    let zone = acpi.lookup(Array("\\_SB.TZ00".utf8))!
    let rows = UnsafeMutableBufferPointer<AcpiActiveRelationship>.allocate(capacity: 1)
    let shortLevels = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 9)
    defer {
      rows.deallocate()
      shortLevels.deallocate()
    }
    XCTAssertEqual(acpiActiveRelationships(&acpi, zone: zone, relationships: rows, levels: shortLevels).failure, .capacity)
  }

  func testOutOfRangeArtPercentagesAreMalformed() {
    var acpi = loaded(coolingTable(relationships: true, badARTWeight: true))
    let zone = acpi.lookup(Array("\\_SB.TZ00".utf8))!
    let rows = UnsafeMutableBufferPointer<AcpiActiveRelationship>.allocate(capacity: 1)
    let levels = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 10)
    defer {
      rows.deallocate()
      levels.deallocate()
    }
    XCTAssertEqual(acpiActiveRelationships(&acpi, zone: zone, relationships: rows, levels: levels).failure, .malformedZone)
  }

  /// Relationship interpretation is cold-boot work, but must stay proportional
  /// to the rows firmware actually supplies. A scan over unrelated capacity or
  /// quadratic row handling diverges.
  func testRelationshipDecodingCostScalesWithRows() throws {
    func nanoseconds() -> UInt64 {
      var time = timespec()
      clock_gettime(CLOCK_MONOTONIC, &time)
      return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    }
    func measure(_ count: Int) throws -> Double {
      var acpi = loaded(coolingTable(relationships: true, relationshipRows: count))
      let zone = try XCTUnwrap(acpi.lookup(Array("\\_SB.TZ00".utf8)))
      let rows = UnsafeMutableBufferPointer<AcpiActiveRelationship>.allocate(capacity: count)
      let levels = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: count * 10)
      defer {
        rows.deallocate()
        levels.deallocate()
      }
      let start = nanoseconds()
      XCTAssertEqual(try acpiActiveRelationships(&acpi, zone: zone, relationships: rows, levels: levels).get(), count)
      return Double(nanoseconds() - start) / Double(count)
    }
    let small = try measure(16)
    let large = try measure(128)
    XCTAssertLessThan(large, small * 3 + 250)
  }

  func testCoolingPolicyInvocationValidatesLimitsAndReportsUnsupported() throws {
    var acpi = loaded(coolingTable())
    let zone = try XCTUnwrap(acpi.lookup(Array("\\_SB.TZ00".utf8)))
    XCTAssertEqual(acpiSetCoolingPolicy(&acpi, node: zone, mode: .active, acousticLimit: 1, powerLimit: 5), .applied)
    XCTAssertEqual(acpiSetCoolingPolicy(&acpi, node: zone, mode: .active, acousticLimit: 0, powerLimit: 5), .invalidLimit)
    XCTAssertEqual(acpiSetCoolingPolicy(&acpi, node: zone, mode: .active, acousticLimit: 1, powerLimit: 6), .invalidLimit)
    let fan = try XCTUnwrap(acpi.lookup(Array("\\_SB.FAN0".utf8)))
    XCTAssertEqual(acpiSetCoolingPolicy(&acpi, node: fan, mode: .active, acousticLimit: 1, powerLimit: 5), .unsupported)
  }
}
