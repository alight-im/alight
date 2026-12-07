import TarwinFirmware
import TarwinPowerACPI
import XCTest

private struct DecodedPowerSupport {
  var counts: AcpiDevicePowerSupportTables
  var lists: [AcpiDevicePowerSupportList]
  var resources: [AcpiNodeID]
}

private func decodePowerSupport(
  _ acpi: inout Firmware, listCapacity: Int = 64, resourceCapacity: Int = 64
) -> Result<DecodedPowerSupport, AcpiDevicePowerSupportFailure> {
  let lists = UnsafeMutableBufferPointer<AcpiDevicePowerSupportList>.allocate(
    capacity: listCapacity)
  let resources = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: resourceCapacity)
  defer {
    lists.deallocate()
    resources.deallocate()
  }
  return acpiDevicePowerSupportResources(&acpi, lists: lists, powerResources: resources).map {
    DecodedPowerSupport(
      counts: $0, lists: Array(lists[0..<$0.listCount]),
      resources: Array(resources[0..<$0.referenceCount]))
  }
}

private func supportList(_ name: String, _ elements: [[UInt8]]) -> [UInt8] {
  wakeName(name, wakePackage(elements))
}

private func resettablePowerResource(_ name: String, resetArguments: Int = 0) -> [UInt8] {
  amlPowerResource(
    name,
    body: amlMethod("_RST", arguments: resetArguments, body: []))
}

private func validPowerSupportTable() -> [UInt8] {
  let power0 = wakeRootReference(["_SB_", "PWR0"])
  let power1 = wakeRootReference(["_SB_", "PWR1"])
  let reset = wakeRootReference(["_SB_", "RST0"])
  return wakeDefinitionBlock(
    wakePowerResource("PWR0") + wakePowerResource("PWR1") + resettablePowerResource("RST0")
      + wakeDevice(
        "PDV0",
        supportList("_PRE", [power0, power1]) + supportList("_PRR", [reset]))
      + wakeDevice("PDV1", supportList("_PRE", []))
      + wakeDevice("PDV2", []))
}

final class AcpiDevicePowerSupportTests: XCTestCase {
  func testEnumerationAndResetResourcesDecodeInCanonicalOrderWithExactSlices() throws {
    var acpi = loaded(validPowerSupportTable())
    let decoded = try decodePowerSupport(&acpi).get()

    XCTAssertEqual(decoded.counts, AcpiDevicePowerSupportTables(listCount: 3, referenceCount: 3))
    XCTAssertEqual(decoded.lists.map(\.kind), [.enumeration, .reset, .enumeration])
    XCTAssertEqual(decoded.lists.map(\.powerResourceStart), [0, 2, 3])
    XCTAssertEqual(decoded.lists.map(\.powerResourceCount), [2, 1, 0])
    XCTAssertEqual(
      decoded.lists.map { String(decoding: acpi.path(of: $0.node) ?? [], as: UTF8.self) },
      ["\\_SB_.PDV0", "\\_SB_.PDV0", "\\_SB_.PDV1"])
    XCTAssertEqual(
      decoded.resources.map { String(decoding: acpi.path(of: $0) ?? [], as: UTF8.self) },
      ["\\_SB_.PWR0", "\\_SB_.PWR1", "\\_SB_.RST0"])
  }

  func testForwardReferencesResolveBeforeValidation() throws {
    let power = wakeRootReference(["_SB_", "PWR0"])
    let reset = wakeRootReference(["_SB_", "RST0"])
    var acpi = loaded(
      wakeDefinitionBlock(
        wakeDevice("PDV0", supportList("_PRE", [power]) + supportList("_PRR", [reset]))
          + wakePowerResource("PWR0") + resettablePowerResource("RST0")))

    let decoded = try decodePowerSupport(&acpi).get()
    XCTAssertEqual(decoded.counts.referenceCount, 2)
  }

  func testDevicesWithoutSupportObjectsProduceNoRows() throws {
    var acpi = loaded(validPowerSupportTable())
    let decoded = try decodePowerSupport(&acpi).get()
    XCTAssertFalse(
      decoded.lists.contains {
        String(decoding: acpi.path(of: $0.node) ?? [], as: UTF8.self) == "\\_SB_.PDV2"
      })
  }

