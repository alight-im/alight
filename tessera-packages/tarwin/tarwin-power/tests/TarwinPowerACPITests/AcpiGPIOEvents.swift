import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func gpioBuffer(_ bytes: [UInt8]) -> [UInt8] {
  [0x11] + wakePackageLength(wakeInteger(UInt32(bytes.count)) + bytes)
}

private func gpioTemplate(_ descriptors: [[UInt8]], endTag: Bool = true) -> [UInt8] {
  descriptors.flatMap { $0 } + (endTag ? [0x79, 0x00] : [])
}

private func gpioAEI(_ descriptors: [[UInt8]], endTag: Bool = true) -> [UInt8] {
  wakeName("_AEI", gpioBuffer(gpioTemplate(descriptors, endTag: endTag)))
}

/// One GPIO Interrupt Connection descriptor using the exact byte offsets of
/// ACPI's large GPIO connection resource. `flags` is the low interrupt/IO
/// flags byte; the general consumer byte is encoded separately as required.
private func gpioInterrupt(
  pins: [UInt16], flags: UInt8 = 0x01, pinConfiguration: UInt8 = 0,
  debounceTimeout: UInt16 = 0, source: String = "\\_SB.GPI0", vendor: [UInt8] = []
) -> [UInt8] {
  precondition(!pins.isEmpty)
  let sourceBytes = Array(source.utf8) + [0]
  let pinTableOffset = 23
  let sourceOffset = pinTableOffset + 2 * pins.count
  let vendorOffset = sourceOffset + sourceBytes.count
  let length = vendorOffset + vendor.count - 3
  precondition(length < 65_536)
  var bytes = [
    0x8c, UInt8(truncatingIfNeeded: length), UInt8(truncatingIfNeeded: length >> 8),
    1, 0, 1, 0, flags, 0, pinConfiguration,
    0, 0,
    UInt8(truncatingIfNeeded: debounceTimeout),
    UInt8(truncatingIfNeeded: debounceTimeout >> 8),
    UInt8(truncatingIfNeeded: pinTableOffset),
    UInt8(truncatingIfNeeded: pinTableOffset >> 8),
    0,
    UInt8(truncatingIfNeeded: sourceOffset),
    UInt8(truncatingIfNeeded: sourceOffset >> 8),
    UInt8(truncatingIfNeeded: vendorOffset),
    UInt8(truncatingIfNeeded: vendorOffset >> 8),
    UInt8(truncatingIfNeeded: vendor.count),
    UInt8(truncatingIfNeeded: vendor.count >> 8),
  ]
  for pin in pins {
    bytes.append(UInt8(truncatingIfNeeded: pin))
    bytes.append(UInt8(truncatingIfNeeded: pin >> 8))
  }
  bytes += sourceBytes + vendor
  return bytes
}

private let gpioLevelHigh = UInt8(0x00)
private let gpioEdgeHigh = UInt8(0x01)
private let gpioEdgeBoth = UInt8(0x05)
private let gpioEdgeLowSharedWake = UInt8(0x1b)

private func gpioEventTable() -> [UInt8] {
  let gpi0 = wakeDevice(
    "GPI0",
    wakeName("_HID", wakeString("XYZ0003"))
      + gpioAEI([
        gpioInterrupt(
          pins: [14, 300], flags: gpioEdgeLowSharedWake,
          pinConfiguration: 1, debounceTimeout: 125, vendor: [0xaa, 0x55]),
        gpioInterrupt(pins: [36], flags: gpioEdgeHigh, pinConfiguration: 2),
        gpioInterrupt(pins: [255], flags: gpioEdgeHigh),
      ])
      + wakeMethod("_EVT", argumentCount: 1, body: wakeStoreArgument(0, to: "GEVV"))
      + amlMethod("_E24", arguments: 0, body: amlStore(wakeInteger(0x2a), to: "GEVV"))
      + amlMethod("_EFF", arguments: 0, body: amlStore(wakeInteger(0xff), to: "GEVV")))
  let gpi1 = wakeDevice(
    "GPI1",
    wakeName("_HID", wakeString("XYZ0004"))
      + gpioAEI([
        gpioInterrupt(
          pins: [7], flags: gpioLevelHigh, pinConfiguration: 0x80,
          debounceTimeout: 9, source: "\\_SB.GPI1")
      ])
      + wakeMethod("_EVT", argumentCount: 1, body: wakeStoreArgument(0, to: "GEVV")))
  return amlRootDefinitionBlock(
    wakeName("GEVV", wakeInteger(0))
      + amlScope(["_SB_"], body: gpi0 + gpi1 + wakeDevice("ORD0", wakeName("_HID", wakeString("PNP0A03")))))
}

