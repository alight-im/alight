import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func decodeTimeAlarms(
  _ acpi: inout Firmware, capacity: Int = 8
) -> Result<[AcpiTimeAlarmDevice], AcpiTimeAlarmFailure> {
  let rows = UnsafeMutableBufferPointer<AcpiTimeAlarmDevice>.allocate(capacity: capacity)
  defer { rows.deallocate() }
  return acpiTimeAlarmDevices(&acpi, devices: rows).map { Array(rows[0..<$0]) }
}

private func timeAlarmBuffer(_ bytes: [UInt8]) -> [UInt8] {
  [0x11] + wakePackageLength(wakeInteger(UInt32(bytes.count)) + bytes)
}

private func timeAlarmTimeBytes(
  year: UInt16 = 2_036, month: UInt8 = 2, day: UInt8 = 29,
  hour: UInt8 = 23, minute: UInt8 = 58, second: UInt8 = 57,
  validOrPad: UInt8 = 1, milliseconds: UInt16 = 876,
  timeZone: UInt16 = UInt16(bitPattern: Int16(-480)), daylight: UInt8 = 1,
  pad2: UInt8 = 0, pad3: UInt8 = 0, pad4: UInt8 = 0
) -> [UInt8] {
  [
    UInt8(truncatingIfNeeded: year), UInt8(truncatingIfNeeded: year >> 8),
    month, day, hour, minute, second, validOrPad,
    UInt8(truncatingIfNeeded: milliseconds), UInt8(truncatingIfNeeded: milliseconds >> 8),
    UInt8(truncatingIfNeeded: timeZone), UInt8(truncatingIfNeeded: timeZone >> 8),
    daylight, pad2, pad3, pad4,
  ]
}

private func recordingMethod(
  _ name: String, arguments: UInt8, firstStore: String, secondStore: String? = nil,
  result: UInt32 = 0, actualArguments: UInt8? = nil
) -> [UInt8] {
  var body = wakeStoreArgument(0, to: firstStore)
  if let secondStore { body += wakeStoreArgument(1, to: secondStore) }
  body += wakeReturn(wakeInteger(result))
  return wakeMethod(name, argumentCount: actualArguments ?? arguments, body: body)
}

private func timeAlarmArity(_ name: String, _ correct: UInt8, wrongArity: Set<String>) -> UInt8 {
  wrongArity.contains(name) ? (correct == 0 ? 1 : correct - 1) : correct
}

