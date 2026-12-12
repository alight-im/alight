import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func gpeEventTable() -> [UInt8] {
  amlRootDefinitionBlock(
    wakeName("GPEV", wakeInteger(0))
      + amlScope(
        ["_GPE"],
        body:
          amlMethod("_L01", arguments: 0, body: amlStore(wakeInteger(1), to: "GPEV"))
          + amlMethod("_E2A", arguments: 0, body: amlStore(wakeInteger(42), to: "GPEV"))
          + amlMethod("_W2A", arguments: 0, body: amlStore(wakeInteger(0x2a), to: "GPEV"))
          + amlMethod("_Q99", arguments: 0, body: []))
      + amlScope(
        ["_SB_"],
        body:
          wakeDevice(
            "GPE0",
            wakeName("_HID", wakeString("ACPI0006"))
              + amlMethod("_E01", arguments: 0, body: amlStore(wakeInteger(0x81), to: "GPEV"))
              + amlMethod("_LFF", arguments: 0, body: amlStore(wakeInteger(0xff), to: "GPEV"))
              + amlMethod("_W01", arguments: 0, body: amlStore(wakeInteger(0x71), to: "GPEV")))
          + wakeDevice(
            "GPE1",
            wakeName("_HID", wakeString("ACPI0006"))
              + amlMethod("_L01", arguments: 0, body: amlStore(wakeInteger(0x91), to: "GPEV")))
          + wakeDevice(
            "ORD0",
            wakeName("_HID", wakeString("PNP0A03"))
              + amlMethod("_L02", arguments: 0, body: []))))
}

private func scannedEvents(
  _ acpi: inout Firmware, capacity: Int = 16
) -> Result<[AcpiGPEEventMethod], AcpiGPEEventFailure> {
  let rows = UnsafeMutableBufferPointer<AcpiGPEEventMethod>.allocate(capacity: capacity)
  defer { rows.deallocate() }
  return acpiGPEEventMethods(&acpi, events: rows).map { count in Array(rows[0..<count]) }
}


private func scannedWakeMethods(
  _ acpi: inout Firmware, capacity: Int = 16
) -> Result<[AcpiGPEWakeMethod], AcpiGPEWakeMethodFailure> {
  let rows = UnsafeMutableBufferPointer<AcpiGPEWakeMethod>.allocate(capacity: capacity)
  defer { rows.deallocate() }
  return acpiGPEWakeMethods(&acpi, methods: rows).map { count in Array(rows[0..<count]) }
}

final class AcpiGPEEventTests: XCTestCase {
  func testScanKeepsFixedAndBlockDeviceEventSpacesApart() throws {
    var acpi = loaded(gpeEventTable())
    let rows = try scannedEvents(&acpi).get()
    XCTAssertEqual(rows.count, 5)

    let blockDevice = try XCTUnwrap(acpiNode(acpi, path: ["_SB_", "GPE0"]))
    let fixedLevel = try XCTUnwrap(acpiNode(acpi, path: ["_GPE", "_L01"]))
    let fixedEdge = try XCTUnwrap(acpiNode(acpi, path: ["_GPE", "_E2A"]))
    let blockEdge = try XCTUnwrap(acpiNode(acpi, path: ["_SB_", "GPE0", "_E01"]))
    let blockLevel = try XCTUnwrap(acpiNode(acpi, path: ["_SB_", "GPE0", "_LFF"]))
    let secondDevice = try XCTUnwrap(acpiNode(acpi, path: ["_SB_", "GPE1"]))
    let secondLevel = try XCTUnwrap(acpiNode(acpi, path: ["_SB_", "GPE1", "_L01"]))

    XCTAssertEqual(
      rows,
      [
        AcpiGPEEventMethod(
          method: fixedLevel, space: .fixed, event: 0x01, trigger: .level),
        AcpiGPEEventMethod(
          method: fixedEdge, space: .fixed, event: 0x2a, trigger: .edge),
        AcpiGPEEventMethod(
          method: blockEdge, space: .blockDevice(blockDevice), event: 0x01, trigger: .edge),
        AcpiGPEEventMethod(
          method: blockLevel, space: .blockDevice(blockDevice), event: 0xff, trigger: .level),
        AcpiGPEEventMethod(
          method: secondLevel, space: .blockDevice(secondDevice), event: 0x01, trigger: .level),
      ])
  }