private struct DecodedGPIOEvents {
  var counts: AcpiGPIOEventTables
  var devices: [AcpiGPIOEventDevice]
  var descriptors: [AcpiGPIOEventDescriptor]
  var pins: [AcpiGPIOEventPin]
}

private func decodeGPIOEvents(
  _ acpi: inout Firmware, deviceCapacity: Int = 8,
  descriptorCapacity: Int = 16, pinCapacity: Int = 24
) -> Result<DecodedGPIOEvents, AcpiGPIOEventFailure> {
  let devices = UnsafeMutableBufferPointer<AcpiGPIOEventDevice>.allocate(capacity: deviceCapacity)
  let descriptors = UnsafeMutableBufferPointer<AcpiGPIOEventDescriptor>.allocate(
    capacity: descriptorCapacity)
  let pins = UnsafeMutableBufferPointer<AcpiGPIOEventPin>.allocate(capacity: pinCapacity)
  defer {
    devices.deallocate()
    descriptors.deallocate()
    pins.deallocate()
  }
  return acpiGPIOEventDevices(&acpi, devices: devices, descriptors: descriptors, pins: pins).map {
    counts in
    DecodedGPIOEvents(
      counts: counts,
      devices: Array(devices[0..<counts.deviceCount]),
      descriptors: Array(descriptors[0..<counts.descriptorCount]),
      pins: Array(pins[0..<counts.pinCount]))
  }
}