private func timeAlarmDevice(
  _ name: String = "TAD0", capabilities: UInt32 = 0x1ff,
  omit: Set<String> = [], wrongArity: Set<String> = [],
  realTimeBytes: [UInt8]? = nil, wakeStatus: UInt32 = 3,
  realTimeResult: UInt32 = 0, timerOperationResult: UInt32 = 0,
  hardwareID: String = "ACPI000E", compatibleID: [UInt8]? = nil
) -> [UInt8] {
  var body = wakeName("_HID", wakeString(hardwareID))
  if let compatibleID { body += wakeName("_CID", compatibleID) }
  if !omit.contains("_GCP") {
    let arguments = timeAlarmArity("_GCP", 0, wrongArity: wrongArity)
    body += wakeMethod("_GCP", argumentCount: arguments, body: wakeReturn(wakeInteger(capabilities)))
  }
  if !omit.contains("_GRT") {
    let arguments = timeAlarmArity("_GRT", 0, wrongArity: wrongArity)
    body += wakeMethod(
      "_GRT", argumentCount: arguments,
      body: wakeReturn(timeAlarmBuffer(realTimeBytes ?? timeAlarmTimeBytes())))
  }
  body += wakeName("SRTB", timeAlarmBuffer([UInt8](repeating: 0, count: 16)))
  if !omit.contains("_SRT") {
    let arguments = timeAlarmArity("_SRT", 1, wrongArity: wrongArity)
    body += wakeMethod(
      "_SRT", argumentCount: arguments,
      body: wakeStoreArgument(0, to: "SRTB") + wakeReturn(wakeInteger(realTimeResult)))
  }
  body += wakeName("GWSA", wakeInteger(0))
  if !omit.contains("_GWS") {
    let arguments = timeAlarmArity("_GWS", 1, wrongArity: wrongArity)
    body += wakeMethod(
      "_GWS", argumentCount: arguments,
      body: wakeStoreArgument(0, to: "GWSA") + wakeReturn(wakeInteger(wakeStatus)))
  }
  body += wakeName("CWSA", wakeInteger(0))
  if !omit.contains("_CWS") {
    body += recordingMethod(
      "_CWS", arguments: 1, firstStore: "CWSA", result: timerOperationResult,
      actualArguments: timeAlarmArity("_CWS", 1, wrongArity: wrongArity))
  }
  body += wakeName("STPA", wakeInteger(0)) + wakeName("STPB", wakeInteger(0))
  if !omit.contains("_STP") {
    body += recordingMethod(
      "_STP", arguments: 2, firstStore: "STPA", secondStore: "STPB",
      result: timerOperationResult,
      actualArguments: timeAlarmArity("_STP", 2, wrongArity: wrongArity))
  }
  body += wakeName("STVA", wakeInteger(0)) + wakeName("STVB", wakeInteger(0))
  if !omit.contains("_STV") {
    body += recordingMethod(
      "_STV", arguments: 2, firstStore: "STVA", secondStore: "STVB",
      result: timerOperationResult,
      actualArguments: timeAlarmArity("_STV", 2, wrongArity: wrongArity))
  }
  body += wakeName("TIPA", wakeInteger(0))
  if !omit.contains("_TIP") {
    body += recordingMethod(
      "_TIP", arguments: 1, firstStore: "TIPA", result: 60,
      actualArguments: timeAlarmArity("_TIP", 1, wrongArity: wrongArity))
  }
  body += wakeName("TIVA", wakeInteger(0))
  if !omit.contains("_TIV") {
    body += recordingMethod(
      "_TIV", arguments: 1, firstStore: "TIVA", result: 120,
      actualArguments: timeAlarmArity("_TIV", 1, wrongArity: wrongArity))
  }
  return wakeDevice(name, body)
}

final class AcpiTimeAlarmTests: XCTestCase {
  private func lookup(_ acpi: inout Firmware, _ path: String) throws -> AcpiNodeID {
    try XCTUnwrap(acpi.lookup(Array(path.utf8)))
  }

  func testScanPreservesCapabilitiesMethodPresenceAndNamespaceOrder() throws {
    var acpi = loaded(
      wakeDefinitionBlock(
        timeAlarmDevice(
          "TAD1", capabilities: 0,
          omit: ["_GRT", "_SRT", "_GWS", "_CWS", "_STP", "_STV", "_TIP", "_TIV"])
          + wakeDevice("XDEV", wakeName("_HID", wakeString("PNP0C0D")))
          + timeAlarmDevice("TAD0", capabilities: 0x1ff)))
    let rows = try decodeTimeAlarms(&acpi).get()
    XCTAssertEqual(rows.count, 2)
    XCTAssertEqual(rows[0].node, try lookup(&acpi, "\\_SB.TAD1"))
    XCTAssertEqual(rows[0].capabilityBits, 0)
    XCTAssertFalse(rows[0].supportsACWake)
    XCTAssertFalse(rows[0].hasWakeStatusMethod)
    XCTAssertEqual(rows[1].node, try lookup(&acpi, "\\_SB.TAD0"))
    XCTAssertTrue(rows[1].supportsACWake)
    XCTAssertTrue(rows[1].supportsDCWake)
    XCTAssertTrue(rows[1].supportsRealTime)
    XCTAssertTrue(rows[1].realTimeHasMillisecondAccuracy)
    XCTAssertTrue(rows[1].wakeStatusCorrectForS4S5)
    XCTAssertTrue(rows[1].supportsS4WakeOnAC)
    XCTAssertTrue(rows[1].supportsS5WakeOnAC)
    XCTAssertTrue(rows[1].supportsS4WakeOnDC)
    XCTAssertTrue(rows[1].supportsS5WakeOnDC)
    XCTAssertTrue(rows[1].hasRealTimeReadMethod)
    XCTAssertTrue(rows[1].hasRealTimeWriteMethod)
    XCTAssertTrue(rows[1].hasWakeStatusMethod)
    XCTAssertTrue(rows[1].hasClearWakeStatusMethod)
    XCTAssertTrue(rows[1].hasSetExpiredTimerPolicyMethod)
    XCTAssertTrue(rows[1].hasSetTimerValueMethod)
    XCTAssertTrue(rows[1].hasExpiredTimerPolicyMethod)
    XCTAssertTrue(rows[1].hasTimerValueMethod)
  }