  func testLookupRequiresTheExactNumberSpace() throws {
    var acpi = loaded(gpeEventTable())
    let rows = try scannedEvents(&acpi).get()
    let storage = UnsafeMutableBufferPointer<AcpiGPEEventMethod>.allocate(capacity: rows.count)
    defer { storage.deallocate() }
    for (index, row) in rows.enumerated() { storage.initializeElement(at: index, to: row) }
    let lookup = UnsafeBufferPointer(storage)
    let blockDevice = try XCTUnwrap(acpiNode(acpi, path: ["_SB_", "GPE0"]))

    let fixed = try XCTUnwrap(
      acpiGPEEventMethod(in: lookup, count: rows.count, event: 1, space: .fixed))
    let block = try XCTUnwrap(
      acpiGPEEventMethod(
        in: lookup, count: rows.count, event: 1, space: .blockDevice(blockDevice)))
    XCTAssertEqual(fixed.trigger, .level)
    XCTAssertEqual(block.trigger, .edge)
    XCTAssertNotEqual(fixed.method, block.method)
    XCTAssertNil(
      acpiGPEEventMethod(
        in: lookup, count: rows.count, event: 2,
        space: .blockDevice(blockDevice)))
    XCTAssertNil(acpiGPEEventMethod(in: lookup, count: rows.count + 1, event: 1, space: .fixed))
  }

  func testInvocationRunsTheExactMethodAndKeepsNoReturnContract() throws {
    var acpi = loaded(gpeEventTable())
    let rows = try scannedEvents(&acpi).get()
    let fixed = try XCTUnwrap(rows.first { $0.space == .fixed && $0.event == 0x2a })
    try acpiInvokeGPEEvent(&acpi, event: fixed).get()
    XCTAssertEqual(acpiInteger(&acpi, path: ["GPEV"]), 42)

    var returning = loaded(
      amlRootDefinitionBlock(
        amlScope(
          ["_GPE"],
          body: amlReturningMethod("_E01", arguments: 0, returning: wakeInteger(0)))))
    let event = try XCTUnwrap(try scannedEvents(&returning).get().first)
    XCTAssertEqual(acpiInvokeGPEEvent(&returning, event: event).failure, .malformedEventMethod)

    var failing = loaded(
      amlRootDefinitionBlock(
        amlScope(
          ["_GPE"],
          body: amlMethod("_E01", arguments: 0, body: amlStore(wakeInteger(1), to: "NOBJ")))))
    let failingEvent = try XCTUnwrap(try scannedEvents(&failing).get().first)
    XCTAssertEqual(acpiInvokeGPEEvent(&failing, event: failingEvent).failure, .evaluation)
  }

  func testWakeMethodScanLookupAndInvocationKeepExactSpaces() throws {
    var acpi = loaded(gpeEventTable())
    let rows = try scannedWakeMethods(&acpi).get()
    XCTAssertEqual(rows.count, 2)

    let blockDevice = try XCTUnwrap(acpiNode(acpi, path: ["_SB_", "GPE0"]))
    let fixedNode = try XCTUnwrap(acpiNode(acpi, path: ["_GPE", "_W2A"]))
    let blockNode = try XCTUnwrap(acpiNode(acpi, path: ["_SB_", "GPE0", "_W01"]))
    XCTAssertEqual(
      rows,
      [
        AcpiGPEWakeMethod(method: fixedNode, space: .fixed, event: 0x2a),
        AcpiGPEWakeMethod(method: blockNode, space: .blockDevice(blockDevice), event: 0x01),
      ])

    let storage = UnsafeMutableBufferPointer<AcpiGPEWakeMethod>.allocate(capacity: rows.count)
    defer { storage.deallocate() }
    for (index, row) in rows.enumerated() { storage.initializeElement(at: index, to: row) }
    let lookup = UnsafeBufferPointer(storage)
    XCTAssertEqual(
      acpiGPEWakeMethod(in: lookup, count: rows.count, event: 0x2a, space: .fixed),
      rows[0])
    XCTAssertEqual(
      acpiGPEWakeMethod(
        in: lookup, count: rows.count, event: 0x01, space: .blockDevice(blockDevice)),
      rows[1])
    XCTAssertNil(acpiGPEWakeMethod(in: lookup, count: rows.count, event: 0x01, space: .fixed))

    XCTAssertEqual(
      acpiGPEWakeMethodForSystemWakeSource(
        in: lookup, count: rows.count,
        source: AcpiSystemWakeSource(domain: .gpe, index: 0x2a)),
      rows[0])
    XCTAssertEqual(
      acpiGPEWakeMethodForSystemWakeSource(
        in: lookup, count: rows.count,
        source: AcpiSystemWakeSource(domain: .gpeBlockDevice, index: 0x01),
        blockDevice: blockDevice),
      rows[1])
    for source in [
      AcpiSystemWakeSource(domain: .gpe, index: nil),
      AcpiSystemWakeSource(domain: .gpe, index: 0x100),
      AcpiSystemWakeSource(domain: .gpeBlockDevice, index: 0x2a),
      AcpiSystemWakeSource(domain: .pm1Status, index: 0x01),
    ] {
      XCTAssertNil(
        acpiGPEWakeMethodForSystemWakeSource(
          in: lookup, count: rows.count, source: source, blockDevice: blockDevice))
    }
    XCTAssertNil(
      acpiGPEWakeMethodForSystemWakeSource(
        in: lookup, count: rows.count,
        source: AcpiSystemWakeSource(domain: .gpeBlockDevice, index: 0x01)))

    try acpiInvokeGPEWakeMethod(&acpi, method: rows[0]).get()
    XCTAssertEqual(acpiInteger(&acpi, path: ["GPEV"]), 0x2a)
    try acpiInvokeGPEWakeMethod(&acpi, method: rows[1]).get()
    XCTAssertEqual(acpiInteger(&acpi, path: ["GPEV"]), 0x71)
  }

