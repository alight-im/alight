import TarwinFirmware
import TarwinPowerACPI
import XCTest

private struct DecodedDeviceWake {
  var counts: AcpiDeviceWakeTables
  var devices: [AcpiDeviceWake]
  var resources: [AcpiNodeID]
}

private func decodeDeviceWake(
  _ acpi: inout Firmware, deviceCapacity: Int = 32, resourceCapacity: Int = 32
) -> Result<DecodedDeviceWake, AcpiDeviceWakeFailure> {
  let devices = UnsafeMutableBufferPointer<AcpiDeviceWake>.allocate(capacity: deviceCapacity)
  let resources = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: resourceCapacity)
  defer {
    devices.deallocate()
    resources.deallocate()
  }
  return acpiDeviceWakeResources(&acpi, devices: devices, powerResources: resources).map {
    DecodedDeviceWake(
      counts: $0, devices: Array(devices[0..<$0.deviceCount]),
      resources: Array(resources[0..<$0.referenceCount]))
  }
}

// Minimal AML construction for wake fixtures. The tests need namespace
// references and PowerResource nodes, which the generated processor fixtures
// do not carry; encoding them here keeps the behavior under test exact while
// leaving interpretation to the production AML parser.
func wakePackageLength(_ body: [UInt8]) -> [UInt8] {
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

func wakeInteger(_ value: UInt32) -> [UInt8] {
  switch value {
  case 0: return [0x00]
  case 1: return [0x01]
  case 2...0xff: return [0x0a, UInt8(value)]
  case 0x100...0xffff: return [0x0b, UInt8(value & 0xff), UInt8(value >> 8 & 0xff)]
  default:
    return [0x0c] + (0..<4).map { UInt8(value >> (8 * $0) & 0xff) }
  }
}

func wakePackage(_ elements: [[UInt8]]) -> [UInt8] {
  precondition(elements.count <= 0xff)
  return [0x12] + wakePackageLength([UInt8(elements.count)] + elements.flatMap { $0 })
}

func wakeName(_ name: String, _ value: [UInt8]) -> [UInt8] {
  precondition(name.utf8.count == 4)
  return [0x08] + Array(name.utf8) + value
}

func wakeString(_ text: String) -> [UInt8] {
  [0x0d] + Array(text.utf8) + [0]
}

// A zero-argument method whose body is one Return of the encoded value.
func wakeMethod0(_ name: String, returning value: [UInt8]) -> [UInt8] {
  precondition(name.utf8.count == 4)
  return [0x14] + wakePackageLength(Array(name.utf8) + [0] + [0xa4] + value)
}

func wakeRootReference(_ segments: [String]) -> [UInt8] {
  precondition(segments.count > 1 && segments.count < 256)
  var bytes: [UInt8] = [0x5c, 0x2f, UInt8(segments.count)]
  for segment in segments {
    precondition(segment.utf8.count == 4)
    bytes += Array(segment.utf8)
  }
  return bytes
}

func wakeDevice(_ name: String, _ body: [UInt8]) -> [UInt8] {
  precondition(name.utf8.count == 4)
  return [0x5b, 0x82] + wakePackageLength(Array(name.utf8) + body)
}

func wakePowerResource(_ name: String) -> [UInt8] {
  precondition(name.utf8.count == 4)
  // SystemLevel is one byte and ResourceOrder one little-endian word in the
  // PowerResource opcode itself, not integer objects in its body.
  return [0x5b, 0x84] + wakePackageLength(Array(name.utf8) + [0, 0, 0])
}

func wakeDefinitionBlock(_ objects: [UInt8]) -> [UInt8] {
  let scope = [0x10] + wakePackageLength([0x5c] + Array("_SB_".utf8) + objects)
  var table = Array("SSDT".utf8)
  let length = UInt32(36 + scope.count)
  table += (0..<4).map { UInt8(length >> (8 * $0) & 0xff) }
  table += [2, 0] + Array("TARWIN".utf8) + Array("PWRWAKE ".utf8) + [1, 0, 0, 0]
  table += Array("TWIN".utf8) + [1, 0, 0, 0]
  table += scope
  table[9] = 0 &- table.reduce(0, &+)
  return table
}

func powerWake(_ elements: [[UInt8]]) -> [UInt8] {
  wakeName("_PRW", wakePackage(elements))
}

private func validWakeTable() -> [UInt8] {
  let power0 = wakeRootReference(["_SB_", "PWR0"])
  let power1 = wakeRootReference(["_SB_", "PWR1"])
  let gpe0 = wakeRootReference(["_SB_", "GPE0"])
  let fixed = powerWake([
    wakeInteger(0x1d), wakeInteger(3), power0, power1,
  ]) + wakeName("_S0W", wakeInteger(4))
  let block = powerWake([
    wakePackage([gpe0, wakeInteger(7)]), wakeInteger(4), power1,
  ])
  let objects =
    wakePowerResource("PWR0") + wakePowerResource("PWR1")
    + wakeDevice("GPE0", wakeName("_HID", wakeString("ACPI0006")))
    + wakeDevice("EPD0", fixed) + wakeDevice("EPD1", block)
    + wakeDevice("EPD2", wakeName("_S0W", wakeInteger(3)))
  return wakeDefinitionBlock(objects)
}

private func wakeTable(deviceBody: [UInt8], extraObjects: [UInt8] = []) -> [UInt8] {
  wakeDefinitionBlock(
    wakePowerResource("PWR0")
      + wakeDevice("GPE0", wakeName("_HID", wakeString("ACPI0006"))) + extraObjects
      + wakeDevice("EPD0", deviceBody))
}

// One GPIO Interrupt Connection descriptor for the `\_SB.GPI0` test
// controller. The fixed-field, pin-table, resource-source and vendor offsets
// are the resource-descriptor byte offsets ACPI defines, so the wake decoder
// tests the same bytes a compiled `GpioInt` macro emits.
private func wakeGPIOInterrupt(pin: UInt16, flags: UInt8 = 0x01) -> [UInt8] {
  let source = Array("\\_SB.GPI0".utf8) + [0]
  let pinTableOffset = 23
  let sourceOffset = pinTableOffset + 2
  let vendorOffset = sourceOffset + source.count
  let length = vendorOffset - 3
  precondition(length < 256)
  return [
    0x8c, UInt8(length), 0,
    1, 0, 1, 0, flags, 0, 0, 0, 0, 0, 0,
    UInt8(pinTableOffset), 0,
    0,
    UInt8(sourceOffset), 0,
    UInt8(vendorOffset), 0,
    0, 0,
    UInt8(pin & 0xff), UInt8(pin >> 8),
  ] + source
}

private func wakeGPIOEvents(_ descriptors: [[UInt8]]) -> [UInt8] {
  var bytes: [UInt8] = []
  for descriptor in descriptors { bytes.append(contentsOf: descriptor) }
  bytes.append(contentsOf: [0x79, 0x00])
  return wakeName(
    "_AEI", [0x11] + wakePackageLength(wakeInteger(UInt32(bytes.count)) + bytes))
}

final class AcpiDeviceWakeTests: XCTestCase {
  func testPowerWakeRowsDecodeExactGPEsStatesAndResourceSlices() throws {
    var acpi = loaded(validWakeTable())
    let decoded = try decodeDeviceWake(&acpi).get()

    XCTAssertEqual(decoded.counts, AcpiDeviceWakeTables(deviceCount: 2, referenceCount: 3))
    XCTAssertEqual(decoded.devices.count, 2)
    XCTAssertEqual(decoded.resources.count, 3)
    XCTAssertEqual(
      decoded.devices.map { String(decoding: acpi.path(of: $0.node) ?? [], as: UTF8.self) },
      ["\\_SB_.EPD0", "\\_SB_.EPD1"])
    XCTAssertEqual(decoded.devices[0].gpe, .fixed(0x1d))
    XCTAssertEqual(decoded.devices[0].lowestSleepState, 3)
    XCTAssertEqual(decoded.devices[0].s0WakeDState, 4)
    XCTAssertEqual(decoded.devices[0].powerResourceStart, 0)
    XCTAssertEqual(decoded.devices[0].powerResourceCount, 2)
    XCTAssertEqual(decoded.devices[1].lowestSleepState, 4)
    XCTAssertNil(decoded.devices[1].s0WakeDState)
    XCTAssertEqual(decoded.devices[1].powerResourceStart, 2)
    XCTAssertEqual(decoded.devices[1].powerResourceCount, 1)

    guard case .block(let blockDevice, let bit) = decoded.devices[1].gpe else {
      return XCTFail("second device did not keep its GPE block")
    }
    XCTAssertEqual(bit, 7)
    XCTAssertEqual(String(decoding: acpi.path(of: blockDevice) ?? [], as: UTF8.self), "\\_SB_.GPE0")
    XCTAssertEqual(
      decoded.resources.map { String(decoding: acpi.path(of: $0) ?? [], as: UTF8.self) },
      ["\\_SB_.PWR0", "\\_SB_.PWR1", "\\_SB_.PWR1"])
  }

  func testPackageWakeReferencesKeepGPEGPIOAndGenericEventSpacesApart() throws {
    let ged0 = wakeRootReference(["_SB_", "GED0"])
    let gpi0 = wakeRootReference(["_SB_", "GPI0"])
    let power0 = wakeRootReference(["_SB_", "PWR0"])
    let body =
      powerWake([wakePackage([ged0, wakeInteger(2)]), wakeInteger(3), power0])
      + wakeName("_S0W", wakeInteger(3))
    let extra =
      wakeDevice(
        "GED0",
        wakeName("_HID", wakeString("ACPI0013")))
      + wakeDevice(
        "GPI0",
        wakeGPIOEvents([
          wakeGPIOInterrupt(pin: 14),
          wakeGPIOInterrupt(pin: 36, flags: 0x13),
        ]) + wakeMethod("_EVT", argumentCount: 1, body: []))
    var acpi = loaded(wakeTable(deviceBody: body, extraObjects: extra))
    let decoded = try decodeDeviceWake(&acpi).get()
    let gedNode = try XCTUnwrap(acpiNode(acpi, path: ["_SB_", "GED0"]))
    XCTAssertEqual(decoded.devices.map(\.gpe), [.genericEvent(device: gedNode, index: 2)])

    let gpioBody = powerWake([wakePackage([gpi0, wakeInteger(1)]), wakeInteger(3), power0])
    var gpioACPI = loaded(wakeTable(deviceBody: gpioBody, extraObjects: extra))
    let gpioDecoded = try decodeDeviceWake(&gpioACPI).get()
    let gpioNode = try XCTUnwrap(acpiNode(gpioACPI, path: ["_SB_", "GPI0"]))
    XCTAssertEqual(gpioDecoded.devices.map(\.gpe), [.gpioEvent(controller: gpioNode, index: 1)])

    let outOfRange = powerWake([wakePackage([gpi0, wakeInteger(2)]), wakeInteger(3), power0])
    var outOfRangeACPI = loaded(wakeTable(deviceBody: outOfRange, extraObjects: extra))
    XCTAssertEqual(decodeDeviceWake(&outOfRangeACPI).failure, .malformedWake)

    let missingEvent = wakeDevice(
      "GPI0",
      wakeGPIOEvents([wakeGPIOInterrupt(pin: 14)]))
    var missingEventACPI = loaded(
      wakeTable(
        deviceBody: powerWake([wakePackage([gpi0, wakeInteger(0)]), wakeInteger(3), power0]),
        extraObjects: wakeDevice("GED0", wakeName("_HID", wakeString("ACPI0013")))
          + missingEvent))
    XCTAssertEqual(decodeDeviceWake(&missingEventACPI).failure, .malformedWake)

    let emptyEvents = wakeDevice(
      "GPI0",
      wakeName(
        "_AEI", [0x11] + wakePackageLength(wakeInteger(2) + [0x79, 0x00]))
        + wakeMethod("_EVT", argumentCount: 1, body: []))
    let emptyBody = powerWake([wakePackage([gpi0, wakeInteger(0)]), wakeInteger(3), power0])
    var emptyACPI = loaded(
      wakeTable(
        deviceBody: emptyBody,
        extraObjects: wakeDevice("GED0", wakeName("_HID", wakeString("ACPI0013")))
          + emptyEvents))
    XCTAssertEqual(decodeDeviceWake(&emptyACPI).failure, .malformedWake)

    let noPinEvents = wakeDevice(
      "GPI0",
      wakeGPIOEvents([wakeGPIOInterrupt(pin: UInt16.max)])
        + wakeMethod("_EVT", argumentCount: 1, body: []))
    var noPinACPI = loaded(
      wakeTable(
        deviceBody: emptyBody,
        extraObjects: wakeDevice("GED0", wakeName("_HID", wakeString("ACPI0013")))
          + noPinEvents))
    XCTAssertEqual(decodeDeviceWake(&noPinACPI).failure, .malformedWake)
  }

  func testPackageWakeReferenceToOrdinaryDeviceIsMalformed() throws {
    let gpe0 = wakeRootReference(["_SB_", "GPE0"])
    let power0 = wakeRootReference(["_SB_", "PWR0"])
    let ordinary = wakeRootReference(["_SB_", "ORD0"])
    let body = powerWake([wakePackage([ordinary, wakeInteger(2)]), wakeInteger(3), power0])
    var acpi = loaded(
      wakeTable(deviceBody: body, extraObjects: wakeDevice("ORD0", [])))
    XCTAssertEqual(decodeDeviceWake(&acpi).failure, .malformedWake)

    let unnamedBlock = powerWake([wakePackage([gpe0, wakeInteger(7)]), wakeInteger(3), power0])
    var withoutHID = loaded(
      wakeDefinitionBlock(
        wakePowerResource("PWR0") + wakeDevice("GPE0", [])
          + wakeDevice("EPD0", unnamedBlock)))
    XCTAssertEqual(decodeDeviceWake(&withoutHID).failure, .malformedWake)
  }

  func testS0WakeWithoutPowerWakeDoesNotManufactureARow() throws {
    var acpi = loaded(validWakeTable())
    let decoded = try decodeDeviceWake(&acpi).get()
    XCTAssertFalse(
      decoded.devices.contains {
        String(decoding: acpi.path(of: $0.node) ?? [], as: UTF8.self) == "\\_SB_.EPD2"
      })
  }

  func testMalformedPowerWakeShapesAreRefused() throws {
    let power0 = wakeRootReference(["_SB_", "PWR0"])
    let gpe0 = wakeRootReference(["_SB_", "GPE0"])
    let cases: [[UInt8]] = [
      powerWake([wakeInteger(1)]),
      powerWake([wakeInteger(1), wakeInteger(5)]),
      powerWake([wakeInteger(1), wakeInteger(3), gpe0]),
      powerWake([wakePackage([power0, wakeInteger(7)]), wakeInteger(3)]),
      powerWake([wakeInteger(1), wakeInteger(3)]) + wakeName("_S0W", wakeInteger(5)),
    ]
    for body in cases {
      var acpi = loaded(wakeTable(deviceBody: body))
      XCTAssertEqual(decodeDeviceWake(&acpi).failure, .malformedWake)
    }
  }

  func testMalformedS0WakeIsRefusedEvenWithoutPowerWake() throws {
    var acpi = loaded(wakeTable(deviceBody: wakeName("_S0W", wakeInteger(5))))
    XCTAssertEqual(decodeDeviceWake(&acpi).failure, .malformedWake)
  }

  func testCapacityFailureLeavesOutputStorageUntouched() throws {
    var complete = loaded(validWakeTable())
    let decoded = try decodeDeviceWake(&complete).get()
    var acpi = loaded(validWakeTable())
    let devices = UnsafeMutableBufferPointer<AcpiDeviceWake>.allocate(capacity: 1)
    let resources = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: 2)
    defer {
      devices.deallocate()
      resources.deallocate()
    }
    devices.initializeElement(at: 0, to: decoded.devices[0])
    resources.initializeElement(at: 0, to: decoded.resources[0])
    resources.initializeElement(at: 1, to: decoded.resources[1])

    XCTAssertEqual(
      acpiDeviceWakeResources(&acpi, devices: devices, powerResources: resources).failure,
      .capacity)
    XCTAssertEqual(devices[0], decoded.devices[0])
    XCTAssertEqual(resources[0], decoded.resources[0])
    XCTAssertEqual(resources[1], decoded.resources[1])
  }

  private func manyDeviceTable(count: Int) -> [UInt8] {
    let digits = Array("0123456789ABCDEF".utf8)
    var objects = wakePowerResource("PWR0")
    let power0 = wakeRootReference(["_SB_", "PWR0"])
    for position in 0..<count {
      let name = String(decoding: [
        UInt8(ascii: "D"), digits[position >> 8 & 0xf], digits[position >> 4 & 0xf],
        digits[position & 0xf],
      ], as: UTF8.self)
      objects += wakeDevice(
        name,
        powerWake([wakeInteger(UInt32(position % 256)), wakeInteger(3), power0]))
    }
    return wakeDefinitionBlock(objects)
  }

  /// Namespace walking and flat output publication are linear in wake-capable
  /// devices. The benchmark measures decoding after table load so interpreter
  /// startup does not hide quadratic row or reference copying.
  func testDecodeScalesWithWakeDevicesNotWithDeviceCountSquared() throws {
    func nanosecondsPerRow(_ count: Int) throws -> Double {
      var acpi = loaded(manyDeviceTable(count: count))
      let devices = UnsafeMutableBufferPointer<AcpiDeviceWake>.allocate(capacity: count)
      let resources = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: count)
      defer {
        devices.deallocate()
        resources.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<4 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let tables = try acpiDeviceWakeResources(
          &acpi, devices: devices, powerResources: resources
        ).get()
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(tables.deviceCount, count)
        XCTAssertEqual(tables.referenceCount, count)
        let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }
    let small = try nanosecondsPerRow(64)
    let large = try nanosecondsPerRow(1_024)
    print("ACPI device wake decode: \(small) ns/row at 64, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 200) * 8)
  }
}