  func testScanMatchesCompatibleIDStringsAndPackages() throws {
    let omitAll: Set<String> = ["_GRT", "_SRT", "_GWS", "_CWS", "_STP", "_STV", "_TIP", "_TIV"]
    let packageID = wakePackage([wakeInteger(0), wakeString("PNP0C0D"), wakeString("ACPI000E")])
    var acpi = loaded(
      wakeDefinitionBlock(
        timeAlarmDevice(
          "TAD2", capabilities: 0, omit: omitAll,
          hardwareID: "PNP0C0D", compatibleID: wakeString("ACPI000E"))
          + timeAlarmDevice(
            "TAD3", capabilities: 0, omit: omitAll,
            hardwareID: "PNP0C0D", compatibleID: packageID)
          + timeAlarmDevice(
            "TAD4", capabilities: 0, omit: omitAll,
            hardwareID: "PNP0C0D", compatibleID: wakeString("ACPI0001"))
          + timeAlarmDevice(
            "TAD5", capabilities: 0, omit: omitAll,
            hardwareID: "PNP0C0D", compatibleID: wakePackage([Array("CIDS".utf8)]))
          + wakeName("CIDS", wakeString("ACPI000E"))))
    let rows = try decodeTimeAlarms(&acpi).get()
    XCTAssertEqual(
      rows.map(\.node),
      [
        try lookup(&acpi, "\\_SB.TAD2"), try lookup(&acpi, "\\_SB.TAD3"),
        try lookup(&acpi, "\\_SB.TAD5"),
      ])
  }


  func testCompressedEisaIDsMatchTextualPowerDeviceIDs() throws {
    // EISAID("PNP0C0D"), the control-method lid ID, in ACPI's compressed
    // little-endian DWORD representation.
    let lidEisa = UInt32(0x0d0c_d041)
    var acpi = loaded(
      wakeDefinitionBlock(
        wakeDevice("LID0", wakeName("_HID", wakeInteger(lidEisa)))
          + wakeDevice(
            "LID1",
            wakeName("_HID", wakeString("PNP0C0C")) + wakeName("_CID", wakeInteger(lidEisa)))
          + wakeDevice("LID2", wakeName("_HID", wakeString("PNP0C0C")))))
    let rows = UnsafeMutableBufferPointer<AcpiLidDevice>.allocate(capacity: 4)
    defer { rows.deallocate() }
    let count = try acpiLidDevices(&acpi, lids: rows).get()
    XCTAssertEqual(count, 2)
    XCTAssertEqual(rows[0].node, try lookup(&acpi, "\\_SB.LID0"))
    XCTAssertEqual(rows[1].node, try lookup(&acpi, "\\_SB.LID1"))
  }

  func testScanRejectsCapabilityContradictionsAndReservedBits() throws {
    let invalidCapabilities: [UInt32] = [
      0x200, 0x2, 0x40, 0x20, 0x80, 0x100, 0x30, 0x10 | 0x20 | 0x40 | 0x80,
    ]
    for capabilities in invalidCapabilities {
      var acpi = loaded(
        wakeDefinitionBlock(timeAlarmDevice(capabilities: capabilities, omit: [
          "_GWS", "_CWS", "_STP", "_STV", "_TIP", "_TIV",
        ])))
      XCTAssertEqual(decodeTimeAlarms(&acpi).failure, .malformedTimeAlarm, "capabilities \(capabilities)")
    }
  }

