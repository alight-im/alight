import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func systemStateObject(_ name: String, dword: UInt32) -> [UInt8] {
  wakeName(name, wakePackage([[0x0c] + (0..<4).map { UInt8(dword >> (8 * $0) & 0xff) }]))
}

private func systemControlTable() -> [UInt8] {
  let wakeResult = wakePackage([wakeInteger(2), wakeInteger(3)])
  return amlRootDefinitionBlock(
    wakeName("TTSV", wakeInteger(0))
      + amlMethod("_TTS", arguments: 1, body: amlStore(amlArgument(0), to: "TTSV"))
      + wakeName("PTSV", wakeInteger(0))
      + amlMethod("_PTS", arguments: 1, body: amlStore(amlArgument(0), to: "PTSV"))
      + wakeName("WAKV", wakeInteger(0))
      + amlMethod(
        "_WAK", arguments: 1,
        body: amlStore(amlArgument(0), to: "WAKV") + [0xa4] + wakeResult)
      + amlScope(["_GPE"], body: wakeName("_SWS", wakeInteger(0x2a)))
      + amlScope(["_SB_"], body: wakeName("_SWS", [0xff]))
      + amlScope(
        ["_SB_"],
        body: wakeDevice(
          "GPEB",
          wakeName("_HID", wakeString("ACPI0006")) + wakeName("_SWS", wakeInteger(7)))
          + wakeDevice("ORD0", wakeName("_SWS", wakeInteger(9)))))
}

final class AcpiSystemPowerTests: XCTestCase {
  func testSystemStatePackagesDecodeInStateOrderWithExactSleepTypes() throws {
    var acpi = loaded(
      amlRootDefinitionBlock(
        systemStateObject("_S5_", dword: 0x0706)
          + systemStateObject("_S0_", dword: 0x0000)
          + systemStateObject("_S3_", dword: 0x0503)))
    let states = UnsafeMutableBufferPointer<AcpiSystemSleepType>.allocate(capacity: 6)
    defer { states.deallocate() }

    let tables = try acpiSystemPowerStates(&acpi, states: states).get()
    XCTAssertEqual(tables.stateCount, 3)
    XCTAssertEqual(
      Array(states[0..<3]),
      [
        AcpiSystemSleepType(state: .s0, pm1aSleepType: 0, pm1bSleepType: 0),
        AcpiSystemSleepType(state: .s3, pm1aSleepType: 3, pm1bSleepType: 5),
        AcpiSystemSleepType(state: .s5, pm1aSleepType: 6, pm1bSleepType: 7),
      ])
  }

  func testSystemStateCapacityAndMalformedObjectsPublishNothing() throws {
    let sentinel = AcpiSystemSleepType(state: .s1, pm1aSleepType: 0xaa, pm1bSleepType: 0xbb)
    var small = loaded(
      amlRootDefinitionBlock(
        systemStateObject("_S0_", dword: 0) + systemStateObject("_S3_", dword: 0x0503)
          + systemStateObject("_S5_", dword: 0x0706)))
    let states = UnsafeMutableBufferPointer<AcpiSystemSleepType>.allocate(capacity: 2)
    defer { states.deallocate() }
    states.initializeElement(at: 0, to: sentinel)
    states.initializeElement(at: 1, to: sentinel)

    XCTAssertEqual(acpiSystemPowerStates(&small, states: states).failure, .capacity)
    XCTAssertEqual(states[0], sentinel)
    XCTAssertEqual(states[1], sentinel)

    for object in [
      wakeName("_S3_", wakePackage([wakeInteger(1), wakeInteger(2)])),
      systemStateObject("_S3_", dword: 0x0001_0503),
      systemStateObject("_S3_", dword: 0x0000_0008),
      systemStateObject("_S3_", dword: 0x0000_0803),
      wakeName("_S3_", wakeInteger(3)),
    ] {
      var acpi = loaded(amlRootDefinitionBlock(object))
      XCTAssertEqual(acpiSystemSleepType(&acpi, state: .s3).failure, .malformedSystemState)
    }
  }

  func testTransitionMethodsPassExactlyTheTargetStateAndAbsentMethodsAreExplicit() throws {
    var acpi = loaded(systemControlTable())

    XCTAssertEqual(try acpiTransitionToState(&acpi, state: .s3).get(), .invoked)
    XCTAssertEqual(acpiInteger(&acpi, path: ["TTSV"]), 3)
    XCTAssertEqual(try acpiPrepareToSleep(&acpi, state: .s5).get(), .invoked)
    XCTAssertEqual(acpiInteger(&acpi, path: ["PTSV"]), 5)

    var absent = loaded(amlRootDefinitionBlock([]))
    XCTAssertEqual(try acpiTransitionToState(&absent, state: .s3).get(), .absent)
    XCTAssertEqual(try acpiPrepareToSleep(&absent, state: .s3).get(), .absent)
  }

  func testMalformedTransitionMethodsAndInvalidStatesAreRefused() throws {
    for object in [
      amlMethod("_TTS", arguments: 0, body: []),
      amlReturningMethod("_TTS", arguments: 1, returning: wakeInteger(0)),
    ] {
      var acpi = loaded(amlRootDefinitionBlock(object))
      XCTAssertEqual(acpiTransitionToState(&acpi, state: .s3).failure, .malformedControlMethod)
    }
    for object in [
      amlMethod("_PTS", arguments: 2, body: []),
      amlReturningMethod("_PTS", arguments: 1, returning: wakeInteger(0)),
    ] {
      var acpi = loaded(amlRootDefinitionBlock(object))
      XCTAssertEqual(acpiPrepareToSleep(&acpi, state: .s3).failure, .malformedControlMethod)
    }
    var acpi = loaded(systemControlTable())
    XCTAssertEqual(acpiPrepareToSleep(&acpi, state: .s0).failure, .invalidState)
  }

