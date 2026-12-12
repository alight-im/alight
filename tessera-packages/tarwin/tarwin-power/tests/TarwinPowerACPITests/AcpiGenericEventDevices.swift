import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func gedBuffer(_ bytes: [UInt8]) -> [UInt8] {
  [0x11] + wakePackageLength(wakeInteger(UInt32(bytes.count)) + bytes)
}

private func gedInterrupt(_ number: UInt32, flags: UInt8) -> [UInt8] {
  [0x89, 0x06, 0x00, flags, 0x01]
    + (0..<4).map { UInt8(truncatingIfNeeded: number >> UInt32(8 * $0)) }
}

private func gedResourceTemplate(_ descriptors: [[UInt8]]) -> [UInt8] {
  descriptors.flatMap { $0 } + [0x79, 0x00]
}

private func gedCRS(_ descriptors: [[UInt8]]) -> [UInt8] {
  wakeName("_CRS", gedBuffer(gedResourceTemplate(descriptors)))
}

private let gedLevelHighConsumer = UInt8(0x01)
private let gedEdgeHighConsumer = UInt8(0x03)
private let gedEdgeSharedWakeConsumer = UInt8(0x1b)

private func gedEventTable() -> [UInt8] {
  amlRootDefinitionBlock(
    wakeName("GEVV", wakeInteger(0))
      + wakeDevice(
        "GED0",
        wakeName("_HID", wakeString("ACPI0013"))
          + gedCRS([
            gedInterrupt(41, flags: gedLevelHighConsumer),
            gedInterrupt(42, flags: gedEdgeSharedWakeConsumer),
            gedInterrupt(300, flags: gedEdgeHighConsumer),
          ])
          + wakeMethod("_EVT", argumentCount: 1, body: wakeStoreArgument(0, to: "GEVV"))
          + amlMethod("_E2A", arguments: 0, body: amlStore(wakeInteger(0x2a), to: "GEVV")))
      + wakeDevice(
        "GED1",
        wakeName("_HID", wakeString("ACPI0013"))
          + gedCRS([
            gedInterrupt(51, flags: gedLevelHighConsumer),
            gedInterrupt(52, flags: gedEdgeHighConsumer),
          ])
          + wakeMethod("_EVT", argumentCount: 1, body: wakeStoreArgument(0, to: "GEVV")))
      + wakeDevice(
        "ORD0",
        wakeName("_HID", wakeString("PNP0A03"))
          + gedCRS([gedInterrupt(60, flags: gedLevelHighConsumer)])))
}

private struct DecodedGenericEvents {
  var counts: AcpiGenericEventTables
  var devices: [AcpiGenericEventDevice]
  var events: [AcpiGenericEvent]
}

private func decodeGenericEvents(
  _ acpi: inout Firmware, deviceCapacity: Int = 8, eventCapacity: Int = 16
) -> Result<DecodedGenericEvents, AcpiGenericEventFailure> {
  let devices = UnsafeMutableBufferPointer<AcpiGenericEventDevice>.allocate(
    capacity: deviceCapacity)
  let events = UnsafeMutableBufferPointer<AcpiGenericEvent>.allocate(capacity: eventCapacity)
  defer {
    devices.deallocate()
    events.deallocate()
  }
  return acpiGenericEventDevices(&acpi, devices: devices, events: events).map { counts in
    DecodedGenericEvents(
      counts: counts,
      devices: Array(devices[0..<counts.deviceCount]),
      events: Array(events[0..<counts.eventCount]))
  }
}

final class AcpiGenericEventDeviceTests: XCTestCase {
  func testScanDecodesExactInterruptEvidenceAndHandlerPrecedence() throws {
    var acpi = loaded(gedEventTable())
    let decoded = try decodeGenericEvents(&acpi).get()
    XCTAssertEqual(decoded.counts, AcpiGenericEventTables(deviceCount: 2, eventCount: 5))
    XCTAssertEqual(decoded.devices.count, 2)
    XCTAssertEqual(decoded.events.count, 5)

    let ged0 = try XCTUnwrap(acpiNode(acpi, path: ["GED0"]))
    let ged1 = try XCTUnwrap(acpiNode(acpi, path: ["GED1"]))
    let evt0 = try XCTUnwrap(acpiNode(acpi, path: ["GED0", "_EVT"]))
    let e2a = try XCTUnwrap(acpiNode(acpi, path: ["GED0", "_E2A"]))
    XCTAssertEqual(decoded.devices[0].node, ged0)
    XCTAssertEqual(decoded.devices[0].eventMethod, evt0)
    XCTAssertEqual(decoded.devices[0].eventStart, 0)
    XCTAssertEqual(decoded.devices[0].eventCount, 3)
    XCTAssertEqual(decoded.devices[1].node, ged1)
    XCTAssertEqual(decoded.devices[1].eventStart, 3)
    XCTAssertEqual(decoded.devices[1].eventCount, 2)

    let first = decoded.events[0]
    XCTAssertEqual(first.device, ged0)
    XCTAssertEqual(first.index, 0)
    XCTAssertEqual(first.interrupt.number, 41)
    XCTAssertTrue(first.interrupt.levelTriggered)
    XCTAssertFalse(first.interrupt.activeLow)
    XCTAssertFalse(first.interrupt.shared)
    XCTAssertFalse(first.interrupt.wakeCapable)
    XCTAssertEqual(first.handler, .event(evt0))

    let second = decoded.events[1]
    XCTAssertEqual(second.index, 1)
    XCTAssertEqual(second.interrupt.number, 42)
    XCTAssertFalse(second.interrupt.levelTriggered)
    XCTAssertTrue(second.interrupt.shared)
    XCTAssertTrue(second.interrupt.wakeCapable)
    XCTAssertEqual(second.handler, .numbered(e2a))

    let large = decoded.events[2]
    XCTAssertEqual(large.index, 2)
    XCTAssertEqual(large.interrupt.number, 300)
    XCTAssertEqual(large.handler, .event(evt0))
  }