  func testScanRequiresConditionalMethodsAndExactMethodShapes() throws {
    do {
      var acpi = loaded(wakeDefinitionBlock(timeAlarmDevice(omit: ["_GCP"])))
      XCTAssertEqual(decodeTimeAlarms(&acpi).failure, .malformedTimeAlarm)
    }
    for method in ["_GRT", "_SRT", "_GWS", "_CWS", "_STP", "_STV", "_TIP", "_TIV"] {
      var acpi = loaded(wakeDefinitionBlock(timeAlarmDevice(omit: [method])))
      XCTAssertEqual(decodeTimeAlarms(&acpi).failure, .malformedTimeAlarm, method)
    }
    for method in ["_GCP", "_GRT", "_SRT", "_GWS", "_CWS", "_STP", "_STV", "_TIP", "_TIV"] {
      var acpi = loaded(wakeDefinitionBlock(timeAlarmDevice(wrongArity: [method])))
      XCTAssertEqual(decodeTimeAlarms(&acpi).failure, .malformedTimeAlarm, method)
    }
  }


  func testScanShapeChecksButDoesNotRequireExtraConditionalMethods() throws {
    let omitOthers: Set<String> = ["_GRT", "_SRT", "_CWS", "_STP", "_STV", "_TIP", "_TIV"]
    var malformed = loaded(
      wakeDefinitionBlock(
        timeAlarmDevice(capabilities: 0, omit: omitOthers, wrongArity: ["_GWS"])))
    XCTAssertEqual(decodeTimeAlarms(&malformed).failure, .malformedTimeAlarm)

    var valid = loaded(
      wakeDefinitionBlock(timeAlarmDevice(capabilities: 0, omit: omitOthers)))
    let rows = try decodeTimeAlarms(&valid).get()
    XCTAssertEqual(rows.count, 1)
    XCTAssertTrue(rows[0].hasWakeStatusMethod)
    XCTAssertFalse(rows[0].supportsACWake)
  }

  func testScanCapacityPublishesNothing() throws {
    var acpi = loaded(
      wakeDefinitionBlock(timeAlarmDevice("TAD0") + timeAlarmDevice("TAD1")))
    let rows = UnsafeMutableBufferPointer<AcpiTimeAlarmDevice>.allocate(capacity: 1)
    defer { rows.deallocate() }
    let sentinel = AcpiTimeAlarmDevice(
      node: AcpiNodeID(index: -1, generation: 99), capabilityBits: 0xaa,
      hasRealTimeReadMethod: true, hasRealTimeWriteMethod: true,
      hasWakeStatusMethod: true, hasClearWakeStatusMethod: true,
      hasSetExpiredTimerPolicyMethod: true, hasSetTimerValueMethod: true,
      hasExpiredTimerPolicyMethod: true, hasTimerValueMethod: true)
    rows.initializeElement(at: 0, to: sentinel)
    XCTAssertEqual(acpiTimeAlarmDevices(&acpi, devices: rows).failure, .capacity)
    XCTAssertEqual(rows[0], sentinel)
  }

  func testRealTimeDecodeIsExact() throws {
    var acpi = loaded(wakeDefinitionBlock(timeAlarmDevice()))
    let device = try lookup(&acpi, "\\_SB.TAD0")
    let time = try acpiTimeAlarmRealTime(&acpi, device: device).get()
    XCTAssertEqual(
      time,
      AcpiTimeAlarmTime(
        year: 2_036, month: 2, day: 29, hour: 23, minute: 58, second: 57,
        valid: true, milliseconds: 876, timeZoneMinutes: -480, daylightBits: 1))
    XCTAssertFalse(time.timeZoneUnspecified)

    var invalid = loaded(
      wakeDefinitionBlock(
        timeAlarmDevice(realTimeBytes: timeAlarmTimeBytes(validOrPad: 0, timeZone: 2_047))))
    let invalidDevice = try lookup(&invalid, "\\_SB.TAD0")
    let invalidTime = try acpiTimeAlarmRealTime(&invalid, device: invalidDevice).get()
    XCTAssertFalse(invalidTime.valid)
    XCTAssertTrue(invalidTime.timeZoneUnspecified)
    XCTAssertEqual(invalidTime.timeZoneMinutes, 2_047)
  }