final class AcpiGPIOEventTests: XCTestCase {
  func testScanDecodesExactDescriptorAndPinEvidenceAndHandlerPrecedence() throws {
    var acpi = loaded(gpioEventTable())
    let decoded = try decodeGPIOEvents(&acpi).get()
    XCTAssertEqual(
      decoded.counts, AcpiGPIOEventTables(deviceCount: 2, descriptorCount: 4, pinCount: 5))
    XCTAssertEqual(decoded.devices.count, 2)
    XCTAssertEqual(decoded.descriptors.count, 4)
    XCTAssertEqual(decoded.pins.count, 5)

    let gpi0 = try XCTUnwrap(acpiNode(acpi, path: ["_SB_", "GPI0"]))
    let gpi1 = try XCTUnwrap(acpiNode(acpi, path: ["_SB_", "GPI1"]))
    let evt0 = try XCTUnwrap(acpiNode(acpi, path: ["_SB_", "GPI0", "_EVT"]))
    let evt1 = try XCTUnwrap(acpiNode(acpi, path: ["_SB_", "GPI1", "_EVT"]))
    let e24 = try XCTUnwrap(acpiNode(acpi, path: ["_SB_", "GPI0", "_E24"]))
    XCTAssertEqual(decoded.devices[0].node, gpi0)
    XCTAssertEqual(decoded.devices[0].eventMethod, evt0)
    XCTAssertEqual(decoded.devices[0].descriptorStart, 0)
    XCTAssertEqual(decoded.devices[0].descriptorCount, 3)
    XCTAssertEqual(decoded.devices[1].node, gpi1)
    XCTAssertEqual(decoded.devices[1].eventMethod, evt1)
    XCTAssertEqual(decoded.devices[1].descriptorStart, 3)
    XCTAssertEqual(decoded.devices[1].descriptorCount, 1)

    let first = decoded.descriptors[0]
    XCTAssertEqual(first.controller, gpi0)
    XCTAssertEqual(first.index, 0)
    XCTAssertEqual(first.pinStart, 0)
    XCTAssertEqual(first.pinCount, 2)
    XCTAssertEqual(first.trigger, .edge)
    XCTAssertEqual(first.polarity, .activeLow)
    XCTAssertTrue(first.shared)
    XCTAssertTrue(first.wakeCapable)
    XCTAssertEqual(first.pinConfiguration, 1)
    XCTAssertEqual(first.debounceTimeout, 125)

    let numbered = decoded.descriptors[1]
    XCTAssertEqual(numbered.index, 1)
    XCTAssertEqual(numbered.pinStart, 2)
    XCTAssertEqual(numbered.pinCount, 1)
    XCTAssertEqual(numbered.trigger, .edge)
    XCTAssertEqual(numbered.polarity, .activeHigh)
    XCTAssertFalse(numbered.shared)
    XCTAssertFalse(numbered.wakeCapable)
    XCTAssertEqual(numbered.pinConfiguration, 2)

    let highPin = decoded.descriptors[2]
    XCTAssertEqual(highPin.pinStart, 3)
    XCTAssertEqual(highPin.pinCount, 1)
    let secondController = decoded.descriptors[3]
    XCTAssertEqual(secondController.controller, gpi1)
    XCTAssertEqual(secondController.index, 0)
    XCTAssertEqual(secondController.pinStart, 4)
    XCTAssertEqual(secondController.pinCount, 1)
    XCTAssertEqual(secondController.trigger, .level)
    XCTAssertEqual(secondController.pinConfiguration, 0x80)
    XCTAssertEqual(secondController.debounceTimeout, 9)

    XCTAssertEqual(
      decoded.pins.map(\.pin), [14, 300, 36, 255, 7])
    XCTAssertEqual(decoded.pins.map(\.descriptorIndex), [0, 0, 1, 2, 0])
    XCTAssertEqual(decoded.pins[0].handler, .event(evt0))
    XCTAssertEqual(decoded.pins[1].handler, .event(evt0))
    XCTAssertEqual(decoded.pins[2].handler, .numbered(e24))
    // Pin 255 is outside ACPI's numbered-method rule even though `_EFF` exists.
    XCTAssertEqual(decoded.pins[3].handler, .event(evt0))
    XCTAssertEqual(decoded.pins[4].handler, .event(evt1))
  }

  func testLookupUsesExactControllerDescriptorIndexOrPin() throws {
    var acpi = loaded(gpioEventTable())
    let decoded = try decodeGPIOEvents(&acpi).get()
    let descriptorStorage = UnsafeMutableBufferPointer<AcpiGPIOEventDescriptor>.allocate(
      capacity: decoded.descriptors.count)
    let pinStorage = UnsafeMutableBufferPointer<AcpiGPIOEventPin>.allocate(
      capacity: decoded.pins.count)
    defer {
      descriptorStorage.deallocate()
      pinStorage.deallocate()
    }
    for (index, row) in decoded.descriptors.enumerated() {
      descriptorStorage.initializeElement(at: index, to: row)
    }
    for (index, row) in decoded.pins.enumerated() {
      pinStorage.initializeElement(at: index, to: row)
    }
    let descriptors = UnsafeBufferPointer(descriptorStorage)
    let pins = UnsafeBufferPointer(pinStorage)
    let gpi0 = try XCTUnwrap(acpiNode(acpi, path: ["_SB_", "GPI0"]))
    let gpi1 = try XCTUnwrap(acpiNode(acpi, path: ["_SB_", "GPI1"]))

    XCTAssertEqual(
      acpiGPIOEventDescriptor(
        in: descriptors, count: decoded.descriptors.count, controller: gpi0, index: 1),
      decoded.descriptors[1])
    XCTAssertEqual(
      acpiGPIOEventPin(in: pins, count: decoded.pins.count, controller: gpi0, pin: 300),
      decoded.pins[1])
    XCTAssertEqual(
      acpiGPIOEventPin(in: pins, count: decoded.pins.count, controller: gpi1, pin: 7),
      decoded.pins[4])
    XCTAssertNil(
      acpiGPIOEventDescriptor(
        in: descriptors, count: decoded.descriptors.count, controller: gpi1, index: 1))
    XCTAssertNil(acpiGPIOEventPin(in: pins, count: decoded.pins.count, controller: gpi1, pin: 300))
    XCTAssertNil(
      acpiGPIOEventDescriptor(
        in: descriptors, count: decoded.descriptors.count + 1, controller: gpi0, index: 0))
    XCTAssertNil(
      acpiGPIOEventPin(in: pins, count: decoded.pins.count + 1, controller: gpi0, pin: 14))
  }