  func testMalformedEnumerationAndResetListsAreRefused() throws {
    let power = wakeRootReference(["_SB_", "PWR0"])
    let reset = wakeRootReference(["_SB_", "RST0"])
    let device = wakeRootReference(["_SB_", "PDV0"])
    let missing = wakeRootReference(["_SB_", "MISS"])
    let cases: [[UInt8]] = [
      wakeName("_PRE", wakeInteger(1)),
      supportList("_PRE", [wakeInteger(1)]),
      supportList("_PRE", [device]),
      supportList("_PRE", [missing]),
      supportList("_PRR", []),
      supportList("_PRR", [reset, reset]),
      supportList("_PRR", [power]),
      supportList("_PRR", [missing]),
    ]
    for body in cases {
      var acpi = loaded(
        wakeDefinitionBlock(
          wakePowerResource("PWR0") + resettablePowerResource("RST0")
            + wakeDevice("PDV0", body)))
      XCTAssertEqual(decodePowerSupport(&acpi).failure, .malformedPowerResources)
    }
  }

  func testResetResourceMustProvideZeroArgumentResetMethod() throws {
    let reset = wakeRootReference(["_SB_", "RST0"])
    for resource in [
      wakePowerResource("RST0"),
      amlPowerResource("RST0", body: amlMethod("_RST", arguments: 1, body: [])),
    ] {
      var acpi = loaded(
        wakeDefinitionBlock(resource + wakeDevice("PDV0", supportList("_PRR", [reset]))))
      XCTAssertEqual(decodePowerSupport(&acpi).failure, .malformedPowerResources)
    }

    var valid = loaded(
      wakeDefinitionBlock(
        resettablePowerResource("RST0") + wakeDevice("PDV0", supportList("_PRR", [reset]))))
    XCTAssertEqual(try decodePowerSupport(&valid).get().counts.referenceCount, 1)
  }

  func testCapacityFailureLeavesOutputStorageUntouched() throws {
    var complete = loaded(validPowerSupportTable())
    let decoded = try decodePowerSupport(&complete).get()
    var acpi = loaded(validPowerSupportTable())
    let lists = UnsafeMutableBufferPointer<AcpiDevicePowerSupportList>.allocate(capacity: 1)
    let resources = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: 1)
    defer {
      lists.deallocate()
      resources.deallocate()
    }
    lists.initializeElement(at: 0, to: decoded.lists[0])
    resources.initializeElement(at: 0, to: decoded.resources[0])

    XCTAssertEqual(
      acpiDevicePowerSupportResources(&acpi, lists: lists, powerResources: resources).failure,
      .capacity)
    XCTAssertEqual(lists[0], decoded.lists[0])
    XCTAssertEqual(resources[0], decoded.resources[0])
  }

  private func manyPowerSupportDevices(count: Int) -> [UInt8] {
    let digits = Array("0123456789ABCDEF".utf8)
    var objects = wakePowerResource("PWR0") + resettablePowerResource("RST0")
    let power = wakeRootReference(["_SB_", "PWR0"])
    let reset = wakeRootReference(["_SB_", "RST0"])
    for position in 0..<count {
      let name = String(decoding: [
        UInt8(ascii: "P"), digits[position >> 8 & 0xf], digits[position >> 4 & 0xf],
        digits[position & 0xf],
      ], as: UTF8.self)
      objects += wakeDevice(
        name, supportList("_PRE", [power]) + supportList("_PRR", [reset]))
    }
    return wakeDefinitionBlock(objects)
  }

  /// Namespace walking and flat output publication stay linear in these rows.
  func testDecodeScalesWithSupportRowsNotWithCountSquared() throws {
    func nanosecondsPerRow(_ count: Int) throws -> Double {
      var acpi = loaded(manyPowerSupportDevices(count: count))
      let lists = UnsafeMutableBufferPointer<AcpiDevicePowerSupportList>.allocate(
        capacity: count * 2)
      let resources = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: count * 2)
      defer {
        lists.deallocate()
        resources.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<4 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let tables = try acpiDevicePowerSupportResources(
          &acpi, lists: lists, powerResources: resources
        ).get()
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(tables.listCount, count * 2)
        let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }
    let small = try nanosecondsPerRow(64)
    let large = try nanosecondsPerRow(1_024)
    print("ACPI power-support decode: \(small) ns/device at 64, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 200) * 8)
  }
}