  func testRealTimeRejectsMalformedBuffersBeforePublication() throws {
    let malformed: [[UInt8]] = [
      Array(timeAlarmTimeBytes().dropLast()),
      timeAlarmTimeBytes(year: 1_899),
      timeAlarmTimeBytes(month: 0),
      timeAlarmTimeBytes(day: 0),
      timeAlarmTimeBytes(hour: 24),
      timeAlarmTimeBytes(minute: 60),
      timeAlarmTimeBytes(second: 60),
      timeAlarmTimeBytes(validOrPad: 2),
      timeAlarmTimeBytes(milliseconds: 0),
      timeAlarmTimeBytes(milliseconds: 1_001),
      timeAlarmTimeBytes(timeZone: UInt16(bitPattern: Int16(-1_441))),
      timeAlarmTimeBytes(timeZone: 1_441),
      timeAlarmTimeBytes(daylight: 4),
      timeAlarmTimeBytes(pad2: 1),
    ]
    for bytes in malformed {
      var acpi = loaded(wakeDefinitionBlock(timeAlarmDevice(realTimeBytes: bytes)))
      let device = try lookup(&acpi, "\\_SB.TAD0")
      XCTAssertEqual(acpiTimeAlarmRealTime(&acpi, device: device).failure, .malformedTimeAlarm)
    }
  }

  func testSetRealTimeMarshalsExactSixteenByteBuffer() throws {
    var acpi = loaded(wakeDefinitionBlock(timeAlarmDevice()))
    let device = try lookup(&acpi, "\\_SB.TAD0")
    let setting = AcpiTimeAlarmTimeSetting(
      year: 2_031, month: 12, day: 31, hour: 22, minute: 21, second: 20,
      milliseconds: 999, timeZoneMinutes: 2_047, daylightBits: 3)
    XCTAssertEqual(try acpiSetTimeAlarmRealTime(&acpi, device: device, time: setting).get(), .success)
    let stored = try XCTUnwrap(acpi.lookup(Array("\\_SB.TAD0.SRTB".utf8)))
    guard case .success(.buffer(let buffer)) = acpi.evaluate(stored) else {
      return XCTFail("stored setting is not a buffer")
    }
    XCTAssertEqual(buffer.bytes.count, 16)
    XCTAssertEqual(
      buffer.bytes,
      timeAlarmTimeBytes(
        year: 2_031, month: 12, day: 31, hour: 22, minute: 21, second: 20,
        validOrPad: 0, milliseconds: 999, timeZone: 2_047, daylight: 3))

    let invalid = AcpiTimeAlarmTimeSetting(
      year: 2_031, month: 12, day: 31, hour: 22, minute: 21, second: 20,
      milliseconds: 0, timeZoneMinutes: 2_047, daylightBits: 3)
    XCTAssertEqual(acpiSetTimeAlarmRealTime(&acpi, device: device, time: invalid).failure, .invalidInput)
    guard case .success(.buffer(let unchanged)) = acpi.evaluate(stored) else {
      return XCTFail("stored setting changed type")
    }
    XCTAssertEqual(unchanged.bytes, buffer.bytes)
  }