  func testLookupUsesExactDeviceIndexOrInterruptNumber() throws {
    var acpi = loaded(gedEventTable())
    let decoded = try decodeGenericEvents(&acpi).get()
    let storage = UnsafeMutableBufferPointer<AcpiGenericEvent>.allocate(
      capacity: decoded.events.count)
    defer { storage.deallocate() }
    for (index, row) in decoded.events.enumerated() {
      storage.initializeElement(at: index, to: row)
    }
    let rows = UnsafeBufferPointer(storage)
    let ged0 = try XCTUnwrap(acpiNode(acpi, path: ["GED0"]))
    let ged1 = try XCTUnwrap(acpiNode(acpi, path: ["GED1"]))

    XCTAssertEqual(
      acpiGenericEvent(in: rows, count: decoded.events.count, device: ged0, index: 1),
      decoded.events[1])
    XCTAssertEqual(
      acpiGenericEventForInterrupt(
        in: rows, count: decoded.events.count, device: ged0, number: 300),
      decoded.events[2])
    XCTAssertEqual(
      acpiGenericEvent(in: rows, count: decoded.events.count, device: ged1, index: 0),
      decoded.events[3])
    XCTAssertNil(
      acpiGenericEvent(in: rows, count: decoded.events.count, device: ged1, index: 1 + 1))
    XCTAssertNil(
      acpiGenericEventForInterrupt(
        in: rows, count: decoded.events.count, device: ged1, number: 300))
    XCTAssertNil(
      acpiGenericEvent(in: rows, count: decoded.events.count + 1, device: ged0, index: 0))
  }

  func testInvocationUsesNumberedMethodOrPassesTheGSIVToEventMethod() throws {
    var acpi = loaded(gedEventTable())
    let decoded = try decodeGenericEvents(&acpi).get()

    try acpiInvokeGenericEvent(&acpi, event: decoded.events[0]).get()
    XCTAssertEqual(acpiInteger(&acpi, path: ["GEVV"]), 41)
    try acpiInvokeGenericEvent(&acpi, event: decoded.events[1]).get()
    XCTAssertEqual(acpiInteger(&acpi, path: ["GEVV"]), 0x2a)
    try acpiInvokeGenericEvent(&acpi, event: decoded.events[2]).get()
    XCTAssertEqual(acpiInteger(&acpi, path: ["GEVV"]), 300)
  }

  func testEventNumber255StaysOnTheGenericEventMethod() throws {
    var acpi = loaded(
      amlRootDefinitionBlock(
        wakeName("GEVV", wakeInteger(0))
          + wakeDevice(
            "GED0",
            wakeName("_HID", wakeString("ACPI0013"))
              + gedCRS([gedInterrupt(255, flags: gedEdgeHighConsumer)])
              + wakeMethod("_EVT", argumentCount: 1, body: wakeStoreArgument(0, to: "GEVV"))
              + amlMethod("_EFF", arguments: 0, body: amlStore(wakeInteger(1), to: "GEVV")))))
    let decoded = try decodeGenericEvents(&acpi).get()
    let evt = try XCTUnwrap(acpiNode(acpi, path: ["GED0", "_EVT"]))
    XCTAssertEqual(decoded.events.map(\.handler), [.event(evt)])

    try acpiInvokeGenericEvent(&acpi, event: decoded.events[0]).get()
    XCTAssertEqual(acpiInteger(&acpi, path: ["GEVV"]), 255)
  }

  func testReturnedValuesAndEvaluationFailureAreExactInvocationFailures() throws {
    var returning = loaded(
      amlRootDefinitionBlock(
        wakeDevice(
          "GED0",
          wakeName("_HID", wakeString("ACPI0013"))
            + gedCRS([gedInterrupt(42, flags: gedEdgeHighConsumer)])
            + amlReturningMethod("_EVT", arguments: 1, returning: wakeInteger(0)))))
    let returningEvents = try decodeGenericEvents(&returning).get().events
    XCTAssertEqual(
      acpiInvokeGenericEvent(&returning, event: returningEvents[0]).failure,
      .malformedDevice)

    var failing = loaded(
      amlRootDefinitionBlock(
        wakeDevice(
          "GED0",
          wakeName("_HID", wakeString("ACPI0013"))
            + gedCRS([gedInterrupt(42, flags: gedEdgeHighConsumer)])
            + wakeMethod(
              "_EVT", argumentCount: 1,
              body: amlStore(wakeInteger(1), to: "NOBJ")))))
    let failingEvents = try decodeGenericEvents(&failing).get().events
    XCTAssertEqual(
      acpiInvokeGenericEvent(&failing, event: failingEvents[0]).failure,
      .evaluation)
  }