  func testInvocationUsesNumberedMethodOrPassesThePinToEventMethod() throws {
    var acpi = loaded(gpioEventTable())
    let decoded = try decodeGPIOEvents(&acpi).get()

    try acpiInvokeGPIOEvent(&acpi, event: decoded.pins[0]).get()
    XCTAssertEqual(acpiInteger(&acpi, path: ["GEVV"]), 14)
    try acpiInvokeGPIOEvent(&acpi, event: decoded.pins[1]).get()
    XCTAssertEqual(acpiInteger(&acpi, path: ["GEVV"]), 300)
    try acpiInvokeGPIOEvent(&acpi, event: decoded.pins[2]).get()
    XCTAssertEqual(acpiInteger(&acpi, path: ["GEVV"]), 0x2a)
    try acpiInvokeGPIOEvent(&acpi, event: decoded.pins[3]).get()
    XCTAssertEqual(acpiInteger(&acpi, path: ["GEVV"]), 255)
    try acpiInvokeGPIOEvent(&acpi, event: decoded.pins[4]).get()
    XCTAssertEqual(acpiInteger(&acpi, path: ["GEVV"]), 7)
  }

  func testNoPinEntriesAreIgnoredAndDoNotCollideWithUsablePins() throws {
    var acpi = loaded(
      amlRootDefinitionBlock(
        amlScope(
          ["_SB_"],
          body: wakeDevice(
            "GPI0",
            gpioAEI([
              gpioInterrupt(pins: [UInt16.max, 42, UInt16.max], flags: gpioEdgeHigh)
            ]) + wakeMethod("_EVT", argumentCount: 1, body: [])))))
    let decoded = try decodeGPIOEvents(&acpi).get()
    XCTAssertEqual(decoded.counts.pinCount, 1)
    XCTAssertEqual(decoded.descriptors[0].pinCount, 1)
    XCTAssertEqual(decoded.pins.map(\.pin), [42])
  }

  func testActiveBothEdgeDecodesItsExactPolarity() throws {
    var acpi = loaded(
      amlRootDefinitionBlock(
        amlScope(
          ["_SB_"],
          body: wakeDevice(
            "GPI0",
            gpioAEI([gpioInterrupt(pins: [42], flags: gpioEdgeBoth)])
              + wakeMethod("_EVT", argumentCount: 1, body: [])))))
    let decoded = try decodeGPIOEvents(&acpi).get()
    XCTAssertEqual(decoded.descriptors[0].trigger, .edge)
    XCTAssertEqual(decoded.descriptors[0].polarity, .activeBoth)
  }

  func testEmptyTemplatePublishesTheControllerWithNoEvents() throws {
    var acpi = loaded(
      amlRootDefinitionBlock(
        amlScope(
          ["_SB_"],
          body: wakeDevice(
            "GPI0",
            gpioAEI([]) + wakeMethod("_EVT", argumentCount: 1, body: [])))))
    let decoded = try decodeGPIOEvents(&acpi).get()
    XCTAssertEqual(
      decoded.counts, AcpiGPIOEventTables(deviceCount: 1, descriptorCount: 0, pinCount: 0))
    XCTAssertEqual(decoded.devices[0].descriptorCount, 0)
  }