  func testSystemWakeDecodesStatusAndPowerSupplyStateAfterPassingTargetState() throws {
    var acpi = loaded(systemControlTable())

    let wake = try acpiSystemWake(&acpi, state: .s4).get()
    XCTAssertEqual(acpiInteger(&acpi, path: ["WAKV"]), 4)
    XCTAssertEqual(
      wake,
      AcpiSystemWake(
        failedForPower: false, failedForThermal: true,
        effectivePowerSupplyState: .s3))

    var targeted = loaded(
      amlRootDefinitionBlock(
        amlReturningMethod(
          "_WAK", arguments: 1,
          returning: wakePackage([wakeInteger(0), wakeInteger(0)]))))
    XCTAssertEqual(
      try acpiSystemWake(&targeted, state: .s3).get(),
      AcpiSystemWake(
        failedForPower: false, failedForThermal: false,
        effectivePowerSupplyState: nil))

    var absent = loaded(amlRootDefinitionBlock([]))
    XCTAssertNil(try acpiSystemWake(&absent, state: .s3).get())
  }

  func testSystemWakeRejectsMalformedResultsAndStatesWithoutWakeSemantics() throws {
    let malformed: [[UInt8]] = [
      wakePackage([wakeInteger(4), wakeInteger(0)]),
      wakePackage([wakeInteger(0)]),
      wakePackage([wakeInteger(0), wakeInteger(6)]),
      wakeInteger(0),
    ]
    for result in malformed {
      var acpi = loaded(
        amlRootDefinitionBlock(amlReturningMethod("_WAK", arguments: 1, returning: result)))
      XCTAssertEqual(acpiSystemWake(&acpi, state: .s3).failure, .malformedWakeResult)
    }
    var acpi = loaded(systemControlTable())
    XCTAssertEqual(acpiSystemWake(&acpi, state: .s0).failure, .invalidState)
    XCTAssertEqual(acpiSystemWake(&acpi, state: .s5).failure, .invalidState)
  }

  func testSystemWakeSourceKeepsScopeMeaningAndAllOnesUnknown() throws {
    var acpi = loaded(systemControlTable())
    let gpe = try XCTUnwrap(acpiNode(acpi, path: ["_GPE"]))
    let systemBus = try XCTUnwrap(acpiNode(acpi, path: ["_SB_"]))
    let block = try XCTUnwrap(acpiNode(acpi, path: ["_SB_", "GPEB"]))

    XCTAssertEqual(
      try acpiSystemWakeSource(&acpi, scope: gpe).get(),
      AcpiSystemWakeSource(domain: .gpe, index: 0x2a))
    XCTAssertEqual(
      try acpiSystemWakeSource(&acpi, scope: systemBus).get(),
      AcpiSystemWakeSource(domain: .pm1Status, index: nil))
    XCTAssertEqual(
      try acpiSystemWakeSource(&acpi, scope: block).get(),
      AcpiSystemWakeSource(domain: .gpeBlockDevice, index: 7))
  }

  func testSystemWakeSourceRejectsNonGpeDevicesMalformedValuesAndForeignScopes() throws {
    var acpi = loaded(systemControlTable())
    let ordinary = try XCTUnwrap(acpiNode(acpi, path: ["_SB_", "ORD0"]))
    XCTAssertEqual(acpiSystemWakeSource(&acpi, scope: ordinary).failure, .invalidWakeSourceScope)

    var absent = loaded(amlRootDefinitionBlock(amlScope(["_GPE"], body: [])))
    let gpe = try XCTUnwrap(acpiNode(absent, path: ["_GPE"]))
    XCTAssertNil(try acpiSystemWakeSource(&absent, scope: gpe).get())

    var malformed = loaded(
      amlRootDefinitionBlock(amlScope(["_GPE"], body: wakeName("_SWS", wakePackage([])))))
    let malformedGpe = try XCTUnwrap(acpiNode(malformed, path: ["_GPE"]))
    XCTAssertEqual(
      acpiSystemWakeSource(&malformed, scope: malformedGpe).failure, .malformedWakeResult)
  }

  /// The six root state objects are fixed lookups however large the rest of
  /// the namespace grows: the read's cost per unrelated root device stays
  /// level rather than rescanning the namespace per state.
  func testSystemStateReadCostScalesWithTheNamespaceNotWithStateCountSquared() throws {
    func table(unrelatedDevices: Int) -> [UInt8] {
      var objects =
        systemStateObject("_S0_", dword: 0x0000)
        + systemStateObject("_S3_", dword: 0x0503)
        + systemStateObject("_S5_", dword: 0x0706)
      for position in 0..<unrelatedDevices {
        objects += wakeDevice(amlBenchDeviceName(position), wakeName("_STA", wakeInteger(0x0f)))
      }
      return amlRootDefinitionBlock(objects)
    }
    func nanosecondsPerDevice(_ count: Int) throws -> Double {
      let block = table(unrelatedDevices: count)
      let states = UnsafeMutableBufferPointer<AcpiSystemSleepType>.allocate(capacity: 6)
      defer { states.deallocate() }
      var best = Double.infinity
      for _ in 0..<4 {
        var acpi = loaded(block)
        let start = amlBenchNanoseconds()
        let tables = try acpiSystemPowerStates(&acpi, states: states).get()
        let elapsed = amlBenchNanoseconds() - start
        XCTAssertEqual(tables.stateCount, 3)
        best = min(best, Double(elapsed) / Double(max(count, 1)))
      }
      return best
    }
    let small = try nanosecondsPerDevice(16)
    let large = try nanosecondsPerDevice(1_024)
    print("ACPI system-power read: \(small) ns/root-device at 16, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 200) * 8)
  }
}