  func testMalformedResourcesMethodsAndConflictsPublishNothing() throws {
    let valid = gedCRS([gedInterrupt(42, flags: gedEdgeHighConsumer)])
    let noEnd = wakeName(
      "_CRS",
      gedBuffer(gedInterrupt(42, flags: gedEdgeHighConsumer)))
    let smallIRQ = wakeName(
      "_CRS", gedBuffer([0x23, 0x04, 0x00, 0x01, 0x79, 0x00]))
    let memory = wakeName(
      "_CRS", gedBuffer([0x86, 0x09, 0x00, 1, 0, 0, 0, 0, 0, 0, 0, 0x79, 0x00]))
    let twoInterrupts = wakeName(
      "_CRS",
      gedBuffer(
        [0x89, 0x0a, 0x00, gedEdgeHighConsumer, 0x02]
          + (0..<4).map { UInt8(42 >> UInt32(8 * $0)) }
          + (0..<4).map { UInt8(43 >> UInt32(8 * $0)) }
          + [0x79, 0x00]))
    let producer = gedCRS([gedInterrupt(42, flags: gedEdgeHighConsumer & ~1)])
    let reserved = gedCRS([gedInterrupt(42, flags: gedEdgeHighConsumer | 0x80)])
    let duplicate = gedCRS([
      gedInterrupt(42, flags: gedEdgeHighConsumer),
      gedInterrupt(42, flags: gedLevelHighConsumer),
    ])

    let cases: [(body: [UInt8], expected: AcpiGenericEventFailure)] = [
      (noEnd, .malformedDevice),
      (smallIRQ, .malformedDevice),
      (memory, .malformedDevice),
      (twoInterrupts, .malformedDevice),
      (producer, .malformedDevice),
      (reserved, .malformedDevice),
      (duplicate, .conflictingEvent),
      (wakeName("_CRS", wakeInteger(0)), .malformedDevice),
    ]
    for (resources, expected) in cases {
      var acpi = loaded(
        amlRootDefinitionBlock(
          wakeDevice(
            "GED0",
            wakeName("_HID", wakeString("ACPI0013")) + resources
              + wakeMethod("_EVT", argumentCount: 1, body: []))))
      XCTAssertEqual(decodeGenericEvents(&acpi).failure, expected)
    }

    let wrongMethods: [(method: [UInt8], expected: AcpiGenericEventFailure)] = [
      (wakeMethod("_EVT", argumentCount: 0, body: []), .malformedDevice),
      (
        wakeMethod("_EVT", argumentCount: 1, body: [])
          + amlMethod("_L2A", arguments: 0, body: []),
        .malformedDevice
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
        .malformedDevice
      ),
      (
        wakeMethod("_EVT", argumentCount: 1, body: [])
          + amlMethod("_E2A", arguments: 1, body: []),
        .malformedDevice
      ),
    ]
    for (method, expected) in wrongMethods {
      var acpi = loaded(
        amlRootDefinitionBlock(
          wakeDevice(
            "GED0",
            wakeName("_HID", wakeString("ACPI0013")) + valid + method)))
      XCTAssertEqual(decodeGenericEvents(&acpi).failure, expected)
    }

    var absentEvent = loaded(
      amlRootDefinitionBlock(
        wakeDevice(
          "GED0", wakeName("_HID", wakeString("ACPI0013")) + valid)))
    XCTAssertEqual(decodeGenericEvents(&absentEvent).failure, .malformedDevice)
    var absentResources = loaded(
      amlRootDefinitionBlock(
        wakeDevice(
          "GED0",
          wakeName("_HID", wakeString("ACPI0013"))
            + wakeMethod("_EVT", argumentCount: 1, body: []))))
    XCTAssertEqual(decodeGenericEvents(&absentResources).failure, .malformedDevice)
  }

  func testCapacityFailureLeavesOutputStorageUntouched() throws {
    var acpi = loaded(gedEventTable())
    let complete = try decodeGenericEvents(&acpi).get()
    let devices = UnsafeMutableBufferPointer<AcpiGenericEventDevice>.allocate(capacity: 1)
    let events = UnsafeMutableBufferPointer<AcpiGenericEvent>.allocate(capacity: 2)
    defer {
      devices.deallocate()
      events.deallocate()
    }
    devices.initializeElement(at: 0, to: complete.devices[0])
    events.initializeElement(at: 0, to: complete.events[0])
    events.initializeElement(at: 1, to: complete.events[1])

    XCTAssertEqual(
      acpiGenericEventDevices(&acpi, devices: devices, events: events).failure,
      .capacity)
    XCTAssertEqual(devices[0], complete.devices[0])
    XCTAssertEqual(events[0], complete.events[0])
    XCTAssertEqual(events[1], complete.events[1])
  }
}