  func testAEIEvaluationAndWrongObjectShapeAreDistinctFailures() throws {
    var wrongShape = loaded(
      amlRootDefinitionBlock(
        amlScope(
          ["_SB_"],
          body: wakeDevice(
            "GPI0",
            wakeName("_AEI", wakeInteger(0))
              + wakeMethod("_EVT", argumentCount: 1, body: [])))))
    XCTAssertEqual(decodeGPIOEvents(&wrongShape).failure, .malformedController)

    var failing = loaded(
      amlRootDefinitionBlock(
        amlScope(
          ["_SB_"],
          body: wakeDevice(
            "GPI0",
            amlMethod("_AEI", arguments: 0, body: amlStore(wakeInteger(1), to: "NOBJ"))
              + wakeMethod("_EVT", argumentCount: 1, body: [])))))
    XCTAssertEqual(decodeGPIOEvents(&failing).failure, .evaluation)
  }

  func testReturnedValuesAndEvaluationFailureAreExactInvocationFailures() throws {
    var returning = loaded(
      amlRootDefinitionBlock(
        amlScope(
          ["_SB_"],
          body: wakeDevice(
            "GPI0",
            gpioAEI([gpioInterrupt(pins: [42], flags: gpioEdgeHigh)])
              + amlReturningMethod("_EVT", arguments: 1, returning: wakeInteger(0))))))
    let returningEvents = try decodeGPIOEvents(&returning).get().pins
    XCTAssertEqual(
      acpiInvokeGPIOEvent(&returning, event: returningEvents[0]).failure,
      .malformedController)

    var failing = loaded(
      amlRootDefinitionBlock(
        amlScope(
          ["_SB_"],
          body: wakeDevice(
            "GPI0",
            gpioAEI([gpioInterrupt(pins: [42], flags: gpioEdgeHigh)])
              + wakeMethod("_EVT", argumentCount: 1, body: amlStore(wakeInteger(1), to: "NOBJ"))))))
    let failingEvents = try decodeGPIOEvents(&failing).get().pins
    XCTAssertEqual(
      acpiInvokeGPIOEvent(&failing, event: failingEvents[0]).failure,
      .evaluation)
  }

  func testMalformedResourcesMethodsAndConflictsPublishNothing() throws {
    let valid = gpioInterrupt(pins: [42], flags: gpioEdgeHigh)
    let noEndTemplate = gpioTemplate([valid], endTag: false)
    var ioType = valid
    ioType[4] = 1
    var producer = valid
    producer[5] = 0
    var reservedGeneral = valid
    reservedGeneral[5] |= 2
    var reservedInterrupt = valid
    reservedInterrupt[7] |= 0x80
    var bothLevel = valid
    bothLevel[7] = 0x04
    var reservedPolarity = valid
    reservedPolarity[7] = 0x07
    var badConfiguration = valid
    badConfiguration[9] = 4
    var sourceIndex = valid
    sourceIndex[16] = 1
    let wrongSource = gpioInterrupt(pins: [42], flags: gpioEdgeHigh, source: "\\_SB.GPI1")
    let duplicateSame = gpioInterrupt(pins: [0x8042, 43, 0x8042], flags: gpioEdgeHigh)
    let duplicateOther = gpioInterrupt(pins: [42], flags: gpioLevelHigh)

    let cases: [(template: [UInt8], expected: AcpiGPIOEventFailure)] = [
      (noEndTemplate, .malformedController),
      (gpioTemplate([[0x23, 0x04, 0x00, 0x01]]), .malformedController),
      (gpioTemplate([ioType]), .malformedController),
      (gpioTemplate([producer]), .malformedController),
      (gpioTemplate([reservedGeneral]), .malformedController),
      (gpioTemplate([reservedInterrupt]), .malformedController),
      (gpioTemplate([bothLevel]), .malformedController),
      (gpioTemplate([reservedPolarity]), .malformedController),
      (gpioTemplate([badConfiguration]), .malformedController),
      (gpioTemplate([sourceIndex]), .malformedController),
      (gpioTemplate([wrongSource]), .malformedController),
      (gpioTemplate([duplicateSame]), .conflictingEvent),
      (gpioTemplate([valid, duplicateOther]), .conflictingEvent),
    ]
    for (template, expected) in cases {
      var acpi = loaded(
        amlRootDefinitionBlock(
          amlScope(
            ["_SB_"],
            body: wakeDevice(
              "GPI0",
              wakeName("_AEI", gpioBuffer(template))
                + wakeMethod("_EVT", argumentCount: 1, body: [])))))
      XCTAssertEqual(decodeGPIOEvents(&acpi).failure, expected)
    }

    let wrongMethods: [(method: [UInt8], expected: AcpiGPIOEventFailure)] = [
      (wakeMethod("_EVT", argumentCount: 0, body: []), .malformedController),
      (
        wakeMethod("_EVT", argumentCount: 1, body: [])
          + amlMethod("_E2A", arguments: 1, body: []),
        .malformedController
      ),
      (
        wakeMethod("_EVT", argumentCount: 1, body: [])
          + amlMethod("_E2A", arguments: 0, body: [])
          + amlMethod("_L2A", arguments: 0, body: []),
        .conflictingEvent
      ),
      (
        wakeMethod("_EVT", argumentCount: 1, body: [])
          + amlMethod("_E0G", arguments: 0, body: []),
        .malformedController
      ),
      (
        wakeMethod("_EVT", argumentCount: 1, body: [])
          + amlMethod("_L2A", arguments: 0, body: []),
        .malformedController
      ),
    ]
    for (method, expected) in wrongMethods {
      var acpi = loaded(
        amlRootDefinitionBlock(
          amlScope(
            ["_SB_"],
            body: wakeDevice("GPI0", gpioAEI([valid]) + method))))
      XCTAssertEqual(decodeGPIOEvents(&acpi).failure, expected)
    }

    var absentEvent = loaded(
      amlRootDefinitionBlock(
        amlScope(["_SB_"], body: wakeDevice("GPI0", gpioAEI([valid])))))
    XCTAssertEqual(decodeGPIOEvents(&absentEvent).failure, .malformedController)
    var absentTemplate = loaded(
      amlRootDefinitionBlock(
        amlScope(
          ["_SB_"],
          body: wakeDevice("GPI0", wakeMethod("_EVT", argumentCount: 1, body: [])))))
    XCTAssertEqual(try decodeGPIOEvents(&absentTemplate).get().counts.deviceCount, 0)
  }