  func testTimerMethodsPassExactTimerAndValueAndDecodeResults() throws {
    var acpi = loaded(wakeDefinitionBlock(timeAlarmDevice()))
    let device = try lookup(&acpi, "\\_SB.TAD0")

    XCTAssertEqual(
      try acpiTimeAlarmWakeStatus(&acpi, device: device, timer: .dc).get(),
      AcpiTimeAlarmWakeStatus(expired: true, causedWake: true))
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "TAD0", "GWSA"]), 1)

    XCTAssertEqual(try acpiClearTimeAlarmWakeStatus(&acpi, device: device, timer: .ac).get(), .success)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "TAD0", "CWSA"]), 0)

    XCTAssertEqual(
      try acpiSetTimeAlarmExpiredTimerPolicy(
        &acpi, device: device, timer: .dc, policySeconds: 0xffff_fffe).get(), .success)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "TAD0", "STPA"]), 1)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "TAD0", "STPB"]), 0xffff_fffe)

    XCTAssertEqual(
      try acpiSetTimeAlarmTimerValue(&acpi, device: device, timer: .ac, seconds: 3_600).get(),
      .success)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "TAD0", "STVA"]), 0)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "TAD0", "STVB"]), 3_600)

    XCTAssertEqual(try acpiTimeAlarmExpiredTimerPolicy(&acpi, device: device, timer: .dc).get(), 60)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "TAD0", "TIPA"]), 1)
    XCTAssertEqual(try acpiTimeAlarmTimerValue(&acpi, device: device, timer: .ac).get(), 120)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "TAD0", "TIVA"]), 0)
  }


  func testOperationResultVocabulariesAreMethodSpecific() throws {
    var failures = loaded(
      wakeDefinitionBlock(
        timeAlarmDevice(realTimeResult: 0xffff_ffff, timerOperationResult: 1)))
    let failureDevice = try lookup(&failures, "\\_SB.TAD0")
    let setting = AcpiTimeAlarmTimeSetting(
      year: 2_031, month: 12, day: 31, hour: 22, minute: 21, second: 20,
      milliseconds: 999, timeZoneMinutes: 2_047, daylightBits: 3)
    XCTAssertEqual(
      try acpiSetTimeAlarmRealTime(&failures, device: failureDevice, time: setting).get(), .failure)
    XCTAssertEqual(
      try acpiClearTimeAlarmWakeStatus(&failures, device: failureDevice, timer: .ac).get(), .failure)
    XCTAssertEqual(
      try acpiSetTimeAlarmExpiredTimerPolicy(
        &failures, device: failureDevice, timer: .ac, policySeconds: 0).get(), .failure)
    XCTAssertEqual(
      try acpiSetTimeAlarmTimerValue(&failures, device: failureDevice, timer: .ac, seconds: 0).get(),
      .failure)

    var crosswired = loaded(
      wakeDefinitionBlock(
        timeAlarmDevice(realTimeResult: 1, timerOperationResult: 0xffff_ffff)))
    let crosswiredDevice = try lookup(&crosswired, "\\_SB.TAD0")
    XCTAssertEqual(
      acpiSetTimeAlarmRealTime(&crosswired, device: crosswiredDevice, time: setting).failure,
      .malformedTimeAlarm)
    XCTAssertEqual(
      acpiClearTimeAlarmWakeStatus(&crosswired, device: crosswiredDevice, timer: .ac).failure,
      .malformedTimeAlarm)
    XCTAssertEqual(
      acpiSetTimeAlarmExpiredTimerPolicy(
        &crosswired, device: crosswiredDevice, timer: .ac, policySeconds: 0).failure,
      .malformedTimeAlarm)
    XCTAssertEqual(
      acpiSetTimeAlarmTimerValue(&crosswired, device: crosswiredDevice, timer: .ac, seconds: 0)
        .failure,
      .malformedTimeAlarm)
  }

  func testMalformedTimerResultsAndWrongMethodShapesFailClosed() throws {
    var badStatus = loaded(wakeDefinitionBlock(timeAlarmDevice(wakeStatus: 4)))
    let badStatusDevice = try lookup(&badStatus, "\\_SB.TAD0")
    XCTAssertEqual(
      acpiTimeAlarmWakeStatus(&badStatus, device: badStatusDevice, timer: .ac).failure,
      .malformedTimeAlarm)

    var absent = loaded(wakeDefinitionBlock(timeAlarmDevice(capabilities: 0, omit: ["_GWS"])))
    let absentDevice = try lookup(&absent, "\\_SB.TAD0")
    XCTAssertEqual(
      acpiTimeAlarmWakeStatus(&absent, device: absentDevice, timer: .ac).failure, .absent)

    var notDevice = loaded(wakeDefinitionBlock(timeAlarmDevice()))
    let object = try XCTUnwrap(notDevice.lookup(Array("\\_SB.TAD0.GWSA".utf8)))
    XCTAssertEqual(
      acpiTimeAlarmWakeStatus(&notDevice, device: object, timer: .ac).failure, .absent)

    var wrongStatus = loaded(wakeDefinitionBlock(timeAlarmDevice(wrongArity: ["_GWS"])))
    let wrongStatusDevice = try lookup(&wrongStatus, "\\_SB.TAD0")
    XCTAssertEqual(
      acpiTimeAlarmWakeStatus(&wrongStatus, device: wrongStatusDevice, timer: .ac).failure,
      .malformedTimeAlarm)

    var wrongSetTime = loaded(wakeDefinitionBlock(timeAlarmDevice(wrongArity: ["_SRT"])))
    let wrongSetTimeDevice = try lookup(&wrongSetTime, "\\_SB.TAD0")
    let setting = AcpiTimeAlarmTimeSetting(
      year: 2_031, month: 12, day: 31, hour: 22, minute: 21, second: 20,
      milliseconds: 999, timeZoneMinutes: 2_047, daylightBits: 3)
    XCTAssertEqual(
      acpiSetTimeAlarmRealTime(&wrongSetTime, device: wrongSetTimeDevice, time: setting).failure,
      .malformedTimeAlarm)

    var wrongCapabilities = loaded(wakeDefinitionBlock(timeAlarmDevice(wrongArity: ["_GCP"])))
    let wrongCapabilitiesDevice = try lookup(&wrongCapabilities, "\\_SB.TAD0")
    XCTAssertEqual(
      acpiTimeAlarmCapabilities(&wrongCapabilities, device: wrongCapabilitiesDevice).failure,
      .malformedTimeAlarm)
  }

  func testCapabilitiesRuntimeReadAndNotifyAreExact() throws {
    var acpi = loaded(wakeDefinitionBlock(timeAlarmDevice()))
    let device = try lookup(&acpi, "\\_SB.TAD0")
    XCTAssertEqual(try acpiTimeAlarmCapabilities(&acpi, device: device).get(), 0x1ff)
    XCTAssertEqual(acpiTimeAlarmNotify(value: 2), .wakeAlarm)
    XCTAssertEqual(acpiTimeAlarmNotify(value: 0x80), .unsupported(0x80))
  }

  /// The scan walks each namespace device once. AML loading is outside the
  /// measured region; capability/method shape checks must stay proportional
  /// as unrelated devices grow.
  func testScanCostScalesWithNamespaceNotQuadratically() throws {
    func table(count: Int) -> [UInt8] {
      var objects: [UInt8] = []
      for position in 0..<count {
        objects += timeAlarmDevice(
          amlBenchDeviceName(position), capabilities: 0,
          omit: ["_GRT", "_SRT", "_GWS", "_CWS", "_STP", "_STV", "_TIP", "_TIV"])
      }
      return wakeDefinitionBlock(objects)
    }
    func nanosecondsPerDevice(_ count: Int) throws -> Double {
      let block = table(count: count)
      var best = Double.infinity
      for _ in 0..<4 {
        var acpi = loaded(block)
        let rows = UnsafeMutableBufferPointer<AcpiTimeAlarmDevice>.allocate(capacity: count)
        defer { rows.deallocate() }
        let start = amlBenchNanoseconds()
        let decoded = try acpiTimeAlarmDevices(&acpi, devices: rows).get()
        let elapsed = amlBenchNanoseconds() - start
        XCTAssertEqual(decoded, count)
        best = min(best, Double(elapsed) / Double(count))
      }
      return best
    }
    let small = try nanosecondsPerDevice(16)
    let large = try nanosecondsPerDevice(1_024)
    print("ACPI time-alarm scan: \(small) ns/device at 16, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 200) * 8)
  }
}