  func testMalformedWakeMethodsAndCapacityPublishNothing() throws {
    let sentinel = AcpiGPEWakeMethod(
      method: AcpiNodeID(index: -8, generation: 10), space: .fixed, event: 0xbb)
    for method in [
      amlMethod("_W0G", arguments: 0, body: []),
      amlMethod("_W01", arguments: 1, body: []),
    ] {
      var acpi = loaded(amlRootDefinitionBlock(amlScope(["_GPE"], body: method)))
      let rows = UnsafeMutableBufferPointer<AcpiGPEWakeMethod>.allocate(capacity: 2)
      defer { rows.deallocate() }
      for index in 0..<2 { rows.initializeElement(at: index, to: sentinel) }
      XCTAssertEqual(acpiGPEWakeMethods(&acpi, methods: rows).failure, .malformedWakeMethod)
      XCTAssertEqual(Array(rows[0..<2]), [sentinel, sentinel])
    }

    var acpi = loaded(gpeEventTable())
    let small = UnsafeMutableBufferPointer<AcpiGPEWakeMethod>.allocate(capacity: 1)
    defer { small.deallocate() }
    small.initializeElement(at: 0, to: sentinel)
    XCTAssertEqual(acpiGPEWakeMethods(&acpi, methods: small).failure, .capacity)
    XCTAssertEqual(small[0], sentinel)

    var returning = loaded(
      amlRootDefinitionBlock(
        amlScope(
          ["_GPE"],
          body: amlReturningMethod("_W01", arguments: 0, returning: wakeInteger(0)))))
    let event = try XCTUnwrap(try scannedWakeMethods(&returning).get().first)
    XCTAssertEqual(acpiInvokeGPEWakeMethod(&returning, method: event).failure, .malformedWakeMethod)
  }

  func testMalformedNamesArgumentsConflictsAndCapacityPublishNothing() throws {
    let sentinel = AcpiGPEEventMethod(
      method: AcpiNodeID(index: -7, generation: 9), space: .fixed,
      event: 0xaa, trigger: .edge)
    let malformed: [([UInt8], AcpiGPEEventFailure)] = [
      (amlMethod("_L0G", arguments: 0, body: []), .malformedEventMethod),
      (amlMethod("_E01", arguments: 1, body: []), .malformedEventMethod),
      (
        amlMethod("_L01", arguments: 0, body: []) + amlMethod("_E01", arguments: 0, body: []),
        .conflictingEvent
      ),
    ]
    for (method, expected) in malformed {
      var acpi = loaded(amlRootDefinitionBlock(amlScope(["_GPE"], body: method)))
      let rows = UnsafeMutableBufferPointer<AcpiGPEEventMethod>.allocate(capacity: 2)
      defer { rows.deallocate() }
      for index in 0..<2 { rows.initializeElement(at: index, to: sentinel) }
      XCTAssertEqual(acpiGPEEventMethods(&acpi, events: rows).failure, expected)
      XCTAssertEqual(Array(rows[0..<2]), [sentinel, sentinel])
    }

    var acpi = loaded(gpeEventTable())
    let small = UnsafeMutableBufferPointer<AcpiGPEEventMethod>.allocate(capacity: 3)
    defer { small.deallocate() }
    for index in 0..<3 { small.initializeElement(at: index, to: sentinel) }
    XCTAssertEqual(acpiGPEEventMethods(&acpi, events: small).failure, .capacity)
    XCTAssertEqual(Array(small[0..<3]), [sentinel, sentinel, sentinel])
  }