  func testCapacityFailureLeavesOutputStorageUntouched() throws {
    var acpi = loaded(gpioEventTable())
    let complete = try decodeGPIOEvents(&acpi).get()
    let devices = UnsafeMutableBufferPointer<AcpiGPIOEventDevice>.allocate(capacity: 1)
    let descriptors = UnsafeMutableBufferPointer<AcpiGPIOEventDescriptor>.allocate(capacity: 2)
    let pins = UnsafeMutableBufferPointer<AcpiGPIOEventPin>.allocate(capacity: 2)
    defer {
      devices.deallocate()
      descriptors.deallocate()
      pins.deallocate()
    }
    devices.initializeElement(at: 0, to: complete.devices[0])
    descriptors.initializeElement(at: 0, to: complete.descriptors[0])
    descriptors.initializeElement(at: 1, to: complete.descriptors[1])
    pins.initializeElement(at: 0, to: complete.pins[0])
    pins.initializeElement(at: 1, to: complete.pins[1])

    XCTAssertEqual(
      acpiGPIOEventDevices(&acpi, devices: devices, descriptors: descriptors, pins: pins).failure,
      .capacity)
    XCTAssertEqual(devices[0], complete.devices[0])
    XCTAssertEqual(descriptors[0], complete.descriptors[0])
    XCTAssertEqual(descriptors[1], complete.descriptors[1])
    XCTAssertEqual(pins[0], complete.pins[0])
    XCTAssertEqual(pins[1], complete.pins[1])
  }

