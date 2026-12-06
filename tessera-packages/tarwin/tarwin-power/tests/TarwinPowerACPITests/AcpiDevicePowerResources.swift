import TarwinFirmware
import TarwinPowerACPI
import XCTest

private struct DecodedPowerResources {
  var counts: AcpiDevicePowerResourceTables
  var lists: [AcpiDevicePowerResourceList]
  var resources: [AcpiNodeID]
}

private func decodePowerResources(
  _ acpi: inout Firmware, listCapacity: Int = 64, resourceCapacity: Int = 64
) -> Result<DecodedPowerResources, AcpiDevicePowerResourceFailure> {
  let lists = UnsafeMutableBufferPointer<AcpiDevicePowerResourceList>.allocate(
    capacity: listCapacity)
  let resources = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: resourceCapacity)
  defer {
    lists.deallocate()
    resources.deallocate()
  }
  return acpiDevicePowerResources(&acpi, lists: lists, powerResources: resources).map {
    DecodedPowerResources(
      counts: $0, lists: Array(lists[0..<$0.listCount]),
      resources: Array(resources[0..<$0.referenceCount]))
  }
}

private func powerResourceList(_ name: String, _ elements: [[UInt8]]) -> [UInt8] {
  wakeName(name, wakePackage(elements))
}

private func validPowerResourceTable() -> [UInt8] {
  let power0 = wakeRootReference(["_SB_", "PWR0"])
  let power1 = wakeRootReference(["_SB_", "PWR1"])
  let power2 = wakeRootReference(["_SB_", "PWR2"])
  let body =
    powerResourceList("_PR0", [power0])
    + powerResourceList("_PR1", [power0, power1])
    + powerResourceList("_PR2", [])
    + powerResourceList("_PR3", [power2])
  return wakeDefinitionBlock(
    wakePowerResource("PWR0") + wakePowerResource("PWR1") + wakePowerResource("PWR2")
      + wakeDevice("PDV0", body) + wakeDevice("PDV1", []))
}

final class AcpiDevicePowerResourceTests: XCTestCase {
  func testPowerResourceListsDecodeInDeviceAndStateOrderWithExactSlices() throws {
    var acpi = loaded(validPowerResourceTable())
    let decoded = try decodePowerResources(&acpi).get()

    XCTAssertEqual(decoded.counts, AcpiDevicePowerResourceTables(listCount: 4, referenceCount: 4))
    XCTAssertEqual(decoded.lists.map(\.state), [0, 1, 2, 3])
    XCTAssertEqual(decoded.lists.map(\.powerResourceStart), [0, 1, 3, 3])
    XCTAssertEqual(decoded.lists.map(\.powerResourceCount), [1, 2, 0, 1])
    XCTAssertTrue(
      decoded.lists.allSatisfy {
        String(decoding: acpi.path(of: $0.node) ?? [], as: UTF8.self) == "\\_SB_.PDV0"
      })
    XCTAssertEqual(
      decoded.resources.map { String(decoding: acpi.path(of: $0) ?? [], as: UTF8.self) },
      ["\\_SB_.PWR0", "\\_SB_.PWR0", "\\_SB_.PWR1", "\\_SB_.PWR2"])
    // The empty `_PR2` package is preserved as exact evidence rather than
    // dropped: its row exists with an empty reference slice.
    XCTAssertEqual(decoded.lists[2].powerResourceCount, 0)
  }

  func testDevicesWithoutPowerResourceObjectsProduceNoRows() throws {
    var acpi = loaded(validPowerResourceTable())
    let decoded = try decodePowerResources(&acpi).get()
    XCTAssertFalse(
      decoded.lists.contains {
        String(decoding: acpi.path(of: $0.node) ?? [], as: UTF8.self) == "\\_SB_.PDV1"
      })
  }

  func testMalformedPowerResourceListsAreRefused() throws {
    let power0 = wakeRootReference(["_SB_", "PWR0"])
    let device = wakeRootReference(["_SB_", "PDV0"])
    let missing = wakeRootReference(["_SB_", "MISS"])
    let cases: [[UInt8]] = [
      wakeName("_PR1", wakeInteger(1)),
      powerResourceList("_PR1", [wakeInteger(1)]),
      powerResourceList("_PR1", [device]),
      powerResourceList("_PR1", [missing]),
    ]
    for body in cases {
      var acpi = loaded(
        wakeDefinitionBlock(wakePowerResource("PWR0") + wakeDevice("PDV0", body)))
      XCTAssertEqual(decodePowerResources(&acpi).failure, .malformedPowerResources)
    }
    // A valid state object does not excuse a malformed later one.
    var mixed = loaded(
      wakeDefinitionBlock(
        wakePowerResource("PWR0")
          + wakeDevice(
            "PDV0", powerResourceList("_PR0", [power0]) + wakeName("_PR3", wakeInteger(1)))))
    XCTAssertEqual(decodePowerResources(&mixed).failure, .malformedPowerResources)
  }

  func testCapacityFailureLeavesOutputStorageUntouched() throws {
    var complete = loaded(validPowerResourceTable())
    let decoded = try decodePowerResources(&complete).get()
    var acpi = loaded(validPowerResourceTable())
    let lists = UnsafeMutableBufferPointer<AcpiDevicePowerResourceList>.allocate(capacity: 1)
    let resources = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: 1)
    defer {
      lists.deallocate()
      resources.deallocate()
    }
    lists.initializeElement(at: 0, to: decoded.lists[0])
    resources.initializeElement(at: 0, to: decoded.resources[0])

    XCTAssertEqual(
      acpiDevicePowerResources(&acpi, lists: lists, powerResources: resources).failure,
      .capacity)
    XCTAssertEqual(lists[0], decoded.lists[0])
    XCTAssertEqual(resources[0], decoded.resources[0])
  }

  private func manyPowerResourceDevices(count: Int) -> [UInt8] {
    let digits = Array("0123456789ABCDEF".utf8)
    var objects = wakePowerResource("PWR0")
    let power0 = wakeRootReference(["_SB_", "PWR0"])
    for position in 0..<count {
      let name = String(decoding: [
        UInt8(ascii: "P"), digits[position >> 8 & 0xf], digits[position >> 4 & 0xf],
        digits[position & 0xf],
      ], as: UTF8.self)
      objects += wakeDevice(name, powerResourceList("_PR3", [power0]))
    }
    return wakeDefinitionBlock(objects)
  }

  /// Namespace walking and flat output publication are linear in device
  /// power-resource rows. Measuring after table load prevents interpreter
  /// startup from hiding quadratic list or reference copying.
  func testDecodeScalesWithPowerResourceRowsNotWithCountSquared() throws {
    func nanosecondsPerRow(_ count: Int) throws -> Double {
      var acpi = loaded(manyPowerResourceDevices(count: count))
      let lists = UnsafeMutableBufferPointer<AcpiDevicePowerResourceList>.allocate(
        capacity: count)
      let resources = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: count)
      defer {
        lists.deallocate()
        resources.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<4 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let tables = try acpiDevicePowerResources(
          &acpi, lists: lists, powerResources: resources
        ).get()
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(tables.listCount, count)
        XCTAssertEqual(tables.referenceCount, count)
        let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }
    let small = try nanosecondsPerRow(64)
    let large = try nanosecondsPerRow(1_024)
    print("ACPI power-resource decode: \(small) ns/row at 64, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 200) * 8)
  }
}