  func testAbsentScopesAndOrdinaryMethodsYieldNoEvents() throws {
    var absent = loaded(amlRootDefinitionBlock([]))
    XCTAssertEqual(try scannedEvents(&absent).get(), [])

    var ordinary = loaded(
      amlRootDefinitionBlock(
        amlMethod("_L01", arguments: 0, body: [])
          + amlScope(["_SB_"], body: amlMethod("_E02", arguments: 0, body: []))))
    XCTAssertEqual(try scannedEvents(&ordinary).get(), [])
  }

  /// The scan walks the namespace once and a block device costs its own
  /// methods: 4,096 devices take about 16 times as long as 256.
  func testScanScalesWithTheNamespaceNotWithDevicesSquared() throws {
    func gpeBlockDeviceTable(count: Int) -> [UInt8] {
      let digits = Array("0123456789ABCDEF".utf8)
      var devices: [UInt8] = []
      for position in 0..<count {
        let name = String(decoding: [
          UInt8(ascii: "G"), digits[position >> 8 & 0xf],
          digits[position >> 4 & 0xf], digits[position & 0xf],
        ], as: UTF8.self)
        devices += wakeDevice(
          name,
          wakeName("_HID", wakeString("ACPI0006"))
            + amlMethod("_L01", arguments: 0, body: [])
            + amlMethod("_E02", arguments: 0, body: [])
            + amlMethod("_W01", arguments: 0, body: []))
      }
      return amlRootDefinitionBlock(amlScope(["_SB_"], body: devices))
    }
    func nanosecondsPerDevice(_ count: Int) throws -> (events: Double, wakes: Double) {
      let block = gpeBlockDeviceTable(count: count)
      var bestEvents = Double.infinity
      var bestWakes = Double.infinity
      for _ in 0..<3 {
        var acpi = loaded(block)
        let rows = UnsafeMutableBufferPointer<AcpiGPEEventMethod>.allocate(capacity: 2 * count)
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let result = acpiGPEEventMethods(&acpi, events: rows)
        clock_gettime(CLOCK_MONOTONIC, &end)
        rows.deallocate()
        XCTAssertEqual(try result.get(), 2 * count)
        var elapsed =
          Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        bestEvents = min(bestEvents, elapsed / Double(count))

        let wakeRows = UnsafeMutableBufferPointer<AcpiGPEWakeMethod>.allocate(capacity: count)
        var wakeAcpi = loaded(block)
        clock_gettime(CLOCK_MONOTONIC, &start)
        let wakeResult = acpiGPEWakeMethods(&wakeAcpi, methods: wakeRows)
        clock_gettime(CLOCK_MONOTONIC, &end)
        wakeRows.deallocate()
        XCTAssertEqual(try wakeResult.get(), count)
        elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        bestWakes = min(bestWakes, elapsed / Double(count))
      }
      return (bestEvents, bestWakes)
    }
    let small = try nanosecondsPerDevice(256)
    let large = try nanosecondsPerDevice(4_096)
    print("ACPI GPE event scan: \(small.events) ns/device at 256, \(large.events) ns/device at 4,096")
    print("ACPI GPE wake scan: \(small.wakes) ns/device at 256, \(large.wakes) ns/device at 4,096")
    // Per-device cost does not grow with the number of devices (a wide
    // margin for a shared machine; a quadratic scan would be 16 times
    // slower).
    XCTAssertLessThan(large.events, max(small.events, 50) * 8)
    XCTAssertLessThan(large.wakes, max(small.wakes, 50) * 8)
  }
}