  /// The scan walks the namespace once and a controller costs its own
  /// descriptors: 4,096 controllers take about 16 times as long as 256.
  func testDecodeScalesWithTheNamespaceNotWithControllersSquared() throws {
    func gpioControllerTable(count: Int) -> [UInt8] {
      let digits = Array("0123456789ABCDEF".utf8)
      var devices: [UInt8] = []
      for position in 0..<count {
        let name = String(decoding: [
          UInt8(ascii: "G"), digits[position >> 8 & 0xf],
          digits[position >> 4 & 0xf], digits[position & 0xf],
        ], as: UTF8.self)
        devices += wakeDevice(
          name,
          wakeName("_HID", wakeString("XYZ0003"))
            + gpioAEI([
              gpioInterrupt(pins: [5], flags: gpioEdgeHigh, source: "\\_SB.\(name)"),
              gpioInterrupt(pins: [6], flags: gpioEdgeHigh, source: "\\_SB.\(name)"),
            ])
            + wakeMethod("_EVT", argumentCount: 1, body: []))
      }
      return amlRootDefinitionBlock(amlScope(["_SB_"], body: devices))
    }
    func nanosecondsPerController(_ count: Int) throws -> Double {
      let block = gpioControllerTable(count: count)
      var best = Double.infinity
      for _ in 0..<3 {
        var acpi = loaded(block)
        let devices = UnsafeMutableBufferPointer<AcpiGPIOEventDevice>.allocate(capacity: count)
        let descriptors = UnsafeMutableBufferPointer<AcpiGPIOEventDescriptor>.allocate(
          capacity: 2 * count)
        let pins = UnsafeMutableBufferPointer<AcpiGPIOEventPin>.allocate(capacity: 2 * count)
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let result = acpiGPIOEventDevices(
          &acpi, devices: devices, descriptors: descriptors, pins: pins)
        clock_gettime(CLOCK_MONOTONIC, &end)
        devices.deallocate()
        descriptors.deallocate()
        pins.deallocate()
        let counts = try result.get()
        XCTAssertEqual(
          counts,
          AcpiGPIOEventTables(deviceCount: count, descriptorCount: 2 * count, pinCount: 2 * count))
        let elapsed =
          Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }
    let small = try nanosecondsPerController(256)
    let large = try nanosecondsPerController(4_096)
    print("ACPI GPIO event scan: \(small) ns/controller at 256, \(large) ns/controller at 4,096")
    // Per-controller cost does not grow with the number of controllers (a
    // wide margin for a shared machine; a quadratic scan would be 16 times
    // slower).
    XCTAssertLessThan(large, max(small, 50) * 8)
  }

  /// Duplicate-pin validation is part of the pin stream cost even when the
  /// pins are concentrated in one controller and one descriptor: each pin
  /// does not scan the pins before it.
  func testDecodeScalesWithinOneControllerWithPinsNotSquared() throws {
    func gpioWideControllerTable(count: Int) -> [UInt8] {
      let pinNumbers = (0..<count).map { UInt16($0) }
      return amlRootDefinitionBlock(
        amlScope(
          ["_SB_"],
          body: wakeDevice(
            "GPI0",
            gpioAEI([
              gpioInterrupt(pins: pinNumbers, flags: gpioEdgeHigh, source: "\\_SB.GPI0")
            ])
              + wakeMethod("_EVT", argumentCount: 1, body: []))))
    }
    func nanosecondsPerPin(_ count: Int) throws -> Double {
      let block = gpioWideControllerTable(count: count)
      var best = Double.infinity
      for _ in 0..<3 {
        var acpi = loaded(block)
        let devices = UnsafeMutableBufferPointer<AcpiGPIOEventDevice>.allocate(capacity: 1)
        let descriptors = UnsafeMutableBufferPointer<AcpiGPIOEventDescriptor>.allocate(capacity: 1)
        let pins = UnsafeMutableBufferPointer<AcpiGPIOEventPin>.allocate(capacity: count)
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let result = acpiGPIOEventDevices(
          &acpi, devices: devices, descriptors: descriptors, pins: pins)
        clock_gettime(CLOCK_MONOTONIC, &end)
        devices.deallocate()
        descriptors.deallocate()
        pins.deallocate()
        let counts = try result.get()
        XCTAssertEqual(
          counts, AcpiGPIOEventTables(deviceCount: 1, descriptorCount: 1, pinCount: count))
        let elapsed =
          Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }
    let small = try nanosecondsPerPin(256)
    let large = try nanosecondsPerPin(4_096)
    print("ACPI GPIO pins in one controller: \(small) ns/pin at 256, \(large) at 4,096")
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}
